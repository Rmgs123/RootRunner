//! Самостоятельная библиотека эмуляции терминала для 3D-мониторов RootRunner.
//!
//! Один экземпляр [`Terminal`] соответствует одному независимому сеансу.
//! Библиотека работает только на входящих/исходящих байтах и не открывает SSH,
//! локальный PTY, системный буфер обмена, браузер или файлы.
//!
//! # Пример
//!
//! ```
//! use rootrunner_terminal::{Key, Limits, Modifiers, ScreenUpdate, Size, Terminal};
//!
//! let mut term = Terminal::new(Size::new(80, 24), Limits::default())?;
//! let mut screen = match term.changes_since(None) {
//!     ScreenUpdate::Full(snap) => snap,
//!     _ => unreachable!(),
//! };
//!
//! term.feed(b"\x1b[32mOK\x1b[0m \xd0\xbf\xd1\x80\xd0\xb8\xd0\xb2\xd0\xb5\xd1\x82");
//! let delta = term.changes_since(Some(screen.revision));
//! assert_eq!(delta.transmitted_rows(), 1);
//! screen.apply(delta);
//! assert_eq!(screen.rows[0].plain_text(), "OK привет");
//!
//! let ctrl_c = term.encode_key(Key::Char('c'), Modifiers::CTRL)?;
//! assert_eq!(ctrl_c, vec![0x03]);
//! # Ok::<(), rootrunner_terminal::TerminalError>(())
//! ```

#![forbid(unsafe_code)]

mod input;
mod selection;
mod snapshot;
mod terminal;
mod types;

pub use input::{
    Key, Modifiers, PasteKind, PastePlan, PasteWarning, encode_key_with_mode, prepare_paste_bytes,
};
pub use snapshot::{RowPatch, ScreenPatch, ScreenUpdate, Snapshot};
pub use terminal::Terminal;
pub use types::{
    BoundaryCounters, Cell, CellPos, CellStyle, Color, Cursor, HARD_MAX_COLUMNS,
    HARD_MAX_PASTE_BYTES, HARD_MAX_RESPONSE_BYTES, HARD_MAX_ROWS, HARD_MAX_SCROLLBACK, Limits,
    Modes, Row, ScrollState, SessionState, Size, TerminalError,
};
