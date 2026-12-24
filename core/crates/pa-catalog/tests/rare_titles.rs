// SPDX-License-Identifier: MPL-2.0
//! META-043 end to end: films and series TMDB does not find become cards of
//! Wikidata, Wikipedia, Commons and TVmaze; poor TMDB cards are completed;
//! contradicting sources give the value most of them have; every field
//! remembers its source. Synthetic responses, no network, but for the
//! measurement at the end (`--ignored`).

use std::path::Path;
use std::sync::Arc;

use pa_catalog::pa_metadata::cache::MemoryCache;
use pa_catalog::pa_metadata::clock::ManualClock;
use pa_catalog::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_catalog::pa_metadata::key::Keys;
use pa_catalog::pa_metadata::tmdb::{TmdbClient, TmdbConfig};
use pa_catalog::pa_metadata::tvmaze::{TvMazeClient, TvMazeConfig};
use pa_catalog::pa_metadata::wikimedia::{WikimediaClient, WikimediaConfig};
use pa_catalog::{
    Catalog, ExtraProviders, ItemDetails, ItemRef, MetadataOptions, MetadataProviders,
};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;
use serde_json::{Value, json};

fn media(root: &Path, rel: &str) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let seed = rel.bytes().fold(0u8, u8::wrapping_add);
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

fn param<'a>(r: &'a HttpRequest, key: &str) -> &'a str {
    r.query
        .iter()
        .find(|(k, _)| k == key)
        .map_or("", |(_, v)| v.as_str())
}

fn statement(value: Value) -> Value {
    json!({ "mainsnak": { "datavalue": { "value": value } }, "rank": "normal" })
}

/// An entity with the usual claims.
fn film(id: &str, title: &str, year: u32, extra: Value) -> Value {
    let mut claims = json!({
        "P31": [statement(json!({ "id": "Q11424" }))],
        "P577": [statement(json!({ "time": format!("+{year}-01-01T00:00:00Z"), "precision": 9 }))],
    });
    for (k, v) in extra.as_object().unwrap() {
        claims[k] = v.clone();
    }
    json!({
        "id": id,
        "labels": { "en": { "value": title } },
        "claims": claims,
        "sitelinks": { "enwiki": { "title": title } },
    })
}

fn minutes(n: u32) -> Value {
    json!([statement(json!({
        "amount": format!("+{n}"),
        "unit": "http://www.wikidata.org/entity/Q7727",
    }))])
}

fn entity(id: &str) -> Value {
    match id {
        // Not on TMDB at all.
        "Q900001" => {
            let mut e = film(
                "Q900001",
                "The Salt Road",
                1974,
                json!({
                    "P2047": minutes(89),
                    "P345": [statement(json!("tt9100001"))],
                    "P136": [statement(json!({ "id": "Q900010" }))],
                    "P57": [statement(json!({ "id": "Q900011" }))],
                    "P161": [statement(json!({ "id": "Q900012" }))],
                    "P3383": [statement(json!("Salt Road poster.jpg"))],
                    "P18": [statement(json!("Salt Road still.jpg"))],
                }),
            );
            e["labels"]["ru"] = json!({ "value": "Соляной путь" });
            e["claims"]["P1476"] = json!([statement(
                json!({ "text": "Yoonu Xorom", "language": "wo" })
            )]);
            e
        }
        // TMDB has it under a name nobody would search for.
        "Q900002" => film(
            "Q900002",
            "Glass Harvest",
            1981,
            json!({ "P4947": [statement(json!("190010"))] }),
        ),
        // The entity of the poor TMDB card.
        "Q900003" => film(
            "Q900003",
            "Quiet Lagoon",
            1957,
            json!({ "P2047": minutes(94), "P345": [statement(json!("tt9100003"))] }),
        ),
        // A name of two entries, one of them undated.
        "Q900004" => {
            let mut e = film("Q900004", "Paper Tide", 1990, json!({}));
            e["claims"].as_object_mut().unwrap().remove("P577");
            e
        }
        "Q900005" => film("Q900005", "Paper Tide", 1990, json!({})),
        "Q900010" => json!({ "id": id, "labels": { "en": { "value": "drama film" } } }),
        "Q900011" => json!({ "id": id, "labels": { "en": { "value": "Awa Example" } } }),
        "Q900012" => json!({ "id": id, "labels": { "en": { "value": "Musa Sample" } } }),
        _ => json!({ "id": id, "missing": "" }),
    }
}

fn wikimedia(host: &str, r: &HttpRequest) -> Value {
    if param(r, "action") == "wbgetentities" {
        let all: serde_json::Map<String, Value> = param(r, "ids")
            .split('|')
            .map(|id| (id.to_owned(), entity(id)))
            .collect();
        return json!({ "entities": all });
    }
    if param(r, "list") == "search" {
        let q = param(r, "srsearch");
        if q.starts_with("Busy Signal ") {
            return json!({ "error": { "code": "busy", "info": "too busy" } });
        }
        let ids: &[&str] = if q.starts_with("Paper Tide ") {
            &["Q900004", "Q900005"]
        } else if q.starts_with("The Salt Road ") {
            &["Q900001"]
        } else if q.starts_with("Glass Harvest ") {
            &["Q900002"]
        } else if q.ends_with("P345=tt9100003") {
            &["Q900003"]
        } else {
            &[]
        };
        let hits: Vec<Value> = ids.iter().map(|i| json!({ "title": i })).collect();
        return json!({ "query": { "search": hits } });
    }
    let title = param(r, "titles");
    if host == "commons.wikimedia.org" {
        let (w, h) = if title.contains("poster") {
            (600, 900)
        } else {
            (1600, 900)
        };
        let file = title.trim_start_matches("File:").replace(' ', "_");
        return json!({ "query": { "pages": [{ "title": title, "imageinfo": [{
            "thumburl": format!("https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/{file}"),
            "descriptionurl": format!("https://commons.wikimedia.org/wiki/File:{file}"),
            "width": w, "height": h, "mime": "image/jpeg",
            "extmetadata": { "LicenseShortName": { "value": "CC BY-SA 4.0" },
                             "Artist": { "value": "<b>Awa Example</b>" } },
        }] }] } });
    }
    json!({ "query": { "pages": [{
        "title": title,
        "extract": format!("{title} is an invented film that this test reads about."),
        "canonicalurl": format!("https://en.wikipedia.org/wiki/{}", title.replace(' ', "_")),
    }] } })
}

fn tmdb(r: &HttpRequest) -> Option<Value> {
    Some(match r.path.as_str() {
        "/search/movie" if param(r, "query") == "Quiet Lagoon" => json!({ "page": 1, "results": [
            { "id": 190020, "title": "Quiet Lagoon", "original_title": "Quiet Lagoon",
              "release_date": "1957-02-01", "popularity": 0.1 }] }),
        "/search/tv" | "/search/movie" => json!({ "page": 1, "results": [] }),
        "/movie/190010" => json!({ "id": 190010, "title": "Glasernte",
            "original_title": "Glasernte", "original_language": "de", "release_date": "1981-05-01",
            "overview": "What TMDB says.", "poster_path": "/p.jpg", "runtime": 80 }),
        // No description, no poster, and a running time nobody else has.
        "/movie/190020" => json!({ "id": 190020, "title": "Quiet Lagoon", "imdb_id": "tt9100003",
            "original_title": "Quiet Lagoon", "original_language": "en",
            "release_date": "1957-02-01", "runtime": 60 }),
        _ => return None,
    })
}

struct Fake;

impl HttpTransport for Fake {
    fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
        let host = r.base.split('/').nth(2).unwrap_or("");
        let body = match host {
            "api.themoviedb.org" => tmdb(r),
            "api.tvmaze.com" if r.path == "/search/shows" && param(r, "q") == "Harbour Lights" => {
                Some(json!([{ "score": 0.9, "show": {
                    "id": 90007, "name": "Harbour Lights", "premiered": "1998-01-05",
                    "summary": "<p>Fishers of a <b>small</b> harbour.</p>" } }]))
            }
            "api.tvmaze.com" => None,
            _ => Some(wikimedia(host, r)),
        };
        Ok(HttpResponse {
            status: if body.is_some() { 200 } else { 404 },
            headers: vec![],
            body: body.unwrap_or_else(|| json!({})).to_string(),
        })
    }

    fn post_json(&self, _: &HttpRequest, _: &str) -> Result<HttpResponse, TransportError> {
        Err(TransportError("not used".to_owned()))
    }
}

fn providers(language: &str) -> MetadataProviders {
    let t: Arc<dyn HttpTransport> = Arc::new(Fake);
    let cache = Arc::new(MemoryCache::default());
    let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
    let mut config = TmdbConfig {
        language: language.to_owned(),
        ..Default::default()
    };
    config.retry.max_retries = 0;
    MetadataProviders {
        tmdb: Some(Arc::new(TmdbClient::new(
            config,
            Keys::none().with_user_key(Some("test-key")),
            t.clone(),
            cache.clone(),
            clock.clone(),
        ))),
        extra: ExtraProviders {
            tvmaze: Some(Arc::new(TvMazeClient::new(
                TvMazeConfig::default(),
                t.clone(),
                cache.clone(),
                clock.clone(),
            ))),
            wikimedia: Some(Arc::new(WikimediaClient::new(
                WikimediaConfig::default(),
                t,
                cache,
                clock,
            ))),
            ..Default::default()
        },
        ..Default::default()
    }
}

fn library(files: &[&str]) -> (tempfile::TempDir, Catalog) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for f in files {
        media(&root, f);
    }
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    (dir, cat)
}

fn run(cat: &Catalog, p: &MetadataProviders) -> pa_catalog::MetadataReport {
    let options = MetadataOptions::default();
    cat.fetch_metadata(p, &options, &CancelToken::new(), &mut |_, _| {})
        .unwrap()
}

fn db(dir: &tempfile::TempDir) -> Connection {
    Connection::open(dir.path().join("library.db")).unwrap()
}

/// `(id, title, year, runtime in minutes, overview, state of the match)`.
type Card = (
    i64,
    String,
    Option<i64>,
    Option<i64>,
    Option<String>,
    String,
);

fn card(dir: &tempfile::TempDir) -> Card {
    db(dir)
        .query_row(
            "SELECT w.id, w.title, w.year, w.runtime_ms / 60000, w.overview, m.state
             FROM works w JOIN matches m ON m.work_id = w.id",
            [],
            |r| {
                Ok((
                    r.get(0)?,
                    r.get(1)?,
                    r.get(2)?,
                    r.get(3)?,
                    r.get(4)?,
                    r.get(5)?,
                ))
            },
        )
        .unwrap()
}

fn source<'a>(d: &'a ItemDetails, field: &str) -> (&'a str, u32) {
    d.field_sources
        .iter()
        .find(|s| s.field == field)
        .map_or(("", 0), |s| (s.provider.as_str(), s.agreed))
}

#[test]
fn a_film_tmdb_does_not_know_gets_a_card_of_the_open_sources() {
    let (dir, cat) = library(&["Movies/The Salt Road (1974)/The Salt Road (1974).mkv"]);
    let report = run(&cat, &providers("ru-RU"));
    assert_eq!((report.matched, report.not_found), (1, 0), "{report:?}");
    let (id, title, year, runtime, overview, state) = card(&dir);
    assert_eq!(title, "Соляной путь");
    assert_eq!((year, runtime), (Some(1974), Some(89)));
    assert_eq!(
        overview.as_deref(),
        Some("The Salt Road is an invented film that this test reads about.")
    );
    // The name and the year agree: nothing to confirm.
    assert_eq!(state, "auto");

    let d = cat.details(ItemRef::Movie(id)).unwrap();
    assert_eq!(d.genres, ["Drama"]);
    let people: Vec<(&str, bool)> = d
        .credits
        .iter()
        .map(|c| (c.name.as_str(), c.crew))
        .collect();
    assert_eq!(people, [("Musa Sample", false), ("Awa Example", true)]);
    let ids: Vec<(&str, &str)> = d
        .external_ids
        .iter()
        .map(|x| (x.provider.as_str(), x.id.as_str()))
        .collect();
    assert_eq!(ids, [("imdb", "tt9100001"), ("wikidata", "Q900001")]);
    assert_eq!(source(&d, "title"), ("wikidata", 1));
    assert_eq!(source(&d, "people"), ("wikidata", 1));
    let of = |f: &str| d.field_sources.iter().find(|s| s.field == f).unwrap();
    assert_eq!(of("overview").provider, "wikipedia");
    assert_eq!(
        of("overview").url.as_deref(),
        Some("https://en.wikipedia.org/wiki/The_Salt_Road")
    );
    // A free picture comes with its author and licence.
    for f in ["poster", "backdrop"] {
        assert_eq!(of(f).provider, "commons");
        assert_eq!(of(f).credit.as_deref(), Some("Awa Example · CC BY-SA 4.0"));
    }

    // Nothing is asked again until the card is old.
    assert_eq!(run(&cat, &providers("ru-RU")).works, 0);
}

#[test]
fn an_entity_that_names_a_tmdb_id_is_read_from_tmdb() {
    let (dir, cat) = library(&["Movies/Glass Harvest (1981).mkv"]);
    assert_eq!(run(&cat, &providers("en-US")).matched, 1);
    let (id, _, year, _, overview, state) = card(&dir);
    assert_eq!((year, state.as_str()), (Some(1981), "auto"));
    assert_eq!(overview.as_deref(), Some("What TMDB says."));
    let d = cat.details(ItemRef::Movie(id)).unwrap();
    assert!(
        d.external_ids
            .iter()
            .any(|x| x.provider == "tmdb" && x.id == "190010")
    );
    assert_eq!(source(&d, "overview"), ("tmdb", 1));
    assert_eq!(source(&d, "poster"), ("tmdb", 1));
    assert_eq!(source(&d, "year"), ("tmdb", 2));
}

#[test]
fn a_poor_tmdb_card_is_completed_and_the_sources_vote() {
    let (dir, cat) = library(&["Movies/Quiet Lagoon (1957).mkv"]);
    // The probe read the length of the file.
    db(&dir)
        .execute("UPDATE files SET duration_ms = 93 * 60000", [])
        .unwrap();
    assert_eq!(run(&cat, &providers("en-US")).matched, 1);
    let (id, _, year, runtime, overview, _) = card(&dir);
    assert_eq!(
        overview.as_deref(),
        Some("Quiet Lagoon is an invented film that this test reads about.")
    );
    assert_eq!(year, Some(1957));
    // TMDB says 60 minutes; Wikidata says 94, and the file agrees with it.
    assert_eq!(runtime, Some(94));
    let d = cat.details(ItemRef::Movie(id)).unwrap();
    assert_eq!(source(&d, "runtime"), ("wikidata", 2));
    assert_eq!(source(&d, "year"), ("tmdb", 2));
    assert_eq!(source(&d, "overview"), ("wikipedia", 1));
    assert_eq!(source(&d, "poster"), ("", 0));
}

#[test]
fn a_name_alone_is_left_for_the_user_to_confirm() {
    let (dir, cat) = library(&["Movies/The Salt Road.mkv"]);
    assert_eq!(run(&cat, &providers("en-US")).matched, 1);
    let (_, title, _, _, _, state) = card(&dir);
    assert_eq!(
        (title.as_str(), state.as_str()),
        ("The Salt Road", "auto_review")
    );
}

#[test]
fn a_film_of_another_year_is_not_the_one() {
    let (dir, cat) = library(&["Movies/The Salt Road (2019).mkv"]);
    let report = run(&cat, &providers("en-US"));
    assert_eq!((report.matched, report.not_found), (0, 1), "{report:?}");
    assert_eq!(card(&dir).4, None);
}

#[test]
fn the_entry_of_the_files_year_beats_an_undated_one() {
    let (dir, cat) = library(&["Movies/Paper Tide (1990).mkv"]);
    assert_eq!(run(&cat, &providers("en-US")).matched, 1);
    let (id, _, _, _, _, state) = card(&dir);
    assert_eq!(state, "auto");
    let d = cat.details(ItemRef::Movie(id)).unwrap();
    assert_eq!(d.external_ids[0].id, "Q900005");
}

#[test]
fn a_source_that_did_not_answer_is_asked_again_soon() {
    let (dir, cat) = library(&["Movies/Busy Signal (1990).mkv"]);
    assert_eq!(run(&cat, &providers("en-US")).not_found, 1);
    assert_eq!(run(&cat, &providers("en-US")).works, 0);
    let hours = |n: i64| {
        db(&dir)
            .execute(
                "UPDATE work_metadata SET fetched_at_ms = fetched_at_ms - ?1",
                [n * 3_600_000],
            )
            .unwrap();
    };
    hours(2);
    assert_eq!(run(&cat, &providers("en-US")).works, 1);
    // One that answered «nothing» is believed for longer.
    db(&dir)
        .execute("UPDATE work_metadata SET error = NULL", [])
        .unwrap();
    hours(2);
    assert_eq!(run(&cat, &providers("en-US")).works, 0);
}

#[test]
fn a_series_only_tvmaze_knows_gets_its_description() {
    let (dir, cat) = library(&["Shows/Harbour Lights (1998)/Harbour Lights S01E01.mkv"]);
    assert_eq!(run(&cat, &providers("en-US")).matched, 1);
    let (id, title, year, _, overview, _) = card(&dir);
    assert_eq!((title.as_str(), year), ("Harbour Lights", Some(1998)));
    assert_eq!(overview.as_deref(), Some("Fishers of a small harbour."));
    let d = cat.details(ItemRef::Show(id)).unwrap();
    assert_eq!(source(&d, "overview"), ("tvmaze", 1));
}

#[test]
fn the_users_choice_replaces_the_card() {
    let (dir, cat) = library(&["Movies/The Salt Road (1974).mkv"]);
    run(&cat, &providers("en-US"));
    let id = card(&dir).0;
    cat.fix_match(ItemRef::Movie(id), None, None, Some(190010))
        .unwrap();
    assert_eq!(run(&cat, &providers("en-US")).matched, 1);
    let (id, _, year, _, overview, state) = card(&dir);
    assert_eq!((year, state.as_str()), (Some(1981), "user_set"));
    assert_eq!(overview.as_deref(), Some("What TMDB says."));
    let d = cat.details(ItemRef::Movie(id)).unwrap();
    assert_eq!(source(&d, "title"), ("tmdb", 1));
    assert_eq!(source(&d, "poster"), ("tmdb", 1));
    // Nothing of the other film stays.
    assert!(d.external_ids.iter().all(|x| x.provider != "wikidata"));
    assert!(d.credits.is_empty(), "{:?}", d.credits);
    assert_eq!(source(&d, "backdrop"), ("", 0));
}

/// The measurement of the card, over the network: 60 films drawn at random
/// (`fixtures/rare_films.tsv`) as `Title (Year).mkv`, with a TMDB that finds
/// nothing. `cargo test -p pa-catalog --test rare_titles -- --ignored --nocapture`.
#[test]
#[ignore = "asks the live Wikimedia services"]
fn rare_titles_live() {
    // Another list of the same form: `RARE_FILMS=path`.
    let list = std::env::var("RARE_FILMS").map_or_else(
        |_| include_str!("fixtures/rare_films.tsv").to_owned(),
        |p| std::fs::read_to_string(p).unwrap(),
    );
    let corpus: Vec<Vec<&str>> = list
        .lines()
        .filter(|l| !l.starts_with('#') && !l.is_empty())
        .map(|l| l.split('\t').collect())
        .collect();
    let files: Vec<String> = corpus
        .iter()
        .map(|c| format!("Movies/{} ({}).mkv", c[2].replace(['/', ':'], " "), c[3]))
        .collect();
    let files: Vec<&str> = files.iter().map(String::as_str).collect();
    let (dir, cat) = library(&files);
    let mut p = providers("en-US");
    p.extra.wikimedia = Some(Arc::new(WikimediaClient::live(
        WikimediaConfig::default(),
        Arc::new(MemoryCache::default()),
    )));
    let report = run(&cat, &p);
    println!("{report:?}");
    let db = db(&dir);
    let (mut right, mut wrong, mut text, mut art) = (0, 0, 0, 0);
    let (mut tmdb, mut either) = (0, 0);
    for c in &corpus {
        let row: Option<(String, bool, bool)> = db
            .query_row(
                "SELECT w.title, w.overview IS NOT NULL,
                        EXISTS (SELECT 1 FROM artwork a WHERE a.work_id = w.id)
                 FROM works w JOIN external_ids x ON x.work_id = w.id
                 WHERE x.provider = 'wikidata' AND x.ext_id = ?1",
                [c[1]],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .ok();
        let on_tmdb = c.get(4).is_some_and(|t| !t.is_empty());
        tmdb += usize::from(on_tmdb);
        let described = row.as_ref().is_some_and(|r| r.1);
        either += usize::from(on_tmdb || described);
        right += usize::from(row.is_some());
        text += usize::from(described);
        art += usize::from(row.as_ref().is_some_and(|r| r.2));
        println!(
            "{:8} {:11} {} ({}) tmdb={on_tmdb} -> {row:?}",
            c[0], c[1], c[2], c[3]
        );
    }
    // What was taken for another film, and what was not found.
    let mut stmt = db
        .prepare(
            "SELECT w.title, w.year, x.ext_id, m.state, wm.error FROM works w
             LEFT JOIN external_ids x ON x.work_id = w.id AND x.provider = 'wikidata'
             LEFT JOIN work_metadata wm ON wm.work_id = w.id
             LEFT JOIN matches m ON m.work_id = w.id GROUP BY w.id",
        )
        .unwrap();
    let mut rows = stmt.query([]).unwrap();
    while let Some(r) = rows.next().unwrap() {
        let id: Option<String> = r.get(2).unwrap();
        if !corpus.iter().any(|c| Some(c[1]) == id.as_deref()) {
            println!(
                "missed: {:?} {:?} -> {id:?} {:?} {:?}",
                r.get::<_, String>(0).unwrap(),
                r.get::<_, Option<i64>>(1).unwrap(),
                r.get::<_, Option<String>>(3).unwrap(),
                r.get::<_, Option<String>>(4).unwrap()
            );
        }
    }
    let found: i64 = db
        .query_row(
            "SELECT count(*) FROM external_ids WHERE provider = 'wikidata'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    wrong += usize::try_from(found).unwrap() - right;
    println!(
        "films {} | right {right} wrong {wrong} | described {text} | picture {art} | on TMDB {tmdb} | on TMDB or described {either}",
        corpus.len()
    );
    assert!(right * 10 >= corpus.len() * 8);
}
