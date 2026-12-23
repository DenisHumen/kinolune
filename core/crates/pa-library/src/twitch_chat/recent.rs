// SPDX-License-Identifier: MPL-2.0
//! The recent chat: the crowd's stream of the last day, for finding what
//! was said an hour ago and for the lines around a conversation.
//!
//! It lives outside the library, in database files of [`FILE_MS`] each
//! (`<created, Unix ms>.db`). What gets old goes by deleting a file: at
//! once, without a trace, without compacting anything. A file goes when its
//! first line is a day old ([`KEEP_MS`]: Twitch's rules allow a cache of 24
//! hours), and the oldest one goes when all together are over the limit. A
//! damaged file is deleted: nothing here is worth a repair.

use std::path::{Path, PathBuf};

use rusqlite::{Connection, OpenFlags, params};

use super::query::{around_in, match_words};
use super::{
    COLUMNS, Forget, Found, Line, Moderation, WordFilter, atomically, first_id, index_add,
    index_remove, line_id, read_line, scrub, write_line,
};
use crate::Error;

/// Chat time of one file.
pub const FILE_MS: i64 = 4 * 60 * 60 * 1000;
/// Nothing is kept longer.
pub const KEEP_MS: i64 = 24 * 60 * 60 * 1000;
/// Default limit in MB on a phone or a TV.
pub const LIMIT_MB_SMALL: u32 = 256;
/// Default limit in MB on a computer.
pub const LIMIT_MB: u32 = 1024;

/// The profile column of these files: a file belongs to one profile.
const ONE: i64 = 1;

const SCHEMA: &str = "
CREATE TABLE lines (
    id INTEGER PRIMARY KEY, profile_id INTEGER NOT NULL, message_id TEXT NOT NULL,
    account TEXT NOT NULL, channel_id TEXT NOT NULL, channel TEXT NOT NULL,
    author_id TEXT NOT NULL, author TEXT NOT NULL, author_name TEXT NOT NULL,
    ts_ms INTEGER NOT NULL, text TEXT NOT NULL, emotes TEXT NOT NULL, action INTEGER NOT NULL,
    deleted INTEGER NOT NULL, reply_id TEXT NOT NULL, reply_thread TEXT NOT NULL,
    reply_user_id TEXT NOT NULL, reply_user TEXT NOT NULL, reply_name TEXT NOT NULL,
    reply_text TEXT NOT NULL, vod_id TEXT NOT NULL, vod_offset_ms INTEGER NOT NULL,
    UNIQUE (profile_id, message_id)
) STRICT;
CREATE VIRTUAL TABLE words USING fts5 (
    who, text, content = '', tokenize = \"unicode61 remove_diacritics 0 tokenchars '_'\"
);
INSERT INTO words (words, rank) VALUES ('secure-delete', 1);
";

/// The files of a folder, newest first: `(created, path)`.
fn files(dir: &Path) -> Vec<(i64, PathBuf)> {
    let mut out: Vec<(i64, PathBuf)> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .filter_map(|e| {
            let path = e.ok()?.path();
            let name = path.file_name()?.to_str()?;
            let created = name.strip_suffix(".db")?.parse().ok()?;
            Some((created, path))
        })
        .collect();
    out.sort_by_key(|f| std::cmp::Reverse(f.0));
    out
}

fn file_size(path: &Path) -> u64 {
    ["", "-wal"]
        .into_iter()
        .filter_map(|ext| std::fs::metadata(crate::repair::sibling(path, ext)).ok())
        .map(|m| m.len())
        .sum()
}

/// Bytes the recent chat in `dir` takes.
pub fn size(dir: &Path) -> u64 {
    files(dir).iter().map(|(_, p)| file_size(p)).sum()
}

/// Deletes the recent chat in `dir`. Close the [`Writer`] first.
pub fn clear(dir: &Path) -> Result<(), Error> {
    for (_, path) in files(dir) {
        crate::repair::remove_db(&path);
    }
    let _ = std::fs::remove_dir(dir);
    if files(dir).is_empty() {
        Ok(())
    } else {
        Err(Error::Io("the recent chat is in use".to_owned()))
    }
}

fn open(path: &Path) -> Result<Connection, Error> {
    let conn = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    set_up(&conn)?;
    Ok(conn)
}

fn create(path: &Path) -> Result<Connection, Error> {
    let conn = Connection::open(path)?;
    set_up(&conn)?;
    conn.pragma_update(None, "journal_mode", "WAL")?;
    atomically(&conn, |conn| Ok(conn.execute_batch(SCHEMA)?))?;
    Ok(conn)
}

fn set_up(conn: &Connection) -> Result<(), Error> {
    conn.busy_timeout(crate::BUSY_TIMEOUT)?;
    // Not a crash's worth of care: a lost second of the crowd is nothing, a
    // disk flush of every batch is.
    conn.pragma_update(None, "synchronous", "OFF")?;
    conn.query_row("PRAGMA secure_delete = ON", [], |_| Ok(()))?;
    Ok(())
}

fn damaged(e: &Error) -> bool {
    use rusqlite::ErrorCode::{DatabaseCorrupt, NotADatabase};
    match e {
        Error::Sqlite(rusqlite::Error::SqliteFailure(f, m)) => {
            matches!(f.code, DatabaseCorrupt | NotADatabase)
                || m.as_deref().is_some_and(|m| m.starts_with("no such table"))
        }
        Error::Sqlite(rusqlite::Error::SqlInputError { msg, .. }) => {
            msg.starts_with("no such table")
        }
        _ => false,
    }
}

/// Runs `f` on every file of `dir`, newest first, until it says `true`. A
/// damaged file is deleted and skipped.
fn each(dir: &Path, mut f: impl FnMut(&Connection) -> Result<bool, Error>) -> Result<(), Error> {
    for (_, path) in files(dir) {
        match open(&path).and_then(|conn| f(&conn)) {
            Ok(true) => break,
            Ok(false) => {}
            Err(e) if damaged(&e) => crate::repair::remove_db(&path),
            // Deleted meanwhile: it got old.
            Err(_) if !path.exists() => {}
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

/// Lines with all the words of `query` (text, login or name of the author),
/// newest first; [`WordFilter::person`] does not apply here.
pub fn search(
    dir: &Path,
    query: &str,
    filter: &WordFilter,
    now_ms: i64,
    limit: usize,
) -> Result<Vec<Found>, Error> {
    let Some(words) = match_words(query) else {
        return Ok(Vec::new());
    };
    let (from, to) = filter.rows();
    let from = from.max(first_id(now_ms - KEEP_MS));
    let mut out: Vec<Found> = Vec::new();
    each(dir, |conn| {
        let mut stmt = conn.prepare(&format!(
            "SELECT {COLUMNS} FROM words s CROSS JOIN lines l ON l.id = s.rowid
             WHERE words MATCH ?1 AND s.rowid >= ?2 AND s.rowid < ?3 AND (?4 = '' OR l.channel = ?4)
             ORDER BY s.rowid DESC LIMIT ?5"
        ))?;
        let rows = stmt.query_map(
            params![
                words,
                from,
                to,
                filter.channel(),
                i64::try_from(limit).unwrap_or(i64::MAX)
            ],
            Found::read,
        )?;
        for row in rows {
            out.push(row?);
        }
        // Files follow each other in time.
        Ok(out.len() >= limit)
    })?;
    out.sort_by_key(|f| std::cmp::Reverse(f.id));
    out.truncate(limit);
    Ok(out)
}

/// Lines of `channel` around `ts_ms`: up to `side` before and as many from
/// it on, oldest first.
pub fn around(
    dir: &Path,
    channel: &str,
    ts_ms: i64,
    now_ms: i64,
    side: usize,
) -> Result<Vec<Found>, Error> {
    let mut out = Vec::new();
    each(dir, |conn| {
        out.extend(around_in(conn, "lines", ONE, channel, ts_ms, side)?);
        Ok(false)
    })?;
    out.retain(|f| f.line.ts_ms >= now_ms - KEEP_MS);
    out.sort_by_key(|f| f.id);
    let at = out.partition_point(|f| f.id < first_id(ts_ms));
    out.truncate(at + side);
    out.drain(..at.saturating_sub(side));
    Ok(out)
}

/// The line with this message id.
pub fn get(dir: &Path, message_id: &str) -> Result<Option<Line>, Error> {
    let mut out = None;
    each(dir, |conn| {
        let mut stmt = conn.prepare(&format!(
            "SELECT {COLUMNS} FROM lines l WHERE l.profile_id = ?1 AND l.message_id = ?2"
        ))?;
        out = stmt
            .query_map(params![ONE, message_id], read_line)?
            .next()
            .transpose()?
            .map(|(_, l)| l);
        Ok(out.is_some())
    })?;
    Ok(out)
}

/// Removes the lines `goes` picks among those from `since_ms` on.
fn remove(dir: &Path, since_ms: i64, goes: impl Fn(&Line) -> bool) -> Result<usize, Error> {
    let mut n = 0;
    each(dir, |conn| {
        let rows: Vec<(i64, Line)> = conn
            .prepare(&format!(
                "SELECT {COLUMNS} FROM lines l WHERE l.id >= ?1 ORDER BY l.id"
            ))?
            .query_map([first_id(since_ms)], read_line)?
            .filter(|r| r.as_ref().map_or(true, |(_, l)| goes(l)))
            .collect::<Result<_, _>>()?;
        if rows.is_empty() {
            return Ok(false);
        }
        atomically(conn, |conn| {
            for (id, line) in &rows {
                index_remove(conn, "words", *id, line)?;
                conn.prepare_cached("DELETE FROM lines WHERE id = ?1")?
                    .execute([id])?;
            }
            Ok(())
        })?;
        n += rows.len();
        super::checkpoint(conn);
        Ok(false)
    })?;
    Ok(n)
}

/// Removes what a moderator deleted, whole: nobody's conversation is here.
/// Quotes of it go with their lines.
pub fn moderate(dir: &Path, what: &Moderation, now_ms: i64) -> Result<usize, Error> {
    let since = now_ms - super::MODERATION_MS;
    match what {
        Moderation::Message { message_id } => remove(dir, since, |l| {
            l.message_id == *message_id || (l.reply_id == *message_id && !l.reply_text.is_empty())
        }),
        Moderation::Person { channel, login } => {
            let (channel, login) = (channel.to_lowercase(), login.to_lowercase());
            remove(dir, since, |l| l.channel == channel && l.author == login)
        }
        Moderation::Channel { channel } => {
            let channel = channel.to_lowercase();
            remove(dir, since, |l| l.channel == channel)
        }
    }
}

/// Removes what the user deleted. Lines that only quote it go too.
pub fn forget(dir: &Path, forgets: &[Forget]) -> Result<usize, Error> {
    remove(dir, 0, |l| scrub(l, forgets).as_ref() != Some(l))
}

/// Writes the stream of one profile. One writer per folder.
#[derive(Debug)]
pub struct Writer {
    dir: PathBuf,
    limit: u64,
    /// The file being written: when it was made, its path, the connection.
    current: Option<(i64, PathBuf, Connection)>,
}

impl Writer {
    /// A writer into `dir` that keeps at most `limit_bytes` there.
    pub fn new(dir: PathBuf, limit_bytes: u64) -> Self {
        Self {
            dir,
            limit: limit_bytes,
            current: None,
        }
    }

    /// Adds `lines` seen at `now_ms` in one transaction and deletes what got
    /// old or does not fit. A message already there is skipped.
    pub fn add(&mut self, lines: &[Line], now_ms: i64) -> Result<usize, Error> {
        match self.write(lines, now_ms) {
            Err(e) if damaged(&e) => {
                self.current = None;
                if let Some((_, path)) = files(&self.dir).into_iter().next() {
                    crate::repair::remove_db(&path);
                }
                self.write(lines, now_ms)
            }
            other => other,
        }
    }

    fn write(&mut self, lines: &[Line], now_ms: i64) -> Result<usize, Error> {
        self.expire(now_ms);
        if lines.is_empty() {
            return Ok(0);
        }
        let conn = self.turn(now_ms)?;
        atomically(conn, |conn| {
            let mut n = 0;
            for l in lines.iter().filter_map(Line::normalized) {
                if l.deleted || l.ts_ms < now_ms - KEEP_MS {
                    continue;
                }
                let id = line_id(conn, "lines", l.ts_ms)?;
                if write_line(conn, "lines", ONE, id, &l)? > 0 {
                    index_add(conn, "words", id, &l)?;
                    n += 1;
                }
            }
            Ok(n)
        })
    }

    /// The file to write to now: the newest one while it is young and small,
    /// else a new one.
    fn turn(&mut self, now_ms: i64) -> Result<&Connection, Error> {
        let limit = self.limit;
        let fits = |created: i64, path: &Path| {
            (0..FILE_MS).contains(&(now_ms - created)) && file_size(path) < limit / 4
        };
        let next = match self.current.take() {
            Some(c) if fits(c.0, &c.1) => c,
            old => {
                drop(old);
                match files(&self.dir).into_iter().next() {
                    Some((created, path)) if fits(created, &path) => {
                        let conn = open(&path)?;
                        (created, path, conn)
                    }
                    _ => self.start(now_ms)?,
                }
            }
        };
        Ok(&self.current.insert(next).2)
    }

    fn start(&self, now_ms: i64) -> Result<(i64, PathBuf, Connection), Error> {
        std::fs::create_dir_all(&self.dir).map_err(|e| Error::Io(e.to_string()))?;
        let mut created = now_ms;
        loop {
            let path = self.dir.join(format!("{created}.db"));
            if !path.exists() {
                let conn = create(&path)?;
                return Ok((created, path, conn));
            }
            created += 1;
        }
    }

    /// Deletes the files that are a day old and the oldest ones over the
    /// limit. A file that is being read stays until the next time.
    pub fn expire(&mut self, now_ms: i64) {
        let mut total = 0;
        for (created, path) in files(&self.dir) {
            // A file «from the future»: the clock was set back.
            let old = now_ms - created >= KEEP_MS || created > now_ms + KEEP_MS;
            total += file_size(&path);
            if old || total > self.limit {
                if self.current.as_ref().is_some_and(|(_, p, _)| *p == path) {
                    self.current = None;
                }
                crate::repair::remove_db(&path);
            }
        }
    }
}
