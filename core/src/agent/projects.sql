-- Format 2. Projects are described by editors, stages come from reports.
CREATE TABLE projects (
    name TEXT PRIMARY KEY,
    room TEXT NOT NULL,
    floor INTEGER NOT NULL,
    path TEXT NOT NULL,
    active TEXT,
    release TEXT,
    stage TEXT CHECK (stage IN ('queued','applying','checking','healthy','failed')),
    changed_at INTEGER,
    CHECK ((release IS NULL) = (stage IS NULL) AND (stage IS NULL) = (changed_at IS NULL))
) STRICT;
PRAGMA user_version=2;
