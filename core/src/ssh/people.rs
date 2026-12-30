//! The user's own channel to other people on the server. It never delays
//! terminals, files or edits.
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex, MutexGuard, PoisonError, Weak},
    time::Duration,
};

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
        Boards, MAX_SHOWS, Person, Presence, Show,
        wire::{self, Request, Response},
    },
};

/// At most this often the server hears about own movement.
const PACE: Duration = Duration::from_millis(100);
const PULSE: Duration = Duration::from_secs(2);
/// The server speaks every three seconds even when nothing happens.
const SILENCE: Duration = Duration::from_secs(12);

/// What others on the server are heard to say.
pub enum News {
    /// Who changed and who left.
    People(Vec<Person>, Vec<u64>),
    /// Somebody in the same room shows a terminal. Rows as in `Show`.
    Shown(u64, Show),
    Hidden(u64, String),
}

/// Own terminals others may look at. Outlives a lost channel: the next one
/// tells the pictures again as a whole.
pub struct Stage {
    boards: Mutex<Boards<String>>,
    changed: watch::Sender<()>,
}

impl Default for Stage {
    fn default() -> Self {
        Self {
            boards: Mutex::default(),
            changed: watch::Sender::new(()),
        }
    }
}

impl Stage {
    fn boards(&self) -> MutexGuard<'_, Boards<String>> {
        self.boards.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// False when it is refused: nonsense, or too many are shown already.
    pub fn show(&self, mut show: Show) -> bool {
        show.clean();
        if !show.valid() {
            return false;
        }
        let mut boards = self.boards();
        if boards.len() >= MAX_SHOWS && !boards.contains(&show.screen) {
            return false;
        }
        if boards.put(show.screen.clone(), show) {
            self.changed.send_replace(());
        }
        true
    }

    pub fn hide(&self, screen: &str) {
        if self.boards().remove(&screen.to_owned()) {
            self.changed.send_replace(());
        }
    }

    pub fn screens(&self) -> Vec<String> {
        self.boards().keys().cloned().collect()
    }

    fn words(&self, seen: &mut BTreeMap<String, u64>) -> Vec<Request> {
        let (shows, gone) = self.boards().news(seen, |_, _| true);
        let hide = gone.into_iter().map(|screen| Request::Hide { screen });
        let shows = shows.into_iter().flat_map(|(_, show)| show.portions());
        hide.chain(shows.map(|show| Request::Show { show }))
            .collect()
    }
}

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
    /// Tells the latest of `mine` and of `stage` and passes on what others say.
    /// Ends with the reason, or with None after the sender of `mine` is dropped.
    pub async fn run(
        self,
        mut mine: watch::Receiver<Presence>,
        stage: Arc<Stage>,
        mut heard: impl FnMut(News) + Send,
    ) -> Option<Error> {
        let (mut input, mut output) = tokio::io::split(self.stream);
        let tell = async {
            let mut shown = stage.changed.subscribe();
            let mut seen = BTreeMap::new();
            let mut spoke: Option<Instant> = None;
            loop {
                let mut words = Vec::new();
                let Ok(moved) = mine.has_changed() else {
                    return None;
                };
                if moved || spoke.is_none_or(|at| at.elapsed() >= PULSE) {
                    let about = mine.borrow_and_update().clone();
                    if !about.valid() {
                        return Some(Error::World(crate::agent::Error::Invalid));
                    }
                    words.push(Request::Here { about });
                    spoke = Some(Instant::now());
                }
                shown.borrow_and_update();
                words.extend(stage.words(&mut seen));
                for word in words {
                    let sent = timeout(SILENCE, wire::say(&mut output, &word));
                    if !matches!(sent.await, Ok(Ok(()))) {
                        return Some(Error::Transport);
                    }
                }
                sleep(PACE).await;
                let next = spoke.map_or_else(Instant::now, |at| at + PULSE);
                tokio::select! {
                    told = timeout_at(next, mine.changed()) => {
                        if let Ok(Err(_)) = told {
                            return None;
                        }
                        // The loop asks again whether there is something new.
                        mine.mark_changed();
                    }
                    _ = shown.changed() => {}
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
                            heard(News::People(people, gone));
                        }
                    }
                    Ok(Ok(Response::Shown { by, show })) if show.valid() => {
                        heard(News::Shown(by, show));
                    }
                    Ok(Ok(Response::Hidden { by, screen })) => heard(News::Hidden(by, screen)),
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
