// SPDX-License-Identifier: MPL-2.0
//! META-041 clients against recorded (synthetic) responses: Kitsu and
//! MyAnimeList through Jikan, searched by an anime title for the title
//! cascade. No network: responses come from the cassettes in `fixtures/`,
//! time from a manual clock.

use std::sync::Arc;
use std::time::Duration;

use pa_metadata::cache::MemoryCache;
use pa_metadata::clock::{Clock, ManualClock};
use pa_metadata::jikan::{JikanClient, JikanConfig};
use pa_metadata::kitsu::{KitsuClient, KitsuConfig};
use pa_metadata::replay::ReplayTransport;

const KITSU: &str = include_str!("fixtures/kitsu/cassette.jsonl");
const JIKAN: &str = include_str!("fixtures/jikan/cassette.jsonl");
const T0: u64 = 1_800_000_000;

fn kitsu() -> (KitsuClient, Arc<ReplayTransport>, Arc<ManualClock>) {
    let t = Arc::new(ReplayTransport::from_jsonl(KITSU).unwrap());
    let clock = Arc::new(ManualClock::at_unix(T0));
    let c = KitsuClient::new(
        KitsuConfig::default(),
        t.clone(),
        Arc::new(MemoryCache::default()),
        clock.clone(),
    );
    (c, t, clock)
}

fn jikan() -> (JikanClient, Arc<ReplayTransport>, Arc<ManualClock>) {
    let t = Arc::new(ReplayTransport::from_jsonl(JIKAN).unwrap());
    let clock = Arc::new(ManualClock::at_unix(T0));
    let c = JikanClient::new(
        JikanConfig::default(),
        t.clone(),
        Arc::new(MemoryCache::default()),
        clock.clone(),
    );
    (c, t, clock)
}

#[test]
fn kitsu_finds_english_romaji_and_japanese_names_without_nsfw() {
    let (c, t, _) = kitsu();
    let found = c.search("Naruko").unwrap();
    // The NSFW entry is dropped.
    assert_eq!(found.len(), 2);
    let a = &found[0];
    assert_eq!(
        (a.kitsu_id(), a.year(), a.is_movie()),
        (Some(55), Some(2015), false)
    );
    assert_eq!(
        a.all_titles(),
        ["Naruko Story", "Naruko", "ナルコ", "Naruko S"]
    );
    assert!(found[1].is_movie());
    // A second search comes from the cache.
    c.search("Naruko").unwrap();
    assert_eq!(t.requests().len(), 1);
    let r = &t.requests()[0];
    assert!(
        r.headers
            .iter()
            .any(|(k, v)| k == "user-agent" && v.starts_with("Kinolune/")),
        "{r:?}"
    );
}

#[test]
fn jikan_finds_the_mal_id_and_names_of_safe_entries() {
    let (c, t, _) = jikan();
    let found = c.search("  Naruko ").unwrap();
    assert_eq!(found.len(), 2);
    let a = &found[0];
    assert_eq!(a.mal_id, 8000);
    assert_eq!(a.first_year(), Some(2015));
    assert_eq!(
        a.all_titles(),
        ["Naruko Story", "Naruko", "ナルコ", "Naruko S"]
    );
    assert!(found[1].is_movie());
    assert_eq!(found[1].first_year(), Some(2017));
    // `sfw=true` went with the request (the cassette matches on it).
    assert_eq!(t.requests().len(), 1);
    assert!(c.search("").unwrap().is_empty());
    assert_eq!(t.requests().len(), 1);
}

#[test]
fn both_wait_out_a_429() {
    let (c, t, clock) = kitsu();
    let start = clock.monotonic();
    assert!(c.search("Busy Hour").unwrap().is_empty());
    assert_eq!(t.requests().len(), 2);
    assert!(clock.monotonic() - start >= Duration::from_secs(2));

    let (c, t, clock) = jikan();
    let start = clock.monotonic();
    assert!(c.search("Busy Hour").unwrap().is_empty());
    assert_eq!(t.requests().len(), 2);
    assert!(clock.monotonic() - start >= Duration::from_secs(2));
}

#[test]
fn jikan_stays_under_its_rate_limits() {
    // Jikan allows 3 requests a second and 60 a minute.
    let limit = JikanConfig::default().rate_limit;
    assert!(limit.burst <= 3, "{limit:?}");
    assert!(
        limit.per_second * 60.0 + f64::from(limit.burst) <= 60.0,
        "{limit:?}"
    );
}
