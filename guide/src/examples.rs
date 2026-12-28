//! Загрузка и проверка 72 учебных примеров вывода (48 базовых + 24 дополнительных).
//! Исходный многострочный вывод сохраняется без потери пробелов и переносов строк.

use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};

use crate::Catalog;
use crate::catalog::{
    BASE_PER_TOPIC, EXTRA_PER_TOPIC, GuideError, TOPICS, TOTAL_CARD_COUNT, parse_json_typed,
    validate_card_id, validate_single_line,
};

/// Обязательная подпись в представлении каждого учебного примера.
pub const TRAINING_EXAMPLE_LABEL: &str = "Учебный пример";

const BUNDLED_BASE_EXAMPLES: [(&str, &str); 8] = [
    (
        "files",
        include_str!("../../content/commands/ru/examples/files.json"),
    ),
    (
        "text",
        include_str!("../../content/commands/ru/examples/text.json"),
    ),
    (
        "storage",
        include_str!("../../content/commands/ru/examples/storage.json"),
    ),
    (
        "processes",
        include_str!("../../content/commands/ru/examples/processes.json"),
    ),
    (
        "system",
        include_str!("../../content/commands/ru/examples/system.json"),
    ),
    (
        "services",
        include_str!("../../content/commands/ru/examples/services.json"),
    ),
    (
        "journal",
        include_str!("../../content/commands/ru/examples/journal.json"),
    ),
    (
        "containers",
        include_str!("../../content/commands/ru/examples/containers.json"),
    ),
];

const BUNDLED_EXTRA_EXAMPLES: [(&str, &str); 8] = [
    (
        "files",
        include_str!("../../content/commands/ru/extra/examples/files.json"),
    ),
    (
        "text",
        include_str!("../../content/commands/ru/extra/examples/text.json"),
    ),
    (
        "storage",
        include_str!("../../content/commands/ru/extra/examples/storage.json"),
    ),
    (
        "processes",
        include_str!("../../content/commands/ru/extra/examples/processes.json"),
    ),
    (
        "system",
        include_str!("../../content/commands/ru/extra/examples/system.json"),
    ),
    (
        "services",
        include_str!("../../content/commands/ru/extra/examples/services.json"),
    ),
    (
        "journal",
        include_str!("../../content/commands/ru/extra/examples/journal.json"),
    ),
    (
        "containers",
        include_str!("../../content/commands/ru/extra/examples/containers.json"),
    ),
];

/// Учебный пример вывода для одной карточки каталога.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct TrainingExample {
    pub label: &'static str,
    pub id: String,
    pub output: String,
    pub read: String,
    pub caution: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawExample {
    id: String,
    output: String,
    read: String,
    caution: String,
}

#[derive(Debug, Clone)]
pub(crate) struct ExamplesStore {
    items: Vec<TrainingExample>,
    by_id: HashMap<String, usize>,
}

impl ExamplesStore {
    pub(crate) fn load_bundled(catalog: &Catalog) -> Result<Self, GuideError> {
        Self::load_from_sections(catalog, &BUNDLED_BASE_EXAMPLES, &BUNDLED_EXTRA_EXAMPLES)
    }

    pub(crate) fn load_from_sections(
        catalog: &Catalog,
        base_files: &[(&str, &str)],
        extra_files: &[(&str, &str)],
    ) -> Result<Self, GuideError> {
        if base_files.len() != TOPICS.len() || extra_files.len() != TOPICS.len() {
            return Err(GuideError::new(
                "ожидалось 8 базовых и 8 дополнительных файлов учебных примеров",
            ));
        }

        let mut items = Vec::with_capacity(TOTAL_CARD_COUNT);
        let mut by_id = HashMap::with_capacity(TOTAL_CARD_COUNT);
        let mut seen = HashSet::with_capacity(TOTAL_CARD_COUNT);

        for (topic_idx, (expected_topic, &(topic, raw))) in
            TOPICS.iter().zip(base_files.iter()).enumerate()
        {
            if topic != *expected_topic {
                return Err(GuideError::new(format!(
                    "неверный раздел базовых примеров: ожидался '{expected_topic}', получен '{topic}'"
                )));
            }
            let offset = topic_idx * BASE_PER_TOPIC;
            let expected_ids: Vec<&str> = catalog.cards()[offset..offset + BASE_PER_TOPIC]
                .iter()
                .map(|c| c.id.as_str())
                .collect();
            parse_example_file(
                catalog,
                topic,
                "examples",
                raw,
                &expected_ids,
                &mut items,
                &mut by_id,
                &mut seen,
            )?;
        }

        let extra_base_offset = TOPICS.len() * BASE_PER_TOPIC;
        for (topic_idx, (expected_topic, &(topic, raw))) in
            TOPICS.iter().zip(extra_files.iter()).enumerate()
        {
            if topic != *expected_topic {
                return Err(GuideError::new(format!(
                    "неверный раздел дополнительных примеров: ожидался '{expected_topic}', получен '{topic}'"
                )));
            }
            let offset = extra_base_offset + topic_idx * EXTRA_PER_TOPIC;
            let expected_ids: Vec<&str> = catalog.cards()[offset..offset + EXTRA_PER_TOPIC]
                .iter()
                .map(|c| c.id.as_str())
                .collect();
            parse_example_file(
                catalog,
                topic,
                "extra/examples",
                raw,
                &expected_ids,
                &mut items,
                &mut by_id,
                &mut seen,
            )?;
        }

        if items.len() != catalog.len() {
            return Err(GuideError::new(format!(
                "число учебных примеров ({}) не совпадает с числом карточек ({})",
                items.len(),
                catalog.len()
            )));
        }

        Ok(Self { items, by_id })
    }

    pub(crate) fn get(&self, card_id: &str) -> Option<&TrainingExample> {
        self.by_id.get(card_id).map(|&idx| &self.items[idx])
    }

    pub(crate) fn all(&self) -> &[TrainingExample] {
        &self.items
    }
}

#[allow(clippy::too_many_arguments)]
fn parse_example_file(
    catalog: &Catalog,
    topic: &str,
    tier: &str,
    raw: &str,
    expected_ids: &[&str],
    items: &mut Vec<TrainingExample>,
    by_id: &mut HashMap<String, usize>,
    seen: &mut HashSet<String>,
) -> Result<(), GuideError> {
    let file_label = format!("{tier}/{topic}.json");
    let raw_items: Vec<RawExample> = parse_json_typed(raw, &file_label)?;
    if raw_items.len() != expected_ids.len() {
        return Err(GuideError::new(format!(
            "{file_label}: получено {} примеров, ожидалось {}",
            raw_items.len(),
            expected_ids.len()
        )));
    }

    for (index, raw_ex) in raw_items.into_iter().enumerate() {
        let location = format!("{file_label} [{}]", index + 1);
        validate_single_line(&raw_ex.id, "id", &location)?;
        validate_card_id(&raw_ex.id, topic, &location)?;
        if catalog.get(&raw_ex.id).is_none() {
            return Err(GuideError::new(format!(
                "{location}: пример ссылается на отсутствующую карточку '{}'",
                raw_ex.id
            )));
        }
        if !seen.insert(raw_ex.id.clone()) {
            return Err(GuideError::new(format!(
                "{location}: повтор учебного примера для '{}'",
                raw_ex.id
            )));
        }
        if raw_ex.id != expected_ids[index] {
            return Err(GuideError::new(format!(
                "{location}: ожидался пример для '{}', получен '{}'",
                expected_ids[index], raw_ex.id
            )));
        }
        validate_multiline_output(&raw_ex.output, &location)?;
        validate_single_line(&raw_ex.read, "read", &location)?;
        validate_single_line(&raw_ex.caution, "caution", &location)?;

        let idx = items.len();
        by_id.insert(raw_ex.id.clone(), idx);
        items.push(TrainingExample {
            label: TRAINING_EXAMPLE_LABEL,
            id: raw_ex.id,
            output: raw_ex.output,
            read: raw_ex.read,
            caution: raw_ex.caution,
        });
    }

    Ok(())
}

fn validate_multiline_output(output: &str, location: &str) -> Result<(), GuideError> {
    if output.trim().is_empty() {
        return Err(GuideError::new(format!(
            "{location}: поле 'output' не может быть пустым"
        )));
    }
    if output.contains('\u{001b}') {
        return Err(GuideError::new(format!(
            "{location}: поле 'output' не должно содержать ANSI-последовательности"
        )));
    }
    if output
        .chars()
        .any(|c| c.is_control() && c != '\n' && c != '\t')
    {
        return Err(GuideError::new(format!(
            "{location}: поле 'output' содержит недопустимые управляющие символы"
        )));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    type SectionList<'a> = Vec<(&'a str, &'a str)>;

    fn replace_base<'a>(
        topic: &'a str,
        replacement: &'a str,
    ) -> (SectionList<'a>, SectionList<'a>) {
        let base = BUNDLED_BASE_EXAMPLES
            .iter()
            .map(|&(t, s)| (t, if t == topic { replacement } else { s }))
            .collect();
        let extra = BUNDLED_EXTRA_EXAMPLES.to_vec();
        (base, extra)
    }

    #[test]
    fn bundled_examples_match_all_72_cards_and_preserve_whitespace() {
        let catalog = Catalog::bundled().unwrap();
        let store = ExamplesStore::load_bundled(&catalog).unwrap();
        assert_eq!(store.all().len(), 72);

        for card in catalog.cards() {
            let ex = store
                .get(&card.id)
                .unwrap_or_else(|| panic!("нет примера для {}", card.id));
            assert_eq!(ex.label, TRAINING_EXAMPLE_LABEL);
            assert_eq!(ex.id, card.id);
        }

        // Проверяем сохранение многострочного вывода и выравнивания пробелами.
        let df_ex = store.get("storage.free-space").unwrap();
        assert!(df_ex.output.contains('\n'));
        assert!(df_ex.output.contains("  "));

        let nl_ex = store.get("text.line-numbers").unwrap();
        assert!(
            nl_ex.output.starts_with(' '),
            "начальные пробелы выравнивания nl должны сохраняться"
        );
    }

    #[test]
    fn rejects_missing_card_id_section_swap_and_duplicate() {
        let catalog = Catalog::bundled().unwrap();

        // Несуществующий ID в каталоге.
        let missing = BUNDLED_BASE_EXAMPLES[0].1.replacen(
            "\"files.current-directory\"",
            "\"files.no-such-card\"",
            1,
        );
        let (b1, e1) = replace_base("files", &missing);
        let err1 = ExamplesStore::load_from_sections(&catalog, &b1, &e1).unwrap_err();
        assert!(
            err1.to_string().contains("отсутствующую карточку"),
            "{err1}"
        );

        // Подмена раздела (пример из text в файле files.json).
        let (b2, e2) = replace_base("files", BUNDLED_BASE_EXAMPLES[1].1);
        let err2 = ExamplesStore::load_from_sections(&catalog, &b2, &e2).unwrap_err();
        assert!(
            err2.to_string().contains("должен начинаться с 'files.'"),
            "{err2}"
        );

        // Дубликат ID внутри раздела.
        let dup = BUNDLED_BASE_EXAMPLES[0].1.replacen(
            "\"files.hidden-files\"",
            "\"files.current-directory\"",
            1,
        );
        let (b3, e3) = replace_base("files", &dup);
        let err3 = ExamplesStore::load_from_sections(&catalog, &b3, &e3).unwrap_err();
        assert!(
            err3.to_string().contains("повтор учебного примера"),
            "{err3}"
        );
    }
}
