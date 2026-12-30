//! Private messages inside an authenticated SSH subsystem. Exactly one
//! outstanding request per stream. Losing framing requires a new handshake.
#[cfg(any(feature = "ssh", test))]
use std::collections::BTreeSet;
use std::io;

use serde::{Deserialize, Serialize, de::DeserializeOwned};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

use super::{
    Error, Item, ItemEdit, Layout, Machine, Move, Person, Presence, Project, ProjectEdit, Receipt,
    Report, Show,
};
#[cfg(any(feature = "ssh", test))]
use super::{MAX_PLACEMENTS, identifier};

pub const SUBSYSTEM: &str = "rootrunner-v1";
const REQUEST_LIMIT: usize = 2048;
const RESPONSE_LIMIT: usize = 1024 * 1024;
/// Only on a channel for people, where terminals are shown.
const SHOW_LIMIT: usize = 64 * 1024;

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Request {
    Hello {
        release: String,
    },
    Sync {
        wait: bool,
    },
    Move {
        edit: Move,
    },
    /// Everything that changed since the previous answer on this channel.
    Watch {
        wait: bool,
    },
    SaveProject {
        project: ProjectEdit,
    },
    RemoveProject {
        name: String,
    },
    PutItem {
        item: ItemEdit,
    },
    RemoveItem {
        id: String,
        base: u64,
        gentle: bool,
    },
    Deploy {
        report: Report,
    },
    /// Turns the channel into one for people, until it ends. From now on both
    /// sides speak when they have something to say: the client only `Here`,
    /// the server only `People`. A new channel with the same mark replaces the
    /// old one of that account.
    Attend {
        mark: u64,
    },
    Here {
        about: Presence,
    },
    /// A picture of the own terminal for others in the room, or its news.
    Show {
        show: Show,
    },
    Hide {
        screen: String,
    },
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Refusal {
    Denied,
    Conflict,
    ReusedId,
    Invalid,
    Full,
    WorldChanged,
    Missing,
    Occupied,
}

impl Refusal {
    /// None for a failure of the agent itself, which ends the channel.
    pub(super) fn of(error: &Error) -> Option<Self> {
        Some(match error {
            Error::Denied => Self::Denied,
            Error::Conflict => Self::Conflict,
            Error::ReusedId => Self::ReusedId,
            Error::Invalid => Self::Invalid,
            Error::Full => Self::Full,
            Error::WorldChanged => Self::WorldChanged,
            Error::Missing => Self::Missing,
            Error::Occupied => Self::Occupied,
            Error::Create | Error::Storage | Error::Format | Error::Session => return None,
        })
    }
}

impl From<Refusal> for Error {
    fn from(reason: Refusal) -> Self {
        match reason {
            Refusal::Denied => Self::Denied,
            Refusal::Conflict => Self::Conflict,
            Refusal::ReusedId => Self::ReusedId,
            Refusal::Invalid => Self::Invalid,
            Refusal::Full => Self::Full,
            Refusal::WorldChanged => Self::WorldChanged,
            Refusal::Missing => Self::Missing,
            Refusal::Occupied => Self::Occupied,
        }
    }
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "result", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Response {
    Denied,
    Version {
        release: String,
    },
    Welcome {
        release: String,
        editable: bool,
        layout: Layout,
    },
    Updated {
        changes: Option<Layout>,
        receipt: Option<Receipt>,
    },
    World {
        machine: Option<Machine>,
        projects: Option<Vec<Project>>,
        items: Option<Vec<Item>>,
        layout: Option<Layout>,
    },
    /// Only those who changed, and the IDs of those who left.
    People {
        people: Vec<Person>,
        gone: Vec<u64>,
    },
    /// Somebody in the same room shows a terminal. `by` is a number from `People`.
    Shown {
        by: u64,
        show: Show,
    },
    Hidden {
        by: u64,
        screen: String,
    },
    Done,
    Refused {
        reason: Refusal,
    },
}

#[cfg(any(feature = "ssh", test))]
impl Layout {
    pub(crate) fn valid_after(&self, after: u64) -> bool {
        let mut objects = BTreeSet::new();
        let mut revisions = BTreeSet::new();
        self.snapshot.epoch > 0
            && self.placements.len() <= MAX_PLACEMENTS
            && self.placements.iter().all(|p| {
                identifier(&p.object)
                    && objects.insert(&p.object)
                    && p.pose.yaw_deg < 360
                    && p.revision > after
                    && revisions.insert(p.revision)
            })
            && self.snapshot.revision == revisions.last().copied().unwrap_or(after)
    }

    pub(crate) fn merge(&mut self, update: Layout) -> bool {
        if update.snapshot.epoch != self.snapshot.epoch
            || update.placements.is_empty()
            || !update.valid_after(self.snapshot.revision)
        {
            return false;
        }
        let changed: BTreeSet<_> = update
            .placements
            .iter()
            .map(|p| p.object.as_str())
            .collect();
        let retained = self
            .placements
            .iter()
            .filter(|p| !changed.contains(p.object.as_str()))
            .count();
        if retained + changed.len() > MAX_PLACEMENTS {
            return false;
        }
        self.placements
            .retain(|p| !changed.contains(p.object.as_str()));
        self.placements.extend(update.placements);
        self.placements
            .sort_unstable_by(|a, b| a.object.cmp(&b.object));
        self.snapshot = update.snapshot;
        true
    }
}

async fn send(
    stream: &mut (impl AsyncWrite + Unpin),
    value: &impl Serialize,
    limit: usize,
) -> io::Result<()> {
    let data = serde_json::to_vec(value).map_err(|_| io::ErrorKind::InvalidData)?;
    if data.len() > limit {
        return Err(io::ErrorKind::InvalidData.into());
    }
    stream.write_u32(data.len() as u32).await?;
    stream.write_all(&data).await?;
    stream.flush().await
}

async fn receive<T: DeserializeOwned>(
    stream: &mut (impl AsyncRead + Unpin),
    limit: usize,
) -> io::Result<T> {
    let length = stream.read_u32().await? as usize;
    if !(1..=limit).contains(&length) {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let mut body = vec![0; length];
    stream.read_exact(&mut body).await?;
    serde_json::from_slice(&body).map_err(|_| io::ErrorKind::InvalidData.into())
}

pub(crate) async fn exchange(
    stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
    request: &Request,
) -> io::Result<Response> {
    say(stream, request).await?;
    hear(stream).await
}

pub(crate) async fn say(
    stream: &mut (impl AsyncWrite + Unpin),
    request: &Request,
) -> io::Result<()> {
    let limit = match request {
        Request::Show { .. } => SHOW_LIMIT,
        _ => REQUEST_LIMIT,
    };
    send(stream, request, limit).await
}

pub(crate) async fn hear(stream: &mut (impl AsyncRead + Unpin)) -> io::Result<Response> {
    receive(stream, RESPONSE_LIMIT).await
}

#[cfg(test)]
pub(super) fn fits(request: &Request) -> bool {
    serde_json::to_vec(request).unwrap().len() <= REQUEST_LIMIT
}

#[cfg(test)]
pub(super) fn fits_show(show: &Show) -> bool {
    let request = Request::Show { show: show.clone() };
    serde_json::to_vec(&request).unwrap().len() <= SHOW_LIMIT
}

#[cfg(test)]
pub(super) fn fits_reply(response: &Response) -> bool {
    serde_json::to_vec(response).unwrap().len() <= RESPONSE_LIMIT
}

pub(super) async fn read_request(stream: &mut (impl AsyncRead + Unpin)) -> io::Result<Request> {
    receive(stream, REQUEST_LIMIT).await
}

/// The same on a channel for people: pictures are longer than other words.
pub(super) async fn read_word(stream: &mut (impl AsyncRead + Unpin)) -> io::Result<Request> {
    receive(stream, SHOW_LIMIT).await
}

pub(super) async fn reply(
    stream: &mut (impl AsyncWrite + Unpin),
    value: &Response,
) -> io::Result<()> {
    tokio::time::timeout(
        std::time::Duration::from_secs(10),
        send(stream, value, RESPONSE_LIMIT),
    )
    .await
    .map_err(|_| io::ErrorKind::TimedOut)?
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        Snapshot,
        agent::{
            Placement, Pose, Source, SourceKind, Stage, items::MAX_ITEMS, projects::MAX_PROJECTS,
        },
    };

    fn sample(index: usize) -> Placement {
        Placement {
            object: format!("{index:064}"),
            revision: i64::MAX as u64 - index as u64,
            pose: Pose {
                position_mm: [i32::MIN; 3],
                yaw_deg: 359,
            },
        }
    }

    #[test]
    fn largest_supported_layout_fits_a_single_reply() {
        let layout = Layout {
            snapshot: Snapshot {
                epoch: i64::MAX as u64,
                revision: i64::MAX as u64,
            },
            placements: (0..MAX_PLACEMENTS).map(sample).collect(),
        };
        assert!(layout.valid_after(0));
        let reply = Response::Welcome {
            release: "1.2.3".into(),
            editable: true,
            layout,
        };
        assert!(serde_json::to_vec(&reply).unwrap().len() <= RESPONSE_LIMIT);

        let Response::Welcome { layout, .. } = reply else {
            unreachable!()
        };
        // Quotes double in JSON, which is the worst case for valid text.
        let project = |index| Project {
            name: format!("a{index:063}"),
            room: "\"".repeat(128),
            floor: i16::MIN,
            path: format!("/{}", "\"".repeat(255)),
            bare: false,
            active: Some("1".repeat(64)),
            release: Some("1".repeat(64)),
            stage: Some(Stage::Applying),
            changed_at: Some(i64::MAX as u64),
        };
        let projects: Vec<_> = (0..MAX_PROJECTS).map(project).collect();
        assert!(projects.iter().all(Project::valid));
        let edit = Request::SaveProject {
            project: ProjectEdit {
                name: projects[0].name.clone(),
                room: projects[0].room.clone(),
                floor: i16::MIN,
                path: projects[0].path.clone(),
                bare: false,
            },
        };
        assert!(serde_json::to_vec(&edit).unwrap().len() <= REQUEST_LIMIT);
        let item = |index| Item {
            id: format!("{index:064}"),
            project: "a".repeat(64),
            kind: "k".repeat(24),
            look: "l".repeat(24),
            view: "v".repeat(24),
            source: Some(Source {
                kind: SourceKind::Container,
                name: "\"".repeat(256),
                path: Some(format!("/{}", "\"".repeat(255))),
            }),
            mark: Some(i64::MAX as u64),
            pose: Pose {
                position_mm: [-1_000_000; 3],
                yaw_deg: 359,
            },
            revision: i64::MAX as u64,
        };
        let items: Vec<_> = (0..MAX_ITEMS).map(item).collect();
        assert!(items.iter().all(Item::valid));
        let one = items[0].clone();
        let edit = Request::PutItem {
            item: ItemEdit {
                id: one.id,
                project: one.project,
                kind: one.kind,
                look: one.look,
                view: one.view,
                source: one.source,
                mark: one.mark,
                pose: one.pose,
                base: one.revision,
                gentle: false,
            },
        };
        assert!(serde_json::to_vec(&edit).unwrap().len() <= REQUEST_LIMIT);
        let reply = Response::World {
            machine: Some(Machine {
                hostname: "h".repeat(255),
                os: "\"".repeat(128),
                uptime_seconds: u64::MAX,
                cores: u32::MAX,
                load: [f32::MAX; 3],
                cpu_percent: 99.999_99,
                memory_used: u64::MAX,
                memory_total: u64::MAX,
                disk_used: u64::MAX,
                disk_total: u64::MAX,
            }),
            projects: Some(projects),
            items: Some(items),
            layout: Some(layout),
        };
        assert!(serde_json::to_vec(&reply).unwrap().len() <= RESPONSE_LIMIT);
    }

    #[test]
    fn invalid_delta_leaves_previous_layout_intact() {
        let mut layout = Layout {
            snapshot: Snapshot {
                epoch: 2,
                revision: 0,
            },
            placements: vec![],
        };
        let head = Snapshot {
            epoch: 2,
            revision: sample(0).revision,
        };
        let duplicate = Placement {
            object: sample(0).object,
            ..sample(1)
        };
        assert!(!layout.merge(Layout {
            snapshot: head,
            placements: vec![sample(0), duplicate],
        }));
        assert!(!layout.merge(Layout {
            snapshot: Snapshot { epoch: 3, ..head },
            placements: vec![sample(0)],
        }));
        assert!(layout.placements.is_empty());
        assert_eq!(layout.snapshot.revision, 0);
        assert!(layout.merge(Layout {
            snapshot: head,
            placements: vec![sample(0)]
        }));
        assert!(!layout.merge(Layout {
            snapshot: head,
            placements: vec![sample(1)]
        }));
        assert_eq!(layout.placements, vec![sample(0)]);
    }

    #[tokio::test]
    async fn malformed_lengths_and_client_privileges_are_rejected() {
        for n in [0u32, REQUEST_LIMIT as u32 + 1, u32::MAX] {
            assert_eq!(
                read_request(&mut &n.to_be_bytes()[..])
                    .await
                    .unwrap_err()
                    .kind(),
                io::ErrorKind::InvalidData
            );
        }
        for data in [
            r#"{"op":"hello","release":"1.0.0","uid":0}"#,
            r#"{"op":"hello","release":"1.0.0","access":"edit_layout"}"#,
            r#"{"op":"sync","wait":false,"wait":true}"#,
            r#"{"op":"exec","data":"invalid"}"#,
            r#"{"op":"watch","wait":false,"uid":0}"#,
            r#"{"op":"here","about":{"name":"a","tint":0,"place":"","terminal":false,"stance":null,"account":"root"}}"#,
            r#"{"op":"deploy","report":{"project":"a","release":"1","stage":"done"}}"#,
            r#"{"op":"save_project","project":{"name":"a","room":"r","floor":1,"path":"/a","active":"1"}}"#,
        ] {
            let mut frame = (data.len() as u32).to_be_bytes().to_vec();
            frame.extend_from_slice(data.as_bytes());
            assert_eq!(
                read_request(&mut frame.as_slice())
                    .await
                    .unwrap_err()
                    .kind(),
                io::ErrorKind::InvalidData
            );
        }
    }
}
