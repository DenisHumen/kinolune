// SPDX-License-Identifier: MPL-2.0
//! SUB-014: the clients of TMDB, Fanart.tv and OpenSubtitles for a
//! Kinolune+ subscriber: the user's own key always wins, then our service,
//! and when it has no answer the app does what it does without it.

use std::sync::{Arc, Mutex};

use pa_metadata::cache::{MemoryCache, ProviderCache};
use pa_metadata::clock::{Clock, ManualClock};
use pa_metadata::fanart::{FanartClient, FanartConfig, Target};
use pa_metadata::fetch::FetchError;
use pa_metadata::http::{HttpResponse, TransportError};
use pa_metadata::key::Keys;
use pa_metadata::key_source::ApiKeySource;
use pa_metadata::opensubtitles::{
    Account, OpenSubtitlesClient, OpenSubtitlesConfig, OpenSubtitlesError, SearchQuery,
};
use pa_metadata::proxy::{ProxyRoute, ProxySender};
use pa_metadata::replay::ReplayTransport;
use pa_metadata::tmdb::{MediaKind, TmdbClient, TmdbConfig, TmdbError};
use pa_runtime::{Entitlements, Feature};
use serde_json::{Value, json};

const NOW: u64 = 1_800_000_000;

struct Plus(bool);

impl Entitlements for Plus {
    fn allows(&self, feature: Feature) -> bool {
        self.0 && feature == Feature::ProviderQuota
    }
}

/// Status, headers, body; status 0: no answer at all.
type Answer = (u16, Vec<(String, String)>, Value);

/// Our service: answers every question with the same.
struct Service {
    answer: Mutex<Answer>,
    asked: Mutex<Vec<Value>>,
}

impl Service {
    fn says(&self, status: u16, headers: &[(&str, &str)], body: Value) {
        let headers = headers
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect();
        *self.answer.lock().unwrap() = (status, headers, body);
    }
    fn asked(&self) -> Vec<Value> {
        self.asked.lock().unwrap().clone()
    }
}

impl ProxySender for Service {
    fn send(&self, body: &str) -> Result<HttpResponse, TransportError> {
        self.asked
            .lock()
            .unwrap()
            .push(serde_json::from_str(body).unwrap());
        let (status, headers, body) = self.answer.lock().unwrap().clone();
        if status == 0 {
            return Err(TransportError("offline".into()));
        }
        Ok(HttpResponse {
            status,
            headers,
            body: body.to_string(),
        })
    }
}

struct Stand {
    service: Arc<Service>,
    route: Arc<ProxyRoute>,
    direct: Arc<ReplayTransport>,
    clock: Arc<ManualClock>,
    cache: Arc<MemoryCache>,
    plus: bool,
}

fn stand() -> Stand {
    let service = Arc::new(Service {
        answer: Mutex::new((0, vec![], Value::Null)),
        asked: Mutex::default(),
    });
    let clock = Arc::new(ManualClock::at_unix(NOW));
    let route = Arc::new(ProxyRoute::new(service.clone(), clock.clone()));
    route.set_on(true);
    Stand {
        service,
        route,
        direct: Arc::new(ReplayTransport::default()),
        clock,
        cache: Arc::new(MemoryCache::default()),
        plus: true,
    }
}

impl Stand {
    fn source(&self) -> ApiKeySource {
        ApiKeySource::new(Arc::new(Plus(self.plus))).with_proxy(self.route.clone())
    }
    fn tmdb(&self, keys: Keys) -> TmdbClient {
        TmdbClient::new(
            TmdbConfig::default(),
            keys,
            self.direct.clone(),
            self.cache.clone(),
            self.clock.clone(),
        )
        .with_source(self.source())
    }
    fn fanart(&self, keys: Keys) -> FanartClient {
        FanartClient::new(
            FanartConfig::default(),
            keys,
            self.direct.clone(),
            self.cache.clone(),
            self.clock.clone(),
        )
        .with_source(self.source())
    }
    fn subtitles(&self, keys: Keys, account: Option<Account>) -> OpenSubtitlesClient {
        OpenSubtitlesClient::new(
            OpenSubtitlesConfig::default(),
            keys,
            account,
            self.direct.clone(),
            self.clock.clone(),
        )
        .with_source(self.source())
    }
    /// What the provider itself answers.
    fn provider_says(&self, path: &str, body: Value) {
        self.direct.push(
            path,
            HttpResponse {
                status: 200,
                headers: vec![],
                body: body.to_string(),
            },
        );
    }
}

fn own() -> Keys {
    Keys::none()
        .with_project_key(Some("build"))
        .with_user_key(Some("mine"))
}

fn build() -> Keys {
    Keys::none().with_project_key(Some("build"))
}

const FILM: &str = "/movie/1?append_to_response=images&include_image_language=null&language=ru-RU";

#[test]
fn a_subscriber_without_a_key_gets_the_film() {
    let s = stand();
    s.service.says(
        200,
        &[("age", "3600")],
        json!({"id": 1, "title": "Фильм",
            "images": {"backdrops": [
                {"file_path": "/plain.jpg", "width": 1920, "iso_639_1": null},
                {"file_path": "/titled.jpg", "iso_639_1": "en"}]}}),
    );
    let c = s.tmdb(Keys::none());
    assert!(c.usable() && c.key_source().is_none());
    let film = c.details(MediaKind::Movie, 1).unwrap();
    assert_eq!(film.title.as_deref(), Some("Фильм"));
    assert_eq!(
        s.service.asked(),
        [
            json!({"provider": "tmdb", "path": "/movie/1", "params": {"language": "ru-RU",
            "append_to_response": "images", "include_image_language": "null"}})
        ]
    );
    // One image of hundreds is kept, as in an answer of TMDB itself.
    assert_eq!(film.textless_backdrop(), Some("/plain.jpg"));
    // Kept on the device; its age counts from TMDB's answer.
    let kept = s.cache.get(&format!("tmdb:{FILM}")).unwrap().unwrap();
    assert_eq!(kept.fetched_at, NOW - 3600);
    let for_days = |c: &MemoryCache, film: &str| {
        let e = c.get(&format!("tmdb:{film}")).unwrap().unwrap();
        (e.expires_at - e.fetched_at) / 86_400
    };
    let s2 = stand();
    s2.provider_says(FILM, json!({"id": 1, "title": "Фильм"}));
    s2.tmdb(own()).details(MediaKind::Movie, 1).unwrap();
    // As long as an answer of TMDB itself, counted from the same moment.
    assert_eq!(for_days(&s.cache, FILM), for_days(&s2.cache, FILM));
    assert!(kept.expires_at > NOW);
    assert!(!kept.body.contains("/titled.jpg"));
    c.details(MediaKind::Movie, 1).unwrap();
    assert_eq!(s.service.asked().len(), 1);
    assert!(s.direct.requests().is_empty());

    s.service
        .says(404, &[], json!({"error": "provider_not_found"}));
    assert!(matches!(
        c.details(MediaKind::Movie, 2),
        Err(TmdbError::NotFound(_))
    ));
}

/// A service older than the app does not know the details with their images
/// in one question, only the plain ones.
#[test]
fn an_older_service_still_gives_the_film() {
    let (s, older) = older_service();
    let c = s.tmdb(Keys::none());
    let film = c.details(MediaKind::Movie, 1).unwrap();
    assert_eq!(film.title.as_deref(), Some("Фильм"));
    c.details(MediaKind::Movie, 1).unwrap();
    assert_eq!(older.0.lock().unwrap().len(), 2, "kept on the device");
    // Nothing to worry the user with.
    assert_eq!(s.route.status(), None);
    // Only for a day: the service may know the images by then.
    s.clock.sleep(std::time::Duration::from_secs(86_400));
    c.details(MediaKind::Movie, 1).unwrap();
    assert_eq!(older.0.lock().unwrap().len(), 4);
}

/// With a key of the build TMDB gives the film whole: a subscriber does not
/// get less than anybody else.
#[test]
fn an_older_service_takes_no_image_from_a_build_with_a_key() {
    let (s, older) = older_service();
    s.provider_says(
        FILM,
        json!({"id": 1, "images": {"backdrops": [
            {"file_path": "/plain.jpg", "width": 1920, "iso_639_1": null}]}}),
    );
    let film = s.tmdb(build()).details(MediaKind::Movie, 1).unwrap();
    assert_eq!(film.textless_backdrop(), Some("/plain.jpg"));
    assert_eq!(older.0.lock().unwrap().len(), 1);
}

struct Older(Mutex<Vec<Value>>);

impl ProxySender for Older {
    fn send(&self, body: &str) -> Result<HttpResponse, TransportError> {
        let q: Value = serde_json::from_str(body).unwrap();
        let known = q["params"].as_object().unwrap().keys().eq(["language"]);
        self.0.lock().unwrap().push(q);
        let (status, body) = if known {
            (200, json!({"id": 1, "title": "Фильм"}))
        } else {
            (400, json!({"error": "not_allowed"}))
        };
        Ok(HttpResponse {
            status,
            headers: vec![],
            body: body.to_string(),
        })
    }
}

fn older_service() -> (Stand, Arc<Older>) {
    let mut s = stand();
    let older = Arc::new(Older(Mutex::default()));
    s.route = Arc::new(ProxyRoute::new(older.clone(), s.clock.clone()));
    s.route.set_on(true);
    (s, older)
}

/// Signed out or turned off in the middle: what is asked then fails, to be
/// tried again; it is not a title TMDB does not know.
#[test]
fn a_way_that_closes_is_an_error_not_an_empty_answer() {
    let s = stand();
    let c = s.tmdb(Keys::none());
    assert!(c.usable());
    s.route.set_on(false);
    assert!(c.usable());
    assert_eq!(c.details(MediaKind::Movie, 1), Err(TmdbError::NoKey));
    assert!(!s.tmdb(Keys::none()).usable(), "a new client knows");
}

#[test]
fn the_own_key_always_wins() {
    let s = stand();
    s.provider_says(FILM, json!({"id": 1}));
    s.provider_says("/movies/1", json!({"name": "x"}));
    s.provider_says("/subtitles?tmdb_id=1", json!({"data": []}));
    let art = Target::Movie(1);
    let query = SearchQuery {
        tmdb_id: Some(1),
        ..Default::default()
    };
    s.tmdb(own()).details(MediaKind::Movie, 1).unwrap();
    s.fanart(own()).art(art, "ru").unwrap();
    s.subtitles(own(), None).search(&query).unwrap();
    assert!(s.service.asked().is_empty());
    assert_eq!(s.direct.requests().len(), 3);
}

#[test]
fn nothing_is_sent_without_kinolune_plus_or_the_switch() {
    for (plus, on) in [(false, true), (true, false)] {
        let mut s = stand();
        s.plus = plus;
        s.route.set_on(on);
        let c = s.tmdb(Keys::none());
        assert!(!c.usable());
        assert_eq!(c.details(MediaKind::Movie, 1), Err(TmdbError::NoKey));
        assert!(!s.fanart(Keys::none()).usable());
        let art = s.fanart(Keys::none()).art(Target::Movie(1), "ru");
        assert!(art.unwrap().is_empty());
        assert_eq!(
            s.subtitles(Keys::none(), None).download(1),
            Err(OpenSubtitlesError::NoKey)
        );
        assert!(s.service.asked().is_empty());
        assert!(s.direct.requests().is_empty());
    }
}

/// The share is used up, or the service is down: the key of the build goes
/// on as it does today.
#[test]
fn without_an_answer_the_key_of_the_build_goes_on() {
    for (status, retry, body) in [
        (429, "3600", json!({"error": "provider_quota"})),
        (429, "30", json!({"error": "rate_limited"})),
        (503, "5", json!({"error": "provider_busy"})),
        (502, "", json!({"error": "provider_failed"})),
        (0, "", Value::Null),
    ] {
        let s = stand();
        s.service.says(status, &[("retry-after", retry)], body);
        s.provider_says(FILM, json!({"id": 1}));
        s.provider_says(&FILM.replace("/1", "/2"), json!({"id": 2}));
        s.provider_says("/movies/1", json!({"name": "x"}));
        let before = s.clock.monotonic();
        let c = s.tmdb(build());
        c.details(MediaKind::Movie, 1).unwrap();
        c.details(MediaKind::Movie, 2).unwrap();
        // It is not asked in vain, and nobody waits for it.
        assert_eq!(s.service.asked().len(), 1, "{status}");
        assert_eq!(s.clock.monotonic(), before);
        s.fanart(build()).art(Target::Movie(1), "ru").unwrap();
        assert_eq!(s.direct.requests().len(), 3);
        // The build's key went to the provider, never to our service.
        assert!(!format!("{:?}", s.service.asked()).contains("build"));
    }
}

#[test]
fn without_any_key_the_app_is_told_why() {
    let s = stand();
    let quota = json!({"error": "provider_quota"});
    s.service.says(429, &[("retry-after", "86400")], quota);
    assert!(matches!(
        s.tmdb(Keys::none()).details(MediaKind::Movie, 1),
        Err(TmdbError::RateLimited { retry_after: Some(d), .. }) if d.as_secs() == 86_400
    ));
    assert!(matches!(
        s.fanart(Keys::none()).art(Target::Movie(1), "ru"),
        Err(FetchError::RateLimited { .. })
    ));
    let c = s.subtitles(Keys::none(), None);
    assert_eq!(
        c.download(1),
        Err(OpenSubtitlesError::QuotaExhausted {
            reset_time_utc: Some("2027-01-16T08:00:00Z".into())
        })
    );
    assert_eq!(c.quota().unwrap().remaining, Some(0));

    let s = stand();
    assert!(matches!(
        s.tmdb(Keys::none()).details(MediaKind::Movie, 1),
        Err(TmdbError::Transport(_))
    ));
    assert!(matches!(
        s.subtitles(Keys::none(), None).download(1),
        Err(OpenSubtitlesError::Transport(_))
    ));
    // Without a key nothing goes to a provider.
    assert!(s.direct.requests().is_empty());
}

#[test]
fn what_the_device_has_is_better_than_an_error() {
    let s = stand();
    s.service.says(200, &[], json!({"id": 1, "title": "x"}));
    let c = s.tmdb(Keys::none());
    c.details(MediaKind::Movie, 1).unwrap();
    s.clock.sleep(std::time::Duration::from_secs(40 * 86_400));
    s.service.says(503, &[], json!({"error": "provider_off"}));
    assert_eq!(
        c.details(MediaKind::Movie, 1).unwrap().title.as_deref(),
        Some("x")
    );
    assert_eq!(s.service.asked().len(), 2);
}

#[test]
fn subtitles_come_through_our_service() {
    let s = stand();
    let c = s.subtitles(build(), None);
    s.service.says(
        200,
        &[],
        json!({"data": [{"id": "9", "attributes": {"language": "ru",
            "files": [{"file_id": 77}]}}]}),
    );
    let found = c
        .search(&SearchQuery {
            tmdb_id: Some(603),
            languages: vec!["ru".into()],
            ..Default::default()
        })
        .unwrap();
    assert_eq!(found[0].files[0].file_id, 77);
    s.service.says(
        200,
        &[],
        json!({"link": "https://dl.example/77", "file_name": "Film.ass", "requests": 3,
            "remaining": 17, "reset_time_utc": "2027-01-16T00:00:00Z"}),
    );
    let link = c.download(77).unwrap();
    assert_eq!(link.link, "https://dl.example/77");
    let quota = c.quota().unwrap();
    assert_eq!(
        (quota.remaining, quota.allowed, quota.logged_in),
        (Some(17), Some(20), false)
    );
    assert_eq!(
        s.service.asked(),
        [
            json!({"provider": "opensubtitles", "path": "/subtitles",
                "params": {"languages": "ru", "tmdb_id": "603"}}),
            json!({"provider": "opensubtitles", "path": "/download",
                "params": {"file_id": "77"}}),
        ]
    );
    assert!(s.direct.requests().is_empty());
}

/// The share of downloads is one thing, searching another.
#[test]
fn a_search_goes_on_when_the_downloads_are_used_up() {
    let s = stand();
    let c = s.subtitles(Keys::none(), None);
    let quota = json!({"error": "provider_quota"});
    s.service.says(429, &[("retry-after", "36000")], quota);
    assert!(matches!(
        c.download(1),
        Err(OpenSubtitlesError::QuotaExhausted { .. })
    ));
    s.service.says(200, &[], json!({"data": []}));
    let query = SearchQuery {
        tmdb_id: Some(1),
        ..Default::default()
    };
    assert_eq!(c.search(&query), Ok(vec![]));
    assert_eq!(s.service.asked().len(), 2);
}

/// Somebody with an account at OpenSubtitles pays with their own
/// downloads, as before.
#[test]
fn a_download_with_the_own_account_stays_theirs() {
    let s = stand();
    let login = json!({"username": "me", "password": "pw"}).to_string();
    let post = |path: &str, body: &str, answer: Value| {
        s.direct.push(
            &format!("{path} {body}"),
            HttpResponse {
                status: 200,
                headers: vec![],
                body: answer.to_string(),
            },
        );
    };
    post("/login", &login, json!({"token": "jwt"}));
    let link = json!({"link": "https://dl.example/1", "remaining": 9});
    post("/download", r#"{"file_id":1}"#, link);
    let c = s.subtitles(build(), Account::new("me", "pw"));
    c.download(1).unwrap();
    assert!(c.quota().unwrap().logged_in);
    assert!(s.service.asked().is_empty());
}
