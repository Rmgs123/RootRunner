use std::{
    sync::{Arc, Weak},
    time::Duration,
};

use russh::{Channel, ChannelMsg, client};
use russh_sftp::client::SftpSession;
use tokio::{io::AsyncReadExt, time::timeout};

use super::{
    Error, Link, Remote, bounded,
    on_jump::{self, Job},
};
use crate::{Attempt, Operation};

type SessionChannel = Channel<client::Msg>;

// Never turn a failed probe, inaccessible location or symlink into Basic.
pub(super) const CHECK_INSTALLATION: &str = r#"if [ -d /opt ] && [ -x /opt ] && [ ! -L /opt/rootrunner ]; then
    if [ -d /opt/rootrunner ]; then printf 'rr-installed-v1\n'
    elif [ ! -e /opt/rootrunner ]; then printf 'rr-absent-v1\n'
    else exit 1; fi
else exit 1; fi"#;
const ABSENT: &[u8] = b"rr-absent-v1\n";
const INSTALLED: &[u8] = b"rr-installed-v1\n";

// Without a locale readline breaks everything typed outside ASCII. A locale the
// server has chosen itself is never replaced.
const NEEDS_UTF8: &str = r#"exec sh -c 'if [ "$(locale charmap)" = ANSI_X3.4-1968 ] && locale -a | grep -Eiqx "c\.utf-?8"; then printf rr-utf8; fi' 2>/dev/null"#;

async fn needs_utf8(link: &Link) -> bool {
    let ask = async {
        let mut channel = link.channel_open_session().await.ok()?;
        channel.exec(true, NEEDS_UTF8).await.ok()?;
        let mut answer = Vec::new();
        while let Some(message) = channel.wait().await {
            match message {
                ChannelMsg::Data { data } if answer.len() < 64 => answer.extend_from_slice(&data),
                ChannelMsg::Close => break,
                _ => {}
            }
        }
        Some(answer == b"rr-utf8")
    };
    // Only a convenience: any trouble leaves the shell as the server gives it.
    matches!(timeout(Duration::from_secs(3), ask).await, Ok(Some(true)))
}

pub(super) async fn agent_installed(link: &Link) -> Result<bool, Error> {
    let mut channel = link
        .channel_open_session()
        .await
        .map_err(|_| Error::Channel)?;
    let check = link.master.as_ref().map_or_else(
        || CHECK_INSTALLATION.to_owned(),
        |master| master.command(Job::Probe),
    );
    channel
        .exec(true, check)
        .await
        .map_err(|_| Error::Channel)?;
    let mut output = Vec::new();
    let mut success = false;
    while let Some(message) = channel.wait().await {
        match message {
            ChannelMsg::Data { data } if output.len() + data.len() <= INSTALLED.len() => {
                output.extend_from_slice(&data);
            }
            ChannelMsg::ExitStatus { exit_status: 0 } => success = true,
            ChannelMsg::Close => break,
            ChannelMsg::Success | ChannelMsg::Eof | ChannelMsg::WindowAdjusted { .. } => {}
            _ => return Err(Error::AgentUnavailable),
        }
    }
    match (success, output.as_slice()) {
        (true, ABSENT) => Ok(false),
        (true, INSTALLED) => Ok(true),
        _ => Err(Error::AgentUnavailable),
    }
}

pub(super) async fn subsystem(link: &Link, job: Job) -> Result<SessionChannel, Error> {
    let name = match job {
        Job::World => crate::agent::SUBSYSTEM,
        Job::Sftp => "sftp",
        _ => return Err(Error::Channel),
    };
    let mut channel = link
        .channel_open_session()
        .await
        .map_err(|_| Error::Channel)?;
    if let Some(master) = &link.master {
        channel.exec(true, master.command(job)).await
    } else {
        channel.request_subsystem(true, name).await
    }
    .map_err(|_| Error::Channel)?;
    accepted(&mut channel).await?;
    Ok(channel)
}

pub(super) async fn accepted(channel: &mut SessionChannel) -> Result<(), Error> {
    loop {
        match channel.wait().await {
            Some(ChannelMsg::Success) => return Ok(()),
            Some(ChannelMsg::WindowAdjusted { .. }) => {}
            _ => return Err(Error::Channel),
        }
    }
}

/// A terminal always targets its original SSH link. Closing the terminal does
/// not close the whole connection. Output may contain arbitrary non-UTF8 data.
pub struct Terminal {
    channel: SessionChannel,
    pending: Vec<u8>,
    attempt: Attempt,
    owner: Weak<Link>,
}

impl Terminal {
    pub fn attempt(&self) -> Attempt {
        self.attempt
    }

    fn check_owner(&self) -> Result<(), Error> {
        let link = self.owner.upgrade().ok_or(Error::NotReady)?;
        if link.is_closed() {
            return Err(Error::Transport);
        }
        Ok(())
    }

    pub async fn write(&self, bytes: &[u8]) -> Result<(), Error> {
        self.check_owner()?;
        bounded(async { self.channel.data(bytes).await.map_err(|_| Error::Channel) }).await
    }

    pub async fn resize(&self, columns: u16, rows: u16) -> Result<(), Error> {
        self.check_owner()?;
        if columns == 0 || rows == 0 {
            return Err(Error::Channel);
        }
        bounded(async {
            self.channel
                .window_change(columns.into(), rows.into(), 0, 0)
                .await
                .map_err(|_| Error::Channel)
        })
        .await
    }

    /// Waiting for an idle shell is normal. The caller controls cancellation.
    pub async fn read(&mut self) -> Result<Option<Vec<u8>>, Error> {
        self.check_owner()?;
        if !self.pending.is_empty() {
            return Ok(Some(std::mem::take(&mut self.pending)));
        }
        loop {
            match self.channel.wait().await {
                Some(ChannelMsg::Data { data } | ChannelMsg::ExtendedData { data, .. }) => {
                    return Ok(Some(data.to_vec()));
                }
                Some(ChannelMsg::Failure | ChannelMsg::ExitSignal { .. }) => {
                    return Err(Error::Channel);
                }
                Some(ChannelMsg::Eof | ChannelMsg::Close) | None => return Ok(None),
                _ => {}
            }
        }
    }

    pub async fn close(self) -> Result<(), Error> {
        bounded(async { self.channel.close().await.map_err(|_| Error::Channel) }).await
    }
}

impl Remote {
    /// Start a fixed receiver, never the caller's command, on the authenticated
    /// link. Both transports use the very same channel for the payload and EOF.
    #[cfg(feature = "gate")]
    pub(crate) async fn exec_channel(
        &self,
        attempt: Attempt,
    ) -> Result<(SessionChannel, bool), Error> {
        let link = self.ready(attempt, Operation::Terminal)?;
        // A short write or a broken jump can look like EOF at the destination.
        // Verify the exact byte count before running anything. The dot protects
        // trailing newlines, and stdin for the command itself is always empty.
        macro_rules! receive {
            ($run:literal) => {
                concat!(
                    r#"IFS= read -r n && cmd=$(cat && printf .) && (LC_ALL=C; test "$(( ${#cmd} - 1 ))" = "$n") || exit 255; "#,
                    $run
                )
            };
        }
        const DIRECT: &str = receive!(r#"exec /bin/sh -c "${cmd%.}" </dev/null"#);
        // OpenSSH may itself exit 255 on transport failure. Return the target's
        // status separately and require a clean exit from the SSH client.
        const JUMP: &str = receive!(r#"/bin/sh -c "${cmd%.}" </dev/null; printf '%03d' "$?" >&2"#);
        bounded(async {
            let mut channel = link
                .channel_open_session()
                .await
                .map_err(|_| Error::Channel)?;
            let script = match &link.master {
                Some(master) => master.command(Job::Script(JUMP)),
                None => DIRECT.to_owned(),
            };
            channel
                .exec(true, script)
                .await
                .map_err(|_| Error::Channel)?;
            accepted(&mut channel).await?;
            Ok((channel, link.master.is_some()))
        })
        .await
    }

    pub async fn terminal(
        &self,
        attempt: Attempt,
        columns: u16,
        rows: u16,
    ) -> Result<Terminal, Error> {
        let link = self.ready(attempt, Operation::Terminal)?;
        if columns == 0 || rows == 0 {
            return Err(Error::Channel);
        }
        bounded(async {
            let open = async {
                let mut channel = link
                    .channel_open_session()
                    .await
                    .map_err(|_| Error::Channel)?;
                channel
                    .request_pty(
                        true,
                        "xterm-256color",
                        columns.into(),
                        rows.into(),
                        0,
                        0,
                        &[],
                    )
                    .await
                    .map_err(|_| Error::Channel)?;
                accepted(&mut channel).await?;
                Ok::<_, Error>(channel)
            };
            let charset = async {
                link.master.is_none() && *link.needs_utf8.get_or_init(|| needs_utf8(link)).await
            };
            let (channel, utf8) = tokio::join!(open, charset);
            let mut channel = channel?;
            if utf8 {
                channel
                    .set_env(false, "LC_CTYPE", "C.UTF-8")
                    .await
                    .map_err(|_| Error::Channel)?;
            }
            let pending = if let Some(master) = &link.master {
                channel
                    .exec(true, master.command(Job::Shell))
                    .await
                    .map_err(|_| Error::Channel)?;
                accepted(&mut channel).await?;
                on_jump::await_pty(&mut channel).await?
            } else {
                channel
                    .request_shell(true)
                    .await
                    .map_err(|_| Error::Channel)?;
                accepted(&mut channel).await?;
                Vec::new()
            };
            Ok(Terminal {
                channel,
                pending,
                attempt,
                owner: Arc::downgrade(link),
            })
        })
        .await
    }

    /// Read one small file through the SFTP subsystem. No local or remote writes.
    pub async fn read_file(&self, attempt: Attempt, path: &str) -> Result<Vec<u8>, Error> {
        let link = self.ready(attempt, Operation::FileTransfer)?;
        if path.is_empty() || path.contains('\0') {
            return Err(Error::Sftp);
        }
        bounded(async {
            let channel = subsystem(link, Job::Sftp).await?;
            let sftp = SftpSession::new(channel.into_stream())
                .await
                .map_err(|_| Error::Sftp)?;
            let result = read_preview(&sftp, path).await;
            let _ = sftp.close().await;
            result
        })
        .await
    }
}

const PREVIEW_LIMIT: u64 = 1024 * 1024;

async fn read_preview(sftp: &SftpSession, path: &str) -> Result<Vec<u8>, Error> {
    let mut file = sftp.open(path).await.map_err(|_| Error::Sftp)?;
    let result = read_limited(&mut file).await;
    let _ = file.close().await;
    result
}

async fn read_limited(reader: impl tokio::io::AsyncRead + Unpin) -> Result<Vec<u8>, Error> {
    let mut bytes = Vec::new();
    let size = reader
        .take(PREVIEW_LIMIT + 1)
        .read_to_end(&mut bytes)
        .await
        .map_err(|_| Error::Sftp)?;
    if size as u64 > PREVIEW_LIMIT {
        return Err(Error::TooLarge);
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn preview_accepts_exact_limit_and_never_returns_a_truncated_file() {
        let bytes = vec![0xff; PREVIEW_LIMIT as usize + 1];
        let exact = &bytes[..PREVIEW_LIMIT as usize];
        assert_eq!(read_limited(exact).await.unwrap(), exact);
        assert!(matches!(
            read_limited(&bytes[..]).await,
            Err(Error::TooLarge)
        ));
    }
}
