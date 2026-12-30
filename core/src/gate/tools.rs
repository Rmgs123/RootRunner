//! Shared, closed input vocabulary. No transport details or agent flags.
use rmcp::schemars::{self, JsonSchema};
use serde::{Deserialize, Serialize};

macro_rules! arguments {
    ($name:ident { $($(#[$about:meta])* $key:ident: $ty:ty),* $(,)? }) => {
        #[derive(Serialize, Deserialize, JsonSchema)]
        #[serde(deny_unknown_fields)]
        pub struct $name { $($(#[$about])* pub $key: $ty),* }
    };
}

arguments!(Empty {});
arguments!(Run {
    server: u64,
    command: String,
    timeout_s: Option<u16>,
});
arguments!(Rooms {
    server: u64,
    project: Option<String>,
    offset: Option<usize>,
});
arguments!(Sources {
    server: u64,
    /// Words that must all occur in kind, name, path or state.
    query: Option<String>,
    offset: Option<usize>,
});
arguments!(Create {
    server: u64,
    project: String,
    room: String,
    floor: i16,
    path: Option<String>,
});
arguments!(Binding {
    /// app, folder, unit, container, compose or process
    kind: String,
    name: String,
    /// Needed only when the name is not unique.
    path: Option<String>,
});
arguments!(Piece {
    /// [A-Za-z0-9_-], up to 64
    id: String,
    /// Revision to edit. Omit for a new item.
    base: Option<u64>,
    kind: String,
    look: String,
    /// x, y, z
    mm: [i32; 3],
    /// Step 15, default 0
    yaw: Option<u16>,
    /// Screen: log, load, state (unit, container, compose, process), space, tank (folder), app (app).
    /// Log of a process is its output file or the freshest .log in its folder.
    view: Option<String>,
    source: Option<Binding>,
});
arguments!(Put {
    server: u64,
    project: String,
    /// Up to 40, placed in order. One failure does not stop the rest.
    items: Vec<Piece>,
});
arguments!(Remove {
    server: u64,
    id: String,
    base: u64
});

#[derive(Serialize, Deserialize)]
#[serde(
    tag = "tool",
    content = "args",
    rename_all = "snake_case",
    deny_unknown_fields
)]
pub enum Call {
    Servers(Empty),
    Run(Run),
    Rooms(Rooms),
    Sources(Sources),
    RoomCreate(Create),
    ItemPut(Put),
    ItemRemove(Remove),
}

impl Call {
    pub(super) fn server(&self) -> Option<u64> {
        Some(match self {
            Self::Servers(_) => return None,
            Self::Run(a) => a.server,
            Self::Rooms(a) => a.server,
            Self::Sources(a) => a.server,
            Self::RoomCreate(a) => a.server,
            Self::ItemPut(a) => a.server,
            Self::ItemRemove(a) => a.server,
        })
    }

    pub(super) fn changes(&self) -> bool {
        matches!(
            self,
            Self::Run(_) | Self::RoomCreate(_) | Self::ItemPut(_) | Self::ItemRemove(_)
        )
    }
}
