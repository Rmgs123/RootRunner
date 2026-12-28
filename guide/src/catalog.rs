//! Встраивание 72 карточек каталога (8 базовых + 8 дополнительных файлов)
//! и строгая проверка схемы v1 при загрузке через типизированный `serde`/`serde_json`.

use std::collections::{HashMap, HashSet};
use std::fmt;

use serde::{Deserialize, Serialize};

pub(crate) const TOPICS: [&str; 8] = [
    "files",
    "text",
    "storage",
    "processes",
    "system",
    "services",
    "journal",
    "containers",
];

pub(crate) const BASE_PER_TOPIC: usize = 6;
pub(crate) const EXTRA_PER_TOPIC: usize = 3;
pub(crate) const BASE_CARD_COUNT: usize = TOPICS.len() * BASE_PER_TOPIC;
pub(crate) const TOTAL_CARD_COUNT: usize = TOPICS.len() * (BASE_PER_TOPIC + EXTRA_PER_TOPIC);

const BUNDLED_BASE_FILES: [(&str, &str); 8] = [
    (
        "files",
        include_str!("../../content/commands/ru/files.json"),
    ),
    ("text", include_str!("../../content/commands/ru/text.json")),
    (
        "storage",
        include_str!("../../content/commands/ru/storage.json"),
    ),
    (
        "processes",
        include_str!("../../content/commands/ru/processes.json"),
    ),
    (
        "system",
        include_str!("../../content/commands/ru/system.json"),
    ),
    (
        "services",
        include_str!("../../content/commands/ru/services.json"),
    ),
    (
        "journal",
        include_str!("../../content/commands/ru/journal.json"),
    ),
    (
        "containers",
        include_str!("../../content/commands/ru/containers.json"),
    ),
];

const BUNDLED_EXTRA_FILES: [(&str, &str); 8] = [
    (
        "files",
        include_str!("../../content/commands/ru/extra/cards/files.json"),
    ),
    (
        "text",
        include_str!("../../content/commands/ru/extra/cards/text.json"),
    ),
    (
        "storage",
        include_str!("../../content/commands/ru/extra/cards/storage.json"),
    ),
    (
        "processes",
        include_str!("../../content/commands/ru/extra/cards/processes.json"),
    ),
    (
        "system",
        include_str!("../../content/commands/ru/extra/cards/system.json"),
    ),
    (
        "services",
        include_str!("../../content/commands/ru/extra/cards/services.json"),
    ),
    (
        "journal",
        include_str!("../../content/commands/ru/extra/cards/journal.json"),
    ),
    (
        "containers",
        include_str!("../../content/commands/ru/extra/cards/containers.json"),
    ),
];

/// Одна карточка русского справочника команд в формате v1.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Card {
    pub id: String,
    pub title: String,
    pub command: String,
    pub explanation: String,
    pub expect: String,
    pub requires: String,
    pub keywords: Vec<String>,
    pub source: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawCard {
    id: String,
    title: String,
    command: String,
    explanation: String,
    expect: String,
    requires: String,
    keywords: Vec<String>,
    source: String,
}

/// Ошибка загрузки или проверки структуры каталога карточек или расширенной справки.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GuideError {
    message: String,
}

impl GuideError {
    pub(crate) fn new(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
        }
    }
}

impl fmt::Display for GuideError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for GuideError {}

pub(crate) fn parse_json_typed<T: for<'de> Deserialize<'de>>(
    raw: &str,
    label: &str,
) -> Result<T, GuideError> {
    let trimmed = raw.strip_prefix('\u{feff}').unwrap_or(raw);
    serde_json::from_str(trimmed)
        .map_err(|err| GuideError::new(format!("{label}: ошибка JSON — {err}")))
}

pub(crate) fn load_bundled_cards() -> Result<Vec<Card>, GuideError> {
    load_from_sections(&BUNDLED_BASE_FILES, &BUNDLED_EXTRA_FILES)
}

pub(crate) fn load_from_sections(
    base_files: &[(&str, &str)],
    extra_files: &[(&str, &str)],
) -> Result<Vec<Card>, GuideError> {
    if base_files.len() != TOPICS.len() {
        return Err(GuideError::new(format!(
            "ожидалось {} базовых разделов, получено {}",
            TOPICS.len(),
            base_files.len()
        )));
    }
    if extra_files.len() != TOPICS.len() {
        return Err(GuideError::new(format!(
            "ожидалось {} дополнительных разделов, получено {}",
            TOPICS.len(),
            extra_files.len()
        )));
    }

    let mut cards = Vec::with_capacity(TOTAL_CARD_COUNT);
    let mut seen_ids: HashMap<String, String> = HashMap::with_capacity(TOTAL_CARD_COUNT);
    let mut seen_titles: HashMap<String, String> = HashMap::with_capacity(TOTAL_CARD_COUNT);
    let mut seen_commands: HashMap<String, String> = HashMap::with_capacity(TOTAL_CARD_COUNT);

    for (expected_topic, &(topic, raw)) in TOPICS.iter().zip(base_files.iter()) {
        if topic != *expected_topic {
            return Err(GuideError::new(format!(
                "неверный порядок или имя базового раздела: ожидался '{expected_topic}', получен '{topic}'"
            )));
        }
        parse_section_file(
            topic,
            "base",
            raw,
            BASE_PER_TOPIC,
            &mut cards,
            &mut seen_ids,
            &mut seen_titles,
            &mut seen_commands,
        )?;
    }

    for (expected_topic, &(topic, raw)) in TOPICS.iter().zip(extra_files.iter()) {
        if topic != *expected_topic {
            return Err(GuideError::new(format!(
                "неверный порядок или имя дополнительного раздела: ожидался '{expected_topic}', получен '{topic}'"
            )));
        }
        parse_section_file(
            topic,
            "extra",
            raw,
            EXTRA_PER_TOPIC,
            &mut cards,
            &mut seen_ids,
            &mut seen_titles,
            &mut seen_commands,
        )?;
    }

    if cards.len() != TOTAL_CARD_COUNT {
        return Err(GuideError::new(format!(
            "ожидалось {TOTAL_CARD_COUNT} карточек, получено {}",
            cards.len()
        )));
    }

    Ok(cards)
}

#[allow(clippy::too_many_arguments)]
fn parse_section_file(
    topic: &str,
    tier: &str,
    raw: &str,
    expected_count: usize,
    cards: &mut Vec<Card>,
    seen_ids: &mut HashMap<String, String>,
    seen_titles: &mut HashMap<String, String>,
    seen_commands: &mut HashMap<String, String>,
) -> Result<(), GuideError> {
    let file_label = format!("{tier}/{topic}.json");
    let items: Vec<RawCard> = parse_json_typed(raw, &file_label)?;
    if items.len() != expected_count {
        return Err(GuideError::new(format!(
            "{file_label}: получено {} карточек, ожидалось {expected_count}",
            items.len()
        )));
    }

    for (index, raw_card) in items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        let card = validate_card(raw_card, topic, &location)?;

        let id_key = collapse_spaces(&card.id);
        if let Some(prev) = seen_ids.insert(id_key, location.clone()) {
            return Err(GuideError::new(format!(
                "{location}: повтор id '{}' (уже был в {prev})",
                card.id
            )));
        }
        let title_key = collapse_spaces(&card.title).to_lowercase();
        if let Some(prev) = seen_titles.insert(title_key, location.clone()) {
            return Err(GuideError::new(format!(
                "{location}: повтор title (уже был в {prev})"
            )));
        }
        let cmd_key = collapse_spaces(&card.command);
        if let Some(prev) = seen_commands.insert(cmd_key, location.clone()) {
            return Err(GuideError::new(format!(
                "{location}: повтор command (уже был в {prev})"
            )));
        }

        cards.push(card);
    }

    Ok(())
}

fn validate_card(raw: RawCard, topic: &str, location: &str) -> Result<Card, GuideError> {
    validate_single_line(&raw.id, "id", location)?;
    validate_single_line(&raw.title, "title", location)?;
    validate_single_line(&raw.command, "command", location)?;
    validate_single_line(&raw.explanation, "explanation", location)?;
    validate_single_line(&raw.expect, "expect", location)?;
    validate_single_line(&raw.requires, "requires", location)?;
    validate_single_line(&raw.source, "source", location)?;

    validate_keywords(&raw.keywords, location)?;
    validate_card_id(&raw.id, topic, location)?;
    validate_source(&raw.source, location)?;
    validate_command(&raw.command, location)?;

    Ok(Card {
        id: raw.id,
        title: raw.title,
        command: raw.command,
        explanation: raw.explanation,
        expect: raw.expect,
        requires: raw.requires,
        keywords: raw.keywords,
        source: raw.source,
    })
}

pub(crate) fn is_single_line(value: &str) -> bool {
    !value.trim().is_empty() && !value.chars().any(char::is_control)
}

pub(crate) fn validate_single_line(
    value: &str,
    field: &str,
    location: &str,
) -> Result<(), GuideError> {
    if !is_single_line(value) {
        return Err(GuideError::new(format!(
            "{location}: поле '{field}' должно быть непустой однострочной строкой"
        )));
    }
    Ok(())
}

pub(crate) fn validate_single_line_max_chars(
    value: &str,
    field: &str,
    max_chars: usize,
    location: &str,
) -> Result<(), GuideError> {
    validate_single_line(value, field, location)?;
    let len = value.chars().count();
    if len > max_chars {
        return Err(GuideError::new(format!(
            "{location}: поле '{field}' длиннее {max_chars} знаков ({len})"
        )));
    }
    Ok(())
}

fn validate_keywords(words: &[String], location: &str) -> Result<(), GuideError> {
    if !(3..=8).contains(&words.len()) {
        return Err(GuideError::new(format!(
            "{location}: в 'keywords' нужно от 3 до 8 фраз, получено {}",
            words.len()
        )));
    }
    let mut seen = HashSet::with_capacity(words.len());
    for word in words {
        validate_single_line(word, "keywords[]", location)?;
        let norm = word.trim().to_lowercase();
        if !seen.insert(norm) {
            return Err(GuideError::new(format!(
                "{location}: повтор поисковой фразы '{word}' в 'keywords'"
            )));
        }
    }
    Ok(())
}

pub(crate) fn validate_card_id(id: &str, topic: &str, location: &str) -> Result<(), GuideError> {
    let Some(rest) = id.strip_prefix(topic).and_then(|s| s.strip_prefix('.')) else {
        return Err(GuideError::new(format!(
            "{location}: id '{id}' должен начинаться с '{topic}.'"
        )));
    };
    validate_slug(rest, "id", id, location)
}

pub(crate) fn validate_slug(
    slug: &str,
    field: &str,
    full_value: &str,
    location: &str,
) -> Result<(), GuideError> {
    let mut bytes = slug.bytes();
    let Some(first) = bytes.next() else {
        return Err(GuideError::new(format!(
            "{location}: пустое имя в {field} '{full_value}'"
        )));
    };
    if !first.is_ascii_lowercase() {
        return Err(GuideError::new(format!(
            "{location}: slug в {field} '{full_value}' должен начинаться со строчной латинской буквы"
        )));
    }
    let mut prev_hyphen = false;
    for b in bytes {
        match b {
            b'a'..=b'z' | b'0'..=b'9' => prev_hyphen = false,
            b'-' if !prev_hyphen => prev_hyphen = true,
            _ => {
                return Err(GuideError::new(format!(
                    "{location}: недопустимый формат {field} '{full_value}'"
                )));
            }
        }
    }
    if prev_hyphen {
        return Err(GuideError::new(format!(
            "{location}: {field} '{full_value}' не может оканчиваться дефисом"
        )));
    }
    Ok(())
}

fn validate_source(source: &str, location: &str) -> Result<(), GuideError> {
    let Some(without_scheme) = source.strip_prefix("https://") else {
        return Err(GuideError::new(format!(
            "{location}: поле 'source' должно начинаться с https://"
        )));
    };
    let Some((authority, path)) = without_scheme.split_once('/') else {
        return Err(GuideError::new(format!(
            "{location}: ссылка 'source' должна вести на конкретную страницу руководства"
        )));
    };
    if authority.is_empty()
        || authority.contains('@')
        || authority.chars().any(char::is_whitespace)
        || path.trim_matches('/').is_empty()
        || path.chars().any(char::is_whitespace)
    {
        return Err(GuideError::new(format!(
            "{location}: некорректная HTTPS-ссылка в поле 'source'"
        )));
    }
    Ok(())
}

fn validate_command(command: &str, location: &str) -> Result<(), GuideError> {
    if command
        .chars()
        .any(|c| matches!(c, ';' | '&' | '|' | '<' | '>' | '$' | '`'))
    {
        return Err(GuideError::new(format!(
            "{location}: поле 'command' содержит запрещённые операторы оболочки"
        )));
    }
    let first_word = command.split_whitespace().next().unwrap_or("");
    if matches!(first_word, "sudo" | "su" | "doas") {
        return Err(GuideError::new(format!(
            "{location}: поле 'command' не должно повышать права ({first_word})"
        )));
    }
    Ok(())
}

fn collapse_spaces(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for (idx, part) in s.split_whitespace().enumerate() {
        if idx > 0 {
            out.push(' ');
        }
        out.push_str(part);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    type SectionList<'a> = Vec<(&'a str, &'a str)>;

    fn replace_base_topic<'a>(
        topic: &'a str,
        replacement: &'a str,
    ) -> (SectionList<'a>, SectionList<'a>) {
        let base = BUNDLED_BASE_FILES
            .iter()
            .map(|&(t, s)| (t, if t == topic { replacement } else { s }))
            .collect();
        let extra = BUNDLED_EXTRA_FILES.to_vec();
        (base, extra)
    }

    #[test]
    fn bundled_cards_pass_full_validation() {
        let cards =
            load_bundled_cards().expect("встроенный каталог из 72 карточек должен пройти проверку");
        assert_eq!(cards.len(), TOTAL_CARD_COUNT);
        assert_eq!(cards[0].id, "files.current-directory");
        assert_eq!(cards[BASE_CARD_COUNT].id, "files.timestamps");
    }

    #[test]
    fn rejects_unknown_field() {
        let broken = BUNDLED_BASE_FILES[0].1.replacen(
            "\"source\":",
            "\"extra_unknown\": \"x\", \"source\":",
            1,
        );
        let (base, extra) = replace_base_topic("files", &broken);
        let err = load_from_sections(&base, &extra).unwrap_err();
        assert!(err.to_string().contains("unknown field"), "{err}");
    }

    #[test]
    fn rejects_duplicate_json_key() {
        let broken =
            BUNDLED_BASE_FILES[0]
                .1
                .replacen("\"title\":", "\"id\": \"files.dup\", \"title\":", 1);
        let (base, extra) = replace_base_topic("files", &broken);
        let err = load_from_sections(&base, &extra).unwrap_err();
        assert!(err.to_string().contains("duplicate field"), "{err}");
    }

    #[test]
    fn rejects_duplicate_card_id() {
        let broken = BUNDLED_BASE_FILES[0].1.replacen(
            "\"files.hidden-files\"",
            "\"files.current-directory\"",
            1,
        );
        let (base, extra) = replace_base_topic("files", &broken);
        let err = load_from_sections(&base, &extra).unwrap_err();
        assert!(err.to_string().contains("повтор id"), "{err}");
    }

    #[test]
    fn rejects_empty_required_field() {
        let broken = BUNDLED_BASE_FILES[0].1.replacen("\"pwd\"", "\"   \"", 1);
        let (base, extra) = replace_base_topic("files", &broken);
        let err = load_from_sections(&base, &extra).unwrap_err();
        assert!(err.to_string().contains("однострочной"), "{err}");
    }

    #[test]
    fn rejects_topic_mismatch_in_id() {
        let broken = BUNDLED_BASE_FILES[0].1.replacen(
            "\"files.current-directory\"",
            "\"text.current-directory\"",
            1,
        );
        let (base, extra) = replace_base_topic("files", &broken);
        let err = load_from_sections(&base, &extra).unwrap_err();
        assert!(
            err.to_string().contains("должен начинаться с 'files.'"),
            "{err}"
        );
    }

    #[test]
    fn rejects_wrong_card_count() {
        let (base, extra) = replace_base_topic("files", "[]");
        let err = load_from_sections(&base, &extra).unwrap_err();
        assert!(err.to_string().contains("получено 0 карточек"), "{err}");
    }

    #[test]
    fn rejects_privileged_or_chained_command() {
        let broken = BUNDLED_BASE_FILES[0]
            .1
            .replacen("\"pwd\"", "\"sudo pwd\"", 1);
        let (base, extra) = replace_base_topic("files", &broken);
        let err = load_from_sections(&base, &extra).unwrap_err();
        assert!(err.to_string().contains("повышать права"), "{err}");

        let chained = BUNDLED_BASE_FILES[0]
            .1
            .replacen("\"pwd\"", "\"pwd && ls\"", 1);
        let (base2, extra2) = replace_base_topic("files", &chained);
        let err2 = load_from_sections(&base2, &extra2).unwrap_err();
        assert!(err2.to_string().contains("запрещённые операторы"), "{err2}");
    }
}
