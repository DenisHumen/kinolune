// SPDX-License-Identifier: MPL-2.0
//! TWI-053: the history of Twitch chat.
//!
//! Two layers:
//!
//! - **conversations** — lines the user wrote, lines addressed to the user
//!   and lines the user answered. They live in the library database without
//!   a time limit, so they are in its copies and come back with them
//!   ([`add`], [`talk`], [`search`]);
//! - **the crowd's stream** — everything else that was on the screen, for a
//!   day, in files of its own ([`recent`]).
//!
//! What the user deletes is a [`Forget`]: the matching lines go, and so does
//! any copy of them that another device or a backup brings later. The list
//! of forgets is also written to a file beside the backups
//! ([`mirror_path`]), so a rollback does not bring deleted lines back
//! ([`reapply`]).
//!
//! Merging does not depend on the order in which lines, moderation and
//! forgets arrive ([`merge`]).

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

use rusqlite::{Connection, OptionalExtension, Row, params};

use crate::Error;

mod files;
mod line;
mod query;
pub mod recent;
mod wipe;

pub use files::{
    DAY_MS, Dest, Unswept, day_lines, digest, erased, expire_promises, lines_to_write, release,
    set_erased, set_swept, set_sync_state, sync_state, unswept, written,
};
pub use line::{
    FOREVER_MS, Forget, Line, MAX_TEXT, Me, Moderation, Scope, fold_words, mentions, scrub,
};
pub use query::{Found, Person, Size, WordFilter, around, people, person, search, size, talk};
pub use wipe::{Wiped, forget_everywhere, mirror_path, reapply};

/// Moderation that names a person or a whole chat reaches back this far.
pub const MODERATION_MS: i64 = 24 * 60 * 60 * 1000;
/// Lines of one `id` millisecond.
const IDS_PER_MS: i64 = 1024;
const FTS: &str = "twitch_chat_search";

/// Where a batch of lines comes from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Origin<'a> {
    /// This device's chat.
    Here,
    /// Another device over the home network. It writes the lines into its
    /// files itself ([`expire_promises`]).
    Network,
    /// The file of `device` at `dest`.
    File { dest: Dest, device: &'a str },
}

/// What [`merge`] did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Merged {
    /// Message ids of new lines.
    pub added: Vec<String>,
    /// Message ids of lines that learned something (deleted, a VOD).
    pub changed: Vec<String>,
    /// Some lines or quotes were refused by a [`Forget`], or a moderator had
    /// deleted them: the file they came from still holds that text.
    pub refused: bool,
}

impl Merged {
    /// Whether the history is not what it was.
    pub fn any(&self) -> bool {
        !self.added.is_empty() || !self.changed.is_empty()
    }
}

/// A connection of its own to the library at `db`, which is open (and
/// migrated) already: the history must not hold the one the app reads with.
pub fn connect(db: &Path) -> Result<Connection, Error> {
    let conn = Connection::open_with_flags(
        db,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    crate::configure(&conn)?;
    Ok(conn)
}

/// The id of the profile with this sync id.
pub fn profile_id(conn: &Connection, sync_id: &str) -> Result<Option<i64>, Error> {
    wipe::profile_id(conn, sync_id)
}

/// Runs `f` as one transaction, or inside the caller's.
pub(crate) fn atomically<T>(
    conn: &Connection,
    f: impl FnOnce(&Connection) -> Result<T, Error>,
) -> Result<T, Error> {
    if !conn.is_autocommit() {
        return f(conn);
    }
    conn.execute_batch("BEGIN IMMEDIATE")?;
    let done = f(conn).and_then(|v| {
        conn.execute_batch("COMMIT")?;
        Ok(v)
    });
    if done.is_err() && !conn.is_autocommit() {
        let _ = conn.execute_batch("ROLLBACK");
    }
    done
}

/// [`atomically`] with freed space overwritten: text that goes away must not
/// stay in free pages.
fn securely<T>(
    conn: &Connection,
    f: impl FnOnce(&Connection) -> Result<T, Error>,
) -> Result<T, Error> {
    let was: i64 = conn.query_row("PRAGMA secure_delete", [], |r| r.get(0))?;
    conn.query_row("PRAGMA secure_delete = ON", [], |_| Ok(()))?;
    let done = atomically(conn, f);
    if was == 0 {
        let _ = conn.query_row("PRAGMA secure_delete = OFF", [], |_| Ok(()));
    }
    done
}

/// Old pages leave the write-ahead log too. Best effort: a reader may hold
/// it, then the next checkpoint does it.
fn checkpoint(conn: &Connection) {
    if conn.is_autocommit() {
        let _ = conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()));
    }
}

pub(crate) const COLUMNS: &str = "l.id, l.message_id, l.account, l.channel_id, l.channel, \
    l.author_id, l.author, l.author_name, l.ts_ms, l.text, l.emotes, l.action, l.deleted, \
    l.reply_id, l.reply_thread, l.reply_user_id, l.reply_user, l.reply_name, l.reply_text, \
    l.vod_id, l.vod_offset_ms";

/// A row of [`COLUMNS`].
pub(crate) fn read_line(r: &Row<'_>) -> rusqlite::Result<(i64, Line)> {
    Ok((
        r.get(0)?,
        Line {
            message_id: r.get(1)?,
            account: r.get(2)?,
            channel_id: r.get(3)?,
            channel: r.get(4)?,
            author_id: r.get(5)?,
            author: r.get(6)?,
            author_name: r.get(7)?,
            ts_ms: r.get(8)?,
            text: r.get(9)?,
            emotes: r.get(10)?,
            action: r.get(11)?,
            deleted: r.get(12)?,
            reply_id: r.get(13)?,
            reply_thread: r.get(14)?,
            reply_user_id: r.get(15)?,
            reply_user: r.get(16)?,
            reply_name: r.get(17)?,
            reply_text: r.get(18)?,
            vod_id: r.get(19)?,
            vod_offset_ms: r.get(20)?,
        },
    ))
}

/// Inserts `l` as row `id` of `table`; both layers have these columns.
pub(crate) fn write_line(
    conn: &Connection,
    table: &str,
    profile: i64,
    id: i64,
    l: &Line,
) -> rusqlite::Result<usize> {
    conn.prepare_cached(&format!(
        "INSERT INTO {table} (id, message_id, account, channel_id, channel, author_id, author,
             author_name, ts_ms, text, emotes, action, deleted, reply_id, reply_thread,
             reply_user_id, reply_user, reply_name, reply_text, vod_id, vod_offset_ms, profile_id)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18,
             ?19, ?20, ?21, ?22)
         ON CONFLICT (profile_id, message_id) DO NOTHING"
    ))?
    .execute(params![
        id,
        l.message_id,
        l.account,
        l.channel_id,
        l.channel,
        l.author_id,
        l.author,
        l.author_name,
        l.ts_ms,
        l.text,
        l.emotes,
        l.action,
        l.deleted,
        l.reply_id,
        l.reply_thread,
        l.reply_user_id,
        l.reply_user,
        l.reply_name,
        l.reply_text,
        l.vod_id,
        l.vod_offset_ms,
        profile,
    ])
}

/// A free `id` for a line of `ts_ms` in `table`: ids grow with time.
pub(crate) fn line_id(conn: &Connection, table: &str, ts_ms: i64) -> Result<i64, Error> {
    let from = first_id(ts_ms);
    let last: Option<i64> = conn
        .prepare_cached(&format!(
            "SELECT max(id) FROM {table} WHERE id >= ?1 AND id < ?2"
        ))?
        .query_row([from, from + IDS_PER_MS], |r| r.get(0))?;
    let mut id = last.map_or(from, |l| l + 1);
    // More than IDS_PER_MS lines in one millisecond: the next free one.
    while conn
        .prepare_cached(&format!("SELECT 1 FROM {table} WHERE id = ?1"))?
        .exists([id])?
    {
        id += 1;
    }
    Ok(id)
}

/// The first `id` of a line at `ts_ms`.
pub(crate) fn first_id(ts_ms: i64) -> i64 {
    ts_ms.clamp(0, FOREVER_MS) * IDS_PER_MS
}

/// The words of a line as they are in the index: `(who, text)`.
fn index_words(line: &Line) -> (String, String) {
    let who = if line.author_name.to_lowercase() == line.author {
        fold_words(&line.author)
    } else {
        fold_words(&format!("{} {}", line.author, line.author_name))
    };
    (who, fold_words(&line.text))
}

pub(crate) fn index_add(conn: &Connection, fts: &str, id: i64, line: &Line) -> Result<(), Error> {
    let (who, text) = index_words(line);
    conn.prepare_cached(&format!(
        "INSERT INTO {fts} (rowid, who, text) VALUES (?1, ?2, ?3)"
    ))?
    .execute(params![id, who, text])?;
    Ok(())
}

/// A contentless index is told what it forgets: exactly what was added.
pub(crate) fn index_remove(
    conn: &Connection,
    fts: &str,
    id: i64,
    line: &Line,
) -> Result<(), Error> {
    let (who, text) = index_words(line);
    conn.prepare_cached(&format!(
        "INSERT INTO {fts} ({fts}, rowid, who, text) VALUES ('delete', ?1, ?2, ?3)"
    ))?
    .execute(params![id, who, text])?;
    Ok(())
}

/// The line with this message id.
pub fn get(conn: &Connection, profile: i64, message_id: &str) -> Result<Option<Line>, Error> {
    Ok(find(conn, profile, message_id)?.map(|(_, l)| l))
}

/// The newest message ids the account itself wrote.
pub fn own_ids(
    conn: &Connection,
    profile: i64,
    account: &str,
    limit: usize,
) -> Result<Vec<String>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT message_id FROM twitch_chat_lines
         WHERE +profile_id = ?1 AND account = ?2 AND author_id = ?2
         ORDER BY id DESC LIMIT ?3",
    )?;
    let limit = i64::try_from(limit).unwrap_or(i64::MAX);
    let rows = stmt.query_map(params![profile, account, limit], |r| r.get(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

fn find(conn: &Connection, profile: i64, message_id: &str) -> Result<Option<(i64, Line)>, Error> {
    Ok(conn
        .prepare_cached(&format!(
            "SELECT {COLUMNS} FROM twitch_chat_lines l WHERE l.profile_id = ?1 AND l.message_id = ?2"
        ))?
        .query_row(params![profile, message_id], read_line)
        .optional()?)
}

fn select(
    conn: &Connection,
    cond: &str,
    args: impl rusqlite::Params,
) -> Result<Vec<(i64, Line)>, Error> {
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {COLUMNS} FROM twitch_chat_lines l WHERE {cond} ORDER BY l.id"
    ))?;
    let rows = stmt.query_map(args, read_line)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Adds the lines seen here to the conversations of `profile` ([`merge`]).
pub fn add(conn: &Connection, profile: i64, lines: &[Line]) -> Result<Merged, Error> {
    merge(conn, profile, lines, Origin::Here)
}

/// Merges `lines` into the conversations of `profile`: a message is there
/// once, «deleted» beats any text, what a [`Forget`] matches is refused.
/// The result does not depend on the order of the calls.
pub fn merge(
    conn: &Connection,
    profile: i64,
    lines: &[Line],
    origin: Origin<'_>,
) -> Result<Merged, Error> {
    securely(conn, |conn| {
        let forgets = forgets(conn, profile)?;
        let mut out = Merged::default();
        for raw in lines {
            let Some(incoming) = raw.normalized() else {
                continue;
            };
            let Some(line) = scrub(&incoming, &forgets) else {
                out.refused = true;
                continue;
            };
            out.refused |= line != incoming;
            merge_one(conn, profile, line, &incoming, origin, &mut out)?;
        }
        Ok(out)
    })
}

fn merge_one(
    conn: &Connection,
    profile: i64,
    mut line: Line,
    incoming: &Line,
    origin: Origin<'_>,
    out: &mut Merged,
) -> Result<(), Error> {
    // A quote of a line that a moderator deleted is not kept either.
    if !line.reply_text.is_empty()
        && conn
            .prepare_cached(
                "SELECT 1 FROM twitch_chat_lines
                 WHERE profile_id = ?1 AND message_id = ?2 AND deleted = 1",
            )?
            .exists(params![profile, line.reply_id])?
    {
        line.reply_text.clear();
    }
    let stored = match find(conn, profile, &line.message_id)? {
        // The replay of a recording may give the message another id (not
        // known for sure): see `twin`.
        None if !line.vod_id.is_empty() => twin(conn, profile, &line)?,
        s => s,
    };
    let Some((id, stored)) = stored else {
        let id = line_id(conn, "twitch_chat_lines", line.ts_ms)?;
        write_line(conn, "twitch_chat_lines", profile, id, &line)?;
        index_add(conn, FTS, id, &line)?;
        link_people(conn, profile, id, &line)?;
        match origin {
            Origin::Here => {}
            Origin::Network => files::promise(conn, id)?,
            Origin::File { dest, device } => {
                files::seen_in(conn, id, dest, device, line == *incoming)?;
            }
        }
        if line.deleted {
            drop_quotes(conn, profile, &line.message_id)?;
        }
        out.added.push(line.message_id);
        return Ok(());
    };
    line.message_id.clone_from(&stored.message_id);
    let joined = stored.join(&line);
    let complete = joined == *incoming;
    out.refused |= (joined.deleted && !incoming.deleted)
        || (joined.reply_text.is_empty() && !incoming.reply_text.is_empty());
    if joined != stored {
        replace(conn, profile, id, &stored, &joined)?;
        if origin == Origin::Network && complete {
            files::promise(conn, id)?;
        }
        out.changed.push(joined.message_id);
    }
    if let Origin::File { dest, device } = origin {
        files::seen_in(conn, id, dest, device, complete)?;
    }
    Ok(())
}

/// The live line a replayed one repeats: the same author, channel and words
/// within 3 seconds, not yet matched with a recording, or matched with this
/// very moment of it.
fn twin(conn: &Connection, profile: i64, line: &Line) -> Result<Option<(i64, Line)>, Error> {
    Ok(conn
        .prepare_cached(&format!(
            "SELECT {COLUMNS} FROM twitch_chat_lines l
             WHERE l.profile_id = ?1 AND l.ts_ms BETWEEN ?2 - 3000 AND ?2 + 3000
               AND l.author = ?3 AND l.channel = ?4 AND l.text = ?5
               AND (l.vod_id = '' OR (l.vod_id = ?6 AND l.vod_offset_ms = ?7))
             ORDER BY l.vod_id = '', abs(l.ts_ms - ?2) LIMIT 1"
        ))?
        .query_row(
            params![
                profile,
                line.ts_ms,
                line.author,
                line.channel,
                line.text,
                line.vod_id,
                line.vod_offset_ms
            ],
            read_line,
        )
        .optional()?)
}

/// Puts `new` in place of `old` in row `id`. Nobody's file has the new
/// version yet.
fn replace(conn: &Connection, profile: i64, id: i64, old: &Line, new: &Line) -> Result<(), Error> {
    let erases = new.deleted && !old.deleted;
    if erases {
        files::mark_erased(conn, id)?;
    }
    index_remove(conn, FTS, id, old)?;
    conn.prepare_cached(
        "UPDATE twitch_chat_lines SET account = ?2, channel_id = ?3, channel = ?4, author_id = ?5,
             author = ?6, author_name = ?7, ts_ms = ?8, text = ?9, emotes = ?10, action = ?11,
             deleted = ?12, reply_id = ?13, reply_thread = ?14, reply_user_id = ?15,
             reply_user = ?16, reply_name = ?17, reply_text = ?18, vod_id = ?19,
             vod_offset_ms = ?20, cloud_holder = NULL, folder_holder = NULL
         WHERE id = ?1",
    )?
    .execute(params![
        id,
        new.account,
        new.channel_id,
        new.channel,
        new.author_id,
        new.author,
        new.author_name,
        new.ts_ms,
        new.text,
        new.emotes,
        new.action,
        new.deleted,
        new.reply_id,
        new.reply_thread,
        new.reply_user_id,
        new.reply_user,
        new.reply_name,
        new.reply_text,
        new.vod_id,
        new.vod_offset_ms,
    ])?;
    index_add(conn, FTS, id, new)?;
    if erases {
        // An own line without its text no longer tells whom it mentioned:
        // its people stay linked as they were.
        drop_quotes(conn, profile, &new.message_id)
    } else {
        link_people(conn, profile, id, new)
    }
}

/// Wipes the quotes of a deleted message.
fn drop_quotes(conn: &Connection, profile: i64, message_id: &str) -> Result<(), Error> {
    let ids: Vec<i64> = conn
        .prepare_cached(
            "SELECT id FROM twitch_chat_lines
             WHERE profile_id = ?1 AND reply_id = ?2 AND reply_id <> '' AND reply_text <> ''",
        )?
        .query_map(params![profile, message_id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for id in ids {
        drop_quote(conn, id)?;
    }
    Ok(())
}

fn drop_quote(conn: &Connection, id: i64) -> Result<(), Error> {
    files::mark_erased(conn, id)?;
    conn.prepare_cached(
        "UPDATE twitch_chat_lines
         SET reply_text = '', cloud_holder = NULL, folder_holder = NULL WHERE id = ?1",
    )?
    .execute([id])?;
    Ok(())
}

/// Links row `id` to the people of its conversation.
fn link_people(conn: &Connection, profile: i64, id: i64, line: &Line) -> Result<(), Error> {
    for (user_id, login, name) in line.peers() {
        let person = person_row(conn, profile, &user_id, &login, &name, line.ts_ms)?;
        conn.prepare_cached(
            "INSERT OR IGNORE INTO twitch_chat_talks (person_id, line_id) VALUES (?1, ?2)",
        )?
        .execute([person, id])?;
    }
    Ok(())
}

/// The person with this id, else with this login; made when there is none.
/// A login changes hands: the id decides, the login follows the newest line.
fn person_row(
    conn: &Connection,
    profile: i64,
    user_id: &str,
    login: &str,
    name: &str,
    ts_ms: i64,
) -> Result<i64, Error> {
    if user_id.is_empty() {
        let found: Option<i64> = conn
            .prepare_cached(
                "SELECT id FROM twitch_chat_people WHERE profile_id = ?1 AND login = ?2
                 ORDER BY user_id = '', seen_ms DESC LIMIT 1",
            )?
            .query_row(params![profile, login], |r| r.get(0))
            .optional()?;
        if let Some(id) = found {
            return Ok(id);
        }
    } else {
        let known: Option<(i64, i64)> = conn
            .prepare_cached(
                "SELECT id, seen_ms FROM twitch_chat_people
                 WHERE profile_id = ?1 AND user_id = ?2 AND user_id <> ''",
            )?
            .query_row(params![profile, user_id], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()?;
        let guest: Option<i64> = conn
            .prepare_cached(
                "SELECT id FROM twitch_chat_people
                 WHERE profile_id = ?1 AND login = ?2 AND user_id = ''",
            )?
            .query_row(params![profile, login], |r| r.get(0))
            .optional()?;
        if let Some((id, seen)) = known {
            if ts_ms >= seen {
                conn.prepare_cached(
                    "UPDATE twitch_chat_people
                     SET login = ?2, name = iif(?3 = '', name, ?3), seen_ms = ?4 WHERE id = ?1",
                )?
                .execute(params![id, login, name, ts_ms])?;
            }
            if let Some(guest) = guest {
                conn.execute(
                    "INSERT OR IGNORE INTO twitch_chat_talks (person_id, line_id)
                     SELECT ?1, line_id FROM twitch_chat_talks WHERE person_id = ?2",
                    [id, guest],
                )?;
                conn.execute("DELETE FROM twitch_chat_people WHERE id = ?1", [guest])?;
            }
            return Ok(id);
        }
        if let Some(guest) = guest {
            conn.prepare_cached(
                "UPDATE twitch_chat_people SET user_id = ?2, name = ?3, seen_ms = ?4 WHERE id = ?1",
            )?
            .execute(params![guest, user_id, name, ts_ms])?;
            return Ok(guest);
        }
    }
    conn.prepare_cached(
        "INSERT INTO twitch_chat_people (profile_id, user_id, login, name, seen_ms)
         VALUES (?1, ?2, ?3, ?4, ?5)",
    )?
    .execute(params![profile, user_id, login, name, ts_ms])?;
    Ok(conn.last_insert_rowid())
}

/// Applies what a moderator did at `now_ms`: the text goes from the lines,
/// the index and the quotes; id, author and time stay. Returns the message
/// ids that changed.
pub fn moderate(
    conn: &Connection,
    profile: i64,
    what: &Moderation,
    now_ms: i64,
) -> Result<Vec<String>, Error> {
    let out = securely(conn, |conn| {
        let since = now_ms - MODERATION_MS;
        let rows: Vec<(i64, Line)> = match what {
            Moderation::Message { message_id } => {
                find(conn, profile, message_id)?.into_iter().collect()
            }
            Moderation::Person { channel, login } => select(
                conn,
                "l.profile_id = ?1 AND l.ts_ms >= ?2 AND l.channel = ?3 AND l.author = ?4",
                params![profile, since, channel.to_lowercase(), login.to_lowercase()],
            )?,
            Moderation::Channel { channel } => select(
                conn,
                "l.profile_id = ?1 AND l.ts_ms >= ?2 AND l.channel = ?3",
                params![profile, since, channel.to_lowercase()],
            )?,
        };
        let mut out = Vec::new();
        for (id, old) in rows.into_iter().filter(|(_, l)| !l.deleted) {
            let new = old.without_text();
            replace(conn, profile, id, &old, &new)?;
            out.push(new.message_id);
        }
        if let Moderation::Message { message_id } = what {
            // The answered line may be known only by its quote.
            drop_quotes(conn, profile, message_id)?;
        }
        Ok(out)
    })?;
    if !out.is_empty() {
        checkpoint(conn);
    }
    Ok(out)
}

// --- Forgets ----------------------------------------------------------------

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
/// [`forget_everywhere`].
pub fn forget(conn: &Connection, profile: i64, new: &[Forget]) -> Result<Vec<Forget>, Error> {
    let news = securely(conn, |conn| {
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
            remove_matching(conn, profile, &f)?;
            news.push(f);
        }
        Ok(news)
    })?;
    if !news.is_empty() {
        checkpoint(conn);
    }
    Ok(news)
}

fn remove_matching(conn: &Connection, profile: i64, f: &Forget) -> Result<(), Error> {
    let until = f.until_ms;
    // Narrowed by SQL, decided by `Forget::matches`.
    let rows = match f.scope {
        Scope::Message => select(
            conn,
            "l.profile_id = ?1 AND (l.message_id = ?2 OR (l.reply_id = ?2 AND l.reply_id <> ''))",
            params![profile, f.key],
        )?,
        Scope::Account => select(
            conn,
            "l.profile_id = ?1 AND l.ts_ms <= ?2 AND l.account = ?3",
            params![profile, until, f.key],
        )?,
        Scope::Channel => select(
            conn,
            "l.profile_id = ?1 AND l.ts_ms <= ?2 AND (l.channel_id = ?3 OR l.channel = ?4)",
            params![profile, until, f.key, f.login],
        )?,
        Scope::All | Scope::Person => select(
            conn,
            "l.profile_id = ?1 AND l.ts_ms <= ?2",
            params![profile, until],
        )?,
    };
    let only = std::slice::from_ref(f);
    for (id, line) in rows {
        // Whom a deleted own line mentioned is known from the links only.
        let linked = f.scope == Scope::Person && line.deleted && linked_to(conn, id, f)?;
        match scrub(&line, only).filter(|_| !linked) {
            None => {
                files::mark_erased(conn, id)?;
                index_remove(conn, FTS, id, &line)?;
                conn.prepare_cached("DELETE FROM twitch_chat_lines WHERE id = ?1")?
                    .execute([id])?;
            }
            Some(new) if new != line => drop_quote(conn, id)?,
            Some(_) => {}
        }
    }
    // People nobody talked with any more.
    conn.execute(
        "DELETE FROM twitch_chat_people WHERE profile_id = ?1 AND NOT EXISTS
             (SELECT 1 FROM twitch_chat_talks t WHERE t.person_id = twitch_chat_people.id)",
        [profile],
    )?;
    Ok(())
}

fn linked_to(conn: &Connection, line: i64, f: &Forget) -> Result<bool, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT p.user_id, p.login FROM twitch_chat_talks t
         JOIN twitch_chat_people p ON p.id = t.person_id WHERE t.line_id = ?1",
    )?;
    let mut rows = stmt.query([line])?;
    while let Some(r) = rows.next()? {
        if f.names(&r.get::<_, String>(0)?, &r.get::<_, String>(1)?) {
            return Ok(true);
        }
    }
    Ok(false)
}

// --- Preferences ------------------------------------------------------------

/// Settings of the history of one profile.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Prefs {
    /// Conversations are recorded.
    pub keep: bool,
    /// When `keep` was last changed; the later change wins on all devices.
    pub keep_at_ms: i64,
    /// Conversations are synced from this device; `None`: not asked, no.
    pub sync: Option<bool>,
    /// Limit of the recent chat in MB; `None`: the default, 0: off.
    pub recent_mb: Option<u32>,
}

impl Default for Prefs {
    fn default() -> Self {
        Self {
            keep: true,
            keep_at_ms: 0,
            sync: None,
            recent_mb: None,
        }
    }
}

/// The settings of `profile`.
pub fn prefs(conn: &Connection, profile: i64) -> Result<Prefs, Error> {
    Ok(conn
        .prepare_cached(
            "SELECT keep, keep_at_ms, sync, recent_mb FROM twitch_chat_prefs WHERE profile_id = ?1",
        )?
        .query_row([profile], |r| {
            Ok(Prefs {
                keep: r.get(0)?,
                keep_at_ms: r.get(1)?,
                sync: r.get(2)?,
                recent_mb: r.get(3)?,
            })
        })
        .optional()?
        .unwrap_or_default())
}

/// Stores the settings of `profile`.
pub fn set_prefs(conn: &Connection, profile: i64, p: Prefs) -> Result<(), Error> {
    conn.execute(
        "INSERT OR REPLACE INTO twitch_chat_prefs (profile_id, keep, keep_at_ms, sync, recent_mb)
         VALUES (?1, ?2, ?3, ?4, ?5)",
        params![profile, p.keep, p.keep_at_ms, p.sync, p.recent_mb],
    )?;
    Ok(())
}

/// Takes «keep» of another device if it was changed later. Returns whether
/// it was.
pub fn merge_keep(conn: &Connection, profile: i64, keep: bool, at_ms: i64) -> Result<bool, Error> {
    let mut p = prefs(conn, profile)?;
    // «Off» wins a tie, so the order does not matter.
    if (at_ms, !keep) <= (p.keep_at_ms, !p.keep) {
        return Ok(false);
    }
    p.keep = keep;
    p.keep_at_ms = at_ms;
    set_prefs(conn, profile, p)?;
    Ok(true)
}

/// The profiles whose conversations this device syncs: `(id, sync id)`.
pub fn synced_profiles(conn: &Connection) -> Result<Vec<(i64, String)>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT p.id, p.sync_id FROM profiles p JOIN twitch_chat_prefs c ON c.profile_id = p.id
         WHERE c.sync = 1 ORDER BY p.sync_id",
    )?;
    let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

// --- Upkeep -------------------------------------------------------------------

/// Takes the lines of a profile out of the index before the profile goes:
/// the rows follow by cascade, the index would not. The text leaves the
/// files of the devices with their next rounds.
pub(crate) fn before_profile_delete(conn: &Connection, profile: i64) -> Result<(), Error> {
    for (id, line) in select(conn, "l.profile_id = ?1", [profile])? {
        files::mark_erased(conn, id)?;
        index_remove(conn, FTS, id, &line)?;
    }
    Ok(())
}

fn has_tables(conn: &Connection) -> Result<bool, Error> {
    Ok(conn.query_row(
        "SELECT EXISTS (SELECT 1 FROM sqlite_schema WHERE name = 'twitch_chat_forgets')",
        [],
        |r| r.get(0),
    )?)
}

/// Builds the index and the people from the lines again (a repair, or new
/// folding rules).
pub fn rebuild(conn: &Connection) -> Result<(), Error> {
    if !has_tables(conn)? {
        return Ok(());
    }
    atomically(conn, |conn| {
        conn.execute_batch(
            "INSERT INTO twitch_chat_search (twitch_chat_search) VALUES ('delete-all');
             DELETE FROM twitch_chat_talks;
             DELETE FROM twitch_chat_people;",
        )?;
        let profiles: BTreeSet<i64> = conn
            .prepare("SELECT DISTINCT profile_id FROM twitch_chat_lines")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        let mut stmt = conn.prepare(&format!(
            "SELECT {COLUMNS} FROM twitch_chat_lines l WHERE l.profile_id = ?1 ORDER BY l.id"
        ))?;
        for profile in profiles {
            let mut rows = stmt.query([profile])?;
            while let Some(r) = rows.next()? {
                let (id, line) = read_line(r)?;
                index_add(conn, FTS, id, &line)?;
                link_people(conn, profile, id, &line)?;
            }
        }
        Ok(())
    })
}

/// The folder of the recent chat of a profile beside the library at `db`.
pub fn recent_dir(db: &Path, profile_sync_id: &str) -> PathBuf {
    let name: String = profile_sync_id
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .collect();
    db.parent()
        .unwrap_or_else(|| Path::new(""))
        .join("chat-recent")
        .join(name)
}
