use crate::Version;
use std::cmp::Ordering;

/// Absence requires a positive result from the installer/probe. Neither
/// a timeout nor a permissions error establishes that the agent is absent.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AgentReport<'a> {
    Absent,
    Unavailable,
    AccessDenied,
    /// An authenticated agent has granted access and supplied its release.
    Authorized(&'a str),
    /// SSH permissions are separate from permission to move shared objects.
    ViewOnly(&'a str),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SshRejection {
    UnknownHostKey,
    ChangedHostKey,
    AuthenticationFailed,
    /// A password or the passphrase of a key was needed and not supplied.
    SecretRequired,
    ForwardDenied,
    DestinationLogin,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UpdateTarget {
    Client,
    Agent,
    /// Same release precedence, different build identifiers.
    AlignBuilds,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Block {
    Ssh(SshRejection),
    AgentUnavailable,
    AccessDenied,
    InvalidVersion,
    VersionMismatch {
        agent: Version,
        update: UpdateTarget,
    },
}

pub(crate) fn check_version(client: &Version, reported: &str) -> Result<(), Block> {
    let agent = Version::parse(reported).map_err(|_| Block::InvalidVersion)?;
    if *client == agent {
        return Ok(());
    }

    // Ordering decides the hint only. Admission also compares build metadata.
    let update = match client.cmp_precedence(&agent) {
        Ordering::Less => UpdateTarget::Client,
        Ordering::Greater => UpdateTarget::Agent,
        Ordering::Equal => UpdateTarget::AlignBuilds,
    };
    Err(Block::VersionMismatch { agent, update })
}
