// SPDX-License-Identifier: MPL-2.0
//! What [`super`] keeps between its calls: `ready.sqlite` next to the
//! provider cache, as disposable as that. Not in the library: it is no
//! data of the person, and a big delivery does not hold the library.

use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::time::Duration;

use pa_library::rusqlite::{Connection, OptionalExtension, params};

use super::{Fact, lives};
use crate::Error;

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS facts (
    source TEXT    NOT NULL,
    path   TEXT    NOT NULL,
    id     INTEGER NOT NULL,
    mtime  INTEGER NOT NULL,
    body   TEXT    NOT NULL,
    PRIMARY KEY (source, path)
) STRICT, WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS facts_id ON facts (id);
-- What the file of a device in the cloud or the folder holds.
CREATE TABLE IF NOT EXISTS there (
    place  TEXT    NOT NULL,
    device TEXT    NOT NULL,
    id     INTEGER NOT NULL,
    until  INTEGER NOT NULL,
    PRIMARY KEY (place, device, id)
) STRICT, WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS rounds (
    place TEXT PRIMARY KEY NOT NULL,
    state TEXT NOT NULL
) STRICT;
CREATE TABLE IF NOT EXISTS laid (source_id INTEGER PRIMARY KEY) STRICT;
-- Files laid out that are not on the shelves yet.
CREATE TABLE IF NOT EXISTS unshown (
    source_id INTEGER PRIMARY KEY,
    files     INTEGER NOT NULL
) STRICT;
";

pub(super) struct Store(Connection);

fn sql(v: u64) -> i64 {
    i64::try_from(v).unwrap_or(i64::MAX)
}

impl Store {
    pub(super) fn open(dir: &Path) -> Result<Self, Error> {
        let path = dir.join("ready.sqlite");
        let conn = Connection::open(&path)?;
        conn.busy_timeout(Duration::from_secs(5))?;
        let ready = conn
            .pragma_update(None, "journal_mode", "WAL")
            .and_then(|()| conn.execute_batch(SCHEMA));
        if let Err(e) = ready {
            // Damaged: nothing in it is worth a repair.
            if matches!(
                e.sqlite_error_code(),
                Some(
                    pa_library::rusqlite::ErrorCode::NotADatabase
                        | pa_library::rusqlite::ErrorCode::DatabaseCorrupt
                )
            ) {
                drop(conn);
                for end in ["", "-wal", "-shm"] {
                    let _ = std::fs::remove_file(dir.join(format!("ready.sqlite{end}")));
                }
            }
            return Err(e.into());
        }
        Ok(Self(conn))
    }

    /// Keeps `facts`; of two states of a file the newer one. Returns how
    /// many are new.
    pub(super) fn keep(&mut self, facts: &[Fact]) -> Result<usize, Error> {
        if facts.is_empty() {
            return Ok(0);
        }
        let tx = self.0.transaction()?;
        let mut new = 0;
        {
            let mut put = tx.prepare_cached(
                "INSERT INTO facts (source, path, id, mtime, body) VALUES (?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT (source, path) DO UPDATE SET id = excluded.id,
                     mtime = excluded.mtime, body = excluded.body
                 WHERE excluded.id <> facts.id AND excluded.mtime >= facts.mtime",
            )?;
            for f in facts {
                if f.path.is_empty() || f.source.is_empty() || f.size < 0 {
                    continue;
                }
                let body = serde_json::to_string(f).map_err(|e| Error::Sync(e.to_string()))?;
                let mtime = f.mtime_ms.unwrap_or(0);
                new += put.execute(params![f.source, f.path, f.id(), mtime, body])?;
            }
        }
        tx.commit()?;
        Ok(new)
    }

    pub(super) fn knows(&self, source: &str) -> Result<bool, Error> {
        Ok(self
            .0
            .prepare_cached("SELECT 1 FROM facts WHERE source = ?1")?
            .exists([source])?)
    }

    /// The facts about a source, by path.
    pub(super) fn facts(&self, source: &str) -> Result<HashMap<String, Fact>, Error> {
        let mut stmt = self
            .0
            .prepare_cached("SELECT path, body FROM facts WHERE source = ?1")?;
        let rows = stmt.query_map([source], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?;
        let mut out = HashMap::new();
        for row in rows {
            let (path, body) = row?;
            if let Ok(f) = serde_json::from_str(&body) {
                out.insert(path, f);
            }
        }
        Ok(out)
    }

    /// The ids of all facts kept.
    pub(super) fn fact_ids(&self) -> Result<HashSet<i64>, Error> {
        let mut stmt = self.0.prepare_cached("SELECT id FROM facts")?;
        Ok(stmt
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?)
    }

    /// The source was laid out and its folders were not seen yet.
    pub(super) fn laid(&self, source_id: i64) -> Result<bool, Error> {
        Ok(self
            .0
            .prepare_cached("SELECT 1 FROM laid WHERE source_id = ?1")?
            .exists([source_id])?)
    }

    pub(super) fn set_laid(&self, source_id: i64, laid: bool) -> Result<(), Error> {
        let sql = if laid {
            "INSERT OR IGNORE INTO laid (source_id) VALUES (?1)"
        } else {
            "DELETE FROM laid WHERE source_id = ?1"
        };
        self.0.execute(sql, [source_id])?;
        if !laid {
            self.set_shown(source_id)?;
        }
        Ok(())
    }

    /// `files` more of the source are laid out and not recognized yet.
    pub(super) fn add_unshown(&self, source_id: i64, files: usize) -> Result<(), Error> {
        self.0.execute(
            "INSERT INTO unshown (source_id, files) VALUES (?1, ?2)
             ON CONFLICT (source_id) DO UPDATE SET files = files + excluded.files",
            params![source_id, i64::try_from(files).unwrap_or(i64::MAX)],
        )?;
        Ok(())
    }

    /// How many files of the source wait to be recognized.
    pub(super) fn unshown(&self, source_id: i64) -> Result<usize, Error> {
        let files: Option<i64> = self
            .0
            .query_row(
                "SELECT files FROM unshown WHERE source_id = ?1",
                [source_id],
                |r| r.get(0),
            )
            .optional()?;
        Ok(usize::try_from(files.unwrap_or(0)).unwrap_or(0))
    }

    pub(super) fn set_shown(&self, source_id: i64) -> Result<(), Error> {
        self.0
            .execute("DELETE FROM unshown WHERE source_id = ?1", [source_id])?;
        Ok(())
    }

    pub(super) fn round(&self, place: &str) -> Result<Option<String>, Error> {
        Ok(self
            .0
            .query_row("SELECT state FROM rounds WHERE place = ?1", [place], |r| {
                r.get(0)
            })
            .optional()?)
    }

    pub(super) fn set_round(&self, place: &str, state: &str) -> Result<(), Error> {
        self.0.execute(
            "INSERT INTO rounds (place, state) VALUES (?1, ?2)
             ON CONFLICT (place) DO UPDATE SET state = excluded.state",
            [place, state],
        )?;
        Ok(())
    }

    /// The file of `device` at `place` is gone or another one; `None`: of
    /// every device.
    pub(super) fn forget_there(&self, place: &str, device: Option<&str>) -> Result<(), Error> {
        self.0.execute(
            "DELETE FROM there WHERE place = ?1 AND (?2 IS NULL OR device = ?2)",
            params![place, device],
        )?;
        Ok(())
    }

    pub(super) fn add_there(
        &mut self,
        place: &str,
        device: &str,
        items: &[(i64, u64)],
    ) -> Result<(), Error> {
        let tx = self.0.transaction()?;
        {
            let mut put = tx.prepare_cached(
                "INSERT INTO there (place, device, id, until) VALUES (?1, ?2, ?3, ?4)
                 ON CONFLICT (place, device, id) DO UPDATE SET until = max(until, excluded.until)",
            )?;
            for (id, until) in items {
                put.execute(params![place, device, id, sql(*until)])?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    /// What the files at `place` hold that is still good.
    pub(super) fn there(&self, place: &str, now: u64) -> Result<HashSet<i64>, Error> {
        let mut stmt = self
            .0
            .prepare_cached("SELECT id, until FROM there WHERE place = ?1")?;
        let rows = stmt.query_map([place], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?)))?;
        let mut out = HashSet::new();
        for row in rows {
            let (id, until) = row?;
            if lives(u64::try_from(until).unwrap_or(0), now) {
                out.insert(id);
            }
        }
        Ok(out)
    }

    /// The ids in the file of `device` at `place`, good or not.
    pub(super) fn there_of(&self, place: &str, device: &str) -> Result<Vec<(i64, u64)>, Error> {
        let mut stmt = self
            .0
            .prepare_cached("SELECT id, until FROM there WHERE place = ?1 AND device = ?2")?;
        let rows = stmt.query_map([place, device], |r| {
            Ok((r.get(0)?, u64::try_from(r.get::<_, i64>(1)?).unwrap_or(0)))
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }
}
