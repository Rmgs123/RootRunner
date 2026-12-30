//! Local MCP service hosted by the desktop application.

mod command;
mod ipc;
mod rooms;
mod session;
mod tools;

pub use ipc::Connector;
pub use tools::*;

use std::{
    collections::BTreeMap,
    io,
    path::Path,
    sync::{Arc, Mutex},
};
use tokio::{sync::watch, task::JoinHandle};
use zeroize::Zeroizing;

use crate::{
    Phase, Version,
    ssh::{self, Profile, Secrets},
};

const OFFLINE: &str = "RootRunner не запущен. Попросите пользователя открыть приложение";
const UNKNOWN: &str =
    "Результат неизвестен, сначала проверьте состояние на сервере. Не повторяйте команду вслепую.";
const DENIED: &str = "Сервер недоступен или доступ отозван.";
const BUSY: &str = "Достигнут предел одновременных запросов RootRunner.";
const INVALID: &str = "Проверьте параметры инструмента.";
type Reply = Result<serde_json::Value, String>;

// Keep the bridge's validated serialization: Profile deliberately isn't Clone.
// No disk lookup, debug formatting, or IPC serialization of credentials.
struct Grant {
    generation: u64,
    name: String,
    description: String,
    profile: Zeroizing<Vec<u8>>,
    secrets: Secrets,
    edit: tokio::sync::Mutex<()>,
    sessions: Mutex<Vec<watch::Receiver<Phase>>>,
    busy: std::sync::atomic::AtomicUsize,
}

impl Grant {
    // Phase observers neither retain the login nor wait behind a running command.
    fn sessions(&self, add: Option<watch::Receiver<Phase>>) -> usize {
        let mut list = self.sessions.lock().unwrap_or_else(|e| e.into_inner());
        list.retain(|p| {
            p.has_changed().is_ok() && matches!(*p.borrow(), Phase::Basic | Phase::Shared)
        });
        list.extend(add);
        list.len()
    }
}

#[derive(Default)]
struct Registry {
    generation: u64,
    allowed: BTreeMap<u64, Arc<Grant>>,
    closed: bool,
}

/// One per desktop instance. Only the bridge owns the sending end of this channel.
/// Each replacement invalidates every older login and outstanding call for that id.
pub struct Gate {
    access: watch::Sender<Registry>,
    task: JoinHandle<io::Result<()>>,
}

impl Gate {
    /// Call inside the application's Tokio runtime with its private data directory.
    pub fn start(dir: &Path, version: Version) -> io::Result<Self> {
        let (access, rx) = watch::channel(Registry::default());
        let listener = ipc::Listener::bind(dir)?;
        let task = tokio::spawn(listener.serve(rx, version));
        Ok(Self { access, task })
    }

    /// Publish an explicitly enabled Server::profile() snapshot. Returns its admission number.
    pub fn allow(
        &self,
        name: String,
        description: String,
        profile: Vec<u8>,
        secrets: Secrets,
    ) -> Result<u64, ssh::Error> {
        let profile = Zeroizing::new(profile);
        let id = Profile::from_json(&profile)?.id().0;
        if id == 0 || name.trim().is_empty() || name.len() > 256 || description.len() > 2048 {
            return Err(ssh::Error::Profile);
        }
        let mut result = Err(ssh::Error::NotReady);
        self.access.send_if_modified(|state| {
            if state.closed || (state.allowed.len() >= 256 && !state.allowed.contains_key(&id)) {
                return false;
            }
            state.generation += 1;
            let generation = state.generation;
            state.allowed.insert(
                id,
                Arc::new(Grant {
                    generation,
                    name,
                    description,
                    profile,
                    secrets,
                    edit: Default::default(),
                    sessions: Default::default(),
                    busy: Default::default(),
                }),
            );
            result = Ok(generation);
            true
        });
        result
    }

    /// Also call before changing a route, identity or secret, or deleting a profile.
    pub fn revoke(&self, id: u64) -> u64 {
        let mut generation = 0;
        self.access.send_modify(|state| {
            state.generation += 1;
            generation = state.generation;
            state.allowed.remove(&id);
        });
        generation
    }

    /// SSH sessions per enabled profile, including busy ones. Never counts personal slots.
    pub fn sessions(&self) -> BTreeMap<u64, usize> {
        self.access
            .borrow()
            .allowed
            .iter()
            .map(|(&id, grant)| (id, grant.sessions(None)))
            .collect()
    }

    pub fn running(&self) -> bool {
        !self.task.is_finished()
    }

    pub fn busy(&self) -> Vec<u64> {
        self.access
            .borrow()
            .allowed
            .iter()
            .filter_map(|(&id, g)| {
                (g.busy.load(std::sync::atomic::Ordering::Relaxed) != 0).then_some(id)
            })
            .collect()
    }

    /// Close existing AI logins without clearing the checkbox. No new login
    /// is established until a fresh request arrives.
    pub fn disconnect(&self, id: u64) -> Option<u64> {
        let mut result = None;
        self.access.send_if_modified(|state| {
            let Some(grant) = state.allowed.get_mut(&id) else {
                return false;
            };
            state.generation += 1;
            *grant = Arc::new(Grant {
                generation: state.generation,
                name: grant.name.clone(),
                description: grant.description.clone(),
                profile: grant.profile.clone(),
                secrets: grant.secrets.clone(),
                edit: Default::default(),
                sessions: Default::default(),
                busy: Default::default(),
            });
            result = Some(state.generation);
            true
        });
        result
    }

    pub async fn shutdown(self) -> io::Result<()> {
        self.access.send_modify(|s| {
            s.closed = true;
            s.allowed.clear();
        });
        self.task
            .await
            .map_err(|_| io::Error::other("gate task stopped"))?
    }
}

#[cfg(test)]
mod tests;
