// SPDX-License-Identifier: MPL-2.0
//! Conversations over the home network (TWI-053): the bodies of the sealed
//! `chat` messages ([`pa_sync::chat`]).
//!
//! New lines go to everybody at once. When a device comes within reach the
//! two compare, per profile and day, how many lines they have and a hash of
//! them, and ask for the days that differ: whatever was missed, a rollback
//! or a reinstall, is found this way.

use std::collections::{BTreeMap, BTreeSet};

use pa_library::rusqlite::Connection;
use pa_library::twitch_chat::{self as chat, Forget, Line, Origin};
use pa_sync::chat::MAX_BODY_LEN;
use serde::{Deserialize, Serialize};

use super::{News, lock, wipe_copies};
use crate::{Catalog, Error};

/// Days compared by one message.
const DAYS: usize = 2500;
/// Bytes of lines or forgets in one message, before they are packed.
const BODY: usize = 90 * 1024;
/// Messages sent for one request; the asking device then asks for the rest.
const ANSWERS: usize = 8;

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "lowercase")]
enum Body {
    /// Lines, forgets and `keep` of a profile.
    News {
        p: String,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        l: Vec<Line>,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        f: Vec<Forget>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        k: Option<(bool, i64)>,
        /// Days that were asked for and did not fit: ask again.
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        rest: Vec<i64>,
    },
    /// The days `from..=to` of the sender: `(day, lines, hash)`.
    Have {
        p: String,
        from: i64,
        to: i64,
        d: Vec<(i64, u32, String)>,
        /// The sender has not seen what the receiver has.
        ask: bool,
    },
    /// Send me these days.
    Want { p: String, d: Vec<i64> },
    /// Of a newer build.
    #[serde(other)]
    Unknown,
}

fn text(b: &Body) -> Result<String, Error> {
    serde_json::to_string(b).map_err(|e| Error::Sync(e.to_string()))
}

/// Cuts `items` into parts of about [`BODY`] bytes of JSON.
fn parts<T: Serialize>(items: Vec<T>) -> Result<Vec<Vec<T>>, Error> {
    let mut out: Vec<Vec<T>> = Vec::new();
    let mut size = BODY;
    for item in items {
        let len = serde_json::to_string(&item)
            .map_err(|e| Error::Sync(e.to_string()))?
            .len()
            + 1;
        if size + len > BODY {
            out.push(Vec::new());
            size = 0;
        }
        size += len;
        if let Some(last) = out.last_mut() {
            last.push(item);
        }
    }
    Ok(out)
}

fn lines_bodies(p: &str, lines: Vec<Line>) -> Result<Vec<Body>, Error> {
    Ok(parts(lines)?
        .into_iter()
        .map(|l| Body::News {
            p: p.to_owned(),
            l,
            f: Vec::new(),
            k: None,
            rest: Vec::new(),
        })
        .collect())
}

/// Everything deleted in the profile, and `keep`.
fn heads(conn: &Connection, id: i64, p: &str) -> Result<Vec<Body>, Error> {
    let prefs = chat::prefs(conn, id)?;
    let mut out: Vec<Body> = parts(chat::forgets(conn, id)?)?
        .into_iter()
        .map(|f| Body::News {
            p: p.to_owned(),
            l: Vec::new(),
            f,
            k: None,
            rest: Vec::new(),
        })
        .collect();
    if prefs.keep_at_ms > 0 {
        out.push(Body::News {
            p: p.to_owned(),
            l: Vec::new(),
            f: Vec::new(),
            k: Some((prefs.keep, prefs.keep_at_ms)),
            rest: Vec::new(),
        });
    }
    Ok(out)
}

/// The days of a profile as they are compared.
fn haves(conn: &Connection, id: i64, p: &str) -> Result<Vec<Body>, Error> {
    let days = chat::digest(conn, id)?;
    let mut from = i64::MIN;
    let count = days.len().div_ceil(DAYS).max(1);
    let mut out = Vec::new();
    for n in 0..count {
        let end = days.len().min((n + 1) * DAYS);
        let part = &days[n * DAYS..end];
        let to = if n + 1 == count {
            i64::MAX
        } else {
            part.last().map_or(i64::MAX, |d| d.0)
        };
        out.push(Body::Have {
            p: p.to_owned(),
            from,
            to,
            d: hashes(part),
            ask: true,
        });
        from = to.saturating_add(1);
    }
    Ok(out)
}

fn hashes(days: &[(i64, u32, u64)]) -> Vec<(i64, u32, String)> {
    days.iter()
        .map(|(day, n, h)| (*day, *n, format!("{h:x}")))
        .collect()
}

impl Catalog {
    /// What this device says about its conversations when another one comes
    /// within reach ([`pa_sync::lan::service::SyncLibrary::chat_hello`]).
    pub fn chat_hello(&self) -> Result<Vec<String>, Error> {
        let conn = chat::connect(self.path())?;
        // Lines that are being deleted are not told of.
        chat::finish_forgets(&conn)?;
        let mut out = Vec::new();
        for (id, p) in chat::synced_profiles(&conn)? {
            for body in heads(&conn, id, &p)?.iter().chain(&haves(&conn, id, &p)?) {
                out.push(text(body)?);
            }
        }
        // SYNC-027: the same message carries the ready library.
        out.extend(self.ready_hello()?);
        Ok(out)
    }

    /// What is new since the last call, for everybody.
    pub fn chat_news(&self) -> Result<Vec<String>, Error> {
        let News {
            mut lines,
            heads: changed,
        } = std::mem::take(&mut *lock(&self.chat.news));
        let mut out = self.ready_news()?;
        if lines.is_empty() && changed.is_empty() {
            return Ok(out);
        }
        let conn = chat::connect(self.path())?;
        for (id, p) in chat::synced_profiles(&conn)? {
            let mut bodies = Vec::new();
            if changed.contains(&p) {
                bodies = heads(&conn, id, &p)?;
            }
            let mut found = Vec::new();
            for message_id in lines.remove(&p).unwrap_or_default() {
                found.extend(chat::get(&conn, id, &message_id)?);
            }
            bodies.extend(lines_bodies(&p, found)?);
            for body in &bodies {
                out.push(text(body)?);
            }
        }
        Ok(out)
    }

    /// Takes a message of another device about conversations; returns the
    /// answers for it. A profile that is unknown here or does not sync its
    /// conversations is passed over.
    pub fn chat_receive(&self, body: &str) -> Result<Vec<String>, Error> {
        if body.len() > MAX_BODY_LEN {
            return Err(Error::Invalid("chat message".into()));
        }
        if crate::ready::is_ours(body) {
            return self.ready_receive(body);
        }
        let body: Body =
            serde_json::from_str(body).map_err(|_| Error::Invalid("chat message".into()))?;
        let conn = chat::connect(self.path())?;
        chat::finish_forgets(&conn)?;
        let synced: BTreeMap<String, i64> = chat::synced_profiles(&conn)?
            .into_iter()
            .map(|(id, p)| (p, id))
            .collect();
        let answers = match body {
            Body::News { p, l, f, k, rest } => match synced.get(&p) {
                Some(id) => {
                    self.take_news(&conn, (*id, &p), &l, &f, k)?;
                    if rest.is_empty() {
                        Vec::new()
                    } else {
                        vec![Body::Want { p, d: rest }]
                    }
                }
                None => Vec::new(),
            },
            Body::Have {
                p,
                from,
                to,
                d,
                ask,
            } => match synced.get(&p) {
                Some(id) => compare(&conn, *id, p, (from, to), d, ask)?,
                None => Vec::new(),
            },
            Body::Want { p, d } => match synced.get(&p) {
                Some(id) => days(&conn, *id, &p, &d)?,
                None => Vec::new(),
            },
            Body::Unknown => Vec::new(),
        };
        answers.iter().map(text).collect()
    }

    fn take_news(
        &self,
        conn: &Connection,
        (id, p): (i64, &str),
        lines: &[Line],
        forgets: &[Forget],
        keep: Option<(bool, i64)>,
    ) -> Result<(), Error> {
        let mut changed = false;
        if !forgets.is_empty() && !chat::forget(conn, id, forgets)?.is_empty() {
            wipe_copies(conn, self.path());
            changed = true;
        }
        if let Some((keep, at)) = keep {
            changed |= chat::merge_keep(conn, id, keep, at)?;
        }
        let merged = chat::merge(conn, id, lines, Origin::Network)?;
        changed |= merged.any();
        if !merged.corrected.is_empty() {
            // A moderator deleted it before it came: they all hear of it.
            self.chat.news(p, merged.corrected);
        }
        if changed {
            self.chat.changed();
        }
        Ok(())
    }
}

/// Asks for the days that differ, and answers a question with the own ones.
fn compare(
    conn: &Connection,
    id: i64,
    p: String,
    (from, to): (i64, i64),
    theirs: Vec<(i64, u32, String)>,
    ask: bool,
) -> Result<Vec<Body>, Error> {
    let mine: BTreeSet<(i64, u32, String)> = hashes(&chat::digest(conn, id)?)
        .into_iter()
        .filter(|(day, _, _)| (from..=to).contains(day))
        .collect();
    let theirs: BTreeSet<(i64, u32, String)> = theirs.into_iter().collect();
    let mut out = Vec::new();
    if ask {
        // What was deleted here goes first: its lines are not sent then.
        out = heads(conn, id, &p)?;
        if mine.difference(&theirs).next().is_some() {
            out.push(Body::Have {
                p: p.clone(),
                from,
                to,
                d: mine.iter().cloned().collect(),
                ask: false,
            });
        }
    }
    // The newest first.
    let mut want: Vec<i64> = theirs.difference(&mine).map(|(day, _, _)| *day).collect();
    want.reverse();
    if !want.is_empty() {
        out.push(Body::Want { p, d: want });
    }
    Ok(out)
}

/// The lines of the days asked for.
fn days(conn: &Connection, id: i64, p: &str, wanted: &[i64]) -> Result<Vec<Body>, Error> {
    let mut out = Vec::new();
    let mut lines = Vec::new();
    let mut size = 0;
    for (n, day) in wanted.iter().enumerate() {
        for line in chat::day_lines(conn, id, *day)? {
            size += serde_json::to_string(&line).map_or(0, |s| s.len() + 1);
            lines.push(line);
        }
        if size >= BODY * ANSWERS && n + 1 < wanted.len() {
            out = lines_bodies(p, std::mem::take(&mut lines))?;
            if let Some(Body::News { rest, .. }) = out.last_mut() {
                *rest = wanted[n + 1..].to_vec();
            }
            break;
        }
    }
    if !lines.is_empty() {
        out = lines_bodies(p, lines)?;
    }
    Ok(out)
}
