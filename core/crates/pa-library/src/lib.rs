// SPDX-License-Identifier: MPL-2.0
//! Media library storage of the project_alpha core.
//!
//! One SQLite schema for clients and the media server (docs/dev/db.md,
//! ADR-0013). This crate owns the schema, its migrations and the connection
//! setup; queries are added by the tasks that need them: [`progress`]
//! (playback state, history, "Continue watching", Up Next; LIB-011),
//! [`music`] (artists, albums, tracks, genres; MUS-001), [`twitch`]
//! (streamers, favourites, VODs, clips, chapters, saved files, search;
//! TWI-007), [`search`] (FTS5 search over the whole library; LIB-008) and
//! [`groups`] (structural folder groups: discs, parts, extras, sidecars;
//! LIB-007), [`views`] (per-view preferences, smart shelves and work
//! genres; LIB-009), [`lists`] (favorites, collections, playlists and
//! default versions; LIB-010), [`profiles`] (profiles, PINs and
//! parental-control filters; LIB-012) and [`skip`] (intro, recap and
//! credits segments and their analysis; PLAY-011) and [`fingerprints`]
//! (ed2k bookkeeping and moved files; LIB-004) and [`key_links`] (keys
//! other devices say are one item; SYNC-004) and [`labels`] (the user's
//! own categories, tags and star ratings; LIB-022) and [`personal`]
//! (personal media libraries with locks, never recognized; UI-025) and
//! [`taste`] (on-device watch journal, taste and the `Recommender` seam;
//! LIB-032) and [`twitch_chat`] (the user's Twitch conversations and the
//! recent chat; TWI-053).
//!
//! ```
//! let conn = pa_library::open_in_memory().unwrap();
//! let profiles: i64 = conn
//!     .query_row("SELECT count(*) FROM profiles", [], |r| r.get(0))
//!     .unwrap();
//! assert_eq!(profiles, 1); // the default profile
//! ```

pub mod backups;
pub mod closed;
mod container;
pub mod fingerprints;
pub mod genre;
pub mod groups;
pub mod key_links;
pub mod labels;
pub mod lists;
mod migrations;
pub mod music;
pub mod nested_sources;
pub mod personal;
pub mod profiles;
pub mod progress;
pub mod progress_parts;
pub mod repair;
pub mod same_files;
pub mod search;
pub mod skip;
pub mod taste;
pub mod twitch;
pub mod twitch_chat;
pub mod views;

use std::fmt;
use std::path::Path;
use std::time::{Duration, Instant};

pub use migrations::{MIGRATIONS, MigrationFile};
pub use repair::{
    Opened, RepairReport, Restored, file_problems, open_known, open_repairing, pre_migration_copy,
    quick_check, repair_file, repair_open, restore_pre_migration,
};
pub use rusqlite;

use rusqlite::config::DbConfig;
use rusqlite::{Connection, ErrorCode, MAIN_DB, OpenFlags, TransactionBehavior};

/// Checksums of seven released migrations whose comments were edited on
/// main for a few hours (2026-12-04, ADR numbers in place of `ADR-NNNN`,
/// shipped in 0.1.0-alpha.25). The SQL is the same, so a database that
/// applied the edited text is accepted and its checksum is set back to the
/// canonical one; any other mismatch still refuses to open.
const COMMENT_ONLY_EDITS: [(i64, &str); 7] = [
    (202611201000, "78004d0d0b45594b"),
    (202611231000, "576a637d51f4cc6c"),
    (202611241000, "09a19665050815a8"),
    (202611241001, "f4b6748b824e4942"),
    (202611300000, "ea864433839c449d"),
    (202612030000, "89233cf2e66450bd"),
    (202701200000, "6d1a596ddb91ca04"),
];

fn comment_only_edit(version: i64, checksum: &str) -> bool {
    COMMENT_ONLY_EDITS
        .iter()
        .any(|(v, c)| *v == version && *c == checksum)
}

/// Name of the migration history table (version, name, applied_on, checksum).
pub const HISTORY_TABLE: &str = "pa_schema_history";

/// How long a writer waits for a lock held by another connection.
pub const BUSY_TIMEOUT: Duration = Duration::from_secs(5);

/// Tables of the pa_library v0 database (Dart, release 0.1). See
/// [`is_legacy_v0`] and docs/dev/db.md §"Переход с pa_library v0".
pub const LEGACY_V0_TABLES: [&str; 5] = ["items", "progress", "settings", "sources", "tmdb_cache"];

/// Error of the library: opening, migrating or querying the database.
#[derive(Debug)]
pub enum Error {
    Sqlite(rusqlite::Error),
    /// An argument or a stored value is not acceptable (unknown profile,
    /// invalid media key, bad thresholds).
    Invalid(&'static str),
    /// The sync sink ([`progress::ProgressSink`]) failed; the local change
    /// was rolled back.
    Sync(Box<dyn std::error::Error + Send + Sync>),
    /// An applied migration was edited: its checksum no longer matches the
    /// history. Never edit an applied file; add a new migration.
    ChecksumMismatch {
        version: i64,
    },
    /// The file has tables but no migration history: it is not ours (for
    /// example a pa_library v0 database). Nothing was changed.
    ForeignDatabase {
        legacy_v0: bool,
    },
    /// The database has an applied migration this build does not know, older
    /// than the newest one it knows: histories diverged.
    UnknownMigration {
        version: i64,
    },
    /// A migration of this build is older than the newest applied one but was
    /// never applied (merged out of order). Rename it to a newer timestamp.
    OutOfOrder {
        version: i64,
    },
    /// A file operation around the database failed (the repair of a
    /// damaged file, BUG-076).
    Io(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Sqlite(e) => write!(f, "sqlite: {e}"),
            Self::Invalid(what) => write!(f, "invalid {what}"),
            Self::Sync(e) => write!(f, "sync: {e}"),
            Self::ChecksumMismatch { version } => {
                write!(
                    f,
                    "applied migration {version} was edited (checksum mismatch)"
                )
            }
            Self::ForeignDatabase { legacy_v0: true } => {
                f.write_str("database is a pa_library v0 file; import it instead of migrating")
            }
            Self::ForeignDatabase { legacy_v0: false } => {
                f.write_str("database has tables but no migration history")
            }
            Self::UnknownMigration { version } => {
                write!(f, "applied migration {version} is unknown to this build")
            }
            Self::OutOfOrder { version } => {
                write!(f, "migration {version} is older than the applied schema")
            }
            Self::Io(e) => write!(f, "file: {e}"),
        }
    }
}

impl std::error::Error for Error {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Sqlite(e) => Some(e),
            Self::Sync(e) => Some(e.as_ref()),
            _ => None,
        }
    }
}

impl From<rusqlite::Error> for Error {
    fn from(e: rusqlite::Error) -> Self {
        Self::Sqlite(e)
    }
}

/// Result of [`migrate`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MigrationReport {
    /// Versions applied by this call, oldest first.
    pub applied: Vec<i64>,
    /// Newest migration version in the database after the call.
    pub db_version: i64,
    /// True if the database was migrated by a newer build. Expand→contract
    /// (LIB-002) keeps it readable by this build one version back.
    pub db_is_newer: bool,
}

/// Opens (creating if needed) a library database file, configures the
/// connection, migrates it to the latest schema and activates the most
/// recently used profile ([`profiles::activate_recent`]).
///
/// On iPhone, iPad and Apple TV folders of the app follow it to the place a
/// new version gets (BUG-215).
pub fn open(path: impl AsRef<Path>) -> Result<Connection, Error> {
    let path = path.as_ref();
    let mut conn = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_CREATE
            | OpenFlags::SQLITE_OPEN_NO_MUTEX
            | OpenFlags::SQLITE_OPEN_URI,
    )?;
    configure(&mut conn)?;
    use_wal(&conn)?;
    migrate(&mut conn)?;
    container::follow(&conn, &path.to_string_lossy())?;
    // TWI-053: after a rollback the lines the user deleted since go again.
    twitch_chat::reapply(&conn, path)?;
    profiles::activate_recent(&conn)?;
    Ok(conn)
}

/// Switches the file to the write-ahead log; a file that has it stays as it
/// is. Of several connections that switch a new file at the same moment
/// SQLite refuses all but one at once, without the busy timeout (BUG-412).
fn use_wal(conn: &Connection) -> rusqlite::Result<()> {
    let start = Instant::now();
    loop {
        match conn.pragma_update(None, "journal_mode", "WAL") {
            Err(e)
                if e.sqlite_error_code() == Some(ErrorCode::DatabaseBusy)
                    && start.elapsed() < BUSY_TIMEOUT =>
            {
                std::thread::sleep(Duration::from_millis(10));
            }
            done => return done,
        }
    }
}

/// Opens a migrated in-memory database (tests, previews).
pub fn open_in_memory() -> Result<Connection, Error> {
    let mut conn = Connection::open_in_memory()?;
    configure(&mut conn)?;
    migrate(&mut conn)?;
    profiles::activate_recent(&conn)?;
    Ok(conn)
}

/// Per-connection settings. Every connection to a library database must
/// have them: foreign keys are off by default in SQLite.
///
/// BUG-412: `transaction()` and `unchecked_transaction()` of a connection
/// that can write take the write lock at once (`BEGIN IMMEDIATE`). Nearly
/// all of them read before they write, and SQLite refuses a read that turns
/// into a write after another connection wrote, without the busy timeout.
/// So they are for writing: a read alone needs no transaction, or a
/// read-only connection, where it stays deferred and holds nobody up. What
/// waits for something else (a server, the keychain) does it before.
pub fn configure(conn: &mut Connection) -> Result<(), Error> {
    if !conn.is_readonly(MAIN_DB)? {
        conn.set_transaction_behavior(TransactionBehavior::Immediate);
    }
    conn.pragma_update(None, "foreign_keys", true)?;
    conn.pragma_update(None, "synchronous", "NORMAL")?;
    // LIB-030 (1): on Apple systems a plain fsync does not reach the disk
    // platter/flash, only F_FULLFSYNC does. Checkpoints (WAL -> database file)
    // always use it, so the database file itself survives a power loss; other
    // systems ignore the setting. Per-commit F_FULLFSYNC is only paid by
    // [`durably`] writes.
    conn.pragma_update(None, "checkpoint_fullfsync", true)?;
    conn.busy_timeout(BUSY_TIMEOUT)?;
    // BUG-344: without it SQLite parses a cached statement again on every use,
    // in case another plan suits the new values better. A show of a thousand
    // episodes spent three quarters of its time on that.
    conn.set_db_config(DbConfig::SQLITE_DBCONFIG_ENABLE_QPSG, true)?;
    Ok(())
}

/// Runs `f` with `synchronous = FULL` and restores the connection's level
/// afterwards (SYNC-014, ADR-0137). With the default `NORMAL` a commit in
/// WAL mode survives a crash of the app but not a power loss; `FULL`
/// syncs the WAL at each commit of `f`, so a progress save survives
/// pulling the plug. Only the few writes that need it pay for the sync:
/// scans and other bulk writes stay on `NORMAL`. On Apple systems `f` also
/// runs with `fullfsync`, because there `FULL` alone stops at the drive's
/// cache (LIB-030): a progress save once a second can afford it.
pub fn durably<T, E: From<rusqlite::Error>>(
    conn: &mut Connection,
    f: impl FnOnce(&mut Connection) -> Result<T, E>,
) -> Result<T, E> {
    let before: i64 = conn.pragma_query_value(None, "synchronous", |r| r.get(0))?;
    if before >= 2 {
        return f(conn);
    }
    conn.pragma_update(None, "synchronous", 2)?;
    conn.pragma_update(None, "fullfsync", true)?;
    let out = f(conn);
    // A failed restore leaves the connection on FULL: slower, still safe.
    let _ = conn.pragma_update(None, "fullfsync", false);
    let _ = conn.pragma_update(None, "synchronous", before);
    out
}

/// Runs `f` as one unit: a savepoint inside the caller's transaction,
/// otherwise a transaction that takes the write lock at once. A savepoint
/// alone would be a deferred transaction, see [`configure`] (BUG-412).
/// If `f` fails or panics, nothing of it is kept.
pub(crate) fn unit<T>(
    conn: &Connection,
    f: impl FnOnce(&Connection) -> Result<T, Error>,
) -> Result<T, Error> {
    let unit = Unit::begin(conn)?;
    let v = f(conn)?;
    unit.commit()?;
    Ok(v)
}

/// The open transaction or savepoint of [`unit`]. Dropped without a commit
/// (an error, a panic) it rolls back: the connection is used again after a
/// panic, and a transaction left open would swallow all later writes.
struct Unit<'c> {
    conn: &'c Connection,
    /// Not inside a transaction of the caller.
    alone: bool,
    committed: bool,
}

impl<'c> Unit<'c> {
    fn begin(conn: &'c Connection) -> rusqlite::Result<Self> {
        let alone = conn.is_autocommit();
        conn.execute_batch(if alone {
            "BEGIN IMMEDIATE"
        } else {
            "SAVEPOINT pa_unit"
        })?;
        Ok(Self {
            conn,
            alone,
            committed: false,
        })
    }

    fn commit(mut self) -> rusqlite::Result<()> {
        self.conn.execute_batch(if self.alone {
            "COMMIT"
        } else {
            "RELEASE pa_unit"
        })?;
        self.committed = true;
        Ok(())
    }
}

impl Drop for Unit<'_> {
    fn drop(&mut self) {
        if !self.committed {
            // Fails if SQLite has rolled the transaction back itself.
            let _ = self.conn.execute_batch(if self.alone {
                "ROLLBACK"
            } else {
                "ROLLBACK TO pa_unit; RELEASE pa_unit"
            });
        }
    }
}

/// True if the connection holds a pa_library v0 (Dart) database.
pub fn is_legacy_v0(conn: &Connection) -> Result<bool, Error> {
    let tables = user_tables(conn)?;
    Ok(!tables.iter().any(|t| t == HISTORY_TABLE)
        && LEGACY_V0_TABLES
            .iter()
            .all(|t| tables.iter().any(|x| x == t)))
}

/// Applies pending migrations, all in one transaction.
///
/// Refuses a database that has tables but no history ([`Error::ForeignDatabase`])
/// and inconsistent histories. A database migrated by a newer build is left
/// as is and reported in [`MigrationReport::db_is_newer`].
pub fn migrate(conn: &mut Connection) -> Result<MigrationReport, Error> {
    migrate_until(conn, None)
}

/// [`migrate`], applying only migrations up to `until` (the repair of a
/// damaged file rebuilds it at the schema version it had, BUG-076).
pub fn migrate_until(conn: &mut Connection, until: Option<i64>) -> Result<MigrationReport, Error> {
    let report = |applied: Vec<i64>, db_latest: Option<i64>| {
        let db_version = applied.iter().copied().chain(db_latest).max().unwrap_or(0);
        MigrationReport {
            applied,
            db_version,
            db_is_newer: db_version > latest_version(),
        }
    };
    // BUG-412: every open comes here. Without news it takes no write lock,
    // so it does not wait for a scan.
    let (pending, db_latest) = pending_migrations(conn, until)?;
    if pending.is_empty() && db_latest.is_some() {
        return Ok(report(Vec::new(), db_latest));
    }

    // All pending migrations and their history rows in one transaction.
    // Another connection may have applied them while this one waited for the
    // write lock: only what is pending now counts.
    let tx = conn.transaction()?;
    let (pending, db_latest) = pending_migrations(&tx, until)?;
    tx.execute_batch(&format!(
        "CREATE TABLE IF NOT EXISTS {HISTORY_TABLE} (
            version INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            applied_on TEXT NOT NULL,
            checksum TEXT NOT NULL
        ) STRICT"
    ))?;
    let mut applied_now = Vec::new();
    for m in pending {
        tx.execute_batch(m.sql)?;
        tx.execute(
            &format!(
                "INSERT INTO {HISTORY_TABLE} (version, name, applied_on, checksum) \
                 VALUES (?1, ?2, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'), ?3)"
            ),
            rusqlite::params![m.version, m.name, m.checksum()],
        )?;
        applied_now.push(m.version);
    }
    tx.commit()?;
    Ok(report(applied_now, db_latest))
}

/// Checks the migration history of the database. Returns the migrations up
/// to `until` it does not have yet, and the newest version it has.
fn pending_migrations(
    conn: &Connection,
    until: Option<i64>,
) -> Result<(Vec<&'static MigrationFile>, Option<i64>), Error> {
    let tables = user_tables(conn)?;
    if !tables.is_empty() && !tables.iter().any(|t| t == HISTORY_TABLE) {
        return Err(Error::ForeignDatabase {
            legacy_v0: is_legacy_v0(conn)?,
        });
    }

    let known = MIGRATIONS;
    let known_latest = latest_version();

    let applied: Vec<(i64, String)> = if tables.is_empty() {
        Vec::new()
    } else {
        let mut stmt = conn.prepare(&format!(
            "SELECT version, checksum FROM {HISTORY_TABLE} ORDER BY version"
        ))?;
        stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<Result<_, _>>()?
    };
    let db_latest = applied.iter().map(|(v, _)| *v).max();
    for (v, checksum) in &applied {
        match known.iter().find(|m| m.version == *v) {
            Some(m) if m.checksum() != *checksum && comment_only_edit(*v, checksum) => {
                // Same schema, only a comment differed: store the canonical one.
                conn.execute(
                    &format!("UPDATE {HISTORY_TABLE} SET checksum = ?1 WHERE version = ?2"),
                    rusqlite::params![m.checksum(), v],
                )?;
            }
            Some(m) if m.checksum() != *checksum => {
                return Err(Error::ChecksumMismatch { version: *v });
            }
            Some(_) => {}
            None if *v < known_latest => return Err(Error::UnknownMigration { version: *v }),
            None => {}
        }
    }
    let is_applied = |v: i64| applied.iter().any(|(a, _)| *a == v);
    if let Some(db_latest) = db_latest {
        for m in known {
            if m.version < db_latest && !is_applied(m.version) {
                return Err(Error::OutOfOrder { version: m.version });
            }
        }
    }

    let pending = known
        .iter()
        .filter(|m| !is_applied(m.version) && until.is_none_or(|u| m.version <= u))
        .collect();
    Ok((pending, db_latest))
}

/// Newest schema version this build knows.
pub fn latest_version() -> i64 {
    MIGRATIONS.iter().map(|m| m.version).max().unwrap_or(0)
}

fn user_tables(conn: &Connection) -> Result<Vec<String>, Error> {
    let mut stmt = conn.prepare(
        "SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\'",
    )?;
    let names = stmt
        .query_map([], |r| r.get(0))?
        .collect::<Result<Vec<String>, _>>()?;
    Ok(names)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// BUG-344: a statement out of the cache is not parsed again. rusqlite
    /// clears its values on the way back into the cache.
    #[test]
    fn a_cached_statement_is_parsed_once() {
        let conn = open_in_memory().unwrap();
        for id in 1000..1010 {
            let mut stmt = conn
                .prepare_cached(
                    "SELECT f.fingerprint FROM match_episodes me
                     JOIN matches m ON m.id = me.match_id AND m.state <> 'rejected'
                     JOIN files f ON f.id = m.file_id
                     WHERE me.episode_id = ?1 AND f.fingerprint IS NOT NULL",
                )
                .unwrap();
            assert!(!stmt.exists([id]).unwrap());
            assert_eq!(stmt.get_status(rusqlite::StatementStatus::RePrepare), 0);
        }
    }
}
