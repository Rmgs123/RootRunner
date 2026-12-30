//! SSH transport. A saved profile is bound to the session for its lifetime.
//! The optional last jump runs a constrained OpenSSH invocation. Terminal
//! input, remote output and file names are never interpolated into commands.

mod channels;
mod control;
mod install;
mod journal;
mod login;
mod on_jump;
mod people;
mod profile;
mod racks;
mod route;
mod shared;
mod sources;
mod usage;

use std::{future::Future, sync::Arc, time::Duration};

use tokio::{sync::watch, time::timeout};

use crate::{
    AgentReport, Attempt, Block, Connection, Event, Operation, Outcome, Phase, SshRejection,
    Version, agent, connection::LossReporter,
};
pub use channels::Terminal;
pub use control::{
    ControlAction, ControlError, ControlOutcome, ControlPlan, ControlPreview, ControlState,
    Controller,
};
pub use install::{Account, Facts, InstallError, InstallStep, Package, WORLD_DATA};
pub use journal::{
    Journal, JournalCursor, JournalEdge, JournalLine, JournalReader, JournalStatus, ReadingError,
};
pub use login::Secrets;
pub use people::{Attendance, News, Stage};
pub use profile::Profile;
pub use racks::{RackReader, RackReport};
use route::Link;
pub use route::inspect_host_key;
pub use shared::{WorldUpdate, WorldWatch};
pub use sources::{Catalog, Folder, FolderError, SourceReader, Status};
pub use usage::{ProcessTarget, Usage, UsageReader};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SecretKind {
    Password,
    Passphrase,
}

/// A host key that is not saved in the profile or differs from the saved one.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Presented {
    /// 0 is the destination, 1..=4 are the jumps from the desktop.
    pub hop: usize,
    pub algorithm: String,
    /// `SHA256:…` as in the profile and in the output of ssh-keygen.
    pub fingerprint: String,
    pub saved: Option<String>,
}

// Keep diagnostics independent of private paths, server banners and remote output.
#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum Error {
    #[error("invalid or unreadable local profile")]
    Profile,
    #[error("a verified host key must be saved before connecting")]
    UnknownHostKey,
    #[error("the host key does not match the saved profile")]
    ChangedHostKey,
    /// Missing or damaged file, or a wrong passphrase.
    #[error("cannot load the identity file or its passphrase is wrong")]
    Identity,
    #[error("the type, format or encryption of the identity file is not supported")]
    UnsupportedKey,
    #[error("SSH authentication rejected")]
    Authentication,
    /// Second factor, or the server does not offer the method of the profile.
    #[error("the server requires a login method that is not supported")]
    UnsupportedLogin,
    /// Hop 0 is the destination, 1.. are the jumps. Never wrapped in Jump.
    #[error("a secret is required for SSH hop {hop}")]
    SecretRequired { hop: usize, kind: SecretKind },
    /// One-based index into Profile::jumps(). Target errors stay unwrapped.
    #[error("SSH jump {hop}: {source}")]
    Jump { hop: usize, source: Box<Error> },
    #[error("SSH forwarding not permitted")]
    ForwardDenied,
    #[error("could not open a channel to the next SSH host")]
    ForwardFailed,
    #[error("the last jump could not establish a verified SSH session to the destination")]
    DestinationLogin,
    #[error("SSH transport interrupted")]
    Transport,
    #[error("operation timed out")]
    Timeout,
    #[error("operation is not available for this connection attempt")]
    NotReady,
    #[error("unable to confirm absence of the agent or establish agent protocol")]
    AgentUnavailable,
    #[error("agent rejected access to the world")]
    AgentDenied,
    #[error("client and agent versions do not match")]
    AgentVersion,
    #[error("world operation was rejected: {0}")]
    World(agent::Error),
    #[error("SSH channel request rejected or closed")]
    Channel,
    #[error("SFTP read failed")]
    Sftp,
    #[error("file exceeds the preview size limit")]
    TooLarge,
}

const TIMEOUT: Duration = Duration::from_secs(15);

async fn bounded<T>(work: impl Future<Output = Result<T, Error>>) -> Result<T, Error> {
    timeout(TIMEOUT, work).await.map_err(|_| Error::Timeout)?
}

struct Unfinished(Option<LossReporter>);

impl Drop for Unfinished {
    fn drop(&mut self) {
        if let Some(reporter) = &self.0 {
            reporter.report();
        }
    }
}

/// A login that may work with the package. Also after a refused world: another
/// release needs an upgrade, a broken installation needs a repair, and an
/// administrator under another account gets access by installing again.
fn administrable(phase: &Phase) -> bool {
    matches!(
        phase,
        Phase::Basic
            | Phase::Shared
            | Phase::Blocked(
                Block::VersionMismatch { .. } | Block::AgentUnavailable | Block::AccessDenied
            )
    )
}

/// One SSH route per slot. Multiple terminal and file channels can coexist.
pub struct Remote {
    profile: Profile,
    secrets: Secrets,
    state: Connection,
    link: Option<Arc<Link>>,
    shared: Option<Box<shared::Session>>,
    cached: Option<agent::Layout>,
    passed: watch::Sender<usize>,
}

impl Remote {
    pub fn new(profile: Profile, client_version: Version) -> Self {
        Self {
            profile,
            secrets: Secrets::new(),
            state: Connection::new(client_version),
            link: None,
            shared: None,
            cached: None,
            passed: watch::Sender::new(0),
        }
    }

    /// Kept for `retry` and erased on `close`.
    pub fn set_secrets(&mut self, secrets: Secrets) {
        self.secrets = secrets;
    }

    /// Follows the phase while another call holds the connection. A lost link
    /// is reported here without any call to `state`.
    pub fn phases(&self) -> watch::Receiver<Phase> {
        self.state.phases()
    }

    /// How many nodes of the route, counted from the desktop, have accepted a
    /// login in the current attempt. The destination is the last one. It says
    /// nothing about the agent: `phases` tells when the destination is ready.
    pub fn passed(&self) -> watch::Receiver<usize> {
        self.passed.subscribe()
    }

    /// Call on the transport worker before taking a view of the connection.
    pub fn state(&mut self) -> &Connection {
        // While an establishment future is running it holds &mut self. Seeing
        // an intermediate phase here means that future was cancelled.
        if matches!(self.state.phase(), Phase::Connecting | Phase::CheckingAgent)
            || self.link.as_ref().is_some_and(|link| link.is_closed())
            || (self.state.phase() == &Phase::Shared && self.shared.is_none())
            || (self.state.phase() != &Phase::Interrupted && self.state.reported_lost())
        {
            self.link = None;
            self.shared = None;
            if let Some(attempt) = self.state.attempt() {
                let _ = self.state.apply(attempt, Event::LinkLost);
            }
        }
        &self.state
    }

    pub async fn connect(&mut self) -> Result<Attempt, Error> {
        if self.state().phase() != &Phase::Idle {
            return Err(Error::NotReady);
        }
        let attempt = self.state.connect(self.profile.id);
        self.establish(attempt).await
    }

    pub async fn retry(&mut self, previous: Attempt) -> Result<Attempt, Error> {
        self.state();
        let attempt = self.state.retry(previous).ok_or(Error::NotReady)?;
        self.establish(attempt).await
    }

    async fn establish(&mut self, attempt: Attempt) -> Result<Attempt, Error> {
        // Reports the interruption if this future is dropped halfway.
        let mut cancelled = Unfinished(Some(self.state.loss_reporter()));
        self.passed.send_replace(0);
        let passed = |count| {
            self.passed.send_replace(count);
        };
        let link = match Link::connect(&self.profile, &self.secrets, &passed).await {
            Ok(link) => link,
            Err(error) => {
                let reason = match &error {
                    Error::Jump { source, .. } => source.as_ref(),
                    other => other,
                };
                let event = match reason {
                    Error::UnknownHostKey => Event::SshRejected(SshRejection::UnknownHostKey),
                    Error::ChangedHostKey => Event::SshRejected(SshRejection::ChangedHostKey),
                    Error::Authentication
                    | Error::Identity
                    | Error::UnsupportedKey
                    | Error::UnsupportedLogin => {
                        Event::SshRejected(SshRejection::AuthenticationFailed)
                    }
                    Error::SecretRequired { .. } => {
                        Event::SshRejected(SshRejection::SecretRequired)
                    }
                    Error::ForwardDenied => Event::SshRejected(SshRejection::ForwardDenied),
                    Error::DestinationLogin => Event::SshRejected(SshRejection::DestinationLogin),
                    _ => Event::LinkLost,
                };
                let _ = self.state.apply(attempt, event);
                if matches!(self.state.phase(), Phase::Blocked(_)) {
                    self.cached = None;
                }
                return Err(error);
            }
        };
        if self.state.apply(attempt, Event::SshReady) != Outcome::Applied {
            return Err(Error::NotReady);
        }
        let result = bounded(shared::discover(&link, self.state.client_version())).await;
        if link.is_closed() {
            let _ = self.state.apply(attempt, Event::LinkLost);
            return Err(Error::Transport);
        }
        let admitted = self.admit(attempt, result);
        cancelled.0 = None;
        if administrable(self.state.phase()) {
            let (lost, reporter) = (link.lost(), self.state.loss_reporter());
            tokio::spawn(async move {
                lost.await;
                reporter.report();
            });
            self.link = Some(Arc::new(link));
        }
        admitted?;
        Ok(attempt)
    }

    fn ready(&self, attempt: Attempt, operation: Operation) -> Result<&Arc<Link>, Error> {
        if !self.state.can_start(attempt, operation)
            || (self.state.phase() == &Phase::Shared && self.shared.is_none())
        {
            return Err(Error::NotReady);
        }
        self.link
            .as_ref()
            .filter(|link| !link.is_closed())
            .ok_or(Error::Transport)
    }

    pub async fn close(&mut self, attempt: Attempt) -> Result<(), Error> {
        if self.state.close(attempt) != Outcome::Applied {
            return Err(Error::NotReady);
        }
        self.shared = None;
        self.cached = None;
        self.secrets = Secrets::new();
        if let Some(link) = self.link.take().filter(|link| !link.is_closed()) {
            bounded(link.disconnect()).await?;
        }
        Ok(())
    }
}

/// Tells whether the connection that a detached handle came from is alive.
#[cfg(feature = "files")]
pub(crate) struct Owner(std::sync::Weak<Link>);

#[cfg(feature = "files")]
impl Owner {
    pub(crate) fn is_gone(&self) -> bool {
        self.0.upgrade().is_none_or(|link| link.is_closed())
    }
}

#[cfg(feature = "files")]
impl Remote {
    /// A separate SFTP channel. It works next to open terminals and dies with
    /// this connection, a later attempt needs a new one.
    pub async fn files(&self, attempt: Attempt) -> Result<crate::files::Sftp, Error> {
        let link = self.ready(attempt, Operation::FileTransfer)?;
        bounded(async {
            let channel = channels::subsystem(link, on_jump::Job::Sftp).await?;
            crate::files::Sftp::start(channel.into_stream(), attempt, Owner(Arc::downgrade(link)))
                .await
                .map_err(|_| Error::Sftp)
        })
        .await
    }
}
