//! Terminals their owners show to others in the same room. Only the latest
//! picture is kept, in memory, and nothing that could carry input back.
use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use super::{people::invisible, projects};

/// One person shows at most this many, and all people of a server together.
pub const MAX_SHOWS: usize = 4;
pub(super) const MAX_SHOWS_TOTAL: usize = 24;
/// Upper estimate of one whole picture in JSON.
const WEIGHT: usize = 384 * 1024;
/// The same for one message from the owner. Fits `wire::SHOW_LIMIT`.
#[cfg(any(feature = "ssh", test))]
const PORTION: usize = 48 * 1024;
const COLUMNS: u16 = 512;
const ROWS: u16 = 256;

/// Neighbouring cells of one style: column, width, text, ink, background (0 for
/// none) and marks (1 bold, 2 italic, 4 underlined).
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct Run(pub u16, pub u16, pub String, pub u32, pub u32, pub u8);

/// A terminal on one of the monitors of a room.
#[derive(Clone, Debug, Default, Deserialize, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Show {
    /// The monitor, the same ID for everybody in the room.
    pub screen: String,
    /// The room: `lobby`, `server` or `project:NAME`.
    pub place: String,
    pub title: String,
    /// Columns and rows.
    pub size: [u16; 2],
    /// Absent while it is hidden.
    pub cursor: Option<[u16; 2]>,
    /// Forget the earlier rows: those not listed here are empty.
    pub whole: bool,
    pub rows: Vec<(u16, Vec<Run>)>,
}

fn weight(runs: &[Run]) -> usize {
    // Only quotes and backslashes grow in JSON, and only twice.
    8 + runs.iter().map(|run| 44 + run.2.len() * 2).sum::<usize>()
}

fn plain(text: &str) -> bool {
    !text.chars().any(|c| c.is_control() || invisible(c))
}

impl Run {
    fn valid(&self, columns: u16) -> bool {
        let Run(column, width, text, _, _, marks) = self;
        *width > 0
            && column.checked_add(*width).is_some_and(|end| end <= columns)
            && text.len() <= usize::from(*width) * 16
            && plain(text)
            && *marks < 8
    }
}

impl Show {
    pub fn valid(&self) -> bool {
        let [columns, rows] = self.size;
        let room = match self.place.strip_prefix("project:") {
            Some(project) => projects::token(project),
            None => matches!(self.place.as_str(), "lobby" | "server"),
        };
        room && monitor(&self.screen)
            && self.title.chars().count() <= 80
            && plain(&self.title)
            && (1..=COLUMNS).contains(&columns)
            && (1..=ROWS).contains(&rows)
            && self.cursor.is_none_or(|[x, y]| x < columns && y < rows)
            && self.rows.len() <= usize::from(rows)
            && self
                .rows
                .iter()
                .all(|(row, runs)| *row < rows && runs.iter().all(|run| run.valid(columns)))
    }

    /// Removes what a program on the server may print but others must not get:
    /// signs that change the direction of text or are not visible at all.
    pub fn clean(&mut self) {
        let clean = |text: &mut String| text.retain(|c| !c.is_control() && !invisible(c));
        clean(&mut self.title);
        self.title = self.title.chars().take(80).collect();
        for (_, runs) in &mut self.rows {
            for Run(_, width, text, ..) in runs {
                clean(text);
                while text.len() > usize::from(*width) * 16 {
                    text.pop();
                }
            }
        }
    }

    /// Several messages instead of one that is too long.
    #[cfg(any(feature = "ssh", test))]
    pub(crate) fn portions(mut self) -> Vec<Self> {
        let rows = std::mem::take(&mut self.rows);
        let mut out = vec![self];
        let mut total = 0;
        for (row, runs) in rows {
            let more = weight(&runs);
            let last = out.last().expect("one is always there");
            if total + more > PORTION && !last.rows.is_empty() {
                let next = Self {
                    whole: false,
                    rows: Vec::new(),
                    ..last.clone()
                };
                out.push(next);
                total = 0;
            }
            total += more;
            out.last_mut()
                .expect("one is always there")
                .rows
                .push((row, runs));
        }
        out
    }
}

/// `desk-1`, `item:ID/1`, `PROJECT/desk-2`. Not a path, only a label.
pub fn monitor(id: &str) -> bool {
    (1..=96).contains(&id.len())
        && id
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"-_.:/".contains(&c))
}

struct Board {
    about: Show,
    /// Since this revision the picture has to be told as a whole.
    born: u64,
    revision: u64,
    rows: BTreeMap<u16, (u64, Vec<Run>)>,
}

/// Pictures by any key, with enough history to tell each listener only what
/// it has not heard.
pub struct Boards<K> {
    last: u64,
    list: BTreeMap<K, Board>,
}

impl<K> Default for Boards<K> {
    fn default() -> Self {
        Self {
            last: 0,
            list: BTreeMap::new(),
        }
    }
}

impl<K: Ord + Clone> Boards<K> {
    pub fn len(&self) -> usize {
        self.list.len()
    }

    pub fn is_empty(&self) -> bool {
        self.list.is_empty()
    }

    pub fn keys(&self) -> impl Iterator<Item = &K> {
        self.list.keys()
    }

    pub fn contains(&self, key: &K) -> bool {
        self.list.contains_key(key)
    }

    /// Size, title, cursor and place, without rows. The number grows with
    /// every change.
    pub fn about(&self, key: &K) -> Option<(u64, &Show)> {
        self.list
            .get(key)
            .map(|board| (board.revision, &board.about))
    }

    /// Takes the news into the picture. Rows beyond the allowed weight stay
    /// empty. False when nothing changed.
    pub fn put(&mut self, key: K, mut show: Show) -> bool {
        let rows = std::mem::take(&mut show.rows);
        let whole = std::mem::take(&mut show.whole);
        let next = self.last + 1;
        let board = self.list.entry(key).or_insert_with(|| Board {
            about: show.clone(),
            born: next,
            revision: 0,
            rows: BTreeMap::new(),
        });
        let mut changed = board.revision == 0 || board.about != show;
        if board.about.size != show.size || board.about.place != show.place {
            board.born = next;
            board.rows.clear();
        }
        board.about = show;
        if whole {
            for (row, (at, runs)) in &mut board.rows {
                if !runs.is_empty() && !rows.iter().any(|(listed, _)| listed == row) {
                    (*at, *runs) = (next, Vec::new());
                    changed = true;
                }
            }
        }
        let mut total: usize = board.rows.values().map(|(_, runs)| weight(runs)).sum();
        for (row, mut runs) in rows {
            let old = board.rows.get(&row).map(|(_, runs)| runs.as_slice());
            if old.unwrap_or_default() == runs.as_slice() {
                continue;
            }
            total -= old.map_or(0, weight);
            if total + weight(&runs) > WEIGHT {
                runs.clear();
            }
            total += weight(&runs);
            board.rows.insert(row, (next, runs));
            changed = true;
        }
        if changed {
            board.revision = next;
            self.last = next;
        }
        changed
    }

    pub fn remove(&mut self, key: &K) -> bool {
        self.list.remove(key).is_some()
    }

    pub fn clear(&mut self) {
        self.list.clear();
    }

    /// The part of one picture a listener has not heard since `seen`.
    pub fn since(&self, key: &K, seen: Option<u64>) -> Option<(u64, Show)> {
        let board = self.list.get(key)?;
        // A number from before a restart of the numbering means nothing here.
        let seen = seen.filter(|&seen| seen >= board.born && seen <= board.revision);
        if seen == Some(board.revision) {
            return None;
        }
        let rows = board.rows.iter().filter(|(_, (at, runs))| match seen {
            Some(seen) => *at > seen,
            None => !runs.is_empty(),
        });
        let show = Show {
            whole: seen.is_none(),
            rows: rows.map(|(row, (_, runs))| (*row, runs.clone())).collect(),
            ..board.about.clone()
        };
        Some((board.revision, show))
    }

    /// News of all pictures `mine` lets through, and the keys of those that
    /// are gone or not for this listener any more.
    pub fn news(
        &self,
        seen: &mut BTreeMap<K, u64>,
        mine: impl Fn(&K, &Show) -> bool,
    ) -> (Vec<(K, Show)>, Vec<K>) {
        let open = |key: &K| {
            self.list
                .get(key)
                .is_some_and(|board| mine(key, &board.about))
        };
        let gone: Vec<K> = seen.keys().filter(|key| !open(key)).cloned().collect();
        seen.retain(|key, _| open(key));
        let mut shows = Vec::new();
        for key in self.list.keys().filter(|key| open(key)) {
            if let Some((revision, show)) = self.since(key, seen.get(key).copied()) {
                seen.insert(key.clone(), revision);
                shows.push((key.clone(), show));
            }
        }
        (shows, gone)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    pub(crate) fn line(text: &str) -> Vec<Run> {
        vec![Run(0, text.chars().count() as u16, text.into(), 1, 0, 0)]
    }

    fn show(rows: &[(u16, &str)]) -> Show {
        Show {
            screen: "desk-1".into(),
            place: "lobby".into(),
            title: "bash".into(),
            size: [80, 24],
            cursor: Some([0, 0]),
            whole: false,
            rows: rows.iter().map(|(row, text)| (*row, line(text))).collect(),
        }
    }

    #[test]
    fn a_listener_gets_only_what_it_has_not_heard() {
        let mut boards = Boards::default();
        let (mut early, mut late) = (BTreeMap::new(), BTreeMap::new());
        assert!(boards.put(1, show(&[(0, "ls"), (1, "a")])));
        let (news, _) = boards.news(&mut early, |_, _| true);
        assert!(news[0].1.whole && news[0].1.rows.len() == 2);
        assert!(boards.news(&mut early, |_, _| true).0.is_empty());
        // The same picture again wakes nobody.
        assert!(!boards.put(1, show(&[(0, "ls"), (1, "a")])));

        boards.put(1, show(&[(1, "b")]));
        boards.put(1, show(&[(1, "c"), (2, "d")]));
        let (news, _) = boards.news(&mut early, |_, _| true);
        assert!(!news[0].1.whole);
        assert_eq!(news[0].1.rows, [(1, line("c")), (2, line("d"))]);
        let (news, _) = boards.news(&mut late, |_, _| true);
        assert!(news[0].1.whole && news[0].1.rows.len() == 3);

        // A whole picture empties the rows it does not name.
        boards.put(
            1,
            Show {
                whole: true,
                ..show(&[(0, "top")])
            },
        );
        let (news, _) = boards.news(&mut early, |_, _| true);
        assert_eq!(news[0].1.rows, [(0, line("top")), (1, vec![]), (2, vec![])]);
        // Another size starts from nothing.
        boards.put(
            1,
            Show {
                size: [100, 30],
                ..show(&[(5, "x")])
            },
        );
        let (news, _) = boards.news(&mut early, |_, _| true);
        assert!(news[0].1.whole && news[0].1.rows == [(5, line("x"))]);

        // Out of the room, and back: everything again.
        assert_eq!(boards.news(&mut early, |_, _| false).1, [1]);
        assert!(boards.news(&mut early, |_, _| true).0[0].1.whole);
        boards.remove(&1);
        assert_eq!(boards.news(&mut early, |_, _| true).1, [1]);
    }

    #[test]
    fn nonsense_and_invisible_signs_are_refused_or_removed() {
        assert!(show(&[(23, "Привет │ 漢")]).valid());
        let with = |run: Run| Show {
            rows: vec![(0, vec![run])],
            ..show(&[])
        };
        for run in [
            Run(80, 1, "a".into(), 0, 0, 0),
            Run(0, 0, "a".into(), 0, 0, 0),
            Run(u16::MAX, 1, "a".into(), 0, 0, 0),
            Run(0, 1, "a".repeat(17), 0, 0, 0),
            Run(0, 2, "a\u{1b}".into(), 0, 0, 0),
            Run(0, 2, "a\u{202e}".into(), 0, 0, 0),
            Run(0, 1, "a".into(), 0, 0, 8),
        ] {
            assert!(!with(run.clone()).valid(), "{run:?}");
        }
        for bad in [
            show(&[(24, "a")]),
            Show {
                place: String::new(),
                ..show(&[])
            },
            Show {
                screen: "a b".into(),
                ..show(&[])
            },
            Show {
                size: [0, 24],
                ..show(&[])
            },
            Show {
                size: [80, 257],
                ..show(&[])
            },
            Show {
                cursor: Some([80, 0]),
                ..show(&[])
            },
            Show {
                title: "a\nb".into(),
                ..show(&[])
            },
        ] {
            assert!(!bad.valid(), "{bad:?}");
        }
        let mut dirty = with(Run(0, 3, "a\u{202e}b\u{7}".into(), 0, 0, 0));
        dirty.title = "\u{200b}ok".repeat(60);
        dirty.clean();
        assert!(dirty.valid());
        assert_eq!(dirty.rows[0].1[0].2, "ab");
    }

    #[test]
    fn a_long_picture_is_cut_into_portions_and_has_a_ceiling() {
        // Every cell of its own colour, the worst a program can print.
        let heavy = |row| {
            let cell = |c| Run(c, 1, "\"".into(), u32::MAX - u32::from(c), u32::MAX, 7);
            (row, (0..COLUMNS).map(cell).collect::<Vec<_>>())
        };
        let big = Show {
            size: [COLUMNS, ROWS],
            whole: true,
            rows: (0..ROWS).map(heavy).collect(),
            ..show(&[])
        };
        assert!(big.valid());
        let parts = big.clone().portions();
        assert!(parts[0].whole && parts[1..].iter().all(|part| !part.whole));
        assert_eq!(parts.iter().map(|p| p.rows.len()).sum::<usize>(), 256);
        for part in &parts {
            assert!(super::super::wire::fits_show(part));
        }
        let mut boards = Boards::default();
        for part in parts {
            boards.put((), part);
        }
        let (_, kept) = boards.since(&(), None).unwrap();
        assert!(!kept.rows.is_empty() && kept.rows.len() < 256);
        assert!(super::super::wire::fits_reply(
            &super::super::wire::Response::Shown {
                by: u64::MAX,
                show: kept
            }
        ));
    }
}
