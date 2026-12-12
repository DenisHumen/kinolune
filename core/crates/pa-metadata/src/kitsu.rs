// SPDX-License-Identifier: MPL-2.0
//! Kitsu client (META-041): anime by title, for the title cascade — the
//! English, romaji and Japanese names of an anime another database did not
//! find by its transliterated title.
//!
//! Requests are plain `GET`s through the shared pipeline
//! ([`fetch`](crate::fetch)): cache → rate limit → retries → stale fallback.
//!
//! **Rules** (<https://kitsu.docs.apiary.io/>, docs/legal/providers.md):
//! - reading the catalogue needs no key or sign-in;
//! - no published limit: the client stays at two requests a second
//!   (burst 3) and retries 429 with backoff;
//! - a reserve source: answers are cached on the device like the other
//!   providers', never bundled;
//! - NSFW entries are dropped unless [`KitsuConfig::include_adult`] is set;
//! - only the searched title leaves the device.

use std::sync::Arc;
use std::time::Duration;

use serde::Deserialize;

use crate::cache::{MAX_CACHE_AGE, ProviderCache};
use crate::clock::Clock;
use crate::fetch::{FetchError, Fetcher, Hooks, year_of};
use crate::http::{HttpRequest, HttpResponse, HttpTransport};
use crate::rate::{RateLimit, RateLimiter, RetryPolicy};

/// Provider id in cache rows.
pub const PROVIDER: &str = "kitsu";

/// Production API base (the site moved from `kitsu.io` to `kitsu.app`).
pub const DEFAULT_BASE_URL: &str = "https://kitsu.app/api/edge";

/// Client settings.
#[derive(Debug, Clone)]
pub struct KitsuConfig {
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
    /// Results per search (Kitsu allows up to 20).
    pub search_limit: u32,
    /// Keep NSFW entries (off; store builds must keep it off).
    pub include_adult: bool,
}

impl Default for KitsuConfig {
    fn default() -> Self {
        Self {
            base_url: DEFAULT_BASE_URL.to_owned(),
            user_agent: crate::USER_AGENT.to_owned(),
            rate_limit: RateLimit {
                burst: 3,
                per_second: 2.0,
            },
            retry: RetryPolicy::default(),
            ttl: Duration::from_secs(7 * 24 * 3600),
            search_limit: 10,
            include_adult: false,
        }
    }
}

/// Names of an entry by locale (`en`, `en_jp` — romaji, `ja_jp`).
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct Titles {
    /// English.
    #[serde(default)]
    pub en: Option<String>,
    /// Romaji.
    #[serde(default)]
    pub en_jp: Option<String>,
    /// Japanese.
    #[serde(default)]
    pub ja_jp: Option<String>,
}

/// An anime entry's attributes.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Attributes {
    /// Main title Kitsu shows.
    #[serde(default)]
    pub canonical_title: Option<String>,
    /// Titles by locale.
    #[serde(default)]
    pub titles: Titles,
    /// Other names.
    #[serde(default)]
    pub abbreviated_titles: Option<Vec<String>>,
    /// First air date, `YYYY-MM-DD`.
    #[serde(default)]
    pub start_date: Option<String>,
    /// `TV`, `movie`, `OVA`, `ONA`, `special`, `music`.
    #[serde(default)]
    pub subtype: Option<String>,
    /// Adult entry.
    #[serde(default)]
    pub nsfw: Option<bool>,
}

/// An anime entry.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct Anime {
    /// Kitsu id (a number in a string).
    pub id: String,
    /// What Kitsu knows of it.
    #[serde(default)]
    pub attributes: Attributes,
}

impl Anime {
    /// Kitsu id as a number.
    pub fn kitsu_id(&self) -> Option<u64> {
        self.id.parse().ok()
    }

    /// Year of the first air date.
    pub fn year(&self) -> Option<u32> {
        year_of(self.attributes.start_date.as_deref()?)
    }

    /// A film.
    pub fn is_movie(&self) -> bool {
        self.attributes
            .subtype
            .as_deref()
            .is_some_and(|s| s.eq_ignore_ascii_case("movie"))
    }

    /// English, romaji, Japanese, the canonical title and the abbreviations,
    /// each once, empty ones dropped.
    pub fn all_titles(&self) -> Vec<&str> {
        let a = &self.attributes;
        let mut out: Vec<&str> = Vec::new();
        let names = [
            &a.titles.en,
            &a.titles.en_jp,
            &a.titles.ja_jp,
            &a.canonical_title,
        ];
        let abbreviated = a.abbreviated_titles.iter().flatten();
        for t in names.into_iter().flatten().chain(abbreviated) {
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

/// The Kitsu client. `Send + Sync`; methods take `&self` and block.
pub struct KitsuClient {
    config: KitsuConfig,
    fetcher: Fetcher,
}

impl std::fmt::Debug for KitsuClient {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("KitsuClient")
            .field("config", &self.config)
            .finish_non_exhaustive()
    }
}

impl KitsuClient {
    /// A client with injected transport, cache and clock.
    pub fn new(
        config: KitsuConfig,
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
    pub fn live(config: KitsuConfig, cache: Arc<dyn ProviderCache>) -> Self {
        let transport = crate::http::UreqTransport::new(&config.user_agent);
        Self::new(
            config,
            Arc::new(transport),
            cache,
            Arc::new(crate::clock::SystemClock::default()),
        )
    }

    /// Settings in use.
    pub fn config(&self) -> &KitsuConfig {
        &self.config
    }

    /// Time until the next request goes out, if the client waits.
    pub fn waiting(&self) -> Option<crate::rate::Wait> {
        self.fetcher.limiter.waiting(self.fetcher.clock.as_ref())
    }

    /// `/anime?filter[text]=`: anime named like `query`, best first.
    pub fn search(&self, query: &str) -> Result<Vec<Anime>, FetchError> {
        let query = query.trim();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        let request = HttpRequest {
            base: self.config.base_url.trim_end_matches('/').to_owned(),
            path: "/anime".to_owned(),
            query: vec![
                ("filter[text]".into(), query.to_owned()),
                (
                    "page[limit]".into(),
                    self.config.search_limit.clamp(1, 20).to_string(),
                ),
            ],
            headers: vec![
                ("accept".into(), "application/vnd.api+json".into()),
                ("user-agent".into(), self.config.user_agent.clone()),
            ],
        };
        let hooks = KitsuHooks {
            ttl: self.config.ttl,
        };
        let body = self.fetcher.fetch(&request, None, &hooks)?;
        let mut page: Page = serde_json::from_str(&body)
            .map_err(|e| FetchError::Decode(format!("Kitsu /anime: {e}")))?;
        if !self.config.include_adult {
            page.data.retain(|a| a.attributes.nsfw != Some(true));
        }
        Ok(page.data)
    }

    /// Deletes all cached Kitsu data.
    pub fn purge_all(&self) -> usize {
        self.fetcher.purge_all()
    }
}

struct KitsuHooks {
    ttl: Duration,
}

impl Hooks for KitsuHooks {
    fn error_message(&self, response: &HttpResponse) -> Option<String> {
        let v: serde_json::Value = serde_json::from_str(&response.body).ok()?;
        v.pointer("/errors/0/detail")?.as_str().map(str::to_owned)
    }

    fn ttl(&self, _body: &str) -> Duration {
        self.ttl.min(MAX_CACHE_AGE)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn titles_are_listed_once() {
        let a: Anime = serde_json::from_value(serde_json::json!({
            "id": "42",
            "attributes": {
                "canonicalTitle": "Toaru Test",
                "titles": {"en": "A Certain Test", "en_jp": "Toaru Test", "ja_jp": "とある試験"},
                "abbreviatedTitles": ["Railgun", ""],
                "startDate": "2009-10-03", "subtype": "TV"
            }
        }))
        .unwrap();
        assert_eq!(
            a.all_titles(),
            ["A Certain Test", "Toaru Test", "とある試験", "Railgun"]
        );
        assert_eq!(
            (a.kitsu_id(), a.year(), a.is_movie()),
            (Some(42), Some(2009), false)
        );
    }
}
