//! Кодирование клавиатуры (TERM-07) и безопасная подготовка вставки (TERM-08).
//! Библиотека не работает с системным буфером обмена и не управляет фокусом окна.

use std::fmt;

use serde::{Deserialize, Serialize};

use crate::types::TerminalError;

/// Модификаторы нажатия физической клавиши.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Hash, Serialize, Deserialize)]
pub struct Modifiers {
    pub shift: bool,
    pub alt: bool,
    pub ctrl: bool,
}

impl Modifiers {
    pub const NONE: Self = Self {
        shift: false,
        alt: false,
        ctrl: false,
    };
    pub const SHIFT: Self = Self {
        shift: true,
        alt: false,
        ctrl: false,
    };
    pub const ALT: Self = Self {
        shift: false,
        alt: true,
        ctrl: false,
    };
    pub const CTRL: Self = Self {
        shift: false,
        alt: false,
        ctrl: true,
    };

    /// Код модификатора xterm (`1 + shift(1) + alt(2) + ctrl(4)`), либо `None` если модификаторов нет.
    fn xterm_code(self) -> Option<u8> {
        let bits = u8::from(self.shift) | (u8::from(self.alt) << 1) | (u8::from(self.ctrl) << 2);
        if bits == 0 { None } else { Some(bits + 1) }
    }
}

/// Физические клавиши (отделены от ввода произвольного текста Unicode через `encode_text`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Key {
    /// Клавиша символа (используется для ASCII/Ctrl/Alt сочетаний).
    Char(char),
    Enter,
    Backspace,
    Tab,
    Escape,
    Up,
    Down,
    Left,
    Right,
    Home,
    End,
    Insert,
    Delete,
    PageUp,
    PageDown,
    /// Функциональная клавиша F1..=F12.
    F(u8),
}

/// Кодирует физическую клавишу с модификаторами в байты xterm с учётом режима
/// прикладного курсора (`application_cursor`, DECCKM).
pub fn encode_key_with_mode(
    key: Key,
    modifiers: Modifiers,
    application_cursor: bool,
) -> Result<Vec<u8>, TerminalError> {
    let bytes = match key {
        Key::Enter => {
            if modifiers.alt {
                b"\x1b\r".to_vec()
            } else {
                b"\r".to_vec()
            }
        }
        Key::Backspace => match (modifiers.alt, modifiers.ctrl) {
            (false, false) => vec![0x7F],
            (false, true) => vec![0x08],
            (true, false) => vec![0x1B, 0x7F],
            (true, true) => vec![0x1B, 0x08],
        },
        Key::Tab => {
            if modifiers.shift {
                b"\x1b[Z".to_vec()
            } else if modifiers.alt {
                b"\x1b\t".to_vec()
            } else {
                b"\t".to_vec()
            }
        }
        Key::Escape => vec![0x1B],
        Key::Up => encode_cursor_key(b'A', modifiers, application_cursor),
        Key::Down => encode_cursor_key(b'B', modifiers, application_cursor),
        Key::Right => encode_cursor_key(b'C', modifiers, application_cursor),
        Key::Left => encode_cursor_key(b'D', modifiers, application_cursor),
        Key::Home => encode_cursor_key(b'H', modifiers, application_cursor),
        Key::End => encode_cursor_key(b'F', modifiers, application_cursor),
        Key::Insert => encode_tilde_key(2, modifiers),
        Key::Delete => encode_tilde_key(3, modifiers),
        Key::PageUp => encode_tilde_key(5, modifiers),
        Key::PageDown => encode_tilde_key(6, modifiers),
        Key::F(n) => encode_function_key(n, modifiers)?,
        Key::Char(ch) => encode_char_key(ch, modifiers),
    };
    Ok(bytes)
}

fn encode_cursor_key(final_byte: u8, modifiers: Modifiers, application_cursor: bool) -> Vec<u8> {
    if let Some(code) = modifiers.xterm_code() {
        format!("\x1b[1;{code}{}", final_byte as char).into_bytes()
    } else if application_cursor {
        vec![0x1B, b'O', final_byte]
    } else {
        vec![0x1B, b'[', final_byte]
    }
}

fn encode_tilde_key(num: u8, modifiers: Modifiers) -> Vec<u8> {
    if let Some(code) = modifiers.xterm_code() {
        format!("\x1b[{num};{code}~").into_bytes()
    } else {
        format!("\x1b[{num}~").into_bytes()
    }
}

fn encode_function_key(number: u8, modifiers: Modifiers) -> Result<Vec<u8>, TerminalError> {
    let bytes = match number {
        1..=4 => {
            let suffix = match number {
                1 => b'P',
                2 => b'Q',
                3 => b'R',
                4 => b'S',
                _ => unreachable!(),
            };
            if let Some(code) = modifiers.xterm_code() {
                format!("\x1b[1;{code}{}", suffix as char).into_bytes()
            } else {
                vec![0x1B, b'O', suffix]
            }
        }
        5 => encode_tilde_key(15, modifiers),
        6 => encode_tilde_key(17, modifiers),
        7 => encode_tilde_key(18, modifiers),
        8 => encode_tilde_key(19, modifiers),
        9 => encode_tilde_key(20, modifiers),
        10 => encode_tilde_key(21, modifiers),
        11 => encode_tilde_key(23, modifiers),
        12 => encode_tilde_key(24, modifiers),
        _ => return Err(TerminalError::UnsupportedFunctionKey { number }),
    };
    Ok(bytes)
}

fn encode_char_key(ch: char, modifiers: Modifiers) -> Vec<u8> {
    if modifiers.ctrl {
        let ctrl_byte = match ch {
            '@' | ' ' | '2' => Some(0x00),
            'a'..='z' => Some((ch as u8) - b'a' + 1),
            'A'..='Z' => Some((ch as u8) - b'A' + 1),
            '[' | '3' => Some(0x1B),
            '\\' | '4' => Some(0x1C),
            ']' | '5' => Some(0x1D),
            '^' | '6' => Some(0x1E),
            '_' | '7' | '/' => Some(0x1F),
            '?' | '8' => Some(0x7F),
            _ => None,
        };
        if let Some(b) = ctrl_byte {
            return if modifiers.alt {
                vec![0x1B, b]
            } else {
                vec![b]
            };
        }
    }

    let mut out = Vec::with_capacity(5);
    if modifiers.alt {
        out.push(0x1B);
    }
    let mut buf = [0u8; 4];
    out.extend_from_slice(ch.encode_utf8(&mut buf).as_bytes());
    out
}

/// Классификация текста вставки.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PasteKind {
    Empty,
    SingleLine,
    MultiLine,
}

/// Предупреждения для клиента перед отправкой вставки в терминал (TERM-08).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum PasteWarning {
    /// Текст содержит переводы строк (риск немедленного запуска команд в оболочке).
    MultiLine,
    /// Текст содержит символ ESC (`0x1B`, риск подмены управляющей последовательности).
    ContainsEscape,
    /// Текст содержит прочие управляющие символы (кроме LF, CR и Tab).
    ContainsControlChars,
    /// В режиме bracketed paste встроенные байты ESC были удалены, чтобы не допустить
    /// преждевременного закрытия `\x1b[201~`.
    StrippedEscapesInBracketedPaste,
}

/// Подготовленный план вставки без обращения к системному буферу обмена.
/// Не добавляет завершающий Enter автоматически.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PastePlan {
    /// Готовые к отправке в PTY байты (если клиент подтвердил вставку).
    pub bytes: Vec<u8>,
    pub kind: PasteKind,
    pub bracketed: bool,
    pub line_count: usize,
    pub contains_tab: bool,
    /// `true`, если клиенту 3D/UI нужно показать подтверждение перед отправкой вставки.
    pub needs_confirmation: bool,
    pub warnings: Vec<PasteWarning>,
}

/// Безопасный `Debug` без печати содержимого вставки (TERM-09).
impl fmt::Debug for PastePlan {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PastePlan")
            .field("bytes_len", &self.bytes.len())
            .field("kind", &self.kind)
            .field("bracketed", &self.bracketed)
            .field("line_count", &self.line_count)
            .field("contains_tab", &self.contains_tab)
            .field("needs_confirmation", &self.needs_confirmation)
            .field("warnings", &self.warnings)
            .finish()
    }
}

/// Анализирует текст вставки и формирует байты для передачи в PTY с учётом
/// режима `bracketed_paste` и лимита `max_paste_bytes`.
/// Автоматически Enter не добавляется.
pub fn prepare_paste_bytes(
    text: &str,
    bracketed_paste: bool,
    max_paste_bytes: usize,
) -> Result<PastePlan, TerminalError> {
    if text.len() > max_paste_bytes {
        return Err(TerminalError::PasteTooLarge {
            bytes: text.len(),
            max: max_paste_bytes,
        });
    }
    if text.is_empty() {
        return Ok(PastePlan {
            bytes: Vec::new(),
            kind: PasteKind::Empty,
            bracketed: bracketed_paste,
            line_count: 0,
            contains_tab: false,
            needs_confirmation: false,
            warnings: Vec::new(),
        });
    }

    let mut normalized = Vec::with_capacity(text.len());
    let mut newline_breaks = 0usize;
    let mut contains_escape = false;
    let mut contains_control = false;
    let mut contains_tab = false;
    let mut stripped_escapes = false;

    let mut chars = text.chars().peekable();
    while let Some(ch) = chars.next() {
        match ch {
            '\r' => {
                if chars.peek() == Some(&'\n') {
                    chars.next();
                }
                newline_breaks += 1;
                normalized.push(b'\r');
            }
            '\n' => {
                newline_breaks += 1;
                normalized.push(b'\r');
            }
            '\t' => {
                contains_tab = true;
                normalized.push(b'\t');
            }
            '\x1b' => {
                contains_escape = true;
                if bracketed_paste {
                    // В режиме bracketed paste не позволяем тексту вставки подделать `\x1b[201~`.
                    stripped_escapes = true;
                } else {
                    normalized.push(0x1B);
                }
            }
            c if is_control_or_invisible_paste_char(c) => {
                contains_control = true;
                let mut buf = [0u8; 4];
                normalized.extend_from_slice(c.encode_utf8(&mut buf).as_bytes());
            }
            c => {
                let mut buf = [0u8; 4];
                normalized.extend_from_slice(c.encode_utf8(&mut buf).as_bytes());
            }
        }
    }

    let mut warnings = Vec::new();
    let kind = if newline_breaks > 0 {
        warnings.push(PasteWarning::MultiLine);
        PasteKind::MultiLine
    } else {
        PasteKind::SingleLine
    };
    if contains_escape {
        warnings.push(PasteWarning::ContainsEscape);
    }
    if contains_control {
        warnings.push(PasteWarning::ContainsControlChars);
    }
    if stripped_escapes {
        warnings.push(PasteWarning::StrippedEscapesInBracketedPaste);
    }

    let needs_confirmation = newline_breaks > 0 || contains_escape || contains_control;

    let bytes = if bracketed_paste {
        let mut wrapped = Vec::with_capacity(normalized.len() + 12);
        wrapped.extend_from_slice(b"\x1b[200~");
        wrapped.extend_from_slice(&normalized);
        wrapped.extend_from_slice(b"\x1b[201~");
        wrapped
    } else {
        normalized
    };

    Ok(PastePlan {
        bytes,
        kind,
        bracketed: bracketed_paste,
        line_count: newline_breaks + 1,
        contains_tab,
        needs_confirmation,
        warnings,
    })
}

/// Управляющие (C0/C1) и невидимые/BiDi-знаки форматирования Unicode, которые
/// визуально незаметны или искажают отображение строки и требуют подтверждения вставки.
fn is_control_or_invisible_paste_char(ch: char) -> bool {
    ch.is_control()
        || matches!(
            ch,
            '\u{00AD}' // Soft Hyphen
            | '\u{061C}' // Arabic Letter Mark
            | '\u{200B}'..='\u{200F}' // ZWSP, ZWNJ, ZWJ, LRM, RLM
            | '\u{2028}'..='\u{202E}' // Line/Paragraph Separators, BiDi LRE..RLO
            | '\u{2060}'..='\u{2064}' // Word Joiner & invisible operators
            | '\u{2066}'..='\u{2069}' // BiDi Isolates LRI..PDI
            | '\u{FEFF}' // BOM / ZWNBSP
        )
}
