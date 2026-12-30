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
    Key, Limits, Modifiers, PastePlan, ScreenUpdate, SessionState, Size, Terminal as Screen,
};
use serde_json::Value;
use tokio::{
    runtime::Runtime,
    sync::{OnceCell, RwLock, mpsc, oneshot, watch},
    task::AbortHandle,
    time::timeout,
};

use crate::{
    breaker::Ready,
    desk::Desk,
    lines::{Lines, Seat},
    people::{Crowd, attend, mark},
    readings::Readings,
    room::Room,
    store::{Path as Route, Refusal, Server, Store},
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
        /// Узел, на котором вход остановился: 0 — сам сервер.
        hop: usize,
    },
    /// Первые passed узлов пути из total ответили и приняли вход.
    Node {
        id: u64,
        serial: i64,
        passed: usize,
        total: usize,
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
    Racks {
        id: u64,
    },
    /// Прочитан каталог сервера или место в папках.
    Room {
        id: u64,
    },
    /// Журнал, открытый вблизи: новые строки, более старые или другое состояние.
    Journal {
        id: u64,
    },
    /// Новое показание экрана: журнал или нагрузка процесса.
    Reading {
        id: u64,
        key: String,
    },
    /// Рубильник: прочитанные планы или, при done, итог действия.
    Control {
        id: u64,
        serial: i64,
        done: bool,
        data: Value,
    },
    /// Кто-то пришёл, ушёл или сдвинулся.
    /// Изменилось то, что другие показывают в этой комнате.
    Shows {
        id: u64,
    },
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
    /// Итог правки предмета в комнате.
    Item {
        id: u64,
        item: String,
        error: &'static str,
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
    /// Для показа другим: он читает экран сам, сколько бы ни ждал клиент.
    stirred: watch::Sender<()>,
    reason: Mutex<&'static str>,
    /// При совместном доступе первым всегда берём screen.
    paste: Mutex<Option<Vec<u8>>>,
    task: Mutex<Option<AbortHandle>>,
}

impl Term {
    fn new(profile: u64, screen: Screen, input: mpsc::UnboundedSender<Input>) -> Self {
        Self {
            profile,
            screen: Mutex::new(screen),
            input,
            told: AtomicBool::new(false),
            stirred: watch::Sender::new(()),
            reason: Mutex::new(""),
            paste: Mutex::default(),
            task: Mutex::default(),
        }
    }

    pub fn screen(&self) -> MutexGuard<'_, Screen> {
        held(&self.screen)
    }

    pub fn reason(&self) -> &'static str {
        *held(&self.reason)
    }

    /// Сообщает об изменении один раз, пока клиент его не прочитал.
    fn tell(&self, name: &str, out: &Out) {
        self.stirred.send_replace(());
        if !self.told.swap(true, Ordering::AcqRel) {
            out.say(Event::Terminal { term: name.into() });
        }
    }

    pub fn stir(&self) -> watch::Receiver<()> {
        self.stirred.subscribe()
    }

    /// Оболочка без сервера для проверок.
    #[cfg(test)]
    pub fn blank(profile: u64) -> Arc<Self> {
        let screen = Screen::new(Size::new(80, 24), Limits::default()).unwrap();
        Arc::new(Self::new(profile, screen, mpsc::unbounded_channel().0))
    }

    #[cfg(test)]
    pub fn end(&self) {
        self.screen().disconnect();
        self.stirred.send_replace(());
    }

    fn enqueue(&self, screen: &mut Screen, bytes: Vec<u8>, name: &str, out: &Out) -> bool {
        if bytes.is_empty()
            || screen.state() != SessionState::Active
            || self.input.send(Input::Bytes(bytes)).is_err()
        {
            return false;
        }
        // Эхо может быть выключено. Тогда сервер не пришлёт обновление сам.
        if screen.scroll().offset > 0 {
            screen.scroll_to_bottom();
            self.tell(name, out);
        }
        true
    }

    fn feed(&self, bytes: &[u8]) -> Vec<u8> {
        let mut screen = self.screen();
        let before = screen.modes();
        screen.feed(bytes);
        let after = screen.modes();
        // Могла смениться программа или способ передачи многострочного текста.
        if before.bracketed_paste != after.bracketed_paste
            || before.alternate_screen != after.alternate_screen
        {
            *held(&self.paste) = None;
        }
        screen.take_responses()
    }
}

pub(crate) struct Open {
    pub remote: Arc<RwLock<Remote>>,
    pub attempt: Attempt,
    /// Канал файлов и домашняя папка. Открываются при первой просьбе.
    pub files: Arc<OnceCell<(Machine, String)>>,
    pub world: Arc<Mutex<World>>,
    pub racks: Arc<Mutex<Value>>,
    pub room: Arc<Mutex<Room>>,
    pub readings: Arc<Mutex<Readings>>,
    pub control: Arc<Ready>,
    pub crowd: Arc<Crowd>,
    lines: Arc<Lines>,
    /// Для нового входа после установки, чтобы не спрашивать пароль второй раз. Живёт вместе с соединением.
    secrets: Secrets,
    /// Промежуточные записи, через которые вошли. Новый вход идёт тем же путём.
    hops: Vec<u64>,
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
    pub racks: Option<AbortHandle>,
    /// Каталог и папки комнаты, в которой стоит человек.
    pub room: Option<AbortHandle>,
    /// Журналы и нагрузка процессов этой комнаты.
    pub readings: Option<AbortHandle>,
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
            &self.racks,
            &self.room,
            &self.readings,
            &self.attend,
            &self.work,
        ];
        for task in tasks.into_iter().flatten() {
            task.abort();
        }
    }
}

struct Seen {
    fingerprint: String,
    /// Запись и её узел. У составленного пути переход принадлежит другой записи.
    owner: (u64, usize),
    host: String,
    port: u16,
}

/// Общее состояние движка и его задач.
pub(crate) struct Shared {
    handle: tokio::runtime::Handle,
    pub version: Version,
    out: Out,
    pub store: Mutex<Option<Store>>,
    pub slots: Mutex<HashMap<u64, Slot>>,
    pub desk: Mutex<Desk>,
    pub local: OnceCell<Machine>,
    /// О панели или копировании уже сообщено, клиент ещё не прочитал.
    told: [AtomicBool; 3],
    /// Последний ключ, который показал сервер: (запись, узел пути) → отпечаток и узел, у которого его сохранить.
    seen: Mutex<HashMap<(u64, usize), Seen>>,
    mark: u64,
}

impl Drop for Shared {
    fn drop(&mut self) {
        // russh отправляет Close через tokio::spawn даже из деструктора потока.
        let _scope = self.handle.enter();
        held(&self.slots).clear();
        *held(&self.desk) = Desk::new();
    }
}

pub struct Engine {
    pub(crate) access: Mutex<crate::access::Access>,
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
            handle: runtime.handle().clone(),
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
            access: Mutex::default(),
            shared: Arc::new(shared),
            events,
            terms: HashMap::new(),
            count: 0,
            runtime,
        })
    }

    pub fn open(&self, dir: &Path, with_gate: bool) -> Result<(), String> {
        let store = Store::open(dir)?;
        if with_gate {
            held(&self.access).start(dir, self.shared.version.clone(), &store);
        }
        *held(&self.shared.store) = Some(store);
        Ok(())
    }

    /// Закрываем вместе с личным runtime даже задачи, которые ещё не получили слот.
    /// Старые очередь событий, SFTP, подтверждения и подсистемы не перейдут в новый интерфейс.
    pub fn leave(&mut self) -> Result<(), String> {
        let mut next = Self::new(env!("CARGO_PKG_VERSION"))?;
        held(&self.access).leave();
        std::mem::swap(&mut self.access, &mut next.access);
        *held(&next.shared.store) = held(&self.shared.store).take();
        let old = std::mem::replace(self, next);
        drop(old.shared);
        old.runtime.shutdown_timeout(Duration::from_secs(2));
        Ok(())
    }

    pub fn personal(&self) -> (usize, usize) {
        let mut ids = std::collections::HashSet::new();
        let active = self
            .terms
            .values()
            .filter(|term| held(&term.task).is_some())
            .inspect(|t| {
                ids.insert(t.profile);
            })
            .count();
        (active, ids.len())
    }

    /// Не больше limit событий за раз, чтобы поток вывода не занял весь кадр.
    pub fn poll(&self, limit: usize) -> Vec<Event> {
        let out: Vec<_> = self.events.try_iter().take(limit).collect();
        for event in &out {
            match event {
                Event::Link {
                    id,
                    serial,
                    event: "basic" | "shared",
                    ..
                } => {
                    let slots = held(&self.shared.slots);
                    if let Some(open) = slots.get(id).and_then(|s| s.open.as_ref())
                        && open.hops.is_empty()
                        && let Some(server) =
                            held(&self.shared.store).as_ref().and_then(|s| s.find(*id))
                    {
                        held(&self.access).verified(server, *serial, &open.secrets);
                    }
                }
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
                Event::Shows { id } => {
                    if let Some(crowd) = self.crowd(*id) {
                        crowd.painted.store(false, Ordering::Release);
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
        let mut locked = held(&self.shared.store);
        let Some(store) = locked.as_mut() else { return };
        let old = store.all().to_vec();
        if store.refresh() {
            for s in old {
                if !store.find(s.id).is_some_and(|n| {
                    n.name == s.name
                        && n.ai == s.ai
                        && n.about == s.about
                        && n.profile() == s.profile()
                }) {
                    held(&self.access).revoke(s.id);
                }
            }
            self.shared.out.say(Event::Profiles);
        }
    }

    /// Путь к записи через другие записи, см. store.rs.
    pub fn route(&self, id: u64, hops: &[u64]) -> Result<Route, &'static str> {
        held(&self.shared.store)
            .as_ref()
            .ok_or("profile")?
            .path(id, hops)
    }

    fn edit<T>(&self, edit: impl FnOnce(&mut Store) -> T) -> Option<T> {
        let out = edit(held(&self.shared.store).as_mut()?);
        self.shared.out.say(Event::Profiles);
        Some(out)
    }

    pub fn save(&self, server: Server) -> Result<u64, Refusal> {
        held(&self.access).revoke(server.id);
        self.edit(|s| s.save(server)).unwrap_or(Err(Refusal {
            field: "id",
            hop: 0,
            text: "Список серверов не загружен",
        }))
    }

    pub fn remove(&mut self, id: u64) -> bool {
        held(&self.access).revoke(id);
        self.disconnect(id);
        self.edit(|s| s.remove(id)).unwrap_or(false)
    }

    pub fn ask_host_key(&self, id: u64, hops: &[u64], secrets: Secrets) {
        let Ok(Route { server, from, .. }) = self.route(id, hops) else {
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
                    if let (Some(node), Some(owner)) = (server.hop(key.hop), from.get(key.hop)) {
                        let seen = Seen {
                            fingerprint: key.fingerprint.clone(),
                            owner: *owner,
                            host: node.host.clone(),
                            port: node.port,
                        };
                        held(&shared.seen).insert((id, key.hop), seen);
                    }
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
        let owner = match held(&self.shared.seen).get(&(id, hop)) {
            Some(seen) if seen.fingerprint == fingerprint => {
                (seen.owner, seen.host.clone(), seen.port)
            }
            _ => return false,
        };
        let ((id, hop), host, port) = owner;
        held(&self.access).revoke(id);
        self.edit(|s| {
            // Запись могли поправить, пока пользователь сверял ключ: к новому адресу он не относится.
            s.find(id)
                .and_then(|server| server.hop(hop))
                .is_some_and(|node| node.host == host && node.port == port)
                && s.trust(id, hop, fingerprint)
        })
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

    pub fn connect(&self, id: u64, hops: &[u64], serial: i64, secrets: Secrets) {
        self.connect_inner(id, hops, serial, secrets, true);
    }

    fn connect_inner(&self, id: u64, hops: &[u64], serial: i64, secrets: Secrets, personal: bool) {
        let Route { server, hops, .. } = match self.route(id, hops) {
            Ok(route) => route,
            Err(event) => {
                return self.shared.out.say(Event::Link {
                    id,
                    serial,
                    event,
                    hop: 0,
                });
            }
        };
        let shared = self.shared.clone();
        held(&self.access).login(&server, personal && hops.is_empty(), serial, &secrets);
        // Прежнее соединение этой записи закрывается: второго входа под тем же номером нет.
        let _scope = self.runtime.enter();
        held(&shared.slots).remove(&id);
        let task = self.runtime.spawn(async move {
            match enter(&shared, &server, serial, secrets.clone()).await {
                Ok((remote, attempt, event)) => {
                    let version = shared.version.clone();
                    let open = Open::new(remote, attempt, server, version, secrets, hops);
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
                            hops,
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
                        None => Event::Link {
                            id,
                            serial,
                            event,
                            hop,
                        },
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
        let (secrets, hops) = held(&self.shared.slots)
            .get(&id)
            .and_then(|slot| slot.open.as_ref().or(slot.stuck.as_ref()))
            .map(|open| (open.secrets.clone(), open.hops.clone()))
            .unwrap_or_default();
        for (name, term) in &self.terms {
            if term.profile == id && held(&term.task).is_some() {
                self.shared.out.say(Event::TerminalEnd {
                    term: name.clone(),
                    reason: "link_lost",
                });
            }
        }
        self.close_link(id);
        self.connect_inner(id, &hops, serial, secrets, false);
    }

    /// Отменяет вход или запрос ключа. О соединении, которое успело открыться, клиент ещё не знает: оно закрывается.
    pub fn cancel(&self, id: u64) {
        let _scope = self.runtime.enter();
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

    /// Личное отключение. Пароль остаётся в памяти, только если сервер открыт для ИИ.
    pub fn disconnect(&mut self, id: u64) {
        held(&self.access).left(id);
        self.close_link(id);
    }

    fn close_link(&mut self, id: u64) {
        let _scope = self.runtime.enter();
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
        let term = Arc::new(Term::new(id, screen, input));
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
        let mut screen = term.screen();
        let bytes = screen.encode_text(text);
        bytes.is_ok_and(|b| term.enqueue(&mut screen, b, name, &self.shared.out))
    }

    pub fn key(&self, name: &str, key: Key, modifiers: Modifiers) -> bool {
        let Some(term) = self.term(name) else {
            return false;
        };
        let mut screen = term.screen();
        let bytes = screen.encode_key(key, modifiers);
        bytes.is_ok_and(|b| term.enqueue(&mut screen, b, name, &self.shared.out))
    }

    /// Одна строка уходит сразу, всё остальное ждёт подтверждения.
    pub fn paste(&self, name: &str, text: &str) -> Option<PastePlan> {
        let term = self.term(name)?;
        let mut screen = term.screen();
        // Каждый новый запрос заменяет предыдущий, даже если его отклонили.
        let mut pending = held(&term.paste);
        *pending = None;
        if term.input.is_closed() {
            return None;
        }
        let plan = screen.prepare_paste(text).ok()?;
        if plan.needs_confirmation {
            *pending = Some(plan.bytes.clone());
        } else if !term.enqueue(&mut screen, plan.bytes.clone(), name, &self.shared.out) {
            return None;
        }
        Some(plan)
    }

    pub fn confirm_paste(&self, name: &str, yes: bool) -> bool {
        let Some(term) = self.term(name) else {
            return false;
        };
        let mut screen = term.screen();
        let bytes = held(&term.paste).take();
        yes && bytes.is_some_and(|b| term.enqueue(&mut screen, b, name, &self.shared.out))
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

    /// Показывает терминал на мониторе комнаты всем, кто в ней. Печатать в него они не могут.
    pub fn show(&self, id: u64, monitor: &str, place: &str, term: &str) -> bool {
        let Some(term) = self.term(term).filter(|term| term.profile == id) else {
            return false;
        };
        let slots = held(&self.shared.slots);
        let Some(open) = slots.get(&id).and_then(|slot| slot.open.as_ref()) else {
            return false;
        };
        let (monitor, place) = (monitor.to_owned(), place.to_owned());
        open.crowd.show(&self.runtime, term, monitor, place)
    }

    pub fn hide(&self, id: u64, monitor: &str) {
        if let Some(open) = held(&self.shared.slots)
            .get(&id)
            .and_then(|slot| slot.open.as_ref())
        {
            open.crowd.hide(monitor);
        }
    }

    pub(crate) fn crowd(&self, id: u64) -> Option<Arc<Crowd>> {
        let slots = held(&self.shared.slots);
        Some(slots.get(&id)?.open.as_ref()?.crowd.clone())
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
        hops: Vec<u64>,
    ) -> Self {
        let remote = Arc::new(RwLock::new(remote));
        let lines = Lines::new(remote.clone(), attempt, server, version, secrets.clone());
        Self {
            remote,
            attempt,
            lines: Arc::new(lines),
            files: Arc::default(),
            world: Arc::default(),
            racks: Arc::default(),
            room: Arc::default(),
            readings: Arc::default(),
            control: Arc::default(),
            crowd: Arc::default(),
            secrets,
            hops,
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
            return self.out.say(Event::Link {
                id,
                serial,
                event,
                hop: 0,
            });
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
        self.out.say(Event::Link {
            id,
            serial,
            event,
            hop: 0,
        });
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
    let mut nodes = remote.passed();
    let mut last = remote.passed();
    let total = server.via.len() + 1;
    let step = |passed: usize| {
        shared.out.say(Event::Node {
            id,
            serial,
            passed,
            total,
        });
    };
    let mut told_nodes = 0;
    let told = async {
        // Узлы раньше фаз: о готовности цели нельзя узнать прежде, чем о пути к ней.
        loop {
            tokio::select! {
                biased;
                Ok(()) = nodes.changed() => {
                    let passed = *nodes.borrow_and_update();
                    if passed > told_nodes {
                        told_nodes = passed;
                        step(passed);
                    }
                }
                Ok(()) = phases.changed() => {
                    let event = match &*phases.borrow_and_update() {
                        Phase::CheckingAgent => "checking_agent",
                        Phase::AwaitingSnapshot => "awaiting_snapshot",
                        _ => continue,
                    };
                    shared.out.say(Event::Link { id, serial, event, hop: 0 });
                }
                else => std::future::pending::<()>().await,
            }
        }
    };
    let done = tokio::select! {
        biased;
        () = told => unreachable!("наблюдение за фазами не заканчивается"),
        done = remote.connect() => done,
    };
    // Отказ мог прийти тем же шагом, что и ответ узла перед ним.
    let passed = *last.borrow_and_update();
    if passed > told_nodes {
        step(passed);
    }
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
        let tasks = [slot.racks.take(), slot.room.take(), slot.readings.take()];
        for task in tasks.into_iter().flatten() {
            task.abort();
        }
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
                        let answer = term.feed(&bytes);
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
    *held(&term.paste) = None;
    *held(&term.reason) = reason;
    *held(&term.task) = None;
    term.stirred.send_replace(());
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
        Error::ForwardFailed => (0, "forward_failed"),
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

#[cfg(test)]
mod input_tests {
    use super::*;

    fn setup() -> (Engine, mpsc::UnboundedReceiver<Input>) {
        let mut engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let screen = Screen::new(
            Size {
                columns: 80,
                rows: 24,
            },
            Limits::default(),
        )
        .unwrap();
        let (input, inbox) = mpsc::unbounded_channel();
        engine
            .terms
            .insert("one".into(), Arc::new(Term::new(1, screen, input)));
        (engine, inbox)
    }

    #[test]
    fn only_the_current_paste_can_be_confirmed_once() {
        let (engine, mut input) = setup();
        assert!(
            engine
                .paste("one", "first\nsecond")
                .unwrap()
                .needs_confirmation
        );
        assert!(input.try_recv().is_err());
        assert!(!engine.paste("one", "now").unwrap().needs_confirmation);
        assert!(matches!(input.try_recv(), Ok(Input::Bytes(bytes)) if bytes == b"now"));
        assert!(!engine.confirm_paste("one", true));
        assert!(input.try_recv().is_err());
        engine.paste("one", "old\n").unwrap();
        engine.paste("one", "new\n").unwrap();
        assert!(engine.confirm_paste("one", true));
        assert!(!engine.confirm_paste("one", true));
        assert!(matches!(input.try_recv(), Ok(Input::Bytes(bytes)) if bytes == b"new\r"));
        assert!(input.try_recv().is_err());
    }

    #[test]
    fn old_bytes_are_never_sent_to_a_different_terminal_mode() {
        let (engine, mut input) = setup();
        for change in [b"\x1b[?2004h".as_slice(), b"\x1b[?1049h", b"\x1b[?2004l"] {
            engine.paste("one", "line\n").unwrap();
            engine.term("one").unwrap().feed(change);
            assert!(!engine.confirm_paste("one", true));
            assert!(input.try_recv().is_err());
        }
        engine.paste("one", "line\n").unwrap();
        engine.term("one").unwrap().screen().disconnect();
        assert!(!engine.confirm_paste("one", true));
        assert!(input.try_recv().is_err());
    }

    #[test]
    fn input_notifies_readers_even_if_the_program_does_not_echo() {
        let (engine, _input) = setup();
        let term = engine.term("one").unwrap();
        term.feed(&b"line\r\n".repeat(40));
        engine.scroll("one", 4);
        assert_eq!(term.screen().scroll().offset, 4);
        engine.poll(8);
        assert!(engine.text("one", "x"));
        assert_eq!(term.screen().scroll().offset, 0);
        assert!(matches!(engine.poll(8).as_slice(), [Event::Terminal { term }] if term == "one"));
        assert!(engine.text("one", "y"));
        assert!(engine.poll(8).is_empty());
    }

    #[test]
    fn refused_input_is_not_reported_as_accepted() {
        let (engine, input) = setup();
        engine.paste("one", "cancel\n").unwrap();
        assert!(!engine.confirm_paste("one", false));
        assert!(!engine.confirm_paste("one", true));
        drop(input);
        assert!(engine.paste("one", "closed").is_none());
    }
}
