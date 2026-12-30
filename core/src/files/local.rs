//! Files of this computer. Server names are bytes, Windows names are not: a
//! name that Windows would interpret or change is refused.
use std::{
    fs::{self, Metadata, OpenOptions, ReadDir},
    io::{self, ErrorKind, Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::UNIX_EPOCH,
};

use rootrunner_files::{DirEntry, RawName, RelPath};

use super::{Fault, Kind, Meta, Open, held};

const BLOCK: u32 = 256 * 1024;

async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, Fault> + Send + 'static,
) -> Result<T, Fault> {
    tokio::task::spawn_blocking(work)
        .await
        .map_err(|_| Fault::Io)?
}

fn fault(error: io::Error) -> Fault {
    #[cfg(windows)]
    match error.raw_os_error() {
        // ERROR_SHARING_VIOLATION (32), ERROR_LOCK_VIOLATION (33)
        Some(32 | 33) => return Fault::Busy,
        // ERROR_DIR_NOT_EMPTY (145)
        Some(145) => return Fault::NotEmpty,
        _ => {}
    }
    match error.kind() {
        ErrorKind::NotFound => Fault::Missing,
        ErrorKind::PermissionDenied | ErrorKind::ReadOnlyFilesystem => Fault::Denied,
        ErrorKind::AlreadyExists => Fault::Exists,
        ErrorKind::NotADirectory => Fault::NotDirectory,
        ErrorKind::DirectoryNotEmpty => Fault::NotEmpty,
        ErrorKind::ResourceBusy => Fault::Busy,
        ErrorKind::StorageFull | ErrorKind::QuotaExceeded | ErrorKind::FileTooLarge => {
            Fault::NoSpace
        }
        ErrorKind::InvalidFilename => Fault::BadName,
        _ => Fault::Io,
    }
}

fn meta(found: &Metadata) -> Meta {
    let kind = found.file_type();
    let modified = found.modified().ok().map(|time| {
        // Before 1970 the seconds round down and the nanoseconds stay positive.
        match time.duration_since(UNIX_EPOCH) {
            Ok(after) => (after.as_secs() as i64, after.subsec_nanos()),
            Err(before) => {
                let before = before.duration();
                match before.subsec_nanos() {
                    0 => (-(before.as_secs() as i64), 0),
                    nanos => (-(before.as_secs() as i64) - 1, 1_000_000_000 - nanos),
                }
            }
        }
    });
    Meta {
        kind: if kind.is_symlink() {
            Kind::Symlink
        } else if kind.is_dir() {
            Kind::Directory
        } else if kind.is_file() {
            Kind::Regular
        } else {
            Kind::Other
        },
        size: found.len(),
        modified: modified.map(|(secs, _)| secs),
        nanos: modified.map(|(_, nanos)| nanos),
        mode: None,
        owner: None,
    }
}

#[cfg(windows)]
fn push_name(path: &mut PathBuf, name: &RawName) -> Result<(), Fault> {
    let text = std::str::from_utf8(name.as_bytes()).map_err(|_| Fault::BadName)?;
    let bad = |c: char| c < ' ' || "<>:\"/\\|?*".contains(c);
    // Devices keep their meaning with any extension: "nul.txt" is NUL.
    let stem = text.split('.').next().unwrap_or(text).trim_end();
    let stem = stem.to_uppercase();
    let numbered = |prefix: &str| {
        stem.strip_prefix(prefix).is_some_and(|rest| {
            let mut rest = rest.chars();
            matches!(rest.next(), Some('0'..='9' | '¹' | '²' | '³')) && rest.next().is_none()
        })
    };
    if text.contains(bad)
        || text.ends_with([' ', '.'])
        || text.encode_utf16().count() > 255
        || ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(&stem.as_str())
        || numbered("COM")
        || numbered("LPT")
    {
        return Err(Fault::BadName);
    }
    path.push(text);
    Ok(())
}

#[cfg(unix)]
fn push_name(path: &mut PathBuf, name: &RawName) -> Result<(), Fault> {
    use std::os::unix::ffi::OsStrExt;
    path.push(std::ffi::OsStr::from_bytes(name.as_bytes()));
    Ok(())
}

#[cfg(windows)]
fn raw_name(name: &std::ffi::OsStr) -> Option<RawName> {
    RawName::from_str_checked(name.to_str()?).ok()
}

#[cfg(unix)]
fn raw_name(name: &std::ffi::OsStr) -> Option<RawName> {
    use std::os::unix::ffi::OsStrExt;
    RawName::from_bytes(name.as_bytes().to_vec()).ok()
}

/// Opening never follows a link that replaced the checked file.
#[cfg(windows)]
fn no_follow(options: &mut OpenOptions) {
    use std::os::windows::fs::OpenOptionsExt;
    const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
    options.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
}

#[cfg(unix)]
fn no_follow(_: &mut OpenOptions) {}

/// A folder or drive with everything below it.
#[derive(Clone)]
pub(super) struct Tree {
    base: Arc<Path>,
}

impl Tree {
    pub(super) async fn new(path: &Path) -> Result<Self, Fault> {
        if !path.is_absolute() {
            return Err(Fault::BadName);
        }
        let path = path.to_owned();
        blocking(move || {
            // On Windows this is the verbatim form without the length limit.
            let base = fs::canonicalize(path).map_err(fault)?;
            if !fs::metadata(&base).map_err(fault)?.is_dir() {
                return Err(Fault::NotDirectory);
            }
            Ok(Self { base: base.into() })
        })
        .await
    }

    fn path(&self, path: &RelPath) -> Result<PathBuf, Fault> {
        let mut full = self.base.to_path_buf();
        for name in path.segments() {
            push_name(&mut full, name)?;
        }
        Ok(full)
    }

    pub(super) async fn check_dir(&self, dir: &RelPath) -> Result<(), Fault> {
        let (tree, dir) = (self.clone(), dir.clone());
        blocking(move || {
            let mut path = tree.base.to_path_buf();
            for name in dir.segments() {
                push_name(&mut path, name)?;
                // Junctions count as links here.
                match meta(&fs::symlink_metadata(&path).map_err(fault)?).kind {
                    Kind::Directory => {}
                    Kind::Symlink => return Err(Fault::Symlink),
                    _ => return Err(Fault::NotDirectory),
                }
            }
            Ok(())
        })
        .await
    }

    pub(super) async fn stat(&self, path: &RelPath) -> Result<Option<Meta>, Fault> {
        let path = self.path(path)?;
        blocking(move || match fs::symlink_metadata(path) {
            Ok(found) => Ok(Some(meta(&found))),
            Err(error) if error.kind() == ErrorKind::NotFound => Ok(None),
            Err(error) => Err(fault(error)),
        })
        .await
    }

    pub(super) async fn open(&self, path: &RelPath, how: Open) -> Result<File, Fault> {
        let path = self.path(path)?;
        blocking(move || {
            let mut options = OpenOptions::new();
            options.read(true).write(how != Open::Read);
            if how == Open::New {
                options.create_new(true);
            } else {
                no_follow(&mut options);
            }
            let file = options.open(path).map_err(fault)?;
            Ok(File(Arc::new(Mutex::new(file))))
        })
        .await
    }

    pub(super) async fn rename_new(&self, from: &RelPath, to: &RelPath) -> Result<(), Fault> {
        let (from, to) = (self.path(from)?, self.path(to)?);
        blocking(move || {
            // The standard rename silently replaces. A second name does not.
            match fs::hard_link(&from, &to) {
                Ok(()) => {
                    let _ = fs::remove_file(&from);
                    return Ok(());
                }
                Err(error) if error.kind() == ErrorKind::AlreadyExists => {
                    return Err(Fault::Exists);
                }
                Err(_) => {}
            }
            // FAT has no links: reserve the name, then replace our own file.
            OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&to)
                .map_err(fault)?;
            fs::rename(&from, &to).map_err(|error| {
                let _ = fs::remove_file(&to);
                fault(error)
            })
        })
        .await
    }

    pub(super) async fn replace(&self, from: &RelPath, to: &RelPath) -> Result<(), Fault> {
        let (from, to) = (self.path(from)?, self.path(to)?);
        blocking(move || fs::rename(from, to).map_err(fault)).await
    }

    pub(super) async fn remove(&self, path: &RelPath) -> Result<(), Fault> {
        let path = self.path(path)?;
        blocking(move || match fs::remove_file(path) {
            Err(error) if error.kind() != ErrorKind::NotFound => Err(fault(error)),
            _ => Ok(()),
        })
        .await
    }

    pub(super) async fn mkdir(&self, path: &RelPath) -> Result<(), Fault> {
        if path.is_root() {
            return Err(Fault::BadName);
        }
        let full = self.path(path)?;
        blocking(move || fs::create_dir(full).map_err(fault)).await
    }

    pub(super) async fn touch(&self, path: &RelPath) -> Result<(), Fault> {
        if path.is_root() {
            return Err(Fault::BadName);
        }
        let full = self.path(path)?;
        blocking(move || {
            OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(full)
                .map(|_| ())
                .map_err(fault)
        })
        .await
    }

    pub(super) async fn rename_entry(&self, from: &RelPath, to: &RelPath) -> Result<(), Fault> {
        if from.is_root() || to.is_root() {
            return Err(Fault::BadName);
        }
        let (from_p, to_p) = (self.path(from)?, self.path(to)?);
        let same_parent = from.parent() == to.parent();
        let from_name = from.file_name().cloned();
        let to_name = to.file_name().cloned();
        blocking(move || {
            let src_md = fs::symlink_metadata(&from_p).map_err(fault)?;
            if fs::symlink_metadata(&to_p).is_ok() {
                #[cfg(windows)]
                if same_parent
                    && let (Some(f_raw), Some(t_raw)) = (from_name.as_ref(), to_name.as_ref())
                    && let (Ok(f_str), Ok(t_str)) = (
                        std::str::from_utf8(f_raw.as_bytes()),
                        std::str::from_utf8(t_raw.as_bytes()),
                    )
                    && f_str != t_str
                    && f_str.to_uppercase() == t_str.to_uppercase()
                    && let Some(parent) = to_p.parent()
                {
                    // On case-insensitive NTFS `foo.txt -> FOO.txt` refers to the same entry
                    // unless a case-sensitive directory already contains exact `FOO.txt`.
                    let has_exact_to = fs::read_dir(parent).ok().is_some_and(|rd| {
                        rd.flatten().any(|e| e.file_name().to_str() == Some(t_str))
                    });
                    if !has_exact_to {
                        return fs::rename(&from_p, &to_p).map_err(fault);
                    }
                }
                let _ = (same_parent, from_name, to_name);
                return Err(Fault::Exists);
            }
            let src_kind = meta(&src_md).kind;
            if src_kind == Kind::Regular {
                let readonly = src_md.permissions().readonly();
                if !readonly {
                    #[cfg(windows)]
                    {
                        // Refuse before hard-linking if another program holds the file without
                        // FILE_SHARE_DELETE, so we never leave a duplicate link behind.
                        use std::os::windows::fs::OpenOptionsExt;
                        const DELETE: u32 = 0x0001_0000;
                        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
                        OpenOptions::new()
                            .access_mode(DELETE)
                            .share_mode(7)
                            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
                            .open(&from_p)
                            .map_err(fault)?;
                    }
                    match fs::hard_link(&from_p, &to_p) {
                        Ok(()) => {
                            if let Err(err) = fs::remove_file(&from_p) {
                                let _ = fs::remove_file(&to_p);
                                return Err(fault(err));
                            }
                            return Ok(());
                        }
                        Err(err) if err.kind() == ErrorKind::AlreadyExists => {
                            return Err(Fault::Exists);
                        }
                        Err(_) => {}
                    }
                }
                // Read-only regular file on Windows or filesystem without hard links:
                // atomically reserve target with create_new, then replace our placeholder.
                OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .open(&to_p)
                    .map_err(fault)?;
                return fs::rename(&from_p, &to_p).map_err(|err| {
                    let _ = fs::remove_file(&to_p);
                    fault(err)
                });
            }
            // Directory, symlink/junction, or special entry: verify target still absent, then rename.
            if fs::symlink_metadata(&to_p).is_ok() {
                return Err(Fault::Exists);
            }
            fs::rename(&from_p, &to_p).map_err(fault)
        })
        .await
    }

    pub(super) async fn remove_empty_dir(&self, path: &RelPath) -> Result<(), Fault> {
        if path.is_root() {
            return Err(Fault::BadName);
        }
        let full = self.path(path)?;
        blocking(move || fs::remove_dir(full).map_err(fault)).await
    }

    pub(super) async fn remove_symlink(&self, path: &RelPath) -> Result<(), Fault> {
        if path.is_root() {
            return Err(Fault::BadName);
        }
        let full = self.path(path)?;
        blocking(move || {
            let md = fs::symlink_metadata(&full).map_err(fault)?;
            if !md.file_type().is_symlink() {
                return Err(Fault::Changed);
            }
            #[cfg(windows)]
            {
                use std::os::windows::fs::MetadataExt;
                const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;
                if md.file_attributes() & FILE_ATTRIBUTE_DIRECTORY != 0 {
                    return fs::remove_dir(&full).map_err(fault);
                }
            }
            fs::remove_file(&full).map_err(fault)
        })
        .await
    }

    pub(super) async fn remove_file_strict(&self, path: &RelPath) -> Result<(), Fault> {
        if path.is_root() {
            return Err(Fault::BadName);
        }
        let full = self.path(path)?;
        blocking(move || {
            let md = fs::symlink_metadata(&full).map_err(fault)?;
            if md.file_type().is_dir() || md.file_type().is_symlink() {
                return Err(Fault::Changed);
            }
            #[cfg(windows)]
            if md.permissions().readonly() {
                // Rust's std::fs::remove_file sets FILE_DISPOSITION_IGNORE_READONLY_ATTRIBUTE
                // on Windows 10+; respect explicit read-only protection instead of force-deleting.
                return Err(Fault::ReadOnly);
            }
            fs::remove_file(&full).map_err(fault)
        })
        .await
    }

    pub(super) async fn free(&self, dir: &RelPath) -> Option<u64> {
        let path = self.path(dir).ok()?;
        blocking(move || fs4::available_space(path).map_err(fault))
            .await
            .ok()
    }

    pub(super) async fn list(&self, dir: &RelPath) -> Result<Listing, Fault> {
        self.check_dir(dir).await?;
        let path = self.path(dir)?;
        blocking(move || {
            let entries = fs::read_dir(path).map_err(fault)?;
            Ok(Listing {
                entries: Some(entries),
                ahead: None,
            })
        })
        .await
    }
}

#[derive(Clone)]
pub(super) struct File(Arc<Mutex<fs::File>>);

impl File {
    pub(super) fn block(&self) -> u32 {
        BLOCK
    }

    async fn with<T: Send + 'static>(
        &self,
        work: impl FnOnce(&mut fs::File) -> io::Result<T> + Send + 'static,
    ) -> Result<T, Fault> {
        let file = self.0.clone();
        blocking(move || work(&mut held(&file)).map_err(fault)).await
    }

    pub(super) async fn read_at(&self, offset: u64, len: u32) -> Result<Vec<u8>, Fault> {
        self.with(move |file| {
            let mut bytes = Vec::with_capacity(len as usize);
            file.seek(SeekFrom::Start(offset))?;
            file.take(u64::from(len)).read_to_end(&mut bytes)?;
            Ok(bytes)
        })
        .await
    }

    pub(super) async fn write_at(&self, offset: u64, bytes: Vec<u8>) -> Result<(), Fault> {
        self.with(move |file| {
            file.seek(SeekFrom::Start(offset))?;
            file.write_all(&bytes)
        })
        .await
    }

    pub(super) async fn meta(&self) -> Result<Meta, Fault> {
        self.with(|file| file.metadata().map(|found| meta(&found)))
            .await
    }

    pub(super) async fn set_len(&self, len: u64) -> Result<(), Fault> {
        self.with(move |file| file.set_len(len)).await
    }

    pub(super) async fn sync(&self) -> Result<(), Fault> {
        self.with(|file| file.sync_all()).await
    }
}

pub(super) struct Listing {
    entries: Option<ReadDir>,
    ahead: Option<DirEntry>,
}

impl Listing {
    pub(super) async fn take(&mut self, count: usize) -> Result<(Vec<DirEntry>, bool), Fault> {
        let mut entries = self.entries.take().ok_or(Fault::Io)?;
        let mut page: Vec<_> = self.ahead.take().into_iter().collect();
        let (entries, mut page) = blocking(move || {
            while page.len() <= count {
                let Some(next) = entries.next() else { break };
                page.extend(next.ok().and_then(|next| describe(&next)));
            }
            Ok((entries, page))
        })
        .await?;
        self.entries = Some(entries);
        if page.len() > count {
            self.ahead = page.pop();
        }
        Ok((page, self.ahead.is_some()))
    }
}

/// Entries that cannot be described stay visible, only without details. Names
/// that are not valid Unicode cannot be addressed later and are left out.
fn describe(entry: &fs::DirEntry) -> Option<DirEntry> {
    let name = raw_name(&entry.file_name())?;
    let path = entry.path();
    // The directory index of NTFS may lag behind the file itself.
    let Ok(found) = fs::symlink_metadata(&path) else {
        return Some(DirEntry::unknown(name));
    };
    let meta = meta(&found);
    let target = (meta.kind == Kind::Symlink)
        .then(|| fs::read_link(&path).ok())
        .flatten()
        .map(|target| target.to_string_lossy().into_owned());
    Some(meta.entry(name, target))
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;

    #[test]
    fn names_with_a_special_meaning_on_windows_are_refused() {
        let push = |name: &[u8]| {
            let mut path = PathBuf::from("base");
            push_name(&mut path, &RawName::from_bytes(name.to_vec()).unwrap()).map(|()| path)
        };
        for good in ["a.txt", ".env", "имя", "console", "com10", "a b", "nul-1"] {
            assert_eq!(push(good.as_bytes()), Ok(Path::new("base").join(good)));
        }
        for bad in [
            "..\\up",
            "c:x",
            "file:stream",
            "a.",
            "a ",
            "NUL",
            "nul.txt",
            "Com1",
            "lpt9.log",
            "con .x",
            "a?",
            "a\nb",
            "com¹",
        ] {
            assert_eq!(push(bad.as_bytes()), Err(Fault::BadName), "{bad:?}");
        }
        assert_eq!(push(b"\xff"), Err(Fault::BadName));
        assert_eq!(push("я".repeat(256).as_bytes()), Err(Fault::BadName));
    }
}
