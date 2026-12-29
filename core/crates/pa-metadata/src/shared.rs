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

use crate::cache::{CacheEntry, CacheError, ProviderCache};

/// Providers whose answers are the same for everybody and may be kept
/// (docs/legal/providers.md). Not TheTVDB and Fanart.tv (the person's own
/// key), AniDB (its terms), OpenSubtitles and subDL (downloads), AcoustID
/// and trace.moe (questions about a file).
const SHARED: &[&str] = &[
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
/// What a server did not have it may have learned by then.
const UNKNOWN: Duration = Duration::from_secs(10 * 60);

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

/// Somebody who may have the answer already: the user's own server.
pub trait AnswerSource: Send + Sync {
    /// The answers it has to `keys`, by key; the others are left out.
    ///
    /// # Errors
    ///
    /// It cannot be asked now.
    fn answers(&self, keys: &[String]) -> Result<HashMap<String, CacheEntry>, CacheError>;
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
            memory: Mutex::default(),
        }
    }

    fn memory(&self) -> MutexGuard<'_, Memory> {
        self.memory.lock().unwrap_or_else(PoisonError::into_inner)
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
            match source.answers(&[key.to_owned()]) {
                Ok(mut found) => {
                    self.memory().silent.remove(&i);
                    let Some(e) = found.remove(key).filter(|e| e.is_usable(now)) else {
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
    }

    impl AnswerSource for Server {
        fn answers(&self, keys: &[String]) -> Result<HashMap<String, CacheEntry>, CacheError> {
            self.asked.fetch_add(1, Ordering::SeqCst);
            if self.off.load(Ordering::SeqCst) {
                return Err(CacheError("off".into()));
            }
            let has = self.has.lock().unwrap();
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
