//! Один изолированный терминальный сеанс: разбор байтового потока через `vt100`,
//! история прокрутки, изменение размера, инкрементальные изменения и границы сеанса.

use std::fmt;
use std::num::NonZeroU16;

use crate::input::{Key, Modifiers, PastePlan, encode_key_with_mode, prepare_paste_bytes};
use crate::selection::extract_selection;
use crate::snapshot::{RowPatch, ScreenPatch, ScreenUpdate, Snapshot};
use crate::types::{
    BoundaryCounters, Cell, CellPos, Cursor, HARD_MAX_ROWS, Limits, Modes, Row, ScrollState,
    SessionState, Size, TerminalError,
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
    scroll_events: u64,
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
            scroll_events: 0,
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
            if ch.is_control()
                || matches!(
                    ch,
                    '\u{061C}'
                        | '\u{200E}'..='\u{200F}'
                        | '\u{202A}'..='\u{202E}'
                        | '\u{2066}'..='\u{2069}'
                )
            {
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
            // DSR: CSI 6 n -> отчёт позиции курсора ESC [ row ; col R (1-индексация, в пределах 1..=size)
            ('n', Some(6)) => {
                let (rows, cols) = screen.size();
                let (row, col) = screen.cursor_position();
                let row_clamped = row.min(rows.get().saturating_sub(1));
                let col_clamped = col.min(cols.get().saturating_sub(1));
                let reply = format!(
                    "\x1b[{};{}R",
                    usize::from(row_clamped) + 1,
                    usize::from(col_clamped) + 1
                );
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

    fn on_scroll(&mut self, _contents: vt100::capture::RowContents<'_>, _alternate_screen: bool) {
        self.scroll_events = self.scroll_events.saturating_add(1);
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
                    // Ранее `carry` был валидным незавершённым префиксом UTF-8;
                    // байт `next` сделал последовательность невалидной (например [0xE0, 0x80]
                    // или [0xED, 0xA0]). Возвращаем `next` в поток, чтобы его обработка
                    // (U+FFFD или C1) точно совпала с цельной подачей.
                    pos -= 1;
                    self.carry_len = 0;
                    emit(REPLACEMENT_UTF8);
                    break;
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

    fn finish(&mut self, mut emit: impl FnMut(&[u8])) {
        if self.carry_len > 0 {
            self.carry_len = 0;
            emit("\u{FFFD}".as_bytes());
        }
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

/// Лёгкий консервативный трекер состояния парсера `vte`, позволяющий безопасно
/// определять затронутые строки при простых однострочных/локальных обновлениях
/// без полного пересканирования всех ячеек экрана (`O(rows^2 * cols)` в `vt100::Screen::cell`).
/// При любой сомнительной или многострочной последовательности немедленно откатывается
/// к полному сканированию.
#[derive(Clone, Copy, PartialEq, Eq)]
enum VtePhase {
    Ground,
    Escape,
    EscapeIntermediate,
    Csi,
    Osc,
    StringSeq,
}

#[derive(Clone, Copy, Default)]
struct GridLayoutState {
    scroll_restricted: bool,
    origin_active: bool,
    origin_saved: bool,
}

impl GridLayoutState {
    fn is_restricted(self) -> bool {
        self.scroll_restricted || self.origin_active
    }

    fn reset_all(&mut self) {
        *self = Self::default();
    }
}

struct VteGroundTracker {
    phase: VtePhase,
    in_alt: bool,
    main: GridLayoutState,
    alt: GridLayoutState,
    csi_private: bool,
    csi_other_intermediate: bool,
    csi_param_idx: u8,
    csi_first_param: u16,
    csi_second_param: u16,
    csi_cur_param: u16,
    csi_saw_param_6: bool,
    csi_saw_param_47: bool,
    csi_saw_param_1049: bool,
}

impl Default for VteGroundTracker {
    fn default() -> Self {
        Self {
            phase: VtePhase::Ground,
            in_alt: false,
            main: GridLayoutState::default(),
            alt: GridLayoutState::default(),
            csi_private: false,
            csi_other_intermediate: false,
            csi_param_idx: 0,
            csi_first_param: 0,
            csi_second_param: 0,
            csi_cur_param: 0,
            csi_saw_param_6: false,
            csi_saw_param_47: false,
            csi_saw_param_1049: false,
        }
    }
}

struct DirtyTracker {
    all: bool,
    touched: [bool; HARD_MAX_ROWS as usize],
    cur_row: u16,
    cur_col: u16,
    rows: u16,
    cols: u16,
}

impl DirtyTracker {
    fn new(size: Size, cursor: (u16, u16), start_clean: bool) -> Self {
        Self {
            all: !start_clean,
            touched: [false; HARD_MAX_ROWS as usize],
            cur_row: cursor.0,
            cur_col: cursor.1,
            rows: size.rows,
            cols: size.columns,
        }
    }

    fn mark_row(&mut self, row: u16) {
        if row < self.rows {
            self.touched[usize::from(row)] = true;
        }
    }
}

impl VteGroundTracker {
    fn is_ground(&self) -> bool {
        self.phase == VtePhase::Ground
    }

    fn active_layout(&self) -> GridLayoutState {
        if self.in_alt { self.alt } else { self.main }
    }

    fn active_layout_mut(&mut self) -> &mut GridLayoutState {
        if self.in_alt {
            &mut self.alt
        } else {
            &mut self.main
        }
    }

    fn is_layout_restricted(&self) -> bool {
        self.active_layout().is_restricted()
    }

    /// `vt100::Grid::set_size` сбрасывает область прокрутки (`scroll_top`/`scroll_bottom`),
    /// но сохраняет `origin_mode` и `saved_origin_mode`.
    fn on_resize(&mut self) {
        self.main.scroll_restricted = false;
        self.alt.scroll_restricted = false;
    }

    fn sync_alt_screen(&mut self, alt_screen: bool) {
        self.in_alt = alt_screen;
    }

    fn finish_csi_param(&mut self) {
        match self.csi_param_idx {
            0 => self.csi_first_param = self.csi_cur_param,
            1 => self.csi_second_param = self.csi_cur_param,
            _ => {}
        }
        match self.csi_cur_param {
            6 => self.csi_saw_param_6 = true,
            47 => self.csi_saw_param_47 = true,
            1049 => self.csi_saw_param_1049 = true,
            _ => {}
        }
    }

    /// Обновляет состояние автомата `vte` на `bytes` и, пока `dirty.all == false`,
    /// консервативно отмечает все строки, которые могли быть затронуты.
    fn observe_slice(&mut self, bytes: &[u8], dirty: &mut DirtyTracker) {
        let mut i = 0usize;
        while i < bytes.len() {
            if self.phase == VtePhase::Ground && !dirty.all && !self.is_layout_restricted() {
                let b = bytes[i];
                if (0x20..=0x7E).contains(&b) {
                    if dirty.cur_col + 1 >= dirty.cols {
                        dirty.all = true;
                    } else {
                        dirty.mark_row(dirty.cur_row);
                        dirty.cur_col += 1;
                    }
                    i += 1;
                    continue;
                }
                match b {
                    b'\r' => {
                        dirty.cur_col = 0;
                        i += 1;
                        continue;
                    }
                    0x08 => {
                        dirty.cur_col = dirty.cur_col.saturating_sub(1);
                        i += 1;
                        continue;
                    }
                    b'\t' => {
                        let next_tab = ((dirty.cur_col / 8) + 1).saturating_mul(8);
                        dirty.cur_col = next_tab.min(dirty.cols - 1);
                        i += 1;
                        continue;
                    }
                    b'\n' => {
                        if dirty.cur_row + 1 < dirty.rows {
                            dirty.cur_row += 1;
                        } else {
                            dirty.all = true;
                        }
                        i += 1;
                        continue;
                    }
                    0x1B => {
                        if let Some(consumed) = self.try_fast_csi(&bytes[i..], dirty) {
                            i += consumed;
                            continue;
                        }
                        dirty.all = true;
                        // Продвигаем автомат на этом ESC-байте ниже.
                    }
                    0xC2..=0xF4 => {
                        if let Some((ch_len, max_w)) =
                            valid_printable_utf8_len_and_max_width(&bytes[i..])
                        {
                            if dirty.cur_col + max_w >= dirty.cols {
                                dirty.all = true;
                            } else {
                                dirty.mark_row(dirty.cur_row);
                                dirty.cur_col += max_w;
                            }
                            i += ch_len;
                            continue;
                        }
                        dirty.all = true;
                    }
                    _ => {
                        dirty.all = true;
                    }
                }
            }

            self.advance_byte(bytes[i], dirty.rows);
            i += 1;
        }
    }

    /// Пытается распознать полную безопасную CSI-последовательность, начинающуюся в `slice[0] == 0x1B`
    /// и полностью завершающуюся в `slice`. Поддерживает только:
    /// `m` (SGR), `K` (EL), `X` (ECH), `G` (CHA), `A`/`B`/`C`/`D` (CUU/CUD/CUF/CUB),
    /// `d` (VPA), `H`/`f` (CUP/HVP) и безопасные режимы без изменения сетки (`?1h/l`, `?25h/l`, `?2004h/l`).
    /// При любом другом варианте возвращает `None` (откат к полному сканированию).
    fn try_fast_csi(&self, slice: &[u8], dirty: &mut DirtyTracker) -> Option<usize> {
        if slice.len() < 3 || slice[1] != b'[' {
            return None;
        }
        let mut idx = 2usize;
        if slice[2] == b'?' {
            idx = 3;
            while idx < slice.len() {
                let b = slice[idx];
                if (0x40..=0x7E).contains(&b) {
                    let params = &slice[3..idx];
                    let ok = matches!(b, b'h' | b'l') && matches!(params, b"1" | b"25" | b"2004");
                    return if ok { Some(idx + 1) } else { None };
                }
                if !b.is_ascii_digit() {
                    return None;
                }
                idx += 1;
            }
            return None;
        }
        while idx < slice.len() {
            let b = slice[idx];
            if (0x40..=0x7E).contains(&b) {
                let params = &slice[2..idx];
                let ok = match b {
                    b'm' => params
                        .iter()
                        .all(|&c| c.is_ascii_digit() || c == b';' || c == b':'),
                    b'K' => {
                        let valid_el =
                            params.is_empty() || params == b"0" || params == b"1" || params == b"2";
                        if valid_el {
                            dirty.mark_row(dirty.cur_row);
                        }
                        valid_el
                    }
                    b'X' => parse_single_csi_param(params).is_some_and(|_| {
                        dirty.mark_row(dirty.cur_row);
                        true
                    }),
                    b'A' => parse_single_csi_param(params).is_some_and(|n| {
                        let step = n.max(1);
                        dirty.cur_row = dirty.cur_row.saturating_sub(step);
                        true
                    }),
                    b'B' => parse_single_csi_param(params).is_some_and(|n| {
                        let step = n.max(1);
                        dirty.cur_row = dirty.cur_row.saturating_add(step).min(dirty.rows - 1);
                        true
                    }),
                    b'G' => parse_single_csi_param(params).is_some_and(|n| {
                        let col = n.max(1).saturating_sub(1).min(dirty.cols - 1);
                        dirty.cur_col = col;
                        true
                    }),
                    b'd' => parse_single_csi_param(params).is_some_and(|n| {
                        let row = n.max(1).saturating_sub(1).min(dirty.rows - 1);
                        dirty.cur_row = row;
                        true
                    }),
                    b'C' => parse_single_csi_param(params).is_some_and(|n| {
                        let step = n.max(1);
                        dirty.cur_col = dirty.cur_col.saturating_add(step).min(dirty.cols - 1);
                        true
                    }),
                    b'D' => parse_single_csi_param(params).is_some_and(|n| {
                        let step = n.max(1);
                        dirty.cur_col = dirty.cur_col.saturating_sub(step);
                        true
                    }),
                    b'H' | b'f' => parse_cup_params(params).is_some_and(|(row1, col1)| {
                        dirty.cur_row = row1.max(1).saturating_sub(1).min(dirty.rows - 1);
                        dirty.cur_col = col1.max(1).saturating_sub(1).min(dirty.cols - 1);
                        true
                    }),
                    _ => false,
                };
                return if ok { Some(idx + 1) } else { None };
            }
            if !(b.is_ascii_digit() || b == b';' || b == b':') {
                return None;
            }
            idx += 1;
        }
        None
    }

    fn advance_byte(&mut self, byte: u8, rows: u16) {
        match self.phase {
            VtePhase::Ground => {
                if byte == 0x1B {
                    self.phase = VtePhase::Escape;
                }
            }
            VtePhase::Escape => match byte {
                b'[' => {
                    self.phase = VtePhase::Csi;
                    self.csi_private = false;
                    self.csi_other_intermediate = false;
                    self.csi_param_idx = 0;
                    self.csi_first_param = 0;
                    self.csi_second_param = 0;
                    self.csi_cur_param = 0;
                    self.csi_saw_param_6 = false;
                    self.csi_saw_param_47 = false;
                    self.csi_saw_param_1049 = false;
                }
                b']' => self.phase = VtePhase::Osc,
                b'P' | b'X' | b'^' | b'_' => self.phase = VtePhase::StringSeq,
                0x20..=0x2F => self.phase = VtePhase::EscapeIntermediate,
                b'7' => {
                    let active = self.active_layout().origin_active;
                    self.active_layout_mut().origin_saved = active;
                    self.phase = VtePhase::Ground;
                }
                b'8' => {
                    let saved = self.active_layout().origin_saved;
                    self.active_layout_mut().origin_active = saved;
                    self.phase = VtePhase::Ground;
                }
                b'c' => {
                    // ESC c (RIS) сбрасывает экран, origin mode и scroll region на обоих буферах.
                    self.in_alt = false;
                    self.main.reset_all();
                    self.alt.reset_all();
                    self.phase = VtePhase::Ground;
                }
                0x1B => self.phase = VtePhase::Escape,
                0x18 | 0x1A | 0x30..=0x7E => self.phase = VtePhase::Ground,
                _ => {}
            },
            VtePhase::EscapeIntermediate => match byte {
                0x20..=0x2F => {}
                0x1B => self.phase = VtePhase::Escape,
                0x18 | 0x1A | 0x30..=0x7E => self.phase = VtePhase::Ground,
                _ => {}
            },
            VtePhase::Csi => match byte {
                b'?' if self.csi_param_idx == 0
                    && self.csi_cur_param == 0
                    && !self.csi_other_intermediate =>
                {
                    self.csi_private = true;
                }
                0x20..=0x2F | b'<' | b'=' | b'>' | b':' => {
                    self.csi_other_intermediate = true;
                }
                b'0'..=b'9' => {
                    self.csi_cur_param = self
                        .csi_cur_param
                        .saturating_mul(10)
                        .saturating_add(u16::from(byte - b'0'));
                }
                b';' => {
                    self.finish_csi_param();
                    self.csi_param_idx = self.csi_param_idx.saturating_add(1);
                    self.csi_cur_param = 0;
                }
                0x1B => self.phase = VtePhase::Escape,
                0x18 | 0x1A => self.phase = VtePhase::Ground,
                b'r' => {
                    // CSI top;bottom r (DECSTBM — scroll region, точно по vt100::grid::set_scroll_region).
                    if !self.csi_private && !self.csi_other_intermediate {
                        self.finish_csi_param();
                        let top = if self.csi_first_param == 0 {
                            1
                        } else {
                            self.csi_first_param
                        };
                        let bottom = if self.csi_second_param == 0 {
                            rows
                        } else {
                            self.csi_second_param
                        };
                        let top0 = top - 1;
                        let bottom0 = (bottom - 1).min(rows.saturating_sub(1));
                        let restricted =
                            top0 < bottom0 && (top0 != 0 || bottom0 != rows.saturating_sub(1));
                        self.active_layout_mut().scroll_restricted = restricted;
                    }
                    self.phase = VtePhase::Ground;
                }
                b'h' => {
                    if self.csi_private && !self.csi_other_intermediate {
                        self.finish_csi_param();
                        if self.csi_saw_param_1049 {
                            let active = self.active_layout().origin_active;
                            self.active_layout_mut().origin_saved = active;
                            self.alt.reset_all();
                            self.in_alt = true;
                            if self.csi_saw_param_6 {
                                self.main.origin_active = true;
                                self.alt.origin_active = true;
                            }
                        } else if self.csi_saw_param_47 {
                            self.in_alt = true;
                            if self.csi_saw_param_6 {
                                self.main.origin_active = true;
                                self.alt.origin_active = true;
                            }
                        } else if self.csi_saw_param_6 {
                            self.active_layout_mut().origin_active = true;
                        }
                    }
                    self.phase = VtePhase::Ground;
                }
                b'l' => {
                    if self.csi_private && !self.csi_other_intermediate {
                        self.finish_csi_param();
                        if self.csi_saw_param_1049 {
                            self.in_alt = false;
                            self.main.origin_active = self.main.origin_saved;
                        } else if self.csi_saw_param_47 {
                            self.in_alt = false;
                        } else if self.csi_saw_param_6 {
                            self.active_layout_mut().origin_active = false;
                        }
                    }
                    self.phase = VtePhase::Ground;
                }
                0x40..=0x7E => self.phase = VtePhase::Ground,
                _ => {}
            },
            VtePhase::Osc => match byte {
                0x07 | 0x18 | 0x1A => self.phase = VtePhase::Ground,
                0x1B => self.phase = VtePhase::Escape,
                _ => {}
            },
            VtePhase::StringSeq => match byte {
                0x18 | 0x1A => self.phase = VtePhase::Ground,
                0x1B => self.phase = VtePhase::Escape,
                _ => {}
            },
        }
    }
}

fn parse_single_csi_param(params: &[u8]) -> Option<u16> {
    if params.is_empty() {
        return Some(1);
    }
    let mut val = 0u16;
    for &b in params {
        if !b.is_ascii_digit() {
            return None;
        }
        val = val.saturating_mul(10).saturating_add(u16::from(b - b'0'));
    }
    Some(val)
}

fn parse_cup_params(params: &[u8]) -> Option<(u16, u16)> {
    if params.is_empty() {
        return Some((1, 1));
    }
    let mut parts = params.split(|&b| b == b';');
    let first = parts.next()?;
    let second = parts.next();
    if parts.next().is_some() {
        return None;
    }
    let r = parse_single_csi_param(first)?;
    let c = match second {
        Some(s) => parse_single_csi_param(s)?,
        None => 1,
    };
    Some((r, c))
}

/// Возвращает длину валидного печатного символа UTF-8 в байтах и консервативную верхнюю
/// оценку его ширины в колонках (`1` для заведомо одноколоночных диапазонов Латиницы/Греческого/Кириллицы,
/// `2` для прочих многобайтных символов, включая CJK и эмодзи).
fn valid_printable_utf8_len_and_max_width(bytes: &[u8]) -> Option<(usize, u16)> {
    let first = *bytes.first()?;
    let expected_len = if first < 0xE0 {
        2
    } else if first < 0xF0 {
        3
    } else {
        4
    };
    if bytes.len() < expected_len {
        return None;
    }
    let s = std::str::from_utf8(&bytes[..expected_len]).ok()?;
    let ch = s.chars().next()?;
    if ch.is_control() || ch == '\u{FFFD}' {
        return None;
    }
    let max_width = if matches!(ch, '\u{00A0}'..='\u{02FF}' | '\u{0370}'..='\u{04FF}') {
        1
    } else {
        2
    };
    Some((expected_len, max_width))
}

/// Один независимый терминальный сеанс (1 экземпляр на монитор/консоль).
pub struct Terminal {
    parser: vt100::Parser<SessionCallbacks>,
    utf8: Utf8Framer,
    vte_tracker: VteGroundTracker,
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
            vte_tracker: VteGroundTracker::default(),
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
        self.vte_tracker
            .sync_alt_screen(self.parser.screen().alternate_screen());
        let scroll_len_before = self.parser.screen().scrollback_len();
        let scroll_events_before = self.parser.callbacks().scroll_events;
        let start_clean = self.scroll.offset == 0
            && self.vte_tracker.is_ground()
            && !self.vte_tracker.is_layout_restricted();
        let mut dirty = DirtyTracker::new(
            self.size,
            self.parser.screen().cursor_position(),
            start_clean,
        );

        let chunk_size = self.limits.max_feed_chunk;
        for chunk in bytes.chunks(chunk_size) {
            let parser = &mut self.parser;
            let tracker = &mut self.vte_tracker;
            self.utf8.feed(chunk, |safe_slice| {
                tracker.observe_slice(safe_slice, &mut dirty);
                parser.process(safe_slice);
            });
        }

        self.vte_tracker
            .sync_alt_screen(self.parser.screen().alternate_screen());
        let can_use_hint = !dirty.all
            && self.vte_tracker.is_ground()
            && !self.vte_tracker.is_layout_restricted()
            && scroll_len_before == self.parser.screen().scrollback_len()
            && scroll_events_before == self.parser.callbacks().scroll_events
            && self.parser.screen().cursor_position().0 == dirty.cur_row;

        self.sync_view(
            false,
            if can_use_hint {
                Some(&dirty.touched)
            } else {
                None
            },
        );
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
        self.vte_tracker.on_resize();
        self.sync_view(true, None);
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
            self.sync_view(false, None);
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
            self.sync_view(false, None);
        }
    }

    /// Возвращает видимое окно к самой последней строке (offset = 0).
    pub fn scroll_to_bottom(&mut self) {
        if self.parser.screen().scrollback() != 0 {
            self.parser.screen_mut().set_scrollback(0);
            self.sync_view(false, None);
        }
    }

    /// Переводит сеанс в состояние отключения: последний экран остаётся доступным для чтения
    /// и прокрутки, исходящий ввод запрещается, буфер ответов очищается.
    /// Если поток оборвался посреди многобайтного UTF-8, незавершённый префикс завершается как ошибка.
    pub fn disconnect(&mut self) {
        if self.state == SessionState::Disconnected {
            return;
        }
        let parser = &mut self.parser;
        self.utf8.finish(|slice| parser.process(slice));
        self.state = SessionState::Disconnected;
        self.parser.callbacks_mut().pending_responses.clear();
        self.boundaries = self.parser.callbacks().boundaries;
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

    fn sync_view(&mut self, force_full: bool, dirty_rows: Option<&[bool; HARD_MAX_ROWS as usize]>) {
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
        let use_hint = dirty_rows.filter(|_| self.scroll.offset == 0 && new_scroll.offset == 0);
        for r in 0..self.size.rows {
            let idx = usize::from(r);
            if let Some(mask) = use_hint
                && !mask[idx]
            {
                #[cfg(debug_assertions)]
                debug_assert!(
                    row_matches_screen(&self.rows[idx], screen, r, self.size.columns),
                    "dirty tracker пропустил изменение строки {r}"
                );
                continue;
            }
            if sync_row_in_place(&mut self.rows[idx], screen, r, self.size.columns) {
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
    let (rows, cols) = screen.size();
    let (row, col) = screen.cursor_position();
    let enabled = !screen.hide_cursor();
    let visible = enabled && screen.scrollback() == 0;
    Cursor {
        column: col.min(cols.get().saturating_sub(1)),
        row: row.min(rows.get().saturating_sub(1)),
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
            let orphaned_wide = col + 1 == columns && cell.is_wide();
            cells.push(if orphaned_wide {
                Cell::cleared_from_vt100(cell)
            } else {
                Cell::from_vt100(cell)
            });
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

fn sync_row_in_place(cached: &mut Row, screen: &vt100::Screen, row: u16, columns: u16) -> bool {
    let cols_usize = usize::from(columns);
    if cached.cells.len() != cols_usize {
        *cached = build_row(screen, row, columns);
        return true;
    }

    let mut changed = false;
    let new_wrapped = screen.row_wrapped(row);
    if cached.wrapped != new_wrapped {
        cached.wrapped = new_wrapped;
        changed = true;
    }

    let last_col = cols_usize - 1;
    for (col, cached_cell) in cached.cells.iter_mut().enumerate() {
        if let Some(live_cell) = screen.cell(row, col as u16) {
            let orphaned_wide = col == last_col && live_cell.is_wide();
            if cached_cell.sync_from_vt100(live_cell, orphaned_wide) {
                changed = true;
            }
        } else if !cached_cell.text.is_empty()
            || cached_cell.width != 1
            || cached_cell.style != Default::default()
        {
            cached_cell.text.clear();
            cached_cell.width = 1;
            cached_cell.style = Default::default();
            changed = true;
        }
    }
    changed
}

#[cfg(debug_assertions)]
fn row_matches_screen(cached: &Row, screen: &vt100::Screen, row: u16, columns: u16) -> bool {
    if cached.wrapped != screen.row_wrapped(row) || cached.cells.len() != usize::from(columns) {
        return false;
    }
    let last_col = usize::from(columns) - 1;
    for (col, cached_cell) in cached.cells.iter().enumerate() {
        let Some(live_cell) = screen.cell(row, col as u16) else {
            return false;
        };
        let orphaned_wide = col == last_col && live_cell.is_wide();
        if !cached_cell.matches_vt100(live_cell, orphaned_wide) {
            return false;
        }
    }
    true
}
