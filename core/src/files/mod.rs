//! Executes the requests of `rootrunner-files` on real files: over SFTP on a
//! server and with std::fs on this computer. No shell command is ever built.
//!
//! Remote names are bytes and may be hostile. SFTP version 3 has neither
//! O_NOFOLLOW nor inode numbers, so every operation first asks the server for
//! the canonical directory and refuses anything reached through a symlink. A
//! process with the same rights on that server can still win the race between
//! the check and the operation.

mod courier;
mod local;
mod pump;
mod sftp;

use std::{
    collections::{BTreeMap, HashMap},
    path::Path,
    sync::{
        Arc, Mutex, MutexGuard,
        atomic::{AtomicU64, Ordering},
    },
};

use rootrunner_files::{
    AdapterFailureKind, AttemptId, DestinationContext, DirEntry, DirErrorKind, EndpointLabels,
    EntryKind, ExistingDestEntry, FileVersion, HARD_MAX_PREVIEW_BYTES, PageCursor, PagePayload,
    PageRequest, PageResponse, PreviewErrorKind, PreviewPayload, PreviewRequest, PreviewResponse,
    ProfileId, ProjectId, RawName, RelPath, RootId,
};

pub use courier::Courier;
pub use sftp::Sftp;

/// Contains no path, name or server text.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum Fault {
    #[error("the connection is gone")]
    Disconnected,
    #[error("no such file or directory")]
    Missing,
    #[error("permission denied")]
    Denied,
    #[error("not a directory")]
    NotDirectory,
    #[error("not a regular file")]
    NotRegular,
    #[error("the path goes through a symbolic link")]
    Symlink,
    #[error("the name is already taken")]
    Exists,
    #[error("no space left")]
    NoSpace,
    #[error("this name cannot be used on this system")]
    BadName,
    #[error("the server does not support the operation")]
    Unsupported,
    /// The request may or may not have been executed.
    #[error("no reply to the request")]
    NoReply,
    #[error("directory is not empty")]
    NotEmpty,
    #[error("the file is in use")]
    Busy,
    #[error("the file is read-only")]
    ReadOnly,
    #[error("the entry changed before the operation")]
    Changed,
    #[error("input or output error")]
    Io,
}

/// Observable state of one entry on disk without following symbolic links.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EntryInfo {
    pub kind: EntryKind,
    pub version: Option<FileVersion>,
}

impl EntryInfo {
    fn from_meta(meta: &Meta) -> Self {
        match meta.kind {
            Kind::Directory => Self {
                kind: EntryKind::Directory,
                version: None,
            },
            Kind::Regular => Self {
                kind: EntryKind::RegularFile,
                version: Some(meta.version()),
            },
            Kind::Symlink => Self {
                kind: EntryKind::Symlink {
                    target_display: None,
                },
                version: None,
            },
            Kind::Other => Self {
                kind: EntryKind::Unknown,
                version: None,
            },
        }
    }
}

impl From<Fault> for AdapterFailureKind {
    fn from(fault: Fault) -> Self {
        match fault {
            Fault::Disconnected => Self::Disconnected,
            Fault::Denied | Fault::BadName | Fault::Unsupported | Fault::ReadOnly => {
                Self::PermissionDenied
            }
            Fault::NotDirectory | Fault::NotRegular | Fault::Symlink => Self::NotRegularFile,
            Fault::Exists => Self::DestinationVersionMismatch,
            Fault::NoSpace => Self::OutOfSpace,
            Fault::Missing
            | Fault::NoReply
            | Fault::NotEmpty
            | Fault::Busy
            | Fault::Changed
            | Fault::Io => Self::IoError,
        }
    }
}

/// The same process-wide identity in the vocabulary of `rootrunner-files`.
impl From<crate::Attempt> for AttemptId {
    fn from(attempt: crate::Attempt) -> Self {
        Self::new(ProfileId(attempt.profile().0), attempt.serial())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    Directory,
    Regular,
    Symlink,
    Other,
}

/// What can be observed about a file without reading it.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Meta {
    kind: Kind,
    size: u64,
    modified: Option<i64>,
    nanos: Option<u32>,
    /// Permission bits, only on servers.
    mode: Option<u32>,
    owner: Option<(u32, u32)>,
}

impl Meta {
    fn version(&self) -> FileVersion {
        let version = FileVersion::new(self.size, self.modified);
        match self.nanos {
            Some(nanos) => version.with_nanos(nanos),
            None => version,
        }
    }

    fn entry(&self, name: RawName, target: Option<String>) -> DirEntry {
        match self.kind {
            Kind::Directory => DirEntry::directory(name, self.modified),
            Kind::Symlink => DirEntry::symlink(name, target),
            Kind::Other => DirEntry::unknown(name),
            Kind::Regular => {
                let mut entry = DirEntry::regular_file(name, Some(self.size), self.modified);
                entry.modified_nanos = self.nanos;
                entry
            }
        }
    }

    fn regular(self) -> Result<Self, Fault> {
        match self.kind {
            Kind::Regular => Ok(self),
            Kind::Symlink => Err(Fault::Symlink),
            _ => Err(Fault::NotRegular),
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Open {
    Read,
    /// Read and write a file that must already exist.
    Existing,
    /// Read and write a file that must not exist yet.
    New,
}

/// One root on one machine. All paths below it are relative and checked.
#[derive(Clone)]
enum Root {
    Remote(sftp::Tree),
    Local(local::Tree),
}

/// An open regular file. Clones share the handle.
#[derive(Clone)]
enum OpenFile {
    Remote(sftp::File),
    Local(local::File),
}

macro_rules! either {
    ($type:ident, $self:expr, $inner:ident => $call:expr) => {
        match $self {
            $type::Remote($inner) => $call,
            $type::Local($inner) => $call,
        }
    };
}

impl Root {
    /// Fails if any component below the root is not a plain directory.
    async fn check_dir(&self, dir: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.check_dir(dir).await)
    }

    async fn stat(&self, path: &RelPath) -> Result<Option<Meta>, Fault> {
        either!(Root, self, tree => tree.stat(path).await)
    }

    /// Opens a regular file whose directory has been checked.
    async fn open(&self, path: &RelPath, how: Open) -> Result<OpenFile, Fault> {
        Ok(match self {
            Self::Remote(tree) => OpenFile::Remote(tree.open(path, how).await?),
            Self::Local(tree) => OpenFile::Local(tree.open(path, how).await?),
        })
    }

    /// Atomic, fails with `Exists` instead of replacing anything.
    async fn rename_new(&self, from: &RelPath, to: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.rename_new(from, to).await)
    }

    async fn replace(&self, from: &RelPath, to: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.replace(from, to).await)
    }

    async fn remove(&self, path: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.remove(path).await)
    }

    async fn mkdir(&self, path: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.mkdir(path).await)
    }

    async fn touch(&self, path: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.touch(path).await)
    }

    async fn rename_entry(&self, from: &RelPath, to: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.rename_entry(from, to).await)
    }

    async fn remove_empty_dir(&self, path: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.remove_empty_dir(path).await)
    }

    async fn remove_symlink(&self, path: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.remove_symlink(path).await)
    }

    async fn remove_file_strict(&self, path: &RelPath) -> Result<(), Fault> {
        either!(Root, self, tree => tree.remove_file_strict(path).await)
    }

    async fn free(&self, dir: &RelPath) -> Option<u64> {
        either!(Root, self, tree => tree.free(dir).await)
    }

    async fn list(&self, dir: &RelPath) -> Result<Listing, Fault> {
        Ok(match self {
            Self::Remote(tree) => Listing::Remote(tree.list(dir).await?),
            Self::Local(tree) => Listing::Local(Box::new(tree.list(dir).await?)),
        })
    }

    /// Checks the directory, the kind of the file and that the opened file is
    /// the one that was checked.
    async fn open_checked(&self, path: &RelPath, how: Open) -> Result<(OpenFile, Meta), Fault> {
        let dir = path.parent().ok_or(Fault::NotRegular)?;
        let (checked, seen) = tokio::join!(self.check_dir(&dir), self.stat(path));
        checked?;
        // A FIFO must not even be opened: the server would wait for its writer.
        let seen = seen?.ok_or(Fault::Missing)?.regular()?;
        let file = self.open(path, how).await?;
        let meta = file.meta().await?;
        if meta.kind != Kind::Regular || (meta.size, meta.modified) != (seen.size, seen.modified) {
            return Err(Fault::Io);
        }
        Ok((file, meta))
    }
}

impl OpenFile {
    /// Fewer bytes than asked only at the end of the file.
    async fn read_at(&self, offset: u64, len: u32) -> Result<Vec<u8>, Fault> {
        either!(OpenFile, self, file => file.read_at(offset, len).await)
    }

    async fn write_at(&self, offset: u64, bytes: Vec<u8>) -> Result<(), Fault> {
        either!(OpenFile, self, file => file.write_at(offset, bytes).await)
    }

    async fn meta(&self) -> Result<Meta, Fault> {
        either!(OpenFile, self, file => file.meta().await)
    }

    async fn set_len(&self, len: u64) -> Result<(), Fault> {
        either!(OpenFile, self, file => file.set_len(len).await)
    }

    async fn sync(&self) -> Result<(), Fault> {
        either!(OpenFile, self, file => file.sync().await)
    }

    /// Only meaningful on servers. This computer applies its own rules.
    async fn set_mode(&self, mode: u32, owner: Option<(u32, u32)>) -> Result<(), Fault> {
        match self {
            Self::Remote(file) => file.set_mode(mode, owner).await,
            Self::Local(_) => Ok(()),
        }
    }

    fn block(&self) -> u32 {
        either!(OpenFile, self, file => file.block())
    }

    fn is_remote(&self) -> bool {
        matches!(self, Self::Remote(_))
    }
}

enum Listing {
    Remote(sftp::Listing),
    Local(Box<local::Listing>),
}

impl Listing {
    /// Up to `count` entries and whether more may follow.
    async fn take(&mut self, count: usize) -> Result<(Vec<DirEntry>, bool), Fault> {
        either!(Listing, self, list => list.take(count).await)
    }
}

fn held<T>(lock: &Mutex<T>) -> MutexGuard<'_, T> {
    lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Files of one machine within one connection attempt. Clones are cheap and
/// share the roots.
#[derive(Clone)]
pub struct Store(Arc<Shared>);

struct Shared {
    attempt: AttemptId,
    sftp: Option<Sftp>,
    roots: Mutex<HashMap<RootId, Root>>,
    /// Directories that are still being paged through, by our own cursor.
    open: Mutex<BTreeMap<u64, Paging>>,
    next: AtomicU64,
}

struct Paging {
    listing: Listing,
    root: RootId,
    path: RelPath,
    page: u32,
}

/// Abandoned listings are closed when more than this many are open.
const MAX_LISTINGS: usize = 16;

impl Store {
    /// The server behind `sftp`. Requests must carry `AttemptId::from` of the
    /// attempt that opened it.
    pub fn remote(sftp: Sftp) -> Self {
        Self::new(sftp.attempt().into(), Some(sftp))
    }

    /// This computer. The caller picks a profile number that no server has.
    pub fn local(attempt: AttemptId) -> Self {
        Self::new(attempt, None)
    }

    fn new(attempt: AttemptId, sftp: Option<Sftp>) -> Self {
        Self(Arc::new(Shared {
            attempt,
            sftp,
            roots: Mutex::default(),
            open: Mutex::default(),
            next: AtomicU64::new(1),
        }))
    }

    pub fn attempt(&self) -> AttemptId {
        self.0.attempt
    }

    /// Binds a root to an existing directory: an absolute server path, or a
    /// folder or drive of this computer. The directory itself may be a symlink,
    /// it is resolved here once. Nothing below it may leave through symlinks.
    pub async fn add_root(&self, id: RootId, path: &str) -> Result<(), Fault> {
        let root = match &self.0.sftp {
            Some(sftp) => Root::Remote(sftp::Tree::new(sftp.clone(), path.as_bytes()).await?),
            None => Root::Local(local::Tree::new(Path::new(path)).await?),
        };
        held(&self.0.roots).insert(id, root);
        Ok(())
    }

    fn root(&self, attempt: AttemptId, id: &RootId) -> Result<Root, Fault> {
        if attempt != self.0.attempt {
            return Err(Fault::Disconnected);
        }
        held(&self.0.roots).get(id).cloned().ok_or(Fault::Missing)
    }

    /// One page of a directory. Later pages continue the listing named by the
    /// cursor, in the order the machine returns entries.
    pub async fn page(&self, request: &PageRequest) -> PageResponse {
        let payload = match self.read_page(request).await {
            Ok(payload) => payload,
            Err(Fault::Denied) => PagePayload::PermissionDenied {
                message: Fault::Denied.to_string(),
            },
            Err(fault) => PagePayload::Error {
                kind: match fault {
                    Fault::Missing => DirErrorKind::NotFound,
                    Fault::NotDirectory | Fault::Symlink => DirErrorKind::NotADirectory,
                    Fault::Disconnected => DirErrorKind::Disconnected,
                    // The listing was closed or this page was already read.
                    Fault::Unsupported => DirErrorKind::SequenceGap,
                    _ => DirErrorKind::IoError,
                },
                message: fault.to_string(),
            },
        };
        PageResponse {
            request_id: request.request_id,
            open_dir_id: request.open_dir_id,
            attempt: request.attempt,
            page_index: request.page_index,
            payload,
        }
    }

    async fn read_page(&self, request: &PageRequest) -> Result<PagePayload, Fault> {
        let root = self.root(request.attempt, &request.root)?;
        let (id, mut paging) = match &request.cursor {
            None if request.page_index == 0 => {
                let paging = Paging {
                    listing: root.list(&request.path).await?,
                    root: request.root.clone(),
                    path: request.path.clone(),
                    page: 0,
                };
                (self.0.next.fetch_add(1, Ordering::Relaxed), paging)
            }
            None => return Err(Fault::Unsupported),
            Some(cursor) => {
                let id = cursor.0.parse().map_err(|_| Fault::Unsupported)?;
                let paging = held(&self.0.open).remove(&id).ok_or(Fault::Unsupported)?;
                if paging.page != request.page_index
                    || paging.root != request.root
                    || paging.path != request.path
                {
                    return Err(Fault::Unsupported);
                }
                (id, paging)
            }
        };
        let count = request.page_size.clamp(1, 10_000) as usize;
        let (entries, has_more) = paging.listing.take(count).await?;
        if has_more {
            paging.page += 1;
            let mut open = held(&self.0.open);
            open.insert(id, paging);
            while open.len() > MAX_LISTINGS {
                open.pop_first();
            }
        }
        Ok(PagePayload::Page {
            total_hint: (!has_more && request.page_index == 0).then_some(entries.len()),
            entries,
            has_more,
            next_cursor: has_more.then(|| PageCursor(id.to_string())),
        })
    }

    pub async fn preview(&self, request: &PreviewRequest) -> PreviewResponse {
        let payload =
            self.read_preview(request)
                .await
                .unwrap_or_else(|fault| PreviewPayload::Error {
                    kind: match fault {
                        Fault::Missing => PreviewErrorKind::NotFound,
                        Fault::Denied => PreviewErrorKind::PermissionDenied,
                        Fault::NotDirectory | Fault::NotRegular => PreviewErrorKind::NotRegularFile,
                        Fault::Symlink => PreviewErrorKind::SymlinkDisplayOnly,
                        Fault::Disconnected => PreviewErrorKind::Disconnected,
                        _ => PreviewErrorKind::IoError,
                    },
                    message: fault.to_string(),
                });
        PreviewResponse {
            request_id: request.request_id,
            attempt: request.attempt,
            path: request.path.clone(),
            payload,
        }
    }

    async fn read_preview(&self, request: &PreviewRequest) -> Result<PreviewPayload, Fault> {
        let root = self.root(request.attempt, &request.root)?;
        let (file, meta) = root.open_checked(&request.path, Open::Read).await?;
        let max = request.max_bytes.min(HARD_MAX_PREVIEW_BYTES);
        // One byte more tells a complete file from a cut one. The size alone
        // does not: files in /proc have content and size 0.
        let mut bytes = Vec::new();
        pump::read_through(&file, 0, max as u64 + 1, |part| {
            bytes.extend_from_slice(part);
        })
        .await?;
        let truncated_by_source = bytes.len() > max;
        bytes.truncate(max);
        let total_size = match (truncated_by_source, meta.size) {
            (true, size) if size <= max as u64 => None,
            (true, size) => Some(size),
            (false, _) => Some(bytes.len() as u64),
        };
        Ok(PreviewPayload::Data {
            bytes,
            total_size,
            truncated_by_source,
        })
    }

    /// Space available to this user, `None` if the server does not tell.
    pub async fn free_bytes(&self, root: &RootId, dir: &RelPath) -> Option<u64> {
        let root = self.root(self.0.attempt, root).ok()?;
        root.check_dir(dir).await.ok()?;
        root.free(dir).await
    }

    /// Everything a `TransferPlan` has to know about the target directory. Only
    /// `names` are looked up. A name that this system cannot store is reported
    /// as blocked, so that the plan asks for another one.
    pub async fn destination(
        &self,
        project: ProjectId,
        root: RootId,
        dir: RelPath,
        labels: EndpointLabels,
        names: &[RawName],
    ) -> Result<DestinationContext, Fault> {
        let place = self.root(self.0.attempt, &root)?;
        let (checked, free, kind) =
            tokio::join!(place.check_dir(&dir), place.free(&dir), place.stat(&dir));
        checked?;
        if kind?.ok_or(Fault::Missing)?.kind != Kind::Directory {
            return Err(Fault::NotDirectory);
        }
        let mut existing = BTreeMap::new();
        for group in names.chunks(64) {
            let mut tasks = Vec::with_capacity(group.len());
            for name in group {
                let path = dir.join(name.clone()).map_err(|_| Fault::BadName)?;
                let place = place.clone();
                tasks.push(tokio::spawn(async move { place.stat(&path).await }));
            }
            for (name, task) in group.iter().zip(tasks) {
                let entry = match task.await.map_err(|_| Fault::Io)? {
                    Ok(None) => continue,
                    Ok(Some(meta)) if meta.kind == Kind::Regular => {
                        ExistingDestEntry::regular_file(name.clone(), meta.version())
                    }
                    Ok(Some(meta)) => ExistingDestEntry::non_file(
                        name.clone(),
                        meta.entry(name.clone(), None).kind,
                    ),
                    Err(Fault::BadName) => {
                        ExistingDestEntry::non_file(name.clone(), EntryKind::Unknown)
                    }
                    Err(fault) => return Err(fault),
                };
                existing.insert(name.clone(), entry);
            }
        }
        Ok(DestinationContext::new(
            self.0.attempt,
            project,
            root,
            dir,
            labels,
            free,
            existing,
        ))
    }

    /// Inspects one entry without following symbolic links (refuses symlinked parent directories).
    pub async fn stat_entry(
        &self,
        root: &RootId,
        dir: &RelPath,
        name: &RawName,
    ) -> Result<Option<EntryInfo>, Fault> {
        let place = self.root(self.0.attempt, root)?;
        place.check_dir(dir).await?;
        let path = dir.join(name.clone()).map_err(|_| Fault::BadName)?;
        Ok(place.stat(&path).await?.map(|m| EntryInfo::from_meta(&m)))
    }

    /// Creates a new directory with the account's normal umask. Never overwrites an existing entry.
    pub async fn mkdir(&self, root: &RootId, dir: &RelPath, name: &RawName) -> Result<(), Fault> {
        let place = self.root(self.0.attempt, root)?;
        place.check_dir(dir).await?;
        let path = dir.join(name.clone()).map_err(|_| Fault::BadName)?;
        place.mkdir(&path).await
    }

    /// Creates a new empty regular file with the account's normal umask. Never overwrites anything.
    pub async fn touch(&self, root: &RootId, dir: &RelPath, name: &RawName) -> Result<(), Fault> {
        let place = self.root(self.0.attempt, root)?;
        place.check_dir(dir).await?;
        let path = dir.join(name.clone()).map_err(|_| Fault::BadName)?;
        place.touch(&path).await
    }

    /// Renames a file, directory, or symbolic link within `dir` without replacing any existing entry
    /// and without following symbolic links.
    pub async fn rename_entry(
        &self,
        root: &RootId,
        dir: &RelPath,
        from_name: &RawName,
        to_name: &RawName,
    ) -> Result<(), Fault> {
        if from_name == to_name {
            return Err(Fault::Exists);
        }
        let place = self.root(self.0.attempt, root)?;
        place.check_dir(dir).await?;
        let from = dir.join(from_name.clone()).map_err(|_| Fault::BadName)?;
        let to = dir.join(to_name.clone()).map_err(|_| Fault::BadName)?;
        place.rename_entry(&from, &to).await
    }

    /// Removes one entry after confirming its kind and (for regular files) version still match the
    /// snapshot taken at confirmation time. Directories are only removed when empty; symlinks are
    /// unlinked directly without following them.
    pub async fn remove_entry(
        &self,
        root: &RootId,
        dir: &RelPath,
        name: &RawName,
        expected_kind: &EntryKind,
        expected_version: Option<&FileVersion>,
    ) -> Result<(), Fault> {
        let place = self.root(self.0.attempt, root)?;
        place.check_dir(dir).await?;
        let path = dir.join(name.clone()).map_err(|_| Fault::BadName)?;
        let meta = place.stat(&path).await?.ok_or(Fault::Missing)?;
        let kind_matches = matches!(
            (meta.kind, expected_kind),
            (Kind::Directory, EntryKind::Directory)
                | (Kind::Regular, EntryKind::RegularFile)
                | (Kind::Symlink, EntryKind::Symlink { .. })
                | (Kind::Other, EntryKind::Unknown)
        );
        if !kind_matches {
            return Err(Fault::Changed);
        }
        if meta.kind == Kind::Regular
            && let Some(expected) = expected_version
            && !expected.matches(&meta.version())
        {
            return Err(Fault::Changed);
        }
        match meta.kind {
            Kind::Directory => place.remove_empty_dir(&path).await,
            Kind::Symlink => place.remove_symlink(&path).await,
            Kind::Regular | Kind::Other => place.remove_file_strict(&path).await,
        }
    }
}
