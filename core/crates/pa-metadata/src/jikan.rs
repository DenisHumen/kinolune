// SPDX-License-Identifier: MPL-2.0
//! Jikan client (META-041): MyAnimeList anime by title, for the title
//! cascade — the MAL id and the English, romaji and Japanese names of an
//! anime another database did not find by its transliterated title.
//!
//! Requests are plain `GET`s through the shared pipeline
//! ([`fetch`](crate::fetch)): cache → rate limit → retries → stale fallback.
//!
//! **Rules** (<https://docs.api.jikan.moe/>, docs/legal/providers.md):
//! - no key; **3 requests a second and 60 a minute** — the default bucket
//!   ([`RateLimit::per_minute`]`(60, 2)`) stays under both;
//! - Jikan is an unofficial API over MyAnimeList (not affiliated with
//!   MAL); the project does not use it by default — the client exists, a
//!   run uses it only when it is given one;
//! - searches ask for `sfw=true` unless [`JikanConfig::include_adult`];
//! - only the searched title leaves the device.

use std::sync::Arc;
use std::time::Duration;

use serde::Deserialize;

use crate::cache::{MAX_CACHE_AGE, ProviderCache};
use crate::clock::Clock;
use crate::fetch::{FetchError, Fetcher, Hooks};
use crate::http::{HttpRequest, HttpResponse, HttpTransport};
use crate::rate::{RateLimit, RateLimiter, RetryPolicy};

/// Provider id in cache rows.
pub const PROVIDER: &str = "jikan";

/// Production API base.
pub const DEFAULT_BASE_URL: &str = "https://api.jikan.moe/v4";

/// Client settings.
#[derive(Debug, Clone)]
pub struct JikanConfig {
    /// API base URL.
    pub base_url: String,
    /// `User-Agent` of every request.
    pub user_agent: String,
    /// Client-side rate limit.
    pub rate_limit: RateLimit,
    /// Retry policy for 429 and 5xx.
    pub retry: RetryPolicy,
    /// Freshness of cached searches (capped at [`MAX_CACHE_AGE`]).
    pub ttl: Duration,
    /// Results per search (Jikan allows up to 25).
    pub search_limit: u32,
    /// Include adult entries (off; store builds must keep it off).
    pub include_adult: bool,
}

impl Default for JikanConfig {
    fn default() -> Self {
        Self {
            base_url: DEFAULT_BASE_URL.to_owned(),
            user_agent: crate::USER_AGENT.to_owned(),
            rate_limit: RateLimit::per_minute(60, 2),
            retry: RetryPolicy::default(),
            ttl: Duration::from_secs(7 * 24 * 3600),
            search_limit: 10,
            include_adult: false,
        }
    }
}

/// An anime entry.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct Anime {
    /// MyAnimeList id.
    pub mal_id: u64,
    /// Main (romaji) title.
    #[serde(default)]
    pub title: Option<String>,
    /// English title.
    #[serde(default)]
    pub title_english: Option<String>,
    /// Japanese title.
    #[serde(default)]
    pub title_japanese: Option<String>,
    /// Other names.
    #[serde(default)]
    pub title_synonyms: Vec<String>,
    /// `TV`, `Movie`, `OVA`, `ONA`, `Special`, `Music`.
    #[serde(default, rename = "type")]
    pub kind: Option<String>,
    /// Year of the first air date.
    #[serde(default)]
    pub year: Option<u32>,
    /// Air dates.
    #[serde(default)]
    pub aired: Option<Aired>,
}

/// When an entry aired.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct Aired {
    /// First air date (ISO 8601).
    #[serde(default)]
    pub from: Option<String>,
}

impl Anime {
    /// Year of the first air date (`year`, or the year of `aired.from`).
    pub fn first_year(&self) -> Option<u32> {
        self.year.or_else(|| {
            let from = self.aired.as_ref()?.from.as_deref()?;
            crate::fetch::year_of(from.get(..10).unwrap_or(from))
        })
    }

    /// A film.
    pub fn is_movie(&self) -> bool {
        self.kind
            .as_deref()
            .is_some_and(|k| k.eq_ignore_ascii_case("movie"))
    }

    /// English, romaji, Japanese and the synonyms, each once, empty ones
    /// dropped.
    pub fn all_titles(&self) -> Vec<&str> {
        let mut out: Vec<&str> = Vec::new();
        let names = [&self.title_english, &self.title, &self.title_japanese];
        for t in names
            .into_iter()
            .flatten()
            .chain(self.title_synonyms.iter())
        {
            let t = t.trim();
            if !t.is_empty() && !out.contains(&t) {
                out.push(t);
            }
        }
        out
    }
}

#[derive(Deserialize)]
struct Page {
    #[serde(default)]
    data: Vec<Anime>,
}

/// The Jikan client. `Send + Sync`; methods take `&self` and block.
pub struct JikanClient {
    config: JikanConfig,
    fetcher: Fetcher,
}

impl std::fmt::Debug for JikanClient {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("JikanClient")
            .field("config", &self.config)
            .finish_non_exhaustive()
    }
}

impl JikanClient {
    /// A client with injected transport, cache and clock.
    pub fn new(
        config: JikanConfig,
        transport: Arc<dyn HttpTransport>,
        cache: Arc<dyn ProviderCache>,
        clock: Arc<dyn Clock>,
    ) -> Self {
        Self {
            fetcher: Fetcher {
                provider: PROVIDER,
                transport,
                cache,
                clock,
                limiter: RateLimiter::new(config.rate_limit),
                retry: config.retry,
                flight: Default::default(),
            },
            config,
        }
    }

    /// A live client: HTTPS via `ureq`, the system clock and the given cache.
    #[cfg(feature = "http")]
    pub fn live(config: JikanConfig, cache: Arc<dyn ProviderCache>) -> Self {
        let transport = crate::http::UreqTransport::new(&config.user_agent);
        Self::new(
            config,
            Arc::new(transport),
            cache,
            Arc::new(crate::clock::SystemClock::default()),
        )
    }

    /// Settings in use.
    pub fn config(&self) -> &JikanConfig {
        &self.config
    }

    /// Time until the next request goes out, if the client waits.
    pub fn waiting(&self) -> Option<crate::rate::Wait> {
        self.fetcher.limiter.waiting(self.fetcher.clock.as_ref())
    }

    /// `/anime?q=`: anime named like `query`, best first.
    pub fn search(&self, query: &str) -> Result<Vec<Anime>, FetchError> {
        let query = query.trim();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        let mut q = vec![
            ("q".to_owned(), query.to_owned()),
            (
                "limit".to_owned(),
                self.config.search_limit.clamp(1, 25).to_string(),
            ),
        ];
        if !self.config.include_adult {
            q.push(("sfw".to_owned(), "true".to_owned()));
        }
        let request = HttpRequest {
            base: self.config.base_url.trim_end_matches('/').to_owned(),
            path: "/anime".to_owned(),
            query: q,
            headers: vec![
                ("accept".into(), "application/json".into()),
                ("user-agent".into(), self.config.user_agent.clone()),
            ],
        };
        let hooks = JikanHooks {
            ttl: self.config.ttl,
        };
        let body = self.fetcher.fetch(&request, None, &hooks)?;
        let page: Page = serde_json::from_str(&body)
            .map_err(|e| FetchError::Decode(format!("Jikan /anime: {e}")))?;
        Ok(page.data)
    }

    /// Deletes all cached Jikan data.
    pub fn purge_all(&self) -> usize {
        self.fetcher.purge_all()
    }
}

struct JikanHooks {
    ttl: Duration,
}

impl Hooks for JikanHooks {
    fn error_message(&self, response: &HttpResponse) -> Option<String> {
        let v: serde_json::Value = serde_json::from_str(&response.body).ok()?;
        v.get("message")?.as_str().map(str::to_owned)
    }

    fn ttl(&self, _body: &str) -> Duration {
        self.ttl.min(MAX_CACHE_AGE)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn titles_and_year() {
        let a: Anime = serde_json::from_value(serde_json::json!({
            "mal_id": 6213, "title": "Toaru Kagaku no Railgun",
            "title_english": "A Certain Scientific Railgun",
            "title_japanese": "とある科学の超電磁砲",
            "title_synonyms": ["Railgun", "Toaru Kagaku no Railgun"],
            "type": "TV", "year": null,
            "aired": {"from": "2009-10-03T00:00:00+00:00"}
        }))
        .unwrap();
        assert_eq!(
            a.all_titles(),
            [
                "A Certain Scientific Railgun",
                "Toaru Kagaku no Railgun",
                "とある科学の超電磁砲",
                "Railgun"
            ]
        );
        assert_eq!((a.first_year(), a.is_movie()), (Some(2009), false));
    }
}
