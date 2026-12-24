// SPDX-License-Identifier: MPL-2.0
//! Progress that does not depend on the order ops arrive in (BUG-232).
//!
//! A title's progress has two parts, the position and the "watched" mark,
//! and each belongs to the newest op about it. A row of `progress` has one
//! time for both, so an op was compared with the wrong one: "unwatched" of
//! 20 lost to a position of 30 if the position came first. The table
//! `progress_parts` keeps the winner of each part with the full stamp of its
//! op; the row is written from the two winners. It lives through a restart,
//! and an op of a profile not here yet waits in it ([`write_waiting`]).
//!
//! The migration made parts of the rows it found, with the time of the row.
//! A row may still hold what no op said: it changed while sync was off. Such a value counts as a change at the time
//! of the row ([`apply`] takes it in before it compares).

use pa_model::MediaKey;
use rusqlite::{Connection, OptionalExtension, params};

use crate::Error;
use crate::progress::{ProgressChange, check_key, kind_of_key, kind_str, to_i64};

/// When and where a change was made: the hybrid logical clock of its op.
/// Orders by time, then by the counter, then by the device.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct PartStamp {
    pub wall_ms: i64,
    pub counter: u32,
    pub device_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct PositionPart {
    source_type: String,
    position_ms: i64,
    duration_ms: Option<i64>,
}

#[derive(Debug, Default)]
struct Parts {
    position: Option<(PartStamp, PositionPart)>,
    watched: Option<(PartStamp, bool)>,
}

/// Whose change it is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Origin {
    /// Made here and already written into `progress`: it is the newest.
    Local,
    /// Written here now, but it happened at `at_ms` (Unix ms), long ago: a
    /// mark of a tracker, the state of a media server. Its op is the newest;
    /// the row keeps the moment, so the film does not come up as watched
    /// today, and one hidden since then stays hidden (BUG-236).
    Past { at_ms: i64 },
    /// Of another device: counts only if it is newer than what is here.
    Remote,
}

/// Merges one change into the library of `conn`, all or nothing. Returns
/// whether it won its part.
pub fn apply(
    conn: &Connection,
    change: &ProgressChange,
    stamp: &PartStamp,
    origin: Origin,
) -> Result<bool, Error> {
    conn.execute_batch("SAVEPOINT progress_part")?;
    let done = merge(conn, change, stamp, origin);
    if done.is_err() {
        conn.execute_batch("ROLLBACK TO progress_part")?;
    }
    conn.execute_batch("RELEASE progress_part")?;
    done
}

/// Writes the titles whose ops came before their profile, which is here now.
/// Returns how many.
pub fn write_waiting(conn: &Connection) -> Result<usize, Error> {
    let waiting: Vec<(i64, String, String)> = conn
        .prepare(
            "SELECT DISTINCT f.id, p.profile, p.media_key
             FROM progress_parts p JOIN profiles f ON f.sync_id = p.profile
             WHERE NOT EXISTS (SELECT 1 FROM progress r
                               WHERE r.profile_id = f.id AND r.media_key = p.media_key)",
        )?
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<Result<_, _>>()?;
    for (profile_id, profile, key) in &waiting {
        let parts = load(conn, profile, key)?;
        write_row(conn, *profile_id, key, &parts)?;
    }
    Ok(waiting.len())
}

/// Drops what waits for profiles that never came: the device left the family
/// that had them.
pub fn forget_waiting(conn: &Connection) -> Result<usize, Error> {
    Ok(conn.execute(
        "DELETE FROM progress_parts
         WHERE NOT EXISTS (SELECT 1 FROM profiles f WHERE f.sync_id = progress_parts.profile)",
        [],
    )?)
}

fn merge(
    conn: &Connection,
    change: &ProgressChange,
    stamp: &PartStamp,
    origin: Origin,
) -> Result<bool, Error> {
    let (profile, media_key) = match change {
        ProgressChange::Position { profile, key, .. }
        | ProgressChange::Watched { profile, key }
        | ProgressChange::Unwatched { profile, key } => (profile, key),
    };
    let key = check_key(media_key)?;
    let profile_id: Option<i64> = conn
        .prepare_cached("SELECT id FROM profiles WHERE sync_id = ?1")?
        .query_row([profile], |r| r.get(0))
        .optional()?;
    let mut parts = load(conn, profile, &key)?;
    if let Some(id) = profile_id {
        take_in_row(conn, id, profile, &key, &mut parts)?;
    }
    let wins =
        |held: Option<&PartStamp>| origin != Origin::Remote || held.is_none_or(|h| stamp > h);
    match change {
        ProgressChange::Position {
            kind,
            position_ms,
            duration_ms,
            ..
        } => {
            if !wins(parts.position.as_ref().map(|p| &p.0)) {
                return Ok(false);
            }
            let value = PositionPart {
                source_type: kind_str(*kind).to_owned(),
                position_ms: to_i64(*position_ms, "position")?,
                duration_ms: duration_ms.map(|d| to_i64(d, "duration")).transpose()?,
            };
            store_position(conn, profile, &key, stamp, &value)?;
            parts.position = Some((stamp.clone(), value));
        }
        ProgressChange::Watched { .. } | ProgressChange::Unwatched { .. } => {
            if !wins(parts.watched.as_ref().map(|w| &w.0)) {
                return Ok(false);
            }
            let value = matches!(change, ProgressChange::Watched { .. });
            store_watched(conn, profile, &key, stamp, value)?;
            parts.watched = Some((stamp.clone(), value));
        }
    }
    if let Some(id) = profile_id {
        write_row(conn, id, &key, &parts)?;
        match origin {
            // The row was hidden by the clock of this device, the stamp is
            // of the family: a change made now is always later.
            Origin::Local => {
                conn.prepare_cached(
                    "UPDATE progress SET hidden_at_ms = NULL
                     WHERE profile_id = ?1 AND media_key = ?2 AND hidden_at_ms IS NOT NULL",
                )?
                .execute(params![id, key])?;
            }
            Origin::Past { at_ms } => {
                conn.prepare_cached(
                    "UPDATE progress SET updated_at_ms = ?3
                     WHERE profile_id = ?1 AND media_key = ?2",
                )?
                .execute(params![id, key, at_ms])?;
            }
            Origin::Remote => {}
        }
    }
    Ok(true)
}

fn load(conn: &Connection, profile: &str, key: &str) -> Result<Parts, Error> {
    let mut parts = Parts::default();
    let mut stmt = conn.prepare_cached(
        "SELECT wall_ms, counter, device_id, source_type, position_ms, duration_ms, watched
         FROM progress_parts WHERE profile = ?1 AND media_key = ?2",
    )?;
    let mut rows = stmt.query([profile, key])?;
    while let Some(r) = rows.next()? {
        let stamp = PartStamp {
            wall_ms: r.get(0)?,
            counter: r.get(1)?,
            device_id: r.get(2)?,
        };
        if let Some(watched) = r.get::<_, Option<bool>>(6)? {
            parts.watched = Some((stamp, watched));
        } else {
            let value = PositionPart {
                source_type: r.get(3)?,
                position_ms: r.get(4)?,
                duration_ms: r.get(5)?,
            };
            parts.position = Some((stamp, value));
        }
    }
    Ok(parts)
}

/// Makes parts of what the row holds and no op said.
fn take_in_row(
    conn: &Connection,
    profile_id: i64,
    profile: &str,
    key: &str,
    parts: &mut Parts,
) -> Result<(), Error> {
    let row = conn
        .prepare_cached(
            "SELECT source_type, position_ms, duration_ms, watched, updated_at_ms, device_id
             FROM progress WHERE profile_id = ?1 AND media_key = ?2",
        )?
        .query_row(params![profile_id, key], |r| {
            Ok((
                PositionPart {
                    source_type: r.get(0)?,
                    position_ms: r.get(1)?,
                    duration_ms: r.get(2)?,
                },
                r.get::<_, bool>(3)?,
                PartStamp {
                    wall_ms: r.get(4)?,
                    counter: 0,
                    device_id: r.get(5)?,
                },
            ))
        })
        .optional()?;
    let Some((position, watched, stamp)) = row else {
        return Ok(());
    };
    // At 0 without the mark and with no op about it: marked "unwatched".
    let unwatched = parts.position.is_none()
        && parts.watched.is_none()
        && !watched
        && position.position_ms == 0;
    let unsaid = match &parts.position {
        None => unwatched || position.position_ms != 0 || position.duration_ms.is_some(),
        Some((at, p)) => p.position_ms != position.position_ms && stamp.wall_ms > at.wall_ms,
    };
    if unsaid {
        store_position(conn, profile, key, &stamp, &position)?;
        parts.position = Some((stamp.clone(), position));
    }
    let unsaid = match &parts.watched {
        None => watched || unwatched,
        Some((at, w)) => *w != watched && stamp.wall_ms > at.wall_ms,
    };
    if unsaid {
        store_watched(conn, profile, key, &stamp, watched)?;
        parts.watched = Some((stamp, watched));
    }
    Ok(())
}

fn store_position(
    conn: &Connection,
    profile: &str,
    key: &str,
    stamp: &PartStamp,
    value: &PositionPart,
) -> Result<(), Error> {
    conn.prepare_cached(
        "INSERT OR REPLACE INTO progress_parts
             (profile, media_key, part, wall_ms, counter, device_id,
              source_type, position_ms, duration_ms)
         VALUES (?1, ?2, 'position', ?3, ?4, ?5, ?6, ?7, ?8)",
    )?
    .execute(params![
        profile,
        key,
        stamp.wall_ms,
        stamp.counter,
        stamp.device_id,
        value.source_type,
        value.position_ms,
        value.duration_ms,
    ])?;
    Ok(())
}

fn store_watched(
    conn: &Connection,
    profile: &str,
    key: &str,
    stamp: &PartStamp,
    watched: bool,
) -> Result<(), Error> {
    conn.prepare_cached(
        "INSERT OR REPLACE INTO progress_parts
             (profile, media_key, part, wall_ms, counter, device_id, watched)
         VALUES (?1, ?2, 'watched', ?3, ?4, ?5, ?6)",
    )?
    .execute(params![
        profile,
        key,
        stamp.wall_ms,
        stamp.counter,
        stamp.device_id,
        watched,
    ])?;
    Ok(())
}

/// The row as the two parts have it. An op without a duration leaves the one
/// the row knows.
fn write_row(conn: &Connection, profile_id: i64, key: &str, parts: &Parts) -> Result<(), Error> {
    let stamps = [
        parts.position.as_ref().map(|p| &p.0),
        parts.watched.as_ref().map(|w| &w.0),
    ];
    let Some(last) = stamps.into_iter().flatten().max() else {
        return Ok(());
    };
    let position = parts.position.as_ref().map(|p| &p.1);
    let source_type = match position {
        Some(p) => p.source_type.clone(),
        None => {
            let key: MediaKey = key.parse().map_err(|_| Error::Invalid("media key"))?;
            kind_str(kind_of_key(&key)).to_owned()
        }
    };
    conn.prepare_cached(
        "INSERT INTO progress (profile_id, media_key, source_type, position_ms, duration_ms,
                               watched, updated_at_ms, device_id)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT (profile_id, media_key) DO UPDATE SET
             source_type = excluded.source_type,
             position_ms = excluded.position_ms,
             duration_ms = coalesce(excluded.duration_ms, progress.duration_ms),
             watched = excluded.watched,
             updated_at_ms = excluded.updated_at_ms,
             device_id = excluded.device_id",
    )?
    .execute(params![
        profile_id,
        key,
        source_type,
        position.map_or(0, |p| p.position_ms),
        position.and_then(|p| p.duration_ms),
        parts.watched.as_ref().is_some_and(|w| w.1),
        last.wall_ms,
        last.device_id,
    ])?;
    Ok(())
}
