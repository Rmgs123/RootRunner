-- Format 3. Rooms that people furnish themselves, and what stands in them.
ALTER TABLE projects ADD COLUMN bare INTEGER NOT NULL DEFAULT 0 CHECK (bare IN (0,1));
CREATE TABLE items (
    id TEXT PRIMARY KEY,
    project TEXT NOT NULL REFERENCES projects(name) ON DELETE CASCADE,
    kind TEXT NOT NULL,
    look TEXT NOT NULL,
    view TEXT NOT NULL,
    -- The bound resource. An item without one is free to be connected.
    source TEXT,
    ref TEXT,
    path TEXT,
    mark INTEGER,
    x INTEGER NOT NULL,
    y INTEGER NOT NULL,
    z INTEGER NOT NULL,
    yaw INTEGER NOT NULL,
    revision INTEGER NOT NULL CHECK (revision>0),
    CHECK ((source IS NULL) = (ref IS NULL))
) STRICT;
CREATE INDEX items_project ON items(project);
PRAGMA user_version=3;
