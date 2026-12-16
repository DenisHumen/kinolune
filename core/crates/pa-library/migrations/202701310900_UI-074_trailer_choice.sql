-- SPDX-License-Identifier: MPL-2.0
-- UI-074: which internet trailer a movie or show page plays.
--
-- TMDB lists the videos of a title; the pick (pa-trailers) is kept here, so
-- the page knows its trailer at once and without the network. Only the id of
-- the video at YouTube or Vimeo is stored, never the video (their terms). A
-- row with an empty `video_key` says "TMDB has none". A cache of the device:
-- never synced, and gone with the title.

CREATE TABLE trailer_choice (
    work_id       INTEGER NOT NULL REFERENCES works (id) ON DELETE CASCADE,
    -- Languages it was picked for, best first (`ru,ja,en`).
    languages     TEXT    NOT NULL,
    -- The title at TMDB it was picked for: a corrected match asks again.
    tmdb_id       INTEGER NOT NULL,
    site          TEXT    NOT NULL DEFAULT '' CHECK (site IN ('', 'youtube', 'vimeo')),
    video_key     TEXT    NOT NULL DEFAULT '',
    name          TEXT    NOT NULL DEFAULT '',
    -- ISO 639-1; '' if unknown.
    lang          TEXT    NOT NULL DEFAULT '',
    video_type    TEXT    NOT NULL DEFAULT '' CHECK (video_type IN ('', 'trailer', 'teaser', 'clip')),
    checked_at_ms INTEGER NOT NULL,
    PRIMARY KEY (work_id, languages),
    CHECK ((site = '') = (video_key = ''))
) STRICT;
