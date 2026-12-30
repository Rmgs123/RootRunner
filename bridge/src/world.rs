//! Пакет RootRunner на сервере и общий мир: проверка, установка, удаление, показатели машины и проекты.
//! Наблюдение держит свой канал, поэтому терминалы и файлы его не ждут.

use std::{
    path::PathBuf,
    sync::{Arc, Mutex, Weak, atomic::Ordering},
    time::Duration,
};

use rootrunner_core::{
    Attempt, Phase, Version,
    agent::{self, Item, ItemEdit, Machine, Project, ProjectEdit, Source, SourceKind},
    ssh::{Error, Facts, InstallError, InstallStep, Package, Remote, WorldUpdate},
};
use serde_json::{Value, json};
use tokio::{
    sync::{RwLock, oneshot},
    time::sleep,
};

use crate::engine::{Engine, Event, Shared, code, held};

/// Файл пакета с этого компьютера вместо опубликованного. Рядом лежит `.sha256`. Нужен до первого выпуска и для проверок.
const LOCAL: &str = "ROOTRUNNER_AGENT_PACKAGE";

/// Последнее, что сообщил агент.
#[derive(Default)]
pub(crate) struct World {
    machine: Option<Machine>,
    projects: Vec<Project>,
    items: Vec<Item>,
    editable: bool,
    /// Наблюдение идёт. Иначе сведения устарели.
    pub(crate) fresh: bool,
    /// Клиент ещё не прочитал прошлое изменение.
    pub told: std::sync::atomic::AtomicBool,
}

impl World {
    fn take(&mut self, update: WorldUpdate) {
        if update.machine.is_some() {
            self.machine = update.machine;
        }
        if let Some(projects) = update.projects {
            self.projects = projects;
        }
        if let Some(items) = update.items {
            self.items = items;
        }
        self.editable = update.editable;
        self.fresh = true;
    }

    /// К чему такого вида подключены предметы комнаты, без повторов и в постоянном порядке.
    pub(crate) fn sources(&self, project: &str, kind: agent::SourceKind) -> Vec<String> {
        let names: std::collections::BTreeSet<_> = self
            .items
            .iter()
            .filter(|item| item.project == project)
            .filter_map(|item| item.source.as_ref())
            .filter(|source| source.kind == kind)
            .map(|source| source.name.clone())
            .collect();
        names.into_iter().collect()
    }

    /// Что экраны комнаты читают сверх каталога: журналы и нагрузка процессов. Нагрузка остального приходит со стойками.
    pub(crate) fn readings(&self, project: &str) -> (Vec<Source>, Vec<Source>) {
        let (mut logs, mut loads) = (Vec::new(), Vec::new());
        for item in self.items.iter().filter(|item| item.project == project) {
            let Some(source) = &item.source else { continue };
            let list = match (source.kind, item.view.as_str()) {
                (SourceKind::Process, "load") => &mut loads,
                (
                    SourceKind::Compose
                    | SourceKind::Container
                    | SourceKind::Unit
                    | SourceKind::Process,
                    "log",
                ) => &mut logs,
                _ => continue,
            };
            if !list.contains(source) {
                list.push(source.clone());
            }
        }
        (logs, loads)
    }

    fn view(&self) -> Value {
        let machine = self.machine.as_ref().map_or(json!({}), |m| {
            json!({
                "hostname": m.hostname, "os": m.os, "uptime": m.uptime_seconds, "cores": m.cores, "load": m.load,
                "cpu_used": f64::from(m.cpu_percent) / 100.0 * f64::from(m.cores),
                "memory_used": m.memory_used, "memory_total": m.memory_total, "disk_used": m.disk_used, "disk_total": m.disk_total,
            })
        });
        let projects: Vec<_> = self
            .projects
            .iter()
            .map(|p| {
                json!({
                    "name": p.name, "room": p.room, "floor": p.floor, "path": p.path, "bare": p.bare, "active": p.active, "release": p.release,
                    "stage": p.stage.map(|stage| stage.as_str()), "changed_at": p.changed_at,
                })
            })
            .collect();
        let items: Vec<_> = self
            .items
            .iter()
            .map(|i| {
                json!({
                    "id": i.id, "project": i.project, "kind": i.kind, "look": i.look, "view": i.view, "mark": i.mark, "revision": i.revision,
                    "source": i.source.as_ref().map(|s| json!({ "kind": s.kind.as_str(), "name": s.name, "path": s.path })),
                    "at": i.pose.position_mm.map(|mm| f64::from(mm) / 1000.0), "yaw": i.pose.yaw_deg,
                })
            })
            .collect();
        json!({ "machine": machine, "projects": projects, "items": items, "editable": self.editable, "fresh": self.fresh })
    }
}

fn package(version: &Version) -> Result<Package, InstallError> {
    let Some(path) = std::env::var_os(LOCAL).map(PathBuf::from) else {
        return Package::release(version);
    };
    let mut note = path.clone().into_os_string();
    note.push(".sha256");
    let text = std::fs::read_to_string(note).map_err(|_| InstallError::Package)?;
    let sha256 = text.split_whitespace().next().unwrap_or_default().into();
    Ok(Package::Local { path, sha256 })
}

/// Почему пакет этой версии сюда не поставить.
fn trouble(facts: &Facts, version: &Version) -> &'static str {
    if facts.newer_than(version) {
        return "newer";
    }
    let refused = facts.check().err().or(package(version).err());
    refused.map_or("", InstallError::code)
}

fn step(id: u64, step: InstallStep, done: bool, error: &'static str, facts: Value) -> Event {
    Event::Install {
        id,
        step: step.code(),
        done,
        error,
        facts,
    }
}

fn refusal(error: &Error) -> &'static str {
    match error {
        Error::World(agent::Error::Denied) => "denied",
        Error::World(agent::Error::Invalid) => "invalid",
        Error::World(agent::Error::Full) => "full",
        Error::World(agent::Error::Missing) => "missing",
        Error::World(agent::Error::Conflict) => "conflict",
        Error::World(agent::Error::Occupied) => "occupied",
        Error::World(_) => "failed",
        other => code(other).1,
    }
}

impl Engine {
    /// Соединение, на котором можно ставить пакет. Подходит и то, где мир не открылся из-за агента.
    fn site(&self, id: u64) -> Option<(Arc<RwLock<Remote>>, Attempt)> {
        let slots = held(&self.shared.slots);
        let slot = slots.get(&id)?;
        let open = slot.open.as_ref().or(slot.stuck.as_ref())?;
        Some((open.remote.clone(), open.attempt))
    }

    /// Одна работа с пакетом на соединение. Вместе с соединением останавливается только ожидание, начатое сервер закончит или вернёт как было.
    fn work(&self, id: u64, first: InstallStep, job: impl Future<Output = ()> + Send + 'static) {
        let mut slots = held(&self.shared.slots);
        let slot = slots.entry(id).or_default();
        if slot.work.as_ref().is_some_and(|task| !task.is_finished()) {
            return self.shared.say(step(id, first, false, "busy", Value::Null));
        }
        slot.work = Some(self.runtime.spawn(job).abort_handle());
    }

    /// Только читает.
    pub fn install_check(&self, id: u64) {
        let shared = self.shared.clone();
        let Some((remote, attempt)) = self.site(id) else {
            return shared.say(step(
                id,
                InstallStep::Check,
                false,
                "link_lost",
                Value::Null,
            ));
        };
        self.work(id, InstallStep::Check, async move {
            let facts = remote.read().await.install_facts(attempt).await;
            shared.say(match facts {
                Err(error) => step(id, InstallStep::Check, false, code(&error).1, Value::Null),
                Ok(facts) => {
                    let trouble = trouble(&facts, &shared.version);
                    let about = json!({
                        "system": facts.system, "arch": facts.arch, "root": facts.root, "free_mib": facts.free_mib,
                        "installed": facts.release, "release": shared.version.to_string(),
                    });
                    step(id, InstallStep::Check, true, trouble, about)
                }
            });
        });
    }

    pub fn install_agent(&self, id: u64) {
        let shared = self.shared.clone();
        let Some((remote, attempt)) = self.site(id) else {
            return shared.say(step(
                id,
                InstallStep::Check,
                false,
                "link_lost",
                Value::Null,
            ));
        };
        self.work(id, InstallStep::Check, async move {
            let last = Mutex::new(InstallStep::Check);
            let tell = |now| {
                *held(&last) = now;
                shared.say(step(id, now, false, "", Value::Null));
            };
            let remote = remote.read().await;
            let done = async {
                // С прошлой проверки агента мог обновить другой человек.
                let facts = remote.install_facts(attempt).await;
                if facts
                    .map_err(|error| code(&error).1)?
                    .newer_than(&shared.version)
                {
                    return Err("newer");
                }
                let package = package(&shared.version).map_err(InstallError::code)?;
                let done = remote.install_agent(attempt, &package, tell).await;
                done.map_err(InstallError::code)
            }
            .await;
            let last = *held(&last);
            shared.say(match done {
                Ok(()) => step(id, InstallStep::Verify, true, "", Value::Null),
                Err(error) => step(id, last, false, error, Value::Null),
            });
        });
    }

    pub fn remove_agent(&self, id: u64) {
        let shared = self.shared.clone();
        let Some((remote, attempt)) = self.site(id) else {
            return shared.say(step(
                id,
                InstallStep::Remove,
                false,
                "link_lost",
                Value::Null,
            ));
        };
        self.work(id, InstallStep::Remove, async move {
            let done = remote.read().await.remove_agent(attempt).await;
            let error = done.err().map_or("", InstallError::code);
            shared.say(step(
                id,
                InstallStep::Remove,
                error.is_empty(),
                error,
                Value::Null,
            ));
        });
    }

    pub fn world(&self, id: u64) -> Value {
        let slots = held(&self.shared.slots);
        let world = slots.get(&id).and_then(|slot| slot.open.as_ref());
        world.map_or_else(|| World::default().view(), |open| held(&open.world).view())
    }

    /// Соединение для правки мира. Пока ставится пакет, правка ждала бы конца установки и не пускала новые терминалы.
    pub(crate) fn editing(&self, id: u64) -> Result<(Arc<RwLock<Remote>>, Attempt), &'static str> {
        let working = held(&self.shared.slots)
            .get(&id)
            .and_then(|slot| slot.work.as_ref())
            .is_some_and(|task| !task.is_finished());
        if working {
            return Err("busy");
        }
        self.site(id).ok_or("link_lost")
    }

    /// None — данные из клиента не складываются в правку.
    pub fn put_item(&self, id: u64, item: String, edit: Option<ItemEdit>) {
        let shared = self.shared.clone();
        let (site, edit) = match (self.editing(id), edit) {
            (Ok(site), Some(edit)) => (site, edit),
            (Err(error), _) => return shared.say(Event::Item { id, item, error }),
            (_, None) => {
                let error = "invalid";
                return shared.say(Event::Item { id, item, error });
            }
        };
        self.runtime.spawn(async move {
            let done = site.0.write().await.put_item(site.1, &edit).await;
            let error = done.as_ref().err().map_or("", refusal);
            shared.say(Event::Item { id, item, error });
        });
    }

    pub fn remove_item(&self, id: u64, item: String, base: u64) {
        let shared = self.shared.clone();
        let site = match self.editing(id) {
            Ok(site) => site,
            Err(error) => return shared.say(Event::Item { id, item, error }),
        };
        self.runtime.spawn(async move {
            let mut remote = site.0.write().await;
            let done = remote.remove_item(site.1, &item, base, false).await;
            drop(remote);
            let error = done.as_ref().err().map_or("", refusal);
            shared.say(Event::Item { id, item, error });
        });
    }

    /// Пустой edit удаляет проект name. Итог приходит событием, новый список — через наблюдение.
    pub fn edit_project(&self, id: u64, name: String, edit: Option<ProjectEdit>) {
        let shared = self.shared.clone();
        let (remote, attempt) = match self.editing(id) {
            Ok(site) => site,
            Err(error) => return shared.say(Event::Project { id, name, error }),
        };
        self.runtime.spawn(async move {
            let done = {
                let mut remote = remote.write().await;
                match &edit {
                    Some(edit) => remote.save_project(attempt, edit).await,
                    None => remote.remove_project(attempt, &name).await,
                }
            };
            let error = done.as_ref().err().map_or("", refusal);
            shared.say(Event::Project { id, name, error });
        });
    }
}

/// Держит сведения свежими, пока живо соединение. Оборвался только канал — открывает его снова.
pub(crate) async fn follow(
    shared: Weak<Shared>,
    id: u64,
    remote: Arc<RwLock<Remote>>,
    attempt: Attempt,
    world: Arc<Mutex<World>>,
    first: oneshot::Sender<()>,
) {
    let mut first = Some(first);
    let mut pause = Duration::from_secs(1);
    loop {
        // Замок держится только на время открытия канала.
        let opened = remote.read().await.watch_world(attempt).await;
        let mut watch = match opened {
            Ok(watch) => watch,
            Err(Error::AgentDenied | Error::AgentVersion | Error::NotReady) => return,
            Err(_) => {
                sleep(pause).await;
                pause = (pause * 2).min(Duration::from_secs(30));
                continue;
            }
        };
        while let Ok(update) = watch.next().await {
            pause = Duration::from_secs(1);
            held(&world).take(update);
            if let Some(first) = first.take() {
                let _ = first.send(());
            }
            let Some(shared) = shared.upgrade() else {
                return;
            };
            shared.tell_world(id, &world);
        }
        held(&world).fresh = false;
        let Some(shared) = shared.upgrade() else {
            return;
        };
        shared.tell_world(id, &world);
        drop(shared);
        if matches!(&*remote.read().await.phases().borrow(), Phase::Interrupted) {
            return;
        }
        sleep(pause).await;
    }
}

impl Shared {
    fn tell_world(&self, id: u64, world: &Mutex<World>) {
        if !held(world).told.swap(true, Ordering::AcqRel) {
            self.say(Event::World { id });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_newer_agent_is_never_replaced_by_an_older_one() {
        let facts = |release: &str| Facts {
            release: Some(release.into()),
            ..Facts::default()
        };
        let own = Version::parse("0.2.0").unwrap();
        assert_eq!(trouble(&facts("0.10.0"), &own), "newer");
        assert_eq!(trouble(&facts("0.1.9"), &own), "unsupported_system");
        assert_eq!(trouble(&facts("мусор"), &own), "unsupported_system");
    }

    #[test]
    fn old_readings_stay_but_are_marked_as_old() {
        let machine = Machine {
            hostname: "demo".into(),
            os: "Ubuntu 24.04".into(),
            uptime_seconds: 90_000,
            cores: 4,
            load: [0.5, 0.4, 0.3],
            cpu_percent: 25.0,
            memory_used: 1,
            memory_total: 2,
            disk_used: 3,
            disk_total: 4,
        };
        let mut world = World::default();
        assert_eq!(world.view()["machine"], json!({}));
        world.take(WorldUpdate {
            machine: Some(machine),
            projects: None,
            items: None,
            layout: None,
            editable: true,
        });
        world.fresh = false;
        let view = world.view();
        assert_eq!(view["machine"]["cpu_used"], json!(1.0));
        assert_eq!(
            (&view["fresh"], &view["editable"]),
            (&json!(false), &json!(true))
        );
    }
}
