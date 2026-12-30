use std::{
    io,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use tokio::{
    io::{AsyncRead, AsyncWrite},
    sync::watch,
    time::timeout,
};

use super::{
    Access, Agent, Error, Item, ItemEdit, Machine, Member, Move, Project, ProjectEdit, Report,
    machine::{Meter, PERIOD},
    people::People,
    wire::{self, Refusal, Request, Response},
};
use crate::Version;

/// One policy generation for a UID. Revocation is permanent for all its clones.
#[derive(Clone)]
pub struct Grant {
    pub(super) uid: u32,
    access: Access,
    pub(super) revoked: watch::Sender<bool>,
}

impl Grant {
    pub fn new(uid: u32, access: Access) -> Self {
        Self {
            uid,
            access,
            revoked: watch::channel(false).0,
        }
    }

    pub fn access(&self) -> Access {
        self.access
    }

    pub fn revoke(&self) {
        self.revoked.send_replace(true);
    }

    pub(super) fn active(&self) -> bool {
        !*self.revoked.borrow()
    }
}

/// One service per world. Each SSH session owns its own channel and cursor.
/// A change wakes observers without retaining one queued frame per edit.
#[derive(Clone)]
pub struct Service {
    agent: Arc<Mutex<Agent>>,
    release: String,
    changed: watch::Sender<()>,
    meter: Arc<Mutex<Meter>>,
    people: People,
}

/// What this channel has already been told.
#[derive(Default)]
struct Seen {
    revision: u64,
    machine: Option<Machine>,
    projects: Option<Vec<Project>>,
    items: Option<Vec<Item>>,
}

impl Service {
    pub fn new(agent: Agent) -> Self {
        Self {
            release: agent.version.to_string(),
            agent: Arc::new(Mutex::new(agent)),
            changed: watch::channel(()).0,
            meter: Arc::new(Mutex::new(Meter::new(|| None))),
            people: People::new(Arc::new(|_| None)),
        }
    }

    /// The source may block. It is called at most every two seconds, and only
    /// while somebody is watching.
    pub fn with_machine(
        mut self,
        source: impl FnMut() -> Option<Machine> + Send + 'static,
    ) -> Self {
        self.meter = Arc::new(Mutex::new(Meter::new(source)));
        self
    }

    /// Account names of user IDs. Without a name people see the number.
    pub fn with_accounts(
        mut self,
        source: impl Fn(u32) -> Option<String> + Send + Sync + 'static,
    ) -> Self {
        self.people = People::new(Arc::new(source));
        self
    }

    #[cfg(test)]
    pub(super) fn people(&self) -> &People {
        &self.people
    }

    async fn database<T: Send + 'static>(
        &self,
        work: impl FnOnce(&mut Agent) -> Result<T, Error> + Send + 'static,
    ) -> io::Result<T> {
        let db = self.agent.clone();
        tokio::task::spawn_blocking(move || {
            let mut agent = db.lock().map_err(|_| Error::Storage)?;
            work(&mut agent)
        })
        .await
        .unwrap_or(Err(Error::Storage))
        .map_err(|_| io::Error::other("world unavailable"))
    }

    /// Only call from the server's authenticated channel handler. The grant
    /// comes from server-side policy. No SSH key, UID or grant travels in JSON.
    pub async fn serve(
        &self,
        stream: impl AsyncRead + AsyncWrite + Unpin,
        grant: Option<(u32, Access)>,
    ) -> io::Result<()> {
        self.serve_with_grant(stream, grant.map(|(uid, access)| Grant::new(uid, access)))
            .await
    }

    pub async fn serve_with_grant(
        &self,
        mut stream: impl AsyncRead + AsyncWrite + Unpin,
        grant: Option<Grant>,
    ) -> io::Result<()> {
        let hello = timeout(Duration::from_secs(10), wire::read_request(&mut stream))
            .await
            .map_err(|_| io::ErrorKind::TimedOut)??;
        let Request::Hello { release } = hello else {
            return Err(io::ErrorKind::InvalidData.into());
        };
        let Some(grant) = grant.filter(Grant::active) else {
            return wire::reply(&mut stream, &Response::Denied).await;
        };
        let (uid, access) = (grant.uid, grant.access);
        let mut revocation = grant.revoked.subscribe();
        if release != self.release {
            return wire::reply(
                &mut stream,
                &Response::Version {
                    release: self.release.clone(),
                },
            )
            .await;
        }
        let version = Version::parse(&release).map_err(|_| io::ErrorKind::InvalidData)?;
        let mut changes = self.changed.subscribe();
        let (member, layout) = self
            .database(move |agent| {
                let member = agent
                    .join(&version, Some((uid, access)))
                    .map_err(|_| Error::Denied)?;
                let layout = agent.layout(&member)?;
                Ok((Arc::new(member), layout))
            })
            .await?;
        if !grant.active() {
            return wire::reply(&mut stream, &Response::Denied).await;
        }
        let mut seen = Seen {
            revision: layout.snapshot.revision,
            ..Seen::default()
        };
        wire::reply(
            &mut stream,
            &Response::Welcome {
                release,
                editable: access == Access::EditLayout,
                layout,
            },
        )
        .await?;

        loop {
            // A revoked client can collect its denial on the next poll. An
            // idle client that never polls again must not hold a slot forever.
            let next = {
                let request = wire::read_request(&mut stream);
                tokio::pin!(request);
                tokio::select! {
                    value = &mut request => value?,
                    _ = revocation.changed() => {
                        timeout(Duration::from_secs(10), request)
                            .await.map_err(|_| io::ErrorKind::TimedOut)??
                    }
                }
            };
            let edit = match next {
                Request::Watch { wait } => {
                    let response = self
                        .watch(
                            &member,
                            &grant,
                            &mut seen,
                            wait,
                            &mut changes,
                            &mut revocation,
                        )
                        .await?;
                    if !grant.active() || matches!(response, Response::Denied) {
                        return wire::reply(&mut stream, &Response::Denied).await;
                    }
                    wire::reply(&mut stream, &response).await?;
                    continue;
                }
                Request::Attend { mark } => {
                    return self.people.attend(stream, &grant, mark).await;
                }
                Request::Hello { .. }
                | Request::Here { .. }
                | Request::Show { .. }
                | Request::Hide { .. } => {
                    return Err(io::ErrorKind::InvalidData.into());
                }
                Request::Sync { wait } => {
                    if wait && grant.active() {
                        tokio::select! {
                            _ = timeout(Duration::from_secs(5), changes.changed()) => {}
                            _ = revocation.changed() => {}
                        }
                    }
                    None
                }
                Request::Move { edit } => Some(Edit::Move(edit)),
                Request::SaveProject { project } => Some(Edit::Save(project)),
                Request::RemoveProject { name } => Some(Edit::Remove(name)),
                Request::PutItem { item } => Some(Edit::Put(item)),
                Request::RemoveItem { id, base, gentle } => Some(Edit::Take(id, base, gentle)),
                Request::Deploy { report } => Some(Edit::Report(report)),
            };
            // Mark before querying. A commit during or after the read must
            // wake the next wait even if it races with writing this reply.
            changes.borrow_and_update();
            let response = self
                .process(member.clone(), grant.clone(), seen.revision, edit)
                .await?;
            if !grant.active() || matches!(response, Response::Denied) {
                return wire::reply(&mut stream, &Response::Denied).await;
            }
            if let Response::Updated {
                changes: Some(delta),
                ..
            } = &response
            {
                seen.revision = delta.snapshot.revision;
            }
            wire::reply(&mut stream, &response).await?;
        }
    }

    async fn process(
        &self,
        member: Arc<Member>,
        grant: Grant,
        cursor: u64,
        edit: Option<Edit>,
    ) -> io::Result<Response> {
        let signal = self.changed.clone();
        self.database(move |agent| {
            // Work may have waited behind another transaction. Admission is
            // checked under the DB lock. Already admitted edits can commit.
            if !grant.active() {
                return Ok(Response::Denied);
            }
            let result = match edit {
                None => Ok(None),
                Some(Edit::Move(edit)) => agent.move_object(&member, &edit).map(Some),
                Some(Edit::Save(project)) => {
                    return done(agent.save_project(&member, &project), &signal);
                }
                Some(Edit::Remove(name)) => {
                    return done(agent.remove_project(&member, &name), &signal);
                }
                Some(Edit::Put(item)) => {
                    return quiet_done(agent.put_item(&member, &item), &signal);
                }
                Some(Edit::Take(id, base, gentle)) => {
                    return quiet_done(agent.remove_item(&member, &id, base, gentle), &signal);
                }
                Some(Edit::Report(report)) => {
                    return done(agent.report(&member, &report), &signal);
                }
            };
            let receipt = match result {
                Ok(receipt) => receipt,
                Err(error) => return refuse(error),
            };
            if receipt.as_ref().is_some_and(|receipt| !receipt.repeated) {
                signal.send_replace(());
            }
            let delta = agent.changes_since(&member, cursor)?;
            let changes = (!delta.placements.is_empty()).then_some(delta);
            Ok(Response::Updated { changes, receipt })
        })
        .await
    }

    async fn watch(
        &self,
        member: &Arc<Member>,
        grant: &Grant,
        seen: &mut Seen,
        wait: bool,
        changes: &mut watch::Receiver<()>,
        revocation: &mut watch::Receiver<bool>,
    ) -> io::Result<Response> {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            changes.borrow_and_update();
            if !grant.active() {
                return Ok(Response::Denied);
            }
            let (reader, after) = (member.clone(), seen.revision);
            let (projects, items, layout) = self
                .database(move |agent| {
                    Ok((
                        agent.projects(&reader)?,
                        agent.items(&reader)?,
                        agent.changes_since(&reader, after)?,
                    ))
                })
                .await?;
            let meter = self.meter.clone();
            let machine = tokio::task::spawn_blocking(move || meter.lock().ok()?.read())
                .await
                .map_err(io::Error::other)?;

            let machine = machine.filter(|new| seen.machine.as_ref() != Some(new));
            let projects = Some(projects).filter(|new| seen.projects.as_ref() != Some(new));
            let items = Some(items).filter(|new| seen.items.as_ref() != Some(new));
            let layout = Some(layout).filter(|new| !new.placements.is_empty());
            let quiet =
                machine.is_none() && projects.is_none() && items.is_none() && layout.is_none();
            if !quiet || !wait || Instant::now() >= deadline {
                if let Some(machine) = &machine {
                    seen.machine = Some(machine.clone());
                }
                if let Some(projects) = &projects {
                    seen.projects = Some(projects.clone());
                }
                if let Some(items) = &items {
                    seen.items = Some(items.clone());
                }
                if let Some(layout) = &layout {
                    seen.revision = layout.snapshot.revision;
                }
                return Ok(Response::World {
                    machine,
                    projects,
                    items,
                    layout,
                });
            }
            tokio::select! {
                _ = changes.changed() => {}
                _ = revocation.changed() => {}
                _ = tokio::time::sleep(PERIOD) => {}
            }
        }
    }
}

enum Edit {
    Move(Move),
    Save(ProjectEdit),
    Remove(String),
    Put(ItemEdit),
    Take(String, u64, bool),
    Report(Report),
}

fn refuse(error: Error) -> Result<Response, Error> {
    let reason = Refusal::of(&error).ok_or(error)?;
    Ok(Response::Refused { reason })
}

/// An edit that changed nothing wakes nobody.
fn quiet_done(result: Result<bool, Error>, changed: &watch::Sender<()>) -> Result<Response, Error> {
    match result {
        Ok(false) => Ok(Response::Done),
        other => done(other.map(|_| ()), changed),
    }
}

fn done(result: Result<(), Error>, changed: &watch::Sender<()>) -> Result<Response, Error> {
    match result {
        Ok(()) => {
            changed.send_replace(());
            Ok(Response::Done)
        }
        Err(error) => refuse(error),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent::Pose;

    #[tokio::test]
    async fn direct_viewer_frames_cannot_write_and_slow_clients_receive_only_latest_positions() {
        let dir = tempfile::tempdir().unwrap();
        let agent = Agent::create(&dir.path().join("shared.db"), Version::new(1, 2, 3)).unwrap();
        let service = Service::new(agent);
        let connect = |access| {
            let (client, server) = tokio::io::duplex(128);
            let service = service.clone();
            tokio::spawn(async move {
                let _ = service.serve(server, Some((42, access))).await;
            });
            client
        };
        let mut viewer = connect(Access::View);
        let mut writer = connect(Access::EditLayout);
        let hello = Request::Hello {
            release: "1.2.3".into(),
        };
        let Response::Welcome {
            layout,
            editable: false,
            ..
        } = wire::exchange(&mut viewer, &hello).await.unwrap()
        else {
            panic!("expected viewer")
        };
        assert!(matches!(
            wire::exchange(&mut writer, &hello).await.unwrap(),
            Response::Welcome { editable: true, .. }
        ));
        let change = |number: u64, base: u64, object: &str| Request::Move {
            edit: Move {
                epoch: layout.snapshot.epoch,
                request: format!("edit-{number}"),
                object: object.into(),
                base,
                pose: Pose {
                    position_mm: [0, 0, number as i32],
                    yaw_deg: 0,
                },
            },
        };
        assert!(matches!(
            wire::exchange(&mut viewer, &change(1, 0, "a"))
                .await
                .unwrap(),
            Response::Refused {
                reason: Refusal::Denied
            }
        ));
        for edit in [change(1, 0, "a"), change(2, 0, "b"), change(3, 1, "a")] {
            assert!(matches!(
                wire::exchange(&mut writer, &edit).await.unwrap(),
                Response::Updated {
                    receipt: Some(_),
                    ..
                }
            ));
        }
        let Response::Updated {
            changes: Some(delta),
            ..
        } = wire::exchange(&mut viewer, &Request::Sync { wait: false })
            .await
            .unwrap()
        else {
            panic!("expected buffered changes")
        };
        assert_eq!(delta.snapshot.revision, 3);
        assert_eq!(delta.placements.len(), 2);
        assert_eq!(delta.placements[0].revision, 3);
        assert_eq!(delta.placements[1].revision, 2);
        assert!(matches!(
            wire::exchange(&mut viewer, &Request::Sync { wait: false })
                .await
                .unwrap(),
            Response::Updated {
                changes: None,
                receipt: None
            }
        ));
    }

    #[tokio::test]
    async fn watcher_hears_about_projects_machine_and_layout_without_reading_twice() {
        let dir = tempfile::tempdir().unwrap();
        let agent = Agent::create(&dir.path().join("shared.db"), Version::new(1, 2, 3)).unwrap();
        let reads = Arc::new(Mutex::new(0));
        let counter = reads.clone();
        let service = Service::new(agent).with_machine(move || {
            *counter.lock().unwrap() += 1;
            Some(Machine {
                hostname: "box".into(),
                os: "Ubuntu".into(),
                uptime_seconds: 1,
                cores: 1,
                load: [0.0; 3],
                cpu_percent: 1.5,
                memory_used: 1,
                memory_total: 2,
                disk_used: 1,
                disk_total: 2,
            })
        });
        let hello = Request::Hello {
            release: "1.2.3".into(),
        };
        let mut channels = Vec::new();
        for _ in 0..3 {
            let (mut client, server) = tokio::io::duplex(128);
            let service = service.clone();
            tokio::spawn(async move {
                let _ = service.serve(server, Some((42, Access::EditLayout))).await;
            });
            wire::exchange(&mut client, &hello).await.unwrap();
            channels.push(client);
        }
        let mut writer = channels.pop().unwrap();
        let watch = |wait| Request::Watch { wait };
        for channel in &mut channels {
            // Even a waiting first request has something to say at once.
            assert!(matches!(
                wire::exchange(channel, &watch(true)).await.unwrap(),
                Response::World { machine: Some(_), projects: Some(list), items: Some(_), layout: None }
                    if list.is_empty()
            ));
            assert!(matches!(
                wire::exchange(channel, &watch(false)).await.unwrap(),
                Response::World {
                    machine: None,
                    projects: None,
                    items: None,
                    layout: None
                }
            ));
        }
        assert_eq!(*reads.lock().unwrap(), 1);

        let save = Request::SaveProject {
            project: ProjectEdit {
                name: "shop".into(),
                room: "A".into(),
                floor: 1,
                path: "/srv".into(),
                bare: false,
            },
        };
        let waiting = watch(true);
        let (seen, saved) = tokio::join!(wire::exchange(&mut channels[0], &waiting), async {
            tokio::time::sleep(Duration::from_millis(50)).await;
            wire::exchange(&mut writer, &save).await
        });
        assert!(matches!(saved.unwrap(), Response::Done));
        assert!(matches!(
            seen.unwrap(),
            Response::World { projects: Some(list), layout: None, .. } if list[0].name == "shop"
        ));
        let missing = Request::RemoveProject {
            name: "other".into(),
        };
        assert!(matches!(
            wire::exchange(&mut writer, &missing).await.unwrap(),
            Response::Refused {
                reason: Refusal::Missing
            }
        ));
    }
}
