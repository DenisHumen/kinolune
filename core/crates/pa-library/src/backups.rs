// SPDX-License-Identifier: MPL-2.0
//! LIB-030 (4): rotating copies of the library database and the rollback to
//! the newest intact one.
//!
//! Copies live in `backups/` next to the database, named
//! `<name>.<kind>-<unix ms>.db`: a daily one (the last [`DAILY_KEEP`] are
//! kept) and one right before pending migrations (the last
//! [`PRE_MIGRATION_KEEP`]). A copy is a consistent snapshot made by
//! `VACUUM INTO` (never a raw copy of a live WAL file), written under a
//! temporary name, synced, checked with `PRAGMA quick_check` and only then
//! renamed into place; a copy that fails the check is deleted.
//!
//! When a damaged database cannot be rebuilt without losing user data (a
//! table of [`USER_TABLES`] could not be read whole, or some of its rows
//! were dropped with a lost parent) or cannot be rebuilt at all, the repair
//! (see [`crate::repair`]) puts the newest intact copy in its place instead.
//! Derived data of the copy may be stale; the next scan recomputes it.

use std::path::{Path, PathBuf};

use rusqlite::{Connection, OpenFlags};

use crate::Error;
use crate::repair::{TableRepair, has_sqlite_header, io, quick_check, remove_db, sibling, unix_ms};

/// The folder of the copies, next to the database.
pub const BACKUPS_DIR: &str = "backups";
/// How many daily copies are kept.
pub const DAILY_KEEP: usize = 3;
/// How many copies made before migrations are kept.
pub const PRE_MIGRATION_KEEP: usize = 2;
/// The age of the newest daily copy after which a new one is made.
pub const DAILY_INTERVAL_MS: i64 = 24 * 60 * 60 * 1000;
/// The age after which an unfinished copy is nobody's any more.
const UNFINISHED_MS: i64 = 60 * 60 * 1000;

/// Tables with what the user made: losing rows of one of them in a repair
/// makes the rollback to a copy worth it. Everything else (files, parses,
/// matches, works and their metadata, content kinds, search, artwork,
/// music and Twitch catalogs, caches, jobs) is derived: the next scan or
/// refresh recomputes it. See docs/dev/db.md.
pub const USER_TABLES: &[&str] = &[
    "profiles",
    "profile_folders",
    "sources",
    "progress",
    "progress_parts",
    "personal_progress",
    "achievement_unlocks",
    "achievement_plays",
    "favorites",
    "collections",
    "collection_items",
    "user_ratings",
    "user_categories",
    "user_category_items",
    "user_tags",
    "user_tag_items",
    "folder_rules",
    "folder_content_overrides",
    "playlists",
    "playlist_items",
    "smart_shelves",
    "view_prefs",
    "version_prefs",
    "display_preferences",
    "personal_libraries",
    "personal_library_folders",
    "twitch_favorites",
    "twitch_record_rules",
    "twitch_chat_lines",
    "twitch_chat_forgets",
    "twitch_chat_marks",
    "twitch_chat_prefs",
    "sync_outbox",
];

/// Rows of derived tables that the user made by hand: a match confirmed,
/// set or rejected, a file whose content kind was changed. A scan does not
/// recompute them, so a repair that loses one is worth a rollback too.
/// Each entry: the table and the condition of such a row.
pub const USER_ROWS: &[(&str, &str)] = &[
    (
        "matches",
        "decided_by = 'user' OR state IN ('user_confirmed', 'user_set', 'rejected')",
    ),
    ("file_content_kinds", "kind <> detected"),
];

/// What a copy was made for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CopyKind {
    /// The daily copy.
    Daily,
    /// The copy made right before pending migrations.
    PreMigration,
}

impl CopyKind {
    fn tag(self) -> &'static str {
        match self {
            Self::Daily => "daily",
            Self::PreMigration => "pre-migration",
        }
    }

    fn keep(self) -> usize {
        match self {
            Self::Daily => DAILY_KEEP,
            Self::PreMigration => PRE_MIGRATION_KEEP,
        }
    }
}

/// One copy in `backups/`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DbCopy {
    pub path: PathBuf,
    pub kind: CopyKind,
    /// When it was made (Unix ms, from its name).
    pub made_at_ms: i64,
}

/// The folder of the copies of the database at `db`.
pub fn backups_dir(db: &Path) -> PathBuf {
    db.parent()
        .unwrap_or_else(|| Path::new(""))
        .join(BACKUPS_DIR)
}

fn db_name(db: &Path) -> String {
    db.file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// The copies of the database at `db`, newest first.
pub fn list(db: &Path) -> Vec<DbCopy> {
    let prefix = format!("{}.", db_name(db));
    let Ok(entries) = std::fs::read_dir(backups_dir(db)) else {
        return Vec::new();
    };
    let mut out: Vec<DbCopy> = entries
        .filter_map(|e| {
            let e = e.ok()?;
            let name = e.file_name().to_string_lossy().into_owned();
            let rest = name.strip_prefix(&prefix)?.strip_suffix(".db")?;
            let (tag, ms) = rest.rsplit_once('-')?;
            let kind = [CopyKind::Daily, CopyKind::PreMigration]
                .into_iter()
                .find(|k| k.tag() == tag)?;
            Some(DbCopy {
                path: e.path(),
                kind,
                made_at_ms: ms.parse().ok()?,
            })
        })
        .collect();
    out.sort_by_key(|c| std::cmp::Reverse(c.made_at_ms));
    out
}

/// `true` if the file at `path` is an SQLite database that passes
/// `quick_check`.
pub fn is_intact(path: &Path) -> bool {
    if !has_sqlite_header(path) {
        return false;
    }
    let Ok(conn) = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    ) else {
        return false;
    };
    quick_check(&conn).is_empty()
}

fn now_ms() -> i64 {
    i64::try_from(unix_ms()).unwrap_or(i64::MAX)
}

/// Flushes the finished file at `path` to the disk. Opened for writing:
/// Windows refuses to flush a read-only handle (access denied, BUG-118).
fn sync_file(path: &Path) -> std::io::Result<()> {
    std::fs::OpenOptions::new()
        .write(true)
        .open(path)?
        .sync_all()
}

/// Makes a copy of the database `conn` has open (the file at `db`) and
/// drops the oldest copies of that kind beyond what is kept, and unfinished
/// ones of an earlier run. Returns the
/// path of the new copy; a copy that fails `quick_check` is deleted and an
/// error is returned.
pub fn make_copy(conn: &Connection, db: &Path, kind: CopyKind) -> Result<PathBuf, Error> {
    let dir = backups_dir(db);
    std::fs::create_dir_all(&dir).map_err(io)?;
    drop_unfinished(db);
    let name = db_name(db);
    let mut ms = now_ms();
    let target = loop {
        let t = dir.join(format!("{name}.{}-{ms}.db", kind.tag()));
        if !t.exists() {
            break t;
        }
        ms += 1;
    };
    let tmp = dir.join(format!("{name}.tmp-{ms}"));
    let _ = std::fs::remove_file(&tmp);
    let written = (|| {
        conn.execute("VACUUM INTO ?1", [tmp.to_string_lossy()])?;
        sync_file(&tmp).map_err(io)?;
        if !is_intact(&tmp) {
            return Err(Error::Io(
                "the copy of the library failed its check".to_owned(),
            ));
        }
        std::fs::rename(&tmp, &target).map_err(io)
    })();
    if let Err(e) = written {
        let _ = std::fs::remove_file(&tmp);
        return Err(e);
    }
    prune(db, kind);
    Ok(target)
}

/// Deletes what a copy cut short by the end of the process left behind
/// (BUG-399): `<name>.tmp-<unix ms>`, up to the size of the library, and its
/// journal. A younger one may still be being written.
fn drop_unfinished(db: &Path) {
    let prefix = format!("{}.tmp-", db_name(db));
    let Ok(entries) = std::fs::read_dir(backups_dir(db)) else {
        return;
    };
    let now = now_ms();
    for e in entries.flatten() {
        let name = e.file_name();
        let Some(rest) = name.to_str().and_then(|n| n.strip_prefix(&prefix)) else {
            continue;
        };
        let ms = ["-journal", "-wal", "-shm"]
            .iter()
            .find_map(|ext| rest.strip_suffix(ext))
            .unwrap_or(rest);
        let ours = !ms.is_empty() && ms.bytes().all(|b| b.is_ascii_digit());
        let old = ms
            .parse::<i64>()
            .is_ok_and(|t| now.saturating_sub(t) > UNFINISHED_MS);
        if ours && old && e.file_type().is_ok_and(|t| t.is_file()) {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

/// Deletes the copies of `kind` beyond the newest ones that are kept.
fn prune(db: &Path, kind: CopyKind) {
    for old in list(db)
        .into_iter()
        .filter(|c| c.kind == kind)
        .skip(kind.keep())
    {
        let _ = std::fs::remove_file(old.path);
    }
}

/// Makes the daily copy of the database at `db` if the newest one is older
/// than [`DAILY_INTERVAL_MS`] (or there is none). Call it only for a
/// database found healthy. Returns the new copy, if one was made.
pub fn daily_copy_if_due(db: &Path) -> Result<Option<PathBuf>, Error> {
    let newest = list(db)
        .into_iter()
        .find(|c| c.kind == CopyKind::Daily)
        .map(|c| c.made_at_ms);
    if newest.is_some_and(|t| now_ms().saturating_sub(t) < DAILY_INTERVAL_MS) {
        return Ok(None);
    }
    if std::fs::metadata(db).map(|m| m.len()).unwrap_or(0) == 0 {
        return Ok(None);
    }
    let conn = Connection::open_with_flags(
        db,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    conn.busy_timeout(crate::BUSY_TIMEOUT)?;
    make_copy(&conn, db, CopyKind::Daily).map(Some)
}

/// The newest copy of the database at `db` that passes `quick_check`
/// (copies that do not are skipped, never chosen). The copy kept by
/// earlier builds as `<name>.pre-migration` counts as the oldest.
pub fn newest_intact(db: &Path) -> Option<DbCopy> {
    if let Some(c) = list(db).into_iter().find(|c| is_intact(&c.path)) {
        return Some(c);
    }
    let legacy = sibling(db, ".pre-migration");
    is_intact(&legacy).then(|| DbCopy {
        made_at_ms: std::fs::metadata(&legacy)
            .and_then(|m| m.modified())
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX)),
        path: legacy,
        kind: CopyKind::PreMigration,
    })
}

/// Puts the copy at `copy` in place of the database at `db`, which nobody
/// has open and whose current file (with its `-wal`/`-shm`) is disposable:
/// it is kept elsewhere already. The copy itself stays.
pub fn restore(db: &Path, copy: &Path) -> Result<(), Error> {
    let staged = sibling(db, &format!(".restoring-{}", unix_ms()));
    let staged_ok = std::fs::copy(copy, &staged)
        .and_then(|_| sync_file(&staged))
        .map_err(io);
    if let Err(e) = staged_ok {
        let _ = std::fs::remove_file(&staged);
        return Err(e);
    }
    remove_db(db);
    std::fs::rename(&staged, db).map_err(io)
}

/// The file that remembers the last loss of user data. Not in the database:
/// that is what goes back in time.
fn restored_mark(db: &Path) -> PathBuf {
    backups_dir(db).join(format!("{}.restored", db_name(db)))
}

/// Remembers that the library at `db` lost what was written last: it went
/// back to a copy, or rows could not be read. The other devices of the family
/// are asked for it ([`restored_at`]).
pub fn mark_restored(db: &Path, now_ms: i64) -> Result<(), Error> {
    std::fs::create_dir_all(backups_dir(db)).map_err(io)?;
    std::fs::write(restored_mark(db), now_ms.to_string()).map_err(io)
}

/// When the library at `db` last lost user data (Unix ms); 0: never.
pub fn restored_at(db: &Path) -> i64 {
    std::fs::read_to_string(restored_mark(db))
        .ok()
        .and_then(|s| s.trim().parse().ok())
        .unwrap_or(0)
}

/// `true` if the database rebuilt at `rebuilt` from the library at `db`
/// lost user data: a table of [`USER_TABLES`] could not be read whole, or
/// has fewer rows than were copied into it (rows dropped with a lost
/// parent); or a row of [`USER_ROWS`] that the newest intact copy of `db`
/// has is gone, its table (or `files`, whose loss cascades) being damaged.
pub fn user_data_lost(db: &Path, rebuilt: &Path, tables: &[TableRepair]) -> bool {
    let conn = Connection::open_with_flags(
        rebuilt,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .ok();
    let rows = |t: &TableRepair| {
        conn.as_ref().and_then(|c| {
            c.query_row(&format!("SELECT count(*) FROM \"{}\"", t.name), [], |r| {
                r.get::<_, i64>(0)
            })
            .ok()
        })
    };
    let shrunk = |t: &TableRepair| {
        t.damaged || rows(t).is_none_or(|n| usize::try_from(n).unwrap_or(0) < t.copied)
    };
    if tables
        .iter()
        .filter(|t| USER_TABLES.contains(&t.name.as_str()))
        .any(shrunk)
    {
        return true;
    }
    let suspect = tables.iter().any(|t| {
        (t.name == "files" || USER_ROWS.iter().any(|(name, _)| *name == t.name)) && shrunk(t)
    });
    if !suspect {
        return false;
    }
    let (Some(conn), Some(copy)) = (conn.as_ref(), newest_intact(db)) else {
        return false;
    };
    user_rows_lost(conn, &copy.path)
}

/// `true` if a row of [`USER_ROWS`] in the copy at `copy` is missing from
/// `rebuilt` or is no longer the user's. Rows keep their `rowid` in a
/// rebuild, so the same `rowid` is the same row.
fn user_rows_lost(rebuilt: &Connection, copy: &Path) -> bool {
    let Ok(copy) = Connection::open_with_flags(
        copy,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    ) else {
        return false;
    };
    USER_ROWS.iter().any(|(table, cond)| {
        // An older copy may not have the table yet: nothing of it to lose.
        let Ok(mut stmt) = copy.prepare(&format!("SELECT rowid FROM \"{table}\" WHERE {cond}"))
        else {
            return false;
        };
        let Ok(ids) = stmt
            .query_map([], |r| r.get::<_, i64>(0))
            .and_then(Iterator::collect::<rusqlite::Result<Vec<i64>>>)
        else {
            return false;
        };
        ids.iter().any(|id| {
            !rebuilt
                .query_row(
                    &format!(
                        "SELECT EXISTS (SELECT 1 FROM \"{table}\" WHERE rowid = ?1 AND ({cond}))"
                    ),
                    [id],
                    |r| r.get::<_, bool>(0),
                )
                .unwrap_or(false)
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// BUG-118: making a copy and putting it back failed on Windows with
    /// "access denied"; CI runs this crate there.
    #[test]
    fn a_copy_is_made_and_restored() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("library.db");
        let conn = crate::open(&db).unwrap();
        let copy = make_copy(&conn, &db, CopyKind::PreMigration).unwrap();
        assert!(is_intact(&copy));
        drop(conn);
        std::fs::write(&db, b"damaged").unwrap();
        restore(&db, &copy).unwrap();
        assert!(is_intact(&db));
        assert!(copy.exists());
    }

    /// BUG-399: a copy cut short by the end of the process is dropped by the
    /// next one, once it is nobody's any more. Nothing else is touched.
    #[test]
    fn unfinished_copies_are_dropped() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("library.db");
        let conn = crate::open(&db).unwrap();
        let backups = backups_dir(&db);
        std::fs::create_dir(&backups).unwrap();
        let (old, young) = (now_ms() - UNFINISHED_MS - 1000, now_ms() - 60_000);
        let drop_these = [
            format!("library.db.tmp-{old}"),
            format!("library.db.tmp-{old}-journal"),
            format!("library.db.tmp-{old}-wal"),
        ];
        let keep_these = [
            format!("library.db.tmp-{young}"),
            format!("library.db.tmp-{young}-journal"),
            format!("library.db.tmp-{old}.db"),
            format!("library.db.tmp-{old}-mine"),
            "library.db.tmp-".to_owned(),
            "library.db.tmp-notes".to_owned(),
            "library.db.tmp--5".to_owned(),
            format!("other.db.tmp-{old}"),
            format!("my library.db.tmp-{old}"),
            "library.db.restored".to_owned(),
        ];
        for n in drop_these.iter().chain(&keep_these) {
            std::fs::write(backups.join(n), "x").unwrap();
        }
        let copy = make_copy(&conn, &db, CopyKind::Daily).unwrap();
        for n in &drop_these {
            assert!(!backups.join(n).exists(), "{n}");
        }
        for n in &keep_these {
            assert!(backups.join(n).exists(), "{n}");
        }
        assert!(copy.exists());
    }

    #[test]
    fn user_rows_conditions_are_valid() {
        let conn = crate::open_in_memory().unwrap();
        for (table, cond) in USER_ROWS {
            conn.prepare(&format!("SELECT rowid FROM \"{table}\" WHERE {cond}"))
                .unwrap_or_else(|e| panic!("{table}: {e}"));
        }
    }

    #[test]
    fn user_tables_exist() {
        let conn = crate::open_in_memory().unwrap();
        for t in USER_TABLES {
            let found: bool = conn
                .query_row(
                    "SELECT EXISTS (SELECT 1 FROM sqlite_schema WHERE type = 'table' AND name = ?1)",
                    [t],
                    |r| r.get(0),
                )
                .unwrap();
            assert!(found, "user table {t} is in the schema");
        }
    }
}
