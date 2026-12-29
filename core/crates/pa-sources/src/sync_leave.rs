// SPDX-License-Identifier: MPL-2.0
//! Sources that leave the family (SUB-043, ADR-0263 §7 and §8), next to
//! [`crate::sync`]:
//!
//! - [`forget`] records the deletion of a source before the source goes, so
//!   that the word can still be written the way the source itself carries;
//! - [`removals`] are the deletions a device that comes later has to hear
//!   of, too;
//! - a share the family removed does not come back with a device that joins
//!   ([`refused_here`]); on that device it stays, no longer synced, until the
//!   user decides ([`left_here`], [`list_left_here`]);
//! - one share under two ids becomes one source ([`same_share`]).

use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_sync::Stamp;
use pa_sync::op::removal_mark;

use crate::sync::SyncedConfig;
use crate::{Result, now_ms};

/// Key of the time a source was added in the config of a `source.upsert`.
const ADDED: &str = "added_ms";

/// A deletion the others have to hear of.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Removal {
    pub sync_id: String,
    pub mark: Option<String>,
    /// When it was deleted; `None`: just now, not told to anybody.
    pub stamp: Option<Stamp>,
}

/// Source `id` is about to be deleted by the user of this device: its
/// deletion is recorded by the next [`crate::sync::reconcile`], and the
/// source itself takes no part in sync any more. Returns whether the other
/// devices know it.
pub fn forget(conn: &Connection, id: i64) -> Result<bool> {
    let n = conn.execute(
        "INSERT INTO source_sync_tombstones (sync_id, stamp, pending)
         SELECT sync_id, NULL, 1 FROM sources
          WHERE id = ?1 AND sync_mode > 0 AND sync_id IS NOT NULL
         ON CONFLICT (sync_id) DO UPDATE SET stamp = NULL, pending = 1",
        [id],
    )?;
    if n > 0 {
        conn.execute(
            "INSERT INTO source_removed (sync_id, kind, uri, username)
             SELECT sync_id, kind, uri, username FROM sources WHERE id = ?1
             ON CONFLICT (sync_id) DO UPDATE SET kind = excluded.kind, uri = excluded.uri,
                 username = excluded.username, mark = NULL",
            [id],
        )?;
        // The trigger of the deletion would record it a second time.
        conn.execute("UPDATE sources SET sync_mode = 0 WHERE id = ?1", [id])?;
    }
    Ok(n > 0)
}

/// Remembers the mark of a deleted source; its address is not kept.
pub(crate) fn keep_mark(conn: &Connection, sync_id: &str, mark: Option<&str>) -> Result<()> {
    conn.execute(
        "INSERT INTO source_removed (sync_id, mark) VALUES (?1, ?2)
         ON CONFLICT (sync_id) DO UPDATE SET kind = NULL, uri = NULL, username = NULL,
             mark = excluded.mark",
        params![sync_id, mark],
    )?;
    Ok(())
}

/// The mark of a deleted source; its address goes with this call.
pub(crate) fn mark_of(conn: &Connection, sync_id: &str) -> Result<Option<String>> {
    type Row = (
        Option<String>,
        Option<String>,
        Option<String>,
        Option<String>,
    );
    let row: Option<Row> = conn
        .query_row(
            "SELECT kind, uri, username, mark FROM source_removed WHERE sync_id = ?1",
            [sync_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?;
    let mark = match row {
        Some((Some(kind), Some(uri), username, None)) => {
            removal_mark(&kind, &uri, username.as_deref())
        }
        Some((.., mark)) => return Ok(mark),
        None => return Ok(None),
    };
    keep_mark(conn, sync_id, Some(&mark))?;
    Ok(Some(mark))
}

/// The mark of a source that is gone from this device already: another
/// device removed it, too, and its build tells no mark. `None` while the
/// source is here: then only its id goes ([`same_share`]).
pub(crate) fn known_mark(conn: &Connection, sync_id: &str) -> Result<Option<String>> {
    let here = conn
        .prepare_cached("SELECT 1 FROM sources WHERE sync_id = ?1")?
        .exists([sync_id])?;
    if here {
        return Ok(None);
    }
    mark_of(conn, sync_id)
}

/// The deletions made since `since_ms`, for a device that comes later.
pub fn removals(conn: &Connection, since_ms: u64) -> Result<Vec<Removal>> {
    let mut stmt = conn.prepare(
        "SELECT t.sync_id, r.mark, t.stamp FROM source_sync_tombstones t
         LEFT JOIN source_removed r ON r.sync_id = t.sync_id ORDER BY t.sync_id",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok(Removal {
            sync_id: r.get(0)?,
            mark: r.get(1)?,
            stamp: crate::sync::parse_stamp(r.get(2)?),
        })
    })?;
    let all: Vec<Removal> = rows.collect::<std::result::Result<_, _>>()?;
    Ok(all
        .into_iter()
        .filter(|r| r.stamp.as_ref().is_none_or(|s| s.0.wall_ms >= since_ms))
        .collect())
}

/// Forgets the deletions (the device left its family).
pub(crate) fn reset(conn: &Connection) -> Result<()> {
    conn.execute("DELETE FROM source_removed", [])?;
    Ok(())
}

/// `config` of source `id` with the time it was added: a device whose
/// family removed the share since does not take it.
pub(crate) fn with_added(conn: &Connection, id: i64, config: String) -> Result<String> {
    let added: i64 = conn.query_row(
        "SELECT created_at_ms FROM sources WHERE id = ?1",
        [id],
        |r| r.get(0),
    )?;
    let Ok(serde_json::Value::Object(mut map)) = serde_json::from_str(&config) else {
        return Ok(config);
    };
    map.insert(ADDED.to_owned(), added.into());
    Ok(serde_json::Value::Object(map).to_string())
}

fn added_of(config: &str) -> Option<i64> {
    serde_json::from_str::<serde_json::Value>(config)
        .ok()?
        .get(ADDED)?
        .as_i64()
}

/// A source taken from another device was added when it was added there, and
/// the family has it: it is not one of those left here ([`left_here`]).
pub(crate) fn taken(conn: &Connection, id: i64, config: &str) -> Result<()> {
    if let Some(added) = added_of(config).filter(|ms| (1..=now_ms()).contains(ms)) {
        conn.execute(
            "UPDATE sources SET created_at_ms = ?2 WHERE id = ?1 AND created_at_ms > ?2",
            params![id, added],
        )?;
    }
    conn.execute("DELETE FROM source_left_here WHERE source_id = ?1", [id])?;
    Ok(())
}

/// Whether the family removed this very share after it was added on the
/// device that offers it: that device joined with it, and the others do not
/// take it back. Added again after the removal, it is a new source.
pub(crate) fn refused_here(
    conn: &Connection,
    sync_id: &str,
    c: &SyncedConfig,
    config: &str,
) -> Result<bool> {
    let Some(added) = added_of(config).and_then(|ms| u64::try_from(ms).ok()) else {
        return Ok(false);
    };
    let mark = removal_mark(&c.kind, &c.uri, c.username.as_deref());
    // Its own deletion was weighed by the caller: a later upsert restores it.
    Ok(removals(conn, 0)?.iter().any(|r| {
        r.sync_id != sync_id
            && r.mark.as_deref() == Some(&mark)
            && r.stamp.as_ref().is_some_and(|s| s.0.wall_ms > added)
    }))
}

/// The family removed the share `mark` at `stamp`: a source of this device
/// with that share, added before, stays here and leaves the others.
pub(crate) fn left_here(
    conn: &Connection,
    deleted: &str,
    mark: &str,
    stamp: &Stamp,
) -> Result<bool> {
    let before = i64::try_from(stamp.0.wall_ms).unwrap_or(i64::MAX);
    let rows: Vec<(i64, String, String, Option<String>)> = {
        let mut stmt = conn.prepare(
            "SELECT id, kind, uri, username FROM sources
              WHERE created_at_ms < ?1 AND content_type <> 'personal'
                AND kind NOT IN ('local', 'kinolune') AND sync_id IS NOT ?2
                AND id NOT IN (SELECT source_id FROM source_left_here)",
        )?;
        stmt.query_map(params![before, deleted], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
        })?
        .collect::<std::result::Result<_, _>>()?
    };
    let mut any = false;
    for (id, kind, uri, username) in rows {
        if removal_mark(&kind, &uri, username.as_deref()) != mark {
            continue;
        }
        // Whoever took it from this device already lets it go.
        conn.execute(
            "INSERT INTO source_sync_tombstones (sync_id, stamp, pending)
             SELECT sync_id, NULL, 1 FROM sources
              WHERE id = ?1 AND sync_id IS NOT NULL AND sync_stamp IS NOT NULL
             ON CONFLICT (sync_id) DO UPDATE SET stamp = NULL, pending = 1",
            [id],
        )?;
        conn.execute(
            "UPDATE sources SET sync_mode = 0, sync_seen = NULL, sync_stamp = NULL WHERE id = ?1",
            [id],
        )?;
        conn.execute(
            "INSERT OR IGNORE INTO source_left_here (source_id) VALUES (?1)",
            [id],
        )?;
        any = true;
    }
    Ok(any)
}

/// Sources of this device the family removed, that the user was not asked
/// about yet: `(id, name)`.
pub fn list_left_here(conn: &Connection) -> Result<Vec<(i64, String)>> {
    let mut stmt = conn.prepare(
        "SELECT s.id, s.name FROM source_left_here l JOIN sources s ON s.id = l.source_id
          WHERE l.kept = 0 ORDER BY s.position, s.id",
    )?;
    let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

/// «Оставить»: source `id` stays on this device only.
pub fn keep_here(conn: &Connection, id: i64) -> Result<()> {
    conn.execute(
        "UPDATE source_left_here SET kept = 1 WHERE source_id = ?1",
        [id],
    )?;
    Ok(())
}

/// A source left here that the user lets sync again is a new one for the
/// others: the old one stays removed.
pub(crate) fn renew_left(conn: &Connection) -> Result<()> {
    conn.execute(
        "UPDATE sources SET sync_id = lower(hex(randomblob(16))), created_at_ms = ?1
          WHERE sync_mode > 0 AND id IN (SELECT source_id FROM source_left_here)",
        [now_ms()],
    )?;
    conn.execute(
        "DELETE FROM source_left_here
          WHERE source_id IN (SELECT id FROM sources WHERE sync_mode > 0)",
        [],
    )?;
    Ok(())
}

/// What becomes of an upsert of a share this device has under another id.
pub(crate) enum SameShare {
    /// It has no such share.
    No,
    /// The id of this device stays: the other device takes it over.
    Ours,
    /// The source has the id of the op now, and its own newer settings,
    /// which go out under that id.
    TheirsKeptSettings,
    /// The source has the id of the op now; the op may write its settings.
    Theirs,
}

/// The same share under two ids (typed in by hand on two devices that
/// already sync) becomes one source: the smaller id wins on every device,
/// the other one is deleted, without a mark, for the share itself stays.
pub(crate) fn same_share(
    conn: &Connection,
    sync_id: &str,
    c: &SyncedConfig,
    stamp: &Stamp,
) -> Result<SameShare> {
    if c.kind == "kinolune" {
        return Ok(SameShare::No);
    }
    let own: Option<(i64, String, Option<String>)> = conn
        .query_row(
            "SELECT id, sync_id, sync_stamp FROM sources
              WHERE kind = ?1 AND uri = ?2 AND sync_stamp IS NOT NULL AND sync_id IS NOT NULL
                AND lower(ifnull(username, '')) = lower(ifnull(?3, ''))
              ORDER BY sync_id LIMIT 1",
            params![c.kind, c.uri, c.username],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    let Some((id, own_id, own_stamp)) = own else {
        return Ok(SameShare::No);
    };
    if own_id.as_str() <= sync_id {
        return Ok(SameShare::Ours);
    }
    conn.execute(
        "UPDATE sources SET sync_id = ?2, sync_seen = NULL WHERE id = ?1",
        params![id, sync_id],
    )?;
    conn.execute(
        "INSERT INTO source_sync_tombstones (sync_id, stamp, pending) VALUES (?1, NULL, 1)
         ON CONFLICT (sync_id) DO UPDATE SET stamp = NULL, pending = 1",
        [&own_id],
    )?;
    let newer = crate::sync::parse_stamp(own_stamp).is_none_or(|own| *stamp > own);
    Ok(if newer {
        SameShare::Theirs
    } else {
        SameShare::TheirsKeptSettings
    })
}

/// Whether [`crate::sync::reconcile`] has a deletion to record: an op of
/// another device may leave one behind.
pub fn has_pending(conn: &Connection) -> Result<bool> {
    Ok(conn
        .prepare_cached("SELECT 1 FROM source_sync_tombstones WHERE pending = 1")?
        .exists([])?)
}
