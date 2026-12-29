use std::{
    collections::BTreeMap,
    env,
    ffi::OsString,
    fs::{self, File, Permissions},
    io::{self, Read, Write},
    net::Shutdown,
    os::{
        fd::AsFd,
        unix::{
            fs::{FileTypeExt, MetadataExt, PermissionsExt},
            net::UnixStream,
        },
    },
    path::{Path, PathBuf},
    sync::Arc,
    thread,
};

use rootrunner_core::{
    Version,
    agent::{Access, Agent, Service, local::DENIED},
};
use rustix::process::geteuid;
use tokio::{
    net::UnixListener,
    signal::unix::{SignalKind, signal},
    sync::{OwnedSemaphorePermit, Semaphore},
};

mod accounts;
mod local;
mod machine;
mod policy;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
const SOCKET: &str = "agent.sock";
/// Where the systemd unit keeps the socket.
const RUN: &str = "/run/rootrunner";
const USAGE: &str = "usage:
  rootrunner-agent status
  rootrunner-agent deploy PROJECT RELEASE STAGE
      STAGE is queued, applying, checking, healthy or failed
  rootrunner-agent version
used by the service itself:
  init DATA | serve DATA RUN | bridge RUN | access DATA
  grant DATA UID [viewer] | revoke DATA UID";

pub fn run() -> Result<()> {
    let args: Vec<_> = env::args_os().skip(1).collect();
    let version = Version::parse(env!("CARGO_PKG_VERSION"))?;
    let text = |arg: &OsString| {
        arg.to_str()
            .map(str::to_owned)
            .ok_or("expected UTF-8 arguments")
    };
    match args.as_slice() {
        [cmd] if cmd == "version" => {
            println!("{version}");
            Ok(())
        }
        [cmd] if cmd == "status" => local::status(),
        [cmd, project, release, stage] if cmd == "deploy" => {
            local::deploy(&text(project)?, &text(release)?, &text(stage)?)
        }
        [cmd, data, uid] if cmd == "grant" => {
            let data = directory(Path::new(data), 0o700)?;
            let access = Some(Access::EditLayout);
            policy::grant(&data.join("access.json"), text(uid)?.parse()?, access)
        }
        [cmd, data, uid, role] if cmd == "grant" && role == "viewer" => {
            let data = directory(Path::new(data), 0o700)?;
            let access = Some(Access::View);
            policy::grant(&data.join("access.json"), text(uid)?.parse()?, access)
        }
        [cmd, data, uid] if cmd == "revoke" => {
            let data = directory(Path::new(data), 0o700)?;
            policy::grant(&data.join("access.json"), text(uid)?.parse()?, None)
        }
        [cmd, data] if cmd == "access" => {
            let data = directory(Path::new(data), 0o700)?;
            policy::print(&data.join("access.json"))
        }
        [cmd, dir] if cmd == "bridge" => bridge(Path::new(dir)),
        [cmd, data] if cmd == "init" => {
            let data = directory(Path::new(data), 0o700)?;
            Agent::create(&data.join("world.db"), version)?;
            Ok(())
        }
        [cmd, data, runtime] if cmd == "serve" => {
            let data = directory(Path::new(data), 0o700)?;
            let runtime = directory(Path::new(runtime), 0o750)?;
            tokio::runtime::Builder::new_current_thread()
                .max_blocking_threads(4)
                .enable_all()
                .build()?
                .block_on(serve(data, runtime, version))
        }
        _ => Err(USAGE.into()),
    }
}

fn directory(dir: &Path, mode: u32) -> Result<&Path> {
    let meta = dir.symlink_metadata()?;
    let uid = geteuid();
    if uid.is_root()
        || !dir.is_absolute()
        || !meta.is_dir()
        || meta.uid() != uid.as_raw()
        || meta.mode() & 0o7777 != mode
    {
        return Err("invalid agent directory, owner or permissions".into());
    }
    Ok(dir)
}

// OpenSSH runs this command as the authenticated Unix user. There is no
// identity header. Only the daemon interprets frames and opens the database.
fn bridge(runtime: &Path) -> Result<()> {
    let mut socket = match UnixStream::connect(runtime.join(SOCKET)) {
        // Not in the group: nobody has invited this account. Without an answer
        // the client would take the agent for a broken one.
        Err(error) if error.kind() == io::ErrorKind::PermissionDenied => {
            let mut length = [0; 4];
            io::stdin().read_exact(&mut length)?;
            let hello = u64::from(u32::from_be_bytes(length)).min(4096);
            io::copy(&mut io::stdin().take(hello), &mut io::sink())?;
            io::stdout().write_all(DENIED)?;
            return Ok(io::stdout().flush()?);
        }
        socket => socket?,
    };
    let mut input = socket.try_clone()?;
    thread::spawn(move || {
        let _ = io::copy(&mut io::stdin().lock(), &mut input);
        let _ = input.shutdown(Shutdown::Write);
    });
    // Write directly to sshd's pipe: stdout's line buffering would otherwise
    // retain small binary responses. Exit on agent EOF even with stdin open.
    let mut output = File::from(io::stdout().as_fd().try_clone_to_owned()?);
    // Keep an explicit buffer between the socket and the pipe. A blocking
    // splice into the pipe can prevent sshd from draining the previous chunk.
    let mut buffer = [0; 8192];
    loop {
        let n = socket.read(&mut buffer)?;
        if n == 0 {
            return Ok(());
        }
        output.write_all(&buffer[..n])?;
    }
}

fn lock(dir: &Path) -> Result<File> {
    let file = File::options()
        .create(true)
        .append(true)
        .open(dir.join("agent.lock"))?;
    file.try_lock()?;
    Ok(file)
}

struct BoundSocket(PathBuf);

impl Drop for BoundSocket {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

async fn serve(data: &Path, runtime: &Path, version: Version) -> Result<()> {
    // Both locks outlive the socket, even when two starts use different paths.
    let _data_lock = lock(data)?;
    let _socket_lock = lock(runtime)?;
    let service = Service::new(Agent::open(&data.join("world.db"), version)?);
    let mut sampler = machine::Sampler::new();
    let service = service
        .with_machine(move || sampler.read())
        .with_accounts(accounts::name);
    let path = data.join("access.json");
    let mut grants = policy::load(&path)?;
    let mut reload = signal(SignalKind::hangup())?;
    let mut stop = signal(SignalKind::terminate())?;
    let mut interrupt = signal(SignalKind::interrupt())?;
    let socket = runtime.join(SOCKET);
    match socket.symlink_metadata() {
        Ok(meta) if meta.file_type().is_socket() && meta.uid() == geteuid().as_raw() => {
            fs::remove_file(&socket)?;
        }
        Ok(_) => return Err("unexpected file at agent socket path".into()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(e.into()),
    }
    let listener = UnixListener::bind(&socket)?;
    let _cleanup = BoundSocket(socket.clone());
    fs::set_permissions(&socket, Permissions::from_mode(0o660))?;
    let mut slots = Slots::new();
    eprintln!("agent ready");
    loop {
        tokio::select! {
            _ = stop.recv() => break,
            _ = interrupt.recv() => break,
            _ = reload.recv() => {
                let next = policy::load(&path);
                let failed = next.is_err();
                policy::replace(&mut grants, next.unwrap_or_default());
                if failed {
                    eprintln!("invalid policy, all access revoked");
                } else {
                    eprintln!("policy reloaded");
                }
            }
            accepted = listener.accept() => {
                let (stream, _) = accepted?;
                let Ok(peer) = stream.peer_cred() else { continue };
                let Some(permit) = slots.acquire(peer.uid()) else { continue };
                let grant = grants.get(&peer.uid()).cloned();
                let service = service.clone();
                tokio::spawn(async move {
                    let _permit = permit;
                    let _ = service.serve_with_grant(stream, grant).await;
                });
            }
        }
    }
    Ok(())
}

// Each client holds three channels, for edits, the watch and people, and one
// more per additional login. A shared account counts as one user. Keep one
// user's slow or orphaned channels from using up all slots.
// Only the accept loop owns this table. Dropping a task releases both permits.
struct Slots {
    all: Arc<Semaphore>,
    users: BTreeMap<u32, Arc<Semaphore>>,
}

impl Slots {
    fn new() -> Self {
        Self {
            all: Arc::new(Semaphore::new(384)),
            users: BTreeMap::new(),
        }
    }

    fn acquire(&mut self, uid: u32) -> Option<(OwnedSemaphorePermit, OwnedSemaphorePermit)> {
        const PER_USER: usize = 48;
        let all = self.all.clone().try_acquire_owned().ok()?;
        self.users
            .retain(|_, slots| slots.available_permits() != PER_USER);
        let user = self
            .users
            .entry(uid)
            .or_insert_with(|| Arc::new(Semaphore::new(PER_USER)));
        Some((all, user.clone().try_acquire_owned().ok()?))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn busy_user_leaves_room_for_others_and_disconnects_return_both_slots() {
        let mut slots = Slots::new();
        let mut held = Vec::new();
        for uid in 1..=8 {
            for _ in 0..48 {
                held.push(slots.acquire(uid).unwrap());
            }
            assert!(slots.acquire(uid).is_none());
        }
        assert!(slots.acquire(9).is_none());
        held.pop();
        assert!(slots.acquire(8).is_some());
        assert!(slots.acquire(9).is_some());
        drop(held);
        assert!(slots.acquire(10).is_some());
        assert_eq!(slots.users.len(), 1);
    }
}
