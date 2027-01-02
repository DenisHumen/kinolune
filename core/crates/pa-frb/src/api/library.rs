// SPDX-License-Identifier: MPL-2.0
//! The media library on the Rust core (`pa-catalog`, UI-024) for Dart.
//!
//! [`CoreLibrary`] wraps one library database: sources, the scan pipeline
//! (listing, music tags, fingerprints, recognition, search index), item
//! views, progress with "Continue watching" and Up Next, provider metadata
//! (TMDB, AniList, Shikimori: titles, overviews, artwork; META-013), library
//! queries (filters, sorts, alphabet index, facets, folder browsing, view
//! preferences, smart shelves; LIB-009, types in
//! [`library_query`](crate::api::library_query)) and the import of a
//! `pa_library` v0 database. The Dart package `pa_library` adapts it to
//! the app's `Library` interface.
//!
//! Network sources (SMB, WebDAV) are scanned and played through `pa-vfs`
//! (LIB-018): [`CoreLibrary::connect_sources`] lets the catalog reach them
//! with the passwords of the source manager's secret store, and
//! [`CoreLibrary::stream_base_url`] starts the loopback HTTP proxy
//! (`pa-proxy`) that serves their files to the player.
//!
//! Every method blocks on SQLite or the file system, so none is
//! `#[frb(sync)]`: Dart awaits them off the UI thread. Queries run while a
//! scan is in progress (the scan has its own connection).

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, Weak};

use flutter_rust_bridge::frb;
use pa_catalog as c;
use pa_catalog::pa_sync::lan::service::SyncService;

use crate::api::details::CoreItemDetails;
use crate::api::episodes::{CoreEpisodeOrder, CoreShowEpisodes};
use crate::api::events::{CoreEvent, CoreLibraryChange, CorePlaybackEvent};
use crate::api::library_labels::{CoreCategory, CoreRatedItem, CoreTag};
use crate::api::library_lists::{CoreCollection, CorePlaylist, CoreVersion};
use crate::api::library_query::{
    CoreAlphabetEntry, CoreFacets, CoreFolderEntry, CoreItemPage, CoreLibraryQuery,
    CoreLibrarySort, CoreSmartShelf, CoreSortField, CoreSortValue, CoreViewPrefs,
};
use crate::api::music::{CoreMusicArtistInfo, CoreMusicMetadataUpdate, CoreMusicTrack};
use crate::api::profiles::{
    CoreCertification, CoreFolderAccess, CorePinAttempts, CorePinVerdict, CoreProfile,
    CoreProfileSettings,
};
use crate::api::subtitles::{CorePlayPart, CoreSidecarSubtitle};
use crate::frb_generated::StreamSink;

/// Error of a library call; Dart receives it as an exception.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LibraryError {
    /// Stable code (CORE-009, ADR-0121): `not_found`, `invalid`, `denied`,
    /// `io`, `unreachable`, `database`, `database_version`, `in_use` (the
    /// library is open in another Kinolune process, LIB-030),
    /// `database_corrupt` (a damaged page: call
    /// [`CoreLibrary::check_integrity`] with `force`, BUG-076),
    /// `foreign_database`, `sync`, `provider`, `secrets`, `internal`; file
    /// operations add `exists`, `full`, `cancelled`, `unavailable`,
    /// `read_only`, `other`. The app shows text by the code.
    pub code: String,
    /// Detail for logs (no secrets).
    pub message: String,
}

impl LibraryError {
    #[frb(ignore)]
    pub(crate) fn new(code: &str, message: impl std::fmt::Display) -> Self {
        Self {
            code: code.to_owned(),
            message: message.to_string(),
        }
    }
}

impl From<c::Error> for LibraryError {
    fn from(e: c::Error) -> Self {
        Self::new(e.code(), &e)
    }
}

type Result<T> = std::result::Result<T, LibraryError>;

/// A media source.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSource {
    pub id: i64,
    /// `local`, `smb` or `webdav`.
    pub kind: String,
    pub name: String,
    /// `file:///…`, `smb://host/share/dir` or `https://…`, without credentials.
    pub uri: String,
    pub username: Option<String>,
    /// Local path of a `file://` root.
    pub local_root: Option<String>,
    /// Followed by the change watcher ([`CoreLibrary::start_watcher`]).
    pub auto_scan: bool,
}

impl From<c::Source> for CoreSource {
    fn from(s: c::Source) -> Self {
        Self {
            id: s.id,
            kind: s.kind,
            name: s.name,
            uri: s.uri,
            username: s.username,
            local_root: s.local_root.map(|p| p.to_string_lossy().into_owned()),
            auto_scan: s.auto_scan,
        }
    }
}

/// Kind of a library item.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreItemKind {
    Movie,
    /// A show or an anime series (`show` is a Dart keyword).
    Series,
    Episode,
    Track,
}

impl From<c::ItemKind> for CoreItemKind {
    fn from(k: c::ItemKind) -> Self {
        match k {
            c::ItemKind::Movie => Self::Movie,
            c::ItemKind::Show => Self::Series,
            c::ItemKind::Episode => Self::Episode,
            c::ItemKind::Track => Self::Track,
        }
    }
}

impl From<CoreItemKind> for c::ItemKind {
    fn from(k: CoreItemKind) -> Self {
        match k {
            CoreItemKind::Movie => Self::Movie,
            CoreItemKind::Series => Self::Show,
            CoreItemKind::Episode => Self::Episode,
            CoreItemKind::Track => Self::Track,
        }
    }
}

/// A movie, show, episode or track.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreItem {
    /// `m<work>`, `s<work>`, `e<episode>` or `t<track>`.
    pub id: String,
    pub kind: CoreItemKind,
    pub title: String,
    pub original_title: Option<String>,
    pub year: Option<i32>,
    pub overview: Option<String>,
    /// Episodes: id of the show item.
    pub show_id: Option<String>,
    pub season: Option<i32>,
    pub episode: Option<i32>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub track_number: Option<i32>,
    pub source_id: i64,
    /// Path relative to the source root (shows: the show folder).
    pub rel_path: String,
    /// Absolute path for local sources.
    pub local_path: Option<String>,
    pub duration_ms: Option<i64>,
    pub match_confidence: Option<f64>,
    pub tmdb_id: Option<i64>,
    pub added_at_ms: Option<i64>,
    /// Poster URL (https or `file://`); episodes: the show's.
    pub poster_url: Option<String>,
    /// Backdrop URL; episodes: the episode still.
    pub backdrop_url: Option<String>,
    /// Local poster or album cover next to the files, relative to the
    /// source root like `rel_path` (LIB-007 groups; episodes: the show's).
    /// Network sources: fetch it through [`CoreLibrary::stream_base_url`].
    pub local_poster: Option<String>,
    /// Versions of a movie or episode (LIB-010): 2+ shows a version picker
    /// on play ([`CoreLibrary::versions`]). 1 for shows and tracks.
    pub version_count: u32,
    /// Why the player cannot play the item's file, `None` if it can
    /// (LIB-017, LIB-020): a stable code (`disc_image`) the app translates.
    /// The app shows the reason instead of opening the player.
    pub unplayable: Option<String>,
}

fn small(v: Option<i64>) -> Option<i32> {
    v.and_then(|v| i32::try_from(v).ok())
}

impl From<c::Item> for CoreItem {
    fn from(i: c::Item) -> Self {
        Self {
            id: i.id.to_string(),
            kind: i.kind.into(),
            title: i.title,
            original_title: i.original_title,
            year: small(i.year),
            overview: i.overview,
            show_id: i.show_id.map(|s| s.to_string()),
            season: small(i.season),
            episode: small(i.episode),
            artist: i.artist,
            album: i.album,
            track_number: small(i.track_number),
            source_id: i.source_id,
            rel_path: i.rel_path,
            local_path: i.local_path,
            duration_ms: i.duration_ms,
            match_confidence: i.match_confidence,
            tmdb_id: i.tmdb_id,
            added_at_ms: i.added_at_ms,
            poster_url: i.poster_url,
            backdrop_url: i.backdrop_url,
            local_poster: i.local_poster,
            version_count: i.version_count,
            unplayable: i.unplayable.map(|u| u.code().to_owned()),
        }
    }
}

/// LIB-030 (1): what the durability of writes rests on, for tests on each
/// OS ([`CoreLibrary::db_settings`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreDbSettings {
    /// `PRAGMA journal_mode`: `wal` for a library.
    pub journal_mode: String,
    /// `PRAGMA synchronous`: 1 (NORMAL) outside durable writes, 2 (FULL)
    /// during them.
    pub synchronous: i64,
    /// `PRAGMA wal_autocheckpoint`, in pages; 0 means never.
    pub wal_autocheckpoint: i64,
    /// `PRAGMA fullfsync` (Apple platforms).
    pub fullfsync: bool,
    /// `PRAGMA checkpoint_fullfsync` (Apple platforms).
    pub checkpoint_fullfsync: bool,
    /// `select sqlite_version()`.
    pub sqlite_version: String,
}

impl From<c::DbSettings> for CoreDbSettings {
    fn from(s: c::DbSettings) -> Self {
        Self {
            journal_mode: s.journal_mode,
            synchronous: s.synchronous,
            wal_autocheckpoint: s.wal_autocheckpoint,
            fullfsync: s.fullfsync,
            checkpoint_fullfsync: s.checkpoint_fullfsync,
            sqlite_version: s.sqlite_version,
        }
    }
}

/// Playback state of an item.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreProgress {
    pub item_id: String,
    pub position_ms: i64,
    /// 0 if unknown.
    pub duration_ms: i64,
    pub updated_at_ms: i64,
    pub watched: bool,
}

impl From<c::ItemProgress> for CoreProgress {
    fn from(p: c::ItemProgress) -> Self {
        Self {
            item_id: p.item.to_string(),
            position_ms: p.position_ms,
            duration_ms: p.duration_ms,
            updated_at_ms: p.updated_at_ms,
            watched: p.watched,
        }
    }
}

/// An entry of "Continue watching".
#[derive(Debug, Clone, PartialEq)]
pub struct CoreContinueItem {
    pub item: CoreItem,
    pub progress: CoreProgress,
    /// Up Next: the episode after a finished one.
    pub up_next: bool,
}

/// Stage of a scan.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreScanPhase {
    Connecting,
    Scanning,
    /// Music tags, fingerprints, recognition.
    Analyzing,
    Done,
}

/// What a running scan does right now (LIB-023), for an honest progress
/// line: the step and the counts within it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreScanStep {
    Connecting,
    /// Listing folders; `files_found` grows.
    Listing,
    MusicTags,
    /// Discs, parts, extras, sidecars, NFO.
    Folders,
    /// Durations and streams (headers only).
    Probing,
    Fingerprinting,
    /// Local recognition of new videos.
    Recognizing,
    /// Orphans and the search index.
    Finishing,
    Done,
}

/// Progress of [`CoreLibrary::scan`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreScanUpdate {
    pub phase: CoreScanPhase,
    pub step: CoreScanStep,
    pub source_id: Option<i64>,
    pub files_found: i64,
    pub processed: i64,
    pub total: Option<i64>,
    pub current_path: Option<String>,
    pub error: Option<String>,
    /// Stable code of `error` (CORE-009): `not_found`, `unreachable`, `io`
    /// for a step of one source; a code of `LibraryError` when the whole
    /// scan failed.
    pub error_code: Option<String>,
}

fn signed(v: u64) -> i64 {
    i64::try_from(v).unwrap_or(i64::MAX)
}

impl From<c::ScanUpdate> for CoreScanUpdate {
    fn from(u: c::ScanUpdate) -> Self {
        Self {
            phase: match u.phase {
                c::ScanPhase::Connecting => CoreScanPhase::Connecting,
                c::ScanPhase::Scanning => CoreScanPhase::Scanning,
                c::ScanPhase::Analyzing => CoreScanPhase::Analyzing,
                c::ScanPhase::Done => CoreScanPhase::Done,
            },
            step: match u.step {
                c::ScanStep::Connecting => CoreScanStep::Connecting,
                c::ScanStep::Listing => CoreScanStep::Listing,
                c::ScanStep::MusicTags => CoreScanStep::MusicTags,
                c::ScanStep::Folders => CoreScanStep::Folders,
                c::ScanStep::Probing => CoreScanStep::Probing,
                c::ScanStep::Fingerprinting => CoreScanStep::Fingerprinting,
                c::ScanStep::Recognizing => CoreScanStep::Recognizing,
                c::ScanStep::Finishing => CoreScanStep::Finishing,
                c::ScanStep::Done => CoreScanStep::Done,
            },
            source_id: u.source_id,
            files_found: signed(u.files_found),
            processed: signed(u.processed),
            total: u.total.map(signed),
            current_path: u.current_path,
            error: u.error,
            error_code: u.error_code.map(str::to_owned),
        }
    }
}

/// What [`CoreLibrary::import_v0`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreImportReport {
    pub sources: u32,
    pub files: u32,
    pub matched: u32,
    pub progress: u32,
    /// Progress waiting for its file's fingerprint (LIB-015).
    pub progress_pending: u32,
    pub progress_skipped: u32,
    pub items_skipped: u32,
    /// Which source each v0 source became: the app moves the SMB passwords
    /// it kept under v0 ids (LIB-015).
    pub v0_sources: Vec<CoreV0Source>,
}

/// A v0 source and the source it became.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreV0Source {
    /// `sources.id` of the v0 database (a string).
    pub v0_id: String,
    /// `sources.id` in the core library.
    pub source_id: i64,
}

pub(crate) fn count(v: usize) -> u32 {
    u32::try_from(v).unwrap_or(u32::MAX)
}

impl From<c::ImportReport> for CoreImportReport {
    fn from(r: c::ImportReport) -> Self {
        Self {
            sources: count(r.sources),
            files: count(r.files),
            matched: count(r.matched),
            progress: count(r.progress),
            progress_pending: count(r.progress_pending),
            progress_skipped: count(r.progress_skipped),
            items_skipped: count(r.items_skipped),
            v0_sources: r
                .v0_sources
                .into_iter()
                .map(|(v0_id, source_id)| CoreV0Source { v0_id, source_id })
                .collect(),
        }
    }
}

pub(crate) fn item_ref(id: &str) -> Result<c::ItemRef> {
    Ok(id.parse::<c::ItemRef>()?)
}

/// What a label call is about (LIB-022): an item id, or the `file:` key of
/// a file that is no catalog item (an unrecognized video).
pub(crate) fn label_target(id: &str) -> Result<c::LabelTarget> {
    if id.starts_with("file:")
        && let Ok(key) = id.parse::<pa_model::MediaKey>()
    {
        return Ok(key.into());
    }
    Ok(item_ref(id)?.into())
}

/// `twitch:vod:<id>`: the item id of a Twitch VOD in the app, which is its
/// media key (TWI-005). `None` for catalog items and anything else.
/// Also a saved live recording, `twitch:rec:<stream_id>` (TWI-026).
pub(crate) fn twitch_vod_key(id: &str) -> Option<pa_model::MediaKey> {
    if !id.starts_with("twitch:vod:") && !id.starts_with("twitch:rec:") {
        return None;
    }
    id.parse::<pa_model::MediaKey>().ok()
}

/// One group of [`CoreLibrary::search_grouped`].
#[derive(Debug, Clone)]
pub struct CoreSearchGroup {
    pub kind: CoreItemKind,
    /// Best first.
    pub items: Vec<CoreItem>,
}

/// A person of the library, [`CoreLibrary::people`].
#[derive(Debug, Clone)]
pub struct CorePerson {
    pub name: String,
    /// A photo of the provider's CDN.
    pub profile_url: Option<String>,
    /// Titles with the person, as an actor or in the crew.
    pub titles: u32,
    /// In how many of them the person acts.
    pub acts: u32,
}

fn items(v: Vec<c::Item>) -> Vec<CoreItem> {
    v.into_iter().map(Into::into).collect()
}

/// `true` if `path` is a database of the Dart `pa_library` v0.
pub fn is_legacy_v0_library(path: String) -> Result<bool> {
    Ok(c::is_legacy_v0(path)?)
}

/// What a repair of the library database did (BUG-076, BUG-078).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreRepairSummary {
    /// Where the damaged (or replaced) file is kept, untouched.
    pub kept_path: String,
    /// What `quick_check` found (a few lines; empty for a rollback).
    pub problems: Vec<String>,
    /// Tables that could not be read whole: some of their rows are lost
    /// until the next scan recomputes them.
    pub damaged_tables: Vec<String>,
    /// Rows dropped because their parent row was lost.
    pub orphans_dropped: u64,
    /// LIB-030: rolled back to the copy made then (Unix ms); null when the
    /// file was rebuilt.
    pub restored_from_ms: Option<i64>,
    /// Some of the user's own data is gone, with no copy to take it from.
    pub user_data_lost: bool,
}

impl From<pa_library::RepairReport> for CoreRepairSummary {
    fn from(r: pa_library::RepairReport) -> Self {
        Self {
            kept_path: r.kept.to_string_lossy().into_owned(),
            problems: r.problems,
            damaged_tables: r
                .tables
                .into_iter()
                .filter(|t| t.damaged)
                .map(|t| t.name)
                .collect(),
            orphans_dropped: signed_u64(r.orphans_dropped),
            restored_from_ms: r.restored.map(|c| c.made_at_ms),
            user_data_lost: r.user_data_lost,
        }
    }
}

fn signed_u64(v: usize) -> u64 {
    u64::try_from(v).unwrap_or(u64::MAX)
}

/// How «Восстановить» repairs a library that could not be opened (BUG-078).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreRepairMode {
    /// Rebuild the database from what is readable (also when the check
    /// finds no damage); the damaged file is kept aside.
    Rebuild,
    /// Put back the copy made before the last migrations; the current file
    /// is kept aside.
    PreMigrationCopy,
}

/// `true` if a readable copy of the database at `path` from before the
/// last migrations is there (BUG-078: «Восстановить» can offer it).
pub fn library_has_pre_migration_copy(path: String) -> bool {
    pa_library::pre_migration_copy(std::path::Path::new(&path)).is_some()
}

/// «Восстановить» on «Не удалось открыть медиатеку» (BUG-078): repairs the
/// database at `path`, which must not be open. Nothing is deleted: the old
/// file stays next to the database. Open the library again afterwards; the
/// next scan recomputes what the repair lost.
pub fn repair_library_file(path: String, mode: CoreRepairMode) -> Result<CoreRepairSummary> {
    let path = std::path::Path::new(&path);
    // Never under another Kinolune process that has it open (LIB-030).
    let _lock = app_lock(path)?;
    // The app writes the outcome to its diagnostics log.
    Ok(match mode {
        CoreRepairMode::Rebuild => pa_library::repair_file(path, true)
            .map_err(|e| LibraryError::new("database", e))?
            .ok_or_else(|| {
                LibraryError::new("not_found", "no library database to repair at this path")
            })?
            .into(),
        CoreRepairMode::PreMigrationCopy => {
            let kept = pa_library::restore_pre_migration(path)
                .map_err(|e| LibraryError::new("not_found", e))?;
            CoreRepairSummary {
                kept_path: kept.to_string_lossy().into_owned(),
                problems: Vec::new(),
                damaged_tables: Vec::new(),
                orphans_dropped: 0,
                // The user asked for this copy: nothing to tell.
                restored_from_ms: None,
                user_data_lost: false,
            }
        }
    })
}

/// Settings of a metadata run. `Debug` never shows keys or the AniDB
/// password.
#[derive(Clone, PartialEq, Eq)]
pub struct CoreMetadataSettings {
    /// The user's own TMDB key (v3 key or v4 token); `None` uses the key
    /// built into the app, if any. Without any key only anime is matched
    /// (AniList, Shikimori).
    pub tmdb_api_key: Option<String>,
    /// The user's own TheTVDB key (META-012): TheTVDB is asked only with
    /// it; `None`: TheTVDB is off.
    pub tvdb_api_key: Option<String>,
    /// TheTVDB subscriber PIN, for keys that need one; `None` for keys from
    /// a person's own API dashboard.
    pub tvdb_pin: Option<String>,
    /// The user's personal Fanart.tv key (META-012), sent with the build's
    /// project key (or alone without one); `None` uses the project key.
    pub fanart_api_key: Option<String>,
    /// Metadata language, e.g. `ru-RU` or `en-US`.
    pub language: String,
    /// Directory of the provider response cache (`provider-cache.sqlite`);
    /// disposable, so the platform cache directory.
    pub cache_dir: String,
    /// The anime-offline-database file shipped with the app (META-030),
    /// copied out of the assets by Dart; `None` without one.
    pub anime_db_bundled: Option<String>,
    /// Daily update of the anime databases from GitHub
    /// (anime-offline-database releases, the Anime-Lists list); off: only
    /// what the device already has is read (META-030 setting, on by
    /// default).
    pub anime_data_updates: bool,
    /// «Перевод названий для поиска» (META-041): Russian and Ukrainian
    /// titles no database knows are translated to English on the device and
    /// searched again. On by default in the app.
    pub title_translation: bool,
    /// A missing translation model may be downloaded now (13 MB a
    /// language); off on mobile data.
    pub title_models_download: bool,
    /// Ask again at once for works whose last fetch failed (the network
    /// came back, LIB-024) instead of waiting for their retry time.
    pub retry_failed: bool,
    /// «Распознавать аниме по кадрам» (META-031): frames of anime the run
    /// could not recognise go to trace.moe. On by default in the app since
    /// META-042, which passes it only after the user was told once
    /// ([`CoreLibrary::frames_to_send`]); off: no frame is read or sent.
    pub anime_frame_search: bool,
    /// The user's AniDB account (META-011), from Settings on a desktop:
    /// files with an ed2k hash are recognised through AniDB's UDP API
    /// with it, and the hash wins over the name. `None` (or on a phone):
    /// AniDB is not asked. Never logged.
    pub anidb_username: Option<String>,
    /// Password of [`anidb_username`](Self::anidb_username).
    pub anidb_password: Option<String>,
    /// The opt-in LLM fallback of recognition (META-020): `off` (the
    /// default), `local` (an OpenAI-compatible endpoint on the user's
    /// machine or network: llama.cpp, Ollama, LM Studio) or `own_key` (an
    /// OpenAI-compatible API with the user's key, https only).
    pub ai_mode: String,
    /// Base URL of the endpoint up to the API version
    /// (`http://localhost:11434/v1`).
    pub ai_endpoint: Option<String>,
    /// Model name as the endpoint knows it.
    pub ai_model: Option<String>,
    /// The user's key for `own_key` (optional for `local`). Never logged.
    pub ai_api_key: Option<String>,
    /// The user agreed that file names with at most two folders go to the
    /// model. Without it the fallback sends nothing.
    pub ai_share_names: bool,
}

/// The title translation models on the device (META-041).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTitleModels {
    /// Bytes they take; 0: none downloaded.
    pub bytes: u32,
    /// Bytes a download of one language takes at most.
    pub download_bytes: u32,
}

impl std::fmt::Debug for CoreMetadataSettings {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let set = |k: &Option<String>| k.as_ref().map(|_| "<set>");
        f.debug_struct("CoreMetadataSettings")
            .field("tmdb_api_key", &set(&self.tmdb_api_key))
            .field("tvdb_api_key", &set(&self.tvdb_api_key))
            .field("tvdb_pin", &set(&self.tvdb_pin))
            .field("fanart_api_key", &set(&self.fanart_api_key))
            .field("language", &self.language)
            .field("cache_dir", &self.cache_dir)
            .field("anime_db_bundled", &self.anime_db_bundled)
            .field("anime_data_updates", &self.anime_data_updates)
            .field("title_translation", &self.title_translation)
            .field("title_models_download", &self.title_models_download)
            .field("retry_failed", &self.retry_failed)
            .field("anime_frame_search", &self.anime_frame_search)
            .field("anidb_username", &self.anidb_username)
            .field("anidb_password", &set(&self.anidb_password))
            .field("ai_mode", &self.ai_mode)
            .field("ai_endpoint", &self.ai_endpoint)
            .field("ai_model", &self.ai_model)
            .field("ai_api_key", &set(&self.ai_api_key))
            .field("ai_share_names", &self.ai_share_names)
            .finish()
    }
}

/// The AniDB account of `settings`, only where AniDB may be asked: the
/// desktop (the media server builds its own client, SRV-024). Phones never
/// ask: AniDB counts limits per device, and hashing is a desktop job.
fn anidb_account(settings: &CoreMetadataSettings) -> Option<c::pa_metadata::anidb::AnidbAccount> {
    if !cfg!(any(
        target_os = "linux",
        target_os = "macos",
        target_os = "windows"
    )) {
        return None;
    }
    c::pa_metadata::anidb::AnidbAccount::new(
        settings.anidb_username.as_deref()?,
        settings.anidb_password.as_deref()?,
    )
}

/// A notice for the user (META-011): the file's name said one work, its
/// hash (AniDB) another, and the hash won.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMatchNotice {
    pub id: i64,
    /// Path of the file, relative to its source.
    pub path: String,
    /// `anidb`.
    pub provider: String,
    /// The id the hash named (AniDB `aid`).
    pub ext_id: String,
    /// The work the name gave.
    pub old_title: Option<String>,
    /// The work the hash named.
    pub new_title: String,
    pub created_at_ms: i64,
}

/// What recognition still owes (LIB-024, `pa_catalog::pending`).
pub struct CorePendingWork {
    /// Videos the parser has not read yet (a scan was stopped).
    pub unrecognized_files: u64,
    /// Works the next metadata run takes.
    pub works_waiting: u64,
    /// Of them: anime waiting for AniList / Shikimori.
    pub anime_pending: u64,
    /// Works whose last fetch failed, retried later.
    pub works_failed: u64,
    /// Files whose headers are not read yet.
    pub deferred_probes: u64,
    /// Sources whose last scan never finished.
    pub unfinished_scans: Vec<i64>,
}

impl From<c::PendingWork> for CorePendingWork {
    fn from(p: c::PendingWork) -> Self {
        Self {
            unrecognized_files: p.unrecognized_files,
            works_waiting: p.works_waiting,
            anime_pending: p.anime_pending,
            works_failed: p.works_failed,
            deferred_probes: p.deferred_probes,
            unfinished_scans: p.unfinished_scans,
        }
    }
}

/// The live providers of a metadata run or a review lookup, each request the
/// way [`super::provider_proxy::key_source`] says: TMDB with the user's or
/// the build's key, AniList, Shikimori, and the META-012
/// providers (TVmaze; TheTVDB with the user's key; Fanart.tv with the
/// build's project key and/or the user's personal key; OpenSubtitles with
/// the build's key).
pub(crate) fn live_providers(
    cache: Arc<dyn c::pa_metadata::cache::ProviderCache>,
    settings: &CoreMetadataSettings,
) -> c::MetadataProviders {
    fn key(k: &Option<String>) -> Option<&str> {
        k.as_deref().map(str::trim).filter(|k| !k.is_empty())
    }
    let mut providers = c::MetadataProviders::live_from(
        super::provider_proxy::key_source(),
        cache,
        key(&settings.tmdb_api_key),
        key(&settings.tvdb_api_key),
        key(&settings.tvdb_pin),
        key(&settings.fanart_api_key),
        &settings.language,
    );
    providers.ai = ai_fallback(settings);
    providers
}

/// The user's AI settings ([`CoreMetadataSettings::ai_mode`] and the
/// rest) as `pa-ai` settings; anything unknown or incomplete is off.
pub(crate) fn ai_settings(settings: &CoreMetadataSettings) -> c::pa_ai::AiSettings {
    use c::pa_ai::AiSettings;
    let field = |v: &Option<String>| {
        v.as_deref()
            .map(str::trim)
            .filter(|v| !v.is_empty())
            .map(str::to_owned)
    };
    let (Some(endpoint), Some(model)) = (field(&settings.ai_endpoint), field(&settings.ai_model))
    else {
        return AiSettings::off();
    };
    let on = match settings.ai_mode.as_str() {
        "local" => AiSettings::local(&endpoint, &model),
        "own_key" => AiSettings::own_key(&endpoint, &model),
        _ => return AiSettings::off(),
    };
    on.with_names(settings.ai_share_names)
}

/// The LLM fallback of a metadata run (META-020): `None` unless the user
/// turned a model on and agreed to send file names. Our AI service
/// (SUB-015) is not offered here.
fn ai_fallback(settings: &CoreMetadataSettings) -> Option<c::metadata::AiFallback> {
    use c::pa_metadata::http::UreqTransport;
    let ai = ai_settings(settings);
    if !ai.is_on() || !ai.share_names {
        return None;
    }
    let transport = Arc::new(UreqTransport::with_timeout(
        c::pa_metadata::USER_AGENT,
        std::time::Duration::from_secs(60),
    ));
    let gate =
        c::pa_ai::AiGate::local_free(ai, transport).with_user_key(settings.ai_api_key.as_deref());
    Some(c::metadata::AiFallback::gate(gate))
}

/// The Anime-Lists list for the AniDB episode order (META-029): asked from
/// upstream at most once a day when `update` is on (the list has no
/// licence, so the app never ships it), then the last downloaded copy is
/// read. Offline or before the first download the AniDB order is not
/// offered.
pub(crate) fn anime_lists(
    dir: &Path,
    update: bool,
) -> Option<Arc<c::pa_anime_mappings::MappingIndex>> {
    use c::pa_metadata::http::UreqTransport;
    let lists = c::AnimeLists::new(dir);
    if update {
        let transport = UreqTransport::with_timeout(
            c::pa_metadata::USER_AGENT,
            std::time::Duration::from_secs(60),
        );
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_secs());
        // A failed refresh keeps the last list.
        let _ = crate::api::anime_db::exclusive(|| lists.refresh(&transport, now, false));
    }
    lists.load().ok().flatten().map(Arc::new)
}

/// Stage of a metadata run (LIB-023).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreMetadataStage {
    /// Titles, posters and descriptions: local anime database and TMDB.
    Titles,
    /// AniList and Shikimori for anime.
    Anime,
}

/// A provider that makes the metadata run wait.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreProviderWait {
    /// `tmdb`, `anilist` or `shikimori`.
    pub provider: String,
    /// Seconds until its next request, rounded up.
    pub seconds: u32,
    /// The provider asked for it (HTTP 429, quota used up); otherwise our
    /// pacing under its published limit.
    pub provider_asked: bool,
}

/// Progress of [`CoreLibrary::fetch_metadata`]; the last update has
/// `done` set.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMetadataUpdate {
    /// Works decided (all stages).
    pub processed: u32,
    /// Works of the run.
    pub total: u32,
    pub done: bool,
    pub matched: u32,
    pub not_found: u32,
    pub failed: u32,
    /// Why the run stopped early (rejected key, offline), or a failure.
    pub error: Option<String>,
    pub stage: CoreMetadataStage,
    /// Works done in the current stage.
    pub stage_done: u32,
    /// Works of the current stage.
    pub stage_total: u32,
    /// Providers that make the run wait at least a second.
    pub waiting: Vec<CoreProviderWait>,
}

/// Settings of the change watcher ([`CoreLibrary::start_watcher`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreWatchSettings {
    /// Rescan interval of network shares, seconds; 0: no timer.
    pub network_interval_secs: u32,
    /// Quiet time after a change before the rescan, milliseconds.
    pub debounce_ms: u32,
    /// Scan every followed source when the watcher starts.
    pub scan_on_start: bool,
}

/// A rescan done by the change watcher.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreWatchEvent {
    pub source_id: i64,
    /// The whole source was scanned (start, timer, many changes).
    pub full: bool,
    /// Rescanned folders, relative to the source root.
    pub folders: Vec<String>,
    pub added: i64,
    pub changed: i64,
    pub removed: i64,
    /// The library may have changed: refresh the views.
    pub may_have_changed: bool,
    /// Nothing was scanned: ask the server of the source for its discs
    /// ([`CoreLibrary::server_discs`], PLAY-020).
    pub discs: bool,
    pub error: Option<String>,
}

impl From<c::watch::WatchEvent> for CoreWatchEvent {
    fn from(e: c::watch::WatchEvent) -> Self {
        Self {
            source_id: e.source_id,
            full: e.full,
            may_have_changed: e.may_have_changed(),
            discs: e.reason == c::watch::WatchReason::Discs,
            folders: e.folders,
            added: signed(e.report.added + e.report.restored),
            changed: signed(e.report.changed),
            removed: signed(e.report.removed),
            error: e.error,
        }
    }
}

/// One library database.
#[frb(opaque)]
pub struct CoreLibrary {
    catalog: Arc<c::Catalog>,
    cancel: Mutex<Option<c::CancelToken>>,
    /// The running music metadata run (META-021), cancelled on its own.
    music_cancel: Mutex<Option<c::CancelToken>>,
    watcher: Mutex<Option<c::watch::LibraryWatcher>>,
    /// The sync service over this library (UI-019): told to send new
    /// progress at once.
    sync: Mutex<Option<Weak<SyncService>>>,
    proxy: Mutex<Option<pa_proxy::Proxy>>,
    opener: Arc<c::SourceOpener>,
    /// UI-076: network sources wait in it until `connect_sources`.
    pending: Arc<c::PendingConnector>,
    /// LIB-030: this process's lock on the database, held while open.
    _lock: Arc<crate::app_lock::AppLock>,
}

/// The lock of the database at `path`, or `in_use` when another Kinolune
/// process has it open (LIB-030).
fn app_lock(path: &Path) -> Result<Arc<crate::app_lock::AppLock>> {
    crate::app_lock::lock(path).map_err(|e| match e {
        crate::app_lock::LockError::InUse => {
            LibraryError::new("in_use", "the library is open in another Kinolune process")
        }
        crate::app_lock::LockError::Io(e) => LibraryError::new("io", format!("library lock: {e}")),
    })
}

impl CoreLibrary {
    /// Opens (creating and migrating) the database file at `path`. A
    /// `pa_library` v0 file is refused: open a new file and import it.
    pub fn open(path: String) -> Result<CoreLibrary> {
        // Before the file is touched: a second app must not migrate or
        // repair a database the first one is writing (LIB-030).
        let lock = app_lock(Path::new(&path))?;
        let catalog = Arc::new(c::Catalog::open(path)?);
        let pending = Arc::new(c::PendingConnector::new(c::PendingConnector::WAIT));
        catalog.set_connector(pending.clone());
        crate::api::images::ask_servers_of(&catalog);
        Ok(Self {
            _lock: lock,
            pending,
            opener: Arc::new(c::SourceOpener::new(Arc::clone(&catalog))),
            catalog,
            cancel: Mutex::new(None),
            music_cancel: Mutex::new(None),
            watcher: Mutex::new(None),
            sync: Mutex::new(None),
            proxy: Mutex::new(None),
        })
    }

    /// SYNC-027: passes what is known about the files and titles on to the
    /// other devices of the person, and takes what they know. `dir`: the
    /// `cache_dir` of the metadata calls. Call it right after
    /// [`CoreLibrary::open`].
    pub fn share_ready(&self, dir: String) -> Result<()> {
        Ok(self.catalog.share_ready(Path::new(&dir))?)
    }

    /// LIB-030: writes the database's log into the file before the app
    /// quits (desktop) or goes to the background (phones, which may end it
    /// there). `true` if the whole log was written.
    pub fn checkpoint(&self) -> Result<bool> {
        Ok(self.catalog.checkpoint()?)
    }

    /// LIB-030 (1): the SQLite settings of the library connection (journal
    /// mode, `synchronous`, autocheckpoint, Apple full sync, SQLite
    /// version), for tests on each OS.
    pub fn db_settings(&self) -> Result<CoreDbSettings> {
        Ok(self.catalog.db_settings()?.into())
    }

    /// Reaches SMB and WebDAV sources through the source manager
    /// (`pa-sources`) with the passwords of the secret store whose
    /// fallback file is in `data_dir` (the same as for `CoreSources.open`).
    /// Until this is called only local folders are reached; a network one
    /// waits for the call for a few seconds (UI-076). Fails if the secret
    /// store cannot be opened; local folders keep working.
    pub fn connect_sources(&self, data_dir: String) -> Result<()> {
        let connected = self.open_connector(Path::new(&data_dir));
        let connector: Arc<dyn c::Connector> = match &connected {
            Ok(network) => network.clone(),
            Err(_) => Arc::new(c::LocalConnector),
        };
        self.catalog.set_connector(connector.clone());
        // Whatever the first screen asked for already goes on (or fails).
        self.pending.settle(connector);
        self.opener.reset();
        connected.map(|_| ())
    }

    fn open_connector(&self, data_dir: &Path) -> Result<Arc<c::SourcesConnector>> {
        let opened = crate::shared::secret_store(data_dir)
            .map_err(|e| LibraryError::new("secrets", format!("secret store: {e}")))?;
        // Passwords of synced sources arrive into the same store (SYNC-010).
        self.catalog.set_source_secrets(Arc::clone(&opened.store));
        let manager = pa_sources::SourceManager::open(self.catalog.path(), opened.store)
            .map_err(|e| LibraryError::new("database", e))?;
        // SRV-013: the tunnel to the own server from outside the home.
        super::remote_access::install();
        Ok(Arc::new(c::SourcesConnector::new(Arc::new(manager))))
    }

    /// Base URL of the loopback HTTP proxy that streams files of any source
    /// (`http://127.0.0.1:<port>/<token>`), starting it on first use. The
    /// URL of a file is the base, `/`, the source id and the path inside
    /// the source, every segment percent-encoded. The token is a secret of
    /// this process: do not log the URL.
    pub fn stream_base_url(&self) -> Result<String> {
        let mut proxy = self.proxy.lock().unwrap_or_else(|e| e.into_inner());
        if proxy.is_none() {
            let opener: Arc<dyn pa_proxy::Opener> = self.opener.clone();
            *proxy = Some(
                pa_proxy::Proxy::start(opener, pa_proxy::ProxyOptions::default())
                    .map_err(|e| LibraryError::new("internal", format!("stream proxy: {e}")))?,
            );
        }
        Ok(proxy
            .as_ref()
            .map(pa_proxy::Proxy::base_url)
            .unwrap_or_default())
    }

    /// The catalog, for the sync service.
    #[frb(ignore)]
    pub(crate) fn catalog(&self) -> Arc<c::Catalog> {
        Arc::clone(&self.catalog)
    }

    /// Sends the progress just saved to paired devices now, while sync is
    /// on (MUS-018: a book's place).
    #[frb(ignore)]
    pub(crate) fn flush_sync(&self) {
        if let Some(service) = self.sync_service() {
            service.flush();
        }
    }

    /// The sync service, while one is open.
    #[frb(ignore)]
    pub(crate) fn sync_service(&self) -> Option<Arc<SyncService>> {
        let sync = self.sync.lock().unwrap_or_else(|e| e.into_inner()).clone();
        sync?.upgrade()
    }

    /// The file opener of the sources, for trickplay previews (PLAY-009).
    #[frb(ignore)]
    pub(crate) fn opener(&self) -> Arc<c::SourceOpener> {
        Arc::clone(&self.opener)
    }

    /// Connects the sync service ([`crate::api::sync::CoreSync`]).
    #[frb(ignore)]
    pub(crate) fn set_sync_hook(&self, service: Weak<SyncService>) {
        *self.sync.lock().unwrap_or_else(|e| e.into_inner()) = Some(service);
    }

    pub fn sources(&self) -> Result<Vec<CoreSource>> {
        Ok(self
            .catalog
            .sources()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Adds a source (`id` = None) or updates one. `kind` is `local` with an
    /// absolute folder path, or `smb` with an `smb://` URI.
    pub fn add_source(
        &self,
        id: Option<i64>,
        kind: String,
        name: String,
        location: String,
        username: Option<String>,
    ) -> Result<CoreSource> {
        Ok(self
            .catalog
            .add_source(id, &kind, &name, &location, username.as_deref())?
            .into())
    }

    /// Removes a source with everything found in it.
    pub fn remove_source(&self, id: i64) -> Result<()> {
        Ok(self.catalog.remove_source(id)?)
    }

    /// Scans one source or all of them (network sources once
    /// [`connect_sources`](Self::connect_sources) was called). The stream
    /// ends with a `Done` update; errors come as updates with `error` set.
    pub fn scan(&self, source_id: Option<i64>, sink: StreamSink<CoreScanUpdate>) {
        let token = c::CancelToken::new();
        *self.cancel.lock().unwrap_or_else(|e| e.into_inner()) = Some(token.clone());
        let mut done = false;
        // Every update also goes to `core_events` (CORE-009).
        let emit = |u: CoreScanUpdate| {
            crate::bus::publish(CoreEvent::scan(self.catalog.path(), u.clone()));
            // A closed stream (Dart cancelled) keeps the scan going: the
            // library still needs the result.
            let _ = sink.add(u);
        };
        // A bug in the pipeline (a panic) must end the stream with an
        // error the user sees, never with silence that reads as "up to
        // date, 0 files" (owner's SMB share, 2026-11-21).
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            self.catalog.scan(source_id, &token, &mut |u| {
                done |= u.phase == c::ScanPhase::Done;
                emit(u.into());
            })
        }));
        let last = |error: Option<(String, &str)>| CoreScanUpdate {
            phase: CoreScanPhase::Done,
            step: CoreScanStep::Done,
            source_id,
            files_found: 0,
            processed: 0,
            total: None,
            current_path: None,
            error_code: error.as_ref().map(|(_, code)| (*code).to_owned()),
            error: error.map(|(m, _)| m),
        };
        match result {
            Ok(Err(e)) => emit(last(Some((e.to_string(), e.code())))),
            Ok(Ok(())) if !done => emit(last(None)),
            Ok(Ok(())) => {}
            Err(panic) => {
                let m = panic
                    .downcast_ref::<&str>()
                    .map(|s| (*s).to_owned())
                    .or_else(|| panic.downcast_ref::<String>().cloned())
                    .unwrap_or_else(|| "unknown panic".to_owned());
                emit(last(Some((format!("internal error: {m}"), "internal"))));
            }
        }
        // Items may have been added or removed, even by a scan that
        // failed half-way.
        crate::bus::library_changed(self.catalog.path(), CoreLibraryChange::Scan, source_id);
    }

    /// Probes the files the scans left for later (LIB-023): the later
    /// episodes of series folders and files that could not be read. Run it
    /// after [`fetch_metadata`](Self::fetch_metadata);
    /// [`cancel_scan`](Self::cancel_scan) stops it. Updates have step
    /// `Probing`; the stream ends when the run does.
    pub fn probe_deferred(&self, sink: StreamSink<CoreScanUpdate>) {
        let token = c::CancelToken::new();
        *self.cancel.lock().unwrap_or_else(|e| e.into_inner()) = Some(token.clone());
        let emit = |u: CoreScanUpdate| {
            crate::bus::publish(CoreEvent::scan(self.catalog.path(), u.clone()));
            let _ = sink.add(u);
        };
        let result = self.catalog.probe_deferred(&token, &mut |u| emit(u.into()));
        if let Err(e) = result {
            emit(CoreScanUpdate {
                phase: CoreScanPhase::Analyzing,
                step: CoreScanStep::Probing,
                source_id: None,
                files_found: 0,
                processed: 0,
                total: None,
                current_path: None,
                error: Some(e.to_string()),
                error_code: Some(e.code().to_owned()),
            });
        }
        crate::bus::library_changed(self.catalog.path(), CoreLibraryChange::Scan, None);
    }

    /// Starts the change watcher (LIB-005), replacing a running one: local
    /// auto-scan sources are watched with OS notifications and rescanned
    /// incrementally, network sources on a timer. Every rescan comes
    /// as an event; the stream stays open until
    /// [`stop_watcher`](Self::stop_watcher).
    pub fn start_watcher(
        &self,
        settings: CoreWatchSettings,
        sink: StreamSink<CoreWatchEvent>,
    ) -> Result<()> {
        // The old watcher (and its stream) goes first.
        self.stop_watcher();
        // Sources may have changed: connect again on the next stream.
        self.opener.reset();
        let options = c::watch::WatchOptions {
            network_interval: (settings.network_interval_secs > 0)
                .then(|| std::time::Duration::from_secs(u64::from(settings.network_interval_secs))),
            debounce: std::time::Duration::from_millis(u64::from(settings.debounce_ms)),
            scan_on_start: settings.scan_on_start,
            ..c::watch::WatchOptions::default()
        };
        let db = self.catalog.path().to_path_buf();
        let watcher = c::watch::LibraryWatcher::start(
            Arc::clone(&self.catalog),
            options,
            Box::new(move |e| {
                let e: CoreWatchEvent = e.into();
                if e.added + e.changed + e.removed > 0 {
                    crate::bus::library_changed(&db, CoreLibraryChange::Watcher, Some(e.source_id));
                }
                let _ = sink.add(e);
            }),
        )?;
        *self.watcher.lock().unwrap_or_else(|e| e.into_inner()) = Some(watcher);
        Ok(())
    }

    /// Scans the followed sources not scanned in the last `min_age_secs`
    /// (and those a killed scan left unfinished) right away: the app came
    /// back to the foreground or the network returned (LIB-024). Does
    /// nothing without a watcher.
    pub fn check_now(&self, min_age_secs: u32) {
        if let Some(w) = self
            .watcher
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
        {
            w.check_now(std::time::Duration::from_secs(u64::from(min_age_secs)));
        }
    }

    /// Scans one source right away, quietly as [`check_now`](Self::check_now):
    /// its server has something new (BUG-415).
    pub fn check_source(&self, source_id: i64) {
        if let Some(w) = self
            .watcher
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
        {
            w.check_source(source_id);
        }
    }

    /// What recognition still owes (LIB-024): unrecognised files, works
    /// waiting for metadata in `language`, failed works, files waiting for
    /// their headers, unfinished scans. Reads the database only.
    /// `tmdb_api_key` as in [`CoreMetadataSettings`]: when TMDB cannot be
    /// asked (no key, and not through our service either) only anime count
    /// as waiting.
    pub fn pending_work(
        &self,
        language: String,
        tmdb_api_key: Option<String>,
    ) -> Result<CorePendingWork> {
        let key = tmdb_api_key
            .as_deref()
            .map(str::trim)
            .filter(|k| !k.is_empty());
        let tmdb = super::provider_proxy::usable(c::pa_metadata::key_source::Provider::Tmdb, key);
        Ok(self.catalog.pending_work(&language, tmdb)?.into())
    }

    /// Stops the change watcher (a running rescan is cancelled) and closes
    /// its stream. Does nothing if none runs.
    pub fn stop_watcher(&self) {
        let old = self
            .watcher
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
        if let Some(w) = old {
            w.stop();
        }
    }

    /// Checks the database for damage and repairs it in place if it is
    /// damaged (BUG-076). Without `force` only when the last check is a day
    /// old: call it as often as you like (on start, on a timer). With
    /// `force` — after a call failed with `database_corrupt` — now, but a
    /// repair is not repeated within ten minutes. Returns what a repair
    /// did; rescan the sources afterwards to recompute what it lost.
    pub fn check_integrity(&self, force: bool) -> Result<Option<CoreRepairSummary>> {
        Ok(self.catalog.check_integrity(force)?.map(Into::into))
    }

    /// The last repair, on open or by [`check_integrity`](Self::check_integrity),
    /// that was not taken yet (LIB-030): tell the user, then scan.
    #[frb(sync)]
    pub fn take_repair(&self) -> Option<CoreRepairSummary> {
        self.catalog.take_repair().map(Into::into)
    }

    /// Stops the running scan (it keeps what it wrote).
    pub fn cancel_scan(&self) {
        if let Some(t) = self
            .cancel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
        {
            t.cancel();
        }
    }

    pub fn movies(&self) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.movies()?))
    }

    pub fn shows(&self) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.shows()?))
    }

    /// Episodes of a show item.
    pub fn episodes(&self, show_id: String) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.episodes(item_ref(&show_id)?)?))
    }

    pub fn tracks(&self) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.tracks()?))
    }

    /// Items of `kind`, newest first.
    pub fn recently_added(&self, kind: CoreItemKind, limit: u32) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.recently_added(
            kind.into(),
            usize::try_from(limit).unwrap_or(usize::MAX),
        )?))
    }

    /// One item; `None` if unknown or its file is missing.
    pub fn item(&self, id: String) -> Result<Option<CoreItem>> {
        let Ok(id) = id.parse::<c::ItemRef>() else {
            return Ok(None);
        };
        Ok(self.catalog.item(id)?.map(Into::into))
    }

    /// FTS5 search over movies, shows, episodes and tracks.
    pub fn search(&self, query: String, limit: u32) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.search(
            &query,
            usize::try_from(limit).unwrap_or(usize::MAX),
        )?))
    }

    /// Search results grouped for the Search screen (UI-011): movies,
    /// shows, episodes and tracks, in this order, best first, at most
    /// `per_group` each; empty groups are left out.
    pub fn search_grouped(&self, query: String, per_group: u32) -> Result<Vec<CoreSearchGroup>> {
        Ok(self
            .catalog
            .search_grouped(&query, usize::try_from(per_group).unwrap_or(usize::MAX))?
            .into_iter()
            .map(|g| CoreSearchGroup {
                kind: g.kind.into(),
                items: items(g.items),
            })
            .collect())
    }

    /// People of the library whose name has every word of `text` at the
    /// beginning of a word (UI-087), best first; their titles are a query
    /// with [`CoreLibraryFilter::people`].
    pub fn people(&self, text: String, limit: u32) -> Result<Vec<CorePerson>> {
        let small = |n: usize| u32::try_from(n).unwrap_or(u32::MAX);
        Ok(self
            .catalog
            .people(&text, usize::try_from(limit).unwrap_or(usize::MAX))?
            .into_iter()
            .map(|p| CorePerson {
                name: p.name,
                profile_url: p.profile_url,
                titles: small(p.titles),
                acts: small(p.acts),
            })
            .collect())
    }

    pub fn progress(&self, item_id: String) -> Result<Option<CoreProgress>> {
        // A Twitch VOD or saved recording (TWI-026): stored by its key.
        if let Some(key) = twitch_vod_key(&item_id) {
            return Ok(self.catalog.key_progress(&key)?.map(|p| CoreProgress {
                item_id,
                position_ms: i64::try_from(p.position_ms).unwrap_or(i64::MAX),
                duration_ms: p
                    .duration_ms
                    .and_then(|d| i64::try_from(d).ok())
                    .unwrap_or(0),
                updated_at_ms: p.updated_at_ms,
                watched: p.watched,
            }));
        }
        let Ok(id) = item_id.parse::<c::ItemRef>() else {
            return Ok(None);
        };
        Ok(self.catalog.progress(id)?.map(Into::into))
    }

    /// Stores a player position report. `false`: the item has no stable key
    /// yet and nothing was stored.
    pub fn save_progress(
        &self,
        item_id: String,
        position_ms: i64,
        duration_ms: i64,
        updated_at_ms: i64,
        watched: bool,
    ) -> Result<bool> {
        let saved = match twitch_vod_key(&item_id) {
            // A Twitch VOD or recording (TWI-005, TWI-015): not a catalog
            // item. A recording linked to its VOD also moves the VOD's
            // position, so a device that only has the VOD goes on there.
            Some(key) => {
                self.catalog.save_twitch_progress(
                    &key,
                    position_ms,
                    duration_ms,
                    updated_at_ms,
                    watched,
                )?;
                true
            }
            None => self.catalog.save_progress(
                item_ref(&item_id)?,
                position_ms,
                duration_ms,
                updated_at_ms,
                watched,
            )?,
        };
        let sync = self.sync.lock().unwrap_or_else(|e| e.into_inner()).clone();
        if saved && let Some(service) = sync.and_then(|w| w.upgrade()) {
            service.flush();
        }
        if saved {
            // "Continue watching" rows refresh by this (CORE-009).
            crate::bus::publish(CoreEvent::playback(
                self.catalog.path(),
                CorePlaybackEvent {
                    item_id,
                    position_ms,
                    duration_ms,
                    watched,
                },
            ));
        }
        Ok(saved)
    }

    /// "Continue watching" with Up Next, latest first.
    pub fn continue_watching(&self, limit: u32) -> Result<Vec<CoreContinueItem>> {
        Ok(self
            .catalog
            .continue_watching(usize::try_from(limit).unwrap_or(usize::MAX))?
            .into_iter()
            .map(|e| CoreContinueItem {
                item: e.item.into(),
                progress: e.progress.into(),
                up_next: e.up_next,
            })
            .collect())
    }

    /// Manual fix of an item's work (an episode: its show).
    pub fn fix_match(
        &self,
        item_id: String,
        title: Option<String>,
        year: Option<i32>,
        tmdb_id: Option<i64>,
    ) -> Result<()> {
        Ok(self.catalog.fix_match(
            item_ref(&item_id)?,
            title.as_deref(),
            year.map(i64::from),
            tmdb_id,
        )?)
    }

    /// Fetches provider metadata for the works that need it (new, changed,
    /// stale or previously failed). Run it after [`scan`](Self::scan);
    /// [`cancel_scan`](Self::cancel_scan) stops it too. The stream ends
    /// with a `done` update.
    pub fn fetch_metadata(
        &self,
        settings: CoreMetadataSettings,
        sink: StreamSink<CoreMetadataUpdate>,
    ) {
        let token = c::CancelToken::new();
        *self.cancel.lock().unwrap_or_else(|e| e.into_inner()) = Some(token.clone());
        let mut last = CoreMetadataUpdate {
            processed: 0,
            total: 0,
            done: true,
            matched: 0,
            not_found: 0,
            failed: 0,
            error: None,
            stage: CoreMetadataStage::Titles,
            stage_done: 0,
            stage_total: 0,
            waiting: Vec::new(),
        };
        let cache_dir = PathBuf::from(&settings.cache_dir);
        let cache = std::fs::create_dir_all(&cache_dir)
            .map_err(|e| e.to_string())
            .and_then(|()| {
                c::pa_metadata::cache::SqliteCache::open(&cache_dir.join("provider-cache.sqlite"))
                    .map_err(|e| e.to_string())
            });
        let cache = match cache {
            Ok(cache) => cache,
            Err(e) => {
                last.error = Some(format!("provider cache: {e}"));
                let _ = sink.add(last);
                return;
            }
        };
        // SRV-032: the own server knows most of it already.
        let cache = self.catalog.shared_answers(Arc::new(cache));
        let mut providers = live_providers(cache, &settings);
        providers.anime_mappings = anime_lists(
            &crate::api::anime_db::updates_dir(&cache_dir),
            settings.anime_data_updates,
        );
        providers.anime_titles = crate::api::anime_db::titles_for_run(
            &cache_dir,
            settings.anime_db_bundled.as_deref(),
            settings.anime_data_updates,
        );
        if settings.title_translation {
            use c::pa_metadata::http::{HttpTransport, UreqTransport};
            let transport = settings.title_models_download.then(|| {
                Arc::new(UreqTransport::with_timeout(
                    c::pa_metadata::USER_AGENT,
                    std::time::Duration::from_secs(300),
                )) as Arc<dyn HttpTransport>
            });
            providers.translator = Some(Arc::new(c::TitleModels::new(
                self.catalog.title_models_dir(),
                transport,
            )));
        }
        if let Some(tmdb) = &providers.tmdb {
            // TMDB terms: nothing cached for longer than six months.
            tmdb.purge_expired();
        }
        let mut options = c::MetadataOptions::default();
        if settings.retry_failed {
            options.retry_failed_after_ms = -1;
        }
        let result = self
            .catalog
            .fetch_metadata_with(&providers, &options, &token, &mut |p| {
                last.stage = match p.stage {
                    c::MetadataStage::Titles => CoreMetadataStage::Titles,
                    c::MetadataStage::Anime => CoreMetadataStage::Anime,
                };
                let _ = sink.add(CoreMetadataUpdate {
                    processed: count(p.decided),
                    total: count(p.works),
                    done: false,
                    matched: 0,
                    not_found: 0,
                    failed: 0,
                    error: None,
                    stage: last.stage,
                    stage_done: count(p.done),
                    stage_total: count(p.total),
                    waiting: p
                        .waiting
                        .iter()
                        .map(|w| CoreProviderWait {
                            provider: w.provider.to_owned(),
                            seconds: u32::try_from(w.wait.as_secs() + 1).unwrap_or(u32::MAX),
                            provider_asked: w.provider_asked,
                        })
                        .collect(),
                });
            });
        match result {
            Ok(r) => {
                last.processed = count(r.matched + r.not_found + r.failed);
                last.total = count(r.works);
                last.matched = count(r.matched);
                last.not_found = count(r.not_found);
                last.failed = count(r.failed);
                last.error = r.error;
            }
            Err(e) => last.error = Some(e.to_string()),
        }
        // META-011: files with an ed2k hash, by AniDB with the user's
        // account; the hash wins over the name.
        if let Some(account) = anidb_account(&settings)
            && last.error.is_none()
            && !token.is_cancelled()
        {
            self.identify_by_anidb(account, &providers, &options, &token, &sink, &mut last);
        }
        // META-031: anime still unrecognised, by its frames — only with the
        // user's consent, and only after a run that was not stopped.
        if settings.anime_frame_search && last.error.is_none() && !token.is_cancelled() {
            self.search_frames(&providers, &options, &token, &sink, &mut last);
        }
        if last.matched > 0 {
            crate::bus::library_changed(self.catalog.path(), CoreLibraryChange::Metadata, None);
        }
        let _ = sink.add(last);
    }

    /// The AniDB stage of [`fetch_metadata`](Self::fetch_metadata):
    /// reported as the anime stage; works the hashes changed are fetched
    /// again at once. A refused login is reported as the run's error; a
    /// ban or a busy AniDB only stops the stage (the next run goes on).
    fn identify_by_anidb(
        &self,
        account: c::pa_metadata::anidb::AnidbAccount,
        providers: &c::MetadataProviders,
        options: &c::MetadataOptions,
        token: &c::CancelToken,
        sink: &StreamSink<CoreMetadataUpdate>,
        last: &mut CoreMetadataUpdate,
    ) {
        use c::pa_metadata::anidb::udp::{AnidbError, AnidbUdp};
        let clock = Arc::new(c::pa_metadata::clock::SystemClock::default());
        let client = match AnidbUdp::connect(account, 0, clock) {
            Ok(client) => client,
            // No socket (offline, no DNS): the next run tries again.
            Err(_) => return,
        };
        let report = self.catalog.identify_by_anidb(
            &client,
            &c::anidb::AnidbRunOptions::default(),
            token,
            &mut |done, total| {
                let _ = sink.add(CoreMetadataUpdate {
                    processed: last.processed,
                    total: last.total,
                    done: false,
                    matched: 0,
                    not_found: 0,
                    failed: 0,
                    error: None,
                    stage: CoreMetadataStage::Anime,
                    stage_done: count(done),
                    stage_total: count(total),
                    waiting: Vec::new(),
                });
            },
        );
        client.logout();
        match report {
            Ok(r) => {
                if r.confirmed + r.corrected > 0 {
                    crate::bus::library_changed(
                        self.catalog.path(),
                        CoreLibraryChange::Metadata,
                        None,
                    );
                    if let Ok(again) =
                        self.catalog
                            .fetch_metadata_with(providers, options, token, &mut |_| {})
                    {
                        last.matched += count(again.matched);
                    }
                }
                if r.paused_until.is_none()
                    && let Some(e) = r.error.filter(|e| e != "cancelled")
                {
                    // A refused login or client: the user should know.
                    let refused = e == AnidbError::BadCredentials.to_string()
                        || e.starts_with("AniDB refused the client");
                    if refused {
                        last.error = Some(format!("AniDB: {e}"));
                    }
                }
            }
            Err(e) => last.error = Some(format!("AniDB: {e}")),
        }
    }

    /// Notices the user has not seen yet (META-011), newest first.
    pub fn match_notices(&self) -> Result<Vec<CoreMatchNotice>> {
        Ok(self
            .catalog
            .match_notices()?
            .into_iter()
            .map(|n| CoreMatchNotice {
                id: n.id,
                path: n.path,
                provider: n.provider,
                ext_id: n.ext_id,
                old_title: n.old_title,
                new_title: n.new_title,
                created_at_ms: n.created_at_ms,
            })
            .collect())
    }

    /// Marks notices as seen; an empty list marks all.
    pub fn mark_match_notices_seen(&self, ids: Vec<i64>) -> Result<u32> {
        Ok(u32::try_from(self.catalog.mark_match_notices_seen(&ids)?).unwrap_or(u32::MAX))
    }

    /// Works whose frames the next run would send to trace.moe (META-042):
    /// the app tells the user once, before the first frames leave the
    /// device. Reads nothing from the files and sends nothing.
    pub fn frames_to_send(&self) -> Result<u32> {
        Ok(count(self.catalog.frames_to_send()?))
    }

    /// The title translation models on the device (META-041).
    pub fn title_models(&self) -> CoreTitleModels {
        use c::pa_translate::Pair;
        let size = |n: u64| u32::try_from(n).unwrap_or(u32::MAX);
        CoreTitleModels {
            bytes: size(self.catalog.title_models().size()),
            download_bytes: size(
                Pair::ALL
                    .iter()
                    .map(|p| p.download_size())
                    .max()
                    .unwrap_or(0),
            ),
        }
    }

    /// Deletes the translation models; a title that needs one downloads it
    /// again while the setting is on.
    pub fn delete_title_models(&self) -> Result<()> {
        self.catalog
            .title_models()
            .remove()
            .map_err(|e| LibraryError::new("io", e.to_string()))
    }

    /// The frame stage of [`fetch_metadata`](Self::fetch_metadata): reported
    /// as the anime stage; works it matches are fetched again at once.
    fn search_frames(
        &self,
        providers: &c::MetadataProviders,
        options: &c::MetadataOptions,
        token: &c::CancelToken,
        sink: &StreamSink<CoreMetadataUpdate>,
        last: &mut CoreMetadataUpdate,
    ) {
        let client = c::pa_metadata::tracemoe::TraceMoeClient::live(Default::default());
        let frames = c::FfmpegFrames::default();
        let frame_options = c::FrameSearchOptions {
            consent: true,
            ..Default::default()
        };
        let report =
            self.catalog
                .search_frames(&client, &frames, &frame_options, token, &mut |p| {
                    let _ = sink.add(CoreMetadataUpdate {
                        processed: last.processed,
                        total: last.total,
                        done: false,
                        matched: 0,
                        not_found: 0,
                        failed: 0,
                        error: None,
                        stage: CoreMetadataStage::Anime,
                        stage_done: count(p.done),
                        stage_total: count(p.total),
                        waiting: Vec::new(),
                    });
                });
        match report {
            Ok(r) if r.matched > 0 => {
                // Titles, posters and episodes of what the frames found.
                if let Ok(again) =
                    self.catalog
                        .fetch_metadata_with(providers, options, token, &mut |_| {})
                {
                    last.matched += count(again.matched);
                }
            }
            // A quota used up or a busy server is not an error of the
            // library: the next run goes on.
            Ok(_) => {}
            Err(e) => last.error = Some(format!("frames: {e}")),
        }
    }

    /// Makes the next metadata run ask again: for every work (`all`, e.g.
    /// after a language change) or only for works no provider matched
    /// (e.g. after a new TMDB key).
    pub fn reset_metadata(&self, all: bool) -> Result<()> {
        Ok(self.catalog.reset_metadata(all)?)
    }

    // -----------------------------------------------------------------------
    // library queries (LIB-009)

    /// One page of a query (`limit` items from `offset`) and the total.
    pub fn query(&self, query: CoreLibraryQuery, offset: u32, limit: u32) -> Result<CoreItemPage> {
        Ok(self
            .catalog
            .query(&query.into(), offset as usize, limit as usize)?
            .into())
    }

    /// Alphabet index of a query in title order.
    pub fn alphabet_index(&self, query: CoreLibraryQuery) -> Result<Vec<CoreAlphabetEntry>> {
        Ok(self
            .catalog
            .alphabet_index(&query.into())?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// What movies or shows are sorted by in `field`; items without the value
    /// are left out.
    pub fn sort_values(
        &self,
        kind: CoreItemKind,
        field: CoreSortField,
    ) -> Result<Vec<CoreSortValue>> {
        Ok(self
            .catalog
            .sort_values(kind.into(), field.into())?
            .into_iter()
            .map(|(id, value)| CoreSortValue {
                item_id: id.to_string(),
                value,
            })
            .collect())
    }

    /// Filter values present among movies or shows, for filter chips.
    pub fn facets(&self, kind: CoreItemKind) -> Result<CoreFacets> {
        Ok(self.catalog.facets(kind.into())?.into())
    }

    /// Entries of a folder of a source (`""` = root), sorted, folders first
    /// if asked.
    pub fn browse(
        &self,
        source_id: i64,
        dir: String,
        sort: CoreLibrarySort,
        folders_first: bool,
    ) -> Result<Vec<CoreFolderEntry>> {
        Ok(self
            .catalog
            .browse(source_id, &dir, sort.into(), folders_first)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Saved preferences of a view, or its defaults.
    pub fn view_prefs(&self, view: String) -> Result<CoreViewPrefs> {
        Ok(self.catalog.view_prefs(&view)?.into())
    }

    pub fn set_view_prefs(&self, prefs: CoreViewPrefs) -> Result<()> {
        Ok(self.catalog.set_view_prefs(&prefs.into())?)
    }

    /// Smart shelves by position; `pinned_only`: those on Home.
    pub fn shelves(&self, pinned_only: bool) -> Result<Vec<CoreSmartShelf>> {
        Ok(self
            .catalog
            .shelves(pinned_only)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn create_shelf(
        &self,
        name: String,
        query: CoreLibraryQuery,
        pinned_home: bool,
    ) -> Result<CoreSmartShelf> {
        Ok(self
            .catalog
            .create_shelf(&name, &query.into(), pinned_home)?
            .into())
    }

    pub fn update_shelf(
        &self,
        id: i64,
        name: String,
        query: CoreLibraryQuery,
        pinned_home: bool,
    ) -> Result<()> {
        Ok(self
            .catalog
            .update_shelf(id, &name, &query.into(), pinned_home)?)
    }

    pub fn delete_shelf(&self, id: i64) -> Result<()> {
        Ok(self.catalog.delete_shelf(id)?)
    }

    /// Orders the shelves as `ids`; unlisted ones follow.
    pub fn reorder_shelves(&self, ids: Vec<i64>) -> Result<()> {
        Ok(self.catalog.reorder_shelves(&ids)?)
    }

    /// One page of a shelf's query.
    pub fn shelf_items(&self, id: i64, offset: u32, limit: u32) -> Result<CoreItemPage> {
        Ok(self
            .catalog
            .shelf_items(id, offset as usize, limit as usize)?
            .into())
    }

    /// Genres of a movie or show item.
    pub fn genres(&self, item_id: String) -> Result<Vec<String>> {
        Ok(self.catalog.genres(item_ref(&item_id)?)?)
    }

    /// What the Detail screen shows besides the item row (UI-009): genres,
    /// logo, ratings, ids, cast and crew, extras and the probe data of the
    /// version the item plays.
    pub fn details(&self, item_id: String) -> Result<CoreItemDetails> {
        Ok(self.catalog.details(item_ref(&item_id)?)?.into())
    }

    /// Original language of the title of `item_id` (TMDB
    /// `original_language`, ISO 639-1): of the movie, the show, or the
    /// episode's show; `None` if unknown. The "Original" audio and subtitle
    /// languages of the player (PLAY-004).
    pub fn original_language(&self, item_id: String) -> Result<Option<String>> {
        Ok(self.catalog.original_language(item_ref(&item_id)?)?)
    }

    // -----------------------------------------------------------------------
    // episode orders (UI-010)

    /// Episodes of a show item in `order`, or in the order stored for the
    /// show when `None`; an order without data falls back to TMDB. Each
    /// episode carries its progress.
    pub fn show_episodes(
        &self,
        show_id: String,
        order: Option<CoreEpisodeOrder>,
    ) -> Result<CoreShowEpisodes> {
        Ok(self
            .catalog
            .show_episodes(item_ref(&show_id)?, order.map(Into::into))?
            .into())
    }

    /// Stores the episode order of a show item.
    pub fn set_episode_order(&self, show_id: String, order: CoreEpisodeOrder) -> Result<()> {
        Ok(self
            .catalog
            .set_episode_order(item_ref(&show_id)?, order.into())?)
    }

    // -----------------------------------------------------------------------
    // sidecar subtitles (PLAY-007)

    /// Subtitle files of the file `rel_path` of source `source_id` (as in
    /// `CoreItem` and `CoreVersion`): those named after it first, then those
    /// of its movie folder. Empty for an unknown file.
    pub fn sidecar_subtitles(
        &self,
        source_id: i64,
        rel_path: String,
    ) -> Result<Vec<CoreSidecarSubtitle>> {
        Ok(self
            .catalog
            .sidecar_subtitles(source_id, &rel_path)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// The files that play the file `rel_path` of source `source_id` (as
    /// in `CoreItem` and `CoreVersion`) as one movie (LIB-020): every part
    /// of a split file (`cd1`, `cd2`) or of a DVD title set (VOBs) in
    /// order, else the file alone. Empty for an unknown file. A Blu-ray
    /// or DVD folder or image plays the first angle of its main title
    /// (PLAY-017); files inside an image go through the stream proxy.
    pub fn play_parts(&self, source_id: i64, rel_path: String) -> Result<Vec<CorePlayPart>> {
        if let Some(parts) = crate::api::disc::main_parts(self, source_id, &rel_path) {
            return Ok(parts);
        }
        Ok(self
            .catalog
            .play_parts(source_id, &rel_path)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    // -----------------------------------------------------------------------
    // versions, favorites, collections, playlists (LIB-010)

    /// Versions of a movie or episode, best resolution first; the one the
    /// item plays has `is_default`.
    pub fn versions(&self, item_id: String) -> Result<Vec<CoreVersion>> {
        Ok(self
            .catalog
            .versions(item_ref(&item_id)?)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Makes a version (`CoreVersion::file_id`) the default of a movie, or
    /// goes back to its first file (`None`).
    pub fn set_default_version(&self, item_id: String, file_id: Option<i64>) -> Result<()> {
        Ok(self
            .catalog
            .set_default_version(item_ref(&item_id)?, file_id)?)
    }

    /// Favorite items, newest first; `pinned_only`: those on Home.
    pub fn favorites(&self, pinned_only: bool) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.favorites(pinned_only)?))
    }

    pub fn is_favorite(&self, item_id: String) -> Result<bool> {
        let Ok(id) = item_id.parse::<c::ItemRef>() else {
            return Ok(false);
        };
        Ok(self.catalog.is_favorite(id)?)
    }

    /// Adds an item to the favorites or removes it; whether anything
    /// changed.
    pub fn set_favorite(&self, item_id: String, favorite: bool) -> Result<bool> {
        let changed = self.catalog.set_favorite(item_ref(&item_id)?, favorite)?;
        if changed {
            self.flush_sync();
        }
        Ok(changed)
    }

    /// Shows a favorite in the Favorites row of Home or hides it there.
    pub fn set_favorite_pinned(&self, item_id: String, pinned: bool) -> Result<bool> {
        Ok(self
            .catalog
            .set_favorite_pinned(item_ref(&item_id)?, pinned)?)
    }

    /// The user's collections and the TMDB ones, by name.
    pub fn collections(&self) -> Result<Vec<CoreCollection>> {
        Ok(self
            .catalog
            .collections()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Collections that hold an item.
    pub fn item_collections(&self, item_id: String) -> Result<Vec<CoreCollection>> {
        Ok(self
            .catalog
            .item_collections(item_ref(&item_id)?)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn collection_items(&self, id: i64) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.collection_items(id)?))
    }

    pub fn create_collection(&self, name: String) -> Result<CoreCollection> {
        Ok(self.catalog.create_collection(&name)?.into())
    }

    pub fn rename_collection(&self, id: i64, name: String) -> Result<()> {
        Ok(self.catalog.rename_collection(id, &name)?)
    }

    pub fn delete_collection(&self, id: i64) -> Result<()> {
        Ok(self.catalog.delete_collection(id)?)
    }

    pub fn add_to_collection(&self, id: i64, item_id: String) -> Result<bool> {
        Ok(self.catalog.add_to_collection(id, item_ref(&item_id)?)?)
    }

    pub fn remove_from_collection(&self, id: i64, item_id: String) -> Result<bool> {
        Ok(self
            .catalog
            .remove_from_collection(id, item_ref(&item_id)?)?)
    }

    /// Video playlists, most recently changed first.
    pub fn playlists(&self) -> Result<Vec<CorePlaylist>> {
        Ok(self
            .catalog
            .playlists()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn create_playlist(&self, name: String) -> Result<CorePlaylist> {
        Ok(self.catalog.create_playlist(&name)?.into())
    }

    pub fn rename_playlist(&self, id: i64, name: String) -> Result<()> {
        Ok(self.catalog.rename_playlist(id, &name)?)
    }

    pub fn delete_playlist(&self, id: i64) -> Result<()> {
        Ok(self.catalog.delete_playlist(id)?)
    }

    /// Items of a playlist in order (missing files left out).
    pub fn playlist_items(&self, id: i64) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.playlist_items(id)?))
    }

    /// Appends a movie, an episode or every episode of a show; returns how
    /// many entries were added (items already there are skipped).
    pub fn add_to_playlist(&self, id: i64, item_id: String) -> Result<u32> {
        Ok(count(
            self.catalog.add_to_playlist(id, item_ref(&item_id)?)?,
        ))
    }

    pub fn remove_from_playlist(&self, id: i64, item_id: String) -> Result<u32> {
        Ok(count(
            self.catalog.remove_from_playlist(id, item_ref(&item_id)?)?,
        ))
    }

    /// Brings back a playlist of videos or music deleted in this run, whole.
    /// Returns its id; null if it is not kept any more.
    pub fn restore_playlist(&self, id: i64) -> Result<Option<i64>> {
        Ok(self.catalog.restore_playlist(id)?)
    }

    /// Orders the playlist as `item_ids`; others follow.
    pub fn reorder_playlist(&self, id: i64, item_ids: Vec<String>) -> Result<()> {
        let refs: Vec<c::ItemRef> = item_ids
            .iter()
            .filter_map(|i| i.parse::<c::ItemRef>().ok())
            .collect();
        Ok(self.catalog.reorder_playlist(id, &refs)?)
    }

    // -- categories, tags, ratings (LIB-022) -----------------------------------

    /// Categories of the active profile in the user's order, with the
    /// number of items it may see.
    pub fn categories(&self) -> Result<Vec<CoreCategory>> {
        Ok(self
            .catalog
            .labels()
            .categories()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Creates an empty category; a name in use (any case) is an error.
    pub fn create_category(&self, name: String) -> Result<CoreCategory> {
        let c = self.catalog.labels().create_category(&name)?;
        self.flush_sync();
        Ok(c.into())
    }

    pub fn rename_category(&self, id: i64, name: String) -> Result<()> {
        self.catalog.labels().rename_category(id, &name)?;
        self.flush_sync();
        Ok(())
    }

    /// Deletes a category; its items stay in the library.
    pub fn delete_category(&self, id: i64) -> Result<()> {
        self.catalog.labels().delete_category(id)?;
        self.flush_sync();
        Ok(())
    }

    /// Visible items of a category, most recently added first.
    pub fn category_items(&self, id: i64) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.labels().category_items(id)?))
    }

    /// Categories that hold an item (or a `file:` key, as for every
    /// label call).
    pub fn item_categories(&self, item_id: String) -> Result<Vec<CoreCategory>> {
        Ok(self
            .catalog
            .labels()
            .item_categories(label_target(&item_id)?)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Puts an item into a category or takes it out; whether anything
    /// changed.
    pub fn set_in_category(&self, id: i64, item_id: String, on: bool) -> Result<bool> {
        let changed = self
            .catalog
            .labels()
            .set_in_category(id, label_target(&item_id)?, on)?;
        if changed {
            self.flush_sync();
        }
        Ok(changed)
    }

    /// Tags of the items the active profile may see, by name.
    pub fn tags(&self) -> Result<Vec<CoreTag>> {
        Ok(self
            .catalog
            .labels()
            .tags()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Autocomplete: tags that start with `prefix`, then those that contain
    /// it (case-insensitive), at most `limit`.
    pub fn suggest_tags(&self, prefix: String, limit: u32) -> Result<Vec<CoreTag>> {
        Ok(self
            .catalog
            .labels()
            .suggest_tags(&prefix, usize::try_from(limit).unwrap_or(usize::MAX))?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Tags of an item, by name.
    pub fn item_tags(&self, item_id: String) -> Result<Vec<String>> {
        Ok(self.catalog.labels().item_tags(label_target(&item_id)?)?)
    }

    /// Makes `tags` the tags of an item; whether anything changed.
    pub fn set_item_tags(&self, item_id: String, tags: Vec<String>) -> Result<bool> {
        let changed = self
            .catalog
            .labels()
            .set_tags(label_target(&item_id)?, &tags)?;
        if changed {
            self.flush_sync();
        }
        Ok(changed)
    }

    /// Visible items with a tag, most recently tagged first.
    pub fn tag_items(&self, tag: String) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.labels().tag_items(&tag)?))
    }

    /// Stars (1–5) the active profile gave an item.
    pub fn item_rating(&self, item_id: String) -> Result<Option<u8>> {
        Ok(self.catalog.labels().rating(label_target(&item_id)?)?)
    }

    /// Rates an item 1–5 stars or clears its rating (`None`); whether it
    /// changed.
    pub fn set_item_rating(&self, item_id: String, stars: Option<u8>) -> Result<bool> {
        let changed = self
            .catalog
            .labels()
            .set_rating(label_target(&item_id)?, stars)?;
        if changed {
            self.flush_sync();
        }
        Ok(changed)
    }

    /// Visible items rated at least `min_stars`, best first.
    pub fn rated_items(&self, min_stars: u8) -> Result<Vec<CoreRatedItem>> {
        Ok(self
            .catalog
            .labels()
            .rated_items(min_stars)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    // -- music (MUS-004) -------------------------------------------------------

    /// Music tracks with album, credits, format and play counts, by artist,
    /// album, disc and track number.
    pub fn music_tracks(&self) -> Result<Vec<CoreMusicTrack>> {
        Ok(self
            .catalog
            .music_tracks()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Fetches MusicBrainz metadata and Cover Art Archive covers of albums
    /// and album artists that need them (META-021). Slow on purpose (one
    /// MusicBrainz request per second): run it in the background after
    /// [`scan`](Self::scan) and [`fetch_metadata`](Self::fetch_metadata);
    /// [`cancel_music_metadata`](Self::cancel_music_metadata) stops it and
    /// the next run continues. `cache_dir` is the provider cache directory
    /// of [`CoreMetadataSettings`]. The stream ends with a `done` update.
    pub fn fetch_music_metadata(
        &self,
        cache_dir: String,
        sink: StreamSink<CoreMusicMetadataUpdate>,
    ) {
        let token = c::CancelToken::new();
        *self.music_cancel.lock().unwrap_or_else(|e| e.into_inner()) = Some(token.clone());
        let mut last = CoreMusicMetadataUpdate {
            done: true,
            ..Default::default()
        };
        let cache_dir = PathBuf::from(&cache_dir);
        let cache = std::fs::create_dir_all(&cache_dir)
            .map_err(|e| e.to_string())
            .and_then(|()| {
                c::pa_metadata::cache::SqliteCache::open(&cache_dir.join("provider-cache.sqlite"))
                    .map_err(|e| e.to_string())
            });
        let cache = match cache {
            Ok(cache) => cache,
            Err(e) => {
                last.error = Some(format!("provider cache: {e}"));
                let _ = sink.add(last);
                return;
            }
        };
        let cache = self.catalog.shared_answers(Arc::new(cache));
        let providers = c::MusicProviders::live(cache.clone());
        let result = self.catalog.fetch_music_metadata(
            &providers,
            &c::MusicMetadataOptions::default(),
            &token,
            &mut |done, total| {
                let _ = sink.add(CoreMusicMetadataUpdate {
                    processed: count(done),
                    total: count(total),
                    ..Default::default()
                });
            },
        );
        match result {
            Ok(r) => last = r.into(),
            Err(e) => last.error = Some(e.to_string()),
        }
        // Audiobooks (MUS-019): covers and descriptions from Open Library,
        // after the music, in the same run.
        if !token.is_cancelled() {
            let base = last.clone();
            let books = self.catalog.fetch_book_metadata(
                &c::BookProviders::live(cache),
                &c::BookMetadataOptions::default(),
                &token,
                &mut |done, total| {
                    let _ = sink.add(CoreMusicMetadataUpdate {
                        processed: base.processed + count(done),
                        total: base.total + count(total),
                        done: false,
                        books: count(total),
                        ..base.clone()
                    });
                },
            );
            match books {
                Ok(r) => {
                    last.books = count(r.books);
                    last.books_matched = count(r.matched);
                    last.processed += count(r.matched + r.review + r.not_found + r.failed);
                    last.total += count(r.books);
                    if last.error.is_none() {
                        last.error = r.error;
                    }
                }
                Err(e) => last.error = last.error.or(Some(e.to_string())),
            }
        }
        let _ = sink.add(last);
    }

    /// Stops a running [`fetch_music_metadata`](Self::fetch_music_metadata).
    pub fn cancel_music_metadata(&self) {
        if let Some(t) = self
            .music_cancel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
        {
            t.cancel();
        }
    }

    /// Makes the next music metadata run ask MusicBrainz again for every
    /// album and artist, and Open Library for every audiobook.
    pub fn reset_music_metadata(&self) -> Result<()> {
        self.catalog.reset_music_metadata()?;
        Ok(self.catalog.reset_book_metadata()?)
    }

    /// MusicBrainz data of the matched album artists.
    pub fn music_artist_infos(&self) -> Result<Vec<CoreMusicArtistInfo>> {
        Ok(self
            .catalog
            .music_artist_infos()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Counts a play of a track (it started in the player); returns the new
    /// count, 0 if the track is not hashed yet.
    pub fn record_track_play(&self, item_id: String) -> Result<i64> {
        Ok(self.catalog.record_track_play(item_ref(&item_id)?)?)
    }

    /// Audio playlists, most recently changed first.
    pub fn music_playlists(&self) -> Result<Vec<CorePlaylist>> {
        Ok(self
            .catalog
            .music_playlists()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn create_music_playlist(&self, name: String) -> Result<CorePlaylist> {
        Ok(self.catalog.create_music_playlist(&name)?.into())
    }

    pub fn rename_music_playlist(&self, id: i64, name: String) -> Result<()> {
        Ok(self.catalog.rename_music_playlist(id, &name)?)
    }

    pub fn delete_music_playlist(&self, id: i64) -> Result<()> {
        Ok(self.catalog.delete_music_playlist(id)?)
    }

    /// Tracks of an audio playlist in order (missing files left out).
    pub fn music_playlist_items(&self, id: i64) -> Result<Vec<CoreItem>> {
        Ok(items(self.catalog.music_playlist_items(id)?))
    }

    /// `false` if the track already was in the playlist.
    pub fn add_to_music_playlist(&self, id: i64, item_id: String) -> Result<bool> {
        Ok(self
            .catalog
            .add_to_music_playlist(id, item_ref(&item_id)?)?)
    }

    /// Adds many tracks at once, in order; returns how many went in.
    pub fn add_all_to_music_playlist(&self, id: i64, item_ids: Vec<String>) -> Result<u32> {
        let refs: Vec<c::ItemRef> = item_ids.iter().filter_map(|i| i.parse().ok()).collect();
        let added = self.catalog.add_all_to_music_playlist(id, &refs)?;
        Ok(u32::try_from(added).unwrap_or(u32::MAX))
    }

    /// Orders the playlist as `item_ids`; others follow.
    pub fn reorder_music_playlist(&self, id: i64, item_ids: Vec<String>) -> Result<()> {
        let refs: Vec<c::ItemRef> = item_ids.iter().filter_map(|i| i.parse().ok()).collect();
        Ok(self.catalog.reorder_music_playlist(id, &refs)?)
    }

    pub fn remove_from_music_playlist(&self, id: i64, item_id: String) -> Result<bool> {
        Ok(self
            .catalog
            .remove_from_music_playlist(id, item_ref(&item_id)?)?)
    }

    // -- profiles and parental control (LIB-012) ---------------------------------

    /// Every profile by position.
    pub fn profiles(&self) -> Result<Vec<CoreProfile>> {
        Ok(self
            .catalog
            .profiles()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// The active profile: every other call of this library runs for it.
    pub fn active_profile(&self) -> Result<CoreProfile> {
        Ok(self.catalog.active_profile()?.into())
    }

    /// Makes profile `id` active (remembered for the next start). A profile
    /// with a PIN needs it; leaving a supervised profile needs the parent
    /// token (unless `id` is a parent profile). `None` is returned when the
    /// switch is refused: a wrong or missing PIN, the wrong-PIN backoff
    /// ([`Self::pin_attempts`]) or a missing parent token. The parent token
    /// ends.
    pub fn switch_profile(
        &self,
        id: i64,
        pin: Option<String>,
        parent_token: Option<String>,
    ) -> Result<Option<CoreProfile>> {
        match self
            .catalog
            .switch_profile(id, pin.as_deref(), parent_token.as_deref())
        {
            Ok(p) => Ok(Some(p.into())),
            Err(c::Error::Denied(_)) => Ok(None),
            Err(e) => Err(e.into()),
        }
    }

    /// Checks a parent PIN (of any profile without restrictions); a right
    /// one returns a parent token for the management calls. Counted by the
    /// wrong-PIN backoff.
    pub fn verify_parent_pin(&self, pin: String) -> Result<CorePinVerdict> {
        Ok(self.catalog.verify_parent_pin(&pin)?.into())
    }

    /// Checks the PIN of profile `id` (with `or_parent`, a parent PIN is
    /// right too). A profile without a PIN takes any. A parent PIN returns
    /// a parent token. Counted by the wrong-PIN backoff.
    pub fn verify_profile_pin(
        &self,
        id: i64,
        pin: String,
        or_parent: bool,
    ) -> Result<CorePinVerdict> {
        Ok(self.catalog.verify_profile_pin(id, &pin, or_parent)?.into())
    }

    /// The wrong-PIN backoff now (shared by every PIN check, kept across
    /// restarts).
    pub fn pin_attempts(&self) -> Result<CorePinAttempts> {
        Ok(self.catalog.pin_attempts()?.into())
    }

    /// Ends the parent token at once (the app locked its settings again).
    pub fn end_parent_session(&self) {
        self.catalog.end_parent_session();
    }

    /// Creates a profile. While a supervised profile is active, the
    /// management calls need the parent token ("denied" otherwise).
    pub fn create_profile(
        &self,
        settings: CoreProfileSettings,
        parent_token: Option<String>,
    ) -> Result<CoreProfile> {
        Ok(self
            .catalog
            .create_profile(&settings.into(), parent_token.as_deref())?
            .into())
    }

    /// Replaces the settings of a profile; the active one applies them at
    /// once.
    pub fn update_profile(
        &self,
        id: i64,
        settings: CoreProfileSettings,
        parent_token: Option<String>,
    ) -> Result<CoreProfile> {
        Ok(self
            .catalog
            .update_profile(id, &settings.into(), parent_token.as_deref())?
            .into())
    }

    /// Deletes a profile with its progress and lists; the last one stays.
    pub fn delete_profile(&self, id: i64, parent_token: Option<String>) -> Result<()> {
        Ok(self.catalog.delete_profile(id, parent_token.as_deref())?)
    }

    pub fn reorder_profiles(&self, ids: Vec<i64>, parent_token: Option<String>) -> Result<()> {
        Ok(self
            .catalog
            .reorder_profiles(&ids, parent_token.as_deref())?)
    }

    /// Sets (4–8 digits) or removes (`None`) the PIN of a profile. It is
    /// stored as an Argon2id hash.
    pub fn set_profile_pin(
        &self,
        id: i64,
        pin: Option<String>,
        parent_token: Option<String>,
    ) -> Result<()> {
        Ok(self
            .catalog
            .set_profile_pin(id, pin.as_deref(), parent_token.as_deref())?)
    }

    /// The folder white list of a profile.
    pub fn profile_folders(&self, id: i64) -> Result<Vec<CoreFolderAccess>> {
        Ok(self
            .catalog
            .profile_folders(id)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Replaces the folder white list of a profile (used while its
    /// `restrict_folders` is on).
    pub fn set_profile_folders(
        &self,
        id: i64,
        folders: Vec<CoreFolderAccess>,
        parent_token: Option<String>,
    ) -> Result<()> {
        let folders: Vec<c::FolderAccess> = folders.into_iter().map(Into::into).collect();
        Ok(self
            .catalog
            .set_profile_folders(id, &folders, parent_token.as_deref())?)
    }

    /// Content ratings of a movie or show, the parent's own first.
    pub fn certifications(&self, item_id: String) -> Result<Vec<CoreCertification>> {
        Ok(self
            .catalog
            .certifications(item_ref(&item_id)?)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Sets the parent's own rating of a movie or show as a minimum age, or
    /// removes it.
    pub fn set_user_certification(
        &self,
        item_id: String,
        min_age: Option<u8>,
        parent_token: Option<String>,
    ) -> Result<()> {
        Ok(self.catalog.set_user_certification(
            item_ref(&item_id)?,
            min_age,
            parent_token.as_deref(),
        )?)
    }

    /// Imports a `pa_library` v0 database (read-only; renaming it is the
    /// caller's job). Safe to repeat.
    pub fn import_v0(&self, path: String) -> Result<CoreImportReport> {
        Ok(self.catalog.import_v0(Path::new(&path))?.into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn metadata_settings() -> CoreMetadataSettings {
        CoreMetadataSettings {
            tmdb_api_key: None,
            tvdb_api_key: None,
            tvdb_pin: None,
            fanart_api_key: None,
            language: "ru-RU".into(),
            cache_dir: String::new(),
            anime_db_bundled: None,
            anime_data_updates: false,
            title_translation: false,
            title_models_download: false,
            retry_failed: false,
            anime_frame_search: false,
            anidb_username: None,
            anidb_password: None,
            ai_mode: "off".into(),
            ai_endpoint: None,
            ai_model: None,
            ai_api_key: None,
            ai_share_names: false,
        }
    }

    /// META-020: the fallback exists only with a model turned on and the
    /// consent to send names; the key is never in the debug output.
    #[test]
    fn ai_fallback_only_with_a_model_and_consent() {
        let mut s = metadata_settings();
        assert!(ai_fallback(&s).is_none());
        s.ai_mode = "local".into();
        s.ai_endpoint = Some("http://localhost:11434/v1".into());
        s.ai_model = Some(" qwen ".into());
        assert!(ai_settings(&s).is_on());
        assert!(ai_fallback(&s).is_none(), "no consent to send names");
        s.ai_share_names = true;
        assert!(ai_fallback(&s).is_some_and(|ai| ai.is_on()));
        s.ai_model = Some("  ".into());
        assert!(!ai_settings(&s).is_on(), "no model: off");
        s.ai_model = Some("m".into());
        s.ai_mode = "service".into();
        assert!(ai_fallback(&s).is_none(), "our service is not offered");
        s.ai_mode = "own_key".into();
        s.ai_endpoint = Some("https://api.invalid/v1".into());
        s.ai_api_key = Some("sk-test-not-a-real-key-0000".into()); // gitleaks:allow
        assert!(ai_fallback(&s).is_some_and(|ai| ai.is_on()));
        assert!(!format!("{s:?}").contains("sk-test"));
        assert!(!format!("{:?}", ai_fallback(&s)).contains("sk-test"));
    }

    #[test]
    fn opens_and_lists_an_empty_library() {
        let dir = tempfile::tempdir().unwrap();
        let lib = CoreLibrary::open(dir.path().join("l.db").to_string_lossy().into()).unwrap();
        assert!(lib.sources().unwrap().is_empty());
        assert!(lib.movies().unwrap().is_empty());
        assert!(lib.item("m1".into()).unwrap().is_none());
        assert!(lib.item("nonsense".into()).unwrap().is_none());
        let err = lib.episodes("m1".into()).unwrap_err();
        assert!(err.message.contains("not a show"), "{err:?}");
        let media = if cfg!(windows) {
            r"C:\srv\media"
        } else {
            "/srv/media"
        };
        let src = lib
            .add_source(None, "local".into(), "M".into(), media.into(), None)
            .unwrap();
        assert_eq!(src.local_root.as_deref(), Some(media));
        assert!(
            lib.add_source(None, "local".into(), "M".into(), "rel".into(), None)
                .is_err()
        );
    }

    #[test]
    fn streams_files_of_a_source_through_the_proxy() {
        use std::io::{Read, Write};

        let dir = tempfile::tempdir().unwrap();
        let media = dir.path().join("media");
        std::fs::create_dir_all(media.join("Dune (2021)")).unwrap();
        std::fs::write(media.join("Dune (2021)/Dune.mkv"), b"0123456789").unwrap();
        let lib = CoreLibrary::open(dir.path().join("l.db").to_string_lossy().into()).unwrap();
        let src = lib
            .add_source(
                None,
                "local".into(),
                "M".into(),
                media.to_string_lossy().into(),
                None,
            )
            .unwrap();
        let base = lib.stream_base_url().unwrap();
        assert_eq!(lib.stream_base_url().unwrap(), base);
        let rest = base.strip_prefix("http://").unwrap();
        let (addr, token) = rest.split_once('/').unwrap();
        let mut s = std::net::TcpStream::connect(addr).unwrap();
        write!(
            s,
            "GET /{token}/{}/Dune%20%282021%29/Dune.mkv HTTP/1.1\r\nRange: bytes=3-5\r\nConnection: close\r\n\r\n",
            src.id
        )
        .unwrap();
        let mut reply = String::new();
        s.read_to_string(&mut reply).unwrap();
        assert!(reply.starts_with("HTTP/1.1 206"), "{reply}");
        assert!(reply.ends_with("\r\n\r\n345"), "{reply}");
    }

    /// TWI-014 checks on a real VOD: the positions libmpv reached through
    /// the loopback proxy go through the app's progress path
    /// (`CoreLibrary.save_progress` with `twitch:vod:<id>`, as
    /// `TwitchVodProgress` calls it) and come back in the Twitch part of
    /// Continue watching. Values from the environment
    /// (`docs/dev/twitch-live-checks.md`); no network.
    #[test]
    #[ignore = "manual: PA_TWITCH_LIVE_TEST=1 and positions from a real run"]
    fn real_vod_progress_through_save_progress() {
        if std::env::var("PA_TWITCH_LIVE_TEST").as_deref() != Ok("1") {
            return;
        }
        let var = |n: &str| std::env::var(n).unwrap_or_else(|_| panic!("{n} is not set"));
        let id = format!("twitch:vod:{}", var("PA_TWITCH_VOD_ID"));
        let duration: i64 = var("PA_TWITCH_DURATION_MS").parse().unwrap();
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("l.db").to_string_lossy().into_owned();
        let lib = CoreLibrary::open(db.clone()).unwrap();
        let twitch = crate::api::twitch::CoreTwitch::open(db, None, None).unwrap();
        let now = 1_800_000_000_000;
        for (i, pos) in var("PA_TWITCH_POSITIONS_MS").split(',').enumerate() {
            let pos: i64 = pos.trim().parse().unwrap();
            let at = now + i as i64 * 1000;
            assert!(
                lib.save_progress(id.clone(), pos, duration, at, false)
                    .unwrap()
            );
            let rows = twitch.continue_vods(10).unwrap();
            let shown: Vec<_> = rows
                .iter()
                .map(|r| (r.position_ms, r.duration_ms))
                .collect();
            eprintln!("saved {pos} ms -> continue_vods {shown:?}");
            // Continue shows 2 %..95 % (pa_model::IN_PROGRESS_MIN/MAX).
            let share = pos as f64 / duration as f64;
            if (0.02..0.95).contains(&share) {
                assert_eq!(rows.len(), 1);
                assert_eq!(rows[0].position_ms, pos);
                assert_eq!(rows[0].duration_ms, duration);
            } else {
                assert!(rows.is_empty(), "{share:.3} of the VOD is not in Continue");
            }
        }
        // ENDED: marked watched, gone from Continue.
        assert!(
            lib.save_progress(id, duration, duration, now + 60_000, true)
                .unwrap()
        );
        assert!(twitch.continue_vods(10).unwrap().is_empty());
    }
}
