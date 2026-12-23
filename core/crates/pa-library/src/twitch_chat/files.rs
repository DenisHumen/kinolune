// SPDX-License-Identifier: MPL-2.0
//! What the sync of the conversations asks of the database: which device's
//! file holds a line, what is still to be written, and what two devices
//! compare over the home network.

use rusqlite::{Connection, OptionalExtension, params};

use super::{COLUMNS, Line, read_line, select};
use crate::Error;

/// Where the lines are synced to through files.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Dest {
    /// Kinolune+ cloud.
    Cloud,
    /// The user's own folder.
    Folder,
}

impl Dest {
    pub const ALL: [Self; 2] = [Self::Cloud, Self::Folder];

    /// Name in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Cloud => "cloud",
            Self::Folder => "folder",
        }
    }

    fn holder(self) -> &'static str {
        match self {
            Self::Cloud => "cloud_holder",
            Self::Folder => "folder_holder",
        }
    }

    fn swept(self) -> &'static str {
        match self {
            Self::Cloud => "swept_cloud",
            Self::Folder => "swept_folder",
        }
    }
}

/// Text of row `id` goes away while a file holds it: that device writes its
/// file anew. The state of the destination remembers it under `erased`.
pub(super) fn mark_erased(conn: &Connection, id: i64) -> Result<(), Error> {
    for dest in Dest::ALL {
        let holder: Option<String> = conn
            .prepare_cached(&format!(
                "SELECT {} FROM twitch_chat_lines WHERE id = ?1",
                dest.holder()
            ))?
            .query_row([id], |r| r.get(0))
            .optional()?
            .flatten();
        if let Some(device) = holder {
            conn.prepare_cached(
                "INSERT INTO twitch_chat_sync (dest, state)
                 VALUES (?1, json_object('erased', json_object(?2, 1)))
                 ON CONFLICT (dest) DO UPDATE SET
                     state = json_patch(state, json_object('erased', json_object(?2, 1)))",
            )?
            .execute(params![dest.as_str(), device])?;
        }
    }
    Ok(())
}

/// The file of `device` has row `id`: as it is now (`complete`), or an older
/// version of it. Of two files with the line the lower device id counts:
/// that one keeps it when both are written anew.
pub(super) fn seen_in(
    conn: &Connection,
    id: i64,
    dest: Dest,
    device: &str,
    complete: bool,
) -> Result<(), Error> {
    let col = dest.holder();
    let sql = if complete {
        format!(
            "UPDATE twitch_chat_lines SET {col} = ?2 WHERE id = ?1 AND ({col} IS NULL OR {col} > ?2)"
        )
    } else {
        format!("UPDATE twitch_chat_lines SET {col} = NULL WHERE id = ?1 AND {col} = ?2")
    };
    conn.prepare_cached(&sql)?.execute(params![id, device])?;
    Ok(())
}

/// The state of `dest`: JSON of the caller, plus `erased` — an object with
/// the devices whose files hold text that is gone from here.
pub fn sync_state(conn: &Connection, dest: Dest) -> Result<String, Error> {
    Ok(conn
        .query_row(
            "SELECT state FROM twitch_chat_sync WHERE dest = ?1",
            [dest.as_str()],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or_else(|| "{}".to_owned()))
}

/// Stores the state of `dest`.
pub fn set_sync_state(conn: &Connection, dest: Dest, state: &str) -> Result<(), Error> {
    conn.execute(
        "INSERT OR REPLACE INTO twitch_chat_sync (dest, state) VALUES (?1, ?2)",
        params![dest.as_str(), state],
    )?;
    Ok(())
}

/// The file of `device` at `dest` is gone or starts anew: nobody holds its
/// lines until they are read again.
pub fn release(conn: &Connection, dest: Dest, device: &str) -> Result<usize, Error> {
    let col = dest.holder();
    Ok(conn.execute(
        &format!("UPDATE twitch_chat_lines SET {col} = NULL WHERE {col} = ?1"),
        [device],
    )?)
}

/// The file of `device` at `dest` has these rows now.
pub fn set_holder(conn: &Connection, dest: Dest, device: &str, rows: &[i64]) -> Result<(), Error> {
    let mut stmt = conn.prepare_cached(&format!(
        "UPDATE twitch_chat_lines SET {} = ?2 WHERE id = ?1",
        dest.holder()
    ))?;
    for id in rows {
        stmt.execute(params![id, device])?;
    }
    Ok(())
}

/// Lines of `profile` for the file of `device` at `dest`, newest first: the
/// ones in nobody's file that are newer than `floor_ms`, and with `held`
/// also those its own file has.
pub fn lines_to_write(
    conn: &Connection,
    dest: Dest,
    device: &str,
    profile: i64,
    floor_ms: i64,
    held: bool,
) -> Result<Vec<(i64, Line)>, Error> {
    let col = dest.holder();
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {COLUMNS} FROM twitch_chat_lines l
         WHERE l.profile_id = ?1
           AND ((l.{col} IS NULL AND l.ts_ms > ?2) OR (?3 AND l.{col} = ?4))
         ORDER BY l.id DESC"
    ))?;
    let rows = stmt.query_map(params![profile, floor_ms, held, device], read_line)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Whether some [`Forget`](super::Forget) has not been carried through the
/// files at `dest` yet.
pub fn unswept(conn: &Connection, dest: Dest) -> Result<bool, Error> {
    Ok(conn.query_row(
        &format!(
            "SELECT EXISTS (SELECT 1 FROM twitch_chat_forgets WHERE {} = 0)",
            dest.swept()
        ),
        [],
        |r| r.get(0),
    )?)
}

/// Marks every forget as carried through the files at `dest`, or none.
pub fn set_swept(conn: &Connection, dest: Dest, swept: bool) -> Result<(), Error> {
    conn.execute(
        &format!("UPDATE twitch_chat_forgets SET {} = ?1", dest.swept()),
        [swept],
    )?;
    Ok(())
}

/// Milliseconds of a day (UTC) of [`digest`].
pub const DAY_MS: i64 = 24 * 60 * 60 * 1000;

/// Per day of `profile`: how many lines and the XOR of their hashes (id and
/// «deleted»). Equal digests mean the same lines.
pub fn digest(conn: &Connection, profile: i64) -> Result<Vec<(i64, u32, u64)>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT ts_ms / ?2, message_id, deleted FROM twitch_chat_lines
         WHERE profile_id = ?1 ORDER BY ts_ms",
    )?;
    let mut rows = stmt.query(params![profile, DAY_MS])?;
    let mut out: Vec<(i64, u32, u64)> = Vec::new();
    while let Some(r) = rows.next()? {
        let day: i64 = r.get(0)?;
        let hash = hash(&r.get::<_, String>(1)?, r.get(2)?);
        match out.last_mut() {
            Some((d, n, h)) if *d == day => {
                *n += 1;
                *h ^= hash;
            }
            _ => out.push((day, 1, hash)),
        }
    }
    Ok(out)
}

/// FNV-1a: stable across builds and platforms, both sides compute it.
fn hash(message_id: &str, deleted: bool) -> u64 {
    message_id
        .bytes()
        .chain([u8::from(deleted)])
        .fold(0xcbf2_9ce4_8422_2325, |h, b| {
            (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3)
        })
}

/// The lines of one day of `profile`, oldest first.
pub fn day_lines(conn: &Connection, profile: i64, day: i64) -> Result<Vec<Line>, Error> {
    let from = day.saturating_mul(DAY_MS);
    Ok(select(
        conn,
        "l.profile_id = ?1 AND l.ts_ms >= ?2 AND l.ts_ms < ?3",
        params![profile, from, from.saturating_add(DAY_MS)],
    )?
    .into_iter()
    .map(|(_, l)| l)
    .collect())
}
