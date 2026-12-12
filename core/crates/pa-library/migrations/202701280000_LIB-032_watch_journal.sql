-- SPDX-License-Identifier: MPL-2.0
--
-- LIB-032: groundwork of on-device recommendations (ADR «Рекомендации на устройстве»).
-- Expand-only.
--
-- watch_journal  one row per play of a profile, with the moment it was
--                started in the local time of the device: hour, ISO
--                weekday (1 = Monday), weekend, season and the holiday of
--                the app's region, if any. `work_key` groups the plays of
--                one show or movie. `outcome` says whether the play was
--                finished, abandoned or left in the middle.
-- taste_weights  the taste of a profile: one weight per feature
--                (`genre:…`, `keyword:…`, `mood:…`, `director:…`,
--                `actor:…`), learned from the journal and from «Не
--                интересно».
--
-- Both tables stay on this device: never in `sync_outbox`, never read by
-- the sync, the cloud or the server code (tests/taste_on_device.rs checks
-- it). Rows belong to one profile, so a kid profile has its own journal
-- and taste; deleting the profile deletes them.

CREATE TABLE watch_journal (
    id            INTEGER PRIMARY KEY,
    profile_id    INTEGER NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    media_key     TEXT    NOT NULL CHECK (media_key <> ''),
    work_key      TEXT    NOT NULL CHECK (work_key <> ''),
    started_at_ms INTEGER NOT NULL,
    local_hour    INTEGER NOT NULL CHECK (local_hour BETWEEN 0 AND 23),
    weekday       INTEGER NOT NULL CHECK (weekday BETWEEN 1 AND 7),
    weekend       INTEGER NOT NULL CHECK (weekend IN (0, 1)),
    season        TEXT    NOT NULL CHECK (season IN ('winter', 'spring', 'summer', 'autumn')),
    holiday       TEXT    CHECK (holiday IS NULL OR holiday <> ''),
    watched_ms    INTEGER NOT NULL CHECK (watched_ms >= 0),
    duration_ms   INTEGER CHECK (duration_ms IS NULL OR duration_ms > 0),
    outcome       TEXT    NOT NULL CHECK (outcome IN ('finished', 'abandoned', 'partial'))
) STRICT;

CREATE INDEX watch_journal_recent ON watch_journal (profile_id, started_at_ms);
CREATE INDEX watch_journal_hour ON watch_journal (profile_id, local_hour);

CREATE TABLE taste_weights (
    profile_id    INTEGER NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    feature       TEXT    NOT NULL CHECK (feature <> ''),
    weight        REAL    NOT NULL,
    updated_at_ms INTEGER NOT NULL,
    PRIMARY KEY (profile_id, feature)
) STRICT, WITHOUT ROWID;
