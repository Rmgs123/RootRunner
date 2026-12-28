//! Снимки экрана и инкрементальные обновления для 3D-мониторов (TERM-06).
//!
//! Очередь кадров не хранится: для каждого читателя достаточно хранить свой последний
//! номер `revision`, а терминал хранит только один актуальный экран и `u64`-ревизию
//! каждой строки (`O(rows)` памяти).

use std::fmt;

use serde::{Deserialize, Serialize};

use crate::types::{BoundaryCounters, Cursor, Modes, Row, ScrollState, SessionState, Size};

/// Полный снимок видимого экрана и состояния терминала на конкретной ревизии.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Snapshot {
    pub revision: u64,
    pub size: Size,
    pub cursor: Cursor,
    pub modes: Modes,
    pub scroll: ScrollState,
    pub state: SessionState,
    pub title: String,
    pub boundaries: BoundaryCounters,
    pub rows: Vec<Row>,
}

impl Snapshot {
    /// Применяет очередное инкрементальное обновление [`ScreenUpdate`] к локальной копии
    /// экрана на стороне 3D-клиента.
    pub fn apply(&mut self, update: ScreenUpdate) {
        match update {
            ScreenUpdate::Unchanged { .. } => {}
            ScreenUpdate::Full(full) => {
                *self = full;
            }
            ScreenUpdate::Patch(patch) => {
                self.revision = patch.revision;
                self.cursor = patch.cursor;
                self.modes = patch.modes;
                self.scroll = patch.scroll;
                self.state = patch.state;
                if let Some(title) = patch.title {
                    self.title = title;
                }
                self.boundaries = patch.boundaries;
                if let Some(changed_rows) = patch.rows {
                    for row_patch in changed_rows {
                        let idx = usize::from(row_patch.row);
                        if idx < self.rows.len() {
                            self.rows[idx] = row_patch.content;
                        }
                    }
                }
            }
        }
    }
}

/// Безопасный `Debug` без утечки текста экрана в логи.
impl fmt::Debug for Snapshot {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Snapshot")
            .field("revision", &self.revision)
            .field("size", &self.size)
            .field("cursor", &self.cursor)
            .field("modes", &self.modes)
            .field("scroll", &self.scroll)
            .field("state", &self.state)
            .field("title_bytes", &self.title.len())
            .field("rows", &self.rows.len())
            .finish()
    }
}

/// Одна изменившаяся строка экрана для патча.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RowPatch {
    pub row: u16,
    pub content: Row,
}

/// Инкрементальное обновление экрана: только затронутые строки и актуальные свойства.
/// Если строки не менялись (например, сдвинулся только курсор), поле `rows` равно `None`.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScreenPatch {
    pub revision: u64,
    pub cursor: Cursor,
    pub modes: Modes,
    pub scroll: ScrollState,
    pub state: SessionState,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    pub boundaries: BoundaryCounters,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rows: Option<Vec<RowPatch>>,
}

impl fmt::Debug for ScreenPatch {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ScreenPatch")
            .field("revision", &self.revision)
            .field("cursor", &self.cursor)
            .field("modes", &self.modes)
            .field("scroll", &self.scroll)
            .field("state", &self.state)
            .field("changed_rows", &self.rows.as_ref().map_or(0, Vec::len))
            .finish()
    }
}

/// Ответ `Terminal::changes_since(since_revision)` для 3D-отрисовщика.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ScreenUpdate {
    /// С указанной ревизии изменений не было — массив строк не передаётся.
    Unchanged { revision: u64 },
    /// Полный снимок: при первом открытии, изменении размера, смене буфера (alt-screen)
    /// или неизвестной/устаревшей ревизии.
    Full(Snapshot),
    /// Частичное обновление: только изменившиеся строки (или `None`, если изменились только свойства/курсор).
    Patch(ScreenPatch),
}

impl ScreenUpdate {
    /// Возвращает актуальный номер ревизии этого ответа.
    pub const fn revision(&self) -> u64 {
        match self {
            Self::Unchanged { revision } => *revision,
            Self::Full(snap) => snap.revision,
            Self::Patch(patch) => patch.revision,
        }
    }

    /// Число строк экрана, переданных в этом обновлении.
    pub fn transmitted_rows(&self) -> usize {
        match self {
            Self::Unchanged { .. } => 0,
            Self::Full(snap) => snap.rows.len(),
            Self::Patch(patch) => patch.rows.as_ref().map_or(0, Vec::len),
        }
    }
}
