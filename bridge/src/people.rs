//! Другие участники: кто на сервере, где стоит, кого можно пригласить. Свой канал на каждое соединение,
//! поэтому терминалы, файлы и сведения мира его не ждут.

use std::{
    collections::BTreeMap,
    hash::{BuildHasher, RandomState},
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use rootrunner_core::{
    Attempt, Phase,
    agent::{self, Access, Person, Presence},
    ssh::{Account, Error, InstallError, Remote},
};
use serde_json::{Value, json};
use tokio::{
    sync::{RwLock, watch},
    time::{sleep, timeout},
};

use crate::engine::{Engine, Event, Shared, held};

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
}

impl Default for Crowd {
    fn default() -> Self {
        Self {
            people: Mutex::default(),
            state: Mutex::new(""),
            told: AtomicBool::new(false),
            mine: watch::Sender::new(Presence::default()),
            spoke: watch::Sender::new(false),
        }
    }
}

impl Crowd {
    fn hear(&self, people: Vec<Person>, gone: Vec<u64>) {
        let mut known = held(&self.people);
        // Новый канал рассказывает обо всех заново, прежние номера в нём ничего не значат.
        if std::mem::replace(&mut *held(&self.state), "fresh") != "fresh" {
            known.clear();
        }
        for id in gone {
            known.remove(&id);
        }
        known.extend(people.into_iter().map(|person| (person.id, person)));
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
                let heard = |people, gone| {
                    crowd.hear(people, gone);
                    if let Some(shared) = shared.upgrade() {
                        shared.tell_people(id, &crowd);
                    }
                };
                match attendance.run(crowd.mine.subscribe(), heard).await {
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
}
