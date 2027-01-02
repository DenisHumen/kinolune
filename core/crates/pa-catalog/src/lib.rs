// SPDX-License-Identifier: MPL-2.0
//! The client media library on the Rust core (UI-024).
//!
//! [`Catalog`] is what the Kinolune app (through `pa-frb` and the Dart
//! package `pa_library`) needs from the core, on one `pa-library` database
//! (schema v1):
//!
//! - sources ([`Catalog::sources`], [`Catalog::add_source`]);
//! - the scan pipeline ([`Catalog::scan`]): `pa-scanner` listing, music tags
//!   ([`pa_scanner::index_music`]), file fingerprints ([`fingerprint`];
//!   moved files keep their identity, the ed2k hash is a background job:
//!   [`ed2k`]),
//!   local recognition of video files with the `pa-recognition` parser
//!   ([`recognize`]) and the search index;
//! - item views shaped like the release-0.1 Dart `Library` ([`Item`]):
//!   movies, shows, episodes, tracks, recently added, FTS5 search;
//! - progress, "Continue watching" and Up Next on `pa_library::progress`;
//! - the import of a `pa_library` v0 database ([`Catalog::import_v0`],
//!   the part of LIB-015 the app needs);
//! - provider metadata ([`Catalog::fetch_metadata`], [`metadata`],
//!   META-013): TMDB / AniList / Shikimori ids, titles, overviews, artwork,
//!   genres and episode data for the recognized works;
//! - library queries ([`Catalog::query`], [`query`], LIB-009): combinable
//!   filters, sorts and paging, the alphabet index, facets, folder browsing
//!   with "folders first", per-view preferences and smart shelves;
//! - versions, favorites, collections and video playlists (LIB-010,
//!   [`Catalog::versions`], [`Catalog::favorites`],
//!   [`Catalog::collections`], [`Catalog::playlists`]): several files of
//!   one work are one item with versions and a default version; TMDB
//!   collections come from the metadata run;
//! - the user's own categories, tags and 1–5 star ratings (LIB-022,
//!   [`Catalog::labels`]): per profile, filterable and sortable in the
//!   library queries, never revealing what the profile may not see;
//! - personal media (UI-025, [`Catalog::personal_libraries`]): libraries
//!   of the user's own videos with a PIN or password lock, never
//!   recognized, never sent to a provider and never in a main-library
//!   query; items move between the main library and a personal one; a
//!   library keeps its own playback positions and "Continue watching"
//!   (UI-033), never synced;
//! - sync of the source list (SYNC-010): network sources that opt in
//!   travel as `source.*` ops, passwords sealed with the family key and
//!   stored only in the secret store ([`Catalog::sync_sources`]);
//! - sync of progress and "watched" between paired devices
//!   ([`Catalog::enable_sync`], UI-019): with sync on, progress changes are
//!   recorded as `pa-sync` ops in the outbox of the same database, and ops
//!   from other devices are written into the library
//!   ([`Catalog::apply_remote`]);
//! - episodes of a show in the profile's episode order (UI-010,
//!   [`Catalog::show_episodes`]): TMDB, absolute or AniDB numbering, with
//!   the progress of every episode; AniDB numbers of anime come from the
//!   Anime-Lists list downloaded on the device ([`anime_order`], META-029);
//! - sidecar subtitles of a file ([`Catalog::sidecar_subtitles`], PLAY-007)
//!   from the LIB-007 folder groups, with language and flags;
//! - music views (MUS-004): tracks with album, credits, format and play
//!   counts ([`Catalog::music_tracks`]), plays
//!   ([`Catalog::record_track_play`]) and audio playlists;
//! - music metadata (META-021): MusicBrainz albums and artists, Cover Art
//!   Archive covers and normalized genres
//!   ([`Catalog::fetch_music_metadata`], [`music_metadata`]);
//! - music recognised by sound (MUS-017): untagged tracks fingerprinted
//!   with Chromaprint and looked up at AcoustID, only after the user's
//!   consent, decided per album folder ([`Catalog::recognize_music_by_sound`],
//!   [`music_sound`]);
//! - the change watcher ([`watch::LibraryWatcher`], LIB-005): OS change
//!   notifications for local folders, a timer for network shares, and
//!   incremental rescans of the changed folders
//!   ([`Catalog::rescan_folders`]);
//! - profiles and parental control (LIB-012, [`Catalog::switch_profile`],
//!   [`Catalog::profiles`]): every query runs for the active profile and
//!   applies its folder white list, rating limit, "no rating = hidden" and
//!   hidden artwork; progress and lists are the active profile's. While a
//!   supervised (kid or filtered) profile is active, managing profiles
//!   needs the parent PIN ([`Catalog::verify_parent_pin`]); wrong PINs
//!   back off ([`Catalog::pin_attempts`]);
//! - offline copies (NET-019, [`Catalog::offline_file`]): files that
//!   `pa-offline` downloaded to the device are served by [`SourceOpener`]
//!   instead of the network file; the source file stays the canonical
//!   library file;
//! - access to the files of every source through a [`Connector`]
//!   (LIB-018): local folders by default, SMB and WebDAV through the
//!   source manager ([`SourcesConnector`], `pa-sources`), without mounting
//!   anything; [`SourceOpener`] serves them to the loopback HTTP proxy
//!   (`pa-proxy`) for playback;
//! - «Для вас сейчас» (DSN-018, [`for_you`]): what the profile watches on
//!   this device and the row made from it, in a file of its own that never
//!   leaves the device.
//!
//! Discs (LIB-017): a Blu-ray folder (`BDMV/`), a DVD folder (`VIDEO_TS/`)
//! and a disc image (`.iso`) are one movie each, named by the disc folder or
//! image. The scan records the disc streams; the folder analysis picks the
//! main title (the clips of the longest Blu-ray playlist, else the largest
//! `.m2ts`; the largest DVD title set) and the item plays it like any
//! other file, directly or through the proxy; when the main title moves to
//! other files, the disc keeps its match and progress (LIB-021). A disc
//! folder or image plays its main title with all streams, chapters,
//! angles and extras through [`disc`] (PLAY-017): images are read in
//! place by `pa_vfs::iso`, a protected disc is reported, not played. A DVD title set of several VOBs
//! and a movie split into `cd1`/`cd2` files play all their parts in order
//! ([`Catalog::play_parts`], LIB-020).
//!
//! Recognition in the scan is local: works are created from parsed titles,
//! without providers. A user's fix teaches the folder a rule with release
//! templates ([`folder_rules`], META-017): new files of the folder take
//! the same work, episode mapping and offset with no provider request. The metadata run then matches them against TMDB (and
//! anime against AniList and Shikimori) and attaches what it finds to the
//! same works. Anime still unrecognised can be recognised by its frames
//! through trace.moe, only with the user's consent
//! ([`Catalog::search_frames`], [`frame_search`], META-031).
//!
//! Item ids are strings, stable while the catalog rows live: `m<work>` (a
//! movie), `s<work>` (a show or anime), `e<episode>`, `t<track>`.

pub mod achievements;
pub mod airing;
pub mod anidb;
pub mod anime_db;
pub mod anime_order;
pub mod anime_run;
pub mod anime_signals;
mod any_way;
mod audiobooks;
pub mod book_metadata;
mod book_names;
pub mod chat_history;
mod cloud_choice;
pub mod cloud_rounds;
mod cloud_state;
mod cloud_sync;
mod connect;
mod content_kind;
mod db_settings;
mod delete;
mod details;
pub mod disc;
pub mod drive;
pub mod ed2k;
mod episode_order;
mod error;
mod external_titles;
pub mod fingerprint;
mod fix;
mod folder_auto;
pub mod folder_loop;
mod folder_pace;
mod folder_probe;
pub mod folder_rules;
mod folder_sync;
pub mod for_you;
pub mod frame_search;
pub mod franchise;
mod guard;
pub mod hash_dataset;
mod import_v0;
mod index;
mod items;
pub mod knowledge;
mod label_sync;
mod labels;
mod lists;
pub mod live_uploads;
mod main_title;
mod matching;
pub mod metadata;
mod music;
pub mod music_index;
pub mod music_metadata;
pub mod music_sound;
mod news;
pub mod numbering;
mod offline;
pub mod pending;
mod people;
mod personal;
mod pictures;
mod play;
mod probe;
mod profiles;
mod progress;
pub mod query;
mod reach;
mod ready;
pub mod recognize;
mod refused;
pub mod review;
pub mod review_lookup;
mod runtime;
mod scan;
mod season_art;
mod sections;
mod sequels;
mod server_playlists;
mod server_state;
mod server_title;
#[cfg(feature = "lan")]
pub mod server_ways;
mod shikimori_fallback;
mod shot;
mod source_leave;
mod sources;
pub mod subtitle_search;
mod subtitles;
mod sync;
mod title_models;
mod trailer_choice;
mod twitch_auth;
mod twitch_source;
mod ui_settings;
pub mod uri;
pub mod video_frames;
pub mod watch;
mod watch_tree;
mod ways;

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicI64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, RwLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_library::rusqlite::Connection;

pub use airing::{AiringReport, AiringStatus, NextEpisode, ShowAiring};
pub use anime_db::{AnimeDb, AnimeDbInfo, AnimeDbOrigin, AnimeTitles, LoadedAnimeDb};
pub use anime_order::AnimeLists;
pub use audiobooks::{Audiobook, BookChapter, BookProgress};
pub use book_metadata::{BookMetadataOptions, BookMetadataReport, BookProviders};
pub use cloud_choice::CloudNews;
pub use cloud_sync::{CloudSyncRun, CloudSyncStatus};
pub use connect::{
    ClosedFiles, Connector, LocalConnector, PendingConnector, SourceOpener, SourcesConnector,
};
pub use content_kind::{FolderKind, OwnVideo};
pub use db_settings::DbSettings;
pub use delete::{DeleteReport, DeleteTargets, MediaSource, SourceDeletion};
pub use details::{Credit, ExternalId, Extra, FieldSource, FileRef, ItemDetails, Rating, TechInfo};
pub use ed2k::{
    ED2K_JOB, Ed2kHandler, Ed2kOptions, Ed2kProgress, Ed2kReport, Ed2kTrigger, ed2k_job,
};
pub use episode_order::{EpisodeOrder, ShowEpisode, ShowEpisodes};
pub use error::Error;
pub use external_titles::{ExternalTitle, TitleKind};
pub use folder_probe::FolderJournal;
pub use folder_rules::{FolderRuleInfo, ReleaseTemplate};
pub use folder_sync::{FOLDER_UNPAIRED, FolderSyncMode, FolderSyncRun, FolderSyncStatus};
pub use for_you::{ForYou, ForYouItem, Moment, RecommendationsState, Why};
pub use frame_search::{
    FfmpegFrames, FrameReader, FrameSearchOptions, FrameSearchProgress, FrameSearchReport,
    FrameSource,
};
pub use franchise::FranchiseNext;
pub use import_v0::ImportReport;
pub use items::{Item, ItemKind, ItemRef, SearchGroup, Unplayable, embedded_cover_of};
pub use knowledge::{KnowledgePlan, NfoReport, NfoTarget, RenameTarget};
pub use labels::{CategoryInfo, LabelSpace, LabelTarget, LabeledFile, Labels, RatedItem, TagInfo};
pub use lists::{CollectionInfo, CollectionKind, PlaylistInfo, Version};
pub use live_uploads::{LiveUpload, UploadGuess, guess_upload};
pub use metadata::{
    ExtraProviders, MetadataOptions, MetadataProgress, MetadataProviders, MetadataReport,
    MetadataStage, ProviderWait,
};
pub use music::MusicTrack;
pub use music_metadata::{
    MusicArtistInfo, MusicMetadataOptions, MusicMetadataReport, MusicProviders,
};
pub use news::{Heard, News, follow_source};
pub use pa_ai;
pub use pa_anime_mappings;
pub use pa_disc_drive;
pub use pa_library::RepairReport;
pub use pa_library::fingerprints::Ed2kPolicy;
pub use pa_library::profiles::{
    Certification, FolderAccess, PinAttempts, Profile, ProfileSettings,
};
pub use pa_metadata;
pub use pa_recognition::content::ContentKind;
pub use pa_scanner::CancelToken;
pub use pa_sync;
pub use pa_translate;
pub use pending::PendingWork;
pub use people::Person;
pub use personal::{
    ContentType, Lock, LockKind, PersonalFilter, PersonalFolder, PersonalItem, PersonalLibraryInfo,
    PersonalPosition, PersonalSort,
};
pub use pictures::ServerPictures;
pub use play::PlayPart;
pub use profiles::PinVerdict;
pub use progress::{ContinueItem, ItemProgress, WatchMark};
pub use query::{
    AlphabetEntry, FacetValue, Facets, FolderEntry, HdrFilter, ItemPage, LibraryFilter,
    LibraryQuery, LibrarySort, Resolution, SmartShelf, SortField, ViewPrefs, WatchState,
};
pub use reach::SourceHoldings;
pub use review::{ReviewCandidate, ReviewCount, ReviewItem, ReviewState};
pub use review_lookup::{FixReport, IdLookup, PastedId, parse_pasted};
pub use runtime::{RuntimeTotal, SeasonRuntime, ShowRuntime};
pub use scan::{RescanReport, ScanPhase, ScanStep, ScanUpdate};
pub use season_art::SeasonArt;
pub use server_state::{ServerImport, ServerItemState};
pub use server_title::ServerTitle;
pub use sources::{Source, SourceScan};
pub use subtitle_search::{
    SavedSubtitle, SubtitleOffer, SubtitleProviders, SubtitleSearchError, SubtitleSearchOutcome,
    SubtitleTarget,
};
pub use subtitles::Sidecar;
pub use title_models::{TitleModels, TitleTranslator};
pub use trailer_choice::{StoredTrailer, TrailerChoice, TrailerDue};
pub use twitch_source::{Reach, Route, TwitchResume, TwitchSource};
pub use ways::Way;

/// Device id written with local progress changes until profiles and
/// device identity reach the app (SYNC-*).
pub const LOCAL_DEVICE_ID: &str = "local";

/// The media library of one database file.
#[derive(Debug)]
pub struct Catalog {
    path: PathBuf,
    /// [`Catalog::restored_at`].
    restored_at: AtomicI64,
    conn: Mutex<Connection>,
    /// Scans are serialized; queries keep running on `conn` meanwhile.
    scan_lock: Mutex<()>,
    /// How sources are reached ([`Catalog::set_connector`]).
    connector: RwLock<Arc<dyn Connector>>,
    /// In-memory index of library queries (LIB-009) and the database state
    /// it was built from.
    index: Mutex<Option<(index::Stamp, Arc<index::Index>)>>,
    /// The sync replica while sync is on ([`Catalog::enable_sync`]). Locked
    /// after `conn`, never before.
    sync: Mutex<Option<pa_sync::Replica>>,
    /// Who hears of every op recorded here ([`Catalog::set_on_record`]).
    on_record: Mutex<Option<pa_sync::OnRecord>>,
    /// The history of Twitch chat (TWI-053), shared with its recorders.
    chat: Arc<chat_history::ChatShared>,
    /// What goes to and comes from the other devices (SYNC-027).
    ready: ready::ReadyShared,
    /// Secret store and family seal key for the source list sync
    /// (SYNC-010). Locked after `sync`, never before.
    source_sync: Mutex<sync::SourceSyncCtx>,
    /// The turn of [`Catalog::with_secrets`] (BUG-735).
    secret_work: Mutex<()>,
    /// The parent elevation of this process (LIB-012 hardening): a token
    /// from [`Catalog::verify_parent_pin`], in memory only. Locked after
    /// `conn`, never before.
    parent: Mutex<profiles::ParentSession>,
    /// Unlocked personal libraries (UI-025), in memory only. Locked after
    /// `conn`, never before.
    personal: Mutex<personal::PersonalSession>,
    /// Folder sync rounds (SYNC-007) run one at a time. Locked before
    /// `conn`, never after.
    folder_sync: Mutex<()>,
    /// The connection to the sync folder kept between rounds (SYNC-014).
    folder_vfs: Mutex<folder_probe::FolderVfs>,
    /// When the database was last checked for damage and last repaired
    /// while open (BUG-076, [`Catalog::check_integrity`]).
    integrity: Mutex<Integrity>,
    /// Playlists deleted in this run, for «Undo»
    /// ([`Catalog::restore_playlist`]). Locked after `conn`, never before.
    deleted_playlists: Mutex<Vec<pa_library::lists::DeletedPlaylist>>,
    /// The definitions of achievements in use (SUB-020).
    achievement_defs: RwLock<achievements::Definitions>,
    /// Recording for «Для вас сейчас» (DSN-018). Locked after `conn`, never
    /// before.
    taste: Mutex<for_you::TasteState>,
    /// [`Catalog::set_utc_offset`].
    utc_offset_min: AtomicI32,
    /// The user was asked about cloud sync in this run
    /// ([`Catalog::cloud_by_itself`]).
    cloud_asked: AtomicBool,
}

/// State of [`Catalog::check_integrity`].
#[derive(Debug)]
struct Integrity {
    /// `None`: not yet since the library was opened (UI-076).
    checked: Option<Instant>,
    /// When the whole file was last found healthy (Unix ms); 0: it is not.
    healthy_at_ms: i64,
    repaired: Option<Instant>,
    /// For [`Catalog::take_repair`].
    untold: Option<RepairReport>,
}

/// How often the open database is checked for damage (BUG-076).
pub const INTEGRITY_CHECK_INTERVAL: Duration = Duration::from_secs(24 * 60 * 60);

/// The shortest time between two repairs of the open database: a damage
/// the repair cannot fix must not turn into a repair loop.
const MIN_REPAIR_INTERVAL: Duration = Duration::from_secs(10 * 60);

impl Catalog {
    /// Opens (creating and migrating) the library database at `path`.
    ///
    /// A `pa_library` v0 file is refused with
    /// `Error::Library(ForeignDatabase { legacy_v0: true })`: open a new file
    /// and [`import_v0`](Self::import_v0) the old one.
    pub fn open(path: impl AsRef<Path>) -> Result<Self, Error> {
        let path = path.as_ref().to_path_buf();
        if let Some(dir) = path.parent()
            && !dir.as_os_str().is_empty()
        {
            std::fs::create_dir_all(dir).map_err(|e| Error::Io(e.to_string()))?;
        }
        // A damaged file is kept aside and rebuilt from what is readable
        // (BUG-076); the next scan recomputes what was lost.
        let opened = pa_library::open_known(&path)?;
        let (conn, repair) = (opened.conn, opened.repair);
        let opened_at = Instant::now();
        if let Some(r) = &repair {
            log_repair(r, "on open");
            mark_loss(&path, r);
        }
        let chat = Arc::default();
        chat_history::on_open(&conn, &path, &chat);
        Ok(Self {
            restored_at: AtomicI64::new(pa_library::backups::restored_at(&path)),
            path,
            conn: Mutex::new(conn),
            scan_lock: Mutex::new(()),
            connector: RwLock::new(Arc::new(LocalConnector)),
            index: Mutex::new(None),
            sync: Mutex::new(None),
            deleted_playlists: Mutex::new(Vec::new()),
            on_record: Mutex::new(None),
            chat,
            ready: ready::ReadyShared::default(),
            source_sync: Mutex::new(sync::SourceSyncCtx::default()),
            secret_work: Mutex::new(()),
            parent: Mutex::new(profiles::ParentSession::default()),
            personal: Mutex::new(personal::PersonalSession::default()),
            folder_sync: Mutex::new(()),
            folder_vfs: Mutex::new(folder_probe::FolderVfs::default()),
            achievement_defs: RwLock::default(),
            taste: Mutex::default(),
            utc_offset_min: AtomicI32::new(0),
            cloud_asked: AtomicBool::new(false),
            integrity: Mutex::new(Integrity {
                // UI-076: a file closed in order is checked after the first
                // screen; any other was checked just now.
                checked: (!opened.check_due).then_some(opened_at),
                healthy_at_ms: opened.checked_at_ms,
                repaired: None,
                untold: repair,
            }),
        })
    }

    /// Checks the open database for damage (`PRAGMA quick_check`, on a
    /// connection of its own) and repairs it in place if it is damaged
    /// (BUG-076, [`pa_library::repair_open`]): the damaged file is kept as
    /// `<name>.corrupt-<unix ms>`, the readable rows come over, the next
    /// scan recomputes what was lost. Returns the report of the repair.
    ///
    /// Without `force` the check runs only when the last one is
    /// [`INTEGRITY_CHECK_INTERVAL`] old (scans call it so; the app may call
    /// it as often as it likes). With `force` (a call failed with
    /// [`Error::is_corrupt`]) it runs now, but a repair is not repeated
    /// within ten minutes of the last one.
    ///
    /// Do not call it while holding the scan lock: a running scan is
    /// waited for.
    pub fn check_integrity(&self, force: bool) -> Result<Option<RepairReport>, Error> {
        {
            let mut state = self.integrity.lock().unwrap_or_else(|e| e.into_inner());
            if !force
                && state
                    .checked
                    .is_some_and(|t| t.elapsed() < INTEGRITY_CHECK_INTERVAL)
            {
                return Ok(None);
            }
            if force
                && state
                    .repaired
                    .is_some_and(|t| t.elapsed() < MIN_REPAIR_INTERVAL)
            {
                return Ok(None);
            }
            state.checked = Some(Instant::now());
        }
        // BUG-399: a file that cannot be checked now is not a damaged one.
        let problems = pa_library::file_problems(&self.path)?;
        self.integrity
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .healthy_at_ms = if problems.is_empty() {
            pa_library::closed::now_ms()
        } else {
            0
        };
        if problems.is_empty() {
            tracing::info!(target: "pa_catalog::repair", force, "library database checked: ok");
            // LIB-030: the daily copy, of a database just found healthy.
            if let Err(e) = pa_library::backups::daily_copy_if_due(&self.path) {
                tracing::warn!(target: "pa_catalog::repair", "daily copy of the library failed: {e}");
            }
            return Ok(None);
        }
        tracing::warn!(target: "pa_catalog::repair", ?problems, "library database is damaged");
        // No scan writes while the file is rebuilt; queries wait on `conn`.
        let _serial = self.scan_lock.lock().unwrap_or_else(|e| e.into_inner());
        let mut conn = self.lock();
        let report = pa_library::repair_open(&mut conn, &self.path, problems);
        drop(conn);
        {
            let mut state = self.integrity.lock().unwrap_or_else(|e| e.into_inner());
            state.repaired = Some(Instant::now());
            if let Ok(r) = &report {
                state.healthy_at_ms = pa_library::closed::now_ms();
                state.untold = Some(r.clone());
            }
        }
        let report = report.inspect_err(|e| {
            tracing::error!(
                target: "pa_catalog::repair",
                "library database could not be repaired while open (the next start tries again): {e}"
            );
        })?;
        *self.index.lock().unwrap_or_else(|e| e.into_inner()) = None;
        log_repair(&report, "while open");
        mark_loss(&self.path, &report);
        self.restored_at.store(
            pa_library::backups::restored_at(&self.path),
            Ordering::Relaxed,
        );
        Ok(Some(report))
    }

    /// The last repair of the database, on open or by
    /// [`check_integrity`](Self::check_integrity), that the user was not
    /// told of yet (LIB-030); once. Scan the sources after it: the rows of
    /// the damaged derived tables come back with a scan.
    pub fn take_repair(&self) -> Option<RepairReport> {
        self.integrity
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .untold
            .take()
    }

    /// When the library last lost user data in a repair (Unix ms), 0 if
    /// never (LIB-030): the family is asked for what it still has.
    pub fn restored_at(&self) -> i64 {
        self.restored_at.load(Ordering::Relaxed)
    }

    /// Path of the database file.
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// LIB-030 (1): moves the write-ahead log into the database file and
    /// empties it, before the app quits or goes to the background (where a
    /// phone may end the process without a word). A writer of another
    /// connection holding the log only makes it partial: `true` if the whole
    /// log was moved.
    pub fn checkpoint(&self) -> Result<bool, Error> {
        // What a chat has just handed over is in the log then.
        self.chat_settle(Duration::from_secs(2));
        let conn = self.lock();
        let busy: i64 = conn
            .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |r| r.get(0))
            .map_err(pa_library::Error::from)?;
        if busy == 0 {
            // UI-076: the next start needs not read the whole file first.
            // Without the mark it does, so a failure costs only time.
            let healthy_at_ms = self
                .integrity
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .healthy_at_ms;
            let _ = pa_library::closed::remember(&self.path, healthy_at_ms);
        }
        Ok(busy == 0)
    }

    /// The query index, rebuilt first if the database changed since it was
    /// built. `conn` is the locked catalog connection.
    fn index(&self, conn: &Connection) -> Result<Arc<index::Index>, Error> {
        // A personal library (UI-025) is never cached: the cache is the
        // main library's.
        if pa_library::personal::scope(conn)?.is_some() {
            return Ok(Arc::new(index::Index::build(conn)?));
        }
        let stamp = index::Stamp::of(conn)?;
        let mut cached = self.index.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((built, index)) = cached.as_ref()
            && *built == stamp
        {
            return Ok(Arc::clone(index));
        }
        let index = Arc::new(index::Index::build(conn)?);
        *cached = Some((stamp, Arc::clone(&index)));
        Ok(index)
    }

    fn lock(&self) -> MutexGuard<'_, Connection> {
        // A panic while holding the lock leaves SQLite consistent
        // (transactions roll back on drop), so a poisoned lock is usable.
        self.conn.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// Remembers a repair that lost user data ([`Catalog::restored_at`]).
fn mark_loss(path: &Path, r: &RepairReport) {
    if (r.restored.is_some() || r.user_data_lost)
        && let Err(e) = pa_library::backups::mark_restored(path, now_ms())
    {
        tracing::warn!(target: "pa_catalog::repair", "the loss is not remembered: {e}");
    }
}

/// The diagnostics line of a repair (CORE-016): what was damaged and where
/// the damaged file is kept.
fn log_repair(r: &RepairReport, when: &str) {
    let damaged: Vec<&str> = r
        .tables
        .iter()
        .filter(|t| t.damaged)
        .map(|t| t.name.as_str())
        .collect();
    tracing::warn!(
        target: "pa_catalog::repair",
        when,
        problems = ?r.problems,
        kept = %r.kept.display(),
        damaged = ?damaged,
        orphans_dropped = r.orphans_dropped,
        "library database was damaged and is rebuilt; the damaged file is kept"
    );
    if let Some(restored) = &r.restored {
        tracing::warn!(
            target: "pa_catalog::repair",
            when,
            copy = %restored.copy.display(),
            made_at_ms = restored.made_at_ms,
            "the rebuild lost user data: rolled back to the newest intact copy"
        );
    }
}

/// `true` if the file at `path` is a `pa_library` v0 database.
pub fn is_legacy_v0(path: impl AsRef<Path>) -> Result<bool, Error> {
    let path = path.as_ref();
    if !path.is_file() {
        return Ok(false);
    }
    let conn = Connection::open_with_flags(
        path,
        pa_library::rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY
            | pa_library::rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    Ok(pa_library::is_legacy_v0(&conn)?)
}

pub(crate) fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}
