//! Базовые типы терминального экрана, размеров, ограничений, цветов, атрибутов и ошибок.
//! Порядок координат и размеров в публичном API всегда: сначала колонки (`columns` / `column`),
//! затем строки (`rows` / `row`).

use std::fmt;

use serde::{Deserialize, Serialize};

/// Жёсткий верхний предел числа колонок для защиты от чрезмерного выделения памяти.
pub const HARD_MAX_COLUMNS: u16 = 512;
/// Жёсткий верхний предел числа строк для защиты от чрезмерного выделения памяти.
pub const HARD_MAX_ROWS: u16 = 256;
/// Жёсткий верхний предел глубины истории прокрутки (в строках).
pub const HARD_MAX_SCROLLBACK: usize = 20_000;
/// Жёсткий верхний предел размера одной вставки (1 МиБ).
pub const HARD_MAX_PASTE_BYTES: usize = 1024 * 1024;
/// Жёсткий верхний предел буфера ответов эмулятора (DSR / DA1).
pub const HARD_MAX_RESPONSE_BYTES: usize = 4096;

/// Размеры видимой сетки терминала: всегда `(columns, rows)`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Size {
    pub columns: u16,
    pub rows: u16,
}

impl Size {
    /// Создаёт размер `(columns, rows)`.
    pub const fn new(columns: u16, rows: u16) -> Self {
        Self { columns, rows }
    }
}

/// Позиция ячейки на экране: всегда `(column, row)`, индексация с нуля.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct CellPos {
    pub column: u16,
    pub row: u16,
}

impl CellPos {
    pub const fn new(column: u16, row: u16) -> Self {
        Self { column, row }
    }
}

/// Безопасные ограничения одного терминального сеанса.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Limits {
    /// Максимально допустимое число колонок (1..=HARD_MAX_COLUMNS).
    pub max_columns: u16,
    /// Максимально допустимое число строк (1..=HARD_MAX_ROWS).
    pub max_rows: u16,
    /// Максимальное число строк в истории прокрутки (0..=HARD_MAX_SCROLLBACK).
    pub max_scrollback: usize,
    /// Размер одной порции при обработке длинного входящего потока `feed`.
    pub max_feed_chunk: usize,
    /// Максимальный размер текста вставки в байтах UTF-8.
    pub max_paste_bytes: usize,
    /// Максимальный размер буфера ответов эмулятора на запросы терминала (DSR / DA1).
    pub max_response_bytes: usize,
    /// Максимальная длина заголовка окна (OSC 0/2) в байтах UTF-8.
    pub max_title_bytes: usize,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            max_columns: 300,
            max_rows: 120,
            max_scrollback: 2_000,
            max_feed_chunk: 4096,
            max_paste_bytes: 64 * 1024,
            max_response_bytes: 256,
            max_title_bytes: 256,
        }
    }
}

impl Limits {
    pub(crate) fn validate(&self) -> Result<(), TerminalError> {
        if self.max_columns == 0 || self.max_columns > HARD_MAX_COLUMNS {
            return Err(TerminalError::InvalidLimits {
                reason: "max_columns вне допустимого диапазона 1..=512",
            });
        }
        if self.max_rows == 0 || self.max_rows > HARD_MAX_ROWS {
            return Err(TerminalError::InvalidLimits {
                reason: "max_rows вне допустимого диапазона 1..=256",
            });
        }
        if self.max_scrollback > HARD_MAX_SCROLLBACK {
            return Err(TerminalError::InvalidLimits {
                reason: "max_scrollback превышает верхнюю границу 20000",
            });
        }
        if self.max_feed_chunk == 0 {
            return Err(TerminalError::InvalidLimits {
                reason: "max_feed_chunk должен быть больше 0",
            });
        }
        if self.max_paste_bytes == 0 || self.max_paste_bytes > HARD_MAX_PASTE_BYTES {
            return Err(TerminalError::InvalidLimits {
                reason: "max_paste_bytes вне допустимого диапазона 1..=1048576",
            });
        }
        if self.max_response_bytes > HARD_MAX_RESPONSE_BYTES {
            return Err(TerminalError::InvalidLimits {
                reason: "max_response_bytes превышает верхнюю границу 4096",
            });
        }
        Ok(())
    }

    pub(crate) fn validate_size(&self, size: Size) -> Result<(), TerminalError> {
        if size.columns == 0
            || size.rows == 0
            || size.columns > self.max_columns
            || size.rows > self.max_rows
        {
            return Err(TerminalError::InvalidSize {
                requested: size,
                max: Size::new(self.max_columns, self.max_rows),
            });
        }
        Ok(())
    }
}

/// Ошибки терминальной библиотеки. Никогда не включают текст экрана, клавиш или вставки.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TerminalError {
    InvalidLimits { reason: &'static str },
    InvalidSize { requested: Size, max: Size },
    Disconnected,
    PasteTooLarge { bytes: usize, max: usize },
    UnsupportedFunctionKey { number: u8 },
}

impl fmt::Display for TerminalError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidLimits { reason } => write!(f, "некорректные ограничения: {reason}"),
            Self::InvalidSize { requested, max } => write!(
                f,
                "недопустимый размер терминала {}x{} (допустимо 1..={} x 1..={})",
                requested.columns, requested.rows, max.columns, max.rows
            ),
            Self::Disconnected => {
                write!(f, "сеанс терминала отключён: исходящий ввод запрещён")
            }
            Self::PasteTooLarge { bytes, max } => write!(
                f,
                "вставка превышает лимит: {bytes} байт при максимуме {max} байт"
            ),
            Self::UnsupportedFunctionKey { number } => {
                write!(
                    f,
                    "недопустимый номер функциональной клавиши F{number} (ожидается 1..=12)"
                )
            }
        }
    }
}

impl std::error::Error for TerminalError {}

/// Цвет текста или фона ячейки терминала.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum Color {
    /// Цвет темы по умолчанию.
    #[default]
    Default,
    /// Индекс палитры xterm-256: 0..=7 обычные, 8..=15 яркие, 16..=255 расширенные.
    Indexed(u8),
    /// 24-битный TrueColor RGB.
    Rgb { r: u8, g: u8, b: u8 },
}

impl From<vt100::Color> for Color {
    fn from(color: vt100::Color) -> Self {
        match color {
            vt100::Color::Default => Self::Default,
            vt100::Color::Idx(idx) => Self::Indexed(idx),
            vt100::Color::Rgb(r, g, b) => Self::Rgb { r, g, b },
        }
    }
}

/// Атрибуты и цвета одной ячейки экрана.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub struct CellStyle {
    pub fg: Color,
    pub bg: Color,
    pub bold: bool,
    pub dim: bool,
    pub italic: bool,
    pub underline: bool,
    pub inverse: bool,
}

/// Одна ячейка сетки экрана.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Cell {
    /// Текст ячейки (обычно один символ + возможные combining-знаки; пустая неинициализированная — `""`).
    pub text: String,
    /// Ширина в колонках: `1` — обычная/пустая, `2` — широкий символ (CJK/эмодзи), `0` — вторая половина широкого.
    pub width: u8,
    /// Цвета и стили ячейки.
    pub style: CellStyle,
}

impl Cell {
    fn style_from_vt100(cell: &vt100::Cell) -> CellStyle {
        CellStyle {
            fg: Color::from(cell.fgcolor()),
            bg: Color::from(cell.bgcolor()),
            bold: cell.bold(),
            dim: cell.dim(),
            italic: cell.italic(),
            underline: cell.underline(),
            inverse: cell.inverse(),
        }
    }

    pub(crate) fn from_vt100(cell: &vt100::Cell) -> Self {
        let width = if cell.is_wide_continuation() {
            0
        } else if cell.is_wide() {
            2
        } else {
            1
        };
        let text = if cell.has_contents() {
            cell.contents().to_string()
        } else {
            String::new()
        };
        Self {
            text,
            width,
            style: Self::style_from_vt100(cell),
        }
    }

    /// Очищенная ячейка на правой границе, если широкий символ из истории не помещается
    /// целиком после сужения ширины (аналог `vt100::row::Row::set_truncated`).
    pub(crate) fn cleared_from_vt100(cell: &vt100::Cell) -> Self {
        Self {
            text: String::new(),
            width: 1,
            style: Self::style_from_vt100(cell),
        }
    }

    /// Проверяет совпадение ячейки с ячейкой `vt100` без выделения памяти (используется в debug-инвариантах).
    #[cfg(debug_assertions)]
    pub(crate) fn matches_vt100(&self, other: &vt100::Cell, truncate_wide_edge: bool) -> bool {
        if truncate_wide_edge {
            return self.width == 1
                && self.text.is_empty()
                && self.style == Self::style_from_vt100(other);
        }
        let other_width = if other.is_wide_continuation() {
            0
        } else if other.is_wide() {
            2
        } else {
            1
        };
        let other_text = if other.has_contents() {
            other.contents()
        } else {
            ""
        };
        self.width == other_width
            && self.style == Self::style_from_vt100(other)
            && self.text == other_text
    }

    /// Обновляет ячейку на месте из `vt100::Cell`, переиспользуя буфер `String`.
    /// Возвращает `true`, если хотя бы одно поле ячейки изменилось.
    pub(crate) fn sync_from_vt100(
        &mut self,
        other: &vt100::Cell,
        truncate_wide_edge: bool,
    ) -> bool {
        let new_style = Self::style_from_vt100(other);
        let (new_width, new_text): (u8, &str) = if truncate_wide_edge {
            (1, "")
        } else {
            let w = if other.is_wide_continuation() {
                0
            } else if other.is_wide() {
                2
            } else {
                1
            };
            let t = if other.has_contents() {
                other.contents()
            } else {
                ""
            };
            (w, t)
        };

        if self.width == new_width && self.style == new_style && self.text == new_text {
            return false;
        }
        self.width = new_width;
        self.style = new_style;
        self.text.clear();
        self.text.push_str(new_text);
        true
    }
}

/// Безопасный `Debug` без печати содержимого экрана.
impl fmt::Debug for Cell {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Cell")
            .field("text_bytes", &self.text.len())
            .field("width", &self.width)
            .field("style", &self.style)
            .finish()
    }
}

/// Одна строка видимой сетки терминала.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Row {
    pub cells: Vec<Cell>,
    /// `true`, если строка перенесена по правому краю и продолжается на следующей строке.
    pub wrapped: bool,
}

impl Row {
    /// Собирает отображаемый текст строки без хвостовых пустых ячеек (для проверки и чтения).
    pub fn plain_text(&self) -> String {
        let mut out = String::new();
        let mut last_non_empty = 0usize;
        for cell in &self.cells {
            if cell.width == 0 {
                continue;
            }
            if cell.text.is_empty() {
                out.push(' ');
            } else {
                out.push_str(&cell.text);
                if cell.text != " " {
                    last_non_empty = out.len();
                }
            }
        }
        out.truncate(last_non_empty);
        out
    }

    /// Собирает текст строки, сохраняя напечатанные пробелы (`text == " "`),
    /// и отбрасывая только неинициализированные пустые ячейки в конце строки.
    pub fn text_preserving_spaces(&self) -> String {
        let mut out = String::new();
        let mut last_present = 0usize;
        for cell in &self.cells {
            if cell.width == 0 {
                continue;
            }
            if cell.text.is_empty() {
                out.push(' ');
            } else {
                out.push_str(&cell.text);
                last_present = out.len();
            }
        }
        out.truncate(last_present);
        out
    }
}

impl fmt::Debug for Row {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Row")
            .field("columns", &self.cells.len())
            .field("wrapped", &self.wrapped)
            .finish()
    }
}

/// Позиция и видимость курсора.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Cursor {
    pub column: u16,
    pub row: u16,
    /// `true`, если курсор не скрыт приложением и видимое окно находится внизу (не прокручено в историю).
    pub visible: bool,
    /// `true`, если сам эмулятор не скрыл курсор (даже при просмотре истории).
    pub enabled: bool,
}

/// Активные режимы терминала, влияющие на отрисовку и кодирование ввода.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Modes {
    pub alternate_screen: bool,
    pub application_cursor: bool,
    pub bracketed_paste: bool,
}

/// Состояние окна истории прокрутки.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct ScrollState {
    /// Текущее смещение вверх от живого экрана (`0` — показ последних строк).
    pub offset: usize,
    /// Доступное число строк в буфере истории (`0` на дополнительном экране).
    pub len: usize,
    /// Настроенный лимит истории прокрутки.
    pub capacity: usize,
}

/// Состояние жизненного цикла терминального сеанса.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SessionState {
    Active,
    Disconnected,
}

/// Пассивные счётчики событий границ сеанса (TERM-09):
/// терминал никогда не вызывает системный буфер обмена, браузер, звук или ОС сам.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct BoundaryCounters {
    pub bell_count: u64,
    pub blocked_osc52_count: u64,
    pub ignored_hyperlink_count: u64,
    pub ignored_resize_requests: u64,
    pub invalid_utf8_count: u64,
    pub responses_truncated: bool,
}
