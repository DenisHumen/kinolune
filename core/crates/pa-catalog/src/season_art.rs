// SPDX-License-Identifier: MPL-2.0
//! The poster and backdrop of each season of a show (UI-066).
//!
//! The metadata run writes them into `season_artwork`:
//!
//! - **TMDB**: `/tv/{id}/season/{n}` has the season's own `poster_path`
//!   (the seasons the run fetches anyway for episode titles and stills).
//! - **Anime**: a season that is a separate AniList entry (a sequel, the
//!   Anime-Lists list maps it to the TMDB season) gets that entry's cover.
//!   The entry of the work itself is not asked again.
//!
//! [`read`] gives the Detail screen the best image of each kind per season
//! (lowest `priority`, then provider). What a season lacks the client takes
//! from one of its episodes' stills, then from the work's own art.

use std::collections::BTreeMap;

use pa_anime_mappings::anime_lists::SeasonRef;
use pa_anime_mappings::{IdRef, MappingIndex};
use pa_library::rusqlite::{Connection, Transaction, params};

use crate::Error;

/// Priority of a TMDB season poster: preferred.
pub(crate) const TMDB_PRIORITY: i64 = 0;
/// Priority of the cover of a season's own AniList entry.
pub(crate) const ANILIST_PRIORITY: i64 = 10;

/// The art of one season of a show.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SeasonArt {
    /// `episodes.season_number`; 0 = specials.
    pub season: i64,
    /// Poster (2:3, `https://…`), if a provider has one.
    pub poster_url: Option<String>,
    /// Backdrop (16:9, `https://…`), if a provider has one.
    pub backdrop_url: Option<String>,
}

/// One image to write.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct SeasonImage {
    pub season: u32,
    /// `poster` or `backdrop`.
    pub kind: &'static str,
    pub provider: &'static str,
    pub url: String,
    pub lang: String,
    pub priority: i64,
}

/// Replaces the provider season art of `work` with `images`: every row of
/// the providers the run asks (`tmdb`, `anilist`) goes, so a season that
/// lost its poster upstream loses it here too.
pub(crate) fn write(tx: &Transaction<'_>, work: i64, images: &[SeasonImage]) -> Result<(), Error> {
    tx.execute(
        "DELETE FROM season_artwork WHERE work_id = ?1 AND provider IN ('tmdb', 'anilist')",
        [work],
    )?;
    let mut insert = tx.prepare_cached(
        "INSERT OR REPLACE INTO season_artwork
             (work_id, season_number, kind, provider, url, lang, priority)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
    )?;
    for i in images.iter().filter(|i| !i.url.is_empty()) {
        insert.execute(params![
            work, i.season, i.kind, i.provider, i.url, i.lang, i.priority
        ])?;
    }
    Ok(())
}

/// The art of every season of `work` that has any, by season number.
pub(crate) fn read(conn: &Connection, work: i64) -> Result<Vec<SeasonArt>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT season_number, kind, url FROM season_artwork WHERE work_id = ?1
         ORDER BY season_number, priority, provider",
    )?;
    let rows = stmt.query_map([work], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
        ))
    })?;
    let mut by_season: BTreeMap<i64, SeasonArt> = BTreeMap::new();
    for row in rows {
        let (season, kind, url) = row?;
        let art = by_season.entry(season).or_insert_with(|| SeasonArt {
            season,
            ..Default::default()
        });
        // Rows come best first: the first of each kind wins.
        let slot = match kind.as_str() {
            "poster" => &mut art.poster_url,
            "backdrop" => &mut art.backdrop_url,
            _ => continue,
        };
        if slot.is_none() {
            *slot = Some(url);
        }
    }
    Ok(by_season.into_values().collect())
}

/// The AniList entries of the TMDB series `tmdb_tv` that stand for one
/// whole season each, for the seasons in `seasons`: `(season, anilist id)`.
///
/// A season is taken from the Anime-Lists entry (`tmdbseason`), else from
/// Fribb. Of several entries of one season (cours, a split season) the one
/// that starts it (smallest offset) wins. `main` — the work's own AniList
/// entry — is left out: the work's cover already shows it.
pub(crate) fn sequel_entries(
    mappings: &MappingIndex,
    tmdb_tv: u32,
    seasons: &[u32],
    main: Option<u64>,
) -> Vec<(u32, u32)> {
    let mut best: BTreeMap<u32, (i32, u32)> = BTreeMap::new();
    for r in mappings.get(IdRef::TmdbTv(tmdb_tv)) {
        let Some(anilist) = r.ids.anilist else {
            continue;
        };
        if main == Some(u64::from(anilist)) {
            continue;
        }
        let from_list = r.anime_list.as_ref().and_then(|e| match e.tmdb_season {
            Some(SeasonRef::Season(s)) if e.tmdb_tv == Some(tmdb_tv) => Some((s, e.tmdb_offset)),
            _ => None,
        });
        let Some((season, offset)) = from_list.or(r.fribb_tmdb_season.map(|s| (s, 0))) else {
            continue;
        };
        if season == 0 || !seasons.contains(&season) {
            continue;
        }
        let e = best.entry(season).or_insert((offset, anilist));
        if (offset, anilist) < *e {
            *e = (offset, anilist);
        }
    }
    best.into_iter().map(|(s, (_, a))| (s, a)).collect()
}

#[cfg(test)]
mod tests {
    use pa_anime_mappings::AnimeIds;
    use pa_anime_mappings::anime_lists::AnimeListEntry;
    use pa_anime_mappings::offline_db::OfflineEntry;

    use super::*;

    fn image(season: u32, provider: &'static str, url: &str, priority: i64) -> SeasonImage {
        SeasonImage {
            season,
            kind: "poster",
            provider,
            url: url.to_owned(),
            lang: String::new(),
            priority,
        }
    }

    fn library() -> (Connection, i64) {
        let conn = pa_library::open_in_memory().unwrap();
        conn.execute(
            "INSERT INTO works (kind, title, created_at_ms, updated_at_ms)
             VALUES ('show', 't', 0, 0)",
            [],
        )
        .unwrap();
        let work = conn.last_insert_rowid();
        (conn, work)
    }

    #[test]
    fn the_best_image_of_each_season_wins_and_a_rewrite_replaces_the_providers() {
        let (mut conn, work) = library();
        let tx = conn.transaction().unwrap();
        write(
            &tx,
            work,
            &[
                image(
                    2,
                    "anilist",
                    "https://img.example/s2-cover.jpg",
                    ANILIST_PRIORITY,
                ),
                image(2, "tmdb", "https://img.example/s2.jpg", TMDB_PRIORITY),
                image(
                    3,
                    "anilist",
                    "https://img.example/s3-cover.jpg",
                    ANILIST_PRIORITY,
                ),
                SeasonImage {
                    kind: "backdrop",
                    ..image(3, "tmdb", "https://img.example/s3-bg.jpg", TMDB_PRIORITY)
                },
            ],
        )
        .unwrap();
        tx.commit().unwrap();
        assert_eq!(
            read(&conn, work).unwrap(),
            [
                SeasonArt {
                    season: 2,
                    poster_url: Some("https://img.example/s2.jpg".into()),
                    backdrop_url: None,
                },
                SeasonArt {
                    season: 3,
                    poster_url: Some("https://img.example/s3-cover.jpg".into()),
                    backdrop_url: Some("https://img.example/s3-bg.jpg".into()),
                },
            ]
        );

        // The next run: TMDB lost the poster of season 2 and AniList is not
        // asked (titles stage only). Another provider's row stays.
        conn.execute(
            "INSERT INTO season_artwork (work_id, season_number, kind, provider, url)
             VALUES (?1, 4, 'poster', 'local', 'file:///s4.jpg')",
            [work],
        )
        .unwrap();
        let tx = conn.transaction().unwrap();
        write(
            &tx,
            work,
            &[image(
                3,
                "tmdb",
                "https://img.example/s3.jpg",
                TMDB_PRIORITY,
            )],
        )
        .unwrap();
        tx.commit().unwrap();
        let seasons: Vec<_> = read(&conn, work)
            .unwrap()
            .into_iter()
            .map(|a| (a.season, a.poster_url, a.backdrop_url))
            .collect();
        assert_eq!(
            seasons,
            [
                (3, Some("https://img.example/s3.jpg".to_owned()), None),
                (4, Some("file:///s4.jpg".to_owned()), None),
            ]
        );
    }

    #[test]
    fn a_show_without_season_art_has_none() {
        let (conn, work) = library();
        assert!(read(&conn, work).unwrap().is_empty());
    }

    fn entry(anidb: u32, tmdb_tv: u32, season: u32, offset: i32) -> AnimeListEntry {
        AnimeListEntry {
            anidb,
            tmdb_tv: Some(tmdb_tv),
            tmdb_season: Some(SeasonRef::Season(season)),
            tmdb_offset: offset,
            ..Default::default()
        }
    }

    fn offline(anidb: u32, anilist: u32) -> OfflineEntry {
        OfflineEntry {
            ids: AnimeIds {
                anidb: Some(anidb),
                anilist: Some(anilist),
                ..Default::default()
            },
            title: format!("entry {anidb}"),
            kind: "TV".into(),
            episodes: None,
            year: None,
            synonyms: Vec::new(),
            ..Default::default()
        }
    }

    #[test]
    fn sequel_entries_are_the_anilist_entries_that_start_each_season() {
        let mut m = MappingIndex::new();
        m.add_offline([
            offline(1, 101),
            offline(2, 102),
            offline(3, 103),
            offline(4, 104),
            offline(5, 105),
        ]);
        m.add_anime_lists([
            // Season 1: the work's own entry.
            entry(1, 500, 1, 0),
            // Season 2 in two cours: the first one starts it.
            entry(3, 500, 2, 12),
            entry(2, 500, 2, 0),
            // Season 3 has no files.
            entry(4, 500, 3, 0),
            // Another series.
            entry(5, 600, 2, 0),
        ]);
        assert_eq!(sequel_entries(&m, 500, &[1, 2], Some(101)), [(2, 102)]);
        // Without the work's own entry known, season 1 is an entry too.
        assert_eq!(
            sequel_entries(&m, 500, &[1, 2, 3], None),
            [(1, 101), (2, 102), (3, 104)]
        );
        assert!(sequel_entries(&m, 700, &[1, 2], None).is_empty());
    }
}
