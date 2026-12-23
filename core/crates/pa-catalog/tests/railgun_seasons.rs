// SPDX-License-Identifier: MPL-2.0
//! BUG-075: "Некий научный Рейлган" as the owner had it. Three sequels whose
//! files all say `S01` (`Title - S01E05`, `Title 2 - S01E05`, `Title 3 -
//! S01E25`), TMDB 30977 in three seasons (24/24/25) and the Anime-Lists
//! entries of that series (AniDB 6460 / 9484 / 14441 → TMDB seasons 1/2/3).
//!
//! The scan reads the sequel number as the season (META-032), but the anime
//! renumbering (META-015) reads the same names again and takes the written
//! `S01`: seasons 2 and 3 land on TMDB S01E01…E24 as versions, only S03E25
//! (no S01E25 on TMDB) keeps its season. Sorting the files into `season N`
//! folders afterwards changes nothing: the moved files keep their matches.
//!
//! Fixed: the renumbering reads the sequel number as the scan does; a
//! season the two read differently goes to the review inbox; a moved file
//! is planned again and its work renumbered, so a library folded before the
//! fix repairs itself once sorted into `season N` folders.

use std::path::Path;
use std::sync::Arc;

use pa_catalog::pa_metadata::cache::MemoryCache;
use pa_catalog::pa_metadata::clock::ManualClock;
use pa_catalog::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_catalog::pa_metadata::key::Keys;
use pa_catalog::pa_metadata::tmdb::{TmdbClient, TmdbConfig};
use pa_catalog::{AnimeLists, Catalog, MetadataOptions, MetadataProviders};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;

const SHOW: &str = "Некий научный Рейлган";

/// The Anime-Lists entries of TMDB 30977 (upstream `anime-list-master.xml`).
const LIST: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<anime-list>
  <anime anidbid="6460" tvdbid="114921" defaulttvdbseason="1" tmdbtv="30977" tmdbseason="1"><name>Toaru Kagaku no Railgun</name></anime>
  <anime anidbid="7975" tvdbid="114921" defaulttvdbseason="0" tmdbtv="30977" tmdbseason="0"><name>Toaru Kagaku no Railgun: Misaka-san wa Ima Chuumoku no Mato Desu kara</name></anime>
  <anime anidbid="9484" tvdbid="114921" defaulttvdbseason="2" tmdbtv="30977" tmdbseason="2"><name>Toaru Kagaku no Railgun S</name></anime>
  <anime anidbid="14441" tvdbid="114921" defaulttvdbseason="3" tmdbtv="30977" tmdbseason="3"><name>Toaru Kagaku no Railgun T</name></anime>
</anime-list>
"#;

/// TMDB seasons of 30977 and their episode counts.
const SIZES: [(u32, u32); 4] = [(0, 12), (1, 24), (2, 24), (3, 25)];

fn media(root: &Path, rel: &str, seed: u32) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i.wrapping_mul(31).wrapping_add(seed.wrapping_mul(7919))) as u8)
        .collect();
    std::fs::write(path, data).unwrap();
}

fn ok(body: String) -> HttpResponse {
    HttpResponse {
        status: 200,
        headers: vec![("ETag".into(), format!("\"{}\"", body.len()))],
        body,
    }
}

struct Tmdb;

impl HttpTransport for Tmdb {
    fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
        if r.url().ends_with("anime-list-master.xml") {
            return Ok(ok(LIST.to_owned()));
        }
        let query = r
            .query
            .iter()
            .find(|(k, _)| k == "query")
            .map_or(String::new(), |(_, v)| v.to_lowercase());
        let path = r.path.as_str();
        if path == "/search/tv" {
            return Ok(ok(
                if query.contains("рейлган") || query.contains("railgun") {
                    r#"{"page":1,"results":[{"id":30977,"name":"Некий Научный Рейлган","original_name":"とある科学の超電磁砲","original_language":"ja","genre_ids":[16],"first_air_date":"2009-10-03"}]}"#.to_owned()
                } else {
                    r#"{"page":1,"results":[]}"#.to_owned()
                },
            ));
        }
        if path == "/tv/30977" {
            let seasons: Vec<String> = SIZES
                .iter()
                .map(|(s, n)| format!(r#"{{"season_number":{s},"episode_count":{n}}}"#))
                .collect();
            return Ok(ok(format!(
                r#"{{"id":30977,"name":"Некий Научный Рейлган","original_name":"とある科学の超電磁砲","original_language":"ja","first_air_date":"2009-10-03","status":"Ended","seasons":[{}]}}"#,
                seasons.join(",")
            )));
        }
        if let Some(s) = path.strip_prefix("/tv/30977/season/")
            && let Ok(s) = s.parse::<u32>()
            && let Some((_, n)) = SIZES.iter().find(|(x, _)| *x == s)
        {
            let eps: Vec<String> = (1..=*n)
                .map(|e| {
                    format!(
                        r#"{{"id":{},"season_number":{s},"episode_number":{e},"name":"S{s}E{e}"}}"#,
                        100_000 + s * 1000 + e
                    )
                })
                .collect();
            return Ok(ok(format!(
                r#"{{"season_number":{s},"episodes":[{}]}}"#,
                eps.join(",")
            )));
        }
        Ok(HttpResponse {
            status: 404,
            headers: vec![],
            body: format!(r#"{{"status_message":"no fixture for {path}"}}"#),
        })
    }
}

struct Library {
    dir: tempfile::TempDir,
    cat: Catalog,
    providers: MetadataProviders,
}

impl Library {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(dir.path().join("media")).unwrap();
        let lists = AnimeLists::new(dir.path().join("cache/anime-mappings")).with_min_entries(1);
        lists.refresh(&Tmdb, 1_800_000_000, true).unwrap();
        let mut config = TmdbConfig::default();
        config.retry.max_retries = 0;
        let providers = MetadataProviders {
            tmdb: Some(Arc::new(TmdbClient::new(
                config,
                Keys::none().with_user_key(Some("test-key")),
                Arc::new(Tmdb),
                Arc::new(MemoryCache::default()),
                Arc::new(ManualClock::at_unix(1_800_000_000)),
            ))),
            anilist: None,
            shikimori: None,
            anime_mappings: lists.load().unwrap().map(Arc::new),
            anime_titles: None,
            extra: Default::default(),
            ai: None,
            translator: None,
        };
        let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
        let root = dir.path().join("media");
        cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
            .unwrap();
        Self {
            dir,
            cat,
            providers,
        }
    }

    fn root(&self) -> std::path::PathBuf {
        self.dir.path().join("media")
    }

    fn scan(&self) {
        self.cat
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
    }

    /// The metadata run. The show is anime, as AniList / Shikimori say in
    /// the app (the test has no AniList); that turns the renumbering
    /// (META-015) on.
    fn fetch(&self) {
        Connection::open(self.cat.path())
            .unwrap()
            .execute("UPDATE works SET kind = 'anime' WHERE kind = 'show'", [])
            .unwrap();
        self.cat
            .fetch_metadata(
                &self.providers,
                &MetadataOptions::default(),
                &CancelToken::new(),
                &mut |_, _| {},
            )
            .unwrap();
    }

    /// `(season, distinct episodes, files)` of the show.
    fn seasons(&self) -> Vec<(i64, i64, i64)> {
        let conn = Connection::open(self.cat.path()).unwrap();
        let mut st = conn
            .prepare(
                "SELECT e.season_number, count(DISTINCT e.id), count(DISTINCT m.file_id)
                 FROM matches m JOIN match_episodes me ON me.match_id = m.id
                 JOIN episodes e ON e.id = me.episode_id
                 WHERE m.state <> 'rejected' GROUP BY 1 ORDER BY 1",
            )
            .unwrap();
        st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap()
    }
}

/// `(season the file belongs to, file name)` of the three sequels.
fn files() -> Vec<(u32, String)> {
    let name = |n: &str, e: u32, tag: &str| format!("{SHOW}{n} - S01E{e:02} ({tag}).mp4");
    let mut all = Vec::new();
    all.extend((1..=24).map(|e| (1, name("", e, "Субтитры"))));
    all.extend((1..=24).map(|e| (2, name(" 2", e, "Озвучка AniLibria"))));
    all.extend((1..=25).map(|e| (3, name(" 3", e, "Озвучка AnimeVost"))));
    all
}

const RIGHT: [(i64, i64, i64); 3] = [(1, 24, 24), (2, 24, 24), (3, 25, 25)];

fn flat(lib: &Library) {
    for (i, (_, n)) in files().iter().enumerate() {
        media(&lib.root(), &format!("{SHOW}/{n}"), i as u32);
    }
}

fn sort_into_seasons(lib: &Library) {
    for (s, n) in files() {
        let to = lib.root().join(format!("{SHOW}/season {s}/{n}"));
        std::fs::create_dir_all(to.parent().unwrap()).unwrap();
        std::fs::rename(lib.root().join(format!("{SHOW}/{n}")), to).unwrap();
    }
}

/// The scan alone is right: the sequel number is the season (META-032).
#[test]
fn scan_reads_sequel_numbers_as_seasons() {
    let lib = Library::new();
    flat(&lib);
    lib.scan();
    assert_eq!(lib.seasons(), RIGHT);
}

/// With `season N` folders from the start the layout is right.
#[test]
fn season_folders_from_the_start_are_right() {
    let lib = Library::new();
    for (i, (s, n)) in files().iter().enumerate() {
        media(&lib.root(), &format!("{SHOW}/season {s}/{n}"), i as u32);
    }
    lib.scan();
    lib.fetch();
    assert_eq!(lib.seasons(), RIGHT);
}

#[test]
fn sequels_in_one_folder_keep_their_seasons() {
    let lib = Library::new();
    flat(&lib);
    lib.scan();
    lib.fetch();
    assert_eq!(lib.seasons(), RIGHT);
}

#[test]
fn sorting_into_season_folders_repairs_the_layout() {
    let lib = Library::new();
    flat(&lib);
    lib.scan();
    lib.fetch();
    sort_into_seasons(&lib);
    lib.scan();
    lib.fetch();
    assert_eq!(lib.seasons(), RIGHT);
}

/// What the renumbering did before the fix: the sequels' matches point at
/// season 1 (S03E25 kept its season) and carry no scan season.
fn fold_into_season_one(lib: &Library) {
    let conn = Connection::open(lib.cat.path()).unwrap();
    conn.execute_batch(
        "UPDATE matches SET features_json = NULL;
         UPDATE match_episodes SET episode_id = (
             SELECT s1.id FROM episodes e JOIN episodes s1
                 ON s1.work_id = e.work_id AND s1.season_number = 1
                AND s1.episode_number = e.episode_number AND s1.episode_type = 'regular'
             WHERE e.id = match_episodes.episode_id)
         WHERE EXISTS (
             SELECT 1 FROM episodes e JOIN episodes s1
                 ON s1.work_id = e.work_id AND s1.season_number = 1
                AND s1.episode_number = e.episode_number AND s1.episode_type = 'regular'
             WHERE e.id = match_episodes.episode_id AND e.season_number > 1);",
    )
    .unwrap();
}

/// A library matched wrong before the fix (seasons 2 and 3 folded into
/// season 1 as versions) repairs itself once the files are sorted into
/// `season N` folders: a moved file with an automatic match is planned
/// again and its work renumbered from the new paths.
#[test]
fn a_library_folded_before_the_fix_repairs_itself_when_sorted() {
    let lib = Library::new();
    flat(&lib);
    lib.scan();
    lib.fetch();
    fold_into_season_one(&lib);
    let folded = [(1, 24, 72), (3, 1, 1)];
    assert_eq!(lib.seasons(), folded);
    // Without a move nothing asks the work again.
    lib.scan();
    lib.fetch();
    assert_eq!(lib.seasons(), folded);
    sort_into_seasons(&lib);
    lib.scan();
    lib.fetch();
    assert_eq!(lib.seasons(), RIGHT);
}

/// The scan gave a file season 2 where the renumbering reads season 1 in
/// its name: the file keeps the scan's episode and goes to the review
/// inbox with both seasons as the reason.
#[test]
fn a_season_the_scan_and_the_renumbering_read_differently_goes_to_review() {
    let lib = Library::new();
    flat(&lib);
    lib.scan();
    let conn = Connection::open(lib.cat.path()).unwrap();
    let file = format!("{SHOW}/{SHOW} - S01E05 (Субтитры).mp4");
    // The scan keeps the season it gave the file.
    let scan: Option<i64> = conn
        .query_row(
            "SELECT json_extract(m.features_json, '$.scan_season') FROM matches m
             JOIN files f ON f.id = m.file_id WHERE f.path LIKE '%' || ?1",
            [&file],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(scan, Some(1));
    // As if the scan had read season 2 (a folder plan the name lacks).
    conn.execute(
        "UPDATE matches SET features_json = json_set(features_json, '$.scan_season', 2)
         WHERE file_id = (SELECT id FROM files WHERE path LIKE '%' || ?1)",
        [&file],
    )
    .unwrap();
    lib.fetch();
    let row = |conn: &Connection| -> (String, i64, Option<i64>, Option<i64>) {
        conn.query_row(
            "SELECT m.state, e.season_number,
                    json_extract(m.explanation_json, '$.signals.scan_season'),
                    json_extract(m.explanation_json, '$.signals.name_season')
             FROM matches m JOIN files f ON f.id = m.file_id
             JOIN match_episodes me ON me.match_id = m.id
             JOIN episodes e ON e.id = me.episode_id
             WHERE f.path LIKE '%' || ?1",
            [&file],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .unwrap()
    };
    assert_eq!(row(&conn), ("auto_review".to_owned(), 1, Some(2), Some(1)));
    // The other files were renumbered as usual.
    assert_eq!(lib.seasons(), RIGHT);
    let items = lib.cat.review_items(10).unwrap();
    assert_eq!(items.len(), 1, "{items:?}");
    let signals = items[0].signals.clone().expect("a reason");
    assert_eq!(
        (signals.scan_season, signals.name_season),
        (Some(2), Some(1))
    );
    // Asked again (a move), the work decides the same.
    conn.execute("UPDATE work_metadata SET fetched_at_ms = 0", [])
        .unwrap();
    lib.fetch();
    assert_eq!(row(&conn), ("auto_review".to_owned(), 1, Some(2), Some(1)));
    assert_eq!(lib.cat.review_items(10).unwrap().len(), 1);
}

/// META-037: a library folded before the fix repairs itself after an
/// update, without a move: its automatic decisions were made by an older
/// recognition version, so the next scan plans them again and the metadata
/// run renumbers the work. "Watched" stays; a second pass changes nothing.
#[test]
fn a_library_folded_by_an_older_version_repairs_itself_after_an_update() {
    let lib = Library::new();
    flat(&lib);
    lib.scan();
    lib.fetch();
    fold_into_season_one(&lib);
    let conn = Connection::open(lib.cat.path()).unwrap();
    // Made by the previous version.
    conn.execute("UPDATE parse_results SET parser_version = '0.4.0'", [])
        .unwrap();
    drop(conn);
    let item = lib
        .cat
        .shows()
        .unwrap()
        .first()
        .map(|s| lib.cat.episodes(s.id).unwrap()[0].id)
        .unwrap();
    lib.cat
        .save_progress(item, 0, 1_440_000, 1_000, true)
        .unwrap();

    lib.scan();
    lib.fetch();
    assert_eq!(lib.seasons(), RIGHT);
    let ep1 = lib
        .cat
        .episodes(lib.cat.shows().unwrap()[0].id)
        .unwrap()
        .into_iter()
        .find(|e| e.season == Some(1) && e.episode == Some(1))
        .unwrap();
    assert!(lib.cat.progress(ep1.id).unwrap().is_some_and(|p| p.watched));

    // Idempotent: nothing older is left, the next pass changes nothing.
    lib.scan();
    lib.fetch();
    assert_eq!(lib.seasons(), RIGHT);
}

/// META-038: two files the scan placed in different seasons that point at
/// one episode are not versions of it: the layout self-check sends them to
/// review with the seasons it saw.
#[test]
fn files_of_different_seasons_on_one_episode_go_to_review() {
    let lib = Library::new();
    flat(&lib);
    lib.scan();
    lib.fetch();
    assert_eq!(lib.cat.check_layout().unwrap(), 0, "a right layout");
    let conn = Connection::open(lib.cat.path()).unwrap();
    // A season-2 file lands on S1E5 (what a wrong layout does).
    conn.execute_batch(
        "UPDATE match_episodes SET episode_id = (
             SELECT id FROM episodes WHERE season_number = 1 AND episode_number = 5)
         WHERE match_id = (
             SELECT m.id FROM matches m JOIN match_episodes me ON me.match_id = m.id
             JOIN episodes e ON e.id = me.episode_id
             WHERE e.season_number = 2 AND e.episode_number = 5 LIMIT 1);",
    )
    .unwrap();
    assert_eq!(lib.cat.check_layout().unwrap(), 2);
    let (n, signal): (i64, String) = conn
        .query_row(
            "SELECT count(*), max(json_extract(explanation_json, '$.signals.season_collision'))
             FROM matches WHERE state = 'auto_review'",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(n, 2);
    assert!(signal.contains('1') && signal.contains('2'), "{signal}");
    // Flagged once: the check does not flag them again.
    assert_eq!(lib.cat.check_layout().unwrap(), 0);
}

/// META-038: a file placed on an episode the providers do not list (S3E26
/// of a 25-episode season) while TMDB lists the others goes to review.
#[test]
fn a_file_past_the_providers_episodes_goes_to_review() {
    let lib = Library::new();
    flat(&lib);
    lib.scan();
    lib.fetch();
    assert_eq!(lib.cat.check_layout().unwrap(), 0, "a right layout");
    let conn = Connection::open(lib.cat.path()).unwrap();
    conn.execute_batch(
        "INSERT INTO episodes (work_id, season_number, episode_number, episode_type)
             SELECT work_id, 3, 26, 'regular' FROM episodes WHERE season_number = 3 LIMIT 1;
         UPDATE match_episodes SET episode_id = last_insert_rowid()
         WHERE match_id = (
             SELECT m.id FROM matches m JOIN match_episodes me ON me.match_id = m.id
             JOIN episodes e ON e.id = me.episode_id
             WHERE e.season_number = 3 AND e.episode_number = 25 LIMIT 1);",
    )
    .unwrap();
    assert_eq!(lib.cat.check_layout().unwrap(), 1);
    let signal: String = conn
        .query_row(
            "SELECT json_extract(explanation_json, '$.signals.beyond_provider')
             FROM matches WHERE state = 'auto_review'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(signal, "S3E26");
}
