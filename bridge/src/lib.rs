//! Класс Godot поверх движка. Здесь только перевод значений, правила живут в engine и store.
//! Методы и события описаны в README.md рядом.

mod access;
mod breaker;
mod desk;
mod engine;
mod lines;
mod people;
mod racks;
mod readings;
mod room;
mod screen;
mod store;
#[cfg(windows)]
mod window;
mod world;

use std::path::Path;

use godot::prelude::*;
use rootrunner_core::{
    agent::{
        Access, ItemEdit, Person, Pose, Presence, ProjectEdit, Run, Source, SourceKind, Stance,
    },
    ssh::Secrets,
};
use rootrunner_guide::{Catalog, Handbook, TRAINING_EXAMPLE_LABEL};
use rootrunner_terminal::{CellPos, Key, Modifiers, ScreenUpdate, SessionState, Size, Snapshot};

use engine::{Engine, Event, held};
use serde_json::Value;
use store::{Auth, Node, Refusal, Server};

struct RootRunner;

// SAFETY: точка входа расширения, требования описаны в godot-rust. Вызовы Windows изолированы в window.rs.
#[gdextension]
unsafe impl ExtensionLibrary for RootRunner {}

/// Событий за кадр. Остальные придут в следующем.
const EVENTS: usize = 256;
const TOPICS: [(&str, &str); 8] = [
    ("system", "Система"),
    ("processes", "Процессы"),
    ("services", "Службы"),
    ("journal", "Журналы"),
    ("storage", "Диски и место"),
    ("files", "Файлы"),
    ("text", "Поиск и текст"),
    ("containers", "Контейнеры"),
];

#[derive(GodotClass)]
#[class(init, base=RefCounted)]
struct RootRunnerCore {
    engine: Option<Engine>,
    desktop: bool,
    #[cfg(windows)]
    instance: Option<window::Instance>,
    guide: Option<(Catalog, Handbook)>,
    base: Base<RefCounted>,
}

fn number(id: &GString) -> u64 {
    id.to_string().parse().unwrap_or(0)
}

fn numbers(ids: &PackedStringArray) -> Vec<u64> {
    ids.as_slice().iter().map(number).collect()
}

fn name(id: u64) -> GString {
    GString::from(&id.to_string())
}

fn text(data: &VarDictionary, key: &str) -> String {
    data.get(key)
        .and_then(|v| v.try_to::<GString>().ok())
        .map(|s| s.to_string().trim().to_string())
        .unwrap_or_default()
}

/// Число из формы приходит целым, дробным или строкой.
fn integer(data: &VarDictionary, key: &str) -> Option<i64> {
    let value = data.get(key)?;
    value
        .try_to::<i64>()
        .ok()
        .or_else(|| value.try_to::<f64>().ok().map(|v| v as i64))
        .or_else(|| {
            value
                .try_to::<GString>()
                .ok()?
                .to_string()
                .trim()
                .parse()
                .ok()
        })
}

fn flag(data: &VarDictionary, key: &str) -> bool {
    data.get(key).is_some_and(|v| v.booleanize())
}

fn source_of(data: &VarDictionary) -> Option<Source> {
    Some(Source {
        kind: SourceKind::parse(&text(data, "kind"))?,
        name: text(data, "name"),
        path: Some(text(data, "path")).filter(|path| !path.is_empty()),
    })
}

/// Предмет комнаты из сцены: место в метрах, поворот в градусах. Незнакомый вид источника не превращается в свободный предмет.
fn item_edit(data: &VarDictionary) -> Option<ItemEdit> {
    let source = data
        .get("source")
        .and_then(|v| v.try_to::<VarDictionary>().ok())
        .filter(|source| !source.is_empty());
    let source = match source {
        Some(source) => Some(source_of(&source)?),
        None => None,
    };
    let at: Vector3 = data.get("at")?.try_to().ok()?;
    if !at.is_finite() {
        return None;
    }
    Some(ItemEdit {
        id: text(data, "id"),
        project: text(data, "project"),
        kind: text(data, "kind"),
        look: text(data, "look"),
        view: text(data, "view"),
        source,
        mark: integer(data, "mark").and_then(|v| u64::try_from(v).ok()),
        pose: Pose {
            position_mm: [at.x, at.y, at.z].map(|v| (v * 1000.0).round() as i32),
            yaw_deg: integer(data, "yaw").unwrap_or(0).rem_euclid(360) as u16,
        },
        base: integer(data, "base").unwrap_or(0).max(0) as u64,
        gentle: false,
    })
}

/// Угол в десятых долях градуса.
fn tenths(angle: f32) -> i16 {
    let turn = std::f32::consts::TAU;
    let angle = angle - turn * (angle / turn).round();
    (angle.to_degrees() * 10.0).round().clamp(-1800.0, 1800.0) as i16
}

fn angle(tenths: i16) -> f32 {
    (f32::from(tenths) / 10.0).to_radians()
}

/// Метры и радианы сцены в целые сообщения.
fn presence(data: &VarDictionary) -> Presence {
    let stance = data
        .get("stance")
        .and_then(|v| v.try_to::<VarDictionary>().ok())
        .filter(|stance| !stance.is_empty())
        .map(|stance| {
            let get = |key| stance.get(key).unwrap_or_default();
            let at: Vector3 = get("at").try_to().unwrap_or_default();
            let look: Vector2 = get("look").try_to().unwrap_or_default();
            let yaw: f64 = get("yaw").try_to().unwrap_or_default();
            Stance {
                at_mm: [at.x, at.y, at.z].map(|v| (v * 1000.0).round() as i32),
                yaw: tenths(yaw as f32),
                look: [tenths(look.x), tenths(look.y)],
                low: flag(&stance, "low"),
                typing: flag(&stance, "typing"),
                seat: integer(&stance, "seat").and_then(|v| u16::try_from(v).ok()),
                sat: flag(&stance, "sat"),
                act: text(&stance, "act"),
                acts: integer(&stance, "acts").unwrap_or(0) as u32,
                model: text(&stance, "model"),
                mood: text(&stance, "mood"),
            }
        });
    Presence {
        name: text(data, "name"),
        tint: integer(data, "tint").unwrap_or(0).clamp(0, 255) as u8,
        place: text(data, "place"),
        terminal: flag(data, "terminal"),
        stance,
    }
}

fn person_out(person: &Person) -> VarDictionary {
    let about = &person.about;
    let mut out = vdict! {
        "id" => person.id as i64, "account" => person.account.as_str(), "you" => person.you, "quiet" => person.quiet,
        "name" => about.name.as_str(), "tint" => i64::from(about.tint), "place" => about.place.as_str(), "terminal" => about.terminal,
    };
    let mut stance = VarDictionary::new();
    if let Some(s) = &about.stance {
        let [x, y, z] = s.at_mm.map(|v| v as f32 / 1000.0);
        stance = vdict! {
            "at" => Vector3::new(x, y, z), "yaw" => angle(s.yaw), "look" => Vector2::new(angle(s.look[0]), angle(s.look[1])),
            "low" => s.low, "typing" => s.typing, "seat" => s.seat.map_or(-1, i64::from), "sat" => s.sat, "act" => s.act.as_str(), "acts" => i64::from(s.acts),
            "model" => s.model.as_str(), "mood" => s.mood.as_str(),
        };
    }
    out.set("stance", &stance);
    out
}

fn node(data: &VarDictionary) -> Node {
    let auth = match text(data, "auth").as_str() {
        "password" => Auth::Password,
        "key_on_jump" => Auth::KeyOnJump,
        _ => Auth::Key,
    };
    let key_file = if auth == Auth::Password {
        String::new()
    } else {
        text(data, "key_file")
    };
    let port = integer(data, "port").unwrap_or(22);
    Node {
        host: text(data, "host"),
        port: u16::try_from(port).unwrap_or(0),
        user: text(data, "user"),
        auth,
        key_file,
        fingerprint: String::new(),
    }
}

fn node_out(node: &Node) -> VarDictionary {
    let auth = match node.auth {
        Auth::Key => "key",
        Auth::Password => "password",
        Auth::KeyOnJump => "key_on_jump",
    };
    vdict! { "host" => node.host.as_str(), "port" => i64::from(node.port), "user" => node.user.as_str(), "auth" => auth, "key_file" => node.key_file.as_str(), "fingerprint" => node.fingerprint.as_str() }
}

fn secrets_in(data: &VarDictionary) -> Secrets {
    let mut out = Secrets::new();
    for (hop, value) in data.iter_shared() {
        if let (Ok(hop), Ok(value)) = (hop.try_to::<i64>(), value.try_to::<GString>()) {
            out.insert(hop.clamp(0, 4) as usize, value.to_string());
        }
    }
    out
}

fn event_out(event: Event) -> VarDictionary {
    match event {
        Event::Profiles => vdict! { "kind" => "profiles" },
        Event::HostKey {
            id,
            hop,
            node,
            algorithm,
            fingerprint,
            saved,
            error,
            what,
        } => vdict! {
            "kind" => "host_key", "id" => &name(id), "hop" => hop as i64, "node" => node.as_str(), "algorithm" => algorithm.as_str(),
            "fingerprint" => fingerprint.as_str(), "saved" => saved.as_str(), "error" => error, "what" => what
        },
        Event::Link {
            id,
            serial,
            event,
            hop,
        } => {
            vdict! { "kind" => "link", "id" => &name(id), "serial" => serial, "event" => event, "hop" => hop as i64 }
        }
        Event::Node {
            id,
            serial,
            passed,
            total,
        } => {
            vdict! { "kind" => "node", "id" => &name(id), "serial" => serial, "passed" => passed as i64, "total" => total as i64 }
        }
        Event::SecretRequired {
            id,
            serial,
            hop,
            node,
            what,
        } => vdict! {
            "kind" => "link", "id" => &name(id), "serial" => serial, "event" => "secret_required", "hop" => hop as i64, "node" => node.as_str(), "what" => what
        },
        Event::Files { side } => vdict! { "kind" => "files", "side" => side },
        Event::Install {
            id,
            step,
            done,
            error,
            facts,
        } => {
            let mut out = vdict! { "kind" => "install", "id" => &name(id), "step" => step, "done" => done, "error" => error };
            let facts = if facts.is_null() {
                Value::Object(Default::default())
            } else {
                facts
            };
            out.set("facts", &variant(facts));
            out
        }
        Event::World { id } => vdict! { "kind" => "world", "id" => &name(id) },
        Event::Racks { id } => vdict! { "kind" => "racks", "id" => &name(id) },
        Event::Room { id } => vdict! { "kind" => "room", "id" => &name(id) },
        Event::Journal { id } => vdict! { "kind" => "journal", "id" => &name(id) },
        Event::Reading { id, key } => {
            vdict! { "kind" => "reading", "id" => &name(id), "key" => key.as_str() }
        }
        Event::Control {
            id,
            serial,
            done,
            data,
        } => {
            let mut out = vdict! { "kind" => "control", "id" => &name(id), "serial" => serial, "done" => done };
            out.set("data", &variant(data));
            out
        }
        Event::Item { id, item, error } => {
            vdict! { "kind" => "item", "id" => &name(id), "item" => item.as_str(), "error" => error }
        }
        Event::Project {
            id,
            name: project,
            error,
        } => {
            vdict! { "kind" => "project", "id" => &name(id), "name" => project.as_str(), "error" => error }
        }
        Event::People { id } => vdict! { "kind" => "people", "id" => &name(id) },
        Event::Shows { id } => vdict! { "kind" => "shows", "id" => &name(id) },
        Event::Accounts {
            id,
            uid,
            error,
            list,
        } => {
            let mut out =
                vdict! { "kind" => "accounts", "id" => &name(id), "uid" => uid, "error" => error };
            let list = if list.is_null() {
                Value::Array(Vec::new())
            } else {
                list
            };
            out.set("list", &variant(list));
            out
        }
        Event::Lost { id } => vdict! { "kind" => "lost", "id" => &name(id) },
        Event::Terminal { term } => vdict! { "kind" => "terminal", "term" => term.as_str() },
        Event::TerminalEnd { term, reason } => {
            vdict! { "kind" => "terminal_end", "term" => term.as_str(), "reason" => reason }
        }
    }
}

/// Готовый ответ движка в значениях Godot. Все целые помещаются в i64.
fn variant(value: Value) -> Variant {
    match value {
        Value::Null => Variant::nil(),
        Value::Bool(v) => v.to_variant(),
        Value::Number(v) => match v.as_i64() {
            Some(v) => v.to_variant(),
            None => v.as_f64().unwrap_or(0.0).to_variant(),
        },
        Value::String(v) => GString::from(&v).to_variant(),
        Value::Array(v) => v
            .into_iter()
            .map(variant)
            .collect::<VarArray>()
            .to_variant(),
        Value::Object(v) => {
            let mut out = VarDictionary::new();
            for (key, value) in v {
                out.set(key.as_str(), &variant(value));
            }
            out.to_variant()
        }
    }
}

fn pane(side: i64) -> usize {
    usize::from(side == 1)
}

fn key(code: &str) -> Option<Key> {
    Some(match code {
        "enter" => Key::Enter,
        "backspace" => Key::Backspace,
        "tab" => Key::Tab,
        "escape" => Key::Escape,
        "up" => Key::Up,
        "down" => Key::Down,
        "left" => Key::Left,
        "right" => Key::Right,
        "home" => Key::Home,
        "end" => Key::End,
        "insert" => Key::Insert,
        "delete" => Key::Delete,
        "page_up" => Key::PageUp,
        "page_down" => Key::PageDown,
        _ => match code.strip_prefix('f').and_then(|n| n.parse().ok()) {
            Some(n @ 1..=12) => Key::F(n),
            _ => {
                let mut chars = code.chars();
                match (chars.next(), chars.next()) {
                    (Some(c), None) => Key::Char(c),
                    _ => return None,
                }
            }
        },
    })
}

fn run_out(at: i64, width: i64, text: &str, ink: u32, back: u32, marks: i64) -> Variant {
    let (ink, back) = (Color::from_rgba8_int(ink), Color::from_rgba8_int(back));
    let item: VarArray = varray![at, width, text, ink, back, marks];
    item.to_variant()
}

fn row_out(row: &rootrunner_terminal::Row) -> VarArray {
    let runs = screen::runs(row).into_iter();
    runs.map(|r| run_out(r.column, r.width, &r.text, r.ink, r.back, r.marks))
        .collect()
}

/// Чужая строка в том же виде.
fn shown_out(runs: &[Run]) -> VarArray {
    let part = |Run(at, width, text, ink, back, marks): &Run| {
        run_out(
            i64::from(*at),
            i64::from(*width),
            text,
            *ink,
            *back,
            i64::from(*marks),
        )
    };
    runs.iter().map(part).collect()
}

trait FromInt {
    fn from_rgba8_int(value: u32) -> Self;
}

impl FromInt for Color {
    fn from_rgba8_int(value: u32) -> Self {
        let [r, g, b, a] = value.to_be_bytes();
        Color::from_rgba8(r, g, b, a)
    }
}

#[godot_api]
impl RootRunnerCore {
    #[func]
    fn first_instance(&mut self, dir: GString, demo: bool) -> i64 {
        self.desktop = !demo;
        #[cfg(windows)]
        match window::Instance::first(Path::new(&dir.to_string()), demo) {
            Ok(Some(owner)) => {
                self.instance = Some(owner);
                1
            }
            Ok(None) => 0,
            Err(_) => -1,
        }
        #[cfg(not(windows))]
        {
            let _ = (dir, demo);
            1
        }
    }

    #[func]
    fn wake_requested(&self) -> bool {
        #[cfg(windows)]
        return self.instance.as_ref().is_some_and(window::Instance::wake);
        #[cfg(not(windows))]
        false
    }

    #[func]
    fn native_hide(&self, hwnd: i64) -> bool {
        #[cfg(windows)]
        return window::visible(hwnd, false, false);
        #[cfg(not(windows))]
        {
            let _ = hwnd;
            false
        }
    }

    /// Возвращает Windows память, ненужную скрытому окну. Ответ — просмотренные мегабайты.
    #[func]
    fn native_rest(&self) -> i64 {
        #[cfg(windows)]
        return (window::rest() >> 20) as i64;
        #[cfg(not(windows))]
        0
    }

    #[func]
    fn native_show(&self, hwnd: i64, maximized: bool) -> bool {
        #[cfg(windows)]
        return window::visible(hwnd, true, maximized);
        #[cfg(not(windows))]
        {
            let _ = (hwnd, maximized);
            false
        }
    }

    #[func]
    fn open(&mut self, dir: GString) -> GString {
        let opened = Engine::new(env!("CARGO_PKG_VERSION")).and_then(|engine| {
            let answer = engine.open(Path::new(&dir.to_string()), self.desktop);
            // С повреждённым списком клиент всё равно запускается и показывает причину.
            self.engine = Some(engine);
            answer
        });
        GString::from(&opened.err().unwrap_or_default())
    }

    #[func]
    fn release(&self) -> GString {
        GString::from(env!("CARGO_PKG_VERSION"))
    }

    #[func]
    fn poll(&mut self) -> VarArray {
        let events = self
            .engine
            .as_ref()
            .map(|e| e.poll(EVENTS))
            .unwrap_or_default();
        events
            .into_iter()
            .map(|e| event_out(e).to_variant())
            .collect()
    }

    #[func]
    fn ai_state(&self, details: bool) -> Variant {
        self.ask(|e| e.access_state(details))
    }

    #[func]
    fn ai_change(&self, id: GString, action: GString, about: GString) -> GString {
        let Some(engine) = &self.engine else {
            return "Библиотека не запущена".into();
        };
        GString::from(&engine.change_access(number(&id), &action.to_string(), about.to_string()))
    }

    #[func]
    fn personal(&self) -> VarDictionary {
        let (terms, servers) = self
            .engine
            .as_ref()
            .map(Engine::personal)
            .unwrap_or_default();
        vdict! {"terminals"=> terms as i64,"servers"=>servers as i64}
    }

    #[func]
    fn close_personal(&mut self) -> bool {
        self.engine.as_mut().is_some_and(|e| e.leave().is_ok())
    }

    #[func]
    fn shutdown(&mut self) {
        self.engine = None;
    }

    // --- Серверы

    #[func]
    fn profiles(&self) -> VarArray {
        let servers = self
            .engine
            .as_ref()
            .map(Engine::servers)
            .unwrap_or_default();
        servers
            .iter()
            .map(|s| {
                let mut out = node_out(&s.node);
                let via: VarArray = s.via.iter().map(|n| node_out(n).to_variant()).collect();
                out.set("id", &name(s.id));
                out.set("name", s.name.as_str());
                out.set("via", &via);
                out.set("checked_at", s.checked_at);
                out.set("address", s.node.label().as_str());
                out.set("route", s.route().as_str());
                out.to_variant()
            })
            .collect()
    }

    #[func]
    fn save_profile(&mut self, data: VarDictionary) -> VarDictionary {
        let via = data
            .get("via")
            .and_then(|v| v.try_to::<VarArray>().ok())
            .unwrap_or_default();
        let via = via
            .iter_shared()
            .filter_map(|v| v.try_to::<VarDictionary>().ok())
            .map(|d| node(&d))
            .collect();
        let server = Server {
            id: text(&data, "id").parse().unwrap_or(0),
            name: text(&data, "name"),
            node: node(&data),
            via,
            checked_at: 0,
            ai: false,
            about: String::new(),
        };
        let Some(engine) = &self.engine else {
            return vdict! { "field" => "id", "hop" => 0, "error" => "Библиотека не запущена" };
        };
        match engine.save(server) {
            Ok(id) => vdict! { "id" => &name(id) },
            Err(Refusal { field, hop, text }) => {
                vdict! { "field" => field, "hop" => hop as i64, "error" => text }
            }
        }
    }

    #[func]
    fn refresh_profiles(&self) {
        if let Some(engine) = &self.engine {
            engine.refresh_servers();
        }
    }

    #[func]
    fn remove_profile(&mut self, id: GString) -> bool {
        self.engine.as_mut().is_some_and(|e| e.remove(number(&id)))
    }

    #[func]
    fn ask_host_key(
        &mut self,
        id: GString,
        secrets: VarDictionary,
        #[opt(default = &PackedStringArray::new())] hops: PackedStringArray,
    ) {
        if let Some(engine) = &self.engine {
            engine.ask_host_key(number(&id), &numbers(&hops), secrets_in(&secrets));
        }
    }

    #[func]
    fn trust_host_key(&mut self, id: GString, hop: i64, fingerprint: GString) -> bool {
        self.engine.as_ref().is_some_and(|e| {
            e.trust_host_key(
                number(&id),
                hop.clamp(0, 4) as usize,
                &fingerprint.to_string(),
            )
        })
    }

    // --- Соединение

    /// Узлы пути по порядку, последний — цель. Сети и правок здесь нет.
    #[func]
    fn plan_route(&self, id: GString, hops: PackedStringArray) -> VarDictionary {
        let found = self
            .engine
            .as_ref()
            .ok_or("profile")
            .and_then(|e| e.route(number(&id), &numbers(&hops)));
        let route = match found {
            Ok(route) => route,
            Err(error) => return vdict! { "error" => error, "nodes" => &VarArray::new() },
        };
        let count = route.server.via.len();
        let nodes: VarArray = (1..=count)
            .chain([0])
            .filter_map(|hop| {
                let (node, owner) = (route.server.hop(hop)?, route.from.get(hop)?);
                // Переход из чужого маршрута сам записью не является.
                let record = if owner.1 == 0 { name(owner.0) } else { GString::new() };
                Some(vdict! { "hop" => hop as i64, "record" => &record, "host" => node.host.as_str(), "address" => node.label().as_str() }.to_variant())
            })
            .collect();
        vdict! { "error" => "", "nodes" => &nodes }
    }

    #[func]
    fn connect_to(
        &mut self,
        id: GString,
        serial: i64,
        secrets: VarDictionary,
        #[opt(default = &PackedStringArray::new())] hops: PackedStringArray,
    ) {
        if let Some(engine) = &mut self.engine {
            engine.disconnect(number(&id));
            engine.connect(number(&id), &numbers(&hops), serial, secrets_in(&secrets));
        }
    }

    /// Новый вход с паролями открытого соединения.
    #[func]
    fn renew(&mut self, id: GString, serial: i64) {
        if let Some(engine) = &mut self.engine {
            engine.renew(number(&id), serial);
        }
    }

    #[func]
    fn cancel(&mut self, id: GString) {
        if let Some(engine) = &self.engine {
            engine.cancel(number(&id));
        }
    }

    #[func]
    fn disconnect_from(&mut self, id: GString) {
        if let Some(engine) = &mut self.engine {
            engine.disconnect(number(&id));
        }
    }

    // --- Терминалы

    #[func]
    fn terminal_open(&mut self, id: GString, columns: i64, rows: i64) -> GString {
        let term = self
            .engine
            .as_mut()
            .and_then(|e| e.open_terminal(number(&id), size(columns, rows)));
        GString::from(&term.unwrap_or_default())
    }

    #[func]
    fn terminal_close(&mut self, term: GString) {
        if let Some(engine) = &mut self.engine {
            engine.close_terminal(&term.to_string());
        }
    }

    /// Изменившиеся строки и всё состояние экрана одним ответом.
    #[func]
    fn terminal_rows(&self, term: GString, since: i64) -> VarDictionary {
        let Some(engine) = &self.engine else {
            return VarDictionary::new();
        };
        let term = term.to_string();
        let Some(update) = engine.changes(&term, u64::try_from(since).ok()) else {
            return VarDictionary::new();
        };
        let mut rows = VarDictionary::new();
        let mut out = VarDictionary::new();
        out.set("revision", update.revision() as i64);
        out.set("full", matches!(update, ScreenUpdate::Full(_)));
        match &update {
            ScreenUpdate::Unchanged { .. } => {}
            ScreenUpdate::Full(Snapshot { rows: all, .. }) => {
                for (k, row) in all.iter().enumerate() {
                    rows.set(k as i64, &row_out(row));
                }
            }
            ScreenUpdate::Patch(patch) => {
                for item in patch.rows.iter().flatten() {
                    rows.set(i64::from(item.row), &row_out(&item.content));
                }
            }
        }
        out.set("rows", &rows);
        out
    }

    #[func]
    fn terminal_state(&self, term: GString) -> VarDictionary {
        let Some(term) = self.engine.as_ref().and_then(|e| e.term(&term.to_string())) else {
            return VarDictionary::new();
        };
        let reason = term.reason();
        let screen = term.screen();
        let (size, cursor, scroll) = (screen.size(), screen.cursor(), screen.scroll());
        vdict! {
            "title" => screen.title(), "columns" => i64::from(size.columns), "rows" => i64::from(size.rows),
            "alive" => screen.state() == SessionState::Active, "reason" => reason,
            "cursor" => Vector2i::new(cursor.column.into(), cursor.row.into()), "cursor_on" => cursor.visible,
            "offset" => scroll.offset as i64, "history" => scroll.len as i64, "alternate" => screen.modes().alternate_screen, "revision" => screen.revision() as i64
        }
    }

    #[func]
    fn terminal_text(&self, term: GString, text: GString) -> bool {
        self.engine
            .as_ref()
            .is_some_and(|e| e.text(&term.to_string(), &text.to_string()))
    }

    /// mods: 1 — Shift, 2 — Alt, 4 — Ctrl.
    #[func]
    fn terminal_key(&self, term: GString, code: GString, mods: i64) -> bool {
        let Some(key) = key(&code.to_string()) else {
            return false;
        };
        let modifiers = Modifiers {
            shift: mods & 1 != 0,
            alt: mods & 2 != 0,
            ctrl: mods & 4 != 0,
        };
        self.engine
            .as_ref()
            .is_some_and(|e| e.key(&term.to_string(), key, modifiers))
    }

    #[func]
    fn terminal_paste(&self, term: GString, text: GString) -> VarDictionary {
        match self
            .engine
            .as_ref()
            .and_then(|e| e.paste(&term.to_string(), &text.to_string()))
        {
            Some(plan) => {
                vdict! { "ok" => true, "confirm" => plan.needs_confirmation, "lines" => plan.line_count as i64 }
            }
            None => vdict! { "ok" => false, "confirm" => false, "lines" => 0 },
        }
    }

    #[func]
    fn terminal_paste_confirm(&self, term: GString, yes: bool) -> bool {
        self.engine
            .as_ref()
            .is_some_and(|e| e.confirm_paste(&term.to_string(), yes))
    }

    #[func]
    fn terminal_resize(&self, term: GString, columns: i64, rows: i64) -> bool {
        self.engine
            .as_ref()
            .is_some_and(|e| e.resize(&term.to_string(), size(columns, rows)))
    }

    /// Больше нуля — назад по истории.
    #[func]
    fn terminal_scroll(&self, term: GString, lines: i64) {
        if let Some(engine) = &self.engine {
            engine.scroll(&term.to_string(), lines);
        }
    }

    #[func]
    fn terminal_select(&self, term: GString, from: Vector2i, to: Vector2i) -> GString {
        let cell = |v: Vector2i| CellPos::new(v.x.clamp(0, 511) as u16, v.y.clamp(0, 255) as u16);
        let term = self.engine.as_ref().and_then(|e| e.term(&term.to_string()));
        let text = term.map(|t| t.screen().select_text(cell(from), cell(to)));
        GString::from(&text.unwrap_or_default())
    }

    // --- Пакет на сервере и общий мир

    #[func]
    fn install_check(&self, id: GString) {
        if let Some(engine) = &self.engine {
            engine.install_check(number(&id));
        }
    }

    #[func]
    fn install_agent(&self, id: GString) {
        if let Some(engine) = &self.engine {
            engine.install_agent(number(&id));
        }
    }

    #[func]
    fn remove_agent(&self, id: GString) {
        if let Some(engine) = &self.engine {
            engine.remove_agent(number(&id));
        }
    }

    #[func]
    fn world(&self, id: GString) -> Variant {
        self.ask(|e| e.world(number(&id)))
    }

    #[func]
    fn watch_racks(&self, id: GString) {
        if let Some(engine) = &self.engine {
            engine.watch_racks(number(&id));
        }
    }

    #[func]
    fn racks(&self, id: GString) -> Variant {
        self.ask(|e| e.racks(number(&id)))
    }

    #[func]
    fn watch_room(&self, id: GString, project: GString) {
        if let Some(engine) = &self.engine {
            engine.watch_room(number(&id), project.to_string());
        }
    }

    #[func]
    fn room(&self, id: GString) -> Variant {
        self.ask(|e| e.room(number(&id)))
    }

    /// Журнал или нагрузка процесса для экрана. key — ключ источника.
    #[func]
    fn reading(&self, id: GString, key: GString) -> Variant {
        self.ask(|e| e.reading(number(&id), &key.to_string()))
    }

    /// Журнал вблизи. key — ключ источника с экрана комнаты. Ложь — такого экрана здесь нет или нет связи.
    #[func]
    fn open_journal(&self, id: GString, key: GString) -> bool {
        self.engine
            .as_ref()
            .is_some_and(|e| e.open_journal(number(&id), &key.to_string()))
    }

    /// Прочитать строки старше показанных. Ответ — событие journal.
    #[func]
    fn older_journal(&self, id: GString) {
        if let Some(engine) = &self.engine {
            engine.older_journal(number(&id));
        }
    }

    #[func]
    fn close_journal(&self, id: GString) {
        if let Some(engine) = &self.engine {
            engine.close_journal(number(&id));
        }
    }

    /// Строки, которых у клиента с номерами low..high ещё нет.
    #[func]
    fn journal(&self, id: GString, low: i64, high: i64) -> Variant {
        self.ask(|e| e.journal(number(&id), low, high))
    }

    /// Рубильник: прочитать, что сделают действия с источником {kind, name, path}. Ответ — событие control с тем же serial.
    #[func]
    fn plan_control(&self, id: GString, serial: i64, source: VarDictionary) {
        if let Some(engine) = &self.engine {
            engine.plan_control(number(&id), serial, source_of(&source));
        }
    }

    /// Выполнить подтверждённое действие по прочитанному плану. План расходуется одним вызовом.
    #[func]
    fn run_control(&self, id: GString, serial: i64, action: GString) {
        if let Some(engine) = &self.engine {
            engine.run_control(number(&id), serial, breaker::action(&action.to_string()));
        }
    }

    /// Забыть прочитанные планы.
    #[func]
    fn drop_control(&self, id: GString) {
        if let Some(engine) = &self.engine {
            engine.drop_control(number(&id));
        }
    }

    #[func]
    fn save_project(&self, id: GString, data: VarDictionary) {
        if let Some(engine) = &self.engine {
            let edit = ProjectEdit {
                name: text(&data, "name"),
                room: text(&data, "room"),
                floor: integer(&data, "floor").unwrap_or(1).clamp(-99, 999) as i16,
                path: text(&data, "path"),
                bare: flag(&data, "bare"),
            };
            engine.edit_project(number(&id), edit.name.clone(), Some(edit));
        }
    }

    /// Ставит, двигает или подключает предмет. base — номер правки, которую видел клиент, ноль у нового.
    #[func]
    fn put_item(&self, id: GString, data: VarDictionary) {
        if let Some(engine) = &self.engine {
            engine.put_item(number(&id), text(&data, "id"), item_edit(&data));
        }
    }

    /// Убирает предмет из комнаты. С контейнером, службой или папкой ничего не происходит.
    #[func]
    fn remove_item(&self, id: GString, item: GString, base: i64) {
        if let Some(engine) = &self.engine {
            engine.remove_item(number(&id), item.to_string(), base.max(0) as u64);
        }
    }

    #[func]
    fn remove_project(&self, id: GString, project: GString) {
        if let Some(engine) = &self.engine {
            engine.edit_project(number(&id), project.to_string(), None);
        }
    }

    // --- Участники

    /// О себе: name, tint, place, terminal и stance с местом в комнате.
    #[func]
    fn here(&self, id: GString, data: VarDictionary) {
        if let Some(engine) = &self.engine {
            engine.here(number(&id), presence(&data));
        }
    }

    #[func]
    fn people(&self, id: GString) -> VarDictionary {
        let (state, people) = self
            .engine
            .as_ref()
            .map(|e| e.people(number(&id)))
            .unwrap_or_default();
        let people: VarArray = people.iter().map(|p| person_out(p).to_variant()).collect();
        vdict! { "state" => state, "people" => &people }
    }

    /// Показывает свой терминал на мониторе комнаты. Ложь — нет связи с общим миром, оболочка завершена или показов уже много.
    #[func]
    fn show_start(&self, id: GString, screen: GString, place: GString, term: GString) -> bool {
        self.engine.as_ref().is_some_and(|e| {
            let (screen, place) = (screen.to_string(), place.to_string());
            e.show(number(&id), &screen, &place, &term.to_string())
        })
    }

    #[func]
    fn show_stop(&self, id: GString, screen: GString) {
        if let Some(engine) = &self.engine {
            engine.hide(number(&id), &screen.to_string());
        }
    }

    /// Что другие показывают в этой комнате, без строк.
    #[func]
    fn shows(&self, id: GString) -> VarArray {
        let Some(crowd) = self.engine.as_ref().and_then(|e| e.crowd(number(&id))) else {
            return VarArray::new();
        };
        let screens = held(&crowd.screens);
        let one = |key: &(u64, String)| {
            let (revision, show) = screens.about(key)?;
            let [x, y] = show.cursor.unwrap_or_default();
            let out = vdict! {
                "by" => key.0 as i64, "screen" => key.1.as_str(), "place" => show.place.as_str(), "title" => show.title.as_str(),
                "columns" => i64::from(show.size[0]), "rows" => i64::from(show.size[1]), "revision" => revision as i64,
                "cursor" => Vector2i::new(x.into(), y.into()), "cursor_on" => show.cursor.is_some()
            };
            Some(out.to_variant())
        };
        screens.keys().filter_map(one).collect()
    }

    /// Строки чужого экрана, изменившиеся после since. Пусто — нового нет.
    #[func]
    fn show_rows(&self, id: GString, by: i64, screen: GString, since: i64) -> VarDictionary {
        let mut out = VarDictionary::new();
        if let Some(crowd) = self.engine.as_ref().and_then(|e| e.crowd(number(&id)))
            && let key = (by as u64, screen.to_string())
            && let Some((revision, show)) =
                held(&crowd.screens).since(&key, u64::try_from(since).ok())
        {
            let mut rows = VarDictionary::new();
            for (row, runs) in &show.rows {
                rows.set(i64::from(*row), &shown_out(runs));
            }
            out = vdict! { "revision" => revision as i64, "full" => show.whole, "rows" => &rows };
        }
        out
    }

    #[func]
    fn accounts(&self, id: GString) {
        if let Some(engine) = &self.engine {
            engine.accounts(number(&id), None);
        }
    }

    /// role: editor, viewer или пусто — забрать доступ.
    #[func]
    fn set_access(&self, id: GString, uid: i64, role: GString) {
        let access = match role.to_string().as_str() {
            "editor" => Some(Access::EditLayout),
            "viewer" => Some(Access::View),
            _ => None,
        };
        if let (Some(engine), Ok(uid)) = (&self.engine, u32::try_from(uid)) {
            engine.accounts(number(&id), Some((uid, access)));
        }
    }

    // --- Файлы

    #[func]
    fn files_open(&self, side: i64, id: GString, path: GString) {
        if let Some(engine) = &self.engine {
            engine.files_open(pane(side), number(&id), path.to_string());
        }
    }

    #[func]
    fn files_view(&self, side: i64, offset: i64, limit: i64) -> Variant {
        self.ask(|e| e.files_view(pane(side), offset.max(0) as usize, limit.max(0) as usize))
    }

    #[func]
    fn files_enter(&self, side: i64, key: GString) -> bool {
        self.go(side, "enter", &key.to_string())
    }

    #[func]
    fn files_up(&self, side: i64) -> bool {
        self.go(side, "up", "")
    }

    #[func]
    fn files_back(&self, side: i64) -> bool {
        self.go(side, "back", "")
    }

    #[func]
    fn files_refresh(&self, side: i64) -> bool {
        self.go(side, "refresh", "")
    }

    #[func]
    fn files_cursor(&self, side: i64, index: i64) {
        if let Some(engine) = &self.engine {
            engine.files_cursor(pane(side), index.max(0) as usize);
        }
    }

    #[func]
    fn files_pick(&self, side: i64, index: i64, mode: GString) {
        if let Some(engine) = &self.engine {
            engine.files_pick(pane(side), index.max(0) as usize, &mode.to_string());
        }
    }

    #[func]
    fn files_set(&self, side: i64, what: GString, value: Variant) {
        let Some(engine) = &self.engine else { return };
        let (what, value) = (what.to_string(), value.stringify().to_string());
        if what == "filter" {
            engine.files_filter(pane(side), &value);
        } else {
            engine.files_set(pane(side), &what, &value);
        }
    }

    #[func]
    fn files_preview(&self, side: i64, key: GString) {
        if let Some(engine) = &self.engine {
            engine.files_preview(pane(side), &key.to_string());
        }
    }

    /// Изменить сами файлы: создать, переименовать, удалить.
    #[func]
    fn files_do(&self, side: i64, what: GString, key: GString, text: GString) -> Variant {
        self.ask(|e| {
            e.files_do(
                pane(side),
                &what.to_string(),
                &key.to_string(),
                &text.to_string(),
            )
        })
    }

    #[func]
    fn files_text(&self, side: i64) -> Variant {
        self.ask(|e| e.files_text(pane(side)))
    }

    #[func]
    fn carrier_take(&self, side: i64) -> Variant {
        self.ask(|e| e.carrier_take(pane(side)))
    }

    #[func]
    fn carrier(&self) -> Variant {
        self.ask(Engine::carrier)
    }

    #[func]
    fn carrier_clear(&self) {
        if let Some(engine) = &self.engine {
            engine.carrier_clear();
        }
    }

    #[func]
    fn plan(&self, side: i64) {
        if let Some(engine) = &self.engine {
            engine.plan(pane(side));
        }
    }

    #[func]
    fn plan_state(&self) -> Variant {
        self.ask(Engine::plan_state)
    }

    #[func]
    fn plan_choose(&self, index: i64, choice: GString) -> bool {
        self.engine
            .as_ref()
            .is_some_and(|e| e.plan_choose(index.max(0) as usize, &choice.to_string()))
    }

    #[func]
    fn plan_rename(&self, index: i64, new_name: GString) -> Variant {
        self.ask(|e| e.plan_rename(index.max(0) as usize, &new_name.to_string()))
    }

    #[func]
    fn plan_start(&self) -> bool {
        self.engine.as_ref().is_some_and(Engine::plan_start)
    }

    #[func]
    fn plan_drop(&self) {
        if let Some(engine) = &self.engine {
            engine.plan_drop();
        }
    }

    #[func]
    fn transfers(&self) -> Variant {
        self.ask(Engine::transfers)
    }

    #[func]
    fn transfer_do(&self, id: i64, action: GString) {
        if let Some(engine) = &self.engine {
            engine.transfer_do(id.max(0) as u64, &action.to_string());
        }
    }

    // --- Справочник

    #[func]
    fn guide_topics(&mut self) -> VarArray {
        let Some((catalog, _)) = self.handbook() else {
            return VarArray::new();
        };
        TOPICS
            .iter()
            .map(|(id, title)| {
                let cards = catalog
                    .cards()
                    .iter()
                    .filter(|c| c.id.split('.').next() == Some(id));
                let cards: VarArray = cards
                    .map(|c| hit(&c.id, &c.title, &c.command).to_variant())
                    .collect();
                vdict! { "id" => *id, "title" => *title, "cards" => &cards }.to_variant()
            })
            .collect()
    }

    #[func]
    fn guide_search(&mut self, query: GString, place: GString, limit: i64) -> VarArray {
        let Some((catalog, handbook)) = self.handbook() else {
            return VarArray::new();
        };
        let (query, place, limit) = (
            query.to_string(),
            place.to_string(),
            limit.clamp(1, 72) as usize,
        );
        let found = if place.is_empty() {
            catalog.search(&query, limit)
        } else {
            handbook
                .search_at(catalog, &place, &query, limit)
                .iter()
                .map(|c| c.card)
                .collect()
        };
        found
            .iter()
            .map(|c| hit(&c.id, &c.title, &c.command).to_variant())
            .collect()
    }

    #[func]
    fn guide_card(&mut self, id: GString) -> VarDictionary {
        let Some((catalog, handbook)) = self.handbook() else {
            return VarDictionary::new();
        };
        let id = id.to_string();
        let Some(card) = catalog.get(&id) else {
            return VarDictionary::new();
        };
        let mut out = hit(&card.id, &card.title, &card.command);
        out.set("explanation", card.explanation.as_str());
        out.set("expect", card.expect.as_str());
        out.set("requires", card.requires.as_str());
        out.set("source", card.source.as_str());
        if let Some(example) = handbook.example(&id) {
            out.set("label", TRAINING_EXAMPLE_LABEL);
            out.set("example", example.output.as_str());
            out.set("read", example.read.as_str());
            out.set("caution", example.caution.as_str());
        }
        out
    }

    fn ask(&self, question: impl FnOnce(&Engine) -> Value) -> Variant {
        self.engine
            .as_ref()
            .map_or_else(Variant::nil, |engine| variant(question(engine)))
    }

    fn go(&self, side: i64, what: &str, key: &str) -> bool {
        self.engine
            .as_ref()
            .is_some_and(|e| e.files_go(pane(side), what, key))
    }

    /// Справочник загружается при первом обращении, это около шести миллисекунд.
    fn handbook(&mut self) -> Option<&(Catalog, Handbook)> {
        if self.guide.is_none() {
            let catalog = Catalog::bundled().ok()?;
            let handbook = Handbook::bundled(&catalog).ok()?;
            self.guide = Some((catalog, handbook));
        }
        self.guide.as_ref()
    }
}

fn hit(id: &str, title: &str, command: &str) -> VarDictionary {
    vdict! { "id" => id, "title" => title, "command" => command }
}

fn size(columns: i64, rows: i64) -> Size {
    Size::new(columns.clamp(20, 300) as u16, rows.clamp(5, 120) as u16)
}
