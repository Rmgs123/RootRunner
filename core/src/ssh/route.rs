//! A private chain of SSH connections. Only the final connection exposes
//! session channels to the terminal, SFTP and world adapters.
use std::{
    net::{Shutdown, TcpStream as Socket},
    sync::{Arc, Mutex},
    time::Duration,
};

use russh::{
    Channel, ChannelOpenFailure, Disconnect, client,
    keys::{Algorithm, HashAlg, PublicKeyOrCertificate, ssh_key::Fingerprint},
};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    net::TcpStream,
    sync::{Notify, OnceCell},
};

use super::{
    Error, Presented, Profile, Secrets, bounded,
    login::authenticate,
    on_jump::{self, Master},
    profile::{Endpoint, Identity},
};

/// Signals the end of the task that owns it, whatever the reason.
pub(super) struct Alive(Arc<Notify>);

impl Drop for Alive {
    fn drop(&mut self) {
        self.0.notify_one();
    }
}

type Seen = Arc<Mutex<Option<(String, Fingerprint)>>>;

struct PinnedHost {
    pin: Option<Fingerprint>,
    seen: Seen,
    _alive: Alive,
}

impl client::Handler for PinnedHost {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        presented: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let PublicKeyOrCertificate::PublicKey { key, .. } = presented else {
            return Ok(false);
        };
        let found = key.fingerprint(HashAlg::Sha256);
        *self.seen.lock().unwrap_or_else(|e| e.into_inner()) =
            Some((key.algorithm().to_string(), found));
        Ok(self.pin == Some(found))
    }
}

type Client = client::Handle<PinnedHost>;

// russh runs each session on a separate task, and a terminal can outlive
// its Remote. Retain the means to interrupt *this route's* first socket
// on cancellation, failed admission or drop, even mid-handshake.
struct Lifetime(Socket);

impl Drop for Lifetime {
    fn drop(&mut self) {
        let _ = self.0.shutdown(Shutdown::Both);
    }
}

pub(super) struct Link {
    last: Client,
    pub(super) master: Option<Master>,
    jumps: Vec<Client>,
    lost: Arc<Notify>,
    /// The server has no character set of its own, but offers C.UTF-8.
    pub(super) needs_utf8: OnceCell<bool>,
    _lifetime: Lifetime,
}

fn at_hop(hop: usize, source: Error) -> Error {
    match source {
        // Already names its node.
        Error::SecretRequired { .. } => source,
        _ if hop == 0 => source,
        _ => Error::Jump {
            hop,
            source: Box::new(source),
        },
    }
}

enum Greeting {
    Known(Client),
    Unknown(String, Fingerprint),
}

/// Outcome of a walk along the route that stops at the first unverified key.
enum Walk {
    Reached(Box<Link>),
    Stopped(Presented),
    /// Every key matched. Only when the caller asked for keys alone.
    Matched,
}

/// Finds the first node whose key is not saved or differs from the saved one.
/// That node receives neither a login attempt nor any secret. Reaching a node
/// behind a jump requires logging in to the jump.
pub async fn inspect_host_key(
    profile: &Profile,
    secrets: &Secrets,
) -> Result<Option<Presented>, Error> {
    match walk(profile, secrets, true, &|_| ()).await? {
        Walk::Stopped(key) => Ok(Some(key)),
        Walk::Matched | Walk::Reached(_) => Ok(None),
    }
}

/// Reports how many nodes in a row, counted from the desktop, accepted a login.
type Passed<'a> = &'a (dyn Fn(usize) + Sync);

async fn walk(
    profile: &Profile,
    secrets: &Secrets,
    keys_only: bool,
    passed: Passed<'_>,
) -> Result<Walk, Error> {
    let lost = Arc::new(Notify::new());
    let count = profile.via.len();
    let mut jumps: Vec<Client> = Vec::with_capacity(count);
    let mut lifetime = None;
    for step in 0..=count {
        let hop = if step == count { 0 } else { step + 1 };
        let node = profile.node(hop);
        let greeting = if let Some(previous) = jumps.last() {
            // The previous SSH server resolves the next name. No local DNS
            // lookup, fallback dial, shell, local listener or agent forwarding.
            let channel = bounded(async {
                previous
                    .channel_open_direct_tcpip(
                        node.host.as_str(),
                        u32::from(node.port),
                        "127.0.0.1",
                        0,
                    )
                    .await
                    .map_err(|error| match error {
                        russh::Error::ChannelOpenFailure(
                            ChannelOpenFailure::AdministrativelyProhibited,
                        ) => Error::ForwardDenied,
                        russh::Error::ChannelOpenFailure(_) => Error::ForwardFailed,
                        _ => Error::Transport,
                    })
            })
            .await
            // A refusal or a break belongs to the previous server. Silence
            // and a failed dial belong to the one it was trying to reach.
            .map_err(|error| match error {
                Error::ForwardFailed | Error::Timeout => at_hop(hop, error),
                _ => at_hop(step, error),
            })?;
            bounded(greet(channel.into_stream(), node, &lost)).await
        } else {
            bounded(async {
                let (stream, socket) = dial(node).await?;
                lifetime = Some(socket);
                greet(stream, node, &lost).await
            })
            .await
        }
        .map_err(|error| at_hop(hop, error))?;
        let mut client = match greeting {
            Greeting::Known(client) => client,
            Greeting::Unknown(algorithm, found) => {
                return Ok(Walk::Stopped(Presented {
                    hop,
                    algorithm,
                    fingerprint: found.to_string(),
                    saved: node.pin.map(|pin| pin.to_string()),
                }));
            }
        };
        if hop == 0 && keys_only {
            return Ok(Walk::Matched);
        }
        bounded(authenticate(&mut client, node, hop, secrets))
            .await
            .map_err(|error| at_hop(hop, error))?;
        passed(step + 1);
        let mut master = None;
        if hop == count
            && let Identity::OnJump(path) = &profile.target.identity
        {
            let target = &profile.target;
            let channel = bounded(async {
                client
                    .channel_open_session()
                    .await
                    .map_err(|_| Error::Channel)
            })
            .await
            .map_err(|error| at_hop(hop, error))?;
            if keys_only {
                let (algorithm, found) = bounded(on_jump::presented_key(channel, target)).await?;
                return Ok(if target.pin == Some(found) {
                    Walk::Matched
                } else {
                    Walk::Stopped(Presented {
                        hop: 0,
                        algorithm,
                        fingerprint: found.to_string(),
                        saved: target.pin.map(|pin| pin.to_string()),
                    })
                });
            }
            let alive = Alive(lost.clone());
            master = Some(bounded(Master::start(channel, target, path, alive)).await?);
            passed(count + 1);
        }
        if hop == 0 || master.is_some() {
            return Ok(Walk::Reached(Box::new(Link {
                last: client,
                master,
                jumps,
                lost,
                needs_utf8: OnceCell::new(),
                _lifetime: lifetime.ok_or(Error::Transport)?,
            })));
        }
        jumps.push(client);
    }
    Err(Error::Transport)
}

impl Link {
    pub(super) async fn connect(
        profile: &Profile,
        secrets: &Secrets,
        passed: Passed<'_>,
    ) -> Result<Self, Error> {
        // A missing pin anywhere in the profile stops even the first TCP dial.
        for hop in (1..=profile.via.len()).chain([0]) {
            if profile.node(hop).pin.is_none() {
                return Err(at_hop(hop, Error::UnknownHostKey));
            }
        }
        match walk(profile, secrets, false, passed).await? {
            Walk::Reached(link) => Ok(*link),
            Walk::Stopped(key) => Err(at_hop(key.hop, Error::ChangedHostKey)),
            Walk::Matched => Err(Error::Transport),
        }
    }

    pub(super) fn is_closed(&self) -> bool {
        self.last.is_closed()
            || self.jumps.iter().any(Client::is_closed)
            || self.master.as_ref().is_some_and(Master::is_closed)
    }

    /// Resolves once any connection of the route has ended.
    pub(super) fn lost(&self) -> impl Future<Output = ()> + Send + 'static {
        let lost = self.lost.clone();
        async move { lost.notified().await }
    }

    pub(super) async fn channel_open_session(&self) -> Result<Channel<client::Msg>, russh::Error> {
        self.last.channel_open_session().await
    }

    pub(super) async fn disconnect(&self) -> Result<(), Error> {
        for link in std::iter::once(&self.last).chain(self.jumps.iter().rev()) {
            link.disconnect(Disconnect::ByApplication, "", "")
                .await
                .map_err(|_| Error::Transport)?;
        }
        Ok(())
    }
}

async fn dial(node: &Endpoint) -> Result<(TcpStream, Lifetime), Error> {
    let stream = TcpStream::connect((node.host.as_str(), node.port))
        .await
        .map_err(|_| Error::Transport)?;
    stream.set_nodelay(true).map_err(|_| Error::Transport)?;
    let socket = stream.into_std().map_err(|_| Error::Transport)?;
    let lifetime = Lifetime(socket.try_clone().map_err(|_| Error::Transport)?);
    let stream = TcpStream::from_std(socket).map_err(|_| Error::Transport)?;
    Ok((stream, lifetime))
}

/// Key exchange only. A key that does not match the pin ends the connection.
async fn greet(
    stream: impl AsyncRead + AsyncWrite + Unpin + Send + 'static,
    node: &Endpoint,
    lost: &Arc<Notify>,
) -> Result<Greeting, Error> {
    let mut config = client::Config::default();
    config.keepalive_interval = Some(Duration::from_secs(15));
    config.keepalive_max = 3;
    // No SHA-1 signatures, even for an old RSA host key.
    config
        .preferred
        .key
        .to_mut()
        .retain(|name| *name != Algorithm::Rsa { hash: None });
    let seen = Seen::default();
    let handler = PinnedHost {
        pin: node.pin,
        seen: seen.clone(),
        _alive: Alive(lost.clone()),
    };
    match client::connect_stream(Arc::new(config), stream, handler).await {
        Ok(client) => Ok(Greeting::Known(client)),
        Err(russh::Error::UnknownKey) => {
            let key = seen.lock().unwrap_or_else(|e| e.into_inner()).take();
            let (algorithm, found) = key.ok_or(Error::Transport)?;
            Ok(Greeting::Unknown(algorithm, found))
        }
        Err(_) => Err(Error::Transport),
    }
}
