-- SPDX-License-Identifier: MPL-2.0
--
-- SUB-020: achievements of a profile (ADR-0256). Computed on this device.
--
-- achievement_unlocks  what a profile unlocked, for good: a change of the
--                      definitions or of the library takes nothing back.
--                      `quiet`: found when the profile was looked at for the
--                      first time, or unlocked on another device: no banner.
--                      `synced`: told to the other devices of the family, as
--                      a `setting.set` register of the profile (SYNC-021).
-- achievement_plays    what the player played to the end and when, by the
--                      key of `progress`. Night sessions and marathons need
--                      the time; it stays on this device.
-- achievement_profiles profiles looked at before: what they have done until
--                      then is unlocked without banners.

CREATE TABLE achievement_unlocks (
    profile_id     INTEGER NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    achievement_id TEXT    NOT NULL CHECK (length(achievement_id) BETWEEN 1 AND 64),
    unlocked_at_ms INTEGER NOT NULL,
    quiet          INTEGER NOT NULL DEFAULT 0 CHECK (quiet IN (0, 1)),
    synced         INTEGER NOT NULL DEFAULT 0 CHECK (synced IN (0, 1)),
    PRIMARY KEY (profile_id, achievement_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE achievement_plays (
    id             INTEGER PRIMARY KEY,
    profile_id     INTEGER NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    media_key      TEXT    NOT NULL CHECK (media_key <> ''),
    ended_at_ms    INTEGER NOT NULL,
    -- Of the time zone of the device then.
    utc_offset_min INTEGER NOT NULL CHECK (utc_offset_min BETWEEN -1440 AND 1440)
) STRICT;

CREATE INDEX achievement_plays_recent ON achievement_plays (profile_id, ended_at_ms);

CREATE TABLE achievement_profiles (
    profile_id    INTEGER PRIMARY KEY REFERENCES profiles (id) ON DELETE CASCADE,
    started_at_ms INTEGER NOT NULL
) STRICT;
