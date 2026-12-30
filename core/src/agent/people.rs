//! Who is on this server now. Everything here lives in memory: a restart of the
//! agent or a lost connection forgets it, and nothing reaches the database.
use std::{
    collections::BTreeMap,
    io,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::Duration,
};

use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    sync::watch,
    time::{Instant, sleep, timeout, timeout_at},
};

use super::{
    Boards, Grant, MAX_SHOWS, Show, monitor, projects,
    shows::MAX_SHOWS_TOTAL,
    wire::{self, Refusal, Request, Response},
};

/// People of one server, all accounts together.
pub(crate) const MAX_PEOPLE: usize = 128;
/// At most this often one channel hears about movement.
const PACE: Duration = Duration::from_millis(80);
/// The same for shown terminals. A lone change goes out at once.
const SHOW_PACE: Duration = Duration::from_millis(150);
/// Something is sent at least this often, so that the client notices a dead line.
const PULSE: Duration = Duration::from_secs(3);
/// Without news a person is shown as faded and then disappears.
const QUIET: Duration = Duration::from_secs(6);
const GONE: Duration = Duration::from_secs(20);

/// What a client says about its user. The account is never part of it: the
/// server knows it from the socket.
#[derive(Clone, Debug, Default, Deserialize, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Presence {
    /// Chosen by the person, may be empty.
    pub name: String,
    /// Number of the jacket colour.
    pub tint: u8,
    /// `lobby`, `server`, `project:NAME`, or empty outside of this building.
    pub place: String,
    /// Works in a terminal. Never says in which one or what is typed.
    pub terminal: bool,
    pub stance: Option<Stance>,
}

/// Where the figure is. Relative to the room, only for others in that room.
#[derive(Clone, Debug, Default, Deserialize, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Stance {
    pub at_mm: [i32; 3],
    /// Body, then where the person looks: turn and tilt. Tenths of a degree.
    pub yaw: i16,
    pub look: [i16; 2],
    pub low: bool,
    pub typing: bool,
    /// Number of the seat in this room, already while the person walks up to it.
    pub seat: Option<u16>,
    pub sat: bool,
    /// The gesture that is going on, or empty. The counter grows with each one.
    pub act: String,
    pub acts: u32,
    /// `CHARACTER/SKIN`, or empty for the neutral figure. Only a name: every
    /// computer shows its own copy of the model.
    pub model: String,
    /// The expression on the face, or empty.
    pub mood: String,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Person {
    /// One per channel: two people may share an account.
    pub id: u64,
    pub account: String,
    pub you: bool,
    /// No news for some seconds.
    pub quiet: bool,
    pub about: Presence,
}

/// Direction marks and invisible characters could disguise one name as another.
pub(super) fn invisible(c: char) -> bool {
    matches!(c, '\u{ad}' | '\u{61c}' | '\u{180e}' | '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}'
        | '\u{2060}'..='\u{206f}' | '\u{feff}' | '\u{fff9}'..='\u{fffb}' | '\u{e0000}'..='\u{e007f}')
}

impl Presence {
    pub fn valid(&self) -> bool {
        let name = self.name.chars().count() <= 32
            && self.name.trim() == self.name
            && !self.name.chars().any(|c| c.is_control() || invisible(c));
        let place = match self.place.strip_prefix("project:") {
            Some(project) => projects::token(project),
            None => matches!(self.place.as_str(), "" | "lobby" | "server"),
        };
        name && place && self.stance.as_ref().is_none_or(Stance::valid)
    }
}

impl Stance {
    fn valid(&self) -> bool {
        self.at_mm.iter().all(|v| v.unsigned_abs() <= 1_000_000)
            && [self.yaw, self.look[0], self.look[1]]
                .iter()
                .all(|v| v.unsigned_abs() <= 1800)
            && word(&self.act)
            && word(&self.mood)
            && (self.model.is_empty() || model(&self.model))
    }
}

/// Name of a gesture or of an expression, or empty.
fn word(value: &str) -> bool {
    value.len() <= 16 && value.bytes().all(|c| c.is_ascii_lowercase())
}

/// Two plain folder names. A reader looks them up among its own models, so
/// nothing here may leave that folder.
fn model(value: &str) -> bool {
    let plain = |part: &str| {
        (1..=48).contains(&part.len())
            && part
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_')
    };
    value
        .split_once('/')
        .is_some_and(|(who, skin)| plain(who) && plain(skin))
}

#[cfg(any(feature = "ssh", test))]
impl Person {
    pub(crate) fn valid(&self) -> bool {
        projects::label(&self.account, 64) && self.about.valid()
    }
}

struct Guest {
    uid: u32,
    mark: u64,
    account: String,
    heard: Instant,
    /// Absent until the first word.
    about: Option<Presence>,
}

#[derive(Default)]
struct Table {
    last: u64,
    guests: BTreeMap<u64, Guest>,
    /// By guest and monitor.
    shows: Boards<(u64, String)>,
}

impl Table {
    fn leave(&mut self, id: u64) {
        self.guests.remove(&id);
        let own: Vec<_> = self
            .shows
            .keys()
            .filter(|key| key.0 == id)
            .cloned()
            .collect();
        for key in own {
            self.shows.remove(&key);
        }
    }
}

type Accounts = Arc<dyn Fn(u32) -> Option<String> + Send + Sync>;

#[derive(Clone)]
pub(super) struct People {
    table: Arc<Mutex<Table>>,
    changed: watch::Sender<()>,
    /// Shown terminals change often and concern only those who look at them.
    shown: watch::Sender<()>,
    accounts: Accounts,
}

impl People {
    pub(super) fn new(accounts: Accounts) -> Self {
        Self {
            table: Arc::default(),
            changed: watch::channel(()).0,
            shown: watch::channel(()).0,
            accounts,
        }
    }

    fn table(&self) -> MutexGuard<'_, Table> {
        self.table.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn enter(&self, uid: u32, mark: u64) -> Option<Seat> {
        let account = (self.accounts)(uid)
            .filter(|name| projects::label(name, 64))
            .unwrap_or_else(|| format!("uid {uid}"));
        let mut table = self.table();
        // The same program came back before its old line was given up.
        let old =
            |(id, guest): (&u64, &Guest)| (guest.uid == uid && guest.mark == mark).then_some(*id);
        if let Some(id) = table.guests.iter().find_map(old) {
            table.leave(id);
        }
        if table.guests.len() >= MAX_PEOPLE {
            return None;
        }
        table.last += 1;
        let id = table.last;
        let guest = Guest {
            uid,
            mark,
            account,
            heard: Instant::now(),
            about: None,
        };
        table.guests.insert(id, guest);
        drop(table);
        self.changed.send_replace(());
        Some(Seat {
            people: self.clone(),
            id,
        })
    }

    /// Runs one channel until either side ends it.
    pub(super) async fn attend(
        &self,
        stream: impl AsyncRead + AsyncWrite + Unpin,
        grant: &Grant,
        mark: u64,
    ) -> io::Result<()> {
        let (mut input, mut output) = tokio::io::split(stream);
        let Some(seat) = self.enter(grant.uid, mark) else {
            let reason = Refusal::Full;
            return wire::reply(&mut output, &Response::Refused { reason }).await;
        };
        let listen = async {
            loop {
                let request = timeout(GONE, wire::read_word(&mut input))
                    .await
                    .map_err(|_| io::ErrorKind::TimedOut)??;
                match request {
                    Request::Here { about } if about.valid() => seat.say(about),
                    Request::Show { show } if show.valid() => seat.show(show),
                    Request::Hide { screen } if monitor(&screen) => seat.hide(screen),
                    _ => return Err(io::ErrorKind::InvalidData.into()),
                }
            }
        };
        let tell = async {
            let mut changed = self.changed.subscribe();
            let mut revoked = grant.revoked.subscribe();
            let mut told = BTreeMap::new();
            let mut sent: Option<Instant> = None;
            let mut shown = self.shown.subscribe();
            let mut seen = BTreeMap::new();
            let mut painted: Option<Instant> = None;
            loop {
                if !grant.active() {
                    return wire::reply(&mut output, &Response::Denied).await;
                }
                changed.borrow_and_update();
                // Replaced by a newer channel of the same program.
                let Some((people, gone)) = seat.news(&mut told) else {
                    return Ok(());
                };
                let due = sent.is_none_or(|at| at.elapsed() >= PULSE);
                if due || !people.is_empty() || !gone.is_empty() {
                    // A slow line gets fewer and always the latest positions.
                    wire::reply(&mut output, &Response::People { people, gone }).await?;
                    sent = Some(Instant::now());
                    sleep(PACE).await;
                }
                // A look after every wake: whoever changed rooms sees other pictures.
                let rest =
                    painted.map_or(Duration::ZERO, |at| SHOW_PACE.saturating_sub(at.elapsed()));
                if rest.is_zero() {
                    shown.borrow_and_update();
                    let (shows, gone) = seat.pictures(&mut seen);
                    if !shows.is_empty() || !gone.is_empty() {
                        for (by, screen) in gone {
                            wire::reply(&mut output, &Response::Hidden { by, screen }).await?;
                        }
                        for ((by, _), show) in shows {
                            wire::reply(&mut output, &Response::Shown { by, show }).await?;
                        }
                        painted = Some(Instant::now());
                    }
                }
                // Silence of others is not an event, so look once a second, or
                // as soon as the next picture may go out.
                let pause =
                    painted.map_or(Duration::ZERO, |at| SHOW_PACE.saturating_sub(at.elapsed()));
                let (next, open) = match pause {
                    Duration::ZERO => (Duration::from_secs(1), true),
                    pause => (pause, false),
                };
                let next = Instant::now() + next;
                tokio::select! {
                    _ = timeout_at(next, changed.changed()) => {}
                    _ = shown.changed(), if open => {}
                    _ = revoked.changed() => {}
                }
            }
        };
        tokio::select! {
            ended = listen => ended,
            ended = tell => ended,
        }
    }
}

type Pictures = (Vec<((u64, String), Show)>, Vec<(u64, String)>);

/// Leaves the table together with its channel.
struct Seat {
    people: People,
    id: u64,
}

impl Seat {
    fn say(&self, about: Presence) {
        let mut table = self.people.table();
        let Some(guest) = table.guests.get_mut(&self.id) else {
            return;
        };
        let back = guest.heard.elapsed() >= QUIET;
        guest.heard = Instant::now();
        // A pulse repeats the same words and wakes nobody.
        if back || guest.about.as_ref() != Some(&about) {
            guest.about = Some(about);
            drop(table);
            self.people.changed.send_replace(());
        }
    }

    fn show(&self, show: Show) {
        let mut table = self.people.table();
        let key = (self.id, show.screen.clone());
        let own = table.shows.keys().filter(|key| key.0 == self.id).count();
        // The owner's program knows both limits, so this is only a guard.
        let room = own < MAX_SHOWS && table.shows.len() < MAX_SHOWS_TOTAL;
        if table.guests.contains_key(&self.id)
            && (room || table.shows.contains(&key))
            && table.shows.put(key, show)
        {
            drop(table);
            self.people.shown.send_replace(());
        }
    }

    fn hide(&self, screen: String) {
        if self.people.table().shows.remove(&(self.id, screen)) {
            self.people.shown.send_replace(());
        }
    }

    /// Pictures from the same room this channel has not painted yet.
    fn pictures(&self, seen: &mut BTreeMap<(u64, String), u64>) -> Pictures {
        let table = self.people.table();
        let own = table.guests.get(&self.id);
        let here = own
            .and_then(|guest| guest.about.as_ref())
            .map_or("", |about| &about.place);
        table.shows.news(seen, |(by, _), show| {
            *by != self.id && !here.is_empty() && show.place == here
        })
    }

    /// What this channel has not heard yet. None when it was replaced.
    fn news(&self, told: &mut BTreeMap<u64, Person>) -> Option<(Vec<Person>, Vec<u64>)> {
        let table = self.people.table();
        let own = table.guests.get(&self.id)?;
        let here = own.about.as_ref().map_or("", |about| &about.place);
        let mut people = Vec::new();
        for (&id, guest) in &table.guests {
            let Some(about) = &guest.about else { continue };
            let mut about = about.clone();
            if id == self.id || here.is_empty() || about.place != here {
                about.stance = None;
            }
            let person = Person {
                id,
                account: guest.account.clone(),
                you: id == self.id,
                quiet: guest.heard.elapsed() >= QUIET,
                about,
            };
            if told.get(&id) != Some(&person) {
                told.insert(id, person.clone());
                people.push(person);
            }
        }
        let mut gone = Vec::new();
        told.retain(|id, _| {
            let stays = table.guests.contains_key(id);
            if !stays {
                gone.push(*id);
            }
            stays
        });
        Some((people, gone))
    }
}

impl Drop for Seat {
    fn drop(&mut self) {
        self.people.table().leave(self.id);
        self.people.changed.send_replace(());
        self.people.shown.send_replace(());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        Version,
        agent::{Access, Agent, Run, Service},
    };
    use tokio::io::DuplexStream;

    struct Line(DuplexStream);

    impl Line {
        async fn say(&mut self, about: Presence) {
            wire::say(&mut self.0, &Request::Here { about })
                .await
                .unwrap();
        }

        /// Skips pulses.
        async fn hear(&mut self) -> (Vec<Person>, Vec<u64>) {
            loop {
                match wire::hear(&mut self.0).await.unwrap() {
                    Response::People { people, gone } if people.is_empty() && gone.is_empty() => {}
                    Response::People { people, gone } => return (people, gone),
                    other => panic!("unexpected {other:?}"),
                }
            }
        }
    }

    fn building() -> (tempfile::TempDir, Service) {
        let dir = tempfile::tempdir().unwrap();
        let agent = Agent::create(&dir.path().join("shared.db"), Version::new(1, 2, 3)).unwrap();
        let service =
            Service::new(agent).with_accounts(|uid| (uid == 1001).then(|| "anna".to_owned()));
        (dir, service)
    }

    async fn come(service: &Service, grant: &Grant, mark: u64) -> Line {
        let (mut client, server) = tokio::io::duplex(64 * 1024);
        let (service, grant) = (service.clone(), grant.clone());
        tokio::spawn(async move {
            let _ = service.serve_with_grant(server, Some(grant)).await;
        });
        let hello = Request::Hello {
            release: "1.2.3".into(),
        };
        wire::exchange(&mut client, &hello).await.unwrap();
        wire::say(&mut client, &Request::Attend { mark })
            .await
            .unwrap();
        Line(client)
    }

    fn at(place: &str, x: i32) -> Presence {
        Presence {
            name: "Аня".into(),
            tint: 2,
            place: place.into(),
            terminal: false,
            stance: Some(Stance {
                at_mm: [x, 0, 0],
                ..Stance::default()
            }),
        }
    }

    #[tokio::test(start_paused = true)]
    async fn a_position_reaches_only_people_in_the_same_room() {
        let (_dir, service) = building();
        let (anna, ivan) = (
            Grant::new(1001, Access::EditLayout),
            Grant::new(1002, Access::View),
        );
        let mut first = come(&service, &anna, 1).await;
        first.say(at("lobby", 5)).await;
        let (people, _) = first.hear().await;
        assert!(people[0].you && people[0].about.stance.is_none());
        assert_eq!(people[0].account, "anna");

        let mut second = come(&service, &ivan, 1).await;
        second.say(at("project:shop", 7)).await;
        let mut seen = BTreeMap::new();
        while seen.len() < 2 {
            for person in second.hear().await.0 {
                seen.insert(person.account.clone(), person);
            }
        }
        // Without an account name there is at least a number.
        assert!(seen["uid 1002"].you);
        assert_eq!(seen["anna"].about.place, "lobby");
        assert!(seen["anna"].about.stance.is_none());

        second.say(at("lobby", 7)).await;
        loop {
            let (people, _) = second.hear().await;
            if let Some(anna) = people.iter().find(|p| !p.you) {
                assert_eq!(anna.about.stance.as_ref().unwrap().at_mm[0], 5);
                break;
            }
        }
        // Many steps collapse into the latest one.
        for x in 0..50 {
            first.say(at("lobby", x)).await;
        }
        let mut frames = 0;
        loop {
            let (people, _) = second.hear().await;
            frames += 1;
            if let Some(stance) = &people[0].about.stance
                && stance.at_mm[0] == 49
            {
                break;
            }
        }
        assert!(frames <= 3, "{frames}");
        drop(first);
        let (people, gone) = second.hear().await;
        assert!(people.is_empty());
        assert_eq!(gone.len(), 1);
    }

    #[tokio::test(start_paused = true)]
    async fn silence_fades_then_removes_and_a_return_leaves_no_double() {
        let (_dir, service) = building();
        let (anna, ivan) = (
            Grant::new(1001, Access::View),
            Grant::new(1002, Access::View),
        );
        let mut lost = come(&service, &anna, 7).await;
        lost.say(at("lobby", 1)).await;
        let mut watcher = come(&service, &ivan, 7).await;
        let start = Instant::now();
        let mut faded = None;
        let mut back = None;
        loop {
            watcher.say(at("lobby", 9)).await;
            let (people, gone) = match timeout(Duration::from_secs(2), watcher.hear()).await {
                Ok(news) => news,
                Err(_) => continue,
            };
            if faded.is_none() && people.iter().any(|p| !p.you && p.quiet) {
                faded = Some(start.elapsed());
                // The same program again: the old figure is replaced at once.
                let mut line = come(&service, &anna, 7).await;
                line.say(at("lobby", 2)).await;
                back = Some(line);
            } else if back.is_some() && !gone.is_empty() {
                break;
            }
        }
        let faded = faded.unwrap();
        assert!(faded >= QUIET && faded < QUIET + Duration::from_secs(3));
        assert!(start.elapsed() < GONE);
        assert_eq!(service.people().table().guests.len(), 2);

        // Now it stays silent for good and is given up.
        let silent = Instant::now();
        loop {
            watcher.say(at("lobby", 9)).await;
            if let Ok((_, gone)) = timeout(Duration::from_secs(2), watcher.hear()).await
                && !gone.is_empty()
            {
                break;
            }
        }
        assert!(silent.elapsed() <= GONE + Duration::from_secs(3));
        assert_eq!(service.people().table().guests.len(), 1);
    }

    #[tokio::test(start_paused = true)]
    async fn revoked_people_disappear_and_nonsense_ends_the_channel() {
        let (_dir, service) = building();
        let (anna, ivan) = (
            Grant::new(1001, Access::View),
            Grant::new(1002, Access::View),
        );
        let mut first = come(&service, &anna, 1).await;
        let mut second = come(&service, &ivan, 2).await;
        first.say(at("server", 1)).await;
        second.say(at("server", 1)).await;
        anna.revoke();
        loop {
            match wire::hear(&mut first.0).await.unwrap() {
                Response::Denied => break,
                Response::People { .. } => {}
                other => panic!("unexpected {other:?}"),
            }
        }
        assert!(wire::hear(&mut first.0).await.is_err());

        // Nobody can speak for another account or from an unknown room.
        second.say(at("vault", 1)).await;
        while wire::hear(&mut second.0).await.is_ok() {}
        assert_eq!(service.people().table().guests.len(), 0);
    }

    fn picture(place: &str, rows: &[(u16, &str)]) -> Request {
        Request::Show {
            show: Show {
                screen: "desk-1".into(),
                place: place.into(),
                size: [80, 24],
                rows: rows
                    .iter()
                    .map(|(row, text)| (*row, vec![Run(0, 40, (*text).into(), 1, 0, 0)]))
                    .collect(),
                ..Show::default()
            },
        }
    }

    /// The next word about a shown terminal: the picture, or None when it is gone.
    async fn glance(line: &mut Line) -> Option<Show> {
        loop {
            match wire::hear(&mut line.0).await.unwrap() {
                Response::People { .. } => {}
                Response::Shown { show, .. } => return Some(show),
                Response::Hidden { screen, .. } => {
                    assert_eq!(screen, "desk-1");
                    return None;
                }
                other => panic!("unexpected {other:?}"),
            }
        }
    }

    #[tokio::test(start_paused = true)]
    async fn a_shown_terminal_reaches_only_the_same_room_until_it_is_hidden() {
        let (_dir, service) = building();
        let (anna, ivan) = (
            Grant::new(1001, Access::View),
            Grant::new(1002, Access::View),
        );
        let mut owner = come(&service, &anna, 1).await;
        let mut friend = come(&service, &ivan, 1).await;
        let mut stranger = come(&service, &ivan, 2).await;
        owner.say(at("lobby", 1)).await;
        friend.say(at("lobby", 2)).await;
        stranger.say(at("server", 2)).await;
        let say = async |line: &mut Line, word: Request| wire::say(&mut line.0, &word).await;
        say(&mut owner, picture("lobby", &[(0, "ls"), (1, "a")]))
            .await
            .unwrap();
        let first = glance(&mut friend).await.unwrap();
        assert!(first.whole && first.rows.len() == 2);

        // A stream of output is told in few words and ends with the latest one.
        for k in 0..200 {
            let text = format!("line {k}");
            say(&mut owner, picture("lobby", &[(1, &text)]))
                .await
                .unwrap();
        }
        let mut words = 0;
        loop {
            let next = glance(&mut friend).await.unwrap();
            words += 1;
            assert!(!next.whole && next.rows.len() == 1);
            if next.rows[0].1[0].2 == "line 199" {
                break;
            }
        }
        assert!(words <= 3, "{words}");

        // The owner may walk away, the picture stays on its monitor.
        owner.say(at("server", 1)).await;
        friend.say(at("server", 2)).await;
        assert!(glance(&mut friend).await.is_none());
        stranger.say(at("lobby", 2)).await;
        // Nothing before that moment has reached another room.
        assert!(glance(&mut stranger).await.unwrap().whole);
        let hide = Request::Hide {
            screen: "desk-1".into(),
        };
        say(&mut owner, hide).await.unwrap();
        assert!(glance(&mut stranger).await.is_none());

        // Together with the owner the picture leaves as well.
        say(&mut owner, picture("lobby", &[(0, "x")]))
            .await
            .unwrap();
        assert!(glance(&mut stranger).await.is_some());
        drop(owner);
        assert!(glance(&mut stranger).await.is_none());
        assert!(service.people().table().shows.is_empty());
    }

    #[tokio::test(start_paused = true)]
    async fn one_person_cannot_fill_the_server_with_pictures() {
        let (_dir, service) = building();
        let anna = Grant::new(1001, Access::View);
        let mut owner = come(&service, &anna, 1).await;
        owner.say(at("lobby", 1)).await;
        for k in 0..MAX_SHOWS + 3 {
            let Request::Show { mut show } = picture("lobby", &[(0, "x")]) else {
                unreachable!()
            };
            show.screen = format!("desk-{k}");
            wire::say(&mut owner.0, &Request::Show { show })
                .await
                .unwrap();
        }
        tokio::time::sleep(Duration::from_secs(1)).await;
        assert_eq!(service.people().table().shows.len(), MAX_SHOWS);
        // A place that is no room ends the channel and takes everything along.
        wire::say(&mut owner.0, &picture("", &[])).await.unwrap();
        while wire::hear(&mut owner.0).await.is_ok() {}
        assert!(service.people().table().shows.is_empty());
    }

    #[test]
    fn a_model_is_two_plain_names_and_never_a_path() {
        let dressed = |model: &str, mood: &str| Stance {
            model: model.into(),
            mood: mood.into(),
            ..Stance::default()
        };
        for model in ["", "anna/main", "Some-One/skin_2"] {
            assert!(dressed(model, "smile").valid(), "{model}");
        }
        for model in [
            "anna",
            "/",
            "anna/",
            "/main",
            "../main",
            "anna/..",
            "a/b/c",
            "a\\b/c",
            "C:/x",
            "a b/c",
            "аня/main",
        ] {
            assert!(!dressed(model, "").valid(), "{model:?}");
        }
        assert!(!dressed(&format!("a/{}", "b".repeat(49)), "").valid());
        for mood in ["Smile", "a b", &"a".repeat(17)] {
            assert!(!dressed("", mood).valid(), "{mood:?}");
        }
    }

    #[test]
    fn names_cannot_hide_characters_and_a_full_house_fits_one_reply() {
        let named = |name: &str| Presence {
            name: name.into(),
            ..Presence::default()
        };
        for name in ["", "Аня", "Anna K.", &"я".repeat(32)] {
            assert!(named(name).valid(), "{name}");
        }
        for name in [" a", "a\n", "a\u{202e}b", "a\u{200b}", &"я".repeat(33)] {
            assert!(!named(name).valid(), "{name:?}");
        }
        let person = |id| Person {
            id,
            account: "\"".repeat(64),
            you: false,
            quiet: false,
            about: Presence {
                name: "\u{1f980}".repeat(32),
                tint: 255,
                place: format!("project:{}", "a".repeat(64)),
                terminal: false,
                stance: Some(Stance {
                    at_mm: [-1_000_000; 3],
                    yaw: -1800,
                    look: [-1800; 2],
                    low: false,
                    typing: false,
                    seat: Some(u16::MAX),
                    sat: false,
                    act: "a".repeat(16),
                    acts: u32::MAX,
                    model: format!("{}/{}", "a".repeat(48), "b".repeat(48)),
                    mood: "a".repeat(16),
                }),
            },
        };
        let people: Vec<_> = (0..MAX_PEOPLE as u64)
            .map(|k| person(u64::MAX - k))
            .collect();
        assert!(people.iter().all(Person::valid));
        assert!(wire::fits(&Request::Here {
            about: people[0].about.clone()
        }));
        assert!(wire::fits_reply(&Response::People {
            people,
            gone: vec![u64::MAX; MAX_PEOPLE],
        }));
    }
}
