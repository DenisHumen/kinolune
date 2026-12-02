-- SPDX-License-Identifier: MPL-2.0
--
-- META-011 (ADR-NNNN-anidb-account): files recognised by their ed2k hash
-- through AniDB's UDP API with the user's own account. Expand-only
-- (LIB-002).
--
-- anidb_files     what AniDB answered for one (ed2k, size): the file, anime
--                 and episode ids, the episode number (`05`, `S1`) and the
--                 anime's name, type and first year; `aid IS NULL`: AniDB
--                 does not know the file (asked again after 30 days). Keyed
--                 by content, so a file is never asked twice, also after a
--                 rescan or a move. Not synced; no file name is stored.
-- match_notices   what the user is told about: a file whose name said one
--                 work and whose hash (AniDB) another — the hash won.
--                 `old_title` is the work the name gave, `new_title` the
--                 one AniDB named; `seen_at_ms` is set when the user has
--                 seen it.
-- anidb_client    the pause of the AniDB client (a ban `555`, server busy,
--                 lost replies) that must outlive a restart of the app or
--                 server: nothing is sent to AniDB before `paused_until_s`.

CREATE TABLE anidb_files (
    ed2k          TEXT    NOT NULL
                  CHECK (length(ed2k) = 32 AND ed2k NOT GLOB '*[^0-9a-f]*'),
    size_bytes    INTEGER NOT NULL CHECK (size_bytes >= 0),
    checked_at_ms INTEGER NOT NULL,
    fid           INTEGER CHECK (fid > 0),
    aid           INTEGER CHECK (aid > 0),
    eid           INTEGER CHECK (eid > 0),
    gid           INTEGER CHECK (gid >= 0),
    epno          TEXT,
    anime_title   TEXT,
    anime_type    TEXT,
    year          INTEGER CHECK (year BETWEEN 1800 AND 3000),
    PRIMARY KEY (ed2k, size_bytes),
    CHECK ((aid IS NULL) = (anime_title IS NULL))
) STRICT;

CREATE TABLE match_notices (
    id            INTEGER PRIMARY KEY,
    file_id       INTEGER NOT NULL REFERENCES files (id) ON DELETE CASCADE,
    kind          TEXT    NOT NULL CHECK (kind IN ('hash_over_title')),
    provider      TEXT    NOT NULL CHECK (provider <> '' AND provider NOT GLOB '*[^a-z0-9_]*'),
    ext_id        TEXT    NOT NULL CHECK (ext_id <> ''),
    old_title     TEXT,
    new_title     TEXT    NOT NULL CHECK (new_title <> ''),
    created_at_ms INTEGER NOT NULL,
    seen_at_ms    INTEGER
) STRICT;

CREATE INDEX match_notices_unseen ON match_notices (created_at_ms) WHERE seen_at_ms IS NULL;
CREATE INDEX match_notices_file ON match_notices (file_id);

CREATE TABLE anidb_client (
    one            INTEGER PRIMARY KEY CHECK (one = 1),
    paused_until_s INTEGER NOT NULL CHECK (paused_until_s >= 0),
    reason         TEXT    NOT NULL DEFAULT ''
) STRICT;
