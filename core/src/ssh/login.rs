//! Authentication of one already verified host. Nothing here runs before the
//! host key of that node has matched the saved fingerprint.
use std::{collections::BTreeMap, fmt, io::Read, path::Path, sync::Arc};

use russh::{
    MethodKind, MethodSet,
    client::{self, AuthResult, KeyboardInteractiveAuthResponse as Reply},
    keys::{self, Algorithm, HashAlg, PrivateKey, PrivateKeyWithHashAlg, ssh_key},
};
use zeroize::Zeroizing;

use super::{
    Error, SecretKind,
    profile::{Endpoint, Identity},
};

/// Passwords and key passphrases of one attempt, by hop: 0 is the destination,
/// 1..=4 are the jumps from the desktop. Erased from memory on drop.
#[derive(Clone, Default)]
pub struct Secrets(BTreeMap<usize, Zeroizing<String>>);

impl Secrets {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn insert(&mut self, hop: usize, value: String) {
        self.0.insert(hop, Zeroizing::new(value));
    }

    pub fn get(&self, hop: usize) -> Option<&str> {
        self.0.get(&hop).map(|value| value.as_str())
    }
}

impl fmt::Debug for Secrets {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_set().entries(self.0.keys()).finish()
    }
}

pub(super) async fn authenticate<H: client::Handler>(
    link: &mut client::Handle<H>,
    node: &Endpoint,
    hop: usize,
    secrets: &Secrets,
) -> Result<(), Error> {
    let secret = secrets.get(hop);
    match &node.identity {
        Identity::Local(path) => {
            let path = path.clone();
            let phrase = secret.map(|text| Zeroizing::new(text.to_owned()));
            let key = tokio::task::spawn_blocking(move || {
                load_key(&path, phrase.as_ref().map(|text| text.as_str()))
            })
            .await
            .map_err(|_| Error::Identity)?;
            let key = match key? {
                Loaded::Key(key) => *key,
                Loaded::Locked => {
                    return Err(Error::SecretRequired {
                        hop,
                        kind: SecretKind::Passphrase,
                    });
                }
            };
            with_key(link, &node.user, key).await
        }
        Identity::Password => {
            let secret = secret.ok_or(Error::SecretRequired {
                hop,
                kind: SecretKind::Password,
            })?;
            with_password(link, &node.user, secret).await
        }
        Identity::OnJump(_) => Err(Error::Profile),
    }
}

async fn with_key<H: client::Handler>(
    link: &mut client::Handle<H>,
    user: &str,
    key: PrivateKey,
) -> Result<(), Error> {
    let hash = if key.algorithm().is_rsa() {
        match link
            .best_supported_rsa_hash()
            .await
            .map_err(|_| Error::Transport)?
        {
            Some(Some(hash)) => Some(hash),
            // The server accepts RSA only with SHA-1 signatures.
            Some(None) => return Err(Error::UnsupportedLogin),
            None => Some(HashAlg::Sha256),
        }
    } else {
        None
    };
    let result = link
        .authenticate_publickey(user, PrivateKeyWithHashAlg::new(Arc::new(key), hash))
        .await
        .map_err(|_| Error::Transport)?;
    match result {
        AuthResult::Success => Ok(()),
        AuthResult::Failure {
            partial_success, ..
        } => Err(refused(link, partial_success)),
    }
}

fn refused<H: client::Handler>(link: &client::Handle<H>, partial: bool) -> Error {
    if partial {
        Error::UnsupportedLogin
    } else if link.is_closed() {
        Error::Transport
    } else {
        Error::Authentication
    }
}

async fn with_password<H: client::Handler>(
    link: &mut client::Handle<H>,
    user: &str,
    secret: &str,
) -> Result<(), Error> {
    // Ask which methods exist first, so that a password is sent exactly once.
    let offered: MethodSet = match link
        .authenticate_none(user)
        .await
        .map_err(|_| Error::Transport)?
    {
        AuthResult::Success => return Ok(()),
        AuthResult::Failure {
            remaining_methods, ..
        } => remaining_methods,
    };
    if offered.contains(&MethodKind::Password) {
        let result = link
            .authenticate_password(user, secret)
            .await
            .map_err(|_| Error::Transport)?;
        return match result {
            AuthResult::Success => Ok(()),
            AuthResult::Failure {
                partial_success, ..
            } => Err(refused(link, partial_success)),
        };
    }
    if offered.contains(&MethodKind::KeyboardInteractive) {
        return answer_prompt(link, user, secret).await;
    }
    Err(if link.is_closed() {
        Error::Transport
    } else {
        Error::UnsupportedLogin
    })
}

/// Exactly one password question gets an answer. Empty rounds are normal for
/// PAM. Any other question means a second factor.
async fn answer_prompt<H: client::Handler>(
    link: &mut client::Handle<H>,
    user: &str,
    secret: &str,
) -> Result<(), Error> {
    const ROUNDS: usize = 8;
    let mut answered = false;
    let mut reply = link
        .authenticate_keyboard_interactive_start(user, None)
        .await
        .map_err(|_| Error::Transport)?;
    for _ in 0..ROUNDS {
        let answers = match reply {
            Reply::Success => return Ok(()),
            Reply::Failure {
                partial_success, ..
            } => return Err(refused(link, partial_success || !answered)),
            Reply::InfoRequest { prompts, .. } => match prompts.as_slice() {
                [] => Vec::new(),
                [one] if !answered && !one.echo && asks_password(&one.prompt) => {
                    answered = true;
                    vec![secret.to_owned()]
                }
                _ => return Err(Error::UnsupportedLogin),
            },
        };
        reply = link
            .authenticate_keyboard_interactive_respond(answers)
            .await
            .map_err(|_| Error::Transport)?;
    }
    Err(Error::UnsupportedLogin)
}

fn asks_password(prompt: &str) -> bool {
    let prompt = prompt.to_lowercase();
    ["password", "passwort", "пароль"]
        .iter()
        .any(|word| prompt.contains(word))
        && ![
            "one-time", "one time", "otp", "code", "token", "new ", "код",
        ]
        .iter()
        .any(|word| prompt.contains(word))
}

enum Loaded {
    Key(Box<PrivateKey>),
    Locked,
}

fn load_key(path: &Path, phrase: Option<&str>) -> Result<Loaded, Error> {
    const MAX_KEY: u64 = 64 * 1024;
    let mut text = Zeroizing::new(String::new());
    let size = std::fs::File::open(path)
        .map_err(|_| Error::Identity)?
        .take(MAX_KEY + 1)
        .read_to_string(&mut text)
        .map_err(|_| Error::Identity)?;
    if size as u64 > MAX_KEY {
        return Err(Error::Identity);
    }
    decode_key(&text, phrase)
}

fn decode_key(text: &str, phrase: Option<&str>) -> Result<Loaded, Error> {
    // Old PEM files hide the encryption in a header that the decoder ignores
    // for everything except RSA with AES-128.
    let legacy = text.lines().any(|line| line.starts_with("DEK-Info:"));
    if legacy
        && !(text.contains("-----BEGIN RSA PRIVATE KEY-----")
            && text.contains("DEK-Info: AES-128-CBC,"))
    {
        return Err(Error::UnsupportedKey);
    }
    if text.contains("-----BEGIN DSA PRIVATE KEY-----") {
        return Err(Error::UnsupportedKey);
    }
    let putty = text.trim_start().strip_prefix("PuTTY-User-Key-File-");
    if putty.is_some_and(|rest| !rest.starts_with(['2', '3'])) {
        return Err(Error::UnsupportedKey);
    }
    let locked = legacy
        || putty.is_some_and(|rest| {
            rest.lines()
                .filter_map(|line| line.strip_prefix("Encryption: "))
                .any(|mode| mode != "none")
        })
        || text.contains("-----BEGIN ENCRYPTED PRIVATE KEY-----");
    let key = if locked && phrase.is_none() {
        return Ok(Loaded::Locked);
    } else if locked {
        keys::decode_secret_key(text, phrase)
    } else {
        // A phrase saved for a key that no longer needs it is not an error.
        match keys::decode_secret_key(text, None) {
            Err(error) if is_locked(&error) => {
                if phrase.is_none() {
                    return Ok(Loaded::Locked);
                }
                keys::decode_secret_key(text, phrase)
            }
            other => other,
        }
    };
    let key = key.map_err(|error| match error {
        keys::Error::UnsupportedKeyType { .. }
        | keys::Error::UnknownAlgorithm(_)
        | keys::Error::SshKey(
            ssh_key::Error::AlgorithmUnknown | ssh_key::Error::AlgorithmUnsupported { .. },
        ) => Error::UnsupportedKey,
        _ => Error::Identity,
    })?;
    match key.algorithm() {
        Algorithm::Ed25519 | Algorithm::Ecdsa { .. } | Algorithm::Rsa { .. } => {
            Ok(Loaded::Key(Box::new(key)))
        }
        _ => Err(Error::UnsupportedKey),
    }
}

fn is_locked(error: &keys::Error) -> bool {
    matches!(
        error,
        keys::Error::KeyIsEncrypted | keys::Error::SshKey(ssh_key::Error::Encrypted)
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_plain_password_question_is_answered() {
        for yes in ["Password: ", "(user@host) Password:", "Пароль: "] {
            assert!(asks_password(yes), "{yes}");
        }
        for no in [
            "Verification code: ",
            "One-time password (OATH): ",
            "Password & verification code: ",
            "New password: ",
            "Login: ",
            "",
        ] {
            assert!(!asks_password(no), "{no}");
        }
    }

    #[test]
    fn secrets_are_not_printed() {
        let mut secrets = Secrets::new();
        secrets.insert(2, "hunter2".into());
        assert_eq!(secrets.get(2), Some("hunter2"));
        assert_eq!(secrets.get(0), None);
        assert_eq!(format!("{secrets:?}"), "{2}");
    }
}
