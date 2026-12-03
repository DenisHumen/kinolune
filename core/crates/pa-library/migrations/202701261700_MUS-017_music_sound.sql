-- SPDX-License-Identifier: MPL-2.0
--
-- MUS-017: music recognised by sound (AcoustID, Chromaprint) — docs/dev/db.md
-- "Распознавание музыки по звуку". Expand-only migration.
--
-- Written by `pa_catalog::Catalog::recognize_music_by_sound`, only after
-- the user's consent. One row per audio file that was fingerprinted: the
-- fingerprint itself (so a later run needs no decoding), what AcoustID
-- answered and what the folder decision made of it. A matched file gets
-- its title, artists, album and track number written to `music_tracks`
-- (the file itself is never changed); `review` rows wait for the user.
-- A changed file (size or mtime) is fingerprinted again.

CREATE TABLE music_sound_matches (
    file_id        INTEGER PRIMARY KEY REFERENCES files (id) ON DELETE CASCADE,
    outcome        TEXT    NOT NULL CHECK (outcome IN ('matched', 'review', 'not_found', 'failed')),
    -- `files.size_bytes` and `files.mtime_ms` when fingerprinted.
    size_bytes     INTEGER NOT NULL CHECK (size_bytes >= 0),
    mtime_ms       INTEGER,
    -- Duration sent to AcoustID and the compressed Chromaprint fingerprint
    -- (URL-safe base64, as `fpcalc` prints it).
    duration_ms    INTEGER CHECK (duration_ms >= 0),
    fingerprint    TEXT,
    -- Best AcoustID track and its score.
    acoustid       TEXT,
    score          REAL    CHECK (score BETWEEN 0 AND 1),
    -- The recording and release the folder decision chose (`matched`) or
    -- would suggest (`review`); lowercase UUIDs.
    recording_mbid TEXT    CHECK (recording_mbid IS NULL
                                  OR (length(recording_mbid) = 36 AND recording_mbid NOT GLOB '*[^0-9a-f-]*')),
    release_mbid   TEXT    CHECK (release_mbid IS NULL
                                  OR (length(release_mbid) = 36 AND release_mbid NOT GLOB '*[^0-9a-f-]*')),
    -- What the suggestion would write: `{"title", "artists", "album",
    -- "album_artists", "disc", "discs", "track", "tracks", "year"}`.
    suggestion     TEXT    CHECK (suggestion IS NULL OR json_valid(suggestion)),
    -- Confidence of the folder decision, 0–1.
    confidence     REAL    CHECK (confidence BETWEEN 0 AND 1),
    -- Why the last attempt failed (`failed`).
    error          TEXT,
    checked_at_ms  INTEGER NOT NULL,
    CHECK (outcome NOT IN ('matched', 'review') OR recording_mbid IS NOT NULL)
) STRICT;

CREATE INDEX music_sound_matches_review ON music_sound_matches (outcome) WHERE outcome = 'review';
