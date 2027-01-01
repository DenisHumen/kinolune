// SPDX-License-Identifier: MPL-2.0
//! What cannot be played while some sources do not answer (UI-085): the
//! films, shows and episodes all of whose files are there. One with a copy
//! anywhere else is left out, and so is what the active profile does not
//! see: a child is not told of a server it knows nothing of (BUG-480). And
//! what each source holds (BUG-476), copies of what another one has included.

use pa_library::rusqlite::Connection;

use crate::items::ItemRef;
use crate::{Catalog, Error};

/// Films and shows the active profile sees; `{down}` are the sources that
/// are down.
const WORKS: &str = concat!(
    "SELECT w.kind, w.id
    FROM matches m
    JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
    JOIN works w ON w.id = m.work_id
    WHERE m.state <> 'rejected' AND ",
    pa_library::file_visible!("f"),
    " AND ",
    pa_library::work_allowed!("w.id"),
    " GROUP BY w.id
    HAVING MIN(f.source_id IN ({down})) = 1"
);

const EPISODES: &str = concat!(
    "SELECT 'episode', me.episode_id
    FROM match_episodes me
    JOIN matches m ON m.id = me.match_id AND m.state <> 'rejected'
    JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
    WHERE ",
    pa_library::file_visible!("f"),
    " AND ",
    pa_library::work_allowed!("m.work_id"),
    " GROUP BY me.episode_id
    HAVING MIN(f.source_id IN ({down})) = 1"
);

fn unreachable(conn: &Connection, down: &[i64]) -> Result<Vec<ItemRef>, Error> {
    if down.is_empty() {
        return Ok(Vec::new());
    }
    let list: Vec<String> = down.iter().map(i64::to_string).collect();
    let list = list.join(",");
    let mut out = Vec::new();
    for sql in [WORKS, EPISODES] {
        let mut stmt = conn.prepare(&sql.replace("{down}", &list))?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
        for row in rows {
            let (kind, id) = row?;
            out.push(match kind.as_str() {
                "movie" => ItemRef::Movie(id),
                "episode" => ItemRef::Episode(id),
                _ => ItemRef::Show(id),
            });
        }
    }
    Ok(out)
}

/// What of the library lies in one source.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SourceHoldings {
    pub source_id: i64,
    /// Media files the last scan saw there, recognized or not.
    pub files: u64,
    /// Its films and shows, those with copies elsewhere too.
    pub titles: Vec<ItemRef>,
}

fn holdings(conn: &Connection) -> Result<Vec<SourceHoldings>, Error> {
    let mut stmt = conn.prepare(
        "SELECT s.id, (SELECT count(*) FROM files f
             WHERE f.source_id = s.id AND f.missing_since_ms IS NULL)
         FROM sources s ORDER BY s.id",
    )?;
    let mut out = stmt
        .query_map([], |r| {
            Ok(SourceHoldings {
                source_id: r.get(0)?,
                files: u64::try_from(r.get::<_, i64>(1)?).unwrap_or(0),
                titles: Vec::new(),
            })
        })?
        .collect::<Result<Vec<_>, _>>()?;
    let mut stmt = conn.prepare(
        "SELECT DISTINCT f.source_id, w.kind, w.id
         FROM matches m
         JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
         JOIN works w ON w.id = m.work_id
         WHERE m.state <> 'rejected'
         ORDER BY f.source_id, w.id",
    )?;
    let rows = stmt.query_map([], |r| {
        let id = r.get(2)?;
        let title = match r.get::<_, String>(1)?.as_str() {
            "movie" => ItemRef::Movie(id),
            _ => ItemRef::Show(id),
        };
        Ok((r.get::<_, i64>(0)?, title))
    })?;
    for row in rows {
        let (source, title) = row?;
        if let Ok(i) = out.binary_search_by_key(&source, |h| h.source_id) {
            out[i].titles.push(title);
        }
    }
    Ok(out)
}

impl Catalog {
    /// What each source holds, in the order of their ids.
    pub fn source_holdings(&self) -> Result<Vec<SourceHoldings>, Error> {
        holdings(&self.lock())
    }

    /// The films, shows and episodes that only the sources `down` have,
    /// of those the active profile sees.
    pub fn unreachable(&self, down: &[i64]) -> Result<Vec<ItemRef>, Error> {
        unreachable(&self.lock(), down)
    }
}
