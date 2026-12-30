//! Puts the agent on a server over the open connection and takes it away.
//! The remote side is the fixed text of `install.sh` on the standard input of
//! `sh`. Values that reach it are checked here to be plain words of our own:
//! never profile fields, names from the server or its output.
use std::{
    fmt::Write as _,
    hash::{BuildHasher, RandomState},
    path::{Path, PathBuf},
    time::Duration,
};

use russh::ChannelMsg;
use russh_sftp::client::SftpSession;
use tokio::{io::AsyncWriteExt, time::timeout};

use super::{Error, Link, Remote, bounded, channels, on_jump::Job};
use crate::{Attempt, Operation, Version, agent::Access};

/// Stays on the server after [`Remote::remove_agent`].
pub const WORLD_DATA: &str = "/var/lib/rootrunner";

const DOWNLOADS: &str = "https://github.com/Rmgs123/RootRunner/releases/download";
/// Release and SHA-256 of `rootrunner-agent-x86_64-linux`, printed by
/// `core/linux/package.py`. The agent does not contain this file, so adding a
/// line never changes the hash of the agent itself.
const RELEASES: &[(&str, &str)] = &[
    (
        "0.1.0",
        "d3517348c8499c413c2b8c8ea3f7bb00f6e05450f3f099f7d65c8d459ec412f6",
    ),
    (
        "0.2.0",
        "22faae7f7e10a4f6fc5872b9b40f7c570acd651a515e18e2ab1d92654f153fbf",
    ),
    (
        "0.3.0",
        "b52e69ab36e7d49ca207c3008e970d6834e6e8e468ca2694bc6aa84f83f73ca1",
    ),
    (
        "0.4.0",
        "a2092df263ba180d52b66cd28cb8f373970646d5c84e6e2055d2c8e0415fd9ad",
    ),
    (
        "0.5.0",
        "c9119f3f31365bc02517d87e18b1643d2c55a233bc57b62bde9e8b6c92cd9de1",
    ),
    (
        "0.6.0",
        "b3fc214392b8ab97cfa6419a3e33d33acfa29da4f362b357840adbf84dcfc28f",
    ),
    (
        "0.7.0",
        "f0927f12ece2ac56782c38becedef224ff085d86b2522ccd03bbc6571f3ff19d",
    ),
    (
        "0.8.0",
        "07f7a04c0d1b609879c280e1c307b27916b79ed4899560b6f36b7dccf8b3fdd2",
    ),
];

const SCRIPT: &str = include_str!("install.sh");
// The login shell only starts `sh`, whatever shell it is. The connection
// addresses let the script check that sshd still answers on them.
const AS_ROOT: &str = r#"exec sh -c 'if [ "$(id -u)" = 0 ]; then exec sh -s -- "$SSH_CONNECTION"; else exec sudo -n sh -s -- "$SSH_CONNECTION"; fi'"#;
pub(super) const AS_USER: &str = "exec sh -s";
const FACTS: &str = r#"
facts() {
    exec 3>&1 >/dev/null 2>&1 </dev/null
    say() { printf '\nrr-%s\n' "$*" >&3; }
    say ready
    say "system $(. /etc/os-release && echo "${NAME:-} ${VERSION_ID:-}")"
    say "arch $(uname -m)"
    if [ "$(id -u)" = 0 ] || sudo -n true; then say root; fi
    if [ -d /run/systemd/system ]; then say systemd; fi
    say "free $(df -Pk /opt /var/lib | awk 'NR > 1 && (!n++ || $4 < min) {min = $4} END {print int(min / 1024)}')"
    say "release $(timeout 5 /opt/rootrunner/rootrunner-agent version)"
    say 'done'
    exit 0
}
facts
"#;

const OUTPUT_LIMIT: usize = 64 * 1024;
const PACKAGE_LIMIT: u64 = 64 * 1024 * 1024;
const NEEDED_MIB: u64 = 64;
// Longer than the longest quiet step, a download of at most five minutes.
const SILENCE: Duration = Duration::from_secs(330);

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Package {
    /// The server downloads the file by itself.
    Release { url: String, sha256: String },
    /// This computer uploads the file.
    Local { path: PathBuf, sha256: String },
}

impl Package {
    /// The published agent for exactly this release of the client.
    pub fn release(version: &Version) -> Result<Self, InstallError> {
        Self::published(version, RELEASES)
    }

    fn published(version: &Version, releases: &[(&str, &str)]) -> Result<Self, InstallError> {
        let version = version.to_string();
        let (_, sha256) = releases
            .iter()
            .find(|(release, _)| *release == version)
            .ok_or(InstallError::NotPublished)?;
        Ok(Self::Release {
            url: format!("{DOWNLOADS}/v{version}/rootrunner-agent-x86_64-linux"),
            sha256: (*sha256).into(),
        })
    }

    fn valid(&self) -> bool {
        let (Self::Release { sha256, .. } | Self::Local { sha256, .. }) = self;
        let digest = sha256.len() == 64
            && sha256
                .bytes()
                .all(|c| matches!(c, b'0'..=b'9' | b'a'..=b'f'));
        digest
            && match self {
                Self::Release { url, .. } => {
                    url.len() <= 2048 && url.starts_with("https://") && plain(url)
                }
                Self::Local { .. } => true,
            }
    }
}

// Safe between single quotes and as a command argument.
fn plain(text: &str) -> bool {
    text.bytes()
        .all(|c| c.is_ascii_alphanumeric() || b"-._~:/?#@!&()*+,;=%[]".contains(&c))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InstallStep {
    Check,
    Download,
    Upload,
    Install,
    Start,
    Verify,
    Remove,
}

impl InstallStep {
    pub fn code(self) -> &'static str {
        match self {
            Self::Check => "check",
            Self::Download => "download",
            Self::Upload => "upload",
            Self::Install => "install",
            Self::Start => "start",
            Self::Verify => "verify",
            Self::Remove => "remove",
        }
    }

    fn parse(code: &str) -> Option<Self> {
        [
            Self::Check,
            Self::Download,
            Self::Install,
            Self::Start,
            Self::Verify,
            Self::Remove,
        ]
        .into_iter()
        .find(|step| step.code() == code)
    }
}

/// What the logged in user can see without changing anything.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Facts {
    /// Distribution and version, for example `Ubuntu 24.04`.
    pub system: String,
    pub arch: String,
    /// Root itself or sudo that asks for no password.
    pub root: bool,
    pub systemd: bool,
    /// The smaller of the free spaces for the program and for the world.
    pub free_mib: u64,
    /// The installed agent, if it can be started.
    pub release: Option<String>,
}

impl Facts {
    /// An older agent may not understand the upgraded world on disk.
    pub fn newer_than(&self, version: &Version) -> bool {
        self.release
            .as_deref()
            .and_then(|value| Version::parse(value).ok())
            .is_some_and(|installed| installed > *version)
    }

    /// The first reason why this server cannot take the package.
    pub fn check(&self) -> Result<(), InstallError> {
        const SYSTEMS: [&str; 3] = ["Ubuntu 22.04", "Ubuntu 24.04", "Ubuntu 26.04"];
        if !SYSTEMS.contains(&self.system.as_str()) || self.arch != "x86_64" || !self.systemd {
            Err(InstallError::UnsupportedSystem)
        } else if !self.root {
            Err(InstallError::NeedsRoot)
        } else if self.free_mib < NEEDED_MIB {
            Err(InstallError::NoSpace)
        } else {
            Ok(())
        }
    }
}

/// Except for `Interrupted`, the server is back in its previous state.
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum InstallError {
    #[error("the connection does not allow this now")]
    NotReady,
    #[error("no published package is known for this release")]
    NotPublished,
    #[error("the package file cannot be read or its description is invalid")]
    Package,
    #[error("root or sudo without a password is required")]
    NeedsRoot,
    #[error("only Ubuntu 22.04, 24.04 and 26.04 on x86_64 with systemd and its sshd are supported")]
    UnsupportedSystem,
    #[error("not enough free disk space")]
    NoSpace,
    #[error("the server could not download the package")]
    Download,
    #[error("the package could not be uploaded")]
    Upload,
    #[error("the package has a different SHA-256")]
    Checksum,
    #[error("the package contains another release")]
    WrongVersion,
    #[error("a newer agent is already installed")]
    Newer,
    #[error("sshd did not accept the settings or did not include them")]
    SshdConfig,
    #[error("the agent service did not start")]
    Service,
    #[error("the account, directory or sshd file of the package belongs to something else")]
    Occupied,
    #[error("another installation is running on this server")]
    Busy,
    #[error("the connection ended before the result was known")]
    Interrupted,
    #[error("this account does not exist or cannot log in")]
    NoAccount,
    #[error("nobody can change their own access")]
    Yourself,
    #[error("a system command failed on the server")]
    Failed,
}

impl InstallError {
    const ALL: [Self; 19] = [
        Self::NotReady,
        Self::NotPublished,
        Self::Package,
        Self::NeedsRoot,
        Self::UnsupportedSystem,
        Self::NoSpace,
        Self::Download,
        Self::Upload,
        Self::Checksum,
        Self::WrongVersion,
        Self::Newer,
        Self::SshdConfig,
        Self::Service,
        Self::Occupied,
        Self::Busy,
        Self::Interrupted,
        Self::NoAccount,
        Self::Yourself,
        Self::Failed,
    ];

    /// Stable name for the interface and for `install.sh`.
    pub fn code(self) -> &'static str {
        match self {
            Self::NotReady => "not_ready",
            Self::NotPublished => "not_published",
            Self::Package => "package",
            Self::NeedsRoot => "needs_root",
            Self::UnsupportedSystem => "unsupported_system",
            Self::NoSpace => "no_space",
            Self::Download => "download",
            Self::Upload => "upload",
            Self::Checksum => "checksum",
            Self::WrongVersion => "wrong_version",
            Self::Newer => "newer",
            Self::SshdConfig => "sshd_config",
            Self::Service => "service",
            Self::Occupied => "occupied",
            Self::Busy => "busy",
            Self::Interrupted => "interrupted",
            Self::NoAccount => "no_account",
            Self::Yourself => "yourself",
            Self::Failed => "failed",
        }
    }

    fn parse(code: &str) -> Self {
        Self::ALL
            .into_iter()
            .find(|error| error.code() == code)
            .unwrap_or(Self::Failed)
    }
}

/// An account of the server that has access to the world or could get it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Account {
    pub uid: u32,
    /// Empty when the account was deleted and only its access is left.
    pub name: String,
    pub access: Option<Access>,
    /// The account of this connection.
    pub you: bool,
}

#[derive(Default)]
struct Accounts {
    you: Option<u32>,
    list: Vec<Account>,
}

impl Accounts {
    fn read(&mut self, line: &str) {
        let mut words = line.split(' ');
        match (words.next(), words.next().and_then(|uid| uid.parse().ok())) {
            (Some("you"), Some(uid)) => self.you = Some(uid),
            (Some("person"), Some(uid)) => {
                let access = match words.next() {
                    Some("editor") => Some(Access::EditLayout),
                    Some("viewer") => Some(Access::View),
                    _ => None,
                };
                let name = words.next().unwrap_or_default();
                let plain = |c: u8| c.is_ascii_alphanumeric() || b"_.-".contains(&c);
                if name.len() <= 64 && name.bytes().all(plain) {
                    self.list.push(Account {
                        uid,
                        name: name.into(),
                        access,
                        you: self.you == Some(uid),
                    });
                }
            }
            _ => {}
        }
    }
}

impl Remote {
    fn installer(&self, attempt: Attempt) -> Result<&Link, Error> {
        if !super::administrable(self.state.phase()) || self.state.attempt() != Some(attempt) {
            return Err(Error::NotReady);
        }
        self.link
            .as_deref()
            .filter(|link| !link.is_closed())
            .ok_or(Error::Transport)
    }

    /// Reads, changes nothing. A sudo that wants a password leaves a line
    /// about it in the server's log.
    pub async fn install_facts(&self, attempt: Attempt) -> Result<Facts, Error> {
        let link = self.installer(attempt)?;
        let mut facts = Facts::default();
        timeout(
            Duration::from_secs(30),
            run(link, AS_USER, FACTS, |line| facts.read(line)),
        )
        .await
        .map_err(|_| Error::Timeout)?
        .map_err(|_| Error::Channel)?;
        Ok(facts)
    }

    /// Installs, repairs or upgrades. The world and the access list stay, the
    /// current user becomes an editor. sshd offers the subsystem to new logins
    /// only: afterwards close this connection and connect again.
    ///
    /// Once the server has started working it finishes or undoes everything
    /// even if this future is dropped or the connection is lost.
    pub async fn install_agent(
        &self,
        attempt: Attempt,
        package: &Package,
        mut progress: impl FnMut(InstallStep) + Send,
    ) -> Result<(), InstallError> {
        if !package.valid() {
            return Err(InstallError::Package);
        }
        let link = self
            .installer(attempt)
            .map_err(|_| InstallError::NotReady)?;
        progress(InstallStep::Check);
        let facts = self
            .install_facts(attempt)
            .await
            .map_err(|_| InstallError::Interrupted)?;
        facts.check()?;
        let version = self.state.client_version();
        if facts.newer_than(version) {
            return Err(InstallError::Newer);
        }
        // Facts::read keeps only parsed semver. Recheck under the install lock.
        let expected = facts.release.as_deref().unwrap_or("");
        match package {
            Package::Release { url, sha256 } => {
                let call = format!("rr_install release '{url}' {sha256} {version} '{expected}'\n");
                administer(link, &call, progress).await
            }
            Package::Local { path, sha256 } => {
                let data = read_package(path).await?;
                progress(InstallStep::Upload);
                let directory = format!("/tmp/rootrunner-{:016x}{:016x}", random(), random());
                let guard = UploadGuard::start(link, &directory).await?;
                let mut disarmed = false;
                let result = async {
                    upload(link, &directory, &data).await?;
                    let call =
                        format!("rr_install local {directory} {sha256} {version} '{expected}'\n");
                    administer(link, &call, |step| {
                        if step == InstallStep::Install {
                            disarmed = true;
                        }
                        progress(step);
                    })
                    .await
                }
                .await;
                guard.finish(disarmed).await;
                result
            }
        }
    }

    /// Removes the program, its service, account and sshd file. The world and
    /// the access list stay in [`WORLD_DATA`], readable by root only, and a new
    /// installation continues with them.
    pub async fn remove_agent(&self, attempt: Attempt) -> Result<(), InstallError> {
        let link = self
            .installer(attempt)
            .map_err(|_| InstallError::NotReady)?;
        administer(link, "rr_remove\n", |_| ()).await
    }

    /// Who has access to the world and who could be invited. Needs root, like
    /// everything about people, and changes nothing.
    pub async fn accounts(&self, attempt: Attempt) -> Result<Vec<Account>, InstallError> {
        let link = self.host(attempt)?;
        let mut accounts = Accounts::default();
        as_root(link, "rr_people\n", |line| accounts.read(line)).await?;
        Ok(accounts.list)
    }

    /// Lets an existing account of the server into the world or changes what it
    /// may do there. No account is created. The person has to log in again.
    pub async fn invite(
        &self,
        attempt: Attempt,
        uid: u32,
        access: Access,
    ) -> Result<(), InstallError> {
        let role = match access {
            Access::EditLayout => "editor",
            Access::View => "viewer",
        };
        let call = format!("rr_invite {uid} {role}\n");
        as_root(self.host(attempt)?, &call, |_| ()).await
    }

    /// Takes the access away and ends the person's open channels to the world.
    /// Their SSH login and terminals are not touched.
    pub async fn dismiss(&self, attempt: Attempt, uid: u32) -> Result<(), InstallError> {
        as_root(self.host(attempt)?, &format!("rr_dismiss {uid}\n"), |_| ()).await
    }

    fn host(&self, attempt: Attempt) -> Result<&Link, InstallError> {
        self.ready(attempt, Operation::ViewWorld)
            .map(AsRef::as_ref)
            .map_err(|_| InstallError::NotReady)
    }
}

fn random() -> u64 {
    // Seeded by the operating system. The name only has to be unused: the
    // server creates the directory itself and refuses an existing one.
    RandomState::new().hash_one(0)
}

async fn read_package(path: &Path) -> Result<Vec<u8>, InstallError> {
    let path = path.to_owned();
    tokio::task::spawn_blocking(move || {
        let size = std::fs::metadata(&path).ok()?.len();
        (size <= PACKAGE_LIMIT).then(|| std::fs::read(path).ok())?
    })
    .await
    .ok()
    .flatten()
    .ok_or(InstallError::Package)
}

/// Holds an open user shell channel that creates the private upload directory
/// and removes it automatically on EOF (such as an abrupt SSH disconnect or
/// cancelled future) unless explicitly disarmed after the server copied it.
struct UploadGuard {
    channel: russh::Channel<russh::client::Msg>,
    output: Output,
}

impl UploadGuard {
    async fn start(link: &Link, directory: &str) -> Result<Self, InstallError> {
        let script = format!(
            "rr_upload_guard() {{\n\
             trap '' HUP PIPE\n\
             trap 'rm -rf {directory}; exit 1' INT TERM\n\
             umask 077\n\
             mkdir {directory} || exit 1\n\
             printf '\\nrr-ready\\n'\n\
             IFS= read -r keep || :\n\
             [ \"${{keep:-}}\" = keep ] || rm -rf {directory}\n\
             printf '\\nrr-done\\n'\n\
             exit 0\n\
             }}\n\
             rr_upload_guard\n"
        );
        let mut channel = bounded(async {
            let channel = link
                .channel_open_session()
                .await
                .map_err(|_| Error::Channel)?;
            let command = link.master.as_ref().map_or_else(
                || AS_USER.to_owned(),
                |master| master.command(Job::Script(AS_USER)),
            );
            channel
                .exec(true, command)
                .await
                .map_err(|_| Error::Channel)?;
            channel
                .data(script.as_bytes())
                .await
                .map_err(|_| Error::Channel)?;
            Ok(channel)
        })
        .await
        .map_err(|_| InstallError::Upload)?;

        let mut output = Output::default();
        bounded(async {
            loop {
                match channel.wait().await {
                    Some(ChannelMsg::Data { data }) => {
                        if let Some(done) = output.feed(&data, &mut |_| ()) {
                            return done.map_err(|_| Error::Channel);
                        }
                        if output.ready {
                            return Ok(());
                        }
                    }
                    Some(ChannelMsg::Failure | ChannelMsg::Close) | None => {
                        return Err(Error::Channel);
                    }
                    _ => {}
                }
            }
        })
        .await
        .map_err(|_| InstallError::Upload)?;
        Ok(Self { channel, output })
    }

    async fn finish(mut self, keep: bool) {
        let reply: &[u8] = if keep { b"keep\n" } else { b"drop\n" };
        let _ = bounded(async {
            self.channel.data(reply).await.map_err(|_| Error::Channel)?;
            self.channel.eof().await.map_err(|_| Error::Channel)?;
            loop {
                match self.channel.wait().await {
                    Some(ChannelMsg::Data { data }) => {
                        if self.output.feed(&data, &mut |_| ()).is_some() {
                            return Ok(());
                        }
                    }
                    Some(ChannelMsg::Close) | None => return Ok(()),
                    _ => {}
                }
            }
        })
        .await;
    }
}

async fn upload(link: &Link, directory: &str, data: &[u8]) -> Result<(), InstallError> {
    let sftp = bounded(async {
        let channel = channels::subsystem(link, Job::Sftp).await?;
        SftpSession::new(channel.into_stream())
            .await
            .map_err(|_| Error::Sftp)
    })
    .await
    .map_err(|_| InstallError::Upload)?;
    let write = async {
        let mut file = sftp.create(format!("{directory}/agent")).await.ok()?;
        for chunk in data.chunks(256 * 1024) {
            // A slow line is fine, a stopped one is not.
            let sent = timeout(Duration::from_secs(60), file.write_all(chunk)).await;
            sent.ok()?.ok()?;
        }
        timeout(Duration::from_secs(60), file.close())
            .await
            .ok()?
            .ok()
    };
    let result = write.await.ok_or(InstallError::Upload);
    let _ = sftp.close().await;
    result
}

async fn administer(
    link: &Link,
    call: &str,
    mut progress: impl FnMut(InstallStep) + Send,
) -> Result<(), InstallError> {
    as_root(link, call, |line| {
        let step = line.strip_prefix("step ").and_then(InstallStep::parse);
        // The caller has already announced the check.
        if let Some(step) = step.filter(|step| *step != InstallStep::Check) {
            progress(step);
        }
    })
    .await
}

async fn as_root(
    link: &Link,
    call: &str,
    line: impl FnMut(&str) + Send,
) -> Result<(), InstallError> {
    let mut script = String::with_capacity(SCRIPT.len() + call.len());
    // A Windows checkout may have CRLF line ends.
    let _ = write!(script, "{}\n{call}", SCRIPT.replace('\r', ""));
    run(link, AS_ROOT, &script, line).await
}

/// Runs one script to its `rr-done`. Everything without our prefix, such as
/// the greeting of a login shell, is ignored.
pub(super) async fn run(
    link: &Link,
    command: &'static str,
    script: &str,
    mut line: impl FnMut(&str) + Send,
) -> Result<(), InstallError> {
    let mut channel = bounded(async {
        let channel = link
            .channel_open_session()
            .await
            .map_err(|_| Error::Channel)?;
        let command = link.master.as_ref().map_or_else(
            || command.to_owned(),
            |master| master.command(Job::Script(command)),
        );
        channel
            .exec(true, command)
            .await
            .map_err(|_| Error::Channel)?;
        channel
            .data(script.as_bytes())
            .await
            .map_err(|_| Error::Channel)?;
        channel.eof().await.map_err(|_| Error::Channel)?;
        Ok(channel)
    })
    .await
    .map_err(|_| InstallError::Interrupted)?;

    let mut output = Output::default();
    let mut exited = false;
    loop {
        let message = timeout(SILENCE, channel.wait())
            .await
            .map_err(|_| InstallError::Interrupted)?;
        match message {
            Some(ChannelMsg::Data { data }) => {
                if let Some(result) = output.feed(&data, &mut line) {
                    return result;
                }
            }
            Some(ChannelMsg::Failure) => return Err(InstallError::Failed),
            Some(ChannelMsg::ExitStatus { .. }) => exited = true,
            Some(ChannelMsg::Close) | None => break,
            _ => {}
        }
    }
    // sudo refused before the first line of the script.
    Err(if exited && !output.ready {
        InstallError::NeedsRoot
    } else {
        InstallError::Interrupted
    })
}

#[derive(Default)]
struct Output {
    pending: Vec<u8>,
    total: usize,
    ready: bool,
}

impl Output {
    fn feed(
        &mut self,
        data: &[u8],
        line: &mut impl FnMut(&str),
    ) -> Option<Result<(), InstallError>> {
        self.total += data.len();
        if self.total > OUTPUT_LIMIT {
            return Some(Err(InstallError::Failed));
        }
        self.pending.extend_from_slice(data);
        while let Some(end) = self.pending.iter().position(|c| *c == b'\n') {
            let raw: Vec<u8> = self.pending.drain(..=end).collect();
            let Some(text) = std::str::from_utf8(&raw[..end])
                .ok()
                .and_then(|text| text.trim_end().strip_prefix("rr-"))
            else {
                continue;
            };
            match text.split_once(' ') {
                None if text == "ready" => self.ready = true,
                None if text == "done" => return Some(Ok(())),
                Some(("error", code)) => return Some(Err(InstallError::parse(code))),
                _ => line(text),
            }
        }
        None
    }
}

impl Facts {
    fn read(&mut self, line: &str) {
        let (name, value) = line.split_once(' ').unwrap_or((line, ""));
        // Shown on screen, so only short plain text gets through.
        let text = || -> String {
            let printable = value.chars().filter(|c| !c.is_control());
            printable.take(64).collect()
        };
        match name {
            "system" => self.system = text(),
            "arch" => self.arch = text(),
            "root" => self.root = true,
            "systemd" => self.systemd = true,
            "free" => self.free_mib = value.parse().unwrap_or(0),
            "release" => self.release = Version::parse(value).ok().map(|v| v.to_string()),
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn release_is_pinned_to_the_client_version_and_a_known_hash() {
        let hash = "0f".repeat(32);
        let table = [("1.2.3", hash.as_str())];
        let package = Package::published(&Version::new(1, 2, 3), &table).unwrap();
        assert!(package.valid());
        assert_eq!(
            package,
            Package::Release {
                url: format!("{DOWNLOADS}/v1.2.3/rootrunner-agent-x86_64-linux"),
                sha256: hash.clone(),
            }
        );
        assert_eq!(
            Package::published(&Version::new(1, 2, 4), &table),
            Err(InstallError::NotPublished)
        );
        for (version, hash) in RELEASES {
            let version = Version::parse(version).unwrap();
            assert!(Package::release(&version).unwrap().valid());
            assert_eq!(hash.len(), 64);
        }
    }

    #[test]
    fn nothing_that_could_leave_its_quotes_reaches_the_script() {
        let hash = "a".repeat(64);
        let release = |url: &str, sha256: &str| Package::Release {
            url: url.into(),
            sha256: sha256.into(),
        };
        assert!(release("https://example.org/a%20b?c=d&e", &hash).valid());
        for url in [
            "http://example.org/agent",
            "https://example.org/a'b",
            "https://example.org/a b",
            "https://example.org/a\nb",
            "https://example.org/$(id)",
            "--output=/etc/passwd",
        ] {
            assert!(!release(url, &hash).valid(), "{url}");
        }
        for hash in ["", "a", &"A".repeat(64), &"g".repeat(64), &"a".repeat(65)] {
            assert!(!release("https://example.org/a", hash).valid());
        }
    }

    #[test]
    fn script_lines_survive_noise_and_any_packet_boundaries() {
        let text = "Welcome!\nrr-fake\u{1b}[0m no newline \nrr-ready\n\nrr-step install\r\n\nrr-error no_space\n";
        for size in [1, 3, 1000] {
            let mut output = Output::default();
            let mut lines = Vec::new();
            let mut result = None;
            for part in text.as_bytes().chunks(size) {
                result = output.feed(part, &mut |line: &str| lines.push(line.to_owned()));
                if result.is_some() {
                    break;
                }
            }
            assert_eq!(result, Some(Err(InstallError::NoSpace)));
            assert!(output.ready);
            assert_eq!(lines.last().unwrap(), "step install");
        }
        let mut output = Output::default();
        let flood = vec![b'x'; OUTPUT_LIMIT + 1];
        assert_eq!(
            output.feed(&flood, &mut |_: &str| ()),
            Some(Err(InstallError::Failed))
        );
    }

    #[test]
    fn upload_guard_output_tracks_ready_before_done_across_chunks() {
        let text = "banner line\n\nrr-ready\n\nrr-done\n";
        for size in [1, 3, 1000] {
            let mut output = Output::default();
            let mut saw_ready = false;
            let mut done = None;
            for part in text.as_bytes().chunks(size) {
                done = output.feed(part, &mut |_| ());
                if output.ready {
                    saw_ready = true;
                }
                if done.is_some() {
                    break;
                }
            }
            assert!(saw_ready);
            assert_eq!(done, Some(Ok(())));
        }
    }

    #[test]
    fn facts_name_the_first_obstacle() {
        let mut facts = Facts::default();
        for line in [
            "system Ubuntu 24.04",
            "arch x86_64",
            "systemd",
            "free 900",
            "release ",
        ] {
            facts.read(line);
        }
        assert_eq!(facts.release, None);
        assert_eq!(facts.check(), Err(InstallError::NeedsRoot));
        facts.read("root");
        facts.read("release 0.1.0");
        assert_eq!(facts.release.as_deref(), Some("0.1.0"));
        assert_eq!(facts.check(), Ok(()));
        facts.read("free 10");
        assert_eq!(facts.check(), Err(InstallError::NoSpace));
        facts.read("system Debian 13");
        assert_eq!(facts.check(), Err(InstallError::UnsupportedSystem));
    }

    #[test]
    fn accounts_keep_deleted_people_and_drop_strange_names() {
        let mut accounts = Accounts::default();
        for line in [
            "you 1000",
            "person 0 none root",
            "person 1000 editor ivan",
            "person 1001 viewer anna.k",
            "person 1002 editor",
            "person 1003 none a;b",
            "person x editor y",
        ] {
            accounts.read(line);
        }
        let seen: Vec<_> = accounts
            .list
            .iter()
            .map(|a| (a.uid, a.name.as_str(), a.access.is_some(), a.you))
            .collect();
        let expected = [
            (0, "root", false, false),
            (1000, "ivan", true, true),
            (1001, "anna.k", true, false),
            (1002, "", true, false),
        ];
        assert_eq!(seen, expected);
    }

    #[test]
    fn every_code_in_the_script_is_known_to_the_client() {
        for part in SCRIPT.split("fail ").skip(1) {
            let code: String = part
                .chars()
                .take_while(|c| c.is_ascii_lowercase() || *c == '_')
                .collect();
            if !code.is_empty() {
                assert_eq!(InstallError::parse(&code).code(), code);
            }
        }
        for part in SCRIPT.split("say step ").skip(1) {
            let code = part.lines().next().unwrap();
            assert!(InstallStep::parse(code).is_some(), "{code}");
        }
    }
}
