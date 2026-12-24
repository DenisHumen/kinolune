-- SPDX-License-Identifier: MPL-2.0
--
-- META-043: which provider each field of a title's card came from.
-- One row per field; rewritten by the metadata run with the field.
CREATE TABLE work_field_sources (
    work_id  INTEGER NOT NULL REFERENCES works (id) ON DELETE CASCADE,
    field    TEXT    NOT NULL CHECK (field IN ('title', 'year', 'runtime', 'overview', 'genres',
                                               'people', 'poster', 'backdrop')),
    -- tmdb, anilist, shikimori, wikidata, wikipedia, commons, tvmaze…
    provider TEXT    NOT NULL CHECK (provider <> '' AND provider NOT GLOB '*[^a-z0-9_]*'),
    -- Page of the source, for the link of the credit.
    url      TEXT,
    -- What the licence asks to name: `Author · CC BY-SA 4.0`.
    credit   TEXT,
    -- Sources that gave the same value, this one included.
    agreed   INTEGER NOT NULL DEFAULT 1 CHECK (agreed >= 1),
    PRIMARY KEY (work_id, field)
) STRICT, WITHOUT ROWID;
