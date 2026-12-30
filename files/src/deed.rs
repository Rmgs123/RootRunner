use std::fmt;

use serde::{Deserialize, Serialize};

use crate::path::RawName;

/// Maximum number of entries that may be queued for a single remove confirmation.
pub const MAX_DEED_DELETE_BATCH: usize = 1_000;

/// Standard Linux `NAME_MAX` byte limit for a single filename component.
pub const POSIX_NAME_MAX_BYTES: usize = 255;

/// Standard Windows NTFS/Win32 UTF-16 code-unit limit for a single filename component.
pub const WINDOWS_NAME_MAX_UTF16: usize = 255;

/// Target filesystem platform rules for creating or renaming an entry.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum NamePlatform {
    Posix,
    Windows,
}

/// Reason a candidate new filename was rejected before sending any I/O request.
///
/// Intentionally carries no raw filename text so untrusted strings never leak into logs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum NameReject {
    Empty,
    Dot,
    ParentDot,
    NullByte,
    ContainsSlash,
    ContainsBackslash,
    ControlChar,
    BidiChar,
    TooLongBytes { len: usize, max: usize },
    TooLongUtf16 { len: usize, max: usize },
    WindowsForbiddenChar,
    WindowsTrailingSpaceOrDot,
    WindowsReservedName,
    InvalidUtf8,
}

impl NameReject {
    /// Human-readable Russian explanation shown in the UI before sending any request.
    pub fn message_ru(self) -> String {
        match self {
            Self::Empty => "Введите имя".into(),
            Self::Dot | Self::ParentDot => "Имена «.» и «..» нельзя использовать".into(),
            Self::NullByte => "Имя не может содержать нулевой байт".into(),
            Self::ContainsSlash => "Укажите только одно имя без разделителя «/»".into(),
            Self::ContainsBackslash => "Укажите только одно имя без разделителя «\\»".into(),
            Self::ControlChar => {
                "Имя не должно содержать управляющие символы и переносы строк".into()
            }
            Self::BidiChar => {
                "Имя не должно содержать знаки смены направления текста (BiDi)".into()
            }
            Self::TooLongBytes { len, max } => {
                format!("Имя слишком длинное: {len} байт при пределе {max}")
            }
            Self::TooLongUtf16 { len, max } => {
                format!("Имя слишком длинное для Windows: {len} символов при пределе {max}")
            }
            Self::WindowsForbiddenChar => "На Windows запрещены знаки < > : \" / \\ | ? *".into(),
            Self::WindowsTrailingSpaceOrDot => {
                "На Windows имя не может заканчиваться пробелом или точкой".into()
            }
            Self::WindowsReservedName => "Это имя зарезервировано системой Windows".into(),
            Self::InvalidUtf8 => "На Windows имя должно быть в кодировке UTF-8".into(),
        }
    }
}

impl fmt::Display for NameReject {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Empty => f.write_str("name must not be empty"),
            Self::Dot => f.write_str("name '.' is not allowed"),
            Self::ParentDot => f.write_str("name '..' is not allowed"),
            Self::NullByte => f.write_str("name must not contain a NUL byte"),
            Self::ContainsSlash => f.write_str("name must not contain '/'"),
            Self::ContainsBackslash => f.write_str("name must not contain '\\'"),
            Self::ControlChar => f.write_str("name must not contain control characters"),
            Self::BidiChar => f.write_str("name must not contain BiDi control characters"),
            Self::TooLongBytes { len, max } => {
                write!(f, "name is too long ({len} bytes > max {max})")
            }
            Self::TooLongUtf16 { len, max } => {
                write!(f, "name is too long ({len} UTF-16 code units > max {max})")
            }
            Self::WindowsForbiddenChar => {
                f.write_str("name contains a character forbidden on Windows")
            }
            Self::WindowsTrailingSpaceOrDot => {
                f.write_str("name must not end with a space or dot on Windows")
            }
            Self::WindowsReservedName => f.write_str("name is reserved by Windows"),
            Self::InvalidUtf8 => f.write_str("name must be valid UTF-8 on Windows"),
        }
    }
}

impl std::error::Error for NameReject {}

/// Kind of user-initiated file action in a pane.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DeedKind {
    Mkdir,
    Touch,
    Rename,
    Remove,
}

impl DeedKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Mkdir => "mkdir",
            Self::Touch => "touch",
            Self::Rename => "rename",
            Self::Remove => "remove",
        }
    }
}

/// Lifecycle state of a file action shown in `files_view.deed`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DeedState {
    Asking,
    Working,
    Done,
    Failed,
    Unknown,
}

impl DeedState {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Asking => "asking",
            Self::Working => "working",
            Self::Done => "done",
            Self::Failed => "failed",
            Self::Unknown => "unknown",
        }
    }
}

/// Why a newly created or renamed entry is currently not visible in the pane.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DeedHiddenBy {
    None,
    Hidden,
    Filter,
    Both,
}

impl DeedHiddenBy {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::None => "",
            Self::Hidden => "hidden",
            Self::Filter => "filter",
            Self::Both => "both",
        }
    }
}

/// Returns `true` for Unicode bidirectional override/isolate/mark characters
/// that can spoof extensions or filenames in UI lists.
pub const fn is_bidi_char(ch: char) -> bool {
    matches!(
        ch,
        '\u{061C}'
            | '\u{200E}'
            | '\u{200F}'
            | '\u{202A}'..='\u{202E}'
            | '\u{2066}'..='\u{2069}'
    )
}

/// Returns `true` for control characters and Unicode line/paragraph separators.
pub fn is_forbidden_control_char(ch: char) -> bool {
    ch.is_control() || matches!(ch, '\u{2028}' | '\u{2029}')
}

/// Returns `true` if `text` is a Windows reserved device name (with or without extension/trailing spaces).
pub fn is_windows_reserved_name(text: &str) -> bool {
    let stem = text
        .split('.')
        .next()
        .unwrap_or(text)
        .trim_end()
        .to_uppercase();
    let numbered = |prefix: &str| {
        stem.strip_prefix(prefix).is_some_and(|rest| {
            let mut rest = rest.chars();
            matches!(rest.next(), Some('0'..='9' | '¹' | '²' | '³')) && rest.next().is_none()
        })
    };
    ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(&stem.as_str())
        || numbered("COM")
        || numbered("LPT")
}

/// Shared validation for all user-entered new names (`mkdir`, `touch`, `rename`, manual copy rename).
///
/// Rejects empty strings, `.`, `..`, `/`, NUL bytes, control chars, BiDi chars,
/// platform length limits, and (on Windows) forbidden characters, trailing spaces/dots,
/// and reserved device names.
pub fn validate_new_name(input: &str, platform: NamePlatform) -> Result<RawName, NameReject> {
    if input.is_empty() {
        return Err(NameReject::Empty);
    }
    if input == "." {
        return Err(NameReject::Dot);
    }
    if input == ".." {
        return Err(NameReject::ParentDot);
    }
    for ch in input.chars() {
        if ch == '\0' {
            return Err(NameReject::NullByte);
        }
        if ch == '/' {
            return Err(NameReject::ContainsSlash);
        }
        if platform == NamePlatform::Windows && ch == '\\' {
            return Err(NameReject::ContainsBackslash);
        }
        if is_bidi_char(ch) {
            return Err(NameReject::BidiChar);
        }
        if is_forbidden_control_char(ch) {
            return Err(NameReject::ControlChar);
        }
    }
    match platform {
        NamePlatform::Posix => {
            let len = input.len();
            if len > POSIX_NAME_MAX_BYTES {
                return Err(NameReject::TooLongBytes {
                    len,
                    max: POSIX_NAME_MAX_BYTES,
                });
            }
        }
        NamePlatform::Windows => {
            if input.chars().any(|c| "<>:\"/\\|?*".contains(c)) {
                return Err(NameReject::WindowsForbiddenChar);
            }
            if input.ends_with([' ', '.']) {
                return Err(NameReject::WindowsTrailingSpaceOrDot);
            }
            let utf16_len = input.encode_utf16().count();
            if utf16_len > WINDOWS_NAME_MAX_UTF16 {
                return Err(NameReject::TooLongUtf16 {
                    len: utf16_len,
                    max: WINDOWS_NAME_MAX_UTF16,
                });
            }
            if is_windows_reserved_name(input) {
                return Err(NameReject::WindowsReservedName);
            }
        }
    }
    RawName::from_str_checked(input).map_err(|_| NameReject::TooLongBytes {
        len: input.len(),
        max: POSIX_NAME_MAX_BYTES,
    })
}

/// Checks whether an existing `RawName` (for example from a remote server during copy)
/// can be stored as a filename on `platform`.
pub fn validate_raw_name_on_platform(
    name: &RawName,
    platform: NamePlatform,
) -> Result<(), NameReject> {
    match platform {
        NamePlatform::Posix => {
            if name.byte_len() > POSIX_NAME_MAX_BYTES {
                return Err(NameReject::TooLongBytes {
                    len: name.byte_len(),
                    max: POSIX_NAME_MAX_BYTES,
                });
            }
            Ok(())
        }
        NamePlatform::Windows => {
            let text = std::str::from_utf8(name.as_bytes()).map_err(|_| NameReject::InvalidUtf8)?;
            if text.chars().any(|c| c < ' ' || "<>:\"/\\|?*".contains(c)) {
                return Err(NameReject::WindowsForbiddenChar);
            }
            if text.ends_with([' ', '.']) {
                return Err(NameReject::WindowsTrailingSpaceOrDot);
            }
            let utf16_len = text.encode_utf16().count();
            if utf16_len > WINDOWS_NAME_MAX_UTF16 {
                return Err(NameReject::TooLongUtf16 {
                    len: utf16_len,
                    max: WINDOWS_NAME_MAX_UTF16,
                });
            }
            if is_windows_reserved_name(text) {
                return Err(NameReject::WindowsReservedName);
            }
            Ok(())
        }
    }
}

/// Reports whether `name` is currently hidden by `show_hidden == false` and/or an active `filter`.
pub fn entry_hidden_by(name: &RawName, show_hidden: bool, filter: &str) -> DeedHiddenBy {
    let by_hidden = name.is_hidden() && !show_hidden;
    let by_filter = if filter.is_empty() {
        false
    } else {
        let needle = filter.to_lowercase();
        !name.bounded_sort_key().contains(&needle)
    };
    match (by_hidden, by_filter) {
        (false, false) => DeedHiddenBy::None,
        (true, false) => DeedHiddenBy::Hidden,
        (false, true) => DeedHiddenBy::Filter,
        (true, true) => DeedHiddenBy::Both,
    }
}

/// Returns `true` if `name` matches the temporary file naming pattern used by `TransferQueue`.
pub fn is_transfer_temp_name(name: &RawName) -> bool {
    let Some(text) = std::str::from_utf8(name.as_bytes()).ok() else {
        return false;
    };
    let Some(rest) = text.strip_prefix(".rootrunner-part-t") else {
        return false;
    };
    let Some(rest) = rest.strip_suffix(".tmp") else {
        return false;
    };
    let Some((t_part, j_part)) = rest.split_once("-j") else {
        return false;
    };
    !t_part.is_empty()
        && !j_part.is_empty()
        && t_part.bytes().all(|b| b.is_ascii_digit())
        && j_part.bytes().all(|b| b.is_ascii_digit())
}
