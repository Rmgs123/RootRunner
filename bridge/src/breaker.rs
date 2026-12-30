//! Рубильник комнаты: прочитать, что затронет действие, показать человеку и выполнить ровно подтверждённое.
//! Планы лежат здесь и расходуются одним запуском, клиент видит только их описание.
use std::sync::{Arc, Mutex};

use rootrunner_core::{
    Attempt,
    agent::Source,
    ssh::{
        ControlAction, ControlError, ControlOutcome, ControlPlan, ControlState, Controller, Remote,
    },
};
use serde_json::{Value, json};
use tokio::sync::RwLock;

use crate::engine::{Engine, Event, held};

/// Планы последнего открытого рубильника и номер его запроса.
pub(crate) type Ready = Mutex<Option<(i64, Vec<ControlPlan>)>>;

pub fn action(name: &str) -> Option<ControlAction> {
    match name {
        "start" => Some(ControlAction::Start),
        "stop" => Some(ControlAction::Stop),
        "restart" => Some(ControlAction::Restart),
        _ => None,
    }
}

fn up(state: &ControlState) -> bool {
    !matches!(
        state.state.as_str(),
        "inactive" | "failed" | "created" | "exited" | "dead"
    )
}

/// Что ещё предложить, когда план перезапуска уже прочитан. Работающее не запускают, остановленное не останавливают.
fn offers(states: &[ControlState]) -> (bool, &'static [ControlAction]) {
    let works = states.iter().filter(|state| up(state)).count();
    if works == 0 {
        (false, &[ControlAction::Start])
    } else if works == states.len() {
        (true, &[ControlAction::Stop])
    } else {
        (true, &[ControlAction::Start, ControlAction::Stop])
    }
}

async fn plans(controller: &Controller, source: &Source) -> Result<Vec<ControlPlan>, ControlError> {
    let first = match controller.prepare(source, ControlAction::Restart).await {
        Ok(plan) => plan,
        // Защищённую службу нельзя остановить, но поднять упавшую можно.
        Err(ControlError::Protected) => {
            let plan = controller.prepare(source, ControlAction::Start).await?;
            return if plan.preview().states.iter().any(up) {
                Err(ControlError::Protected)
            } else {
                Ok(vec![plan])
            };
        }
        Err(error) => return Err(error),
    };
    let (keep, more) = offers(&first.preview().states);
    let mut out = Vec::new();
    if keep {
        out.push(first);
    }
    for action in more {
        out.push(controller.prepare(source, *action).await?);
    }
    Ok(out)
}

async fn reach(remote: &RwLock<Remote>, attempt: Attempt) -> Option<Controller> {
    remote.read().await.controller(attempt).ok()
}

/// Отказ до отправки из-за обрыва выглядит в ядре как запрет. Человеку важно знать, что на сервер ничего не ушло.
fn honest(outcome: ControlOutcome, linked: bool) -> Value {
    match outcome {
        ControlOutcome::Error(ControlError::Denied) if !linked => json!({ "status": "unsent" }),
        other => json!(other),
    }
}

impl Engine {
    /// Читает, что сделает рубильник с этим источником. Прежние планы забываются сразу.
    pub fn plan_control(&self, id: u64, serial: i64, source: Option<Source>) {
        let shared = self.shared.clone();
        let say = move |data| {
            shared.say(Event::Control {
                id,
                serial,
                done: false,
                data,
            });
        };
        let site = self.editing(id).ok().zip(self.ready_plans(id));
        let (Some(((remote, attempt), ready)), Some(source)) = (site, source) else {
            return say(json!({ "status": "unsent" }));
        };
        *held(&ready) = None;
        self.runtime.spawn(async move {
            let found = match reach(&remote, attempt).await {
                Some(controller) => plans(&controller, &source).await,
                None => Err(ControlError::Denied),
            };
            let data = match found {
                Ok(plans) => {
                    let views: Vec<_> = plans.iter().map(ControlPlan::preview).collect();
                    let data = json!({ "status": "ready", "plans": views });
                    // Медленный ответ на прежний вопрос не вытесняет новый.
                    let mut ready = held(&ready);
                    if ready.as_ref().is_none_or(|(last, _)| *last < serial) {
                        *ready = Some((serial, plans));
                    }
                    data
                }
                Err(error) => honest(
                    ControlOutcome::Error(error),
                    reach(&remote, attempt).await.is_some(),
                ),
            };
            say(data);
        });
    }

    /// Выполняет подтверждённое действие один раз. Любой другой номер или повтор ничего не отправляет.
    pub fn run_control(&self, id: u64, serial: i64, action: Option<ControlAction>) {
        let shared = self.shared.clone();
        let plan = self.ready_plans(id).and_then(|ready| {
            let (own, plans) = held(&ready).take()?;
            let chosen = plans
                .into_iter()
                .find(|plan| Some(plan.preview().action) == action)?;
            (own == serial).then_some(chosen)
        });
        let site = self.editing(id).ok().zip(plan);
        let room = self.room_of(id);
        self.runtime.spawn(async move {
            let data = match site {
                Some(((remote, attempt), plan)) => match reach(&remote, attempt).await {
                    Some(controller) => {
                        let outcome = controller.run(plan).await;
                        honest(outcome, reach(&remote, attempt).await.is_some())
                    }
                    None => json!({ "status": "unsent" }),
                },
                None => json!({ "status": "unsent" }),
            };
            // Новое состояние нужно видеть сразу, а не через десять секунд.
            if let Some(room) = room {
                held(&room).hurry();
            }
            shared.say(Event::Control {
                id,
                serial,
                done: true,
                data,
            });
        });
    }

    /// Человек отошёл от рубильника: подтвердить прежние планы уже нельзя.
    pub fn drop_control(&self, id: u64) {
        if let Some(ready) = self.ready_plans(id) {
            *held(&ready) = None;
        }
    }

    fn ready_plans(&self, id: u64) -> Option<Arc<Ready>> {
        let slots = held(&self.shared.slots);
        Some(slots.get(&id)?.open.as_ref()?.control.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn states(list: &[&str]) -> Vec<ControlState> {
        list.iter()
            .map(|state| ControlState {
                id: "x".into(),
                state: (*state).into(),
                health: None,
                restart: "no".into(),
            })
            .collect()
    }

    #[test]
    fn only_sensible_actions_are_offered() {
        use ControlAction::{Start, Stop};
        for (seen, keep, more) in [
            (&["active"][..], true, &[Stop][..]),
            (&["inactive"], false, &[Start]),
            (&["failed"], false, &[Start]),
            (&["activating"], true, &[Stop]),
            (&["running", "restarting"], true, &[Stop]),
            (&["exited", "created"], false, &[Start]),
            (&["running", "exited"], true, &[Start, Stop]),
        ] {
            assert_eq!(offers(&states(seen)), (keep, more), "{seen:?}");
        }
    }

    #[test]
    fn a_lost_link_is_not_called_a_refusal() {
        let denied = || ControlOutcome::Error(ControlError::Denied);
        assert_eq!(honest(denied(), false)["status"], "unsent");
        assert_eq!(honest(denied(), true)["status"], "denied");
        let unknown = ControlOutcome::Error(ControlError::Unknown);
        assert_eq!(honest(unknown, false)["status"], "unknown");
        let failed = ControlOutcome::Error(ControlError::Failed { code: 23 });
        assert_eq!(
            honest(failed, true),
            json!({ "status": "failed", "code": 23 })
        );
    }

    #[test]
    fn unknown_actions_do_nothing() {
        assert_eq!(action("restart"), Some(ControlAction::Restart));
        assert_eq!(action("kill"), None);
    }
}
