// SPDX-License-Identifier: MPL-2.0
//! The Wikimedia client (META-043) against recorded (synthetic) responses.

use std::sync::Arc;

use pa_metadata::cache::MemoryCache;
use pa_metadata::clock::ManualClock;
use pa_metadata::fetch::FetchError;
use pa_metadata::replay::ReplayTransport;
use pa_metadata::wikimedia::{WikimediaClient, WikimediaConfig, WorkId};

const CASSETTE: &str = include_str!("fixtures/wikimedia/cassette.jsonl");

fn client() -> (WikimediaClient, Arc<ReplayTransport>) {
    let t = Arc::new(ReplayTransport::from_jsonl(CASSETTE).unwrap());
    let c = WikimediaClient::new(
        WikimediaConfig::default(),
        t.clone(),
        Arc::new(MemoryCache::default()),
        Arc::new(ManualClock::at_unix(1_800_000_000)),
    );
    (c, t)
}

#[test]
fn a_film_is_found_by_name_and_read_with_its_facts() {
    let (c, t) = client();
    let ids = c.search("The Salt Road", false).unwrap();
    assert_eq!(ids, ["Q900001", "Q900002"]);
    let films = c.entities(&ids, &["en", "fr"]).unwrap();
    // The book of the same name is not a film.
    assert_eq!(films.len(), 1);
    let f = &films[0];
    assert_eq!(f.id, "Q900001");
    assert!(!f.series);
    // The earliest release; a date known to the century only is no year.
    assert_eq!(f.year, Some(1974));
    // Seconds.
    assert_eq!(f.runtime_min, Some(89));
    assert_eq!(f.imdb.as_deref(), Some("tt9100001"));
    // A deprecated statement is not a fact.
    assert_eq!(f.tmdb, None);
    assert_eq!(
        f.titles(),
        [
            "Yoonu Xorom",
            "The Salt Road",
            "La Route du sel",
            "Road of Salt"
        ]
    );
    assert_eq!(f.articles["fr"], "La Route du sel");
    assert_eq!(f.url(), "https://www.wikidata.org/wiki/Q900001");

    // Nobody but the app is named, and the answers are cached.
    let r = &t.requests()[0];
    assert!(
        r.headers
            .iter()
            .any(|(k, v)| k == "user-agent" && v.starts_with("Kinolune/"))
    );
    let sent = t.requests().len();
    c.search("The Salt Road", false).unwrap();
    assert_eq!(t.requests().len(), sent);
}

#[test]
fn a_work_is_found_by_its_ids_elsewhere() {
    let (c, t) = client();
    assert_eq!(
        c.find(WorkId::Imdb("tt9100001")).unwrap().as_deref(),
        Some("Q900001")
    );
    assert_eq!(c.find(WorkId::TmdbTv(42)).unwrap(), None);
    // Not an IMDb id: nothing is sent.
    let sent = t.requests().len();
    assert_eq!(c.find(WorkId::Imdb("tt1|P31=Q5")).unwrap(), None);
    assert_eq!(t.requests().len(), sent);
}

#[test]
fn names_come_in_the_first_language_that_has_one() {
    let (c, _) = client();
    let ids = ["Q900011", "Q900010", "Q900099", "Q900010"].map(str::to_owned);
    let names = c.labels(&ids, &["ru", "en"]).unwrap();
    assert_eq!(names["Q900010"], "драма");
    assert_eq!(names["Q900011"], "Awa Example");
    assert_eq!(names.len(), 2);
}

#[test]
fn an_article_gives_its_introduction_and_address() {
    let (c, _) = client();
    let a = c.article("en", "The Salt Road (film)").unwrap().unwrap();
    assert_eq!(
        a.text,
        "The Salt Road is an invented film for tests.\nTwo friends carry salt across a desert."
    );
    assert_eq!(a.url, "https://en.wikipedia.org/wiki/The_Salt_Road_(film)");
    // The same title in another edition is another request.
    assert_eq!(c.article("fr", "The Salt Road (film)").unwrap(), None);
    // Not a language: no host is made of it.
    assert_eq!(c.article("en.evil.test/", "x").unwrap(), None);
}

#[test]
fn only_free_pictures_of_commons_are_taken() {
    let (c, _) = client();
    let p = c.picture("Salt Road still.jpg").unwrap().unwrap();
    assert!(!p.is_portrait());
    assert_eq!(p.credit(), "Awa Example · CC BY-SA 4.0");
    assert_eq!(c.picture("Fair.jpg").unwrap(), None);
    // A picture that lies on Wikipedia itself is there under fair use.
    assert_eq!(c.picture("Local.jpg").unwrap(), None);
}

#[test]
fn an_error_with_status_200_is_an_error() {
    let (c, _) = client();
    assert!(matches!(
        c.search("Broken", false),
        Err(FetchError::Http { message, .. }) if message.contains("too busy")
    ));
}
