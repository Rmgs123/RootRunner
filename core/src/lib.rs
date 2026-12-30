//! Desktop connection policy and an SSH adapter, independent of Godot.
//! Each connection belongs to one UI slot. Events from the transport carry the
//! attempt captured when work started, never the current attempt at delivery.

#![forbid(unsafe_code)]

mod admission;
pub mod agent;
mod connection;
#[cfg(feature = "files")]
pub mod files;
#[cfg(feature = "gate")]
pub mod gate;
#[cfg(feature = "ssh")]
pub mod ssh;

pub use admission::{AgentReport, Block, SshRejection, UpdateTarget};
pub use connection::{
    Attempt, Connection, Event, Operation, Outcome, Phase, ProfileId, Snapshot, World,
};
pub use semver::Version;
