//! Предвычисленный поисковый индекс по 72 карточкам и ранжирование запросов.

use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};

use crate::catalog::{BASE_CARD_COUNT, Card};
use crate::guard::inspect_intent;
use crate::text::{
    MAX_FUZZY_CHARS, MAX_QUERY_TOKENS, clamp_query, damerau_levenshtein, doc_content_tokens,
    expand_alnum_tokens, extract_command_parts, extract_expect_fields, extract_flags, has_cyrillic,
    is_stopword, normalize, stem_ru, tokenize_normalized,
};

const UTILITY_WEIGHT: f64 = 1.5;
const KEYWORD_WEIGHT: f64 = 1.4;
const TITLE_WEIGHT: f64 = 1.0;
const FLAG_WEIGHT: f64 = 0.95;
const CMD_TOKEN_WEIGHT: f64 = 0.85;
const EXPECT_WEIGHT: f64 = 0.55;
const EXPLANATION_WEIGHT: f64 = 0.45;
const EXPECT_TEXT_WEIGHT: f64 = 0.35;
const EXACT_KEYWORD_BONUS: f64 = 2.5;
const BASE_CARD_BONUS: f64 = 0.25;
const PRIMARY_PLACE_BONUS: f64 = 0.80;

const STEM_FACTOR: f64 = 0.85;
const TYPO1_FACTOR: f64 = 0.65;
const TYPO2_FACTOR: f64 = 0.50;

const MIN_SCORE: f64 = 4.5;
const MIN_COVERAGE: f64 = 0.35;

// В контексте конкретного места 3D-мира (уже суженный набор карточек) допускается
// чуть более мягкий порог для коротких контекстных запросов вроде «что запущено» или «порты».
const PLACE_MIN_SCORE: f64 = 3.2;
const PLACE_MIN_COVERAGE: f64 = 0.32;

// Мягкий относительный порог для 2-й и следующих карточек после уверенного прохождения лидера.
const SECONDARY_RATIO: f64 = 0.55;
const SECONDARY_MIN_SCORE: f64 = 3.0;
const SECONDARY_MIN_COVERAGE: f64 = 0.25;

#[derive(Debug, Clone)]
struct FieldTokens {
    raw: HashSet<String>,
    stems: HashSet<String>,
    raw_fuzzy: Vec<Vec<char>>,
    cyr_stems_fuzzy: Vec<Vec<char>>,
}

impl FieldTokens {
    fn from_raw(raw: HashSet<String>) -> Self {
        let mut stems = HashSet::with_capacity(raw.len());
        let mut raw_fuzzy = Vec::new();
        let mut cyr_stems_fuzzy = Vec::new();

        for tok in &raw {
            let st = stem_ru(tok);
            let chars: Vec<char> = tok.chars().collect();
            if (4..=MAX_FUZZY_CHARS).contains(&chars.len()) {
                raw_fuzzy.push(chars);
            }
            if stems.insert(st.clone()) && has_cyrillic(&st) {
                let st_chars: Vec<char> = st.chars().collect();
                if (4..=MAX_FUZZY_CHARS).contains(&st_chars.len()) {
                    cyr_stems_fuzzy.push(st_chars);
                }
            }
        }

        Self {
            raw,
            stems,
            raw_fuzzy,
            cyr_stems_fuzzy,
        }
    }

    fn match_token(
        &self,
        q_tok: &str,
        q_stem: &str,
        q_chars: &[char],
        q_stem_chars: &[char],
        is_cyr: bool,
        allow_fuzzy: bool,
    ) -> f64 {
        if self.raw.contains(q_tok) {
            return 1.0;
        }
        if self.stems.contains(q_stem) {
            return STEM_FACTOR;
        }
        if !allow_fuzzy {
            return 0.0;
        }
        let q_len = q_chars.len();
        if (4..=MAX_FUZZY_CHARS).contains(&q_len) {
            let max_dist = if q_len >= 8 { 2 } else { 1 };
            let q_first = q_chars[0];
            let mut best = 0.0_f64;

            for cand in &self.raw_fuzzy {
                if q_len.abs_diff(cand.len()) > max_dist {
                    continue;
                }
                if q_len == 4 && q_first != cand[0] {
                    continue;
                }
                let dist = damerau_levenshtein(q_chars, cand, max_dist);
                if dist == 1 {
                    best = best.max(TYPO1_FACTOR);
                    if best >= TYPO1_FACTOR {
                        break;
                    }
                } else if dist == 2 && q_len >= 8 && q_first == cand[0] {
                    best = best.max(TYPO2_FACTOR);
                }
            }

            if best == 0.0 && is_cyr && (4..=MAX_FUZZY_CHARS).contains(&q_stem_chars.len()) {
                let qs_len = q_stem_chars.len();
                let qs_first = q_stem_chars[0];
                for cand_st in &self.cyr_stems_fuzzy {
                    if qs_len.abs_diff(cand_st.len()) > 1 {
                        continue;
                    }
                    let dist = damerau_levenshtein(q_stem_chars, cand_st, 1);
                    if dist == 1 && (qs_len >= 5 || qs_first == cand_st[0]) {
                        return TYPO1_FACTOR * STEM_FACTOR;
                    }
                }
            }

            return best;
        }
        0.0
    }
}

#[derive(Debug, Clone)]
struct IndexedDoc {
    card_index: usize,
    is_base: bool,
    title: FieldTokens,
    keywords: FieldTokens,
    utility: FieldTokens,
    command: FieldTokens,
    expect: FieldTokens,
    explanation: FieldTokens,
    expect_text: FieldTokens,
    flags: HashSet<String>,
    kw_phrases: Vec<String>,
}

/// Предвычисленный поисковый индекс. Строится один раз при загрузке каталога.
#[derive(Debug, Clone)]
pub(crate) struct SearchIndex {
    docs: Vec<IndexedDoc>,
    idf_stem: HashMap<String, f64>,
    idf_flag: HashMap<String, f64>,
    default_idf: f64,
}

impl SearchIndex {
    pub(crate) fn build(cards: &[Card]) -> Self {
        let mut docs = Vec::with_capacity(cards.len());
        let mut df_stem: HashMap<String, usize> = HashMap::new();
        let mut df_flag: HashMap<String, usize> = HashMap::new();

        for (card_index, card) in cards.iter().enumerate() {
            let title_raw: HashSet<String> = doc_content_tokens(&card.title).into_iter().collect();
            let kw_phrases: Vec<String> = card.keywords.iter().map(|k| normalize(k)).collect();
            let mut kw_raw = HashSet::new();
            for kw in &card.keywords {
                for tok in doc_content_tokens(kw) {
                    kw_raw.insert(tok);
                }
            }
            let (util_raw, cmd_raw, flags) = extract_command_parts(&card.command);
            let expect_raw = extract_expect_fields(&card.expect);
            let explanation_raw: HashSet<String> =
                doc_content_tokens(&card.explanation).into_iter().collect();
            let expect_text_raw: HashSet<String> =
                doc_content_tokens(&card.expect).into_iter().collect();

            let title = FieldTokens::from_raw(title_raw);
            let keywords = FieldTokens::from_raw(kw_raw);
            let utility = FieldTokens::from_raw(util_raw);
            let command = FieldTokens::from_raw(cmd_raw);
            let expect = FieldTokens::from_raw(expect_raw);
            let explanation = FieldTokens::from_raw(explanation_raw);
            let expect_text = FieldTokens::from_raw(expect_text_raw);

            let mut doc_stems: HashSet<&str> = HashSet::new();
            for field in [
                &title,
                &keywords,
                &utility,
                &command,
                &expect,
                &explanation,
                &expect_text,
            ] {
                for st in &field.stems {
                    doc_stems.insert(st.as_str());
                }
            }
            for st in doc_stems {
                *df_stem.entry(st.to_string()).or_insert(0) += 1;
            }
            for fl in &flags {
                *df_flag.entry(fl.clone()).or_insert(0) += 1;
            }

            docs.push(IndexedDoc {
                card_index,
                is_base: card_index < BASE_CARD_COUNT,
                title,
                keywords,
                utility,
                command,
                expect,
                explanation,
                expect_text,
                flags,
                kw_phrases,
            });
        }

        let n = docs.len() as f64;
        let default_idf = ((n + 1.0) / 1.0).ln() + 1.0;
        let idf_stem = df_stem
            .into_iter()
            .map(|(st, c)| (st, ((n + 1.0) / (c as f64 + 1.0)).ln() + 1.0))
            .collect();
        let idf_flag = df_flag
            .into_iter()
            .map(|(fl, c)| (fl, ((n + 1.0) / (c as f64 + 1.0)).ln() + 1.0))
            .collect();

        Self {
            docs,
            idf_stem,
            idf_flag,
            default_idf,
        }
    }

    pub(crate) fn search_indices(&self, cards: &[Card], query: &str, limit: usize) -> Vec<usize> {
        self.search_indices_filtered(cards, query, limit, None)
    }

    pub(crate) fn search_indices_filtered(
        &self,
        cards: &[Card],
        query: &str,
        limit: usize,
        place_filter: Option<(&[bool], &[bool])>,
    ) -> Vec<usize> {
        if limit == 0 || self.docs.is_empty() {
            return Vec::new();
        }

        let clamped = clamp_query(query);
        if clamped.is_empty() {
            return Vec::new();
        }

        let q_flags = unique_vec(extract_flags(clamped), MAX_QUERY_TOKENS);
        let q_norm = normalize(clamped);
        let raw_tokens = tokenize_normalized(&q_norm);
        if raw_tokens.is_empty() && q_flags.is_empty() {
            return Vec::new();
        }

        let guard = inspect_intent(&raw_tokens, &q_flags);
        if guard.blocked {
            return Vec::new();
        }

        // Оставляем только значимые токены, исключая стоп-слова и явно отрицаемые
        // действия изменения/слежения («не перезагружать», «без слежения»).
        let filtered: Vec<String> = raw_tokens
            .into_iter()
            .filter(|t| !is_stopword(t) && !guard.negated_tokens.contains(t))
            .collect();
        let q_toks = unique_vec(expand_alnum_tokens(filtered), MAX_QUERY_TOKENS);
        if q_toks.is_empty() && q_flags.is_empty() {
            return Vec::new();
        }

        let mut prepared_tokens = Vec::with_capacity(q_toks.len());
        let mut total_idf = 0.0_f64;

        for tok in q_toks {
            let st = stem_ru(&tok);
            let t_idf = self.idf_stem.get(&st).copied().unwrap_or(self.default_idf);
            let chars: Vec<char> = tok.chars().collect();
            let st_chars: Vec<char> = st.chars().collect();
            let is_cyr = has_cyrillic(&tok);
            total_idf += t_idf;
            prepared_tokens.push((tok, st, chars, st_chars, is_cyr, t_idf));
        }

        let mut prepared_flags = Vec::with_capacity(q_flags.len());
        for fl in q_flags {
            let fl_idf = self.idf_flag.get(&fl).copied().unwrap_or(self.default_idf);
            total_idf += fl_idf * 0.5;
            prepared_flags.push((fl, fl_idf));
        }

        if total_idf <= 0.0 {
            return Vec::new();
        }

        let mut candidates: Vec<(f64, f64, usize)> = Vec::with_capacity(self.docs.len());

        for doc in &self.docs {
            if let Some((allowed_mask, _)) = place_filter
                && !allowed_mask.get(doc.card_index).copied().unwrap_or(false)
            {
                continue;
            }
            let mut score = 0.0_f64;
            let mut matched_idf = 0.0_f64;

            for (q_tok, q_st, q_chars, q_st_chars, is_cyr, t_idf) in &prepared_tokens {
                let mut best_weighted = 0.0_f64;
                let mut best_factor = 0.0_f64;

                let fields = [
                    (&doc.utility, UTILITY_WEIGHT),
                    (&doc.keywords, KEYWORD_WEIGHT),
                    (&doc.title, TITLE_WEIGHT),
                    (&doc.command, CMD_TOKEN_WEIGHT),
                    (&doc.expect, EXPECT_WEIGHT),
                    (&doc.explanation, EXPLANATION_WEIGHT),
                    (&doc.expect_text, EXPECT_TEXT_WEIGHT),
                ];

                for (field, weight) in fields {
                    // Поля идут по убыванию веса: если даже идеальное совпадение не улучшит
                    // ни взвешенный балл, ни долю покрытия, остальные поля можно не проверять.
                    if best_weighted >= weight && best_factor >= STEM_FACTOR {
                        break;
                    }
                    let allow_fuzzy =
                        best_weighted < TYPO1_FACTOR * weight || best_factor < TYPO1_FACTOR;
                    let factor =
                        field.match_token(q_tok, q_st, q_chars, q_st_chars, *is_cyr, allow_fuzzy);
                    if factor > 0.0 {
                        let weighted = factor * weight;
                        if weighted > best_weighted {
                            best_weighted = weighted;
                        }
                        if factor > best_factor {
                            best_factor = factor;
                        }
                    }
                }

                if best_weighted > 0.0 {
                    score += *t_idf * best_weighted;
                    let cov_factor = if best_factor >= STEM_FACTOR {
                        1.0
                    } else {
                        best_factor
                    };
                    matched_idf += *t_idf * cov_factor;
                }
            }

            for (fl, fl_idf) in &prepared_flags {
                if doc.flags.contains(fl) {
                    score += *fl_idf * FLAG_WEIGHT;
                    matched_idf += *fl_idf * 0.5;
                }
            }

            if score > 0.0 {
                if doc.kw_phrases.iter().any(|ph| ph == &q_norm) {
                    score += EXACT_KEYWORD_BONUS;
                }
                if doc.is_base {
                    score += BASE_CARD_BONUS;
                }
                if let Some((_, primary_mask)) = place_filter
                    && primary_mask.get(doc.card_index).copied().unwrap_or(false)
                {
                    score += PRIMARY_PLACE_BONUS;
                }
            }

            let coverage = matched_idf / total_idf;
            if score >= SECONDARY_MIN_SCORE && coverage >= SECONDARY_MIN_COVERAGE {
                candidates.push((score, coverage, doc.card_index));
            }
        }

        if candidates.is_empty() {
            return Vec::new();
        }

        candidates.sort_by(|a, b| {
            let sa = (a.0 * 1_000_000.0).round() as i64;
            let sb = (b.0 * 1_000_000.0).round() as i64;
            Reverse(sa)
                .cmp(&Reverse(sb))
                .then_with(|| cards[a.2].id.cmp(&cards[b.2].id))
        });

        let (min_score, min_coverage) = if place_filter.is_some() {
            (PLACE_MIN_SCORE, PLACE_MIN_COVERAGE)
        } else {
            (MIN_SCORE, MIN_COVERAGE)
        };

        let (top_score, top_cov, _) = candidates[0];
        if top_score < min_score || top_cov < min_coverage {
            return Vec::new();
        }

        let secondary_floor = (top_score * SECONDARY_RATIO).max(SECONDARY_MIN_SCORE);
        let mut out = Vec::with_capacity(limit.min(candidates.len()));
        out.push(candidates[0].2);

        for &(score, coverage, card_index) in candidates.iter().skip(1) {
            if out.len() >= limit {
                break;
            }
            if (score >= min_score && coverage >= min_coverage)
                || (score >= secondary_floor && coverage >= SECONDARY_MIN_COVERAGE)
            {
                out.push(card_index);
            }
        }

        out
    }
}

fn unique_vec(items: Vec<String>, max_len: usize) -> Vec<String> {
    let mut seen = HashSet::with_capacity(items.len().min(max_len));
    let mut out = Vec::with_capacity(items.len().min(max_len));
    for item in items {
        if out.len() >= max_len {
            break;
        }
        if seen.insert(item.clone()) {
            out.push(item);
        }
    }
    out
}
