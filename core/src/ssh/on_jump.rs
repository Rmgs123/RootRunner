//! One OpenSSH master on the last trusted jump. Only the master can log in.
//! Other channels must reuse its socket, never authenticate independently.
use russh::{Channel, ChannelMsg, client, keys::ssh_key::Fingerprint};
use tokio::task::JoinHandle;

use super::{Error, channels::CHECK_INSTALLATION, profile::Endpoint, route::Alive};

type Session = Channel<client::Msg>;
const DIRECTORY: &str = "/tmp/rr-";
const READY: &[u8] = b"\nrr-target-v1\n";
const DENIED: &[u8] = b"rr-pin-denied";
const SHOWN: &str = "rr-key ";
// The order decides which of several host keys a server presents. It matches
// the order of a direct connection.
const HOST_KEYS: &str = "ssh-ed25519,ecdsa-sha2-nistp256,ecdsa-sha2-nistp384,ecdsa-sha2-nistp521,rsa-sha2-512,rsa-sha2-256";
const PTY_READY: &[u8] = b"\x1err-pty-v1\x1f";

// These fields enter OpenSSH option parsing as well as a POSIX shell. In
// particular, reject percent/environment expansion and leading option flags.
pub(super) fn valid_destination(host: &str, user: &str, path: &str) -> bool {
    let word = |s: &str| {
        !s.is_empty()
            && !s.starts_with('-')
            && s.bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))
    };
    host.len() <= 253
        && (word(host) || host.parse::<std::net::Ipv6Addr>().is_ok())
        && user.len() <= 128
        && word(user)
        && path.len() <= 4096
        && path.strip_prefix('/').is_some_and(|tail| {
            tail.split('/')
                .all(|part| word(part) && !matches!(part, "." | ".."))
        })
}

fn literal(text: &str) -> String {
    format!("'{}'", text.replace('\'', "'\\''"))
}

// KnownHostsCommand is run by ssh, with %I, %f and %K supplied as distinct
// argv entries. No host-provided data is interpreted as shell source. Return
// the offered key only if its fingerprint matches the desktop pin.
fn start_command(node: &Endpoint, path: &str) -> Result<String, Error> {
    if !valid_destination(&node.host, &node.user, path) {
        return Err(Error::Profile);
    }
    let pin = node.pin.ok_or(Error::UnknownHostKey)?;
    let check = literal(&format!(
        r#"KnownHostsCommand=/bin/sh -c 'if [ "$1" = HOSTNAME ]; then if [ "$2" = "$3" ]; then echo "rr-peer $4 $5"; else echo rr-pin-denied >&2; exit 1; fi; fi' rr %I %f {pin} %t %K"#
    ));
    // The target's read keeps the master tied to this channel's stdin. Dropping
    // the outer transport closes stdin. There is no background ControlPersist.
    Ok(format!(
        r#"umask 077
d=$(/usr/bin/mktemp -d /tmp/rr-XXXXXXXXXXXX) || exit 1
trap '/usr/bin/rmdir "$d" 2>/dev/null || :' EXIT
printf '%s\n' "$d"
/usr/bin/ssh -F /dev/null -a -x -T -M -S "$d/s" \
 -o ControlPersist=no -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 \
 -o BatchMode=yes -o PreferredAuthentications=publickey -o IdentityAgent=none -o IdentitiesOnly=yes \
 -o IdentityFile={path} -o PubkeyAcceptedAlgorithms={HOST_KEYS} \
 -o HostKeyAlgorithms={HOST_KEYS} -o HostKeyAlias=rr-peer -o FingerprintHash=sha256 \
 -o StrictHostKeyChecking=yes -o CheckHostIP=no -o UpdateHostKeys=no -o VerifyHostKeyDNS=no \
 -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null -o {check} \
 -l {user} -p {port} -- {host} 'echo rr-target-v1; IFS= read -r rr || :'"#,
        user = node.user,
        port = node.port,
        host = node.host
    ))
}

// The key exchange ends in the check, before OpenSSH would authenticate.
fn show_key_command(node: &Endpoint) -> Result<String, Error> {
    if !valid_destination(&node.host, &node.user, "/unused") {
        return Err(Error::Profile);
    }
    let show = literal(&format!(
        r#"KnownHostsCommand=/bin/sh -c 'if [ "$1" = HOSTNAME ]; then echo "{SHOWN}$2 $3" >&2; fi; exit 1' rr %I %t %f"#
    ));
    Ok(format!(
        r#"exec /usr/bin/ssh -F /dev/null -a -x -T -n \
 -o ConnectTimeout=8 -o BatchMode=yes -o PreferredAuthentications=none -o PubkeyAuthentication=no \
 -o IdentityAgent=none -o IdentitiesOnly=yes -o IdentityFile=none \
 -o HostKeyAlgorithms={HOST_KEYS} -o HostKeyAlias=rr-peer -o FingerprintHash=sha256 \
 -o StrictHostKeyChecking=yes -o CheckHostIP=no -o UpdateHostKeys=no -o VerifyHostKeyDNS=no \
 -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null -o {show} \
 -l {user} -p {port} -- {host} exit"#,
        user = node.user,
        port = node.port,
        host = node.host
    ))
}

/// Asks the last trusted jump which key the destination presents to it.
pub(super) async fn presented_key(
    mut channel: Session,
    node: &Endpoint,
) -> Result<(String, Fingerprint), Error> {
    channel
        .exec(true, show_key_command(node)?)
        .await
        .map_err(|_| Error::DestinationLogin)?;
    super::channels::accepted(&mut channel)
        .await
        .map_err(|_| Error::DestinationLogin)?;
    let mut diagnostic = Vec::new();
    while let Some(message) = channel.wait().await {
        if let ChannelMsg::ExtendedData { data, .. } = message {
            if diagnostic.len() + data.len() > 4096 {
                break;
            }
            diagnostic.extend_from_slice(&data);
        }
    }
    parse_shown_key(&diagnostic).ok_or(Error::DestinationLogin)
}

fn parse_shown_key(output: &[u8]) -> Option<(String, Fingerprint)> {
    let line = std::str::from_utf8(output)
        .ok()?
        .lines()
        .find_map(|line| line.strip_prefix(SHOWN))?;
    let (algorithm, found) = line.trim_end().split_once(' ')?;
    if algorithm != "ssh-rsa" && !HOST_KEYS.split(',').any(|name| name == algorithm) {
        return None;
    }
    match found.parse() {
        Ok(found @ Fingerprint::Sha256(_)) => Some((algorithm.to_owned(), found)),
        _ => None,
    }
}

pub(super) struct Master {
    directory: String,
    monitor: JoinHandle<()>,
}

impl Drop for Master {
    fn drop(&mut self) {
        self.monitor.abort();
    }
}

pub(super) enum Job {
    Probe,
    /// A constant command that reads its script from standard input.
    Script(&'static str),
    Shell,
    Sftp,
    World,
}

impl Master {
    pub(super) async fn start(
        mut channel: Session,
        node: &Endpoint,
        path: &str,
        alive: Alive,
    ) -> Result<Self, Error> {
        channel
            .exec(true, start_command(node, path)?)
            .await
            .map_err(|_| Error::DestinationLogin)?;
        super::channels::accepted(&mut channel)
            .await
            .map_err(|_| Error::DestinationLogin)?;
        let mut output = Vec::new();
        let mut diagnostic = Vec::new();
        let directory = loop {
            match channel.wait().await {
                Some(ChannelMsg::Data { data }) if output.len() + data.len() <= 128 => {
                    output.extend_from_slice(&data);
                    if let Some(prefix) = output.strip_suffix(READY) {
                        break parse_directory(prefix)?;
                    }
                }
                Some(ChannelMsg::ExtendedData { data, .. })
                    if diagnostic.len() + data.len() <= 4096 =>
                {
                    diagnostic.extend_from_slice(&data);
                    if diagnostic.windows(DENIED.len()).any(|part| part == DENIED) {
                        return Err(Error::ChangedHostKey);
                    }
                }
                Some(ChannelMsg::WindowAdjusted { .. }) => {}
                _ => return Err(Error::DestinationLogin),
            }
        };
        let monitor = tokio::spawn(async move {
            let _alive = alive;
            while let Some(ChannelMsg::WindowAdjusted { .. } | ChannelMsg::ExtendedData { .. }) =
                channel.wait().await
            {}
        });
        Ok(Self { directory, monitor })
    }

    pub(super) fn is_closed(&self) -> bool {
        self.monitor.is_finished()
    }

    pub(super) fn command(&self, job: Job) -> String {
        // A missing control socket must fail closed. Even if OpenSSH tries to
        // create a fresh connection, its only transport is /bin/false.
        let operation = match job {
            Job::Probe => format!("-T rr.invalid {}", literal(CHECK_INSTALLATION)),
            Job::Script(command) => format!("-T rr.invalid {}", literal(command)),
            Job::World => format!("-T -s rr.invalid {}", crate::agent::SUBSYSTEM),
            Job::Sftp => "-T -s rr.invalid sftp".into(),
            Job::Shell => format!(
                "-tt rr.invalid {}",
                literal(
                    r#"test -t 0 && test -t 1 && printf '\036rr-pty-v1\037' && exec "$SHELL" -l"#
                )
            ),
        };
        format!(
            "exec /usr/bin/ssh -F /dev/null -a -x -e none -S {}/s -o ControlMaster=no \
            -o ProxyCommand=/bin/false -o BatchMode=yes -o IdentityAgent=none \
            -o StrictHostKeyChecking=yes {operation}",
            self.directory
        )
    }
}

// Only a single mktemp token may come back from the jump. Never interpolate
// arbitrary remote output (even a quoted path) into another exec request.
fn parse_directory(bytes: &[u8]) -> Result<String, Error> {
    let token = bytes
        .strip_prefix(DIRECTORY.as_bytes())
        .ok_or(Error::DestinationLogin)?;
    if token.len() != 12 || !token.iter().all(u8::is_ascii_alphanumeric) {
        return Err(Error::DestinationLogin);
    }
    Ok(format!(
        "{DIRECTORY}{}",
        std::str::from_utf8(token).map_err(|_| Error::DestinationLogin)?
    ))
}

/// SSH exec success on the jump alone does not confirm a PTY at the target.
/// Preserve prompt bytes that arrive in the same packet as the ready marker.
pub(super) async fn await_pty(channel: &mut Session) -> Result<Vec<u8>, Error> {
    let mut matched = 0;
    loop {
        match channel.wait().await {
            Some(ChannelMsg::Data { data }) => {
                let n = data.len().min(PTY_READY.len() - matched);
                if data[..n] != PTY_READY[matched..matched + n] {
                    return Err(Error::Channel);
                }
                matched += n;
                if matched == PTY_READY.len() {
                    return Ok(data[n..].to_vec());
                }
            }
            Some(ChannelMsg::WindowAdjusted { .. }) => {}
            _ => return Err(Error::Channel),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shown_key_is_parsed_strictly() {
        let print = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
        let output = format!("banner\r\nrr-key ssh-rsa {print}\r\nHost key verification failed.\n");
        let (algorithm, found) = parse_shown_key(output.as_bytes()).unwrap();
        assert_eq!(
            (algorithm.as_str(), found.to_string().as_str()),
            ("ssh-rsa", print)
        );
        for bad in [
            "Connection refused".to_owned(),
            format!("rr-key other {print}"),
            "rr-key ssh-ed25519 SHA256:short".to_owned(),
            format!("rr-key ssh-ed25519 {print} extra"),
        ] {
            assert!(parse_shown_key(bad.as_bytes()).is_none(), "{bad}");
        }
    }

    #[test]
    fn jump_reply_is_exactly_one_private_directory_token() {
        let valid = "/tmp/rr-aB0123456789";
        assert_eq!(parse_directory(valid.as_bytes()).unwrap(), valid);
        for invalid in [
            b"/tmp/rr-aB012345678".as_slice(),
            b"/tmp/rr-aB0123456789\n",
            b"/tmp/rr-aB01234567/s",
            b"/var/rr-aB0123456789",
            b"/tmp/rr-\xffB0123456789",
            b"banner\n/tmp/rr-aB0123456789",
        ] {
            assert_eq!(parse_directory(invalid), Err(Error::DestinationLogin));
        }
    }
}
