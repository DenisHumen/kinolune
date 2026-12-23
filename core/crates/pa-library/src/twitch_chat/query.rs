// SPDX-License-Identifier: MPL-2.0
//! Reading the conversations: by person, by words, around a line.

use rusqlite::{Connection, OptionalExtension, Row, params};

use super::{COLUMNS, Line, first_id, fold_words, read_line};
use crate::Error;

/// A stored line and its row: rows grow with the time of the line, so a row
/// is also the place to continue a page from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Found {
    pub id: i64,
    pub line: Line,
}

impl Found {
    pub(super) fn read(r: &Row<'_>) -> rusqlite::Result<Self> {
        let (id, line) = read_line(r)?;
        Ok(Self { id, line })
    }
}

/// Somebody the user talked with.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Person {
    pub id: i64,
    /// Twitch id; empty while only an @mention is known.
    pub user_id: String,
    pub login: String,
    pub name: String,
    /// Lines of the conversation.
    pub lines: i64,
    /// Time of the last one (Unix ms).
    pub last_ms: i64,
    /// Its text; empty when a moderator deleted it.
    pub last_text: String,
    /// The user wrote it.
    pub last_own: bool,
}

/// What narrows a search by words.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct WordFilter {
    /// Only the conversation with this [`Person::id`].
    pub person: Option<i64>,
    /// Only this channel (login).
    pub channel: Option<String>,
    /// Lines from this time on (Unix ms).
    pub since_ms: Option<i64>,
    /// Lines before this time.
    pub until_ms: Option<i64>,
    /// Continue after this [`Found::id`].
    pub before: Option<i64>,
}

impl WordFilter {
    /// The rows it allows: `[from, to)`.
    pub(super) fn rows(&self) -> (i64, i64) {
        let from = self.since_ms.map_or(0, first_id);
        let to = self.until_ms.map_or(i64::MAX, first_id);
        (from, self.before.map_or(to, |b| b.min(to)))
    }

    pub(super) fn channel(&self) -> String {
        self.channel
            .as_deref()
            .unwrap_or_default()
            .trim_start_matches('#')
            .to_lowercase()
    }
}

/// The FTS5 query for what the user typed: every word, the last one by its
/// beginning. `None`: no words.
pub(super) fn match_words(query: &str) -> Option<String> {
    let folded = fold_words(query);
    let words: Vec<String> = folded
        .split(' ')
        .filter(|w| !w.is_empty())
        // `"` never survives the folding, so a word cannot leave its quotes.
        .map(|w| format!("\"{w}\""))
        .collect();
    (!words.is_empty()).then(|| format!("{}*", words.join(" ")))
}

/// Lines of `profile` with all the words of `query` in the text, the login
/// or the name of the author; newest first. A leading `@` does not matter.
pub fn search(
    conn: &Connection,
    profile: i64,
    query: &str,
    filter: &WordFilter,
    limit: usize,
) -> Result<Vec<Found>, Error> {
    let Some(words) = match_words(query) else {
        return Ok(Vec::new());
    };
    let (from, to) = filter.rows();
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {COLUMNS} FROM twitch_chat_search s CROSS JOIN twitch_chat_lines l ON l.id = s.rowid
         WHERE twitch_chat_search MATCH ?1 AND s.rowid >= ?2 AND s.rowid < ?3
           AND l.profile_id = ?4 AND (?5 = '' OR l.channel = ?5)
           AND (?6 IS NULL OR EXISTS (SELECT 1 FROM twitch_chat_talks t
                                      WHERE t.person_id = ?6 AND t.line_id = l.id))
         ORDER BY s.rowid DESC LIMIT ?7"
    ))?;
    let rows = stmt.query_map(
        params![
            words,
            from,
            to,
            profile,
            filter.channel(),
            filter.person,
            i64::try_from(limit).unwrap_or(i64::MAX)
        ],
        Found::read,
    )?;
    Ok(rows.collect::<Result<_, _>>()?)
}

const PERSON: &str = "SELECT p.id, p.user_id, p.login, p.name, count(*), max(t.line_id)
     FROM twitch_chat_people p JOIN twitch_chat_talks t ON t.person_id = p.id";

/// A row of [`PERSON`] with the last line of the conversation.
fn read_person(conn: &Connection, r: &Row<'_>) -> Result<Person, Error> {
    let last: i64 = r.get(5)?;
    let (last_text, last_own) = conn
        .prepare_cached(
            "SELECT text, account <> '' AND author_id = account FROM twitch_chat_lines
             WHERE id = ?1",
        )?
        .query_row([last], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()?
        .unwrap_or_default();
    Ok(Person {
        id: r.get(0)?,
        user_id: r.get(1)?,
        login: r.get(2)?,
        name: r.get(3)?,
        lines: r.get(4)?,
        last_ms: last / 1024,
        last_text,
        last_own,
    })
}

/// People of `profile` whose login or name starts with `query` (all for an
/// empty one), the last talked with first. A leading `@` does not matter.
pub fn people(
    conn: &Connection,
    profile: i64,
    query: &str,
    limit: usize,
) -> Result<Vec<Person>, Error> {
    let wanted = fold_words(query);
    let mut stmt = conn.prepare_cached(&format!(
        "{PERSON} WHERE p.profile_id = ?1 GROUP BY p.id ORDER BY max(t.line_id) DESC"
    ))?;
    let mut rows = stmt.query([profile])?;
    let mut out = Vec::new();
    while out.len() < limit
        && let Some(r) = rows.next()?
    {
        let (login, name): (String, String) = (r.get(2)?, r.get(3)?);
        if fold_words(&login).starts_with(&wanted) || fold_words(&name).starts_with(&wanted) {
            out.push(read_person(conn, r)?);
        }
    }
    Ok(out)
}

/// The person with this Twitch id, else with this login.
pub fn person(
    conn: &Connection,
    profile: i64,
    user_id: &str,
    login: &str,
) -> Result<Option<Person>, Error> {
    let mut stmt = conn.prepare_cached(&format!(
        "{PERSON} WHERE p.profile_id = ?1
               AND ((?2 <> '' AND p.user_id = ?2)
                    OR (p.login = ?3 AND (?2 = '' OR p.user_id = '')))
             GROUP BY p.id ORDER BY p.user_id = '', max(t.line_id) DESC LIMIT 1"
    ))?;
    let mut rows = stmt.query(params![
        profile,
        user_id,
        login.trim_start_matches('@').to_lowercase()
    ])?;
    rows.next()?.map(|r| read_person(conn, r)).transpose()
}

/// The conversation with a person ([`Person::id`]), newest first, before the
/// row `before`.
pub fn talk(
    conn: &Connection,
    profile: i64,
    person: i64,
    before: Option<i64>,
    limit: usize,
) -> Result<Vec<Found>, Error> {
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {COLUMNS} FROM twitch_chat_talks t CROSS JOIN twitch_chat_lines l ON l.id = t.line_id
         WHERE t.person_id = ?1 AND t.line_id < ?2 AND l.profile_id = ?3
         ORDER BY t.line_id DESC LIMIT ?4"
    ))?;
    let rows = stmt.query_map(
        params![
            person,
            before.unwrap_or(i64::MAX),
            profile,
            i64::try_from(limit).unwrap_or(i64::MAX)
        ],
        Found::read,
    )?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Stored lines of `channel` around `ts_ms`: up to `each` before and as many
/// from it on, oldest first.
pub fn around(
    conn: &Connection,
    profile: i64,
    channel: &str,
    ts_ms: i64,
    each: usize,
) -> Result<Vec<Found>, Error> {
    around_in(conn, "twitch_chat_lines", profile, channel, ts_ms, each)
}

pub(super) fn around_in(
    conn: &Connection,
    table: &str,
    profile: i64,
    channel: &str,
    ts_ms: i64,
    each: usize,
) -> Result<Vec<Found>, Error> {
    // `+`: an index by profile or channel would sort all of it; the rows are
    // in the order of time already.
    let half = |cmp: &str, order: &str| -> Result<Vec<Found>, Error> {
        let mut stmt = conn.prepare_cached(&format!(
            "SELECT {COLUMNS} FROM {table} l
             WHERE +l.profile_id = ?1 AND +l.channel = ?2 AND l.id {cmp} ?3
             ORDER BY l.id {order} LIMIT ?4"
        ))?;
        let rows = stmt.query_map(
            params![
                profile,
                channel.to_lowercase(),
                first_id(ts_ms),
                i64::try_from(each).unwrap_or(i64::MAX)
            ],
            Found::read,
        )?;
        Ok(rows.collect::<Result<_, _>>()?)
    };
    let mut out = half("<", "DESC")?;
    out.reverse();
    out.extend(half(">=", "ASC")?);
    Ok(out)
}

/// How much is kept.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Size {
    pub lines: i64,
    pub bytes: i64,
}

/// The conversations of `profile`: their share of the database, estimated
/// from the lines (index and links included).
pub fn size(conn: &Connection, profile: i64) -> Result<Size, Error> {
    // A line costs its text twice (row and index) and a fixed part of keys,
    // times and links; the test `the_size_is_honest` compares with a file.
    Ok(conn.query_row(
        "SELECT count(*), coalesce(sum(150 + 2 * octet_length(message_id) + 2 * octet_length(text)
             + octet_length(account) + octet_length(channel_id) + octet_length(channel)
             + octet_length(author_id) + octet_length(author) + octet_length(author_name)
             + octet_length(emotes) + 2 * octet_length(reply_id) + octet_length(reply_thread)
             + octet_length(reply_user_id) + octet_length(reply_user) + octet_length(reply_name)
             + octet_length(reply_text)), 0)
         FROM twitch_chat_lines WHERE profile_id = ?1",
        [profile],
        |r| {
            Ok(Size {
                lines: r.get(0)?,
                bytes: r.get(1)?,
            })
        },
    )?)
}
