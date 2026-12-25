-- SPDX-License-Identifier: MPL-2.0
--
-- META-044: which anime of the library belong to one franchise and when
-- each of them came out. Derived from anime-offline-database: every
-- metadata run writes the table anew, nothing here is user data.
--
-- franchise  number of the franchise in that database; the same number is
--            the same franchise, and it means nothing after the next run.
-- released   YYYYMM of the first part the work stands for; NULL if unknown.

CREATE TABLE work_franchise (
    work_id   INTEGER PRIMARY KEY REFERENCES works (id) ON DELETE CASCADE,
    franchise INTEGER NOT NULL,
    released  INTEGER CHECK (released BETWEEN 180001 AND 300012)
) STRICT;

CREATE INDEX work_franchise_order ON work_franchise (franchise, released);
