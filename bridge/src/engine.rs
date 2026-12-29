//! Соединения и терминалы клиента. Вся сеть идёт в потоках библиотеки, вызовы возвращаются сразу,
//! итог приходит событием. Godot здесь нет, поэтому движок проверяется обычными тестами.

use std::{
    collections::HashMap,
    path::Path,
    sync::{
        Arc, Mutex, MutexGuard, PoisonError, Weak,
        atomic::{AtomicBool, Ordering},
        mpsc as std_mpsc,
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use rootrunner_core::{
    Attempt, Phase, Version,
    files::Store as Machine,
    ssh::{Error, Profile, Remote, SecretKind, Secrets, Terminal as Channel, inspect_host_key},
};
use rootrunner_terminal::{
    Key, Limits, Modifiers, PastePlan, ScreenUpdate, Size, Terminal as Screen,
};
use serde_json::Value;
use tokio::{
    runtime::Runtime,
    sync::{OnceCell, RwLock, mpsc, oneshot, watch},
    task::AbortHandle,
    time::timeout,
};

use crate::{
    desk::Desk,
    lines::{Lines, Seat},
    people::{Crowd, attend, mark},
    store::{Refusal, Server, Store},
    world::{World, follow},
};

/// Столько оболочек держит один сервер, соединения для них распределяет lines.rs.
pub const MOST_TERMINALS: usize = 24;
const HISTORY: usize = 5_000;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    Profiles,
    HostKey {
        id: u64,
        hop: usize,
        node: String,
        algorithm: String,
        fingerprint: String,
        saved: String,
        error: &'static str,
        /// Чего не хватило, если узел стоит за входом по паролю.
        what: &'static str,
    },
    Link {
        id: u64,
        serial: i64,
        event: &'static str,
    },
    SecretRequired {
        id: u64,
        serial: i64,
        hop: usize,
        node: String,
        what: &'static str,
    },
    Lost {
        id: u64,
    },
    Terminal {
        term: String,
    },
    TerminalEnd {
        term: String,
        reason: &'static str,
    },
    /// Панель 0 или 1, −1 — копирование.
    Files {
        side: i64,
    },
    /// Ход проверки, установки или удаления пакета.
    Install {
        id: u64,
        step: &'static str,
        done: bool,
        error: &'static str,
        facts: Value,
    },
    /// Агент сообщил новое или замолчал.
    World {
        id: u64,
    },
    /// Кто-то пришёл, ушёл или сдвинулся.
    People {
        id: u64,
    },
    /// Учётные записи сервера с доступом. uid — чей доступ меняли, −1 — никого.
    Accounts {
        id: u64,
        uid: i64,
        error: &'static str,
        list: Value,
    },
    /// Итог правки проекта.
    Project {
        id: u64,
        name: String,
        error: &'static str,
    },
}

pub(crate) fn held<T>(lock: &Mutex<T>) -> MutexGuard<'_, T> {
    lock.lock().unwrap_or_else(PoisonError::into_inner)
}

#[derive(Clone)]
struct Out(std_mpsc::Sender<Event>);

impl Out {
    fn say(&self, event: Event) {
        // Получатель исчезает только вместе с клиентом.
        let _ = self.0.send(event);
    }
}

enum Input {
    Bytes(Vec<u8>),
    Resize(Size),
}

/// Одна оболочка. Экран переживает обрыв: последнее содержимое остаётся для чтения.
pub struct Term {
    pub profile: u64,
    screen: Mutex<Screen>,
    input: mpsc::UnboundedSender<Input>,
    /// Событие об изменении уже отправлено и ещё не прочитано.
    told: AtomicBool,
    reason: Mutex<&'static str>,
    paste: Mutex<Option<Vec<u8>>>,
    task: Mutex<Option<AbortHandle>>,
}

impl Term {
    pub fn screen(&self) -> MutexGuard<'_, Screen> {
        held(&self.screen)
    }

    pub fn reason(&self) -> &'static str {
        *held(&self.reason)
    }

    /// Сообщает об изменении один раз, пока клиент его не прочитал.
    fn tell(&self, name: &str, out: &Out) {
        if !self.told.swap(true, Ordering::AcqRel) {
            out.say(Event::Terminal { term: name.into() });
        }
    }

    fn send(&self, bytes: Vec<u8>) -> bool {
        if bytes.is_empty() {
            return false;
        }
        // Ввод возвращает к последним строкам, как в любом терминале.
        held(&self.screen).scroll_to_bottom();
        self.input.send(Input::Bytes(bytes)).is_ok()
    }
}

pub(crate) struct Open {
    pub remote: Arc<RwLock<Remote>>,
    pub attempt: Attempt,
    /// Канал файлов и домашняя папка. Открываются при первой просьбе.
    pub files: Arc<OnceCell<(Machine, String)>>,
    pub world: Arc<Mutex<World>>,
    pub crowd: Arc<Crowd>,
    lines: Arc<Lines>,
    /// Для нового входа после установки, чтобы не спрашивать пароль второй раз. Живёт вместе с соединением.
    secrets: Secrets,
}

#[derive(Default)]
pub(crate) struct Slot {
    /// Идущий вход или запрос ключа сервера.
    busy: Option<AbortHandle>,
    pub open: Option<Open>,
    /// Идёт вход. Соединение уже может быть открыто, но клиент о нём ещё не знает.
    entering: bool,
    /// Вход есть, но агент не отвечает, не пускает или другой версии. Терминалов и мира нет, пакет можно обновить.
    pub stuck: Option<Open>,
    /// Наблюдение за открытым соединением.
    watch: Option<AbortHandle>,
    /// Наблюдение за миром.
    follow: Option<AbortHandle>,
    /// Канал участников.
    attend: Option<AbortHandle>,
    /// Работа с пакетом.
    pub work: Option<AbortHandle>,
}

impl Drop for Slot {
    fn drop(&mut self) {
        let tasks = [
            &self.busy,
            &self.watch,
            &self.follow,
            &self.attend,
            &self.work,
        ];
        for task in tasks.into_iter().flatten() {
            task.abort();
        }
    }
}

/// Общее состояние движка и его задач.
pub(crate) struct Shared {
    pub version: Version,
    out: Out,
    pub store: Mutex<Option<Store>>,
    pub slots: Mutex<HashMap<u64, Slot>>,
    pub desk: Mutex<Desk>,
    pub local: OnceCell<Machine>,
    /// О панели или копировании уже сообщено, клиент ещё не прочитал.
    told: [AtomicBool; 3],
    /// Последний ключ, который показал сервер: (запись, узел) → отпечаток.
    seen: Mutex<HashMap<(u64, usize), String>>,
    mark: u64,
}

pub struct Engine {
    pub(crate) shared: Arc<Shared>,
    events: std_mpsc::Receiver<Event>,
    terms: HashMap<String, Arc<Term>>,
    count: u64,
    // Последним: задачи останавливаются, когда остальное уже не нужно.
    pub(crate) runtime: Runtime,
}

impl Engine {
    pub fn new(version: &str) -> Result<Self, String> {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("rootrunner")
            .enable_all()
            .build()
            .map_err(|_| "не удалось запустить потоки библиотеки".to_string())?;
        let (tx, events) = std_mpsc::channel();
        let shared = Shared {
            version: Version::parse(version).map_err(|_| "неверный номер версии".to_string())?,
            out: Out(tx),
            store: Mutex::default(),
            slots: Mutex::default(),
            desk: Mutex::new(Desk::new()),
            local: OnceCell::new(),
            told: Default::default(),
            seen: Mutex::default(),
            mark: mark(),
        };
        Ok(Self {
            shared: Arc::new(shared),
            events,
            terms: HashMap::new(),
            count: 0,
            runtime,
        })
    }

    pub fn open(&self, dir: &Path) -> Result<(), String> {
        *held(&self.shared.store) = Some(Store::open(dir)?);
        Ok(())
    }

    /// Не больше limit событий за раз, чтобы поток вывода не занял весь кадр.
    pub fn poll(&self, limit: usize) -> Vec<Event> {
        let out: Vec<_> = self.events.try_iter().take(limit).collect();
        for event in &out {
            match event {
                Event::Terminal { term } => {
                    if let Some(term) = self.terms.get(term) {
                        term.told.store(false, Ordering::Release);
                    }
                }
                Event::Files { side } => {
                    let at = if *side < 0 { 2 } else { *side as usize };
                    self.shared.told[at].store(false, Ordering::Release);
                }
                Event::World { id } => {
                    if let Some(slot) = held(&self.shared.slots).get(id)
                        && let Some(open) = &slot.open
                    {
                        held(&open.world).told.store(false, Ordering::Release);
                    }
                }
                Event::People { id } => {
                    if let Some(slot) = held(&self.shared.slots).get(id)
                        && let Some(open) = &slot.open
                    {
                        open.crowd.told.store(false, Ordering::Release);
                    }
                }
                _ => {}
            }
        }
        out
    }

    // --- Серверы

    pub fn servers(&self) -> Vec<Server> {
        held(&self.shared.store)
            .as_ref()
            .map(|s| s.all().to_vec())
            .unwrap_or_default()
    }

    /// Второй запущенный RootRunner мог поменять список.
    pub fn refresh_servers(&self) {
        let changed = held(&self.shared.store)
            .as_mut()
            .is_some_and(Store::refresh);
        if changed {
            self.shared.out.say(Event::Profiles);
        }
    }

    fn server(&self, id: u64) -> Option<Server> {
        held(&self.shared.store).as_ref()?.find(id).cloned()
    }

    fn edit<T>(&self, edit: impl FnOnce(&mut Store) -> T) -> Option<T> {
        let out = edit(held(&self.shared.store).as_mut()?);
        self.shared.out.say(Event::Profiles);
        Some(out)
    }

    pub fn save(&self, server: Server) -> Result<u64, Refusal> {
        self.edit(|s| s.save(server)).unwrap_or(Err(Refusal {
            field: "id",
            hop: 0,
            text: "Список серверов не загружен",
        }))
    }

    pub fn remove(&mut self, id: u64) -> bool {
        self.disconnect(id);
        self.edit(|s| s.remove(id)).unwrap_or(false)
    }

    pub fn ask_host_key(&self, id: u64, secrets: Secrets) {
        let Some(server) = self.server(id) else {
            return;
        };
        let shared = self.shared.clone();
        let task = self.runtime.spawn(async move {
            let answer =
                async { inspect_host_key(&Profile::from_json(&server.profile())?, &secrets).await }
                    .await;
            let label = |hop| server.hop(hop).map(|n| n.label()).unwrap_or_default();
            shared.out.say(match answer {
                Ok(Some(key)) => {
                    held(&shared.seen).insert((id, key.hop), key.fingerprint.clone());
                    let saved = key.saved.unwrap_or_default();
                    Event::HostKey {
                        id,
                        hop: key.hop,
                        node: label(key.hop),
                        algorithm: key.algorithm,
                        fingerprint: key.fingerprint,
                        saved,
                        error: "",
                        what: "",
                    }
                }
                Ok(None) => Event::HostKey {
                    id,
                    hop: 0,
                    node: label(0),
                    algorithm: String::new(),
                    fingerprint: String::new(),
                    saved: String::new(),
                    error: "",
                    what: "",
                },
                Err(error) => {
                    let (hop, code) = code(&error);
                    Event::HostKey {
                        id,
                        hop,
                        node: label(hop),
                        algorithm: String::new(),
                        fingerprint: String::new(),
                        saved: String::new(),
                        error: code,
                        what: secret(&error).unwrap_or_default(),
                    }
                }
            });
        });
        self.start(id, task.abort_handle());
    }

    /// Сохраняет только тот отпечаток, который сервер показал последним.
    pub fn trust_host_key(&self, id: u64, hop: usize, fingerprint: &str) -> bool {
        if held(&self.shared.seen)
            .get(&(id, hop))
            .is_none_or(|seen| seen != fingerprint)
        {
            return false;
        }
        self.edit(|s| s.trust(id, hop, fingerprint))
            .unwrap_or(false)
    }

    // --- Соединение

    /// Новая работа сервера отменяет прежнюю незаконченную. Открытое соединение не трогает.
    fn start(&self, id: u64, task: AbortHandle) {
        if let Some(old) = held(&self.shared.slots)
            .entry(id)
            .or_default()
            .busy
            .replace(task)
        {
            old.abort();
        }
    }

    pub fn connect(&self, id: u64, serial: i64, secrets: Secrets) {
        let Some(server) = self.server(id) else {
            return self.shared.out.say(Event::Link {
                id,
                serial,
                event: "link_lost",
            });
        };
        let shared = self.shared.clone();
        // Прежнее соединение этой записи закрывается: второго входа под тем же номером нет.
        held(&shared.slots).remove(&id);
        let task = self.runtime.spawn(async move {
            match enter(&shared, &server, serial, secrets.clone()).await {
                Ok((remote, attempt, event)) => {
                    let open = Open::new(remote, attempt, server, shared.version.clone(), secrets);
                    shared.opened(id, serial, open, event).await;
                }
                Err(refused) => {
                    let (error, stuck) = *refused;
                    if let Some((remote, attempt)) = stuck {
                        let open = Open::new(
                            remote,
                            attempt,
                            server.clone(),
                            shared.version.clone(),
                            secrets,
                        );
                        held(&shared.slots).entry(id).or_default().stuck = Some(open);
                    }
                    if let Some(slot) = held(&shared.slots).get_mut(&id) {
                        slot.entering = false;
                    }
                    let (hop, event) = code(&error);
                    let node = server.hop(hop).map(|n| n.label()).unwrap_or_default();
                    shared.out.say(match secret(&error) {
                        Some(what) => Event::SecretRequired {
                            id,
                            serial,
                            hop,
                            node,
                            what,
                        },
                        None => Event::Link { id, serial, event },
                    });
                }
            }
        });
        self.start(id, task.abort_handle());
        if let Some(slot) = held(&self.shared.slots).get_mut(&id) {
            slot.entering = true;
        }
    }

    /// Новый вход с теми же паролями: sshd показывает агента только новым соединениям.
    /// Оболочки закрываются вместе с прежним, для клиента это такой же обрыв.
    pub fn renew(&mut self, id: u64, serial: i64) {
        let secrets = held(&self.shared.slots)
            .get(&id)
            .and_then(|slot| slot.open.as_ref().or(slot.stuck.as_ref()))
            .map(|open| open.secrets.clone())
            .unwrap_or_default();
        for (name, term) in &self.terms {
            if term.profile == id && held(&term.task).is_some() {
                self.shared.out.say(Event::TerminalEnd {
                    term: name.clone(),
                    reason: "link_lost",
                });
            }
        }
        self.disconnect(id);
        self.connect(id, serial, secrets);
    }

    /// Отменяет вход или запрос ключа. О соединении, которое успело открыться, клиент ещё не знает: оно закрывается.
    pub fn cancel(&self, id: u64) {
        let mut slots = held(&self.shared.slots);
        let Some(slot) = slots.get_mut(&id) else {
            return;
        };
        if slot.entering {
            slots.remove(&id);
        } else if let Some(task) = slot.busy.take() {
            task.abort();
        }
    }

    pub fn disconnect(&mut self, id: u64) {
        let slot = held(&self.shared.slots).remove(&id);
        self.terms.retain(|_, term| {
            if term.profile == id
                && let Some(task) = held(&term.task).take()
            {
                task.abort();
            }
            term.profile != id
        });
        if let Some(Open {
            remote,
            attempt,
            lines,
            ..
        }) = slot.and_then(|mut s| s.open.take().or(s.stuck.take()))
        {
            self.shared.lose(attempt);
            // Вежливое прощание с сервером. Не вышло — сокет закроется вместе с Remote.
            self.runtime.spawn(async move {
                lines.close().await;
                remote.write().await.close(attempt).await
            });
        }
    }

    // --- Терминалы

    pub fn open_terminal(&mut self, id: u64, size: Size) -> Option<String> {
        let lines = {
            let slots = held(&self.shared.slots);
            slots.get(&id)?.open.as_ref()?.lines.clone()
        };
        if self
            .terms
            .values()
            .filter(|t| t.profile == id && held(&t.task).is_some())
            .count()
            >= MOST_TERMINALS
        {
            return None;
        }
        let screen = Screen::new(
            size,
            Limits {
                max_scrollback: HISTORY,
                max_feed_chunk: 32 * 1024,
                ..Limits::default()
            },
        )
        .ok()?;
        self.count += 1;
        let name = format!("term-{}", self.count);
        let (input, inbox) = mpsc::unbounded_channel();
        let term = Arc::new(Term {
            profile: id,
            screen: Mutex::new(screen),
            input,
            told: AtomicBool::new(false),
            reason: Mutex::new(""),
            paste: Mutex::default(),
            task: Mutex::default(),
        });
        let task = self.runtime.spawn(shell(
            lines,
            size,
            Arc::downgrade(&term),
            inbox,
            self.shared.out.clone(),
            name.clone(),
        ));
        *held(&term.task) = Some(task.abort_handle());
        self.terms.insert(name.clone(), term);
        Some(name)
    }

    pub fn term(&self, name: &str) -> Option<&Arc<Term>> {
        self.terms.get(name)
    }

    pub fn close_terminal(&mut self, name: &str) {
        // Канал закрывается сам: его владелец — остановленная задача.
        if let Some(term) = self.terms.remove(name)
            && let Some(task) = held(&term.task).take()
        {
            task.abort();
        }
    }

    pub fn text(&self, name: &str, text: &str) -> bool {
        let Some(term) = self.term(name) else {
            return false;
        };
        let bytes = held(&term.screen).encode_text(text);
        bytes.is_ok_and(|b| term.send(b))
    }

    pub fn key(&self, name: &str, key: Key, modifiers: Modifiers) -> bool {
        let Some(term) = self.term(name) else {
            return false;
        };
        let bytes = held(&term.screen).encode_key(key, modifiers);
        bytes.is_ok_and(|b| term.send(b))
    }

    /// Одна строка уходит сразу, всё остальное ждёт подтверждения.
    pub fn paste(&self, name: &str, text: &str) -> Option<PastePlan> {
        let term = self.term(name)?;
        let plan = held(&term.screen).prepare_paste(text).ok()?;
        if plan.needs_confirmation {
            *held(&term.paste) = Some(plan.bytes.clone());
        } else {
            term.send(plan.bytes.clone());
        }
        Some(plan)
    }

    pub fn confirm_paste(&self, name: &str, yes: bool) -> bool {
        let Some(term) = self.term(name) else {
            return false;
        };
        let bytes = held(&term.paste).take();
        yes && bytes.is_some_and(|b| term.send(b))
    }

    pub fn resize(&self, name: &str, size: Size) -> bool {
        let Some(term) = self.term(name) else {
            return false;
        };
        if held(&term.screen).resize(size).is_err() {
            return false;
        }
        term.tell(name, &self.shared.out);
        term.input.send(Input::Resize(size)).is_ok()
    }

    /// Больше нуля — назад по истории, ноль — к последним строкам.
    pub fn scroll(&self, name: &str, lines: i64) {
        let Some(term) = self.term(name) else { return };
        {
            let mut screen = held(&term.screen);
            match lines {
                0 => screen.scroll_to_bottom(),
                1.. => screen.scroll_up(lines as usize),
                _ => screen.scroll_down(lines.unsigned_abs() as usize),
            }
        }
        term.tell(name, &self.shared.out);
    }

    pub fn changes(&self, name: &str, since: Option<u64>) -> Option<ScreenUpdate> {
        Some(held(&self.term(name)?.screen).changes_since(since))
    }
}

impl Open {
    fn new(
        remote: Remote,
        attempt: Attempt,
        server: Server,
        version: Version,
        secrets: Secrets,
    ) -> Self {
        let remote = Arc::new(RwLock::new(remote));
        let lines = Lines::new(remote.clone(), attempt, server, version, secrets.clone());
        Self {
            remote,
            attempt,
            lines: Arc::new(lines),
            files: Arc::default(),
            world: Arc::default(),
            crowd: Arc::default(),
            secrets,
        }
    }
}

impl Shared {
    async fn opened(self: &Arc<Self>, id: u64, serial: i64, open: Open, event: &'static str) {
        let (remote, attempt) = (open.remote.clone(), open.attempt);
        let watch =
            tokio::spawn(guard(Arc::downgrade(self), id, remote.clone(), attempt)).abort_handle();
        let (first, seen) = oneshot::channel();
        let attend = (event == "shared").then(|| {
            // У двух записей об одном сервере номера разные, иначе они вытесняли бы друг друга.
            let (remote, crowd, mark) = (remote.clone(), open.crowd.clone(), self.mark ^ id);
            let task = attend(Arc::downgrade(self), id, remote, attempt, crowd, mark);
            tokio::spawn(task).abort_handle()
        });
        let follow = (event == "shared").then(|| {
            let world = open.world.clone();
            let task = follow(Arc::downgrade(self), id, remote, attempt, world, first);
            tokio::spawn(task).abort_handle()
        });
        {
            let mut slots = held(&self.slots);
            let slot = slots.entry(id).or_default();
            slot.open = Some(open);
            slot.watch = Some(watch);
            slot.follow = follow;
            slot.attend = attend;
        }
        // Комнаты строятся по проектам, поэтому переход ждёт первых сведений. Без них мир всё равно откроется.
        let _ = timeout(Duration::from_secs(3), seen).await;
        let alive = {
            let mut slots = held(&self.slots);
            slots.get_mut(&id).is_some_and(|slot| {
                slot.entering = false;
                slot.busy = None;
                slot.open.is_some()
            })
        };
        if !alive {
            let event = "link_lost";
            return self.out.say(Event::Link { id, serial, event });
        }
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_secs() as i64);
        if held(&self.store)
            .as_mut()
            .is_some_and(|s| s.checked(id, now))
        {
            self.out.say(Event::Profiles);
        }
        self.out.say(Event::Link { id, serial, event });
        tokio::spawn(self.clone().restore(id));
    }

    pub(crate) fn say(&self, event: Event) {
        self.out.say(event);
    }

    /// Сообщает об изменении файлов один раз, пока клиент его не прочитал.
    pub(crate) fn tell(&self, side: usize) {
        if !self.told[side].swap(true, Ordering::AcqRel) {
            let side = if side == 2 { -1 } else { side as i64 };
            self.out.say(Event::Files { side });
        }
    }

    fn lose(&self, attempt: Attempt) {
        held(&self.desk).lose(attempt.into());
        (0..3).for_each(|side| self.tell(side));
    }
}

/// Вместе с ошибкой возвращает соединение, если мешает только агент.
async fn enter(
    shared: &Shared,
    server: &Server,
    serial: i64,
    secrets: Secrets,
) -> Result<(Remote, Attempt, &'static str), Box<(Error, Option<(Remote, Attempt)>)>> {
    let id = server.id;
    let profile = Profile::from_json(&server.profile()).map_err(|error| Box::new((error, None)))?;
    let mut remote = Remote::new(profile, shared.version.clone());
    remote.set_secrets(secrets);
    let mut phases = remote.phases();
    let told = async {
        while phases.changed().await.is_ok() {
            let event = match &*phases.borrow_and_update() {
                Phase::CheckingAgent => "checking_agent",
                Phase::AwaitingSnapshot => "awaiting_snapshot",
                _ => continue,
            };
            shared.out.say(Event::Link { id, serial, event });
        }
        std::future::pending::<()>().await;
    };
    let done = tokio::select! {
        biased;
        () = told => unreachable!("наблюдение за фазами не заканчивается"),
        done = remote.connect() => done,
    };
    let attempt = match done {
        Ok(attempt) => attempt,
        Err(error @ (Error::AgentVersion | Error::AgentUnavailable | Error::AgentDenied)) => {
            let attempt = remote.state().attempt();
            return Err(Box::new((error, attempt.map(|attempt| (remote, attempt)))));
        }
        Err(error) => return Err(Box::new((error, None))),
    };
    let event = if remote.state().phase() == &Phase::Shared {
        "shared"
    } else {
        "basic"
    };
    Ok((remote, attempt, event))
}

/// Замечает обрыв, даже если на сервере ничего не открыто.
async fn guard(shared: Weak<Shared>, id: u64, remote: Arc<RwLock<Remote>>, attempt: Attempt) {
    let mut phases = remote.read().await.phases();
    while !matches!(&*phases.borrow_and_update(), Phase::Interrupted) {
        if phases.changed().await.is_err() {
            return;
        }
    }
    let Some(shared) = shared.upgrade() else {
        return;
    };
    let mut slots = held(&shared.slots);
    let Some(slot) = slots.get_mut(&id) else {
        return;
    };
    if slot
        .open
        .as_ref()
        .is_some_and(|open| open.attempt == attempt)
    {
        let open = slot.open.take();
        slot.watch = None;
        slot.follow = None;
        slot.attend = None;
        drop(slots);
        if let Some(open) = open {
            tokio::spawn(async move { open.lines.close().await });
        }
        shared.lose(attempt);
        shared.out.say(Event::Lost { id });
    }
}

/// Оболочка на первом свободном месте. Держит его, пока работает.
async fn begin(
    lines: &Lines,
    size: Size,
) -> Result<(Channel, watch::Receiver<Phase>, Seat), &'static str> {
    loop {
        let seat = lines.seat().await?;
        let (opened, phases) = {
            let remote = seat.remote.read().await;
            let opened = remote.terminal(seat.attempt, size.columns, size.rows).await;
            (opened, remote.phases())
        };
        match opened {
            Ok(channel) => return Ok((channel, phases, seat)),
            // Число соединений ограничено, поэтому повторы заканчиваются.
            Err(Error::Channel) => seat.full(),
            Err(error) => return Err(code(&error).1),
        }
    }
}

async fn shell(
    lines: Arc<Lines>,
    mut size: Size,
    term: Weak<Term>,
    mut inbox: mpsc::UnboundedReceiver<Input>,
    out: Out,
    name: String,
) {
    let opened = begin(&lines, size).await;
    drop(lines);
    let reason = match opened {
        Err(reason) => reason,
        Ok((mut channel, mut phases, _seat)) => loop {
            tokio::select! {
                data = channel.read() => match data {
                    Ok(Some(bytes)) => {
                        let Some(term) = term.upgrade() else { return };
                        let answer = {
                            let mut screen = held(&term.screen);
                            screen.feed(&bytes);
                            screen.take_responses()
                        };
                        term.tell(&name, &out);
                        if !answer.is_empty() && channel.write(&answer).await.is_err() {
                            break "link_lost";
                        }
                    }
                    // Обрыв тоже закрывает канал. Причину называет состояние соединения, оно приходит следом.
                    Ok(None) => {
                        let lost = phases
                            .wait_for(|phase| !matches!(phase, Phase::Basic | Phase::Shared));
                        break match timeout(Duration::from_millis(150), lost).await {
                            Err(_) => "closed",
                            Ok(_) => "link_lost",
                        };
                    }
                    Err(_) => break "link_lost",
                },
                order = inbox.recv() => {
                    let mut bytes = Vec::new();
                    let mut next = size;
                    let mut take = |order| match order {
                        Input::Bytes(more) => bytes.extend(more),
                        Input::Resize(to) => next = to,
                    };
                    let Some(order) = order else { return };
                    take(order);
                    // Всё, что успели нажать, уходит одним пакетом.
                    while let Ok(order) = inbox.try_recv() {
                        take(order);
                    }
                    if next != size {
                        size = next;
                        if channel.resize(size.columns, size.rows).await.is_err() {
                            break "link_lost";
                        }
                    }
                    if !bytes.is_empty() && channel.write(&bytes).await.is_err() {
                        break "link_lost";
                    }
                }
            }
        },
    };
    let Some(term) = term.upgrade() else { return };
    held(&term.screen).disconnect();
    *held(&term.reason) = reason;
    *held(&term.task) = None;
    out.say(Event::TerminalEnd { term: name, reason });
}

/// Узел и причина так, как их знает клиент, см. REASONS в link.gd.
pub(crate) fn code(error: &Error) -> (usize, &'static str) {
    match error {
        Error::Jump { hop, source } => (*hop, code(source).1),
        Error::SecretRequired { hop, .. } => (*hop, "secret_required"),
        Error::Profile => (0, "profile"),
        Error::UnknownHostKey => (0, "unknown_host_key"),
        Error::ChangedHostKey => (0, "changed_host_key"),
        Error::Identity => (0, "identity"),
        Error::UnsupportedKey => (0, "unsupported_key"),
        Error::UnsupportedLogin => (0, "unsupported_login"),
        Error::Authentication => (0, "authentication_failed"),
        Error::ForwardDenied => (0, "forward_denied"),
        Error::DestinationLogin => (0, "destination_login"),
        Error::AgentUnavailable => (0, "agent_unavailable"),
        Error::AgentDenied => (0, "access_denied"),
        Error::AgentVersion => (0, "version_mismatch"),
        Error::Timeout => (0, "timeout"),
        Error::Channel => (0, "channel"),
        _ => (0, "link_lost"),
    }
}

fn secret(error: &Error) -> Option<&'static str> {
    match error {
        Error::Jump { source, .. } => secret(source),
        Error::SecretRequired { kind, .. } => Some(match kind {
            SecretKind::Password => "password",
            SecretKind::Passphrase => "passphrase",
        }),
        _ => None,
    }
}
