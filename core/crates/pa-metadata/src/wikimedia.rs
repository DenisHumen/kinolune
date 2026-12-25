// SPDX-License-Identifier: MPL-2.0
//! Wikimedia client (META-043): films and series TMDB has little or nothing
//! about — Nollywood, regional Indian cinema, old and festival films.
//!
//! - **Wikidata** (CC0): titles in many languages, year, runtime, genres,
//!   people and the ids of the work elsewhere (TMDB, IMDb);
//! - **Wikipedia** (CC BY-SA 4.0): the introduction of the article as the
//!   description. The app credits it with a link to the article;
//! - **Wikimedia Commons**: a picture, only under a free licence
//!   ([`is_free_licence`]) and together with its author and licence.
//!   Pictures of Wikipedia itself (posters under fair use) are never asked.
//!
//! Requests are plain `GET`s through the shared pipeline
//! ([`fetch`](crate::fetch)). No key. The API etiquette
//! (<https://www.mediawiki.org/wiki/API:Etiquette>) asks for a User-Agent
//! that names the app and for requests in series, and answers 429 to more: the
//! client stays at one a second. Only a title or an id leaves the device.

use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::Duration;

use serde_json::Value;

use crate::cache::{MAX_CACHE_AGE, ProviderCache};
use crate::clock::Clock;
use crate::fetch::{FetchError, Fetcher, Hooks};
use crate::http::{HttpRequest, HttpResponse, HttpTransport};
use crate::rate::{RateLimit, RateLimiter, RetryPolicy};

/// Provider id in cache rows.
pub const PROVIDER: &str = "wikimedia";
/// Source id of facts, and the provider of `external_ids`.
pub const WIKIDATA: &str = "wikidata";
/// Source id of descriptions.
pub const WIKIPEDIA: &str = "wikipedia";
/// Source id of pictures.
pub const COMMONS: &str = "commons";

/// Entities asked for in one search.
const SEARCH_LIMIT: usize = 10;
/// The API's limit of ids in one request.
const MAX_IDS: usize = 50;
/// Longest description kept, in characters.
const MAX_EXTRACT: usize = 1200;
/// Width of the pictures asked for, in pixels.
const IMAGE_WIDTH: u32 = 640;

/// `P31` classes of a film: film, feature, short, television, animated,
/// documentary, silent, anime film, animated feature.
const FILM_CLASSES: [&str; 9] = [
    "Q11424",
    "Q24869",
    "Q24862",
    "Q506240",
    "Q202866",
    "Q93204",
    "Q226730",
    "Q20650540",
    "Q29168811",
];
/// `P31` classes of a series: television, mini, animated, web series,
/// television programme, anime television series.
const SERIES_CLASSES: [&str; 6] = [
    "Q5398426",
    "Q1259759",
    "Q581714",
    "Q526877",
    "Q15416",
    "Q63952888",
];

/// Client settings.
#[derive(Debug, Clone)]
pub struct WikimediaConfig {
    /// `User-Agent` of every request.
    pub user_agent: String,
    /// Client-side rate limit.
    pub rate_limit: RateLimit,
    /// Retry policy for 429 and 5xx.
    pub retry: RetryPolicy,
    /// How long answers stay fresh, at most [`MAX_CACHE_AGE`].
    pub ttl: Duration,
}

impl Default for WikimediaConfig {
    fn default() -> Self {
        Self {
            user_agent: crate::USER_AGENT.to_owned(),
            rate_limit: RateLimit {
                burst: 3,
                per_second: 1.0,
            },
            retry: RetryPolicy::default(),
            ttl: Duration::from_secs(30 * 24 * 3600),
        }
    }
}

/// An id Wikidata can find a work by.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WorkId<'a> {
    /// IMDb id (`tt…`).
    Imdb(&'a str),
    /// TMDB film id.
    TmdbMovie(u64),
    /// TMDB series id.
    TmdbTv(u64),
}

/// A film or a series on Wikidata.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Entity {
    /// `Q3310901`.
    pub id: String,
    /// It is a series; else a film.
    pub series: bool,
    /// Labels by language.
    pub labels: BTreeMap<String, String>,
    /// Aliases of every language asked for.
    pub aliases: Vec<String>,
    /// `P1476`: `(language, title)` in the original language.
    pub original_title: Option<(String, String)>,
    /// `P364` as an entity id.
    pub original_language: Option<String>,
    /// Year of the first release (`P577`), else of the start (`P580`).
    pub year: Option<u32>,
    /// `P2047`, minutes.
    pub runtime_min: Option<u32>,
    /// IMDb id.
    pub imdb: Option<String>,
    /// TMDB id of the film or of the series, as [`Entity::series`] says.
    pub tmdb: Option<u64>,
    /// `P136`, `P57`, `P161` as entity ids ([`WikimediaClient::labels`]).
    pub genres: Vec<String>,
    /// Directors.
    pub directors: Vec<String>,
    /// Cast.
    pub cast: Vec<String>,
    /// File name of the film's poster on Commons (`P3383`).
    pub poster: Option<String>,
    /// File name of its picture on Commons (`P18`).
    pub image: Option<String>,
    /// Article titles by language.
    pub articles: BTreeMap<String, String>,
}

impl Entity {
    /// Every title, without repeats: original, labels, aliases.
    pub fn titles(&self) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        for t in self
            .original_title
            .iter()
            .map(|(_, t)| t)
            .chain(self.labels.values())
            .chain(&self.aliases)
        {
            if !out.contains(t) {
                out.push(t.clone());
            }
        }
        out
    }

    /// Address of the entity's page.
    pub fn url(&self) -> String {
        format!("https://www.wikidata.org/wiki/{}", self.id)
    }
}

/// The introduction of an article.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Article {
    /// Language of the text.
    pub lang: String,
    /// Plain text.
    pub text: String,
    /// Address of the article, for the credit.
    pub url: String,
}

/// A picture of Commons under a free licence.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Picture {
    /// Address of the scaled picture.
    pub url: String,
    /// The file's page.
    pub page: String,
    /// Size of the original.
    pub width: u32,
    /// Size of the original.
    pub height: u32,
    /// `CC BY-SA 4.0`, `Public domain`.
    pub licence: String,
    /// Author as Commons names them, plain text; may be empty.
    pub author: String,
}

impl Picture {
    /// Taller than wide: it can stand as a poster.
    pub fn is_portrait(&self) -> bool {
        self.height > self.width
    }

    /// `Author · CC BY-SA 4.0`.
    pub fn credit(&self) -> String {
        if self.author.is_empty() {
            self.licence.clone()
        } else {
            format!("{} · {}", self.author, self.licence)
        }
    }
}

/// The licence lets a paid app show the picture with a credit: public
/// domain, CC0, CC BY, CC BY-SA. Everything else (NC, ND, GFDL alone, fair
/// use) does not.
pub fn is_free_licence(name: &str) -> bool {
    let n = name.trim().to_ascii_lowercase().replace('-', " ");
    let words: Vec<&str> = n.split_whitespace().collect();
    if words.contains(&"nc") || words.contains(&"nd") {
        return false;
    }
    n == "cc0"
        || n.starts_with("cc0 ")
        || n.starts_with("cc by")
        || n.starts_with("public domain")
        || n == "pd"
        || n.starts_with("pd ")
}

/// The client. `Send + Sync`; methods take `&self` and block.
pub struct WikimediaClient {
    config: WikimediaConfig,
    fetcher: Fetcher,
}

impl std::fmt::Debug for WikimediaClient {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("WikimediaClient")
            .field("config", &self.config)
            .finish_non_exhaustive()
    }
}

impl WikimediaClient {
    /// A client with injected transport, cache and clock.
    pub fn new(
        config: WikimediaConfig,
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
    pub fn live(config: WikimediaConfig, cache: Arc<dyn ProviderCache>) -> Self {
        let transport = crate::http::UreqTransport::new(&config.user_agent);
        Self::new(
            config,
            Arc::new(transport),
            cache,
            Arc::new(crate::clock::SystemClock::default()),
        )
    }

    /// Ids of the films (or series) whose names have the words of `title`,
    /// best first.
    pub fn search(&self, title: &str, series: bool) -> Result<Vec<String>, FetchError> {
        let words = search_words(title);
        if words.is_empty() {
            return Ok(Vec::new());
        }
        let classes: &[&str] = if series {
            &SERIES_CLASSES
        } else {
            &FILM_CLASSES
        };
        let classes: Vec<String> = classes.iter().map(|c| format!("P31={c}")).collect();
        self.search_raw(&format!("{words} haswbstatement:{}", classes.join("|")))
    }

    /// The entity with this id elsewhere.
    pub fn find(&self, id: WorkId<'_>) -> Result<Option<String>, FetchError> {
        let statement = match id {
            WorkId::Imdb(id) => {
                let id = id.trim();
                let digits = id.strip_prefix("tt").unwrap_or("");
                if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
                    return Ok(None);
                }
                format!("P345={id}")
            }
            WorkId::TmdbMovie(id) => format!("P4947={id}"),
            WorkId::TmdbTv(id) => format!("P4983={id}"),
        };
        Ok(self
            .search_raw(&format!("haswbstatement:{statement}"))?
            .into_iter()
            .next())
    }

    fn search_raw(&self, query: &str) -> Result<Vec<String>, FetchError> {
        let v = self.get(
            "www.wikidata.org",
            &[
                ("action", "query"),
                ("list", "search"),
                ("srlimit", &SEARCH_LIMIT.to_string()),
                ("srprop", ""),
                ("srsearch", query),
            ],
        )?;
        Ok(v["query"]["search"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|h| h["title"].as_str())
            .filter(|t| is_entity(t))
            .map(str::to_owned)
            .collect())
    }

    /// The entities `ids` that are films or series, in that order; labels,
    /// aliases and articles in `langs`.
    pub fn entities(&self, ids: &[String], langs: &[&str]) -> Result<Vec<Entity>, FetchError> {
        let ids: Vec<&str> = ids
            .iter()
            .map(String::as_str)
            .filter(|i| is_entity(i))
            .take(MAX_IDS)
            .collect();
        if ids.is_empty() {
            return Ok(Vec::new());
        }
        let sites: Vec<String> = langs.iter().map(|l| format!("{l}wiki")).collect();
        let v = self.get(
            "www.wikidata.org",
            &[
                ("action", "wbgetentities"),
                ("ids", &ids.join("|")),
                ("props", "labels|aliases|claims|sitelinks"),
                ("languages", &langs.join("|")),
                ("sitefilter", &sites.join("|")),
            ],
        )?;
        Ok(ids
            .iter()
            .filter_map(|id| entity(&v["entities"][*id]))
            .collect())
    }

    /// Names of the entities `ids` in the first of `langs` that has one.
    pub fn labels(
        &self,
        ids: &[String],
        langs: &[&str],
    ) -> Result<BTreeMap<String, String>, FetchError> {
        let mut ids: Vec<&str> = ids
            .iter()
            .map(String::as_str)
            .filter(|i| is_entity(i))
            .collect();
        ids.sort_unstable();
        ids.dedup();
        ids.truncate(MAX_IDS);
        if ids.is_empty() {
            return Ok(BTreeMap::new());
        }
        let v = self.get(
            "www.wikidata.org",
            &[
                ("action", "wbgetentities"),
                ("ids", &ids.join("|")),
                ("props", "labels"),
                ("languages", &langs.join("|")),
            ],
        )?;
        Ok(ids
            .iter()
            .filter_map(|id| {
                let labels = &v["entities"][*id]["labels"];
                let name = langs.iter().find_map(|l| labels[*l]["value"].as_str())?;
                Some(((*id).to_owned(), name.to_owned()))
            })
            .collect())
    }

    /// The introduction of article `title` of the `lang` Wikipedia; `None`
    /// if it is missing or says next to nothing.
    pub fn article(&self, lang: &str, title: &str) -> Result<Option<Article>, FetchError> {
        if !(2..=12).contains(&lang.len())
            || !lang.bytes().all(|b| b.is_ascii_lowercase() || b == b'-')
        {
            return Ok(None);
        }
        let v = self.get(
            &format!("{lang}.wikipedia.org"),
            &[
                ("action", "query"),
                ("prop", "extracts|info"),
                ("exintro", "1"),
                ("explaintext", "1"),
                ("inprop", "url"),
                ("redirects", "1"),
                ("titles", title),
                // The cache key has no host: the language keeps the
                // editions apart.
                ("uselang", lang),
            ],
        )?;
        let page = &v["query"]["pages"][0];
        let text = trim_extract(page["extract"].as_str().unwrap_or(""));
        let Some(url) = page["canonicalurl"].as_str().or(page["fullurl"].as_str()) else {
            return Ok(None);
        };
        if text.chars().count() < 40 {
            return Ok(None);
        }
        Ok(Some(Article {
            lang: lang.to_owned(),
            text,
            url: url.to_owned(),
        }))
    }

    /// Picture `file` of Commons, if its licence is free
    /// ([`is_free_licence`]) and it is a photo or a scan.
    pub fn picture(&self, file: &str) -> Result<Option<Picture>, FetchError> {
        let v = self.get(
            "commons.wikimedia.org",
            &[
                ("action", "query"),
                ("prop", "imageinfo"),
                ("iiprop", "url|size|mime|extmetadata"),
                ("iiextmetadatafilter", "LicenseShortName|Artist"),
                ("iiurlwidth", &IMAGE_WIDTH.to_string()),
                ("titles", &format!("File:{file}")),
            ],
        )?;
        let info = &v["query"]["pages"][0]["imageinfo"][0];
        let meta = |k: &str| {
            crate::tvmaze::plain_text(info["extmetadata"][k]["value"].as_str().unwrap_or(""))
        };
        let licence = meta("LicenseShortName");
        let mime = info["mime"].as_str().unwrap_or("");
        let size = |k: &str| {
            info[k]
                .as_u64()
                .and_then(|n| u32::try_from(n).ok())
                .unwrap_or(0)
        };
        let url = info["thumburl"].as_str().or(info["url"].as_str());
        let (Some(url), Some(page)) = (url, info["descriptionurl"].as_str()) else {
            return Ok(None);
        };
        if !is_free_licence(&licence)
            || !matches!(mime, "image/jpeg" | "image/png" | "image/webp")
            || !url.starts_with("https://upload.wikimedia.org/wikipedia/commons/")
        {
            return Ok(None);
        }
        Ok(Some(Picture {
            url: url.to_owned(),
            page: page.to_owned(),
            width: size("width"),
            height: size("height"),
            licence,
            author: meta("Artist").chars().take(120).collect(),
        }))
    }

    /// Deletes all cached Wikimedia data.
    pub fn purge_all(&self) -> usize {
        self.fetcher.purge_all()
    }

    fn get(&self, host: &str, query: &[(&str, &str)]) -> Result<Value, FetchError> {
        let mut query: Vec<(String, String)> = query
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect();
        query.push(("format".into(), "json".into()));
        query.push(("formatversion".into(), "2".into()));
        let request = HttpRequest {
            base: format!("https://{host}"),
            path: "/w/api.php".to_owned(),
            query,
            headers: vec![
                ("accept".into(), "application/json".into()),
                ("user-agent".into(), self.config.user_agent.clone()),
            ],
        };
        let hooks = WikimediaHooks {
            ttl: self.config.ttl,
        };
        let body = self.fetcher.fetch(&request, None, &hooks)?;
        serde_json::from_str(&body).map_err(|e| FetchError::Decode(format!("{host}: {e}")))
    }
}

struct WikimediaHooks {
    ttl: Duration,
}

fn api_error(body: &str) -> Option<String> {
    let v: Value = serde_json::from_str(body).ok()?;
    let e = v.get("error")?;
    Some(
        e["info"]
            .as_str()
            .or(e["code"].as_str())
            .unwrap_or("error")
            .to_owned(),
    )
}

impl Hooks for WikimediaHooks {
    fn error_message(&self, response: &HttpResponse) -> Option<String> {
        api_error(&response.body)
    }

    /// MediaWiki answers errors with HTTP 200.
    fn check_ok(&self, body: &str) -> Result<(), FetchError> {
        match api_error(body) {
            Some(message) => Err(FetchError::Http {
                provider: PROVIDER,
                status: 200,
                message,
            }),
            None => Ok(()),
        }
    }

    fn ttl(&self, _body: &str) -> Duration {
        self.ttl.min(MAX_CACHE_AGE)
    }
}

/// `Q` and digits.
fn is_entity(id: &str) -> bool {
    id.strip_prefix('Q')
        .is_some_and(|n| !n.is_empty() && n.len() < 12 && n.bytes().all(|b| b.is_ascii_digit()))
}

/// The words of a title without the characters the search reads as
/// operators.
fn search_words(title: &str) -> String {
    title
        .split(|c: char| !(c.is_alphanumeric() || c == '\'' || is_mark(c)))
        .filter(|w| !w.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
        .trim_matches('\'')
        .to_owned()
}

/// Vowel signs and other marks of Indic, Arabic and combining Latin
/// scripts: parts of a word that are not alphanumeric.
fn is_mark(c: char) -> bool {
    matches!(u32::from(c), 0x0300..=0x036F | 0x0610..=0x061A | 0x064B..=0x065F | 0x0900..=0x0DFF | 0x0E31..=0x0E4E | 0x200C..=0x200D)
}

/// Whole paragraphs, or else sentences, of an introduction up to
/// [`MAX_EXTRACT`].
fn trim_extract(text: &str) -> String {
    let text = text
        .lines()
        .map(|l| l.split_whitespace().collect::<Vec<_>>().join(" "))
        .filter(|l| !l.is_empty())
        .collect::<Vec<_>>()
        .join("\n");
    if text.chars().count() <= MAX_EXTRACT {
        return text;
    }
    let cut: String = text.chars().take(MAX_EXTRACT).collect();
    let end = [". ", ".\n", "। ", "。"]
        .iter()
        .filter_map(|s| cut.rfind(s).map(|i| i + s.trim_end().len()))
        .max();
    match end {
        Some(i) if i > cut.len() / 3 => cut[..i].to_owned(),
        _ => format!("{}…", cut.trim_end()),
    }
}

/// Values of property `p`: those of preferred rank if there are any, never
/// deprecated ones.
fn values<'a>(claims: &'a Value, p: &str) -> Vec<&'a Value> {
    let of = |rank: &str| -> Vec<&'a Value> {
        claims[p]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|c| c["rank"].as_str() == Some(rank))
            .map(|c| &c["mainsnak"]["datavalue"]["value"])
            .filter(|v| !v.is_null())
            .collect()
    };
    let preferred = of("preferred");
    if preferred.is_empty() {
        of("normal")
    } else {
        preferred
    }
}

fn entity(v: &Value) -> Option<Entity> {
    let id = v["id"].as_str().filter(|i| is_entity(i))?.to_owned();
    let claims = &v["claims"];
    let ids = |p: &str| -> Vec<String> {
        values(claims, p)
            .into_iter()
            .filter_map(|v| v["id"].as_str().map(str::to_owned))
            .collect()
    };
    let text = |p: &str| {
        values(claims, p)
            .into_iter()
            .find_map(Value::as_str)
            .map(str::to_owned)
    };
    let classes = ids("P31");
    let series = classes.iter().any(|c| SERIES_CLASSES.contains(&c.as_str()));
    if !series && !classes.iter().any(|c| FILM_CLASSES.contains(&c.as_str())) {
        return None;
    }
    // The earliest date: a film has one per country.
    let year = |p: &str| {
        values(claims, p)
            .into_iter()
            .filter(|v| v["precision"].as_u64().is_some_and(|n| n >= 9))
            .filter_map(|v| v["time"].as_str()?.get(1..5)?.parse::<u32>().ok())
            .filter(|y| (1870..=2200).contains(y))
            .min()
    };
    let runtime_min = values(claims, "P2047").into_iter().find_map(|v| {
        let amount: f64 = v["amount"].as_str()?.parse().ok()?;
        let minutes = match v["unit"].as_str()?.rsplit('/').next()? {
            "Q7727" => amount,
            "Q11574" => amount / 60.0,
            "Q25235" => amount * 60.0,
            _ => return None,
        };
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        (1.0..=6000.0)
            .contains(&minutes)
            .then_some(minutes.round() as u32)
    });
    let original_title = values(claims, "P1476").into_iter().find_map(|v| {
        Some((
            v["language"].as_str()?.to_owned(),
            v["text"]
                .as_str()
                .filter(|t| !t.trim().is_empty())?
                .to_owned(),
        ))
    });
    let map = |v: &Value, key: &str| -> BTreeMap<String, String> {
        v.as_object()
            .into_iter()
            .flatten()
            .filter_map(|(k, v)| Some((k.clone(), v[key].as_str()?.to_owned())))
            .collect()
    };
    Some(Entity {
        series,
        labels: map(&v["labels"], "value"),
        aliases: v["aliases"]
            .as_object()
            .into_iter()
            .flatten()
            .flat_map(|(_, a)| a.as_array().into_iter().flatten())
            .filter_map(|a| a["value"].as_str().map(str::to_owned))
            .collect(),
        original_title,
        original_language: ids("P364").into_iter().next(),
        year: year("P577")
            .or_else(|| year("P580"))
            .or_else(|| year("P571")),
        runtime_min,
        imdb: text("P345").filter(|i| i.starts_with("tt")),
        tmdb: text(if series { "P4983" } else { "P4947" }).and_then(|t| t.parse().ok()),
        genres: ids("P136"),
        directors: ids("P57"),
        cast: ids("P161"),
        poster: text("P3383"),
        image: text("P18"),
        articles: map(&v["sitelinks"], "title")
            .into_iter()
            .filter_map(|(site, title)| Some((site.strip_suffix("wiki")?.to_owned(), title)))
            .collect(),
        id,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn licences_a_paid_app_may_show() {
        for ok in [
            "CC0",
            "CC BY 4.0",
            "CC BY-SA 3.0",
            "CC BY-SA 4.0",
            "Public domain",
            "PD-India",
        ] {
            assert!(is_free_licence(ok), "{ok}");
        }
        for no in [
            "CC BY-NC 4.0",
            "CC BY-NC-SA 2.0",
            "CC BY-ND 4.0",
            "GFDL",
            "Fair use",
            "",
        ] {
            assert!(!is_free_licence(no), "{no}");
        }
    }

    #[test]
    fn the_search_gets_words_not_operators() {
        assert_eq!(
            search_words("Osuofia in London: Part-2 \"x\""),
            "Osuofia in London Part 2 x"
        );
        assert_eq!(search_words("L'Âge d'or"), "L'Âge d'or");
        assert_eq!(search_words("पथेर पांचाली"), "पथेर पांचाली");
        assert_eq!(search_words(" -:| "), "");
    }

    #[test]
    fn long_introductions_end_with_a_sentence() {
        let text = format!("{}\n\nLast words", "One two three. ".repeat(200));
        let cut = trim_extract(&text);
        assert!(cut.chars().count() <= MAX_EXTRACT);
        assert!(cut.ends_with("three."));
        assert_eq!(trim_extract("A  b.\n\n\nC."), "A b.\nC.");
    }

    #[test]
    fn only_entity_ids_are_sent() {
        assert!(is_entity("Q42"));
        assert!(!is_entity("Q"));
        assert!(!is_entity("P31"));
        assert!(!is_entity("Q42|Q1"));
    }
}
