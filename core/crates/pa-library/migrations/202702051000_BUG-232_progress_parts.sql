-- SPDX-License-Identifier: MPL-2.0
--
-- BUG-232: what won each part of a title's progress, with the full stamp of
-- its op. A row of `progress` has one time for the position and the
-- "watched" mark, so the result depended on the order ops arrived in.
--
-- progress_parts  one row per profile, title and part ('position',
--                 'watched'). `profile` is `profiles.sync_id` without a
--                 foreign key: an op may come before its profile, and waits
--                 here.
--
-- Rows of the version before: the time of each part is not known, it is the
-- time of the row. A row at 0 without the mark is one marked "unwatched".

CREATE TABLE progress_parts (
    profile     TEXT    NOT NULL CHECK (profile <> ''),
    media_key   TEXT    NOT NULL CHECK (media_key <> ''),
    part        TEXT    NOT NULL CHECK (part IN ('position', 'watched')),
    wall_ms     INTEGER NOT NULL,
    counter     INTEGER NOT NULL,
    device_id   TEXT    NOT NULL,
    source_type TEXT,
    position_ms INTEGER CHECK (position_ms >= 0),
    duration_ms INTEGER CHECK (duration_ms >= 0),
    watched     INTEGER CHECK (watched IN (0, 1)),
    CHECK ((part = 'position') = (position_ms IS NOT NULL AND source_type IS NOT NULL)),
    CHECK ((part = 'watched') = (watched IS NOT NULL)),
    PRIMARY KEY (profile, media_key, part)
) STRICT, WITHOUT ROWID;

CREATE TRIGGER progress_parts_profile_deleted AFTER DELETE ON profiles
BEGIN
    DELETE FROM progress_parts WHERE profile = OLD.sync_id;
END;

INSERT INTO progress_parts (profile, media_key, part, wall_ms, counter, device_id,
                            source_type, position_ms, duration_ms)
SELECT f.sync_id, p.media_key, 'position', p.updated_at_ms, 0, p.device_id,
       p.source_type, p.position_ms, p.duration_ms
  FROM progress p JOIN profiles f ON f.id = p.profile_id
 WHERE p.position_ms <> 0 OR p.duration_ms IS NOT NULL OR p.watched = 0;

INSERT INTO progress_parts (profile, media_key, part, wall_ms, counter, device_id, watched)
SELECT f.sync_id, p.media_key, 'watched', p.updated_at_ms, 0, p.device_id, p.watched
  FROM progress p JOIN profiles f ON f.id = p.profile_id
 WHERE p.watched = 1 OR p.position_ms = 0;
