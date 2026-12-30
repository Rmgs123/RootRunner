//! One authenticated stream per MCP client, at most one outstanding call per stream.
//! Prefixes are big-endian byte counts. A response is usable only after its commit byte.
use super::{
    BUSY, Call, DENIED, INVALID, OFFLINE, Registry, Reply, UNKNOWN, Version, session::Session,
};
use hmac::{Hmac, KeyInit, Mac};
use sha2::Sha256;
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt},
    sync::{Mutex, Semaphore, watch},
    task::JoinSet,
    time::timeout,
};
use zeroize::Zeroizing;

const SESSIONS: usize = 8;
const ACTIVE: usize = 4;
const REQUEST: usize = 32 * 1024;
const RESPONSE: usize = 1024 * 1024;
const IO: Duration = Duration::from_secs(3);
const QUEUE: Duration = Duration::from_secs(120);
const TICKET: &str = "connect.v1";
const REFUSED: &str = "RootRunner отклонил подключение. Проверьте пропуск и лимит в 8 сеансов.";
type Secret = Zeroizing<[u8; 32]>;

fn invalid() -> io::Error {
    io::ErrorKind::InvalidData.into()
}

#[cfg(windows)]
mod local {
    use super::*;
    use sha2::Digest;
    use tokio::net::windows::named_pipe::{
        ClientOptions, NamedPipeClient, NamedPipeServer, ServerOptions,
    };
    pub type Client = NamedPipeClient;
    pub struct Server(String, NamedPipeServer);
    fn name(secret: &Secret) -> String {
        use std::fmt::Write;
        let mut path = String::from(r"\\.\pipe\rootrunner-");
        for byte in Sha256::digest(secret.as_slice()) {
            write!(path, "{byte:02x}").unwrap();
        }
        path
    }
    fn create(name: &str, first: bool) -> io::Result<NamedPipeServer> {
        ServerOptions::new()
            .first_pipe_instance(first)
            .reject_remote_clients(true)
            .create(name)
    }
    impl Server {
        pub fn bind(_: &Path, secret: &Secret) -> io::Result<Self> {
            let name = name(secret);
            let pipe = create(&name, true)?;
            Ok(Self(name, pipe))
        }
        pub async fn accept(&mut self) -> io::Result<NamedPipeServer> {
            self.1.connect().await?;
            let next = create(&self.0, false)?;
            Ok(std::mem::replace(&mut self.1, next))
        }
    }
    pub async fn connect(_: &Path, secret: &Secret) -> io::Result<Client> {
        let name = name(secret);
        loop {
            match ClientOptions::new().open(&name) {
                Err(e) if e.raw_os_error() == Some(231) => {
                    tokio::time::sleep(Duration::from_millis(15)).await
                }
                r => return r,
            }
        }
    }
}

#[cfg(unix)]
mod local {
    use super::*;
    use std::os::unix::fs::PermissionsExt;
    use tokio::net::{UnixListener, UnixStream};
    pub type Client = UnixStream;
    pub struct Server(UnixListener, PathBuf);
    impl Server {
        pub fn bind(dir: &Path, _: &Secret) -> io::Result<Self> {
            let path = dir.join("connect.sock");
            remove_old(&path)?;
            let server = Self(UnixListener::bind(&path)?, path);
            fs::set_permissions(&server.1, fs::Permissions::from_mode(0o600))?;
            Ok(server)
        }
        pub async fn accept(&mut self) -> io::Result<Client> {
            let (stream, _) = self.0.accept().await?;
            Ok(stream)
        }
    }
    impl Drop for Server {
        fn drop(&mut self) {
            let _ = fs::remove_file(&self.1);
        }
    }
    pub async fn connect(dir: &Path, _: &Secret) -> io::Result<Client> {
        UnixStream::connect(dir.join("connect.sock")).await
    }
}

fn remove_old(path: &Path) -> io::Result<()> {
    match fs::remove_file(path) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        result => result,
    }
}

pub(super) struct Listener {
    server: local::Server,
    secret: Arc<Secret>,
    ticket: PathBuf,
    _lock: File,
}

impl Drop for Listener {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.ticket);
    }
}

impl Listener {
    pub(super) fn bind(root: &Path) -> io::Result<Self> {
        let dir = root.join("gate");
        let builder = fs::DirBuilder::new();
        #[cfg(unix)]
        let mut builder = builder;
        #[cfg(unix)]
        std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
        if let Err(e) = builder.create(&dir)
            && e.kind() != io::ErrorKind::AlreadyExists
        {
            return Err(e);
        }
        let meta = fs::symlink_metadata(&dir)?;
        if !meta.is_dir() {
            return Err(invalid());
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if meta.mode() & 0o077 != 0 {
                return Err(invalid());
            }
            #[cfg(target_os = "linux")]
            if meta.uid() != rustix::process::geteuid().as_raw() {
                return Err(invalid());
            }
        }
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(dir.join("lock"))?;
        lock.try_lock().map_err(io::Error::from)?;
        let secret = Arc::new(Zeroizing::new(rand::random()));
        let server = local::Server::bind(&dir, &secret)?;
        let ticket = dir.join(TICKET);
        remove_old(&ticket)?;
        let mut options = OpenOptions::new();
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        options
            .create_new(true)
            .write(true)
            .open(&ticket)?
            .write_all(&**secret)?;
        Ok(Self {
            server,
            secret,
            ticket,
            _lock: lock,
        })
    }

    pub(super) async fn serve(
        mut self,
        mut access: watch::Receiver<Registry>,
        version: Version,
    ) -> io::Result<()> {
        let mut clients = JoinSet::new();
        let limit = Arc::new(Semaphore::new(ACTIVE));
        loop {
            tokio::select! {
                biased;
                change = access.changed() => {
                    if change.is_err() || access.borrow().closed {
                        break;
                    }
                },
                Some(_) = clients.join_next(), if !clients.is_empty() => {},
                result = self.server.accept() => {
                    let socket = result?;
                    if clients.len() >= SESSIONS {
                        continue;
                    }
                    let session = Session::new(access.clone(), version.clone(), limit.clone());
                    clients.spawn(serve_client(socket, self.secret.clone(), session));
                }
            }
        }
        while clients.join_next().await.is_some() {}
        Ok(())
    }
}

// Authenticate both endpoints with fresh challenges. Neither the file contents
// nor a reusable bearer token are sent over a potentially stale pipe.
fn proof(secret: &Secret, role: u8, a: &[u8; 32], b: &[u8; 32]) -> Hmac<Sha256> {
    let mut mac = Hmac::<Sha256>::new_from_slice(&**secret).expect("fixed key");
    mac.update(b"RootRunner/1");
    mac.update(&[role]);
    mac.update(a);
    mac.update(b);
    mac
}

async fn handshake<S: AsyncRead + AsyncWrite + Unpin>(
    s: &mut S,
    key: &Secret,
    server: bool,
) -> io::Result<()> {
    let own: [u8; 32] = rand::random();
    let mut peer = [0; 32];
    s.write_all(&own).await?;
    s.read_exact(&mut peer).await?;
    let (a, b) = if server { (&own, &peer) } else { (&peer, &own) };
    let tag = proof(key, server as u8, a, b).finalize().into_bytes();
    s.write_all(&tag).await?;
    let mut got = [0; 32];
    s.read_exact(&mut got).await?;
    proof(key, (!server) as u8, a, b)
        .verify_slice(&got)
        .map_err(|_| invalid())
}

async fn frame(s: &mut (impl AsyncRead + Unpin), max: usize) -> io::Result<Vec<u8>> {
    let n = s.read_u32().await? as usize;
    if !(1..=max).contains(&n) {
        return Err(invalid());
    }
    let mut bytes = vec![0; n];
    s.read_exact(&mut bytes).await?;
    Ok(bytes)
}

async fn send(s: &mut (impl AsyncWrite + Unpin), bytes: &[u8]) -> io::Result<()> {
    s.write_u32(bytes.len() as u32).await?;
    s.write_all(bytes).await
}

async fn serve_client<S: AsyncRead + AsyncWrite + Unpin>(
    mut s: S,
    key: Arc<Secret>,
    mut session: Session,
) -> io::Result<()> {
    let Some(hello) = session
        .wait(timeout(IO, handshake(&mut s, &key, true)))
        .await
    else {
        return Ok(());
    };
    hello??;
    loop {
        // Keep processing revocations while idle, including partially delivered frames.
        let Some(start) = session.wait(s.read_u8()).await else {
            return Ok(());
        };
        if start? != 1 {
            return Err(invalid());
        }
        // A delayed body must not acquire an authorization issued after this
        // request began. Other profiles can still be changed independently.
        let started = session.generation();
        let request = timeout(IO, async {
            s.write_u8(1).await?;
            let data = frame(&mut s, REQUEST).await?;
            serde_json::from_slice::<Call>(&data).map_err(|_| invalid())
        });
        let Some(call) = session.wait(request).await else {
            return Ok(());
        };
        let call = call??;
        let (stamp, reply) = tokio::select! {
            biased;
            _ = s.read_u8() => return Ok(()), // Disconnected or pipelined: cancel work.
            r = session.dispatch(call, started) => r,
        };
        let mut bytes = serde_json::to_vec(&reply).map_err(|_| invalid())?;
        if bytes.len() > RESPONSE {
            bytes = serde_json::to_vec(&Reply::Err("Ответ слишком велик.".into()))
                .map_err(|_| invalid())?;
        }
        let Some(result) = session.wait(timeout(IO, send(&mut s, &bytes))).await else {
            return Ok(());
        };
        result??;
        let commit = session.current(stamp);
        timeout(IO, s.write_u8(commit as u8)).await??;
    }
}

/// The connector has no profile provider and never receives SSH credentials.
pub struct Connector {
    dir: PathBuf,
    stream: Mutex<Option<local::Client>>,
}

impl Connector {
    pub fn new(root: &Path) -> Self {
        Self {
            dir: root.join("gate"),
            stream: Mutex::new(None),
        }
    }

    async fn open(&self) -> Result<local::Client, &'static str> {
        let mut key = Zeroizing::new([0; 32]);
        File::open(self.dir.join(TICKET))
            .map_err(|e| {
                if e.kind() == io::ErrorKind::NotFound {
                    OFFLINE
                } else {
                    REFUSED
                }
            })?
            .read_exact(&mut *key)
            .map_err(|_| REFUSED)?;
        let mut stream = local::connect(&self.dir, &key).await.map_err(|_| OFFLINE)?;
        handshake(&mut stream, &key, false)
            .await
            .map_err(|_| REFUSED)?;
        Ok(stream)
    }

    pub async fn call(&self, call: Call) -> Result<String, String> {
        // Assistants send calls in parallel. They wait here in the order of arrival.
        let mut slot = timeout(QUEUE, self.stream.lock()).await.map_err(|_| BUSY)?;
        let bytes = serde_json::to_vec(&call).map_err(|_| INVALID)?;
        if bytes.len() > REQUEST {
            return Err(INVALID.into());
        }
        // Take ownership across await. On cancellation drop the stream, never
        // let the next call consume this call's response.
        // The application may have restarted while this connector was idle.
        // Only a one-byte readiness check can be retried, never a request.
        let mut saved = slot.take();
        if let Some(s) = &mut saved
            && let Err(reason) = admit(s).await
        {
            if reason != OFFLINE {
                return Err(reason.into());
            }
            saved = None;
        }
        let mut s = match saved {
            Some(s) => s,
            None => {
                let mut s = timeout(IO, self.open()).await.map_err(|_| BUSY)??;
                admit(&mut s).await?;
                s
            }
        };
        let response = exchange(&mut s, &bytes, call.changes()).await?;
        *slot = Some(s);
        response.map(|v| v.to_string())
    }
}

async fn admit<S: AsyncRead + AsyncWrite + Unpin>(s: &mut S) -> Result<(), &'static str> {
    timeout(IO, async {
        s.write_u8(1).await?;
        if s.read_u8().await? != 1 {
            return Err(invalid());
        }
        Ok::<_, io::Error>(())
    })
    .await
    .map_err(|_| BUSY)?
    .map_err(|_| OFFLINE)
}

async fn exchange<S: AsyncRead + AsyncWrite + Unpin>(
    s: &mut S,
    bytes: &[u8],
    changes: bool,
) -> Result<Reply, String> {
    let lost = || {
        if changes {
            format!("{OFFLINE}. {UNKNOWN}")
        } else {
            OFFLINE.into()
        }
    };
    let result = timeout(Duration::from_secs(200), async {
        send(s, bytes).await?;
        let buf = frame(s, RESPONSE).await?;
        let response = serde_json::from_slice::<Reply>(&buf).map_err(|_| invalid())?;
        match s.read_u8().await? {
            1 => Ok(response),
            0 => Ok(Err(DENIED.into())),
            _ => Err(invalid()),
        }
    })
    .await
    .map_err(|_| lost())?
    .map_err(|_| lost())?;
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::duplex;

    #[tokio::test]
    async fn slow_reader_cannot_hold_an_admission_or_delay_another_session() {
        let (tx, rx) = watch::channel(Registry::default());
        tx.send_modify(|registry| {
            registry.generation = 1;
            registry.allowed.insert(
                7,
                Arc::new(crate::gate::Grant {
                    generation: 1,
                    name: "shop".into(),
                    description: "a".repeat(1024),
                    profile: Zeroizing::new(Vec::new()),
                    secrets: Default::default(),
                    edit: Default::default(),
                    sessions: Default::default(),
                    busy: Default::default(),
                }),
            );
        });
        let key = Arc::new(Zeroizing::new([1; 32]));
        let make = || {
            Session::new(
                rx.clone(),
                Version::new(0, 4, 0),
                Arc::new(Semaphore::new(1)),
            )
        };
        let (mut client, server) = duplex(128);
        let worker = tokio::spawn(serve_client(server, key.clone(), make()));
        handshake(&mut client, &key, false).await.unwrap();
        client.write_u8(1).await.unwrap();
        assert_eq!(client.read_u8().await.unwrap(), 1);
        let call = Call::Servers(super::super::Empty {});
        send(&mut client, &serde_json::to_vec(&call).unwrap())
            .await
            .unwrap();
        let n = client.read_u32().await.unwrap() as usize;
        assert!(n > 128);
        tx.send_modify(|registry| {
            registry.generation = 2;
            registry.allowed.clear();
        });
        let (_, reply) = make().dispatch(call, 2).await;
        assert_eq!(
            reply.unwrap()["untrusted_data"]["servers"],
            serde_json::json!([])
        );
        client.read_exact(&mut vec![0; n]).await.unwrap();
        assert_eq!(client.read_u8().await.unwrap(), 0);
        tx.send_modify(|registry| registry.closed = true);
        worker.await.unwrap().unwrap();
    }

    #[tokio::test]
    async fn loss_before_and_after_admission_never_replays() {
        for accepted in [false, true] {
            let (mut client, mut server) = duplex(128);
            let other = tokio::spawn(async move {
                assert_eq!(server.read_u8().await.unwrap(), 1);
                if accepted {
                    server.write_u8(1).await.unwrap();
                    assert_eq!(frame(&mut server, REQUEST).await.unwrap(), b"once");
                }
            });
            let error = match admit(&mut client).await {
                Ok(()) => exchange(&mut client, b"once", true).await.unwrap_err(),
                Err(e) => e.to_string(),
            };
            assert_eq!(error.contains(UNKNOWN), accepted);
            other.await.unwrap();
        }
    }

    #[tokio::test]
    async fn challenge_refuses_wrong_ticket_on_both_ends() {
        let (mut client, mut server) = duplex(128);
        let key = Zeroizing::new([1; 32]);
        let bad = Zeroizing::new([2; 32]);
        let (a, b) = tokio::join!(
            handshake(&mut server, &key, true),
            handshake(&mut client, &bad, false)
        );
        assert!(a.is_err() && b.is_err());
    }

    #[tokio::test]
    async fn invalid_frames_are_refused_before_dispatch() {
        for bytes in [
            vec![0; 4],
            vec![255; 4],
            vec![0, 0, 0, 1, b'{'],
            vec![0, 0, 0, 2, b'1'],
        ] {
            let (_tx, rx) = watch::channel(Registry::default());
            let session = Session::new(rx, Version::new(0, 4, 0), Arc::new(Semaphore::new(1)));
            let (mut client, server) = duplex(128);
            let key = Arc::new(Zeroizing::new([7; 32]));
            let worker = tokio::spawn(serve_client(server, key.clone(), session));
            handshake(&mut client, &key, false).await.unwrap();
            client.write_u8(1).await.unwrap();
            assert_eq!(client.read_u8().await.unwrap(), 1);
            client.write_all(&bytes).await.unwrap();
            drop(client);
            assert!(worker.await.unwrap().is_err());
        }
    }
}
