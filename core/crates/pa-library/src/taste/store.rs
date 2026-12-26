// SPDX-License-Identifier: MPL-2.0
//! The file the recommendations keep: `taste/taste.db` next to the library
//! database, and never inside it (docs/design/recommendations.md §2).
//!
//! The library database is copied every day ([`crate::backups`]) and goes
//! into the system backups of phones; what a person watches at night must do
//! neither. So the journal has a file of its own, in a folder the apps keep
//! out of system backups. Profiles are named by `profiles.sync_id`: a number
//! of a deleted profile may go to somebody else.
//!
//! What is deleted is overwritten (`secure_delete`), and there is no
//! write-ahead log that would keep it.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use rusqlite::{Connection, OptionalExtension, Row, TransactionBehavior, params};

use crate::Error;

/// Plays older than this are of no use to the taste.
pub const KEEP_MS: i64 = 400 * DAY_MS;
const DAY_MS: i64 = 24 * 60 * 60 * 1000;
/// A year by a wrong clock ages nothing: plays are at most so much older
/// than the newest of them.
const CLOCK_AHEAD_MS: i64 = 60 * DAY_MS;
/// The players of the app tell every few seconds. Between reports further
/// apart nobody was watched ([`Play::report`]).
const BLIND_MS: i64 = 2 * 60_000;
/// Further back than this is a way back, not a slow start.
const WENT_BACK_MS: i64 = 30_000;
/// `PRAGMA user_version`. A file of another version starts anew.
const VERSION: i64 = 1;

const SCHEMA: &str = "
CREATE TABLE plays (
    id                INTEGER PRIMARY KEY AUTOINCREMENT,
    profile           TEXT    NOT NULL,
    media_key         TEXT    NOT NULL,
    work_key          TEXT    NOT NULL,
    series            INTEGER NOT NULL,
    started_at_ms     INTEGER NOT NULL,
    utc_offset_min    INTEGER NOT NULL,
    reported_at_ms    INTEGER NOT NULL,
    start_position_ms INTEGER NOT NULL,
    position_ms       INTEGER NOT NULL,
    furthest_ms       INTEGER NOT NULL,
    watched_ms        INTEGER NOT NULL,
    duration_ms       INTEGER,
    features          TEXT    NOT NULL
) STRICT;
CREATE INDEX plays_profile ON plays (profile, started_at_ms);
CREATE TABLE feedback (
    profile  TEXT    NOT NULL,
    work_key TEXT    NOT NULL,
    similar  INTEGER NOT NULL,
    at_ms    INTEGER NOT NULL,
    features TEXT    NOT NULL,
    PRIMARY KEY (profile, work_key)
) STRICT;
CREATE TABLE shown (
    profile  TEXT    NOT NULL,
    work_key TEXT    NOT NULL,
    days     INTEGER NOT NULL,
    last_day INTEGER NOT NULL,
    PRIMARY KEY (profile, work_key)
) STRICT;
CREATE TABLE state (
    profile       TEXT    PRIMARY KEY,
    cleared_at_ms INTEGER NOT NULL
) STRICT;
";

/// One start of the player.
#[derive(Debug, Clone, PartialEq)]
pub struct Play {
    /// 0 before it is stored.
    pub id: i64,
    /// `profiles.sync_id`.
    pub profile: String,
    /// The movie or the episode.
    pub media_key: String,
    /// The movie or the show it belongs to.
    pub work_key: String,
    pub series: bool,
    /// Unix ms.
    pub started_at_ms: i64,
    /// How far the clock on the wall was ahead of UTC then.
    pub utc_offset_min: i32,
    pub reported_at_ms: i64,
    pub start_position_ms: i64,
    pub position_ms: i64,
    /// The furthest position of this play.
    pub furthest_ms: i64,
    /// Really watched, see [`Play::report`].
    pub watched_ms: i64,
    pub duration_ms: Option<i64>,
    /// Features of the title at that time ([`super::feature`]).
    pub features: Vec<String>,
}

impl Play {
    /// Takes a position report. What was watched since the last one is the
    /// way the position went, but not more than twice the time that passed
    /// (speed ×2): seeking to the end does not make a film watched, going
    /// back does not take anything away.
    ///
    /// Media3 tells only once, at its end, and what it did in between is
    /// not known. Then a minute is worth a minute, the end counts as reached
    /// only if there was time for most of the way, and what was watched
    /// after going back is not more than where it stopped.
    pub fn report(&mut self, position_ms: i64, duration_ms: Option<i64>, at_ms: i64) {
        let position = position_ms.max(0);
        let passed = at_ms.saturating_sub(self.reported_at_ms).max(0);
        let moved = position - self.position_ms;
        let mut reached = position;
        if passed <= BLIND_MS {
            let most = passed.saturating_mul(2).saturating_add(1000);
            self.watched_ms += moved.clamp(0, most);
        } else if moved >= 0 {
            let watched = moved.min(passed);
            self.watched_ms += watched;
            if watched.saturating_mul(5) < moved.saturating_mul(4) {
                reached = self.position_ms + watched;
            }
        } else if -moved > WENT_BACK_MS {
            self.watched_ms += position.min(passed);
        }
        self.position_ms = position;
        self.furthest_ms = self.furthest_ms.max(reached);
        self.reported_at_ms = self.reported_at_ms.max(at_ms);
        if let Some(d) = duration_ms.filter(|d| *d > 0) {
            self.duration_ms = Some(d);
        }
    }
}

/// «Не интересно».
#[derive(Debug, Clone, PartialEq)]
pub struct Feedback {
    pub work_key: String,
    /// «Меньше похожего»: its features count too.
    pub similar: bool,
    pub at_ms: i64,
    pub features: Vec<String>,
}

/// How often a title was offered.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Shown {
    /// Different days it was on the screen.
    pub days: u32,
    /// The last of them ([`super::viewer_day`]).
    pub last_day: i64,
}

/// The open file.
#[derive(Debug)]
pub struct TasteStore {
    conn: Connection,
}

fn json(features: &[String]) -> String {
    serde_json::to_string(features).unwrap_or_else(|_| "[]".into())
}

fn features(json: &str) -> Vec<String> {
    serde_json::from_str(json).unwrap_or_default()
}

const PLAY_COLUMNS: &str = "id, profile, media_key, work_key, series, started_at_ms, \
    utc_offset_min, reported_at_ms, start_position_ms, position_ms, furthest_ms, watched_ms, \
    duration_ms, features";

fn play_row(r: &Row<'_>) -> rusqlite::Result<Play> {
    Ok(Play {
        id: r.get(0)?,
        profile: r.get(1)?,
        media_key: r.get(2)?,
        work_key: r.get(3)?,
        series: r.get(4)?,
        started_at_ms: r.get(5)?,
        utc_offset_min: r.get(6)?,
        reported_at_ms: r.get(7)?,
        start_position_ms: r.get(8)?,
        position_ms: r.get(9)?,
        furthest_ms: r.get(10)?,
        watched_ms: r.get(11)?,
        duration_ms: r.get(12)?,
        features: features(&r.get::<_, String>(13)?),
    })
}

impl TasteStore {
    /// Where the file of the library database `db` is.
    pub fn path_of(db: &Path) -> PathBuf {
        db.with_file_name("taste").join("taste.db")
    }

    /// Opens (creating) the file. A damaged one, or one of another version,
    /// starts anew: nothing in it was made by hand but «Не интересно».
    pub fn open(path: &Path) -> Result<Self, Error> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir).map_err(|e| io(&e))?;
            // Android has a rule in its manifest for this.
            #[cfg(target_vendor = "apple")]
            if !super::apple::keep_out_of_backups(dir) {
                // No journal rather than one that ends up in iCloud.
                let e = std::io::Error::other("the folder stays in the system backups");
                return Err(io(&e));
            }
        }
        match Self::try_open(path) {
            Ok(store) => Ok(store),
            Err(e) if is_damaged(&e) => {
                Self::wipe(path)?;
                Self::try_open(path)
            }
            Err(e) => Err(e),
        }
    }

    /// Empties the file, whatever is in it. It is not deleted: Windows would
    /// refuse while something else has it open.
    pub fn wipe(path: &Path) -> Result<(), Error> {
        let mut journal = path.as_os_str().to_owned();
        journal.push("-journal");
        for file in [path, Path::new(&journal)] {
            match std::fs::OpenOptions::new().write(true).open(file) {
                Ok(f) => f.set_len(0).map_err(|e| io(&e))?,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                Err(e) => return Err(io(&e)),
            }
        }
        Ok(())
    }

    fn try_open(path: &Path) -> Result<Self, Error> {
        let conn = Connection::open(path)?;
        let store = Self::with(conn)?;
        let ok: String = store
            .conn
            .query_row("PRAGMA quick_check(1)", [], |r| r.get(0))?;
        if ok != "ok" {
            return Err(damaged());
        }
        Ok(store)
    }

    /// For tests.
    pub fn open_in_memory() -> Result<Self, Error> {
        Self::with(Connection::open_in_memory()?)
    }

    fn with(mut conn: Connection) -> Result<Self, Error> {
        // BUG-412: `tidy` reads before it deletes.
        conn.set_transaction_behavior(TransactionBehavior::Immediate);
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        conn.pragma_update(None, "secure_delete", true)?;
        conn.pragma_update_and_check(None, "journal_mode", "TRUNCATE", |_| Ok(()))?;
        conn.pragma_update(None, "synchronous", "FULL")?;
        let version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        match version {
            VERSION => {}
            0 => {
                let tx = conn.transaction()?;
                tx.execute_batch(SCHEMA)?;
                tx.pragma_update(None, "user_version", VERSION)?;
                tx.commit()?;
            }
            _ => return Err(damaged()),
        }
        Ok(Self { conn })
    }

    /// Forgets profiles that are not in `known` and plays nobody needs any
    /// more. A box whose clock jumped years ahead forgets nothing by it.
    pub fn tidy(&mut self, known: &HashSet<String>, now_ms: i64) -> Result<(), Error> {
        let tx = self.conn.transaction()?;
        for table in ["plays", "feedback", "shown", "state"] {
            let strangers: Vec<String> = tx
                .prepare(&format!("SELECT DISTINCT profile FROM {table}"))?
                .query_map([], |r| r.get(0))?
                .collect::<Result<_, _>>()?;
            for p in strangers.iter().filter(|p| !known.contains(*p)) {
                tx.execute(&format!("DELETE FROM {table} WHERE profile = ?1"), [p])?;
            }
        }
        let newest: Option<i64> =
            tx.query_row("SELECT max(reported_at_ms) FROM plays", [], |r| r.get(0))?;
        if let Some(newest) = newest {
            let now_ms = now_ms.min(newest + CLOCK_AHEAD_MS);
            tx.execute(
                "DELETE FROM plays WHERE started_at_ms < ?1",
                [now_ms - KEEP_MS],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    /// Stores a new play; its id.
    pub fn begin(&self, p: &Play) -> Result<i64, Error> {
        if p.profile.is_empty() || p.media_key.is_empty() || p.work_key.is_empty() {
            return Err(Error::Invalid("play"));
        }
        self.conn
            .prepare_cached(
                "INSERT INTO plays (profile, media_key, work_key, series, started_at_ms,
                    utc_offset_min, reported_at_ms, start_position_ms, position_ms, furthest_ms,
                    watched_ms, duration_ms, features)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
            )?
            .execute(params![
                p.profile,
                p.media_key,
                p.work_key,
                p.series,
                p.started_at_ms,
                p.utc_offset_min,
                p.reported_at_ms,
                p.start_position_ms,
                p.position_ms,
                p.furthest_ms,
                p.watched_ms,
                p.duration_ms,
                json(&p.features),
            ])?;
        Ok(self.conn.last_insert_rowid())
    }

    /// Writes where a stored play is now. `false`: it is gone (the history
    /// was cleared meanwhile).
    pub fn save(&self, p: &Play) -> Result<bool, Error> {
        Ok(self
            .conn
            .prepare_cached(
                "UPDATE plays SET reported_at_ms = ?2, position_ms = ?3, furthest_ms = ?4,
                        watched_ms = ?5, duration_ms = ?6 WHERE id = ?1",
            )?
            .execute(params![
                p.id,
                p.reported_at_ms,
                p.position_ms,
                p.furthest_ms,
                p.watched_ms,
                p.duration_ms,
            ])?
            > 0)
    }

    /// Deletes one play.
    pub fn delete(&self, id: i64) -> Result<(), Error> {
        self.conn.execute("DELETE FROM plays WHERE id = ?1", [id])?;
        Ok(())
    }

    /// The newest play of an item.
    pub fn last(&self, profile: &str, media_key: &str) -> Result<Option<Play>, Error> {
        Ok(self
            .conn
            .query_row(
                &format!(
                    "SELECT {PLAY_COLUMNS} FROM plays WHERE profile = ?1 AND media_key = ?2
                     ORDER BY started_at_ms DESC, id DESC LIMIT 1"
                ),
                [profile, media_key],
                play_row,
            )
            .optional()?)
    }

    /// Every play of a profile, oldest first.
    pub fn plays(&self, profile: &str) -> Result<Vec<Play>, Error> {
        let mut stmt = self.conn.prepare_cached(&format!(
            "SELECT {PLAY_COLUMNS} FROM plays WHERE profile = ?1 ORDER BY started_at_ms, id"
        ))?;
        let rows = stmt.query_map([profile], play_row)?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    /// Writes «Не интересно» (again: replaces it).
    pub fn dislike(&self, profile: &str, f: &Feedback) -> Result<(), Error> {
        self.conn.execute(
            "INSERT OR REPLACE INTO feedback (profile, work_key, similar, at_ms, features)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![profile, f.work_key, f.similar, f.at_ms, json(&f.features)],
        )?;
        Ok(())
    }

    /// Takes «Не интересно» of these keys back, or of all titles with
    /// `None`; how many there were.
    pub fn undislike(&self, profile: &str, work_keys: Option<&[String]>) -> Result<usize, Error> {
        let Some(keys) = work_keys else {
            return Ok(self
                .conn
                .execute("DELETE FROM feedback WHERE profile = ?1", [profile])?);
        };
        let mut n = 0;
        for key in keys {
            n += self.conn.execute(
                "DELETE FROM feedback WHERE profile = ?1 AND work_key = ?2",
                [profile, key],
            )?;
        }
        Ok(n)
    }

    /// «Не интересно» of a profile.
    pub fn feedback(&self, profile: &str) -> Result<Vec<Feedback>, Error> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT work_key, similar, at_ms, features FROM feedback WHERE profile = ?1
             ORDER BY at_ms, work_key",
        )?;
        let rows = stmt.query_map([profile], |r| {
            Ok(Feedback {
                work_key: r.get(0)?,
                similar: r.get(1)?,
                at_ms: r.get(2)?,
                features: features(&r.get::<_, String>(3)?),
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    /// Notes that these titles were on the screen on `day`
    /// ([`super::viewer_day`]), once a day. After [`FRESH_AGAIN_DAYS`]
    /// without a show the count starts over.
    pub fn note_shown(
        &mut self,
        profile: &str,
        work_keys: &[String],
        day: i64,
    ) -> Result<(), Error> {
        let tx = self.conn.transaction()?;
        for key in work_keys {
            tx.prepare_cached(
                "INSERT INTO shown (profile, work_key, days, last_day) VALUES (?1, ?2, 1, ?3)
                 ON CONFLICT (profile, work_key) DO UPDATE SET
                    days = CASE WHEN ?3 - last_day >= ?4 THEN 1 ELSE days + 1 END,
                    last_day = ?3
                 WHERE last_day < ?3",
            )?
            .execute(params![profile, key, day, FRESH_AGAIN_DAYS])?;
        }
        tx.execute(
            "DELETE FROM shown WHERE last_day < ?1",
            [day - FRESH_AGAIN_DAYS],
        )?;
        tx.commit()?;
        Ok(())
    }

    /// What was shown to a profile.
    pub fn shown(&self, profile: &str) -> Result<HashMap<String, Shown>, Error> {
        let mut stmt = self
            .conn
            .prepare_cached("SELECT work_key, days, last_day FROM shown WHERE profile = ?1")?;
        let rows = stmt.query_map([profile], |r| {
            Ok((
                r.get(0)?,
                Shown {
                    days: r.get(1)?,
                    last_day: r.get(2)?,
                },
            ))
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    /// When the profile cleared its history.
    pub fn cleared_at(&self, profile: &str) -> Result<Option<i64>, Error> {
        Ok(self
            .conn
            .query_row(
                "SELECT cleared_at_ms FROM state WHERE profile = ?1",
                [profile],
                |r| r.get(0),
            )
            .optional()?)
    }

    /// «Очистить историю подборок»: everything of the profile goes; the time
    /// stays, so that old progress does not bring the taste back at once.
    pub fn clear(&mut self, profile: &str, at_ms: i64) -> Result<(), Error> {
        let tx = self.conn.transaction()?;
        for table in ["plays", "feedback", "shown"] {
            tx.execute(
                &format!("DELETE FROM {table} WHERE profile = ?1"),
                [profile],
            )?;
        }
        tx.execute(
            "INSERT OR REPLACE INTO state (profile, cleared_at_ms) VALUES (?1, ?2)",
            params![profile, at_ms],
        )?;
        tx.commit()?;
        Ok(())
    }

    /// Every pair of work and media key in the file, of all profiles.
    pub fn keys(&self) -> Result<HashSet<(String, String)>, Error> {
        let mut stmt = self.conn.prepare(
            "SELECT work_key, media_key FROM plays UNION SELECT work_key, '' FROM feedback
             UNION SELECT work_key, '' FROM shown",
        )?;
        let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    /// Forgets titles for every profile: they became personal media.
    pub fn forget(&mut self, keys: &[(String, String)]) -> Result<(), Error> {
        let tx = self.conn.transaction()?;
        for (work, media) in keys {
            if media.is_empty() {
                tx.execute("DELETE FROM feedback WHERE work_key = ?1", [work])?;
                tx.execute("DELETE FROM shown WHERE work_key = ?1", [work])?;
            } else {
                tx.execute(
                    "DELETE FROM plays WHERE work_key = ?1 AND media_key = ?2",
                    [work, media],
                )?;
            }
        }
        tx.commit()?;
        Ok(())
    }
}

/// A title not shown for so many days is as good as new.
pub const FRESH_AGAIN_DAYS: i64 = 14;

/// Without the path: it may be logged.
fn io(e: &std::io::Error) -> Error {
    Error::Io(format!("taste: {}", e.kind()))
}

fn damaged() -> Error {
    Error::Sqlite(rusqlite::Error::SqliteFailure(
        rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_CORRUPT),
        None,
    ))
}

/// `true` if the file itself is broken: it has to start anew.
pub fn is_damaged(e: &Error) -> bool {
    matches!(e, Error::Sqlite(e) if matches!(
        e.sqlite_error_code(),
        Some(rusqlite::ErrorCode::DatabaseCorrupt | rusqlite::ErrorCode::NotADatabase)
    ))
}
