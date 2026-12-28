//! Учебные материалы: 24 разбора результатов, 16 сценариев, 40 терминов и 32 вопроса
//! (`content/commands/ru/learning/`).
//! Библиотека не разбирает живые логи, не сохраняет ввод и не отправляет данные на сервер.

use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};

use crate::Catalog;
use crate::catalog::{GuideError, parse_json_typed, validate_single_line, validate_slug};

const OUTCOMES_JSON: &str = include_str!("../../content/commands/ru/learning/outcomes.json");
const SCENARIOS_JSON: &str = include_str!("../../content/commands/ru/learning/scenarios.json");
const GLOSSARY_JSON: &str = include_str!("../../content/commands/ru/learning/glossary.json");
const QUESTIONS_JSON: &str = include_str!("../../content/commands/ru/learning/questions.json");

/// Вид разбираемого результата выполнения команды.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum OutcomeKind {
    Empty,
    Error,
    Ambiguous,
}

/// Разбор пустого вывода, ошибки или неоднозначного статуса одной карточки.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct OutcomeNote {
    pub id: String,
    pub card: String,
    pub kind: OutcomeKind,
    pub observation: String,
    pub meaning: String,
    pub next: String,
}

/// Один шаг пошагового учебного сценария.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ScenarioStep {
    pub card: String,
    pub look: String,
}

/// Пошаговый учебный разбор типичной ситуации (от вопроса к выводу).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Scenario {
    pub id: String,
    pub title: String,
    pub steps: Vec<ScenarioStep>,
    pub conclusion: String,
}

/// Термин словаря у терминала с привязкой к карточкам.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct GlossaryTerm {
    pub id: String,
    pub term: String,
    pub definition: String,
    pub cards: Vec<String>,
}

/// Вопрос мини-тренировки по учебному примеру вывода (доступен отдельной функцией).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct QuizQuestion {
    pub id: String,
    pub card: String,
    pub question: String,
    pub choices: [String; 3],
    pub answer: usize,
    pub why: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawOutcome {
    id: String,
    card: String,
    kind: OutcomeKind,
    observation: String,
    meaning: String,
    next: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawScenario {
    id: String,
    title: String,
    steps: Vec<ScenarioStep>,
    conclusion: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawGlossary {
    id: String,
    term: String,
    definition: String,
    cards: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawQuestion {
    id: String,
    card: String,
    question: String,
    choices: Vec<String>,
    answer: usize,
    why: String,
}

#[derive(Debug, Clone)]
pub(crate) struct LearningStore {
    outcomes: Vec<OutcomeNote>,
    outcome_by_id: HashMap<String, usize>,
    outcomes_by_card: HashMap<String, Vec<usize>>,

    scenarios: Vec<Scenario>,
    scenario_by_id: HashMap<String, usize>,
    scenarios_by_card: HashMap<String, Vec<usize>>,

    terms: Vec<GlossaryTerm>,
    term_by_id: HashMap<String, usize>,
    terms_by_card: HashMap<String, Vec<usize>>,

    questions: Vec<QuizQuestion>,
    question_by_id: HashMap<String, usize>,
    questions_by_card: HashMap<String, Vec<usize>>,
}

impl LearningStore {
    pub(crate) fn load_bundled(catalog: &Catalog) -> Result<Self, GuideError> {
        Self::load_from_json(
            catalog,
            OUTCOMES_JSON,
            SCENARIOS_JSON,
            GLOSSARY_JSON,
            QUESTIONS_JSON,
        )
    }

    pub(crate) fn load_from_json(
        catalog: &Catalog,
        outcomes_raw: &str,
        scenarios_raw: &str,
        glossary_raw: &str,
        questions_raw: &str,
    ) -> Result<Self, GuideError> {
        let (outcomes, outcome_by_id, outcomes_by_card) = parse_outcomes(outcomes_raw, catalog)?;
        let (scenarios, scenario_by_id, scenarios_by_card) =
            parse_scenarios(scenarios_raw, catalog)?;
        let (terms, term_by_id, terms_by_card) = parse_glossary(glossary_raw, catalog)?;
        let (questions, question_by_id, questions_by_card) =
            parse_questions(questions_raw, catalog)?;

        Ok(Self {
            outcomes,
            outcome_by_id,
            outcomes_by_card,
            scenarios,
            scenario_by_id,
            scenarios_by_card,
            terms,
            term_by_id,
            terms_by_card,
            questions,
            question_by_id,
            questions_by_card,
        })
    }

    pub(crate) fn outcome(&self, id: &str) -> Option<&OutcomeNote> {
        self.outcome_by_id.get(id).map(|&i| &self.outcomes[i])
    }

    pub(crate) fn outcomes(&self) -> &[OutcomeNote] {
        &self.outcomes
    }

    pub(crate) fn outcomes_for_card(&self, card_id: &str) -> Vec<&OutcomeNote> {
        self.outcomes_by_card
            .get(card_id)
            .map(|idxs| idxs.iter().map(|&i| &self.outcomes[i]).collect())
            .unwrap_or_default()
    }

    pub(crate) fn scenario(&self, id: &str) -> Option<&Scenario> {
        self.scenario_by_id.get(id).map(|&i| &self.scenarios[i])
    }

    pub(crate) fn scenarios(&self) -> &[Scenario] {
        &self.scenarios
    }

    pub(crate) fn scenarios_for_card(&self, card_id: &str) -> Vec<&Scenario> {
        self.scenarios_by_card
            .get(card_id)
            .map(|idxs| idxs.iter().map(|&i| &self.scenarios[i]).collect())
            .unwrap_or_default()
    }

    pub(crate) fn term(&self, id: &str) -> Option<&GlossaryTerm> {
        self.term_by_id.get(id).map(|&i| &self.terms[i])
    }

    pub(crate) fn terms(&self) -> &[GlossaryTerm] {
        &self.terms
    }

    pub(crate) fn terms_for_card(&self, card_id: &str) -> Vec<&GlossaryTerm> {
        self.terms_by_card
            .get(card_id)
            .map(|idxs| idxs.iter().map(|&i| &self.terms[i]).collect())
            .unwrap_or_default()
    }

    pub(crate) fn question(&self, id: &str) -> Option<&QuizQuestion> {
        self.question_by_id.get(id).map(|&i| &self.questions[i])
    }

    pub(crate) fn questions(&self) -> &[QuizQuestion] {
        &self.questions
    }

    pub(crate) fn questions_for_card(&self, card_id: &str) -> Vec<&QuizQuestion> {
        self.questions_by_card
            .get(card_id)
            .map(|idxs| idxs.iter().map(|&i| &self.questions[i]).collect())
            .unwrap_or_default()
    }
}

type IndexedList<T> = (Vec<T>, HashMap<String, usize>, HashMap<String, Vec<usize>>);

fn parse_outcomes(raw: &str, catalog: &Catalog) -> Result<IndexedList<OutcomeNote>, GuideError> {
    let file_label = "learning/outcomes.json";
    let raw_items: Vec<RawOutcome> = parse_json_typed(raw, file_label)?;
    let mut items = Vec::with_capacity(raw_items.len());
    let mut by_id = HashMap::with_capacity(raw_items.len());
    let mut by_card: HashMap<String, Vec<usize>> = HashMap::new();

    for (index, row) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&row.id, "id", &location)?;
        validate_slug(&row.id, "id", &row.id, &location)?;
        if by_id.contains_key(&row.id) {
            return Err(GuideError::new(format!(
                "{location}: повтор id разбора '{}'",
                row.id
            )));
        }
        validate_single_line(&row.card, "card", &location)?;
        if catalog.get(&row.card).is_none() {
            return Err(GuideError::new(format!(
                "{location}: разбор ссылается на неизвестную карточку '{}'",
                row.card
            )));
        }
        validate_single_line(&row.observation, "observation", &location)?;
        validate_single_line(&row.meaning, "meaning", &location)?;
        validate_single_line(&row.next, "next", &location)?;

        let idx = items.len();
        by_id.insert(row.id.clone(), idx);
        by_card.entry(row.card.clone()).or_default().push(idx);
        items.push(OutcomeNote {
            id: row.id,
            card: row.card,
            kind: row.kind,
            observation: row.observation,
            meaning: row.meaning,
            next: row.next,
        });
    }

    if items.len() != 24 {
        return Err(GuideError::new(format!(
            "{file_label}: ожидалось 24 разбора результатов, получено {}",
            items.len()
        )));
    }

    Ok((items, by_id, by_card))
}

fn parse_scenarios(raw: &str, catalog: &Catalog) -> Result<IndexedList<Scenario>, GuideError> {
    let file_label = "learning/scenarios.json";
    let raw_items: Vec<RawScenario> = parse_json_typed(raw, file_label)?;
    let mut items = Vec::with_capacity(raw_items.len());
    let mut by_id = HashMap::with_capacity(raw_items.len());
    let mut by_card: HashMap<String, Vec<usize>> = HashMap::new();

    for (index, row) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&row.id, "id", &location)?;
        validate_slug(&row.id, "id", &row.id, &location)?;
        if by_id.contains_key(&row.id) {
            return Err(GuideError::new(format!(
                "{location}: повтор id сценария '{}'",
                row.id
            )));
        }
        validate_single_line(&row.title, "title", &location)?;
        validate_single_line(&row.conclusion, "conclusion", &location)?;

        if !(2..=4).contains(&row.steps.len()) {
            return Err(GuideError::new(format!(
                "{location}: в сценарии должно быть 2–4 шага, получено {}",
                row.steps.len()
            )));
        }
        let mut seen_cards = HashSet::with_capacity(row.steps.len());
        for (step_idx, step) in row.steps.iter().enumerate() {
            let step_loc = format!("{location}.steps[{}]", step_idx + 1);
            validate_single_line(&step.card, "card", &step_loc)?;
            validate_single_line(&step.look, "look", &step_loc)?;
            if catalog.get(&step.card).is_none() {
                return Err(GuideError::new(format!(
                    "{step_loc}: шаг ссылается на неизвестную карточку '{}'",
                    step.card
                )));
            }
            if !seen_cards.insert(step.card.as_str()) {
                return Err(GuideError::new(format!(
                    "{step_loc}: повтор карточки '{}' внутри одного сценария",
                    step.card
                )));
            }
        }

        let idx = items.len();
        by_id.insert(row.id.clone(), idx);
        for step in &row.steps {
            by_card.entry(step.card.clone()).or_default().push(idx);
        }
        items.push(Scenario {
            id: row.id,
            title: row.title,
            steps: row.steps,
            conclusion: row.conclusion,
        });
    }

    if items.len() != 16 {
        return Err(GuideError::new(format!(
            "{file_label}: ожидалось 16 сценариев, получено {}",
            items.len()
        )));
    }

    Ok((items, by_id, by_card))
}

fn parse_glossary(raw: &str, catalog: &Catalog) -> Result<IndexedList<GlossaryTerm>, GuideError> {
    let file_label = "learning/glossary.json";
    let raw_items: Vec<RawGlossary> = parse_json_typed(raw, file_label)?;
    let mut items = Vec::with_capacity(raw_items.len());
    let mut by_id = HashMap::with_capacity(raw_items.len());
    let mut by_card: HashMap<String, Vec<usize>> = HashMap::new();
    let mut seen_terms = HashSet::with_capacity(raw_items.len());

    for (index, row) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&row.id, "id", &location)?;
        validate_slug(&row.id, "id", &row.id, &location)?;
        if by_id.contains_key(&row.id) {
            return Err(GuideError::new(format!(
                "{location}: повтор id термина '{}'",
                row.id
            )));
        }
        validate_single_line(&row.term, "term", &location)?;
        let term_key = row.term.trim().to_lowercase();
        if !seen_terms.insert(term_key) {
            return Err(GuideError::new(format!(
                "{location}: повтор термина '{}'",
                row.term
            )));
        }
        validate_single_line(&row.definition, "definition", &location)?;

        if !(1..=3).contains(&row.cards.len()) {
            return Err(GuideError::new(format!(
                "{location}: у термина должно быть 1–3 карточки, получено {}",
                row.cards.len()
            )));
        }
        let mut seen_cards = HashSet::with_capacity(row.cards.len());
        for card_id in &row.cards {
            validate_single_line(card_id, "cards[]", &location)?;
            if catalog.get(card_id).is_none() {
                return Err(GuideError::new(format!(
                    "{location}: термин ссылается на неизвестную карточку '{card_id}'"
                )));
            }
            if !seen_cards.insert(card_id.as_str()) {
                return Err(GuideError::new(format!(
                    "{location}: повтор карточки '{card_id}' у термина '{}'",
                    row.id
                )));
            }
        }

        let idx = items.len();
        by_id.insert(row.id.clone(), idx);
        for card_id in &row.cards {
            by_card.entry(card_id.clone()).or_default().push(idx);
        }
        items.push(GlossaryTerm {
            id: row.id,
            term: row.term,
            definition: row.definition,
            cards: row.cards,
        });
    }

    if items.len() != 40 {
        return Err(GuideError::new(format!(
            "{file_label}: ожидалось 40 терминов, получено {}",
            items.len()
        )));
    }

    Ok((items, by_id, by_card))
}

fn parse_questions(raw: &str, catalog: &Catalog) -> Result<IndexedList<QuizQuestion>, GuideError> {
    let file_label = "learning/questions.json";
    let raw_items: Vec<RawQuestion> = parse_json_typed(raw, file_label)?;
    let mut items = Vec::with_capacity(raw_items.len());
    let mut by_id = HashMap::with_capacity(raw_items.len());
    let mut by_card: HashMap<String, Vec<usize>> = HashMap::new();
    let mut seen_cards = HashSet::with_capacity(raw_items.len());

    for (index, row) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&row.id, "id", &location)?;
        validate_slug(&row.id, "id", &row.id, &location)?;
        if by_id.contains_key(&row.id) {
            return Err(GuideError::new(format!(
                "{location}: повтор id вопроса '{}'",
                row.id
            )));
        }
        validate_single_line(&row.card, "card", &location)?;
        if catalog.get(&row.card).is_none() {
            return Err(GuideError::new(format!(
                "{location}: вопрос ссылается на неизвестную карточку '{}'",
                row.card
            )));
        }
        if !seen_cards.insert(row.card.clone()) {
            return Err(GuideError::new(format!(
                "{location}: повтор карточки '{}' в вопросах",
                row.card
            )));
        }
        validate_single_line(&row.question, "question", &location)?;
        validate_single_line(&row.why, "why", &location)?;

        if row.choices.len() != 3 {
            return Err(GuideError::new(format!(
                "{location}: в 'choices' нужно ровно 3 варианта, получено {}",
                row.choices.len()
            )));
        }
        let mut seen_choices = HashSet::with_capacity(3);
        for choice in &row.choices {
            validate_single_line(choice, "choices[]", &location)?;
            if !seen_choices.insert(choice.trim().to_lowercase()) {
                return Err(GuideError::new(format!(
                    "{location}: повтор варианта ответа '{choice}'"
                )));
            }
        }
        if row.answer >= 3 {
            return Err(GuideError::new(format!(
                "{location}: индекс ответа 'answer' должен быть 0, 1 или 2, получено {}",
                row.answer
            )));
        }

        let choices: [String; 3] = row
            .choices
            .try_into()
            .map_err(|_| GuideError::new(format!("{location}: неверное число вариантов")))?;

        let idx = items.len();
        by_id.insert(row.id.clone(), idx);
        by_card.entry(row.card.clone()).or_default().push(idx);
        items.push(QuizQuestion {
            id: row.id,
            card: row.card,
            question: row.question,
            choices,
            answer: row.answer,
            why: row.why,
        });
    }

    if items.len() != 32 {
        return Err(GuideError::new(format!(
            "{file_label}: ожидалось 32 вопроса, получено {}",
            items.len()
        )));
    }

    Ok((items, by_id, by_card))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bundled_learning_materials_load_all_counts() {
        let catalog = Catalog::bundled().unwrap();
        let store = LearningStore::load_bundled(&catalog).unwrap();
        assert_eq!(store.outcomes().len(), 24);
        assert_eq!(store.scenarios().len(), 16);
        assert_eq!(store.terms().len(), 40);
        assert_eq!(store.questions().len(), 32);
    }

    #[test]
    fn rejects_bad_card_ref_duplicate_and_out_of_range_answer() {
        let catalog = Catalog::bundled().unwrap();

        let bad_outcome =
            OUTCOMES_JSON.replacen("\"files.symlink-target\"", "\"files.missing-card\"", 1);
        let err1 = LearningStore::load_from_json(
            &catalog,
            &bad_outcome,
            SCENARIOS_JSON,
            GLOSSARY_JSON,
            QUESTIONS_JSON,
        )
        .unwrap_err();
        assert!(err1.to_string().contains("неизвестную карточку"), "{err1}");

        let bad_answer = QUESTIONS_JSON.replacen("\"answer\": 0", "\"answer\": 3", 1);
        let err2 = LearningStore::load_from_json(
            &catalog,
            OUTCOMES_JSON,
            SCENARIOS_JSON,
            GLOSSARY_JSON,
            &bad_answer,
        )
        .unwrap_err();
        assert!(err2.to_string().contains("индекс ответа"), "{err2}");
    }
}
