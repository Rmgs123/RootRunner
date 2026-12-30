//! Shared, closed input vocabulary. No transport details or agent flags.
use rmcp::schemars::{self, JsonSchema};
use serde::{Deserialize, Serialize};

macro_rules! arguments {
    ($name:ident { $($key:ident: $ty:ty),* $(,)? }) => {
        #[derive(Serialize, Deserialize, JsonSchema)]
        #[serde(deny_unknown_fields)]
        pub struct $name { $(pub $key: $ty),* }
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
    kind: String,
    name: String,
    path: Option<String>,
});
arguments!(Put {
    server: u64,
    project: String,
    id: String,
    base: u64,
    kind: String,
    look: String,
    mm: [i32; 3],
    yaw: u16,
    view: Option<String>,
    source: Option<Binding>,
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
