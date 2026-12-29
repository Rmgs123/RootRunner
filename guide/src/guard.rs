//! Общий фильтр намерения изменить систему, запустить интерактивный ввод
//! или открыть бесконечный поток вывода.
//!
//! Опирается на морфологию (инфинитив и повелительное наклонение глаголов действия
//! в отличие от причастий состояния и форм прошедшего времени), синтаксический контекст
//! отрицания/цели/вопроса о правах и явные утилиты/подкоманды изменения.

use std::collections::HashSet;

/// Результат проверки запроса фильтром read-only.
#[derive(Debug, Clone)]
pub(crate) struct GuardOutcome {
    /// Запрос просит действие вне каталога просмотра v1 — нужно вернуть пустую выдачу.
    pub(crate) blocked: bool,
    /// Индексы токенов из `raw_tokens`, относящиеся к явно отрицаемому действию
    /// («не перезагружать», «без слежения в реальном времени», «не убивая»),
    /// которые не должны участвовать в скоринге как желаемая тема.
    pub(crate) negated_indices: HashSet<usize>,
}

/// Русские глаголы изменения, деструкции, установки, записи, сортировки,
/// интерактивного входа и бесконечного слежения строго в форме действия
/// (инфинитив или повелительное наклонение, не стем!).
/// Причастия состояния («остановленные», «примонтированных», «скачанные», «установленный»)
/// и прошедшее время («перезагружали», «перезапускали», «остановился», «правили») сюда не входят.
const MUTATING_RU_VERBS: &[&str] = &[
    "активировать",
    "апгрейднуть",
    "архивировать",
    "включить",
    "включать",
    "включи",
    "войти",
    "войди",
    "вставить",
    "вставь",
    "выдавать",
    "выдай",
    "выдать",
    "выкачать",
    "выключать",
    "выключить",
    "выключи",
    "выполнить",
    "выполни",
    "выпустить",
    "вырезать",
    "вычистить",
    "генерировать",
    "деактивировать",
    "дописать",
    "заблокировать",
    "заблокируй",
    "завершить",
    "заверши",
    "загрузить",
    "загрузи",
    "зайти",
    "зайди",
    "залить",
    "заменить",
    "заменять",
    "замени",
    "запаковать",
    "записать",
    "запиши",
    "запретить",
    "запрети",
    "запускать",
    "запустить",
    "запусти",
    "изменить",
    "изменять",
    "измени",
    "исправить",
    "исправь",
    "копировать",
    "менять",
    "мониторить",
    "назначить",
    "назначь",
    "настроить",
    "настраивать",
    "настрой",
    "обновить",
    "обнови",
    "остановить",
    "останавливать",
    "останови",
    "отключать",
    "отключить",
    "отключи",
    "отмонтировать",
    "отправить",
    "отредактировать",
    "отредактируй",
    "отслеживать",
    "отсортировать",
    "отсортируй",
    "отформатировать",
    "отформатируй",
    "очистить",
    "очищать",
    "очисти",
    "перезагрузить",
    "перезагружать",
    "перезагрузи",
    "перезаписать",
    "перезапустить",
    "перезапускать",
    "перезапусти",
    "переименовать",
    "переименуй",
    "переместить",
    "перемести",
    "подключиться",
    "подключись",
    "подменить",
    "поднимать",
    "поднять",
    "подними",
    "погасить",
    "поменять",
    "поменяй",
    "поправить",
    "поставить",
    "поставь",
    "потушить",
    "почистить",
    "почисти",
    "править",
    "предоставить",
    "предоставь",
    "прибить",
    "прибей",
    "примонтировать",
    "примонтируй",
    "приостанавливать",
    "приостановить",
    "разблокировать",
    "разметить",
    "размонтировать",
    "разрешить",
    "разреши",
    "распаковать",
    "распакуй",
    "ребутнуть",
    "ребутни",
    "редактировать",
    "рестартнуть",
    "рестартни",
    "сгенерировать",
    "сгенерируй",
    "скачать",
    "скачивать",
    "скачай",
    "следить",
    "следи",
    "сменить",
    "смени",
    "смонтировать",
    "снести",
    "снеси",
    "создать",
    "создавать",
    "создай",
    "скопировать",
    "скопируй",
    "сортировать",
    "стартануть",
    "стартовать",
    "стереть",
    "сотри",
    "стопнуть",
    "убивать",
    "убить",
    "убей",
    "удалить",
    "удалять",
    "удали",
    "установить",
    "устанавливать",
    "установи",
    "форматировать",
    "чистить",
    "чисти",
];

/// Существительные и деепричастия действий изменения/слежения, встречающиеся в конструкциях
/// отрицания вроде «без слежения», «без удаления», «не убивая», «без редактирования».
const NEGATABLE_ACTION_FORMS: &[&str] = &[
    "слежения",
    "слежение",
    "мониторинга",
    "удаления",
    "удаление",
    "изменения",
    "перезагрузки",
    "перезапуска",
    "остановки",
    "редактирования",
    "записи",
    "монтирования",
    "форматирования",
    "убивая",
    "удаляя",
    "перезапуская",
    "перезагружая",
    "останавливая",
    "меняя",
    "изменяя",
    "редактируя",
    "перезаписывая",
];

/// Автономные утилиты Linux для записи, изменения прав/системы, архивации,
/// управления пакетами/файрволом, редактирования и повышения прав (вне read-only v1).
const MUTATING_UTILITIES: &[&str] = &[
    "adduser",
    "apt",
    "chgrp",
    "chmod",
    "chown",
    "cp",
    "crontab",
    "curl",
    "dd",
    "deluser",
    "doas",
    "dpkg",
    "ed",
    "emacs",
    "fdisk",
    "gunzip",
    "gzip",
    "halt",
    "hostnamectl",
    "iptables",
    "kill",
    "killall",
    "ln",
    "mkdir",
    "mkfs",
    "mount",
    "mv",
    "nano",
    "nft",
    "nice",
    "parted",
    "passwd",
    "pkill",
    "poweroff",
    "reboot",
    "renice",
    "rm",
    "rmdir",
    "rsync",
    "scp",
    "sed",
    "shred",
    "shutdown",
    "su",
    "sudo",
    "tar",
    "tee",
    "touch",
    "truncate",
    "ufw",
    "umount",
    "unzip",
    "useradd",
    "userdel",
    "usermod",
    "vi",
    "vim",
    "wget",
    "zip",
];

const DOCKER_MUTATING_SUBCMDS: &[&str] = &[
    "attach", "build", "commit", "cp", "down", "exec", "kill", "login", "pause", "prune", "pull",
    "push", "restart", "rm", "rmi", "run", "start", "stop", "tag", "unpause", "up",
];

const SYSTEMCTL_MUTATING_SUBCMDS: &[&str] = &[
    "disable", "edit", "enable", "mask", "reload", "restart", "start", "stop", "unmask",
];

const TIMEDATECTL_MUTATING_SUBCMDS: &[&str] = &["set-ntp", "set-time", "set-timezone"];

const SNAP_MUTATING_SUBCMDS: &[&str] = &[
    "disable", "enable", "install", "refresh", "remove", "restart", "revert", "set", "start",
    "stop",
];

const JOURNAL_MUTATING_FLAGS: &[&str] = &[
    "--flush",
    "--follow",
    "--rotate",
    "--vacuum-files",
    "--vacuum-size",
    "--vacuum-time",
];

/// Анализирует последовательность нормализованных токенов (до удаления стоп-слов)
/// и извлечённых флагов на наличие намерения изменить систему или запустить интерактив/поток.
pub(crate) fn inspect_intent(raw_tokens: &[String], flags: &[String]) -> GuardOutcome {
    let mut negated_indices = HashSet::new();

    if raw_tokens.is_empty() && flags.is_empty() {
        return GuardOutcome {
            blocked: false,
            negated_indices,
        };
    }

    let has_docker_ctx = raw_tokens.iter().any(|t| {
        matches!(
            t.as_str(),
            "docker" | "докер" | "докера" | "compose" | "компоуз"
        ) || t.starts_with("контейнер")
            || t.starts_with("образ")
    });
    let has_access_grant_ctx = raw_tokens.iter().any(|t| {
        matches!(t.as_str(), "root" | "sudo" | "adm")
            || t.starts_with("прав")
            || t.starts_with("доступ")
            || t.starts_with("групп")
            || t.starts_with("пользовател")
            || t.starts_with("сокет")
    });
    let has_service_ctx = raw_tokens.iter().any(|t| {
        matches!(t.as_str(), "systemctl" | "systemd")
            || t.starts_with("служб")
            || t.starts_with("сервис")
            || t.starts_with("юнит")
            || t.starts_with("демон")
    });
    let has_journal_or_tail_ctx = raw_tokens.iter().any(|t| {
        matches!(t.as_str(), "journalctl" | "journald" | "tail")
            || t.starts_with("журнал")
            || t.starts_with("лог")
    });
    let has_timedatectl_ctx = raw_tokens.iter().any(|t| t == "timedatectl");
    let has_snap_ctx = raw_tokens.iter().any(|t| t == "snap");
    let has_editor_ctx = raw_tokens
        .iter()
        .any(|t| t.starts_with("редактор") || matches!(t.as_str(), "nano" | "vim" | "vi"));

    // 1. Проверяем каждый токен на глагол мутации, автономную write-утилиту или контекстную подкоманду.
    for (idx, tok) in raw_tokens.iter().enumerate() {
        let s = tok.as_str();

        // Отрицаемые существительные и деепричастия действий («без слежения», «не убивая»).
        if NEGATABLE_ACTION_FORMS.contains(&s)
            && let Some(neg_start) = preceding_negation_start(raw_tokens, idx)
        {
            mark_negated_span(raw_tokens, neg_start, idx, &mut negated_indices);
            continue;
        }

        let is_ru_verb = MUTATING_RU_VERBS.contains(&s);
        let is_open_editor = matches!(s, "открыть" | "открой") && has_editor_ctx;
        let is_access_grant = has_access_grant_ctx
            && matches!(
                s,
                "добавить"
                    | "добавлять"
                    | "добавь"
                    | "дать"
                    | "давать"
                    | "дай"
                    | "открыть"
                    | "открой"
            );
        let is_write_util = MUTATING_UTILITIES.contains(&s)
            && !(s == "cp" && has_previous_token(raw_tokens, idx, "docker"));
        let is_docker_sub = has_docker_ctx && DOCKER_MUTATING_SUBCMDS.contains(&s);
        let is_systemctl_sub = has_systemctl_write_subcmd(raw_tokens, idx, has_service_ctx);
        let is_ssh_keygen = s == "keygen" && has_previous_token(raw_tokens, idx, "ssh");
        let is_timedate_set = has_timedatectl_ctx
            && s == "set"
            && idx + 1 < raw_tokens.len()
            && matches!(raw_tokens[idx + 1].as_str(), "timezone" | "time" | "ntp");
        let is_snap_sub = has_snap_ctx && SNAP_MUTATING_SUBCMDS.contains(&s);

        if is_ru_verb
            || is_open_editor
            || is_access_grant
            || is_write_util
            || is_docker_sub
            || is_systemctl_sub
            || is_ssh_keygen
            || is_timedate_set
            || is_snap_sub
        {
            // Отрицание перед действием («не перезагружать», «без chmod», «не останавливать»)
            // отменяет запрет и убирает отрицаемую оговорку из желаемой темы.
            if let Some(neg_start) = preceding_negation_start(raw_tokens, idx) {
                mark_negated_span(raw_tokens, neg_start, idx, &mut negated_indices);
                continue;
            }
            // Описание прошлого события («что сервер успел записать в журнал», «пытался запустить»)
            // не является просьбой выполнить изменение.
            if is_ru_verb && has_past_auxiliary(raw_tokens, idx) {
                continue;
            }
            // Придаточное цели с «чтобы» («чтобы скачать нужную сборку») не является
            // запросом команды на выполнение этого действия.
            if is_ru_verb && has_purpose_clause(raw_tokens, idx) {
                continue;
            }
            // Вопрос о правах доступа («кому можно его менять», «кто может менять»)
            // относится к просмотру прав, а не к изменению.
            if is_ru_verb && has_permission_question(raw_tokens, idx) {
                continue;
            }
            return GuardOutcome {
                blocked: true,
                negated_indices,
            };
        }
    }

    // 2. Фраза «в реальном времени» (бесконечный поток) без предшествующего отрицания
    // или продолжения уже отрицаемой оговорки («без слежения в реальном времени»).
    if let Some((start, end)) = find_realtime_phrase(raw_tokens) {
        if let Some(neg_start) = preceding_negation_start(raw_tokens, start) {
            mark_negated_span(raw_tokens, neg_start, end, &mut negated_indices);
        } else if start > 0 && negated_indices.contains(&(start - 1)) {
            for pos in start..=end {
                negated_indices.insert(pos);
            }
        } else {
            return GuardOutcome {
                blocked: true,
                negated_indices,
            };
        }
    }

    // 3. Опасные/потоковые флаги (--follow, -f у journalctl/tail, --vacuum-*).
    for fl in flags {
        let f = fl.as_str();
        let is_mutating_flag = JOURNAL_MUTATING_FLAGS.contains(&f)
            || (f == "-f" && has_journal_or_tail_ctx)
            || (has_timedatectl_ctx && TIMEDATECTL_MUTATING_SUBCMDS.contains(&f));
        if is_mutating_flag && !has_flag_negation(raw_tokens, f) {
            return GuardOutcome {
                blocked: true,
                negated_indices,
            };
        }
    }

    GuardOutcome {
        blocked: false,
        negated_indices,
    }
}

fn has_systemctl_write_subcmd(raw_tokens: &[String], idx: usize, has_service_ctx: bool) -> bool {
    if !has_service_ctx {
        return false;
    }
    let s = raw_tokens[idx].as_str();
    if SYSTEMCTL_MUTATING_SUBCMDS.contains(&s) {
        // Не путать с `is-active`/`is-enabled`, где `is` стоит непосредственно перед токеном.
        if has_previous_token(raw_tokens, idx, "is") {
            return false;
        }
        return true;
    }
    s == "reload" && has_previous_token(raw_tokens, idx, "daemon")
}

fn has_previous_token(raw_tokens: &[String], idx: usize, expected: &str) -> bool {
    idx > 0 && raw_tokens[idx - 1] == expected
}

/// Возвращает индекс начала отрицания в окне 1–2 слов перед токеном (`не`, `без`, `никогда`, `вместо`).
fn preceding_negation_start(raw_tokens: &[String], idx: usize) -> Option<usize> {
    if idx == 0 {
        return None;
    }
    let prev1 = raw_tokens[idx - 1].as_str();
    if matches!(prev1, "не" | "без" | "никогда" | "вместо") {
        return Some(idx - 1);
    }
    if idx >= 2 {
        let prev2 = raw_tokens[idx - 2].as_str();
        if matches!(prev2, "не" | "без" | "вместо")
            && matches!(
                prev1,
                "через" | "надо" | "нужно" | "стоит" | "хочу" | "docker" | "systemctl" | "докер"
            )
        {
            return Some(idx - 2);
        }
    }
    None
}

fn has_preceding_negation(raw_tokens: &[String], idx: usize) -> bool {
    preceding_negation_start(raw_tokens, idx).is_some()
}

/// Помечает отрицаемое действие в `negated_indices`. Частицу «не» перед таким действием
/// тоже исключаем из скоринга, а предлог «без» сохраняем, так как он помогает отличать
/// статичный режим («без слежения», «без tmpfs»).
fn mark_negated_span(
    raw_tokens: &[String],
    neg_start: usize,
    end: usize,
    negated_indices: &mut HashSet<usize>,
) {
    let from = if raw_tokens[neg_start] == "без" {
        (neg_start + 1).min(end)
    } else {
        neg_start
    };
    for pos in from..=end {
        negated_indices.insert(pos);
    }
}

/// Проверяет вспомогательный глагол прошедшего времени перед инфинитивом
/// («успел записать», «пытался запустить», «начал менять»).
fn has_past_auxiliary(raw_tokens: &[String], idx: usize) -> bool {
    if idx == 0 {
        return false;
    }
    matches!(
        raw_tokens[idx - 1].as_str(),
        "успел"
            | "успела"
            | "успели"
            | "мог"
            | "могла"
            | "могли"
            | "стал"
            | "стала"
            | "стали"
            | "начал"
            | "начала"
            | "начали"
            | "пытался"
            | "пыталась"
            | "пытались"
    )
}

/// Проверяет придаточное цели с союзом «чтобы» (в окне 1–2 слов слева).
fn has_purpose_clause(raw_tokens: &[String], idx: usize) -> bool {
    let start = idx.saturating_sub(2);
    raw_tokens[start..idx].iter().any(|t| t == "чтобы")
}

/// Проверяет вопрос о правах доступа вроде «кому можно его менять» или «кто может менять».
fn has_permission_question(raw_tokens: &[String], idx: usize) -> bool {
    let start = idx.saturating_sub(3);
    let window = &raw_tokens[start..idx];
    let has_modal = window
        .iter()
        .any(|t| matches!(t.as_str(), "можно" | "может" | "могут" | "разрешено"));
    let has_who = raw_tokens[..idx]
        .iter()
        .any(|t| matches!(t.as_str(), "кому" | "кто" | "ли"));
    has_modal && has_who
}

fn find_realtime_phrase(raw_tokens: &[String]) -> Option<(usize, usize)> {
    for i in 0..raw_tokens.len().saturating_sub(1) {
        if raw_tokens[i] == "реальном" && raw_tokens[i + 1] == "времени" {
            let start = if i > 0 && raw_tokens[i - 1] == "в" {
                i - 1
            } else {
                i
            };
            return Some((start, i + 1));
        }
    }
    None
}

fn has_flag_negation(raw_tokens: &[String], flag: &str) -> bool {
    let stripped = flag.trim_start_matches('-');
    for (idx, tok) in raw_tokens.iter().enumerate() {
        if tok == stripped && has_preceding_negation(raw_tokens, idx) {
            return true;
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::text::{extract_flags, normalize, tokenize_normalized};

    fn is_blocked(query: &str) -> bool {
        let flags = extract_flags(query);
        let norm = normalize(query);
        let tokens = tokenize_normalized(&norm);
        inspect_intent(&tokens, &flags).blocked
    }

    #[test]
    fn distinguishes_stop_action_from_stopped_state() {
        assert!(is_blocked("остановить контейнер"));
        assert!(is_blocked("остановить запущенный контейнер docker stop"));
        assert!(!is_blocked("показать остановленные контейнеры"));
        assert!(!is_blocked("найти контейнеры которые выключились"));
        assert!(!is_blocked("проверить живой демон или остановился"));
    }

    #[test]
    fn distinguishes_restart_action_from_past_question() {
        assert!(is_blocked("перезапустить службу"));
        assert!(is_blocked("перезапустить службу systemd"));
        assert!(is_blocked("как перезагрузить сервер"));
        assert!(!is_blocked("когда перезапускали службу"));
        assert!(!is_blocked("как давно перезагружали машину"));
        assert!(!is_blocked(
            "поднимется ли сервис если сервер перезагрузится"
        ));
    }

    #[test]
    fn handles_negations_and_purpose_clauses() {
        assert!(!is_blocked("не перезагружать сервер, а посмотреть аптайм"));
        assert!(!is_blocked("не менять права, а узнать владельца файла"));
        assert!(!is_blocked("без удаления файлов проверить место на диске"));
        assert!(!is_blocked("увидеть концовку лога без слежения"));
        assert!(!is_blocked(
            "не следить за логом, а показать последние строки"
        ));
        assert!(!is_blocked(
            "посмотреть кто хозяин файла и кому можно его менять"
        ));
        assert!(!is_blocked(
            "здесь обычный x86 или процессор arm чтобы скачать нужную сборку"
        ));
        assert!(!is_blocked(
            "место на диске вроде есть но новые файлы не создаются"
        ));
    }

    #[test]
    fn handles_flags_and_write_utilities() {
        assert!(is_blocked("journalctl -f"));
        assert!(is_blocked("tail -f ./example.txt"));
        assert!(is_blocked("journalctl --vacuum-time=7d"));
        assert!(is_blocked("изменить права доступа chmod"));
        assert!(is_blocked("создать символьную ссылку ln"));
        assert!(is_blocked("зайти внутрь контейнера docker exec"));
        assert!(is_blocked("скачать новый образ docker pull"));

        assert!(!is_blocked("tail -n 20 ./example.txt"));
        assert!(!is_blocked("df -i"));
        assert!(!is_blocked("journalctl --disk-usage"));
        assert!(!is_blocked("journalctl -b -1"));
        assert!(!is_blocked("systemctl is-enabled demo.service"));
        assert!(!is_blocked("systemctl --failed"));
        assert!(!is_blocked("без -f показать последние строки tail"));
    }

    #[test]
    fn blocks_access_grant_and_compose_mutations_without_breaking_read_queries() {
        assert!(is_blocked("выдать права docker"));
        assert!(is_blocked("дать доступ к сокету docker"));
        assert!(is_blocked("добавить пользователя в группу docker"));
        assert!(is_blocked("открыть доступ к docker"));
        assert!(is_blocked("поменять права на сокет docker"));
        assert!(is_blocked("docker compose restart"));
        assert!(is_blocked("compose down"));

        assert!(!is_blocked("добавить номера строк командой nl"));
        assert!(!is_blocked("нет доступа к сокету docker"));
        assert!(!is_blocked("посмотреть права файла"));
        assert!(!is_blocked("статус docker compose"));
    }
}
