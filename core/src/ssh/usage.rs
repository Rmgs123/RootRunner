//! One process inventory for all the load widgets of a room.
use super::{
    Attempt, Error, ReadingError, Remote, Status,
    journal::{Probe, frame, request, valid_path},
};
use crate::agent::{Source, SourceKind};
use serde::{Deserialize, Serialize};

pub struct UsageReader(Probe);

impl Remote {
    pub fn usage_reader(&self, attempt: Attempt) -> Result<UsageReader, Error> {
        Probe::new(self, attempt).map(UsageReader)
    }
}

/// The room key alone cannot distinguish different logins with the same comm and cwd.
#[derive(Clone, PartialEq, Eq, Serialize)]
pub struct ProcessTarget {
    pub source: Source,
    pub user: String,
}

#[derive(Serialize)]
pub struct Usage {
    pub status: Status,
    pub measured_at: u64,
    pub monotonic_ns: u64,
    pub count: Option<u32>,
    pub rss_bytes: Option<u64>,
    pub cpu_ns: Option<u64>,
    pub changed: bool,
    #[serde(skip)]
    target: ProcessTarget,
    #[serde(skip)]
    generation: Option<String>,
}

impl Usage {
    /// 100% is one logical CPU. Missing samples and restarts have no rate.
    pub fn cpu_pct(&self, previous: &Self) -> Option<f64> {
        if self.target != previous.target || self.generation != previous.generation {
            return None;
        }
        let elapsed = self.monotonic_ns.checked_sub(previous.monotonic_ns)?;
        let cpu = self.cpu_ns?.checked_sub(previous.cpu_ns?)?;
        (elapsed > 0).then(|| 100.0 * cpu as f64 / elapsed as f64)
    }
}

impl UsageReader {
    /// Same order and length as targets. Pass &[] on first read or after reconnect.
    pub async fn read(
        &self,
        targets: &[ProcessTarget],
        previous: &[Usage],
    ) -> Result<Vec<Usage>, ReadingError> {
        if targets.len() > 64 || !targets.iter().all(valid) {
            return Err(ReadingError::Invalid);
        }
        if targets.is_empty() {
            return Ok(vec![]);
        }
        let script = request(include_str!("usage.sh"), targets)?
            .replace("@COUNT@", &targets.len().to_string());
        let data = self.0.read(script).await?;
        parse(&data, targets, previous).ok_or(ReadingError::Protocol)
    }
}

fn valid(target: &ProcessTarget) -> bool {
    let source = &target.source;
    source.kind == SourceKind::Process
        && source.valid()
        && source.path.as_deref().is_some_and(valid_path)
        && !target.user.is_empty()
        && target.user.len() <= 255
        && !target.user.chars().any(char::is_control)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Batch {
    measured_at: u64,
    monotonic_ns: u64,
    rows: Vec<Row>,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase", tag = "status", deny_unknown_fields)]
enum Row {
    Ok {
        count: u32,
        rss_bytes: Option<u64>,
        cpu_ns: Option<u64>,
        generation: String,
    },
    Denied {},
    Absent {},
    Unavailable {},
}

fn parse(data: &[u8], targets: &[ProcessTarget], previous: &[Usage]) -> Option<Vec<Usage>> {
    let Batch {
        measured_at,
        monotonic_ns,
        rows,
    } = serde_json::from_slice(frame(data, b"rr-usage-v1\n")?).ok()?;
    if rows.len() != targets.len()
        || [measured_at, monotonic_ns]
            .iter()
            .any(|&v| v == 0 || v > i64::MAX as u64)
    {
        return None;
    }
    rows.into_iter()
        .zip(targets)
        .map(|(row, target)| {
            let mut item = Usage {
                target: target.clone(),
                measured_at,
                monotonic_ns,
                status: Status::Unavailable,
                count: None,
                rss_bytes: None,
                cpu_ns: None,
                generation: None,
                changed: false,
            };
            item.status = match row {
                Row::Ok {
                    count,
                    rss_bytes,
                    cpu_ns,
                    generation,
                } => {
                    if generation.len() != 64
                        || !generation.bytes().all(|c| c.is_ascii_hexdigit())
                        || [rss_bytes, cpu_ns].iter().any(|n| {
                            n.is_some() != (count > 0) || n.is_some_and(|v| v > i64::MAX as u64)
                        })
                    {
                        return None;
                    }
                    item.changed = previous
                        .iter()
                        .find(|p| p.target == *target)
                        .is_some_and(|p| p.generation.as_ref() != Some(&generation));
                    item.generation = Some(generation);
                    item.count = Some(count);
                    item.rss_bytes = rss_bytes;
                    item.cpu_ns = cpu_ns;
                    Status::Ok
                }
                Row::Denied {} => Status::Denied,
                Row::Absent {} => Status::Absent,
                Row::Unavailable {} => Status::Unavailable,
            };
            Some(item)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn target() -> ProcessTarget {
        ProcessTarget {
            source: Source {
                kind: SourceKind::Process,
                name: "sample".into(),
                path: Some("/srv/example".into()),
            },
            user: "worker".into(),
        }
    }

    fn reply(rows: Value, time: u64) -> Vec<u8> {
        let body = json!({"measured_at":123,"monotonic_ns":time,"rows":rows});
        format!("rr-usage-v1\n{body}\nrr-end\n").into_bytes()
    }

    fn sample(cpu: u64, generation: &str) -> Value {
        json!({"status":"ok","count":1,"rss_bytes":4096,"cpu_ns":cpu,"generation":generation.repeat(64)})
    }

    #[test]
    fn exact_batch_and_no_metrics_on_denial() {
        let rows = json!([sample(100,"a"),{"status":"denied"},{"status":"absent"},{"status":"unavailable"}]);
        let data = reply(rows, 100);
        let targets = vec![target(); 4];
        let read = |b: &[u8]| parse(b, &targets, &[]);
        for i in 0..data.len() {
            assert!(read(&data[..i]).is_none());
        }
        assert!(read(&[data.as_slice(), b"rr-end\n"].concat()).is_none());
        assert!(read(&[b"junk".as_slice(), &data].concat()).is_none());
        assert!(parse(&data, &[target()], &[]).is_none());
        let result = read(&data).unwrap();
        assert_eq!(result[0].status, Status::Ok);
        assert_eq!(result[1].status, Status::Denied);
        assert_eq!(result[2].status, Status::Absent);
        assert_eq!(result[3].status, Status::Unavailable);
        assert!(
            result[1..]
                .iter()
                .all(|u| u.count.is_none() && u.rss_bytes.is_none() && u.cpu_ns.is_none())
        );
        for invalid in [
            json!({"status":"denied","rss_bytes":0}),
            json!({"status":"oops"}),
            sample(0, "?"),
        ] {
            assert!(parse(&reply(json!([invalid]), 1), &[target()], &[]).is_none());
        }
    }

    #[test]
    fn no_rate_for_new_group_clock_regression_or_different_user() {
        let initial = parse(&reply(json!([sample(100, "a")]), 100), &[target()], &[]).unwrap();
        let later = |cpu, time, id| {
            parse(
                &reply(json!([sample(cpu, id)]), time),
                &[target()],
                &initial,
            )
            .unwrap()
            .pop()
            .unwrap()
        };
        assert_eq!(later(150, 200, "a").cpu_pct(&initial[0]), Some(50.0));
        assert!(later(999999, 200, "b").changed);
        for item in [
            later(999999, 200, "b"),
            later(1, 200, "a"),
            later(150, 100, "a"),
            later(150, 5, "a"),
        ] {
            assert_eq!(item.cpu_pct(&initial[0]), None);
        }
        let mut other = later(200, 200, "a");
        other.target.user = "different".into();
        assert_eq!(other.cpu_pct(&initial[0]), None);
    }
}
