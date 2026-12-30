use std::sync::{Arc, Weak};

use russh::{ChannelStream, client};

use super::{AgentReport, Error, Link, Remote, bounded, channels};
use crate::{
    Attempt, Event, Operation, Outcome, Phase, Version, World,
    agent::{
        self, Item, ItemEdit, Layout, Machine, Move, Project, ProjectEdit, Receipt,
        wire::{self, Request, Response},
    },
};

pub(super) struct Session {
    pub(super) stream: ChannelStream<client::Msg>,
    editable: bool,
}

pub(super) enum Admission {
    Basic,
    Denied,
    Incompatible(String),
    Shared {
        session: Box<Session>,
        release: String,
        layout: Layout,
    },
}

pub(super) async fn discover(link: &Link, client_version: &Version) -> Result<Admission, Error> {
    if !channels::agent_installed(link).await? {
        return Ok(Admission::Basic);
    }
    join(link, client_version).await
}

pub(super) async fn join(link: &Link, client_version: &Version) -> Result<Admission, Error> {
    let channel = channels::subsystem(link, super::on_jump::Job::World)
        .await
        .map_err(|_| Error::AgentUnavailable)?;
    let mut stream = channel.into_stream();
    let hello = Request::Hello {
        release: client_version.to_string(),
    };
    match wire::exchange(&mut stream, &hello)
        .await
        .map_err(|_| Error::AgentUnavailable)?
    {
        Response::Welcome {
            release,
            editable,
            layout,
        } if layout.valid_after(0) => Ok(Admission::Shared {
            session: Box::new(Session { stream, editable }),
            release,
            layout,
        }),
        Response::Denied => Ok(Admission::Denied),
        Response::Version { release } if release != client_version.to_string() => {
            Ok(Admission::Incompatible(release))
        }
        _ => Err(Error::AgentUnavailable),
    }
}

impl Remote {
    pub(super) fn admit(
        &mut self,
        attempt: Attempt,
        result: Result<Admission, Error>,
    ) -> Result<(), Error> {
        let report = match &result {
            Ok(Admission::Basic) => AgentReport::Absent,
            Ok(Admission::Denied) => AgentReport::AccessDenied,
            Ok(Admission::Shared {
                release, session, ..
            }) if !session.editable => AgentReport::ViewOnly(release),
            Ok(Admission::Shared { release, .. } | Admission::Incompatible(release)) => {
                AgentReport::Authorized(release)
            }
            Err(_) => AgentReport::Unavailable,
        };
        if self.state.apply(attempt, Event::Agent(report)) != Outcome::Applied {
            return Err(Error::NotReady);
        }
        if self.state.phase() != &Phase::AwaitingSnapshot {
            self.cached = None;
        }
        match result? {
            Admission::Basic => Ok(()),
            Admission::Denied => Err(Error::AgentDenied),
            Admission::Incompatible(_) => Err(Error::AgentVersion),
            Admission::Shared {
                session, layout, ..
            } => {
                if self.state.phase() != &Phase::AwaitingSnapshot {
                    return Err(Error::AgentVersion);
                }
                if self.state.apply(attempt, Event::Snapshot(layout.snapshot)) != Outcome::Applied {
                    let _ = self.state.apply(attempt, Event::LinkLost);
                    return Err(Error::AgentUnavailable);
                }
                self.shared = Some(session);
                self.cached = Some(layout);
                Ok(())
            }
        }
    }

    /// Only exposes a snapshot together with its freshness and for the
    /// selected attempt. Cached data is unavailable after access is denied.
    pub fn layout(&mut self, attempt: Attempt) -> Option<(World, &Layout)> {
        let state = self.state();
        if state.attempt() != Some(attempt) {
            return None;
        }
        let world = state.world();
        match world {
            World::Fresh(snapshot) | World::Stale(snapshot) => self
                .cached
                .as_ref()
                .filter(|l| l.snapshot == snapshot)
                .map(|l| (world, l)),
            _ => None,
        }
    }

    pub fn can_edit_layout(&mut self, attempt: Attempt) -> bool {
        self.state().can_start(attempt, Operation::EditWorld)
    }

    /// With wait=true the server holds a quiet request for at most five seconds.
    /// The caller can poll immediately instead when it has queued user input.
    pub async fn sync_layout(&mut self, attempt: Attempt, wait: bool) -> Result<bool, Error> {
        let (changed, _) = self.exchange(attempt, Request::Sync { wait }).await?;
        Ok(changed)
    }

    pub async fn move_object(&mut self, attempt: Attempt, edit: Move) -> Result<Receipt, Error> {
        if !self.state().can_start(attempt, Operation::ViewWorld) {
            return Err(Error::NotReady);
        }
        if !self.can_edit_layout(attempt) {
            return Err(Error::World(agent::Error::Denied));
        }
        if !edit.valid() {
            return Err(Error::World(agent::Error::Invalid));
        }
        let (_, receipt) = self.exchange(attempt, Request::Move { edit }).await?;
        receipt.ok_or(Error::AgentUnavailable)
    }

    /// Adds a project or changes its description. Deploy state is reported on
    /// the server and stays. The result arrives through [`WorldWatch`].
    pub async fn save_project(
        &mut self,
        attempt: Attempt,
        project: &ProjectEdit,
    ) -> Result<(), Error> {
        self.edit_projects(
            attempt,
            project.valid(),
            Request::SaveProject {
                project: project.clone(),
            },
        )
        .await
    }

    pub async fn remove_project(&mut self, attempt: Attempt, name: &str) -> Result<(), Error> {
        // Longer than any valid name must not reach the request size limit.
        let valid = name.len() <= 64;
        self.edit_projects(attempt, valid, Request::RemoveProject { name: name.into() })
            .await
    }

    /// Places, moves or connects an item. The result arrives through [`WorldWatch`].
    pub async fn put_item(&mut self, attempt: Attempt, item: &ItemEdit) -> Result<(), Error> {
        self.edit_projects(
            attempt,
            item.valid(),
            Request::PutItem { item: item.clone() },
        )
        .await
    }

    /// Nothing happens to the resource the item shows.
    pub async fn remove_item(
        &mut self,
        attempt: Attempt,
        id: &str,
        base: u64,
        gentle: bool,
    ) -> Result<(), Error> {
        let request = Request::RemoveItem {
            id: id.into(),
            base,
            gentle,
        };
        self.edit_projects(attempt, id.len() <= 64, request).await
    }

    async fn edit_projects(
        &mut self,
        attempt: Attempt,
        valid: bool,
        request: Request,
    ) -> Result<(), Error> {
        if !self.state().can_start(attempt, Operation::ViewWorld) {
            return Err(Error::NotReady);
        }
        if !self.can_edit_layout(attempt) {
            return Err(Error::World(agent::Error::Denied));
        }
        if !valid {
            return Err(Error::World(agent::Error::Invalid));
        }
        self.exchange(attempt, request).await.map(|_| ())
    }

    /// Opens a second channel of the same login that only listens. It never
    /// delays terminals or edits, and ends together with this connection.
    pub async fn watch_world(&self, attempt: Attempt) -> Result<WorldWatch, Error> {
        let link = self.ready(attempt, Operation::ViewWorld)?;
        match bounded(join(link, self.state.client_version())).await? {
            Admission::Shared {
                session, layout, ..
            } => Ok(WorldWatch {
                editable: session.editable,
                stream: Some(session.stream),
                layout,
                started: false,
                attempt,
                owner: Arc::downgrade(link),
            }),
            Admission::Denied => Err(Error::AgentDenied),
            Admission::Incompatible(_) => Err(Error::AgentVersion),
            Admission::Basic => Err(Error::AgentUnavailable),
        }
    }

    async fn exchange(
        &mut self,
        attempt: Attempt,
        request: Request,
    ) -> Result<(bool, Option<Receipt>), Error> {
        self.state();
        self.ready(attempt, Operation::ViewWorld)?;
        // A cancelled or timed-out exchange might have written a partial frame.
        // Never allow a later request to consume that reply.
        let mut session = self.shared.take().ok_or(Error::NotReady)?;
        let result = bounded(async {
            wire::exchange(&mut session.stream, &request)
                .await
                .map_err(|_| Error::Transport)
        })
        .await;
        let response = match result {
            Ok(response) => response,
            Err(error) => {
                self.state();
                return Err(error);
            }
        };
        if matches!(response, Response::Denied) {
            let _ = self.state.apply(attempt, Event::AccessRevoked);
            self.cached = None;
            self.link = None;
            return Err(Error::AgentDenied);
        }
        if let Response::Refused { reason } = response {
            self.shared = Some(session);
            return Err(Error::World(reason.into()));
        }
        if let (
            Response::Done,
            Request::SaveProject { .. }
            | Request::RemoveProject { .. }
            | Request::PutItem { .. }
            | Request::RemoveItem { .. },
        ) = (&response, &request)
        {
            self.shared = Some(session);
            return Ok((false, None));
        }
        let applied =
            self.accept_update(attempt, response, matches!(request, Request::Move { .. }));
        if applied.is_ok() {
            self.shared = Some(session);
        } else {
            self.state();
        }
        applied
    }

    fn accept_update(
        &mut self,
        attempt: Attempt,
        response: Response,
        moving: bool,
    ) -> Result<(bool, Option<Receipt>), Error> {
        let Response::Updated { changes, receipt } = response else {
            return Err(Error::AgentUnavailable);
        };
        let layout = self.cached.as_mut().ok_or(Error::NotReady)?;
        let head = changes
            .as_ref()
            .map_or(layout.snapshot.revision, |c| c.snapshot.revision);
        if receipt.is_some() != moving
            || receipt.as_ref().is_some_and(|r| {
                r.revision == 0
                    || r.revision > head
                    || (!r.repeated && r.revision <= layout.snapshot.revision)
            })
        {
            return Err(Error::AgentUnavailable);
        }
        let changed = changes.is_some();
        if let Some(delta) = changes
            && (!layout.merge(delta)
                || self.state.apply(attempt, Event::Snapshot(layout.snapshot)) != Outcome::Applied)
        {
            return Err(Error::AgentUnavailable);
        }
        Ok((changed, receipt))
    }
}

/// Absent fields have not changed. Present fields are always complete.
#[derive(Clone, Debug, PartialEq)]
pub struct WorldUpdate {
    pub machine: Option<Machine>,
    pub projects: Option<Vec<Project>>,
    pub items: Option<Vec<Item>>,
    pub layout: Option<Layout>,
    pub editable: bool,
}

/// Dropping the watch closes its channel. Run it on a task of its own.
pub struct WorldWatch {
    stream: Option<ChannelStream<client::Msg>>,
    layout: Layout,
    editable: bool,
    started: bool,
    attempt: Attempt,
    owner: Weak<Link>,
}

impl WorldWatch {
    pub fn attempt(&self) -> Attempt {
        self.attempt
    }

    /// The first call returns everything, later calls wait for a change. Any
    /// error or a cancelled call ends the watch: open a new one if the
    /// connection itself is still alive.
    pub async fn next(&mut self) -> Result<WorldUpdate, Error> {
        loop {
            let link = self.owner.upgrade().ok_or(Error::NotReady)?;
            if link.is_closed() {
                return Err(Error::Transport);
            }
            drop(link);
            let mut stream = self.stream.take().ok_or(Error::NotReady)?;
            let first = !self.started;
            let response = bounded(async {
                wire::exchange(&mut stream, &Request::Watch { wait: !first })
                    .await
                    .map_err(|_| Error::Transport)
            })
            .await?;
            let (machine, projects, items, delta) = match response {
                Response::World {
                    machine,
                    projects,
                    items,
                    layout,
                } => (machine, projects, items, layout),
                Response::Denied => return Err(Error::AgentDenied),
                _ => return Err(Error::AgentUnavailable),
            };
            let changed = first || delta.is_some();
            if machine.as_ref().is_some_and(|machine| !machine.valid())
                || projects
                    .as_ref()
                    .is_some_and(|list| !list.iter().all(Project::valid))
                || items
                    .as_ref()
                    .is_some_and(|list| !list.iter().all(Item::valid))
                || delta.is_some_and(|delta| !self.layout.merge(delta))
            {
                return Err(Error::AgentUnavailable);
            }
            self.stream = Some(stream);
            self.started = true;
            if changed || machine.is_some() || projects.is_some() || items.is_some() {
                return Ok(WorldUpdate {
                    machine,
                    projects,
                    items,
                    layout: changed.then(|| self.layout.clone()),
                    editable: self.editable,
                });
            }
        }
    }
}
