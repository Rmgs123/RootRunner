use std::{
    io::Read,
    path::{Path, PathBuf},
};

use russh::keys::ssh_key::Fingerprint;
use serde::{Deserialize, Deserializer};

use super::Error;
use crate::ProfileId;

/// Local input only. Never log the full profile or take it from a remote world.
pub struct Profile {
    pub(super) id: ProfileId,
    pub(super) target: Endpoint,
    pub(super) via: Vec<Endpoint>,
}

pub(super) struct Endpoint {
    pub(super) host: String,
    pub(super) port: u16,
    pub(super) user: String,
    pub(super) identity: Identity,
    pub(super) pin: Option<Fingerprint>,
}

pub(super) enum Identity {
    Local(PathBuf),
    /// The password itself comes with the attempt, never from the profile.
    Password,
    OnJump(String),
}

// An explicit null is an invalid choice, even if the other field is present.
fn present<'de, D: Deserializer<'de>, T: Deserialize<'de>>(d: D) -> Result<Option<T>, D::Error> {
    T::deserialize(d).map(Some)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SavedProfile {
    id: u64,
    host: String,
    port: u16,
    user: String,
    #[serde(default, deserialize_with = "present")]
    identity_file: Option<PathBuf>,
    #[serde(default, deserialize_with = "present")]
    identity_file_on_jump: Option<String>,
    #[serde(default, deserialize_with = "present")]
    password: Option<bool>,
    host_key_sha256: Option<String>,
    #[serde(default)]
    via: Vec<SavedEndpoint>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SavedEndpoint {
    host: String,
    port: u16,
    user: String,
    #[serde(default, deserialize_with = "present")]
    identity_file: Option<PathBuf>,
    #[serde(default, deserialize_with = "present")]
    password: Option<bool>,
    host_key_sha256: Option<String>,
}

impl TryFrom<SavedEndpoint> for Endpoint {
    type Error = Error;

    fn try_from(raw: SavedEndpoint) -> Result<Self, Error> {
        let identity = match (raw.identity_file, raw.password) {
            (Some(path), None) => Identity::Local(path),
            (None, Some(true)) => Identity::Password,
            _ => return Err(Error::Profile),
        };
        Self::new(raw.host, raw.port, raw.user, identity, raw.host_key_sha256)
    }
}

impl Endpoint {
    fn new(
        host: String,
        port: u16,
        user: String,
        identity: Identity,
        fingerprint: Option<String>,
    ) -> Result<Self, Error> {
        let valid_label = |text: &str| {
            !text.is_empty() && !text.chars().any(|c| c.is_control() || c.is_whitespace())
        };
        if !valid_label(&host)
            || !valid_label(&user)
            || host.contains(['@', '/', '\\'])
            || port == 0
        {
            return Err(Error::Profile);
        }
        match &identity {
            Identity::Password => {}
            Identity::Local(path) if path.is_absolute() => {}
            Identity::OnJump(path) if super::on_jump::valid_destination(&host, &user, path) => {}
            _ => return Err(Error::Profile),
        }
        let pin = match fingerprint {
            None => None,
            Some(value) => match value.parse() {
                Ok(key @ Fingerprint::Sha256(_)) => Some(key),
                _ => return Err(Error::Profile),
            },
        };
        Ok(Self {
            host,
            port,
            user,
            identity,
            pin,
        })
    }

    fn label(&self) -> (&str, &str, u16) {
        (&self.user, &self.host, self.port)
    }
}

const MAX_HOPS: usize = 4;
const MAX_BYTES: u64 = 128 * 1024;

impl Profile {
    pub fn load(path: impl AsRef<Path>) -> Result<Self, Error> {
        let file = std::fs::File::open(path).map_err(|_| Error::Profile)?;
        let mut bytes = Vec::new();
        file.take(MAX_BYTES + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| Error::Profile)?;
        Self::from_json(&bytes)
    }

    pub fn from_json(bytes: &[u8]) -> Result<Self, Error> {
        if bytes.len() as u64 > MAX_BYTES {
            return Err(Error::Profile);
        }
        let raw: SavedProfile = serde_json::from_slice(bytes).map_err(|_| Error::Profile)?;
        if raw.via.len() > MAX_HOPS {
            return Err(Error::Profile);
        }
        let identity = match (raw.identity_file, raw.identity_file_on_jump, raw.password) {
            (Some(path), None, None) => Identity::Local(path),
            (None, Some(path), None) if !raw.via.is_empty() => Identity::OnJump(path),
            (None, None, Some(true)) => Identity::Password,
            _ => return Err(Error::Profile),
        };
        Ok(Self {
            id: ProfileId(raw.id),
            target: Endpoint::new(raw.host, raw.port, raw.user, identity, raw.host_key_sha256)?,
            via: raw
                .via
                .into_iter()
                .map(Endpoint::try_from)
                .collect::<Result<_, _>>()?,
        })
    }

    /// Hop 0 is the destination, 1.. are the jumps from the desktop.
    pub(super) fn node(&self, hop: usize) -> &Endpoint {
        hop.checked_sub(1)
            .and_then(|jump| self.via.get(jump))
            .unwrap_or(&self.target)
    }

    pub fn id(&self) -> ProfileId {
        self.id
    }

    pub fn endpoint(&self) -> (&str, &str, u16) {
        self.target.label()
    }

    /// Only the last jump may own the destination key. The path stays private.
    pub fn uses_jump_identity(&self) -> bool {
        matches!(self.target.identity, Identity::OnJump(_))
    }

    /// Ordered from the desktop to the last jump host. Excludes the destination.
    pub fn jumps(&self) -> impl ExactSizeIterator<Item = (&str, &str, u16)> {
        self.via.iter().map(Endpoint::label)
    }
}
