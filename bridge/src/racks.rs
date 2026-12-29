//! One read-only observer per SSH connection, shared by every room.
use crate::engine::{Engine, Event, held};
use serde_json::{Value, json};
use std::sync::Arc;
use tokio::time::{Duration, sleep};

impl Engine {
    pub fn watch_racks(&self, id: u64) {
        let mut slots = held(&self.shared.slots);
        let Some(slot) = slots.get_mut(&id) else {
            return;
        };
        let Some(open) = &slot.open else { return };
        if slot.racks.as_ref().is_some_and(|task| !task.is_finished()) {
            return;
        }
        let (remote, attempt) = (open.remote.clone(), open.attempt);
        let (world, snapshot) = (open.world.clone(), open.racks.clone());
        let weak = Arc::downgrade(&self.shared);
        slot.racks = Some(
            self.runtime
                .spawn(async move {
                    let Ok(reader) = remote.read().await.rack_reader(attempt) else {
                        return;
                    };
                    loop {
                        // Never keep a connection lock across the probe or the timer.
                        if !held(&world).fresh {
                            sleep(Duration::from_secs(1)).await;
                            continue;
                        }
                        let data = reader
                            .read()
                            .await
                            .ok()
                            .and_then(|report| serde_json::to_value(report).ok())
                            .unwrap_or_else(|| json!({}));
                        {
                            let Some(shared) = weak.upgrade() else { return };
                            let slots = held(&shared.slots);
                            if !slots
                                .get(&id)
                                .and_then(|s| s.open.as_ref())
                                .is_some_and(|now| Arc::ptr_eq(&snapshot, &now.racks))
                            {
                                return;
                            }
                            if held(&world).fresh {
                                *held(&snapshot) = data;
                                shared.say(Event::Racks { id });
                            }
                        }
                        sleep(Duration::from_secs(8)).await;
                    }
                })
                .abort_handle(),
        );
    }

    pub fn racks(&self, id: u64) -> Value {
        let slots = held(&self.shared.slots);
        slots
            .get(&id)
            .and_then(|slot| slot.open.as_ref())
            .filter(|open| held(&open.world).fresh)
            .map(|open| held(&open.racks).clone())
            .filter(Value::is_object)
            .unwrap_or_else(|| json!({}))
    }
}
