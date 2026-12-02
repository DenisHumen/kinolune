// SPDX-License-Identifier: MPL-2.0
//! META-011: the AniDB HTTP API client on synthetic recorded replies —
//! hard caching, never the same anime twice a day, the ban pause — and
//! the title dump downloaded at most once a day.

use std::io::Write as _;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_metadata::anidb::http::{AnidbHttp, AnidbHttpError, BAN_PAUSE, HttpConfig, MIN_REQUEST_GAP};
use pa_metadata::anidb::titles::{MIN_INTERVAL, TitleDump, TitleDumpError};
use pa_metadata::cache::{MemoryCache, NoCache, ProviderCache};
use pa_metadata::clock::{Clock, ManualClock};
use pa_metadata::http::{BytesResponse, HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_metadata::replay::ReplayTransport;

const KEY: &str = "/httpapi?aid=900001&client=kinolune&clientver=1&protover=1&request=anime";

const ANIME: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<anime id="900001" restricted="false">
  <type>TV Series</type>
  <episodecount>12</episodecount>
  <startdate>2024-01-05</startdate>
  <enddate>2024-03-22</enddate>
  <titles>
    <title xml:lang="x-jat" type="main">Tesuto no Tabi</title>
    <title xml:lang="en" type="official">Journey of the Test</title>
    <title xml:lang="ru" type="official">Путешествие теста</title>
    <title xml:lang="en" type="synonym">JoT</title>
  </titles>
  <description>A test by http://anidb.net/cr1 [Somebody] &amp; friends.</description>
  <episodes>
    <episode id="5001" update="2024-04-01">
      <epno type="1">1</epno>
      <length>24</length>
      <airdate>2024-01-05</airdate>
      <title xml:lang="en">Departure</title>
    </episode>
    <episode id="5013" update="2024-04-01">
      <epno type="2">S1</epno>
      <length>5</length>
      <title xml:lang="en">Recap</title>
    </episode>
  </episodes>
</anime>"#;

fn ok(body: &str) -> HttpResponse {
    HttpResponse {
        status: 200,
        headers: vec![],
        body: body.into(),
    }
}

fn client(
    transport: Arc<ReplayTransport>,
    cache: Arc<dyn ProviderCache>,
    clock: Arc<ManualClock>,
) -> AnidbHttp {
    AnidbHttp::new(HttpConfig::default(), transport, cache, clock)
}

#[test]
fn anime_is_parsed_and_cached_for_a_week() {
    let transport = Arc::new(ReplayTransport::default());
    transport.push(KEY, ok(ANIME));
    let clock = Arc::new(ManualClock::at_unix(1_700_000_000));
    let c = client(
        transport.clone(),
        Arc::new(MemoryCache::default()),
        clock.clone(),
    );

    let a = c.anime(900001).unwrap();
    assert_eq!(a.main_title(), Some("Tesuto no Tabi"));
    assert_eq!(a.official_title("ru"), Some("Путешествие теста"));
    assert_eq!(a.year(), Some(2024));
    assert_eq!(a.episode_count, 12);
    assert_eq!(
        a.description.as_deref(),
        Some("A test by Somebody & friends.")
    );
    assert_eq!(a.episodes.len(), 2);
    assert_eq!((a.episodes[1].epno.as_str(), a.episodes[1].kind), ("S1", 2));
    assert_eq!(a.episodes[0].length_min, Some(24));

    // Six days later: still from the cache.
    clock.advance(Duration::from_secs(6 * 24 * 3600));
    assert_eq!(c.anime(900001).unwrap(), a);
    assert_eq!(transport.requests().len(), 1);
    // The registered client goes with the request.
    let q = &transport.requests()[0].query;
    assert!(q.contains(&("client".into(), "kinolune".into())));
    assert!(q.contains(&("protover".into(), "1".into())));
}

#[test]
fn the_same_anime_is_never_asked_twice_a_day() {
    let transport = Arc::new(ReplayTransport::default());
    transport.push(KEY, ok(ANIME));
    let clock = Arc::new(ManualClock::at_unix(1_700_000_000));
    // No cache at all: the guard still holds.
    let c = client(transport.clone(), Arc::new(NoCache), clock.clone());
    c.anime(900001).unwrap();
    assert_eq!(c.anime(900001), Err(AnidbHttpError::AskedToday(900001)));
    assert_eq!(transport.requests().len(), 1);
    clock.advance(MIN_REQUEST_GAP);
    c.anime(900001).unwrap();
    assert_eq!(transport.requests().len(), 2);
}

#[test]
fn a_ban_pauses_the_client_for_a_day_and_serves_the_cache() {
    let transport = Arc::new(ReplayTransport::default());
    transport.push(KEY, ok("<error>Banned</error>"));
    let other = "/httpapi?aid=900002&client=kinolune&clientver=1&protover=1&request=anime";
    transport.push(other, ok(ANIME));
    let clock = Arc::new(ManualClock::at_unix(1_700_000_000));
    let c = client(
        transport.clone(),
        Arc::new(MemoryCache::default()),
        clock.clone(),
    );

    let until = clock.unix_secs() + BAN_PAUSE.as_secs();
    assert_eq!(
        c.anime(900001),
        Err(AnidbHttpError::Banned { until_unix: until })
    );
    assert_eq!(c.banned_until(), Some(until));
    // Nothing else is asked during the ban.
    assert!(matches!(
        c.anime(900002),
        Err(AnidbHttpError::Banned { .. })
    ));
    assert_eq!(transport.requests().len(), 1);
    clock.advance(BAN_PAUSE);
    assert!(c.anime(900002).is_ok());
}

/// Serves the dump gzip-compressed, as AniDB does, and counts requests.
#[derive(Default)]
struct DumpServer {
    body: Vec<u8>,
    status: u16,
    hits: Mutex<u32>,
}

impl HttpTransport for DumpServer {
    fn get(&self, request: &HttpRequest) -> Result<HttpResponse, TransportError> {
        Err(TransportError(format!("text GET {}", request.canonical())))
    }

    fn get_bytes(&self, request: &HttpRequest) -> Result<BytesResponse, TransportError> {
        assert_eq!(request.path, "/api/anime-titles.xml.gz");
        *self.hits.lock().unwrap() += 1;
        Ok(BytesResponse {
            status: self.status,
            headers: vec![],
            body: self.body.clone(),
        })
    }
}

const DUMP: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<animetitles>
<anime aid="900001">
<title xml:lang="x-jat" type="main">Tesuto no Tabi</title>
<title xml:lang="ru" type="official">Путешествие теста</title>
</anime>
<anime aid="900002"><title xml:lang="x-jat" type="main">Futatsume</title></anime>
</animetitles>"#;

fn gz(text: &str) -> Vec<u8> {
    let mut e = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    e.write_all(text.as_bytes()).unwrap();
    e.finish().unwrap()
}

#[test]
fn the_title_dump_is_downloaded_at_most_once_a_day() {
    let dir = tempfile::tempdir().unwrap();
    let dump = TitleDump::new(dir.path());
    assert!(dump.load().unwrap().is_none());
    let server = DumpServer {
        body: gz(DUMP),
        status: 200,
        ..DumpServer::default()
    };
    let t0 = 1_700_000_000;
    assert_eq!(dump.refresh(&server, t0).unwrap(), 2);
    let loaded = dump.load().unwrap().unwrap();
    assert_eq!(loaded[0].aid, 900001);
    assert_eq!(loaded[0].titles[1].text, "Путешествие теста");

    // The same day: refused without a request.
    assert!(matches!(
        dump.refresh(&server, t0 + MIN_INTERVAL.as_secs() - 1),
        Err(TitleDumpError::TooSoon { .. })
    ));
    assert_eq!(*server.hits.lock().unwrap(), 1);
    // A day later: allowed.
    assert!(dump.may_download(t0 + MIN_INTERVAL.as_secs()));
    dump.refresh(&server, t0 + MIN_INTERVAL.as_secs()).unwrap();
    assert_eq!(*server.hits.lock().unwrap(), 2);
}

#[test]
fn a_failed_download_also_waits_a_day_and_keeps_the_copy() {
    let dir = tempfile::tempdir().unwrap();
    let dump = TitleDump::new(dir.path());
    let good = DumpServer {
        body: gz(DUMP),
        status: 200,
        ..DumpServer::default()
    };
    let t0 = 1_700_000_000;
    dump.refresh(&good, t0).unwrap();
    let bad = DumpServer {
        body: b"<html>busy</html>".to_vec(),
        status: 503,
        ..DumpServer::default()
    };
    let day = MIN_INTERVAL.as_secs();
    assert!(matches!(
        dump.refresh(&bad, t0 + day),
        Err(TitleDumpError::Download(_))
    ));
    assert!(matches!(
        dump.refresh(&bad, t0 + day + 60),
        Err(TitleDumpError::TooSoon { .. })
    ));
    assert_eq!(*bad.hits.lock().unwrap(), 1);
    assert_eq!(dump.load().unwrap().unwrap().len(), 2);
}
