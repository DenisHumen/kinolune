// SPDX-License-Identifier: MPL-2.0
//! The anime data of a metadata run: the anime database ([`AnimeDb`]) and
//! the Anime-Lists list ([`AnimeLists`]), refreshed at most once a day. The
//! Flutter app and Apple TV take both from here: devices that recognise an
//! anime the same way ask the providers the same questions, and an answer
//! one of them has is of use to the other (BUG-902).

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use pa_anime_mappings::MappingIndex;
use pa_metadata::http::UreqTransport;

use crate::{AnimeDb, AnimeLists, AnimeTitles};

/// The folder of the updates next to the provider cache.
#[must_use]
pub fn updates_dir(metadata_cache_dir: &Path) -> PathBuf {
    metadata_cache_dir.join("anime-mappings")
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

fn transport(seconds: u64) -> UreqTransport {
    UreqTransport::with_timeout(pa_metadata::USER_AGENT, Duration::from_secs(seconds))
}

/// One update of the anime data at a time: the check at the start, one by
/// hand and a run share `manifest.json` (read, change, rename).
static UPDATES: Mutex<()> = Mutex::new(());

/// Holds [`UPDATES`] while `f` refreshes something in the folder.
pub fn exclusive<T>(f: impl FnOnce() -> T) -> T {
    let _guard = UPDATES.lock().unwrap_or_else(PoisonError::into_inner);
    f()
}

/// Asks upstream for a newer database; an error leaves the one in use.
pub fn refresh_titles(db: &AnimeDb) {
    let _ = exclusive(|| db.refresh(&transport(120), now(), false));
}

/// Asks upstream for a newer Anime-Lists list (it has no licence, so an app
/// never ships it); an error leaves the last one.
pub fn refresh_lists(dir: &Path) {
    let lists = AnimeLists::new(dir);
    let _ = exclusive(|| lists.refresh(&transport(60), now(), false));
}

/// What was built last and what it was built from: reading and building take
/// a moment, and a run follows every scan.
type Cached<T> = Mutex<Option<(String, Arc<T>)>>;
static LISTS: Cached<MappingIndex> = Mutex::new(None);
static TITLES: Cached<AnimeTitles> = Mutex::new(None);

fn cached<T>(
    cache: &Cached<T>,
    key: Option<String>,
    build: impl FnOnce() -> Option<T>,
) -> Option<Arc<T>> {
    let key = key?;
    let mut last = cache.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some((k, built)) = last.as_ref()
        && *k == key
    {
        return Some(Arc::clone(built));
    }
    let built = Arc::new(build()?);
    *last = Some((key, Arc::clone(&built)));
    Some(built)
}

/// Whether the device has an Anime-Lists list.
#[must_use]
pub fn has_lists(dir: &Path) -> bool {
    AnimeLists::new(dir).key().is_some()
}

/// The last downloaded Anime-Lists list; `None` before the first download.
#[must_use]
pub fn lists(dir: &Path) -> Option<Arc<MappingIndex>> {
    let lists = AnimeLists::new(dir);
    cached(&LISTS, lists.key(), || lists.load().ok().flatten())
}

/// The title index of `db`; `None` when the device has no database.
#[must_use]
pub fn titles(db: &AnimeDb) -> Option<Arc<AnimeTitles>> {
    cached(&TITLES, db.key(), || {
        Some(AnimeTitles::new(db.load().ok().flatten()?.entries))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_did_not_change_is_built_once() {
        let cache: Cached<u32> = Mutex::new(None);
        let mut built = 0;
        let mut get = |key: Option<&str>, made: Option<u32>| {
            cached(&cache, key.map(str::to_owned), || {
                built += 1;
                made
            })
            .map(|v| *v)
        };
        assert_eq!(get(None, Some(1)), None);
        assert_eq!(get(Some("a"), Some(1)), Some(1));
        assert_eq!(get(Some("a"), Some(2)), Some(1));
        assert_eq!(get(Some("b"), None), None);
        assert_eq!(get(Some("b"), Some(3)), Some(3));
        assert_eq!(built, 3);
    }
}
