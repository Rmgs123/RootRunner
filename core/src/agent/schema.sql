PRAGMA user_version=1;
PRAGMA application_id=0x52525731;

CREATE TABLE world (
    singleton INTEGER PRIMARY KEY CHECK (singleton=1),
    epoch INTEGER NOT NULL CHECK (epoch>0)
) STRICT;
INSERT INTO world VALUES (1, 1 + abs(random() % 9223372036854775806));

-- Each immutable movement is also its receipt, including after a lost reply.
CREATE TABLE moves (
    revision INTEGER PRIMARY KEY CHECK (revision>0),
    uid INTEGER NOT NULL,
    request TEXT NOT NULL,
    object TEXT NOT NULL,
    base INTEGER NOT NULL,
    x INTEGER NOT NULL,
    y INTEGER NOT NULL,
    z INTEGER NOT NULL,
    yaw INTEGER NOT NULL,
    UNIQUE(uid, request)
) STRICT;
-- The current layout stays cheap to read as more receipts accumulate.
CREATE TABLE placements (
    object TEXT PRIMARY KEY,
    revision INTEGER UNIQUE NOT NULL REFERENCES moves(revision)
) STRICT;
