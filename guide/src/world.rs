//! Справка по 3D-миру, состояниям SSH, стадиям деплоя, переходам и различиям понятий
//!. Редакционные демоответы `world/questions.json` намеренно
//! не включаются в библиотеку.

use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};

use crate::Catalog;
use crate::catalog::{
    Card, GuideError, parse_json_typed, validate_single_line, validate_single_line_max_chars,
    validate_slug,
};
use crate::text::{normalize, tokenize_normalized};

const CONNECTION_JSON: &str = include_str!("../../content/commands/ru/world/connection.json");
const DEPLOY_JSON: &str = include_str!("../../content/commands/ru/world/deploy.json");
const PLACES_JSON: &str = include_str!("../../content/commands/ru/world/places.json");
const RELATED_JSON: &str = include_str!("../../content/commands/ru/world/related.json");
const DISTINCTIONS_JSON: &str = include_str!("../../content/commands/ru/world/distinctions.json");
const TRANSITIONS_JSON: &str = include_str!("../../content/commands/ru/world/transitions.json");

const EXPECTED_PLACE_IDS: [&str; 12] = [
    "hub",
    "portal",
    "lift",
    "project-room",
    "rack",
    "terminal",
    "drive",
    "cpu",
    "memory",
    "storage",
    "service",
    "container",
];

/// Идентификаторы 14 состояний подключения SSH/агента (`world/connection.json`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ConnectionStateId {
    Idle,
    Connecting,
    CheckingAgent,
    Basic,
    AwaitingSnapshot,
    Shared,
    Interrupted,
    UnknownHostKey,
    ChangedHostKey,
    AuthenticationFailed,
    AccessDenied,
    AgentUnavailable,
    InvalidVersion,
    VersionMismatch,
}

impl ConnectionStateId {
    pub const ALL: [Self; 14] = [
        Self::Idle,
        Self::Connecting,
        Self::CheckingAgent,
        Self::Basic,
        Self::AwaitingSnapshot,
        Self::Shared,
        Self::Interrupted,
        Self::UnknownHostKey,
        Self::ChangedHostKey,
        Self::AuthenticationFailed,
        Self::AccessDenied,
        Self::AgentUnavailable,
        Self::InvalidVersion,
        Self::VersionMismatch,
    ];

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Idle => "idle",
            Self::Connecting => "connecting",
            Self::CheckingAgent => "checking-agent",
            Self::Basic => "basic",
            Self::AwaitingSnapshot => "awaiting-snapshot",
            Self::Shared => "shared",
            Self::Interrupted => "interrupted",
            Self::UnknownHostKey => "unknown-host-key",
            Self::ChangedHostKey => "changed-host-key",
            Self::AuthenticationFailed => "authentication-failed",
            Self::AccessDenied => "access-denied",
            Self::AgentUnavailable => "agent-unavailable",
            Self::InvalidVersion => "invalid-version",
            Self::VersionMismatch => "version-mismatch",
        }
    }
}

/// Идентификаторы 6 стадий и исходов деплоя (`world/deploy.json`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DeployStageId {
    Queued,
    Applying,
    Checking,
    Healthy,
    Failed,
    Unknown,
}

impl DeployStageId {
    pub const ALL: [Self; 6] = [
        Self::Queued,
        Self::Applying,
        Self::Checking,
        Self::Healthy,
        Self::Failed,
        Self::Unknown,
    ];

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Queued => "queued",
            Self::Applying => "applying",
            Self::Checking => "checking",
            Self::Healthy => "healthy",
            Self::Failed => "failed",
            Self::Unknown => "unknown",
        }
    }
}

/// Вид события смены состояния (`connection` или `deploy`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum TransitionKind {
    Connection,
    Deploy,
}

/// Подсказка по одному состоянию подключения или стадии деплоя.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct StatusGuide {
    pub id: String,
    pub label: String,
    pub meaning: String,
    pub next: String,
}

/// Описание одного места или предмета 3D-мира.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Place {
    pub id: String,
    pub label: String,
    pub hint: String,
    pub detail: String,
}

/// Связь одной карточки каталога с 1–3 местами 3D-мира и объяснением причины.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct CardPlaceLink {
    pub card: String,
    pub places: Vec<String>,
    pub why: String,
}

/// Результат выборки или поиска карточки в контексте конкретного места 3D-мира.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PlaceCard<'a> {
    pub card: &'a Card,
    pub why: &'a str,
    pub primary: bool,
}

/// Описание смены состояния подключения или этапа деплоя.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct TransitionGuide {
    pub kind: TransitionKind,
    pub from: String,
    pub to: String,
    pub trigger: String,
    pub notice: String,
}

/// Сравнение двух часто путаемых понятий (SSH, деплой, места, карточки).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Distinction {
    pub id: String,
    pub left: String,
    pub right: String,
    pub difference: String,
    pub example: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawStatus {
    id: String,
    label: String,
    meaning: String,
    next: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawPlace {
    id: String,
    label: String,
    hint: String,
    detail: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawRelated {
    card: String,
    places: Vec<String>,
    why: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawTransition {
    kind: TransitionKind,
    from: String,
    to: String,
    trigger: String,
    notice: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawDistinction {
    id: String,
    left: String,
    right: String,
    difference: String,
    example: String,
}

#[derive(Debug, Clone)]
struct PlaceBucket {
    allowed_mask: Vec<bool>,
    primary_mask: Vec<bool>,
    /// `(card_index, link_index, primary)` — сначала основные связи, затем вторичные.
    ordered_cards: Vec<(usize, usize, bool)>,
    has_any: bool,
}

#[derive(Debug, Clone)]
pub(crate) struct WorldStore {
    connection: Vec<StatusGuide>,
    connection_by_id: HashMap<String, usize>,
    deploy: Vec<StatusGuide>,
    deploy_by_id: HashMap<String, usize>,
    places: Vec<Place>,
    place_by_id: HashMap<String, usize>,
    links: Vec<CardPlaceLink>,
    link_by_card_id: HashMap<String, usize>,
    link_by_card_index: Vec<usize>,
    place_buckets: Vec<PlaceBucket>,
    transitions: Vec<TransitionGuide>,
    distinctions: Vec<Distinction>,
    distinction_by_id: HashMap<String, usize>,
}

impl WorldStore {
    pub(crate) fn load_bundled(catalog: &Catalog) -> Result<Self, GuideError> {
        Self::load_from_json(
            catalog,
            CONNECTION_JSON,
            DEPLOY_JSON,
            PLACES_JSON,
            RELATED_JSON,
            DISTINCTIONS_JSON,
            TRANSITIONS_JSON,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn load_from_json(
        catalog: &Catalog,
        connection_raw: &str,
        deploy_raw: &str,
        places_raw: &str,
        related_raw: &str,
        distinctions_raw: &str,
        transitions_raw: &str,
    ) -> Result<Self, GuideError> {
        let expected_conn: Vec<&str> = ConnectionStateId::ALL.iter().map(|s| s.as_str()).collect();
        let (connection, connection_by_id) =
            parse_statuses(connection_raw, "world/connection.json", &expected_conn)?;

        let expected_deploy: Vec<&str> = DeployStageId::ALL.iter().map(|s| s.as_str()).collect();
        let (deploy, deploy_by_id) =
            parse_statuses(deploy_raw, "world/deploy.json", &expected_deploy)?;

        let (places, place_by_id) = parse_places(places_raw)?;

        let (links, link_by_card_id, link_by_card_index, place_buckets) =
            parse_related(related_raw, catalog, &place_by_id, places.len())?;

        let transitions = parse_transitions(transitions_raw, &connection_by_id, &deploy_by_id)?;

        let (distinctions, distinction_by_id) = parse_distinctions(
            distinctions_raw,
            catalog,
            &connection_by_id,
            &deploy_by_id,
            &place_by_id,
        )?;

        Ok(Self {
            connection,
            connection_by_id,
            deploy,
            deploy_by_id,
            places,
            place_by_id,
            links,
            link_by_card_id,
            link_by_card_index,
            place_buckets,
            transitions,
            distinctions,
            distinction_by_id,
        })
    }

    pub(crate) fn connection_state(&self, id: ConnectionStateId) -> &StatusGuide {
        let idx = self.connection_by_id[id.as_str()];
        &self.connection[idx]
    }

    pub(crate) fn connection_state_by_id(&self, id: &str) -> Option<&StatusGuide> {
        self.connection_by_id
            .get(id)
            .map(|&idx| &self.connection[idx])
    }

    pub(crate) fn connection_states(&self) -> &[StatusGuide] {
        &self.connection
    }

    pub(crate) fn deploy_stage(&self, id: DeployStageId) -> &StatusGuide {
        let idx = self.deploy_by_id[id.as_str()];
        &self.deploy[idx]
    }

    pub(crate) fn deploy_stage_by_id(&self, id: &str) -> Option<&StatusGuide> {
        self.deploy_by_id.get(id).map(|&idx| &self.deploy[idx])
    }

    pub(crate) fn deploy_stages(&self) -> &[StatusGuide] {
        &self.deploy
    }

    pub(crate) fn place(&self, id: &str) -> Option<&Place> {
        self.place_by_id.get(id).map(|&idx| &self.places[idx])
    }

    pub(crate) fn places(&self) -> &[Place] {
        &self.places
    }

    pub(crate) fn card_link(&self, card_id: &str) -> Option<&CardPlaceLink> {
        self.link_by_card_id
            .get(card_id)
            .map(|&idx| &self.links[idx])
    }

    pub(crate) fn places_for_card(&self, card_id: &str) -> Vec<&Place> {
        let Some(&link_idx) = self.link_by_card_id.get(card_id) else {
            return Vec::new();
        };
        self.links[link_idx]
            .places
            .iter()
            .filter_map(|pid| self.place(pid))
            .collect()
    }

    pub(crate) fn cards_at<'a>(
        &'a self,
        cards: &'a [Card],
        place_id: &str,
        limit: usize,
    ) -> Vec<PlaceCard<'a>> {
        if limit == 0 {
            return Vec::new();
        }
        let Some(&place_idx) = self.place_by_id.get(place_id) else {
            return Vec::new();
        };
        let bucket = &self.place_buckets[place_idx];
        bucket
            .ordered_cards
            .iter()
            .take(limit)
            .map(|&(card_idx, link_idx, primary)| PlaceCard {
                card: &cards[card_idx],
                why: self.links[link_idx].why.as_str(),
                primary,
            })
            .collect()
    }

    pub(crate) fn search_at<'a>(
        &'a self,
        catalog: &'a Catalog,
        place_id: &str,
        query: &str,
        limit: usize,
    ) -> Vec<PlaceCard<'a>> {
        if limit == 0 {
            return Vec::new();
        }
        let Some(&place_idx) = self.place_by_id.get(place_id) else {
            return Vec::new();
        };
        let bucket = &self.place_buckets[place_idx];
        if !bucket.has_any {
            return Vec::new();
        }
        let matched = catalog.search_filtered_indices(
            query,
            limit,
            &bucket.allowed_mask,
            &bucket.primary_mask,
        );
        let cards = catalog.cards();
        matched
            .into_iter()
            .map(|card_idx| {
                let link_idx = self.link_by_card_index[card_idx];
                let link = &self.links[link_idx];
                let primary = link.places.first().is_some_and(|p| p == place_id);
                PlaceCard {
                    card: &cards[card_idx],
                    why: link.why.as_str(),
                    primary,
                }
            })
            .collect()
    }

    pub(crate) fn transitions(&self) -> &[TransitionGuide] {
        &self.transitions
    }

    pub(crate) fn transitions_for(
        &self,
        kind: TransitionKind,
        from: &str,
        to: &str,
    ) -> Vec<&TransitionGuide> {
        self.transitions
            .iter()
            .filter(|t| t.kind == kind && t.from == from && t.to == to)
            .collect()
    }

    pub(crate) fn transition(
        &self,
        kind: TransitionKind,
        from: &str,
        to: &str,
        trigger_hint: Option<&str>,
    ) -> Option<&TransitionGuide> {
        let candidates = self.transitions_for(kind, from, to);
        if candidates.is_empty() {
            return None;
        }
        let hint_trimmed = trigger_hint.map(str::trim).filter(|s| !s.is_empty());
        match hint_trimmed {
            None => {
                if candidates.len() == 1 {
                    Some(candidates[0])
                } else {
                    None
                }
            }
            Some(hint) => {
                let hint_norm = normalize(hint);
                let hint_tokens = tokenize_normalized(&hint_norm);
                let matched: Vec<&TransitionGuide> = candidates
                    .into_iter()
                    .filter(|t| {
                        let trig_norm = normalize(&t.trigger);
                        if trig_norm.contains(&hint_norm) {
                            return true;
                        }
                        if hint_tokens.is_empty() {
                            return false;
                        }
                        let trig_tokens: HashSet<String> =
                            tokenize_normalized(&trig_norm).into_iter().collect();
                        hint_tokens.iter().all(|ht| trig_tokens.contains(ht))
                    })
                    .collect();
                if matched.len() == 1 {
                    Some(matched[0])
                } else {
                    None
                }
            }
        }
    }

    pub(crate) fn distinction(&self, id: &str) -> Option<&Distinction> {
        self.distinction_by_id
            .get(id)
            .map(|&idx| &self.distinctions[idx])
    }

    pub(crate) fn distinctions_for(&self, topic_id: &str) -> Vec<&Distinction> {
        self.distinctions
            .iter()
            .filter(|d| d.left == topic_id || d.right == topic_id)
            .collect()
    }

    pub(crate) fn distinctions(&self) -> &[Distinction] {
        &self.distinctions
    }
}

fn parse_statuses(
    raw: &str,
    file_label: &str,
    expected_ids: &[&str],
) -> Result<(Vec<StatusGuide>, HashMap<String, usize>), GuideError> {
    let raw_items: Vec<RawStatus> = parse_json_typed(raw, file_label)?;
    let expected_set: HashSet<&str> = expected_ids.iter().copied().collect();
    let mut items = Vec::with_capacity(expected_ids.len());
    let mut by_id = HashMap::with_capacity(expected_ids.len());

    for (index, row) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&row.id, "id", &location)?;
        if !expected_set.contains(row.id.as_str()) {
            return Err(GuideError::new(format!(
                "{location}: неизвестный идентификатор состояния '{}'",
                row.id
            )));
        }
        if by_id.contains_key(&row.id) {
            return Err(GuideError::new(format!(
                "{location}: повтор состояния '{}'",
                row.id
            )));
        }
        validate_single_line_max_chars(&row.label, "label", 28, &location)?;
        validate_single_line_max_chars(&row.meaning, "meaning", 140, &location)?;
        validate_single_line_max_chars(&row.next, "next", 120, &location)?;

        let idx = items.len();
        by_id.insert(row.id.clone(), idx);
        items.push(StatusGuide {
            id: row.id,
            label: row.label,
            meaning: row.meaning,
            next: row.next,
        });
    }

    if items.len() != expected_ids.len() {
        return Err(GuideError::new(format!(
            "{file_label}: ожидалось {} состояний, получено {}",
            expected_ids.len(),
            items.len()
        )));
    }

    Ok((items, by_id))
}

fn parse_places(raw: &str) -> Result<(Vec<Place>, HashMap<String, usize>), GuideError> {
    let file_label = "world/places.json";
    let raw_items: Vec<RawPlace> = parse_json_typed(raw, file_label)?;
    let expected_set: HashSet<&str> = EXPECTED_PLACE_IDS.iter().copied().collect();
    let mut items = Vec::with_capacity(EXPECTED_PLACE_IDS.len());
    let mut by_id = HashMap::with_capacity(EXPECTED_PLACE_IDS.len());

    for (index, row) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&row.id, "id", &location)?;
        if !expected_set.contains(row.id.as_str()) {
            return Err(GuideError::new(format!(
                "{location}: неизвестный идентификатор места '{}'",
                row.id
            )));
        }
        if by_id.contains_key(&row.id) {
            return Err(GuideError::new(format!(
                "{location}: повтор места '{}'",
                row.id
            )));
        }
        validate_single_line_max_chars(&row.label, "label", 24, &location)?;
        validate_single_line_max_chars(&row.hint, "hint", 100, &location)?;
        validate_single_line_max_chars(&row.detail, "detail", 200, &location)?;

        let idx = items.len();
        by_id.insert(row.id.clone(), idx);
        items.push(Place {
            id: row.id,
            label: row.label,
            hint: row.hint,
            detail: row.detail,
        });
    }

    if items.len() != EXPECTED_PLACE_IDS.len() {
        return Err(GuideError::new(format!(
            "{file_label}: ожидалось {} мест, получено {}",
            EXPECTED_PLACE_IDS.len(),
            items.len()
        )));
    }

    Ok((items, by_id))
}

type RelatedLoadResult = (
    Vec<CardPlaceLink>,
    HashMap<String, usize>,
    Vec<usize>,
    Vec<PlaceBucket>,
);

fn parse_related(
    raw: &str,
    catalog: &Catalog,
    place_by_id: &HashMap<String, usize>,
    place_count: usize,
) -> Result<RelatedLoadResult, GuideError> {
    let file_label = "world/related.json";
    let raw_items: Vec<RawRelated> = parse_json_typed(raw, file_label)?;
    let card_count = catalog.len();

    let mut links = Vec::with_capacity(card_count);
    let mut link_by_card_id = HashMap::with_capacity(card_count);
    let mut link_by_card_index = vec![usize::MAX; card_count];

    let mut primary_per_place: Vec<Vec<(usize, usize)>> = vec![Vec::new(); place_count];
    let mut secondary_per_place: Vec<Vec<(usize, usize)>> = vec![Vec::new(); place_count];
    let mut masks: Vec<Vec<bool>> = vec![vec![false; card_count]; place_count];
    let mut primary_masks: Vec<Vec<bool>> = vec![vec![false; card_count]; place_count];

    for (index, row) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&row.card, "card", &location)?;
        let Some(card_idx) = catalog.index_of(&row.card) else {
            return Err(GuideError::new(format!(
                "{location}: связь ссылается на неизвестную карточку '{}'",
                row.card
            )));
        };
        if link_by_card_id.contains_key(&row.card) {
            return Err(GuideError::new(format!(
                "{location}: повтор связи для карточки '{}'",
                row.card
            )));
        }
        if !(1..=3).contains(&row.places.len()) {
            return Err(GuideError::new(format!(
                "{location}: в 'places' должно быть от 1 до 3 мест, получено {}",
                row.places.len()
            )));
        }
        validate_single_line_max_chars(&row.why, "why", 90, &location)?;

        let link_idx = links.len();
        let mut seen_places = HashSet::with_capacity(row.places.len());
        for (pos, place_id) in row.places.iter().enumerate() {
            validate_single_line(place_id, "places[]", &location)?;
            let Some(&place_idx) = place_by_id.get(place_id) else {
                return Err(GuideError::new(format!(
                    "{location}: неизвестное место '{place_id}' в связях '{}'",
                    row.card
                )));
            };
            if !seen_places.insert(place_id.as_str()) {
                return Err(GuideError::new(format!(
                    "{location}: повтор места '{place_id}' в связях '{}'",
                    row.card
                )));
            }
            masks[place_idx][card_idx] = true;
            if pos == 0 {
                primary_masks[place_idx][card_idx] = true;
                primary_per_place[place_idx].push((card_idx, link_idx));
            } else {
                secondary_per_place[place_idx].push((card_idx, link_idx));
            }
        }

        link_by_card_id.insert(row.card.clone(), link_idx);
        link_by_card_index[card_idx] = link_idx;
        links.push(CardPlaceLink {
            card: row.card,
            places: row.places,
            why: row.why,
        });
    }

    if links.len() != card_count || link_by_card_index.contains(&usize::MAX) {
        return Err(GuideError::new(format!(
            "{file_label}: ожидалось {card_count} связей (по одной на каждую карточку), получено {}",
            links.len()
        )));
    }

    let mut place_buckets = Vec::with_capacity(place_count);
    for place_idx in 0..place_count {
        let mut primary = std::mem::take(&mut primary_per_place[place_idx]);
        let mut secondary = std::mem::take(&mut secondary_per_place[place_idx]);
        primary.sort_by_key(|&(card_idx, _)| card_idx);
        secondary.sort_by_key(|&(card_idx, _)| card_idx);

        let mut ordered_cards = Vec::with_capacity(primary.len() + secondary.len());
        for (card_idx, link_idx) in primary {
            ordered_cards.push((card_idx, link_idx, true));
        }
        for (card_idx, link_idx) in secondary {
            ordered_cards.push((card_idx, link_idx, false));
        }
        let has_any = !ordered_cards.is_empty();
        place_buckets.push(PlaceBucket {
            allowed_mask: std::mem::take(&mut masks[place_idx]),
            primary_mask: std::mem::take(&mut primary_masks[place_idx]),
            ordered_cards,
            has_any,
        });
    }

    Ok((links, link_by_card_id, link_by_card_index, place_buckets))
}

fn parse_transitions(
    raw: &str,
    connection_by_id: &HashMap<String, usize>,
    deploy_by_id: &HashMap<String, usize>,
) -> Result<Vec<TransitionGuide>, GuideError> {
    let file_label = "world/transitions.json";
    let raw_items: Vec<RawTransition> = parse_json_typed(raw, file_label)?;
    let mut items = Vec::with_capacity(raw_items.len());
    let mut seen = HashSet::with_capacity(raw_items.len());
    let mut conn_count = 0usize;
    let mut deploy_count = 0usize;

    for (index, row) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&row.from, "from", &location)?;
        validate_single_line(&row.to, "to", &location)?;
        validate_single_line(&row.trigger, "trigger", &location)?;
        validate_single_line_max_chars(&row.notice, "notice", 100, &location)?;

        if row.from == row.to {
            return Err(GuideError::new(format!(
                "{location}: переход не может вести из '{}' в то же состояние",
                row.from
            )));
        }

        let valid_states = match row.kind {
            TransitionKind::Connection => {
                conn_count += 1;
                connection_by_id
            }
            TransitionKind::Deploy => {
                deploy_count += 1;
                deploy_by_id
            }
        };

        if !valid_states.contains_key(&row.from) {
            return Err(GuideError::new(format!(
                "{location}: неизвестное исходное состояние '{}' для вида {:?}",
                row.from, row.kind
            )));
        }
        if !valid_states.contains_key(&row.to) {
            return Err(GuideError::new(format!(
                "{location}: неизвестное целевое состояние '{}' для вида {:?}",
                row.to, row.kind
            )));
        }

        let key = (
            row.kind,
            row.from.clone(),
            row.to.clone(),
            normalize(&row.trigger),
        );
        if !seen.insert(key) {
            return Err(GuideError::new(format!(
                "{location}: повтор перехода {:?} {} -> {}",
                row.kind, row.from, row.to
            )));
        }

        items.push(TransitionGuide {
            kind: row.kind,
            from: row.from,
            to: row.to,
            trigger: row.trigger,
            notice: row.notice,
        });
    }

    if conn_count != 12 || deploy_count != 12 {
        return Err(GuideError::new(format!(
            "{file_label}: ожидалось 12 переходов connection и 12 deploy, получено {conn_count} и {deploy_count}"
        )));
    }

    Ok(items)
}

fn parse_distinctions(
    raw: &str,
    catalog: &Catalog,
    connection_by_id: &HashMap<String, usize>,
    deploy_by_id: &HashMap<String, usize>,
    place_by_id: &HashMap<String, usize>,
) -> Result<(Vec<Distinction>, HashMap<String, usize>), GuideError> {
    let file_label = "world/distinctions.json";
    let raw_items: Vec<RawDistinction> = parse_json_typed(raw, file_label)?;
    let mut items = Vec::with_capacity(raw_items.len());
    let mut by_id = HashMap::with_capacity(raw_items.len());
    let mut seen_pairs: HashSet<(String, String)> = HashSet::with_capacity(raw_items.len());

    let is_known = |id: &str| {
        connection_by_id.contains_key(id)
            || deploy_by_id.contains_key(id)
            || place_by_id.contains_key(id)
            || catalog.get(id).is_some()
    };

    for (index, row) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&row.id, "id", &location)?;
        validate_slug(&row.id, "id", &row.id, &location)?;
        if by_id.contains_key(&row.id) {
            return Err(GuideError::new(format!(
                "{location}: повтор id различия '{}'",
                row.id
            )));
        }
        validate_single_line(&row.left, "left", &location)?;
        validate_single_line(&row.right, "right", &location)?;
        if row.left == row.right {
            return Err(GuideError::new(format!(
                "{location}: стороны различия '{}' не могут совпадать",
                row.left
            )));
        }
        if !is_known(&row.left) {
            return Err(GuideError::new(format!(
                "{location}: неизвестный объект left '{}'",
                row.left
            )));
        }
        if !is_known(&row.right) {
            return Err(GuideError::new(format!(
                "{location}: неизвестный объект right '{}'",
                row.right
            )));
        }
        let pair = if row.left < row.right {
            (row.left.clone(), row.right.clone())
        } else {
            (row.right.clone(), row.left.clone())
        };
        if !seen_pairs.insert(pair) {
            return Err(GuideError::new(format!(
                "{location}: повтор или зеркальная пара ({}, {})",
                row.left, row.right
            )));
        }
        validate_single_line_max_chars(&row.difference, "difference", 180, &location)?;
        validate_single_line_max_chars(&row.example, "example", 160, &location)?;

        let idx = items.len();
        by_id.insert(row.id.clone(), idx);
        items.push(Distinction {
            id: row.id,
            left: row.left,
            right: row.right,
            difference: row.difference,
            example: row.example,
        });
    }

    if items.len() != 16 {
        return Err(GuideError::new(format!(
            "{file_label}: ожидалось 16 различий, получено {}",
            items.len()
        )));
    }

    Ok((items, by_id))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bundled_world_loads_all_counts_cleanly() {
        let catalog = Catalog::bundled().unwrap();
        let store = WorldStore::load_bundled(&catalog).unwrap();
        assert_eq!(store.connection_states().len(), 14);
        assert_eq!(store.deploy_stages().len(), 6);
        assert_eq!(store.places().len(), 12);
        assert_eq!(store.transitions().len(), 24);
        assert_eq!(store.distinctions().len(), 16);
    }

    #[test]
    fn rejects_invalid_place_link_and_bad_transition_stage() {
        let catalog = Catalog::bundled().unwrap();

        // Неизвестное место в related.json.
        let bad_related = RELATED_JSON.replacen("\"terminal\"", "\"nonexistent-place\"", 1);
        let err1 = WorldStore::load_from_json(
            &catalog,
            CONNECTION_JSON,
            DEPLOY_JSON,
            PLACES_JSON,
            &bad_related,
            DISTINCTIONS_JSON,
            TRANSITIONS_JSON,
        )
        .unwrap_err();
        assert!(err1.to_string().contains("неизвестное место"), "{err1}");

        // Неверная стадия в transitions.json (стадия деплоя внутри connection).
        let bad_transition = TRANSITIONS_JSON.replacen("\"connecting\"", "\"queued\"", 1);
        let err2 = WorldStore::load_from_json(
            &catalog,
            CONNECTION_JSON,
            DEPLOY_JSON,
            PLACES_JSON,
            RELATED_JSON,
            DISTINCTIONS_JSON,
            &bad_transition,
        )
        .unwrap_err();
        assert!(err2.to_string().contains("неизвестное"), "{err2}");

        // Превышение лимита длины label в deploy.json (> 28 знаков).
        let long_label = DEPLOY_JSON.replacen(
            "\"В очереди\"",
            "\"Слишком длинное название статуса свыше двадцати восьми знаков\"",
            1,
        );
        let err3 = WorldStore::load_from_json(
            &catalog,
            CONNECTION_JSON,
            &long_label,
            PLACES_JSON,
            RELATED_JSON,
            DISTINCTIONS_JSON,
            TRANSITIONS_JSON,
        )
        .unwrap_err();
        assert!(err3.to_string().contains("длиннее 28 знаков"), "{err3}");

        // Зеркальная пара в distinctions.json.
        let mirror = DISTINCTIONS_JSON.replacen(
            "\"left\": \"agent-unavailable\",\n    \"right\": \"basic\"",
            "\"left\": \"changed-host-key\",\n    \"right\": \"unknown-host-key\"",
            1,
        );
        let err4 = WorldStore::load_from_json(
            &catalog,
            CONNECTION_JSON,
            DEPLOY_JSON,
            PLACES_JSON,
            RELATED_JSON,
            &mirror,
            TRANSITIONS_JSON,
        )
        .unwrap_err();
        assert!(err4.to_string().contains("зеркальная пара"), "{err4}");
    }
}
