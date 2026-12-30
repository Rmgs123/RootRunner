//! SFTP version 3 as implemented by OpenSSH, with its optional extensions.
use std::{collections::VecDeque, sync::Arc, time::Duration};

use rootrunner_files::{DirEntry, RawName, RelPath};
use russh::{ChannelStream, client};
use russh_sftp::{
    client::{Config, RawSftpSession, error::Error, rawsession::Limits},
    extensions,
    protocol::{File as Item, FileAttributes, FileMode, OpenFlags, SftpHandle, StatusCode},
};
use tokio::time::sleep;

use super::{Fault, Kind, Meta, Open};
use crate::{Attempt, ssh::Owner};

/// An SFTP channel of one connection attempt. Clones share the channel. After
/// the connection is gone every operation fails with `Fault::Disconnected`.
#[derive(Clone)]
pub struct Sftp(Arc<Session>);

struct Session {
    raw: RawSftpSession,
    owner: Owner,
    attempt: Attempt,
    block: u32,
    posix_rename: bool,
    fsync: bool,
    statvfs: bool,
}

impl Sftp {
    pub(crate) async fn start(
        stream: ChannelStream<client::Msg>,
        attempt: Attempt,
        owner: Owner,
    ) -> Result<Self, Fault> {
        let config = Config {
            // Requests wait in line behind megabytes of data on a slow link.
            request_timeout_secs: 60,
            ..Config::default()
        };
        let mut raw = RawSftpSession::new_with_config(stream, config);
        let hello = raw.init().await.map_err(|_| Fault::Io)?;
        let has = |name: &str| hello.extensions.contains_key(name);
        // Every version 3 server handles 32 KiB of data in one request.
        let mut block = 32 * 1024;
        if has(extensions::LIMITS)
            && let Ok(limits) = raw.limits().await
        {
            let limits = Limits::from(limits);
            let len = |limit: Option<u64>| limit.unwrap_or(u64::from(block));
            let most = len(limits.read_len).min(len(limits.write_len));
            block = most.clamp(4 * 1024, 255 * 1024) as u32;
            raw.set_limits(limits);
        }
        Ok(Self(Arc::new(Session {
            owner,
            attempt,
            block,
            posix_rename: has(extensions::POSIX_RENAME),
            fsync: has(extensions::FSYNC),
            statvfs: has(extensions::STATVFS),
            raw,
        })))
    }

    pub fn attempt(&self) -> Attempt {
        self.0.attempt
    }

    /// Absolute path of the directory where the server starts, usually home.
    pub async fn home(&self) -> Result<String, Fault> {
        String::from_utf8(self.canonical(b".").await?).map_err(|_| Fault::BadName)
    }

    async fn canonical(&self, path: &[u8]) -> Result<Vec<u8>, Fault> {
        let mut name = self.0.check(self.0.raw.realpath(path).await).await?;
        let path = name.files.pop().ok_or(Fault::Io)?.filename.into_bytes();
        if path.first() != Some(&b'/') {
            return Err(Fault::Io);
        }
        Ok(path)
    }
}

impl Session {
    async fn check<T>(&self, result: Result<T, Error>) -> Result<T, Fault> {
        match result {
            Ok(value) => Ok(value),
            Err(error) => Err(self.fault(error).await),
        }
    }

    async fn fault(&self, error: Error) -> Fault {
        match error {
            Error::Status(status) => match status.status_code {
                StatusCode::NoSuchFile => Fault::Missing,
                StatusCode::PermissionDenied => Fault::Denied,
                StatusCode::OpUnsupported => Fault::Unsupported,
                _ => Fault::Io,
            },
            Error::Limited(_) => Fault::Io,
            _ => {
                // The channel ends slightly before the connection notices it.
                for _ in 0..20 {
                    if self.owner.is_gone() {
                        return Fault::Disconnected;
                    }
                    sleep(Duration::from_millis(50)).await;
                }
                Fault::NoReply
            }
        }
    }
}

fn is_status(error: &Error, code: StatusCode) -> bool {
    matches!(error, Error::Status(status) if status.status_code == code)
}

fn meta(attrs: &FileAttributes) -> Meta {
    let kind = attrs.permissions.map(FileMode::from_bits_truncate);
    Meta {
        kind: match kind {
            Some(FileMode::DIR) => Kind::Directory,
            Some(FileMode::REG) => Kind::Regular,
            Some(FileMode::LNK) => Kind::Symlink,
            _ => Kind::Other,
        },
        size: attrs.size.unwrap_or(0),
        modified: attrs.mtime.map(i64::from),
        nanos: None,
        mode: attrs.permissions.map(|mode| mode & 0o7777),
        owner: attrs.uid.zip(attrs.gid),
    }
}

/// A directory on the server with everything below it.
#[derive(Clone)]
pub(super) struct Tree {
    sftp: Sftp,
    base: Arc<[u8]>,
}

impl Tree {
    pub(super) async fn new(sftp: Sftp, path: &[u8]) -> Result<Self, Fault> {
        if path.first() != Some(&b'/') || path.contains(&0) {
            return Err(Fault::BadName);
        }
        let base = sftp.canonical(path).await?;
        let tree = Self {
            sftp,
            base: base.into(),
        };
        match tree.stat(&RelPath::root()).await?.map(|meta| meta.kind) {
            Some(Kind::Directory) => Ok(tree),
            Some(_) => Err(Fault::NotDirectory),
            None => Err(Fault::Missing),
        }
    }

    fn path(&self, path: &RelPath) -> Vec<u8> {
        let mut bytes = self.base.to_vec();
        for name in path.raw_components() {
            if bytes.last() != Some(&b'/') {
                bytes.push(b'/');
            }
            bytes.extend_from_slice(name);
        }
        bytes
    }

    fn session(&self) -> &Session {
        &self.sftp.0
    }

    pub(super) async fn check_dir(&self, dir: &RelPath) -> Result<(), Fault> {
        let path = self.path(dir);
        match self.sftp.canonical(&path).await {
            Ok(real) if real == path => Ok(()),
            Ok(_) => Err(Fault::Symlink),
            Err(Fault::Missing) => {
                // OpenSSH `realpath` returns NO_SUCH_FILE for dangling symlinks too.
                let mut cur = RelPath::root();
                for seg in dir.segments() {
                    cur = cur.join(seg.clone()).map_err(|_| Fault::BadName)?;
                    match self.stat(&cur).await? {
                        Some(Meta {
                            kind: Kind::Symlink,
                            ..
                        }) => return Err(Fault::Symlink),
                        Some(Meta {
                            kind: Kind::Directory,
                            ..
                        }) => {}
                        Some(_) => return Err(Fault::NotDirectory),
                        None => return Err(Fault::Missing),
                    }
                }
                Err(Fault::Missing)
            }
            Err(fault) => Err(fault),
        }
    }

    pub(super) async fn stat(&self, path: &RelPath) -> Result<Option<Meta>, Fault> {
        let session = self.session();
        match session
            .check(session.raw.lstat(self.path(path)).await)
            .await
        {
            Ok(found) => Ok(Some(meta(&found.attrs))),
            Err(Fault::Missing) => Ok(None),
            Err(fault) => Err(fault),
        }
    }

    pub(super) async fn open(&self, path: &RelPath, how: Open) -> Result<File, Fault> {
        let (flags, attrs) = match how {
            Open::Read => (OpenFlags::READ, FileAttributes::empty()),
            Open::Existing => (OpenFlags::READ | OpenFlags::WRITE, FileAttributes::empty()),
            Open::New => (
                OpenFlags::READ | OpenFlags::WRITE | OpenFlags::CREATE | OpenFlags::EXCLUDE,
                FileAttributes {
                    permissions: Some(0o600),
                    ..FileAttributes::empty()
                },
            ),
        };
        let session = self.session();
        let result = session.raw.open(self.path(path), flags, attrs).await;
        match session.check(result).await {
            Ok(opened) => Ok(File(Arc::new(Handle {
                sftp: self.sftp.clone(),
                raw: opened.handle,
            }))),
            Err(fault) => Err(self.taken(path, how == Open::New, fault).await),
        }
    }

    /// OpenSSH reports an existing name as an unspecified failure.
    async fn taken(&self, path: &RelPath, exclusive: bool, fault: Fault) -> Fault {
        if exclusive && fault == Fault::Io && matches!(self.stat(path).await, Ok(Some(_))) {
            return Fault::Exists;
        }
        fault
    }

    pub(super) async fn rename_new(&self, from: &RelPath, to: &RelPath) -> Result<(), Fault> {
        // The plain rename of version 3 never replaces an existing name.
        let session = self.session();
        let result = session.raw.rename(self.path(from), self.path(to)).await;
        match session.check(result).await {
            Ok(_) => Ok(()),
            Err(fault) => Err(self.taken(to, true, fault).await),
        }
    }

    pub(super) async fn replace(&self, from: &RelPath, to: &RelPath) -> Result<(), Fault> {
        let session = self.session();
        // Without the extension a replacement would first remove the old file.
        if !session.posix_rename {
            return Err(Fault::Unsupported);
        }
        let result = session
            .raw
            .posix_rename(self.path(from), self.path(to))
            .await;
        session.check(result).await.map(|_| ())
    }

    pub(super) async fn remove(&self, path: &RelPath) -> Result<(), Fault> {
        let session = self.session();
        match session
            .check(session.raw.remove(self.path(path)).await)
            .await
        {
            Ok(_) | Err(Fault::Missing) => Ok(()),
            Err(fault) => Err(fault),
        }
    }

    async fn is_full(&self, dir: &RelPath) -> bool {
        let session = self.session();
        if !session.statvfs {
            return false;
        }
        let Ok(stats) = session.raw.statvfs(self.path(dir)).await else {
            return false;
        };
        let no_blocks = stats.blocks_avail == 0;
        let no_inodes = stats.inodes > 0 && stats.inodes_avail == 0;
        no_blocks || no_inodes
    }

    async fn dir_has_entries(&self, dir: &RelPath) -> Result<bool, Fault> {
        let session = self.session();
        let opened = session
            .check(session.raw.opendir(self.path(dir)).await)
            .await?;
        let handle = Handle {
            sftp: self.sftp.clone(),
            raw: opened.handle,
        };
        loop {
            match session.raw.readdir(handle.raw.clone()).await {
                Ok(names) if names.files.is_empty() => return Ok(false),
                Ok(names) => {
                    if names
                        .files
                        .iter()
                        .any(|item| !matches!(item.filename.as_bytes(), b"." | b".."))
                    {
                        return Ok(true);
                    }
                }
                Err(error) if is_status(&error, StatusCode::Eof) => return Ok(false),
                Err(error) => return Err(session.fault(error).await),
            }
        }
    }

    pub(super) async fn mkdir(&self, path: &RelPath) -> Result<(), Fault> {
        if path.is_root() {
            return Err(Fault::BadName);
        }
        let session = self.session();
        // Empty attributes let OpenSSH apply 0777 & ~umask.
        let result = session
            .raw
            .mkdir(self.path(path), FileAttributes::empty())
            .await;
        match session.check(result).await {
            Ok(_) => Ok(()),
            Err(Fault::Io) => {
                if matches!(self.stat(path).await, Ok(Some(_))) {
                    return Err(Fault::Exists);
                }
                if let Some(dir) = path.parent()
                    && self.is_full(&dir).await
                {
                    return Err(Fault::NoSpace);
                }
                Err(Fault::Io)
            }
            Err(fault) => Err(fault),
        }
    }

    pub(super) async fn touch(&self, path: &RelPath) -> Result<(), Fault> {
        if path.is_root() {
            return Err(Fault::BadName);
        }
        let session = self.session();
        // Empty attributes let OpenSSH apply 0666 & ~umask (unlike private 0600 copy temp files).
        let flags = OpenFlags::WRITE | OpenFlags::CREATE | OpenFlags::EXCLUDE;
        let result = session
            .raw
            .open(self.path(path), flags, FileAttributes::empty())
            .await;
        match session.check(result).await {
            Ok(opened) => {
                let _ = session.raw.close(opened.handle).await;
                Ok(())
            }
            Err(Fault::Io) => {
                if matches!(self.stat(path).await, Ok(Some(_))) {
                    return Err(Fault::Exists);
                }
                if let Some(dir) = path.parent()
                    && self.is_full(&dir).await
                {
                    return Err(Fault::NoSpace);
                }
                Err(Fault::Io)
            }
            Err(fault) => Err(fault),
        }
    }

    pub(super) async fn rename_entry(&self, from: &RelPath, to: &RelPath) -> Result<(), Fault> {
        if from.is_root() || to.is_root() {
            return Err(Fault::BadName);
        }
        // Pre-check with lstat: OpenSSH v3 rename falls back to stat() for non-regular
        // sources and would otherwise overwrite a dangling symlink at `to`.
        let (src, dst) = tokio::join!(self.stat(from), self.stat(to));
        if src?.is_none() {
            return Err(Fault::Missing);
        }
        if dst?.is_some() {
            return Err(Fault::Exists);
        }
        let session = self.session();
        let result = session.raw.rename(self.path(from), self.path(to)).await;
        match session.check(result).await {
            Ok(_) => Ok(()),
            Err(Fault::Io) => {
                if matches!(self.stat(to).await, Ok(Some(_))) {
                    return Err(Fault::Exists);
                }
                if matches!(self.stat(from).await, Ok(None)) {
                    return Err(Fault::Missing);
                }
                if let Some(dir) = to.parent()
                    && self.is_full(&dir).await
                {
                    return Err(Fault::NoSpace);
                }
                Err(Fault::Io)
            }
            Err(fault) => Err(fault),
        }
    }

    pub(super) async fn remove_empty_dir(&self, path: &RelPath) -> Result<(), Fault> {
        if path.is_root() {
            return Err(Fault::BadName);
        }
        let session = self.session();
        match session
            .check(session.raw.rmdir(self.path(path)).await)
            .await
        {
            Ok(_) => Ok(()),
            Err(Fault::Io) => match self.dir_has_entries(path).await {
                Ok(true) => Err(Fault::NotEmpty),
                Ok(false) => match self.stat(path).await {
                    Ok(None) => Err(Fault::Missing),
                    Ok(Some(meta)) if meta.kind != Kind::Directory => Err(Fault::NotDirectory),
                    _ => Err(Fault::Io),
                },
                Err(Fault::Denied) => Err(Fault::Denied),
                Err(_) => Err(Fault::Io),
            },
            Err(fault) => Err(fault),
        }
    }

    pub(super) async fn remove_symlink(&self, path: &RelPath) -> Result<(), Fault> {
        self.remove_file_strict(path).await
    }

    pub(super) async fn remove_file_strict(&self, path: &RelPath) -> Result<(), Fault> {
        if path.is_root() {
            return Err(Fault::BadName);
        }
        let session = self.session();
        session
            .check(session.raw.remove(self.path(path)).await)
            .await
            .map(|_| ())
    }

    pub(super) async fn free(&self, dir: &RelPath) -> Option<u64> {
        let session = self.session();
        if !session.statvfs {
            return None;
        }
        let stats = session.raw.statvfs(self.path(dir)).await.ok()?;
        stats.blocks_avail.checked_mul(stats.fragment_size)
    }

    pub(super) async fn list(&self, dir: &RelPath) -> Result<Listing, Fault> {
        let session = self.session();
        let path = self.path(dir);
        let (checked, opened) = tokio::join!(self.check_dir(dir), session.raw.opendir(&path));
        let handle = opened.map(|opened| {
            Arc::new(Handle {
                sftp: self.sftp.clone(),
                raw: opened.handle,
            })
        });
        checked?;
        match handle {
            Ok(handle) => Ok(Listing {
                handle,
                path,
                ready: VecDeque::new(),
                done: false,
                parallel: 2,
            }),
            Err(error) => match session.fault(error).await {
                Fault::Io => match self.stat(dir).await? {
                    Some(meta) if meta.kind != Kind::Directory => Err(Fault::NotDirectory),
                    _ => Err(Fault::Io),
                },
                fault => Err(fault),
            },
        }
    }
}

struct Handle {
    sftp: Sftp,
    raw: SftpHandle,
}

impl Drop for Handle {
    fn drop(&mut self) {
        // The channel closes its handles anyway, so nothing depends on this.
        if let Ok(runtime) = tokio::runtime::Handle::try_current() {
            let (sftp, raw) = (self.sftp.clone(), std::mem::take(&mut self.raw));
            runtime.spawn(async move {
                let _ = sftp.0.raw.close(raw).await;
            });
        }
    }
}

#[derive(Clone)]
pub(super) struct File(Arc<Handle>);

impl File {
    fn session(&self) -> &Session {
        &self.0.sftp.0
    }

    pub(super) fn block(&self) -> u32 {
        self.session().block
    }

    pub(super) async fn read_at(&self, offset: u64, len: u32) -> Result<Vec<u8>, Fault> {
        let session = self.session();
        let mut bytes = Vec::new();
        while bytes.len() < len as usize {
            let rest = len - bytes.len() as u32;
            let at = offset + bytes.len() as u64;
            let part = match session.raw.read(self.0.raw.clone(), at, rest).await {
                Ok(part) => part.data,
                Err(error) if is_status(&error, StatusCode::Eof) => break,
                Err(error) => return Err(session.fault(error).await),
            };
            if part.is_empty() || part.len() > rest as usize {
                return Err(Fault::Io);
            }
            if bytes.is_empty() {
                bytes = part;
            } else {
                bytes.extend_from_slice(&part);
            }
        }
        Ok(bytes)
    }

    pub(super) async fn write_at(&self, offset: u64, bytes: Vec<u8>) -> Result<(), Fault> {
        let session = self.session();
        let result = match session.raw.write_nowait(&self.0.raw, offset, &bytes) {
            Ok(pending) => pending.await,
            Err(error) => Err(error),
        };
        session.check(result).await.map(|_| ())
    }

    pub(super) async fn meta(&self) -> Result<Meta, Fault> {
        let session = self.session();
        let result = session.raw.fstat(self.0.raw.clone()).await;
        session.check(result).await.map(|found| meta(&found.attrs))
    }

    async fn set(&self, attrs: FileAttributes) -> Result<(), Fault> {
        let session = self.session();
        let result = session.raw.fsetstat(self.0.raw.clone(), attrs).await;
        session.check(result).await.map(|_| ())
    }

    pub(super) async fn set_len(&self, len: u64) -> Result<(), Fault> {
        self.set(FileAttributes {
            size: Some(len),
            ..FileAttributes::empty()
        })
        .await
    }

    pub(super) async fn set_mode(&self, mode: u32, owner: Option<(u32, u32)>) -> Result<(), Fault> {
        if let Some((uid, gid)) = owner
            && self.meta().await?.owner != owner
        {
            self.set(FileAttributes {
                uid: Some(uid),
                gid: Some(gid),
                ..FileAttributes::empty()
            })
            .await?;
            // Do not enable group access until the server confirms the intended group.
            if self.meta().await?.owner != owner {
                return Err(Fault::Denied);
            }
        }
        self.set(FileAttributes {
            permissions: Some(mode & 0o777),
            ..FileAttributes::empty()
        })
        .await
    }

    pub(super) async fn sync(&self) -> Result<(), Fault> {
        let session = self.session();
        if !session.fsync {
            return Ok(());
        }
        let result = session.raw.fsync(self.0.raw.clone()).await;
        session.check(result).await.map(|_| ())
    }
}

pub(super) struct Listing {
    handle: Arc<Handle>,
    path: Vec<u8>,
    ready: VecDeque<Item>,
    done: bool,
    /// The server returns about a hundred names per request, one round trip
    /// each. Several requests travel together in a large directory.
    parallel: usize,
}

impl Listing {
    pub(super) async fn take(&mut self, count: usize) -> Result<(Vec<DirEntry>, bool), Fault> {
        // One more than asked tells whether another page exists.
        while !self.done && self.ready.len() <= count {
            self.fill().await?;
        }
        let page: Vec<_> = self.ready.drain(..count.min(self.ready.len())).collect();
        let mut entries = Vec::with_capacity(page.len());
        for group in page.chunks(64) {
            let mut targets = VecDeque::new();
            for item in group {
                if meta(&item.attrs).kind == Kind::Symlink {
                    let mut path = self.path.clone();
                    if path.last() != Some(&b'/') {
                        path.push(b'/');
                    }
                    path.extend_from_slice(item.filename.as_bytes());
                    let sftp = self.handle.sftp.clone();
                    targets.push_back(tokio::spawn(async move {
                        let mut name = sftp.0.raw.readlink(path).await.ok()?;
                        let target = name.files.pop()?.filename;
                        Some(target.to_string_lossy().into_owned())
                    }));
                }
            }
            for item in group {
                let meta = meta(&item.attrs);
                let target = match meta.kind {
                    Kind::Symlink => match targets.pop_front() {
                        Some(task) => task.await.ok().flatten(),
                        None => None,
                    },
                    _ => None,
                };
                let name = RawName::from_bytes(item.filename.as_bytes().to_vec());
                entries.push(meta.entry(name.map_err(|_| Fault::Io)?, target));
            }
        }
        Ok((entries, !self.ready.is_empty()))
    }

    async fn fill(&mut self) -> Result<(), Fault> {
        let batch: Vec<_> = (0..self.parallel)
            .map(|_| {
                let handle = self.handle.clone();
                tokio::spawn(async move { handle.sftp.0.raw.readdir(handle.raw.clone()).await })
            })
            .collect();
        self.parallel = (self.parallel * 2).min(16);
        for task in batch {
            match task.await.map_err(|_| Fault::Io)? {
                Ok(names) if names.files.is_empty() => self.done = true,
                // Neither "." and ".." nor a name with a slash is an entry.
                Ok(names) => {
                    self.ready.extend(names.files.into_iter().filter(|item| {
                        RawName::from_bytes(item.filename.as_bytes().to_vec()).is_ok()
                    }))
                }
                Err(error) if is_status(&error, StatusCode::Eof) => self.done = true,
                Err(error) => return Err(self.handle.sftp.0.fault(error).await),
            }
        }
        Ok(())
    }
}
