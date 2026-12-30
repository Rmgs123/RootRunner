//! Каталог сервера и место в папках для комнаты, в которой стоит человек. Только чтение, один наблюдатель на соединение.
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

use rootrunner_core::{
    agent::SourceKind,
    ssh::{Folder, SourceReader, Status},
};
use serde_json::{Value, json};
use tokio::time::{Duration, Instant, sleep};

use crate::{
    engine::{Engine, Event, held},
    readings::Site,
};

const CATALOG: Duration = Duration::from_secs(10);
/// Свободное место раздела дешёвое, подсчёт папки обходит её целиком.
const DISK: Duration = Duration::from_secs(15);
const SIZE: Duration = Duration::from_secs(300);
/// Больше папок одна комната не измеряет, чтобы не занимать диск сервера.
const FOLDERS: usize = 24;

/// Что смотрит человек и что уже прочитано.
#[derive(Default)]
pub(crate) struct Room {
    /// Проект комнаты. Пусто — человек вышел, чтения нет.
    project: String,
    catalog: Value,
    folders: HashMap<String, Folder>,
    /// Перечитать каталог вне очереди.
    soon: bool,
}

impl Room {
    pub fn hurry(&mut self) {
        self.soon = true;
    }

    pub fn project(&self) -> &str {
        &self.project
    }

    pub fn catalog(&self) -> Value {
        self.catalog.clone()
    }
}

struct Due {
    disk: Instant,
    size: Instant,
}

/// Размер прежнего замера остаётся со своим временем, пока новый не посчитан. Закрытая папка не показывает ничего старого.
fn merge(old: Option<Folder>, mut new: Folder) -> Folder {
    if let Some(old) = old
        && new.status == Status::Ok
        && new.used.is_none()
    {
        new.used = old.used;
        new.measured_at = old.measured_at;
        new.partial = old.partial;
        new.top = old.top;
    }
    new
}

async fn measure(reader: &SourceReader, path: &str, whole: bool) -> Option<Folder> {
    if whole {
        reader.folder(path).await.ok()
    } else {
        reader.disk(path).await.ok()
    }
}

impl Engine {
    /// Комната проекта, чьи предметы сейчас на виду. Пустое имя останавливает чтение.
    pub fn watch_room(&self, id: u64, project: String) {
        let mut slots = held(&self.shared.slots);
        let Some(slot) = slots.get_mut(&id) else {
            return;
        };
        let Some(open) = &slot.open else { return };
        held(&open.room).project = project;
        if slot.room.as_ref().is_some_and(|task| !task.is_finished()) {
            return;
        }
        let (remote, attempt) = (open.remote.clone(), open.attempt);
        let (world, room) = (open.world.clone(), open.room.clone());
        let weak = Arc::downgrade(&self.shared);
        let screens = Site {
            id,
            shared: weak.clone(),
            remote: remote.clone(),
            attempt,
            world: world.clone(),
            room: room.clone(),
            readings: open.readings.clone(),
        };
        if let Some(old) = slot.readings.take() {
            old.abort();
        }
        slot.readings = Some(self.runtime.spawn(screens.follow()).abort_handle());
        let task = async move {
            let Ok(reader) = remote.read().await.source_reader(attempt) else {
                return;
            };
            let mut catalog = Instant::now();
            let mut due = HashMap::<String, Due>::new();
            loop {
                let project = held(&room).project.clone();
                let paths = held(&world).sources(&project, SourceKind::Folder);
                let units = held(&world).sources(&project, SourceKind::Unit);
                if project.is_empty() || !held(&world).fresh {
                    sleep(Duration::from_millis(500)).await;
                    continue;
                }
                let mut news = false;
                if std::mem::take(&mut held(&room).soon) {
                    catalog = Instant::now();
                }
                if catalog <= Instant::now() {
                    if let Ok(found) = reader.catalog_with(&units).await {
                        held(&room).catalog = json!(found);
                        news = true;
                    }
                    catalog = Instant::now() + CATALOG;
                }
                due.retain(|path, _| paths.contains(path));
                held(&room).folders.retain(|path, _| paths.contains(path));
                for path in paths.into_iter().take(FOLDERS) {
                    let now = Instant::now();
                    let next = due.entry(path.clone()).or_insert(Due {
                        disk: now,
                        size: now,
                    });
                    let whole = next.size <= now;
                    if !whole && next.disk > now {
                        continue;
                    }
                    let answer = measure(&reader, &path, whole).await;
                    let now = Instant::now();
                    next.disk = now + DISK;
                    if whole {
                        next.size = now + SIZE;
                    }
                    if let Some(answer) = answer {
                        let mut room = held(&room);
                        let old = room.folders.remove(&path);
                        room.folders.insert(path, merge(old, answer));
                        news = true;
                    }
                }
                {
                    let Some(shared) = weak.upgrade() else { return };
                    let current = held(&shared.slots)
                        .get(&id)
                        .and_then(|slot| slot.open.as_ref())
                        .is_some_and(|open| Arc::ptr_eq(&open.room, &room));
                    if !current {
                        return;
                    }
                    if news && held(&world).fresh {
                        shared.say(Event::Room { id });
                    }
                }
                sleep(Duration::from_millis(500)).await;
            }
        };
        slot.room = Some(self.runtime.spawn(task).abort_handle());
    }

    pub(crate) fn room_of(&self, id: u64) -> Option<Arc<Mutex<Room>>> {
        let slots = held(&self.shared.slots);
        Some(slots.get(&id)?.open.as_ref()?.room.clone())
    }

    /// Прочитанное: catalog и folders. Пусто, пока ничего нет или связь прервалась.
    pub fn room(&self, id: u64) -> Value {
        let slots = held(&self.shared.slots);
        let Some(open) = slots.get(&id).and_then(|slot| slot.open.as_ref()) else {
            return json!({});
        };
        view(&open.room)
    }
}

fn view(room: &Mutex<Room>) -> Value {
    let room = held(room);
    if room.catalog.is_null() && room.folders.is_empty() {
        return json!({});
    }
    let catalog = if room.catalog.is_null() {
        json!({})
    } else {
        room.catalog.clone()
    };
    json!({ "catalog": catalog, "folders": room.folders.values().collect::<Vec<_>>() })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn folder(status: Status, used: Option<u64>) -> Folder {
        Folder {
            status,
            used,
            measured_at: used.map(|_| 100),
            ..Folder::default()
        }
    }

    #[test]
    fn a_quick_poll_keeps_the_last_size_and_denial_hides_it() {
        let size = merge(None, folder(Status::Ok, Some(7)));
        let polled = merge(Some(size), folder(Status::Ok, None));
        assert_eq!((polled.used, polled.measured_at), (Some(7), Some(100)));
        let closed = merge(Some(polled), folder(Status::Denied, None));
        assert_eq!((closed.used, closed.measured_at), (None, None));
        let fresh = merge(Some(closed), folder(Status::Ok, Some(0)));
        assert_eq!(fresh.used, Some(0));
    }

    #[test]
    fn an_empty_room_says_nothing() {
        assert_eq!(view(&Mutex::default()), json!({}));
    }
}
