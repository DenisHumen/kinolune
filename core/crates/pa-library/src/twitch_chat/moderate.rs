// SPDX-License-Identifier: MPL-2.0
//! What moderators delete: the text goes from the lines, the index and the
//! quotes. It is also remembered for a while ([`MARKS_MS`]), because the
//! message may come later: a phone wrote it down and was closed, the TV that
//! went on watching saw the deletion.

use rusqlite::{Connection, params};

use super::{Line, Moderation, checkpoint, copies, files, find, replace, securely, select};
use crate::Error;

/// Moderation that names a person or a whole chat reaches back this far.
pub const MODERATION_MS: i64 = 24 * 60 * 60 * 1000;
/// How long a deletion waits for its message.
pub const MARKS_MS: i64 = 30 * 24 * 60 * 60 * 1000;
/// Most deletions remembered in a profile.
const MAX_MARKS: i64 = 20_000;

/// Applies what a moderator did at `now_ms` (Twitch's time) and remembers
/// it for lines that come later. Id, author and time of a line stay.
/// Returns the message ids that changed.
pub fn moderate(
    conn: &Connection,
    profile: i64,
    what: &Moderation,
    now_ms: i64,
) -> Result<Vec<String>, Error> {
    let out = securely(conn, |conn| {
        mark(conn, profile, what, now_ms)?;
        let since = now_ms - MODERATION_MS;
        let (gone, quoting) = match what {
            Moderation::Message { message_id } => (
                find(conn, profile, message_id)?.into_iter().collect(),
                select(
                    conn,
                    "l.profile_id = ?1 AND l.reply_id = ?2 AND l.reply_id <> ''",
                    params![profile, message_id],
                )?,
            ),
            Moderation::Person { channel, login } => {
                let of = params![profile, since, channel.to_lowercase(), login.to_lowercase()];
                let range = "l.profile_id = ?1 AND l.ts_ms >= ?2 AND l.channel = ?3";
                (
                    select(conn, &format!("{range} AND l.author = ?4"), of)?,
                    select(conn, &format!("{range} AND l.reply_user = ?4"), of)?,
                )
            }
            Moderation::Channel { channel } => (
                select(
                    conn,
                    "l.profile_id = ?1 AND l.ts_ms >= ?2 AND l.channel = ?3",
                    params![profile, since, channel.to_lowercase()],
                )?,
                Vec::new(),
            ),
        };
        let mut out = Vec::new();
        for (id, old) in gone.into_iter().filter(|(_, l)| !l.deleted) {
            let new = old.without_text();
            replace(conn, id, &old, &new)?;
            out.push(new.message_id.clone());
            out.extend(drop_quotes(conn, profile, &new.message_id)?);
        }
        for (id, old) in quoting {
            if !old.quote_deleted && !out.contains(&old.message_id) {
                drop_quote(conn, id, true)?;
                out.push(old.message_id);
            }
        }
        if !out.is_empty() {
            // A copy of the library still has the text.
            copies::outdated(conn)?;
        }
        Ok(out)
    })?;
    if !out.is_empty() {
        checkpoint(conn);
    }
    Ok(out)
}

/// Runs `f` as one transaction: a batch of a chat with much moderation.
pub fn batch<T>(
    conn: &Connection,
    f: impl FnOnce(&Connection) -> Result<T, Error>,
) -> Result<T, Error> {
    securely(conn, f)
}

fn mark(conn: &Connection, profile: i64, what: &Moderation, now_ms: i64) -> Result<(), Error> {
    let (kind, channel, key) = match what {
        Moderation::Message { message_id } => ("message", String::new(), message_id.clone()),
        Moderation::Person { channel, login } => {
            ("person", channel.to_lowercase(), login.to_lowercase())
        }
        Moderation::Channel { channel } => ("channel", channel.to_lowercase(), String::new()),
    };
    conn.prepare_cached(
        "INSERT OR IGNORE INTO twitch_chat_marks (profile_id, kind, channel, key, at_ms)
         VALUES (?1, ?2, ?3, ?4, ?5)",
    )?
    .execute(params![profile, kind, channel, key, now_ms])?;
    Ok(())
}

/// `line` as the remembered deletions leave it.
pub(super) fn obey(conn: &Connection, profile: i64, line: Line) -> Result<Line, Error> {
    let deleted = line.deleted
        || conn
            .prepare_cached(
                "SELECT EXISTS (SELECT 1 FROM twitch_chat_marks
                     WHERE profile_id = ?1 AND kind = 'message' AND channel = '' AND key = ?2)
                 OR EXISTS (SELECT 1 FROM twitch_chat_marks
                     WHERE profile_id = ?1 AND kind = 'person' AND channel = ?3 AND key = ?4
                       AND at_ms BETWEEN ?5 AND ?5 + ?6)
                 OR EXISTS (SELECT 1 FROM twitch_chat_marks
                     WHERE profile_id = ?1 AND kind = 'channel' AND channel = ?3 AND key = ''
                       AND at_ms BETWEEN ?5 AND ?5 + ?6)",
            )?
            .query_row(
                params![
                    profile,
                    line.message_id,
                    line.channel,
                    line.author,
                    line.ts_ms,
                    MODERATION_MS
                ],
                |r| r.get(0),
            )?;
    if deleted {
        // Its own quote goes with it.
        return Ok(line.without_text());
    }
    let quote = !line.quote_deleted
        && !line.reply_id.is_empty()
        && conn
            .prepare_cached(
                "SELECT EXISTS (SELECT 1 FROM twitch_chat_lines
                     WHERE profile_id = ?1 AND message_id = ?2 AND deleted = 1)
                 OR EXISTS (SELECT 1 FROM twitch_chat_marks
                     WHERE profile_id = ?1 AND kind = 'message' AND channel = '' AND key = ?2)
                 OR EXISTS (SELECT 1 FROM twitch_chat_marks
                     WHERE profile_id = ?1 AND kind = 'person' AND channel = ?3 AND key = ?4
                       AND at_ms BETWEEN ?5 AND ?5 + ?6)",
            )?
            .query_row(
                params![
                    profile,
                    line.reply_id,
                    line.channel,
                    line.reply_user,
                    line.ts_ms,
                    MODERATION_MS
                ],
                |r| r.get(0),
            )?;
    Ok(if quote { line.without_quote() } else { line })
}

/// Wipes the quotes of a message a moderator deleted. Returns the lines
/// that had one or may be given one by another copy.
pub(super) fn drop_quotes(
    conn: &Connection,
    profile: i64,
    message_id: &str,
) -> Result<Vec<String>, Error> {
    let rows: Vec<(i64, String)> = conn
        .prepare_cached(
            "SELECT id, message_id FROM twitch_chat_lines
             WHERE profile_id = ?1 AND reply_id = ?2 AND reply_id <> '' AND quote_deleted = 0
               AND deleted = 0",
        )?
        .query_map(params![profile, message_id], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    for (id, _) in &rows {
        drop_quote(conn, *id, true)?;
    }
    Ok(rows.into_iter().map(|(_, m)| m).collect())
}

/// Wipes the quote of row `id`; `moderated`: for good, whoever has a copy.
pub(super) fn drop_quote(conn: &Connection, id: i64, moderated: bool) -> Result<(), Error> {
    files::mark_erased(conn, id)?;
    conn.prepare_cached(
        "UPDATE twitch_chat_lines SET reply_text = '', quote_deleted = max(quote_deleted, ?2),
             cloud_holder = NULL, folder_holder = NULL WHERE id = ?1",
    )?
    .execute(params![id, moderated])?;
    Ok(())
}

/// Forgets deletions whose messages did not come in time.
pub fn expire_marks(conn: &Connection, now_ms: i64) -> Result<usize, Error> {
    Ok(conn.execute(
        "DELETE FROM twitch_chat_marks WHERE at_ms < ?1 OR (profile_id, at_ms) IN (
             SELECT profile_id, at_ms FROM (
                 SELECT profile_id, at_ms,
                     row_number() OVER (PARTITION BY profile_id ORDER BY at_ms DESC) AS n
                 FROM twitch_chat_marks) WHERE n > ?2)",
        [now_ms - MARKS_MS, MAX_MARKS],
    )?)
}
