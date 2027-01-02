// SPDX-License-Identifier: MPL-2.0
//! Answers of the providers that the user's own server has already
//! (SRV-032). The server recognized the library and keeps what TMDB,
//! AniList and the others said; a device that shows the same library asks
//! it first and the provider only for what it does not have. The rest of
//! the way is the usual one, so both show the same.
//!
//! The keys are those of [`ProviderCache`]: without credentials, the same on
//! every device. Only answers about works are shared ([`is_shared`]):
//! nothing of an account, of a personal key's licence or of a download.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use crate::cache::{CacheEntry, CacheError, ProviderCache, SqliteCache};

/// Providers whose answers are the same for everybody and may be kept
/// (docs/legal/providers.md). Not TheTVDB and Fanart.tv (the person's own
/// key), AniDB (its terms), OpenSubtitles and subDL (downloads), AcoustID
/// and trace.moe (questions about a file).
pub const SHARED: &[&str] = &[
    "tmdb",
    "anilist",
    "shikimori",
    "jikan",
    "kitsu",
    "tvmaze",
    "musicbrainz",
    "coverartarchive",
    "openlibrary",
    "wikimedia",
];

/// Most keys in one question.
pub const MAX_KEYS: usize = 100;
/// A key is far shorter; a longer one is not ours.
const MAX_KEY: usize = 4096;
/// A server that did not answer is left alone for this long.
const SILENT: Duration = Duration::from_secs(60);
/// A server slower than this is left alone as well: the provider answers
/// sooner (BUG-903).
const SLOW: Duration = Duration::from_secs(4);
/// What a server did not have it may have learned by then.
const UNKNOWN: Duration = Duration::from_secs(10 * 60);

/// Of a search: the results whose cards come along. The first is almost
/// always the one.
const ALONG_RESULTS: usize = 3;
/// Most answers that come along with one.
const ALONG: usize = 60;
/// Most text that comes along with one answer.
pub const ALONG_BYTES: usize = 512 * 1024;

/// Where the pictures of the providers in [`SHARED`] lie.
const PICTURES: &[&str] = &[
    "image.tmdb.org",
    "s4.anilist.co",
    "shikimori.io",
    "media.kitsu.app",
    "static.tvmaze.com",
    "coverartarchive.org",
    "covers.openlibrary.org",
    "upload.wikimedia.org",
];

/// Whether the picture at `url` may go to the other devices of the owner,
/// and a server may fetch it for them (SRV-036). Exactly these hosts over
/// HTTPS: a device must not send its server to any other address.
#[must_use]
pub fn is_shared_picture(url: &str) -> bool {
    url.len() <= MAX_KEY
        && !url.contains(|c: char| c.is_ascii_control() || c.is_whitespace() || c == '\\')
        && url
            .strip_prefix("https://")
            .and_then(|rest| rest.split_once('/'))
            .is_some_and(|(host, _)| PICTURES.contains(&host))
}

/// The provider of `key`.
#[must_use]
pub fn provider_of(key: &str) -> &str {
    key.split_once(':').map_or("", |(p, _)| p)
}

/// Whether the answer to `key` may go to the other devices of the owner.
#[must_use]
pub fn is_shared(key: &str) -> bool {
    key.len() <= MAX_KEY && SHARED.contains(&provider_of(key))
}

/// The value of `language` in `key`.
fn language(key: &str) -> Option<&str> {
    let (_, query) = key.split_once('?')?;
    query.split('&').find_map(|p| p.strip_prefix("language="))
}

/// The TMDB titles that `key` and the answer to it are about, as the paths
/// of their cards: of a search its first results, of a card itself.
fn titles(key: &str, body: &str) -> Vec<String> {
    #[derive(serde::Deserialize)]
    struct Page {
        #[serde(default)]
        results: Vec<Found>,
    }
    #[derive(serde::Deserialize)]
    struct Found {
        id: u64,
    }
    let path = key.split('?').next().unwrap_or_default();
    let parts: Vec<&str> = path.split('/').collect();
    match parts.as_slice() {
        ["tmdb:", "search", kind @ ("movie" | "tv")] => serde_json::from_str::<Page>(body)
            .map(|p| p.results)
            .unwrap_or_default()
            .iter()
            .take(ALONG_RESULTS)
            .map(|r| format!("tmdb:/{kind}/{}", r.id))
            .collect(),
        ["tmdb:", "movie" | "tv", id] if id.parse::<u64>().is_ok() => vec![path.to_owned()],
        _ => Vec::new(),
    }
}

/// What a device asks next once it knows the answer `body` to `key`: the
/// card of the title, its people, seasons, ratings and translations, as far
/// as `cache` has them. One trip instead of one for each: a library of 5000
/// files has more than ten thousand questions. Only about the title that was
/// asked for, so nothing is said about other films of the server.
#[must_use]
pub fn along(cache: &SqliteCache, key: &str, body: &str) -> Vec<(String, CacheEntry)> {
    let wanted = language(key);
    let mut out: Vec<(String, CacheEntry)> = Vec::new();
    let mut bytes = 0;
    for title in titles(key, body) {
        // Not a prefix of the number alone: 12 is not 123.
        for start in [format!("{title}?"), format!("{title}/")] {
            for (k, e) in cache.beginning_with(&start, ALONG).unwrap_or_default() {
                let theirs = language(&k);
                let other = wanted.is_some() && theirs.is_some() && theirs != wanted;
                if k == key || other || out.len() >= ALONG || bytes + e.body.len() > ALONG_BYTES {
                    continue;
                }
                bytes += e.body.len();
                out.push((k, e));
            }
        }
    }
    out
}

/// Somebody who may have the answer already: the user's own server.
pub trait AnswerSource: Send + Sync {
    /// The answers it has to `keys`, by key; the others are left out. More
    /// may come along: what is asked next ([`along`]).
    ///
    /// # Errors
    ///
    /// It cannot be asked now.
    fn answers(&self, keys: &[String]) -> Result<HashMap<String, CacheEntry>, CacheError>;

    /// The picture at `url` ([`is_shared_picture`]); `None` (the default):
    /// it does not have it.
    ///
    /// # Errors
    ///
    /// It cannot be asked now.
    fn picture(&self, _url: &str) -> Result<Option<Vec<u8>>, CacheError> {
        Ok(None)
    }
}

#[derive(Default)]
struct Memory {
    /// Sources that did not answer, by position.
    silent: HashMap<usize, Instant>,
    /// Keys nobody had.
    unknown: HashSet<String>,
    since: Option<Instant>,
}

/// A device's own cache that asks the user's servers before a provider is
/// asked.
pub struct SharedCache {
    own: Arc<dyn ProviderCache>,
    sources: Vec<Arc<dyn AnswerSource>>,
    now: fn() -> u64,
    slow: Duration,
    memory: Mutex<Memory>,
}

impl SharedCache {
    /// `own`, with `sources` asked for what it does not have fresh.
    pub fn new(own: Arc<dyn ProviderCache>, sources: Vec<Arc<dyn AnswerSource>>) -> Self {
        Self {
            own,
            sources,
            now: || {
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map_or(0, |d| d.as_secs())
            },
            slow: SLOW,
            memory: Mutex::default(),
        }
    }

    fn memory(&self) -> MutexGuard<'_, Memory> {
        self.memory.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// What came along, for when it is asked.
    fn keep(&self, more: HashMap<String, CacheEntry>, now: u64) {
        for (key, e) in more {
            let known = |own: CacheEntry| own.is_fresh(now) || own.fetched_at >= e.fetched_at;
            if !is_shared(&key)
                || !e.is_fresh(now)
                || self.own.get(&key).ok().flatten().is_some_and(known)
            {
                continue;
            }
            let _ = self.own.put(provider_of(&key), &key, &e);
        }
    }

    fn ask(&self, key: &str) -> Option<CacheEntry> {
        {
            let mut m = self.memory();
            if m.since.is_none_or(|s| s.elapsed() > UNKNOWN) {
                m.unknown.clear();
                m.since = Some(Instant::now());
            }
            if m.unknown.contains(key) {
                return None;
            }
        }
        let now = (self.now)();
        let mut best: Option<CacheEntry> = None;
        let mut all_asked = true;
        for (i, source) in self.sources.iter().enumerate() {
            let silent = self.memory().silent.get(&i).copied();
            if silent.is_some_and(|s| s.elapsed() < SILENT) {
                all_asked = false;
                continue;
            }
            let start = Instant::now();
            match source.answers(&[key.to_owned()]) {
                Ok(mut found) => {
                    if start.elapsed() > self.slow {
                        self.memory().silent.insert(i, Instant::now());
                    } else {
                        self.memory().silent.remove(&i);
                    }
                    let answer = found.remove(key).filter(|e| e.is_usable(now));
                    self.keep(found, now);
                    let Some(e) = answer else {
                        continue;
                    };
                    let fresh = e.is_fresh(now);
                    if best.as_ref().is_none_or(|b| b.fetched_at < e.fetched_at) {
                        best = Some(e);
                    }
                    if fresh {
                        break;
                    }
                }
                Err(e) => {
                    tracing::debug!("own server not asked for answers: {e}");
                    self.memory().silent.insert(i, Instant::now());
                    all_asked = false;
                }
            }
        }
        if best.is_none() && all_asked {
            self.memory().unknown.insert(key.to_owned());
        }
        best
    }
}

impl ProviderCache for SharedCache {
    fn asks_further(&self) -> bool {
        !self.sources.is_empty()
    }

    fn get(&self, key: &str) -> Result<Option<CacheEntry>, CacheError> {
        let own = self.own.get(key)?;
        if self.sources.is_empty()
            || !is_shared(key)
            || own.as_ref().is_some_and(|e| e.is_fresh((self.now)()))
        {
            return Ok(own);
        }
        let Some(theirs) = self.ask(key) else {
            return Ok(own);
        };
        if own
            .as_ref()
            .is_some_and(|o| o.fetched_at >= theirs.fetched_at)
        {
            return Ok(own);
        }
        // Kept, so the title stays when the server is off.
        let _ = self.own.put(provider_of(key), key, &theirs);
        Ok(Some(theirs))
    }

    fn put(&self, provider: &str, key: &str, entry: &CacheEntry) -> Result<(), CacheError> {
        self.own.put(provider, key, entry)
    }

    fn purge_older_than(&self, unix_cutoff: u64) -> Result<usize, CacheError> {
        self.own.purge_older_than(unix_cutoff)
    }

    fn purge_provider(&self, provider: &str) -> Result<usize, CacheError> {
        self.own.purge_provider(provider)
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

    use super::*;
    use crate::cache::MemoryCache;

    #[derive(Default)]
    struct Server {
        has: Mutex<HashMap<String, CacheEntry>>,
        asked: AtomicUsize,
        off: AtomicBool,
        /// Sends all it has with every answer.
        generous: AtomicBool,
    }

    impl AnswerSource for Server {
        fn answers(&self, keys: &[String]) -> Result<HashMap<String, CacheEntry>, CacheError> {
            self.asked.fetch_add(1, Ordering::SeqCst);
            if self.off.load(Ordering::SeqCst) {
                return Err(CacheError("off".into()));
            }
            let has = self.has.lock().unwrap();
            if self.generous.load(Ordering::SeqCst) {
                return Ok(has.clone());
            }
            let found = keys
                .iter()
                .filter_map(|k| Some((k.clone(), has.get(k)?.clone())));
            Ok(found.collect())
        }
    }

    const NOW: u64 = 1_000_000_000;

    fn entry(body: &str, fetched_at: u64, ttl: u64) -> CacheEntry {
        CacheEntry {
            body: body.into(),
            fetched_at,
            expires_at: fetched_at + ttl,
        }
    }

    fn pair() -> (Arc<MemoryCache>, Arc<Server>, SharedCache) {
        let (own, server) = (
            Arc::new(MemoryCache::default()),
            Arc::new(Server::default()),
        );
        let mut c = SharedCache::new(own.clone(), vec![server.clone()]);
        c.now = || NOW;
        (own, server, c)
    }

    #[test]
    fn only_pictures_of_the_shared_providers() {
        assert!(is_shared_picture("https://image.tmdb.org/t/p/w342/a.jpg"));
        for url in [
            "http://image.tmdb.org/t/p/w342/a.jpg",
            "https://image.tmdb.org",
            "https://image.tmdb.org:8080/a.jpg",
            "https://image.tmdb.org@127.0.0.1/a.jpg",
            "https://127.0.0.1\\@image.tmdb.org/a.jpg",
            "https://image.tmdb.org.example/a.jpg",
            "https://assets.fanart.tv/a.jpg",
            "file:///etc/passwd",
        ] {
            assert!(!is_shared_picture(url), "{url}");
        }
    }

    #[test]
    fn the_server_is_asked_once_and_its_answer_stays() {
        let (own, server, c) = pair();
        let e = entry("dune", NOW - 10, 100);
        server
            .has
            .lock()
            .unwrap()
            .insert("tmdb:/movie/1".into(), e.clone());
        for _ in 0..3 {
            assert_eq!(c.get("tmdb:/movie/1").unwrap().as_ref(), Some(&e));
        }
        assert_eq!(server.asked.load(Ordering::SeqCst), 1);
        server.off.store(true, Ordering::SeqCst);
        assert_eq!(own.get("tmdb:/movie/1").unwrap(), Some(e));
    }

    /// BUG-903: what a slow server says is used, and it is left alone.
    #[test]
    fn a_slow_server_is_asked_once() {
        let (own, server, mut c) = pair();
        let e = entry("theirs", NOW - 10, 100);
        *server.has.lock().unwrap() = [
            ("tmdb:/movie/1".to_owned(), e.clone()),
            ("tmdb:/movie/2".to_owned(), e.clone()),
        ]
        .into();
        c.slow = Duration::ZERO;
        assert_eq!(c.get("tmdb:/movie/1").unwrap(), Some(e.clone()));
        assert_eq!(c.get("tmdb:/movie/2").unwrap(), None);
        assert_eq!(server.asked.load(Ordering::SeqCst), 1);
        assert_eq!(own.get("tmdb:/movie/1").unwrap(), Some(e));
    }

    #[test]
    fn what_comes_along_is_not_asked_for() {
        let (own, server, c) = pair();
        let (card, people) = (entry("card", NOW - 10, 100), entry("people", NOW - 10, 100));
        // This server sends everything it has.
        *server.has.lock().unwrap() = [
            ("tmdb:/movie/1?language=ru".to_owned(), card.clone()),
            ("tmdb:/movie/1/credits".to_owned(), people.clone()),
            ("tmdb:/movie/1/old".to_owned(), entry("old", NOW - 200, 100)),
            ("tvdb:/movies/1".to_owned(), card.clone()),
        ]
        .into();
        server.generous.store(true, Ordering::SeqCst);
        let mine = entry("mine", NOW - 5, 100);
        own.put("tmdb", "tmdb:/movie/1/videos", &mine).unwrap();
        server.has.lock().unwrap().insert(
            "tmdb:/movie/1/videos".into(),
            entry("theirs", NOW - 50, 100),
        );
        let got = |k: &str| c.get(k).unwrap();
        assert_eq!(got("tmdb:/movie/1?language=ru"), Some(card));
        assert_eq!(got("tmdb:/movie/1/credits"), Some(people));
        assert_eq!(got("tmdb:/movie/1/videos"), Some(mine));
        assert_eq!(server.asked.load(Ordering::SeqCst), 1);
        assert_eq!(own.get("tmdb:/movie/1/old").unwrap(), None);
        assert_eq!(own.get("tvdb:/movies/1").unwrap(), None);
    }

    #[test]
    fn a_title_comes_with_its_card_and_no_other() {
        let cache = SqliteCache::in_memory().unwrap();
        let e = entry("{}", NOW, 100);
        for key in [
            "tmdb:/movie/12?language=ru",
            "tmdb:/movie/12?language=uk",
            "tmdb:/movie/12/credits?language=ru",
            "tmdb:/movie/12/translations",
            "tmdb:/movie/12/images?include_image_language=uk,en",
            "tmdb:/movie/123?language=ru",
            "tmdb:/movie/9/credits?language=ru",
            "tmdb:/tv/12?language=ru",
        ] {
            cache.put("tmdb", key, &e).unwrap();
        }
        let with = |key: &str, body: &str| -> Vec<String> {
            along(&cache, key, body)
                .into_iter()
                .map(|(k, _)| k)
                .collect()
        };
        let film = [
            "tmdb:/movie/12?language=ru",
            "tmdb:/movie/12/credits?language=ru",
            "tmdb:/movie/12/images?include_image_language=uk,en",
            "tmdb:/movie/12/translations",
        ];
        let found = r#"{"results":[{"id":12},{"id":77}]}"#;
        assert_eq!(with("tmdb:/search/movie?language=ru&query=x", found), film);
        assert_eq!(with("tmdb:/movie/12?language=ru", "{}"), film[1..]);
        for nothing in [
            "tmdb:/movie/12/credits?language=ru",
            "tmdb:/movie/12/",
            "tmdb:/collection/12",
            "anilist:/movie/12",
        ] {
            assert_eq!(with(nothing, found), Vec::<String>::new(), "{nothing}");
        }
        assert!(with("tmdb:/search/movie?query=x", "not json").is_empty());

        // Not without end.
        let big = entry(&"x".repeat(200 * 1024), NOW, 100);
        for season in 1..=9 {
            let key = format!("tmdb:/tv/5/season/{season}?language=ru");
            cache.put("tmdb", &key, &big).unwrap();
        }
        assert_eq!(with("tmdb:/tv/5?language=ru", "{}").len(), 2);
    }

    #[test]
    fn what_it_does_not_have_is_not_asked_again_and_again() {
        let (_, server, c) = pair();
        for _ in 0..5 {
            assert_eq!(c.get("tmdb:/movie/2").unwrap(), None);
        }
        assert_eq!(server.asked.load(Ordering::SeqCst), 1);
        // Off: one try, then the providers are on their own for a while.
        server.off.store(true, Ordering::SeqCst);
        for i in 0..5 {
            assert_eq!(c.get(&format!("tmdb:/movie/{}", i + 10)).unwrap(), None);
        }
        assert_eq!(server.asked.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn the_newer_answer_wins_and_a_private_one_never_leaves() {
        let (own, server, c) = pair();
        let old = entry("old", NOW - 900, 100);
        own.put("tmdb", "tmdb:/a", &old).unwrap();
        server
            .has
            .lock()
            .unwrap()
            .insert("tmdb:/a".into(), entry("older", NOW - 5_000, 100));
        assert_eq!(c.get("tmdb:/a").unwrap(), Some(old));
        for key in ["tvdb:/a", "opensubtitles:/a", "acoustid:/a", "nothing", ""] {
            assert!(!is_shared(key), "{key}");
            let _ = c.get(key).unwrap();
        }
        assert_eq!(server.asked.load(Ordering::SeqCst), 1);
        assert!(!is_shared(&format!("tmdb:{}", "a".repeat(MAX_KEY))));
    }
}
