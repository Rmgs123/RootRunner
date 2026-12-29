//! Runs the commands of a `TransferQueue` between two stores.
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

use rootrunner_files::{
    AdapterCommand, AdapterEvent, AdapterEventKind, AdapterFailureKind, AttemptId, ContentDigest,
    FileVersion, JobId, ReconcileReport, RelPath, ResumeInspection, RootId, TransferId,
    TransferSide,
};
use sha2::{Digest, Sha256};
use tokio::sync::{oneshot, watch};

use super::{
    Fault, Kind, Meta, Open, OpenFile, Root, Store, held,
    pump::{self, Digests, Pump},
};

use TransferSide::{Destination, Source};

type Failure = (TransferSide, Fault);

/// Copies files through this computer. Neither store has to know the other.
///
/// Temporary files are only ever created, never taken over: the caller has to
/// use a `TransferId` that no earlier run used in the same directory.
pub struct Courier {
    source: Mutex<Store>,
    dest: Mutex<Store>,
    jobs: Mutex<HashMap<(TransferId, JobId), Entry>>,
}

struct Entry {
    job: Arc<tokio::sync::Mutex<Job>>,
    /// Resolves when the previously submitted command is finished.
    last: Option<oneshot::Receiver<()>>,
    /// Set by a cleanup for all commands submitted before it.
    cancel: watch::Sender<bool>,
}

#[derive(Default)]
struct Job {
    source: Option<(AttemptId, OpenFile)>,
    source_mode: Option<u32>,
    temp: Option<(AttemptId, OpenFile)>,
    /// We created the temporary file, or may have when no reply came.
    ours: bool,
    /// The name belongs to a file of someone else.
    foreign: bool,
    /// Size of the planned version of the source.
    total: Option<u64>,
    /// Verified beginning of the temporary file.
    prefix: Option<(u64, Sha256)>,
    pump: Option<Pump>,
    verified: Option<[u8; 32]>,
}

impl Job {
    async fn stop(&mut self) {
        if let Some(pump) = self.pump.take() {
            pump.stop().await;
        }
    }

    async fn reset(&mut self) {
        self.stop().await;
        *self = Self::default();
    }
}

fn at<T>(side: TransferSide, result: Result<T, Fault>) -> Result<T, Failure> {
    result.map_err(|fault| (side, fault))
}

fn digest(bytes: [u8; 32]) -> ContentDigest {
    ContentDigest::sha256(bytes)
}

fn reason((side, fault): Failure) -> AdapterFailureKind {
    match (side, fault) {
        (Source, Fault::Missing) => AdapterFailureKind::SourceMissing,
        (_, fault) => fault.into(),
    }
}

/// The queue ends the job for good after these and asks for no cleanup.
fn is_final(reason: AdapterFailureKind) -> bool {
    matches!(
        reason,
        AdapterFailureKind::PermissionDenied
            | AdapterFailureKind::SourceMissing
            | AdapterFailureKind::NotRegularFile
            | AdapterFailureKind::DestinationVersionMismatch
    )
}

fn same_file(a: &Meta, b: &Meta) -> bool {
    a.kind == Kind::Regular
        && b.kind == Kind::Regular
        && (a.size, a.modified, a.nanos) == (b.size, b.modified, b.nanos)
}

/// The version at a path, `None` if there is no regular file.
async fn version(root: &Root, path: &RelPath) -> Result<Option<FileVersion>, Fault> {
    Ok(look(root, path)
        .await?
        .filter(|meta| meta.kind == Kind::Regular)
        .map(|meta| meta.version()))
}

async fn look(root: &Root, path: &RelPath) -> Result<Option<Meta>, Fault> {
    let dir = path.parent().ok_or(Fault::NotRegular)?;
    let (checked, found) = tokio::join!(root.check_dir(&dir), root.stat(path));
    match checked {
        Err(Fault::Missing) => return Ok(None),
        other => other?,
    }
    found
}

/// Digest of exactly the first `len` bytes.
async fn hash(file: &OpenFile, len: u64) -> Result<Sha256, Fault> {
    let mut hasher = Sha256::new();
    let end = pump::read_through(file, 0, len, |part| hasher.update(part)).await?;
    if end == len {
        Ok(hasher)
    } else {
        Err(Fault::Io)
    }
}

impl Courier {
    /// Both sides may be the same store.
    pub fn new(source: Store, dest: Store) -> Self {
        Self {
            source: Mutex::new(source),
            dest: Mutex::new(dest),
            jobs: Mutex::default(),
        }
    }

    /// Call it together with `TransferQueue::rebind_source_attempt`.
    pub fn rebind_source(&self, store: Store) {
        *held(&self.source) = store;
    }

    /// Call it together with `TransferQueue::rebind_dest_attempt`.
    pub fn rebind_dest(&self, store: Store) {
        *held(&self.dest) = store;
    }

    fn source(&self, attempt: AttemptId, root: &RootId) -> Result<Root, Failure> {
        at(Source, held(&self.source).root(attempt, root))
    }

    fn dest(&self, attempt: AttemptId, root: &RootId) -> Result<Root, Failure> {
        at(Destination, held(&self.dest).root(attempt, root))
    }

    /// Executes one command. Commands of one job run in the order of the calls,
    /// different jobs run side by side. The order is fixed by the call itself,
    /// not by the first poll.
    pub fn run(
        &self,
        command: AdapterCommand,
    ) -> impl Future<Output = AdapterEvent> + Send + use<'_> {
        let (done, last) = oneshot::channel::<()>();
        let (job, previous, mut cancel) = {
            let mut jobs = held(&self.jobs);
            let key = (transfer_id(&command), command.job_id());
            let entry = jobs.entry(key).or_insert_with(|| Entry {
                job: Arc::default(),
                last: None,
                cancel: watch::Sender::new(false),
            });
            if matches!(command, AdapterCommand::CleanupTemp { .. }) {
                entry.cancel.send_replace(true);
                entry.cancel = watch::Sender::new(false);
            }
            (
                entry.job.clone(),
                entry.last.replace(last),
                entry.cancel.subscribe(),
            )
        };
        async move {
            let _done = done;
            if let Some(previous) = previous {
                let _ = previous.await;
            }
            let mut job = job.lock().await;
            // Only the long steps give way. The others end by themselves and
            // must not leave an unknown result behind.
            let long = matches!(
                command,
                AdapterCommand::TransferChunk { .. }
                    | AdapterCommand::VerifyBeforeCommit { .. }
                    | AdapterCommand::InspectForResume { .. }
            );
            let result = tokio::select! {
                biased;
                true = async { long && cancel.wait_for(|set| *set).await.is_ok() }, if long => {
                    Err((Destination, Fault::Io))
                }
                result = self.execute(&command, &mut job) => result,
            };
            let kind = match result {
                Ok(kind) => kind,
                Err(failure) => {
                    let reason = reason(failure);
                    if is_final(reason) {
                        self.discard(&command, &mut job).await;
                    }
                    AdapterEventKind::OperationFailed {
                        side: failure.0,
                        reason,
                    }
                }
            };
            let (source_attempt, dest_attempt) = attempts(&command);
            AdapterEvent {
                op: command.op(),
                job_id: command.job_id(),
                source_attempt,
                dest_attempt: Some(dest_attempt),
                kind,
            }
        }
    }

    async fn execute(
        &self,
        command: &AdapterCommand,
        job: &mut Job,
    ) -> Result<AdapterEventKind, Failure> {
        match command {
            AdapterCommand::PrepareTemp {
                dest_attempt,
                dest_root,
                dest_dir,
                temp_name,
                resume_offset,
                expected_total_bytes,
                ..
            } => {
                let root = self.dest(*dest_attempt, dest_root)?;
                let path = dest_dir
                    .join(temp_name.clone())
                    .map_err(|_| (Destination, Fault::BadName))?;
                let confirmed_offset = match resume_offset {
                    None => match create(&root, *dest_attempt, &path, job).await {
                        Ok(()) => 0,
                        Err(Fault::Io) if root.free(dest_dir).await == Some(0) => {
                            return Err((Destination, Fault::NoSpace));
                        }
                        Err(fault) => return Err((Destination, fault)),
                    },
                    Some(offset) => at(
                        Destination,
                        resume(&root, *dest_attempt, &path, *offset, job).await,
                    )?,
                };
                job.total = Some(*expected_total_bytes);
                Ok(AdapterEventKind::TempPrepared {
                    confirmed_offset,
                    resume_supported: true,
                })
            }
            AdapterCommand::TransferChunk {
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
                let from = self.source(*source_attempt, source_root)?;
                let to = self.dest(*dest_attempt, dest_root)?;
                let end = offset.checked_add(*len).ok_or((Source, Fault::Io))?;
                let source = open_source(&from, *source_attempt, source_path, job).await?;
                let temp = at(
                    Destination,
                    open_temp(&to, *dest_attempt, temp_path, job).await,
                )?;
                if job.pump.as_ref().is_none_or(|pump| pump.next != *offset) {
                    job.stop().await;
                    let total = match job.total {
                        Some(total) => total.max(end),
                        None => at(Source, source.meta().await)?.size.max(end),
                    };
                    let before = match job.prefix.take() {
                        Some((at, before)) if at == *offset => before,
                        _ => at(Destination, hash(&temp, *offset).await)?,
                    };
                    job.pump = Some(Pump::start(pump::Plan {
                        source,
                        temp,
                        start: *offset,
                        before,
                        chunk: *len,
                        total,
                    }));
                }
                let pump = job.pump.as_mut().ok_or((Source, Fault::Io))?;
                match pump.advance(end).await {
                    Ok(partial) => Ok(AdapterEventKind::ChunkTransferred {
                        offset: *offset,
                        bytes_written: *len,
                        partial_digest: partial.map(|hasher| digest(hasher.finalize().into())),
                    }),
                    Err((Destination, Fault::Io)) => {
                        // Version 3 has no status for a full disk.
                        let dir = temp_path.parent().unwrap_or_else(RelPath::root);
                        let need = (*len).max(1024 * 1024);
                        let full = to.free(&dir).await.is_some_and(|free| free < need);
                        let fault = if full { Fault::NoSpace } else { Fault::Io };
                        Err((Destination, fault))
                    }
                    Err(failure) => Err(failure),
                }
            }
            AdapterCommand::VerifyBeforeCommit {
                source_attempt,
                source_root,
                source_path,
                expected_source_version,
                dest_attempt,
                dest_root,
                temp_path,
                expected_bytes,
                ..
            } => {
                let from = self.source(*source_attempt, source_root)?;
                let to = self.dest(*dest_attempt, dest_root)?;
                let source = open_source(&from, *source_attempt, source_path, job).await?;
                let temp = at(
                    Destination,
                    open_temp(&to, *dest_attempt, temp_path, job).await,
                )?;
                let digests = match job.pump.as_mut() {
                    Some(pump) if pump.next == *expected_bytes => Some(pump.finish().await),
                    _ => None,
                };
                job.stop().await;
                let digests = match digests {
                    Some(digests) => digests?,
                    None => {
                        let (a, b) = tokio::join!(
                            hash(&source, *expected_bytes),
                            hash(&temp, *expected_bytes)
                        );
                        Digests {
                            source: at(Source, a)?,
                            temp: at(Destination, b)?,
                        }
                    }
                };
                let source_digest: [u8; 32] = digests.source.finalize().into();
                let temp_digest: [u8; 32] = digests.temp.finalize().into();
                // The open files and the names must still mean the same files,
                // and the source the planned version.
                let (synced, named, opened, temp_named, temp_opened) = tokio::join!(
                    biased;
                    temp.sync(),
                    look(&from, source_path),
                    source.meta(),
                    look(&to, temp_path),
                    temp.meta(),
                );
                let named = at(Source, named)?.ok_or((Source, Fault::Missing))?;
                let named = at(Source, named.regular())?.version();
                let opened = at(Source, opened)?;
                if let Some(mode) = opened.mode {
                    job.source_mode = Some(job.source_mode.unwrap_or(mode) & mode);
                }
                let opened = opened.version();
                let current = if expected_source_version.matches(&named) {
                    opened
                } else {
                    named
                };
                if let Err(fault) = synced {
                    let fault = if fault == Fault::Io {
                        let dir = temp_path.parent().unwrap_or_else(RelPath::root);
                        if to.free(&dir).await.is_some_and(|free| free < 1024 * 1024) {
                            Fault::NoSpace
                        } else {
                            Fault::Io
                        }
                    } else {
                        fault
                    };
                    return Err((Destination, fault));
                }
                let named = at(Destination, temp_named)?.ok_or((Destination, Fault::Io))?;
                let opened = at(Destination, temp_opened)?;
                if !same_file(&named, &opened) {
                    return Err((Destination, Fault::Io));
                }
                let intact = source_digest == temp_digest && opened.size == *expected_bytes;
                if intact {
                    job.verified = Some(temp_digest);
                } else if expected_source_version.matches(&current) {
                    // The queue ends the job here without asking for a cleanup.
                    let _ = to.remove(temp_path).await;
                    job.reset().await;
                }
                Ok(AdapterEventKind::VerifiedBeforeCommit {
                    current_source_version: current,
                    source_digest: digest(source_digest),
                    temp_size: opened.size,
                    temp_digest: digest(temp_digest),
                })
            }
            AdapterCommand::CommitTempToFinal {
                dest_attempt,
                dest_root,
                temp_path,
                final_path,
                overwrite_expected_version,
                ..
            } => {
                let root = self.dest(*dest_attempt, dest_root)?;
                let kind = commit(
                    &root,
                    *dest_attempt,
                    (temp_path, final_path),
                    overwrite_expected_version.as_ref(),
                    job,
                )
                .await
                .map_err(|fault| (Destination, fault))?;
                if matches!(kind, AdapterEventKind::CommitConfirmed { .. }) {
                    job.reset().await;
                }
                Ok(kind)
            }
            AdapterCommand::ReconcileFinal {
                dest_attempt,
                dest_root,
                temp_path,
                final_path,
                expected_bytes,
                expected_digest,
                overwrite_expected_version,
                ..
            } => {
                let root = self.dest(*dest_attempt, dest_root)?;
                let report = reconcile(
                    &root,
                    (temp_path, final_path),
                    (*expected_bytes, expected_digest),
                    overwrite_expected_version.as_ref(),
                )
                .await
                .map_err(|fault| (Destination, fault))?;
                if matches!(report, ReconcileReport::FinalMatchesExpected { .. }) {
                    // A server may have stopped between its two steps of a rename.
                    let _ = root.remove(temp_path).await;
                    job.reset().await;
                }
                Ok(AdapterEventKind::ReconcileReported(report))
            }
            AdapterCommand::InspectForResume {
                source_attempt,
                source_root,
                source_path,
                dest_attempt,
                dest_root,
                temp_path,
                final_path,
                expected_offset,
                ..
            } => {
                let from = self.source(*source_attempt, source_root)?;
                let to = self.dest(*dest_attempt, dest_root)?;
                let (source, found, temp) = tokio::join!(
                    version(&from, source_path),
                    look(&to, final_path),
                    inspect(&to, *dest_attempt, temp_path, *expected_offset, job),
                );
                let found = at(Destination, found)?;
                let (temp_exists, temp_size, prefix) = at(Destination, temp)?;
                Ok(AdapterEventKind::ResumeInspected(ResumeInspection {
                    source_current_version: at(Source, source)?,
                    temp_exists,
                    temp_size,
                    temp_prefix_digest: prefix.map(|hasher| digest(hasher.finalize().into())),
                    dest_is_non_file: found.as_ref().is_some_and(|f| f.kind != Kind::Regular),
                    dest_current_version: found
                        .filter(|found| found.kind == Kind::Regular)
                        .map(|found| found.version()),
                    resume_supported: true,
                }))
            }
            AdapterCommand::CleanupTemp {
                dest_attempt,
                dest_root,
                temp_path,
                ..
            } => {
                let foreign = job.foreign;
                job.reset().await;
                let root = self.dest(*dest_attempt, dest_root)?;
                if !foreign {
                    at(Destination, remove_temp(&root, temp_path).await)?;
                }
                Ok(AdapterEventKind::TempCleaned)
            }
        }
    }

    async fn discard(&self, command: &AdapterCommand, job: &mut Job) {
        let (ours, foreign) = (job.ours, job.foreign);
        job.reset().await;
        job.foreign = foreign;
        let (_, attempt) = attempts(command);
        let (root, path) = match command {
            AdapterCommand::PrepareTemp {
                dest_root,
                dest_dir,
                temp_name,
                ..
            } => (dest_root, dest_dir.join(temp_name.clone()).ok()),
            AdapterCommand::TransferChunk {
                dest_root,
                temp_path,
                ..
            }
            | AdapterCommand::VerifyBeforeCommit {
                dest_root,
                temp_path,
                ..
            }
            | AdapterCommand::InspectForResume {
                dest_root,
                temp_path,
                ..
            }
            | AdapterCommand::CommitTempToFinal {
                dest_root,
                temp_path,
                ..
            } => (dest_root, Some(temp_path.clone())),
            _ => return,
        };
        if let (true, Ok(root), Some(path)) = (ours, self.dest(attempt, root), path) {
            let _ = remove_temp(&root, &path).await;
        }
    }
}

fn transfer_id(command: &AdapterCommand) -> TransferId {
    match command {
        AdapterCommand::PrepareTemp { transfer_id, .. }
        | AdapterCommand::TransferChunk { transfer_id, .. }
        | AdapterCommand::VerifyBeforeCommit { transfer_id, .. }
        | AdapterCommand::CommitTempToFinal { transfer_id, .. }
        | AdapterCommand::ReconcileFinal { transfer_id, .. }
        | AdapterCommand::InspectForResume { transfer_id, .. }
        | AdapterCommand::CleanupTemp { transfer_id, .. } => *transfer_id,
    }
}

fn attempts(command: &AdapterCommand) -> (Option<AttemptId>, AttemptId) {
    match command {
        AdapterCommand::TransferChunk {
            source_attempt,
            dest_attempt,
            ..
        }
        | AdapterCommand::VerifyBeforeCommit {
            source_attempt,
            dest_attempt,
            ..
        }
        | AdapterCommand::InspectForResume {
            source_attempt,
            dest_attempt,
            ..
        } => (Some(*source_attempt), *dest_attempt),
        AdapterCommand::PrepareTemp { dest_attempt, .. }
        | AdapterCommand::CommitTempToFinal { dest_attempt, .. }
        | AdapterCommand::ReconcileFinal { dest_attempt, .. }
        | AdapterCommand::CleanupTemp { dest_attempt, .. } => (None, *dest_attempt),
    }
}

async fn remove_temp(root: &Root, path: &RelPath) -> Result<(), Fault> {
    match look(root, path).await? {
        None => Ok(()),
        Some(found) if found.kind == Kind::Regular => root.remove(path).await,
        Some(_) => Err(Fault::NotRegular),
    }
}

/// A remote temporary file must be private before writing, including on resume.
/// Never add a bit that creation on this server already masked out.
async fn ensure_private(file: &OpenFile, meta: &Meta) -> Result<(), Fault> {
    if !file.is_remote() {
        return Ok(());
    }
    let mode = meta.mode.ok_or(Fault::Denied)?;
    if mode & !0o600 != 0 {
        let private = mode & 0o600;
        file.set_mode(private, None).await?;
        if file
            .meta()
            .await?
            .mode
            .is_none_or(|cur| cur & !private != 0)
        {
            return Err(Fault::Denied);
        }
    }
    Ok(())
}

/// An empty private file under a name that was free.
async fn create(
    root: &Root,
    attempt: AttemptId,
    path: &RelPath,
    job: &mut Job,
) -> Result<(), Fault> {
    let ours = job.ours;
    job.reset().await;
    let dir = path.parent().ok_or(Fault::NotRegular)?;
    root.check_dir(&dir).await?;
    if ours {
        // Left by a preparation whose reply the queue did not wait for.
        remove_temp(root, path).await?;
    }
    let file = match root.open(path, Open::New).await {
        Ok(file) => file,
        Err(fault) => {
            job.ours = matches!(fault, Fault::NoReply | Fault::Disconnected);
            job.foreign = !job.ours;
            return Err(fault);
        }
    };
    job.ours = true;
    if file.is_remote() {
        ensure_private(&file, &file.meta().await?).await?;
    }
    job.prefix = Some((0, Sha256::new()));
    job.temp = Some((attempt, file));
    Ok(())
}

/// Cuts the file to the verified beginning. Returns the length it really has.
async fn resume(
    root: &Root,
    attempt: AttemptId,
    path: &RelPath,
    offset: u64,
    job: &mut Job,
) -> Result<u64, Fault> {
    let file = open_temp(root, attempt, path, job).await?;
    if job.pump.as_ref().is_some_and(|pump| pump.next == offset) {
        // Only paused. The copy goes on where it is.
        return Ok(offset);
    }
    job.stop().await;
    let size = file.meta().await?.size;
    if size > offset {
        file.set_len(offset).await?;
    }
    Ok(size.min(offset))
}

/// Existence, size up to `offset` and the digest state of that beginning.
async fn inspect(
    root: &Root,
    attempt: AttemptId,
    path: &RelPath,
    offset: u64,
    job: &mut Job,
) -> Result<(bool, u64, Option<Sha256>), Fault> {
    let kept = job.temp.as_ref().is_some_and(|(id, _)| *id == attempt);
    if kept
        && let Some(pump) = job.pump.as_mut()
        && pump.next == offset
        && let Ok(Some(prefix)) = pump.advance(offset).await
        && let Some(found) = look(root, path).await?
        && found.kind == Kind::Regular
        && found.size >= offset
    {
        return Ok((true, offset, Some(prefix)));
    }
    job.stop().await;
    job.temp = None;
    let file = match open_temp(root, attempt, path, job).await {
        Ok(file) => file,
        Err(Fault::Missing | Fault::NotRegular | Fault::Symlink) => return Ok((false, 0, None)),
        Err(fault) => return Err(fault),
    };
    let size = file.meta().await?.size;
    if size < offset {
        return Ok((true, size, None));
    }
    let prefix = hash(&file, offset).await?;
    job.prefix = Some((offset, prefix.clone()));
    Ok((true, offset, Some(prefix)))
}

async fn open_source(
    root: &Root,
    attempt: AttemptId,
    path: &RelPath,
    job: &mut Job,
) -> Result<OpenFile, Failure> {
    if let Some((id, file)) = &job.source
        && *id == attempt
    {
        return Ok(file.clone());
    }
    job.stop().await;
    let (file, meta) = at(Source, root.open_checked(path, Open::Read).await)?;
    job.source = Some((attempt, file.clone()));
    job.source_mode = meta.mode;
    Ok(file)
}

async fn open_temp(
    root: &Root,
    attempt: AttemptId,
    path: &RelPath,
    job: &mut Job,
) -> Result<OpenFile, Fault> {
    if let Some((id, file)) = &job.temp
        && *id == attempt
    {
        return Ok(file.clone());
    }
    job.stop().await;
    let (file, meta) = root.open_checked(path, Open::Existing).await?;
    ensure_private(&file, &meta).await?;
    job.ours = true;
    job.temp = Some((attempt, file.clone()));
    Ok(file)
}

async fn commit(
    root: &Root,
    attempt: AttemptId,
    (temp, target): (&RelPath, &RelPath),
    replaced: Option<&FileVersion>,
    job: &mut Job,
) -> Result<AdapterEventKind, Fault> {
    job.stop().await;
    let file = open_temp(root, attempt, temp, job).await?;
    let verified = match job.verified {
        Some(verified) => verified,
        None => {
            let size = file.meta().await?.size;
            hash(&file, size).await?.finalize().into()
        }
    };
    match (look(root, target).await?, replaced) {
        // A directory's read bits say nothing about the SFTP server's umask.
        // Keep the actual creation mode instead of chmod'ing new files.
        (None, None) => {
            if file.is_remote() {
                ensure_private(&file, &file.meta().await?).await?;
            }
        }
        (Some(old), Some(expected))
            if old.kind == Kind::Regular && expected.matches(&old.version()) =>
        {
            // Keep existing permissions, but never widen a private source onto a broader target.
            let dest_mode = old.mode.unwrap_or(0o600);
            let src_cap = job.source_mode.unwrap_or(0o777) | 0o700;
            let mode = dest_mode & src_cap;
            if file.is_remote() {
                let owner = old.owner.ok_or(Fault::Denied)?;
                let result = file.set_mode(mode, Some(owner)).await;
                let error = match result {
                    Ok(()) => Fault::Denied,
                    Err(fault @ (Fault::Denied | Fault::Unsupported | Fault::Io)) => fault,
                    Err(fault) => return Err(fault),
                };
                let applied = file.meta().await?;
                if applied.owner != Some(owner) || applied.mode.is_none_or(|cur| cur & !mode != 0) {
                    return Err(error);
                }
            }
        }
        _ => return Err(Fault::Exists),
    }
    let rename = async {
        match replaced {
            None => root.rename_new(temp, target).await,
            Some(_) => root.replace(temp, target).await,
        }
    };
    let proof = async || match tokio::join!(look(root, target), file.meta()) {
        (Ok(Some(named)), Ok(opened)) if same_file(&named, &opened) => Some(named.size),
        _ => None,
    };
    let (done, mut size) = if file.is_remote() {
        // Saves a round trip. OpenSSH answers in the order of the requests.
        tokio::join!(biased; rename, proof())
    } else {
        (rename.await, None)
    };
    match done {
        Ok(()) => {}
        Err(Fault::NoReply) => return Ok(AdapterEventKind::CommitResponseLost),
        Err(fault) => return Err(fault),
    }
    if size.is_none() {
        size = proof().await;
    }
    // From here on a failure must not look like an untouched target.
    Ok(match size {
        Some(final_size) => AdapterEventKind::CommitConfirmed {
            final_size,
            final_digest: digest(verified),
        },
        None => AdapterEventKind::CommitResponseLost,
    })
}

async fn reconcile(
    root: &Root,
    (temp, target): (&RelPath, &RelPath),
    (bytes, expected): (u64, &ContentDigest),
    replaced: Option<&FileVersion>,
) -> Result<ReconcileReport, Fault> {
    let hashed = async |path: &RelPath| -> Result<(u64, ContentDigest), Fault> {
        let (file, meta) = root.open_checked(path, Open::Read).await?;
        let hasher = hash(&file, meta.size).await?;
        Ok((meta.size, digest(hasher.finalize().into())))
    };
    if let Some(found) = look(root, target).await? {
        if found.kind != Kind::Regular {
            return Ok(ReconcileReport::FinalChangedUnexpectedly {
                actual_version: None,
            });
        }
        if found.size == bytes {
            let (final_size, final_digest) = hashed(target).await?;
            if final_size == bytes && &final_digest == expected {
                return Ok(ReconcileReport::FinalMatchesExpected {
                    final_size,
                    final_digest,
                });
            }
        }
        let current = found.version();
        if !replaced.is_some_and(|version| version.matches(&current)) {
            return Ok(ReconcileReport::FinalChangedUnexpectedly {
                actual_version: Some(current),
            });
        }
    }
    match look(root, temp).await? {
        Some(found) if found.kind == Kind::Regular => {
            let (temp_size, temp_digest) = hashed(temp).await?;
            Ok(ReconcileReport::TempIntactFinalUntouched {
                temp_size,
                temp_digest,
            })
        }
        _ => Ok(ReconcileReport::BothMissing),
    }
}
