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
        if let Some(device) = holder.filter(|h| h != PROMISED) {
            set_erased(conn, dest, &device, true)?;
        }
    }
    Ok(())
}

/// [`mark_erased`] for every row of `profile` up to `until_ms`.
pub(super) fn mark_erased_until(
    conn: &Connection,
    profile: i64,
    until_ms: i64,
) -> Result<(), Error> {
    for dest in Dest::ALL {
        let col = dest.holder();
        let held: Vec<String> = conn
            .prepare(&format!(
                "SELECT DISTINCT {col} FROM twitch_chat_lines
                 WHERE profile_id = ?1 AND ts_ms <= ?2 AND {col} IS NOT NULL AND {col} <> ?3"
            ))?
            .query_map(params![profile, until_ms, PROMISED], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for device in held {
            set_erased(conn, dest, &device, true)?;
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

/// Stores the state of `dest`; `erased` stays as it is
/// ([`set_erased`]).
pub fn set_sync_state(conn: &Connection, dest: Dest, state: &str) -> Result<(), Error> {
    conn.execute(
        "INSERT INTO twitch_chat_sync (dest, state) VALUES (?1, json_remove(?2, '$.erased'))
         ON CONFLICT (dest) DO UPDATE SET state = json_set(
             excluded.state, '$.erased', json(ifnull(state -> '$.erased', '{}')))",
        params![dest.as_str(), state],
    )?;
    Ok(())
}

/// The devices whose files at `dest` hold text that is gone from here.
pub fn erased(conn: &Connection, dest: Dest) -> Result<Vec<String>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT e.key FROM twitch_chat_sync s, json_each(s.state, '$.erased') e
         WHERE s.dest = ?1 ORDER BY e.key",
    )?;
    let rows = stmt.query_map([dest.as_str()], |r| r.get(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Whether the file of `device` at `dest` holds text that is gone from here.
pub fn set_erased(conn: &Connection, dest: Dest, device: &str, erased: bool) -> Result<(), Error> {
    // A patch with null removes the key.
    let mark = if erased { "1" } else { "null" };
    conn.prepare_cached(&format!(
        "INSERT INTO twitch_chat_sync (dest, state)
         VALUES (?1, json_patch('{{}}', json_object('erased', json_object(?2, {mark}))))
         ON CONFLICT (dest) DO UPDATE SET
             state = json_patch(state, json_object('erased', json_object(?2, {mark})))"
    ))?
    .execute(params![dest.as_str(), device])?;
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

/// Holder of a line that came over the home network: the device that saw it
/// writes it into its own file. Greater than any device id, so whoever's
/// file it turns up in counts ([`seen_in`]).
const PROMISED: &str = "~";

/// See [`PROMISED`].
pub(super) fn promise(conn: &Connection, id: i64) -> Result<(), Error> {
    conn.prepare_cached(
        "UPDATE twitch_chat_lines SET cloud_holder = ?2, folder_holder = ?2 WHERE id = ?1",
    )?
    .execute(params![id, PROMISED])?;
    Ok(())
}

/// Lines older than `before_ms` that another device was to write and did
/// not: this one does.
pub fn expire_promises(conn: &Connection, dest: Dest, before_ms: i64) -> Result<usize, Error> {
    let col = dest.holder();
    Ok(conn.execute(
        // Literally `~`: only then the index of these few lines is used.
        &format!("UPDATE twitch_chat_lines SET {col} = NULL WHERE {col} = '~' AND ts_ms < ?1"),
        [before_ms],
    )?)
}

/// After a file was written: `rows` are in the file of `device`, as far as
/// they are still what was written. `false`: some changed or went meanwhile,
/// the file has to be written anew.
pub fn written(
    conn: &Connection,
    dest: Dest,
    device: &str,
    rows: &[(i64, Line)],
) -> Result<bool, Error> {
    super::atomically(conn, |conn| {
        let mut read = conn.prepare_cached(&format!(
            "SELECT {COLUMNS} FROM twitch_chat_lines l WHERE l.id = ?1"
        ))?;
        let mut same = true;
        for (id, line) in rows {
            let now = read.query_row([id], read_line).optional()?;
            if now.is_some_and(|(_, l)| l == *line) {
                set_holder(conn, dest, device, &[*id])?;
            } else {
                same = false;
            }
        }
        Ok(same)
    })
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
/// also those its own file has; at most `limit`.
pub fn lines_to_write(
    conn: &Connection,
    dest: Dest,
    device: &str,
    profile: i64,
    floor_ms: i64,
    held: bool,
    limit: usize,
) -> Result<Vec<(i64, Line)>, Error> {
    let col = dest.holder();
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {COLUMNS} FROM twitch_chat_lines l
         WHERE l.profile_id = ?1
           AND ((l.{col} IS NULL AND l.ts_ms > ?2) OR (?3 AND l.{col} = ?4))
         ORDER BY l.id DESC LIMIT ?5"
    ))?;
    let rows = stmt.query_map(
        params![
            profile,
            floor_ms,
            held,
            device,
            i64::try_from(limit).unwrap_or(i64::MAX)
        ],
        read_line,
    )?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// A forget that has not been carried through the files of a destination:
/// `(profile, scope, key, made at)`.
pub type Unswept = (i64, String, String, i64);

/// The forgets not carried through the files at `dest` yet.
pub fn unswept(conn: &Connection, dest: Dest) -> Result<Vec<Unswept>, Error> {
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT profile_id, scope, key, at_ms FROM twitch_chat_forgets WHERE {} = 0",
        dest.swept()
    ))?;
    let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// `done` were carried through the files at `dest`; one made meanwhile
/// waits for the next time.
pub fn set_swept(conn: &Connection, dest: Dest, done: &[Unswept]) -> Result<(), Error> {
    let mut stmt = conn.prepare_cached(&format!(
        "UPDATE twitch_chat_forgets SET {} = 1
         WHERE profile_id = ?1 AND scope = ?2 AND key = ?3 AND at_ms = ?4",
        dest.swept()
    ))?;
    for (profile, scope, key, at_ms) in done {
        stmt.execute(params![profile, scope, key, at_ms])?;
    }
    Ok(())
}

/// Milliseconds of a day (UTC) of [`digest`].
pub const DAY_MS: i64 = 24 * 60 * 60 * 1000;

/// Per day of `profile`: how many lines and the XOR of their hashes. A hash
/// is over everything of a line that may change after it was written, so
/// equal digests mean the same lines in the same state.
pub fn digest(conn: &Connection, profile: i64) -> Result<Vec<(i64, u32, u64)>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT ts_ms / ?2, message_id,
             deleted + 2 * quote_deleted + 4 * (reply_text <> ''), vod_id, vod_offset_ms
         FROM twitch_chat_lines WHERE profile_id = ?1 ORDER BY ts_ms",
    )?;
    let mut rows = stmt.query(params![profile, DAY_MS])?;
    let mut out: Vec<(i64, u32, u64)> = Vec::new();
    while let Some(r) = rows.next()? {
        let day: i64 = r.get(0)?;
        let hash = hash([
            r.get_ref(1)?.as_bytes().unwrap_or_default(),
            &r.get::<_, i64>(2)?.to_le_bytes(),
            r.get_ref(3)?.as_bytes().unwrap_or_default(),
            &r.get::<_, i64>(4)?.to_le_bytes(),
        ]);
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
fn hash(parts: [&[u8]; 4]) -> u64 {
    parts
        .into_iter()
        .flat_map(|p| p.iter().chain(&[0xff]))
        .fold(0xcbf2_9ce4_8422_2325, |h, b| {
            (h ^ u64::from(*b)).wrapping_mul(0x0100_0000_01b3)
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
