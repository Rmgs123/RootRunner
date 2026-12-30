//! One confirmed operation, bound to the SSH attempt that prepared it.
use super::{Attempt, Error, Link, Operation, Phase, Remote, install, on_jump::Job};
use crate::agent::{Source, SourceKind};
use russh::ChannelMsg;
use serde::Serialize;
use std::{fmt::Write, sync::Arc, time::Duration};
use tokio::{sync::watch, time::timeout};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum ControlAction {
    Start,
    Stop,
    Restart,
}

impl ControlAction {
    fn verb(self) -> &'static str {
        match self {
            Self::Start => "start",
            Self::Stop => "stop",
            Self::Restart => "restart",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, thiserror::Error)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum ControlError {
    #[error("control failed ({code})")]
    Failed { code: u8 },
    #[error("operation denied")]
    Denied,
    #[error("root or non-interactive authorization required")]
    NeedsRoot,
    #[error("protected service")]
    Protected,
    #[error("prepare again and confirm the new target")]
    Changed,
    #[error("source not found")]
    Missing,
    #[error("container engine does not answer, nothing was sent")]
    Unavailable,
    #[error("server time limit reached")]
    Timeout,
    #[error("result unknown, inspect the source before acting again")]
    Unknown,
}

#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct ControlState {
    /// Canonical unit name or full container ID.
    pub id: String,
    /// ActiveState (systemd) or State.Status (Docker).
    pub state: String,
    pub health: Option<String>,
    pub restart: String,
}

#[derive(Debug, Serialize)]
pub struct ControlPreview {
    pub target: Source,
    pub action: ControlAction,
    pub login: String,
    pub user: String,
    pub needs_root: bool,
    pub states: Vec<ControlState>,
    pub dependents: Vec<String>,
    pub triggered_by: Vec<String>,
    pub autostart: Option<bool>,
}

/// Deliberately neither Clone nor Deserialize. Only a read-only preview
/// crosses the UI boundary. Dropping this value cancels the confirmation.
#[derive(Debug)]
pub struct ControlPlan {
    attempt: Attempt,
    preview: ControlPreview,
    stamp: String,
}

impl ControlPlan {
    pub fn preview(&self) -> &ControlPreview {
        &self.preview
    }
}

#[derive(Debug, Serialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum ControlOutcome {
    Done {
        states: Vec<ControlState>,
    },
    #[serde(untagged)]
    Error(ControlError),
}

pub struct Controller {
    link: Arc<Link>,
    attempt: Attempt,
    phase: watch::Receiver<Phase>,
}

impl Remote {
    pub fn controller(&self, attempt: Attempt) -> Result<Controller, Error> {
        Ok(Controller {
            link: self.ready(attempt, Operation::EditWorld)?.clone(),
            attempt,
            phase: self.phases(),
        })
    }
}

impl Controller {
    pub async fn prepare(
        &self,
        target: &Source,
        action: ControlAction,
    ) -> Result<ControlPlan, ControlError> {
        if !valid(target) {
            return Err(ControlError::Denied);
        }
        let bytes = self.exchange(&script(target, action, "")).await?;
        let (preview, stamp) = parse_plan(&bytes, target, action)?;
        Ok(ControlPlan {
            attempt: self.attempt,
            preview,
            stamp,
        })
    }

    pub async fn run(&self, plan: ControlPlan) -> ControlOutcome {
        if plan.attempt != self.attempt {
            return ControlOutcome::Error(ControlError::Denied);
        }
        let view = &plan.preview;
        let script = script(&view.target, view.action, &plan.stamp);
        match self
            .exchange(&script)
            .await
            .and_then(|data| parse_done(&data, view))
        {
            Ok(states) => ControlOutcome::Done { states },
            Err(error) => ControlOutcome::Error(error),
        }
    }

    fn live(&self) -> bool {
        // A later login can also reach Shared. Never revive a handle that
        // has seen a transition away from the original editor session.
        !self.link.is_closed()
            && *self.phase.borrow() == Phase::Shared
            && matches!(self.phase.has_changed(), Ok(false))
    }

    // install::run returns on the first rr-done. Here even a second end
    // marker invalidates the reply, so read through exit and channel close.
    async fn exchange(&self, script: &str) -> Result<Vec<u8>, ControlError> {
        use ControlError::{Denied, Unknown};
        if !self.live() {
            return Err(Denied);
        }
        let mut channel = super::bounded(async {
            let channel = self
                .link
                .channel_open_session()
                .await
                .map_err(|_| Error::Channel)?;
            let command = self.link.master.as_ref().map_or_else(
                || install::AS_USER.to_owned(),
                |master| master.command(Job::Script(install::AS_USER)),
            );
            channel
                .exec(true, command)
                .await
                .map_err(|_| Error::Channel)?;
            Ok(channel)
        })
        .await
        .map_err(|_| Denied)?;
        if !self.live() {
            return Err(Denied);
        }
        // Once any part of the script may have been sent, only a complete
        // reply proves the outcome. Never retry even on a local timeout.
        timeout(Duration::from_secs(30), async {
            channel.data(script.as_bytes()).await.map_err(|_| Unknown)?;
            channel.eof().await.map_err(|_| Unknown)?;
            let mut answer = Vec::new();
            let mut exited = false;
            while let Some(message) = channel.wait().await {
                match message {
                    ChannelMsg::Data { data } if answer.len() + data.len() <= 65536 => {
                        answer.extend_from_slice(&data);
                    }
                    ChannelMsg::ExitStatus { exit_status: 0 } if !exited => exited = true,
                    ChannelMsg::Close if exited => return Ok(answer),
                    ChannelMsg::Success | ChannelMsg::Eof | ChannelMsg::WindowAdjusted { .. } => {}
                    _ => return Err(Unknown),
                }
            }
            Err(Unknown)
        })
        .await
        .map_err(|_| Unknown)?
    }
}

fn token(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 255
        && !s.starts_with('-')
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-:@\\".contains(&b))
}

fn valid(target: &Source) -> bool {
    let name = &target.name;
    target.valid()
        && target.path.as_deref().is_none_or(|p| {
            p.strip_prefix('/').is_some_and(|rest| {
                rest.split('/')
                    .all(|part| !matches!(part, "." | ".." | "") && part.len() <= 255)
            })
        })
        && match target.kind {
            SourceKind::Unit => {
                token(name)
                    && name.rsplit_once('.').is_some_and(|(base, suffix)| {
                        !base.is_empty() && matches!(suffix, "service" | "socket")
                    })
            }
            SourceKind::Compose => name
                .split_once('/')
                .is_some_and(|(p, s)| token(p) && token(s)),
            SourceKind::Container => token(name) && target.path.is_none(),
            _ => false,
        }
}

fn hex(text: &str) -> String {
    let mut encoded = String::with_capacity(text.len() * 2);
    for b in text.bytes() {
        write!(encoded, "{b:02x}").unwrap();
    }
    encoded
}

fn script(source: &Source, action: ControlAction, stamp: &str) -> String {
    include_str!("control.sh")
        .replace('\r', "")
        .replace("@KIND@", source.kind.as_str())
        .replace("@NAME@", &hex(&source.name))
        .replace("@PATH@", &hex(source.path.as_deref().unwrap_or_default()))
        .replace("@ACTION@", action.verb())
        .replace("@STAMP@", stamp)
}

fn digest(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
}

fn reply(bytes: &[u8]) -> Result<&str, ControlError> {
    use ControlError::*;
    let body = std::str::from_utf8(bytes)
        .ok()
        .and_then(|s| s.strip_prefix("rr-control-v1\n"))
        .and_then(|s| s.strip_suffix("\nrr-end\n"))
        .ok_or(Unknown)?;
    Err(match body {
        "denied" => Denied,
        "needs_root" => NeedsRoot,
        "protected" => Protected,
        "changed" => Changed,
        "missing" => Missing,
        "unavailable" => Unavailable,
        "timeout" => Timeout,
        "unknown" => Unknown,
        _ if body.starts_with("failed ") => {
            let code = body[7..].parse::<u8>().map_err(|_| Unknown)?;
            if code == 0 || body[7..] != code.to_string() {
                return Err(Unknown);
            }
            Failed { code }
        }
        _ => return Ok(body),
    })
}

fn states<'a>(lines: impl Iterator<Item = &'a str>, kind: SourceKind) -> Option<Vec<ControlState>> {
    let mut rows = Vec::new();
    for line in lines {
        let ["state", id, state, health, restart]: [&str; 5] =
            line.split(' ').collect::<Vec<_>>().try_into().ok()?
        else {
            return None;
        };
        if rows.len() >= 256
            || rows
                .last()
                .is_some_and(|v: &ControlState| v.id.as_str() >= id)
        {
            return None;
        }
        let valid = if kind == SourceKind::Unit {
            token(id)
                && id != ".service"
                && id.ends_with(".service")
                && health == "-"
                && matches!(
                    restart,
                    "no" | "always"
                        | "on-success"
                        | "on-failure"
                        | "on-abnormal"
                        | "on-watchdog"
                        | "on-abort"
                )
                && matches!(
                    state,
                    "active"
                        | "inactive"
                        | "failed"
                        | "activating"
                        | "deactivating"
                        | "reloading"
                        | "refreshing"
                        | "maintenance"
                )
        } else {
            digest(id)
                && matches!(restart, "no" | "always" | "on-failure" | "unless-stopped")
                && matches!(
                    state,
                    "created"
                        | "running"
                        | "paused"
                        | "restarting"
                        | "removing"
                        | "exited"
                        | "dead"
                )
                && matches!(health, "-" | "starting" | "healthy" | "unhealthy")
        };
        if !valid {
            return None;
        }
        rows.push(ControlState {
            id: id.into(),
            state: state.into(),
            health: (health != "-").then(|| health.into()),
            restart: restart.into(),
        });
    }
    (!rows.is_empty() && (kind == SourceKind::Compose || rows.len() == 1)).then_some(rows)
}

fn warnings(line: &str, tag: &str) -> Option<Vec<String>> {
    let mut parts = line.split(' ');
    if parts.next()? != tag {
        return None;
    }
    parts.map(|name| token(name).then(|| name.into())).collect()
}

fn parse_plan(
    bytes: &[u8],
    target: &Source,
    action: ControlAction,
) -> Result<(ControlPreview, String), ControlError> {
    use ControlError::Unknown;
    let mut lines = reply(bytes)?.split('\n');
    let ["plan", login, user, route, boot, stamp]: [&str; 6] = lines
        .next()
        .ok_or(Unknown)?
        .split(' ')
        .collect::<Vec<_>>()
        .try_into()
        .map_err(|_| Unknown)?
    else {
        return Err(Unknown);
    };
    let unit = target.kind == SourceKind::Unit;
    let autostart = match (unit, boot) {
        (true, "yes") => Some(true),
        (true, "no") => Some(false),
        (false, "-") => None,
        _ => return Err(Unknown),
    };
    let needs_root = match (route, user) {
        ("root", "root") => true,
        ("direct", name) if name == login && name != "root" => false,
        _ => return Err(Unknown),
    };
    let dependents = warnings(lines.next().ok_or(Unknown)?, "dependents").ok_or(Unknown)?;
    let triggered_by = warnings(lines.next().ok_or(Unknown)?, "triggers").ok_or(Unknown)?;
    if !token(login)
        || !digest(stamp)
        || (!unit && (!dependents.is_empty() || !triggered_by.is_empty()))
    {
        return Err(Unknown);
    }
    Ok((
        ControlPreview {
            target: target.clone(),
            action,
            login: login.into(),
            user: user.into(),
            needs_root,
            states: states(lines, target.kind).ok_or(Unknown)?,
            dependents,
            triggered_by,
            autostart,
        },
        stamp.into(),
    ))
}

fn parse_done(bytes: &[u8], view: &ControlPreview) -> Result<Vec<ControlState>, ControlError> {
    let body = reply(bytes)?
        .strip_prefix("done\n")
        .ok_or(ControlError::Unknown)?;
    let after = states(body.split('\n'), view.target.kind).ok_or(ControlError::Unknown)?;
    if after.len() != view.states.len()
        || !after.iter().zip(&view.states).all(|(a, b)| {
            a.id == b.id
                && match (view.target.kind == SourceKind::Unit, view.action) {
                    (true, ControlAction::Stop) => a.state == "inactive",
                    (true, _) => a.state == "active",
                    (false, ControlAction::Stop) => a.state == "exited" || a.state == "created",
                    (false, _) => a.state == "running",
                }
        })
    {
        return Err(ControlError::Unknown);
    }
    Ok(after)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ControlAction::*;
    use ControlError::*;

    fn target(kind: SourceKind, name: &str) -> Source {
        Source {
            kind,
            name: name.into(),
            path: (kind == SourceKind::Compose).then(|| "/srv/rr app".into()),
        }
    }

    fn frame(body: &str) -> Vec<u8> {
        format!("rr-control-v1\n{body}\nrr-end\n").into_bytes()
    }

    fn plan() -> Vec<u8> {
        frame(&format!(
            "plan editor root root no {}\ndependents worker.service\ntriggers api.socket\nstate api.service active - always",
            "f".repeat(64)
        ))
    }

    #[test]
    fn canonical_service_and_warnings_are_bound_to_the_plan() {
        let t = target(SourceKind::Unit, "alias.service");
        let (view, stamp) = parse_plan(&plan(), &t, Stop).unwrap();
        assert_eq!(view.states[0].id, "api.service");
        assert_eq!(view.states[0].restart, "always");
        assert_eq!(view.dependents, ["worker.service"]);
        assert_eq!(view.triggered_by, ["api.socket"]);
        assert_eq!(view.autostart, Some(false));
        assert_eq!(view.login, "editor");
        assert!(view.needs_root && view.user == "root");
        assert!(!serde_json::to_string(&view).unwrap().contains(&stamp));
        let done = frame("done\nstate api.service inactive - always");
        let states = parse_done(&done, &view).unwrap();
        assert_eq!(
            serde_json::to_value(ControlOutcome::Done { states }).unwrap()["status"],
            "done"
        );
        for bad in [
            "state alias.service inactive - no",
            "state api.service active - no",
            "state api.service failed - no",
            "state api.service inactive healthy no",
        ] {
            assert_eq!(
                parse_done(&frame(&format!("done\n{bad}")), &view),
                Err(Unknown)
            );
        }
    }

    #[test]
    fn all_errors_require_an_exact_frame_and_only_failed_has_a_code() {
        let t = target(SourceKind::Unit, "alias.service");
        let (view, _) = parse_plan(&plan(), &t, Restart).unwrap();
        for (body, expected) in [
            ("failed 125", Failed { code: 125 }),
            ("denied", Denied),
            ("needs_root", NeedsRoot),
            ("protected", Protected),
            ("changed", Changed),
            ("missing", Missing),
            ("unavailable", Unavailable),
            ("timeout", Timeout),
            ("unknown", Unknown),
            ("failed 0", Unknown),
            ("failed 256", Unknown),
            ("failed 2 private text", Unknown),
            ("failed +1", Unknown),
            ("denied\nrr-end", Unknown),
            ("denied\n", Unknown),
            ("garbage", Unknown),
            ("", Unknown),
        ] {
            assert_eq!(parse_plan(&frame(body), &t, Restart).unwrap_err(), expected);
            assert_eq!(parse_done(&frame(body), &view), Err(expected));
            if expected != Unknown {
                assert_eq!(
                    serde_json::to_value(ControlOutcome::Error(expected)).unwrap()["status"],
                    body.split(' ').next().unwrap()
                );
            }
        }
        assert_eq!(parse_done(&plan(), &view), Err(Unknown));
    }

    #[test]
    fn broken_or_duplicate_frames_never_confirm_anything() {
        let t = target(SourceKind::Unit, "alias.service");
        let (view, _) = parse_plan(&plan(), &t, Restart).unwrap();
        for good in [plan(), frame("done\nstate api.service active - no")] {
            for n in 0..good.len() {
                assert_eq!(parse_plan(&good[..n], &t, Restart).unwrap_err(), Unknown);
                assert_eq!(parse_done(&good[..n], &view), Err(Unknown));
            }
            for bad in [
                [good.as_slice(), b"rr-end\n"].concat(),
                [b"junk".as_slice(), &good].concat(),
                [good.as_slice(), b"\xff"].concat(),
                [good.as_slice(), &good].concat(),
            ] {
                assert_eq!(parse_plan(&bad, &t, Restart).unwrap_err(), Unknown);
                assert_eq!(parse_done(&bad, &view), Err(Unknown));
            }
        }
        let good = String::from_utf8(plan()).unwrap();
        for (from, to) in [
            ("root root", "root direct"),
            (" no ", " maybe "),
            ("worker.service", "bad\nname"),
            ("state ", ""),
            ("active", "magic"),
            ("fff", "'()"),
            ("always", "bad value"),
            ("triggers", "rr-end"),
        ] {
            assert_eq!(
                parse_plan(good.replace(from, to).as_bytes(), &t, Start).unwrap_err(),
                Unknown
            );
        }
    }

    #[test]
    fn confirm_the_whole_set_and_report_health_independently() {
        let a = "a".repeat(64);
        let b = "b".repeat(64);
        let rows = format!("state {a} running starting no\nstate {b} running unhealthy on-failure");
        let header = format!("plan editor editor direct - {a}\ndependents\ntriggers");
        let t = target(SourceKind::Compose, "p/web");
        let (view, _) = parse_plan(&frame(&format!("{header}\n{rows}")), &t, Start).unwrap();
        assert!(!view.needs_root && view.autostart.is_none());
        let reply = parse_done(&frame(&format!("done\n{rows}")), &view).unwrap();
        assert_eq!(reply[0].health.as_deref(), Some("starting"));
        assert_eq!(reply[1].health.as_deref(), Some("unhealthy"));
        for bad in [
            rows.replace(&b, &a),
            rows.replace(&a, "short"),
            rows.replace("starting", "ok"),
            rows.replace("running", "exited"),
            rows.lines().next().unwrap().to_string(),
        ] {
            assert_eq!(
                parse_done(&frame(&format!("done\n{bad}")), &view),
                Err(Unknown)
            );
        }
        let t = target(SourceKind::Container, "single");
        assert_eq!(
            parse_plan(&frame(&format!("{header}\n{rows}")), &t, Start).unwrap_err(),
            Unknown
        );
        let (view, _) = parse_plan(
            &frame(&format!("{header}\nstate {a} created - no")),
            &t,
            Restart,
        )
        .unwrap();
        assert_eq!(
            parse_done(
                &frame(&format!("done\nstate {a} running healthy no")),
                &view
            )
            .unwrap()[0]
                .health
                .as_deref(),
            Some("healthy")
        );
    }

    #[test]
    fn only_room_targets_and_never_shell_syntax() {
        for kind in [SourceKind::Process, SourceKind::Folder, SourceKind::App] {
            assert!(!valid(&target(kind, "example")));
        }
        for bad in [
            "-option",
            "a b",
            "$(touch BAD)",
            "x'",
            "\"name",
            "name\nrr-end",
            "*",
            "/tmp/a",
            "",
        ] {
            assert!(!valid(&target(SourceKind::Container, bad)));
            assert!(!valid(&target(SourceKind::Compose, &format!("app/{bad}"))));
            assert!(!valid(&target(SourceKind::Unit, &format!("{bad}.service"))));
        }
        let mut t = target(SourceKind::Compose, "rr-demo/web");
        t.path = Some("/srv/- ' \" $(touch SENTINEL)".into());
        assert!(valid(&t));
        let s = script(&t, Restart, "");
        assert!(!s.contains("SENTINEL") && !s.contains(&t.name));
        assert!(s.contains(&hex(&t.name)) && s.contains(&hex(t.path.as_ref().unwrap())));
        for path in ["/srv/../app", "bad", "/srv/bad\nname"] {
            t.path = Some(path.into());
            assert!(!valid(&t));
        }
    }
}
