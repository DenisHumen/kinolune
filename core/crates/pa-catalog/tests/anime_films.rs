// SPDX-License-Identifier: MPL-2.0
//! BUG-087: a Japanese animated film TMDB found gets its anime ids (AniList,
//! MAL, Shikimori) and the Shikimori title, and stays a film (`kind =
//! movie`; the schema keeps `anime_type` for `anime` works); a series of the same name on AniList is not taken
//! for it; an ordinary film is not sent to the anime providers. Synthetic
//! provider responses, no network.

use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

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

/// TMDB, AniList and Shikimori in one fake; counts the AniList requests
/// that name the ordinary film. A service that is down answers 503.
#[derive(Default)]
struct Fake {
    anilist_for_plain_film: AtomicUsize,
    anilist_down: AtomicBool,
    shikimori_down: AtomicBool,
}

impl Fake {
    fn respond(&self, r: &HttpRequest, body: Option<&str>) -> HttpResponse {
        let query = r
            .query
            .iter()
            .find(|(k, _)| k == "query")
            .map_or("", |(_, v)| v.as_str());
        let down = match r.path.as_str() {
            "" | "/" => self.anilist_down.load(Ordering::Relaxed),
            path => path.starts_with("/animes") && self.shikimori_down.load(Ordering::Relaxed),
        };
        if down {
            return HttpResponse {
                status: 503,
                headers: vec![],
                body: String::new(),
            };
        }
        match r.path.as_str() {
            "/search/movie" if query == "Лунный кот" => ok(r#"{"page":1,"results":[
                {"id":9101,"title":"Лунный кот","original_title":"月の猫",
                 "release_date":"2010-07-17","original_language":"ja"}
            ]}"#),
            "/search/movie" if query == "Тихая гавань" => ok(r#"{"page":1,"results":[
                {"id":9201,"title":"Тихая гавань","original_title":"Quiet Harbour",
                 "release_date":"2011-03-04","original_language":"en"}
            ]}"#),
            "/search/movie" | "/search/tv" => ok(r#"{"page":1,"results":[]}"#),
            "/movie/9101" => ok(
                r#"{"id":9101,"title":"Лунный кот","original_title":"月の猫",
                "original_language":"ja","release_date":"2010-07-17","status":"Released",
                "runtime":95,"genres":[{"id":16,"name":"мультфильм"}]}"#,
            ),
            "/movie/9101/translations" => ok(r#"{"id":9101,"translations":[
                {"iso_3166_1":"US","iso_639_1":"en","data":{"title":"Moon Cat"}}
            ]}"#),
            "/movie/9201" => ok(
                r#"{"id":9201,"title":"Тихая гавань","original_title":"Quiet Harbour",
                "original_language":"en","release_date":"2011-03-04","status":"Released",
                "runtime":101,"genres":[{"id":18,"name":"драма"}]}"#,
            ),
            "/movie/9201/translations" => ok(r#"{"id":9201,"translations":[]}"#),
            "/animes/5101" => ok(
                r#"{"id":5101,"name":"Tsuki no Neko","russian":"Лунный кот: Фильм",
                "kind":"movie","status":"released","aired_on":"2010-07-17","myanimelist_id":5101,
                "image":{"original":"/system/animes/original/5101.jpg","preview":"/system/animes/preview/5101.jpg"},
                "rating":"pg","score":"8.15","english":["Moon Cat"],"japanese":[],"synonyms":[]}"#,
            ),
            "" | "/"
                if body
                    .is_some_and(|b| b.contains("Quiet Harbour") || b.contains("Тихая гавань")) =>
            {
                self.anilist_for_plain_film.fetch_add(1, Ordering::Relaxed);
                ok(r#"{"data":{"Page":{"media":[]}}}"#)
            }
            // The franchise's TV series comes first in AniList's answer; the
            // film is the second entry.
            "" | "/" if body.is_some_and(|b| b.contains("Moon Cat") || b.contains("月の猫")) => {
                ok(r#"{"data":{"Page":{"media":[
                {"id":7100,"idMal":5100,"format":"TV","status":"FINISHED","episodes":12,"duration":24,
                 "title":{"romaji":"Tsuki no Neko","english":"Moon Cat","native":"月の猫"},
                 "synonyms":[],"startDate":{"year":2010,"month":1,"day":8},"coverImage":{"large":null}},
                {"id":7101,"idMal":5101,"averageScore":79,"format":"MOVIE","status":"FINISHED","episodes":1,"duration":95,
                 "title":{"romaji":"Tsuki no Neko Movie","english":"Moon Cat: The Movie","native":"月の猫 劇場版"},
                 "synonyms":["Moon Cat"],"startDate":{"year":2010,"month":7,"day":17},"coverImage":{"large":null}}
            ]}}}"#)
            }
            "" | "/" => ok(r#"{"data":{"Page":{"media":[]}}}"#),
            other => HttpResponse {
                status: 404,
                headers: vec![],
                body: format!(r#"{{"status_message":"no fixture for {other}"}}"#),
            },
        }
    }
}

struct Transport(Arc<Fake>);

impl HttpTransport for Transport {
    fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
        Ok(self.0.respond(r, None))
    }

    fn post_json(&self, r: &HttpRequest, body: &str) -> Result<HttpResponse, TransportError> {
        Ok(self.0.respond(r, Some(body)))
    }
}

fn providers(fake: &Arc<Fake>) -> MetadataProviders {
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
        anilist: Some(Arc::new(AniListClient::new(
            anilist_config,
            transport.clone(),
            cache.clone(),
            clock.clone(),
        ))),
        shikimori: Some(Arc::new(ShikimoriClient::new(
            shiki_config,
            transport,
            cache,
            clock,
        ))),
        anime_mappings: None,
        anime_titles: None,
        extra: Default::default(),
        ai: None,
        translator: None,
    }
}

fn ids(conn: &Connection, tmdb: u64) -> Vec<(String, String)> {
    let mut stmt = conn
        .prepare(
            "SELECT e.provider, e.ext_id FROM external_ids e
             WHERE e.work_id = (SELECT work_id FROM external_ids
                                WHERE provider = 'tmdb' AND ext_kind = 'movie' AND ext_id = ?1)
               AND e.provider IN ('anilist', 'mal', 'shikimori')
             ORDER BY 1",
        )
        .unwrap();
    stmt.query_map([tmdb.to_string()], |r| Ok((r.get(0)?, r.get(1)?)))
        .unwrap()
        .map(Result::unwrap)
        .collect()
}

fn work(conn: &Connection, tmdb: u64) -> (String, Option<String>) {
    conn.query_row(
        "SELECT w.kind, w.anime_type FROM works w JOIN external_ids e ON e.work_id = w.id
         WHERE e.provider = 'tmdb' AND e.ext_kind = 'movie' AND e.ext_id = ?1",
        [tmdb.to_string()],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )
    .unwrap()
}

fn moon_cat_ratings(cat: &Catalog) -> Vec<(String, f64, Option<i64>)> {
    let film = cat
        .movies()
        .unwrap()
        .into_iter()
        .find(|m| m.title.starts_with("Лунный кот"))
        .unwrap();
    cat.details(film.id)
        .unwrap()
        .ratings
        .into_iter()
        .map(|r| (r.provider, r.value, r.votes))
        .collect()
}

#[test]
fn a_japanese_animated_film_gets_anime_ids_and_stays_a_film() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, "Фильмы/Лунный кот (2010)/Лунный кот (2010).mkv", 1);
    media(
        &root,
        "Фильмы/Тихая гавань (2011)/Тихая гавань (2011).mkv",
        2,
    );
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let fake = Arc::new(Fake::default());
    let report = cat
        .fetch_metadata(
            &providers(&fake),
            &MetadataOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    assert_eq!(report.matched, 2, "{report:?}");

    let conn = Connection::open(dir.path().join("library.db")).unwrap();
    assert_eq!(
        work(&conn, 9101),
        ("movie".to_owned(), None),
        "an anime film stays a film"
    );
    assert_eq!(
        ids(&conn, 9101),
        [
            ("anilist".to_owned(), "7101".to_owned()),
            ("mal".to_owned(), "5101".to_owned()),
            ("shikimori".to_owned(), "5101".to_owned()),
        ],
        "the film's AniList entry, not the series of the same name"
    );
    let shiki_title: String = conn
        .query_row(
            "SELECT t.text FROM titles t JOIN external_ids e ON e.work_id = t.work_id
             WHERE e.provider = 'tmdb' AND e.ext_id = '9101' AND t.source = 'shikimori'
             ORDER BY t.kind = 'main' DESC LIMIT 1",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(shiki_title, "Лунный кот: Фильм");
    // TV-019: the averages of the anime services, on one 0–10 scale.
    let ratings = moon_cat_ratings(&cat);
    assert_eq!(
        ratings,
        [
            ("anilist".to_owned(), 7.9, None),
            ("shikimori".to_owned(), 8.15, None)
        ]
    );
    assert_eq!(cat.movies().unwrap().len(), 2, "both are in Films");

    assert_eq!(work(&conn, 9201), ("movie".to_owned(), None));
    assert!(
        ids(&conn, 9201).is_empty(),
        "an ordinary film has no anime ids"
    );
    assert_eq!(
        fake.anilist_for_plain_film.load(Ordering::Relaxed),
        0,
        "an ordinary film is not looked up on AniList"
    );
}

#[test]
fn an_outage_keeps_the_ratings_of_the_anime_services() {
    // TV-019: a refresh writes the work before the anime services answer;
    // without their answer the ratings of the last run stay.
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, "Фильмы/Лунный кот (2010)/Лунный кот (2010).mkv", 1);
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let fake = Arc::new(Fake::default());
    // Each run has an empty cache of answers.
    let refresh = || {
        cat.reset_metadata(true).unwrap();
        cat.fetch_metadata(
            &providers(&fake),
            &MetadataOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap()
    };
    refresh();
    let known = [
        ("anilist".to_owned(), 7.9, None),
        ("shikimori".to_owned(), 8.15, None),
    ];
    assert_eq!(moon_cat_ratings(&cat), known);

    for service in [&fake.anilist_down, &fake.shikimori_down] {
        service.store(true, Ordering::Relaxed);
        let report = refresh();
        assert_eq!(report.matched, 1, "TMDB answered: {report:?}");
        assert_eq!(moon_cat_ratings(&cat), known);
        service.store(false, Ordering::Relaxed);
    }
}
