// SPDX-License-Identifier: MPL-2.0
//! AcoustID web service client (MUS-017): the MusicBrainz recordings, and
//! the releases and track positions they are on, that an audio fingerprint
//! (Chromaprint) belongs to.
//!
//! **Only with the user's consent**: the caller (`pa-catalog`, «Распознавать
//! музыку по звуку», off by default) decides whether anything is sent; this
//! client only sends what it is asked to. A lookup sends the fingerprint
//! of the first two minutes of a file and its duration — never the file,
//! its name or its path.
//!
//! **Rules** (docs/legal/providers.md, AcoustID):
//! - an *application* key (`client`) is required. The project key is read
//!   at build time ([`Keys::acoustid_from_build`]: `PA_ACOUSTID_APP_KEY`,
//!   never in git); a person may register their own application and enter
//!   its key, which then wins. Without any key the client is off
//!   ([`AcoustIdError::NoKey`]) and nothing is sent;
//! - at most **three requests per second** ([`AcoustIdConfig::rate_limit`]);
//! - data is CC BY-SA 3.0 (the AcoustID ↔ MusicBrainz mapping is CC0): the
//!   "About" screen credits AcoustID ([`crate::attribution`]).
//!
//! The key never enters cache keys or recordings: requests go through the
//! shared pipeline ([`fetch`](crate::fetch)) without it, and a thin
//! transport wrapper adds `client=` right before sending.

use std::sync::Arc;
use std::time::Duration;

use serde::Deserialize;

use crate::cache::{MAX_CACHE_AGE, ProviderCache};
use crate::clock::Clock;
use crate::fetch::{FetchError, Fetcher, Hooks};
use crate::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::key::{ApiKey, KeySource, Keys};
use crate::rate::{RateLimit, RateLimiter, RetryPolicy};

/// Provider id in cache rows.
pub const PROVIDER: &str = "acoustid";

/// Production API base.
pub const DEFAULT_BASE_URL: &str = "https://api.acoustid.org/v2";

/// What a lookup asks for: recordings with their releases and the track
/// positions on every medium.
pub const META: &str = "recordings releases tracks";

/// Client settings.
#[derive(Debug, Clone)]
pub struct AcoustIdConfig {
    /// API base URL.
    pub base_url: String,
    /// `User-Agent` of every request.
    pub user_agent: String,
    /// Client-side rate limit: three requests per second, no burst.
    pub rate_limit: RateLimit,
    /// Retry policy for 503 and 429.
    pub retry: RetryPolicy,
    /// Freshness of cached answers.
    pub ttl: Duration,
}

impl Default for AcoustIdConfig {
    fn default() -> Self {
        Self {
            base_url: DEFAULT_BASE_URL.to_owned(),
            user_agent: crate::USER_AGENT.to_owned(),
            rate_limit: RateLimit {
                burst: 1,
                per_second: 3.0,
            },
            retry: RetryPolicy::default(),
            ttl: Duration::from_secs(30 * 24 * 3600),
        }
    }
}

/// Failures of [`AcoustIdClient::lookup`].
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum AcoustIdError {
    /// Neither a project key nor the user's own key: nothing was sent.
    #[error("no AcoustID key")]
    NoKey,
    /// The request failed.
    #[error(transparent)]
    Fetch(#[from] FetchError),
}

/// The AcoustID client. `Send + Sync`; methods take `&self` and block.
pub struct AcoustIdClient {
    config: AcoustIdConfig,
    keys: Keys,
    fetcher: Fetcher,
}

impl std::fmt::Debug for AcoustIdClient {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AcoustIdClient")
            .field("config", &self.config)
            .field("keys", &self.keys)
            .finish_non_exhaustive()
    }
}

/// Adds the application key (`client=`) to every request it sends, after
/// the pipeline has computed its cache key.
struct WithKey {
    inner: Arc<dyn HttpTransport>,
    key: Option<ApiKey>,
}

impl WithKey {
    fn keyed(&self, request: &HttpRequest) -> HttpRequest {
        let mut request = request.clone();
        if let Some(key) = &self.key {
            request
                .query
                .insert(0, ("client".to_owned(), key.expose().to_owned()));
        }
        request
    }
}

impl HttpTransport for WithKey {
    fn get(&self, request: &HttpRequest) -> Result<HttpResponse, TransportError> {
        self.inner.get(&self.keyed(request))
    }

    fn post_json(&self, request: &HttpRequest, body: &str) -> Result<HttpResponse, TransportError> {
        self.inner.post_json(&self.keyed(request), body)
    }

    fn post_bytes(
        &self,
        request: &HttpRequest,
        content_type: &str,
        body: &[u8],
    ) -> Result<HttpResponse, TransportError> {
        self.inner
            .post_bytes(&self.keyed(request), content_type, body)
    }
}

impl AcoustIdClient {
    /// A client with `keys` and injected transport, cache and clock.
    pub fn new(
        config: AcoustIdConfig,
        keys: Keys,
        transport: Arc<dyn HttpTransport>,
        cache: Arc<dyn ProviderCache>,
        clock: Arc<dyn Clock>,
    ) -> Self {
        let key = keys.active().map(|(k, _)| k.clone());
        Self {
            fetcher: Fetcher {
                provider: PROVIDER,
                transport: Arc::new(WithKey {
                    inner: transport,
                    key,
                }),
                cache,
                clock,
                limiter: RateLimiter::new(config.rate_limit),
                retry: config.retry,
                flight: Default::default(),
            },
            keys,
            config,
        }
    }

    /// A live client: HTTPS via `ureq`, the system clock, the build's
    /// project key and the user's own application key, if any.
    #[cfg(feature = "http")]
    pub fn live(
        config: AcoustIdConfig,
        user_key: Option<&str>,
        cache: Arc<dyn ProviderCache>,
    ) -> Self {
        let transport = crate::http::UreqTransport::new(&config.user_agent);
        Self::new(
            config,
            Keys::acoustid_from_build().with_user_key(user_key),
            Arc::new(transport),
            cache,
            Arc::new(crate::clock::SystemClock::default()),
        )
    }

    /// Settings in use.
    pub fn config(&self) -> &AcoustIdConfig {
        &self.config
    }

    /// Where the key comes from; `None`: no key, the client is off.
    pub fn key_source(&self) -> Option<KeySource> {
        self.keys.active().map(|(_, s)| s)
    }

    /// Deletes all cached AcoustID answers.
    pub fn purge_all(&self) -> usize {
        self.fetcher.purge_all()
    }

    /// `/lookup`: the AcoustID tracks matching `fingerprint` (compressed,
    /// URL-safe base64, as `fpcalc` prints it) of a file lasting
    /// `duration_secs`, best first, with their recordings, releases and
    /// track positions. Empty when AcoustID knows nothing like it.
    pub fn lookup(
        &self,
        fingerprint: &str,
        duration_secs: u32,
    ) -> Result<Vec<LookupResult>, AcoustIdError> {
        if self.keys.active().is_none() {
            return Err(AcoustIdError::NoKey);
        }
        let request = HttpRequest {
            base: self.config.base_url.trim_end_matches('/').to_owned(),
            path: "/lookup".to_owned(),
            query: vec![
                ("duration".into(), duration_secs.to_string()),
                ("fingerprint".into(), fingerprint.trim().to_owned()),
                ("format".into(), "json".into()),
                ("meta".into(), META.into()),
            ],
            headers: vec![
                ("accept".into(), "application/json".into()),
                ("user-agent".into(), self.config.user_agent.clone()),
            ],
        };
        let body = self.fetcher.fetch(
            &request,
            None,
            &AcoustIdHooks {
                ttl: self.config.ttl,
            },
        )?;
        let answer: LookupResponse = serde_json::from_str(&body)
            .map_err(|e| FetchError::Decode(format!("AcoustID /lookup: {e}")))?;
        let mut results = answer.results;
        results.sort_by(|a, b| b.score.total_cmp(&a.score).then(a.id.cmp(&b.id)));
        Ok(results)
    }
}

struct AcoustIdHooks {
    ttl: Duration,
}

impl Hooks for AcoustIdHooks {
    fn error_message(&self, response: &HttpResponse) -> Option<String> {
        let v: serde_json::Value = serde_json::from_str(&response.body).ok()?;
        v.get("error")?.get("message")?.as_str().map(str::to_owned)
    }

    fn check_ok(&self, body: &str) -> Result<(), FetchError> {
        let v: serde_json::Value = serde_json::from_str(body)
            .map_err(|e| FetchError::Decode(format!("AcoustID /lookup: {e}")))?;
        match v.get("status").and_then(serde_json::Value::as_str) {
            Some("ok") => Ok(()),
            _ => Err(FetchError::Http {
                provider: PROVIDER,
                status: 200,
                message: v
                    .get("error")
                    .and_then(|e| e.get("message"))
                    .and_then(serde_json::Value::as_str)
                    .unwrap_or("status is not ok")
                    .to_owned(),
            }),
        }
    }

    fn ttl(&self, _body: &str) -> Duration {
        self.ttl.min(MAX_CACHE_AGE)
    }
}

// --- Response shapes -----------------------------------------------------

/// `/lookup` answer.
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct LookupResponse {
    /// `ok` or `error`.
    pub status: String,
    /// Matching AcoustID tracks.
    pub results: Vec<LookupResult>,
}

/// One AcoustID track (a cluster of fingerprints) and its recordings.
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct LookupResult {
    /// AcoustID track id (UUID).
    pub id: String,
    /// How well the fingerprint matches, 0–1.
    pub score: f64,
    /// MusicBrainz recordings linked to it (none for unlinked tracks).
    pub recordings: Vec<Recording>,
}

/// A credited artist.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct Artist {
    /// Artist MBID.
    pub id: String,
    /// Credited name.
    pub name: String,
    /// Text after this name (`" & "`, `" feat. "`).
    pub joinphrase: String,
}

/// Names of a credit, main artist first.
pub fn artist_names(artists: &[Artist]) -> Vec<String> {
    artists
        .iter()
        .map(|a| a.name.trim())
        .filter(|n| !n.is_empty())
        .map(str::to_owned)
        .collect()
}

/// A MusicBrainz recording.
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Recording {
    /// Recording MBID.
    pub id: String,
    /// Title.
    pub title: String,
    /// Length in seconds.
    pub duration: Option<f64>,
    /// Credit.
    pub artists: Vec<Artist>,
    /// Releases with this recording.
    pub releases: Vec<Release>,
}

/// A date as AcoustID gives it.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct PartialDate {
    /// Year.
    pub year: Option<u16>,
    /// Month.
    pub month: Option<u8>,
    /// Day.
    pub day: Option<u8>,
}

/// A MusicBrainz release with the media the recording is on.
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Release {
    /// Release MBID.
    pub id: String,
    /// Title.
    pub title: String,
    /// Release credit (empty: the recording's).
    pub artists: Vec<Artist>,
    /// Country code.
    pub country: Option<String>,
    /// Release date.
    pub date: Option<PartialDate>,
    /// Tracks on all media.
    pub track_count: Option<u32>,
    /// Number of media (discs).
    pub medium_count: Option<u32>,
    /// The media holding this recording, with its position there.
    pub mediums: Vec<Medium>,
}

/// One medium (disc) of a release.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct Medium {
    /// Disc number, from 1.
    pub position: u32,
    /// Tracks on this medium.
    pub track_count: u32,
    /// `CD`, `Digital Media`, `12" Vinyl`…
    pub format: String,
    /// The recording's tracks on this medium.
    pub tracks: Vec<Track>,
}

/// A track of a medium.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct Track {
    /// Track MBID.
    pub id: String,
    /// Number on the medium, from 1.
    pub position: u32,
    /// Title on this release.
    pub title: String,
    /// Track credit (empty: the recording's).
    pub artists: Vec<Artist>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cache::MemoryCache;
    use crate::clock::ManualClock;
    use crate::replay::ReplayTransport;

    const ANSWER: &str = r#"{"status":"ok","results":[
        {"id":"a1","score":0.6,"recordings":[]},
        {"id":"a2","score":0.97,"recordings":[{"id":"r1","title":"Song","duration":201,
          "artists":[{"id":"ar","name":"Band"}],
          "releases":[{"id":"rel","title":"Album","track_count":10,"medium_count":1,
            "date":{"year":2001},
            "mediums":[{"position":1,"track_count":10,"format":"CD",
              "tracks":[{"id":"t","position":4,"title":"Song"}]}]}]}]}]}"#;

    fn client(keys: Keys, transport: Arc<ReplayTransport>) -> AcoustIdClient {
        AcoustIdClient::new(
            AcoustIdConfig::default(),
            keys,
            transport,
            Arc::new(MemoryCache::default()),
            Arc::new(ManualClock::at_unix(1_800_000_000)),
        )
    }

    /// The request as the transport sees it: with the key, which only the
    /// pipeline's cache key leaves out.
    fn canonical(key: &str, fp: &str, duration: u32) -> String {
        format!(
            "/lookup?client={key}&duration={duration}&fingerprint={fp}&format=json&meta=recordings%20releases%20tracks"
        )
    }

    #[test]
    fn lookup_sends_the_key_but_never_caches_it() {
        let t = Arc::new(ReplayTransport::default());
        t.push(
            &canonical("secret", "AQAA", 201),
            HttpResponse {
                status: 200,
                headers: vec![],
                body: ANSWER.into(),
            },
        );
        let c = client(Keys::none().with_project_key(Some("secret")), t.clone());
        let found = c.lookup("AQAA", 201).unwrap();
        // Best first.
        assert_eq!(found[0].id, "a2");
        let rel = &found[0].recordings[0].releases[0];
        assert_eq!(
            (rel.mediums[0].tracks[0].position, rel.date.unwrap().year),
            (4, Some(2001))
        );
        let sent = t.requests();
        assert_eq!(sent.len(), 1);
        assert!(sent[0].query.contains(&("client".into(), "secret".into())));
        // Second lookup: from the cache, without the network.
        c.lookup("AQAA", 201).unwrap();
        assert_eq!(t.requests().len(), 1);
    }

    #[test]
    fn without_a_key_nothing_is_sent() {
        let t = Arc::new(ReplayTransport::default());
        let c = client(Keys::none(), t.clone());
        assert_eq!(c.key_source(), None);
        assert_eq!(c.lookup("AQAA", 10), Err(AcoustIdError::NoKey));
        assert!(t.requests().is_empty());
    }

    #[test]
    fn the_users_key_wins_and_errors_are_read() {
        let t = Arc::new(ReplayTransport::default());
        t.push(
            &canonical("mine", "AQAB", 5),
            HttpResponse {
                status: 400,
                headers: vec![],
                body: r#"{"status":"error","error":{"code":4,"message":"invalid API key"}}"#.into(),
            },
        );
        let c = client(
            Keys::none()
                .with_project_key(Some("project"))
                .with_user_key(Some("mine")),
            t.clone(),
        );
        assert_eq!(c.key_source(), Some(KeySource::User));
        let err = c.lookup("AQAB", 5).unwrap_err();
        assert!(err.to_string().contains("invalid API key"), "{err}");
        assert!(
            t.requests()[0]
                .query
                .contains(&("client".into(), "mine".into()))
        );
    }
}
