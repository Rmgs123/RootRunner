//! The user's own channel to other people on the server. It never delays
//! terminals, files or edits.
use std::{sync::Arc, sync::Weak, time::Duration};

use russh::{ChannelStream, client};
use tokio::{
    sync::watch,
    time::{Instant, sleep, timeout, timeout_at},
};

use super::{
    Error, Link, Remote, bounded,
    shared::{Admission, join},
};
use crate::{
    Attempt, Operation,
    agent::{
        Person, Presence,
        wire::{self, Request, Response},
    },
};

/// At most this often the server hears about own movement.
const PACE: Duration = Duration::from_millis(100);
const PULSE: Duration = Duration::from_secs(2);
/// The server speaks every three seconds even when nothing happens.
const SILENCE: Duration = Duration::from_secs(12);

/// Dropping it takes the user off the server's list.
pub struct Attendance {
    stream: ChannelStream<client::Msg>,
    owner: Weak<Link>,
}

impl Remote {
    /// `mark` tells one running program from another under the same account: a
    /// new channel with the same mark replaces the lost one.
    pub async fn attend(&self, attempt: Attempt, mark: u64) -> Result<Attendance, Error> {
        let link = self.ready(attempt, Operation::ViewWorld)?;
        let Admission::Shared { session, .. } =
            bounded(join(link, self.state.client_version())).await?
        else {
            return Err(Error::AgentUnavailable);
        };
        let mut stream = session.stream;
        bounded(async {
            wire::say(&mut stream, &Request::Attend { mark })
                .await
                .map_err(|_| Error::Transport)
        })
        .await?;
        Ok(Attendance {
            stream,
            owner: Arc::downgrade(link),
        })
    }
}

impl Attendance {
    /// Tells the latest of `mine` and passes on who changed and who left. Ends
    /// with the reason, or with None after the sender of `mine` is dropped.
    pub async fn run(
        self,
        mut mine: watch::Receiver<Presence>,
        mut heard: impl FnMut(Vec<Person>, Vec<u64>) + Send,
    ) -> Option<Error> {
        let (mut input, mut output) = tokio::io::split(self.stream);
        let tell = async {
            loop {
                let about = mine.borrow_and_update().clone();
                if !about.valid() {
                    return Some(Error::World(crate::agent::Error::Invalid));
                }
                let word = Request::Here { about };
                let sent = timeout(SILENCE, wire::say(&mut output, &word));
                if !matches!(sent.await, Ok(Ok(()))) {
                    return Some(Error::Transport);
                }
                let next = Instant::now() + PULSE;
                sleep(PACE).await;
                if let Ok(Err(_)) = timeout_at(next, mine.changed()).await {
                    return None;
                }
            }
        };
        let listen = async {
            loop {
                match timeout(SILENCE, wire::hear(&mut input)).await {
                    Ok(Ok(Response::People { people, gone }))
                        if people.iter().all(Person::valid) =>
                    {
                        if !people.is_empty() || !gone.is_empty() {
                            heard(people, gone);
                        }
                    }
                    Ok(Ok(Response::Denied)) => return Error::AgentDenied,
                    Ok(Ok(Response::Refused { reason })) => return Error::World(reason.into()),
                    Ok(Ok(_)) => return Error::AgentUnavailable,
                    Ok(Err(_)) | Err(_) if self.owner.strong_count() == 0 => {
                        return Error::NotReady;
                    }
                    Ok(Err(_)) | Err(_) => return Error::Transport,
                }
            }
        };
        tokio::select! {
            reason = tell => reason,
            reason = listen => Some(reason),
        }
    }
}
