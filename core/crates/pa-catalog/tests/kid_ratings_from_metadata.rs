// SPDX-License-Identifier: MPL-2.0
//! BUG-082: the age rating of a work comes from the metadata fetch on its
//! own (TMDB certifications, LIB-012), nobody sets it by hand; a kid
//! profile does not see a work rated above its limit, nor one with no
//! rating at all. Synthetic TMDB responses, no network.

use std::path::Path;
use std::sync::Arc;

use pa_catalog::pa_metadata::cache::MemoryCache;
use pa_catalog::pa_metadata::clock::ManualClock;
use pa_catalog::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_catalog::pa_metadata::key::Keys;
use pa_catalog::pa_metadata::tmdb::{TmdbClient, TmdbConfig};
use pa_catalog::{Catalog, MetadataOptions, MetadataProviders, ProfileSettings};
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..120_000u32)
        .map(|i| (i as u8).wrapping_mul(37).wrapping_add(seed))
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

/// Three films: rated G, rated PG-13 and with no rating.
const FILMS: [(u64, &str, u32, &str); 3] = [
    (9301, "Garden Friends", 2012, "G"),
    (9302, "Night Chase", 2013, "PG-13"),
    (9303, "Old Reel", 2014, ""),
];

struct Transport;

impl HttpTransport for Transport {
    fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
        let query = r
            .query
            .iter()
            .find(|(k, _)| k == "query")
            .map_or("", |(_, v)| v.as_str());
        let film = |id: u64| FILMS.iter().find(|f| f.0 == id).unwrap();
        let path = r.path.as_str();
        Ok(if path == "/search/movie" {
            let hits: Vec<String> = FILMS
                .iter()
                .filter(|f| f.1 == query)
                .map(|(id, title, year, _)| {
                    format!(
                        r#"{{"id":{id},"title":"{title}","original_title":"{title}",
                            "release_date":"{year}-05-01","original_language":"en"}}"#
                    )
                })
                .collect();
            ok(format!(r#"{{"page":1,"results":[{}]}}"#, hits.join(",")))
        } else if let Some(rest) = path.strip_prefix("/movie/") {
            let (id, tail) = rest.split_once('/').unwrap_or((rest, ""));
            let (id, title, year, cert) = *film(id.parse().unwrap());
            match tail {
                "" => ok(format!(
                    r#"{{"id":{id},"title":"{title}","original_title":"{title}",
                        "original_language":"en","release_date":"{year}-05-01",
                        "status":"Released","runtime":90,"genres":[{{"id":18,"name":"Drama"}}]}}"#
                )),
                "release_dates" if !cert.is_empty() => ok(format!(
                    r#"{{"id":{id},"results":[{{"iso_3166_1":"US","release_dates":[
                        {{"certification":"{cert}","iso_639_1":"","release_date":"{year}-05-01T00:00:00.000Z","type":3}}
                    ]}}]}}"#
                )),
                "release_dates" => ok(format!(r#"{{"id":{id},"results":[]}}"#)),
                "translations" => ok(format!(r#"{{"id":{id},"translations":[]}}"#)),
                "credits" => ok(format!(r#"{{"id":{id},"cast":[],"crew":[]}}"#)),
                _ => not_found(),
            }
        } else if path == "/search/tv" {
            ok(r#"{"page":1,"results":[]}"#.to_owned())
        } else {
            not_found()
        })
    }
}

fn not_found() -> HttpResponse {
    HttpResponse {
        status: 404,
        headers: vec![],
        body: r#"{"status_message":"no fixture"}"#.to_owned(),
    }
}

fn providers() -> MetadataProviders {
    let mut config = TmdbConfig::default();
    config.retry.max_retries = 0;
    MetadataProviders {
        tmdb: Some(Arc::new(TmdbClient::new(
            config,
            Keys::none().with_user_key(Some("test-key")),
            Arc::new(Transport),
            Arc::new(MemoryCache::default()),
            Arc::new(ManualClock::at_unix(1_800_000_000)),
        ))),
        anilist: None,
        shikimori: None,
        anime_mappings: None,
        anime_titles: None,
        extra: Default::default(),
        ai: None,
        translator: None,
    }
}

#[test]
fn ratings_come_from_the_metadata_and_a_kid_sees_only_what_fits() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for (i, (_, title, year, _)) in FILMS.iter().enumerate() {
        media(
            &root,
            &format!("Movies/{title} ({year})/{title} ({year}).mkv"),
            i as u8,
        );
    }
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let report = cat
        .fetch_metadata(
            &providers(),
            &MetadataOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    assert_eq!(report.matched, 3, "{report:?}");

    let mut all: Vec<String> = cat.movies().unwrap().into_iter().map(|m| m.title).collect();
    all.sort();
    assert_eq!(all, ["Garden Friends", "Night Chase", "Old Reel"]);

    let kid = cat
        .create_profile(
            &ProfileSettings {
                name: "Kid".into(),
                is_kid: true,
                max_age: Some(12),
                hide_unrated: true,
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    cat.switch_profile(kid.id, None, None).unwrap();
    let seen: Vec<String> = cat.movies().unwrap().into_iter().map(|m| m.title).collect();
    assert_eq!(
        seen,
        ["Garden Friends"],
        "PG-13 is above 12 and a film with no rating counts as not for kids"
    );
}
