// SPDX-License-Identifier: MPL-2.0
//! BUG-076: a damaged library database is noticed and repaired on open.
//!
//! [`open_repairing`] runs `PRAGMA quick_check` before the migrations. A
//! damaged file is kept next to the database (`<name>.corrupt-<unix ms>`,
//! with its `-wal`/`-shm`), and a new database at the same schema version is
//! filled from a working copy of it, table by table: a whole table at once,
//! or row by row by `rowid` when the damaged B-tree breaks the bulk read (the
//! readable rows survive, the unreadable ones are skipped). Rows whose parent
//! was lost are dropped, the search index is rebuilt. What is lost this way
//! is derived data (files, parses, matches, content kinds) that the next
//! scan recomputes; what the user made (progress, ratings, profiles, sources,
//! folder rules) lives in other tables and comes over unless its own pages
//! are damaged. Before migrations a database that has some is copied to
//! `backups/` first; when the rebuild loses user data, the newest intact
//! copy is put back instead (LIB-030, [`crate::backups`]).
//!
//! While the app runs, [`repair_open`] does the same in place: the damaged
//! file is copied aside, rebuilt into a new file, and the new pages are
//! written over the open database with SQLite's backup API, so every other
//! connection of the process (and of other processes) keeps its file and
//! simply sees the repaired content. On Windows the same is done on open when
//! something holds the file (BUG-208): it cannot be moved aside there.
//! [`repair_file`] and
//! [`restore_pre_migration`] are the «Восстановить» of the app's
//! «Не удалось открыть медиатеку» screen (BUG-078), for a file nobody has
//! open.

use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::types::Value;
use rusqlite::{Connection, OpenFlags};

use crate::{Error, HISTORY_TABLE, backups};

/// Longest `rowid` range read row by row for one damaged table.
const MAX_ROWS_PROBED: i64 = 20_000_000;

/// What a repair did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RepairReport {
    /// The problems `quick_check` found (at most a few lines).
    pub problems: Vec<String>,
    /// The damaged file, kept as it was.
    pub kept: PathBuf,
    /// Per table: rows copied over and whether some could not be read.
    pub tables: Vec<TableRepair>,
    /// Rows dropped because their parent row was lost.
    pub orphans_dropped: usize,
    /// LIB-030: the rebuild lost user data (or failed), so the newest
    /// intact copy from `backups/` was put in place instead.
    pub restored: Option<Restored>,
    /// LIB-030: some of what the user made is gone and no intact copy was
    /// there to take it from.
    pub user_data_lost: bool,
}

/// The copy a repair rolled back to (LIB-030).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Restored {
    /// The copy, which stays in `backups/`.
    pub copy: PathBuf,
    /// When it was made (Unix ms): what was written after it is lost until
    /// another device or the next scan brings it back.
    pub made_at_ms: i64,
}

/// One table of a [`RepairReport`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TableRepair {
    pub name: String,
    pub copied: usize,
    /// The table could not be read whole: rows may be missing.
    pub damaged: bool,
}

/// What `PRAGMA quick_check` reports; empty for a healthy database. A check
/// that cannot run at all (the header or the schema is unreadable) is a
/// problem too.
pub fn quick_check(conn: &Connection) -> Vec<String> {
    let run = || -> rusqlite::Result<Vec<String>> {
        let mut stmt = conn.prepare("PRAGMA quick_check(20)")?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        rows.collect()
    };
    match run() {
        Ok(lines) if lines.len() == 1 && lines[0] == "ok" => Vec::new(),
        Ok(lines) => lines,
        Err(e) => vec![e.to_string()],
    }
}

/// Opens the library database at `path` like [`crate::open`], repairing a
/// damaged file first. Returns the report of the repair, if one was made.
pub fn open_repairing(path: impl AsRef<Path>) -> Result<(Connection, Option<RepairReport>), Error> {
    let path = path.as_ref();
    let existed = std::fs::metadata(path).is_ok_and(|m| m.len() > 0);
    let report = match check_file(path) {
        Some(problems) => Some(repair_or_roll_back(path, problems)?),
        None => roll_back_unreadable(path)?,
    };
    backup_before_migrations(path)?;
    let conn = crate::open(path)?;
    if existed && report.is_none() {
        // LIB-030: only a database found healthy is copied. A failed copy
        // must not keep the library closed; the next check tries again.
        let _ = backups::daily_copy_if_due(path);
    }
    Ok((conn, report))
}

/// Repairs the damaged database at `path` (see [`repair`]); when the
/// rebuild loses user data or fails, rolls back to the newest intact copy
/// in `backups/` (LIB-030). Without such a copy the rebuild stands (or its
/// error is returned) as before.
fn repair_or_roll_back(path: &Path, problems: Vec<String>) -> Result<RepairReport, Error> {
    if is_held(path) {
        return repair_held(path, problems);
    }
    match repair(path, problems.clone()) {
        Ok(mut report) => {
            report.user_data_lost = backups::user_data_lost(path, path, &report.tables);
            if report.user_data_lost
                && let Some(copy) = backups::newest_intact(path)
                && backups::restore(path, &copy.path).is_ok()
            {
                report.user_data_lost = false;
                report.restored = Some(Restored {
                    copy: copy.path,
                    made_at_ms: copy.made_at_ms,
                });
            }
            Ok(report)
        }
        Err(e) => {
            // The damaged file is back in place: keep it aside and put the
            // copy there instead.
            let Some(copy) = backups::newest_intact(path) else {
                return Err(e);
            };
            roll_back(path, problems, copy)
        }
    }
}

/// Whether something has the file at `path` open in a way that keeps it from
/// being moved: only on Windows, where a rename of an open file fails
/// (BUG-208), e.g. while the Twitch screen has the library open.
#[cfg(windows)]
fn is_held(path: &Path) -> bool {
    use std::os::windows::fs::OpenOptionsExt;
    const ERROR_SHARING_VIOLATION: i32 = 32;
    // Sharing nothing, this fails while anybody else has the file open.
    std::fs::OpenOptions::new()
        .read(true)
        .share_mode(0)
        .open(path)
        .is_err_and(|e| e.raw_os_error() == Some(ERROR_SHARING_VIOLATION))
}

#[cfg(not(windows))]
fn is_held(_path: &Path) -> bool {
    false
}

/// [`repair_or_roll_back`] of a file that cannot be moved (BUG-208): in
/// place, as while the app runs ([`repair_open`]). Those who have the file
/// open see the repaired content.
fn repair_held(path: &Path, problems: Vec<String>) -> Result<RepairReport, Error> {
    let mut conn = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    conn.busy_timeout(crate::BUSY_TIMEOUT)?;
    let err = match repair_open(&mut conn, path, problems.clone()) {
        Ok(report) => return Ok(report),
        Err(e) => e,
    };
    // Nothing could be rebuilt: the newest intact copy goes over the file.
    let Some(copy) = backups::newest_intact(path) else {
        return Err(err);
    };
    let ms = unix_ms();
    let kept = sibling(path, &format!(".corrupt-{ms}"));
    let staged = sibling(path, &format!(".restoring-{ms}"));
    let result = copy_db(path, &kept)
        .and_then(|()| stage_copy(&copy.path, &staged))
        .and_then(|()| write_over(&mut conn, &staged))
        .and_then(|()| crate::twitch_chat::reapply(&conn, path).map(|_| ()));
    remove_db(&staged);
    if let Err(e) = result {
        remove_db(&kept);
        return Err(e);
    }
    Ok(RepairReport {
        problems,
        kept,
        tables: Vec::new(),
        orphans_dropped: 0,
        restored: Some(Restored {
            copy: copy.path,
            made_at_ms: copy.made_at_ms,
        }),
        user_data_lost: false,
    })
}

/// Keeps the file at `path` aside and puts `copy` in its place.
fn roll_back(
    path: &Path,
    problems: Vec<String>,
    copy: backups::DbCopy,
) -> Result<RepairReport, Error> {
    let kept = sibling(path, &format!(".corrupt-{}", unix_ms()));
    move_db(path, &kept)?;
    if let Err(e) = backups::restore(path, &copy.path) {
        let _ = move_db(&kept, path);
        return Err(e);
    }
    Ok(RepairReport {
        problems,
        kept,
        tables: Vec::new(),
        orphans_dropped: 0,
        restored: Some(Restored {
            copy: copy.path,
            made_at_ms: copy.made_at_ms,
        }),
        user_data_lost: false,
    })
}

/// LIB-030: the file is there, but empty or without the SQLite header, so
/// nothing can be read from it. With an intact copy next to it this was a
/// library: the copy goes in place. An empty file would otherwise open as a
/// new, empty library. Without a copy nothing is done (BUG-078).
fn roll_back_unreadable(path: &Path) -> Result<Option<RepairReport>, Error> {
    let Ok(meta) = std::fs::metadata(path) else {
        return Ok(None);
    };
    if meta.len() > 0 && has_sqlite_header(path) {
        return Ok(None);
    }
    let Some(copy) = backups::newest_intact(path) else {
        return Ok(None);
    };
    let problem = if meta.len() == 0 {
        "the file is empty"
    } else {
        "the file has no SQLite header"
    };
    roll_back(path, vec![problem.to_owned()], copy).map(Some)
}

/// The problems `quick_check` finds in the file at `path`, on a connection
/// of its own (the caller's connection stays free meanwhile); empty when
/// it is healthy, new, not there or not an SQLite file.
pub fn file_problems(path: &Path) -> Vec<String> {
    check_file(path).unwrap_or_default()
}

/// The problems of the file at `path`; `None` when it is healthy, new or
/// not there.
fn check_file(path: &Path) -> Option<Vec<String>> {
    if std::fs::metadata(path).map(|m| m.len()).unwrap_or(0) == 0 {
        return None;
    }
    // Not an SQLite file at all (BUG-078): nothing to repair from; opening
    // fails as before and the app says so instead of an empty library.
    if !has_sqlite_header(path) {
        return None;
    }
    let conn = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .ok()?;
    let _ = conn.busy_timeout(crate::BUSY_TIMEOUT);
    let problems = quick_check(&conn);
    (!problems.is_empty()).then_some(problems)
}

/// The file starts with the SQLite magic `SQLite format 3\0`.
pub(crate) fn has_sqlite_header(path: &Path) -> bool {
    use std::io::Read;
    let mut magic = [0u8; 16];
    std::fs::File::open(path)
        .and_then(|mut f| f.read_exact(&mut magic))
        .is_ok_and(|()| &magic == b"SQLite format 3\0")
}

/// Copies the database to `backups/` (LIB-030, the last
/// [`backups::PRE_MIGRATION_KEEP`] are kept) when this build has
/// migrations it has not applied yet.
fn backup_before_migrations(path: &Path) -> Result<(), Error> {
    if std::fs::metadata(path).map(|m| m.len()).unwrap_or(0) == 0 {
        return Ok(());
    }
    let conn = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    conn.busy_timeout(crate::BUSY_TIMEOUT)?;
    let Some(version) = schema_version(&conn) else {
        return Ok(());
    };
    if version >= crate::latest_version() {
        return Ok(());
    }
    backups::make_copy(&conn, path, backups::CopyKind::PreMigration)?;
    Ok(())
}

/// The newest applied migration, if the history can be read.
fn schema_version(conn: &Connection) -> Option<i64> {
    conn.query_row(
        &format!("SELECT max(version) FROM {HISTORY_TABLE}"),
        [],
        |r| r.get::<_, Option<i64>>(0),
    )
    .ok()
    .flatten()
}

pub(crate) fn sibling(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(suffix);
    PathBuf::from(name)
}

/// Moves `from` (and its `-wal`/`-shm`) to `to`.
fn move_db(from: &Path, to: &Path) -> Result<(), Error> {
    for ext in ["", "-wal", "-shm"] {
        let a = sibling(from, ext);
        if a.exists() {
            std::fs::rename(&a, sibling(to, ext)).map_err(io)?;
        }
    }
    Ok(())
}

/// Copies `from` (and its `-wal`) to `to`.
fn copy_db(from: &Path, to: &Path) -> Result<(), Error> {
    for ext in ["", "-wal"] {
        let a = sibling(from, ext);
        if a.exists() {
            std::fs::copy(&a, sibling(to, ext)).map_err(io)?;
        }
    }
    Ok(())
}

fn io(e: std::io::Error) -> Error {
    Error::Io(e.to_string())
}

/// Repairs the database at `path`, which `conn` has open, without closing
/// it (BUG-076: a damaged page met while the app runs). A copy of the
/// damaged file is kept as `<name>.corrupt-<unix ms>` (with its `-wal`), a
/// new database is built from it as on open, and its pages replace those of
/// the open file through the backup API. Other connections to the file
/// keep working and see the repaired content.
///
/// On failure the open file is left as it was (the backup writes in one
/// transaction) and the copy is removed: the next start repairs the file
/// with [`open_repairing`].
pub fn repair_open(
    conn: &mut Connection,
    path: &Path,
    problems: Vec<String>,
) -> Result<RepairReport, Error> {
    let ms = unix_ms();
    let kept = sibling(path, &format!(".corrupt-{ms}"));
    let work = sibling(path, &format!(".recovering-{ms}"));
    let fresh = sibling(path, &format!(".rebuilt-{ms}"));
    let staged = sibling(path, &format!(".restoring-{ms}"));
    let result = (|| {
        copy_db(path, &kept)?;
        copy_db(&kept, &work)?;
        let rebuilt = rebuild(&fresh, &work)?;
        // LIB-030: a rebuild that lost user data gives way to the newest
        // intact copy, migrated to this build's schema first.
        let mut restored = None;
        let mut lost = backups::user_data_lost(path, &fresh, &rebuilt.0);
        if lost
            && let Some(copy) = backups::newest_intact(path)
            && stage_copy(&copy.path, &staged).is_ok()
        {
            write_over(conn, &staged)?;
            // TWI-053: what the user deleted since the copy was made.
            crate::twitch_chat::reapply(conn, path)?;
            lost = false;
            restored = Some(Restored {
                copy: copy.path,
                made_at_ms: copy.made_at_ms,
            });
        } else {
            write_over(conn, &fresh)?;
        }
        Ok((rebuilt, restored, lost))
    })();
    remove_db(&work);
    remove_db(&fresh);
    remove_db(&staged);
    let ((tables, orphans_dropped), restored, user_data_lost) = match result {
        Ok(r) => r,
        Err(e) => {
            remove_db(&kept);
            return Err(e);
        }
    };
    Ok(RepairReport {
        problems,
        kept,
        tables,
        orphans_dropped,
        restored,
        user_data_lost,
    })
}

/// Copies `copy` to `staged` and migrates it there to this build's schema.
fn stage_copy(copy: &Path, staged: &Path) -> Result<(), Error> {
    remove_db(staged);
    std::fs::copy(copy, staged).map_err(io)?;
    drop(crate::open(staged)?);
    Ok(())
}

/// Writes every page of the database at `from` over the main database of
/// `conn` in one step (one write transaction of the destination), waiting
/// for a while when another connection holds the file.
fn write_over(conn: &mut Connection, from: &Path) -> Result<(), Error> {
    use rusqlite::backup::{Backup, StepResult};
    let src = Connection::open_with_flags(
        from,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    let backup = Backup::new(&src, conn)?;
    for _ in 0..100 {
        match backup.step(-1)? {
            StepResult::Done => return Ok(()),
            StepResult::More | StepResult::Busy | StepResult::Locked => {
                std::thread::sleep(std::time::Duration::from_millis(100));
            }
            _ => {}
        }
    }
    Err(Error::Io(
        "the library is busy: the repaired copy could not be written".to_owned(),
    ))
}

/// «Восстановить» (BUG-078) for the file at `path` that no connection has
/// open: rebuilds it as on open when `quick_check` finds problems, or —
/// with `force` — also when it finds none (the user asked: the file could
/// not be opened for a reason the check does not see). Returns `None` when
/// the file is healthy and `force` is off, or when there is nothing to
/// repair (no file, an empty one, not an SQLite file).
pub fn repair_file(path: &Path, force: bool) -> Result<Option<RepairReport>, Error> {
    if std::fs::metadata(path).map(|m| m.len()).unwrap_or(0) == 0 || !has_sqlite_header(path) {
        return Ok(None);
    }
    let problems = match check_file(path) {
        Some(p) => p,
        None if force => vec!["repair requested by the user".to_owned()],
        None => return Ok(None),
    };
    repair_or_roll_back(path, problems).map(Some)
}

/// The newest intact copy of the database made before migrations (in
/// `backups/`, LIB-030; else `<name>.pre-migration` of earlier builds).
pub fn pre_migration_copy(path: &Path) -> Option<PathBuf> {
    backups::list(path)
        .into_iter()
        .filter(|c| c.kind == backups::CopyKind::PreMigration)
        .map(|c| c.path)
        .chain(std::iter::once(sibling(path, ".pre-migration")))
        .find(|c| backups::is_intact(c))
}

/// Puts the copy made before the last migrations back in place of the
/// database at `path` (BUG-078, «Восстановить» when a migration broke the
/// file). The current file is kept as `<name>.replaced-<unix ms>` (with its
/// `-wal`/`-shm`); the copy itself stays too. The next open migrates the
/// restored file again. Returns where the replaced file went.
pub fn restore_pre_migration(path: &Path) -> Result<PathBuf, Error> {
    let copy = pre_migration_copy(path)
        .ok_or_else(|| Error::Io("no readable copy from before the migrations".to_owned()))?;
    let kept = sibling(path, &format!(".replaced-{}", unix_ms()));
    if path.exists() {
        move_db(path, &kept)?;
    }
    if let Err(e) = std::fs::copy(&copy, path) {
        let _ = std::fs::remove_file(path);
        let _ = move_db(&kept, path);
        return Err(io(e));
    }
    Ok(kept)
}

pub(crate) fn unix_ms() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis())
}

/// Removes `path` and its `-wal`/`-shm`, if they are there.
pub(crate) fn remove_db(path: &Path) {
    for ext in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(sibling(path, ext));
    }
}

/// Repairs the damaged database at `path` (see the module docs).
pub fn repair(path: &Path, problems: Vec<String>) -> Result<RepairReport, Error> {
    let ms = unix_ms();
    let kept = sibling(path, &format!(".corrupt-{ms}"));
    move_db(path, &kept)?;
    // Reads go to a working copy: the kept file stays as it was.
    let work = sibling(path, &format!(".recovering-{ms}"));
    copy_db(&kept, &work)?;
    let result = rebuild(path, &work);
    remove_db(&work);
    let (tables, orphans_dropped) = match result {
        Ok(r) => r,
        Err(e) => {
            // Nothing usable was made: put the damaged file back, so the
            // next start tries again and nothing is lost.
            remove_db(path);
            let _ = move_db(&kept, path);
            return Err(e);
        }
    };
    Ok(RepairReport {
        problems,
        kept,
        tables,
        orphans_dropped,
        restored: None,
        user_data_lost: false,
    })
}

/// Makes a new database at `path` from the damaged `old` one. The damaged
/// file is read on its own connection: its read errors must not touch the
/// transaction that writes the new one.
fn rebuild(path: &Path, old: &Path) -> Result<(Vec<TableRepair>, usize), Error> {
    let src = Connection::open_with_flags(
        old,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    let mut conn = Connection::open(path)?;
    crate::configure(&conn)?;
    conn.pragma_update(None, "journal_mode", "WAL")?;
    // The same schema version as the damaged file, so the rows fit; the
    // pending migrations run afterwards as on any start.
    // BUG-078: without a readable schema there is nothing to save; a new
    // empty library in its place would look like a lost one.
    let version = schema_version(&src)
        .ok_or_else(|| Error::Io("the damaged library has no readable schema".to_owned()))?;
    crate::migrate_until(&mut conn, Some(version))?;
    conn.pragma_update(None, "foreign_keys", false)?;

    let tables = copyable_tables(&conn, &src)?;
    let tx = conn.transaction()?;
    // Seed rows of the migrations give way to the stored ones.
    for t in &tables {
        tx.execute(&format!("DELETE FROM main.\"{t}\""), [])?;
    }
    let mut report = Vec::new();
    for t in &tables {
        report.push(copy_table(&tx, &src, t)?);
    }
    tx.commit()?;
    drop(src);

    let orphans = drop_orphans(&conn)?;
    crate::search::rebuild(&conn)?;
    crate::twitch_chat::rebuild(&conn)?;
    conn.pragma_update(None, "foreign_keys", true)?;
    Ok((report, orphans))
}

/// Ordinary tables of the new database that the old one has too: not the
/// migration history, not full-text indexes and their shadow tables (they
/// are rebuilt), not SQLite's own.
fn copyable_tables(conn: &Connection, src: &Connection) -> Result<Vec<String>, Error> {
    let mut stmt = conn.prepare(
        "SELECT name, sql FROM sqlite_schema
         WHERE type = 'table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\'
         ORDER BY rowid",
    )?;
    let all: Vec<(String, String)> = stmt
        .query_map([], |r| {
            Ok((
                r.get(0)?,
                r.get::<_, Option<String>>(1)?.unwrap_or_default(),
            ))
        })?
        .collect::<Result<_, _>>()?;
    let virtual_tables: Vec<&str> = all
        .iter()
        .filter(|(_, sql)| sql.to_ascii_uppercase().starts_with("CREATE VIRTUAL TABLE"))
        .map(|(n, _)| n.as_str())
        .collect();
    let shadow = |n: &str| {
        virtual_tables
            .iter()
            .any(|v| n == *v || n.strip_prefix(v).is_some_and(|s| s.starts_with('_')))
    };
    let mut out = Vec::new();
    for (name, _) in &all {
        if name == HISTORY_TABLE || shadow(name) {
            continue;
        }
        let in_old: bool = src
            .query_row(
                "SELECT EXISTS (SELECT 1 FROM sqlite_schema WHERE type = 'table' AND name = ?1)",
                [name],
                |r| r.get(0),
            )
            .unwrap_or(false);
        if in_old {
            out.push(name.clone());
        }
    }
    Ok(out)
}

fn columns(conn: &Connection, table: &str) -> Vec<String> {
    let Ok(mut stmt) = conn.prepare("SELECT name FROM pragma_table_info(?1)") else {
        return Vec::new();
    };
    stmt.query_map([table], |r| r.get(0))
        .and_then(|rows| rows.collect::<Result<Vec<String>, _>>())
        .unwrap_or_default()
}

/// Copies one table from `src`: in one pass, else (a read failed half way)
/// the rest row by row by `rowid`. Rows already copied are skipped.
fn copy_table(conn: &Connection, src: &Connection, table: &str) -> Result<TableRepair, Error> {
    let old_cols = columns(src, table);
    let cols: Vec<String> = columns(conn, table)
        .into_iter()
        .filter(|c| old_cols.contains(c))
        .map(|c| format!("\"{c}\""))
        .collect();
    let mut out = TableRepair {
        name: table.to_owned(),
        copied: 0,
        damaged: false,
    };
    if cols.is_empty() {
        out.damaged = !old_cols.is_empty();
        return Ok(out);
    }
    let list = cols.join(", ");
    let marks = vec!["?"; cols.len()].join(", ");
    let mut insert = conn.prepare(&format!(
        "INSERT OR IGNORE INTO \"{table}\" ({list}) VALUES ({marks})"
    ))?;
    let mut put = |row: &rusqlite::Row<'_>| -> Result<usize, Error> {
        let values: Vec<Value> = (0..cols.len())
            .map(|i| row.get::<_, Value>(i))
            .collect::<Result<_, _>>()?;
        Ok(insert.execute(rusqlite::params_from_iter(values))?)
    };
    let whole = (|| -> Result<(), Error> {
        let mut stmt = src.prepare(&format!("SELECT {list} FROM \"{table}\""))?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            out.copied += put(row)?;
        }
        Ok(())
    })();
    if whole.is_ok() {
        return Ok(out);
    }
    out.damaged = true;
    // Row by row: a point lookup reaches the readable leaves of a damaged
    // B-tree. Tables without rowid have nothing to look up by.
    let Some(max) = max_rowid(src, table) else {
        return Ok(out);
    };
    let Ok(mut one) = src.prepare(&format!("SELECT {list} FROM \"{table}\" WHERE rowid = ?1"))
    else {
        return Ok(out);
    };
    // Ids that grow with time (TWI-053) are too far apart to be probed one by
    // one: an index of the table still lists them.
    let ids: Box<dyn Iterator<Item = i64>> = if max > MAX_ROWS_PROBED {
        Box::new(indexed_rowids(src, table).into_iter())
    } else {
        Box::new(1..=max)
    };
    for id in ids {
        let Ok(mut rows) = one.query([id]) else {
            continue;
        };
        if let Ok(Some(row)) = rows.next() {
            out.copied += put(row)?;
        }
    }
    Ok(out)
}

/// The rowids of a damaged table as its indexes list them: an index is a
/// B-tree of its own and names every row while it can be read.
fn indexed_rowids(src: &Connection, table: &str) -> Vec<i64> {
    let indexes = || -> rusqlite::Result<Vec<String>> {
        src.prepare("SELECT name FROM pragma_index_list(?1) WHERE partial = 0")?
            .query_map([table], |r| r.get(0))?
            .collect()
    };
    let mut best = Vec::new();
    for index in indexes().unwrap_or_default() {
        let Ok(mut stmt) = src.prepare(&format!(
            "SELECT rowid FROM \"{table}\" INDEXED BY \"{index}\""
        )) else {
            continue;
        };
        let mut ids = Vec::new();
        let whole = (|| -> rusqlite::Result<()> {
            let mut rows = stmt.query([])?;
            while let Some(r) = rows.next()? {
                ids.push(r.get(0)?);
            }
            Ok(())
        })()
        .is_ok();
        if ids.len() > best.len() {
            best = ids;
        }
        if whole {
            break;
        }
    }
    best
}

/// The largest `rowid` of a damaged table: from the table itself, else from
/// `sqlite_sequence`; `None` for a table without rowid or when neither can
/// be read.
fn max_rowid(src: &Connection, table: &str) -> Option<i64> {
    let direct = src
        .query_row(&format!("SELECT max(rowid) FROM \"{table}\""), [], |r| {
            r.get::<_, Option<i64>>(0)
        })
        .ok()
        .flatten();
    direct.or_else(|| {
        src.query_row(
            "SELECT seq FROM sqlite_sequence WHERE name = ?1",
            [table],
            |r| r.get(0),
        )
        .ok()
    })
}

/// Deletes rows whose parent row was lost, until none is left (a deleted
/// child may be the parent of others). Returns how many.
fn drop_orphans(conn: &Connection) -> Result<usize, Error> {
    let mut total = 0;
    loop {
        let mut stmt = conn.prepare("PRAGMA foreign_key_check")?;
        let rows: Vec<(String, Option<i64>)> = stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<Result<_, _>>()?;
        if rows.is_empty() {
            return Ok(total);
        }
        let before = total;
        for (table, rowid) in rows {
            if let Some(id) = rowid {
                total +=
                    conn.execute(&format!("DELETE FROM \"{table}\" WHERE rowid = ?1"), [id])?;
            }
        }
        if total == before {
            // Only tables without rowid are left: nothing more to do here.
            return Ok(total);
        }
    }
}
