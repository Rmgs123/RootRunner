use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::{Row, TransactionBehavior, params};
use serde::{Deserialize, Serialize};

use super::{Access, Agent, Error, Member};

pub(crate) const MAX_PROJECTS: usize = 64;

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Stage {
    Queued,
    Applying,
    Checking,
    Healthy,
    Failed,
}

impl Stage {
    const ALL: [Self; 5] = [
        Self::Queued,
        Self::Applying,
        Self::Checking,
        Self::Healthy,
        Self::Failed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Queued => "queued",
            Self::Applying => "applying",
            Self::Checking => "checking",
            Self::Healthy => "healthy",
            Self::Failed => "failed",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|stage| stage.as_str() == text)
    }
}

/// `active` is the last release reported healthy. `release`, `stage` and
/// `changed_at` (Unix seconds) describe the latest report, absent before it.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Project {
    pub name: String,
    pub room: String,
    pub floor: i16,
    /// Empty only for a bare room that belongs to no folder.
    pub path: String,
    /// The room starts empty, editors furnish it.
    pub bare: bool,
    pub active: Option<String>,
    pub release: Option<String>,
    pub stage: Option<Stage>,
    pub changed_at: Option<u64>,
}

/// What an editor decides. Saving an existing name keeps its deploy state.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct ProjectEdit {
    pub name: String,
    pub room: String,
    pub floor: i16,
    pub path: String,
    pub bare: bool,
}

/// A deploy script telling what it does. The agent never runs the deploy.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Report {
    pub project: String,
    pub release: String,
    pub stage: Stage,
}

// Names and releases are typed as shell arguments, so keep them plain.
pub(super) fn token(value: &str) -> bool {
    (1..=64).contains(&value.len())
        && value.as_bytes()[0].is_ascii_alphanumeric()
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._-/+:@".contains(&c))
}

/// Text for a screen. Control characters could rewrite a reader's terminal.
pub(super) fn label(value: &str, limit: usize) -> bool {
    (1..=limit).contains(&value.len()) && !value.chars().any(char::is_control)
}

fn described(name: &str, room: &str, path: &str, bare: bool) -> bool {
    let placed = label(path, 256) && path.starts_with('/');
    token(name) && label(room, 128) && (placed || bare && path.is_empty())
}

impl ProjectEdit {
    pub fn valid(&self) -> bool {
        described(&self.name, &self.room, &self.path, self.bare)
    }
}

#[cfg(any(feature = "ssh", test))]
impl Project {
    pub(crate) fn valid(&self) -> bool {
        described(&self.name, &self.room, &self.path, self.bare)
            && [&self.active, &self.release]
                .into_iter()
                .flatten()
                .all(|release| token(release))
            && self.release.is_some() == self.stage.is_some()
            && self.stage.is_some() == self.changed_at.is_some()
    }
}

impl Report {
    pub fn valid(&self) -> bool {
        token(&self.project) && token(&self.release)
    }
}

fn read_project(row: &Row<'_>) -> rusqlite::Result<Project> {
    let stage: Option<String> = row.get("stage")?;
    Ok(Project {
        name: row.get("name")?,
        room: row.get("room")?,
        floor: row.get("floor")?,
        path: row.get("path")?,
        bare: row.get("bare")?,
        active: row.get("active")?,
        release: row.get("release")?,
        stage: stage.as_deref().and_then(Stage::parse),
        changed_at: row.get("changed_at")?,
    })
}

impl Agent {
    pub fn projects(&self, member: &Member) -> Result<Vec<Project>, Error> {
        self.check(member)?;
        let mut statement = self
            .db
            .prepare_cached("SELECT * FROM projects ORDER BY floor, name LIMIT ?1")?;
        Ok(statement
            .query_map([MAX_PROJECTS], read_project)?
            .collect::<Result<_, _>>()?)
    }

    fn check_editor(&self, member: &Member) -> Result<(), Error> {
        self.check(member)?;
        if member.access != Access::EditLayout {
            return Err(Error::Denied);
        }
        Ok(())
    }

    pub fn save_project(&mut self, member: &Member, edit: &ProjectEdit) -> Result<(), Error> {
        self.check_editor(member)?;
        if !edit.valid() {
            return Err(Error::Invalid);
        }
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let others: usize = tx.query_row(
            "SELECT COUNT(*) FROM projects WHERE name<>?1",
            [&edit.name],
            |row| row.get(0),
        )?;
        if others >= MAX_PROJECTS {
            return Err(Error::Full);
        }
        tx.execute(
            "INSERT INTO projects(name,room,floor,path,bare) VALUES (?1,?2,?3,?4,?5)
             ON CONFLICT(name) DO UPDATE
             SET room=excluded.room, floor=excluded.floor, path=excluded.path, bare=excluded.bare",
            params![edit.name, edit.room, edit.floor, edit.path, edit.bare],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn remove_project(&mut self, member: &Member, name: &str) -> Result<(), Error> {
        self.check_editor(member)?;
        found(
            self.db
                .execute("DELETE FROM projects WHERE name=?1", [name])?,
        )
    }

    pub fn report(&mut self, member: &Member, report: &Report) -> Result<(), Error> {
        self.check_editor(member)?;
        if !report.valid() {
            return Err(Error::Invalid);
        }
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |time| time.as_secs());
        found(self.db.execute(
            "UPDATE projects SET release=?2, stage=?3, changed_at=?4,
             active=CASE WHEN ?3='healthy' THEN ?2 ELSE active END WHERE name=?1",
            params![report.project, report.release, report.stage.as_str(), now],
        )?)
    }
}

fn found(rows: usize) -> Result<(), Error> {
    if rows == 0 {
        return Err(Error::Missing);
    }
    Ok(())
}
