use std::collections::VecDeque;
use std::fmt;

use serde::{Deserialize, Serialize};

use crate::carrier::{CarrierIndicator, CarrierVisualState, PublicCarrierView};
use crate::error::FilesError;
use crate::ids::{
    AttemptId, CarrierId, ContentDigest, EndpointLabels, FileVersion, JobId, OperationId,
    ProfileId, ProjectId, RootId, TransferId,
};
use crate::path::{RawName, RelPath};
use crate::plan::{ConflictResolution, TransferPlan};

pub const HARD_MAX_QUEUE_JOBS: usize = 50_000;
pub const HARD_MAX_CONCURRENT_JOBS: usize = 8;
pub const MIN_CHUNK_SIZE_BYTES: u64 = 1024;
pub const HARD_MAX_CHUNK_SIZE_BYTES: u64 = 4 * 1024 * 1024;

/// Bounds for the transfer queue state machine.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct TransferLimits {
    pub max_jobs: usize,
    pub max_concurrent: usize,
    pub chunk_size_bytes: u64,
}

impl Default for TransferLimits {
    fn default() -> Self {
        Self {
            max_jobs: 10_000,
            max_concurrent: 2,
            chunk_size_bytes: 64 * 1024,
        }
    }
}

impl TransferLimits {
    pub fn validate(&self) -> Result<(), FilesError> {
        if self.max_jobs == 0 || self.max_jobs > HARD_MAX_QUEUE_JOBS {
            return Err(FilesError::InvalidLimits(
                "transfer max_jobs must be within 1..=50_000",
            ));
        }
        if self.max_concurrent == 0 || self.max_concurrent > HARD_MAX_CONCURRENT_JOBS {
            return Err(FilesError::InvalidLimits(
                "transfer max_concurrent must be within 1..=8",
            ));
        }
        if self.chunk_size_bytes < MIN_CHUNK_SIZE_BYTES
            || self.chunk_size_bytes > HARD_MAX_CHUNK_SIZE_BYTES
        {
            return Err(FilesError::InvalidLimits(
                "chunk_size_bytes must be within 1 KiB..=4 MiB",
            ));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum TransferSide {
    Source,
    Destination,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum InterruptReason {
    SourceDisconnected,
    DestinationDisconnected,
    SourceModified,
    PartialFileChanged,
    DestinationChanged,
    ResumeUnsupported,
    OutOfSpace,
    PermissionDenied,
    IoError,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum UncertainReason {
    CommitConfirmationLost,
    TempIntactAwaitingCommitDecision,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum TransferFailureReason {
    IntegrityMismatch,
    DestinationDrifted,
    PermissionDenied,
    SourceMissing,
    NotRegularFile,
    IoError,
}

/// Explicit post-interrupt / post-uncertainty choices offered to the user.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PostInterruptAction {
    VerifyAndResume,
    RestartFromScratch,
    RestartWithUpdatedSource,
    ResolveDestinationConflict,
    ReconcileDestination,
    ConfirmRetryCommit,
    Skip,
    Cancel,
}

/// User decision when a destination changed during pause or disconnect.
#[derive(Clone, PartialEq, Eq)]
pub enum InterruptedDestChoice {
    Skip,
    Rename(RawName),
    OverwriteVersion(FileVersion),
}

/// Lifecycle state of one file transfer job.
///
/// Reaches `Confirmed` ONLY after source re-check, integrity digest match, and
/// final destination confirmation — never merely on reaching 100% transferred bytes.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum JobStatus {
    Queued,
    PreparingTemp,
    Transferring,
    Verifying,
    Committing,
    Reconciling,
    CheckingResume,
    Confirmed,
    Skipped,
    Paused,
    Interrupted {
        reason: InterruptReason,
        needs_decision: bool,
        available_actions: Vec<PostInterruptAction>,
    },
    Cancelled,
    Uncertain {
        reason: UncertainReason,
        available_actions: Vec<PostInterruptAction>,
    },
    Failed {
        reason: TransferFailureReason,
    },
}

impl JobStatus {
    pub fn is_active(&self) -> bool {
        matches!(
            self,
            Self::PreparingTemp
                | Self::Transferring
                | Self::Verifying
                | Self::Committing
                | Self::Reconciling
                | Self::CheckingResume
        )
    }

    pub fn is_terminal(&self) -> bool {
        matches!(
            self,
            Self::Confirmed | Self::Skipped | Self::Cancelled | Self::Failed { .. }
        )
    }
}

/// Typed commands emitted by [`TransferQueue`] for CORE's future SFTP/agent adapter.
///
/// Notably contains NO command to delete or modify the source file.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum AdapterCommand {
    PrepareTemp {
        op: OperationId,
        transfer_id: TransferId,
        job_id: JobId,
        dest_attempt: AttemptId,
        dest_root: RootId,
        dest_dir: RelPath,
        temp_name: RawName,
        resume_offset: Option<u64>,
        expected_total_bytes: u64,
    },
    TransferChunk {
        op: OperationId,
        transfer_id: TransferId,
        job_id: JobId,
        source_attempt: AttemptId,
        source_root: RootId,
        source_path: RelPath,
        dest_attempt: AttemptId,
        dest_root: RootId,
        temp_path: RelPath,
        offset: u64,
        len: u64,
    },
    VerifyBeforeCommit {
        op: OperationId,
        transfer_id: TransferId,
        job_id: JobId,
        source_attempt: AttemptId,
        source_root: RootId,
        source_path: RelPath,
        expected_source_version: FileVersion,
        dest_attempt: AttemptId,
        dest_root: RootId,
        temp_path: RelPath,
        expected_bytes: u64,
    },
    CommitTempToFinal {
        op: OperationId,
        transfer_id: TransferId,
        job_id: JobId,
        dest_attempt: AttemptId,
        dest_root: RootId,
        temp_path: RelPath,
        final_path: RelPath,
        overwrite_expected_version: Option<FileVersion>,
    },
    ReconcileFinal {
        op: OperationId,
        transfer_id: TransferId,
        job_id: JobId,
        dest_attempt: AttemptId,
        dest_root: RootId,
        temp_path: RelPath,
        final_path: RelPath,
        expected_bytes: u64,
        expected_digest: ContentDigest,
        overwrite_expected_version: Option<FileVersion>,
    },
    InspectForResume {
        op: OperationId,
        transfer_id: TransferId,
        job_id: JobId,
        source_attempt: AttemptId,
        source_root: RootId,
        source_path: RelPath,
        dest_attempt: AttemptId,
        dest_root: RootId,
        temp_path: RelPath,
        final_path: RelPath,
        expected_offset: u64,
    },
    CleanupTemp {
        op: OperationId,
        transfer_id: TransferId,
        job_id: JobId,
        dest_attempt: AttemptId,
        dest_root: RootId,
        temp_path: RelPath,
    },
}

impl AdapterCommand {
    pub const fn op(&self) -> OperationId {
        match self {
            Self::PrepareTemp { op, .. }
            | Self::TransferChunk { op, .. }
            | Self::VerifyBeforeCommit { op, .. }
            | Self::CommitTempToFinal { op, .. }
            | Self::ReconcileFinal { op, .. }
            | Self::InspectForResume { op, .. }
            | Self::CleanupTemp { op, .. } => *op,
        }
    }

    pub const fn job_id(&self) -> JobId {
        match self {
            Self::PrepareTemp { job_id, .. }
            | Self::TransferChunk { job_id, .. }
            | Self::VerifyBeforeCommit { job_id, .. }
            | Self::CommitTempToFinal { job_id, .. }
            | Self::ReconcileFinal { job_id, .. }
            | Self::InspectForResume { job_id, .. }
            | Self::CleanupTemp { job_id, .. } => *job_id,
        }
    }
}

impl fmt::Debug for AdapterCommand {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::PrepareTemp {
                op,
                job_id,
                resume_offset,
                expected_total_bytes,
                ..
            } => f
                .debug_struct("PrepareTemp")
                .field("op", op)
                .field("job_id", job_id)
                .field("resume_offset", resume_offset)
                .field("expected_total_bytes", expected_total_bytes)
                .finish(),
            Self::TransferChunk {
                op,
                job_id,
                offset,
                len,
                ..
            } => f
                .debug_struct("TransferChunk")
                .field("op", op)
                .field("job_id", job_id)
                .field("offset", offset)
                .field("len", len)
                .finish(),
            Self::VerifyBeforeCommit {
                op,
                job_id,
                expected_bytes,
                ..
            } => f
                .debug_struct("VerifyBeforeCommit")
                .field("op", op)
                .field("job_id", job_id)
                .field("expected_bytes", expected_bytes)
                .finish(),
            Self::CommitTempToFinal { op, job_id, .. } => f
                .debug_struct("CommitTempToFinal")
                .field("op", op)
                .field("job_id", job_id)
                .finish(),
            Self::ReconcileFinal {
                op,
                job_id,
                expected_bytes,
                ..
            } => f
                .debug_struct("ReconcileFinal")
                .field("op", op)
                .field("job_id", job_id)
                .field("expected_bytes", expected_bytes)
                .finish(),
            Self::InspectForResume {
                op,
                job_id,
                expected_offset,
                ..
            } => f
                .debug_struct("InspectForResume")
                .field("op", op)
                .field("job_id", job_id)
                .field("expected_offset", expected_offset)
                .finish(),
            Self::CleanupTemp { op, job_id, .. } => f
                .debug_struct("CleanupTemp")
                .field("op", op)
                .field("job_id", job_id)
                .finish(),
        }
    }
}

/// Inspection outcome returned when verifying whether a paused/interrupted job may resume.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ResumeInspection {
    pub source_current_version: Option<FileVersion>,
    pub temp_exists: bool,
    pub temp_size: u64,
    pub temp_prefix_digest: Option<ContentDigest>,
    pub dest_current_version: Option<FileVersion>,
    pub dest_is_non_file: bool,
    pub resume_supported: bool,
}

/// Read-only reconciliation outcome after a lost commit confirmation.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ReconcileReport {
    FinalMatchesExpected {
        final_size: u64,
        final_digest: ContentDigest,
    },
    TempIntactFinalUntouched {
        temp_size: u64,
        temp_digest: ContentDigest,
    },
    FinalChangedUnexpectedly {
        actual_version: Option<FileVersion>,
    },
    BothMissing,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum AdapterFailureKind {
    Disconnected,
    OutOfSpace,
    PermissionDenied,
    SourceMissing,
    NotRegularFile,
    ResumeUnsupported,
    DestinationVersionMismatch,
    IoError,
}

/// Typed event returned by CORE's adapter to advance the transfer state machine.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AdapterEvent {
    pub op: OperationId,
    pub job_id: JobId,
    pub source_attempt: Option<AttemptId>,
    pub dest_attempt: Option<AttemptId>,
    pub kind: AdapterEventKind,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum AdapterEventKind {
    TempPrepared {
        confirmed_offset: u64,
        resume_supported: bool,
    },
    ChunkTransferred {
        offset: u64,
        bytes_written: u64,
        /// Optional cumulative digest of bytes `0..offset+bytes_written` on temp file.
        partial_digest: Option<ContentDigest>,
    },
    VerifiedBeforeCommit {
        current_source_version: FileVersion,
        source_digest: ContentDigest,
        temp_size: u64,
        temp_digest: ContentDigest,
    },
    CommitConfirmed {
        final_size: u64,
        final_digest: ContentDigest,
    },
    CommitResponseLost,
    ReconcileReported(ReconcileReport),
    ResumeInspected(ResumeInspection),
    OperationFailed {
        side: TransferSide,
        reason: AdapterFailureKind,
    },
    TempCleaned,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EventOutcome {
    Applied,
    IgnoredDuplicate,
    IgnoredStaleOperation,
    IgnoredStaleAttempt,
    IgnoredTerminalJob,
    UnknownJob,
}

/// Aggregate transfer status counts and byte totals.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct TransferSummary {
    pub total_jobs: usize,
    pub queued: usize,
    pub transferring: usize,
    pub verifying: usize,
    pub confirmed: usize,
    pub skipped: usize,
    pub paused: usize,
    pub interrupted: usize,
    pub cancelled: usize,
    pub uncertain: usize,
    pub failed: usize,
    pub total_bytes: u64,
    pub transferred_bytes: u64,
    pub confirmed_bytes: u64,
    pub progress_percent: u8,
}

/// Detailed internal job record.
pub struct TransferJob {
    pub id: JobId,
    pub source_path: RelPath,
    pub source_name: RawName,
    pub target_name: RawName,
    pub final_path: RelPath,
    pub temp_name: RawName,
    pub temp_path: RelPath,
    pub total_bytes: u64,
    pub verified_offset: u64,
    pub expected_source_version: FileVersion,
    pub observed_updated_source: Option<FileVersion>,
    pub overwrite_expected_version: Option<FileVersion>,
    pub verified_partial_digest: Option<ContentDigest>,
    pub verified_full_digest: Option<ContentDigest>,
    pub confirmed_final_digest: Option<ContentDigest>,
    pub status: JobStatus,
    pub temp_created: bool,
    pub source_rechecked: bool,
    pub integrity_confirmed: bool,
    pub final_confirmed: bool,
    active_op: Option<OperationId>,
    last_completed_op: Option<OperationId>,
    needs_resume_check: bool,
    /// The adapter was asked to create the temp file, even if nobody waited for its reply.
    temp_requested: bool,
    commit_dispatched: bool,
    awaiting_retry_commit_approval: bool,
}

impl TransferJob {
    pub fn progress_percent(&self) -> u8 {
        if self.total_bytes == 0 {
            return match self.status {
                JobStatus::Confirmed => 100,
                JobStatus::Verifying | JobStatus::Committing => 100,
                _ => 0,
            };
        }
        let pct = (u128::from(self.verified_offset) * 100) / u128::from(self.total_bytes);
        pct.min(100) as u8
    }

    pub const fn active_op(&self) -> Option<OperationId> {
        self.active_op
    }
}

impl fmt::Debug for TransferJob {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransferJob")
            .field("id", &self.id)
            .field("total_bytes", &self.total_bytes)
            .field("verified_offset", &self.verified_offset)
            .field("status", &self.status)
            .field("source_rechecked", &self.source_rechecked)
            .field("integrity_confirmed", &self.integrity_confirmed)
            .field("final_confirmed", &self.final_confirmed)
            .finish()
    }
}

/// Bounded transfer queue driving staged copy, verification, pause, cancel, and resume.
pub struct TransferQueue {
    transfer_id: TransferId,
    carrier_id: CarrierId,
    limits: TransferLimits,
    source_profile: ProfileId,
    source_attempt: AttemptId,
    source_project: ProjectId,
    source_root: RootId,
    source_labels: EndpointLabels,
    source_connected: bool,
    dest_profile: ProfileId,
    dest_attempt: AttemptId,
    dest_project: ProjectId,
    dest_root: RootId,
    dest_dir: RelPath,
    dest_labels: EndpointLabels,
    dest_connected: bool,
    jobs: Vec<TransferJob>,
    commands: VecDeque<AdapterCommand>,
    next_op_id: u64,
    started: bool,
}

impl TransferQueue {
    pub fn from_plan(
        transfer_id: TransferId,
        carrier_id: CarrierId,
        plan: &TransferPlan,
        limits: TransferLimits,
    ) -> Result<Self, FilesError> {
        limits.validate()?;
        if !plan.is_ready_to_start() {
            return Err(FilesError::PlanNotReady(
                "unresolved conflicts or space check failure",
            ));
        }
        if plan.items().len() > limits.max_jobs {
            return Err(FilesError::QueueLimitExceeded {
                max: limits.max_jobs,
            });
        }

        let source = plan.source();
        let dest = plan.dest();
        let mut jobs = Vec::with_capacity(plan.items().len());
        for (idx, item) in plan.items().iter().enumerate() {
            let job_id = JobId((idx as u64) + 1);
            let final_path = dest.dir.join(item.target_name.clone())?;
            let temp_name = RawName::from_str_checked(&format!(
                ".rootrunner-part-t{}-j{}.tmp",
                transfer_id.0, job_id.0
            ))?;
            let temp_path = dest.dir.join(temp_name.clone())?;
            let status = if matches!(item.resolution, ConflictResolution::Skip) {
                JobStatus::Skipped
            } else {
                JobStatus::Queued
            };
            jobs.push(TransferJob {
                id: job_id,
                source_path: item.source_path.clone(),
                source_name: item.source_name.clone(),
                target_name: item.target_name.clone(),
                final_path,
                temp_name,
                temp_path,
                total_bytes: item.size,
                verified_offset: 0,
                expected_source_version: item.source_version.clone(),
                observed_updated_source: None,
                overwrite_expected_version: item.overwrite_expected_version().cloned(),
                verified_partial_digest: None,
                verified_full_digest: None,
                confirmed_final_digest: None,
                status,
                temp_created: false,
                source_rechecked: false,
                integrity_confirmed: false,
                final_confirmed: false,
                active_op: None,
                last_completed_op: None,
                needs_resume_check: false,
                temp_requested: false,
                commit_dispatched: false,
                awaiting_retry_commit_approval: false,
            });
        }

        Ok(Self {
            transfer_id,
            carrier_id,
            limits,
            source_profile: source.profile,
            source_attempt: source.attempt,
            source_project: source.project.clone(),
            source_root: source.root.clone(),
            source_labels: source.labels.clone(),
            source_connected: true,
            dest_profile: dest.profile,
            dest_attempt: dest.attempt,
            dest_project: dest.project.clone(),
            dest_root: dest.root.clone(),
            dest_dir: dest.dir.clone(),
            dest_labels: dest.labels.clone(),
            dest_connected: true,
            jobs,
            commands: VecDeque::new(),
            next_op_id: 1,
            started: false,
        })
    }

    pub const fn transfer_id(&self) -> TransferId {
        self.transfer_id
    }

    pub const fn carrier_id(&self) -> CarrierId {
        self.carrier_id
    }

    pub const fn limits(&self) -> TransferLimits {
        self.limits
    }

    pub const fn source_attempt(&self) -> AttemptId {
        self.source_attempt
    }

    pub const fn dest_attempt(&self) -> AttemptId {
        self.dest_attempt
    }

    pub const fn source_connected(&self) -> bool {
        self.source_connected
    }

    pub const fn dest_connected(&self) -> bool {
        self.dest_connected
    }

    pub fn source_labels(&self) -> &EndpointLabels {
        &self.source_labels
    }

    pub fn dest_labels(&self) -> &EndpointLabels {
        &self.dest_labels
    }

    pub fn source_endpoint(&self) -> (ProfileId, &ProjectId, &RootId) {
        (self.source_profile, &self.source_project, &self.source_root)
    }

    pub fn dest_endpoint(&self) -> (ProfileId, &ProjectId, &RootId, &RelPath) {
        (
            self.dest_profile,
            &self.dest_project,
            &self.dest_root,
            &self.dest_dir,
        )
    }

    pub fn jobs(&self) -> &[TransferJob] {
        &self.jobs
    }

    pub fn job(&self, job_id: JobId) -> Option<&TransferJob> {
        self.jobs.iter().find(|j| j.id == job_id)
    }

    pub fn active_count(&self) -> usize {
        self.jobs.iter().filter(|j| j.status.is_active()).count()
    }

    pub fn pending_command_count(&self) -> usize {
        self.commands.len()
    }

    pub fn drain_commands(&mut self) -> Vec<AdapterCommand> {
        let drained: Vec<AdapterCommand> = self.commands.drain(..).collect();
        for cmd in &drained {
            self.mark_command_dispatched(cmd);
        }
        drained
    }

    pub fn pop_command(&mut self) -> Option<AdapterCommand> {
        let cmd = self.commands.pop_front()?;
        self.mark_command_dispatched(&cmd);
        Some(cmd)
    }

    fn mark_command_dispatched(&mut self, cmd: &AdapterCommand) {
        if let AdapterCommand::PrepareTemp { job_id, .. } = cmd
            && let Some(job) = self.jobs.iter_mut().find(|j| j.id == *job_id)
        {
            job.temp_requested = true;
        }
        if let AdapterCommand::CommitTempToFinal { op, job_id, .. } = cmd
            && let Some(job) = self.jobs.iter_mut().find(|j| j.id == *job_id)
            && job.active_op == Some(*op)
        {
            job.commit_dispatched = true;
        }
    }

    fn discard_undispatched_for_job(&mut self, job_id: JobId) {
        self.commands
            .retain(|c| c.job_id() != job_id || matches!(c, AdapterCommand::CleanupTemp { .. }));
    }

    /// Starts scheduling queued jobs up to `limits.max_concurrent`.
    pub fn start(&mut self) {
        self.started = true;
        self.schedule_more();
    }

    /// Pauses all active and queued jobs; clears active op IDs and drops undispatched commands.
    pub fn pause_all(&mut self) {
        self.started = false;
        let mut paused_ids = Vec::new();
        for job in &mut self.jobs {
            if matches!(
                job.status,
                JobStatus::Queued | JobStatus::PreparingTemp | JobStatus::Transferring
            ) {
                job.active_op = None;
                job.status = JobStatus::Paused;
                paused_ids.push(job.id);
            }
        }
        for job_id in paused_ids {
            self.discard_undispatched_for_job(job_id);
        }
    }

    pub fn pause_job(&mut self, job_id: JobId) -> Result<(), FilesError> {
        let idx = self.job_index(job_id)?;
        let job = &mut self.jobs[idx];
        match job.status {
            JobStatus::Queued | JobStatus::PreparingTemp | JobStatus::Transferring => {
                job.active_op = None;
                job.status = JobStatus::Paused;
                self.discard_undispatched_for_job(job_id);
                Ok(())
            }
            _ => Err(FilesError::InvalidJobState(
                "only queued or transferring jobs can be paused",
            )),
        }
    }

    /// Explicitly requests resuming a paused or interrupted job.
    ///
    /// If bytes were already written to a temp file, emits `InspectForResume` first
    /// to verify source version, partial digest, destination version, and resume support.
    pub fn request_resume(&mut self, job_id: JobId) -> Result<(), FilesError> {
        if !self.source_connected || !self.dest_connected {
            return Err(FilesError::InvalidJobState(
                "both source and destination attempts must be connected to resume",
            ));
        }
        let idx = self.job_index(job_id)?;
        let can_resume = match &self.jobs[idx].status {
            JobStatus::Paused => true,
            JobStatus::Interrupted {
                available_actions, ..
            } => available_actions.contains(&PostInterruptAction::VerifyAndResume),
            _ => false,
        };
        if !can_resume {
            return Err(FilesError::InvalidJobState(
                "job is not in a resumable state; choose an explicit recovery action",
            ));
        }

        self.jobs[idx].needs_resume_check = self.jobs[idx].temp_created;
        self.jobs[idx].status = JobStatus::Queued;
        self.started = true;
        self.schedule_more();
        Ok(())
    }

    /// Explicitly restarts an interrupted/paused job from byte 0 (optionally adopting
    /// a newly observed source version after source modification).
    pub fn restart_job_from_scratch(
        &mut self,
        job_id: JobId,
        adopt_updated_source: bool,
    ) -> Result<(), FilesError> {
        if !self.source_connected || !self.dest_connected {
            return Err(FilesError::InvalidJobState(
                "both source and destination attempts must be connected to restart",
            ));
        }
        let idx = self.job_index(job_id)?;
        if self.jobs[idx].status.is_terminal() {
            return Err(FilesError::InvalidJobState("cannot restart terminal job"));
        }
        if matches!(
            self.jobs[idx].status,
            JobStatus::Committing
                | JobStatus::Reconciling
                | JobStatus::Uncertain {
                    reason: UncertainReason::CommitConfirmationLost,
                    ..
                }
        ) {
            return Err(FilesError::InvalidJobState(
                "reconcile destination before restarting a job with an unconfirmed commit",
            ));
        }

        if adopt_updated_source {
            let updated = self.jobs[idx].observed_updated_source.as_ref().ok_or(
                FilesError::InvalidJobState("no updated source version recorded for job"),
            )?;
            let mut sum = updated.size;
            for (i, other) in self.jobs.iter().enumerate() {
                if i != idx && !matches!(other.status, JobStatus::Skipped | JobStatus::Cancelled) {
                    sum = sum
                        .checked_add(other.total_bytes)
                        .ok_or(FilesError::SizeOverflow)?;
                }
            }
        }

        self.discard_undispatched_for_job(job_id);
        if (self.jobs[idx].temp_created || self.jobs[idx].temp_requested) && self.dest_connected {
            let cleanup_op = self.alloc_op();
            self.commands.push_back(AdapterCommand::CleanupTemp {
                op: cleanup_op,
                transfer_id: self.transfer_id,
                job_id: self.jobs[idx].id,
                dest_attempt: self.dest_attempt,
                dest_root: self.dest_root.clone(),
                temp_path: self.jobs[idx].temp_path.clone(),
            });
        }

        let job = &mut self.jobs[idx];
        if adopt_updated_source {
            let updated = job
                .observed_updated_source
                .take()
                .ok_or(FilesError::InvalidJobState(
                    "no updated source version recorded for job",
                ))?;
            job.total_bytes = updated.size;
            job.expected_source_version = updated;
        }
        job.verified_offset = 0;
        job.verified_partial_digest = None;
        job.verified_full_digest = None;
        job.source_rechecked = false;
        job.integrity_confirmed = false;
        job.final_confirmed = false;
        job.temp_created = false;
        job.temp_requested = false;
        job.active_op = None;
        job.needs_resume_check = false;
        job.commit_dispatched = false;
        job.awaiting_retry_commit_approval = false;
        job.status = JobStatus::Queued;

        self.started = true;
        self.schedule_more();
        Ok(())
    }

    /// Applies an explicit user decision when a destination file changed mid-pause.
    pub fn resolve_interrupted_destination(
        &mut self,
        job_id: JobId,
        choice: InterruptedDestChoice,
    ) -> Result<(), FilesError> {
        let idx = self.job_index(job_id)?;
        let is_dest_changed = matches!(
            self.jobs[idx].status,
            JobStatus::Interrupted {
                reason: InterruptReason::DestinationChanged,
                ..
            }
        );
        if !is_dest_changed {
            return Err(FilesError::InvalidJobState(
                "job does not have a DestinationChanged interruption",
            ));
        }
        match choice {
            InterruptedDestChoice::Skip => {
                if (self.jobs[idx].temp_created || self.jobs[idx].temp_requested)
                    && self.dest_connected
                {
                    let cleanup_op = self.alloc_op();
                    self.commands.push_back(AdapterCommand::CleanupTemp {
                        op: cleanup_op,
                        transfer_id: self.transfer_id,
                        job_id: self.jobs[idx].id,
                        dest_attempt: self.dest_attempt,
                        dest_root: self.dest_root.clone(),
                        temp_path: self.jobs[idx].temp_path.clone(),
                    });
                }
                let job = &mut self.jobs[idx];
                job.active_op = None;
                job.temp_created = false;
                job.temp_requested = false;
                job.status = JobStatus::Skipped;
                Ok(())
            }
            InterruptedDestChoice::Rename(new_name) => {
                let new_final = self.dest_dir.join(new_name.clone())?;
                if self.source_profile == self.dest_profile
                    && self.source_project == self.dest_project
                    && self.source_root == self.dest_root
                    && new_final == self.jobs[idx].source_path
                {
                    return Err(FilesError::OverwriteForbiddenSameSourceAndDest);
                }
                let collides_with_sibling = self.jobs.iter().enumerate().any(|(i, other)| {
                    i != idx
                        && !matches!(other.status, JobStatus::Skipped | JobStatus::Cancelled)
                        && other.final_path == new_final
                });
                if collides_with_sibling {
                    return Err(FilesError::InvalidConflictResolution(
                        "target name collides with another job in this transfer queue",
                    ));
                }
                let job = &mut self.jobs[idx];
                job.target_name = new_name;
                job.final_path = new_final;
                job.overwrite_expected_version = None;
                job.status = JobStatus::Interrupted {
                    reason: InterruptReason::DestinationChanged,
                    needs_decision: false,
                    available_actions: vec![
                        PostInterruptAction::VerifyAndResume,
                        PostInterruptAction::RestartFromScratch,
                        PostInterruptAction::Cancel,
                    ],
                };
                Ok(())
            }
            InterruptedDestChoice::OverwriteVersion(new_expected) => {
                let job = &mut self.jobs[idx];
                job.overwrite_expected_version = Some(new_expected);
                job.status = JobStatus::Interrupted {
                    reason: InterruptReason::DestinationChanged,
                    needs_decision: false,
                    available_actions: vec![
                        PostInterruptAction::VerifyAndResume,
                        PostInterruptAction::RestartFromScratch,
                        PostInterruptAction::Cancel,
                    ],
                };
                Ok(())
            }
        }
    }

    /// Explicitly cancels one job, drops any undispatched commands for it, requests
    /// temp cleanup (never touches source), and invalidates its active operation ID.
    ///
    /// Once `CommitTempToFinal` has already been dispatched to the adapter (or while
    /// destination confirmation is uncertain), cancellation is refused rather than
    /// promising a rollback that cannot be guaranteed; await confirmation or reconcile.
    pub fn cancel_job(&mut self, job_id: JobId) -> Result<(), FilesError> {
        let idx = self.job_index(job_id)?;
        if self.jobs[idx].status.is_terminal() {
            return Ok(());
        }
        if matches!(self.jobs[idx].status, JobStatus::Committing)
            && self.jobs[idx].commit_dispatched
        {
            return Err(FilesError::InvalidJobState(
                "commit already dispatched; await confirmation or reconcile destination",
            ));
        }
        if matches!(
            self.jobs[idx].status,
            JobStatus::Reconciling
                | JobStatus::Uncertain {
                    reason: UncertainReason::CommitConfirmationLost,
                    ..
                }
        ) {
            return Err(FilesError::InvalidJobState(
                "commit outcome is uncertain; reconcile destination before cancelling",
            ));
        }

        self.discard_undispatched_for_job(job_id);
        let need_cleanup =
            (self.jobs[idx].temp_created || self.jobs[idx].temp_requested) && self.dest_connected;
        let temp_path = self.jobs[idx].temp_path.clone();
        self.jobs[idx].active_op = None;
        self.jobs[idx].commit_dispatched = false;
        self.jobs[idx].awaiting_retry_commit_approval = false;
        self.jobs[idx].status = JobStatus::Cancelled;
        if need_cleanup {
            let op = self.alloc_op();
            self.commands.push_back(AdapterCommand::CleanupTemp {
                op,
                transfer_id: self.transfer_id,
                job_id,
                dest_attempt: self.dest_attempt,
                dest_root: self.dest_root.clone(),
                temp_path,
            });
        }
        self.schedule_more();
        Ok(())
    }

    pub fn cancel_all(&mut self) {
        self.started = false;
        let ids: Vec<JobId> = self
            .jobs
            .iter()
            .filter(|j| !j.status.is_terminal())
            .map(|j| j.id)
            .collect();
        for id in ids {
            let _ = self.cancel_job(id);
        }
    }

    /// Explicitly requests read-only destination reconciliation for an `Uncertain` job.
    pub fn request_reconcile(&mut self, job_id: JobId) -> Result<(), FilesError> {
        if !self.dest_connected {
            return Err(FilesError::InvalidJobState(
                "destination must be connected to reconcile",
            ));
        }
        let idx = self.job_index(job_id)?;
        if !matches!(self.jobs[idx].status, JobStatus::Uncertain { .. }) {
            return Err(FilesError::ReconcileNotRequired);
        }
        if self.active_count() >= self.limits.max_concurrent {
            return Err(FilesError::InvalidJobState(
                "concurrency limit reached; wait or pause an active job before reconciling",
            ));
        }
        let expected_digest =
            self.jobs[idx]
                .verified_full_digest
                .clone()
                .ok_or(FilesError::InvalidJobState(
                    "missing verified digest for reconciliation",
                ))?;
        let op = self.alloc_op();
        let job = &mut self.jobs[idx];
        job.active_op = Some(op);
        job.status = JobStatus::Reconciling;
        self.commands.push_back(AdapterCommand::ReconcileFinal {
            op,
            transfer_id: self.transfer_id,
            job_id: job.id,
            dest_attempt: self.dest_attempt,
            dest_root: self.dest_root.clone(),
            temp_path: job.temp_path.clone(),
            final_path: job.final_path.clone(),
            expected_bytes: job.total_bytes,
            expected_digest,
            overwrite_expected_version: job.overwrite_expected_version.clone(),
        });
        Ok(())
    }

    /// Explicitly approves retrying final commit after reconciliation confirmed
    /// that the temporary file is intact and the final destination is still untouched.
    pub fn confirm_retry_commit(&mut self, job_id: JobId) -> Result<(), FilesError> {
        if !self.dest_connected {
            return Err(FilesError::InvalidJobState(
                "destination must be connected to commit",
            ));
        }
        let idx = self.job_index(job_id)?;
        if !self.jobs[idx].awaiting_retry_commit_approval {
            return Err(FilesError::InvalidJobState(
                "retry commit is only permitted after reconciliation confirms temp intact",
            ));
        }
        if self.active_count() >= self.limits.max_concurrent {
            return Err(FilesError::InvalidJobState(
                "concurrency limit reached; wait or pause an active job before committing",
            ));
        }
        let op = self.alloc_op();
        let job = &mut self.jobs[idx];
        job.awaiting_retry_commit_approval = false;
        job.commit_dispatched = false;
        job.active_op = Some(op);
        job.status = JobStatus::Committing;
        self.commands.push_back(AdapterCommand::CommitTempToFinal {
            op,
            transfer_id: self.transfer_id,
            job_id: job.id,
            dest_attempt: self.dest_attempt,
            dest_root: self.dest_root.clone(),
            temp_path: job.temp_path.clone(),
            final_path: job.final_path.clone(),
            overwrite_expected_version: job.overwrite_expected_version.clone(),
        });
        Ok(())
    }

    /// Handles connection loss on either source or destination (or both if same attempt).
    ///
    /// - If only the source disconnects while a job is already in `Committing` or
    ///   `Reconciling`, the destination-only finalization is kept alive so a pending
    ///   confirmation is never lost or misreported as an interrupted transfer.
    /// - If the destination disconnects while a dispatched `CommitTempToFinal` is in
    ///   flight, the job becomes `Uncertain` so the user reconciles rather than blindly
    ///   repeating an overwrite.
    pub fn on_attempt_lost(&mut self, attempt: AttemptId) {
        let lost_src = self.source_attempt == attempt;
        let lost_dst = self.dest_attempt == attempt;
        if !lost_src && !lost_dst {
            return;
        }
        if lost_src {
            self.source_connected = false;
        }
        if lost_dst {
            self.dest_connected = false;
        }
        self.started = false;

        let mut discard_ids = Vec::new();
        for job in &mut self.jobs {
            if !job.status.is_active() {
                continue;
            }
            if matches!(job.status, JobStatus::Committing) {
                if lost_dst {
                    job.active_op = None;
                    discard_ids.push(job.id);
                    if job.commit_dispatched {
                        job.commit_dispatched = false;
                        job.status = JobStatus::Uncertain {
                            reason: UncertainReason::CommitConfirmationLost,
                            available_actions: vec![PostInterruptAction::ReconcileDestination],
                        };
                    } else {
                        job.source_rechecked = false;
                        job.integrity_confirmed = false;
                        job.status = JobStatus::Interrupted {
                            reason: InterruptReason::DestinationDisconnected,
                            needs_decision: false,
                            available_actions: vec![
                                PostInterruptAction::VerifyAndResume,
                                PostInterruptAction::RestartFromScratch,
                                PostInterruptAction::Cancel,
                            ],
                        };
                    }
                }
                continue;
            }
            if matches!(job.status, JobStatus::Reconciling) {
                if lost_dst {
                    job.active_op = None;
                    discard_ids.push(job.id);
                    job.status = JobStatus::Uncertain {
                        reason: UncertainReason::CommitConfirmationLost,
                        available_actions: vec![PostInterruptAction::ReconcileDestination],
                    };
                }
                continue;
            }

            job.active_op = None;
            discard_ids.push(job.id);
            let reason = if lost_src {
                InterruptReason::SourceDisconnected
            } else {
                InterruptReason::DestinationDisconnected
            };
            job.status = JobStatus::Interrupted {
                reason,
                needs_decision: false,
                available_actions: vec![
                    PostInterruptAction::VerifyAndResume,
                    PostInterruptAction::RestartFromScratch,
                    PostInterruptAction::Cancel,
                ],
            };
        }
        for job_id in discard_ids {
            self.discard_undispatched_for_job(job_id);
        }
    }

    /// Rebinds source side to a fresh attempt after reconnect.
    ///
    /// Never auto-starts jobs in the background; destination-only `Committing` and
    /// `Reconciling` operations remain intact.
    pub fn rebind_source_attempt(&mut self, new_attempt: AttemptId) -> Result<(), FilesError> {
        if new_attempt.profile() != self.source_profile {
            return Err(FilesError::AttemptProfileMismatch {
                expected: self.source_profile,
                actual: new_attempt.profile(),
            });
        }
        if self.source_attempt != new_attempt {
            self.source_attempt = new_attempt;
            self.source_connected = true;
            let mut discard_ids = Vec::new();
            for job in &mut self.jobs {
                if job.status.is_active()
                    && !matches!(job.status, JobStatus::Committing | JobStatus::Reconciling)
                {
                    job.active_op = None;
                    discard_ids.push(job.id);
                    job.status = JobStatus::Interrupted {
                        reason: InterruptReason::SourceDisconnected,
                        needs_decision: false,
                        available_actions: vec![
                            PostInterruptAction::VerifyAndResume,
                            PostInterruptAction::RestartFromScratch,
                            PostInterruptAction::Cancel,
                        ],
                    };
                }
            }
            for job_id in discard_ids {
                self.discard_undispatched_for_job(job_id);
            }
            self.started = false;
        }
        Ok(())
    }

    /// Rebinds destination side to a fresh attempt after reconnect.
    ///
    /// Never auto-starts jobs in the background; user must explicitly resume or reconcile.
    pub fn rebind_dest_attempt(&mut self, new_attempt: AttemptId) -> Result<(), FilesError> {
        if new_attempt.profile() != self.dest_profile {
            return Err(FilesError::AttemptProfileMismatch {
                expected: self.dest_profile,
                actual: new_attempt.profile(),
            });
        }
        if self.dest_attempt != new_attempt {
            self.dest_attempt = new_attempt;
            self.dest_connected = true;
            let mut discard_ids = Vec::new();
            for job in &mut self.jobs {
                if job.status.is_active() {
                    job.active_op = None;
                    discard_ids.push(job.id);
                    if (matches!(job.status, JobStatus::Committing) && job.commit_dispatched)
                        || matches!(job.status, JobStatus::Reconciling)
                    {
                        job.commit_dispatched = false;
                        job.status = JobStatus::Uncertain {
                            reason: UncertainReason::CommitConfirmationLost,
                            available_actions: vec![PostInterruptAction::ReconcileDestination],
                        };
                    } else {
                        job.commit_dispatched = false;
                        job.source_rechecked = false;
                        job.integrity_confirmed = false;
                        job.status = JobStatus::Interrupted {
                            reason: InterruptReason::DestinationDisconnected,
                            needs_decision: false,
                            available_actions: vec![
                                PostInterruptAction::VerifyAndResume,
                                PostInterruptAction::RestartFromScratch,
                                PostInterruptAction::Cancel,
                            ],
                        };
                    }
                }
            }
            for job_id in discard_ids {
                self.discard_undispatched_for_job(job_id);
            }
            self.started = false;
        }
        Ok(())
    }

    /// Applies one adapter event with strict attempt, operation ID, and idempotency guards.
    pub fn apply_event(&mut self, event: AdapterEvent) -> EventOutcome {
        let Some(idx) = self.jobs.iter().position(|j| j.id == event.job_id) else {
            return EventOutcome::UnknownJob;
        };

        if let Some(src_att) = event.source_attempt
            && src_att != self.source_attempt
        {
            return EventOutcome::IgnoredStaleAttempt;
        }
        if let Some(dst_att) = event.dest_attempt
            && dst_att != self.dest_attempt
        {
            return EventOutcome::IgnoredStaleAttempt;
        }

        if matches!(event.kind, AdapterEventKind::TempCleaned) {
            return EventOutcome::Applied;
        }

        if self.jobs[idx].status.is_terminal() {
            if self.jobs[idx].last_completed_op == Some(event.op) {
                return EventOutcome::IgnoredDuplicate;
            }
            return EventOutcome::IgnoredTerminalJob;
        }

        if self.jobs[idx].active_op != Some(event.op) {
            if self.jobs[idx].last_completed_op == Some(event.op) {
                return EventOutcome::IgnoredDuplicate;
            }
            return EventOutcome::IgnoredStaleOperation;
        }

        let outcome = match event.kind {
            AdapterEventKind::TempPrepared {
                confirmed_offset,
                resume_supported,
            } => self.handle_temp_prepared(idx, event.op, confirmed_offset, resume_supported),
            AdapterEventKind::ChunkTransferred {
                offset,
                bytes_written,
                partial_digest,
            } => {
                self.handle_chunk_transferred(idx, event.op, offset, bytes_written, partial_digest)
            }
            AdapterEventKind::VerifiedBeforeCommit {
                current_source_version,
                source_digest,
                temp_size,
                temp_digest,
            } => self.handle_verified_before_commit(
                idx,
                event.op,
                current_source_version,
                source_digest,
                temp_size,
                temp_digest,
            ),
            AdapterEventKind::CommitConfirmed {
                final_size,
                final_digest,
            } => self.handle_commit_confirmed(idx, event.op, final_size, final_digest),
            AdapterEventKind::CommitResponseLost => self.handle_commit_response_lost(idx, event.op),
            AdapterEventKind::ReconcileReported(report) => {
                self.handle_reconcile_reported(idx, event.op, report)
            }
            AdapterEventKind::ResumeInspected(inspection) => {
                self.handle_resume_inspected(idx, event.op, inspection)
            }
            AdapterEventKind::OperationFailed { side, reason } => {
                self.handle_operation_failed(idx, event.op, side, reason)
            }
            AdapterEventKind::TempCleaned => EventOutcome::Applied,
        };

        if self.started {
            self.schedule_more();
        }
        outcome
    }

    pub fn summary(&self) -> TransferSummary {
        let mut s = TransferSummary {
            total_jobs: self.jobs.len(),
            queued: 0,
            transferring: 0,
            verifying: 0,
            confirmed: 0,
            skipped: 0,
            paused: 0,
            interrupted: 0,
            cancelled: 0,
            uncertain: 0,
            failed: 0,
            total_bytes: 0,
            transferred_bytes: 0,
            confirmed_bytes: 0,
            progress_percent: 0,
        };

        for job in &self.jobs {
            match job.status {
                JobStatus::Queued => s.queued += 1,
                JobStatus::PreparingTemp | JobStatus::Transferring => s.transferring += 1,
                JobStatus::Verifying
                | JobStatus::Committing
                | JobStatus::Reconciling
                | JobStatus::CheckingResume => s.verifying += 1,
                JobStatus::Confirmed => s.confirmed += 1,
                JobStatus::Skipped => s.skipped += 1,
                JobStatus::Paused => s.paused += 1,
                JobStatus::Interrupted { .. } => s.interrupted += 1,
                JobStatus::Cancelled => s.cancelled += 1,
                JobStatus::Uncertain { .. } => s.uncertain += 1,
                JobStatus::Failed { .. } => s.failed += 1,
            }
            if !matches!(job.status, JobStatus::Skipped | JobStatus::Cancelled) {
                s.total_bytes = s.total_bytes.saturating_add(job.total_bytes);
                s.transferred_bytes = s
                    .transferred_bytes
                    .saturating_add(job.verified_offset.min(job.total_bytes));
            }
            if matches!(job.status, JobStatus::Confirmed) {
                s.confirmed_bytes = s.confirmed_bytes.saturating_add(job.total_bytes);
            }
        }

        let active_jobs = s.total_jobs.saturating_sub(s.skipped + s.cancelled);
        s.progress_percent = if s.total_bytes > 0 {
            ((u128::from(s.transferred_bytes) * 100) / u128::from(s.total_bytes)).min(100) as u8
        } else if active_jobs > 0 && s.confirmed == active_jobs {
            100
        } else {
            0
        };
        s
    }

    /// Strictly sanitized public visual state for the 3D flash drive during/after transfer.
    pub fn public_carrier_view(&self) -> PublicCarrierView {
        let summary = self.summary();
        let active_non_skipped = summary
            .total_jobs
            .saturating_sub(summary.skipped + summary.cancelled);

        let (visual_state, indicator, progress_percent) =
            if summary.uncertain > 0 || summary.interrupted > 0 || summary.failed > 0 {
                (
                    CarrierVisualState::NeedsAttention,
                    CarrierIndicator::AttentionRed,
                    Some(summary.progress_percent),
                )
            } else if summary.transferring > 0 || summary.verifying > 0 || summary.queued > 0 {
                (
                    CarrierVisualState::Transferring,
                    CarrierIndicator::ActiveCyan,
                    Some(summary.progress_percent),
                )
            } else if summary.paused > 0 {
                (
                    CarrierVisualState::Paused,
                    CarrierIndicator::PausedAmber,
                    Some(summary.progress_percent),
                )
            } else if active_non_skipped > 0 && summary.confirmed == active_non_skipped {
                (
                    CarrierVisualState::Completed,
                    CarrierIndicator::VerifiedGreen,
                    Some(100),
                )
            } else {
                (CarrierVisualState::Empty, CarrierIndicator::Off, None)
            };

        PublicCarrierView {
            carrier_id: self.carrier_id,
            visual_state,
            has_items: summary.total_jobs > 0,
            progress_percent,
            indicator,
        }
    }

    fn handle_temp_prepared(
        &mut self,
        idx: usize,
        op: OperationId,
        confirmed_offset: u64,
        resume_supported: bool,
    ) -> EventOutcome {
        if !matches!(self.jobs[idx].status, JobStatus::PreparingTemp) {
            return EventOutcome::IgnoredStaleOperation;
        }
        let expected_offset = self.jobs[idx].verified_offset;
        if expected_offset > 0 && (!resume_supported || confirmed_offset != expected_offset) {
            self.jobs[idx].active_op = None;
            self.jobs[idx].last_completed_op = Some(op);
            self.jobs[idx].status = JobStatus::Interrupted {
                reason: if !resume_supported {
                    InterruptReason::ResumeUnsupported
                } else {
                    InterruptReason::PartialFileChanged
                },
                needs_decision: true,
                available_actions: vec![
                    PostInterruptAction::RestartFromScratch,
                    PostInterruptAction::Cancel,
                ],
            };
            return EventOutcome::Applied;
        }
        if confirmed_offset > self.jobs[idx].total_bytes {
            self.jobs[idx].active_op = None;
            self.jobs[idx].last_completed_op = Some(op);
            self.jobs[idx].status = JobStatus::Interrupted {
                reason: InterruptReason::PartialFileChanged,
                needs_decision: true,
                available_actions: vec![
                    PostInterruptAction::RestartFromScratch,
                    PostInterruptAction::Cancel,
                ],
            };
            return EventOutcome::Applied;
        }

        self.jobs[idx].temp_created = true;
        self.jobs[idx].last_completed_op = Some(op);
        self.jobs[idx].verified_offset = confirmed_offset;
        self.jobs[idx].status = JobStatus::Transferring;
        self.enqueue_next_transfer_or_verify(idx);
        EventOutcome::Applied
    }

    fn handle_chunk_transferred(
        &mut self,
        idx: usize,
        op: OperationId,
        offset: u64,
        bytes_written: u64,
        partial_digest: Option<ContentDigest>,
    ) -> EventOutcome {
        if !matches!(self.jobs[idx].status, JobStatus::Transferring) {
            return EventOutcome::IgnoredStaleOperation;
        }
        let current = self.jobs[idx].verified_offset;
        // Idempotent replay check: never double-count bytes.
        if offset < current {
            return EventOutcome::IgnoredDuplicate;
        }
        if offset != current {
            self.jobs[idx].active_op = None;
            self.jobs[idx].last_completed_op = Some(op);
            self.jobs[idx].status = JobStatus::Interrupted {
                reason: InterruptReason::IoError,
                needs_decision: true,
                available_actions: vec![
                    PostInterruptAction::VerifyAndResume,
                    PostInterruptAction::RestartFromScratch,
                    PostInterruptAction::Cancel,
                ],
            };
            return EventOutcome::Applied;
        }
        // Premature EOF / zero-progress short read (e.g. source shrank mid-transfer):
        // stop immediately instead of re-requesting the same offset in a loop.
        if bytes_written == 0 && current < self.jobs[idx].total_bytes {
            self.jobs[idx].active_op = None;
            self.jobs[idx].last_completed_op = Some(op);
            self.jobs[idx].status = JobStatus::Interrupted {
                reason: InterruptReason::IoError,
                needs_decision: true,
                available_actions: vec![
                    PostInterruptAction::VerifyAndResume,
                    PostInterruptAction::RestartFromScratch,
                    PostInterruptAction::Cancel,
                ],
            };
            return EventOutcome::Applied;
        }

        let Some(new_offset) = current.checked_add(bytes_written) else {
            self.jobs[idx].active_op = None;
            self.jobs[idx].status = JobStatus::Failed {
                reason: TransferFailureReason::IoError,
            };
            return EventOutcome::Applied;
        };
        if new_offset > self.jobs[idx].total_bytes {
            self.jobs[idx].active_op = None;
            self.jobs[idx].status = JobStatus::Failed {
                reason: TransferFailureReason::IntegrityMismatch,
            };
            return EventOutcome::Applied;
        }

        self.jobs[idx].verified_offset = new_offset;
        if let Some(digest) = partial_digest {
            self.jobs[idx].verified_partial_digest = Some(digest);
        }
        self.jobs[idx].last_completed_op = Some(op);
        self.enqueue_next_transfer_or_verify(idx);
        EventOutcome::Applied
    }

    fn handle_verified_before_commit(
        &mut self,
        idx: usize,
        op: OperationId,
        current_source_version: FileVersion,
        source_digest: ContentDigest,
        temp_size: u64,
        temp_digest: ContentDigest,
    ) -> EventOutcome {
        if !matches!(self.jobs[idx].status, JobStatus::Verifying) {
            return EventOutcome::IgnoredStaleOperation;
        }
        self.jobs[idx].last_completed_op = Some(op);

        // 1. Re-check source did not change during transfer.
        if !self.jobs[idx]
            .expected_source_version
            .matches(&current_source_version)
        {
            self.jobs[idx].active_op = None;
            self.jobs[idx].observed_updated_source = Some(current_source_version);
            self.jobs[idx].status = JobStatus::Interrupted {
                reason: InterruptReason::SourceModified,
                needs_decision: true,
                available_actions: vec![
                    PostInterruptAction::RestartWithUpdatedSource,
                    PostInterruptAction::Cancel,
                ],
            };
            return EventOutcome::Applied;
        }

        // 2. Verify temp file size and digest against source digest.
        if temp_size != self.jobs[idx].total_bytes || temp_digest != source_digest {
            self.jobs[idx].active_op = None;
            self.jobs[idx].status = JobStatus::Failed {
                reason: TransferFailureReason::IntegrityMismatch,
            };
            return EventOutcome::Applied;
        }

        // 3. Emit final commit from temp to final destination.
        let commit_op = self.alloc_op();
        let job = &mut self.jobs[idx];
        job.source_rechecked = true;
        job.integrity_confirmed = true;
        job.verified_full_digest = Some(temp_digest);
        job.commit_dispatched = false;
        job.active_op = Some(commit_op);
        job.status = JobStatus::Committing;
        self.commands.push_back(AdapterCommand::CommitTempToFinal {
            op: commit_op,
            transfer_id: self.transfer_id,
            job_id: job.id,
            dest_attempt: self.dest_attempt,
            dest_root: self.dest_root.clone(),
            temp_path: job.temp_path.clone(),
            final_path: job.final_path.clone(),
            overwrite_expected_version: job.overwrite_expected_version.clone(),
        });
        EventOutcome::Applied
    }

    fn handle_commit_confirmed(
        &mut self,
        idx: usize,
        op: OperationId,
        final_size: u64,
        final_digest: ContentDigest,
    ) -> EventOutcome {
        if !matches!(self.jobs[idx].status, JobStatus::Committing) {
            return EventOutcome::IgnoredStaleOperation;
        }
        self.jobs[idx].last_completed_op = Some(op);
        self.jobs[idx].active_op = None;
        self.jobs[idx].commit_dispatched = false;

        let expected_ok = final_size == self.jobs[idx].total_bytes
            && self.jobs[idx].source_rechecked
            && self.jobs[idx].integrity_confirmed
            && self.jobs[idx].verified_full_digest.as_ref() == Some(&final_digest);

        if !expected_ok {
            self.jobs[idx].status = JobStatus::Failed {
                reason: TransferFailureReason::IntegrityMismatch,
            };
            return EventOutcome::Applied;
        }

        self.jobs[idx].final_confirmed = true;
        self.jobs[idx].temp_created = false;
        self.jobs[idx].confirmed_final_digest = Some(final_digest);
        self.jobs[idx].status = JobStatus::Confirmed;
        EventOutcome::Applied
    }

    fn handle_commit_response_lost(&mut self, idx: usize, op: OperationId) -> EventOutcome {
        if !matches!(self.jobs[idx].status, JobStatus::Committing) {
            return EventOutcome::IgnoredStaleOperation;
        }
        self.jobs[idx].last_completed_op = Some(op);
        self.jobs[idx].active_op = None;
        self.jobs[idx].commit_dispatched = false;
        self.jobs[idx].status = JobStatus::Uncertain {
            reason: UncertainReason::CommitConfirmationLost,
            available_actions: vec![PostInterruptAction::ReconcileDestination],
        };
        EventOutcome::Applied
    }

    fn handle_reconcile_reported(
        &mut self,
        idx: usize,
        op: OperationId,
        report: ReconcileReport,
    ) -> EventOutcome {
        if !matches!(self.jobs[idx].status, JobStatus::Reconciling) {
            return EventOutcome::IgnoredStaleOperation;
        }
        self.jobs[idx].last_completed_op = Some(op);
        self.jobs[idx].active_op = None;

        match report {
            ReconcileReport::FinalMatchesExpected {
                final_size,
                final_digest,
            } => {
                if final_size == self.jobs[idx].total_bytes
                    && self.jobs[idx].verified_full_digest.as_ref() == Some(&final_digest)
                {
                    self.jobs[idx].final_confirmed = true;
                    self.jobs[idx].temp_created = false;
                    self.jobs[idx].confirmed_final_digest = Some(final_digest);
                    self.jobs[idx].status = JobStatus::Confirmed;
                } else {
                    self.jobs[idx].status = JobStatus::Failed {
                        reason: TransferFailureReason::IntegrityMismatch,
                    };
                }
            }
            ReconcileReport::TempIntactFinalUntouched {
                temp_size,
                temp_digest,
            } => {
                if temp_size == self.jobs[idx].total_bytes
                    && self.jobs[idx].verified_full_digest.as_ref() == Some(&temp_digest)
                {
                    self.jobs[idx].awaiting_retry_commit_approval = true;
                    self.jobs[idx].status = JobStatus::Uncertain {
                        reason: UncertainReason::TempIntactAwaitingCommitDecision,
                        available_actions: vec![
                            PostInterruptAction::ConfirmRetryCommit,
                            PostInterruptAction::Cancel,
                        ],
                    };
                } else {
                    self.jobs[idx].status = JobStatus::Interrupted {
                        reason: InterruptReason::PartialFileChanged,
                        needs_decision: true,
                        available_actions: vec![
                            PostInterruptAction::RestartFromScratch,
                            PostInterruptAction::Cancel,
                        ],
                    };
                }
            }
            ReconcileReport::FinalChangedUnexpectedly { .. } => {
                self.jobs[idx].status = JobStatus::Failed {
                    reason: TransferFailureReason::DestinationDrifted,
                };
            }
            ReconcileReport::BothMissing => {
                self.jobs[idx].temp_created = false;
                self.jobs[idx].status = JobStatus::Interrupted {
                    reason: InterruptReason::IoError,
                    needs_decision: true,
                    available_actions: vec![
                        PostInterruptAction::RestartFromScratch,
                        PostInterruptAction::Cancel,
                    ],
                };
            }
        }
        EventOutcome::Applied
    }

    fn handle_resume_inspected(
        &mut self,
        idx: usize,
        op: OperationId,
        inspection: ResumeInspection,
    ) -> EventOutcome {
        if !matches!(self.jobs[idx].status, JobStatus::CheckingResume) {
            return EventOutcome::IgnoredStaleOperation;
        }
        self.jobs[idx].last_completed_op = Some(op);
        self.jobs[idx].active_op = None;

        // 1. Source must still exist and match expected version.
        let Some(src_ver) = inspection.source_current_version else {
            self.jobs[idx].status = JobStatus::Failed {
                reason: TransferFailureReason::SourceMissing,
            };
            return EventOutcome::Applied;
        };
        if !self.jobs[idx].expected_source_version.matches(&src_ver) {
            self.jobs[idx].observed_updated_source = Some(src_ver);
            self.jobs[idx].status = JobStatus::Interrupted {
                reason: InterruptReason::SourceModified,
                needs_decision: true,
                available_actions: vec![
                    PostInterruptAction::RestartWithUpdatedSource,
                    PostInterruptAction::Cancel,
                ],
            };
            return EventOutcome::Applied;
        }

        // 2. Destination must not have drifted.
        let dest_drifted = inspection.dest_is_non_file
            || match (
                &self.jobs[idx].overwrite_expected_version,
                &inspection.dest_current_version,
            ) {
                (None, None) => false,
                (Some(exp), Some(cur)) => !exp.matches(cur),
                _ => true,
            };
        if dest_drifted {
            self.jobs[idx].status = JobStatus::Interrupted {
                reason: InterruptReason::DestinationChanged,
                needs_decision: true,
                available_actions: vec![
                    PostInterruptAction::ResolveDestinationConflict,
                    PostInterruptAction::Skip,
                    PostInterruptAction::Cancel,
                ],
            };
            return EventOutcome::Applied;
        }

        // 3. Server/adapter must support resume.
        if !inspection.resume_supported {
            self.jobs[idx].status = JobStatus::Interrupted {
                reason: InterruptReason::ResumeUnsupported,
                needs_decision: true,
                available_actions: vec![
                    PostInterruptAction::RestartFromScratch,
                    PostInterruptAction::Cancel,
                ],
            };
            return EventOutcome::Applied;
        }

        // 4. Temp partial file must match verified offset and verified partial digest.
        let partial_ok = inspection.temp_exists
            && inspection.temp_size == self.jobs[idx].verified_offset
            && match (
                &self.jobs[idx].verified_partial_digest,
                &inspection.temp_prefix_digest,
            ) {
                (Some(expected), Some(actual)) => expected == actual,
                (None, _) if self.jobs[idx].verified_offset == 0 => true,
                _ => false,
            };
        if !partial_ok {
            self.jobs[idx].status = JobStatus::Interrupted {
                reason: InterruptReason::PartialFileChanged,
                needs_decision: true,
                available_actions: vec![
                    PostInterruptAction::RestartFromScratch,
                    PostInterruptAction::Cancel,
                ],
            };
            return EventOutcome::Applied;
        }

        // All checks confirmed: safely resume from verified_offset.
        let prepare_op = self.alloc_op();
        let job = &mut self.jobs[idx];
        job.active_op = Some(prepare_op);
        job.status = JobStatus::PreparingTemp;
        self.commands.push_back(AdapterCommand::PrepareTemp {
            op: prepare_op,
            transfer_id: self.transfer_id,
            job_id: job.id,
            dest_attempt: self.dest_attempt,
            dest_root: self.dest_root.clone(),
            dest_dir: self.dest_dir.clone(),
            temp_name: job.temp_name.clone(),
            resume_offset: Some(job.verified_offset),
            expected_total_bytes: job.total_bytes,
        });
        EventOutcome::Applied
    }

    fn handle_operation_failed(
        &mut self,
        idx: usize,
        op: OperationId,
        side: TransferSide,
        reason: AdapterFailureKind,
    ) -> EventOutcome {
        self.jobs[idx].last_completed_op = Some(op);
        let was_committing = matches!(self.jobs[idx].status, JobStatus::Committing);
        let was_reconciling = matches!(self.jobs[idx].status, JobStatus::Reconciling);
        let was_dispatched = self.jobs[idx].commit_dispatched;
        let commit_outcome_unknown = (was_committing && was_dispatched) || was_reconciling;
        self.jobs[idx].active_op = None;
        self.jobs[idx].commit_dispatched = false;

        match reason {
            AdapterFailureKind::Disconnected => {
                if commit_outcome_unknown {
                    if side == TransferSide::Destination || was_reconciling || was_committing {
                        self.dest_connected = false;
                    } else {
                        self.source_connected = false;
                    }
                    self.jobs[idx].status = JobStatus::Uncertain {
                        reason: UncertainReason::CommitConfirmationLost,
                        available_actions: vec![PostInterruptAction::ReconcileDestination],
                    };
                } else {
                    if side == TransferSide::Source {
                        self.source_connected = false;
                    } else {
                        self.dest_connected = false;
                    }
                    if was_committing {
                        self.jobs[idx].source_rechecked = false;
                        self.jobs[idx].integrity_confirmed = false;
                    }
                    self.jobs[idx].status = JobStatus::Interrupted {
                        reason: if side == TransferSide::Source {
                            InterruptReason::SourceDisconnected
                        } else {
                            InterruptReason::DestinationDisconnected
                        },
                        needs_decision: false,
                        available_actions: vec![
                            PostInterruptAction::VerifyAndResume,
                            PostInterruptAction::RestartFromScratch,
                            PostInterruptAction::Cancel,
                        ],
                    };
                }
            }
            AdapterFailureKind::OutOfSpace => {
                self.jobs[idx].status = JobStatus::Interrupted {
                    reason: InterruptReason::OutOfSpace,
                    needs_decision: true,
                    available_actions: vec![
                        PostInterruptAction::VerifyAndResume,
                        PostInterruptAction::RestartFromScratch,
                        PostInterruptAction::Cancel,
                    ],
                };
            }
            AdapterFailureKind::ResumeUnsupported => {
                self.jobs[idx].status = JobStatus::Interrupted {
                    reason: InterruptReason::ResumeUnsupported,
                    needs_decision: true,
                    available_actions: vec![
                        PostInterruptAction::RestartFromScratch,
                        PostInterruptAction::Cancel,
                    ],
                };
            }
            AdapterFailureKind::DestinationVersionMismatch => {
                self.jobs[idx].status = JobStatus::Failed {
                    reason: TransferFailureReason::DestinationDrifted,
                };
            }
            AdapterFailureKind::PermissionDenied => {
                if was_reconciling {
                    self.jobs[idx].status = JobStatus::Uncertain {
                        reason: UncertainReason::CommitConfirmationLost,
                        available_actions: vec![PostInterruptAction::ReconcileDestination],
                    };
                } else {
                    self.jobs[idx].status = JobStatus::Failed {
                        reason: TransferFailureReason::PermissionDenied,
                    };
                }
            }
            AdapterFailureKind::SourceMissing => {
                self.jobs[idx].status = JobStatus::Failed {
                    reason: TransferFailureReason::SourceMissing,
                };
            }
            AdapterFailureKind::NotRegularFile => {
                self.jobs[idx].status = JobStatus::Failed {
                    reason: TransferFailureReason::NotRegularFile,
                };
            }
            AdapterFailureKind::IoError => {
                if commit_outcome_unknown {
                    self.jobs[idx].status = JobStatus::Uncertain {
                        reason: UncertainReason::CommitConfirmationLost,
                        available_actions: vec![PostInterruptAction::ReconcileDestination],
                    };
                } else {
                    if was_committing {
                        self.jobs[idx].source_rechecked = false;
                        self.jobs[idx].integrity_confirmed = false;
                    }
                    self.jobs[idx].status = JobStatus::Interrupted {
                        reason: InterruptReason::IoError,
                        needs_decision: true,
                        available_actions: vec![
                            PostInterruptAction::VerifyAndResume,
                            PostInterruptAction::RestartFromScratch,
                            PostInterruptAction::Cancel,
                        ],
                    };
                }
            }
        }
        EventOutcome::Applied
    }

    fn enqueue_next_transfer_or_verify(&mut self, idx: usize) {
        let remaining = self.jobs[idx]
            .total_bytes
            .saturating_sub(self.jobs[idx].verified_offset);
        if remaining == 0 {
            // 100% bytes transferred does NOT mean Confirmed yet!
            let verify_op = self.alloc_op();
            let job = &mut self.jobs[idx];
            job.active_op = Some(verify_op);
            job.status = JobStatus::Verifying;
            self.commands.push_back(AdapterCommand::VerifyBeforeCommit {
                op: verify_op,
                transfer_id: self.transfer_id,
                job_id: job.id,
                source_attempt: self.source_attempt,
                source_root: self.source_root.clone(),
                source_path: job.source_path.clone(),
                expected_source_version: job.expected_source_version.clone(),
                dest_attempt: self.dest_attempt,
                dest_root: self.dest_root.clone(),
                temp_path: job.temp_path.clone(),
                expected_bytes: job.total_bytes,
            });
        } else {
            let chunk_len = remaining.min(self.limits.chunk_size_bytes);
            let chunk_op = self.alloc_op();
            let job = &mut self.jobs[idx];
            job.active_op = Some(chunk_op);
            job.status = JobStatus::Transferring;
            self.commands.push_back(AdapterCommand::TransferChunk {
                op: chunk_op,
                transfer_id: self.transfer_id,
                job_id: job.id,
                source_attempt: self.source_attempt,
                source_root: self.source_root.clone(),
                source_path: job.source_path.clone(),
                dest_attempt: self.dest_attempt,
                dest_root: self.dest_root.clone(),
                temp_path: job.temp_path.clone(),
                offset: job.verified_offset,
                len: chunk_len,
            });
        }
    }

    fn schedule_more(&mut self) {
        if !self.started || !self.source_connected || !self.dest_connected {
            return;
        }
        while self.active_count() < self.limits.max_concurrent {
            let Some(idx) = self
                .jobs
                .iter()
                .position(|j| matches!(j.status, JobStatus::Queued))
            else {
                break;
            };
            let op = self.alloc_op();
            let job = &mut self.jobs[idx];
            job.active_op = Some(op);
            if job.needs_resume_check {
                job.needs_resume_check = false;
                job.status = JobStatus::CheckingResume;
                self.commands.push_back(AdapterCommand::InspectForResume {
                    op,
                    transfer_id: self.transfer_id,
                    job_id: job.id,
                    source_attempt: self.source_attempt,
                    source_root: self.source_root.clone(),
                    source_path: job.source_path.clone(),
                    dest_attempt: self.dest_attempt,
                    dest_root: self.dest_root.clone(),
                    temp_path: job.temp_path.clone(),
                    final_path: job.final_path.clone(),
                    expected_offset: job.verified_offset,
                });
            } else {
                job.status = JobStatus::PreparingTemp;
                self.commands.push_back(AdapterCommand::PrepareTemp {
                    op,
                    transfer_id: self.transfer_id,
                    job_id: job.id,
                    dest_attempt: self.dest_attempt,
                    dest_root: self.dest_root.clone(),
                    dest_dir: self.dest_dir.clone(),
                    temp_name: job.temp_name.clone(),
                    resume_offset: None,
                    expected_total_bytes: job.total_bytes,
                });
            }
        }
    }

    fn job_index(&self, job_id: JobId) -> Result<usize, FilesError> {
        self.jobs
            .iter()
            .position(|j| j.id == job_id)
            .ok_or(FilesError::JobNotFound(job_id))
    }

    fn alloc_op(&mut self) -> OperationId {
        let id = OperationId(self.next_op_id);
        self.next_op_id += 1;
        id
    }
}

impl fmt::Debug for TransferQueue {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransferQueue")
            .field("transfer_id", &self.transfer_id)
            .field("carrier_id", &self.carrier_id)
            .field("source_connected", &self.source_connected)
            .field("dest_connected", &self.dest_connected)
            .field("summary", &self.summary())
            .finish()
    }
}
