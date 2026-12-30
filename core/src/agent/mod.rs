//! Local model of one per-host agent. Only the trusted SSH adapter may supply
//! an authenticated principal and grants. These are never fields of a request.
mod items;
mod layout;
pub mod local;
mod machine;
mod people;
mod projects;
mod service;
mod shows;
pub(crate) mod wire;

use std::{path::Path, sync::Arc};

use rusqlite::{Connection, OpenFlags, TransactionBehavior};

use crate::{Block, Version, admission::check_version};
pub use items::{Item, ItemEdit, Source, SourceKind};
pub use layout::{Layout, Move, Placement, Pose, Receipt};
pub use machine::Machine;
pub use people::{Person, Presence, Stance};
pub use projects::{Project, ProjectEdit, Report, Stage};
pub use service::{Grant, Service};
pub use shows::{Boards, MAX_SHOWS, Run, Show, monitor};
pub use wire::SUBSYSTEM;

const MAX_PLACEMENTS: usize = 2048;

#[derive(Debug, thiserror::Error, Eq, PartialEq)]
pub enum Error {
    #[error("world file already exists or could not be created")]
    Create,
    #[error("world database unavailable or invalid")]
    Storage,
    #[error("world format is not supported")]
    Format,
    #[error("invalid request")]
    Invalid,
    #[error("session is no longer active on this agent")]
    Session,
    #[error("permission denied")]
    Denied,
    #[error("the operation belongs to another world history")]
    WorldChanged,
    #[error("the operation ID already has a different request")]
    ReusedId,
    #[error("the object has changed since the last read")]
    Conflict,
    #[error("the world has reached the prototype limit")]
    Full,
    #[error("the item is already connected to something")]
    Occupied,
    #[error("no such project, add it in RootRunner first")]
    Missing,
}

impl From<rusqlite::Error> for Error {
    fn from(_: rusqlite::Error) -> Self {
        Self::Storage
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Access {
    View,
    EditLayout,
}

/// One handle per authenticated channel. Never serialize or persist sessions.
pub struct Member {
    owner: Arc<()>,
    uid: u32,
    access: Access,
}

pub struct Agent {
    db: Connection,
    version: Version,
    epoch: u64,
    owner: Arc<()>,
}

impl Agent {
    /// Creation is explicit. Never turn a missing or damaged save into a new world.
    pub fn create(path: &Path, version: Version) -> Result<Self, Error> {
        std::fs::File::create_new(path).map_err(|_| Error::Create)?;
        let mut db = database(path)?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute_batch(include_str!("schema.sql"))?;
        tx.commit()?;
        Self::load(db, version)
    }

    pub fn open(path: &Path, version: Version) -> Result<Self, Error> {
        Self::load(database(path)?, version)
    }

    fn load(mut db: Connection, version: Version) -> Result<Self, Error> {
        let format: u32 = db.query_row("PRAGMA user_version", [], |row| row.get(0))?;
        let application: u32 = db.query_row("PRAGMA application_id", [], |row| row.get(0))?;
        if !matches!(format, 1..=3) || application != 0x52525731 {
            return Err(Error::Format);
        }
        let integrity: String = db.query_row("PRAGMA quick_check(1)", [], |row| row.get(0))?;
        if integrity != "ok" {
            return Err(Error::Storage);
        }
        migrate(&mut db)?;
        let epoch = db.query_row(
            "SELECT epoch FROM world WHERE singleton=1 AND epoch>0",
            [],
            |row| row.get(0),
        )?;
        Ok(Self {
            db,
            version,
            epoch,
            owner: Arc::new(()),
        })
    }

    pub fn join(
        &self,
        client: &Version,
        authenticated: Option<(u32, Access)>,
    ) -> Result<Member, Block> {
        let (uid, access) = authenticated.ok_or(Block::AccessDenied)?;
        check_version(client, &self.version.to_string())?;
        Ok(Member {
            owner: self.owner.clone(),
            uid,
            access,
        })
    }

    fn check(&self, member: &Member) -> Result<(), Error> {
        if !Arc::ptr_eq(&member.owner, &self.owner) {
            return Err(Error::Session);
        }
        Ok(())
    }
}

/// Checked again inside the transaction: another process may have won.
fn migrate(db: &mut Connection) -> Result<(), Error> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let format: u32 = tx.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    if format < 2 {
        tx.execute_batch(include_str!("projects.sql"))?;
    }
    if format < 3 {
        tx.execute_batch(include_str!("items.sql"))?;
    }
    tx.commit()?;
    Ok(())
}

fn database(path: &Path) -> Result<Connection, Error> {
    let db = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    db.execute_batch(
        "PRAGMA trusted_schema=OFF; PRAGMA synchronous=EXTRA; PRAGMA foreign_keys=ON;",
    )?;
    // Conservative prototype budget for the main file. The journal and logs
    // still require a combined quota before shipping a server process.
    let page_size: u64 = db.query_row("PRAGMA page_size", [], |row| row.get(0))?;
    let pages = (256 * 1024 * 1024) / page_size;
    db.pragma_update(None, "max_page_count", pages)?;
    Ok(db)
}

fn identifier(value: &str) -> bool {
    (1..=64).contains(&value.len())
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-'))
}
