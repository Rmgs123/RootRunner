use std::fmt;

use crate::ids::{JobId, ProfileId};

/// Errors validating Ubuntu raw filenames and relative paths.
///
/// Intentionally does not include raw filename bytes in `Display` or `Debug`
/// so untrusted server names cannot leak into logs or diagnostics.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PathError {
    EmptyComponent,
    DotComponent,
    ParentComponent,
    NullByte,
    ContainsSlash,
    LeadingSlash,
    TrailingSlash,
    ComponentTooLong { len: usize, max: usize },
    PathTooDeep { depth: usize, max: usize },
    PathTooLong { bytes: usize, max: usize },
}

impl fmt::Display for PathError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::EmptyComponent => write!(f, "path component must not be empty"),
            Self::DotComponent => write!(f, "path component '.' is not allowed"),
            Self::ParentComponent => write!(f, "path component '..' is not allowed"),
            Self::NullByte => write!(f, "path component must not contain a NUL byte"),
            Self::ContainsSlash => write!(f, "path component must not contain '/'"),
            Self::LeadingSlash => write!(f, "relative path must not start with '/'"),
            Self::TrailingSlash => write!(f, "relative path must not end with '/'"),
            Self::ComponentTooLong { len, max } => {
                write!(f, "path component is too long ({len} bytes > max {max})")
            }
            Self::PathTooDeep { depth, max } => {
                write!(
                    f,
                    "path exceeds maximum nesting depth ({depth} > max {max})"
                )
            }
            Self::PathTooLong { bytes, max } => {
                write!(
                    f,
                    "path exceeds maximum total length ({bytes} bytes > max {max})"
                )
            }
        }
    }
}

impl std::error::Error for PathError {}

/// Domain errors for file browsing, virtual carrier management, planning, and transfers.
///
/// Never embeds host addresses, usernames, file paths, or remote file contents.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FilesError {
    InvalidPath(PathError),
    InvalidIdentifier(&'static str),
    InvalidLimits(&'static str),
    AttemptProfileMismatch {
        expected: ProfileId,
        actual: ProfileId,
    },
    PaneNotBound,
    RootNotFound,
    EntryNotFound,
    NotADirectory,
    SymlinkDisplayOnly,
    UnsupportedEntryKind,
    EmptySelection,
    DuplicateSourceItem,
    CarrierEmpty,
    CarrierLimitExceeded {
        max: usize,
    },
    SizeOverflow,
    PlanNotReady(&'static str),
    OverwriteForbiddenSameSourceAndDest,
    OverwriteForbiddenNonFile,
    InvalidConflictResolution(&'static str),
    QueueLimitExceeded {
        max: usize,
    },
    JobNotFound(JobId),
    InvalidJobState(&'static str),
    ReconcileNotRequired,
}

impl From<PathError> for FilesError {
    fn from(value: PathError) -> Self {
        Self::InvalidPath(value)
    }
}

impl fmt::Display for FilesError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidPath(err) => write!(f, "invalid path: {err}"),
            Self::InvalidIdentifier(msg) => write!(f, "invalid identifier: {msg}"),
            Self::InvalidLimits(msg) => write!(f, "invalid limits: {msg}"),
            Self::AttemptProfileMismatch { expected, actual } => write!(
                f,
                "attempt belongs to profile {} instead of {}",
                actual.0, expected.0
            ),
            Self::PaneNotBound => write!(f, "pane is not bound to a server root"),
            Self::RootNotFound => write!(f, "configured project root not found"),
            Self::EntryNotFound => write!(f, "directory entry not found"),
            Self::NotADirectory => write!(f, "entry is not a directory"),
            Self::SymlinkDisplayOnly => {
                write!(f, "symbolic links are display-only in this version")
            }
            Self::UnsupportedEntryKind => {
                write!(
                    f,
                    "entry kind cannot be navigated, previewed, or transferred"
                )
            }
            Self::EmptySelection => write!(f, "no transferable regular files selected"),
            Self::DuplicateSourceItem => {
                write!(f, "carrier already contains this exact source file")
            }
            Self::CarrierEmpty => write!(f, "virtual carrier has no files"),
            Self::CarrierLimitExceeded { max } => {
                write!(f, "virtual carrier item limit exceeded (max {max})")
            }
            Self::SizeOverflow => write!(f, "total transfer byte count overflowed u64"),
            Self::PlanNotReady(reason) => write!(f, "transfer plan is not ready: {reason}"),
            Self::OverwriteForbiddenSameSourceAndDest => {
                write!(f, "cannot overwrite a file with itself")
            }
            Self::OverwriteForbiddenNonFile => {
                write!(f, "cannot overwrite a directory, symlink, or unknown entry")
            }
            Self::InvalidConflictResolution(msg) => {
                write!(f, "invalid conflict resolution: {msg}")
            }
            Self::QueueLimitExceeded { max } => {
                write!(f, "transfer queue job limit exceeded (max {max})")
            }
            Self::JobNotFound(id) => write!(f, "transfer job {} not found", id.0),
            Self::InvalidJobState(msg) => write!(f, "invalid job state transition: {msg}"),
            Self::ReconcileNotRequired => {
                write!(f, "job does not require reconciliation")
            }
        }
    }
}

impl std::error::Error for FilesError {}
