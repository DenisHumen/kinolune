// SPDX-License-Identifier: MPL-2.0
//! `ProviderCache`: provider responses with a freshness TTL and a hard age
//! limit.
//!
//! Two clocks per entry: `expires_at` says when the entry should be
//! refreshed, but a *stale* entry is still served when the provider cannot
//! be reached (offline, no key, rate limited). Nothing is ever served or
//! kept past [`MAX_CACHE_AGE`] after it was fetched: TMDB's terms forbid
//! caching its data for more than six months (docs/legal/providers.md, TMDB
//! §6). [`ProviderCache::purge_older_than`] removes such entries, and
//! [`ProviderCache::purge_provider`] removes everything of one provider (for
//! when a licence ends).

use std::collections::HashMap;
use std::path::Path;
use std::sync::Mutex;
use std::time::Duration;

use rusqlite::{Connection, OptionalExtension, params};

/// Hard limit for keeping any provider response: 182 days, just under six
/// months.
pub const MAX_CACHE_AGE: Duration = Duration::from_secs(182 * 24 * 3600);

/// One cached response body.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CacheEntry {
    /// Response body as received.
    pub body: String,
    /// When it was fetched (Unix seconds).
    pub fetched_at: u64,
    /// When it should be refreshed (Unix seconds).
    pub expires_at: u64,
}

/// An answer that was old when it came is not asked for again before this:
/// whoever kept it would give the same one.
const MIN_FRESH: Duration = Duration::from_secs(3600);

impl CacheEntry {
    /// An answer `age` seconds old (kept by our service, SUB-014) that is
    /// good for `ttl` from when the provider gave it.
    pub(crate) fn received(body: String, now: u64, age: u64, ttl: Duration) -> Self {
        let ttl = ttl.min(MAX_CACHE_AGE);
        let fetched_at = now.saturating_sub(age);
        let expires_at = fetched_at
            .saturating_add(ttl.as_secs())
            .max(now.saturating_add(ttl.min(MIN_FRESH).as_secs()));
        Self {
            body,
            fetched_at,
            expires_at,
        }
    }

    /// Fresh: may be used without asking the provider.
    pub fn is_fresh(&self, now: u64) -> bool {
        now < self.expires_at && self.is_usable(now)
    }

    /// Within the hard age limit: may be used as a fallback.
    pub fn is_usable(&self, now: u64) -> bool {
        now.saturating_sub(self.fetched_at) < MAX_CACHE_AGE.as_secs()
    }
}

/// Cache failure (I/O, corrupt database). Clients treat it as a miss.
#[derive(Debug, thiserror::Error)]
#[error("provider cache: {0}")]
pub struct CacheError(pub String);

impl From<rusqlite::Error> for CacheError {
    fn from(e: rusqlite::Error) -> Self {
        Self(e.to_string())
    }
}

/// Storage for provider responses. Keys are credential-free.
pub trait ProviderCache: Send + Sync {
    /// The entry for `key`, fresh or not.
    fn get(&self, key: &str) -> Result<Option<CacheEntry>, CacheError>;
    /// Stores or replaces the entry for `key`.
    fn put(&self, provider: &str, key: &str, entry: &CacheEntry) -> Result<(), CacheError>;
    /// Deletes entries fetched before `unix_cutoff`; returns how many.
    fn purge_older_than(&self, unix_cutoff: u64) -> Result<usize, CacheError>;
    /// Deletes every entry of `provider`; returns how many.
    fn purge_provider(&self, provider: &str) -> Result<usize, CacheError>;
    /// Whether it asks somebody else too (the user's own server, SRV-036),
    /// so that it is worth a question without a key of the provider.
    fn asks_further(&self) -> bool {
        false
    }
}

/// No caching at all.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoCache;

impl ProviderCache for NoCache {
    fn get(&self, _: &str) -> Result<Option<CacheEntry>, CacheError> {
        Ok(None)
    }
    fn put(&self, _: &str, _: &str, _: &CacheEntry) -> Result<(), CacheError> {
        Ok(())
    }
    fn purge_older_than(&self, _: u64) -> Result<usize, CacheError> {
        Ok(0)
    }
    fn purge_provider(&self, _: &str) -> Result<usize, CacheError> {
        Ok(0)
    }
}

/// In-process cache (tests, short-lived tools).
#[derive(Debug, Default)]
pub struct MemoryCache {
    entries: Mutex<HashMap<String, (String, CacheEntry)>>,
}

impl MemoryCache {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, (String, CacheEntry)>> {
        self.entries.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Number of entries.
    pub fn len(&self) -> usize {
        self.lock().len()
    }

    /// True when empty.
    pub fn is_empty(&self) -> bool {
        self.lock().is_empty()
    }
}

impl ProviderCache for MemoryCache {
    fn get(&self, key: &str) -> Result<Option<CacheEntry>, CacheError> {
        Ok(self.lock().get(key).map(|(_, e)| e.clone()))
    }

    fn put(&self, provider: &str, key: &str, entry: &CacheEntry) -> Result<(), CacheError> {
        self.lock()
            .insert(key.to_owned(), (provider.to_owned(), entry.clone()));
        Ok(())
    }

    fn purge_older_than(&self, unix_cutoff: u64) -> Result<usize, CacheError> {
        let mut map = self.lock();
        let before = map.len();
        map.retain(|_, (_, e)| e.fetched_at >= unix_cutoff);
        Ok(before - map.len())
    }

    fn purge_provider(&self, provider: &str) -> Result<usize, CacheError> {
        let mut map = self.lock();
        let before = map.len();
        map.retain(|_, (p, _)| p != provider);
        Ok(before - map.len())
    }
}

/// Persistent cache in its own SQLite file (in the platform cache
/// directory, not in the library database: it is disposable).
#[derive(Debug)]
pub struct SqliteCache {
    conn: Mutex<Connection>,
}

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS provider_cache (
    key        TEXT PRIMARY KEY NOT NULL,
    provider   TEXT NOT NULL,
    body       TEXT NOT NULL,
    fetched_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL
) STRICT;
CREATE INDEX IF NOT EXISTS provider_cache_fetched ON provider_cache (fetched_at);
CREATE INDEX IF NOT EXISTS provider_cache_provider ON provider_cache (provider);
";

impl SqliteCache {
    /// Opens or creates the cache database at `path`.
    pub fn open(path: &Path) -> Result<Self, CacheError> {
        let conn = Connection::open(path)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        Self::init(conn)
    }

    /// A cache that lives in memory only.
    pub fn in_memory() -> Result<Self, CacheError> {
        Self::init(Connection::open_in_memory()?)
    }

    fn init(conn: Connection) -> Result<Self, CacheError> {
        conn.busy_timeout(Duration::from_secs(5))?;
        conn.execute_batch(SCHEMA)?;
        Ok(Self {
            conn: Mutex::new(conn),
        })
    }

    /// The entries whose key begins with `start`, by key, at most `limit`.
    pub fn beginning_with(
        &self,
        start: &str,
        limit: usize,
    ) -> Result<Vec<(String, CacheEntry)>, CacheError> {
        let conn = self.lock();
        // The key itself is the index: from `start` on, while it fits.
        let mut rows = conn.prepare_cached(
            "SELECT key, body, fetched_at, expires_at FROM provider_cache
             WHERE key >= ?1 ORDER BY key LIMIT ?2",
        )?;
        let limit = i64::try_from(limit).unwrap_or(i64::MAX);
        let mut rows = rows.query(params![start, limit])?;
        let mut out = Vec::new();
        while let Some(row) = rows.next()? {
            let key: String = row.get(0)?;
            if !key.starts_with(start) {
                break;
            }
            let entry = CacheEntry {
                body: row.get(1)?,
                fetched_at: from_sql(row.get(2)?),
                expires_at: from_sql(row.get(3)?),
            };
            out.push((key, entry));
        }
        Ok(out)
    }

    /// What the cache holds of `providers`, without the answers themselves
    /// (SYNC-027).
    pub fn held(&self, providers: &[&str]) -> Result<Vec<Held>, CacheError> {
        let conn = self.lock();
        let mut rows = conn.prepare_cached(
            "SELECT key, fetched_at, expires_at, length(body) FROM provider_cache
             WHERE provider = ?1",
        )?;
        let mut out = Vec::new();
        for provider in providers {
            let found = rows.query_map([provider], |r| {
                Ok(Held {
                    key: r.get(0)?,
                    fetched_at: from_sql(r.get(1)?),
                    expires_at: from_sql(r.get(2)?),
                    len: usize::try_from(r.get::<_, i64>(3)?).unwrap_or(usize::MAX),
                })
            })?;
            for h in found {
                out.push(h?);
            }
        }
        Ok(out)
    }

    /// Changes when an answer comes or goes: how many there are and when the
    /// newest was fetched.
    pub fn stamp(&self) -> Result<(u64, u64), CacheError> {
        Ok(self.lock().query_row(
            "SELECT count(*), ifnull(max(fetched_at), 0) FROM provider_cache",
            [],
            |r| Ok((from_sql(r.get(0)?), from_sql(r.get(1)?))),
        )?)
    }

    /// Stores answers of another device of the owner, `(provider, key,
    /// answer)`, unless an own one is as new. Returns how many were taken.
    pub fn put_newer(&self, entries: &[(String, String, CacheEntry)]) -> Result<usize, CacheError> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let mut taken = 0;
        {
            let mut put = tx.prepare_cached(
                "INSERT INTO provider_cache (key, provider, body, fetched_at, expires_at)
                 VALUES (?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT (key) DO UPDATE SET body = excluded.body,
                     fetched_at = excluded.fetched_at, expires_at = excluded.expires_at
                 WHERE excluded.fetched_at > provider_cache.fetched_at",
            )?;
            for (provider, key, e) in entries {
                taken += put.execute(params![
                    key,
                    provider,
                    e.body,
                    to_sql(e.fetched_at),
                    to_sql(e.expires_at)
                ])?;
            }
        }
        tx.commit()?;
        Ok(taken)
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Connection> {
        self.conn.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// An answer in the cache, without its text ([`SqliteCache::held`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Held {
    /// Credential-free, as in [`ProviderCache`].
    pub key: String,
    /// Unix seconds.
    pub fetched_at: u64,
    /// Unix seconds.
    pub expires_at: u64,
    /// Characters of the answer.
    pub len: usize,
}

fn to_sql(v: u64) -> i64 {
    i64::try_from(v).unwrap_or(i64::MAX)
}

fn from_sql(v: i64) -> u64 {
    u64::try_from(v).unwrap_or(0)
}

impl ProviderCache for SqliteCache {
    fn get(&self, key: &str) -> Result<Option<CacheEntry>, CacheError> {
        let conn = self.lock();
        let entry = conn
            .query_row(
                "SELECT body, fetched_at, expires_at FROM provider_cache WHERE key = ?1",
                params![key],
                |row| {
                    Ok(CacheEntry {
                        body: row.get(0)?,
                        fetched_at: from_sql(row.get(1)?),
                        expires_at: from_sql(row.get(2)?),
                    })
                },
            )
            .optional()?;
        Ok(entry)
    }

    fn put(&self, provider: &str, key: &str, entry: &CacheEntry) -> Result<(), CacheError> {
        self.lock().execute(
            "INSERT INTO provider_cache (key, provider, body, fetched_at, expires_at)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT (key) DO UPDATE SET provider = excluded.provider,
                 body = excluded.body, fetched_at = excluded.fetched_at,
                 expires_at = excluded.expires_at",
            params![
                key,
                provider,
                entry.body,
                to_sql(entry.fetched_at),
                to_sql(entry.expires_at)
            ],
        )?;
        Ok(())
    }

    fn purge_older_than(&self, unix_cutoff: u64) -> Result<usize, CacheError> {
        Ok(self.lock().execute(
            "DELETE FROM provider_cache WHERE fetched_at < ?1",
            params![to_sql(unix_cutoff)],
        )?)
    }

    fn purge_provider(&self, provider: &str) -> Result<usize, CacheError> {
        Ok(self.lock().execute(
            "DELETE FROM provider_cache WHERE provider = ?1",
            params![provider],
        )?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(fetched_at: u64, ttl: u64) -> CacheEntry {
        CacheEntry {
            body: format!("{{\"at\":{fetched_at}}}"),
            fetched_at,
            expires_at: fetched_at + ttl,
        }
    }

    fn contract(cache: &dyn ProviderCache) {
        assert_eq!(cache.get("a").unwrap(), None);
        cache.put("tmdb", "a", &entry(100, 10)).unwrap();
        cache.put("tmdb", "b", &entry(200, 10)).unwrap();
        cache.put("anilist", "c", &entry(50, 10)).unwrap();
        assert_eq!(cache.get("a").unwrap(), Some(entry(100, 10)));
        cache.put("tmdb", "a", &entry(150, 10)).unwrap();
        assert_eq!(cache.get("a").unwrap(), Some(entry(150, 10)));
        assert_eq!(cache.purge_older_than(151).unwrap(), 2);
        assert_eq!(cache.get("c").unwrap(), None);
        assert!(cache.get("b").unwrap().is_some());
        assert_eq!(cache.purge_provider("tmdb").unwrap(), 1);
        assert_eq!(cache.get("b").unwrap(), None);
    }

    #[test]
    fn an_old_answer_lives_from_when_the_provider_gave_it() {
        let day = Duration::from_secs(86_400);
        let got = |age, ttl| CacheEntry::received(String::new(), 1_000_000, age, ttl);
        assert_eq!(got(0, day).expires_at, 1_086_400);
        let e = got(80_000, day);
        assert_eq!((e.fetched_at, e.expires_at), (920_000, 1_006_400));
        // Older than its time: not asked for again at once.
        assert_eq!(got(90_000, day).expires_at, 1_003_600);
        // A short life is not made longer.
        let short = Duration::from_secs(60);
        assert_eq!(got(90_000, short).expires_at, 1_000_060);
        assert_eq!(
            got(0, MAX_CACHE_AGE * 2).expires_at,
            1_000_000 + MAX_CACHE_AGE.as_secs()
        );
    }

    #[test]
    fn memory_cache_contract() {
        contract(&MemoryCache::default());
    }

    #[test]
    fn sqlite_cache_contract() {
        contract(&SqliteCache::in_memory().unwrap());
    }

    #[test]
    fn sqlite_cache_persists() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("provider-cache.sqlite");
        SqliteCache::open(&path)
            .unwrap()
            .put("tmdb", "k", &entry(1, 2))
            .unwrap();
        let reopened = SqliteCache::open(&path).unwrap();
        assert_eq!(reopened.get("k").unwrap(), Some(entry(1, 2)));
    }

    #[test]
    fn freshness_and_hard_age() {
        let e = entry(1_000, 100);
        assert!(e.is_fresh(1_050));
        assert!(!e.is_fresh(1_100));
        assert!(e.is_usable(1_100));
        let limit = 1_000 + MAX_CACHE_AGE.as_secs();
        assert!(e.is_usable(limit - 1));
        assert!(!e.is_usable(limit));
        // A TTL longer than the hard limit does not make an entry fresh.
        let long = entry(0, u64::MAX / 2);
        assert!(!long.is_fresh(MAX_CACHE_AGE.as_secs()));
    }

    #[test]
    fn answers_of_another_device_do_not_replace_newer_ones() {
        let cache = SqliteCache::in_memory().unwrap();
        cache.put("tmdb", "tmdb:/a", &entry(100, 10)).unwrap();
        let put = |at| {
            let e = ("tmdb".to_owned(), "tmdb:/a".to_owned(), entry(at, 10));
            cache.put_newer(&[e]).unwrap()
        };
        assert_eq!((put(90), put(100), put(120)), (0, 0, 1));
        cache.put("tvdb", "tvdb:/b", &entry(500, 10)).unwrap();
        let held = cache.held(&["tmdb", "anilist"]).unwrap();
        assert_eq!(held.len(), 1);
        assert_eq!((held[0].fetched_at, held[0].expires_at), (120, 130));
        assert_eq!(cache.stamp().unwrap(), (2, 500));
    }
}
