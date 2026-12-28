use crate::{AgentReport, Block, SshRejection, Version, admission::check_version};
use std::sync::{
    Arc,
    atomic::{AtomicU64, Ordering},
};
use tokio::sync::watch;

/// Opaque reference into the local profile store. Contains no credentials.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct ProfileId(pub u64);

/// Unique across concurrent slots, including two connections to one profile.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Attempt {
    profile: ProfileId,
    serial: u64,
}

impl Attempt {
    fn new(profile: ProfileId) -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(1);
        let serial = NEXT
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |n| n.checked_add(1))
            .expect("exhausted connection attempt IDs");
        Self { profile, serial }
    }

    pub fn profile(self) -> ProfileId {
        self.profile
    }

    /// Orders attempts within this process. Contains nothing about the server.
    pub fn serial(self) -> u64 {
        self.serial
    }
}

/// Identity of a full world snapshot, already validated by the transport adapter.
/// A reset or restoration of the world's revision history uses a new epoch.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Snapshot {
    pub epoch: u64,
    pub revision: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Phase {
    Idle,
    Connecting,
    CheckingAgent,
    Basic,
    AwaitingSnapshot,
    Shared,
    Interrupted,
    Blocked(Block),
}

/// What the renderer may show. Stale data is for display only.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum World {
    Hidden,
    Basic,
    Stale(Snapshot),
    Fresh(Snapshot),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Operation {
    Terminal,
    FileTransfer,
    InstallAgent,
    ViewWorld,
    EditWorld,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Event<'a> {
    /// Delivered only after host key verification and SSH authentication.
    SshReady,
    SshRejected(SshRejection),
    Agent(AgentReport<'a>),
    Snapshot(Snapshot),
    AccessRevoked,
    LinkLost,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[must_use = "only Applied may update the view or trigger the next connection step"]
pub enum Outcome {
    /// State changed. Inspect the new phase and world before presenting data.
    /// An epoch change interrupts the connection without adopting the payload.
    Applied,
    StaleAttempt,
    UnexpectedEvent,
    StaleSnapshot,
}

/// Synchronous state machine. It never schedules a retry or replays commands.
#[derive(Debug)]
pub struct Connection {
    client: Version,
    attempt: Option<Attempt>,
    phase: Phase,
    last: Option<Snapshot>,
    editable: bool,
    phases: watch::Sender<Phase>,
    /// Serial of the current attempt, 0 when idle. Only for [`LossReporter`].
    current: Arc<AtomicU64>,
}

/// Reports a lost link to observers of the phase while nobody polls the
/// connection. Has no effect once another attempt has started.
#[cfg_attr(not(feature = "ssh"), allow(dead_code))]
pub(crate) struct LossReporter {
    phases: watch::Sender<Phase>,
    current: Arc<AtomicU64>,
    serial: u64,
}

#[cfg_attr(not(feature = "ssh"), allow(dead_code))]
impl LossReporter {
    pub(crate) fn report(&self) {
        // The serial is replaced before a new attempt publishes its phase, and
        // both publications are serialized by the watch lock.
        self.phases.send_if_modified(|phase| {
            let live = self.current.load(Ordering::SeqCst) == self.serial
                && !matches!(phase, Phase::Idle | Phase::Interrupted | Phase::Blocked(_));
            if live {
                *phase = Phase::Interrupted;
            }
            live
        });
    }
}

impl Connection {
    pub fn new(client: Version) -> Self {
        Self {
            client,
            attempt: None,
            phase: Phase::Idle,
            last: None,
            editable: false,
            phases: watch::Sender::new(Phase::Idle),
            current: Arc::new(AtomicU64::new(0)),
        }
    }

    /// Follows the phase without borrowing the connection. Quick intermediate
    /// phases may be skipped, the last one is always delivered.
    pub fn phases(&self) -> watch::Receiver<Phase> {
        self.phases.subscribe()
    }

    #[cfg_attr(not(feature = "ssh"), allow(dead_code))]
    pub(crate) fn loss_reporter(&self) -> LossReporter {
        LossReporter {
            phases: self.phases.clone(),
            current: self.current.clone(),
            serial: self.attempt.map_or(0, Attempt::serial),
        }
    }

    #[cfg_attr(not(feature = "ssh"), allow(dead_code))]
    pub(crate) fn reported_lost(&self) -> bool {
        *self.phases.borrow() == Phase::Interrupted
    }

    fn enter(&mut self, next: Phase) {
        self.phases.send_if_modified(|shown| {
            let changed = *shown != next;
            if changed {
                shown.clone_from(&next);
            }
            changed
        });
        self.phase = next;
    }

    pub fn client_version(&self) -> &Version {
        &self.client
    }

    pub fn phase(&self) -> &Phase {
        &self.phase
    }

    pub fn attempt(&self) -> Option<Attempt> {
        self.attempt
    }

    pub fn world(&self) -> World {
        match (&self.phase, self.last) {
            (Phase::Basic, _) => World::Basic,
            (Phase::Shared, Some(snapshot)) => World::Fresh(snapshot),
            (_, Some(snapshot)) => World::Stale(snapshot),
            _ => World::Hidden,
        }
    }

    /// Explicit navigation clears even the cached view of the previous host.
    #[must_use]
    pub fn connect(&mut self, profile: ProfileId) -> Attempt {
        self.last = None;
        self.start(profile)
    }

    /// A retry from an obsolete dialog or timer cannot change a different tab.
    /// Verification and authentication must run again on every new attempt.
    #[must_use]
    pub fn retry(&mut self, expected: Attempt) -> Option<Attempt> {
        if self.attempt != Some(expected)
            || !matches!(self.phase, Phase::Interrupted | Phase::Blocked(_))
        {
            return None;
        }
        Some(self.start(expected.profile))
    }

    fn start(&mut self, profile: ProfileId) -> Attempt {
        self.editable = false;
        let attempt = Attempt::new(profile);
        self.attempt = Some(attempt);
        self.current.store(attempt.serial, Ordering::SeqCst);
        self.enter(Phase::Connecting);
        attempt
    }

    pub fn close(&mut self, expected: Attempt) -> Outcome {
        if self.attempt != Some(expected) {
            return Outcome::StaleAttempt;
        }
        self.attempt = None;
        self.current.store(0, Ordering::SeqCst);
        self.enter(Phase::Idle);
        self.last = None;
        Outcome::Applied
    }

    /// A local readiness gate. Server permissions, SFTP support and explicit
    /// confirmation of administrative changes still belong to their adapters.
    pub fn can_start(&self, expected: Attempt, operation: Operation) -> bool {
        if self.attempt != Some(expected) {
            return false;
        }
        match operation {
            Operation::Terminal | Operation::FileTransfer => {
                matches!(self.phase, Phase::Basic | Phase::Shared)
            }
            Operation::InstallAgent => self.phase == Phase::Basic,
            Operation::ViewWorld => self.phase == Phase::Shared,
            Operation::EditWorld => self.phase == Phase::Shared && self.editable,
        }
    }

    pub fn apply(&mut self, attempt: Attempt, event: Event<'_>) -> Outcome {
        if self.attempt != Some(attempt) {
            return Outcome::StaleAttempt;
        }
        let next = match (&self.phase, event) {
            (Phase::Connecting, Event::SshReady) => Phase::CheckingAgent,
            (Phase::Connecting, Event::SshRejected(error)) => Phase::Blocked(Block::Ssh(error)),
            (Phase::CheckingAgent, Event::Agent(report)) => {
                self.editable = matches!(report, AgentReport::Authorized(_));
                self.admit(report)
            }
            (Phase::AwaitingSnapshot | Phase::Shared, Event::AccessRevoked) => {
                Phase::Blocked(Block::AccessDenied)
            }
            (Phase::AwaitingSnapshot | Phase::Shared, Event::Snapshot(snapshot)) => {
                return self.receive_snapshot(snapshot);
            }
            (Phase::Idle | Phase::Interrupted | Phase::Blocked(_), _) => {
                return Outcome::UnexpectedEvent;
            }
            (_, Event::LinkLost) => Phase::Interrupted,
            _ => return Outcome::UnexpectedEvent,
        };
        if matches!(next, Phase::Blocked(_) | Phase::Basic) {
            self.last = None;
        }
        self.enter(next);
        Outcome::Applied
    }

    fn admit(&self, report: AgentReport<'_>) -> Phase {
        match report {
            AgentReport::Absent => Phase::Basic,
            AgentReport::AccessDenied => Phase::Blocked(Block::AccessDenied),
            AgentReport::Unavailable => Phase::Blocked(Block::AgentUnavailable),
            AgentReport::Authorized(release) | AgentReport::ViewOnly(release) => {
                match check_version(&self.client, release) {
                    Ok(()) => Phase::AwaitingSnapshot,
                    Err(reason) => Phase::Blocked(reason),
                }
            }
        }
    }

    fn receive_snapshot(&mut self, incoming: Snapshot) -> Outcome {
        if let Some(last) = self.last {
            // A new history can only be accepted after a fresh handshake.
            // A newly fetched equal revision can refresh a stale view.
            let live = self.phase == Phase::Shared;
            if incoming.epoch != last.epoch && live {
                self.enter(Phase::Interrupted);
                return Outcome::Applied;
            }
            if incoming.epoch == last.epoch
                && (incoming.revision < last.revision || (live && incoming == last))
            {
                return Outcome::StaleSnapshot;
            }
        }
        self.last = Some(incoming);
        self.enter(Phase::Shared);
        Outcome::Applied
    }
}
