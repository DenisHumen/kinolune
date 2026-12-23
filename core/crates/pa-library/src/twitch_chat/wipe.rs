// SPDX-License-Identifier: MPL-2.0
//! Deleting for good: also in the copies of the library, and again after a
//! rollback to one of them.
//!
//! The list of [`Forget`]s is kept twice: in the database and in a text file
//! beside the copies ([`mirror_path`]). The database is what goes back in
//! time, the file is not. The file holds what the forgets hold — scopes, ids
//! and logins, no text of messages.

use std::path::{Path, PathBuf};

use rusqlite::{Connection, OpenFlags, OptionalExtension};

use super::{Forget, Scope, forget, forgets, has_tables};
use crate::repair::sibling;
use crate::{Error, backups};

fn file_name(db: &Path) -> String {
    db.file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// The list of forgets of the library at `db`.
pub fn mirror_path(db: &Path) -> PathBuf {
    backups::backups_dir(db).join(format!("{}.chat-forgets", file_name(db)))
}

/// What became of the copies of the library.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Wiped {
    /// Copies the lines were removed from (or had none of them).
    pub cleaned: usize,
    /// Kept files that cannot be opened: what is in them stays.
    pub unreadable: usize,
}

/// `(profile sync id, forget)` of every line of the file. Tabs do not occur
/// in ids and logins; a line that does not fit is skipped.
fn read_mirror(path: &Path) -> Vec<(String, Forget)> {
    std::fs::read_to_string(path)
        .unwrap_or_default()
        .lines()
        .filter_map(|line| {
            let mut parts = line.split('\t');
            let profile = parts.next()?.to_owned();
            let forget = Forget {
                scope: Scope::parse(parts.next()?)?,
                key: parts.next()?.to_owned(),
                login: parts.next()?.to_owned(),
                until_ms: parts.next()?.parse().ok()?,
                at_ms: parts.next()?.parse().ok()?,
            };
            Some((profile, forget))
        })
        .collect()
}

/// Every forget of the database, by the sync id of its profile.
fn all_forgets(conn: &Connection) -> Result<Vec<(String, Vec<Forget>)>, Error> {
    let profiles: Vec<(i64, String)> = conn
        .prepare("SELECT id, sync_id FROM profiles ORDER BY id")?
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    profiles
        .into_iter()
        .map(|(id, sync_id)| Ok((sync_id, forgets(conn, id)?)))
        .collect()
}

fn write_mirror(all: &[(String, Vec<Forget>)], db: &Path) -> Result<(), Error> {
    use std::fmt::Write as _;
    let io = |e: std::io::Error| Error::Io(e.to_string());
    let mut text = String::new();
    for (profile, list) in all {
        for f in list {
            let plain = [profile, &f.key, &f.login]
                .iter()
                .all(|s| !s.contains(['\t', '\n', '\r']));
            if plain {
                let scope = f.scope.as_str();
                let (key, login, until, at) = (&f.key, &f.login, f.until_ms, f.at_ms);
                let _ = writeln!(text, "{profile}\t{scope}\t{key}\t{login}\t{until}\t{at}");
            }
        }
    }
    let path = mirror_path(db);
    std::fs::create_dir_all(backups::backups_dir(db)).map_err(io)?;
    let tmp = sibling(&path, ".tmp");
    std::fs::write(&tmp, text).map_err(io)?;
    std::fs::OpenOptions::new()
        .write(true)
        .open(&tmp)
        .and_then(|f| f.sync_all())
        .map_err(io)?;
    std::fs::rename(&tmp, &path).map_err(io)
}

/// After [`forget`] in the library at `db` (which `conn` has open): writes
/// the list beside the copies and removes the lines from every copy, from
/// the copies earlier builds kept, and from the damaged files put aside.
/// The copies are other files, so this may run on a connection of its own.
pub fn forget_everywhere(conn: &Connection, db: &Path) -> Result<Wiped, Error> {
    let all = all_forgets(conn)?;
    write_mirror(&all, db)?;
    let mut out = Wiped::default();
    for copy in kept_files(db) {
        match clean(&copy, &all) {
            Ok(()) => out.cleaned += 1,
            Err(_) => out.unreadable += 1,
        }
    }
    Ok(out)
}

fn kept_files(db: &Path) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = backups::list(db).into_iter().map(|c| c.path).collect();
    let name = file_name(db);
    let dir = db.parent().filter(|p| !p.as_os_str().is_empty());
    let beside = std::fs::read_dir(dir.unwrap_or_else(|| Path::new(".")));
    for e in beside.into_iter().flatten().flatten() {
        let file = e.file_name().to_string_lossy().into_owned();
        let kept = file.strip_prefix(&name).is_some_and(|rest| {
            (rest == ".pre-migration"
                || rest.starts_with(".corrupt-")
                || rest.starts_with(".replaced-"))
                && !rest.ends_with("-wal")
                && !rest.ends_with("-shm")
        });
        if kept {
            out.push(e.path());
        }
    }
    out
}

fn clean(copy: &Path, all: &[(String, Vec<Forget>)]) -> Result<(), Error> {
    let conn = Connection::open_with_flags(
        copy,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    crate::configure(&conn)?;
    if !has_tables(&conn)? {
        return Ok(());
    }
    for (sync_id, list) in all {
        if let Some(profile) = profile_id(&conn, sync_id)? {
            forget(&conn, profile, list)?;
        }
    }
    // A copy is one file: no log of its own stays beside it.
    conn.query_row("PRAGMA journal_mode = DELETE", [], |_| Ok(()))?;
    Ok(())
}

pub(super) fn profile_id(conn: &Connection, sync_id: &str) -> Result<Option<i64>, Error> {
    Ok(conn
        .query_row(
            "SELECT id FROM profiles WHERE sync_id = ?1",
            [sync_id],
            |r| r.get(0),
        )
        .optional()?)
}

/// Applies the list beside the copies to the library at `db` that `conn`
/// has open: after a rollback the database does not know what was deleted
/// since. Returns whether something was news. Every open does it.
pub fn reapply(conn: &Connection, db: &Path) -> Result<bool, Error> {
    let list = read_mirror(&mirror_path(db));
    if list.is_empty() || !has_tables(conn)? {
        return Ok(false);
    }
    let mut news = false;
    for (sync_id, f) in list {
        if let Some(profile) = profile_id(conn, &sync_id)? {
            news |= !forget(conn, profile, &[f])?.is_empty();
        }
    }
    Ok(news)
}
