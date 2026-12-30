//! Допуски ИИ переживают смену сцены. Только поток интерфейса меняет их и читает итоги входа.
use std::{collections::HashMap, path::Path};

use rootrunner_core::{Version, gate::Gate, ssh::Secrets};
use serde_json::{Value, json};
use tokio::runtime::{Builder, Runtime};

use crate::{
    engine::{Engine, held},
    store::{Server, Store},
};

const STOPPED: &str = "Шлюз остановлен. Перезапустите RootRunner";
const MISSING: &str = "Список серверов недоступен";

#[derive(Default)]
pub(crate) struct Access {
    service: Option<(Gate, Runtime)>,
    problem: String,
    // Только подтверждённый вход по сохранённому маршруту. Ключ — id, не адрес.
    unlocked: HashMap<u64, Secrets>,
    pending: HashMap<u64, (i64, Vec<u8>)>,
    errors: HashMap<u64, String>,
}

impl Drop for Access {
    fn drop(&mut self) {
        if let Some((gate, rt)) = self.service.take() {
            let _ = rt.block_on(gate.shutdown());
        }
    }
}

impl Access {
    pub fn start(&mut self, dir: &Path, version: Version, store: &Store) {
        let start = || {
            let rt = Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .thread_name("rootrunner-ai")
                .build()?;
            let gate = {
                let _scope = rt.enter();
                Gate::start(dir, version)?
            };
            Ok::<_, std::io::Error>((gate, rt))
        };
        match start() {
            Ok(service) => self.service = Some(service),
            Err(error) => {
                self.problem = format!(
                    "Не удалось открыть локальный канал ИИ. Проверьте права на каталог данных и другие запуски ({error})"
                );
                return;
            }
        }
        for s in store.all().iter().filter(|s| s.ai) {
            self.publish(s);
        }
    }

    fn gate(&self) -> Option<&Gate> {
        self.service
            .as_ref()
            .map(|(gate, _)| gate)
            .filter(|g| g.running())
    }

    fn allowed(&self, id: u64) -> bool {
        self.gate().is_some_and(|g| g.sessions().contains_key(&id))
    }

    fn publish(&mut self, server: &Server) {
        let id = server.id;
        let name = if server.name.trim().is_empty() {
            format!("Сервер {id}")
        } else {
            server.name.clone()
        };
        let Some(gate) = self.gate() else { return };
        let secrets = self.unlocked.get(&id).cloned().unwrap_or_default();
        if gate
            .allow(name, server.about.clone(), server.profile(), secrets)
            .is_err()
        {
            self.errors.insert(
                id,
                "Доступ закрыт. Проверьте профиль и предел в 256 разрешений".into(),
            );
        } else {
            self.errors.remove(&id);
        }
    }

    pub fn revoke(&mut self, id: u64) {
        if let Some(g) = self.gate() {
            g.revoke(id);
        }
        self.errors.remove(&id);
        self.unlocked.remove(&id);
        self.pending.remove(&id);
    }

    /// Личное соединение закрыто. Закрытому для ИИ серверу пароль больше не нужен.
    pub fn left(&mut self, id: u64) {
        self.pending.remove(&id);
        if !self.allowed(id) {
            self.unlocked.remove(&id);
        }
    }

    pub fn leave(&mut self) {
        self.pending.clear();
        let allowed = self.gate().map(Gate::sessions).unwrap_or_default();
        self.unlocked.retain(|id, _| allowed.contains_key(id));
    }

    pub fn login(&mut self, server: &Server, saved: bool, serial: i64, secrets: &Secrets) {
        let id = server.id;
        self.pending.remove(&id);
        if !saved || !(0..=server.via.len()).any(|hop| secrets.get(hop).is_some()) {
            return;
        }
        let on = self.allowed(id);
        self.revoke(id);
        if on {
            self.publish(server);
        }
        self.pending.insert(id, (serial, server.profile()));
    }

    pub fn verified(&mut self, server: &Server, serial: i64, secrets: &Secrets) {
        let id = server.id;
        if !self
            .pending
            .get(&id)
            .is_some_and(|(n, p)| *n == serial && *p == server.profile())
        {
            return;
        }
        self.pending.remove(&id);
        self.unlocked.insert(id, secrets.clone());
        if self.allowed(id) {
            self.publish(server);
        }
    }

    fn change(
        &mut self,
        store: &mut Store,
        id: u64,
        action: &str,
        text: String,
    ) -> Result<(), &'static str> {
        let on = match action {
            "allow" => true,
            "revoke" => false,
            "about" => self.allowed(id),
            "disconnect" => {
                return self
                    .gate()
                    .and_then(|g| g.disconnect(id))
                    .map(|_| ())
                    .ok_or("Доступ уже закрыт");
            }
            _ => return Err("Неизвестное действие"),
        };
        if action == "revoke" {
            self.revoke(id);
        }
        if on && self.gate().is_none() {
            return Err(STOPPED);
        }
        let about = (action == "about").then(|| {
            text.trim()
                .chars()
                .filter(|c| !c.is_control())
                .take(120)
                .collect()
        });
        if action == "about"
            && let Some(g) = self.gate()
        {
            g.revoke(id);
        }
        if let Err(problem) = store.access(id, on, about) {
            self.revoke(id);
            return Err(problem);
        }
        if on {
            self.publish(store.find(id).ok_or(MISSING)?);
            if !self.allowed(id) {
                let _ = store.access(id, false, None);
                return Err("Проверьте профиль и предел в 256 разрешений");
            }
        }
        Ok(())
    }
}

impl Engine {
    pub fn change_access(&self, id: u64, action: &str, text: String) -> String {
        let mut store = held(&self.shared.store);
        let Some(store) = store.as_mut() else {
            return MISSING.into();
        };
        held(&self.access)
            .change(store, id, action, text)
            .err()
            .unwrap_or_default()
            .into()
    }

    pub fn access_state(&self, details: bool) -> Value {
        let store = held(&self.shared.store);
        let access = held(&self.access);
        let gate = access.gate();
        let sessions = gate.map(Gate::sessions).unwrap_or_default();
        let busy = gate.map(Gate::busy).unwrap_or_default();
        let mut result = json!({"running":gate.is_some(),"servers":sessions.len(),
            "sessions":sessions.values().sum::<usize>(), "busy":!busy.is_empty()});
        if details {
            result["problem"] = json!(if store.is_none() {
                MISSING
            } else if !access.problem.is_empty() {
                &access.problem
            } else if gate.is_none() {
                STOPPED
            } else {
                ""
            });
            result["servers"] = Value::Array(store.as_ref().map_or(&[][..],Store::all).iter().map(|s| {
                json!({"id":s.id.to_string(),"name":s.name,"address":s.node.label(),"user":s.node.user,
                    "about":s.about,"allowed":sessions.contains_key(&s.id),
                    "sessions":sessions.get(&s.id).copied().unwrap_or_default(),"busy":busy.contains(&s.id),
                    "error":access.errors.get(&s.id).map(String::as_str).unwrap_or_default()})
            }).collect());
        }
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn start(dir: &Path) -> Engine {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        engine.open(dir, true).unwrap();
        engine
    }

    fn old(dir: &Path) {
        fs::write(dir.join("servers.json"),r#"{"schema":"rootrunner.servers.v1","next":2,"servers":[{"id":1,"host":"test.example","user":"demo","auth":"password","port":22,"checked_at":17}]}"#).unwrap();
    }

    #[test]
    fn old_profiles_are_closed_and_gate_survives_scene() {
        let dir = tempfile::tempdir().unwrap();
        old(dir.path());
        let mut engine = start(dir.path());
        assert_eq!(engine.access_state(false)["servers"], 0);
        assert!(
            engine
                .change_access(1, "about", "Only test".into())
                .is_empty()
        );
        assert!(engine.change_access(1, "allow", String::new()).is_empty());
        let key = dir.path().join("gate/connect.v1");
        let before = fs::read(&key).unwrap();
        engine.leave().unwrap();
        assert_eq!(fs::read(&key).unwrap(), before);
        assert_eq!(engine.access_state(false)["servers"], 1);
        drop(engine);
        assert!(!key.exists());
        let mut engine = start(dir.path());
        assert_ne!(fs::read(&key).unwrap(), before);
        assert_eq!(engine.access_state(false)["servers"], 1);
        let mut s = engine.servers().remove(0);
        assert_eq!((s.checked_at, s.about.as_str()), (17, "Only test"));
        s.node.user = "other".into();
        engine.save(s).unwrap();
        assert_eq!(engine.access_state(false)["servers"], 0);
        assert!(!engine.servers()[0].ai);
        assert!(engine.change_access(1, "allow", String::new()).is_empty());
        assert!(engine.remove(1));
        assert_eq!(engine.access_state(false)["servers"], 0);
    }

    #[test]
    fn revoke_before_io_and_late_authentication() {
        let dir = tempfile::tempdir().unwrap();
        old(dir.path());
        let engine = start(dir.path());
        assert!(engine.change_access(1, "allow", String::new()).is_empty());
        let mut secrets = Secrets::new();
        secrets.insert(0, "temporary".into());
        let server = engine.servers().remove(0);
        held(&engine.access).login(&server, true, 42, &secrets);
        fs::create_dir(dir.path().join("servers.json.new")).unwrap();
        assert!(!engine.change_access(1, "revoke", String::new()).is_empty());
        held(&engine.access).verified(&server, 42, &secrets);
        engine.refresh_servers();
        assert!(!held(&engine.access).unlocked.contains_key(&1));
        assert_eq!(engine.access_state(false)["servers"], 0);
        assert!(!engine.change_access(1, "allow", String::new()).is_empty());
        assert_eq!(engine.access_state(false)["servers"], 0);
        drop(engine);
        let engine = start(dir.path());
        assert_eq!(engine.access_state(false)["servers"], 0);
        fs::remove_dir(dir.path().join("servers.json.new")).unwrap();
        assert!(engine.change_access(1, "allow", String::new()).is_empty());
        drop(engine);
        assert_eq!(start(dir.path()).access_state(false)["servers"], 1);
    }

    #[test]
    fn disconnect_forgets_the_password_unless_ai_needs_it() {
        let dir = tempfile::tempdir().unwrap();
        old(dir.path());
        let mut engine = start(dir.path());
        let mut secrets = Secrets::new();
        secrets.insert(0, "temporary".into());
        let server = engine.servers().remove(0);
        let enter = |engine: &Engine| {
            held(&engine.access).login(&server, true, 7, &secrets);
            held(&engine.access).verified(&server, 7, &secrets);
        };
        enter(&engine);
        assert!(held(&engine.access).unlocked.contains_key(&1));
        engine.disconnect(1);
        assert!(!held(&engine.access).unlocked.contains_key(&1));
        assert!(engine.change_access(1, "allow", String::new()).is_empty());
        enter(&engine);
        engine.disconnect(1);
        assert!(held(&engine.access).unlocked.contains_key(&1));
    }

    #[test]
    fn broken_store_or_gate_cannot_grant_access() {
        let dir = tempfile::tempdir().unwrap();
        old(dir.path());
        let first = start(dir.path());
        assert!(first.change_access(1, "allow", String::new()).is_empty());
        let second = start(dir.path());
        assert_eq!(second.servers().len(), 1);
        assert_eq!(second.access_state(false)["running"], false);
        assert!(
            !second.access_state(true)["problem"]
                .as_str()
                .unwrap()
                .is_empty()
        );
        fs::write(dir.path().join("servers.json"), "{").unwrap();
        first.refresh_servers();
        assert_eq!(first.access_state(false)["servers"], 0);
        assert!(Store::open(dir.path()).is_err());
    }
}
