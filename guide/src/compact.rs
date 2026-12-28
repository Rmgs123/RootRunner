//! Компактные сериализуемые представления для клиента и MCP.
//!
//! - Поиск возвращает только `id` и `title` (до 3 карточек).
//! - Запрос по точному ID возвращает команду, смысл, ожидания, условия применения и ссылку
//!   без обрезки и без учебного вывода.
//! - Учебный пример отдаётся только отдельным запросом с явной подписью «Учебный пример».

use serde::Serialize;

use crate::catalog::Card;
use crate::examples::TrainingExample;
use crate::world::{Place, PlaceCard, StatusGuide, TransitionGuide};

/// Максимальное число карточек в компактной выдаче поиска.
pub const COMPACT_SEARCH_MAX_RESULTS: usize = 3;

/// Одна строка компактной выдачи поиска: только ID и заголовок.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct SearchHit<'a> {
    pub id: &'a str,
    pub title: &'a str,
}

impl<'a> From<&'a Card> for SearchHit<'a> {
    fn from(card: &'a Card) -> Self {
        Self {
            id: card.id.as_str(),
            title: card.title.as_str(),
        }
    }
}

/// Короткая сводка места 3D-мира для компактного ответа.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct PlaceSummary<'a> {
    pub id: &'a str,
    pub label: &'a str,
    pub hint: &'a str,
}

impl<'a> From<&'a Place> for PlaceSummary<'a> {
    fn from(place: &'a Place) -> Self {
        Self {
            id: place.id.as_str(),
            label: place.label.as_str(),
            hint: place.hint.as_str(),
        }
    }
}

/// Компактная строка карточки в контексте места: ID, заголовок и причина связи.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct PlaceSearchHit<'a> {
    pub id: &'a str,
    pub title: &'a str,
    pub why: &'a str,
}

impl<'a> From<PlaceCard<'a>> for PlaceSearchHit<'a> {
    fn from(hit: PlaceCard<'a>) -> Self {
        Self {
            id: hit.card.id.as_str(),
            title: hit.card.title.as_str(),
            why: hit.why,
        }
    }
}

/// Компактная справка по месту мира: короткая подсказка и до 3 связанных карточек.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct PlaceHelpView<'a> {
    pub place: PlaceSummary<'a>,
    pub cards: Vec<PlaceSearchHit<'a>>,
}

/// Компактная карточка по точному ID (команда, смысл, условия применения и ссылка без обрезки;
/// учебный пример запрашивается отдельно).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct CardDetail<'a> {
    pub id: &'a str,
    pub title: &'a str,
    pub command: &'a str,
    pub explanation: &'a str,
    pub expect: &'a str,
    pub requires: &'a str,
    pub source: &'a str,
    pub has_example: bool,
}

impl<'a> CardDetail<'a> {
    pub(crate) fn from_card(card: &'a Card, has_example: bool) -> Self {
        Self {
            id: card.id.as_str(),
            title: card.title.as_str(),
            command: card.command.as_str(),
            explanation: card.explanation.as_str(),
            expect: card.expect.as_str(),
            requires: card.requires.as_str(),
            source: card.source.as_str(),
            has_example,
        }
    }
}

/// Отдельный ответ с учебным примером вывода и обязательной пометкой «Учебный пример».
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct ExampleView<'a> {
    pub kind: &'static str,
    pub id: &'a str,
    pub output: &'a str,
    pub read: &'a str,
    pub caution: &'a str,
}

impl<'a> From<&'a TrainingExample> for ExampleView<'a> {
    fn from(ex: &'a TrainingExample) -> Self {
        Self {
            kind: ex.label,
            id: ex.id.as_str(),
            output: ex.output.as_str(),
            read: ex.read.as_str(),
            caution: ex.caution.as_str(),
        }
    }
}

/// Компактное представление смены состояния (`from`, `to` и найденное уведомление перехода).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct TransitionView<'a> {
    pub from: &'a StatusGuide,
    pub to: &'a StatusGuide,
    pub transition: Option<&'a TransitionGuide>,
}
