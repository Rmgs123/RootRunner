//! Furniture that editors place in rooms and connect to resources of this
//! server. The agent stores references and never reads, starts or stops what
//! they point at.
use rusqlite::{OptionalExtension, Row, TransactionBehavior, params};
use serde::{Deserialize, Serialize};

use super::{
    Access, Agent, Error, Member, Pose, identifier,
    projects::{label, token},
};

pub(crate) const MAX_ITEMS: usize = 384;

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum SourceKind {
    App,
    Compose,
    Container,
    Unit,
    Process,
    Folder,
}

impl SourceKind {
    const ALL: [Self; 6] = [
        Self::App,
        Self::Compose,
        Self::Container,
        Self::Unit,
        Self::Process,
        Self::Folder,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::App => "app",
            Self::Compose => "compose",
            Self::Container => "container",
            Self::Unit => "unit",
            Self::Process => "process",
            Self::Folder => "folder",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|kind| kind.as_str() == text)
    }
}

/// What survives a restart of the resource. Never a PID.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Source {
    pub kind: SourceKind,
    pub name: String,
    pub path: Option<String>,
}

impl Source {
    pub fn valid(&self) -> bool {
        let path = self
            .path
            .as_ref()
            .is_none_or(|path| label(path, 256) && path.starts_with('/'));
        let alone = matches!(self.kind, SourceKind::Container | SourceKind::Unit);
        let placed = alone || self.path.is_some();
        label(&self.name, 256) && path && placed
    }
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Item {
    pub id: String,
    pub project: String,
    /// The furniture, its look and what it shows. Meaning belongs to the client.
    pub kind: String,
    pub look: String,
    pub view: String,
    pub source: Option<Source>,
    /// A size the editor wants a folder to stay under, bytes. Only a warning.
    pub mark: Option<u64>,
    pub pose: Pose,
    pub revision: u64,
}

/// The whole item as it should become. `base` is the revision last seen, zero
/// for a new one. Repeating an edit whose reply was lost changes nothing.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct ItemEdit {
    pub id: String,
    pub project: String,
    pub kind: String,
    pub look: String,
    pub view: String,
    pub source: Option<Source>,
    pub mark: Option<u64>,
    pub pose: Pose,
    pub base: u64,
    /// Set for an AI. An item that is already connected stays as it is.
    pub gentle: bool,
}

impl ItemEdit {
    pub fn valid(&self) -> bool {
        shaped(
            &self.id,
            &self.project,
            [&self.kind, &self.look, &self.view],
            self.source.as_ref(),
            &self.pose,
        ) && self.mark.is_none_or(|mark| mark <= i64::MAX as u64)
    }

    fn already(&self, item: &Item) -> bool {
        self.project == item.project
            && self.kind == item.kind
            && self.look == item.look
            && self.view == item.view
            && self.source == item.source
            && self.mark == item.mark
            && self.pose == item.pose
    }
}

#[cfg(any(feature = "ssh", test))]
impl Item {
    pub(crate) fn valid(&self) -> bool {
        self.revision > 0
            && shaped(
                &self.id,
                &self.project,
                [&self.kind, &self.look, &self.view],
                self.source.as_ref(),
                &self.pose,
            )
    }
}

fn shaped(
    id: &str,
    project: &str,
    words: [&String; 3],
    source: Option<&Source>,
    pose: &Pose,
) -> bool {
    identifier(id)
        && token(project)
        && words
            .iter()
            .all(|word| word.len() <= 24 && identifier(word))
        && source.is_none_or(Source::valid)
        && pose.yaw_deg < 360
        // A room is far smaller. Keeps a stray value from losing an item.
        && pose.position_mm.iter().all(|side| side.abs_diff(0) <= 1_000_000)
}

fn read_item(row: &Row<'_>) -> rusqlite::Result<Item> {
    let kind: Option<String> = row.get("source")?;
    let name: Option<String> = row.get("ref")?;
    let path = row.get("path")?;
    let source = kind
        .as_deref()
        .and_then(SourceKind::parse)
        .zip(name)
        .map(|(kind, name)| Source { kind, name, path });
    Ok(Item {
        id: row.get("id")?,
        project: row.get("project")?,
        kind: row.get("kind")?,
        look: row.get("look")?,
        view: row.get("view")?,
        source,
        mark: row.get("mark")?,
        pose: Pose {
            position_mm: [row.get("x")?, row.get("y")?, row.get("z")?],
            yaw_deg: row.get("yaw")?,
        },
        revision: row.get("revision")?,
    })
}

impl Agent {
    pub fn items(&self, member: &Member) -> Result<Vec<Item>, Error> {
        self.check(member)?;
        let mut statement = self
            .db
            .prepare_cached("SELECT * FROM items ORDER BY id LIMIT ?1")?;
        Ok(statement
            .query_map([MAX_ITEMS], read_item)?
            .collect::<Result<_, _>>()?)
    }

    /// Returns false if everything already was that way.
    pub fn put_item(&mut self, member: &Member, edit: &ItemEdit) -> Result<bool, Error> {
        self.check(member)?;
        if member.access != Access::EditLayout {
            return Err(Error::Denied);
        }
        if !edit.valid() {
            return Err(Error::Invalid);
        }
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let now = tx
            .query_row("SELECT * FROM items WHERE id=?1", [&edit.id], read_item)
            .optional()?;
        if now.as_ref().is_some_and(|item| edit.already(item)) {
            return Ok(false);
        }
        if now.as_ref().map_or(0, |item| item.revision) != edit.base {
            return Err(Error::Conflict);
        }
        if edit.gentle && now.as_ref().is_some_and(|item| item.source.is_some()) {
            return Err(Error::Occupied);
        }
        if !tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM projects WHERE name=?1)",
            [&edit.project],
            |row| row.get::<_, bool>(0),
        )? {
            return Err(Error::Missing);
        }
        if now.is_none()
            && tx.query_row("SELECT COUNT(*) FROM items", [], |row| {
                row.get::<_, usize>(0)
            })? >= MAX_ITEMS
        {
            return Err(Error::Full);
        }
        let [x, y, z] = edit.pose.position_mm;
        tx.execute(
            "INSERT OR REPLACE INTO items(id,project,kind,look,view,source,ref,path,mark,x,y,z,yaw,revision)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14)",
            params![
                edit.id,
                edit.project,
                edit.kind,
                edit.look,
                edit.view,
                edit.source.as_ref().map(|source| source.kind.as_str()),
                edit.source.as_ref().map(|source| &source.name),
                edit.source.as_ref().and_then(|source| source.path.as_ref()),
                edit.mark,
                x,
                y,
                z,
                edit.pose.yaw_deg,
                edit.base + 1,
            ],
        )?;
        tx.commit()?;
        Ok(true)
    }

    /// Takes the item out of the room. Nothing happens to its resource.
    pub fn remove_item(
        &mut self,
        member: &Member,
        id: &str,
        base: u64,
        gentle: bool,
    ) -> Result<bool, Error> {
        self.check(member)?;
        if member.access != Access::EditLayout {
            return Err(Error::Denied);
        }
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let now = tx
            .query_row("SELECT * FROM items WHERE id=?1", [id], read_item)
            .optional()?;
        let Some(item) = now else {
            return Ok(false);
        };
        if item.revision != base {
            return Err(Error::Conflict);
        }
        if gentle && item.source.is_some() {
            return Err(Error::Occupied);
        }
        tx.execute("DELETE FROM items WHERE id=?1", [id])?;
        tx.commit()?;
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Version, agent::ProjectEdit};

    fn world() -> (tempfile::TempDir, Agent, Member) {
        let dir = tempfile::tempdir().unwrap();
        let version = Version::new(1, 0, 0);
        let mut agent = Agent::create(&dir.path().join("world.db"), version.clone()).unwrap();
        let member = agent.join(&version, Some((7, Access::EditLayout))).unwrap();
        let room = ProjectEdit {
            name: "shop".into(),
            room: "A".into(),
            floor: 1,
            path: String::new(),
            bare: true,
        };
        agent.save_project(&member, &room).unwrap();
        (dir, agent, member)
    }

    fn edit(id: &str, base: u64) -> ItemEdit {
        ItemEdit {
            id: id.into(),
            project: "shop".into(),
            kind: "screen".into(),
            look: "wall".into(),
            view: "space".into(),
            source: None,
            mark: None,
            pose: Pose {
                position_mm: [1, 0, -2],
                yaw_deg: 90,
            },
            base,
            gentle: false,
        }
    }

    fn folder(path: &str) -> Option<Source> {
        Some(Source {
            kind: SourceKind::Folder,
            name: "shop".into(),
            path: Some(path.into()),
        })
    }

    #[test]
    fn an_item_is_placed_connected_moved_and_removed() {
        let (_dir, mut agent, member) = world();
        assert_eq!(agent.put_item(&member, &edit("a", 0)), Ok(true));
        // The reply was lost, the client sends the same again.
        assert_eq!(agent.put_item(&member, &edit("a", 0)), Ok(false));
        let mut next = edit("a", 1);
        next.source = folder("/opt/shop");
        next.mark = Some(25 << 30);
        assert_eq!(agent.put_item(&member, &next), Ok(true));
        let item = agent.items(&member).unwrap().remove(0);
        assert!(item.valid());
        assert_eq!((item.revision, &item.source), (2, &next.source));
        // Someone who saw only the first state must not undo the second.
        let mut late = edit("a", 1);
        late.pose.yaw_deg = 0;
        assert_eq!(agent.put_item(&member, &late), Err(Error::Conflict));
        assert_eq!(
            agent.remove_item(&member, "a", 1, false),
            Err(Error::Conflict)
        );
        assert_eq!(agent.remove_item(&member, "a", 2, false), Ok(true));
        assert_eq!(agent.remove_item(&member, "a", 2, false), Ok(false));
        assert!(agent.items(&member).unwrap().is_empty());
    }

    #[test]
    fn an_ai_connects_free_items_and_never_touches_connected_ones() {
        let (_dir, mut agent, member) = world();
        agent.put_item(&member, &edit("a", 0)).unwrap();
        let mut bind = edit("a", 1);
        bind.gentle = true;
        bind.source = folder("/opt/shop");
        assert_eq!(agent.put_item(&member, &bind), Ok(true));
        bind.base = 2;
        bind.source = folder("/opt/other");
        assert_eq!(agent.put_item(&member, &bind), Err(Error::Occupied));
        bind.source = None;
        assert_eq!(agent.put_item(&member, &bind), Err(Error::Occupied));
        assert_eq!(
            agent.remove_item(&member, "a", 2, true),
            Err(Error::Occupied)
        );
        // A person still decides.
        bind.gentle = false;
        assert_eq!(agent.put_item(&member, &bind), Ok(true));
        assert_eq!(agent.remove_item(&member, "a", 3, true), Ok(true));
    }

    #[test]
    fn rooms_limits_and_rights() {
        let (_dir, mut agent, member) = world();
        let viewer = agent
            .join(&Version::new(1, 0, 0), Some((8, Access::View)))
            .unwrap();
        assert_eq!(agent.put_item(&viewer, &edit("a", 0)), Err(Error::Denied));
        assert_eq!(
            agent.remove_item(&viewer, "a", 0, false),
            Err(Error::Denied)
        );
        let mut lost = edit("a", 0);
        lost.project = "nowhere".into();
        assert_eq!(agent.put_item(&member, &lost), Err(Error::Missing));
        for source in [
            folder("relative"),
            folder("/a\u{1b}[2J"),
            Some(Source {
                kind: SourceKind::Compose,
                name: "shop/web".into(),
                path: None,
            }),
        ] {
            let mut bad = edit("a", 0);
            bad.source = source;
            assert_eq!(agent.put_item(&member, &bad), Err(Error::Invalid));
        }
        for k in 0..MAX_ITEMS {
            agent.put_item(&member, &edit(&format!("i{k}"), 0)).unwrap();
        }
        assert_eq!(agent.put_item(&member, &edit("one", 0)), Err(Error::Full));
        // A full world can still be rearranged.
        let mut moved = edit("i0", 1);
        moved.pose.yaw_deg = 1;
        assert_eq!(agent.put_item(&member, &moved), Ok(true));
        agent.remove_project(&member, "shop").unwrap();
        assert!(agent.items(&member).unwrap().is_empty());
    }
}
