//! Текстовая нормализация (ё/е, регистр, пробелы), ограничение длины UTF-8,
//! разбор токенов/флагов/полей вывода, лёгкий русский стеммер и Дамерау–Левенштейн.

use std::collections::HashSet;

/// Максимальное число символов Unicode, обрабатываемых в одном запросе.
pub(crate) const MAX_QUERY_CHARS: usize = 256;

/// Максимальное число уникальных значимых токенов в одном запросе.
pub(crate) const MAX_QUERY_TOKENS: usize = 24;

/// Максимальная длина слова в символах, для которой вычисляется расстояние Дамерау–Левенштейна.
pub(crate) const MAX_FUZZY_CHARS: usize = 32;

const STOPWORDS: &[&str] = &[
    "а",
    "бы",
    "быстро",
    "в",
    "во",
    "вообще",
    "вот",
    "все",
    "всей",
    "всем",
    "всю",
    "вся",
    "вывести",
    "выяснить",
    "глянуть",
    "данный",
    "деле",
    "для",
    "до",
    "его",
    "ее",
    "ей",
    "ему",
    "если",
    "еще",
    "же",
    "за",
    "здесь",
    "и",
    "из",
    "или",
    "им",
    "именно",
    "ими",
    "их",
    "к",
    "как",
    "какая",
    "какие",
    "каким",
    "каких",
    "какого",
    "какое",
    "какой",
    "каком",
    "какую",
    "ко",
    "конкретного",
    "конкретной",
    "конкретный",
    "которая",
    "которые",
    "который",
    "которых",
    "ли",
    "меня",
    "мне",
    "могу",
    "мое",
    "может",
    "можно",
    "мой",
    "моя",
    "мы",
    "на",
    "над",
    "надо",
    "него",
    "нее",
    "ней",
    "нем",
    "ним",
    "ними",
    "них",
    "но",
    "нужно",
    "нужного",
    "нужной",
    "нужную",
    "нужные",
    "нужный",
    "о",
    "об",
    "он",
    "она",
    "они",
    "оно",
    "от",
    "очень",
    "по",
    "под",
    "показать",
    "понять",
    "посмотреть",
    "почитать",
    "при",
    "про",
    "проверить",
    "просто",
    "прочитать",
    "прямо",
    "с",
    "сам",
    "сама",
    "само",
    "самого",
    "самой",
    "самом",
    "свои",
    "свой",
    "сейчас",
    "со",
    "сразу",
    "так",
    "такая",
    "такие",
    "такой",
    "там",
    "только",
    "тут",
    "у",
    "увидеть",
    "уже",
    "узнать",
    "хочу",
    "через",
    "что",
    "чтобы",
    "эта",
    "эти",
    "этим",
    "этих",
    "это",
    "этого",
    "этой",
    "этом",
    "этому",
    "этот",
    "я",
];

const RU_SUFFIXES: &[&str] = &[
    "иями",
    "ями",
    "ами",
    "иях",
    "ях",
    "ах",
    "ов",
    "ев",
    "ей",
    "ий",
    "ый",
    "ой",
    "ая",
    "яя",
    "ое",
    "ее",
    "ые",
    "ие",
    "ого",
    "его",
    "ому",
    "ему",
    "ыми",
    "ими",
    "ую",
    "юю",
    "ом",
    "ем",
    "ам",
    "ям",
    "ться",
    "ется",
    "ются",
    "ится",
    "ятся",
    "али",
    "или",
    "ели",
    "ать",
    "ять",
    "ить",
    "еть",
    "овать",
    "ешь",
    "ишь",
    "ет",
    "ит",
    "ут",
    "ют",
    "ат",
    "ят",
    "ал",
    "ил",
    "ел",
    "ла",
    "ло",
    "ли",
    "ть",
    "сь",
    "ся",
    "ы",
    "и",
    "а",
    "я",
    "о",
    "е",
    "у",
    "ю",
    "ь",
];

/// Ограничивает длину входной строки по границе символов Unicode до обработки.
pub(crate) fn clamp_query(query: &str) -> &str {
    let trimmed = query.trim();
    match trimmed.char_indices().nth(MAX_QUERY_CHARS) {
        Some((byte_idx, _)) => &trimmed[..byte_idx],
        None => trimmed,
    }
}

/// Нормализует строку: нижний регистр, замена `ё -> е`, схлопывание пробелов.
pub(crate) fn normalize(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut pending_space = false;
    for raw_ch in text.chars() {
        if raw_ch.is_whitespace() {
            if !out.is_empty() {
                pending_space = true;
            }
            continue;
        }
        if pending_space {
            out.push(' ');
            pending_space = false;
        }
        for lc in raw_ch.to_lowercase() {
            out.push(if lc == 'ё' { 'е' } else { lc });
        }
    }
    out
}

pub(crate) fn is_token_char(ch: char) -> bool {
    ch.is_ascii_lowercase() || ch.is_ascii_digit() || ('а'..='я').contains(&ch)
}

pub(crate) fn is_cyrillic_char(ch: char) -> bool {
    ('а'..='я').contains(&ch)
}

pub(crate) fn has_cyrillic(token: &str) -> bool {
    token.chars().any(is_cyrillic_char)
}

pub(crate) fn is_stopword(token: &str) -> bool {
    STOPWORDS.binary_search(&token).is_ok()
}

/// Разбивает уже нормализованную строку на буквенно-цифровые токены `[a-zа-я0-9]+`.
pub(crate) fn tokenize_normalized(norm: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut start: Option<usize> = None;
    for (idx, ch) in norm.char_indices() {
        if is_token_char(ch) {
            if start.is_none() {
                start = Some(idx);
            }
        } else if let Some(s) = start.take() {
            tokens.push(norm[s..idx].to_string());
        }
    }
    if let Some(s) = start {
        tokens.push(norm[s..].to_string());
    }
    tokens
}

pub(crate) fn tokenize(text: &str) -> Vec<String> {
    let norm = normalize(text);
    tokenize_normalized(&norm)
}

/// Возвращает содержательные токены документа (для заголовка и ключевых фраз).
pub(crate) fn doc_content_tokens(text: &str) -> Vec<String> {
    let tokens = tokenize(text);
    let filtered: Vec<String> = tokens.iter().filter(|t| !is_stopword(t)).cloned().collect();
    let base = if filtered.is_empty() {
        tokens
    } else {
        filtered
    };
    expand_alnum_tokens(base)
}

/// Добавляет буквенный префикс для буквенно-цифровых склеек вроде `arm64` -> `arm`, `aarch64` -> `aarch`.
pub(crate) fn expand_alnum_tokens(tokens: Vec<String>) -> Vec<String> {
    let mut out = Vec::with_capacity(tokens.len());
    for tok in tokens {
        let extra = split_alpha_prefix(&tok);
        out.push(tok);
        if let Some(prefix) = extra {
            out.push(prefix);
        }
    }
    out
}

fn split_alpha_prefix(tok: &str) -> Option<String> {
    if !tok.is_ascii() {
        return None;
    }
    let bytes = tok.as_bytes();
    let alpha_len = bytes.iter().take_while(|b| b.is_ascii_lowercase()).count();
    if alpha_len >= 3
        && alpha_len < bytes.len()
        && bytes[alpha_len..].iter().all(u8::is_ascii_digit)
    {
        return Some(tok[..alpha_len].to_string());
    }
    None
}

/// Лёгкий суффиксный стеммер русских окончаний (оставляет корень длиной не менее 3 символов).
/// Сначала при необходимости снимает возвратный постфикс `-ся`/`-сь`, затем одно окончание.
pub(crate) fn stem_ru(token: &str) -> String {
    // Орфографическое двоечтение заимствования «кэш» / «кеш» (3 символа, ниже порога fuzzy).
    let canonical = if let Some(rest) = token.strip_prefix("кэш") {
        format!("кеш{rest}")
    } else {
        token.to_string()
    };
    let token = canonical.as_str();
    let char_len = token.chars().count();
    if char_len < 4 || !has_cyrillic(token) {
        return canonical;
    }
    let base = if let Some(stripped) = token
        .strip_suffix("ся")
        .or_else(|| token.strip_suffix("сь"))
        && stripped.chars().count() >= 4
    {
        stripped
    } else {
        token
    };
    for &suffix in &["ает", "яет", "ают", "яют"] {
        if let Some(prefix) = base.strip_suffix(suffix)
            && prefix.chars().count() >= 4
        {
            return normalize_participle_stem(prefix);
        }
    }
    for &suffix in RU_SUFFIXES {
        if let Some(prefix) = base.strip_suffix(suffix)
            && prefix.chars().count() >= 3
        {
            return normalize_participle_stem(prefix);
        }
    }
    normalize_participle_stem(base)
}

/// Убирает удвоение «нн» в основе полных страдательных причастий
/// («запущенные» -> «запущен», «остановленные» -> «остановлен», «отключенные» -> «отключен»),
/// чтобы они совпадали с краткими формами («запущено», «остановлен», «отключена»).
fn normalize_participle_stem(stem: &str) -> String {
    if let Some(single_n) = stem.strip_suffix("нн")
        && single_n.chars().count() >= 4
    {
        return format!("{single_n}н");
    }
    stem.to_string()
}

/// Ограниченное расстояние Дамерау–Левенштейна по срезам символов без аллокаций в куче.
/// Использует только три строки фиксированной длины на стеке.
/// Возвращает `limit + 1`, если расстояние превышает `limit` или длина выходит за `MAX_FUZZY_CHARS`.
pub(crate) fn damerau_levenshtein(a: &[char], b: &[char], limit: usize) -> usize {
    if a == b {
        return 0;
    }
    let la = a.len();
    let lb = b.len();
    if la == 0 || lb == 0 || la > MAX_FUZZY_CHARS || lb > MAX_FUZZY_CHARS || la.abs_diff(lb) > limit
    {
        return limit + 1;
    }

    let mut prev2 = [0u8; MAX_FUZZY_CHARS + 1];
    let mut prev1 = [0u8; MAX_FUZZY_CHARS + 1];
    let mut curr = [0u8; MAX_FUZZY_CHARS + 1];

    for (j, cell) in prev1.iter_mut().enumerate().take(lb + 1) {
        *cell = j as u8;
    }

    let limit_u8 = limit as u8;
    for i in 1..=la {
        curr[0] = i as u8;
        let mut row_min = curr[0];
        let ai = a[i - 1];
        for j in 1..=lb {
            let cost = u8::from(ai != b[j - 1]);
            let mut val = (prev1[j] + 1).min(curr[j - 1] + 1).min(prev1[j - 1] + cost);
            if i > 1 && j > 1 && ai == b[j - 2] && a[i - 2] == b[j - 1] {
                val = val.min(prev2[j - 2] + 1);
            }
            curr[j] = val;
            if val < row_min {
                row_min = val;
            }
        }
        if row_min > limit_u8 {
            return limit + 1;
        }
        prev2[..=lb].copy_from_slice(&prev1[..=lb]);
        prev1[..=lb].copy_from_slice(&curr[..=lb]);
    }

    prev1[lb] as usize
}

/// Извлекает явные флаги командной строки (`-i`, `-h`, `--since`, `--disk-usage` и т.п.)
/// из исходного текста команды или запроса.
pub(crate) fn extract_flags(text: &str) -> Vec<String> {
    let mut flags = Vec::new();
    for raw_part in text.split_whitespace() {
        let part = raw_part.trim_matches(|c: char| {
            matches!(
                c,
                ',' | ';' | '(' | ')' | '[' | ']' | '"' | '\'' | '?' | '!'
            )
        });
        if part.len() < 2 || !part.starts_with('-') {
            continue;
        }
        if let Some(long) = part.strip_prefix("--") {
            let name = long.split('=').next().unwrap_or("");
            if name.len() >= 2 && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
                let lower = name.to_ascii_lowercase();
                if lower != "no-pager" {
                    flags.push(format!("--{lower}"));
                }
            }
        } else if let Some(short) = part.strip_prefix('-') {
            if short.len() <= 4 && short.bytes().all(|b| b.is_ascii_alphabetic()) {
                for b in short.bytes() {
                    let ch = (b as char).to_ascii_lowercase();
                    flags.push(format!("-{ch}"));
                }
            } else if short == "1" {
                flags.push("-1".to_string());
            }
        }
    }
    flags
}

/// Извлекает имя утилиты (и подкоманду для `docker`/`systemctl`), значимые токены параметров
/// и явные флаги из поля `command` карточки.
pub(crate) fn extract_command_parts(
    command: &str,
) -> (HashSet<String>, HashSet<String>, HashSet<String>) {
    let raw_parts: Vec<&str> = command.split_whitespace().collect();
    let mut utility_tokens = HashSet::new();
    let mut other_tokens = HashSet::new();
    let flag_tokens: HashSet<String> = extract_flags(command).into_iter().collect();

    if raw_parts.is_empty() {
        return (utility_tokens, other_tokens, flag_tokens);
    }

    for tok in tokenize(raw_parts[0]) {
        utility_tokens.insert(tok);
    }

    if matches!(raw_parts[0], "docker" | "systemctl") {
        for &part in &raw_parts[1..] {
            if !part.starts_with('-')
                && !part.starts_with('.')
                && !part.contains('.')
                && !part.contains('/')
            {
                for tok in tokenize(part) {
                    utility_tokens.insert(tok);
                }
                break;
            }
        }
    }

    for &part in &raw_parts[1..] {
        if part.starts_with("./")
            || matches!(
                part,
                "1234" | "20" | "50" | "100" | "'timeout'" | "demo-web"
            )
        {
            continue;
        }
        if part == "demo.service" {
            // Сохраняем суффикс `service` (не вымышленное имя `demo`), чтобы запросы
            // с именем юнита вида `billing.service` связывались с карточками служб.
            other_tokens.insert("service".to_string());
            continue;
        }
        if part.starts_with("--")
            || part.contains('=')
            || part.contains(',')
            || part.starts_with("/etc/")
        {
            for tok in tokenize(part) {
                if tok.len() >= 2 && !matches!(tok.as_str(), "no" | "pager" | "demo" | "etc") {
                    other_tokens.insert(tok);
                }
            }
        } else if !part.starts_with('-')
            && part.len() >= 3
            && !part.bytes().all(|b| b.is_ascii_digit())
        {
            for tok in tokenize(part) {
                if tok.len() >= 3 && !matches!(tok.as_str(), "demo" | "web" | "ago" | "hour") {
                    other_tokens.insert(tok);
                }
            }
        }
    }

    for u in &utility_tokens {
        other_tokens.remove(u);
    }

    (utility_tokens, other_tokens, flag_tokens)
}

/// Извлекает латинские имена столбцов, полей и статусов вывода из поля `expect` карточки.
pub(crate) fn extract_expect_fields(expect: &str) -> HashSet<String> {
    let mut fields = HashSet::new();
    for raw in expect.split(|c: char| {
        c.is_whitespace() || matches!(c, ',' | ';' | '(' | ')' | '[' | ']' | ':' | '"' | '\'')
    }) {
        let word = raw.trim_matches(|c: char| matches!(c, '.' | '!' | '?' | '%' | '+' | '-'));
        if word.len() < 2 {
            continue;
        }
        // Отсекаем пути, файлы-примеры, IP/версии с точками и вымышленные имена объектов.
        if word.contains('/')
            || word.contains('.')
            || word.contains('=')
            || word.to_ascii_lowercase().contains("demo")
        {
            continue;
        }
        // Интересуют только латинские идентификаторы полей и статусов вывода.
        if !word.is_ascii() || !word.bytes().any(|b| b.is_ascii_alphabetic()) {
            continue;
        }
        // Пропускаем примеры размеров вроде 128M, 4K, 312M и номера с префиксом v.
        if word.bytes().next().is_some_and(|b| b.is_ascii_digit()) {
            continue;
        }

        let lower = word.to_ascii_lowercase();
        let parts = expand_alnum_tokens(tokenize_normalized(&lower));
        for tok in parts {
            if tok.len() < 2 || tok.bytes().all(|b| b.is_ascii_digit()) {
                continue;
            }
            if is_expect_noise(&tok) {
                continue;
            }
            fields.insert(tok);
        }
    }
    fields
}

fn is_expect_noise(tok: &str) -> bool {
    matches!(
        tok,
        "in" | "the"
            | "up"
            | "on"
            | "no"
            | "or"
            | "of"
            | "to"
            | "is"
            | "yes"
            | "take"
            | "days"
            | "day"
            | "user"
            | "file"
            | "line"
            | "byte"
            | "differ"
            | "entries"
            | "listed"
            | "archived"
            | "and"
            | "journals"
            | "system"
            | "ubuntu"
            | "lts"
            | "linux"
            | "docker"
            | "compose"
            | "version"
            | "systemd"
            | "bash"
            | "sshd"
            | "sda"
            | "nvme0n1"
            | "unicode"
            | "text"
            | "gzip"
            | "compressed"
            | "data"
            | "bit"
            | "loop"
            | "snap"
            | "generic"
            | "clock"
            | "local"
            | "universal"
            | "zone"
            | "etc"
            | "ep"
            | "poll"
            | "sl"
            | "kib"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stopwords_table_is_sorted() {
        for pair in STOPWORDS.windows(2) {
            assert!(
                pair[0] < pair[1],
                "STOPWORDS не отсортирован: {} >= {}",
                pair[0],
                pair[1]
            );
        }
    }

    #[test]
    fn normalize_handles_yo_case_and_spaces() {
        assert_eq!(normalize("  Ёж   И   ЁЛКА\t\n "), "еж и елка");
    }

    #[test]
    fn clamp_query_never_panics_on_multibyte_utf8() {
        let long = "проверка ".repeat(100);
        let clamped = clamp_query(&long);
        assert_eq!(clamped.chars().count(), MAX_QUERY_CHARS);
    }

    #[test]
    fn damerau_handles_transposition_and_limit() {
        let a: Vec<char> = "архиетктура".chars().collect();
        let b: Vec<char> = "архитектура".chars().collect();
        assert_eq!(damerau_levenshtein(&a, &b, 2), 1);

        let c: Vec<char> = "совсемдругое".chars().collect();
        assert_eq!(damerau_levenshtein(&a, &c, 2), 3);
    }

    #[test]
    fn extracts_expect_column_names() {
        let fields = extract_expect_fields(
            "Таблица со столбцами Size, Used, Avail, Use% и Mounted on. Пример /home/demo.",
        );
        assert!(fields.contains("avail"));
        assert!(fields.contains("use"));
        assert!(fields.contains("size"));
        assert!(!fields.contains("demo"));
        assert!(!fields.contains("home"));

        let arch = extract_expect_fields("x86_64 (64-битный x86) или aarch64 (64-битный ARM).");
        assert!(arch.contains("x86"));
        assert!(arch.contains("aarch64"));
        assert!(arch.contains("aarch"));
        assert!(arch.contains("arm"));
    }

    #[test]
    fn extracts_cli_flags_without_false_hyphens() {
        let flags = extract_flags("df -hT --exclude-type=tmpfs os-release");
        assert!(flags.contains(&"-h".to_string()));
        assert!(flags.contains(&"-t".to_string()));
        assert!(flags.contains(&"--exclude-type".to_string()));
        assert!(!flags.iter().any(|f| f.contains("release")));
    }

    #[test]
    fn stem_ru_handles_reflexive_verbs() {
        assert_eq!(stem_ru("перезагружался"), stem_ru("перезагружали"));
        assert_eq!(stem_ru("остановился"), stem_ru("остановились"));
        assert_eq!(stem_ru("запускается"), stem_ru("запуск"));
        assert_eq!(stem_ru("перезапускается"), stem_ru("перезапуск"));
        assert_eq!(stem_ru("запущенные"), stem_ru("запущено"));
        assert_eq!(stem_ru("остановленные"), stem_ru("остановлен"));
        assert_eq!(stem_ru("отключенные"), stem_ru("отключена"));
    }
}
