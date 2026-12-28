//! Один изолированный терминальный сеанс: разбор байтового потока через `vt100`,
//! история прокрутки, изменение размера, инкрементальные изменения и границы сеанса.

use std::fmt;
use std::num::NonZeroU16;

use crate::input::{Key, Modifiers, PastePlan, encode_key_with_mode, prepare_paste_bytes};
use crate::selection::extract_selection;
use crate::snapshot::{RowPatch, ScreenPatch, ScreenUpdate, Snapshot};
use crate::types::{
    BoundaryCounters, Cell, CellPos, Cursor, Limits, Modes, Row, ScrollState, SessionState, Size,
    TerminalError,
};

/// Внутренние пассивные коллбэки для `vt100::Parser`:
/// никаких обращений к ОС, буферу обмена, браузеру, файлам или звуку.
#[derive(Default)]
struct SessionCallbacks {
    max_response_bytes: usize,
    max_title_bytes: usize,
    title: String,
    title_dirty: bool,
    boundaries: BoundaryCounters,
    pending_responses: Vec<u8>,
}

impl SessionCallbacks {
    fn new(limits: &Limits) -> Self {
        Self {
            max_response_bytes: limits.max_response_bytes,
            max_title_bytes: limits.max_title_bytes,
            title: String::new(),
            title_dirty: false,
            boundaries: BoundaryCounters::default(),
            pending_responses: Vec::new(),
        }
    }

    fn push_response(&mut self, bytes: &[u8]) {
        if self.pending_responses.len() + bytes.len() <= self.max_response_bytes {
            self.pending_responses.extend_from_slice(bytes);
        } else {
            self.boundaries.responses_truncated = true;
        }
    }

    fn update_title(&mut self, raw: &[u8]) {
        let decoded = String::from_utf8_lossy(raw);
        let mut sanitized = String::with_capacity(decoded.len().min(self.max_title_bytes));
        for ch in decoded.chars() {
            if ch.is_control() {
                continue;
            }
            if sanitized.len() + ch.len_utf8() > self.max_title_bytes {
                break;
            }
            sanitized.push(ch);
        }
        if sanitized != self.title {
            self.title = sanitized;
            self.title_dirty = true;
        }
    }
}

impl vt100::Callbacks for SessionCallbacks {
    fn audible_bell(&mut self, _: &mut vt100::Screen) {
        self.boundaries.bell_count = self.boundaries.bell_count.saturating_add(1);
    }

    fn visual_bell(&mut self, _: &mut vt100::Screen) {
        self.boundaries.bell_count = self.boundaries.bell_count.saturating_add(1);
    }

    fn resize(&mut self, _: &mut vt100::Screen, _request: (u16, u16)) {
        // Сервер не может самостоятельно менять размер 3D-монитора.
        self.boundaries.ignored_resize_requests =
            self.boundaries.ignored_resize_requests.saturating_add(1);
    }

    fn set_window_title(&mut self, _: &mut vt100::Screen, title: &[u8]) {
        self.update_title(title);
    }

    fn copy_to_clipboard(&mut self, _: &mut vt100::Screen, _ty: &[u8], _data: &[u8]) {
        // OSC 52: никакого автоматического доступа к буферу обмена ОС.
        self.boundaries.blocked_osc52_count = self.boundaries.blocked_osc52_count.saturating_add(1);
    }

    fn paste_from_clipboard(&mut self, _: &mut vt100::Screen, _ty: &[u8]) {
        // OSC 52 query: никакого чтения буфера обмена ОС.
        self.boundaries.blocked_osc52_count = self.boundaries.blocked_osc52_count.saturating_add(1);
    }

    fn unhandled_char(&mut self, _: &mut vt100::Screen, c: char) {
        // Основа vt100 0.18.1 передаёт U+FFFD от неверного UTF-8 в unhandled_char,
        // не печатая глиф в сетку; фиксируем событие счётчиком без сбоя потока.
        if c == '\u{FFFD}' {
            self.boundaries.invalid_utf8_count =
                self.boundaries.invalid_utf8_count.saturating_add(1);
        }
    }

    fn unhandled_csi(
        &mut self,
        screen: &mut vt100::Screen,
        i1: Option<u8>,
        i2: Option<u8>,
        params: &[&[u16]],
        c: char,
    ) {
        if i1.is_some() || i2.is_some() {
            return;
        }
        let first_param = params.first().and_then(|sub| sub.first()).copied();
        match (c, first_param) {
            // DSR: CSI 6 n -> отчёт позиции курсора ESC [ row ; col R (1-индексация)
            ('n', Some(6)) => {
                let (row, col) = screen.cursor_position();
                let reply = format!("\x1b[{};{}R", usize::from(row) + 1, usize::from(col) + 1);
                self.push_response(reply.as_bytes());
            }
            // DSR: CSI 5 n -> статус устройства OK (ESC [ 0 n)
            ('n', Some(5)) => {
                self.push_response(b"\x1b[0n");
            }
            // DA1: CSI c / CSI 0 c -> базовый ответ VT100/xterm
            ('c', None | Some(0)) => {
                self.push_response(b"\x1b[?1;2c");
            }
            _ => {}
        }
    }

    fn unhandled_osc(&mut self, _: &mut vt100::Screen, params: &[&[u8]]) {
        if params.first().copied() == Some(b"8".as_slice()) {
            // OSC 8 гиперссылки: никакого автоматического открытия браузера.
            self.boundaries.ignored_hyperlink_count =
                self.boundaries.ignored_hyperlink_count.saturating_add(1);
        }
    }
}

/// Минимальный потоковый UTF-8 буфер на один сеанс (обход бага `vte 0.15.0` в
/// `advance_partial_utf8`, где теряется следующий ASCII-символ после многобайтного UTF-8
/// на границе двух вызовов `process`). На быстром пути не делает аллокаций.
#[derive(Default)]
struct Utf8Framer {
    carry: [u8; 4],
    carry_len: usize,
}

impl Utf8Framer {
    fn feed(&mut self, bytes: &[u8], mut emit: impl FnMut(&[u8])) {
        const REPLACEMENT_UTF8: &[u8] = "\u{FFFD}".as_bytes();
        let mut pos = 0usize;

        // 1. Завершаем незавершённый UTF-8 символ из предыдущего вызова feed().
        while self.carry_len > 0 && pos < bytes.len() {
            let next = bytes[pos];
            if (next & 0xC0) != 0x80 {
                // Предыдущий префикс оказался оборванным: выдаём один U+FFFD и оставляем `next`.
                self.carry_len = 0;
                emit(REPLACEMENT_UTF8);
                break;
            }
            self.carry[self.carry_len] = next;
            self.carry_len += 1;
            pos += 1;

            match std::str::from_utf8(&self.carry[..self.carry_len]) {
                Ok(_) => {
                    let completed = self.carry;
                    let len = self.carry_len;
                    self.carry_len = 0;
                    emit(&completed[..len]);
                }
                Err(err) if err.error_len().is_some() => {
                    // Невалидная последовательность (например overlong или > U+10FFFF).
                    self.carry_len = 0;
                    emit(REPLACEMENT_UTF8);
                }
                Err(_) => {
                    // Валидный незавершённый префикс — ждём следующий байт.
                }
            }
        }

        if pos >= bytes.len() {
            return;
        }
        let rest = &bytes[pos..];

        // 2. Проверяем хвост (до 3 последних байт): если в конце лежит незавершённый
        // валидный UTF-8 префикс, откладываем его в `carry` до следующего `feed()`.
        let split = incomplete_utf8_tail_start(rest);
        if split > 0 {
            emit(&rest[..split]);
        }
        if split < rest.len() {
            let tail = &rest[split..];
            self.carry[..tail.len()].copy_from_slice(tail);
            self.carry_len = tail.len();
        }
    }

    fn clear(&mut self) {
        self.carry_len = 0;
    }
}

/// Возвращает индекс начала незавершённого валидного UTF-8 префикса в конце `bytes`,
/// либо `bytes.len()`, если срез можно отдавать в `vt100` целиком.
fn incomplete_utf8_tail_start(bytes: &[u8]) -> usize {
    let len = bytes.len();
    let max_back = len.min(3);
    for back in 1..=max_back {
        let idx = len - back;
        if (bytes[idx] & 0xC0) != 0x80 {
            let tail = &bytes[idx..];
            if let Err(err) = std::str::from_utf8(tail)
                && err.valid_up_to() == 0
                && err.error_len().is_none()
            {
                return idx;
            }
            return len;
        }
    }
    len
}

/// Один независимый терминальный сеанс (1 экземпляр на монитор/консоль).
pub struct Terminal {
    parser: vt100::Parser<SessionCallbacks>,
    utf8: Utf8Framer,
    size: Size,
    limits: Limits,
    state: SessionState,

    // Состояние инкрементальных обновлений (O(rows), без очереди кадров).
    revision: u64,
    full_reset_revision: u64,
    title_revision: u64,
    rows: Vec<Row>,
    row_revisions: Vec<u64>,
    cursor: Cursor,
    modes: Modes,
    scroll: ScrollState,
    title: String,
    boundaries: BoundaryCounters,
}

impl Terminal {
    /// Создаёт новый терминальный сеанс с размерами `(columns, rows)` и ограничениями `limits`.
    /// Отклоняет нулевые и чрезмерные размеры до выделения буферов сетки.
    pub fn new(size: Size, limits: Limits) -> Result<Self, TerminalError> {
        limits.validate()?;
        limits.validate_size(size)?;

        let rows_nz = NonZeroU16::new(size.rows).ok_or(TerminalError::InvalidSize {
            requested: size,
            max: Size::new(limits.max_columns, limits.max_rows),
        })?;
        let cols_nz = NonZeroU16::new(size.columns).ok_or(TerminalError::InvalidSize {
            requested: size,
            max: Size::new(limits.max_columns, limits.max_rows),
        })?;
        let callbacks = SessionCallbacks::new(&limits);
        // Внутри vt100 порядок аргументов — (rows, cols), в нашем API — всегда (columns, rows).
        let parser =
            vt100::Parser::new_with_callbacks(rows_nz, cols_nz, limits.max_scrollback, callbacks);

        let screen = parser.screen();
        let rows = build_all_rows(screen, size);
        let row_revisions = vec![1; usize::from(size.rows)];
        let cursor = read_cursor(screen);
        let modes = read_modes(screen);
        let scroll = read_scroll(screen);

        Ok(Self {
            parser,
            utf8: Utf8Framer::default(),
            size,
            limits,
            state: SessionState::Active,
            revision: 1,
            full_reset_revision: 1,
            title_revision: 1,
            rows,
            row_revisions,
            cursor,
            modes,
            scroll,
            title: String::new(),
            boundaries: BoundaryCounters::default(),
        })
    }

    /// Текущий размер сетки `(columns, rows)`.
    pub const fn size(&self) -> Size {
        self.size
    }

    /// Действующие ограничения сеанса.
    pub const fn limits(&self) -> Limits {
        self.limits
    }

    /// Текущее состояние жизненного цикла сеанса (`Active` / `Disconnected`).
    pub const fn state(&self) -> SessionState {
        self.state
    }

    /// Текущий номер ревизии видимого состояния.
    pub const fn revision(&self) -> u64 {
        self.revision
    }

    /// Текущие режимы терминала (`alternate_screen`, `application_cursor`, `bracketed_paste`).
    pub const fn modes(&self) -> Modes {
        self.modes
    }

    /// Текущее состояние курсора.
    pub const fn cursor(&self) -> Cursor {
        self.cursor
    }

    /// Текущее состояние прокрутки истории.
    pub const fn scroll(&self) -> ScrollState {
        self.scroll
    }

    /// Текущий заголовок окна, заданный через OSC 0/2 (без управляющих символов).
    pub fn title(&self) -> &str {
        &self.title
    }

    /// Счётчики перехваченных событий границ сеанса (bell, OSC 52, OSC 8, resize).
    pub const fn boundaries(&self) -> BoundaryCounters {
        self.boundaries
    }

    /// Подаёт очередную порцию байтов, пришедших от удалённого PTY.
    /// Длинный ввод обрабатывается частями не больше `limits.max_feed_chunk`.
    /// После `disconnect()` новые байты игнорируются, чтобы последний экран остался замороженным.
    pub fn feed(&mut self, bytes: &[u8]) {
        if self.state != SessionState::Active || bytes.is_empty() {
            return;
        }
        let chunk_size = self.limits.max_feed_chunk;
        for chunk in bytes.chunks(chunk_size) {
            let parser = &mut self.parser;
            self.utf8
                .feed(chunk, |safe_slice| parser.process(safe_slice));
        }
        self.sync_view(false);
    }

    /// Изменяет размер видимой сетки `(columns, rows)`.
    /// Отклоняет нулевые и чрезмерные размеры до выделения памяти.
    pub fn resize(&mut self, new_size: Size) -> Result<(), TerminalError> {
        self.limits.validate_size(new_size)?;
        if new_size == self.size {
            return Ok(());
        }
        let rows_nz = NonZeroU16::new(new_size.rows).ok_or(TerminalError::InvalidSize {
            requested: new_size,
            max: Size::new(self.limits.max_columns, self.limits.max_rows),
        })?;
        let cols_nz = NonZeroU16::new(new_size.columns).ok_or(TerminalError::InvalidSize {
            requested: new_size,
            max: Size::new(self.limits.max_columns, self.limits.max_rows),
        })?;

        self.parser.set_size(rows_nz, cols_nz);
        self.size = new_size;
        self.sync_view(true);
        Ok(())
    }

    /// Прокручивает видимое окно вверх по истории на `lines` строк (в пределах доступной истории).
    pub fn scroll_up(&mut self, lines: usize) {
        if lines == 0 || self.modes.alternate_screen {
            return;
        }
        let current = self.parser.screen().scrollback();
        let max_len = self.parser.screen().scrollback_len();
        let target = current.saturating_add(lines).min(max_len);
        if target != current {
            self.parser.screen_mut().set_scrollback(target);
            self.sync_view(false);
        }
    }

    /// Прокручивает видимое окно вниз к новым строкам на `lines` строк.
    pub fn scroll_down(&mut self, lines: usize) {
        if lines == 0 {
            return;
        }
        let current = self.parser.screen().scrollback();
        let target = current.saturating_sub(lines);
        if target != current {
            self.parser.screen_mut().set_scrollback(target);
            self.sync_view(false);
        }
    }

    /// Возвращает видимое окно к самой последней строке (offset = 0).
    pub fn scroll_to_bottom(&mut self) {
        if self.parser.screen().scrollback() != 0 {
            self.parser.screen_mut().set_scrollback(0);
            self.sync_view(false);
        }
    }

    /// Переводит сеанс в состояние отключения: последний экран остаётся доступным для чтения
    /// и прокрутки, исходящий ввод запрещается, буфер ответов очищается.
    pub fn disconnect(&mut self) {
        if self.state == SessionState::Disconnected {
            return;
        }
        self.state = SessionState::Disconnected;
        self.utf8.clear();
        self.parser.callbacks_mut().pending_responses.clear();
        self.revision = self.revision.saturating_add(1);
    }

    /// Забирает накопленные безопасные ответы эмулятора на запросы терминала (DSR / DA1).
    /// После отключения всегда возвращает пустой вектор.
    pub fn take_responses(&mut self) -> Vec<u8> {
        if self.state != SessionState::Active {
            self.parser.callbacks_mut().pending_responses.clear();
            return Vec::new();
        }
        std::mem::take(&mut self.parser.callbacks_mut().pending_responses)
    }

    /// Кодирует нажатие физической клавиши с учётом текущего режима `application_cursor`.
    /// После `disconnect()` возвращает `Err(TerminalError::Disconnected)`.
    pub fn encode_key(&self, key: Key, modifiers: Modifiers) -> Result<Vec<u8>, TerminalError> {
        if self.state != SessionState::Active {
            return Err(TerminalError::Disconnected);
        }
        encode_key_with_mode(key, modifiers, self.modes.application_cursor)
    }

    /// Кодирует ввод текста Unicode (без добавления Enter).
    /// После `disconnect()` возвращает `Err(TerminalError::Disconnected)`.
    pub fn encode_text(&self, text: &str) -> Result<Vec<u8>, TerminalError> {
        if self.state != SessionState::Active {
            return Err(TerminalError::Disconnected);
        }
        Ok(text.as_bytes().to_vec())
    }

    /// Готовит текст вставки с учётом режима `bracketed_paste` и лимита `max_paste_bytes`,
    /// отмечая риски (несколько строк, ESC, управляющие символы) для подтверждения клиентом.
    /// После `disconnect()` возвращает `Err(TerminalError::Disconnected)`.
    pub fn prepare_paste(&self, text: &str) -> Result<PastePlan, TerminalError> {
        if self.state != SessionState::Active {
            return Err(TerminalError::Disconnected);
        }
        prepare_paste_bytes(
            text,
            self.modes.bracketed_paste,
            self.limits.max_paste_bytes,
        )
    }

    /// Извлекает текст выделения с видимого экрана с учётом переносов и широких ячеек.
    /// Доступно также после `disconnect()`, чтобы можно было скопировать последний экран.
    pub fn select_text(&self, start: CellPos, end: CellPos) -> String {
        extract_selection(&self.rows, start, end)
    }

    /// Возвращает полный снимок текущего видимого экрана.
    pub fn snapshot(&self) -> Snapshot {
        Snapshot {
            revision: self.revision,
            size: self.size,
            cursor: self.cursor,
            modes: self.modes,
            scroll: self.scroll,
            state: self.state,
            title: self.title.clone(),
            boundaries: self.boundaries,
            rows: self.rows.clone(),
        }
    }

    /// Возвращает только изменения, произошедшие после `since_revision`:
    /// - `None`, неизвестная ревизия, смена размера или буфера (alt-screen) -> `ScreenUpdate::Full`;
    /// - без изменений -> `ScreenUpdate::Unchanged`;
    /// - иначе -> `ScreenUpdate::Patch` с изменёнными строками (или `rows: None`, если сменились только курсор/свойства).
    pub fn changes_since(&self, since_revision: Option<u64>) -> ScreenUpdate {
        let Some(since) = since_revision else {
            return ScreenUpdate::Full(self.snapshot());
        };
        if since == self.revision {
            return ScreenUpdate::Unchanged {
                revision: self.revision,
            };
        }
        if since < self.full_reset_revision || since > self.revision {
            return ScreenUpdate::Full(self.snapshot());
        }

        let mut changed_rows = Vec::new();
        for (idx, &row_rev) in self.row_revisions.iter().enumerate() {
            if row_rev > since {
                changed_rows.push(RowPatch {
                    row: idx as u16,
                    content: self.rows[idx].clone(),
                });
            }
        }

        let rows = if changed_rows.is_empty() {
            None
        } else {
            Some(changed_rows)
        };
        let title = if self.title_revision > since {
            Some(self.title.clone())
        } else {
            None
        };

        ScreenUpdate::Patch(ScreenPatch {
            revision: self.revision,
            cursor: self.cursor,
            modes: self.modes,
            scroll: self.scroll,
            state: self.state,
            title,
            boundaries: self.boundaries,
            rows,
        })
    }

    fn sync_view(&mut self, force_full: bool) {
        let next_rev = self.revision.saturating_add(1);

        let new_modes = read_modes(self.parser.screen());
        let new_cursor = read_cursor(self.parser.screen());
        let new_scroll = read_scroll(self.parser.screen());

        let cb = self.parser.callbacks_mut();
        let new_boundaries = cb.boundaries;
        let title_changed = cb.title_dirty;
        let new_title = if title_changed {
            cb.title_dirty = false;
            Some(cb.title.clone())
        } else {
            None
        };

        let alt_switched = new_modes.alternate_screen != self.modes.alternate_screen;
        if force_full || alt_switched {
            self.rows = build_all_rows(self.parser.screen(), self.size);
            self.row_revisions = vec![next_rev; usize::from(self.size.rows)];
            self.cursor = new_cursor;
            self.modes = new_modes;
            self.scroll = new_scroll;
            if let Some(t) = new_title {
                self.title = t;
                self.title_revision = next_rev;
            }
            self.boundaries = new_boundaries;
            self.revision = next_rev;
            self.full_reset_revision = next_rev;
            return;
        }

        let mut any_row_changed = false;
        let screen = self.parser.screen();
        for r in 0..self.size.rows {
            let idx = usize::from(r);
            if !row_matches_screen(&self.rows[idx], screen, r, self.size.columns) {
                self.rows[idx] = build_row(screen, r, self.size.columns);
                self.row_revisions[idx] = next_rev;
                any_row_changed = true;
            }
        }

        let meta_changed = new_cursor != self.cursor
            || new_modes != self.modes
            || new_scroll != self.scroll
            || new_boundaries != self.boundaries
            || title_changed;

        if any_row_changed || meta_changed {
            self.cursor = new_cursor;
            self.modes = new_modes;
            self.scroll = new_scroll;
            if let Some(t) = new_title {
                self.title = t;
                self.title_revision = next_rev;
            }
            self.boundaries = new_boundaries;
            self.revision = next_rev;
        }
    }
}

/// Безопасный `Debug` без печати содержимого экрана, заголовка или буфера ответов (TERM-09).
impl fmt::Debug for Terminal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Terminal")
            .field("size", &self.size)
            .field("state", &self.state)
            .field("revision", &self.revision)
            .field("cursor", &self.cursor)
            .field("modes", &self.modes)
            .field("scroll", &self.scroll)
            .field("boundaries", &self.boundaries)
            .finish()
    }
}

fn read_cursor(screen: &vt100::Screen) -> Cursor {
    let (row, col) = screen.cursor_position();
    let enabled = !screen.hide_cursor();
    let visible = enabled && screen.scrollback() == 0;
    Cursor {
        column: col,
        row,
        visible,
        enabled,
    }
}

fn read_modes(screen: &vt100::Screen) -> Modes {
    Modes {
        alternate_screen: screen.alternate_screen(),
        application_cursor: screen.application_cursor(),
        bracketed_paste: screen.bracketed_paste(),
    }
}

fn read_scroll(screen: &vt100::Screen) -> ScrollState {
    ScrollState {
        offset: screen.scrollback(),
        len: if screen.alternate_screen() {
            0
        } else {
            screen.scrollback_len()
        },
        capacity: screen.scrollback_capacity(),
    }
}

fn build_row(screen: &vt100::Screen, row: u16, columns: u16) -> Row {
    let mut cells = Vec::with_capacity(usize::from(columns));
    for col in 0..columns {
        if let Some(cell) = screen.cell(row, col) {
            cells.push(Cell::from_vt100(cell));
        } else {
            cells.push(Cell {
                text: String::new(),
                width: 1,
                style: Default::default(),
            });
        }
    }
    Row {
        cells,
        wrapped: screen.row_wrapped(row),
    }
}

fn build_all_rows(screen: &vt100::Screen, size: Size) -> Vec<Row> {
    let mut rows = Vec::with_capacity(usize::from(size.rows));
    for r in 0..size.rows {
        rows.push(build_row(screen, r, size.columns));
    }
    rows
}

fn row_matches_screen(cached: &Row, screen: &vt100::Screen, row: u16, columns: u16) -> bool {
    if cached.wrapped != screen.row_wrapped(row) || cached.cells.len() != usize::from(columns) {
        return false;
    }
    for (col, cached_cell) in cached.cells.iter().enumerate() {
        let Some(live_cell) = screen.cell(row, col as u16) else {
            return false;
        };
        if !cached_cell.matches_vt100(live_cell) {
            return false;
        }
    }
    true
}
