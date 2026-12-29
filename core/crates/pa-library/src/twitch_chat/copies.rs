// SPDX-License-Identifier: MPL-2.0
//! Deleting for good: also in the copies of the library, and again after a
//! rollback to one of them.
//!
//! The list of [`Forget`]s is kept twice: in the database and in a text file
//! beside the copies ([`mirror_path`]). The database is what goes back in
//! time, the file is not. The file holds what the forgets hold — scopes, ids
//! and logins, no text of messages — and the ids of the conversation lines
//! whose text or quote a moderator deleted. A profile that is no more stays
//! in it: its rows are gone from the database, but not from the copies.
//!
//! The database knows whether the copies are behind ([`unfinished`]): what a
//! crash, a full disk or a busy file left undone is done later.

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

use rusqlite::{Connection, OpenFlags, OptionalExtension};

use super::moderate::{drop_quote, drop_quotes};
use super::{Forget, Scope, find, finish_forgets, forget, forgets, has_tables, replace, securely};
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

/// What must not be in a copy, by the sync id of the profile.
#[derive(Debug, Default)]
struct Listed {
    forgets: Vec<Forget>,
    /// Message ids whose text a moderator deleted.
    deleted: Vec<String>,
    /// Message ids whose quote went with the answered message.
    quotes: Vec<String>,
}

type List = BTreeMap<String, Listed>;

const DELETED: &str = "deleted";
const QUOTE: &str = "quote";

/// Tabs do not occur in ids and logins; a line that does not fit is skipped.
fn read_mirror(path: &Path) -> List {
    let mut out = List::new();
    for line in std::fs::read_to_string(path).unwrap_or_default().lines() {
        let parts: Vec<&str> = line.split('\t').collect();
        match parts[..] {
            [profile, DELETED, id] => {
                let to = out.entry(profile.to_owned()).or_default();
                to.deleted.push(id.to_owned());
            }
            [profile, QUOTE, id] => {
                let to = out.entry(profile.to_owned()).or_default();
                to.quotes.push(id.to_owned());
            }
            [profile, scope, key, login, until, at] => {
                if let (Some(scope), Ok(until_ms), Ok(at_ms)) =
                    (Scope::parse(scope), until.parse(), at.parse())
                {
                    out.entry(profile.to_owned())
                        .or_default()
                        .forgets
                        .push(Forget {
                            scope,
                            key: key.to_owned(),
                            login: login.to_owned(),
                            until_ms,
                            at_ms,
                        });
                }
            }
            _ => {}
        }
    }
    out
}

/// A profile is about to be deleted, and its `forgets` with it: the copies
/// still have to lose its conversation. Part of the same transaction.
pub(super) fn profile_gone(
    conn: &Connection,
    sync_id: &str,
    forgets: &[Forget],
) -> Result<(), Error> {
    outdated(conn)?;
    let text = serde_json::to_string(forgets).map_err(|e| Error::Io(e.to_string()))?;
    conn.execute(
        "UPDATE twitch_chat_sync SET
             state = json_patch(state, json_object('gone', json_object(?1, json(?2))))
         WHERE dest = 'copies'",
        [sync_id, &text],
    )?;
    Ok(())
}

/// What [`profile_gone`] noted, by the sync id of the profile.
fn gone(conn: &Connection) -> Result<BTreeMap<String, Vec<Forget>>, Error> {
    let text: Option<String> = conn
        .query_row(
            "SELECT state ->> '$.gone' FROM twitch_chat_sync WHERE dest = 'copies'",
            [],
            |r| r.get(0),
        )
        .optional()?
        .flatten();
    Ok(text
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or_default())
}

/// What the database knows as deleted. A profile that is there speaks for
/// itself, also when it was deleted once and another device kept it.
fn list(conn: &Connection) -> Result<List, Error> {
    let profiles: Vec<(i64, String)> = conn
        .prepare("SELECT id, sync_id FROM profiles ORDER BY id")?
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    let ids = |profile: i64, what: &str| -> Result<Vec<String>, Error> {
        Ok(conn
            .prepare(&format!(
                "SELECT message_id FROM twitch_chat_lines WHERE profile_id = ?1 AND {what} = 1"
            ))?
            .query_map([profile], |r| r.get(0))?
            .collect::<Result<_, _>>()?)
    };
    let mut out = profiles
        .into_iter()
        .map(|(id, sync_id)| {
            let listed = Listed {
                forgets: forgets(conn, id)?,
                deleted: ids(id, "deleted")?,
                quotes: ids(id, "quote_deleted")?,
            };
            Ok((sync_id, listed))
        })
        .collect::<Result<List, Error>>()?;
    for (sync_id, forgets) in gone(conn)? {
        out.entry(sync_id).or_insert_with(|| Listed {
            forgets,
            ..Listed::default()
        });
    }
    Ok(out)
}

fn write_mirror(all: &List, db: &Path) -> Result<(), Error> {
    use std::fmt::Write as _;
    let io = |e: std::io::Error| Error::Io(e.to_string());
    let plain = |s: &str| !s.contains(['\t', '\n', '\r']);
    let mut text = String::new();
    for (profile, listed) in all.iter().filter(|(p, _)| plain(p)) {
        for f in &listed.forgets {
            if plain(&f.key) && plain(&f.login) {
                let scope = f.scope.as_str();
                let (key, login, until, at) = (&f.key, &f.login, f.until_ms, f.at_ms);
                let _ = writeln!(text, "{profile}\t{scope}\t{key}\t{login}\t{until}\t{at}");
            }
        }
        for (what, ids) in [(DELETED, &listed.deleted), (QUOTE, &listed.quotes)] {
            for id in ids.iter().filter(|id| plain(id)) {
                let _ = writeln!(text, "{profile}\t{what}\t{id}");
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

/// Text is about to go from the database: the copies and the list beside
/// them are behind until [`forget_everywhere`]. Part of the transaction that
/// takes the text away.
pub(super) fn outdated(conn: &Connection) -> Result<(), Error> {
    conn.prepare_cached(
        "INSERT INTO twitch_chat_sync (dest, state) VALUES ('copies', '{\"behind\":1}')
         ON CONFLICT (dest) DO UPDATE SET
             state = json_set(state, '$.behind', ifnull(state ->> '$.behind', 0) + 1)",
    )?
    .execute([])?;
    Ok(())
}

/// Grows with every [`outdated`]; 0: the copies are clean.
fn behind(conn: &Connection) -> Result<i64, Error> {
    Ok(conn
        .query_row(
            "SELECT ifnull(state ->> '$.behind', 0) FROM twitch_chat_sync WHERE dest = 'copies'",
            [],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(0))
}

/// Whether something deleted is still in the database or in its copies:
/// call [`forget_everywhere`].
pub fn unfinished(conn: &Connection) -> Result<bool, Error> {
    if !has_tables(conn)? {
        return Ok(false);
    }
    let lines: bool = conn.query_row(
        "SELECT EXISTS (SELECT 1 FROM twitch_chat_forgets WHERE applied <> 1)",
        [],
        |r| r.get(0),
    )?;
    Ok(lines || behind(conn)? > 0)
}

/// After [`remember`](super::remember) or [`moderate`](super::moderate) in
/// the library at `db` (which `conn` has open): writes the list beside the
/// copies, removes the lines here, then from every copy, from the copies
/// earlier builds kept, and from the damaged files put aside. An error, or a
/// crash on the way: [`unfinished`] says so, and the next call goes on. The
/// copies are other files, so this may run on a connection of its own.
pub fn forget_everywhere(conn: &Connection, db: &Path) -> Result<Wiped, Error> {
    let was = behind(conn)?;
    let mut all = list(conn)?;
    // Deleted profiles the database went back to before.
    for (sync_id, listed) in read_mirror(&mirror_path(db)) {
        all.entry(sync_id).or_insert(listed);
    }
    // First, so that no rollback in between brings anything back; without
    // the list (a full disk) the lines go all the same.
    let listed = write_mirror(&all, db);
    finish_forgets(conn)?;
    let mut out = Wiped::default();
    let mut busy = false;
    for copy in kept_files(db) {
        match clean(&copy, &all) {
            Ok(()) => out.cleaned += 1,
            Err(e) => {
                busy |= is_busy(&e);
                out.unreadable += 1;
            }
        }
    }
    listed?;
    if !busy {
        // Unless more was deleted meanwhile.
        conn.execute(
            "UPDATE twitch_chat_sync SET state = json_set(state, '$.behind', 0)
             WHERE dest = 'copies' AND state ->> '$.behind' = ?1",
            [was],
        )?;
    }
    Ok(out)
}

fn is_busy(e: &Error) -> bool {
    use rusqlite::ErrorCode::{CannotOpen, DatabaseBusy, DatabaseLocked};
    matches!(e, Error::Sqlite(rusqlite::Error::SqliteFailure(f, _))
        if matches!(f.code, DatabaseBusy | DatabaseLocked | CannotOpen))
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

fn clean(copy: &Path, all: &List) -> Result<(), Error> {
    let mut conn = Connection::open_with_flags(
        copy,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    crate::configure(&mut conn)?;
    if !has_tables(&conn)? {
        return Ok(());
    }
    apply(&conn, all)?;
    // Made between the two halves of a deletion.
    finish_forgets(&conn)?;
    // A copy is one file: no log of its own stays beside it.
    conn.query_row("PRAGMA journal_mode = DELETE", [], |_| Ok(()))?;
    Ok(())
}

/// Takes what is listed out of a database that may not know of it. Returns
/// whether something was news.
fn apply(conn: &Connection, all: &List) -> Result<bool, Error> {
    let mut news = false;
    for (sync_id, listed) in all {
        let Some(profile) = profile_id(conn, sync_id)? else {
            continue;
        };
        news |= !forget(conn, profile, &listed.forgets)?.is_empty();
        news |= securely(conn, |conn| {
            let mut n = 0;
            for id in &listed.deleted {
                if let Some((row, old)) = find(conn, profile, id)?
                    && !old.deleted
                {
                    replace(conn, row, &old, &old.without_text())?;
                    drop_quotes(conn, profile, id)?;
                    n += 1;
                }
            }
            for id in &listed.quotes {
                if let Some((row, old)) = find(conn, profile, id)?
                    && !old.quote_deleted
                    && !old.deleted
                {
                    drop_quote(conn, row, true)?;
                    n += 1;
                }
            }
            Ok(n > 0)
        })?;
    }
    if news {
        super::checkpoint(conn);
    }
    Ok(news)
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
    let mut list = read_mirror(&mirror_path(db));
    if list.is_empty() || !has_tables(conn)? {
        return Ok(false);
    }
    // This database knows that the profile was deleted, and has it: another
    // device kept it, and its conversation there stays.
    for (sync_id, known) in gone(conn)? {
        if let Some(listed) = list.get_mut(&sync_id) {
            let known: BTreeSet<_> = known.iter().map(|f| (f.scope, &f.key, f.at_ms)).collect();
            listed
                .forgets
                .retain(|f| !known.contains(&(f.scope, &f.key, f.at_ms)));
        }
    }
    apply(conn, &list)
}
