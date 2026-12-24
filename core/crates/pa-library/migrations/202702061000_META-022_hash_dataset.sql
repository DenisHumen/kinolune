-- SPDX-License-Identifier: MPL-2.0
--
-- META-022: the open "hash -> id" dataset, as it was loaded last
-- (pa_catalog::hash_dataset). Loading a dataset replaces both tables.
--
-- hash_dataset         what a file with this hash and size is: `target` is
--                      one media key, or the keys of the episodes of the
--                      file in its order, comma-separated. An OSHash has 16
--                      hex digits, an ed2k hash 32. `ns` is the provider of
--                      the ids: a hash may have one target per provider.
-- hash_dataset_wanted  votes enough people cast for one and the same pair,
--                      while nobody has told the pair yet: this device may
--                      tell it in its next export.

CREATE TABLE hash_dataset (
    hash       TEXT    NOT NULL
               CHECK (length(hash) IN (16, 32) AND hash NOT GLOB '*[^0-9a-f]*'),
    size_bytes INTEGER NOT NULL CHECK (size_bytes > 0),
    ns         TEXT    NOT NULL CHECK (ns IN ('tmdb', 'anidb')),
    target     TEXT    NOT NULL CHECK (target <> ''),
    votes      INTEGER NOT NULL CHECK (votes > 0),
    PRIMARY KEY (hash, size_bytes, ns)
) STRICT, WITHOUT ROWID;

CREATE TABLE hash_dataset_wanted (
    vote TEXT NOT NULL PRIMARY KEY
         CHECK (length(vote) = 32 AND vote NOT GLOB '*[^0-9a-f]*')
) STRICT, WITHOUT ROWID;
