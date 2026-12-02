// SPDX-License-Identifier: MPL-2.0
//! AniDB HTTP API client (<https://wiki.anidb.net/HTTP_API_Definition>):
//! anime metadata by `aid` — titles in every language, type, dates,
//! episodes with their AniDB numbers (`S1`, `C2`…) and lengths.
//!
//! **Rules we keep:**
//! - **hard caching**: an anime is cached for [`ANIME_TTL`] (a week) and
//!   never asked twice within a day, even when the cache is cleared in
//!   between: AniDB bans clients that ask the same anime again and again.
//!   A stale copy is served when AniDB cannot be reached;
//! - at most one request every two seconds ([`HttpConfig::rate_limit`]);
//! - an `<error>banned</error>` reply pauses the client for a day
//!   ([`BAN_PAUSE`]); nothing is sent before it ends
//!   ([`AnidbHttpError::Banned`]);
//! - the registered client name and version go with every request
//!   ([`ClientId`](super::ClientId)); no account is needed.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use quick_xml::Reader;
use quick_xml::events::{BytesStart, Event};

use super::{ClientId, PROVIDER};
use crate::cache::ProviderCache;
use crate::clock::Clock;
use crate::fetch::{FetchError, Fetcher, Hooks};
use crate::http::{HttpRequest, HttpResponse, HttpTransport};
use crate::rate::{RateLimit, RateLimiter, RetryPolicy};

/// Production endpoint (AniDB serves the HTTP API over plain HTTP only).
pub const DEFAULT_BASE_URL: &str = "http://api.anidb.net:9001";

/// Freshness of a cached anime.
pub const ANIME_TTL: Duration = Duration::from_secs(7 * 24 * 3600);

/// The same anime is never requested twice within this time.
pub const MIN_REQUEST_GAP: Duration = Duration::from_secs(24 * 3600);

/// Pause after AniDB said "banned".
pub const BAN_PAUSE: Duration = Duration::from_secs(24 * 3600);

/// Client settings.
#[derive(Debug, Clone)]
pub struct HttpConfig {
    /// API base URL.
    pub base_url: String,
    /// Registered client.
    pub client: ClientId,
    /// At most one request every two seconds.
    pub rate_limit: RateLimit,
    /// Retries of 5xx (AniDB does not send 429).
    pub retry: RetryPolicy,
    /// Freshness of cached anime.
    pub ttl: Duration,
}

impl Default for HttpConfig {
    fn default() -> Self {
        Self {
            base_url: DEFAULT_BASE_URL.to_owned(),
            client: ClientId::default(),
            rate_limit: RateLimit {
                burst: 1,
                per_second: 0.5,
            },
            retry: RetryPolicy {
                max_retries: 1,
                base_delay: Duration::from_secs(10),
                max_delay: Duration::from_secs(30),
            },
            ttl: ANIME_TTL,
        }
    }
}

/// Failures of the HTTP client.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum AnidbHttpError {
    /// AniDB banned the client; nothing is sent before `until_unix`.
    #[error("AniDB HTTP API banned the client until {until_unix}")]
    Banned {
        /// End of the pause, Unix seconds.
        until_unix: u64,
    },
    /// The anime was asked within the last day and is not cached.
    #[error("anime {0} was already asked today")]
    AskedToday(u32),
    /// AniDB has no such anime.
    #[error("no anime {0} at AniDB")]
    NotFound(u32),
    /// Any other failure.
    #[error(transparent)]
    Fetch(#[from] FetchError),
}

/// A title in one language.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AnidbTitle {
    /// `xml:lang`: `x-jat` (romaji), `ja`, `en`, `ru`…
    pub lang: String,
    /// `main`, `official`, `synonym`, `short`, or empty for episodes.
    pub kind: String,
    /// The title.
    pub text: String,
}

/// An episode of [`AnimeInfo`].
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AnimeEpisode {
    /// Episode id (`eid`).
    pub eid: u32,
    /// AniDB number: `5`, `S1`, `C2`…
    pub epno: String,
    /// `epno type`: 1 regular, 2 special, 3 credit, 4 trailer, 5 parody,
    /// 6 other.
    pub kind: u8,
    /// Length in minutes.
    pub length_min: Option<u32>,
    /// `YYYY-MM-DD`.
    pub airdate: Option<String>,
    /// Titles by language.
    pub titles: Vec<AnidbTitle>,
}

/// An anime (`request=anime`).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AnimeInfo {
    /// Anime id.
    pub aid: u32,
    /// `TV Series`, `OVA`, `Movie`, `Web`…
    pub anime_type: String,
    /// Episodes; 0 if unknown.
    pub episode_count: u32,
    /// `YYYY-MM-DD` (may be shorter for vague dates).
    pub start_date: Option<String>,
    /// `YYYY-MM-DD`.
    pub end_date: Option<String>,
    /// All titles.
    pub titles: Vec<AnidbTitle>,
    /// Description (AniDB BBCode links removed).
    pub description: Option<String>,
    /// Episodes in AniDB order.
    pub episodes: Vec<AnimeEpisode>,
}

impl AnimeInfo {
    /// The main title (romaji, `type="main"`).
    pub fn main_title(&self) -> Option<&str> {
        self.titles
            .iter()
            .find(|t| t.kind == "main")
            .map(|t| t.text.as_str())
    }

    /// The official title in `lang` (`en`, `ru`…).
    pub fn official_title(&self, lang: &str) -> Option<&str> {
        self.titles
            .iter()
            .find(|t| t.kind == "official" && t.lang == lang)
            .map(|t| t.text.as_str())
    }

    /// Year of the start date.
    pub fn year(&self) -> Option<u32> {
        self.start_date.as_deref()?.get(..4)?.parse().ok()
    }
}

struct AnidbHooks {
    ttl: Duration,
}

/// `<error …>message</error>` of a reply, if it is one.
fn error_of(body: &str) -> Option<String> {
    let start = body.find("<error")?;
    let rest = &body[start..];
    let open_end = rest.find('>')?;
    let inner = &rest[open_end + 1..];
    let close = inner.find("</error>").unwrap_or(inner.len());
    Some(inner[..close].trim().to_owned())
}

impl Hooks for AnidbHooks {
    fn error_message(&self, response: &HttpResponse) -> Option<String> {
        error_of(&response.body)
    }

    fn check_ok(&self, body: &str) -> Result<(), FetchError> {
        match error_of(body) {
            Some(m) if !body.contains("<anime ") => Err(FetchError::Http {
                provider: PROVIDER,
                status: 200,
                message: m,
            }),
            _ => Ok(()),
        }
    }

    fn ttl(&self, _body: &str) -> Duration {
        self.ttl
    }
}

/// The AniDB HTTP client. `Send + Sync`; methods take `&self` and block.
pub struct AnidbHttp {
    config: HttpConfig,
    fetcher: Fetcher,
    banned_until: AtomicU64,
    /// When each anime was last requested (Unix seconds): never twice a
    /// day, even with an empty cache.
    asked: Mutex<HashMap<u32, u64>>,
}

impl std::fmt::Debug for AnidbHttp {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AnidbHttp")
            .field("config", &self.config)
            .finish_non_exhaustive()
    }
}

impl AnidbHttp {
    /// A client with injected transport, cache and clock.
    pub fn new(
        config: HttpConfig,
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
            banned_until: AtomicU64::new(0),
            asked: Mutex::new(HashMap::new()),
        }
    }

    /// A live client over `ureq`, the system clock and the given cache.
    #[cfg(feature = "http")]
    pub fn live(config: HttpConfig, cache: Arc<dyn ProviderCache>) -> Self {
        let transport = crate::http::UreqTransport::new(crate::USER_AGENT);
        Self::new(
            config,
            Arc::new(transport),
            cache,
            Arc::new(crate::clock::SystemClock::default()),
        )
    }

    /// End of a ban pause, if one runs (persist it across restarts).
    pub fn banned_until(&self) -> Option<u64> {
        let until = self.banned_until.load(Ordering::SeqCst);
        (until > self.fetcher.clock.unix_secs()).then_some(until)
    }

    /// A ban pause persisted earlier.
    pub fn restore_ban(&self, until_unix: u64) {
        self.banned_until.fetch_max(until_unix, Ordering::SeqCst);
    }

    fn request(&self, aid: u32) -> HttpRequest {
        HttpRequest {
            base: self.config.base_url.clone(),
            path: "/httpapi".to_owned(),
            query: vec![
                ("request".into(), "anime".into()),
                ("client".into(), self.config.client.name.clone()),
                ("clientver".into(), self.config.client.version.to_string()),
                ("protover".into(), "1".into()),
                ("aid".into(), aid.to_string()),
            ],
            headers: Vec::new(),
        }
    }

    /// The anime `aid`: from the cache while fresh, else from AniDB (at
    /// most once a day per anime).
    pub fn anime(&self, aid: u32) -> Result<AnimeInfo, AnidbHttpError> {
        let request = self.request(aid);
        let key = format!("{PROVIDER}:{}", request.canonical());
        let clock = self.fetcher.clock.as_ref();
        let now = clock.unix_secs();
        let cached = self.fetcher.cache.get(&key).ok().flatten();
        if let Some(e) = cached.as_ref().filter(|e| e.is_fresh(now)) {
            return parse_anime(&e.body).map_err(|m| FetchError::Decode(m).into());
        }
        let stale = cached.filter(|e| e.is_usable(now)).map(|e| e.body);
        let serve_stale = |err: AnidbHttpError| match &stale {
            Some(body) => parse_anime(body).map_err(|m| FetchError::Decode(m).into()),
            None => Err(err),
        };
        if let Some(until_unix) = self.banned_until() {
            return serve_stale(AnidbHttpError::Banned { until_unix });
        }
        {
            let mut asked = self.asked.lock().unwrap_or_else(|e| e.into_inner());
            if asked
                .get(&aid)
                .is_some_and(|t| now.saturating_sub(*t) < MIN_REQUEST_GAP.as_secs())
            {
                return serve_stale(AnidbHttpError::AskedToday(aid));
            }
            asked.insert(aid, now);
        }
        let hooks = AnidbHooks {
            ttl: self.config.ttl,
        };
        match self.fetcher.fetch(&request, None, &hooks) {
            Ok(body) => parse_anime(&body).map_err(|m| FetchError::Decode(m).into()),
            Err(FetchError::Http { message, .. }) if message.to_lowercase().contains("banned") => {
                let until_unix = clock.unix_secs() + BAN_PAUSE.as_secs();
                self.restore_ban(until_unix);
                tracing::warn!(target: "pa_metadata::anidb", "AniDB HTTP API: banned, pausing a day");
                serve_stale(AnidbHttpError::Banned { until_unix })
            }
            Err(FetchError::Http { message, .. })
                if message.to_lowercase().contains("not found")
                    || message.to_lowercase().contains("no such") =>
            {
                Err(AnidbHttpError::NotFound(aid))
            }
            Err(e) => Err(e.into()),
        }
    }
}

pub(crate) fn attr_of(e: &BytesStart<'_>, name: &str) -> Option<String> {
    e.attributes().flatten().find_map(|a| {
        (a.key.as_ref() == name).then(|| {
            a.normalized_value(quick_xml::XmlVersion::Implicit1_0)
                .map(|v| v.into_owned())
                .unwrap_or_default()
        })
    })
}

/// Text of an XML reference (`&amp;`, `&#39;`).
pub(crate) fn push_ref(text: &mut String, r: &quick_xml::events::BytesRef<'_>) {
    if let Ok(Some(ch)) = r.resolve_char_ref() {
        text.push(ch);
    } else {
        text.push_str(match r.as_ref() {
            "amp" => "&",
            "lt" => "<",
            "gt" => ">",
            "quot" => "\"",
            "apos" => "'",
            _ => "",
        });
    }
}

/// Removes AniDB's BBCode links: `http://anidb.net/ch123 [Name]` → `Name`.
fn strip_links(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find("http") {
        let after = &rest[i..];
        match (after.find(" ["), after.find(']')) {
            (Some(open), Some(close))
                if open < close && !after[..open].contains(char::is_whitespace) =>
            {
                out.push_str(&rest[..i]);
                out.push_str(&after[open + 2..close]);
                rest = &after[close + 1..];
            }
            _ => {
                out.push_str(&rest[..i + 4]);
                rest = &rest[i + 4..];
            }
        }
    }
    out.push_str(rest);
    out
}

/// Parses a `request=anime` reply.
pub fn parse_anime(xml: &str) -> Result<AnimeInfo, String> {
    if let Some(m) = error_of(xml).filter(|_| !xml.contains("<anime ")) {
        return Err(format!("AniDB error: {m}"));
    }
    let mut reader = Reader::from_str(xml);
    let mut anime = AnimeInfo::default();
    let mut stack: Vec<String> = Vec::new();
    let mut text = String::new();
    let mut title: Option<AnidbTitle> = None;
    let mut episode: Option<AnimeEpisode> = None;
    let mut seen_anime = false;
    loop {
        let ev = reader
            .read_event()
            .map_err(|e| format!("at byte {}: {e}", reader.buffer_position()))?;
        match ev {
            Event::Start(e) => {
                let name = e.name().as_ref().to_owned();
                text.clear();
                match name.as_str() {
                    "anime" if stack.is_empty() => {
                        seen_anime = true;
                        anime.aid = attr_of(&e, "id").and_then(|v| v.parse().ok()).unwrap_or(0);
                    }
                    "episode" if stack.last().is_some_and(|p| p == "episodes") => {
                        episode = Some(AnimeEpisode {
                            eid: attr_of(&e, "id").and_then(|v| v.parse().ok()).unwrap_or(0),
                            ..AnimeEpisode::default()
                        });
                    }
                    "epno" if episode.is_some() => {
                        if let Some(ep) = episode.as_mut() {
                            ep.kind = attr_of(&e, "type")
                                .and_then(|v| v.parse().ok())
                                .unwrap_or(1);
                        }
                    }
                    "title" => {
                        let parent = stack.last().map(String::as_str);
                        if parent == Some("titles") || parent == Some("episode") {
                            title = Some(AnidbTitle {
                                lang: attr_of(&e, "xml:lang").unwrap_or_default(),
                                kind: attr_of(&e, "type").unwrap_or_default(),
                                text: String::new(),
                            });
                        }
                    }
                    _ => {}
                }
                stack.push(name);
            }
            Event::Text(t) => text.push_str(&t.xml10_content()),
            Event::CData(t) => text.push_str(&t.xml10_content()),
            Event::GeneralRef(r) => push_ref(&mut text, &r),
            Event::End(_) => {
                let Some(name) = stack.pop() else { continue };
                let parent = stack.last().map(String::as_str);
                let value = text.trim().to_owned();
                match (name.as_str(), parent) {
                    ("type", Some("anime")) => anime.anime_type = value,
                    ("episodecount", Some("anime")) => {
                        anime.episode_count = value.parse().unwrap_or(0)
                    }
                    ("startdate", Some("anime")) => anime.start_date = Some(value),
                    ("enddate", Some("anime")) => anime.end_date = Some(value),
                    ("description", Some("anime")) => {
                        anime.description = Some(strip_links(&value)).filter(|d| !d.is_empty())
                    }
                    ("title", Some("titles")) => {
                        if let Some(mut t) = title.take() {
                            t.text = value;
                            anime.titles.push(t);
                        }
                    }
                    ("title", Some("episode")) => {
                        if let (Some(mut t), Some(ep)) = (title.take(), episode.as_mut()) {
                            t.text = value;
                            ep.titles.push(t);
                        }
                    }
                    ("epno", Some("episode")) => {
                        if let Some(ep) = episode.as_mut() {
                            ep.epno = value;
                        }
                    }
                    ("length", Some("episode")) => {
                        if let Some(ep) = episode.as_mut() {
                            ep.length_min = value.parse().ok();
                        }
                    }
                    ("airdate", Some("episode")) => {
                        if let Some(ep) = episode.as_mut() {
                            ep.airdate = Some(value).filter(|d| !d.is_empty());
                        }
                    }
                    ("episode", Some("episodes")) => {
                        if let Some(ep) = episode.take() {
                            anime.episodes.push(ep);
                        }
                    }
                    _ => {}
                }
                text.clear();
            }
            Event::Eof => break,
            _ => {}
        }
    }
    if !seen_anime || anime.aid == 0 {
        return Err("no <anime id> in the reply".into());
    }
    Ok(anime)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links_become_names() {
        assert_eq!(
            strip_links("By http://anidb.net/cr123 [Someone] and http://x.y z"),
            "By Someone and http://x.y z"
        );
    }

    #[test]
    fn errors_are_read() {
        assert_eq!(error_of("<error>Banned</error>").as_deref(), Some("Banned"));
        assert_eq!(
            error_of(r#"<error code="302">client version missing or invalid</error>"#).as_deref(),
            Some("client version missing or invalid")
        );
        assert!(parse_anime("<error>Banned</error>").is_err());
    }
}
