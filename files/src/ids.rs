use std::fmt;

use serde::{Deserialize, Serialize};

use crate::error::FilesError;

/// Opaque saved server profile identifier. Mirrors `core::ProfileId(u64)`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct ProfileId(pub u64);

/// Connection attempt identifier scoped to a profile.
///
/// Mirrors CORE's `Attempt`: each new connection or reconnect receives a fresh
/// `serial`, so stale pages, previews, or transfer events from an old attempt
/// are rejected even when returning to the same profile.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct AttemptId {
    profile: ProfileId,
    serial: u64,
}

impl AttemptId {
    pub const fn new(profile: ProfileId, serial: u64) -> Self {
        Self { profile, serial }
    }

    pub const fn profile(self) -> ProfileId {
        self.profile
    }

    pub const fn serial(self) -> u64 {
        self.serial
    }
}

/// Opaque project identifier inside a server profile.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct ProjectId(String);

impl ProjectId {
    pub fn new(id: impl Into<String>) -> Result<Self, FilesError> {
        let id = id.into();
        if id.is_empty() || id.len() > 128 || id.chars().any(|c| c.is_control()) {
            return Err(FilesError::InvalidIdentifier(
                "project id must be 1..=128 non-control chars",
            ));
        }
        Ok(Self(id))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for ProjectId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "ProjectId(len={})", self.0.len())
    }
}

/// Opaque configured root identifier within a project.
///
/// A single project may expose multiple roots (for example `src`, `config`,
/// and `logs`). Upward navigation never leaves the active root.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct RootId(String);

impl RootId {
    pub fn new(id: impl Into<String>) -> Result<Self, FilesError> {
        let id = id.into();
        if id.is_empty() || id.len() > 128 || id.chars().any(|c| c.is_control()) {
            return Err(FilesError::InvalidIdentifier(
                "root id must be 1..=128 non-control chars",
            ));
        }
        Ok(Self(id))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for RootId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "RootId(len={})", self.0.len())
    }
}

/// Monotonic identifier of one opened directory session inside a panel.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct OpenDirId(pub u64);

/// Monotonic identifier of one directory-page or file-preview request.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct RequestId(pub u64);

/// Monotonic identifier of one transfer adapter operation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct OperationId(pub u64);

/// Monotonic identifier of a transfer batch in the queue.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct TransferId(pub u64);

/// Monotonic identifier of an individual file job inside a transfer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct JobId(pub u64);

/// Identifier of a virtual carrier (flash drive) instance.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct CarrierId(pub u64);

/// Which side of the dual-pane file manager is addressed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum PaneSide {
    Left,
    Right,
}

/// Client-local labels showing which host, user, project, and root an action targets.
///
/// Always private to the local user's UI; never exported into shared world
/// views or diagnostics.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EndpointLabels {
    pub host_label: String,
    pub user_label: String,
    pub project_label: String,
    pub root_label: String,
}

impl EndpointLabels {
    pub fn new(
        host_label: impl Into<String>,
        user_label: impl Into<String>,
        project_label: impl Into<String>,
        root_label: impl Into<String>,
    ) -> Self {
        Self {
            host_label: sanitize_label(&host_label.into(), 128),
            user_label: sanitize_label(&user_label.into(), 64),
            project_label: sanitize_label(&project_label.into(), 128),
            root_label: sanitize_label(&root_label.into(), 128),
        }
    }
}

impl fmt::Debug for EndpointLabels {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("EndpointLabels(<redacted>)")
    }
}

/// Description of one configured root belonging to a project.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProjectRoot {
    pub id: RootId,
    pub project: ProjectId,
    pub label: String,
    pub read_only: bool,
}

impl ProjectRoot {
    pub fn new(id: RootId, project: ProjectId, label: impl Into<String>, read_only: bool) -> Self {
        Self {
            id,
            project,
            label: sanitize_label(&label.into(), 128),
            read_only,
        }
    }
}

impl fmt::Debug for ProjectRoot {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ProjectRoot")
            .field("id", &self.id)
            .field("project", &self.project)
            .field("read_only", &self.read_only)
            .finish()
    }
}

/// Entry kind reported by the SFTP/server listing adapter.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum EntryKind {
    Directory,
    RegularFile,
    /// Display-only in v1: cannot be entered, previewed, or added to a carrier.
    Symlink {
        target_display: Option<String>,
    },
    /// Sockets, FIFOs, device nodes, or unrecognized server entry types.
    Unknown,
}

impl fmt::Debug for EntryKind {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Directory => f.write_str("Directory"),
            Self::RegularFile => f.write_str("RegularFile"),
            Self::Symlink { target_display } => f
                .debug_struct("Symlink")
                .field("has_target", &target_display.is_some())
                .finish(),
            Self::Unknown => f.write_str("Unknown"),
        }
    }
}

impl EntryKind {
    pub fn is_dir(&self) -> bool {
        matches!(self, Self::Directory)
    }

    pub fn is_regular_file(&self) -> bool {
        matches!(self, Self::RegularFile)
    }

    pub fn is_symlink(&self) -> bool {
        matches!(self, Self::Symlink { .. })
    }
}

/// Standard integrity algorithm identifier supplied by the transport adapter.
///
/// This crate never implements its own cryptographic or custom hash algorithm.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum DigestAlgorithm {
    Sha256,
    Sha512,
    Blake3,
}

/// Opaque content digest produced and verified by the transport adapter.
#[derive(Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct ContentDigest {
    algorithm: DigestAlgorithm,
    bytes: Vec<u8>,
}

impl ContentDigest {
    pub fn sha256(bytes: [u8; 32]) -> Self {
        Self {
            algorithm: DigestAlgorithm::Sha256,
            bytes: bytes.to_vec(),
        }
    }

    pub fn new(algorithm: DigestAlgorithm, bytes: Vec<u8>) -> Result<Self, FilesError> {
        let expected_len = match algorithm {
            DigestAlgorithm::Sha256 | DigestAlgorithm::Blake3 => 32,
            DigestAlgorithm::Sha512 => 64,
        };
        if bytes.len() != expected_len {
            return Err(FilesError::InvalidIdentifier(
                "digest length does not match algorithm",
            ));
        }
        Ok(Self { algorithm, bytes })
    }

    pub const fn algorithm(&self) -> DigestAlgorithm {
        self.algorithm
    }

    pub fn as_bytes(&self) -> &[u8] {
        &self.bytes
    }

    pub fn short_hex(&self) -> String {
        let take = self.bytes.len().min(6);
        let mut out = String::with_capacity(take * 2);
        for b in &self.bytes[..take] {
            let _ = fmt::Write::write_fmt(&mut out, format_args!("{b:02x}"));
        }
        out
    }
}

impl fmt::Debug for ContentDigest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "ContentDigest({:?}, {}..)",
            self.algorithm,
            self.short_hex()
        )
    }
}

/// Observable version fingerprint of a remote regular file.
///
/// Used to detect concurrent changes on source or destination during planning,
/// commit, pause, and resume.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileVersion {
    pub size: u64,
    pub modified_unix_secs: Option<i64>,
    pub modified_nanos: Option<u32>,
    /// Optional server-side opaque token (for example inode+ctime or ETag).
    pub opaque_tag: Option<String>,
    /// Optional content digest when already known.
    pub digest: Option<ContentDigest>,
}

impl FileVersion {
    pub fn new(size: u64, modified_unix_secs: Option<i64>) -> Self {
        Self {
            size,
            modified_unix_secs,
            modified_nanos: None,
            opaque_tag: None,
            digest: None,
        }
    }

    pub fn with_nanos(mut self, nanos: u32) -> Self {
        self.modified_nanos = Some(nanos);
        self
    }

    pub fn with_tag(mut self, tag: impl Into<String>) -> Self {
        self.opaque_tag = Some(tag.into());
        self
    }

    pub fn with_digest(mut self, digest: ContentDigest) -> Self {
        self.digest = Some(digest);
        self
    }

    /// Strict match check: requires size, timestamps, tags, and digests (when present on both) to agree.
    pub fn matches(&self, other: &Self) -> bool {
        if self.size != other.size {
            return false;
        }
        if self.modified_unix_secs != other.modified_unix_secs {
            return false;
        }
        if self.modified_nanos != other.modified_nanos {
            return false;
        }
        if self.opaque_tag != other.opaque_tag {
            return false;
        }
        match (&self.digest, &other.digest) {
            (Some(a), Some(b)) => a == b,
            _ => true,
        }
    }
}

impl fmt::Debug for FileVersion {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("FileVersion")
            .field("size", &self.size)
            .field("modified_unix_secs", &self.modified_unix_secs)
            .field("modified_nanos", &self.modified_nanos)
            .field("has_tag", &self.opaque_tag.is_some())
            .field("has_digest", &self.digest.is_some())
            .finish()
    }
}

pub(crate) fn sanitize_label(input: &str, max_chars: usize) -> String {
    let mut out = String::new();
    for (count, ch) in input.chars().enumerate() {
        if count >= max_chars {
            out.push('…');
            break;
        }
        if ch.is_control()
            || matches!(
                ch,
                '\u{00AD}'
                    | '\u{061C}'
                    | '\u{200B}'..='\u{200F}'
                    | '\u{2028}'
                    | '\u{2029}'
                    | '\u{202A}'..='\u{202E}'
                    | '\u{2060}'..='\u{2064}'
                    | '\u{2066}'..='\u{2069}'
                    | '\u{FEFF}'
            )
        {
            out.push(' ');
        } else {
            out.push(ch);
        }
    }
    out
}
