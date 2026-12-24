// SPDX-License-Identifier: MPL-2.0
//! «Дальше по франшизе» (META-044): what to watch after an anime that is
//! over, when the library has another title of the same franchise.
//!
//! - **Which works belong together** comes from anime-offline-database
//!   ([`pa_anime_mappings::franchise`]). [`Catalog::apply_franchises`]
//!   finds the entry of every work by its AniDB, AniList, MyAnimeList or
//!   Kitsu id, by its TMDB or TVDB id through Anime-Lists, else (anime
//!   only) by an exact title with a fitting year, and rewrites
//!   `work_franchise`. The metadata run calls it. Local, no network.
//! - **What is next** ([`Catalog::franchise_next`]): the works of the
//!   franchise in the order they came out; the first one after the current
//!   that the profile may see and has not finished, from its first
//!   unwatched episode. A work is one step: all seasons a show has in the
//!   library come before the next title.

use std::collections::{HashMap, HashSet};

use pa_anime_mappings::offline_db::OfflineEntry;
use pa_anime_mappings::{IdRef, MappingIndex};
use pa_library::progress;
use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_recognition::title::normalize::fold;

use crate::{AnimeTitles, Catalog, Error, Item, ItemRef, items};

/// The next title of a franchise.
#[derive(Debug, Clone, PartialEq)]
pub struct FranchiseNext {
    /// The movie or the show.
    pub title: Item,
    /// What to play: the movie itself or an episode of the show.
    pub play: Item,
}

/// A work without its entries yet.
struct Work {
    id: i64,
    kind: String,
    year: Option<i64>,
    ids: Vec<IdRef>,
}

fn id_ref(provider: &str, kind: &str, id: &str) -> Option<IdRef> {
    let id: u32 = id.trim().parse().ok()?;
    Some(match (provider, kind) {
        ("anidb", _) => IdRef::AniDb(id),
        ("anilist", _) => IdRef::AniList(id),
        // Shikimori uses the ids of MyAnimeList.
        ("mal" | "shikimori", _) => IdRef::Mal(id),
        ("kitsu", _) => IdRef::Kitsu(id),
        ("tmdb", "tv") => IdRef::TmdbTv(id),
        ("tmdb", "movie") => IdRef::TmdbMovie(id),
        ("tvdb", "series") => IdRef::Tvdb(id),
        _ => return None,
    })
}

fn works(conn: &Connection) -> Result<Vec<Work>, Error> {
    let mut ids: HashMap<i64, Vec<IdRef>> = HashMap::new();
    let mut stmt = conn.prepare("SELECT work_id, provider, ext_kind, ext_id FROM external_ids")?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        let (provider, kind, id): (String, String, String) = (r.get(1)?, r.get(2)?, r.get(3)?);
        if let Some(id) = id_ref(&provider, &kind, &id) {
            ids.entry(r.get(0)?).or_default().push(id);
        }
    }
    let mut stmt = conn.prepare("SELECT id, kind, year FROM works ORDER BY id")?;
    let works = stmt
        .query_map([], |r| {
            let id = r.get(0)?;
            Ok(Work {
                id,
                kind: r.get(1)?,
                year: r.get(2)?,
                ids: ids.remove(&id).unwrap_or_default(),
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(works)
}

/// Folded titles of `work`.
fn titles(conn: &Connection, work: i64) -> Result<Vec<String>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT title FROM works WHERE id = ?1
         UNION SELECT original_title FROM works WHERE id = ?1 AND original_title IS NOT NULL
         UNION SELECT text FROM titles WHERE work_id = ?1",
    )?;
    let mut out: Vec<String> = Vec::new();
    for t in stmt.query_map([work], |r| r.get::<_, String>(0))? {
        let t = fold(&t?);
        if !t.is_empty() {
            out.push(t);
        }
    }
    Ok(out)
}

/// Franchise and date of a work that stands for `entries`: the earliest
/// one decides, a series before the films and OVAs filed with it.
fn place(entries: &[&OfflineEntry], show: bool) -> Option<(u32, Option<u32>)> {
    let series = |e: &OfflineEntry| matches!(e.kind.as_str(), "TV" | "ONA");
    entries
        .iter()
        .filter_map(|e| Some((e.franchise?, *e)))
        .min_by_key(|(_, e)| {
            (
                show && !series(e),
                e.released().unwrap_or(u32::MAX),
                e.ids.anidb,
            )
        })
        .map(|(franchise, e)| (franchise, e.released()))
}

fn apply(
    conn: &mut Connection,
    db: &AnimeTitles,
    mappings: Option<&MappingIndex>,
) -> Result<usize, Error> {
    let entries: Vec<&OfflineEntry> = (0..db.len()).filter_map(|i| db.entry_at(i)).collect();
    // A bundle written before META-044 has no franchises: keep what is
    // known until the next release of the database.
    if entries.iter().all(|e| e.franchise.is_none()) {
        return Ok(0);
    }
    let mut by_id: HashMap<IdRef, &OfflineEntry> = HashMap::new();
    for e in &entries {
        for id in e.ids.keys() {
            by_id.entry(id).or_insert(e);
        }
    }
    let tx = conn.transaction()?;
    let mut placed: Vec<(i64, u32, Option<u32>)> = Vec::new();
    let mut by_title: Vec<(Work, Vec<String>)> = Vec::new();
    for work in works(&tx)? {
        let mut found: Vec<&OfflineEntry> = Vec::new();
        for &id in &work.ids {
            if let Some(e) = by_id.get(&id) {
                found.push(e);
            }
            if let Some(mappings) = mappings {
                found.extend(
                    mappings
                        .get(id)
                        .filter_map(|r| by_id.get(&IdRef::AniDb(r.ids.anidb?)).copied()),
                );
            }
        }
        if found.is_empty() && work.kind == "anime" {
            let names = titles(&tx, work.id)?;
            by_title.push((work, names));
        } else if let Some((franchise, released)) = place(&found, work.kind != "movie") {
            placed.push((work.id, franchise, released));
        }
    }
    if !by_title.is_empty() {
        let wanted: HashSet<&str> = by_title
            .iter()
            .flat_map(|(_, names)| names.iter().map(String::as_str))
            .collect();
        let mut named: HashMap<String, Vec<&OfflineEntry>> = HashMap::new();
        for e in &entries {
            for t in std::iter::once(&e.title).chain(&e.synonyms) {
                let t = fold(t);
                if wanted.contains(t.as_str()) {
                    named.entry(t).or_default().push(e);
                }
            }
        }
        for (work, names) in &by_title {
            let fits = |e: &&OfflineEntry| match (work.year, e.year) {
                (Some(a), Some(b)) => (a - i64::from(b)).abs() <= 1,
                _ => true,
            };
            let found: Vec<&OfflineEntry> = names
                .iter()
                .filter_map(|n| named.get(n))
                .flatten()
                .copied()
                .filter(fits)
                .collect();
            // Two titles of the same name: rather nothing than a wrong one.
            let mut franchises = found.iter().map(|e| e.franchise);
            let first = franchises.next();
            if franchises.any(|f| Some(f) != first) {
                continue;
            }
            if let Some((franchise, released)) = place(&found, true) {
                placed.push((work.id, franchise, released));
            }
        }
    }
    tx.execute("DELETE FROM work_franchise", [])?;
    {
        let mut insert = tx.prepare(
            "INSERT INTO work_franchise (work_id, franchise, released) VALUES (?1, ?2, ?3)",
        )?;
        for &(work, franchise, released) in &placed {
            insert.execute(params![work, franchise, released])?;
        }
    }
    tx.commit()?;
    Ok(placed.len())
}

fn is_watched(conn: &Connection, profile: i64, item: ItemRef) -> Result<bool, Error> {
    Ok(crate::matching::merged(conn, profile, item)?.is_some_and(|p| p.watched))
}

/// The movie or show `work` with what to play of it; `None` if there is no
/// file, the profile may not see it, or all of it is watched.
fn unfinished(conn: &Connection, profile: i64, work: i64) -> Result<Option<FranchiseNext>, Error> {
    if let Some(movie) = items::item(conn, ItemRef::Movie(work))? {
        return Ok(
            (!is_watched(conn, profile, movie.id)?).then(|| FranchiseNext {
                play: movie.clone(),
                title: movie,
            }),
        );
    }
    let Some(title) = items::item(conn, ItemRef::Show(work))? else {
        return Ok(None);
    };
    for play in items::episodes(conn, work)? {
        if play.season != Some(0) && !is_watched(conn, profile, play.id)? {
            return Ok(Some(FranchiseNext { title, play }));
        }
    }
    Ok(None)
}

impl Catalog {
    /// Finds the franchise of every work in `db` and writes
    /// `work_franchise` anew (see the [module docs](crate::franchise)).
    /// Returns how many works belong to one. A database without franchises
    /// changes nothing.
    pub fn apply_franchises(
        &self,
        db: &AnimeTitles,
        mappings: Option<&MappingIndex>,
    ) -> Result<usize, Error> {
        apply(&mut self.lock(), db, mappings)
    }

    /// What to watch when `item` is over and nothing of its show follows:
    /// the next title of its franchise by release date. `None` for an
    /// episode with a next one, for a special, and without a franchise.
    pub fn franchise_next(&self, item: ItemRef) -> Result<Option<FranchiseNext>, Error> {
        let conn = self.lock();
        crate::profiles::require_visible(&conn, item)?;
        let work = match item {
            ItemRef::Movie(work) | ItemRef::Show(work) => work,
            ItemRef::Track(_) => return Ok(None),
            ItemRef::Episode(id) => {
                if progress::next_episode(&conn, id)?.is_some() {
                    return Ok(None);
                }
                let regular: Option<i64> = conn
                    .query_row(
                        "SELECT work_id FROM episodes WHERE id = ?1
                            AND episode_type = 'regular' AND ifnull(season_number, 1) >= 1",
                        [id],
                        |r| r.get(0),
                    )
                    .optional()?;
                match regular {
                    Some(work) => work,
                    None => return Ok(None),
                }
            }
        };
        let later: Vec<i64> = {
            let mut stmt = conn.prepare_cached(
                "SELECT f.work_id FROM work_franchise f
                   JOIN work_franchise c ON c.work_id = ?1 AND c.franchise = f.franchise
                  WHERE (ifnull(f.released, 999999), f.work_id) > (ifnull(c.released, 999999), ?1)
                  ORDER BY ifnull(f.released, 999999), f.work_id",
            )?;
            stmt.query_map([work], |r| r.get(0))?
                .collect::<Result<_, _>>()?
        };
        let profile = crate::progress::profile(&conn)?;
        for work in later {
            if let Some(next) = unfinished(&conn, profile, work)? {
                return Ok(Some(next));
            }
        }
        Ok(None)
    }
}
