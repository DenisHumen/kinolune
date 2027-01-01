// SPDX-License-Identifier: MPL-2.0
//! BUG-076: a damaged library database is noticed and repaired on open.
//!
//! [`open_repairing`] runs `PRAGMA quick_check` before the migrations. Only
//! what it finds, or SQLite's word that the file is malformed or no database,
//! is damage; a full disk, a lock or a failed read is returned and the file
//! stays where it is (BUG-399). A damaged file is kept next to the database
//! (`<name>.corrupt-<unix ms>`, with its `-wal`/`-shm`), and a new database at
//! the same schema version is filled from a working copy of it, table by
//! table: a whole table at once, or row by row by `rowid` when the damaged
//! B-tree breaks the bulk read (the
//! readable rows survive, the unreadable ones are skipped). Rows whose parent
//! was lost are dropped, the search index is rebuilt. What is lost this way
//! is derived data (files, parses, matches, content kinds) that the next
//! scan recomputes; what the user made (progress, ratings, profiles, sources,
//! folder rules) lives in other tables and comes over unless its own pages
//! are damaged. Before migrations a database that has some is copied to
//! `backups/` first; when the rebuild loses user data, the newest intact
//! copy is put back instead (LIB-030, [`crate::backups`]).
//!
//! UI-076: [`open_known`], which the app uses, leaves the check for after the
//! first screen when the file is the one that was closed in order.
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
/// that cannot run at all is a problem too: use this only to tell a good
/// copy from the others, never to start a repair (see [`damage`]).
pub fn quick_check(conn: &Connection) -> Vec<String> {
    damage(conn).unwrap_or_else(|e| vec![e.to_string()])
}

/// The damage of a database (BUG-399): the rows of `PRAGMA quick_check`, or
/// SQLite's word that the file is malformed or no database. Any other error
/// says nothing about the file (a full disk, a lock, no right to write, a
/// failed read): it is returned.
fn damage(conn: &Connection) -> rusqlite::Result<Vec<String>> {
    let run = || -> rusqlite::Result<Vec<String>> {
        let mut stmt = conn.prepare("PRAGMA quick_check(20)")?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        rows.collect()
    };
    match run() {
        Ok(lines) if lines.len() == 1 && lines[0] == "ok" => Ok(Vec::new()),
        Ok(lines) => Ok(lines),
        Err(e) if is_damage(&e) => Ok(vec![e.to_string()]),
        Err(e) => Err(e),
    }
}

/// Whether an error of [`damage`]'s check comes from the file's content.
fn is_damage(e: &rusqlite::Error) -> bool {
    use rusqlite::ffi::{SQLITE_CORRUPT, SQLITE_ERROR, SQLITE_NOTADB};
    let code = match e {
        rusqlite::Error::SqliteFailure(f, _) => f.extended_code & 0xff,
        rusqlite::Error::SqlInputError { error, .. } => error.extended_code & 0xff,
        // A row with a broken name in it: not text any more.
        _ => return true,
    };
    // The generic error: the statement is right, so it is the schema or the
    // search index in the file that cannot be read («unsupported file
    // format», «unknown function: l?ngth()», «invalid fts5 file format»).
    matches!(code, SQLITE_CORRUPT | SQLITE_NOTADB | SQLITE_ERROR)
}

/// The file itself could not be read (`SQLITE_IOERR_READ`,
/// `…_SHORT_READ`, `…_CORRUPTFS`), e.g. a bad sector. It may as well be a
/// disk that went away, so only the user's own «Восстановить» goes on.
fn is_unreadable(e: &Error) -> bool {
    use rusqlite::ffi::{SQLITE_IOERR_CORRUPTFS, SQLITE_IOERR_READ, SQLITE_IOERR_SHORT_READ};
    matches!(
        e,
        Error::Sqlite(rusqlite::Error::SqliteFailure(f, _))
            if [SQLITE_IOERR_READ, SQLITE_IOERR_SHORT_READ, SQLITE_IOERR_CORRUPTFS]
                .contains(&f.extended_code)
    )
}

/// Opens the library database at `path` like [`crate::open`], repairing a
/// damaged file first. Returns the report of the repair, if one was made.
/// A file that cannot be checked now (BUG-399: the disk is full, another
/// program holds it…) is left untouched and the error is returned.
pub fn open_repairing(path: impl AsRef<Path>) -> Result<(Connection, Option<RepairReport>), Error> {
    let path = path.as_ref();
    let existed = std::fs::metadata(path).is_ok_and(|m| m.len() > 0);
    let report = match check_file(path)? {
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

/// A library opened by [`open_known`].
pub struct Opened {
    pub conn: Connection,
    /// The repair of the file, if one was made.
    pub repair: Option<RepairReport>,
    /// When the whole file was last found healthy (Unix ms).
    pub checked_at_ms: i64,
    /// The file was not read whole this time: [`file_problems`] is still to
    /// be asked, and the daily copy to be made.
    pub check_due: bool,
}

/// UI-076: [`open_repairing`] for a file that may have been closed in order
/// ([`crate::closed`]): it is opened at once and checked later. Any doubt (no
/// mark, a changed file, migrations to apply, a failed opening) goes the
/// whole way.
pub fn open_known(path: impl AsRef<Path>) -> Result<Opened, Error> {
    let path = path.as_ref();
    if let Some(checked_at_ms) = crate::closed::take(path)
        && up_to_date(path)
        && let Ok(conn) = crate::open(path)
    {
        return Ok(Opened {
            conn,
            repair: None,
            checked_at_ms,
            check_due: true,
        });
    }
    let (conn, repair) = open_repairing(path)?;
    Ok(Opened {
        conn,
        repair,
        checked_at_ms: crate::closed::now_ms(),
        check_due: false,
    })
}

/// The database has every migration of this build.
fn up_to_date(path: &Path) -> bool {
    Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .ok()
    .and_then(|conn| {
        conn.busy_timeout(crate::BUSY_TIMEOUT).ok()?;
        schema_version(&conn)
    })
    .is_some_and(|v| v >= crate::latest_version())
}

/// Repairs the damaged database at `path` (see [`repair`]); when the
/// rebuild loses user data or fails (not for want of room), rolls back to the newest intact copy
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
        // BUG-399: an older copy is no answer to a full disk.
        Err(e) if no_room(&e) => Err(e),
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
        Err(e) if no_room(&e) => return Err(e),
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
        return Err(put_back(&kept, path, e));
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
    // BUG-399: a file that cannot be read now is not one without a header.
    if meta.len() > 0 && read_sqlite_header(path).map_err(io)? {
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
/// it is healthy, new, not there or not an SQLite file. An error: the file
/// could not be checked, which says nothing about its health (BUG-399).
pub fn file_problems(path: &Path) -> Result<Vec<String>, Error> {
    Ok(check_file(path)?.unwrap_or_default())
}

/// The problems of the file at `path`; `None` when it is healthy, new or
/// not there.
fn check_file(path: &Path) -> Result<Option<Vec<String>>, Error> {
    if std::fs::metadata(path).map(|m| m.len()).unwrap_or(0) == 0 {
        return Ok(None);
    }
    // Not an SQLite file at all (BUG-078): nothing to repair from; opening
    // fails as before and the app says so instead of an empty library.
    if !read_sqlite_header(path).map_err(io)? {
        return Ok(None);
    }
    let conn = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    conn.busy_timeout(crate::BUSY_TIMEOUT)?;
    let problems = damage(&conn)?;
    Ok((!problems.is_empty()).then_some(problems))
}

/// The file starts with the SQLite magic `SQLite format 3\0`.
pub(crate) fn has_sqlite_header(path: &Path) -> bool {
    read_sqlite_header(path).unwrap_or(false)
}

/// [`has_sqlite_header`], or why the file could not be read.
fn read_sqlite_header(path: &Path) -> std::io::Result<bool> {
    use std::io::Read;
    let mut magic = [0u8; 16];
    match std::fs::File::open(path).and_then(|mut f| f.read_exact(&mut magic)) {
        Ok(()) => Ok(&magic == b"SQLite format 3\0"),
        Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => Ok(false),
        Err(e) => Err(e),
    }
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
    stored_version(conn).ok().flatten()
}

/// [`schema_version`], or why the history could not be read.
fn stored_version(conn: &Connection) -> rusqlite::Result<Option<i64>> {
    conn.query_row(
        &format!("SELECT max(version) FROM {HISTORY_TABLE}"),
        [],
        |r| r.get(0),
    )
}

pub(crate) fn sibling(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(suffix);
    PathBuf::from(name)
}

/// Moves `from` (and its `-wal`/`-shm`) to `to`: all of them or, on an
/// error, none. Never writes over a file that is there (BUG-399).
fn move_db(from: &Path, to: &Path) -> Result<(), Error> {
    let parts: Vec<(PathBuf, PathBuf)> = ["", "-wal", "-shm"]
        .iter()
        .map(|ext| (sibling(from, ext), sibling(to, ext)))
        .filter(|(a, _)| a.exists())
        .collect();
    if parts.iter().any(|(_, b)| b.exists()) {
        return Err(Error::Io("a file is in the way of the library".to_owned()));
    }
    for (i, (a, b)) in parts.iter().enumerate() {
        if let Err(e) = std::fs::rename(a, b) {
            for (a, b) in &parts[..i] {
                let _ = std::fs::rename(b, a);
            }
            return Err(io(e));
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

/// A failed file operation. A full disk keeps its meaning (BUG-399): the
/// same error as SQLite's own.
pub(crate) fn io(e: std::io::Error) -> Error {
    use std::io::ErrorKind::{QuotaExceeded, StorageFull};
    if matches!(e.kind(), StorageFull | QuotaExceeded) {
        let full = rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_FULL);
        return Error::Sqlite(rusqlite::Error::SqliteFailure(full, Some(e.to_string())));
    }
    Error::Io(e.to_string())
}

/// There was no room for the repair: it will do once there is.
fn no_room(e: &Error) -> bool {
    let Error::Sqlite(rusqlite::Error::SqliteFailure(f, _)) = e else {
        return false;
    };
    f.code == rusqlite::ErrorCode::DiskFull
        // The 32 KB `-shm` of the new database did not fit.
        || f.extended_code == rusqlite::ffi::SQLITE_IOERR_SHMSIZE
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
/// repair (no file, an empty one, not an SQLite file). A full disk or a lock
/// is an error, the file stays (BUG-399).
pub fn repair_file(path: &Path, force: bool) -> Result<Option<RepairReport>, Error> {
    if std::fs::metadata(path).map(|m| m.len()).unwrap_or(0) == 0 || !has_sqlite_header(path) {
        return Ok(None);
    }
    let problems = match check_file(path) {
        Ok(Some(p)) => p,
        Ok(None) if force => vec!["repair requested by the user".to_owned()],
        Ok(None) => return Ok(None),
        Err(e) if force && is_unreadable(&e) => vec![e.to_string()],
        Err(e) => return Err(e),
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

/// Puts the file kept at `kept` back at `path` after `e` stopped its repair;
/// returns `e`, which says where the file is if it could not go back.
fn put_back(kept: &Path, path: &Path, e: Error) -> Error {
    match move_db(kept, path) {
        Ok(()) => e,
        Err(back) => Error::Io(format!(
            "{e}; the library is kept as {} ({back})",
            kept.file_name().unwrap_or_default().to_string_lossy()
        )),
    }
}

/// Repairs the damaged database at `path` (see the module docs).
pub fn repair(path: &Path, problems: Vec<String>) -> Result<RepairReport, Error> {
    let ms = unix_ms();
    let kept = sibling(path, &format!(".corrupt-{ms}"));
    move_db(path, &kept)?;
    // Reads go to a working copy: the kept file stays as it was.
    let work = sibling(path, &format!(".recovering-{ms}"));
    if let Err(e) = copy_db(&kept, &work) {
        // BUG-399: no room for the working copy. Nothing was made yet.
        remove_db(&work);
        return Err(put_back(&kept, path, e));
    }
    let result = rebuild(path, &work);
    remove_db(&work);
    let (tables, orphans_dropped) = match result {
        Ok(r) => r,
        Err(e) => {
            // Nothing usable was made: put the damaged file back, so the
            // next start tries again and nothing is lost.
            remove_db(path);
            return Err(put_back(&kept, path, e));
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
    crate::configure(&mut conn)?;
    conn.pragma_update(None, "journal_mode", "WAL")?;
    // The same schema version as the damaged file, so the rows fit; the
    // pending migrations run afterwards as on any start.
    // BUG-078: without a readable schema there is nothing to save; a new
    // empty library in its place would look like a lost one.
    let version = match stored_version(&src).map_err(Error::Sqlite) {
        Ok(Some(version)) => version,
        // The first read makes the `-shm` of the working copy.
        Err(e) if no_room(&e) => return Err(e),
        _ => {
            return Err(Error::Io(
                "the damaged library has no readable schema".to_owned(),
            ));
        }
    };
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
    match whole {
        Ok(()) => return Ok(out),
        Err(e) if no_room(&e) => return Err(e),
        Err(_) => out.damaged = true,
    }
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

#[cfg(test)]
mod tests {
    use super::*;

    fn library(dir: &Path) -> PathBuf {
        let db = dir.join("library.db");
        let conn = crate::open(&db).unwrap();
        conn.execute_batch(
            "INSERT INTO user_tags (profile_id, name, name_key, created_at_ms)
             SELECT id, 'mine', 'mine', 1 FROM profiles",
        )
        .unwrap();
        // One file: nothing of the library is only in the log.
        conn.pragma_update(None, "journal_mode", "DELETE").unwrap();
        drop(conn);
        db
    }

    fn names(dir: &Path) -> Vec<String> {
        let mut v: Vec<String> = std::fs::read_dir(dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        v.sort();
        v
    }

    fn tags(conn: &Connection) -> i64 {
        conn.query_row("SELECT count(*) FROM user_tags", [], |r| r.get(0))
            .unwrap()
    }

    fn break_page(db: &Path, at: u64) {
        use std::io::{Seek, SeekFrom, Write};
        let mut f = std::fs::OpenOptions::new().write(true).open(db).unwrap();
        f.seek(SeekFrom::Start(at)).unwrap();
        f.write_all(&[0x42, 0xff, 0xff, 0xff]).unwrap();
    }

    /// BUG-399: what a sound file cannot help. Each of these moved a healthy
    /// library aside.
    #[test]
    fn an_error_that_is_not_the_files_starts_no_repair() {
        // Another program holds the file.
        let dir = tempfile::tempdir().unwrap();
        let db = library(dir.path());
        let holder = Connection::open(&db).unwrap();
        holder.execute_batch("BEGIN EXCLUSIVE").unwrap();
        let before = names(dir.path());
        let e = open_repairing(&db).unwrap_err();
        assert!(
            matches!(&e, Error::Sqlite(e)
                if e.sqlite_error_code() == Some(rusqlite::ErrorCode::DatabaseBusy)),
            "{e}"
        );
        assert_eq!(names(dir.path()), before);
        drop(holder);
        let (conn, report) = open_repairing(&db).unwrap();
        assert!(report.is_none());
        assert_eq!(tags(&conn), 1);
        conn.pragma_update(None, "journal_mode", "WAL").unwrap();
        drop(conn);

        // The log next to it cannot be opened.
        std::fs::create_dir(sibling(&db, "-wal")).unwrap();
        let before = names(dir.path());
        let bytes = std::fs::read(&db).unwrap();
        assert!(open_repairing(&db).is_err());
        assert!(repair_file(&db, true).is_err(), "not on request either");
        assert!(file_problems(&db).is_err());
        assert_eq!(names(dir.path()), before);
        assert_eq!(std::fs::read(&db).unwrap(), bytes);
    }

    /// BUG-399: a file that cannot be read now is not one that lost its
    /// header, so an older copy does not take its place.
    #[cfg(unix)]
    #[test]
    fn a_file_that_cannot_be_read_is_not_rolled_back() {
        let dir = tempfile::tempdir().unwrap();
        let db = library(dir.path());
        drop(open_repairing(&db).unwrap());
        assert!(backups::newest_intact(&db).is_some());
        // Reading a folder fails also for root, whom no file mode stops.
        std::fs::remove_file(&db).unwrap();
        std::fs::create_dir(&db).unwrap();
        std::fs::write(db.join("x"), "x").unwrap();
        let before = names(dir.path());
        assert!(open_repairing(&db).is_err());
        assert_eq!(names(dir.path()), before);
    }

    /// BUG-399: no room for the working copy (here: a log that cannot be
    /// copied). The damaged file goes back where it was.
    #[test]
    fn a_repair_that_cannot_start_puts_the_file_back() {
        let dir = tempfile::tempdir().unwrap();
        let db = library(dir.path());
        std::fs::create_dir(sibling(&db, "-wal")).unwrap();
        let before = names(dir.path());
        let bytes = std::fs::read(&db).unwrap();
        assert!(repair(&db, vec!["damaged".to_owned()]).is_err());
        assert_eq!(names(dir.path()), before);
        assert_eq!(std::fs::read(&db).unwrap(), bytes);
    }

    #[test]
    fn a_move_takes_all_files_or_none_and_overwrites_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let (a, b) = (dir.path().join("a"), dir.path().join("b"));
        std::fs::write(&a, "a").unwrap();
        std::fs::write(sibling(&a, "-wal"), "a wal").unwrap();
        std::fs::write(sibling(&b, "-wal"), "of another").unwrap();
        assert!(move_db(&a, &b).is_err());
        assert_eq!(names(dir.path()), ["a", "a-wal", "b-wal"]);
        assert_eq!(std::fs::read(sibling(&b, "-wal")).unwrap(), b"of another");
        let full = io(std::io::Error::from(std::io::ErrorKind::StorageFull));
        assert!(no_room(&full), "{full}");
        for (code, want) in [
            (rusqlite::ffi::SQLITE_IOERR_SHMSIZE, true),
            (rusqlite::ffi::SQLITE_IOERR_READ, false),
            (rusqlite::ffi::SQLITE_CORRUPT, false),
        ] {
            let e = rusqlite::Error::SqliteFailure(rusqlite::ffi::Error::new(code), None);
            assert_eq!(no_room(&Error::Sqlite(e)), want, "{code}");
        }
        let e = put_back(&a, &b, Error::Io("disk full".to_owned()));
        assert!(e.to_string().contains("kept as a"), "{e}");
    }

    /// Real damage is repaired also when the check cannot run and SQLite
    /// answers with an error instead of rows: malformed (11), not a database
    /// (26) and the generic one (1).
    #[test]
    fn damage_that_shows_as_an_error_is_still_damage() {
        use rusqlite::ffi::{SQLITE_CORRUPT, SQLITE_ERROR, SQLITE_NOTADB};
        let dir = tempfile::tempdir().unwrap();
        let db = library(dir.path());
        // The copy a repair without a readable schema goes back to.
        drop(open_repairing(&db).unwrap());
        let whole = std::fs::read(&db).unwrap();
        for (at, code) in [
            (18, SQLITE_NOTADB),
            (28, SQLITE_CORRUPT),
            (44, SQLITE_ERROR),
            (100, SQLITE_CORRUPT),
        ] {
            std::fs::write(&db, &whole).unwrap();
            break_page(&db, at);
            {
                let conn = Connection::open(&db).unwrap();
                let e = conn
                    .query_row("PRAGMA quick_check", [], |_| Ok(()))
                    .unwrap_err();
                let rusqlite::Error::SqliteFailure(f, _) = &e else {
                    panic!("{at}: {e}");
                };
                assert_eq!(f.extended_code & 0xff, code, "{at}: {e}");
            }
            let (conn, report) = open_repairing(&db).unwrap();
            let report = report.unwrap_or_else(|| panic!("{at}: repaired"));
            assert!(report.kept.exists(), "{at}: the damaged file is kept");
            assert_eq!(tags(&conn), 1, "{at}: the user's data is there");
        }
    }

    /// A file cut short, as after a full disk or a lost cache of the drive.
    #[test]
    fn a_file_cut_short_is_repaired() {
        let dir = tempfile::tempdir().unwrap();
        let db = library(dir.path());
        drop(open_repairing(&db).unwrap());
        let whole = std::fs::read(&db).unwrap();
        for len in [100, 4096, whole.len() / 2] {
            std::fs::write(&db, &whole[..len]).unwrap();
            let (conn, report) = open_repairing(&db).unwrap();
            assert!(report.is_some(), "{len}");
            assert_eq!(tags(&conn), 1, "{len}: the user's data is there");
        }
    }

    /// BUG-399 on a really full disk: `PA_SMALL_DISK` is an empty folder on
    /// a disk of its own of about 20 MB, e.g. `docker run --tmpfs
    /// /small:size=20m -e PA_SMALL_DISK=/small …`.
    #[test]
    #[ignore = "needs a small disk: PA_SMALL_DISK"]
    fn a_full_disk_leaves_the_library_alone() {
        let disk = PathBuf::from(std::env::var("PA_SMALL_DISK").expect("PA_SMALL_DISK"));
        for with_copy in [false, true] {
            for free_kb in [0usize, 16, 24, 64, 2000] {
                let dir = tempfile::tempdir_in(&disk).unwrap();
                let db = library(dir.path());
                if with_copy {
                    drop(open_repairing(&db).unwrap());
                }
                let conn = Connection::open(&db).unwrap();
                conn.pragma_update(None, "journal_mode", "WAL").unwrap();
                drop(conn);
                let filler = dir.path().join("filler");
                let mut f = std::fs::File::create(&filler).unwrap();
                while std::io::Write::write(&mut f, &[1u8; 4096]).is_ok_and(|n| n > 0) {}
                let full = f.metadata().unwrap().len();
                f.set_len(full - (free_kb as u64) * 1024).unwrap();
                let opened = open_repairing(&db);
                println!(
                    "copy {with_copy}, {free_kb} KB free: {:?}",
                    opened.as_ref().map(|(_, r)| r)
                );
                drop(opened);
                assert!(db.exists());
                // The user presses «Восстановить»: no room, or room for the
                // copy in backups/ but not for a rebuild.
                if free_kb == 0 || free_kb > 1000 {
                    let e = repair_file(&db, true).unwrap_err();
                    println!("on request: {e}");
                }
                drop(f);
                std::fs::remove_file(&filler).unwrap();
                assert!(names(dir.path()).iter().all(|n| !n.contains(".corrupt-")));
                let (conn, report) = open_repairing(&db).unwrap();
                assert!(report.is_none(), "{report:?}");
                assert_eq!(tags(&conn), 1);
            }
        }
    }

    /// A library that is really damaged, a copy without the user's last tag,
    /// and any amount of room between none and enough: the older copy never
    /// takes the place of the library.
    #[test]
    #[ignore = "needs a small disk: PA_SMALL_DISK"]
    fn a_full_disk_brings_no_older_copy_back() {
        let disk = PathBuf::from(std::env::var("PA_SMALL_DISK").expect("PA_SMALL_DISK"));
        let mut refused = 0;
        // A multiple of the page size; the library itself is about 1.5 MB.
        for free_kb in (0usize..4200).step_by(12) {
            let dir = tempfile::tempdir_in(&disk).unwrap();
            let db = library(dir.path());
            let (conn, _) = open_repairing(&db).unwrap();
            backups::make_copy(&conn, &db, backups::CopyKind::Daily).unwrap();
            conn.execute_batch(
                "INSERT INTO user_tags (profile_id, name, name_key, created_at_ms)
                 SELECT id, 'newer', 'newer', 2 FROM profiles;
                 CREATE TABLE junk(a); CREATE INDEX junk_i ON junk(a);
                 WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 3000)
                 INSERT INTO junk SELECT i FROM n;",
            )
            .unwrap();
            let page: i64 = conn
                .query_row(
                    "SELECT rootpage FROM sqlite_schema WHERE name = 'junk_i'",
                    [],
                    |r| r.get(0),
                )
                .unwrap();
            drop(conn);
            break_page(&db, (page as u64 - 1) * 4096);
            let filler = dir.path().join("filler");
            let mut f = std::fs::File::create(&filler).unwrap();
            while std::io::Write::write(&mut f, &[1u8; 4096]).is_ok_and(|n| n > 0) {}
            let full = f.metadata().unwrap().len();
            f.set_len(full - (free_kb as u64) * 1024).unwrap();
            match open_repairing(&db) {
                Ok((conn, _)) => assert_eq!(tags(&conn), 2, "{free_kb} KB free"),
                Err(_) => refused += 1,
            }
            drop(f);
            std::fs::remove_file(&filler).unwrap();
            let (conn, _) = open_repairing(&db).unwrap();
            assert_eq!(tags(&conn), 2, "{free_kb} KB free, then enough");
        }
        assert!(refused > 0, "the disk was full at times");
    }
}
