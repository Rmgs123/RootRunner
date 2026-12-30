//! Private log snapshots. Only the current SSH login can read a source.
//! A cursor stays in the bridge, never in the room or in a diagnostic.
use super::{Attempt, Error, Link, Operation, Phase, Remote, install, on_jump::Job};
use crate::agent::{Source, SourceKind};
use russh::ChannelMsg;
use serde::{Deserialize, Serialize};
use std::{fmt::Write, sync::Arc, time::Duration};
use tokio::{sync::watch, time::timeout};

const LIMIT: usize = 128 * 1024;
const MAX_LINES: usize = 200;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum ReadingError {
    #[error("invalid room source, cursor or limit")]
    Invalid,
    #[error("incomplete or invalid reading")]
    Protocol,
    #[error(transparent)]
    Ssh(#[from] Error),
}

// Both readers require an intact frame, successful exit and channel close.
// install::run stops on the first end marker and accepts trailing output.
pub(super) struct Probe {
    link: Arc<Link>,
    phase: watch::Receiver<Phase>,
}

impl Probe {
    pub(super) fn new(remote: &Remote, attempt: Attempt) -> Result<Self, Error> {
        Ok(Self {
            link: remote.ready(attempt, Operation::ViewWorld)?.clone(),
            phase: remote.phases(),
        })
    }

    fn check(&self) -> Result<(), Error> {
        if self.link.is_closed()
            || *self.phase.borrow() != Phase::Shared
            || !matches!(self.phase.has_changed(), Ok(false))
        {
            return Err(Error::NotReady);
        }
        Ok(())
    }

    pub(super) async fn read(&self, script: String) -> Result<Vec<u8>, Error> {
        self.check()?;
        timeout(Duration::from_secs(14), async {
            let mut channel = self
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
            self.check()?;
            channel
                .data(script.as_bytes())
                .await
                .map_err(|_| Error::Channel)?;
            channel.eof().await.map_err(|_| Error::Channel)?;
            let mut answer = Vec::new();
            let mut exited = false;
            while let Some(message) = channel.wait().await {
                match message {
                    ChannelMsg::Data { data } if answer.len() + data.len() <= LIMIT => {
                        answer.extend_from_slice(&data);
                    }
                    ChannelMsg::ExitStatus { exit_status: 0 } if !exited => exited = true,
                    ChannelMsg::Close if exited => {
                        self.check()?;
                        return Ok(answer);
                    }
                    ChannelMsg::Success | ChannelMsg::Eof | ChannelMsg::WindowAdjusted { .. } => {}
                    _ => return Err(Error::Channel),
                }
            }
            Err(Error::Transport)
        })
        .await
        .map_err(|_| Error::Timeout)?
    }
}

pub(super) fn request(script: &str, data: impl Serialize) -> Result<String, ReadingError> {
    let bytes = serde_json::to_vec(&data).map_err(|_| ReadingError::Invalid)?;
    let mut hex = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        write!(hex, "{b:02x}").unwrap();
    }
    Ok(script.replace('\r', "").replace("@REQUEST@", &hex))
}

pub(super) fn frame<'a>(bytes: &'a [u8], header: &[u8]) -> Option<&'a [u8]> {
    let body = bytes.strip_prefix(header)?.strip_suffix(b"\nrr-end\n")?;
    (bytes.len() <= LIMIT && !body.iter().any(u8::is_ascii_control)).then_some(body)
}

pub(super) fn valid_path(path: &str) -> bool {
    path.strip_prefix('/').is_some_and(|rest| {
        rest.split('/')
            .all(|part| !matches!(part, "." | ".." | "") && part.len() <= 255)
    })
}

pub struct JournalReader(Probe);

impl Remote {
    pub fn journal_reader(&self, attempt: Attempt) -> Result<JournalReader, Error> {
        Probe::new(self, attempt).map(JournalReader)
    }
}

#[derive(Debug, Deserialize, Serialize, PartialEq, Eq, Clone, Copy)]
#[serde(rename_all = "lowercase")]
pub enum JournalStatus {
    Ok,
    Denied,
    Missing,
    Absent,
    Unavailable,
}

#[derive(Clone)]
pub struct JournalCursor {
    source: Source,
    value: String,
}

/// The oldest line of an answer. Lines before it can be asked for.
#[derive(Clone)]
pub struct JournalEdge {
    source: Source,
    value: String,
}

#[derive(Serialize)]
pub struct Journal {
    pub status: JournalStatus,
    pub measured_at: u64,
    pub skipped: bool,
    pub changed: bool,
    /// Older lines than these exist.
    pub more: bool,
    #[serde(skip)]
    pub cursor: Option<JournalCursor>,
    #[serde(skip)]
    pub edge: Option<JournalEdge>,
    pub lines: Vec<JournalLine>,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct JournalLine {
    /// Zero for a line of a plain file: only its own text may tell the time.
    pub time_us: u64,
    /// Docker stdout/stderr or the decimal syslog priority (0..7).
    pub stream: String,
    pub replica: Option<String>,
    pub text: String,
    pub truncated: bool,
}

#[derive(Clone, Copy, PartialEq)]
enum Ask<'a> {
    Tail,
    After(&'a str),
    Before(&'a str),
}

impl JournalReader {
    pub async fn tail(&self, source: &Source, count: usize) -> Result<Journal, ReadingError> {
        self.poll(source, count, Ask::Tail).await
    }

    pub async fn after(&self, cursor: &JournalCursor) -> Result<Journal, ReadingError> {
        self.poll(&cursor.source, MAX_LINES, Ask::After(&cursor.value))
            .await
    }

    /// Lines right before the edge, oldest first. Has no cursor: new lines are
    /// still read by [`Self::after`]. `skipped` means the server no longer
    /// keeps the place, or Docker keeps it too deep to reach.
    pub async fn before(&self, edge: &JournalEdge) -> Result<Journal, ReadingError> {
        self.poll(&edge.source, MAX_LINES, Ask::Before(&edge.value))
            .await
    }

    async fn poll(
        &self,
        source: &Source,
        count: usize,
        ask: Ask<'_>,
    ) -> Result<Journal, ReadingError> {
        if !valid(source) || !(1..=MAX_LINES).contains(&count) {
            return Err(ReadingError::Invalid);
        }
        let (mark, edge) = match ask {
            Ask::Tail => (None, None),
            Ask::After(mark) => (Some(mark), None),
            Ask::Before(edge) => (None, Some(edge)),
        };
        let script = request(include_str!("journal.sh"), (source, count, mark, edge))?;
        let data = self.0.read(script).await?;
        parse(&data, source, count, ask).ok_or(ReadingError::Protocol)
    }
}

fn token(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 255
        && !s.starts_with('-')
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-:@\\".contains(&b))
}

fn valid(source: &Source) -> bool {
    let name = &source.name;
    source.valid()
        && source.path.as_deref().is_none_or(valid_path)
        && match source.kind {
            SourceKind::Unit => token(name) && name != ".service" && name.ends_with(".service"),
            SourceKind::Container => token(name) && source.path.is_none(),
            SourceKind::Compose => name
                .split_once('/')
                .is_some_and(|(p, s)| token(p) && token(s)),
            // The folder is never the root: too many unrelated programs share it.
            SourceKind::Process => source.path.is_some(),
            SourceKind::App | SourceKind::Folder => false,
        }
}

// Drop complete CSI, OSC and other control strings, including their C1 forms.
// Unfinished control sequences consume the rest of this record only.
fn clean(line: &mut JournalLine) {
    let mut chars = line.text.chars().peekable();
    let mut result = String::new();
    while let Some(c) = chars.next() {
        let control = match c {
            '\x1b' => match chars.next() {
                Some('[') => '\u{9b}',
                Some(']' | 'P' | '^' | '_' | 'X') => '\u{9d}',
                _ => continue,
            },
            _ => c,
        };
        match control {
            '\u{9b}' => {
                chars.by_ref().find(|c| ('@'..='~').contains(c));
            }
            '\u{90}' | '\u{98}' | '\u{9d}'..='\u{9f}' => {
                while let Some(next) = chars.next() {
                    if matches!(next, '\x07' | '\u{9c}')
                        || (next == '\x1b' && chars.next_if_eq(&'\\').is_some())
                    {
                        break;
                    }
                }
            }
            '\u{061c}'
            | '\u{200b}'..='\u{200f}'
            | '\u{2028}'..='\u{202e}'
            | '\u{2060}'..='\u{206f}'
            | '\u{feff}' => {}
            _ if c.is_control() => {}
            _ if result.len() + c.len_utf8() > 2048 => {
                line.truncated = true;
                break;
            }
            _ => result.push(c),
        }
    }
    line.text = result;
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reply {
    status: JournalStatus,
    measured_at: u64,
    skipped: bool,
    changed: bool,
    more: bool,
    cursor: Option<String>,
    edge: Option<String>,
    lines: Vec<JournalLine>,
}

fn private(value: &str) -> bool {
    !value.is_empty() && value.len() <= 32768 && value.bytes().all(|c| c.is_ascii_graphic())
}

fn parse(data: &[u8], source: &Source, count: usize, ask: Ask) -> Option<Journal> {
    let body = frame(data, b"rr-journal-v1\n")?;
    let mut r: Reply = serde_json::from_str(&String::from_utf8_lossy(body)).ok()?;
    let unit = source.kind == SourceKind::Unit;
    let file = source.kind == SourceKind::Process;
    if r.measured_at == 0
        || r.measured_at > i64::MAX as u64
        || r.lines.len() > count
        || (r.changed && (!matches!(ask, Ask::After(_)) || unit))
        || r.edge.is_some() == r.lines.is_empty()
        || r.edge.as_deref().is_some_and(|edge| !private(edge))
        || r.cursor.as_deref().is_some_and(|cursor| !private(cursor))
    {
        return None;
    }
    if r.status == JournalStatus::Ok {
        if r.cursor.is_some() == matches!(ask, Ask::Before(_)) {
            return None;
        }
    } else if !r.lines.is_empty() || r.cursor.is_some() || r.changed || r.skipped || r.more {
        return None;
    }
    for line in &mut r.lines {
        if (line.time_us == 0) != file
            || line.time_us > i64::MAX as u64
            || if file {
                line.replica.is_some() || line.stream != "stdout"
            } else if unit {
                line.replica.is_some() || !matches!(line.stream.as_bytes(), [b'0'..=b'7'])
            } else {
                !matches!(line.stream.as_str(), "stdout" | "stderr")
                    || !line.replica.as_deref().is_some_and(token)
            }
        {
            return None;
        }
        clean(line);
    }
    Some(Journal {
        status: r.status,
        measured_at: r.measured_at,
        skipped: r.skipped,
        changed: r.changed,
        more: r.more,
        cursor: r.cursor.map(|value| JournalCursor {
            source: source.clone(),
            value,
        }),
        edge: r.edge.map(|value| JournalEdge {
            source: source.clone(),
            value,
        }),
        lines: r.lines,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn example() -> Value {
        json!({"status":"ok","measured_at":10,"cursor":"private","edge":"private","more":false,"skipped":false,"changed":false,
          "lines":[{"time_us":456,"stream":"5","replica":null,"text":"fixture","truncated":false}]})
    }

    fn unit() -> Source {
        Source {
            kind: SourceKind::Unit,
            name: "rr.service".into(),
            path: None,
        }
    }

    fn wire(v: &Value) -> Vec<u8> {
        format!("rr-journal-v1\n{v}\nrr-end\n").into_bytes()
    }

    #[test]
    fn exact_frame_even_at_every_possible_cut() {
        let data = wire(&example());
        let read = |b: &[u8]| parse(b, &unit(), 10, Ask::Tail);
        assert!(read(&data).is_some());
        for i in 0..data.len() {
            assert!(read(&data[..i]).is_none());
        }
        for junk in [b"rr-end\n".as_slice(), b"noise", b"\n", b"\0", b"\xff"] {
            assert!(read(&[junk, &data].concat()).is_none());
            assert!(read(&[&data[..], junk].concat()).is_none());
        }
        let mut v = example();
        v["lines"][0]["text"] = "x".repeat(LIMIT).into();
        assert!(read(&wire(&v)).is_none());
    }

    #[test]
    fn log_data_cannot_inject_records_or_controls() {
        let mut v = example();
        v["lines"][0]["text"] =
            "\x1b[31mA\x1b[m\u{9b}32m\x1b]title\x07\u{202e}B\u{2067}\r\nrr-end\nrr-journal-v1\0\t"
                .into();
        let result = parse(&wire(&v), &unit(), 1, Ask::Tail).unwrap();
        assert!(result.lines.len() == 1 && result.lines[0].text == "ABrr-endrr-journal-v1");
        assert!(!serde_json::to_string(&result).unwrap().contains("private"));
        v["lines"][0]["text"] = "я".repeat(1025).into();
        let line = parse(&wire(&v), &unit(), 1, Ask::Tail)
            .unwrap()
            .lines
            .pop()
            .unwrap();
        assert!(line.truncated && line.text.len() == 2048);
        let mut invalid = wire(&example());
        let offset = invalid.windows(7).position(|w| w == b"fixture").unwrap();
        invalid[offset] = 0xff;
        assert!(
            parse(&invalid, &unit(), 1, Ask::Tail).unwrap().lines[0]
                .text
                .starts_with('\u{fffd}')
        );
    }

    #[test]
    fn denied_and_other_non_successes_never_carry_data() {
        use JournalStatus::*;
        for (status, expected) in [
            ("denied", Denied),
            ("missing", Missing),
            ("absent", Absent),
            ("unavailable", Unavailable),
        ] {
            let mut v = example();
            v["status"] = status.into();
            v["cursor"] = Value::Null;
            v["edge"] = Value::Null;
            assert!(parse(&wire(&v), &unit(), 1, Ask::Tail).is_none());
            v["lines"] = json!([]);
            let result = parse(&wire(&v), &unit(), 1, Ask::Tail).unwrap();
            assert_eq!(result.status, expected);
            v["size"] = 10.into();
            assert!(parse(&wire(&v), &unit(), 1, Ask::Tail).is_none());
        }
        let mut v = example();
        v["lines"] = json!([]);
        assert!(parse(&wire(&v), &unit(), 1, Ask::Tail).is_none());
        v["edge"] = Value::Null;
        assert_eq!(parse(&wire(&v), &unit(), 1, Ask::Tail).unwrap().status, Ok);
        v["status"] = "bad".into();
        assert!(parse(&wire(&v), &unit(), 1, Ask::Tail).is_none());
    }

    #[test]
    fn older_lines_carry_an_edge_and_never_a_cursor() {
        let read = |v: &Value| parse(&wire(v), &unit(), 1, Ask::Before("place"));
        let mut v = example();
        assert!(read(&v).is_none());
        v["cursor"] = Value::Null;
        v["more"] = true.into();
        let page = read(&v).unwrap();
        assert!(page.more && page.cursor.is_none() && page.edge.unwrap().value == "private");
        assert!(
            !serde_json::to_string(&read(&v).unwrap())
                .unwrap()
                .contains("private")
        );
        assert!(parse(&wire(&v), &unit(), 1, Ask::Tail).is_none());
        v["edge"] = "two words".into();
        assert!(read(&v).is_none());
        v["edge"] = Value::Null;
        assert!(read(&v).is_none());
        v["lines"] = json!([]);
        v["skipped"] = true.into();
        assert!(read(&v).unwrap().skipped);
    }

    #[test]
    fn docker_metadata_and_source_validation() {
        let mut target = Source {
            kind: SourceKind::Compose,
            name: "p/api".into(),
            path: Some("/a b".into()),
        };
        assert!(valid(&target));
        let mut v = example();
        v["changed"] = true.into();
        v["lines"][0]["stream"] = "stderr".into();
        assert!(parse(&wire(&v), &target, 1, Ask::After("mark")).is_none());
        v["lines"][0]["replica"] = "web-1".into();
        assert!(
            parse(&wire(&v), &target, 1, Ask::After("mark"))
                .unwrap()
                .changed
        );
        assert!(parse(&wire(&v), &target, 1, Ask::Tail).is_none());
        target.path = Some("/a/../b".into());
        assert!(!valid(&target));
        for name in [
            "-a.service",
            ".service",
            "*.service",
            "abc;id.service",
            "abc.socket",
        ] {
            assert!(!valid(&Source {
                name: name.into(),
                ..unit()
            }));
        }
    }
}
