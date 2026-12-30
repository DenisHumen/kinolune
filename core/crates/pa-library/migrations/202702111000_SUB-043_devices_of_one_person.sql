-- SPDX-License-Identifier: MPL-2.0
--
-- SUB-043: devices of one person find each other (ADR-0263).
--
-- source_removed      a synced source that was deleted: its address and
--                     account until the `source.delete` op is recorded,
--                     then only the short hashed `mark` of them. A device that joins later
--                     and has the same share of its own is told by the mark.
-- source_left_here    own sources the family removed before this device
--                     joined: they stay on this device only until the user
--                     decides («Убрать и здесь» / «Оставить»).
-- family_refused      devices the user answered «Нет, не я»: by signing key.
--                     `value` JSON {name, kind, at_ms}, NULL: taken back.
--                     Last writer wins by `stamp`, as in `ui_setting_sync`.
-- sync_cloud_choice   what the user said about cloud sync, at most one row:
--                     `on`, `off`, `ask` (an install from before this table:
--                     it may have been switched off) or `auto`.
--
-- Expand only (LIB-002).

CREATE TABLE source_removed (
    sync_id  TEXT PRIMARY KEY CHECK (sync_id <> ''),
    kind     TEXT,
    uri      TEXT,
    username TEXT,
    mark     TEXT CHECK (length(mark) = 8)
) STRICT;

CREATE TRIGGER sources_removed_address BEFORE DELETE ON sources
WHEN old.sync_mode > 0 AND old.sync_id IS NOT NULL
BEGIN
    INSERT INTO source_removed (sync_id, kind, uri, username)
    VALUES (old.sync_id, old.kind, old.uri, old.username)
    ON CONFLICT (sync_id) DO UPDATE SET kind = excluded.kind, uri = excluded.uri,
        username = excluded.username, mark = NULL;
END;

CREATE TABLE source_left_here (
    source_id  INTEGER PRIMARY KEY REFERENCES sources (id) ON DELETE CASCADE,
    kept       INTEGER NOT NULL DEFAULT 0 CHECK (kept IN (0, 1))
) STRICT;

CREATE TABLE family_refused (
    key    TEXT PRIMARY KEY CHECK (length(key) = 64),
    value  TEXT CHECK (json_valid(value)),
    stamp  TEXT NOT NULL CHECK (json_valid(stamp))
) STRICT;

CREATE TABLE sync_cloud_choice (
    id      INTEGER PRIMARY KEY CHECK (id = 1),
    choice  TEXT NOT NULL CHECK (choice IN ('auto', 'on', 'off', 'ask'))
) STRICT;

INSERT INTO sync_cloud_choice (id, choice)
SELECT 1, CASE
    WHEN EXISTS (SELECT 1 FROM sync_cloud) THEN 'on'
    WHEN EXISTS (SELECT 1 FROM sources) THEN 'ask'
    ELSE 'auto'
END;
