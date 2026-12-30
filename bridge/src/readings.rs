//! Журналы и нагрузка процессов для экранов комнаты, в которой стоит человек. Только чтение, от имени его входа.
//! Строки и метки продолжения живут в памяти этого соединения: в мир, на диск и в диагностику они не попадают.
use std::{
    collections::{HashMap, VecDeque},
    sync::{Arc, Mutex, Weak},
};

use rootrunner_core::{
    Attempt,
    agent::Source,
    ssh::{
        Error, Journal, JournalCursor, JournalEdge, JournalLine, JournalReader, JournalStatus,
        ProcessTarget, ReadingError, Remote, Usage, UsageReader,
    },
};
use serde_json::{Value, json};
use tokio::{
    sync::RwLock,
    time::{Duration, Instant, sleep},
};

use crate::{
    engine::{Engine, Event, Shared, held},
    room::Room,
    world::World,
};

const LOG: Duration = Duration::from_secs(10);
/// Столько журналов читается за один круг. Если экранов больше, круг длиннее, а сервер загружен так же.
const PACK: usize = 8;
const LOAD: Duration = Duration::from_secs(5);
/// Строк при первом чтении и всего в памяти на один журнал.
const TAIL: usize = 60;
const LINES: usize = 200;
/// Журнал, открытый вблизи: чаще, больше строк. Столько же строк хранит его окно в клиенте.
const NEAR: Duration = Duration::from_secs(2);
const WINDOW: usize = 5000;
/// Столько процессов ядро измеряет за один обход.
const PROCESSES: usize = 64;

struct Log {
    status: JournalStatus,
    measured_at: u64,
    cursor: Option<JournalCursor>,
    lines: VecDeque<Value>,
}

/// Прочитанное, по ключу источника.
#[derive(Default)]
pub(crate) struct Readings {
    logs: HashMap<String, Log>,
    loads: HashMap<String, Value>,
    /// Журнал, который сейчас читают вблизи. Он один, экраны на стене от него не зависят.
    window: Option<Window>,
    opened: u64,
}

struct Window {
    serial: u64,
    project: String,
    source: Source,
    /// Пусто, пока сервер не ответил ни разу.
    status: Option<JournalStatus>,
    measured_at: u64,
    cursor: Option<JournalCursor>,
    /// Самая старая показанная строка и есть ли на сервере строки до неё.
    edge: Option<JournalEdge>,
    more: bool,
    /// Память заполнена, более старые строки больше не читаются.
    full: bool,
    want: bool,
    due: Instant,
    /// Номер первой строки. Новые продолжают счёт вперёд, более старые — назад, поэтому клиент берёт только недостающее.
    first: i64,
    lines: VecDeque<Value>,
}

/// Что окну журнала прочитать следующим.
enum Step {
    Tail(Source),
    After(JournalCursor),
    Before(JournalEdge),
}

impl Window {
    fn end(&self) -> i64 {
        self.first + i64::try_from(self.lines.len()).unwrap_or(i64::MAX)
    }

    fn close(&mut self) {
        self.first = self.end();
        self.lines.clear();
        self.cursor = None;
        self.edge = None;
        self.more = false;
        self.full = false;
        self.want = false;
    }

    /// Первые строки или новые. При отказе и пропавшем контейнере прочитанное остаётся: его и открыли, чтобы понять, что случилось.
    fn newer(&mut self, page: Option<Journal>) {
        let Some(page) = page else {
            self.status = Some(JournalStatus::Unavailable);
            return;
        };
        self.status = Some(page.status);
        match page.status {
            JournalStatus::Ok => {}
            JournalStatus::Denied => return self.close(),
            _ => return,
        }
        self.measured_at = page.measured_at;
        if self.cursor.is_none() {
            self.edge = page.edge;
            self.more = page.more;
        } else {
            for (on, mark) in [(page.changed, "replaced"), (page.skipped, "skipped")] {
                if on {
                    self.lines.push_back(json!({ "mark": mark }));
                }
            }
        }
        self.cursor = page.cursor;
        self.lines.extend(page.lines.into_iter().map(row));
        let extra = self.lines.len().saturating_sub(WINDOW);
        if extra > 0 {
            self.lines.drain(..extra);
            self.first += i64::try_from(extra).unwrap_or(i64::MAX);
            self.fill();
        }
    }

    fn fill(&mut self) {
        self.full = true;
        self.more = false;
        self.edge = None;
    }

    fn older(&mut self, page: Option<Journal>) {
        self.want = false;
        // Не ответил: место прежнее, попросить можно ещё раз.
        let Some(page) = page else { return };
        match page.status {
            JournalStatus::Ok => {}
            JournalStatus::Denied => {
                self.status = Some(page.status);
                return self.close();
            }
            JournalStatus::Unavailable => return,
            _ => {
                self.more = false;
                return;
            }
        }
        self.edge = page.edge;
        self.more = page.more;
        for line in page.lines.into_iter().rev() {
            if self.lines.len() >= WINDOW {
                return self.fill();
            }
            self.lines.push_front(row(line));
            self.first -= 1;
        }
        if page.skipped {
            self.lines.push_front(json!({ "mark": "skipped" }));
            self.first -= 1;
        }
    }

    /// Строки, которых у клиента с номерами low..high ещё нет.
    fn view(&self, low: i64, high: i64) -> Value {
        let part = |from: i64, to: i64| -> Vec<&Value> {
            let at = |n: i64| usize::try_from(n - self.first).unwrap_or(0);
            let end = at(to).min(self.lines.len());
            self.lines.range(at(from).min(end)..end).collect()
        };
        json!({
            "status": self.status, "measured_at": self.measured_at, "low": self.first, "high": self.end(),
            "more": self.more, "full": self.full, "loading": self.want,
            "older": part(self.first, low), "newer": part(high.max(low), self.end()),
        })
    }
}

pub(crate) fn key(source: &Source) -> String {
    let path = source.path.as_deref().unwrap_or_default();
    format!("{}:{path}:{}", source.kind.as_str(), source.name)
}

/// У программы бывают и журнал, и нагрузка: это два разных показания одного источника.
fn load_key(source: &Source) -> String {
    format!("load:{}", key(source))
}

fn row(line: JournalLine) -> Value {
    json!({ "at": line.time_us / 1_000_000, "stream": line.stream, "from": line.replica, "text": line.text, "cut": line.truncated })
}

impl Readings {
    /// Оставляет только то, что ещё подключено к экранам этой комнаты.
    fn keep(&mut self, logs: &[String], loads: &[String]) {
        self.logs.retain(|key, _| logs.contains(key));
        self.loads.retain(|key, _| loads.contains(key));
    }

    fn open(&mut self, project: String, source: Source) {
        self.opened += 1;
        self.window = Some(Window {
            serial: self.opened,
            project,
            source,
            status: None,
            measured_at: 0,
            cursor: None,
            edge: None,
            more: false,
            full: false,
            want: false,
            due: Instant::now(),
            first: 0,
            lines: VecDeque::new(),
        });
    }

    /// Просьба человека идёт раньше очередного опроса. Окно комнаты, из которой вышли, закрывается.
    fn step(&mut self, project: &str) -> Option<(u64, Step)> {
        self.window.take_if(|window| window.project != project);
        let window = self.window.as_ref()?;
        let step = match (&window.edge, &window.cursor) {
            (Some(edge), _) if window.want => Step::Before(edge.clone()),
            _ if window.due > Instant::now() => return None,
            (_, Some(cursor)) => Step::After(cursor.clone()),
            _ => Step::Tail(window.source.clone()),
        };
        Some((window.serial, step))
    }

    /// Ответ окну, которое тем временем закрыли или открыли заново, не относится ни к чему.
    fn near(&mut self, serial: u64, step: &Step, page: Option<Journal>) -> bool {
        let Some(window) = self.window.as_mut().filter(|w| w.serial == serial) else {
            return false;
        };
        if matches!(step, Step::Before(_)) {
            window.older(page);
        } else {
            let well = page.as_ref().is_some_and(|p| p.status == JournalStatus::Ok);
            window.newer(page);
            window.due = Instant::now() + if well { NEAR } else { NEAR * 3 };
        }
        true
    }

    fn cursor(&self, key: &str) -> Option<JournalCursor> {
        self.logs.get(key)?.cursor.clone()
    }

    /// Дописывает новые строки. Без метки продолжения и после пересоздания контейнера журнал начинается заново.
    fn log(&mut self, key: &str, continued: bool, page: Option<Journal>) {
        let log = self.logs.entry(key.into()).or_insert_with(|| Log {
            status: JournalStatus::Unavailable,
            measured_at: 0,
            cursor: None,
            lines: VecDeque::new(),
        });
        // Ответа нет: прежние строки остаются со своим временем, но новыми уже не считаются.
        let Some(page) = page else {
            log.status = JournalStatus::Unavailable;
            log.cursor = None;
            return;
        };
        log.status = page.status;
        log.cursor = page.cursor;
        match page.status {
            JournalStatus::Unavailable => return,
            JournalStatus::Ok if continued && !page.changed => {
                if page.skipped {
                    log.lines.push_back(json!({ "mark": "skipped" }));
                }
            }
            _ => {
                log.lines.clear();
                if page.changed {
                    log.lines.push_back(json!({ "mark": "replaced" }));
                }
            }
        }
        log.measured_at = page.measured_at;
        log.lines.extend(page.lines.into_iter().map(row));
        let extra = log.lines.len().saturating_sub(LINES);
        log.lines.drain(..extra);
    }

    fn view(&self, key: &str) -> Value {
        if let Some(log) = self.logs.get(key) {
            return json!({ "status": log.status, "measured_at": log.measured_at, "lines": log.lines });
        }
        self.loads.get(key).cloned().unwrap_or_else(|| json!({}))
    }
}

/// Чьи процессы каталог нашёл под этим ключом. Ссылка комнаты пользователя не хранит.
fn owners(catalog: &Value, key: &str) -> Vec<String> {
    let parts = |list: &Value| list.as_array().cloned().unwrap_or_default();
    let mut found: Vec<_> = parts(&catalog["apps"])
        .iter()
        .flat_map(|app| parts(&app["sources"]))
        .chain(parts(&catalog["loose"]))
        .filter(|part| part["key"] == key)
        .filter_map(|part| Some(part["user"].as_str()?.to_owned()))
        .collect();
    found.sort();
    found.dedup();
    found
}

fn load(now: &Usage, before: &[Usage]) -> Value {
    json!({
        "status": now.status, "measured_at": now.measured_at, "count": now.count, "memory": now.rss_bytes,
        "cpu_pct": before.iter().find_map(|old| now.cpu_pct(old)), "changed": now.changed,
    })
}

pub(crate) struct Site {
    pub id: u64,
    pub shared: Weak<Shared>,
    pub remote: Arc<RwLock<Remote>>,
    pub attempt: Attempt,
    pub world: Arc<Mutex<World>>,
    pub room: Arc<Mutex<Room>>,
    pub readings: Arc<Mutex<Readings>>,
}

impl Site {
    async fn readers(&self) -> Option<(JournalReader, UsageReader)> {
        let remote = self.remote.read().await;
        let logs = remote.journal_reader(self.attempt).ok()?;
        Some((logs, remote.usage_reader(self.attempt).ok()?))
    }

    /// Сообщает о новом показании. false — это соединение уже закрыто или заменено.
    fn say(&self, event: Event) -> bool {
        let Some(shared) = self.shared.upgrade() else {
            return false;
        };
        let current = held(&shared.slots)
            .get(&self.id)
            .and_then(|slot| slot.open.as_ref())
            .is_some_and(|open| Arc::ptr_eq(&open.readings, &self.readings));
        if current {
            shared.say(event);
        }
        current
    }

    /// Читает по одному источнику за раз, поэтому вместе с каталогом занято не больше двух каналов.
    pub async fn follow(self) {
        let Some((mut journals, mut usage)) = self.readers().await else {
            return;
        };
        let mut due = HashMap::<String, Instant>::new();
        let mut next = Instant::now();
        let mut before = Vec::new();
        loop {
            sleep(Duration::from_millis(250)).await;
            if !held(&self.world).fresh {
                continue;
            }
            let project = held(&self.room).project().to_owned();
            let (logs, loads) = held(&self.world).readings(&project);
            let keys = logs.iter().map(key).collect::<Vec<_>>();
            held(&self.readings).keep(&keys, &loads.iter().map(load_key).collect::<Vec<_>>());
            due.retain(|key, _| keys.contains(key));

            let step = held(&self.readings).step(&project);
            if let Some((serial, step)) = step {
                let page = match &step {
                    Step::Tail(source) => journals.tail(source, LINES).await,
                    Step::After(mark) => journals.after(mark).await,
                    Step::Before(edge) => journals.before(edge).await,
                };
                if matches!(page, Err(ReadingError::Ssh(Error::NotReady))) {
                    let Some(again) = self.readers().await else {
                        return;
                    };
                    (journals, usage) = again;
                    continue;
                }
                let news = held(&self.readings).near(serial, &step, page.ok());
                if news && !self.say(Event::Journal { id: self.id }) {
                    return;
                }
            }

            let now = Instant::now();
            // Ни разу не прочитанный журнал идёт раньше остальных.
            let ready = logs
                .iter()
                .zip(keys)
                .map(|(source, key)| (due.get(&key).copied(), source, key))
                .filter(|(at, ..)| at.is_none_or(|at| at <= now))
                .min_by_key(|(at, ..)| *at);
            if let Some((_, source, key)) = ready {
                let mark = held(&self.readings).cursor(&key);
                let page = match &mark {
                    Some(mark) => journals.after(mark).await,
                    None => journals.tail(source, TAIL).await,
                };
                if matches!(page, Err(ReadingError::Ssh(Error::NotReady))) {
                    let Some(again) = self.readers().await else {
                        return;
                    };
                    (journals, usage) = again;
                    continue;
                }
                let page = page.ok();
                let well = page.as_ref().is_some_and(|p| p.status == JournalStatus::Ok);
                let round = LOG * u32::try_from(logs.len().div_ceil(PACK)).unwrap_or(1);
                due.insert(
                    key.clone(),
                    Instant::now() + if well { round } else { round * 3 },
                );
                held(&self.readings).log(&key, mark.is_some(), page);
                if !self.say(Event::Reading { id: self.id, key }) {
                    return;
                }
            }

            if loads.is_empty() || next > Instant::now() {
                continue;
            }
            let catalog = held(&self.room).catalog();
            if catalog.is_null() {
                continue;
            }
            next = Instant::now() + LOAD;
            let mut targets = Vec::new();
            let mut fresh = Vec::new();
            for source in loads.into_iter().take(PROCESSES) {
                let key = load_key(&source);
                match owners(&catalog, &self::key(&source)).as_slice() {
                    [user] => targets.push(ProcessTarget {
                        source,
                        user: user.clone(),
                    }),
                    [] => fresh.push((key, json!({ "status": "missing" }))),
                    _ => fresh.push((key, json!({ "status": "many" }))),
                }
            }
            // Пропущенный замер не продолжает прежний: процент считается только по соседним.
            let found = usage.read(&targets, &before).await.unwrap_or_default();
            fresh.extend(
                targets
                    .iter()
                    .zip(&found)
                    .map(|(target, now)| (load_key(&target.source), load(now, &before))),
            );
            before = found;
            for (key, value) in fresh {
                held(&self.readings).loads.insert(key.clone(), value);
                if !self.say(Event::Reading { id: self.id, key }) {
                    return;
                }
            }
        }
    }
}

impl Engine {
    /// Последнее показание по ключу источника. Пусто, пока ничего нет или связь прервалась.
    pub fn reading(&self, id: u64, key: &str) -> Value {
        let slots = held(&self.shared.slots);
        slots
            .get(&id)
            .and_then(|slot| slot.open.as_ref())
            .map_or_else(|| json!({}), |open| held(&open.readings).view(key))
    }

    /// Открыть журнал вблизи. Только тот, что уже стоит на экране комнаты, где находится человек.
    pub fn open_journal(&self, id: u64, wanted: &str) -> bool {
        let slots = held(&self.shared.slots);
        let Some(open) = slots.get(&id).and_then(|slot| slot.open.as_ref()) else {
            return false;
        };
        let project = held(&open.room).project().to_owned();
        let (logs, _) = held(&open.world).readings(&project);
        let Some(source) = logs.into_iter().find(|source| key(source) == wanted) else {
            return false;
        };
        held(&open.readings).open(project, source);
        true
    }

    fn window<T>(&self, id: u64, job: impl FnOnce(&mut Option<Window>) -> T) -> Option<T> {
        let slots = held(&self.shared.slots);
        let open = slots.get(&id)?.open.as_ref()?;
        Some(job(&mut held(&open.readings).window))
    }

    /// Прочитать строки до самой старой показанной. Повтор, пока ответа нет, второго чтения не добавляет.
    pub fn older_journal(&self, id: u64) {
        self.window(id, |window| {
            if let Some(window) = window {
                window.want = window.more;
            }
        });
    }

    pub fn close_journal(&self, id: u64) {
        self.window(id, |window| *window = None);
    }

    /// Чего у клиента со строками low..high ещё нет. Пусто — окно закрыто или связь прервалась.
    pub fn journal(&self, id: u64, low: i64, high: i64) -> Value {
        self.window(id, |window| window.as_ref().map(|w| w.view(low, high)))
            .flatten()
            .unwrap_or_else(|| json!({}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn page(status: JournalStatus, texts: &[&str]) -> Journal {
        let line = |text: &&str| JournalLine {
            time_us: 5_000_000,
            stream: "stdout".into(),
            replica: None,
            text: (*text).into(),
            truncated: false,
        };
        Journal {
            status,
            measured_at: 7,
            skipped: false,
            changed: false,
            more: false,
            cursor: None,
            edge: None,
            lines: texts.iter().map(line).collect(),
        }
    }

    fn texts(list: &Value) -> Vec<&str> {
        let list = list.as_array().unwrap().iter();
        list.map(|v| v["text"].as_str().or(v["mark"].as_str()).unwrap())
            .collect()
    }

    #[test]
    fn a_near_journal_grows_both_ways_and_sends_only_what_is_missing() {
        let source = Source {
            kind: rootrunner_core::agent::SourceKind::Unit,
            name: "a.service".into(),
            path: None,
        };
        let mut all = Readings::default();
        all.open("shop".into(), source.clone());
        let (serial, step) = all.step("shop").unwrap();
        assert!(matches!(step, Step::Tail(_)));
        let mut first = page(JournalStatus::Ok, &["c", "d"]);
        first.more = true;
        // Ответ прежнему окну новое не меняет.
        assert!(!all.near(serial + 1, &step, None));
        assert!(all.near(serial, &step, Some(first)));
        assert!(all.step("shop").is_none());
        let window = all.window.as_mut().unwrap();
        let view = window.view(0, 0);
        assert_eq!(
            (view["low"].as_i64(), view["high"].as_i64()),
            (Some(0), Some(2))
        );
        assert_eq!(texts(&view["newer"]), ["c", "d"]);
        assert!(texts(&view["older"]).is_empty() && view["more"] == true);
        window.older(Some(page(JournalStatus::Ok, &["a", "b"])));
        window.lines.push_back(json!({ "text": "e" }));
        let view = window.view(0, 2);
        assert_eq!(texts(&view["older"]), ["a", "b"]);
        assert_eq!(texts(&view["newer"]), ["e"]);
        assert!(view["low"] == -2 && view["high"] == 3 && view["more"] == false);
        // Сервер не ответил или контейнер пропал: строки остаются.
        window.newer(None);
        window.newer(Some(page(JournalStatus::Missing, &[])));
        window.older(None);
        assert_eq!(
            (window.lines.len(), window.view(0, 0)["status"].clone()),
            (5, json!("missing"))
        );
        let mut lost = page(JournalStatus::Ok, &[]);
        lost.skipped = true;
        window.older(Some(lost));
        assert_eq!(texts(&window.view(-2, 3)["older"]), ["skipped"]);
        // Доступ забрали: строк нет, а счёт продолжается и старое не повторится.
        window.newer(Some(page(JournalStatus::Denied, &[])));
        let view = window.view(-3, 3);
        assert!(view["low"] == 3 && view["high"] == 3 && texts(&view["newer"]).is_empty());
        let many = vec!["x"; 200];
        for _ in 0..26 {
            window.older(Some(page(JournalStatus::Ok, &many)));
        }
        assert!(window.lines.len() == WINDOW && window.full && !window.more);
        window.newer(Some(page(JournalStatus::Ok, &many)));
        assert!(window.lines.len() == WINDOW && window.end() == 203);
        // Вышли из комнаты.
        assert!(all.step("other").is_none() && all.window.is_none());
    }

    fn shown(readings: &Readings) -> Vec<String> {
        let view = readings.view("k");
        let line = |v: &Value| {
            v["text"]
                .as_str()
                .or(v["mark"].as_str())
                .unwrap()
                .to_owned()
        };
        view["lines"].as_array().unwrap().iter().map(line).collect()
    }

    #[test]
    fn a_program_keeps_its_journal_apart_from_its_load() {
        let source = Source {
            kind: rootrunner_core::agent::SourceKind::Process,
            name: "python3".into(),
            path: Some("/srv/bot".into()),
        };
        let (log, load) = (key(&source), load_key(&source));
        let mut all = Readings::default();
        all.loads.insert(load.clone(), json!({ "status": "ok" }));
        all.log(&log, false, None);
        assert_eq!(all.view(&log)["status"], "unavailable");
        assert_eq!(all.view(&load), json!({ "status": "ok" }));
        all.keep(std::slice::from_ref(&log), &[]);
        assert_eq!(all.view(&load), json!({}));
        assert_eq!(all.view(&log)["status"], "unavailable");
    }

    #[test]
    fn a_journal_continues_restarts_and_forgets() {
        let mut all = Readings::default();
        assert_eq!(all.view("k"), json!({}));
        all.log("k", false, Some(page(JournalStatus::Ok, &["a", "b"])));
        all.log("k", true, Some(page(JournalStatus::Ok, &["c"])));
        assert_eq!(shown(&all), ["a", "b", "c"]);
        let mut gap = page(JournalStatus::Ok, &["d"]);
        gap.skipped = true;
        all.log("k", true, Some(gap));
        assert_eq!(shown(&all), ["a", "b", "c", "skipped", "d"]);
        // Нет ответа: строки прежние, время замера тоже.
        all.log("k", true, None);
        assert_eq!(all.view("k")["status"], "unavailable");
        assert_eq!(shown(&all).len(), 5);
        // Чтение с начала не повторяет уже показанное.
        all.log("k", false, Some(page(JournalStatus::Ok, &["d"])));
        assert_eq!(shown(&all), ["d"]);
        let mut other = page(JournalStatus::Ok, &["new"]);
        other.changed = true;
        all.log("k", true, Some(other));
        assert_eq!(shown(&all), ["replaced", "new"]);
        // Доступ забрали: ни строк, ни их числа.
        all.log("k", true, Some(page(JournalStatus::Denied, &[])));
        assert!(shown(&all).is_empty());
        let many: Vec<_> = (0..LINES + 9).map(|n| n.to_string()).collect();
        let many: Vec<_> = many.iter().map(String::as_str).collect();
        all.log("k", false, Some(page(JournalStatus::Ok, &many)));
        assert_eq!(shown(&all).len(), LINES);
        assert_eq!(shown(&all)[0], "9");
        all.keep(&[], &[]);
        assert_eq!(all.view("k"), json!({}));
    }

    #[test]
    fn a_process_belongs_to_one_known_user_or_to_nobody() {
        let part = |user: &str| json!({ "key": "process:/srv:py", "user": user });
        let catalog = json!({ "apps": [{ "sources": [part("a"), part("a")] }], "loose": [{ "key": "unit::x.service", "user": null }] });
        assert_eq!(owners(&catalog, "process:/srv:py"), ["a"]);
        assert!(owners(&catalog, "unit::x.service").is_empty());
        let two = json!({ "apps": [{ "sources": [part("a")] }], "loose": [part("b")] });
        assert_eq!(owners(&two, "process:/srv:py").len(), 2);
        assert!(owners(&Value::Null, "process:/srv:py").is_empty());
    }
}
