// SPDX-License-Identifier: MPL-2.0
//! Read side of the library for the Apple TV app (TV-007, LIB-001).
//!
//! [`CoreLibraryBrowser`] opens the core's library database
//! (`kinolune-core.db`, `pa-catalog`) and returns what the Home, grid and
//! Detail screens show: Continue Watching with Up Next, recently added
//! movies and shows, all movies and shows, the episodes of a show, one item
//! and its genres. Playing items — their files through the stream proxy,
//! progress writes, sources and their passwords — is in `media.rs`
//! (TV-009); scanning and metadata come with later tasks.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use pa_catalog as c;

/// Why the library could not be read.
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum LibraryBrowseError {
    /// The database could not be opened (missing directory, not a database,
    /// a newer schema).
    #[error("library unavailable: {details}")]
    Unavailable {
        /// Details for logs.
        details: String,
    },
    /// A bad item id (not `m<n>`, `s<n>`, `e<n>` or `t<n>`), or an id of the
    /// wrong kind (episodes of a movie).
    #[error("invalid request: {details}")]
    Invalid {
        /// Details for logs.
        details: String,
    },
    /// A query failed.
    #[error("library query failed: {details}")]
    Failed {
        /// Details for logs.
        details: String,
    },
}

impl From<c::Error> for LibraryBrowseError {
    fn from(e: c::Error) -> Self {
        match e {
            c::Error::Invalid(details) => Self::Invalid { details },
            other => Self::Failed {
                details: other.to_string(),
            },
        }
    }
}

/// Kind of a library item.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum LibraryItemKind {
    Movie,
    /// A show or an anime series.
    Show,
    Episode,
    Track,
}

impl From<c::ItemKind> for LibraryItemKind {
    fn from(k: c::ItemKind) -> Self {
        match k {
            c::ItemKind::Movie => Self::Movie,
            c::ItemKind::Show => Self::Show,
            c::ItemKind::Episode => Self::Episode,
            c::ItemKind::Track => Self::Track,
        }
    }
}

impl From<LibraryItemKind> for c::ItemKind {
    fn from(k: LibraryItemKind) -> Self {
        match k {
            LibraryItemKind::Movie => Self::Movie,
            LibraryItemKind::Show => Self::Show,
            LibraryItemKind::Episode => Self::Episode,
            LibraryItemKind::Track => Self::Track,
        }
    }
}

/// A movie, show, episode or track, as a screen shows it.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LibraryItem {
    /// `m<work>`, `s<work>`, `e<episode>` or `t<track>`.
    pub id: String,
    pub kind: LibraryItemKind,
    pub title: String,
    pub original_title: Option<String>,
    pub year: Option<i64>,
    pub overview: Option<String>,
    /// Episodes: id of the show item.
    pub show_id: Option<String>,
    pub season: Option<i64>,
    pub episode: Option<i64>,
    pub duration_ms: Option<i64>,
    pub added_at_ms: Option<i64>,
    /// Poster, an https or `file://` URL (episodes: the show's).
    pub poster_url: Option<String>,
    /// Backdrop (episodes: the episode still).
    pub backdrop_url: Option<String>,
    /// Versions of a movie or episode (LIB-010); 1 for shows.
    pub version_count: u32,
}

impl From<c::Item> for LibraryItem {
    fn from(i: c::Item) -> Self {
        Self {
            id: i.id.to_string(),
            kind: i.kind.into(),
            title: i.title,
            original_title: i.original_title,
            year: i.year,
            overview: i.overview,
            show_id: i.show_id.map(|s| s.to_string()),
            season: i.season,
            episode: i.episode,
            duration_ms: i.duration_ms,
            added_at_ms: i.added_at_ms,
            poster_url: i.poster_url,
            backdrop_url: i.backdrop_url,
            version_count: i.version_count,
        }
    }
}

/// An average user rating of a service (TV-019).
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LibraryRating {
    /// `tmdb`, `anilist`, `shikimori`, …
    pub provider: String,
    /// 0–10.
    pub value: f64,
    pub votes: Option<i64>,
}

impl From<c::Rating> for LibraryRating {
    fn from(r: c::Rating) -> Self {
        Self {
            provider: r.provider,
            value: r.value,
            votes: r.votes,
        }
    }
}

/// The age rating of an item, one for the badge (TV-019).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LibraryAgeRating {
    /// As its country writes it: `PG-13`, `TV-MA`, `16`, `18+`.
    pub label: String,
    /// ISO 3166-1 alpha-2; '' for the parent's own rating.
    pub country: String,
    pub min_age: u8,
}

/// Watch progress of an item.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LibraryProgress {
    pub position_ms: i64,
    /// 0 if unknown.
    pub duration_ms: i64,
    pub updated_at_ms: i64,
    pub watched: bool,
}

impl From<c::ItemProgress> for LibraryProgress {
    fn from(p: c::ItemProgress) -> Self {
        Self {
            position_ms: p.position_ms,
            duration_ms: p.duration_ms,
            updated_at_ms: p.updated_at_ms,
            watched: p.watched,
        }
    }
}

/// An entry of Continue Watching.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LibraryContinueItem {
    pub item: LibraryItem,
    pub progress: LibraryProgress,
    /// Up Next: the episode after a finished one, not a started item.
    pub up_next: bool,
}

/// What a search found (TV-021), each list best first.
#[derive(Debug, Clone, Default, PartialEq, uniffi::Record)]
pub struct LibrarySearchResults {
    pub movies: Vec<LibraryItem>,
    /// Shows and anime series.
    pub shows: Vec<LibraryItem>,
    pub episodes: Vec<LibraryItem>,
}

/// LIB-030 (6): a repair of the library database the user is told of. No
/// file paths: the screen says what happened, the details are in the log.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LibraryRepair {
    /// When the copy the library rolled back to was made (Unix ms); `None`
    /// if the file was rebuilt in place.
    pub restored_from_ms: Option<i64>,
    /// Some of what the user made is gone and no intact copy had it.
    pub user_data_lost: bool,
    /// Tables that could not be read whole (rows may be missing until the
    /// next scan or the family brings them back).
    pub damaged_tables: Vec<String>,
}

impl From<c::RepairReport> for LibraryRepair {
    fn from(r: c::RepairReport) -> Self {
        Self {
            restored_from_ms: r.restored.map(|x| x.made_at_ms),
            user_data_lost: r.user_data_lost,
            damaged_tables: r
                .tables
                .into_iter()
                .filter(|t| t.damaged)
                .map(|t| t.name)
                .collect(),
        }
    }
}

/// LIB-030 (1): the SQLite settings the durability of writes rests on, as
/// the library connection has them (checked by a test on each OS).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DbSettingsInfo {
    /// `"wal"` for the library.
    pub journal_mode: String,
    /// 0 off, 1 normal, 2 full, 3 extra.
    pub synchronous: i64,
    /// Pages of log after which a commit moves it into the file; 0 never.
    pub wal_autocheckpoint: i64,
    /// `F_FULLFSYNC` on commit (Apple platforms).
    pub fullfsync: bool,
    /// `F_FULLFSYNC` on checkpoint (Apple platforms).
    pub checkpoint_fullfsync: bool,
    pub sqlite_version: String,
}

impl From<c::DbSettings> for DbSettingsInfo {
    fn from(d: c::DbSettings) -> Self {
        Self {
            journal_mode: d.journal_mode,
            synchronous: d.synchronous,
            wal_autocheckpoint: d.wal_autocheckpoint,
            fullfsync: d.fullfsync,
            checkpoint_fullfsync: d.checkpoint_fullfsync,
            sqlite_version: d.sqlite_version,
        }
    }
}

/// The library database, opened for reading by the screens.
#[derive(uniffi::Object)]
pub struct CoreLibraryBrowser {
    pub(crate) catalog: Arc<c::Catalog>,
    /// Serves files of every source to the stream proxy (TV-009).
    pub(crate) opener: Arc<c::SourceOpener>,
    /// The loopback proxy, started by the first `play_target`.
    pub(crate) proxy: Mutex<Option<pa_proxy::Proxy>>,
    /// The source manager after `connect_sources` (TV-009, TV-008).
    pub(crate) sources: Mutex<Option<Arc<pa_sources::SourceManager>>>,
    /// Seek previews (PLAY-009), opened on first use.
    pub(crate) trickplay: Mutex<Option<Arc<pa_trickplay::Trickplay>>>,
    /// The sync of the family, to tell about edited sources (TV-008).
    pub(crate) family: Mutex<std::sync::Weak<pa_sync::lan::service::SyncService>>,
    /// Stops the scan that runs (TV-008).
    pub(crate) filling: Mutex<Option<c::CancelToken>>,
    /// Posters of films another device brought (BUG-725).
    pub(crate) arrived: crate::fill::Arrived,
    /// What recognises anime without asking anyone (BUG-902).
    pub(crate) anime: Arc<crate::fill::AnimeData>,
    /// Sessions of owners for «Delete» (TV-024).
    pub(crate) owners: Mutex<Vec<Arc<pa_sources::pa_remote::Client>>>,
    /// The servers that are listened to (BUG-905).
    pub(crate) lines: crate::news::Lines,
}

fn list(v: Vec<c::Item>) -> Vec<LibraryItem> {
    v.into_iter().map(Into::into).collect()
}

fn item_ref(id: &str) -> Result<c::ItemRef, LibraryBrowseError> {
    id.parse().map_err(|_| LibraryBrowseError::Invalid {
        details: format!("item id {id:?}"),
    })
}

fn limit(n: u32) -> usize {
    usize::try_from(n).unwrap_or(usize::MAX)
}

/// A playlist of movies and episodes (TV-023).
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VideoPlaylistInfo {
    pub id: i64,
    pub name: String,
    /// The first of its videos that are here, in its order.
    pub items: Vec<LibraryItem>,
}

#[uniffi::export]
impl CoreLibraryBrowser {
    /// Opens (creating and migrating) the library database at `path`, the
    /// same file the other apps of the core use (`kinolune-core.db`).
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Arc<Self>, LibraryBrowseError> {
        let catalog = c::Catalog::open(&path).map_err(|e| LibraryBrowseError::Unavailable {
            details: e.to_string(),
        })?;
        let catalog = Arc::new(catalog);
        Ok(Arc::new(Self {
            opener: Arc::new(c::SourceOpener::new(Arc::clone(&catalog))),
            catalog,
            proxy: Mutex::new(None),
            sources: Mutex::new(None),
            trickplay: Mutex::new(None),
            family: Mutex::default(),
            filling: Mutex::new(None),
            arrived: crate::fill::Arrived::default(),
            anime: Arc::default(),
            owners: Mutex::default(),
            lines: crate::news::Lines::default(),
        }))
    }

    /// LIB-030: the last repair of the database the user was not told of
    /// yet; once. After a repair at launch the core does not scan again by
    /// itself: the client scans the sources then, so the rows of damaged
    /// derived tables come back (the TV app: `NoticeFeeds.onRepairAtLaunch`
    /// -> `SetupModel.fillAfterRepair`). A scan that meets damage while
    /// running repairs the database and runs once more on its own.
    pub fn take_repair(&self) -> Option<LibraryRepair> {
        self.catalog.take_repair().map(Into::into)
    }

    /// LIB-030 (1): moves the write-ahead log into the database file and
    /// empties it; call it when the app goes to the background, where the
    /// system may end it without a word. `true` if the whole log was moved.
    pub fn checkpoint(&self) -> Result<bool, LibraryBrowseError> {
        Ok(self.catalog.checkpoint()?)
    }

    /// LIB-030 (1): the SQLite settings of the library connection.
    pub fn db_settings(&self) -> Result<DbSettingsInfo, LibraryBrowseError> {
        Ok(self.catalog.db_settings()?.into())
    }

    /// Continue Watching with Up Next, latest first.
    pub fn continue_watching(
        &self,
        max: u32,
    ) -> Result<Vec<LibraryContinueItem>, LibraryBrowseError> {
        Ok(self
            .catalog
            .continue_watching(limit(max))?
            .into_iter()
            .map(|e| LibraryContinueItem {
                item: e.item.into(),
                progress: e.progress.into(),
                up_next: e.up_next,
            })
            .collect())
    }

    /// Playlists of videos with something to show here, most recently
    /// changed first: at most `max_lists` of them, `max_items` of each.
    pub fn video_playlists(
        &self,
        max_lists: u32,
        max_items: u32,
    ) -> Result<Vec<VideoPlaylistInfo>, LibraryBrowseError> {
        let mut out = Vec::new();
        for p in self.catalog.playlists()? {
            if out.len() == limit(max_lists) {
                break;
            }
            let mut items = self.catalog.playlist_items(p.id)?;
            items.truncate(limit(max_items));
            if !items.is_empty() {
                out.push(VideoPlaylistInfo {
                    id: p.id,
                    name: p.name,
                    items: list(items),
                });
            }
        }
        Ok(out)
    }

    /// Items of `kind`, most recently added first.
    pub fn recently_added(
        &self,
        kind: LibraryItemKind,
        max: u32,
    ) -> Result<Vec<LibraryItem>, LibraryBrowseError> {
        Ok(list(self.catalog.recently_added(kind.into(), limit(max))?))
    }

    /// Movies with a present file, by title.
    pub fn movies(&self) -> Result<Vec<LibraryItem>, LibraryBrowseError> {
        Ok(list(self.catalog.movies()?))
    }

    /// Shows and anime series with a present episode, by title.
    pub fn shows(&self) -> Result<Vec<LibraryItem>, LibraryBrowseError> {
        Ok(list(self.catalog.shows()?))
    }

    /// Movies or shows by title; with `watched_last` the fully watched ones
    /// (a show: every episode) after the rest, each group by title — the
    /// core's sort, the same in every app (UI-069, TV-020).
    pub fn titles(
        &self,
        kind: LibraryItemKind,
        watched_last: bool,
    ) -> Result<Vec<LibraryItem>, LibraryBrowseError> {
        let query = c::LibraryQuery {
            watched_last,
            ..c::LibraryQuery::new(kind.into())
        };
        Ok(list(self.catalog.query(&query, 0, usize::MAX)?.items))
    }

    /// Ids of the fully watched movies or shows of the active profile
    /// (UI-068, TV-020): what the cards mute.
    pub fn watched_titles(&self, kind: LibraryItemKind) -> Result<Vec<String>, LibraryBrowseError> {
        let query = c::LibraryQuery {
            filter: c::LibraryFilter {
                watched: vec![c::WatchState::Watched],
                ..c::LibraryFilter::default()
            },
            ..c::LibraryQuery::new(kind.into())
        };
        let page = self.catalog.query(&query, 0, usize::MAX)?;
        Ok(page.items.into_iter().map(|i| i.id.to_string()).collect())
    }

    /// Watch progress of the episodes of a show (`s<work>`) that were
    /// played, by episode id (TV-020).
    pub fn episode_progress(
        &self,
        show_id: String,
    ) -> Result<HashMap<String, LibraryProgress>, LibraryBrowseError> {
        let mut out = HashMap::new();
        for episode in self.catalog.episodes(item_ref(&show_id)?)? {
            if let Some(p) = self.catalog.progress(episode.id)? {
                out.insert(episode.id.to_string(), p.into());
            }
        }
        Ok(out)
    }

    /// The family's values of the interface settings of the active profile
    /// (SYNC-021): preference key → text, `None` the default. Only settings
    /// changed somewhere while sync was on.
    pub fn ui_settings(&self) -> Result<HashMap<String, Option<String>>, LibraryBrowseError> {
        let profile = self.catalog.active_profile()?.sync_id;
        Ok(self.catalog.ui_settings(&profile)?.into_iter().collect())
    }

    /// Records a change of the interface setting `key` (`library_dim_watched`,
    /// …) of the active profile for its other devices: `value` is the
    /// preference text, `None` the default. `false` while this device has no
    /// family; a key that does not sync is refused.
    pub fn record_ui_setting(
        &self,
        key: String,
        value: Option<String>,
    ) -> Result<bool, LibraryBrowseError> {
        let profile = self.catalog.active_profile()?.sync_id;
        Ok(self
            .catalog
            .record_ui_setting(&profile, &key, value.as_deref())?)
    }

    /// Movies, shows and episodes matching `text` (LIB-008: any language of
    /// the title, typos, the wrong keyboard layout), at most `per_group` of
    /// each; only what the active profile may see (TV-021).
    pub fn search(
        &self,
        text: String,
        per_group: u32,
    ) -> Result<LibrarySearchResults, LibraryBrowseError> {
        let mut out = LibrarySearchResults::default();
        if text.trim().is_empty() {
            return Ok(out);
        }
        for group in self.catalog.search_grouped(&text, limit(per_group))? {
            match group.kind {
                c::ItemKind::Movie => out.movies = list(group.items),
                c::ItemKind::Show => out.shows = list(group.items),
                c::ItemKind::Episode => out.episodes = list(group.items),
                c::ItemKind::Track => {}
            }
        }
        Ok(out)
    }

    /// Episodes of a show (`s<work>`), in season and episode order.
    pub fn episodes(&self, show_id: String) -> Result<Vec<LibraryItem>, LibraryBrowseError> {
        Ok(list(self.catalog.episodes(item_ref(&show_id)?)?))
    }

    /// One item; `None` if it is unknown or has no present file.
    pub fn item(&self, id: String) -> Result<Option<LibraryItem>, LibraryBrowseError> {
        Ok(self.catalog.item(item_ref(&id)?)?.map(Into::into))
    }

    /// Watch progress of an item; `None` if it was never played, or if the
    /// item is unknown or hidden from the active profile.
    pub fn progress(&self, id: String) -> Result<Option<LibraryProgress>, LibraryBrowseError> {
        match self.catalog.progress(item_ref(&id)?) {
            Ok(p) => Ok(p.map(Into::into)),
            Err(c::Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e.into()),
        }
    }

    /// Genres of a movie or show, in the provider's order.
    pub fn genres(&self, id: String) -> Result<Vec<String>, LibraryBrowseError> {
        Ok(self.catalog.genres(item_ref(&id)?)?)
    }

    /// Ratings of a movie or show at the services the library knows, by
    /// service (TV-019); episodes have none of their own.
    pub fn ratings(&self, id: String) -> Result<Vec<LibraryRating>, LibraryBrowseError> {
        let details = self.catalog.details(item_ref(&id)?)?;
        Ok(details.ratings.into_iter().map(Into::into).collect())
    }

    /// The age rating for the badge of an item (episodes: the show's), the
    /// active profile's rating country first, then `region` (ISO 3166-1
    /// alpha-2 of the device, '' if unknown); `None` if unrated (TV-019).
    pub fn age_rating(
        &self,
        id: String,
        region: String,
    ) -> Result<Option<LibraryAgeRating>, LibraryBrowseError> {
        let rating = self.catalog.age_rating(item_ref(&id)?, &region)?;
        Ok(rating.and_then(|r| {
            Some(LibraryAgeRating {
                min_age: r.min_age?,
                label: r.certification,
                country: r.country,
            })
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_new_database_is_an_empty_library() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("kinolune-core.db");
        let lib = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
        assert!(lib.movies().unwrap().is_empty());
        assert!(lib.shows().unwrap().is_empty());
        assert!(lib.continue_watching(20).unwrap().is_empty());
        assert!(
            lib.recently_added(LibraryItemKind::Movie, 20)
                .unwrap()
                .is_empty()
        );
        assert_eq!(lib.item("m1".into()).unwrap(), None);
        assert_eq!(lib.progress("m1".into()).unwrap(), None);
    }

    #[test]
    fn bad_ids_are_invalid_not_failures() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("kinolune-core.db");
        let lib = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
        assert!(matches!(
            lib.item("x".into()),
            Err(LibraryBrowseError::Invalid { .. })
        ));
        assert!(matches!(
            lib.episodes("m1".into()),
            Err(LibraryBrowseError::Invalid { .. })
        ));
    }

    #[test]
    fn a_path_that_cannot_hold_a_database_is_unavailable() {
        let dir = tempfile::tempdir().unwrap();
        // The parent "directory" is a regular file.
        let blocker = dir.path().join("blocker");
        std::fs::write(&blocker, b"a file").unwrap();
        let path = blocker.join("kinolune-core.db");
        assert!(matches!(
            CoreLibraryBrowser::open(path.to_string_lossy().into_owned()),
            Err(LibraryBrowseError::Unavailable { .. })
        ));
    }
}
