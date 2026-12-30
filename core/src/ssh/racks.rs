//! Read-only snapshots taken as the SSH user. The agent never needs access to
//! Docker, nor can one visitor see the resources of a different login.
use super::{Attempt, Error, Link, Operation, Remote, install};
use serde::Serialize;
use std::{collections::BTreeMap, sync::Arc, time::Duration};
use tokio::time::timeout;

pub struct RackReader(Arc<Link>);

impl Remote {
    pub fn rack_reader(&self, attempt: Attempt) -> Result<RackReader, Error> {
        self.ready(attempt, Operation::ViewWorld)
            .cloned()
            .map(RackReader)
    }
}

impl RackReader {
    /// The caller can release its lock on Remote before opening this channel.
    pub async fn read(&self) -> Result<RackReport, Error> {
        let mut input = Input::default();
        let script = include_str!("racks.sh").replace('\r', "");
        timeout(
            Duration::from_secs(17),
            install::run(&self.0, install::AS_USER, &script, |line| input.line(line)),
        )
        .await
        .map_err(|_| Error::Timeout)?
        .map_err(|_| Error::Channel)?;
        Ok(input.finish())
    }
}

#[derive(Default, Debug, Serialize)]
pub struct RackReport {
    ms: Option<u64>,
    services: Source,
    docker: Source,
}

#[derive(Default, Debug, Serialize)]
struct Source {
    status: Option<&'static str>,
    cut: bool,
    rows: BTreeMap<String, Resource>,
    #[serde(skip)]
    bad: bool,
}

#[derive(Debug, Default, Serialize)]
struct Resource {
    name: String,
    state: &'static str,
    detail: String,
    cpu_ns: Option<u64>,
    memory: Option<u64>,
    restarts: Option<u64>,
    cpu_pct: Option<f64>,
    usage: Option<String>,
}

#[derive(Default)]
struct Input {
    report: RackReport,
    metrics: bool,
}

// Names cross a trust boundary. Keep control characters, terminal escapes,
// layout controls and unbounded text out of the model.
fn token(s: &str) -> bool {
    (1..=255).contains(&s.len())
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || b".-_:@\\".contains(&c))
}

fn counter(s: &str) -> Option<u64> {
    s.parse().ok().filter(|v| *v <= i64::MAX as u64)
}

fn unit(raw: &str) -> Option<(&str, Resource)> {
    let parts: [&str; 7] = raw.split('|').collect::<Vec<_>>().try_into().ok()?;
    let [id, active, sub, result, mem, cpu, restarts] = parts;
    if !token(id)
        || !id.ends_with(".service")
        || !token(active)
        || !token(sub)
        || (!result.is_empty() && !token(result))
    {
        return None;
    }
    let state = match (active, sub) {
        ("failed", _) => "failed",
        (_, "auto-restart" | "auto-restart-queued") => "restarting",
        ("active", "exited") => "completed",
        ("active", _) => "running",
        ("inactive", _) => "stopped",
        ("activating" | "deactivating" | "reloading" | "refreshing", _) => "changing",
        _ => "unknown",
    };
    let mut detail = active.to_owned();
    if active != sub {
        detail.push_str(&format!(" · {sub}"));
    }
    if !result.is_empty() && result != "success" {
        detail.push_str(&format!(" · {result}"));
    }
    Some((
        id,
        Resource {
            name: id.into(),
            state,
            detail,
            memory: counter(mem),
            cpu_ns: counter(cpu),
            restarts: counter(restarts),
            ..Resource::default()
        },
    ))
}

/// How a container ended. A stop on purpose ends with 143, or with 137 when
/// the program ignored the request. The probe marks those out of memory.
pub(super) fn ended(status: &str) -> Option<(&'static str, String)> {
    if status.starts_with("OOM (137)") {
        return Some(("failed", "exit 137 · OOM".into()));
    }
    let (code, _) = status.strip_prefix("Exited (")?.split_once(')')?;
    let code: i32 = code.parse().ok()?;
    let calm = matches!(code, 0 | 137 | 143);
    Some((
        if calm { "stopped" } else { "failed" },
        format!("exit {code}"),
    ))
}

fn container(raw: &str) -> Option<(&str, Resource)> {
    let [id, name, phase, status]: [&str; 4] =
        raw.split('|').collect::<Vec<_>>().try_into().ok()?;
    if id.len() != 64 || !id.bytes().all(|c| c.is_ascii_hexdigit()) || !token(name) || !token(phase)
    {
        return None;
    }
    // Do not surface arbitrary status strings (or changes of "Up N seconds").
    let (state, detail) = match phase {
        "running" if status.contains("(unhealthy)") => ("failed", "running · unhealthy".into()),
        "running" if status.contains("(health: starting)") => {
            ("changing", "running · health: starting".into())
        }
        "running" if status.contains("(healthy)") => ("running", "running · healthy".into()),
        "running" => ("running", phase.into()),
        "restarting" => ("restarting", phase.into()),
        "dead" => ("failed", phase.into()),
        "exited" if let Some(end) = ended(status) => end,
        "exited" | "created" | "paused" => ("stopped", phase.into()),
        "removing" => ("changing", phase.into()),
        _ => ("unknown", phase.into()),
    };
    Some((
        id,
        Resource {
            name: name.into(),
            state,
            detail,
            ..Resource::default()
        },
    ))
}

impl Source {
    fn push(&mut self, row: Option<(&str, Resource)>, limit: usize) {
        if let Some((id, data)) = row
            && self.rows.len() < limit
            && !self.rows.contains_key(id)
        {
            self.rows.insert(id.into(), data);
        } else {
            self.bad = true;
        }
    }

    fn end(&mut self, value: &str) {
        if self.status.is_some() {
            self.bad = true;
        }
        self.status = Some(match value {
            "ok" => "ok",
            "denied" => "denied",
            "absent" => "absent",
            _ => "unavailable",
        });
    }

    fn check(&mut self) {
        if self.bad || self.status.is_none() {
            self.status = Some("unavailable");
        }
        if self.status != Some("ok") {
            self.rows.clear();
            self.cut = false;
        }
    }
}

impl Input {
    fn line(&mut self, raw: &str) {
        let Some((tag, value)) = raw.split_once(' ') else {
            return;
        };
        let RackReport {
            ms,
            services,
            docker,
        } = &mut self.report;
        match tag {
            "ms" => *ms = counter(value),
            "services" => services.end(value),
            "docker" => docker.end(value),
            "unit" => services.push(unit(value), 192),
            "box" => docker.push(container(value), 64),
            "cut" if value == "unit" => services.cut = true,
            "cut" if value == "box" => docker.cut = true,
            "metrics" => self.metrics = value == "ok",
            "usage" => {
                let mut fields = value.split('|');
                if let Some(row) = fields.next().and_then(|id| docker.rows.get_mut(id)) {
                    row.cpu_pct = fields
                        .next()
                        .and_then(|s| s.strip_suffix('%'))
                        .and_then(|s| s.parse::<f64>().ok())
                        .filter(|n| n.is_finite() && *n >= 0.0);
                    row.usage = fields
                        .next()
                        .and_then(|s| s.split_once(" / "))
                        .map(|(used, _)| used)
                        .filter(|s| {
                            token(s)
                                && s.len() <= 24
                                && s.ends_with('B')
                                && s.starts_with(|c: char| c.is_ascii_digit())
                        })
                        .map(str::to_owned);
                }
            }
            _ => {}
        }
    }

    fn finish(mut self) -> RackReport {
        self.report.services.check();
        self.report.docker.check();
        if !self.metrics {
            for row in self.report.docker.rows.values_mut() {
                row.cpu_pct = None;
                row.usage = None;
            }
        }
        self.report
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn unavailable_is_not_an_empty_or_partial_list() {
        let mut reader = Input::default();
        reader.line("ms 70000");
        reader.line("unit example.service|active|running|success|42|123|0");
        reader.line("services ok");
        reader.line("docker denied");
        let result = reader.finish();
        assert_eq!(result.ms, Some(70000));
        let one = &result.services.rows["example.service"];
        assert_eq!(
            (one.state, one.memory, one.cpu_ns),
            ("running", Some(42), Some(123))
        );
        assert_eq!(result.docker.status, Some("denied"));
        let mut input = Input::default();
        input.line("unit bad\u{202e}.service|active|running|success|0|0|0");
        input.line("services ok");
        input.line("docker ok");
        let result = input.finish();
        assert_eq!(result.services.status, Some("unavailable"));
        assert_eq!(result.docker.status, Some("ok"));
        assert!(result.docker.rows.is_empty());
    }
    #[test]
    fn unit_transitions_and_unknown_metrics() {
        for (pair, expected) in [
            ("failed|failed", "failed"),
            ("active|exited", "completed"),
            ("inactive|dead", "stopped"),
            ("activating|auto-restart", "restarting"),
            ("activating|start", "changing"),
            ("other|other", "unknown"),
        ] {
            let item = unit(&format!(
                "shop.service|{pair}|exit-code|[not set]|18446744073709551615|2"
            ))
            .unwrap()
            .1;
            assert_eq!(item.state, expected);
            assert_eq!(
                (item.memory, item.cpu_ns, item.restarts),
                (None, None, Some(2))
            );
        }
        assert!(unit("x.service|active|running|success|0|0").is_none());
    }

    #[test]
    fn incomplete_stats_never_replace_a_valid_container_state() {
        let id = "b".repeat(64);
        let mut reader = Input::default();
        reader.line(&format!("box {id}|worker|running|Up"));
        reader.line("cut box");
        reader.line("docker ok");
        reader.line(&format!("usage {id}|50%|10MiB / 4GiB"));
        let result = reader.finish();
        let row = &result.docker.rows[&id];
        assert!(result.docker.cut);
        assert_eq!(row.state, "running");
        assert_eq!((row.usage.as_deref(), row.cpu_pct), (None, None));
    }

    #[test]
    fn docker_uses_full_identity_and_does_not_repeat_status_text() {
        let id = "c".repeat(64);
        for (state, expected) in [
            ("running|Up 1 minute (unhealthy)", "failed"),
            ("running|Up 1 minute (healthy)", "running"),
            ("exited|Exited (0)", "stopped"),
            ("exited|Exited (137)", "stopped"),
            ("exited|Exited (143)", "stopped"),
            ("exited|Exited (1)", "failed"),
            ("exited|OOM (137) 2 seconds ago", "failed"),
            ("restarting|Restarting (1)", "restarting"),
        ] {
            let item = container(&format!("{id}|worker|{state}")).unwrap().1;
            assert_eq!(item.state, expected);
            assert!(!item.detail.contains("minute"));
        }
        let mut reader = Input::default();
        reader.line(&format!("box {id}|worker|running|Up"));
        reader.line("docker ok");
        reader.line(&format!("usage {id}|3.25%|32MiB / 4GiB"));
        reader.line("metrics ok");
        let result = reader.finish();
        assert_eq!(result.services.status, Some("unavailable"));
        let row = &result.docker.rows[&id];
        assert_eq!(
            (row.cpu_pct, row.usage.as_deref()),
            (Some(3.25), Some("32MiB"))
        );
    }
}
