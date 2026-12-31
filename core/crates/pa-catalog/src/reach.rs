// SPDX-License-Identifier: MPL-2.0
//! What cannot be played while some sources do not answer (UI-085): the
//! films, shows and episodes all of whose files are there. One with a copy
//! anywhere else is left out, and so is what the active profile does not
//! see: a child is not told of a server it knows nothing of (BUG-480).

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

impl Catalog {
    /// The films, shows and episodes that only the sources `down` have,
    /// of those the active profile sees.
    pub fn unreachable(&self, down: &[i64]) -> Result<Vec<ItemRef>, Error> {
        unreachable(&self.lock(), down)
    }
}
