//! Сохранённые серверы. Обычный файл JSON в каталоге данных клиента. Паролей в нём нет.

use std::{
    fs,
    io::Write,
    path::{Path as FilePath, PathBuf},
};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

const SCHEMA: &str = "rootrunner.servers.v1";
const FILE: &str = "servers.json";
const MOST_HOPS: usize = 4;
const MOST_SERVERS: usize = 500;
const FAILED: &str = "Не удалось записать список серверов на диск";

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Auth {
    #[default]
    Key,
    Password,
    KeyOnJump,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Node {
    pub host: String,
    pub port: u16,
    pub user: String,
    #[serde(default)]
    pub auth: Auth,
    #[serde(default)]
    pub key_file: String,
    /// Пусто, пока пользователь не сверил ключ сервера.
    #[serde(default)]
    pub fingerprint: String,
}

impl Node {
    pub fn label(&self) -> String {
        // Адрес IPv6 без скобок сливается с портом.
        if self.host.contains(':') {
            format!("{}@[{}]:{}", self.user, self.host, self.port)
        } else {
            format!("{}@{}:{}", self.user, self.host, self.port)
        }
    }

    fn check(&self, last: bool) -> Result<(), (&'static str, &'static str)> {
        let word =
            |s: &str| !s.is_empty() && !s.chars().any(|c| c.is_control() || c.is_whitespace());
        if !word(&self.host) || self.host.contains(['@', '/', '\\']) || self.host.len() > 253 {
            return Err(("host", "Нужен адрес сервера: имя или IP, без пробелов"));
        }
        if !word(&self.user) || self.user.contains(['@', '/', '\\', ':']) || self.user.len() > 128 {
            return Err(("user", "Нужно имя пользователя на сервере, без пробелов"));
        }
        if self.port == 0 {
            return Err(("port", "Порт от 1 до 65535"));
        }
        match self.auth {
            Auth::Password if self.key_file.is_empty() => Ok(()),
            Auth::Password => Err(("key_file", "При входе по паролю файл ключа не нужен")),
            Auth::Key if FilePath::new(&self.key_file).is_absolute() => Ok(()),
            Auth::Key => Err(("key_file", "Укажите полный путь к файлу ключа")),
            Auth::KeyOnJump if last && self.key_file.starts_with('/') => Ok(()),
            Auth::KeyOnJump => Err((
                "key_file",
                "Нужен полный путь к ключу на последнем промежуточном сервере",
            )),
        }
    }

    fn identity(&self) -> Value {
        let mut out = json!({"host": self.host, "port": self.port, "user": self.user});
        match self.auth {
            Auth::Key => out["identity_file"] = json!(self.key_file),
            Auth::Password => out["password"] = json!(true),
            Auth::KeyOnJump => out["identity_file_on_jump"] = json!(self.key_file),
        }
        if !self.fingerprint.is_empty() {
            out["host_key_sha256"] = json!(self.fingerprint);
        }
        out
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Server {
    #[serde(default)]
    pub id: u64,
    #[serde(default)]
    pub name: String,
    #[serde(flatten)]
    pub node: Node,
    #[serde(default)]
    pub via: Vec<Node>,
    /// Время последнего удачного входа, секунды UTC. 0 — входа не было.
    #[serde(default)]
    pub checked_at: i64,
    #[serde(default)]
    pub ai: bool,
    #[serde(default)]
    pub about: String,
}

impl Server {
    /// Узел 0 — сам сервер, 1…4 — переходы по порядку.
    pub fn hop(&self, hop: usize) -> Option<&Node> {
        if hop == 0 {
            Some(&self.node)
        } else {
            self.via.get(hop - 1)
        }
    }

    fn hop_mut(&mut self, hop: usize) -> Option<&mut Node> {
        if hop == 0 {
            Some(&mut self.node)
        } else {
            self.via.get_mut(hop - 1)
        }
    }

    pub fn route(&self) -> String {
        if self.via.is_empty() {
            "напрямую".into()
        } else {
            let hosts: Vec<_> = self.via.iter().map(|n| n.host.as_str()).collect();
            format!("через {}", hosts.join(" → "))
        }
    }

    /// Профиль в том виде, в каком его проверяет и принимает ядро.
    pub fn profile(&self) -> Vec<u8> {
        let mut out = self.node.identity();
        out["id"] = json!(self.id);
        out["via"] = self.via.iter().map(Node::identity).collect();
        out.to_string().into_bytes()
    }
}

/// Путь к серверу, собранный из сохранённых записей. Сами записи он не меняет.
#[derive(Clone, Debug)]
pub struct Path {
    /// Запись цели с маршрутом этого пути. По ней идёт вход.
    pub server: Server,
    /// Выбранные промежуточные записи. Пусто — маршрут самой цели.
    pub hops: Vec<u64>,
    /// Узел пути → запись и её узел, откуда он взят. Место 0 — цель, дальше переходы по порядку.
    pub from: Vec<(u64, usize)>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Saved {
    schema: String,
    next: u64,
    servers: Vec<Server>,
}

#[derive(Debug, PartialEq, Eq)]
pub struct Refusal {
    pub field: &'static str,
    /// Узел, к которому относится ошибка.
    pub hop: usize,
    pub text: &'static str,
}

pub struct Store {
    path: PathBuf,
    next: u64,
    servers: Vec<Server>,
}

fn blocked(path: &FilePath, id: u64) -> PathBuf {
    path.with_file_name(format!("ai-{id}.disabled"))
}

impl Store {
    /// Повреждённый файл не перезаписывается: пользователь может его починить или убрать сам.
    pub fn open(dir: &FilePath) -> Result<Self, String> {
        let mut store = Self {
            path: dir.join(FILE),
            next: 1,
            servers: Vec::new(),
        };
        if !store.load()? {
            fs::create_dir_all(dir).map_err(|_| "нет доступа к каталогу данных".to_string())?;
        }
        Ok(store)
    }

    /// Ложь — файла нет, в памяти всё остаётся как было.
    fn load(&mut self) -> Result<bool, String> {
        let text = match fs::read_to_string(&self.path) {
            Ok(text) => text,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(false),
            Err(_) => return Err("файл со списком серверов не читается".into()),
        };
        let saved: Saved = serde_json::from_str(&text)
            .map_err(|_| "файл со списком серверов повреждён".to_string())?;
        let unique = saved.servers.iter().enumerate().all(|(k, s)| {
            s.id > 0 && s.id < saved.next && !saved.servers[..k].iter().any(|o| o.id == s.id)
        });
        let valid = saved.servers.len() <= MOST_SERVERS
            && saved.servers.iter().all(|s| {
                s.via.len() <= MOST_HOPS
                    && s.about.len() <= 2048
                    && s.node.check(!s.via.is_empty()).is_ok()
                    && s.via.iter().all(|n| n.check(false).is_ok())
            });
        if saved.schema != SCHEMA || !unique || !valid || saved.next == 0 || saved.next == u64::MAX
        {
            return Err("файл со списком серверов в неизвестном формате".into());
        }
        self.next = saved.next;
        self.servers = saved.servers;
        for server in &mut self.servers {
            if server.ai && !matches!(blocked(&self.path, server.id).try_exists(), Ok(false)) {
                server.ai = false;
            }
        }
        Ok(true)
    }

    /// Список мог поменять второй запущенный RootRunner. Правда — список стал другим.
    pub fn refresh(&mut self) -> bool {
        let old = self.servers.clone();
        if !matches!(self.load(), Ok(true)) {
            self.servers.clear();
        }
        self.servers != old
    }

    /// Правка идёт поверх того, что сейчас на диске, и одна за раз: программу могли запустить дважды.
    fn begin(&mut self) -> Result<fs::File, &'static str> {
        let lock = fs::File::create(self.path.with_extension("lock")).map_err(|_| FAILED)?;
        let mut tries = 0;
        while lock.try_lock().is_err() {
            tries += 1;
            if tries > 100 {
                return Err(FAILED);
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        self.load().map_err(|_| FAILED)?;
        Ok(lock)
    }

    pub fn all(&self) -> &[Server] {
        &self.servers
    }

    pub fn find(&self, id: u64) -> Option<&Server> {
        self.servers.iter().find(|s| s.id == id)
    }

    /// Путь к записи id через записи hops. Без hops это маршрут самой записи. До первой записи пути идут по её
    /// собственному маршруту, до каждой следующей — от предыдущей, а сохранённый маршрут следующих не нужен.
    pub fn path(&self, id: u64, hops: &[u64]) -> Result<Path, &'static str> {
        let mut server = self.find(id).ok_or("profile")?.clone();
        let own = |id: u64, via: usize| (1..=via).map(move |hop| (id, hop));
        let mut from = vec![(id, 0)];
        if let Some(first) = hops.first() {
            if hops.contains(&id) || hops.iter().enumerate().any(|(k, h)| hops[..k].contains(h)) {
                return Err("route_loop");
            }
            let first = self.find(*first).ok_or("profile")?;
            server.via = first.via.clone();
            from.extend(own(first.id, first.via.len()));
            for hop in hops {
                server
                    .via
                    .push(self.find(*hop).ok_or("profile")?.node.clone());
                from.push((*hop, 0));
            }
        } else {
            from.extend(own(id, server.via.len()));
        }
        if server.via.len() > MOST_HOPS {
            return Err("route_long");
        }
        // Ключ на переходе хранится у последнего сервера перед целью, вести дальше таким входом нельзя.
        if server.via.iter().any(|node| node.auth == Auth::KeyOnJump) {
            return Err("route_key");
        }
        if server.node.auth == Auth::KeyOnJump && server.via.is_empty() {
            return Err("profile");
        }
        Ok(Path {
            server,
            hops: hops.to_vec(),
            from,
        })
    }

    // Отзыв уже исполнен в памяти. Если замена JSON сорвётся (или процесс
    // оборвётся), старый флажок не должен открыть сервер при следующем запуске.
    // Снять запрет может только новое явное разрешение после успешной записи.
    fn block(&self, id: u64) -> Result<(), &'static str> {
        if self.find(id).is_some_and(|s| s.ai) {
            fs::File::create(blocked(&self.path, id))
                .and_then(|f| f.sync_all())
                .map_err(|_| "Доступ закрыт до выхода. Не удалось записать запрет на диск")?;
        }
        Ok(())
    }

    /// Новая запись при id = 0, иначе замена существующей.
    /// Отпечаток остаётся, только пока адрес и порт узла прежние.
    pub fn save(&mut self, mut server: Server) -> Result<u64, Refusal> {
        self.block(server.id).map_err(|text| Refusal {
            field: "id",
            hop: 0,
            text,
        })?;
        let hops = server.via.len();
        if hops > MOST_HOPS {
            return Err(Refusal {
                field: "via",
                hop: 0,
                text: "Не больше четырёх промежуточных серверов",
            });
        }
        for hop in (1..=hops).chain([0]) {
            let node = server.hop(hop).expect("узел только что посчитан");
            node.check(hop == 0 && hops > 0)
                .map_err(|(field, text)| Refusal { field, hop, text })?;
        }
        let _turn = self.begin().map_err(|text| Refusal {
            field: "id",
            hop: 0,
            text,
        })?;
        server.name = server
            .name
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .take(80)
            .collect();
        let old = if server.id == 0 {
            None
        } else {
            self.find(server.id).cloned()
        };
        if server.id != 0 && old.is_none() {
            return Err(Refusal {
                field: "id",
                hop: 0,
                text: "Этой записи больше нет",
            });
        }
        if old.is_none() && self.servers.len() >= MOST_SERVERS {
            return Err(Refusal {
                field: "id",
                hop: 0,
                text: "Список серверов заполнен",
            });
        }
        // Форма не решает, какому ключу верить: отпечаток меняют только trust и forget.
        let known: Vec<Node> = old
            .iter()
            .flat_map(|s| std::iter::once(&s.node).chain(&s.via))
            .cloned()
            .collect();
        for hop in 0..=hops {
            let node = server.hop_mut(hop).expect("узел только что посчитан");
            node.fingerprint = known
                .iter()
                .find(|n| n.host == node.host && n.port == node.port)
                .map(|n| n.fingerprint.clone())
                .unwrap_or_default();
        }
        server.ai = false;
        server.about = old.as_ref().map(|s| s.about.clone()).unwrap_or_default();
        server.checked_at = old
            .as_ref()
            .filter(|s| s.node.host == server.node.host && s.node.port == server.node.port)
            .map_or(0, |s| s.checked_at);
        self.commit(
            |servers, next| match servers.iter_mut().find(|s| s.id == server.id) {
                Some(place) => {
                    *place = server.clone();
                    server.id
                }
                None => {
                    let id = *next;
                    *next += 1;
                    servers.push(Server {
                        id,
                        ..server.clone()
                    });
                    id
                }
            },
        )
        .map_err(|text| Refusal {
            field: "id",
            hop: 0,
            text,
        })
    }

    pub fn remove(&mut self, id: u64) -> bool {
        let Ok(_turn) = self.block(id).and_then(|_| self.begin()) else {
            return false;
        };
        self.find(id).is_some()
            && self
                .commit(|servers, _| servers.retain(|s| s.id != id))
                .is_ok()
    }

    /// Отпечаток относится к адресу, который видел пользователь. Если его успели поменять, он не сохраняется.
    pub fn trust(&mut self, id: u64, hop: usize, fingerprint: &str) -> bool {
        let place = |s: &Self| {
            let node = s.find(id)?.hop(hop)?;
            Some((node.host.clone(), node.port))
        };
        let seen = place(self);
        let Ok(_turn) = self.block(id).and_then(|_| self.begin()) else {
            return false;
        };
        seen.is_some()
            && seen == place(self)
            && self.change(id, |s| {
                s.ai = false;
                s.hop_mut(hop).map(|n| n.fingerprint = fingerprint.into())
            })
    }

    /// Не выдаём доступ по старой карточке после внешней замены адреса или маршрута.
    pub fn access(&mut self, id: u64, on: bool, about: Option<String>) -> Result<(), &'static str> {
        let before = self.find(id).cloned().ok_or("Запись сервера исчезла")?;
        self.block(id)?;
        let _turn = self.begin()?;
        let Some(now) = self.find(id) else {
            return Err(FAILED);
        };
        if now.profile() != before.profile() || now.name != before.name || now.about != before.about
        {
            return Err("Запись изменилась. Проверьте сервер и повторите выбор");
        }
        if self.change(id, |s| {
            s.ai = on;
            if let Some(text) = &about {
                s.about.clone_from(text);
            }
            Some(())
        }) {
            if on
                && let Err(e) = fs::remove_file(blocked(&self.path, id))
                && e.kind() != std::io::ErrorKind::NotFound
            {
                return Err(FAILED);
            }
            Ok(())
        } else {
            Err(FAILED)
        }
    }

    pub fn checked(&mut self, id: u64, at: i64) -> bool {
        let Ok(_turn) = self.begin() else {
            return false;
        };
        self.change(id, |s| {
            s.checked_at = at;
            Some(())
        })
    }

    fn change(&mut self, id: u64, edit: impl Fn(&mut Server) -> Option<()>) -> bool {
        self.commit(|servers, _| {
            servers
                .iter_mut()
                .find(|s| s.id == id)
                .and_then(&edit)
                .is_some()
        })
        .unwrap_or(false)
    }

    /// Сначала новый файл целиком на диске, потом замена. Сбой посередине оставляет прежний список.
    fn commit<T>(
        &mut self,
        edit: impl FnOnce(&mut Vec<Server>, &mut u64) -> T,
    ) -> Result<T, &'static str> {
        let mut servers = self.servers.clone();
        let mut next = self.next;
        let out = edit(&mut servers, &mut next);
        let saved = Saved {
            schema: SCHEMA.into(),
            next,
            servers,
        };
        let text = serde_json::to_string_pretty(&saved).map_err(|_| FAILED)?;
        let draft = self.path.with_extension("json.new");
        let write = || -> std::io::Result<()> {
            let mut file = fs::File::create(&draft)?;
            file.write_all(text.as_bytes())?;
            file.sync_all()?;
            drop(file);
            fs::rename(&draft, &self.path)
        };
        write().map_err(|_| FAILED)?;
        self.servers = saved.servers;
        self.next = next;
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key() -> String {
        if cfg!(windows) {
            "C:\\keys\\demo".into()
        } else {
            "/keys/demo".into()
        }
    }

    fn node(host: &str) -> Node {
        Node {
            host: host.into(),
            port: 22,
            user: "demo".into(),
            key_file: key(),
            ..Node::default()
        }
    }

    fn server(host: &str) -> Server {
        Server {
            id: 0,
            name: " Мой\tсервер ".into(),
            node: node(host),
            via: vec![],
            checked_at: 7,
            ai: false,
            about: String::new(),
        }
    }

    #[test]
    fn records_survive_restart_and_ids_are_never_reused() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = Store::open(dir.path()).unwrap();
        let first = store.save(server("a.example")).unwrap();
        let second = store.save(server("b.example")).unwrap();
        assert!(store.remove(second));
        let mut store = Store::open(dir.path()).unwrap();
        assert_eq!(store.all().len(), 1);
        let kept = store.find(first).unwrap();
        assert_eq!((kept.name.as_str(), kept.checked_at), ("Мойсервер", 0));
        assert_eq!(store.save(server("c.example")).unwrap(), second + 1);
    }

    #[test]
    fn two_running_programs_do_not_lose_each_others_records() {
        let dir = tempfile::tempdir().unwrap();
        let mut one = Store::open(dir.path()).unwrap();
        let first = one.save(server("a.example")).unwrap();
        let mut two = Store::open(dir.path()).unwrap();
        let second = two.save(server("b.example")).unwrap();
        // Первое окно ещё не знает о второй записи.
        let third = one.save(server("c.example")).unwrap();
        assert!(first < second && second < third);
        assert!(one.checked(first, 5) && two.trust(second, 0, "SHA256:seen"));
        assert!(one.refresh() && !one.refresh() && !two.refresh());
        assert_eq!(one.all(), two.all());
        assert_eq!(one.all().len(), 3);
        // Адрес поменяли в другом окне: ключ, показанный для прежнего, к новому не относится.
        let mut moved = one.find(second).unwrap().clone();
        moved.node.host = "other.example".into();
        one.save(moved).unwrap();
        assert!(!two.trust(second, 0, "SHA256:old"));
        assert!(two.remove(first) && one.find(first).is_some() && !one.remove(first));

        let hands: Vec<_> = (0..8)
            .map(|k| {
                let dir = dir.path().to_path_buf();
                std::thread::spawn(move || {
                    let mut store = Store::open(&dir).unwrap();
                    store.save(server(&format!("host-{k}.example"))).is_ok()
                })
            })
            .collect();
        assert!(hands.into_iter().all(|hand| hand.join().unwrap()));
        assert!(one.refresh());
        assert_eq!(one.all().len(), 10);
    }

    #[test]
    fn a_fingerprint_belongs_to_its_address_and_only_trust_can_set_it() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = Store::open(dir.path()).unwrap();
        let mut asked = server("a.example");
        asked.node.fingerprint = "SHA256:from-form".into();
        let id = store.save(asked).unwrap();
        assert_eq!(store.find(id).unwrap().node.fingerprint, "");
        assert!(store.trust(id, 0, "SHA256:seen"));
        let mut renamed = store.find(id).unwrap().clone();
        renamed.name = "Другое".into();
        renamed.node.user = "root".into();
        store.save(renamed.clone()).unwrap();
        assert_eq!(store.find(id).unwrap().node.fingerprint, "SHA256:seen");
        renamed.node.host = "b.example".into();
        store.save(renamed).unwrap();
        assert_eq!(store.find(id).unwrap().node.fingerprint, "");
        assert!(!store.trust(id, 1, "SHA256:seen") && !store.trust(99, 0, "SHA256:seen"));
    }

    #[test]
    fn errors_name_the_field_and_the_hop() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = Store::open(dir.path()).unwrap();
        let mut bad = server("a.example");
        bad.via = vec![node("jump.example"), node("bad host")];
        let refusal = store.save(bad.clone()).unwrap_err();
        assert_eq!((refusal.field, refusal.hop), ("host", 2));
        bad.via.truncate(1);
        bad.node.auth = Auth::KeyOnJump;
        assert_eq!(store.save(bad.clone()).unwrap_err().field, "key_file");
        bad.node.key_file = "/home/demo/.ssh/id".into();
        let id = store.save(bad.clone()).unwrap();
        let profile: Value = serde_json::from_slice(&store.find(id).unwrap().profile()).unwrap();
        assert_eq!(profile["identity_file_on_jump"], "/home/demo/.ssh/id");
        assert_eq!(profile["via"][0]["identity_file"], json!(key()));
        assert!(profile.get("host_key_sha256").is_none());
        bad.via.clear();
        assert_eq!(store.save(bad).unwrap_err().field, "key_file");
    }

    #[test]
    fn a_path_is_built_from_records_and_never_changes_them() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = Store::open(dir.path()).unwrap();
        let mut office = server("office.example");
        office.via = vec![node("vpn.example")];
        let office = store.save(office).unwrap();
        let relay = store.save(server("relay.example")).unwrap();
        let mut base = server("base.example");
        base.via = vec![node("old.example")];
        let base = store.save(base).unwrap();
        assert!(store.trust(office, 1, "SHA256:vpn") && store.trust(office, 0, "SHA256:office"));
        let before = store.all().to_vec();
        let hosts = |path: &Path| {
            let via = path.server.via.iter().map(|n| n.host.clone());
            via.chain([path.server.node.host.clone()])
                .collect::<Vec<_>>()
        };

        let own = store.path(base, &[]).unwrap();
        assert_eq!(hosts(&own), ["old.example", "base.example"]);
        assert_eq!(own.from, [(base, 0), (base, 1)]);

        // Свой маршрут есть только у первого сервера пути, у цели и остальных его заменяет выбранный.
        let path = store.path(base, &[office, relay]).unwrap();
        assert_eq!(
            hosts(&path),
            [
                "vpn.example",
                "office.example",
                "relay.example",
                "base.example"
            ]
        );
        assert_eq!(path.from, [(base, 0), (office, 1), (office, 0), (relay, 0)]);
        assert_eq!(path.server.via[0].fingerprint, "SHA256:vpn");
        assert_eq!((path.server.id, path.hops), (base, vec![office, relay]));
        assert_eq!(store.all(), before);

        let refusal = |id, hops: &[u64]| store.path(id, hops).unwrap_err();
        assert_eq!(refusal(base, &[base]), "route_loop");
        assert_eq!(refusal(base, &[office, office]), "route_loop");
        assert_eq!(refusal(base, &[99]), "profile");
        assert_eq!(refusal(99, &[]), "profile");
    }

    #[test]
    fn a_path_keeps_the_limits_of_a_saved_route() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = Store::open(dir.path()).unwrap();
        let mut far = server("far.example");
        far.via = (0..4).map(|k| node(&format!("jump-{k}.example"))).collect();
        let far = store.save(far).unwrap();
        let goal = store.save(server("goal.example")).unwrap();
        assert_eq!(store.path(goal, &[far]).unwrap_err(), "route_long");
        let mut inner = server("inner.example");
        inner.via = vec![node("jump.example")];
        inner.node.auth = Auth::KeyOnJump;
        inner.node.key_file = "/home/demo/.ssh/id".into();
        let inner = store.save(inner).unwrap();
        assert_eq!(store.path(goal, &[inner]).unwrap_err(), "route_key");
        assert!(store.path(inner, &[goal]).is_ok());
    }

    #[test]
    fn a_damaged_file_is_reported_and_left_alone() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        for text in ["{", "{\"schema\":\"other\",\"next\":1,\"servers\":[]}"] {
            fs::write(&path, text).unwrap();
            assert!(Store::open(dir.path()).is_err());
            assert_eq!(fs::read_to_string(&path).unwrap(), text);
        }
    }
}
