// SPDX-License-Identifier: MPL-2.0
//! TMDB v3 client (META-009).
//!
//! Everything goes through one path, [`TmdbClient::get_json`]:
//!
//! 1. **Cache** ([`ProviderCache`]): a fresh entry is returned without
//!    network. Keys are credential-free (`tmdb:/movie/1/credits?language=ru-RU`).
//! 2. **Key** ([`Keys`]): the user's key, else the project key. With no key
//!    the client serves a stale cache entry or fails with
//!    [`TmdbError::NoKey`]; the app keeps working on recognised names.
//!    Without a key of the user's own our service is asked first, for a
//!    subscriber who turned it on ([`TmdbClient::with_source`], SUB-014).
//! 3. **Rate limit** ([`RateLimiter`]): token bucket, by default 20 req/s
//!    with a burst of 20 — half of TMDB's published ~40 req/s.
//! 4. **Retries** ([`RetryPolicy`]): HTTP 429 → wait `Retry-After` (or
//!    exponential backoff), pause the whole client, retry; 5xx → the same.
//!    401 / 404 / other 4xx are not retried.
//! 5. On a network error or an exhausted retry budget a **stale** cache
//!    entry (younger than [`MAX_CACHE_AGE`], six months) is served instead.
//!
//! Terms (docs/legal/providers.md, TMDB): attribution
//! ([`attribution::TMDB`](crate::attribution::TMDB)), no caching beyond six
//! months ([`TmdbClient::purge_expired`] at startup), all data deleted when
//! the licence ends ([`TmdbClient::purge_all`]).
//!
//! The client is `Send + Sync`; methods take `&self` and block, so async
//! callers run them on a blocking pool. It also implements the core's
//! [`Provider`](pa_recognition::provider::Provider) — see [`provider`].

pub mod model;
pub mod provider;
pub mod titles;

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, RwLock};
use std::time::Duration;

use serde::de::DeserializeOwned;

use crate::cache::{CacheEntry, MAX_CACHE_AGE, ProviderCache};
use crate::clock::Clock;
use crate::http::{HttpRequest, HttpResponse, HttpTransport};
use crate::key::{KeySource, Keys};
use crate::key_source::{ApiKeySource, KeyChoice, Provider};
use crate::proxy::{Proxied, ProxyTrouble, age};
use crate::rate::{RateLimit, RateLimiter, RetryPolicy, parse_retry_after};

/// Details without their images, from a service older than the app, are
/// asked for again after this: it may know the whole question by then.
const WITHOUT_IMAGES: Duration = Duration::from_secs(24 * 3600);

pub use model::*;

/// Provider id in cache rows and neutral requests.
pub const PROVIDER: &str = "tmdb";

/// Production API base.
pub const DEFAULT_BASE_URL: &str = "https://api.themoviedb.org/3";

/// Image CDN base.
pub const IMAGE_BASE_URL: &str = "https://image.tmdb.org/t/p";

/// URL of an image (`size`: `w92`…`w780`, `original`).
pub fn image_url(size: &str, file_path: &str) -> String {
    format!("{IMAGE_BASE_URL}/{size}{file_path}")
}

/// How long responses stay fresh. Every value is capped at
/// [`MAX_CACHE_AGE`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CacheTtl {
    /// Searches and `/find`.
    pub search: Duration,
    /// Movies, ended series, collections, translations, titles, ids, images.
    pub stable: Duration,
    /// Series that still air (`Returning Series`, `In Production`, …).
    pub ongoing: Duration,
    /// Seasons and episode groups.
    pub tv_parts: Duration,
}

impl Default for CacheTtl {
    /// Research 03 §4.7: metadata 7–30 days, ongoing ~1 day.
    fn default() -> Self {
        const DAY: u64 = 24 * 3600;
        Self {
            search: Duration::from_secs(DAY),
            stable: Duration::from_secs(14 * DAY),
            ongoing: Duration::from_secs(DAY),
            tv_parts: Duration::from_secs(3 * DAY),
        }
    }
}

/// Client settings.
#[derive(Debug, Clone)]
pub struct TmdbConfig {
    /// API base URL.
    pub base_url: String,
    /// Language of titles and overviews (`ru-RU`, `en-US`).
    pub language: String,
    /// Include adult titles in searches (off; store builds must keep it off).
    pub include_adult: bool,
    /// Client-side rate limit.
    pub rate_limit: RateLimit,
    /// Retry policy for 429 and 5xx.
    pub retry: RetryPolicy,
    /// Freshness of cached responses.
    pub ttl: CacheTtl,
}

impl Default for TmdbConfig {
    fn default() -> Self {
        Self {
            base_url: DEFAULT_BASE_URL.to_owned(),
            language: "ru-RU".to_owned(),
            include_adult: false,
            rate_limit: RateLimit {
                burst: 20,
                per_second: 20.0,
            },
            retry: RetryPolicy::default(),
            ttl: CacheTtl::default(),
        }
    }
}

/// TMDB failures.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum TmdbError {
    /// Neither a user key nor a project key is configured.
    #[error("no TMDB API key configured")]
    NoKey,
    /// TMDB rejected the key (HTTP 401).
    #[error("TMDB rejected the API key")]
    Unauthorized,
    /// The resource does not exist (HTTP 404).
    #[error("not found on TMDB: {0}")]
    NotFound(String),
    /// Still HTTP 429 after all retries.
    #[error("TMDB rate limit: HTTP 429 after {attempts} attempts")]
    RateLimited {
        /// Requests made.
        attempts: u32,
        /// Last `Retry-After`.
        retry_after: Option<Duration>,
    },
    /// Other HTTP error.
    #[error("TMDB HTTP {status}: {message}")]
    Http {
        /// Status code.
        status: u16,
        /// TMDB `status_message` or a short description.
        message: String,
    },
    /// Network failure (no response at all).
    #[error("network error: {0}")]
    Transport(String),
    /// The response did not have the expected shape.
    #[error("unexpected TMDB response: {0}")]
    Decode(String),
}

/// Which TTL applies to a response.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum TtlClass {
    Search,
    Stable,
    /// TV details: ongoing or stable depending on `status`.
    TvDetails,
    TvParts,
}

/// The TMDB client. See the [module docs](self).
pub struct TmdbClient {
    config: TmdbConfig,
    keys: RwLock<Keys>,
    transport: Arc<dyn HttpTransport>,
    cache: Arc<dyn ProviderCache>,
    clock: Arc<dyn Clock>,
    limiter: RateLimiter,
    /// One request per cache key at a time (LIB-023).
    flight: crate::flight::InFlight,
    source: ApiKeySource,
    /// See [`TmdbClient::usable`].
    had_way: AtomicBool,
}

impl std::fmt::Debug for TmdbClient {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TmdbClient")
            .field("config", &self.config)
            .field("keys", &self.keys)
            .finish_non_exhaustive()
    }
}

impl TmdbClient {
    /// A client with injected transport, cache and clock.
    pub fn new(
        config: TmdbConfig,
        keys: Keys,
        transport: Arc<dyn HttpTransport>,
        cache: Arc<dyn ProviderCache>,
        clock: Arc<dyn Clock>,
    ) -> Self {
        let limiter = RateLimiter::new(config.rate_limit);
        Self {
            config,
            keys: RwLock::new(keys),
            transport,
            cache,
            clock,
            limiter,
            flight: crate::flight::InFlight::default(),
            source: ApiKeySource::local_free(),
            had_way: AtomicBool::new(false),
        }
    }

    /// Asks `source` about every request: it may lead through our service.
    pub fn with_source(mut self, source: ApiKeySource) -> Self {
        self.source = source;
        self
    }

    /// A live client: HTTPS via `ureq`, the system clock, the build's project
    /// key (if any) and the given cache.
    #[cfg(feature = "http")]
    pub fn live(config: TmdbConfig, user_key: Option<&str>, cache: Arc<dyn ProviderCache>) -> Self {
        Self::new(
            config,
            ApiKeySource::local_free().keys(Provider::Tmdb, user_key),
            Arc::new(crate::http::UreqTransport::new(crate::USER_AGENT)),
            cache,
            Arc::new(crate::clock::SystemClock::default()),
        )
    }

    /// Settings in use.
    pub fn config(&self) -> &TmdbConfig {
        &self.config
    }

    /// Sets or clears the user's own key ("свой ключ"); takes effect for the
    /// next request. Cached data stays valid: it does not depend on the key.
    pub fn set_user_key(&self, key: Option<&str>) {
        let mut keys = self.keys.write().unwrap_or_else(|e| e.into_inner());
        *keys = keys.clone().with_user_key(key);
    }

    /// Where the active key comes from; `None` when there is no key.
    pub fn key_source(&self) -> Option<KeySource> {
        let keys = self.keys.read().unwrap_or_else(|e| e.into_inner());
        keys.active().map(|(_, s)| s)
    }

    /// Requests have a way to go: a key, our service, or the user's own
    /// server that has the answers already ([`at_home`](Self::at_home)).
    /// With our service it stays true for
    /// this client when the way through our service closes later (signed
    /// out, turned off): what it is asked for then fails and is tried again,
    /// instead of counting as a title TMDB does not know.
    pub fn usable(&self) -> bool {
        let keys = self.keys.read().unwrap_or_else(|e| e.into_inner());
        match self.source.choose(Provider::Tmdb, &keys) {
            KeyChoice::Proxy => {
                self.had_way.store(true, Ordering::Relaxed);
                true
            }
            KeyChoice::Key(..) => true,
            KeyChoice::NoKey => self.had_way.load(Ordering::Relaxed) || self.cache.asks_further(),
        }
    }

    /// Only the user's own server can answer (SRV-036): there is no key. What
    /// it does not know fails with [`TmdbError::NoKey`], which says nothing
    /// about the title.
    pub fn at_home(&self) -> bool {
        let keys = self.keys.read().unwrap_or_else(|e| e.into_inner());
        self.source.choose(Provider::Tmdb, &keys) == KeyChoice::NoKey
            && !self.had_way.load(Ordering::Relaxed)
            && self.cache.asks_further()
    }

    /// This client with nobody to ask: it is not [`usable`](Self::usable).
    #[must_use]
    pub fn without_way(&self) -> Self {
        Self::new(
            self.config.clone(),
            Keys::none(),
            Arc::clone(&self.transport),
            Arc::new(crate::cache::NoCache),
            Arc::clone(&self.clock),
        )
    }

    /// Deletes cached TMDB responses older than six months (call at
    /// startup and periodically). Returns how many were removed.
    pub fn purge_expired(&self) -> usize {
        let cutoff = self
            .clock
            .unix_secs()
            .saturating_sub(MAX_CACHE_AGE.as_secs());
        self.cache.purge_older_than(cutoff).unwrap_or(0)
    }

    /// How long the next request would wait for the rate limit, and
    /// whether the provider asked for it (LIB-023: shown in the progress).
    pub fn waiting(&self) -> Option<crate::rate::Wait> {
        self.limiter.waiting(self.clock.as_ref())
    }

    /// Deletes all cached TMDB data (licence terminated, user opt-out).
    pub fn purge_all(&self) -> usize {
        self.cache.purge_provider(PROVIDER).unwrap_or(0)
    }

    // --- Endpoints -------------------------------------------------------

    /// `/search/movie`.
    pub fn search_movie(&self, query: &str, year: Option<u32>) -> Result<SearchPage, TmdbError> {
        let mut q = self.search_params(query);
        if let Some(y) = year {
            q.push(("year".into(), y.to_string()));
        }
        let mut page: SearchPage = self.get_json("/search/movie", q, TtlClass::Search)?;
        tag_kind(&mut page.results, MediaKind::Movie);
        Ok(page)
    }

    /// `/search/tv`; `year` filters by the first air date.
    pub fn search_tv(&self, query: &str, year: Option<u32>) -> Result<SearchPage, TmdbError> {
        let mut q = self.search_params(query);
        if let Some(y) = year {
            q.push(("first_air_date_year".into(), y.to_string()));
        }
        let mut page: SearchPage = self.get_json("/search/tv", q, TtlClass::Search)?;
        tag_kind(&mut page.results, MediaKind::Tv);
        Ok(page)
    }

    /// `/search/multi`: movies and series (people are dropped).
    pub fn search_multi(&self, query: &str) -> Result<SearchPage, TmdbError> {
        let mut page: SearchPage =
            self.get_json("/search/multi", self.search_params(query), TtlClass::Search)?;
        page.results.retain(|r| r.kind().is_some());
        Ok(page)
    }

    /// `/movie/{id}` or `/tv/{id}` in the configured language, with its
    /// textless images in the same request (BUG-260,
    /// [`Details::textless_backdrop`]).
    pub fn details(&self, kind: MediaKind, id: u64) -> Result<Details, TmdbError> {
        let class = match kind {
            MediaKind::Movie => TtlClass::Stable,
            MediaKind::Tv => TtlClass::TvDetails,
        };
        self.get_json(
            &format!("/{}/{id}", kind.as_str()),
            self.details_query(),
            class,
        )
    }

    /// `/tv/{id}` for the airing schedule (UI-057): a cached answer is used
    /// while fresh (a day for series that still air), but an expired one is
    /// never returned in place of a failed request, so the caller knows it
    /// is offline.
    pub fn tv_airing(&self, id: u64) -> Result<Details, TmdbError> {
        let path = format!("/tv/{id}");
        let body = self.get_body_with(&path, self.details_query(), TtlClass::TvDetails, false)?;
        serde_json::from_str(&body).map_err(|e| TmdbError::Decode(format!("{path}: {e}")))
    }

    /// `/{kind}/{id}/translations`: titles and overviews in every language
    /// (e.g. `ru-RU` via [`Translations::find`]).
    pub fn translations(&self, kind: MediaKind, id: u64) -> Result<Translations, TmdbError> {
        let path = format!("/{}/{id}/translations", kind.as_str());
        self.get_json(&path, Vec::new(), TtlClass::Stable)
    }

    /// `/{kind}/{id}/alternative_titles` (all countries).
    pub fn alternative_titles(
        &self,
        kind: MediaKind,
        id: u64,
    ) -> Result<AlternativeTitles, TmdbError> {
        let path = format!("/{}/{id}/alternative_titles", kind.as_str());
        self.get_json(&path, Vec::new(), TtlClass::Stable)
    }

    /// The titles of a work in every language TMDB knows: translations and
    /// alternative titles, each once; a missing list is no titles.
    pub fn other_titles(&self, kind: MediaKind, id: u64) -> Result<Vec<String>, TmdbError> {
        fn known<T>(answer: Result<T, TmdbError>) -> Result<Option<T>, TmdbError> {
            match answer {
                Ok(v) => Ok(Some(v)),
                Err(TmdbError::NotFound(_)) => Ok(None),
                Err(e) => Err(e),
            }
        }
        let translations = known(self.translations(kind, id))?;
        let alternative = known(self.alternative_titles(kind, id))?;
        let mut out: Vec<String> = Vec::new();
        let translated = translations.iter().flat_map(|t| &t.translations);
        for title in translated.filter_map(|t| t.data.title.as_deref()).chain(
            alternative
                .iter()
                .flat_map(|a| &a.titles)
                .map(|t| &*t.title),
        ) {
            let title = title.trim();
            if !title.is_empty() && !out.iter().any(|x| x == title) {
                out.push(title.to_owned());
            }
        }
        Ok(out)
    }

    /// `/{kind}/{id}/external_ids` (IMDb, TVDB, Wikidata).
    pub fn external_ids(&self, kind: MediaKind, id: u64) -> Result<ExternalIds, TmdbError> {
        let path = format!("/{}/{id}/external_ids", kind.as_str());
        self.get_json(&path, Vec::new(), TtlClass::Stable)
    }

    /// `/{kind}/{id}/images`: images in the configured language, English
    /// and textless ones.
    pub fn images(&self, kind: MediaKind, id: u64) -> Result<Images, TmdbError> {
        let lang = self.config.language.split('-').next().unwrap_or("en");
        let mut langs = vec![lang, "en", "null"];
        langs.dedup();
        let q = vec![("include_image_language".into(), langs.join(","))];
        self.get_json(
            &format!("/{}/{id}/images", kind.as_str()),
            q,
            TtlClass::Stable,
        )
    }

    /// `/{kind}/{id}/credits`: cast and crew, characters in the configured
    /// language (UI-009).
    pub fn credits(&self, kind: MediaKind, id: u64) -> Result<Credits, TmdbError> {
        let path = format!("/{}/{id}/credits", kind.as_str());
        self.get_json(&path, self.lang(), TtlClass::Stable)
    }

    /// `/{kind}/{id}/videos` in `languages` (TMDB
    /// `include_video_language`, e.g. `ru,ja,en,null`), as the raw JSON
    /// body: `pa-trailers` reads and ranks it (UI-036).
    pub fn videos(&self, kind: MediaKind, id: u64, languages: &str) -> Result<String, TmdbError> {
        let path = format!("/{}/{id}/videos", kind.as_str());
        let q = vec![("include_video_language".into(), languages.to_owned())];
        self.get_body(&path, q, TtlClass::Stable)
    }

    /// Certifications of a movie (`/movie/{id}/release_dates`) or series
    /// (`/tv/{id}/content_ratings`) as `(country, certification)` pairs,
    /// one per country (LIB-012). Of a movie's releases in a country the
    /// theatrical one wins, then the first certified one.
    pub fn certifications(
        &self,
        kind: MediaKind,
        id: u64,
    ) -> Result<Vec<(String, String)>, TmdbError> {
        let path = format!(
            "/{}/{id}/{}",
            kind.as_str(),
            match kind {
                MediaKind::Movie => "release_dates",
                MediaKind::Tv => "content_ratings",
            }
        );
        Ok(match kind {
            MediaKind::Movie => {
                let r: ReleaseDates = self.get_json(&path, Vec::new(), TtlClass::Stable)?;
                r.results
                    .into_iter()
                    .filter_map(|c| {
                        let mut certified: Vec<&Release> = c
                            .release_dates
                            .iter()
                            .filter(|d| !d.certification.trim().is_empty())
                            .collect();
                        certified.sort_by_key(|d| d.release_type != 3);
                        let cert = certified.first()?.certification.trim().to_owned();
                        Some((c.iso_3166_1, cert))
                    })
                    .collect()
            }
            MediaKind::Tv => {
                let r: ContentRatings = self.get_json(&path, Vec::new(), TtlClass::Stable)?;
                r.results
                    .into_iter()
                    .filter(|c| !c.rating.trim().is_empty())
                    .map(|c| (c.iso_3166_1, c.rating.trim().to_owned()))
                    .collect()
            }
        })
    }

    /// `/collection/{id}`.
    pub fn collection(&self, id: u64) -> Result<Collection, TmdbError> {
        let mut c: Collection =
            self.get_json(&format!("/collection/{id}"), self.lang(), TtlClass::Stable)?;
        tag_kind(&mut c.parts, MediaKind::Movie);
        Ok(c)
    }

    /// `/tv/{id}/season/{n}`.
    pub fn season(&self, tv_id: u64, season: u32) -> Result<Season, TmdbError> {
        let path = format!("/tv/{tv_id}/season/{season}");
        self.get_json(&path, self.lang(), TtlClass::TvParts)
    }

    /// `/tv/{id}/episode_groups`: alternative orderings (absolute, DVD, …).
    pub fn episode_groups(&self, tv_id: u64) -> Result<EpisodeGroupList, TmdbError> {
        let path = format!("/tv/{tv_id}/episode_groups");
        self.get_json(&path, Vec::new(), TtlClass::TvParts)
    }

    /// `/tv/episode_group/{id}`: one ordering with its episodes.
    pub fn episode_group(&self, group_id: &str) -> Result<EpisodeGroup, TmdbError> {
        if group_id.is_empty() || !group_id.chars().all(|c| c.is_ascii_alphanumeric()) {
            return Err(TmdbError::NotFound(format!("episode group {group_id:?}")));
        }
        let path = format!("/tv/episode_group/{group_id}");
        self.get_json(&path, self.lang(), TtlClass::TvParts)
    }

    /// `/find/{id}`: TMDB entries for an IMDb / TVDB / Wikidata id.
    pub fn find(
        &self,
        external_id: &str,
        source: ExternalSource,
    ) -> Result<FindResults, TmdbError> {
        if external_id.is_empty() || !external_id.chars().all(|c| c.is_ascii_alphanumeric()) {
            return Err(TmdbError::NotFound(format!("external id {external_id:?}")));
        }
        let mut q = self.lang();
        q.push(("external_source".into(), source.as_str().into()));
        let mut found: FindResults =
            self.get_json(&format!("/find/{external_id}"), q, TtlClass::Search)?;
        tag_kind(&mut found.movie_results, MediaKind::Movie);
        tag_kind(&mut found.tv_results, MediaKind::Tv);
        Ok(found)
    }

    // --- Plumbing --------------------------------------------------------

    fn lang(&self) -> Vec<(String, String)> {
        vec![("language".into(), self.config.language.clone())]
    }

    /// Query of the details of a title.
    fn details_query(&self) -> Vec<(String, String)> {
        let mut q = self.lang();
        q.push(("append_to_response".into(), "images".into()));
        q.push(("include_image_language".into(), "null".into()));
        q
    }

    fn search_params(&self, query: &str) -> Vec<(String, String)> {
        let mut q = self.lang();
        q.push(("query".into(), query.trim().to_owned()));
        q.push((
            "include_adult".into(),
            self.config.include_adult.to_string(),
        ));
        q
    }

    /// GET `path` with `query`, through cache, key, rate limit and retries,
    /// and decode the JSON body.
    pub(crate) fn get_json<T: DeserializeOwned>(
        &self,
        path: &str,
        query: Vec<(String, String)>,
        class: TtlClass,
    ) -> Result<T, TmdbError> {
        let body = self.get_body(path, query, class)?;
        serde_json::from_str(&body).map_err(|e| TmdbError::Decode(format!("{path}: {e}")))
    }

    pub(crate) fn get_body(
        &self,
        path: &str,
        query: Vec<(String, String)>,
        class: TtlClass,
    ) -> Result<String, TmdbError> {
        self.get_body_with(path, query, class, true)
    }

    /// [`get_body`](Self::get_body); with `stale_ok == false` a network
    /// failure is an error even when an expired cached body exists.
    fn get_body_with(
        &self,
        path: &str,
        query: Vec<(String, String)>,
        class: TtlClass,
        stale_ok: bool,
    ) -> Result<String, TmdbError> {
        let mut request = HttpRequest {
            base: self.config.base_url.trim_end_matches('/').to_owned(),
            path: path.to_owned(),
            query,
            headers: vec![("accept".into(), "application/json".into())],
        };
        let cache_key = format!("{PROVIDER}:{}", request.canonical());
        let now = self.clock.unix_secs();
        // Before BUG-260 details were asked for and stored without images:
        // that answer still helps when there is no new one.
        let earlier = request
            .query
            .iter()
            .any(|(k, _)| k == "append_to_response")
            .then(|| {
                let mut earlier = request.clone();
                earlier
                    .query
                    .retain(|(k, _)| k != "append_to_response" && k != "include_image_language");
                earlier
            });
        let earlier_key = earlier
            .as_ref()
            .map(|r| format!("{PROVIDER}:{}", r.canonical()));
        let cached = self.cache.get(&cache_key).ok().flatten();
        if let Some(entry) = &cached
            && entry.is_fresh(now)
        {
            return Ok(entry.body.clone());
        }
        // Another thread asking the same: wait for its answer in the cache.
        let _ticket = self.flight.enter(&cache_key);
        let cached = match self.cache.get(&cache_key).ok().flatten() {
            Some(entry) if entry.is_fresh(self.clock.unix_secs()) => return Ok(entry.body),
            fresher => fresher.or(cached),
        };
        let stale = cached
            .or_else(|| self.cache.get(&earlier_key?).ok().flatten())
            .filter(|e| stale_ok && e.is_usable(now))
            .map(|e| e.body);

        let keys = self.keys.read().unwrap_or_else(|e| e.into_inner()).clone();
        let mut trouble = None;
        if let Some(route) = self.source.proxy(Provider::Tmdb, &keys) {
            let patient = keys.active().is_none();
            let mut said = route.ask(Provider::Tmdb, &request, patient);
            // Our service may be older than this app and know the details
            // of a title only without their images. With a key of the build
            // TMDB itself gives them whole.
            let mut most = MAX_CACHE_AGE;
            if patient
                && said == Proxied::No(ProxyTrouble::Unknown)
                && let Some(plain) = &earlier
            {
                said = route.ask(Provider::Tmdb, plain, patient);
                most = WITHOUT_IMAGES;
            }
            match said {
                Proxied::Answer(r) if r.status == 200 => {
                    return Ok(self.keep(&cache_key, class, most, r));
                }
                Proxied::Answer(r) => return Err(http_error(&request, &r)),
                Proxied::No(why) => trouble = Some(why),
            }
        }
        let secret = match (keys.active(), trouble) {
            (Some((key, _)), _) => key.clone(),
            (None, why) => {
                return stale.ok_or(match why {
                    None => TmdbError::NoKey,
                    Some(ProxyTrouble::Quota { until_unix, .. }) => TmdbError::RateLimited {
                        attempts: 1,
                        retry_after: Some(Duration::from_secs(until_unix.saturating_sub(now))),
                    },
                    Some(_) => TmdbError::Transport("the Kinolune+ service does not answer".into()),
                });
            }
        };
        if secret.is_bearer_token() {
            request.headers.push((
                "authorization".into(),
                format!("Bearer {}", secret.expose()),
            ));
        } else {
            request
                .query
                .push(("api_key".into(), secret.expose().to_owned()));
        }

        self.limiter.acquire(self.clock.as_ref());
        // BUG-902: another device may have brought the answer while this one
        // stood in the queue.
        if let Some(entry) = self.cache.get(&cache_key).ok().flatten()
            && entry.is_fresh(self.clock.unix_secs())
        {
            return Ok(entry.body);
        }
        match self.send_with_retries(&request) {
            Ok(response) => Ok(self.keep(&cache_key, class, MAX_CACHE_AGE, response)),
            Err(e @ (TmdbError::Transport(_) | TmdbError::RateLimited { .. })) => {
                stale.ok_or_else(|| redact(e, secret.expose()))
            }
            Err(TmdbError::Http { status, message }) if status >= 500 => {
                stale.ok_or(TmdbError::Http { status, message })
            }
            Err(e) => Err(redact(e, secret.expose())),
        }
    }

    /// Caches an answer for `most` at most and returns its body. Its life
    /// starts when TMDB gave it, not when our service passed it on.
    fn keep(
        &self,
        cache_key: &str,
        class: TtlClass,
        most: Duration,
        mut response: HttpResponse,
    ) -> String {
        if let Some(body) = keep_textless_backdrop(&response.body) {
            response.body = body;
        }
        let ttl = self.ttl_for(class, &response.body).min(most);
        let age = age(&response);
        let entry = CacheEntry::received(response.body, self.clock.unix_secs(), age, ttl);
        // A cache write failure must not fail the request.
        let _ = self.cache.put(PROVIDER, cache_key, &entry);
        entry.body
    }

    /// The caller has the token of the first attempt.
    fn send_with_retries(&self, request: &HttpRequest) -> Result<HttpResponse, TmdbError> {
        let policy = self.config.retry;
        let mut retry = 0;
        loop {
            if retry > 0 {
                self.limiter.acquire(self.clock.as_ref());
            }
            let response = self
                .transport
                .get(request)
                .map_err(|e| TmdbError::Transport(e.0))?;
            let status = response.status;
            if (200..300).contains(&status) {
                return Ok(response);
            }
            let retryable = status == 429 || matches!(status, 500 | 502 | 503 | 504);
            if !retryable {
                return Err(http_error(request, &response));
            }
            let retry_after = parse_retry_after(response.header("retry-after"));
            if retry >= policy.max_retries {
                return Err(if status == 429 {
                    TmdbError::RateLimited {
                        attempts: retry + 1,
                        retry_after,
                    }
                } else {
                    http_error(request, &response)
                });
            }
            let delay = policy.delay(retry, retry_after);
            if status == 429 {
                // Everyone waits, not only this caller.
                self.limiter.pause_for(self.clock.as_ref(), delay);
            } else {
                self.clock.sleep(delay);
            }
            retry += 1;
        }
    }

    fn ttl_for(&self, class: TtlClass, body: &str) -> Duration {
        let ttl = &self.config.ttl;
        match class {
            TtlClass::Search => ttl.search,
            TtlClass::Stable => ttl.stable,
            TtlClass::TvParts => ttl.tv_parts,
            TtlClass::TvDetails => {
                let ongoing = serde_json::from_str::<Details>(body)
                    .map(|d| d.is_ongoing())
                    .unwrap_or(true);
                if ongoing { ttl.ongoing } else { ttl.stable }
            }
        }
    }
}

/// The details of a title with its [`Details::textless_backdrop`] as the
/// only image: a well-known film has hundreds, and the answer stays in the
/// cache for months. `None`: not such an answer.
fn keep_textless_backdrop(body: &str) -> Option<String> {
    if !body.contains("\"images\"") {
        return None;
    }
    let mut value: serde_json::Value = serde_json::from_str(body).ok()?;
    let details: Details = serde_json::from_str(body).ok()?;
    let shown = details.textless_backdrop();
    let kept = value
        .get("images")?
        .get("backdrops")?
        .as_array()?
        .iter()
        .find(|b| shown.is_some_and(|path| b["file_path"] == path))
        .cloned();
    value["images"] = serde_json::json!({ "backdrops": Vec::from_iter(kept) });
    Some(value.to_string())
}

fn tag_kind(results: &mut [SearchResult], kind: MediaKind) {
    for r in results {
        r.media_type.get_or_insert_with(|| kind.as_str().to_owned());
    }
}

fn http_error(request: &HttpRequest, response: &HttpResponse) -> TmdbError {
    #[derive(serde::Deserialize)]
    struct Status {
        status_message: Option<String>,
    }
    let message = serde_json::from_str::<Status>(&response.body)
        .ok()
        .and_then(|s| s.status_message)
        .unwrap_or_else(|| format!("HTTP {}", response.status));
    match response.status {
        401 => TmdbError::Unauthorized,
        404 => TmdbError::NotFound(request.path.clone()),
        status => TmdbError::Http { status, message },
    }
}

/// Removes the key from error text (a transport may quote the URL).
fn redact(e: TmdbError, secret: &str) -> TmdbError {
    let clean = |s: String| s.replace(secret, "<redacted>");
    match e {
        TmdbError::Transport(m) => TmdbError::Transport(clean(m)),
        TmdbError::Http { status, message } => TmdbError::Http {
            status,
            message: clean(message),
        },
        TmdbError::Decode(m) => TmdbError::Decode(clean(m)),
        other => other,
    }
}
