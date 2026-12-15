-- SPDX-License-Identifier: MPL-2.0
--
-- SUB-012: sync through our cloud (Kinolune+). The cloud holds the same
-- per-device journals as a shared folder (`pa_sync::folder`), with every op
-- line sealed with the family key (`Folder::with_seal`): the server keeps
-- ciphertext only.
--
-- sync_cloud          on/off and status; at most one row. `cursors` is the
--                     JSON of `pa_sync::folder::Cursors`; `snapshot_size`
--                     the size of the own journal after its last compaction.
-- sync_cloud_outbox   own ops not in the cloud yet, filled by a trigger from
--                     `sync_outbox` while cloud sync is on (like the folder).
--
-- Expand only (LIB-002).

CREATE TABLE sync_cloud (
    id             INTEGER PRIMARY KEY CHECK (id = 1),
    cursors        TEXT    NOT NULL DEFAULT '{}' CHECK (json_valid(cursors)),
    snapshot_size  INTEGER NOT NULL DEFAULT 0 CHECK (snapshot_size >= 0),
    enabled_at_ms  INTEGER NOT NULL,
    last_sync_ms   INTEGER,
    last_error     TEXT,
    devices        INTEGER NOT NULL DEFAULT 0 CHECK (devices >= 0),
    read_only      INTEGER NOT NULL DEFAULT 0 CHECK (read_only IN (0, 1)),
    skipped        INTEGER NOT NULL DEFAULT 0 CHECK (skipped >= 0)
) STRICT;

CREATE TABLE sync_cloud_outbox (
    seq      INTEGER PRIMARY KEY,
    op_id    TEXT    NOT NULL UNIQUE CHECK (length(op_id) = 36),
    -- pa_model::Versioned<pa_sync::Op> as JSON, as in sync_outbox.
    payload  TEXT    NOT NULL CHECK (json_valid(payload))
) STRICT;

CREATE TRIGGER sync_cloud_outbox_fill AFTER INSERT ON sync_outbox
WHEN EXISTS (SELECT 1 FROM sync_cloud)
BEGIN
    INSERT OR IGNORE INTO sync_cloud_outbox (op_id, payload)
    VALUES (NEW.op_id, NEW.payload);
END;
