use std::{collections::BTreeMap, future::Future, sync::Arc, time::Duration};

use super::{
    BUSY, Call, DENIED, Grant, INVALID, OFFLINE, Registry, Reply, UNKNOWN, command, rooms,
};
use crate::{
    Attempt, Phase, Version,
    ssh::{self, Profile, Remote},
};
use serde_json::{Value, json};
use tokio::{
    sync::{Semaphore, watch},
    time::timeout,
};

const MAX_LOGINS: usize = 4;
const QUEUE: Duration = Duration::from_secs(20);
const BEFORE: &str = "Соединение прервано до отправки команды. Команда не выполнялась.";
const UNLOCK: &str = "Попросите пользователя открыть RootRunner и разблокировать вход.";
const WORLD: &str = "Нет доступа к комнате. Проверьте права и версию агента в RootRunner.";

struct Login {
    generation: u64,
    remote: Remote,
    attempt: Attempt,
}

impl Login {
    fn live(&mut self) -> bool {
        matches!(self.remote.state().phase(), Phase::Shared | Phase::Basic)
    }
}

#[derive(Clone, Copy)]
pub(super) enum Stamp {
    List(u64),
    Profile(u64, u64),
    Refusal,
}

pub(super) struct Session {
    access: watch::Receiver<Registry>,
    version: Version,
    logins: BTreeMap<u64, Login>,
    limit: Arc<Semaphore>,
}

impl Session {
    pub fn new(access: watch::Receiver<Registry>, version: Version, limit: Arc<Semaphore>) -> Self {
        Self {
            access,
            version,
            logins: BTreeMap::new(),
            limit,
        }
    }

    pub fn current(&self, stamp: Stamp) -> bool {
        let state = self.access.borrow();
        !state.closed
            && match stamp {
                Stamp::List(number) => state.generation == number,
                Stamp::Profile(id, number) => state
                    .allowed
                    .get(&id)
                    .is_some_and(|g| g.generation == number),
                Stamp::Refusal => true,
            }
    }

    fn prune(&mut self) -> bool {
        let state = self.access.borrow_and_update();
        self.logins.retain(|id, login| {
            state
                .allowed
                .get(id)
                .is_some_and(|g| g.generation == login.generation)
                && login.live()
        });
        !state.closed
    }

    pub async fn wait<T>(&mut self, f: impl Future<Output = T>) -> Option<T> {
        // guarded() may already have consumed the shutdown notification.
        if self.access.borrow().closed {
            return None;
        }
        tokio::pin!(f);
        loop {
            tokio::select! {
                biased;
                change = self.access.changed() => {
                    if change.is_err() || !self.prune() {
                        return None;
                    }
                },
                result = &mut f => return Some(result),
            }
        }
    }

    async fn guarded<T>(&mut self, stamp: Stamp, f: impl Future<Output = T>) -> Option<T> {
        tokio::pin!(f);
        loop {
            if !self.current(stamp) {
                return None;
            }
            tokio::select! {
                biased;
                change = self.access.changed() => {
                    if change.is_err() || !self.prune() {
                        return None;
                    }
                },
                result = &mut f => return self.current(stamp).then_some(result),
            }
        }
    }

    pub fn generation(&self) -> u64 {
        self.access.borrow().generation
    }

    pub async fn dispatch(&mut self, call: Call, started: u64) -> (Stamp, Reply) {
        if !self.prune() {
            return (Stamp::Refusal, Err(OFFLINE.into()));
        }
        let Some(id) = call.server() else {
            let state = self.access.borrow();
            let servers: Vec<_> = state
                .allowed
                .iter()
                .map(|(id, g)| {
                    json!({
                        "id":id,"name":g.name,"description":g.description,
                        "state":if self.logins.contains_key(id){"connected"}else{"disconnected"}
                    })
                })
                .collect();
            return (
                Stamp::List(state.generation),
                Ok(data(json!({"servers":servers}))),
            );
        };
        let Some(grant) = self
            .access
            .borrow()
            .allowed
            .get(&id)
            .filter(|g| g.generation <= started)
            .cloned()
        else {
            return (Stamp::Refusal, Err(DENIED.into()));
        };
        let stamp = Stamp::Profile(id, grant.generation);
        if let Call::Run(args) = &call
            && (args.command.trim().is_empty()
                || args.command.len() > 8192
                || args.command.contains('\0')
                || !(1..=120).contains(&args.timeout_s.unwrap_or(30)))
        {
            return (stamp, Err(INVALID.into()));
        }
        // Other assistants may hold every slot for a while. A revocation ends the wait.
        let turn = timeout(QUEUE, self.limit.clone().acquire_owned());
        let _permit = match self.guarded(stamp, turn).await {
            Some(Ok(Ok(permit))) => permit,
            Some(_) => return (stamp, Err(BUSY.into())),
            None => return (stamp, Err(DENIED.into())),
        };
        let login = self.logins.remove(&id);
        if login.is_none() && self.logins.len() >= MAX_LOGINS {
            self.logins.pop_first();
        }
        let version = self.version.clone();
        let work = async move {
            let mut login = match login {
                Some(login) => login,
                None => connect(&grant, version).await?,
            };
            // Also decrements on cancellation by the deadline or admission change.
            struct Busy<'a>(&'a std::sync::atomic::AtomicUsize);
            impl Drop for Busy<'_> {
                fn drop(&mut self) {
                    self.0.fetch_sub(1, std::sync::atomic::Ordering::Relaxed);
                }
            }
            grant
                .busy
                .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let _busy = Busy(&grant.busy);
            let answer = match call {
                Call::Run(args) => command::run(&login.remote, login.attempt, args).await,
                _ if login.remote.state().phase() != &Phase::Shared => Err(WORLD.into()),
                call => {
                    let _lock = if call.changes() {
                        Some(grant.edit.lock().await)
                    } else {
                        None
                    };
                    rooms::handle(&mut login.remote, login.attempt, call).await
                }
            };
            Ok::<_, String>((login, answer))
        };
        // The active login lives inside work. Cancelling it also drops its SSH route.
        let result = self
            .guarded(stamp, timeout(Duration::from_secs(180), work))
            .await;
        let reply = match result {
            None => Err(DENIED.into()),
            Some(Err(_)) => Err(UNKNOWN.into()),
            Some(Ok(Err(e))) => Err(e),
            Some(Ok(Ok((mut login, response)))) => {
                if login.live() && response.as_ref().err().is_none_or(|s| s != UNKNOWN) {
                    self.logins.insert(id, login);
                }
                response.map(data)
            }
        };
        (stamp, reply)
    }
}

async fn connect(grant: &Grant, version: Version) -> Result<Login, String> {
    let profile = Profile::from_json(&grant.profile).map_err(|_| UNLOCK)?;
    let mut remote = Remote::new(profile, version);
    remote.set_secrets(grant.secrets.clone());
    let attempt = timeout(Duration::from_secs(40), remote.connect())
        .await
        .map_err(|_| BEFORE)?
        .map_err(|e| refused(&e))?;
    grant.sessions(Some(remote.phases()));
    Ok(Login {
        remote,
        attempt,
        generation: grant.generation,
    })
}

fn refused(e: &ssh::Error) -> &'static str {
    use ssh::Error::*;
    match e {
        Jump { source, .. } => refused(source),
        UnknownHostKey | ChangedHostKey | DestinationLogin => {
            "Вход отклонён. Проверьте ключ хоста в RootRunner."
        }
        SecretRequired { .. }
        | Identity
        | Authentication
        | Profile
        | UnsupportedKey
        | UnsupportedLogin => UNLOCK,
        AgentUnavailable | AgentDenied | AgentVersion => WORLD,
        _ => BEFORE,
    }
}

pub(super) fn data(mut v: Value) -> Value {
    fn clean(v: &mut Value) {
        match v {
            Value::String(s) => s.retain(|c| {
                let hidden = matches!(c, '\u{061c}' | '\u{200b}'..='\u{200f}' |
                    '\u{2028}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{feff}');
                c == '\n' || !(c.is_control() || hidden)
            }),
            Value::Array(a) => a.iter_mut().for_each(clean),
            Value::Object(o) => o.values_mut().for_each(clean),
            _ => {}
        }
    }
    clean(&mut v);
    json!({"untrusted_data":v})
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::gate::Run;
    use zeroize::Zeroizing;

    #[tokio::test]
    async fn revoke_cancels_pending_and_discards_late_result_even_after_regrant() {
        let (tx, rx) = watch::channel(Registry::default());
        let mut session = Session::new(rx, Version::new(0, 4, 0), Arc::new(Semaphore::new(1)));
        let allow = |n| {
            tx.send_modify(|s| {
                s.generation = n;
                s.allowed.insert(
                    7,
                    Arc::new(Grant {
                        generation: n,
                        name: "demo".into(),
                        description: String::new(),
                        profile: Zeroizing::new(vec![]),
                        secrets: Default::default(),
                        edit: Default::default(),
                        sessions: Default::default(),
                        busy: Default::default(),
                    }),
                );
            })
        };
        let call = || {
            Call::Run(Run {
                server: 7,
                command: "true".into(),
                timeout_s: None,
            })
        };
        let absent = session.dispatch(call(), 0).await.1;
        allow(1);
        let stamp = Stamp::Profile(7, 1);
        let pending = session.guarded(stamp, std::future::pending::<()>());
        let (_, got) = tokio::join!(
            async {
                tokio::task::yield_now().await;
                tx.send_modify(|s| {
                    s.generation += 1;
                    s.allowed.clear()
                });
            },
            pending
        );
        assert!(got.is_none());
        assert_eq!(session.dispatch(call(), 2).await.1, absent);
        allow(3);
        assert_eq!(session.dispatch(call(), 1).await.1, absent);
        assert!(!session.current(stamp));
        assert!(
            session
                .guarded(Stamp::Profile(7, 3), async {
                    allow(4);
                    "old"
                })
                .await
                .is_none()
        );
        tx.send_modify(|s| s.closed = true);
        assert!(!session.prune());
        assert!(
            timeout(
                Duration::from_secs(1),
                session.wait(std::future::pending::<()>())
            )
            .await
            .unwrap()
            .is_none()
        );
    }
}
