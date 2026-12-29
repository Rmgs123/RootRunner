use std::collections::HashMap;
use std::fmt;
use std::fmt::Write as _;

use serde::{Deserialize, Serialize};

use crate::error::PathError;

/// Hard maximum byte length for a single filename component accepted by the model.
///
/// Covers standard Linux `NAME_MAX` (255 bytes) plus synthetic stress names while
/// bounding allocation and preventing abuse from malformed server listings.
pub const MAX_COMPONENT_BYTES: usize = 4096;

/// Maximum number of characters emitted by [`RawName::display_text`].
pub const MAX_DISPLAY_CHARS: usize = 128;

/// Maximum number of characters stored in a precomputed bounded sort key.
pub const MAX_SORT_KEY_CHARS: usize = 128;

/// Maximum directory nesting depth relative to a configured project root.
pub const MAX_PATH_DEPTH: usize = 128;

/// Maximum cumulative raw byte length of all segments in a [`RelPath`].
pub const MAX_PATH_BYTES: usize = 16_384;

/// Lossless Ubuntu/POSIX filename component.
///
/// Stores exact original bytes for operation identity, equality, deduplication,
/// and SFTP requests. Display text is derived separately with escaping so control
/// characters, newlines, bidi overrides, and invalid UTF-8 never break UI output
/// or merge distinct names.
///
/// Lexical validation here prevents client-side traversal and malformed components,
/// but never replaces server-side permission and canonical-path verification.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct RawName {
    bytes: Vec<u8>,
}

impl RawName {
    /// Validates and wraps raw filename bytes without losing non-UTF-8 bytes.
    pub fn from_bytes(bytes: Vec<u8>) -> Result<Self, PathError> {
        if bytes.is_empty() {
            return Err(PathError::EmptyComponent);
        }
        if bytes.len() > MAX_COMPONENT_BYTES {
            return Err(PathError::ComponentTooLong {
                len: bytes.len(),
                max: MAX_COMPONENT_BYTES,
            });
        }
        if bytes.as_slice() == b"." {
            return Err(PathError::DotComponent);
        }
        if bytes.as_slice() == b".." {
            return Err(PathError::ParentComponent);
        }
        if bytes.contains(&0) {
            return Err(PathError::NullByte);
        }
        if bytes.contains(&b'/') {
            return Err(PathError::ContainsSlash);
        }
        Ok(Self { bytes })
    }

    /// Validates a UTF-8 string as a single filename component.
    pub fn from_str_checked(name: &str) -> Result<Self, PathError> {
        Self::from_bytes(name.as_bytes().to_vec())
    }

    /// Exact original bytes for protocol operations (never concatenated into shell strings).
    pub fn as_bytes(&self) -> &[u8] {
        &self.bytes
    }

    pub fn byte_len(&self) -> usize {
        self.bytes.len()
    }

    /// POSIX hidden convention: leading `.` byte.
    pub fn is_hidden(&self) -> bool {
        self.bytes.first() == Some(&b'.')
    }

    pub fn is_valid_utf8(&self) -> bool {
        std::str::from_utf8(&self.bytes).is_ok()
    }

    pub fn has_control_chars(&self) -> bool {
        let mut slice = self.bytes.as_slice();
        while !slice.is_empty() {
            match std::str::from_utf8(slice) {
                Ok(valid) => return valid.chars().any(is_unsafe_display_char),
                Err(err) => {
                    let valid_prefix = &slice[..err.valid_up_to()];
                    if let Ok(valid) = std::str::from_utf8(valid_prefix)
                        && valid.chars().any(is_unsafe_display_char)
                    {
                        return true;
                    }
                    let advance = err.valid_up_to() + err.error_len().unwrap_or(1);
                    slice = &slice[advance..];
                }
            }
        }
        false
    }

    /// Safe single-line text for UI display, capped at [`MAX_DISPLAY_CHARS`].
    ///
    /// Escapes control characters, newlines, bidi overrides, and invalid UTF-8 bytes
    /// (`\xNN`) so distinct invalid sequences remain visibly distinct and cannot
    /// inject multi-line spoofing into panels.
    pub fn display_text(&self) -> String {
        format_display_bytes(&self.bytes, Some(MAX_DISPLAY_CHARS))
    }

    /// Full escaped single-line display text without truncation.
    pub fn display_text_full(&self) -> String {
        format_display_bytes(&self.bytes, None)
    }

    /// Compact lowercase key capped at [`MAX_SORT_KEY_CHARS`] for fast stable sorting
    /// and case-insensitive substring filtering.
    pub fn bounded_sort_key(&self) -> String {
        let display = self.display_text();
        let mut key = String::with_capacity(display.len().min(MAX_SORT_KEY_CHARS * 2));
        let mut count = 0usize;
        for ch in display.chars() {
            if count >= MAX_SORT_KEY_CHARS {
                break;
            }
            for lower in ch.to_lowercase() {
                if count >= MAX_SORT_KEY_CHARS {
                    break;
                }
                key.push(lower);
                count += 1;
            }
        }
        key
    }

    /// Short human-readable raw byte tag used only when two distinct entries
    /// look visually similar in the same folder.
    pub fn raw_byte_tag(&self) -> String {
        let preview_len = self.bytes.len().min(8);
        let mut out = String::with_capacity(preview_len * 2 + 12);
        let _ = write!(&mut out, "len={},hex=", self.bytes.len());
        for b in &self.bytes[..preview_len] {
            let _ = write!(&mut out, "{b:02x}");
        }
        if self.bytes.len() > preview_len {
            out.push_str("..");
            let tail_start = self.bytes.len().saturating_sub(4);
            for b in &self.bytes[tail_start..] {
                let _ = write!(&mut out, "{b:02x}");
            }
        }
        out
    }

    /// Visual skeleton for detecting homoglyphs (Latin vs Cyrillic look-alikes),
    /// combining-mark differences, Unicode spaces, fullwidth forms, and
    /// leading/trailing whitespace ambiguity.
    pub(crate) fn visual_skeleton(&self) -> String {
        let display = self.display_text();
        Self::visual_skeleton_from_display(&display)
    }

    pub(crate) fn visual_skeleton_from_display(display: &str) -> String {
        let trimmed = display.trim();
        let mut out = String::with_capacity(trimmed.len());
        for ch in trimmed.chars() {
            if matches!(ch, '\u{0300}'..='\u{036F}' | '\u{3099}' | '\u{309A}') {
                continue;
            }
            if ch.is_whitespace() {
                out.push(' ');
                continue;
            }
            let mapped = match ch {
                // Common Cyrillic-to-Latin visual confusables
                'А' => 'A',
                'В' => 'B',
                'С' => 'C',
                'Е' => 'E',
                'Н' => 'H',
                'К' => 'K',
                'М' => 'M',
                'О' => 'O',
                'Р' => 'P',
                'Т' => 'T',
                'Х' => 'X',
                'а' => 'a',
                'с' => 'c',
                'е' => 'e',
                'о' => 'o',
                'р' => 'p',
                'х' => 'x',
                'у' => 'y',
                'і' => 'i',
                'І' => 'I',
                'ј' => 'j',
                'Ј' => 'J',
                'ѕ' => 's',
                'Ѕ' => 'S',
                'һ' => 'h',
                // Precomposed Cyrillic & Latin NFC -> base forms (matches NFD)
                'й' => 'и',
                'Й' => 'И',
                'ё' => 'e',
                'Ё' => 'E',
                'á' | 'à' | 'â' | 'ä' | 'ã' | 'å' => 'a',
                'Á' | 'À' | 'Â' | 'Ä' | 'Ã' | 'Å' => 'A',
                'é' | 'è' | 'ê' | 'ë' => 'e',
                'É' | 'È' | 'Ê' | 'Ë' => 'E',
                'í' | 'ì' | 'î' | 'ï' => 'i',
                'Í' | 'Ì' | 'Î' | 'Ï' => 'I',
                'ó' | 'ò' | 'ô' | 'ö' | 'õ' => 'o',
                'Ó' | 'Ò' | 'Ô' | 'Ö' | 'Õ' => 'O',
                'ú' | 'ù' | 'û' | 'ü' => 'u',
                'Ú' | 'Ù' | 'Û' | 'Ü' => 'U',
                'ñ' => 'n',
                'Ñ' => 'N',
                'ç' => 'c',
                'Ç' => 'C',
                // Fullwidth ASCII forms (common CJK look-alikes)
                '\u{FF01}'..='\u{FF5E}' => {
                    char::from_u32((ch as u32) - 0xFF00 + 0x20).unwrap_or(ch)
                }
                other => other,
            };
            out.push(mapped);
        }
        out
    }

    /// Single-pass metadata extraction for `FilePane` storage, appending the
    /// bounded lowercase sort key directly into `sort_buf` to avoid per-entry
    /// heap allocations for ordinary ASCII filenames.
    pub(crate) fn analyze_into_buf(&self, sort_buf: &mut String) -> PaneNameMeta {
        let bytes = self.bytes.as_slice();
        let start = sort_buf.len();
        if bytes.len() <= MAX_DISPLAY_CHARS {
            let mut all_printable_ascii = true;
            let mut has_upper_ascii = false;
            for &b in bytes {
                if !(0x20..=0x7E).contains(&b) {
                    all_printable_ascii = false;
                    break;
                }
                if b.is_ascii_uppercase() {
                    has_upper_ascii = true;
                }
            }
            if all_printable_ascii {
                let s = std::str::from_utf8(bytes).expect("printable ASCII is always valid UTF-8");
                let display_override = if has_upper_ascii {
                    for b in bytes.iter().take(MAX_SORT_KEY_CHARS) {
                        sort_buf.push(b.to_ascii_lowercase() as char);
                    }
                    Some(s.to_owned())
                } else {
                    sort_buf.push_str(&s[..bytes.len().min(MAX_SORT_KEY_CHARS)]);
                    (bytes.len() > MAX_SORT_KEY_CHARS).then(|| s.to_owned())
                };
                let is_plain_skeleton = bytes.first() != Some(&b' ') && bytes.last() != Some(&b' ');
                return PaneNameMeta {
                    sort_off: start,
                    sort_len: sort_buf.len() - start,
                    display_override,
                    is_hidden: bytes.first() == Some(&b'.'),
                    is_valid_utf8: true,
                    has_control_chars: false,
                    is_plain_skeleton,
                };
            }
        }

        let is_valid_utf8 = self.is_valid_utf8();
        let has_control_chars = self.has_control_chars();
        let display_name = self.display_text();
        push_bounded_sort_key_from_display(&display_name, sort_buf);
        let sort_len = sort_buf.len() - start;
        let display_override =
            (&sort_buf[start..start + sort_len] != display_name.as_str()).then_some(display_name);
        PaneNameMeta {
            sort_off: start,
            sort_len,
            display_override,
            is_hidden: self.is_hidden(),
            is_valid_utf8,
            has_control_chars,
            is_plain_skeleton: false,
        }
    }
}

pub(crate) struct PaneNameMeta {
    pub sort_off: usize,
    pub sort_len: usize,
    pub display_override: Option<String>,
    pub is_hidden: bool,
    pub is_valid_utf8: bool,
    pub has_control_chars: bool,
    pub is_plain_skeleton: bool,
}

fn push_bounded_sort_key_from_display(display: &str, out: &mut String) {
    let mut count = 0usize;
    for ch in display.chars() {
        if count >= MAX_SORT_KEY_CHARS {
            break;
        }
        for lower in ch.to_lowercase() {
            if count >= MAX_SORT_KEY_CHARS {
                break;
            }
            out.push(lower);
            count += 1;
        }
    }
}

impl fmt::Debug for RawName {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "RawName(len={}, utf8={})",
            self.bytes.len(),
            self.is_valid_utf8()
        )
    }
}

/// Relative path anchored to a configured [`crate::RootId`].
///
/// An empty segment list represents the configured root itself. Upward navigation
/// (`parent()`) returns `None` at the root and never escapes above it.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct RelPath {
    segments: Vec<RawName>,
}

impl RelPath {
    pub const fn root() -> Self {
        Self {
            segments: Vec::new(),
        }
    }

    pub fn from_segments(segments: Vec<RawName>) -> Result<Self, PathError> {
        if segments.len() > MAX_PATH_DEPTH {
            return Err(PathError::PathTooDeep {
                depth: segments.len(),
                max: MAX_PATH_DEPTH,
            });
        }
        let total_bytes: usize = segments.iter().map(|s| s.byte_len() + 1).sum();
        if total_bytes > MAX_PATH_BYTES {
            return Err(PathError::PathTooLong {
                bytes: total_bytes,
                max: MAX_PATH_BYTES,
            });
        }
        Ok(Self { segments })
    }

    /// Parses a relative slash-separated UTF-8 path (empty string = root).
    ///
    /// Rejects leading/trailing slashes, empty segments (`a//b`), `.`, `..`, and NUL.
    pub fn parse_relative(path: &str) -> Result<Self, PathError> {
        if path.is_empty() {
            return Ok(Self::root());
        }
        if path.starts_with('/') {
            return Err(PathError::LeadingSlash);
        }
        if path.ends_with('/') {
            return Err(PathError::TrailingSlash);
        }
        let mut segments = Vec::new();
        for part in path.split('/') {
            segments.push(RawName::from_str_checked(part)?);
        }
        Self::from_segments(segments)
    }

    pub fn is_root(&self) -> bool {
        self.segments.is_empty()
    }

    pub fn depth(&self) -> usize {
        self.segments.len()
    }

    pub fn segments(&self) -> &[RawName] {
        &self.segments
    }

    pub fn file_name(&self) -> Option<&RawName> {
        self.segments.last()
    }

    /// Appends one validated child component.
    pub fn join(&self, name: RawName) -> Result<Self, PathError> {
        let mut segments = self.segments.clone();
        segments.push(name);
        Self::from_segments(segments)
    }

    /// Moves one directory up, stopping at the configured root (`None`).
    pub fn parent(&self) -> Option<Self> {
        if self.segments.is_empty() {
            return None;
        }
        let mut segments = self.segments.clone();
        segments.pop();
        Some(Self { segments })
    }

    /// Safe display representation anchored at `/` for UI headers only.
    ///
    /// Must never be passed to a remote shell command.
    pub fn display_path(&self) -> String {
        if self.segments.is_empty() {
            return "/".to_owned();
        }
        let mut out = String::new();
        for seg in &self.segments {
            out.push('/');
            out.push_str(&seg.display_text());
        }
        out
    }

    /// Raw component byte slices for safe SFTP path construction by CORE's adapter.
    pub fn raw_components(&self) -> Vec<&[u8]> {
        self.segments.iter().map(RawName::as_bytes).collect()
    }
}

impl fmt::Debug for RelPath {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "RelPath(depth={})", self.segments.len())
    }
}

/// Flags entries whose visible representation collides with another distinct raw name
/// in the same visible slice (homoglyphs, trailing spaces, combining marks, or
/// truncated very long names).
pub fn mark_visually_ambiguous(names: &[&RawName]) -> Vec<bool> {
    let mut skeleton_counts: HashMap<String, usize> = HashMap::with_capacity(names.len());
    let mut skeletons = Vec::with_capacity(names.len());
    for name in names {
        let skel = name.visual_skeleton();
        *skeleton_counts.entry(skel.clone()).or_insert(0) += 1;
        skeletons.push(skel);
    }
    skeletons
        .into_iter()
        .map(|s| skeleton_counts.get(&s).copied().unwrap_or(0) > 1)
        .collect()
}

fn is_unsafe_display_char(ch: char) -> bool {
    ch.is_control()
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
}

fn format_display_bytes(bytes: &[u8], max_chars: Option<usize>) -> String {
    let mut out = String::new();
    let mut chars_written = 0usize;
    let mut truncated = false;

    let push_piece = |piece: &str, out: &mut String, written: &mut usize, trunc: &mut bool| {
        for ch in piece.chars() {
            if let Some(limit) = max_chars
                && *written >= limit
            {
                *trunc = true;
                return;
            }
            out.push(ch);
            *written += 1;
        }
    };

    let mut slice = bytes;
    while !slice.is_empty() && !truncated {
        match std::str::from_utf8(slice) {
            Ok(valid) => {
                for ch in valid.chars() {
                    if truncated {
                        break;
                    }
                    push_escaped_char(ch, &mut out, &mut chars_written, &mut truncated, max_chars);
                }
                break;
            }
            Err(err) => {
                let valid_len = err.valid_up_to();
                if valid_len > 0
                    && let Ok(valid) = std::str::from_utf8(&slice[..valid_len])
                {
                    for ch in valid.chars() {
                        if truncated {
                            break;
                        }
                        push_escaped_char(
                            ch,
                            &mut out,
                            &mut chars_written,
                            &mut truncated,
                            max_chars,
                        );
                    }
                }
                let bad_len = err.error_len().unwrap_or(slice.len() - valid_len);
                for &b in &slice[valid_len..valid_len + bad_len] {
                    if truncated {
                        break;
                    }
                    let esc = format!("\\x{b:02X}");
                    push_piece(&esc, &mut out, &mut chars_written, &mut truncated);
                }
                slice = &slice[valid_len + bad_len..];
            }
        }
    }

    if truncated {
        out.push('…');
    }
    out
}

fn push_escaped_char(
    ch: char,
    out: &mut String,
    written: &mut usize,
    truncated: &mut bool,
    max_chars: Option<usize>,
) {
    let mut emit = |s: &str| {
        for c in s.chars() {
            if let Some(limit) = max_chars
                && *written >= limit
            {
                *truncated = true;
                return;
            }
            out.push(c);
            *written += 1;
        }
    };
    match ch {
        '\n' => emit("\\n"),
        '\r' => emit("\\r"),
        '\t' => emit("\\t"),
        c if is_unsafe_display_char(c) => {
            let code = c as u32;
            if code <= 0xFF {
                emit(&format!("\\x{code:02X}"));
            } else {
                emit(&format!("\\u{{{code:04X}}}"));
            }
        }
        c => {
            if let Some(limit) = max_chars
                && *written >= limit
            {
                *truncated = true;
                return;
            }
            out.push(c);
            *written += 1;
        }
    }
}
