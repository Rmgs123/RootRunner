use rusqlite::{OptionalExtension, Row, TransactionBehavior, params};
use serde::{Deserialize, Serialize};

use super::{Access, Agent, Error, Member, identifier};
use crate::Snapshot;

/// Integer units make retries independent of float serialization and rounding.
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Pose {
    pub position_mm: [i32; 3],
    pub yaw_deg: u16,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Move {
    pub epoch: u64,
    pub request: String,
    pub object: String,
    /// Last observed revision of this object. Zero for its first override.
    pub base: u64,
    pub pose: Pose,
}

impl Move {
    pub(crate) fn valid(&self) -> bool {
        identifier(&self.object) && identifier(&self.request) && self.pose.yaw_deg < 360
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Placement {
    pub object: String,
    pub revision: u64,
    pub pose: Pose,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Layout {
    pub snapshot: Snapshot,
    pub placements: Vec<Placement>,
}

#[derive(Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Receipt {
    /// Revision that applied this request, possibly older than the current view.
    pub revision: u64,
    pub repeated: bool,
}

fn read_placement(row: &Row<'_>) -> rusqlite::Result<Placement> {
    Ok(Placement {
        object: row.get("object")?,
        revision: row.get("revision")?,
        pose: Pose {
            position_mm: [row.get("x")?, row.get("y")?, row.get("z")?],
            yaw_deg: row.get("yaw")?,
        },
    })
}

impl Agent {
    pub fn layout(&self, member: &Member) -> Result<Layout, Error> {
        self.changes_since(member, 0)
    }

    // Objects are never deleted in v1. The latest placement per changed
    // object is enough to reconstruct the current layout from a known cursor.
    pub(super) fn changes_since(&self, member: &Member, after: u64) -> Result<Layout, Error> {
        self.check(member)?;
        let mut statement = self.db.prepare(
            "SELECT m.* FROM placements p JOIN moves m ON m.revision=p.revision
             WHERE p.revision>?1 ORDER BY p.object LIMIT ?2",
        )?;
        let placements = statement
            .query_map(params![after, super::MAX_PLACEMENTS + 1], read_placement)?
            .collect::<Result<Vec<_>, _>>()?;
        if placements.len() > super::MAX_PLACEMENTS {
            return Err(Error::Full);
        }
        let revision = placements.iter().map(|p| p.revision).max().unwrap_or(after);
        Ok(Layout {
            snapshot: Snapshot {
                epoch: self.epoch,
                revision,
            },
            placements,
        })
    }

    /// Serialize writers and return only committed revisions. No SSH commands
    /// or deployment work can be triggered by an object movement.
    pub fn move_object(&mut self, member: &Member, edit: &Move) -> Result<Receipt, Error> {
        self.check(member)?;
        if member.access != Access::EditLayout {
            return Err(Error::Denied);
        }
        if edit.epoch != self.epoch {
            return Err(Error::WorldChanged);
        }
        if !edit.valid() {
            return Err(Error::Invalid);
        }
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let previous = tx
            .query_row(
                "SELECT * FROM moves WHERE uid=?1 AND request=?2",
                params![member.uid, edit.request],
                |row| Ok((row.get::<_, u64>("base")?, read_placement(row)?)),
            )
            .optional()?;
        if let Some((base, saved)) = previous {
            if edit.base != base || edit.object != saved.object || edit.pose != saved.pose {
                return Err(Error::ReusedId);
            }
            return Ok(Receipt {
                revision: saved.revision,
                repeated: true,
            });
        }
        let current: u64 = tx.query_row(
            "SELECT COALESCE((SELECT revision FROM placements WHERE object=?1), 0)",
            [&edit.object],
            |row| row.get(0),
        )?;
        if edit.base != current {
            return Err(Error::Conflict);
        }
        if current == 0
            && tx.query_row("SELECT COUNT(*) FROM placements", [], |row| {
                row.get::<_, usize>(0)
            })? >= super::MAX_PLACEMENTS
        {
            return Err(Error::Full);
        }
        let [x, y, z] = edit.pose.position_mm;
        let revision = tx.query_row(
            "INSERT INTO moves(uid,request,object,base,x,y,z,yaw)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8) RETURNING revision",
            params![
                member.uid,
                edit.request,
                edit.object,
                edit.base,
                x,
                y,
                z,
                edit.pose.yaw_deg
            ],
            |row| row.get(0),
        )?;
        tx.execute(
            "INSERT INTO placements(object,revision) VALUES (?1,?2)
             ON CONFLICT(object) DO UPDATE SET revision=excluded.revision",
            params![edit.object, revision],
        )?;
        tx.commit()?;
        Ok(Receipt {
            revision,
            repeated: false,
        })
    }
}
