use std::collections::{BTreeMap, HashMap};

use crate::browser::{DirEntry, DirErrorKind, PageCursor, PagePayload, PageRequest, PageResponse};
use crate::ids::{AttemptId, ContentDigest, EntryKind, FileVersion, JobId, ProfileId, RootId};
use crate::path::{RawName, RelPath};
use crate::plan::ExistingDestEntry;
use crate::preview::{PreviewErrorKind, PreviewPayload, PreviewRequest, PreviewResponse};
use crate::transfer::{
    AdapterCommand, AdapterEvent, AdapterEventKind, AdapterFailureKind, ReconcileReport,
    ResumeInspection, TransferQueue, TransferSide,
};

/// How a simulated lost commit reply behaves on the destination server.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CommitDropMode {
    /// Server completed the rename to final path, then the confirmation packet was lost.
    CommittedThenReplyLost,
    /// Network dropped before rename executed; temp file remains intact and final is untouched.
    DroppedBeforeCommit,
}

#[derive(Clone)]
enum MemoryNode {
    Dir {
        modified_unix_secs: Option<i64>,
        readable: bool,
        writable: bool,
    },
    File {
        bytes: Vec<u8>,
        modified_unix_secs: Option<i64>,
        version_tag: Option<String>,
        readable: bool,
    },
    Symlink {
        target_display: String,
    },
    Unknown,
}

struct MemoryRoot {
    nodes: BTreeMap<RelPath, MemoryNode>,
    free_bytes: Option<u64>,
    resume_supported: bool,
    writable: bool,
}

impl MemoryRoot {
    fn new(free_bytes: Option<u64>) -> Self {
        let mut nodes = BTreeMap::new();
        nodes.insert(
            RelPath::root(),
            MemoryNode::Dir {
                modified_unix_secs: Some(1_700_000_000),
                readable: true,
                writable: true,
            },
        );
        Self {
            nodes,
            free_bytes,
            resume_supported: true,
            writable: true,
        }
    }
}

struct MemoryServer {
    attempt: AttemptId,
    connected: bool,
    roots: HashMap<RootId, MemoryRoot>,
}

/// Deterministic in-memory multi-server adapter for tests, demos, and benchmarks.
///
/// Accepts a caller-supplied standard digest function (for example `sha2::Sha256`)
/// so the core library never implements its own cryptographic or checksum algorithm.
pub struct MemoryCluster {
    hash_fn: fn(&[u8]) -> ContentDigest,
    servers: HashMap<ProfileId, MemoryServer>,
    next_serial: u64,
    commit_drop_once: HashMap<JobId, CommitDropMode>,
    chunk_fault_once: HashMap<JobId, (TransferSide, AdapterFailureKind)>,
}

impl MemoryCluster {
    pub fn new(hash_fn: fn(&[u8]) -> ContentDigest) -> Self {
        Self {
            hash_fn,
            servers: HashMap::new(),
            next_serial: 1,
            commit_drop_once: HashMap::new(),
            chunk_fault_once: HashMap::new(),
        }
    }

    pub fn add_server(&mut self, profile: ProfileId) -> AttemptId {
        let attempt = AttemptId::new(profile, self.next_serial);
        self.next_serial += 1;
        self.servers.insert(
            profile,
            MemoryServer {
                attempt,
                connected: true,
                roots: HashMap::new(),
            },
        );
        attempt
    }

    pub fn current_attempt(&self, profile: ProfileId) -> Option<AttemptId> {
        self.servers.get(&profile).map(|s| s.attempt)
    }

    pub fn disconnect(&mut self, profile: ProfileId) -> Option<AttemptId> {
        let srv = self.servers.get_mut(&profile)?;
        srv.connected = false;
        Some(srv.attempt)
    }

    pub fn reconnect(&mut self, profile: ProfileId) -> Option<AttemptId> {
        let srv = self.servers.get_mut(&profile)?;
        let new_attempt = AttemptId::new(profile, self.next_serial);
        self.next_serial += 1;
        srv.attempt = new_attempt;
        srv.connected = true;
        Some(new_attempt)
    }

    pub fn add_root(&mut self, profile: ProfileId, root_id: RootId, free_bytes: Option<u64>) {
        if let Some(srv) = self.servers.get_mut(&profile) {
            srv.roots.insert(root_id, MemoryRoot::new(free_bytes));
        }
    }

    pub fn set_root_free_bytes(
        &mut self,
        profile: ProfileId,
        root_id: &RootId,
        free_bytes: Option<u64>,
    ) {
        if let Some(root) = self.root_mut(profile, root_id) {
            root.free_bytes = free_bytes;
        }
    }

    pub fn set_root_resume_supported(
        &mut self,
        profile: ProfileId,
        root_id: &RootId,
        supported: bool,
    ) {
        if let Some(root) = self.root_mut(profile, root_id) {
            root.resume_supported = supported;
        }
    }

    pub fn set_root_writable(&mut self, profile: ProfileId, root_id: &RootId, writable: bool) {
        if let Some(root) = self.root_mut(profile, root_id) {
            root.writable = writable;
        }
    }

    pub fn put_dir(
        &mut self,
        profile: ProfileId,
        root_id: &RootId,
        path: RelPath,
        modified_unix_secs: Option<i64>,
        readable: bool,
    ) {
        if let Some(root) = self.root_mut(profile, root_id) {
            ensure_parent_dirs(root, &path);
            root.nodes.insert(
                path,
                MemoryNode::Dir {
                    modified_unix_secs,
                    readable,
                    writable: true,
                },
            );
        }
    }

    pub fn put_file(
        &mut self,
        profile: ProfileId,
        root_id: &RootId,
        path: RelPath,
        bytes: Vec<u8>,
        modified_unix_secs: Option<i64>,
        version_tag: Option<String>,
    ) {
        if let Some(root) = self.root_mut(profile, root_id) {
            ensure_parent_dirs(root, &path);
            root.nodes.insert(
                path,
                MemoryNode::File {
                    bytes,
                    modified_unix_secs,
                    version_tag,
                    readable: true,
                },
            );
        }
    }

    pub fn set_dir_writable(
        &mut self,
        profile: ProfileId,
        root_id: &RootId,
        path: &RelPath,
        writable: bool,
    ) {
        if let Some(root) = self.root_mut(profile, root_id)
            && let Some(MemoryNode::Dir { writable: w, .. }) = root.nodes.get_mut(path)
        {
            *w = writable;
        }
    }

    pub fn set_file_readable(
        &mut self,
        profile: ProfileId,
        root_id: &RootId,
        path: &RelPath,
        readable: bool,
    ) {
        if let Some(root) = self.root_mut(profile, root_id)
            && let Some(MemoryNode::File { readable: r, .. }) = root.nodes.get_mut(path)
        {
            *r = readable;
        }
    }

    pub fn put_symlink(
        &mut self,
        profile: ProfileId,
        root_id: &RootId,
        path: RelPath,
        target_display: impl Into<String>,
    ) {
        if let Some(root) = self.root_mut(profile, root_id) {
            ensure_parent_dirs(root, &path);
            root.nodes.insert(
                path,
                MemoryNode::Symlink {
                    target_display: target_display.into(),
                },
            );
        }
    }

    pub fn put_unknown(&mut self, profile: ProfileId, root_id: &RootId, path: RelPath) {
        if let Some(root) = self.root_mut(profile, root_id) {
            ensure_parent_dirs(root, &path);
            root.nodes.insert(path, MemoryNode::Unknown);
        }
    }

    pub fn remove_node(&mut self, profile: ProfileId, root_id: &RootId, path: &RelPath) {
        if let Some(root) = self.root_mut(profile, root_id) {
            root.nodes.remove(path);
        }
    }

    pub fn read_file_bytes(
        &self,
        profile: ProfileId,
        root_id: &RootId,
        path: &RelPath,
    ) -> Option<&[u8]> {
        match self.root(profile, root_id)?.nodes.get(path)? {
            MemoryNode::File { bytes, .. } => Some(bytes.as_slice()),
            _ => None,
        }
    }

    pub fn file_version(
        &self,
        profile: ProfileId,
        root_id: &RootId,
        path: &RelPath,
    ) -> Option<FileVersion> {
        let MemoryNode::File {
            bytes,
            modified_unix_secs,
            version_tag,
            ..
        } = self.root(profile, root_id)?.nodes.get(path)?
        else {
            return None;
        };
        let mut ver = FileVersion::new(bytes.len() as u64, *modified_unix_secs);
        if let Some(tag) = version_tag {
            ver = ver.with_tag(tag.clone());
        }
        Some(ver)
    }

    pub fn free_bytes(&self, profile: ProfileId, root_id: &RootId) -> Option<u64> {
        self.root(profile, root_id).and_then(|r| r.free_bytes)
    }

    pub fn existing_entries_in(
        &self,
        profile: ProfileId,
        root_id: &RootId,
        dir: &RelPath,
    ) -> BTreeMap<RawName, ExistingDestEntry> {
        let mut out = BTreeMap::new();
        let Some(root) = self.root(profile, root_id) else {
            return out;
        };
        for (path, node) in &root.nodes {
            if path.parent().as_ref() != Some(dir) {
                continue;
            }
            let Some(name) = path.file_name() else {
                continue;
            };
            let entry = match node {
                MemoryNode::File {
                    bytes,
                    modified_unix_secs,
                    version_tag,
                    ..
                } => {
                    let mut ver = FileVersion::new(bytes.len() as u64, *modified_unix_secs);
                    if let Some(tag) = version_tag {
                        ver = ver.with_tag(tag.clone());
                    }
                    ExistingDestEntry::regular_file(name.clone(), ver)
                }
                MemoryNode::Dir { .. } => {
                    ExistingDestEntry::non_file(name.clone(), EntryKind::Directory)
                }
                MemoryNode::Symlink { target_display } => ExistingDestEntry::non_file(
                    name.clone(),
                    EntryKind::Symlink {
                        target_display: Some(target_display.clone()),
                    },
                ),
                MemoryNode::Unknown => {
                    ExistingDestEntry::non_file(name.clone(), EntryKind::Unknown)
                }
            };
            out.insert(name.clone(), entry);
        }
        out
    }

    pub fn inject_commit_reply_loss(&mut self, job_id: JobId, mode: CommitDropMode) {
        self.commit_drop_once.insert(job_id, mode);
    }

    pub fn inject_next_chunk_fault(
        &mut self,
        job_id: JobId,
        side: TransferSide,
        reason: AdapterFailureKind,
    ) {
        self.chunk_fault_once.insert(job_id, (side, reason));
    }

    /// Executes one paginated directory listing request against the simulated server.
    pub fn execute_page_request(&self, req: &PageRequest) -> PageResponse {
        let Some(srv) = self.servers.get(&req.attempt.profile()) else {
            return error_page(req, DirErrorKind::NotFound, "unknown server profile");
        };
        if !srv.connected || srv.attempt != req.attempt {
            return error_page(
                req,
                DirErrorKind::Disconnected,
                "connection attempt not active",
            );
        }
        let Some(root) = srv.roots.get(&req.root) else {
            return error_page(req, DirErrorKind::NotFound, "configured root not found");
        };
        match root.nodes.get(&req.path) {
            None => return error_page(req, DirErrorKind::NotFound, "directory not found"),
            Some(MemoryNode::Dir {
                readable: false, ..
            }) => {
                return PageResponse {
                    request_id: req.request_id,
                    open_dir_id: req.open_dir_id,
                    attempt: req.attempt,
                    page_index: req.page_index,
                    payload: PagePayload::PermissionDenied {
                        message: "permission denied reading directory".to_owned(),
                    },
                };
            }
            Some(MemoryNode::Dir { readable: true, .. }) => {}
            Some(_) => {
                return error_page(
                    req,
                    DirErrorKind::NotADirectory,
                    "target is not a directory",
                );
            }
        }

        let mut children = Vec::new();
        for (path, node) in &root.nodes {
            if path.parent().as_ref() != Some(&req.path) {
                continue;
            }
            let Some(name) = path.file_name() else {
                continue;
            };
            let entry = match node {
                MemoryNode::Dir {
                    modified_unix_secs, ..
                } => DirEntry::directory(name.clone(), *modified_unix_secs),
                MemoryNode::File {
                    bytes,
                    modified_unix_secs,
                    version_tag,
                    ..
                } => {
                    let mut e = DirEntry::regular_file(
                        name.clone(),
                        Some(bytes.len() as u64),
                        *modified_unix_secs,
                    );
                    if let Some(tag) = version_tag {
                        e = e.with_version_tag(tag.clone());
                    }
                    e
                }
                MemoryNode::Symlink { target_display } => {
                    DirEntry::symlink(name.clone(), Some(target_display.clone()))
                }
                MemoryNode::Unknown => DirEntry::unknown(name.clone()),
            };
            children.push(entry);
        }

        let total = children.len();
        let page_size = req.page_size.max(1) as usize;
        let start = (req.page_index as usize).saturating_mul(page_size);
        if start >= total {
            return PageResponse {
                request_id: req.request_id,
                open_dir_id: req.open_dir_id,
                attempt: req.attempt,
                page_index: req.page_index,
                payload: PagePayload::Page {
                    entries: Vec::new(),
                    has_more: false,
                    next_cursor: None,
                    total_hint: Some(total),
                },
            };
        }
        let end = (start + page_size).min(total);
        let has_more = end < total;
        let next_cursor = has_more.then(|| PageCursor(format!("p{}", req.page_index + 1)));
        PageResponse {
            request_id: req.request_id,
            open_dir_id: req.open_dir_id,
            attempt: req.attempt,
            page_index: req.page_index,
            payload: PagePayload::Page {
                entries: children[start..end].to_vec(),
                has_more,
                next_cursor,
                total_hint: Some(total),
            },
        }
    }

    /// Executes one bounded file-preview request against the simulated server.
    pub fn execute_preview_request(&self, req: &PreviewRequest) -> PreviewResponse {
        let err = |kind, msg: &str| PreviewResponse {
            request_id: req.request_id,
            attempt: req.attempt,
            path: req.path.clone(),
            payload: PreviewPayload::Error {
                kind,
                message: msg.to_owned(),
            },
        };
        let Some(srv) = self.servers.get(&req.attempt.profile()) else {
            return err(PreviewErrorKind::NotFound, "unknown server profile");
        };
        if !srv.connected || srv.attempt != req.attempt {
            return err(PreviewErrorKind::Disconnected, "connection not active");
        }
        let Some(root) = srv.roots.get(&req.root) else {
            return err(PreviewErrorKind::NotFound, "configured root not found");
        };
        match root.nodes.get(&req.path) {
            None => err(PreviewErrorKind::NotFound, "file not found"),
            Some(MemoryNode::Symlink { .. }) => err(
                PreviewErrorKind::SymlinkDisplayOnly,
                "symlinks are display-only",
            ),
            Some(MemoryNode::Dir { .. } | MemoryNode::Unknown) => err(
                PreviewErrorKind::NotRegularFile,
                "entry is not a regular file",
            ),
            Some(MemoryNode::File {
                readable: false, ..
            }) => err(PreviewErrorKind::PermissionDenied, "permission denied"),
            Some(MemoryNode::File { bytes, .. }) => {
                let take = bytes.len().min(req.max_bytes);
                PreviewResponse {
                    request_id: req.request_id,
                    attempt: req.attempt,
                    path: req.path.clone(),
                    payload: PreviewPayload::Data {
                        bytes: bytes[..take].to_vec(),
                        total_size: Some(bytes.len() as u64),
                        truncated_by_source: bytes.len() > take,
                    },
                }
            }
        }
    }

    /// Executes one [`AdapterCommand`] in memory and produces the corresponding [`AdapterEvent`].
    pub fn execute_command(&mut self, cmd: &AdapterCommand) -> AdapterEvent {
        match cmd {
            AdapterCommand::PrepareTemp {
                op,
                job_id,
                dest_attempt,
                dest_root,
                dest_dir,
                temp_name,
                resume_offset,
                ..
            } => {
                let Some(root) = self.active_root_mut(*dest_attempt, dest_root) else {
                    return fail_event(
                        *op,
                        *job_id,
                        None,
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::Disconnected,
                    );
                };
                if !root.writable {
                    return fail_event(
                        *op,
                        *job_id,
                        None,
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::PermissionDenied,
                    );
                }
                if matches!(
                    root.nodes.get(dest_dir),
                    Some(MemoryNode::Dir {
                        writable: false,
                        ..
                    })
                ) {
                    return fail_event(
                        *op,
                        *job_id,
                        None,
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::PermissionDenied,
                    );
                }
                let Ok(temp_path) = dest_dir.join(temp_name.clone()) else {
                    return fail_event(
                        *op,
                        *job_id,
                        None,
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::IoError,
                    );
                };
                let resume_supported = root.resume_supported;
                if let Some(offset) = resume_offset {
                    if !resume_supported {
                        return AdapterEvent {
                            op: *op,
                            job_id: *job_id,
                            source_attempt: None,
                            dest_attempt: Some(*dest_attempt),
                            kind: AdapterEventKind::TempPrepared {
                                confirmed_offset: 0,
                                resume_supported: false,
                            },
                        };
                    }
                    let confirmed = match root.nodes.get(&temp_path) {
                        Some(MemoryNode::File { bytes, .. }) => bytes.len() as u64,
                        _ => 0,
                    };
                    if confirmed != *offset {
                        return AdapterEvent {
                            op: *op,
                            job_id: *job_id,
                            source_attempt: None,
                            dest_attempt: Some(*dest_attempt),
                            kind: AdapterEventKind::TempPrepared {
                                confirmed_offset: confirmed,
                                resume_supported,
                            },
                        };
                    }
                    return AdapterEvent {
                        op: *op,
                        job_id: *job_id,
                        source_attempt: None,
                        dest_attempt: Some(*dest_attempt),
                        kind: AdapterEventKind::TempPrepared {
                            confirmed_offset: confirmed,
                            resume_supported,
                        },
                    };
                }

                ensure_parent_dirs(root, &temp_path);
                root.nodes.insert(
                    temp_path,
                    MemoryNode::File {
                        bytes: Vec::new(),
                        modified_unix_secs: Some(1_700_000_000),
                        version_tag: None,
                        readable: true,
                    },
                );
                AdapterEvent {
                    op: *op,
                    job_id: *job_id,
                    source_attempt: None,
                    dest_attempt: Some(*dest_attempt),
                    kind: AdapterEventKind::TempPrepared {
                        confirmed_offset: 0,
                        resume_supported,
                    },
                }
            }

            AdapterCommand::TransferChunk {
                op,
                job_id,
                source_attempt,
                source_root,
                source_path,
                dest_attempt,
                dest_root,
                temp_path,
                offset,
                len,
                ..
            } => {
                if let Some((side, reason)) = self.chunk_fault_once.remove(job_id) {
                    return fail_event(
                        *op,
                        *job_id,
                        Some(*source_attempt),
                        Some(*dest_attempt),
                        side,
                        reason,
                    );
                }

                // Read source chunk without modifying source.
                let chunk = {
                    let Some(src_root) = self.active_root(*source_attempt, source_root) else {
                        return fail_event(
                            *op,
                            *job_id,
                            Some(*source_attempt),
                            Some(*dest_attempt),
                            TransferSide::Source,
                            AdapterFailureKind::Disconnected,
                        );
                    };
                    match src_root.nodes.get(source_path) {
                        None => {
                            return fail_event(
                                *op,
                                *job_id,
                                Some(*source_attempt),
                                Some(*dest_attempt),
                                TransferSide::Source,
                                AdapterFailureKind::SourceMissing,
                            );
                        }
                        Some(MemoryNode::File {
                            readable: false, ..
                        }) => {
                            return fail_event(
                                *op,
                                *job_id,
                                Some(*source_attempt),
                                Some(*dest_attempt),
                                TransferSide::Source,
                                AdapterFailureKind::PermissionDenied,
                            );
                        }
                        Some(MemoryNode::File { bytes, .. }) => {
                            let start = *offset as usize;
                            let end = start.saturating_add(*len as usize).min(bytes.len());
                            if start > bytes.len() {
                                return fail_event(
                                    *op,
                                    *job_id,
                                    Some(*source_attempt),
                                    Some(*dest_attempt),
                                    TransferSide::Source,
                                    AdapterFailureKind::IoError,
                                );
                            }
                            bytes[start..end].to_vec()
                        }
                        Some(_) => {
                            return fail_event(
                                *op,
                                *job_id,
                                Some(*source_attempt),
                                Some(*dest_attempt),
                                TransferSide::Source,
                                AdapterFailureKind::NotRegularFile,
                            );
                        }
                    }
                };

                let hash_fn = self.hash_fn;
                let Some(dst_root) = self.active_root_mut(*dest_attempt, dest_root) else {
                    return fail_event(
                        *op,
                        *job_id,
                        Some(*source_attempt),
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::Disconnected,
                    );
                };
                if let Some(free) = dst_root.free_bytes {
                    if (chunk.len() as u64) > free {
                        return fail_event(
                            *op,
                            *job_id,
                            Some(*source_attempt),
                            Some(*dest_attempt),
                            TransferSide::Destination,
                            AdapterFailureKind::OutOfSpace,
                        );
                    }
                    dst_root.free_bytes = Some(free - chunk.len() as u64);
                }
                let Some(MemoryNode::File { bytes, .. }) = dst_root.nodes.get_mut(temp_path) else {
                    return fail_event(
                        *op,
                        *job_id,
                        Some(*source_attempt),
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::IoError,
                    );
                };
                let off = *offset as usize;
                if bytes.len() == off {
                    bytes.extend_from_slice(&chunk);
                } else if bytes.len() > off {
                    bytes.truncate(off);
                    bytes.extend_from_slice(&chunk);
                } else {
                    return fail_event(
                        *op,
                        *job_id,
                        Some(*source_attempt),
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::IoError,
                    );
                }
                let partial_digest = Some(hash_fn(bytes));
                AdapterEvent {
                    op: *op,
                    job_id: *job_id,
                    source_attempt: Some(*source_attempt),
                    dest_attempt: Some(*dest_attempt),
                    kind: AdapterEventKind::ChunkTransferred {
                        offset: *offset,
                        bytes_written: chunk.len() as u64,
                        partial_digest,
                    },
                }
            }

            AdapterCommand::VerifyBeforeCommit {
                op,
                job_id,
                source_attempt,
                source_root,
                source_path,
                dest_attempt,
                dest_root,
                temp_path,
                ..
            } => {
                let Some(src_root) = self.active_root(*source_attempt, source_root) else {
                    return fail_event(
                        *op,
                        *job_id,
                        Some(*source_attempt),
                        Some(*dest_attempt),
                        TransferSide::Source,
                        AdapterFailureKind::Disconnected,
                    );
                };
                let (current_source_version, source_digest) = match src_root.nodes.get(source_path)
                {
                    Some(MemoryNode::File {
                        bytes,
                        modified_unix_secs,
                        version_tag,
                        ..
                    }) => {
                        let mut ver = FileVersion::new(bytes.len() as u64, *modified_unix_secs);
                        if let Some(tag) = version_tag {
                            ver = ver.with_tag(tag.clone());
                        }
                        (ver, (self.hash_fn)(bytes))
                    }
                    None => {
                        return fail_event(
                            *op,
                            *job_id,
                            Some(*source_attempt),
                            Some(*dest_attempt),
                            TransferSide::Source,
                            AdapterFailureKind::SourceMissing,
                        );
                    }
                    Some(_) => {
                        return fail_event(
                            *op,
                            *job_id,
                            Some(*source_attempt),
                            Some(*dest_attempt),
                            TransferSide::Source,
                            AdapterFailureKind::NotRegularFile,
                        );
                    }
                };

                let Some(dst_root) = self.active_root(*dest_attempt, dest_root) else {
                    return fail_event(
                        *op,
                        *job_id,
                        Some(*source_attempt),
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::Disconnected,
                    );
                };
                let (temp_size, temp_digest) = match dst_root.nodes.get(temp_path) {
                    Some(MemoryNode::File { bytes, .. }) => {
                        (bytes.len() as u64, (self.hash_fn)(bytes))
                    }
                    _ => {
                        return fail_event(
                            *op,
                            *job_id,
                            Some(*source_attempt),
                            Some(*dest_attempt),
                            TransferSide::Destination,
                            AdapterFailureKind::IoError,
                        );
                    }
                };

                AdapterEvent {
                    op: *op,
                    job_id: *job_id,
                    source_attempt: Some(*source_attempt),
                    dest_attempt: Some(*dest_attempt),
                    kind: AdapterEventKind::VerifiedBeforeCommit {
                        current_source_version,
                        source_digest,
                        temp_size,
                        temp_digest,
                    },
                }
            }

            AdapterCommand::CommitTempToFinal {
                op,
                job_id,
                dest_attempt,
                dest_root,
                temp_path,
                final_path,
                overwrite_expected_version,
                ..
            } => {
                let drop_mode = self.commit_drop_once.remove(job_id);
                if matches!(drop_mode, Some(CommitDropMode::DroppedBeforeCommit)) {
                    return AdapterEvent {
                        op: *op,
                        job_id: *job_id,
                        source_attempt: None,
                        dest_attempt: Some(*dest_attempt),
                        kind: AdapterEventKind::CommitResponseLost,
                    };
                }

                let hash_fn = self.hash_fn;
                let Some(dst_root) = self.active_root_mut(*dest_attempt, dest_root) else {
                    return fail_event(
                        *op,
                        *job_id,
                        None,
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::Disconnected,
                    );
                };

                // Enforce conditional overwrite version guard on the destination side.
                let dest_matches =
                    match (overwrite_expected_version, dst_root.nodes.get(final_path)) {
                        (None, None) => true,
                        (
                            Some(expected),
                            Some(MemoryNode::File {
                                bytes,
                                modified_unix_secs,
                                version_tag,
                                ..
                            }),
                        ) => {
                            let mut cur = FileVersion::new(bytes.len() as u64, *modified_unix_secs);
                            if let Some(tag) = version_tag {
                                cur = cur.with_tag(tag.clone());
                            }
                            expected.matches(&cur)
                        }
                        _ => false,
                    };
                if !dest_matches {
                    return fail_event(
                        *op,
                        *job_id,
                        None,
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::DestinationVersionMismatch,
                    );
                }

                let Some(temp_node) = dst_root.nodes.remove(temp_path) else {
                    return fail_event(
                        *op,
                        *job_id,
                        None,
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::IoError,
                    );
                };
                let (final_size, final_digest) = match &temp_node {
                    MemoryNode::File { bytes, .. } => (bytes.len() as u64, hash_fn(bytes)),
                    _ => {
                        return fail_event(
                            *op,
                            *job_id,
                            None,
                            Some(*dest_attempt),
                            TransferSide::Destination,
                            AdapterFailureKind::IoError,
                        );
                    }
                };
                dst_root.nodes.insert(final_path.clone(), temp_node);

                if matches!(drop_mode, Some(CommitDropMode::CommittedThenReplyLost)) {
                    return AdapterEvent {
                        op: *op,
                        job_id: *job_id,
                        source_attempt: None,
                        dest_attempt: Some(*dest_attempt),
                        kind: AdapterEventKind::CommitResponseLost,
                    };
                }

                AdapterEvent {
                    op: *op,
                    job_id: *job_id,
                    source_attempt: None,
                    dest_attempt: Some(*dest_attempt),
                    kind: AdapterEventKind::CommitConfirmed {
                        final_size,
                        final_digest,
                    },
                }
            }

            AdapterCommand::ReconcileFinal {
                op,
                job_id,
                dest_attempt,
                dest_root,
                temp_path,
                final_path,
                expected_bytes,
                expected_digest,
                overwrite_expected_version,
                ..
            } => {
                let Some(dst_root) = self.active_root(*dest_attempt, dest_root) else {
                    return fail_event(
                        *op,
                        *job_id,
                        None,
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::Disconnected,
                    );
                };

                if let Some(MemoryNode::File {
                    bytes,
                    modified_unix_secs,
                    version_tag,
                    ..
                }) = dst_root.nodes.get(final_path)
                {
                    let final_digest = (self.hash_fn)(bytes);
                    if bytes.len() as u64 == *expected_bytes && &final_digest == expected_digest {
                        return AdapterEvent {
                            op: *op,
                            job_id: *job_id,
                            source_attempt: None,
                            dest_attempt: Some(*dest_attempt),
                            kind: AdapterEventKind::ReconcileReported(
                                ReconcileReport::FinalMatchesExpected {
                                    final_size: bytes.len() as u64,
                                    final_digest,
                                },
                            ),
                        };
                    }

                    // Check whether final is still the expected pre-overwrite file while temp is intact.
                    let mut cur_ver = FileVersion::new(bytes.len() as u64, *modified_unix_secs);
                    if let Some(tag) = version_tag {
                        cur_ver = cur_ver.with_tag(tag.clone());
                    }
                    let untouched_overwrite_target = overwrite_expected_version
                        .as_ref()
                        .is_some_and(|exp| exp.matches(&cur_ver));
                    if untouched_overwrite_target
                        && let Some(MemoryNode::File { bytes: tbytes, .. }) =
                            dst_root.nodes.get(temp_path)
                    {
                        return AdapterEvent {
                            op: *op,
                            job_id: *job_id,
                            source_attempt: None,
                            dest_attempt: Some(*dest_attempt),
                            kind: AdapterEventKind::ReconcileReported(
                                ReconcileReport::TempIntactFinalUntouched {
                                    temp_size: tbytes.len() as u64,
                                    temp_digest: (self.hash_fn)(tbytes),
                                },
                            ),
                        };
                    }

                    return AdapterEvent {
                        op: *op,
                        job_id: *job_id,
                        source_attempt: None,
                        dest_attempt: Some(*dest_attempt),
                        kind: AdapterEventKind::ReconcileReported(
                            ReconcileReport::FinalChangedUnexpectedly {
                                actual_version: Some(cur_ver),
                            },
                        ),
                    };
                }

                if dst_root.nodes.contains_key(final_path) {
                    return AdapterEvent {
                        op: *op,
                        job_id: *job_id,
                        source_attempt: None,
                        dest_attempt: Some(*dest_attempt),
                        kind: AdapterEventKind::ReconcileReported(
                            ReconcileReport::FinalChangedUnexpectedly {
                                actual_version: None,
                            },
                        ),
                    };
                }

                if let Some(MemoryNode::File { bytes: tbytes, .. }) = dst_root.nodes.get(temp_path)
                {
                    return AdapterEvent {
                        op: *op,
                        job_id: *job_id,
                        source_attempt: None,
                        dest_attempt: Some(*dest_attempt),
                        kind: AdapterEventKind::ReconcileReported(
                            ReconcileReport::TempIntactFinalUntouched {
                                temp_size: tbytes.len() as u64,
                                temp_digest: (self.hash_fn)(tbytes),
                            },
                        ),
                    };
                }

                AdapterEvent {
                    op: *op,
                    job_id: *job_id,
                    source_attempt: None,
                    dest_attempt: Some(*dest_attempt),
                    kind: AdapterEventKind::ReconcileReported(ReconcileReport::BothMissing),
                }
            }

            AdapterCommand::InspectForResume {
                op,
                job_id,
                source_attempt,
                source_root,
                source_path,
                dest_attempt,
                dest_root,
                temp_path,
                final_path,
                ..
            } => {
                let Some(src_root) = self.active_root(*source_attempt, source_root) else {
                    return fail_event(
                        *op,
                        *job_id,
                        Some(*source_attempt),
                        Some(*dest_attempt),
                        TransferSide::Source,
                        AdapterFailureKind::Disconnected,
                    );
                };
                let source_current_version = match src_root.nodes.get(source_path) {
                    Some(MemoryNode::File {
                        bytes,
                        modified_unix_secs,
                        version_tag,
                        ..
                    }) => {
                        let mut ver = FileVersion::new(bytes.len() as u64, *modified_unix_secs);
                        if let Some(tag) = version_tag {
                            ver = ver.with_tag(tag.clone());
                        }
                        Some(ver)
                    }
                    _ => None,
                };

                let Some(dst_root) = self.active_root(*dest_attempt, dest_root) else {
                    return fail_event(
                        *op,
                        *job_id,
                        Some(*source_attempt),
                        Some(*dest_attempt),
                        TransferSide::Destination,
                        AdapterFailureKind::Disconnected,
                    );
                };
                let (temp_exists, temp_size, temp_prefix_digest) =
                    match dst_root.nodes.get(temp_path) {
                        Some(MemoryNode::File { bytes, .. }) => {
                            (true, bytes.len() as u64, Some((self.hash_fn)(bytes)))
                        }
                        _ => (false, 0, None),
                    };
                let (dest_current_version, dest_is_non_file) = match dst_root.nodes.get(final_path)
                {
                    None => (None, false),
                    Some(MemoryNode::File {
                        bytes,
                        modified_unix_secs,
                        version_tag,
                        ..
                    }) => {
                        let mut ver = FileVersion::new(bytes.len() as u64, *modified_unix_secs);
                        if let Some(tag) = version_tag {
                            ver = ver.with_tag(tag.clone());
                        }
                        (Some(ver), false)
                    }
                    Some(_) => (None, true),
                };

                AdapterEvent {
                    op: *op,
                    job_id: *job_id,
                    source_attempt: Some(*source_attempt),
                    dest_attempt: Some(*dest_attempt),
                    kind: AdapterEventKind::ResumeInspected(ResumeInspection {
                        source_current_version,
                        temp_exists,
                        temp_size,
                        temp_prefix_digest,
                        dest_current_version,
                        dest_is_non_file,
                        resume_supported: dst_root.resume_supported,
                    }),
                }
            }

            AdapterCommand::CleanupTemp {
                op,
                job_id,
                dest_attempt,
                dest_root,
                temp_path,
                ..
            } => {
                if let Some(dst_root) = self.active_root_mut(*dest_attempt, dest_root) {
                    dst_root.nodes.remove(temp_path);
                }
                AdapterEvent {
                    op: *op,
                    job_id: *job_id,
                    source_attempt: None,
                    dest_attempt: Some(*dest_attempt),
                    kind: AdapterEventKind::TempCleaned,
                }
            }
        }
    }

    /// Runs commands produced by `queue` until idle (capped by `max_steps`).
    pub fn drive_queue(&mut self, queue: &mut TransferQueue, max_steps: usize) -> usize {
        let mut steps = 0usize;
        while steps < max_steps {
            let Some(cmd) = queue.pop_command() else {
                break;
            };
            let event = self.execute_command(&cmd);
            let _ = queue.apply_event(event);
            steps += 1;
        }
        steps
    }

    fn root(&self, profile: ProfileId, root_id: &RootId) -> Option<&MemoryRoot> {
        self.servers.get(&profile)?.roots.get(root_id)
    }

    fn root_mut(&mut self, profile: ProfileId, root_id: &RootId) -> Option<&mut MemoryRoot> {
        self.servers.get_mut(&profile)?.roots.get_mut(root_id)
    }

    fn active_root(&self, attempt: AttemptId, root_id: &RootId) -> Option<&MemoryRoot> {
        let srv = self.servers.get(&attempt.profile())?;
        if !srv.connected || srv.attempt != attempt {
            return None;
        }
        srv.roots.get(root_id)
    }

    fn active_root_mut(&mut self, attempt: AttemptId, root_id: &RootId) -> Option<&mut MemoryRoot> {
        let srv = self.servers.get_mut(&attempt.profile())?;
        if !srv.connected || srv.attempt != attempt {
            return None;
        }
        srv.roots.get_mut(root_id)
    }
}

fn ensure_parent_dirs(root: &mut MemoryRoot, path: &RelPath) {
    let mut cur = path.parent();
    while let Some(dir) = cur {
        root.nodes.entry(dir.clone()).or_insert(MemoryNode::Dir {
            modified_unix_secs: Some(1_700_000_000),
            readable: true,
            writable: true,
        });
        cur = dir.parent();
    }
}

fn error_page(req: &PageRequest, kind: DirErrorKind, message: &str) -> PageResponse {
    PageResponse {
        request_id: req.request_id,
        open_dir_id: req.open_dir_id,
        attempt: req.attempt,
        page_index: req.page_index,
        payload: PagePayload::Error {
            kind,
            message: message.to_owned(),
        },
    }
}

fn fail_event(
    op: crate::ids::OperationId,
    job_id: JobId,
    source_attempt: Option<AttemptId>,
    dest_attempt: Option<AttemptId>,
    side: TransferSide,
    reason: AdapterFailureKind,
) -> AdapterEvent {
    AdapterEvent {
        op,
        job_id,
        source_attempt,
        dest_attempt,
        kind: AdapterEventKind::OperationFailed { side, reason },
    }
}
