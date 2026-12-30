//! Другие участники: кто на сервере, где стоит, кого можно пригласить. Свой канал на каждое соединение,
//! поэтому терминалы, файлы и сведения мира его не ждут.

use std::{
    collections::{BTreeMap, HashMap},
    hash::{BuildHasher, RandomState},
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use rootrunner_core::{
    Attempt, Phase,
    agent::{self, Access, Boards, Person, Presence, Show},
    ssh::{Account, Error, InstallError, News, Remote, Stage},
};
use rootrunner_terminal::{ScreenUpdate, SessionState};
use serde_json::{Value, json};
use tokio::{
    runtime::Runtime,
    sync::{RwLock, watch},
    task::AbortHandle,
    time::{sleep, timeout},
};

use crate::{
    engine::{Engine, Event, Shared, Term, held},
    screen,
};

/// Как часто показанный другим экран читается заново.
const GLANCE: Duration = Duration::from_millis(100);

/// Что известно о людях на одном сервере.
pub(crate) struct Crowd {
    people: Mutex<BTreeMap<u64, Person>>,
    /// "" — ещё нет вестей, fresh, lost — канал оборвался, denied — доступ отозван, full — мест нет.
    state: Mutex<&'static str>,
    /// Клиент ещё не прочитал прошлое изменение.
    pub told: AtomicBool,
    /// Что рассказываем о себе.
    mine: watch::Sender<Presence>,
    /// Клиент уже сказал о себе хоть раз.
    spoke: watch::Sender<bool>,
    /// Свои терминалы, которые видят другие, и те, кто за ними следит: монитор → задача.
    stage: Arc<Stage>,
    shows: Mutex<HashMap<String, AbortHandle>>,
    /// Чужие экраны этой комнаты: номер человека и монитор.
    pub screens: Mutex<Boards<(u64, String)>>,
    pub painted: AtomicBool,
}

impl Drop for Crowd {
    fn drop(&mut self) {
        for (_, task) in held(&self.shows).drain() {
            task.abort();
        }
    }
}

impl Default for Crowd {
    fn default() -> Self {
        Self {
            people: Mutex::default(),
            state: Mutex::new(""),
            told: AtomicBool::new(false),
            mine: watch::Sender::new(Presence::default()),
            spoke: watch::Sender::new(false),
            stage: Arc::default(),
            shows: Mutex::default(),
            screens: Mutex::default(),
            painted: AtomicBool::new(false),
        }
    }
}

impl Crowd {
    fn hear(&self, people: Vec<Person>, gone: Vec<u64>) {
        let mut known = held(&self.people);
        // Новый канал рассказывает обо всех заново, прежние номера в нём ничего не значат.
        if std::mem::replace(&mut *held(&self.state), "fresh") != "fresh" {
            known.clear();
            held(&self.screens).clear();
        }
        for id in gone {
            known.remove(&id);
        }
        known.extend(people.into_iter().map(|person| (person.id, person)));
    }

    /// Следит за терминалом, пока он работает. На том же мониторе прежний показ заканчивается.
    pub fn show(
        &self,
        runtime: &Runtime,
        term: &Arc<Term>,
        monitor: String,
        place: String,
    ) -> bool {
        self.hide(&monitor);
        let mut seen = None;
        // До первого чтения, чтобы не пропустить вывод между ними.
        let mut stirred = term.stir();
        let first = picture(term, &monitor, &place, &mut seen);
        if !first.is_some_and(|show| self.stage.show(show)) {
            return false;
        }
        let (stage, weak) = (self.stage.clone(), Arc::downgrade(term));
        let name = monitor.clone();
        let task = runtime.spawn(async move {
            loop {
                sleep(GLANCE).await;
                // Терминал закрыли, вместе с ним исчез и отправитель.
                if stirred.changed().await.is_err() {
                    break;
                }
                let Some(term) = weak.upgrade() else { break };
                let Some(show) = picture(&term, &name, &place, &mut seen) else {
                    break;
                };
                stage.show(show);
            }
            stage.hide(&name);
        });
        held(&self.shows).insert(monitor, task.abort_handle());
        true
    }

    pub fn hide(&self, monitor: &str) {
        if let Some(task) = held(&self.shows).remove(monitor) {
            task.abort();
        }
        self.stage.hide(monitor);
    }

    /// Непринятое имя не должно отключать от остальных: тогда видна только учётная запись.
    fn say(&self, mut about: Presence) {
        if !about.valid() {
            about.name.clear();
        }
        if about.valid() {
            self.mine.send_if_modified(|now| {
                let new = *now != about;
                *now = about;
                new
            });
            self.spoke.send_replace(true);
        }
    }
}

/// Отличает эту запущенную программу от другой под той же учётной записью.
pub(crate) fn mark() -> u64 {
    RandomState::new().hash_one(0)
}

/// Что изменилось на экране с прошлого раза. None — оболочка завершилась.
fn picture(
    term: &Term,
    monitor: &str,
    place: &str,
    seen: &mut Option<(u64, [u16; 2])>,
) -> Option<Show> {
    let screen = term.screen();
    if screen.state() != SessionState::Active {
        return None;
    }
    let (size, cursor) = (screen.size(), screen.cursor());
    let size = [size.columns, size.rows];
    let since = seen.filter(|(_, old)| *old == size).map(|(at, _)| at);
    let update = screen.changes_since(since);
    *seen = Some((update.revision(), size));
    let row = |(at, row)| (at, screen::shown(row));
    let (whole, rows) = match &update {
        ScreenUpdate::Unchanged { .. } => (false, Vec::new()),
        ScreenUpdate::Full(all) => (true, (0..).zip(&all.rows).map(row).collect()),
        ScreenUpdate::Patch(patch) => {
            let rows = patch.rows.iter().flatten();
            (false, rows.map(|r| row((r.row, &r.content))).collect())
        }
    };
    Some(Show {
        screen: monitor.into(),
        place: place.into(),
        title: screen.title().into(),
        size,
        cursor: cursor.visible.then_some([cursor.column, cursor.row]),
        whole,
        rows,
    })
}

fn role(access: Option<Access>) -> &'static str {
    match access {
        Some(Access::EditLayout) => "editor",
        Some(Access::View) => "viewer",
        None => "",
    }
}

fn view(list: Vec<Account>) -> Value {
    let row =
        |a: Account| json!({ "uid": a.uid, "name": a.name, "role": role(a.access), "you": a.you });
    list.into_iter().map(row).collect()
}

impl Engine {
    /// Что видят другие на этом сервере. Частые вызовы сливаются в последний.
    pub fn here(&self, id: u64, about: Presence) {
        if let Some(open) = held(&self.shared.slots)
            .get(&id)
            .and_then(|slot| slot.open.as_ref())
        {
            open.crowd.say(about);
        }
    }

    pub fn people(&self, id: u64) -> (&'static str, Vec<Person>) {
        let slots = held(&self.shared.slots);
        let Some(open) = slots.get(&id).and_then(|slot| slot.open.as_ref()) else {
            return ("", Vec::new());
        };
        let people = held(&open.crowd.people).values().cloned().collect();
        let state = *held(&open.crowd.state);
        (state, people)
    }

    /// Учётные записи сервера и их доступ. role: editor, viewer или пусто — отозвать. Без uid только читает.
    /// После правки список приходит заново.
    pub fn accounts(&self, id: u64, change: Option<(u32, Option<Access>)>) {
        let shared = self.shared.clone();
        let site = held(&self.shared.slots)
            .get(&id)
            .and_then(|slot| slot.open.as_ref())
            .map(|open| (open.remote.clone(), open.attempt));
        let answer = move |error, list| Event::Accounts {
            id,
            uid: change.map_or(-1, |(uid, _)| i64::from(uid)),
            error,
            list,
        };
        let Some((remote, attempt)) = site else {
            return shared.say(answer("link_lost", Value::Null));
        };
        self.runtime.spawn(async move {
            let remote = remote.read().await;
            let done = match change {
                Some((uid, Some(access))) => remote.invite(attempt, uid, access).await,
                Some((uid, None)) => remote.dismiss(attempt, uid).await,
                None => Ok(()),
            };
            let list = remote.accounts(attempt).await;
            drop(remote);
            let error = done.err().or(list.as_ref().err().copied());
            shared.say(answer(
                error.map_or("", InstallError::code),
                list.map_or(Value::Null, view),
            ));
        });
    }
}

/// Держит канал участников, пока живо соединение.
pub(crate) async fn attend(
    shared: Weak<Shared>,
    id: u64,
    remote: Arc<RwLock<Remote>>,
    attempt: Attempt,
    crowd: Arc<Crowd>,
    mark: u64,
) {
    // Иначе остальные на миг увидели бы человека без имени.
    let mut spoke = crowd.spoke.subscribe();
    let _ = timeout(Duration::from_secs(1), spoke.wait_for(|spoke| *spoke)).await;
    let mut pause = Duration::from_secs(1);
    loop {
        // Замок держится только на время открытия канала.
        let opened = remote.read().await.attend(attempt, mark).await;
        let ended = match opened {
            Ok(attendance) => {
                let heard = |news| {
                    let (told, event) = match news {
                        News::People(people, gone) => {
                            crowd.hear(people, gone);
                            (&crowd.told, Event::People { id })
                        }
                        News::Shown(by, show) => {
                            held(&crowd.screens).put((by, show.screen.clone()), show);
                            (&crowd.painted, Event::Shows { id })
                        }
                        News::Hidden(by, screen) => {
                            held(&crowd.screens).remove(&(by, screen));
                            (&crowd.painted, Event::Shows { id })
                        }
                    };
                    if let Some(shared) = shared.upgrade()
                        && !told.swap(true, Ordering::AcqRel)
                    {
                        shared.say(event);
                    }
                };
                let stage = crowd.stage.clone();
                match attendance.run(crowd.mine.subscribe(), stage, heard).await {
                    Some(error) => error,
                    None => return,
                }
            }
            Err(error) => error,
        };
        let state = match ended {
            Error::AgentDenied => "denied",
            Error::World(agent::Error::Full) => "full",
            _ => "lost",
        };
        if std::mem::replace(&mut *held(&crowd.state), state) == "fresh" {
            pause = Duration::from_secs(1);
        }
        let Some(shared) = shared.upgrade() else {
            return;
        };
        shared.tell_people(id, &crowd);
        drop(shared);
        if matches!(
            ended,
            Error::AgentDenied | Error::AgentVersion | Error::NotReady
        ) || matches!(&*remote.read().await.phases().borrow(), Phase::Interrupted)
        {
            return;
        }
        sleep(pause).await;
        pause = (pause * 2).min(Duration::from_secs(30));
    }
}

impl Shared {
    fn tell_people(&self, id: u64, crowd: &Crowd) {
        if !crowd.told.swap(true, Ordering::AcqRel) {
            self.say(Event::People { id });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_new_channel_starts_a_new_list_and_a_bad_name_is_dropped() {
        let person = |id| Person {
            id,
            account: "anna".into(),
            you: false,
            quiet: false,
            about: Presence::default(),
        };
        let crowd = Crowd::default();
        crowd.hear(vec![person(1), person(2)], vec![]);
        crowd.hear(vec![person(3)], vec![1]);
        let ids = |crowd: &Crowd| held(&crowd.people).keys().copied().collect::<Vec<_>>();
        assert_eq!(ids(&crowd), [2, 3]);
        *held(&crowd.state) = "lost";
        assert_eq!(ids(&crowd), [2, 3]);
        crowd.hear(vec![person(1)], vec![]);
        assert_eq!(ids(&crowd), [1]);

        crowd.say(Presence {
            name: "a\u{202e}b".into(),
            place: "lobby".into(),
            ..Presence::default()
        });
        assert_eq!(crowd.mine.borrow().name, "");
        assert_eq!(crowd.mine.borrow().place, "lobby");
        crowd.say(Presence {
            place: "vault".into(),
            ..Presence::default()
        });
        assert_eq!(crowd.mine.borrow().place, "lobby");
    }

    #[test]
    fn a_shown_terminal_follows_its_output_and_ends_with_it() {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()
            .unwrap();
        let crowd = Crowd::default();
        let term = Term::blank(7);
        let show =
            |monitor: &str, place: &str| crowd.show(&runtime, &term, monitor.into(), place.into());
        assert!(!show("desk-1", "vault") && !show("a b", "lobby"));
        assert!(show("desk-1", "lobby"));
        // Другой показ на том же мониторе заменяет прежний.
        assert!(show("desk-1", "lobby"));
        assert_eq!(crowd.stage.screens(), ["desk-1"]);
        for k in 2..=agent::MAX_SHOWS {
            assert!(show(&format!("desk-{k}"), "lobby"));
        }
        assert!(!show("one-more", "lobby"));
        crowd.hide("desk-2");
        assert_eq!(crowd.stage.screens().len(), agent::MAX_SHOWS - 1);
        term.end();
        let end = std::time::Instant::now() + Duration::from_secs(5);
        while !crowd.stage.screens().is_empty() {
            assert!(std::time::Instant::now() < end);
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(!show("desk-1", "lobby"));
    }
}
