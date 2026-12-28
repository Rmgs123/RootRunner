//! Расширенная справка RootRunner по запросу: учебные примеры, места мира,
//! состояния SSH и деплоя, переходы, различия, разборы результатов, сценарии, термины,
//! вопросы и компактные представления для клиента и MCP.

use std::sync::Arc;

use crate::Catalog;
use crate::catalog::{Card, GuideError};
use crate::compact::{
    COMPACT_SEARCH_MAX_RESULTS, CardDetail, ExampleView, PlaceHelpView, PlaceSearchHit,
    PlaceSummary, SearchHit, TransitionView,
};
use crate::examples::{ExamplesStore, TrainingExample};
use crate::learning::{GlossaryTerm, LearningStore, OutcomeNote, QuizQuestion, Scenario};
use crate::world::{
    CardPlaceLink, ConnectionStateId, DeployStageId, Distinction, Place, PlaceCard, StatusGuide,
    TransitionGuide, TransitionKind, WorldStore,
};

/// Расширенная справка, загружаемая по запросу поверх [`Catalog`].
#[derive(Debug, Clone)]
pub struct Handbook {
    cards: Arc<[Card]>,
    examples: ExamplesStore,
    world: WorldStore,
    learning: LearningStore,
}

impl Handbook {
    /// Загружает встроенную расширенную справку из опубликованных файлов `content/commands/ru/`
    /// и сверяет все ссылки с переданным каталогом.
    pub fn bundled(catalog: &Catalog) -> Result<Self, GuideError> {
        let examples = ExamplesStore::load_bundled(catalog)?;
        let world = WorldStore::load_bundled(catalog)?;
        let learning = LearningStore::load_bundled(catalog)?;
        Ok(Self {
            cards: catalog.cards_arc(),
            examples,
            world,
            learning,
        })
    }

    // --- Учебные примеры ---

    /// Возвращает учебный пример вывода для карточки с подписью «Учебный пример».
    pub fn example(&self, card_id: &str) -> Option<&TrainingExample> {
        self.examples.get(card_id)
    }

    /// Возвращает все 72 учебных примера в стабильном порядке каталога.
    pub fn examples(&self) -> &[TrainingExample] {
        self.examples.all()
    }

    // --- Места 3D-мира и привязка карточек ---

    /// Возвращает описание места или предмета 3D-мира по идентификатору.
    pub fn place(&self, id: &str) -> Option<&Place> {
        self.world.place(id)
    }

    /// Возвращает все 12 мест и предметов мира.
    pub fn places(&self) -> &[Place] {
        self.world.places()
    }

    /// Возвращает запись связи карточки с местами мира и объяснением причины.
    pub fn card_link(&self, card_id: &str) -> Option<&CardPlaceLink> {
        self.world.card_link(card_id)
    }

    /// Возвращает 1–3 места мира, с которыми связана указанная карточка (первое — основное).
    pub fn places_for_card(&self, card_id: &str) -> Vec<&Place> {
        self.world.places_for_card(card_id)
    }

    /// Возвращает до `limit` карточек, связанных с указанным местом мира (сначала основные),
    /// вместе с объяснением причины связи. У `hub`, `portal`, `lift` и неизвестных мест — пусто.
    pub fn cards_at(&self, place_id: &str, limit: usize) -> Vec<PlaceCard<'_>> {
        self.world.cards_at(&self.cards, place_id, limit)
    }

    /// Ищет до `limit` карточек по запросу внутри карточек, связанных с указанным местом мира.
    /// Сначала отбирает связанные карточки места, затем ранжирует и ограничивает результат.
    pub fn search_at<'a>(
        &'a self,
        catalog: &'a Catalog,
        place_id: &str,
        query: &str,
        limit: usize,
    ) -> Vec<PlaceCard<'a>> {
        self.world.search_at(catalog, place_id, query, limit)
    }

    // --- Состояния SSH, стадии деплоя, переходы и различия ---

    /// Подсказка по типизированному состоянию подключения SSH/агента.
    pub fn connection_state(&self, id: ConnectionStateId) -> &StatusGuide {
        self.world.connection_state(id)
    }

    /// Подсказка по строковому идентификатору состояния подключения (`None` для неизвестного ID).
    pub fn connection_state_by_id(&self, id: &str) -> Option<&StatusGuide> {
        self.world.connection_state_by_id(id)
    }

    /// Все 14 состояний подключения.
    pub fn connection_states(&self) -> &[StatusGuide] {
        self.world.connection_states()
    }

    /// Подсказка по типизированной стадии деплоя.
    pub fn deploy_stage(&self, id: DeployStageId) -> &StatusGuide {
        self.world.deploy_stage(id)
    }

    /// Подсказка по строковому идентификатору стадии деплоя (`None` для неизвестного ID).
    pub fn deploy_stage_by_id(&self, id: &str) -> Option<&StatusGuide> {
        self.world.deploy_stage_by_id(id)
    }

    /// Все 6 стадий и исходов деплоя.
    pub fn deploy_stages(&self) -> &[StatusGuide] {
        self.world.deploy_stages()
    }

    /// Все 24 описанных перехода состояний (`connection` и `deploy`).
    pub fn transitions(&self) -> &[TransitionGuide] {
        self.world.transitions()
    }

    /// Все переходы заданного вида для пары `(from, to)`.
    pub fn transitions_for(
        &self,
        kind: TransitionKind,
        from: &str,
        to: &str,
    ) -> Vec<&TransitionGuide> {
        self.world.transitions_for(kind, from, to)
    }

    /// Ищет один переход по виду события, паре `(from, to)` и необязательному уточнению `trigger`.
    /// На неизвестную стадию, невозможный переход или несовпадающий `trigger` возвращает `None`.
    pub fn transition(
        &self,
        kind: TransitionKind,
        from: &str,
        to: &str,
        trigger_hint: Option<&str>,
    ) -> Option<&TransitionGuide> {
        self.world.transition(kind, from, to, trigger_hint)
    }

    /// Типизированный поиск перехода состояния подключения SSH/агента.
    pub fn connection_transition(
        &self,
        from: ConnectionStateId,
        to: ConnectionStateId,
        trigger_hint: Option<&str>,
    ) -> Option<&TransitionGuide> {
        self.world.transition(
            TransitionKind::Connection,
            from.as_str(),
            to.as_str(),
            trigger_hint,
        )
    }

    /// Типизированный поиск перехода стадии деплоя.
    pub fn deploy_transition(
        &self,
        from: DeployStageId,
        to: DeployStageId,
        trigger_hint: Option<&str>,
    ) -> Option<&TransitionGuide> {
        self.world.transition(
            TransitionKind::Deploy,
            from.as_str(),
            to.as_str(),
            trigger_hint,
        )
    }

    /// Сравнение пары понятий по идентификатору.
    pub fn distinction(&self, id: &str) -> Option<&Distinction> {
        self.world.distinction(id)
    }

    /// Все сравнения понятий, затрагивающие указанный ID состояния, стадии, места или карточки.
    pub fn distinctions_for(&self, topic_id: &str) -> Vec<&Distinction> {
        self.world.distinctions_for(topic_id)
    }

    /// Все 16 пар сравнений понятий.
    pub fn distinctions(&self) -> &[Distinction] {
        self.world.distinctions()
    }

    // --- Учебные материалы ---

    /// Разбор результата команды по идентификатору.
    pub fn outcome(&self, id: &str) -> Option<&OutcomeNote> {
        self.learning.outcome(id)
    }

    /// Все 24 разбора результатов.
    pub fn outcomes(&self) -> &[OutcomeNote] {
        self.learning.outcomes()
    }

    /// Связанные с карточкой разборы пустого вывода, ошибок и неоднозначных статусов.
    pub fn outcomes_for_card(&self, card_id: &str) -> Vec<&OutcomeNote> {
        self.learning.outcomes_for_card(card_id)
    }

    /// Пошаговый учебный сценарий по идентификатору.
    pub fn scenario(&self, id: &str) -> Option<&Scenario> {
        self.learning.scenario(id)
    }

    /// Все 16 пошаговых сценариев.
    pub fn scenarios(&self) -> &[Scenario] {
        self.learning.scenarios()
    }

    /// Все учебные сценарии, в шагах которых участвует указанная карточка.
    pub fn scenarios_for_card(&self, card_id: &str) -> Vec<&Scenario> {
        self.learning.scenarios_for_card(card_id)
    }

    /// Термин словаря по идентификатору.
    pub fn term(&self, id: &str) -> Option<&GlossaryTerm> {
        self.learning.term(id)
    }

    /// Все 40 терминов словаря.
    pub fn terms(&self) -> &[GlossaryTerm] {
        self.learning.terms()
    }

    /// Все термины словаря, связанные с указанной карточкой.
    pub fn terms_for_card(&self, card_id: &str) -> Vec<&GlossaryTerm> {
        self.learning.terms_for_card(card_id)
    }

    /// Вопрос мини-тренировки по идентификатору (отдельная функция).
    pub fn quiz_question(&self, id: &str) -> Option<&QuizQuestion> {
        self.learning.question(id)
    }

    /// Все 32 вопроса мини-тренировок (отдельная функция).
    pub fn quiz_questions(&self) -> &[QuizQuestion] {
        self.learning.questions()
    }

    /// Вопросы мини-тренировки для указанной карточки (отдельная функция).
    pub fn quiz_questions_for_card(&self, card_id: &str) -> Vec<&QuizQuestion> {
        self.learning.questions_for_card(card_id)
    }

    // --- Компактные представления для клиента и MCP ---

    /// Компактная выдача поиска: только ID и заголовки до 3 карточек.
    pub fn compact_search<'a>(
        &self,
        catalog: &'a Catalog,
        query: &str,
        limit: usize,
    ) -> Vec<SearchHit<'a>> {
        catalog.compact_search(query, limit)
    }

    /// Компактная карточка по точному ID без учебного вывода.
    pub fn compact_card<'a>(&self, catalog: &'a Catalog, card_id: &str) -> Option<CardDetail<'a>> {
        let card = catalog.get(card_id)?;
        Some(CardDetail::from_card(card, self.example(card_id).is_some()))
    }

    /// Отдельный компактный ответ с учебным примером и пометкой «Учебный пример».
    pub fn compact_example(&self, card_id: &str) -> Option<ExampleView<'_>> {
        self.example(card_id).map(ExampleView::from)
    }

    /// Компактная подсказка по месту мира и до 3 связанных карточек.
    pub fn compact_place_cards(&self, place_id: &str, limit: usize) -> Option<PlaceHelpView<'_>> {
        let place = self.place(place_id)?;
        let capped = limit.min(COMPACT_SEARCH_MAX_RESULTS);
        let cards = self
            .cards_at(place_id, capped)
            .into_iter()
            .map(PlaceSearchHit::from)
            .collect();
        Some(PlaceHelpView {
            place: PlaceSummary::from(place),
            cards,
        })
    }

    /// Компактная подсказка по месту мира с контекстным поиском до 3 карточек.
    pub fn compact_search_at<'a>(
        &'a self,
        catalog: &'a Catalog,
        place_id: &str,
        query: &str,
        limit: usize,
    ) -> Option<PlaceHelpView<'a>> {
        let place = self.place(place_id)?;
        let capped = limit.min(COMPACT_SEARCH_MAX_RESULTS);
        let cards = self
            .search_at(catalog, place_id, query, capped)
            .into_iter()
            .map(PlaceSearchHit::from)
            .collect();
        Some(PlaceHelpView {
            place: PlaceSummary::from(place),
            cards,
        })
    }

    /// Компактное представление перехода состояния подключения SSH/агента.
    pub fn compact_connection_transition(
        &self,
        from: ConnectionStateId,
        to: ConnectionStateId,
        trigger_hint: Option<&str>,
    ) -> TransitionView<'_> {
        TransitionView {
            from: self.connection_state(from),
            to: self.connection_state(to),
            transition: self.connection_transition(from, to, trigger_hint),
        }
    }

    /// Компактное представление перехода стадии деплоя.
    pub fn compact_deploy_transition(
        &self,
        from: DeployStageId,
        to: DeployStageId,
        trigger_hint: Option<&str>,
    ) -> TransitionView<'_> {
        TransitionView {
            from: self.deploy_stage(from),
            to: self.deploy_stage(to),
            transition: self.deploy_transition(from, to, trigger_hint),
        }
    }
}
