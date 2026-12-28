//! Автономный локальный русский справочник команд RootRunner и поиск по 72 карточкам,
//! а также расширенная справка по 3D-миру, состояниям SSH/деплоя и учебным примерам.
//! Библиотека не обращается к сети, не запускает команды и не зависит от `core/`.
//!
//! # Пример
//!
//! ```
//! use rootrunner_guide::{Catalog, ConnectionStateId, DeployStageId, Handbook};
//!
//! let catalog = Catalog::bundled().expect("встроенный каталог загружается");
//! assert_eq!(catalog.len(), 72);
//!
//! let hits = catalog.search("свободное место на диске", 3);
//! assert_eq!(hits.first().map(|c| c.id.as_str()), Some("storage.free-space"));
//! assert!(catalog.search("остановить контейнер", 3).is_empty());
//!
//! let handbook = Handbook::bundled(&catalog).expect("расширенная справка загружается");
//! let at_container = handbook.search_at(&catalog, "container", "место на диске", 3);
//! assert_eq!(at_container.first().map(|h| h.card.id.as_str()), Some("containers.disk-usage"));
//! assert_eq!(handbook.connection_state(ConnectionStateId::Interrupted).id, "interrupted");
//! assert_eq!(handbook.deploy_stage(DeployStageId::Failed).id, "failed");
//! ```

#![forbid(unsafe_code)]

mod catalog;
mod compact;
mod examples;
mod guard;
mod handbook;
mod learning;
mod search;
mod text;
mod world;

use std::collections::HashMap;
use std::sync::Arc;

pub use catalog::{Card, GuideError};
pub use compact::{
    COMPACT_SEARCH_MAX_RESULTS, CardDetail, ExampleView, PlaceHelpView, PlaceSearchHit,
    PlaceSummary, SearchHit, TransitionView,
};
pub use examples::{TRAINING_EXAMPLE_LABEL, TrainingExample};
pub use handbook::Handbook;
pub use learning::{GlossaryTerm, OutcomeKind, OutcomeNote, QuizQuestion, Scenario, ScenarioStep};
pub use world::{
    CardPlaceLink, ConnectionStateId, DeployStageId, Distinction, Place, PlaceCard, StatusGuide,
    TransitionGuide, TransitionKind,
};

use search::SearchIndex;

/// Проиндексированный каталог команд справочника.
#[derive(Debug, Clone)]
pub struct Catalog {
    cards: Arc<[Card]>,
    by_id: HashMap<String, usize>,
    index: SearchIndex,
}

impl Catalog {
    /// Загружает встроенный каталог из 72 карточек (48 базовых + 24 дополнительных),
    /// проверяя схему v1 и строя поисковый индекс один раз при загрузке.
    pub fn bundled() -> Result<Self, GuideError> {
        let cards_vec = catalog::load_bundled_cards()?;
        let by_id = cards_vec
            .iter()
            .enumerate()
            .map(|(idx, card)| (card.id.clone(), idx))
            .collect();
        let index = SearchIndex::build(&cards_vec);
        let cards: Arc<[Card]> = Arc::from(cards_vec);
        Ok(Self {
            cards,
            by_id,
            index,
        })
    }

    /// Возвращает карточку по точному идентификатору.
    pub fn get(&self, id: &str) -> Option<&Card> {
        self.by_id.get(id).map(|&idx| &self.cards[idx])
    }

    /// Возвращает все карточки каталога в стабильном порядке загрузки.
    pub fn cards(&self) -> &[Card] {
        &self.cards
    }

    /// Число карточек в каталоге.
    pub fn len(&self) -> usize {
        self.cards.len()
    }

    /// Признак пустого каталога.
    pub fn is_empty(&self) -> bool {
        self.cards.is_empty()
    }

    /// Ищет до `limit` наиболее подходящих карточек для текстового запроса.
    /// Запрос рассматривается исключительно как текст и никогда не выполняется.
    pub fn search(&self, query: &str, limit: usize) -> Vec<&Card> {
        self.index
            .search_indices(&self.cards, query, limit)
            .into_iter()
            .map(|idx| &self.cards[idx])
            .collect()
    }

    /// Компактная выдача поиска: только ID и заголовки до 3 найденных карточек.
    pub fn compact_search(&self, query: &str, limit: usize) -> Vec<SearchHit<'_>> {
        let capped = limit.min(COMPACT_SEARCH_MAX_RESULTS);
        self.search(query, capped)
            .into_iter()
            .map(SearchHit::from)
            .collect()
    }

    /// Компактная карточка по точному ID без учебного вывода.
    pub fn compact_card(&self, id: &str) -> Option<CardDetail<'_>> {
        self.get(id).map(|card| CardDetail::from_card(card, true))
    }

    pub(crate) fn cards_arc(&self) -> Arc<[Card]> {
        Arc::clone(&self.cards)
    }

    pub(crate) fn index_of(&self, id: &str) -> Option<usize> {
        self.by_id.get(id).copied()
    }

    pub(crate) fn search_filtered_indices(
        &self,
        query: &str,
        limit: usize,
        allowed: &[bool],
        primary: &[bool],
    ) -> Vec<usize> {
        self.index
            .search_indices_filtered(&self.cards, query, limit, Some((allowed, primary)))
    }
}
