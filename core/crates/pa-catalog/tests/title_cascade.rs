// SPDX-License-Identifier: MPL-2.0
//! META-041: a Russian title no database knows as written. The specials
//! folder `Тестовый научный Рельсотрон T Спецвыпуски` is searched as the
//! series without service words; TMDB knows the series only in English,
//! Shikimori knows the Russian title, AniList (by the MAL id) the English
//! one, and TMDB finds the series by it: two databases agree, the match is
//! `auto`. Without Shikimori and AniList, or without network, the work
//! stays unfound as before. Recorded-style provider answers, no network.

use std::path::Path;
use std::sync::{Arc, Mutex};

use pa_catalog::pa_metadata::anilist::{AniListClient, AniListConfig};
use pa_catalog::pa_metadata::cache::MemoryCache;
use pa_catalog::pa_metadata::clock::ManualClock;
use pa_catalog::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_catalog::pa_metadata::key::Keys;
use pa_catalog::pa_metadata::shikimori::{ShikimoriClient, ShikimoriConfig};
use pa_catalog::pa_metadata::tmdb::{TmdbClient, TmdbConfig};
use pa_catalog::{Catalog, MetadataOptions, MetadataProviders};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..120_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

fn ok(body: &str) -> HttpResponse {
    HttpResponse {
        status: 200,
        headers: vec![],
        body: body.to_owned(),
    }
}

fn not_found(path: &str) -> HttpResponse {
    HttpResponse {
        status: 404,
        headers: vec![],
        body: format!(r#"{{"status_message":"no fixture for {path}"}}"#),
    }
}

/// TMDB, Shikimori and AniList answers; every request is logged.
#[derive(Default)]
struct Fake {
    offline: bool,
    log: Mutex<Vec<String>>,
}

impl Fake {
    fn respond(&self, r: &HttpRequest, body: Option<&str>) -> Result<HttpResponse, TransportError> {
        let param = |name: &str| {
            r.query
                .iter()
                .find(|(k, _)| k == name)
                .map_or("", |(_, v)| v.as_str())
                .to_owned()
        };
        let query = param("query");
        let search = param("search");
        self.log.lock().unwrap().push(format!(
            "{} {}{}",
            r.path,
            if query.is_empty() { &search } else { &query },
            body.unwrap_or_default()
        ));
        if self.offline {
            return Err(TransportError("offline".to_owned()));
        }
        Ok(match r.path.as_str() {
            // TMDB knows the series by its English name only.
            "/search/tv" if query == "A Certain Test Railgun" => ok(r#"{"page":1,"results":[
                {"id":777,"name":"A Certain Test Railgun","original_name":"とある試験の超電磁砲",
                 "first_air_date":"2009-10-03","original_language":"ja","genre_ids":[16]}
            ]}"#),
            "/search/tv" | "/search/movie" => ok(r#"{"page":1,"results":[]}"#),
            "/tv/777" => ok(r#"{"id":777,"name":"A Certain Test Railgun",
                "original_name":"とある試験の超電磁砲","original_language":"ja",
                "first_air_date":"2009-10-03","status":"Ended","number_of_seasons":1,
                "genres":[{"id":16,"name":"Animation"}],
                "seasons":[{"season_number":0,"episode_count":2},{"season_number":1,"episode_count":24}]}"#),
            "/tv/777/translations" => ok(r#"{"id":777,"translations":[
                {"iso_3166_1":"US","iso_639_1":"en","data":{"name":"A Certain Test Railgun"}}
            ]}"#),
            // Shikimori knows the Russian title.
            "/animes" if search == "Тестовый научный Рельсотрон" => {
                ok(r#"[
                {"id":900,"name":"Toaru Test no Railgun","russian":"Тестовый научный Рельсотрон",
                 "kind":"tv","aired_on":"2009-10-03"},
                {"id":901,"name":"Toaru Test no Railgun S","russian":"Тестовый научный Рельсотрон 2",
                 "kind":"tv","aired_on":"2013-04-12"}
            ]"#)
            }
            "/animes" => ok("[]"),
            // AniList by the MAL id gives the English title.
            "" | "/" if body.is_some_and(|b| b.contains("idMal") && b.contains("900")) => {
                ok(r#"{"data":{"Media":
                {"id":7900,"idMal":900,"format":"TV","status":"FINISHED","episodes":24,"duration":24,
                 "title":{"romaji":"Toaru Test no Railgun","english":"A Certain Test Railgun",
                          "native":"とある試験の超電磁砲"},
                 "synonyms":[],"startDate":{"year":2009,"month":10,"day":3},"coverImage":{"large":null}}
                }}"#)
            }
            "" | "/" => ok(r#"{"data":{"Page":{"media":[]}}}"#),
            other => not_found(other),
        })
    }
}

struct Transport(Arc<Fake>);

impl HttpTransport for Transport {
    fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
        self.0.respond(r, None)
    }

    fn post_json(&self, r: &HttpRequest, body: &str) -> Result<HttpResponse, TransportError> {
        self.0.respond(r, Some(body))
    }
}

/// TMDB always; Shikimori and AniList when `anime`.
fn providers(fake: &Arc<Fake>, anime: bool) -> MetadataProviders {
    let transport: Arc<dyn HttpTransport> = Arc::new(Transport(fake.clone()));
    let cache = Arc::new(MemoryCache::default());
    let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
    let mut tmdb_config = TmdbConfig {
        language: "ru-RU".to_owned(),
        ..Default::default()
    };
    tmdb_config.retry.max_retries = 0;
    let mut anilist_config = AniListConfig::default();
    anilist_config.retry.max_retries = 0;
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
        anilist: anime.then(|| {
            Arc::new(AniListClient::new(
                anilist_config,
                transport.clone(),
                cache.clone(),
                clock.clone(),
            ))
        }),
        shikimori: anime
            .then(|| Arc::new(ShikimoriClient::new(shiki_config, transport, cache, clock))),
        anime_mappings: None,
        anime_titles: None,
        extra: Default::default(),
        ai: None,
    }
}

const FOLDER: &str = "Аниме/Тестовый научный Рельсотрон T Спецвыпуски";

fn library() -> (tempfile::TempDir, Catalog) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for (i, n) in ["01", "02"].iter().enumerate() {
        media(
            &root,
            &format!(
                "{FOLDER}/Тестовый научный Рельсотрон T Спецвыпуски - {n} (Озвучка AniDUB).mkv"
            ),
            u8::try_from(i).unwrap(),
        );
    }
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    (dir, cat)
}

/// `(state, explanation)` of the matches of the work with TMDB id `tmdb`.
fn matches_of(conn: &Connection, tmdb: u64) -> Vec<(String, String)> {
    let mut stmt = conn
        .prepare(
            "SELECT m.state, ifnull(m.explanation_json, '') FROM matches m
             JOIN external_ids e ON e.work_id = m.work_id
             WHERE e.provider = 'tmdb' AND e.ext_id = ?1
             ORDER BY m.id",
        )
        .unwrap();
    stmt.query_map([tmdb.to_string()], |r| Ok((r.get(0)?, r.get(1)?)))
        .unwrap()
        .map(Result::unwrap)
        .collect()
}

fn tmdb_ids(conn: &Connection) -> i64 {
    conn.query_row(
        "SELECT count(*) FROM external_ids WHERE provider = 'tmdb'",
        [],
        |r| r.get(0),
    )
    .unwrap()
}

fn run(cat: &Catalog, providers: &MetadataProviders) -> pa_catalog::MetadataReport {
    cat.fetch_metadata(
        providers,
        &MetadataOptions::default(),
        &CancelToken::new(),
        &mut |_, _| {},
    )
    .unwrap()
}

#[test]
fn a_russian_specials_folder_is_found_through_two_databases() {
    let (dir, cat) = library();
    let fake = Arc::new(Fake::default());
    let report = run(&cat, &providers(&fake, true));
    assert_eq!(report.matched, 1, "{report:?}");

    let conn = Connection::open(dir.path().join("library.db")).unwrap();
    let matches = matches_of(&conn, 777);
    assert_eq!(matches.len(), 2, "both specials: {matches:?}");
    for (state, explanation) in &matches {
        assert_eq!(state, "auto", "two databases agree: {explanation}");
        let ex: serde_json::Value = serde_json::from_str(explanation).unwrap();
        assert_eq!(ex["tmdb"]["via"], "cascade", "{ex}");
        assert_eq!(
            ex["tmdb"]["agreed"],
            serde_json::json!(["shikimori", "tmdb"])
        );
        assert_eq!(ex["cascade"]["shikimori"]["mal"], 900);
    }
    let log = fake.log.lock().unwrap();
    // The query carried no service words and no dubbing team.
    assert!(
        log.iter()
            .all(|l| !l.contains("Спецвыпуски") && !l.contains("AniDUB")),
        "{log:?}"
    );
    // The transliteration was tried on TMDB before the cascade.
    assert!(
        log.iter()
            .any(|l| l.starts_with("/search/tv Testovyy nauchnyy")),
        "{log:?}"
    );
}

#[test]
fn without_shikimori_and_anilist_the_work_stays_unfound() {
    let (dir, cat) = library();
    let fake = Arc::new(Fake::default());
    let report = run(&cat, &providers(&fake, false));
    assert_eq!(report.matched, 0, "{report:?}");
    let conn = Connection::open(dir.path().join("library.db")).unwrap();
    assert_eq!(tmdb_ids(&conn), 0);
    let log = fake.log.lock().unwrap();
    assert!(log.iter().all(|l| l.starts_with("/search/")), "{log:?}");
}

#[test]
fn offline_nothing_changes() {
    let (dir, cat) = library();
    let fake = Arc::new(Fake {
        offline: true,
        ..Default::default()
    });
    let report = run(&cat, &providers(&fake, true));
    assert_eq!(report.matched, 0, "{report:?}");
    let conn = Connection::open(dir.path().join("library.db")).unwrap();
    assert_eq!(tmdb_ids(&conn), 0);
    // The TMDB search failed first: the cascade did not run (no Shikimori
    // search, no AniList lookup by MAL id; the anime stage's own AniList
    // search is as before).
    let log = fake.log.lock().unwrap();
    assert!(
        log.iter()
            .all(|l| !l.starts_with("/animes") && !l.contains("idMal\":")),
        "{log:?}"
    );
}
