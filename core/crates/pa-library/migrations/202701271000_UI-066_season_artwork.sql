-- SPDX-License-Identifier: MPL-2.0
-- UI-066: the poster and backdrop of one season of a show or anime.
--
-- TMDB `/tv/{id}/season/{n}` has its own `poster_path`; an anime season
-- that is a separate AniList entry (a sequel) has that entry's cover. The
-- show page swaps the hero to the selected season's art; without any here
-- it falls back to a still of one of the season's episodes, then to the
-- work's own art (`artwork`). Written by the metadata run, a cache of the
-- device: never synced. Seasons are keyed by `episodes.season_number`
-- (the `seasons` table is not filled).

CREATE TABLE season_artwork (
    id            INTEGER PRIMARY KEY,
    work_id       INTEGER NOT NULL REFERENCES works (id) ON DELETE CASCADE,
    -- 0 = specials.
    season_number INTEGER NOT NULL CHECK (season_number >= 0),
    kind          TEXT    NOT NULL CHECK (kind IN ('poster', 'backdrop')),
    -- tmdb, anilist, shikimori…
    provider      TEXT    NOT NULL CHECK (provider <> '' AND provider NOT GLOB '*[^a-z0-9_]*'),
    url           TEXT    NOT NULL CHECK (url <> ''),
    -- ISO 639-1 of text on the image; '' if none or unknown.
    lang          TEXT    NOT NULL DEFAULT '',
    -- Lower is preferred.
    priority      INTEGER NOT NULL DEFAULT 0,
    UNIQUE (work_id, season_number, kind, provider)
) STRICT;
