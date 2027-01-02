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

use crate::{AnimeDb, AnimeDbOrigin, AnimeLists, AnimeTitles};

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

/// The last downloaded Anime-Lists list; `None` before the first download.
#[must_use]
pub fn lists(dir: &Path) -> Option<Arc<MappingIndex>> {
    AnimeLists::new(dir).load().ok().flatten().map(Arc::new)
}

/// The title index of the last database loaded: building it takes a moment,
/// a run follows every scan.
type Cached = ((AnimeDbOrigin, String), Arc<AnimeTitles>);
static TITLES: Mutex<Option<Cached>> = Mutex::new(None);

/// The title index of `db`; `None` when the device has no database.
#[must_use]
pub fn titles(db: &AnimeDb) -> Option<Arc<AnimeTitles>> {
    let info = db.info()?;
    let key = (info.origin, info.tag);
    let mut cached = TITLES.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some((k, titles)) = cached.as_ref()
        && *k == key
    {
        return Some(Arc::clone(titles));
    }
    let loaded = db.load().ok().flatten()?;
    let titles = Arc::new(AnimeTitles::new(loaded.entries));
    *cached = Some(((loaded.info.origin, loaded.info.tag), Arc::clone(&titles)));
    Some(titles)
}
