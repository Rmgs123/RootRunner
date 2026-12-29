use std::fmt;
use std::fmt::Write as _;

use serde::{Deserialize, Serialize};

use crate::error::FilesError;
use crate::ids::{AttemptId, ProjectId, RequestId, RootId};
use crate::path::RelPath;

/// Hard upper bound for bounded file previews (1 MiB, matching CORE SFTP preview cap).
pub const HARD_MAX_PREVIEW_BYTES: usize = 1024 * 1024;
pub const HARD_MAX_HEX_SAMPLE_BYTES: usize = 4096;

/// Limits applied to text and binary file previews.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PreviewLimits {
    pub max_bytes: usize,
    pub max_hex_sample_bytes: usize,
}

impl Default for PreviewLimits {
    fn default() -> Self {
        Self {
            max_bytes: 64 * 1024,
            max_hex_sample_bytes: 256,
        }
    }
}

impl PreviewLimits {
    pub fn validate(&self) -> Result<(), FilesError> {
        if self.max_bytes == 0 || self.max_bytes > HARD_MAX_PREVIEW_BYTES {
            return Err(FilesError::InvalidLimits(
                "preview max_bytes must be within 1..=1 MiB",
            ));
        }
        if self.max_hex_sample_bytes == 0 || self.max_hex_sample_bytes > HARD_MAX_HEX_SAMPLE_BYTES {
            return Err(FilesError::InvalidLimits(
                "preview max_hex_sample_bytes must be within 1..=4096",
            ));
        }
        Ok(())
    }
}

/// Detected line-ending convention of a text preview without altering characters.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum LineEndingStyle {
    None,
    Lf,
    CrLf,
    Cr,
    Mixed,
}

/// Safe preview payload. Never launches external apps or interprets markup/commands.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum PreviewContent {
    Empty,
    /// Verbatim UTF-8 text preserving exact spaces, tabs, and line endings.
    Text {
        text: String,
        line_ending: LineEndingStyle,
        line_count: usize,
    },
    /// Safe hex+ASCII dump of binary bytes without executing or parsing file contents.
    Binary {
        sample_hex: String,
        sampled_bytes: usize,
    },
}

impl fmt::Debug for PreviewContent {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Empty => f.write_str("PreviewContent::Empty"),
            Self::Text {
                text,
                line_ending,
                line_count,
            } => f
                .debug_struct("PreviewContent::Text")
                .field("bytes", &text.len())
                .field("line_ending", line_ending)
                .field("line_count", line_count)
                .finish(),
            Self::Binary { sampled_bytes, .. } => f
                .debug_struct("PreviewContent::Binary")
                .field("sampled_bytes", sampled_bytes)
                .finish(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PreviewErrorKind {
    PermissionDenied,
    NotFound,
    NotRegularFile,
    SymlinkDisplayOnly,
    TooLarge,
    Disconnected,
    IoError,
}

/// Typed read-only preview request emitted for CORE's SFTP adapter.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PreviewRequest {
    pub request_id: RequestId,
    pub attempt: AttemptId,
    pub project: ProjectId,
    pub root: RootId,
    pub path: RelPath,
    pub max_bytes: usize,
}

impl fmt::Debug for PreviewRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PreviewRequest")
            .field("request_id", &self.request_id)
            .field("attempt", &self.attempt)
            .field("max_bytes", &self.max_bytes)
            .finish()
    }
}

/// Adapter payload returned in response to a [`PreviewRequest`].
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum PreviewPayload {
    Data {
        bytes: Vec<u8>,
        total_size: Option<u64>,
        truncated_by_source: bool,
    },
    Error {
        kind: PreviewErrorKind,
        message: String,
    },
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PreviewResponse {
    pub request_id: RequestId,
    pub attempt: AttemptId,
    pub path: RelPath,
    pub payload: PreviewPayload,
}

/// Result of applying a [`PreviewResponse`] to a pane.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApplyPreviewOutcome {
    Applied,
    IgnoredStaleAttempt,
    IgnoredStaleRequest,
}

/// Bounded preview result for one regular file.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FilePreview {
    pub target: RelPath,
    pub total_size: Option<u64>,
    pub loaded_bytes: usize,
    pub truncated: bool,
    pub content: PreviewContent,
}

impl FilePreview {
    /// Builds a safe, bounded preview from raw bytes supplied by the adapter.
    ///
    /// Preserves all spaces and line endings verbatim for valid UTF-8 text,
    /// handles clean UTF-8 truncation boundaries, distinguishes empty files
    /// from binary data, and never interprets contents as markup or commands.
    pub fn from_bytes(
        target: RelPath,
        bytes: &[u8],
        total_size: Option<u64>,
        truncated_by_source: bool,
        limits: PreviewLimits,
    ) -> Self {
        let cap = limits.max_bytes.min(HARD_MAX_PREVIEW_BYTES);
        let slice = &bytes[..bytes.len().min(cap)];
        let loaded_bytes = slice.len();
        let truncated = truncated_by_source
            || bytes.len() > cap
            || total_size.is_some_and(|total| total > loaded_bytes as u64);

        if slice.is_empty() && !truncated && total_size.unwrap_or(0) == 0 {
            return Self {
                target,
                total_size: total_size.or(Some(0)),
                loaded_bytes: 0,
                truncated: false,
                content: PreviewContent::Empty,
            };
        }

        if let Some(text) = decode_text_if_valid(slice, truncated) {
            let line_ending = detect_line_ending(&text);
            let line_count = count_lines(&text);
            Self {
                target,
                total_size,
                loaded_bytes,
                truncated,
                content: PreviewContent::Text {
                    text,
                    line_ending,
                    line_count,
                },
            }
        } else {
            let hex_cap = limits.max_hex_sample_bytes.min(HARD_MAX_HEX_SAMPLE_BYTES);
            let sample_len = slice.len().min(hex_cap);
            let sample_hex = format_hex_dump(&slice[..sample_len]);
            Self {
                target,
                total_size,
                loaded_bytes,
                truncated,
                content: PreviewContent::Binary {
                    sample_hex,
                    sampled_bytes: sample_len,
                },
            }
        }
    }
}

impl fmt::Debug for FilePreview {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("FilePreview")
            .field("target", &self.target)
            .field("total_size", &self.total_size)
            .field("loaded_bytes", &self.loaded_bytes)
            .field("truncated", &self.truncated)
            .field("content", &self.content)
            .finish()
    }
}

/// Current preview panel state.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum PreviewState {
    Idle,
    Loading {
        request_id: RequestId,
        target: RelPath,
    },
    Ready(FilePreview),
    Error {
        target: RelPath,
        kind: PreviewErrorKind,
        message: String,
    },
}

impl fmt::Debug for PreviewState {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Idle => f.write_str("PreviewState::Idle"),
            Self::Loading { request_id, target } => f
                .debug_struct("PreviewState::Loading")
                .field("request_id", request_id)
                .field("target", target)
                .finish(),
            Self::Ready(preview) => f.debug_tuple("PreviewState::Ready").field(preview).finish(),
            Self::Error { target, kind, .. } => f
                .debug_struct("PreviewState::Error")
                .field("target", target)
                .field("kind", kind)
                .finish(),
        }
    }
}

fn decode_text_if_valid(slice: &[u8], truncated: bool) -> Option<String> {
    if slice.contains(&0) {
        return None;
    }

    let valid_str = match std::str::from_utf8(slice) {
        Ok(s) => s,
        Err(err) => {
            // Allow a clean truncation split inside a trailing multi-byte UTF-8 sequence.
            if truncated && err.error_len().is_none() && slice.len() - err.valid_up_to() <= 3 {
                std::str::from_utf8(&slice[..err.valid_up_to()]).ok()?
            } else {
                return None;
            }
        }
    };

    // Distinguish binary streams with heavy raw control bytes from plain text.
    let non_text_controls = valid_str
        .bytes()
        .filter(|&b| (b < 0x20 && !matches!(b, b'\t' | b'\n' | b'\r')) || b == 0x7F)
        .count();
    if non_text_controls > 0 && non_text_controls * 10 > valid_str.len().max(1) {
        return None;
    }

    Some(valid_str.to_owned())
}

fn detect_line_ending(text: &str) -> LineEndingStyle {
    let bytes = text.as_bytes();
    let mut has_lf = false;
    let mut has_crlf = false;
    let mut has_cr = false;
    let mut i = 0usize;
    while i < bytes.len() {
        match bytes[i] {
            b'\r' => {
                if bytes.get(i + 1) == Some(&b'\n') {
                    has_crlf = true;
                    i += 2;
                    continue;
                }
                has_cr = true;
            }
            b'\n' => {
                has_lf = true;
            }
            _ => {}
        }
        i += 1;
    }

    match (has_lf, has_crlf, has_cr) {
        (false, false, false) => LineEndingStyle::None,
        (true, false, false) => LineEndingStyle::Lf,
        (false, true, false) => LineEndingStyle::CrLf,
        (false, false, true) => LineEndingStyle::Cr,
        _ => LineEndingStyle::Mixed,
    }
}

fn count_lines(text: &str) -> usize {
    if text.is_empty() {
        return 0;
    }
    let bytes = text.as_bytes();
    let mut breaks = 0usize;
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'\r' {
            breaks += 1;
            if bytes.get(i + 1) == Some(&b'\n') {
                i += 2;
                continue;
            }
        } else if bytes[i] == b'\n' {
            breaks += 1;
        }
        i += 1;
    }
    let ends_with_break = matches!(bytes.last(), Some(b'\n' | b'\r'));
    if ends_with_break { breaks } else { breaks + 1 }
}

fn format_hex_dump(bytes: &[u8]) -> String {
    let mut out = String::new();
    for (line_idx, chunk) in bytes.chunks(16).enumerate() {
        if line_idx > 0 {
            out.push('\n');
        }
        let _ = write!(&mut out, "{:04x}: ", line_idx * 16);
        for (i, b) in chunk.iter().enumerate() {
            let _ = write!(&mut out, "{b:02x}");
            if i + 1 < chunk.len() {
                out.push(' ');
            }
        }
        for _ in chunk.len()..16 {
            out.push_str("   ");
        }
        out.push_str("  |");
        for &b in chunk {
            if (0x20..=0x7E).contains(&b) {
                out.push(b as char);
            } else {
                out.push('.');
            }
        }
        out.push('|');
    }
    out
}
