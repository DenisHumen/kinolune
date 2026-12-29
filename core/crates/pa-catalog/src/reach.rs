// SPDX-License-Identifier: MPL-2.0
//! What cannot be played while some sources do not answer (UI-085): the
//! films, shows and episodes all of whose files are there. One with a copy
//! anywhere else is left out.

use pa_library::rusqlite::Connection;

use crate::items::ItemRef;
use crate::{Catalog, Error};

/// Films and shows; `?` are the sources that are down.
const WORKS: &str = "SELECT w.kind, w.id
    FROM matches m
    JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
    JOIN works w ON w.id = m.work_id
    WHERE m.state <> 'rejected'
    GROUP BY w.id
    HAVING MIN(f.source_id IN (?)) = 1";

const EPISODES: &str = "SELECT 'episode', me.episode_id
    FROM match_episodes me
    JOIN matches m ON m.id = me.match_id AND m.state <> 'rejected'
    JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
    GROUP BY me.episode_id
    HAVING MIN(f.source_id IN (?)) = 1";

fn unreachable(conn: &Connection, down: &[i64]) -> Result<Vec<ItemRef>, Error> {
    if down.is_empty() {
        return Ok(Vec::new());
    }
    let list: Vec<String> = down.iter().map(i64::to_string).collect();
    let list = list.join(",");
    let mut out = Vec::new();
    for sql in [WORKS, EPISODES] {
        let mut stmt = conn.prepare(&sql.replace('?', &list))?;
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
    /// The films, shows and episodes that only the sources `down` have.
    pub fn unreachable(&self, down: &[i64]) -> Result<Vec<ItemRef>, Error> {
        unreachable(&self.lock(), down)
    }
}
