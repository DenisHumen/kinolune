// SPDX-License-Identifier: MPL-2.0
//! What the user deletes. The [`Forget`] is written down first, in a moment:
//! from then on nothing that matches is accepted. The lines go after it in
//! short transactions ([`finish_forgets`]), so that the rest of the app —
//! the progress of a playing film — never waits long for the database. What
//! a crash interrupted goes on with the next start.

use std::time::{Duration, Instant};

use rusqlite::{Connection, params};

use super::moderate::drop_quote;
use super::{
    COLUMNS, FOREVER_MS, FTS, Forget, Line, Scope, checkpoint, copies, files, find_row, index_add,
    index_remove, read_line, scrub, securely, select,
};
use crate::Error;

/// A transaction takes no more work after this long. The wait for the
/// database counts too, so each does one piece of work before it looks.
const STEP: Duration = Duration::from_millis(25);
/// The database is free for others in between: this long at least, and half
/// as long as the step took with its commit, which a slow disk makes long.
const PAUSE: Duration = Duration::from_millis(10);
/// Most lines that go in one transaction when nothing else is there: about
/// a second on a computer.
const AT_ONCE: i64 = 300_000;
/// Fewer lines go one by one.
const BULK: i64 = 1000;
/// Rows of one step of a deletion in bulk.
const BULK_STEP: i64 = 400;
/// Most lines that are indexed anew after a deletion in bulk.
const KEPT: i64 = 10_000;

/// What the user deleted in `profile`.
pub fn forgets(conn: &Connection, profile: i64) -> Result<Vec<Forget>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT scope, key, login, until_ms, at_ms FROM twitch_chat_forgets
         WHERE profile_id = ?1 ORDER BY scope, key",
    )?;
    let mut rows = stmt.query([profile])?;
    let mut out = Vec::new();
    while let Some(r) = rows.next()? {
        if let Some(scope) = Scope::parse(&r.get::<_, String>(0)?) {
            out.push(Forget {
                scope,
                key: r.get(1)?,
                login: r.get(2)?,
                until_ms: r.get(3)?,
                at_ms: r.get(4)?,
            });
        }
    }
    Ok(out)
}

/// Remembers `new` and removes what matches from the conversations of
/// `profile` in this database. Returns the forgets that were news, with the
/// range they really cover; none: nothing changed.
///
/// The copies and the list beside them are the business of
/// [`forget_everywhere`](super::forget_everywhere).
pub fn forget(conn: &Connection, profile: i64, new: &[Forget]) -> Result<Vec<Forget>, Error> {
    let news = remember(conn, profile, new)?;
    if !news.is_empty() {
        finish_forgets(conn)?;
    }
    Ok(news)
}

/// The first half of [`forget`]: from now on nothing that matches is
/// accepted. [`finish_forgets`] removes the lines.
pub fn remember(conn: &Connection, profile: i64, new: &[Forget]) -> Result<Vec<Forget>, Error> {
    securely(conn, |conn| {
        let mut news = Vec::new();
        for f in new.iter().filter(|f| f.valid()) {
            let known = forgets(conn, profile)?;
            let mut f = f.clone();
            if let Some(k) = known.iter().find(|k| k.scope == f.scope && k.key == f.key) {
                if (f.at_ms, f.until_ms, &f.login) <= (k.at_ms, k.until_ms, &k.login) {
                    continue;
                }
                // Taking a «never keep» back does not bring back what an
                // earlier delete took.
                if k.until_ms < FOREVER_MS {
                    f.until_ms = f.until_ms.max(k.until_ms);
                }
            }
            if known.iter().any(|k| k.covers(&f)) {
                continue;
            }
            for k in known.iter().filter(|k| f.covers(k)) {
                conn.execute(
                    "DELETE FROM twitch_chat_forgets
                     WHERE profile_id = ?1 AND scope = ?2 AND key = ?3",
                    params![profile, k.scope.as_str(), k.key],
                )?;
            }
            conn.execute(
                "INSERT OR REPLACE INTO twitch_chat_forgets
                     (profile_id, scope, key, login, until_ms, at_ms)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                params![
                    profile,
                    f.scope.as_str(),
                    f.key,
                    f.login,
                    f.until_ms,
                    f.at_ms
                ],
            )?;
            news.push(f);
        }
        if !news.is_empty() {
            copies::outdated(conn)?;
        }
        Ok(news)
    })
}

/// `f`, and the messages of the same conversation it does not match by
/// itself: the user's own lines to a person who has changed the login since.
/// Another device and an old copy know them only by their ids.
pub fn widened(conn: &Connection, profile: i64, f: Forget) -> Result<Vec<Forget>, Error> {
    let mut out = vec![f];
    if out[0].scope == Scope::Person {
        let linked = pick(conn, profile, &out[0], |f, line, linked| {
            (linked && !f.matches(line)).then_some(true)
        })?;
        for (id, _) in linked {
            if let Some((_, line)) = find_row(conn, id)? {
                let mut one = Forget::new(Scope::Message, &line.message_id, "", line.ts_ms);
                one.until_ms = out[0].until_ms.min(FOREVER_MS - 1).max(line.ts_ms);
                one.at_ms = out[0].at_ms;
                out.push(one);
            }
        }
    }
    Ok(out)
}

/// Removes the lines of every forget that was written down and not carried
/// out yet. Returns whether there was one. Several callers do not disturb
/// each other.
pub fn finish_forgets(conn: &Connection) -> Result<bool, Error> {
    let todo: Vec<(i64, i64, Forget)> = {
        let mut stmt = conn.prepare_cached(
            "SELECT profile_id, applied, scope, key, login, until_ms, at_ms
             FROM twitch_chat_forgets WHERE applied <> 1",
        )?;
        let rows = stmt.query_map([], |r| {
            let scope = Scope::parse(&r.get::<_, String>(2)?);
            Ok((
                r.get(0)?,
                r.get(1)?,
                Forget {
                    // Written by a newer build: matches nothing here.
                    scope: scope.unwrap_or(Scope::Message),
                    key: r.get(3)?,
                    login: r.get(4)?,
                    until_ms: r.get(5)?,
                    at_ms: r.get(6)?,
                },
            ))
        })?;
        rows.collect::<Result<_, _>>()?
    };
    if todo.is_empty() {
        return Ok(false);
    }
    for (profile, applied, f) in &todo {
        if *applied == 0 && everything(conn, *profile, f)? {
            // Done.
        } else if *applied == 2 || worth_bulk(conn, *profile, f)? {
            in_bulk(conn, *profile, f)?;
        } else {
            one_by_one(conn, *profile, f)?;
        }
        securely(conn, |conn| {
            // People nobody talked with any more.
            conn.execute(
                "DELETE FROM twitch_chat_people WHERE profile_id = ?1 AND NOT EXISTS
                     (SELECT 1 FROM twitch_chat_talks t WHERE t.person_id = twitch_chat_people.id)",
                [profile],
            )?;
            set_applied(conn, *profile, f, 1)
        })?;
    }
    checkpoint(conn);
    Ok(true)
}

fn set_applied(conn: &Connection, profile: i64, f: &Forget, state: i64) -> Result<(), Error> {
    conn.execute(
        "UPDATE twitch_chat_forgets SET applied = ?5
         WHERE profile_id = ?1 AND scope = ?2 AND key = ?3 AND at_ms = ?4",
        params![profile, f.scope.as_str(), f.key, f.at_ms, state],
    )?;
    Ok(())
}

/// Lets the others at the database between two steps, unless all of it is
/// one transaction of the caller.
fn pause(conn: &Connection, step: Instant) {
    if conn.is_autocommit() {
        std::thread::sleep(PAUSE.max(step.elapsed() / 2));
    }
}

/// The rows that go: whole (`true`), or only their quote. The last argument
/// of `goes`: a person of the forget is linked to the line. Only the ids
/// stay in memory. Reading does not hold anybody up.
fn pick(
    conn: &Connection,
    profile: i64,
    f: &Forget,
    goes: impl Fn(&Forget, &Line, bool) -> Option<bool>,
) -> Result<Vec<(i64, bool)>, Error> {
    // Narrowed by SQL, decided by `goes`.
    let cond = match f.scope {
        Scope::Message => {
            "(l.message_id = ?2 OR (l.reply_id = ?2 AND l.reply_id <> '')) AND ?3 IS NOT NULL
             AND ?4 IS NOT NULL"
        }
        Scope::Account => "l.ts_ms <= ?4 AND l.account = ?2 AND ?3 IS NOT NULL",
        Scope::Channel => "l.ts_ms <= ?4 AND (l.channel_id = ?2 OR l.channel = ?3)",
        Scope::All | Scope::Person => "l.ts_ms <= ?4 AND ?2 IS NOT NULL AND ?3 IS NOT NULL",
    };
    let people: Vec<i64> = if f.scope == Scope::Person {
        conn.prepare_cached(
            "SELECT id, user_id, login FROM twitch_chat_people WHERE profile_id = ?1",
        )?
        .query_map([profile], |r| {
            Ok((r.get(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?))
        })?
        .filter_map(|r| match r {
            Ok((id, user_id, login)) => f.names(&user_id, &login).then_some(Ok(id)),
            Err(e) => Some(Err(e)),
        })
        .collect::<Result<_, _>>()?
    } else {
        Vec::new()
    };
    let mut linked = conn
        .prepare_cached("SELECT 1 FROM twitch_chat_talks WHERE person_id = ?1 AND line_id = ?2")?;
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {COLUMNS} FROM twitch_chat_lines l WHERE l.profile_id = ?1 AND {cond}"
    ))?;
    let mut rows = stmt.query(params![profile, f.key, f.login, f.until_ms])?;
    let mut out = Vec::new();
    while let Some(r) = rows.next()? {
        let (id, line) = read_line(r)?;
        let mut is_linked = false;
        for person in &people {
            is_linked = is_linked || linked.exists([*person, id])?;
        }
        if let Some(whole) = goes(f, &line, is_linked) {
            out.push((id, whole));
        }
    }
    Ok(out)
}

fn one_by_one(conn: &Connection, profile: i64, f: &Forget) -> Result<(), Error> {
    let only = std::slice::from_ref(f);
    // Whom an own line mentioned under an old login, or before a moderator
    // deleted it, is known from the links only.
    let gone = pick(conn, profile, f, |_, line, linked| {
        match scrub(line, only) {
            Some(_) if linked => Some(true),
            Some(new) => (new != *line).then_some(false),
            None => Some(true),
        }
    })?;
    let mut ids = gone.into_iter().peekable();
    while ids.peek().is_some() {
        let start = Instant::now();
        securely(conn, |conn| {
            while let Some((id, whole)) = ids.next() {
                // As it is by now: somebody else may have been here.
                if let Some((_, line)) = find_row(conn, id)? {
                    if whole {
                        remove_row(conn, id, &line)?;
                    } else {
                        drop_quote(conn, id, false)?;
                    }
                }
                if start.elapsed() >= STEP {
                    break;
                }
            }
            Ok(())
        })?;
        pause(conn, start);
    }
    Ok(())
}

fn remove_row(conn: &Connection, id: i64, line: &Line) -> Result<(), Error> {
    files::mark_erased(conn, id)?;
    index_remove(conn, FTS, id, line)?;
    conn.prepare_cached("DELETE FROM twitch_chat_lines WHERE id = ?1")?
        .execute([id])?;
    Ok(())
}

/// When all there is goes, whole tables are emptied at once, without a look
/// at their rows. `false`: something stays, or it is too much for one
/// transaction.
fn everything(conn: &Connection, profile: i64, f: &Forget) -> Result<bool, Error> {
    if f.scope != Scope::All || !conn.is_autocommit() {
        return Ok(false);
    }
    // With foreign keys on, SQLite looks for the children of every line.
    let was: bool = conn.query_row("PRAGMA foreign_keys", [], |r| r.get(0))?;
    conn.pragma_update(None, "foreign_keys", false)?;
    let done = securely(conn, |conn| {
        let (all, stay): (i64, i64) = conn.query_row(
            "SELECT count(*), count(*) FILTER (WHERE NOT (profile_id = ?1 AND ts_ms <= ?2))
             FROM twitch_chat_lines",
            params![profile, f.until_ms],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        if stay > 0 || all > AT_ONCE {
            return Ok(false);
        }
        files::mark_erased_until(conn, profile, f.until_ms)?;
        conn.execute_batch(&format!(
            "INSERT INTO {FTS} ({FTS}) VALUES ('delete-all');
             DELETE FROM twitch_chat_talks;
             DELETE FROM twitch_chat_people;
             DELETE FROM twitch_chat_lines;"
        ))?;
        Ok(true)
    });
    conn.pragma_update(None, "foreign_keys", was)?;
    done
}

/// Whether nearly everything goes: then the index is cheaper to build anew
/// than to take apart word by word.
fn worth_bulk(conn: &Connection, profile: i64, f: &Forget) -> Result<bool, Error> {
    if f.scope != Scope::All {
        return Ok(false);
    }
    let gone: i64 = conn.query_row(
        "SELECT count(*) FROM twitch_chat_lines WHERE profile_id = ?1 AND ts_ms <= ?2",
        params![profile, f.until_ms],
        |r| r.get(0),
    )?;
    let kept: i64 = conn.query_row(
        "SELECT count(*) FROM (SELECT 1 FROM twitch_chat_lines
             WHERE NOT (profile_id = ?1 AND ts_ms <= ?2) LIMIT ?3)",
        params![profile, f.until_ms, KEPT + 1],
        |r| r.get(0),
    )?;
    Ok(gone >= BULK && kept <= KEPT)
}

/// Removes everything of `profile` up to the time of `f`: the rows first,
/// then the index as a whole. `applied = 2` says that the index still has
/// words of rows that are gone; nobody finds a line by them.
fn in_bulk(conn: &Connection, profile: i64, f: &Forget) -> Result<(), Error> {
    securely(conn, |conn| {
        set_applied(conn, profile, f, 2)?;
        files::mark_erased_until(conn, profile, f.until_ms)
    })?;
    loop {
        let start = Instant::now();
        let all_gone = securely(conn, |conn| {
            loop {
                let step = conn
                    .prepare_cached(
                        "DELETE FROM twitch_chat_lines WHERE id IN (
                             SELECT id FROM twitch_chat_lines WHERE profile_id = ?1 AND ts_ms <= ?2
                             LIMIT ?3)",
                    )?
                    .execute(params![profile, f.until_ms, BULK_STEP])?;
                if step == 0 {
                    return Ok(true);
                }
                if start.elapsed() >= STEP {
                    return Ok(false);
                }
            }
        })?;
        if all_gone {
            break;
        }
        pause(conn, start);
    }
    securely(conn, |conn| {
        conn.execute(
            &format!("INSERT INTO {FTS} ({FTS}) VALUES ('delete-all')"),
            [],
        )?;
        for (id, line) in select(conn, "1", [])? {
            index_add(conn, FTS, id, &line)?;
        }
        // In one transaction with the index: 2 must not outlive it.
        set_applied(conn, profile, f, 0)
    })
}
