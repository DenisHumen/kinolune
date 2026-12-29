// SPDX-License-Identifier: MPL-2.0
//! BUG-086: Russian fan releases of anime specials, OVA and franchise films
//! name their files by the Russian titles of Shikimori, which TMDB lacks.
//! The seven files of the owner's library (`docs/qa/bug-086-ru-anime-
//! specials-recognition.md`) are recognised automatically: specials and OVA
//! as season 0 of their series, films as films, the anthology filed as
//! `S01E01…E03` as one film (ADR-0227: the found record decides the kind).
//!
//! Provider answers are synthetic copies of the real ones (Shikimori ids,
//! the Anime-Lists entries of TMDB 30977/30980, TMDB ids where the analysis
//! has them); no network.

use std::path::Path;
use std::sync::Arc;

use pa_catalog::pa_anime_mappings::MappingIndex;
use pa_catalog::pa_anime_mappings::{anime_lists, offline_db::OfflineEntry};
use pa_catalog::pa_metadata::cache::MemoryCache;
use pa_catalog::pa_metadata::clock::ManualClock;
use pa_catalog::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_catalog::pa_metadata::key::Keys;
use pa_catalog::pa_metadata::shikimori::{ShikimoriClient, ShikimoriConfig};
use pa_catalog::pa_metadata::tmdb::{TmdbClient, TmdbConfig};
use pa_catalog::{AnimeTitles, Catalog, MetadataOptions, MetadataProviders};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;

/// Shikimori entries: `(id = MAL id, kind, Russian title, parent)`. The
/// parent is the entry `/related` names as the parent story.
const SHIKIMORI: &[(u64, &str, &str, Option<u64>)] = &[
    (4654, "tv", "Индекс волшебства", None),
    (
        11743,
        "movie",
        "Индекс волшебства: Чудо Эндимиона",
        Some(4654),
    ),
    (
        20035,
        "special",
        "Индекс волшебства: Чудо Эндимиона — Спецвыпуск",
        Some(11743),
    ),
    (
        37623,
        "movie",
        "Скромные герои: Краб, яйцо и человек-невидимка",
        None,
    ),
    (6213, "tv", "Некий научный Рейлган", None),
    (
        9063,
        "ova",
        "Некий научный Рейлган: Быть фотомоделью под жарким солнцем не так уж и легко, правда?",
        Some(6213),
    ),
    (
        9047,
        "ova",
        "Некий научный Рейлган: С этого момента Мисака-сан является центром внимания",
        Some(6213),
    ),
    (
        22759,
        "ova",
        "Некий научный Рейлган S: Все важнейшие открытия делаются во время купания",
        Some(6213),
    ),
    (38481, "tv", "Некий научный Рейлган T", Some(6213)),
    (
        43483,
        "special",
        "Некий научный Рейлган T: Спецвыпуски",
        Some(38481),
    ),
];

/// The offline id database: `(anidb, mal, type)`.
const OFFLINE: &[(u32, u32, &str)] = &[
    (5975, 4654, "TV"),
    (8694, 11743, "MOVIE"),
    (13992, 37623, "MOVIE"),
    (6460, 6213, "TV"),
    (10579, 9063, "OVA"),
    (7975, 9047, "OVA"),
    (10453, 22759, "OVA"),
    (14441, 38481, "TV"),
];

/// The Anime-Lists entries (upstream `anime-list-master.xml`).
const LIST: &str = r#"<anime-list>
  <anime anidbid="5975" tvdbid="83322" defaulttvdbseason="1" tmdbtv="30980" tmdbseason="1"><name>Toaru Majutsu no Index</name></anime>
  <anime anidbid="8694" tvdbid="83322" defaulttvdbseason="0" tmdbtv="30980" tmdbseason="0" tmdboffset="4" imdbid="tt3163844"><name>Toaru Majutsu no Index Movie</name></anime>
  <anime anidbid="13992" tvdbid="movie" tmdbid="514710" imdbid="tt8223844"><name>Chiisana Eiyuu</name></anime>
  <anime anidbid="6460" tvdbid="114921" defaulttvdbseason="1" tmdbtv="30977" tmdbseason="1"><name>Toaru Kagaku no Railgun</name></anime>
  <anime anidbid="7975" tvdbid="114921" defaulttvdbseason="0" tmdbtv="30977" tmdbseason="0"><name>Railgun OVA</name></anime>
  <anime anidbid="10579" tvdbid="114921" defaulttvdbseason="0" tmdbtv="30977" tmdbseason="0" tmdboffset="2"><name>Railgun OVA 2</name></anime>
  <anime anidbid="10453" tvdbid="114921" defaulttvdbseason="0" tmdbtv="30977" tmdbseason="0" tmdboffset="5"><name>Railgun S OVA</name></anime>
  <anime anidbid="14441" tvdbid="114921" defaulttvdbseason="3" tmdbtv="30977" tmdbseason="3"><name>Toaru Kagaku no Railgun T</name></anime>
</anime-list>"#;

/// A TMDB series: `(id, Russian name, original, seasons as (number,
/// episodes))`.
type Series = (u64, &'static str, &'static str, &'static [(u32, u32)]);

const SERIES: &[Series] = &[
    (
        30977,
        "Некий Научный Рейлган",
        "とある科学の超電磁砲",
        &[(0, 12), (1, 24), (2, 24), (3, 25)],
    ),
    (
        30980,
        "Toaru Majutsu no Index",
        "とある魔術の禁書目録",
        &[(0, 8), (1, 24)],
    ),
];

/// TMDB films: `(id, title, original, year, IMDb id)`.
const FILMS: &[(u64, &str, &str, u32, &str)] = &[
    (
        211_067,
        "Toaru Majutsu no Index: Endymion no Kiseki",
        "劇場版 とある魔術の禁書目録 エンデュミオンの奇蹟",
        2013,
        "tt3163844",
    ),
    (
        514_710,
        "Modest Heroes",
        "ちいさな英雄 カニとタマゴと透明人間",
        2018,
        "tt8223844",
    ),
];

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
        headers: vec![],
        body,
    }
}

fn not_found(path: &str) -> HttpResponse {
    HttpResponse {
        status: 404,
        headers: vec![],
        body: format!(r#"{{"status_message":"no fixture for {path}"}}"#),
    }
}

fn shiki_json(id: u64, kind: &str, russian: &str) -> String {
    format!(
        r#"{{"id":{id},"name":"Romaji {id}","russian":"{russian}","kind":"{kind}","status":"released","episodes":1}}"#
    )
}

struct Fake;

impl Fake {
    fn shikimori(path: &str, search: Option<&str>) -> Option<HttpResponse> {
        if path == "/animes" {
            // Shikimori's search is fuzzy: every entry that shares a word
            // with the query, the closest first is not needed here.
            let q = search.unwrap_or("").to_lowercase();
            let words: Vec<&str> = q.split_whitespace().filter(|w| w.len() > 4).collect();
            let hits: Vec<String> = SHIKIMORI
                .iter()
                .filter(|(_, _, ru, _)| {
                    let ru = ru.to_lowercase();
                    words.iter().any(|w| ru.contains(w))
                })
                .map(|(id, kind, ru, _)| shiki_json(*id, kind, ru))
                .collect();
            return Some(ok(format!("[{}]", hits.join(","))));
        }
        let rest = path.strip_prefix("/animes/")?;
        if let Some(id) = rest.strip_suffix("/related") {
            let id: u64 = id.parse().ok()?;
            let (_, _, _, parent) = SHIKIMORI.iter().find(|e| e.0 == id)?;
            let related: Vec<String> = parent
                .iter()
                .filter_map(|p| SHIKIMORI.iter().find(|e| e.0 == *p))
                .map(|(id, kind, ru, _)| {
                    format!(
                        r#"{{"relation":"Parent story","relation_russian":"Материнская история","anime":{},"manga":null}}"#,
                        shiki_json(*id, kind, ru)
                    )
                })
                .collect();
            return Some(ok(format!("[{}]", related.join(","))));
        }
        None
    }

    fn tmdb(path: &str, query: &str, external: Option<&str>) -> HttpResponse {
        let q = query.to_lowercase();
        match path {
            "/search/tv" if q == "некий научный рейлган" => ok(
                r#"{"page":1,"results":[{"id":30977,"name":"Некий Научный Рейлган","original_name":"とある科学の超電磁砲","original_language":"ja","genre_ids":[16],"first_air_date":"2009-10-03"}]}"#
                    .to_owned(),
            ),
            "/search/tv" | "/search/movie" | "/search/multi" => {
                ok(r#"{"page":1,"results":[]}"#.to_owned())
            }
            _ => {
                if let Some(imdb) = path.strip_prefix("/find/") {
                    let _ = external;
                    let films: Vec<String> = FILMS
                        .iter()
                        .filter(|f| f.4 == imdb)
                        .map(|(id, t, o, y, _)| {
                            format!(
                                r#"{{"id":{id},"title":"{t}","original_title":"{o}","release_date":"{y}-01-01","original_language":"ja"}}"#
                            )
                        })
                        .collect();
                    return ok(format!(
                        r#"{{"movie_results":[{}],"tv_results":[]}}"#,
                        films.join(",")
                    ));
                }
                for (id, title, original, year, imdb) in FILMS {
                    if path == format!("/movie/{id}") {
                        return ok(format!(
                            r#"{{"id":{id},"title":"{title}","original_title":"{original}","original_language":"ja","release_date":"{year}-08-24","status":"Released","runtime":90,"imdb_id":"{imdb}","genres":[{{"id":16,"name":"мультфильм"}}]}}"#
                        ));
                    }
                    if path == format!("/movie/{id}/translations") {
                        return ok(format!(r#"{{"id":{id},"translations":[]}}"#));
                    }
                }
                for (id, name, original, seasons) in SERIES {
                    if path == format!("/tv/{id}") {
                        let s: Vec<String> = seasons
                            .iter()
                            .map(|(s, n)| {
                                format!(r#"{{"season_number":{s},"episode_count":{n}}}"#)
                            })
                            .collect();
                        return ok(format!(
                            r#"{{"id":{id},"name":"{name}","original_name":"{original}","original_language":"ja","first_air_date":"2009-10-03","status":"Ended","genres":[{{"id":16,"name":"мультфильм"}}],"seasons":[{}]}}"#,
                            s.join(",")
                        ));
                    }
                    if path == format!("/tv/{id}/translations") {
                        return ok(format!(r#"{{"id":{id},"translations":[]}}"#));
                    }
                    if let Some(n) = path.strip_prefix(&format!("/tv/{id}/season/"))
                        && let Ok(n) = n.parse::<u32>()
                        && let Some((_, count)) = seasons.iter().find(|(s, _)| *s == n)
                    {
                        let eps: Vec<String> = (1..=*count)
                            .map(|e| {
                                format!(
                                    r#"{{"id":{},"season_number":{n},"episode_number":{e},"name":"S{n}E{e}"}}"#,
                                    id * 10_000 + u64::from(n) * 100 + u64::from(e)
                                )
                            })
                            .collect();
                        return ok(format!(
                            r#"{{"season_number":{n},"episodes":[{}]}}"#,
                            eps.join(",")
                        ));
                    }
                }
                not_found(path)
            }
        }
    }
}

impl HttpTransport for Fake {
    fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
        let get = |k: &str| {
            r.query
                .iter()
                .find(|(key, _)| key == k)
                .map(|(_, v)| v.as_str())
        };
        if r.url().contains("shikimori") {
            return Ok(
                Fake::shikimori(&r.path, get("search")).unwrap_or_else(|| not_found(&r.path))
            );
        }
        Ok(Fake::tmdb(
            &r.path,
            get("query").unwrap_or(""),
            get("external_source"),
        ))
    }

    fn post_json(&self, r: &HttpRequest, _body: &str) -> Result<HttpResponse, TransportError> {
        Ok(not_found(&r.path))
    }
}

/// The offline database entries; an OVA has its one episode.
fn offline() -> Vec<OfflineEntry> {
    OFFLINE
        .iter()
        .map(|(anidb, mal, kind)| {
            let episodes = match *kind {
                "TV" => 24,
                "MOVIE" if *mal == 37623 => 3,
                _ => 1,
            };
            serde_json::from_value(serde_json::json!({
                "anidb": anidb, "mal": mal, "title": format!("Entry {mal}"),
                "type": kind, "episodes": episodes,
            }))
            .unwrap()
        })
        .collect()
}

/// The list a device downloads, alone: no MAL ids in it. The metadata run
/// joins it with anime-offline-database (BUG-414).
fn mappings(list: &str) -> MappingIndex {
    let mut index = MappingIndex::new();
    index.add_anime_lists(anime_lists::parse(list).unwrap());
    index
}

fn providers() -> MetadataProviders {
    providers_with(LIST)
}

fn providers_with(list: &str) -> MetadataProviders {
    let transport: Arc<dyn HttpTransport> = Arc::new(Fake);
    let cache = Arc::new(MemoryCache::default());
    let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
    let mut tmdb_config = TmdbConfig {
        language: "ru-RU".to_owned(),
        ..Default::default()
    };
    tmdb_config.retry.max_retries = 0;
    let mut shiki_config = ShikimoriConfig::default();
    shiki_config.retry.max_retries = 0;
    MetadataProviders {
        tmdb: Some(Arc::new(TmdbClient::new(
            tmdb_config,
            Keys::none().with_user_key(Some("test-key")),
            transport.clone(),
            cache.clone(),
            clock.clone(),
        ))),
        anilist: None,
        shikimori: Some(Arc::new(ShikimoriClient::new(
            shiki_config,
            transport,
            cache,
            clock,
        ))),
        anime_mappings: Some(Arc::new(mappings(list))),
        anime_titles: Some(Arc::new(AnimeTitles::new(offline()))),
        extra: Default::default(),
        ai: None,
        translator: None,
    }
}

/// What a file became: `(work kind, TMDB kind:id, season, episode, state)`.
type Got = (String, Option<String>, Option<i64>, Option<i64>, String);

fn recognise(files: &[&str]) -> Vec<(String, Got)> {
    recognise_with(files, &providers())
}

fn recognise_with(files: &[&str], providers: &MetadataProviders) -> Vec<(String, Got)> {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for (i, f) in files.iter().enumerate() {
        media(&root, f, i as u32);
    }
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Аниме", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    cat.fetch_metadata(
        providers,
        &MetadataOptions::default(),
        &CancelToken::new(),
        &mut |_, _| {},
    )
    .unwrap();
    let conn = Connection::open(dir.path().join("library.db")).unwrap();
    let mut st = conn
        .prepare(
            "SELECT f.path, w.kind,
                    (SELECT x.ext_kind || ':' || x.ext_id FROM external_ids x
                     WHERE x.work_id = w.id AND x.provider = 'tmdb'),
                    e.season_number, e.episode_number, m.state
             FROM files f JOIN matches m ON m.file_id = f.id
             JOIN works w ON w.id = m.work_id
             LEFT JOIN match_episodes me ON me.match_id = m.id
             LEFT JOIN episodes e ON e.id = me.episode_id
             WHERE m.state <> 'rejected' ORDER BY f.path",
        )
        .unwrap();
    let rows = st
        .query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                (r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?),
            ))
        })
        .unwrap()
        .collect::<Result<Vec<_>, _>>()
        .unwrap();
    rows.into_iter()
        .map(|(p, g)| (p.rsplit('/').next().unwrap_or(&p).to_owned(), g))
        .collect()
}

fn one(files: &[&str]) -> Vec<Got> {
    let got = recognise(files);
    eprintln!("{got:#?}");
    got.into_iter().map(|(_, g)| g).collect()
}

fn auto(state: &str) -> bool {
    state == "auto" || state == "auto_review"
}

#[test]
fn franchise_film_is_a_film() {
    let got = one(&["Индекс Волшебства Чудо Эндимиона (Озвучка Animedia).mp4"]);
    assert_eq!(got.len(), 1);
    let (kind, tmdb, _, _, state) = &got[0];
    assert_eq!(kind, "movie");
    assert_eq!(tmdb.as_deref(), Some("movie:211067"));
    assert_eq!(state, "auto");
}

#[test]
fn ova_without_number_is_season_0_of_its_series() {
    for (file, episode) in [
        (
            "Некий научный Рейлган Быть фотомоделью под жарким солнцем не так уж и легко, правда (Озвучка AniDUB).mp4",
            3,
        ),
        (
            "Некий научный Рейлган С этого момента Мисака-сан является центром внимания (Озвучка AniDUB).mp4",
            1,
        ),
    ] {
        let got = one(&[file]);
        assert_eq!(got.len(), 1, "{file}");
        let (_, tmdb, season, ep, state) = &got[0];
        assert_eq!(tmdb.as_deref(), Some("tv:30977"), "{file}");
        assert_eq!((*season, *ep), (Some(0), Some(episode)), "{file}");
        assert_eq!(state, "auto", "{file}");
    }
}

#[test]
fn ova_with_another_part_tag_goes_to_season_0_for_review() {
    let got = one(&[
        "Некий научный Рейлган 2 Все важнейшие открытия делаются во время купания (Озвучка AniDUB).mp4",
    ]);
    assert_eq!(got.len(), 1);
    let (_, tmdb, season, ep, state) = &got[0];
    assert_eq!(tmdb.as_deref(), Some("tv:30977"));
    assert_eq!((*season, *ep), (Some(0), Some(6)));
    assert!(auto(state), "{state}");
}

#[test]
fn specials_folder_of_a_part_is_season_0_of_the_series() {
    let got = one(&[
        "Некий научный Рейлган/Некий научный Рейлган T Спецвыпуски/Некий научный Рейлган T Спецвыпуски - S01E01 (Озвучка ХЗ Лол).mp4",
        "Некий научный Рейлган/Некий научный Рейлган T Спецвыпуски/Некий научный Рейлган T Спецвыпуски - S01E02 (Озвучка ХЗ Лол).mp4",
    ]);
    assert_eq!(got.len(), 2);
    for (_, tmdb, season, _, state) in &got {
        assert_eq!(tmdb.as_deref(), Some("tv:30977"));
        assert_eq!(*season, Some(0));
        assert!(auto(state), "{state}");
    }
}

#[test]
fn special_without_mapping_is_season_0_of_the_parent_series() {
    let got = one(&["Индекс Волшебства Чудо Эндимиона - Спешл (Озвучка Animedia).mp4"]);
    assert_eq!(got.len(), 1);
    // Which of the series' specials it is, nothing says: the series is
    // found and the episode left for the user to confirm.
    let (kind, tmdb, _, _, state) = &got[0];
    assert_eq!(kind, "show");
    assert_eq!(tmdb.as_deref(), Some("tv:30980"));
    assert_eq!(state, "auto_review");
}

/// BUG-414: the list says two things of the special: the number is a guess,
/// for one voice-over of it and for several.
#[test]
fn a_special_the_list_contradicts_itself_on_is_a_question_in_every_voice_over() {
    let plain = r#"tmdbtv="30977" tmdbseason="0"><name>Railgun OVA</name>"#;
    assert!(LIST.contains(plain));
    let list = LIST.replace(
        plain,
        &format!(
            r#"{plain}<mapping-list><mapping anidbseason="1" tvdbseason="0">;1-4;</mapping></mapping-list>"#
        ),
    );
    let name = "Некий научный Рейлган С этого момента Мисака-сан является центром внимания";
    let files = [
        format!("{name} (Озвучка AniDUB).mp4"),
        format!("{name} (Субтитры).mp4"),
    ];
    let files: Vec<&str> = files.iter().map(String::as_str).collect();
    for n in 1..=2 {
        let got = recognise_with(&files[..n], &providers_with(&list));
        assert_eq!(got.len(), n);
        for (file, (_, tmdb, _, _, state)) in &got {
            assert_eq!(tmdb.as_deref(), Some("tv:30977"), "{file}");
            assert_eq!(state, "auto_review", "{n} files, {file}: {got:?}");
        }
        // Without the contradiction the number is sure, for both too.
        for (file, (_, _, season, episode, state)) in recognise(&files[..n]) {
            assert_eq!((season, episode), (Some(0), Some(1)), "{file}");
            assert_eq!(state, "auto", "{file}");
        }
    }
}

/// BUG-414: a special whose place in the series is a guess waits under its
/// own name, with the series offered; it neither joins the series as if
/// sure nor becomes the user's own clip.
#[test]
fn an_unsure_special_does_not_mix_with_its_series() {
    let ova = "Некий научный Рейлган 2 Все важнейшие открытия делаются во время купания (Озвучка AniDUB).mp4";
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for (i, f) in [
        ova,
        "Некий научный Рейлган/Некий научный Рейлган - S01E01.mp4",
        "Некий научный Рейлган/Некий научный Рейлган - S01E02.mp4",
    ]
    .into_iter()
    .enumerate()
    {
        media(&root, f, i as u32);
    }
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Аниме", root.to_str().unwrap(), None)
        .unwrap();
    // The second run asks again only what waits; before the third the special
    // has the wrong film an older version took it for.
    for run in 0..3 {
        if run == 2 {
            Connection::open(cat.path())
                .unwrap()
                .execute_batch(
                    "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id)
                         SELECT id, 'tmdb', 'movie', '514710' FROM works WHERE kind = 'movie';
                     UPDATE work_metadata SET outcome = 'matched';
                     UPDATE matches SET decided_by = 'scorer', model_version = 'scorer_v9',
                                        state = 'auto', features_json = NULL;",
                )
                .unwrap();
        }
        cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
        cat.fetch_metadata(
            &providers(),
            &MetadataOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
        let conn = Connection::open(cat.path()).unwrap();
        let rows: Vec<(String, String, String, Option<i64>)> = conn
            .prepare(
                "SELECT f.path, w.kind, m.state, e.season_number
                 FROM files f JOIN matches m ON m.file_id = f.id AND m.state <> 'rejected'
                 JOIN works w ON w.id = m.work_id
                 LEFT JOIN match_episodes me ON me.match_id = m.id
                 LEFT JOIN episodes e ON e.id = me.episode_id ORDER BY f.path",
            )
            .unwrap()
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        assert_eq!(rows.len(), 3, "{rows:?}");
        for (path, kind, state, season) in &rows {
            if path.ends_with(ova) {
                assert_eq!((kind.as_str(), *season), ("movie", None), "{rows:?}");
            } else {
                assert_eq!((state.as_str(), *season), ("auto", Some(1)), "{rows:?}");
            }
        }
    }
    let film: i64 = Connection::open(cat.path())
        .unwrap()
        .query_row(
            "SELECT count(*) FROM external_ids WHERE ext_kind = 'movie'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(film, 0, "the wrong card is gone");
    let waiting = cat.review_items(20).unwrap();
    assert_eq!(waiting.len(), 1, "{waiting:?}");
    assert!(waiting[0].sample_path.ends_with(ova));
    let offered = &waiting[0].candidates;
    assert_eq!(offered.len(), 1, "{offered:?}");
    assert_eq!(
        (offered[0].ext_kind.as_str(), offered[0].ext_id.as_str()),
        ("tv", "30977")
    );
}

#[test]
fn anthology_filed_as_episodes_is_one_film() {
    let dir = "Скромные герои Краб, яйцо и человек-невидимка";
    let files: Vec<String> = (1..=3)
        .map(|e| format!("{dir}/{dir} - S01E0{e} (Озвучка Anything Group).mp4"))
        .collect();
    let files: Vec<&str> = files.iter().map(String::as_str).collect();
    let got = one(&files);
    assert_eq!(got.len(), 3);
    for (kind, tmdb, _, _, state) in &got {
        assert_eq!(kind, "movie");
        assert_eq!(tmdb.as_deref(), Some("movie:514710"));
        assert_eq!(state, "auto");
    }
}

#[test]
fn series_tmdb_does_not_know_in_russian() {
    let got = one(&["Индекс Волшебства/Индекс Волшебства - 01 (Озвучка Студия).mp4"]);
    assert_eq!(got.len(), 1);
    let (_, tmdb, season, ep, state) = &got[0];
    assert_eq!(tmdb.as_deref(), Some("tv:30980"));
    assert_eq!((*season, *ep), (Some(1), Some(1)));
    assert_eq!(state, "auto");
}
