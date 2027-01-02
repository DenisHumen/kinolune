// SPDX-License-Identifier: MPL-2.0
//! Libraries on the server (SRV-005): scans, the change watcher, the
//! metadata worker and the administration API of library folders.
//!
//! The server runs the same core crates as the app on its own library
//! database: [`pa_catalog::Catalog::scan`] (pa-scanner + local recognition
//! by pa-recognition), [`pa_catalog::watch::LibraryWatcher`] (LIB-005) and
//! [`pa_catalog::Catalog::fetch_metadata_with`] (providers with their rate
//! limits and response cache, the same automatic matching as the app:
//! a correct suggestion is applied without asking, BUG-009).
//!
//! - **Start.** The `[[libraries]]` of the config become sources, then one
//!   incremental scan of every library runs in the background: unchanged
//!   files (size and mtime) are not read again, so a restart does not redo
//!   the work. After it the watcher follows the folders (inotify, FSEvents,
//!   ReadDirectoryChangesW) and rescans only the folders that changed.
//! - **Scans** run one at a time on their own thread
//!   ([`Libraries::request_scan`]) and hold an
//!   [`ActivityKind::Scan`](crate::activity::ActivityKind::Scan) guard, so
//!   the OS does not reboot under them (SRV-019).
//! - **Metadata worker.** After each scan or change, and every
//!   `[metadata] refresh_hours`, works without metadata (or stale, or
//!   failed) are matched with the providers; then missing ed2k hashes of
//!   local files are computed in the background (AniDB).
//! - **Administration** (`/api/v1/libraries`, `/api/v1/folders`, only an
//!   administrator): create, rename, move and remove libraries, rescan,
//!   read the scan state, and browse the folders under the allowed
//!   **roots** (`[folders] roots`). A requested path is canonicalized
//!   (`..` and symbolic links resolved) and must stay inside a root; links
//!   that lead out of the roots are not listed. Folders of the system,
//!   hidden ones and the server's own data are left out too and refused as
//!   a library; a folder the server has no rights to read is listed as
//!   `closed` with the command that opens it ([`crate::places`], SRV-028).
//!   Libraries of the config file are read-only through the API.
//! - **Progress** goes to [`Libraries::status`] and as [`LibraryEvent`]s
//!   to [`Libraries::subscribe`]: the seam for the jobs and WebSocket
//!   events of SRV-011 (`scan.progress`, `library.updated`, …).

use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, Path as UrlPath, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Json, Response};
use pa_catalog::watch::{LibraryWatcher, WatchOptions};
use pa_catalog::{
    CancelToken, Catalog, ContentType, Ed2kOptions, Lock, LockKind, MetadataOptions,
    MetadataProviders, MetadataStage, ScanPhase, ScanStep,
};
use pa_library::rusqlite::params;
use serde::{Deserialize, Serialize};
use tokio::sync::broadcast;
use utoipa::{IntoParams, ToSchema};

use crate::Library;
use crate::activity::{Activity, ActivityKind};
use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::config::{LibraryConfig, MetadataConfig};
use crate::http::PeerAddr;
use crate::media::Media;
use crate::places;

/// Name of the server's own personal library, see [`set_content`].
const PERSONAL_LIBRARY: &str = "Server";

/// Sets what a library holds. The catalog keeps personal videos in a
/// personal library of a profile (UI-025); on the server that is one
/// without a lock, made when first needed. Blocking.
fn set_content(
    catalog: &Catalog,
    source_id: i64,
    content: ContentType,
) -> Result<(), pa_catalog::Error> {
    let holder = if content == ContentType::Personal {
        let own = catalog
            .personal_libraries()?
            .into_iter()
            .find(|l| l.lock == LockKind::None);
        Some(match own {
            Some(l) => l.id,
            None => {
                catalog
                    .create_personal_library(PERSONAL_LIBRARY, &Lock::None)?
                    .id
            }
        })
    } else {
        None
    };
    catalog.set_source_content(source_id, content, holder)
}

/// Name of the library [`Libraries::add_recordings`] makes.
#[cfg(feature = "twitch")]
const RECORDINGS_LIBRARY: &str = "Twitch";
/// Folders offered first in the folder picker when `[folders] roots` is
/// empty, if they exist (the Docker image mounts media under `/media`), plus
/// the home folder. They are shortcuts: without `[folders] roots` the
/// administrator may pick any folder the server can read (BUG-080) but
/// those of the system and hidden ones (SRV-028).
pub const DEFAULT_ROOTS: &[&str] = &[
    "/media",
    "/run/media",
    "/mnt",
    "/srv",
    "/data",
    "/home",
    "/Volumes",
];
/// Folders of a home folder where films and music usually are, offered
/// first when there is something in them.
const USUAL_AT_HOME: &[&str] = &[
    "Videos",
    "Movies",
    "Music",
    "Видео",
    "Музыка",
    "Відео",
    "Музика",
];
/// Most folders in one listing.
pub const MAX_DIRS: usize = 2000;
/// Directory of the provider response cache and anime data in the cache.
const METADATA_CACHE_DIR: &str = "metadata";
/// Quiet time before a metadata run after a scan or a change.
const METADATA_DEBOUNCE: Duration = Duration::from_secs(2);
/// Capacity of the event channel: slow listeners lose old progress.
const EVENTS: usize = 256;

// --- events and status -------------------------------------------------------

/// What a library scan does right now.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum ScanStage {
    /// Opening the folder.
    Connecting,
    /// Listing folders.
    Listing,
    /// Reading headers, tags and fingerprints of new files.
    Analyzing,
    /// Local recognition of new videos.
    Recognizing,
    /// Orphans and the search index.
    Finishing,
}

impl ScanStage {
    fn of(phase: ScanPhase, step: ScanStep) -> Self {
        match (phase, step) {
            (ScanPhase::Connecting, _) | (_, ScanStep::Connecting) => Self::Connecting,
            (_, ScanStep::Listing) => Self::Listing,
            (_, ScanStep::Recognizing) => Self::Recognizing,
            (_, ScanStep::Finishing | ScanStep::Done) | (ScanPhase::Done, _) => Self::Finishing,
            _ => Self::Analyzing,
        }
    }
}

/// A running scan.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct ScanProgress {
    /// The library being scanned.
    pub library_id: Option<i64>,
    /// Step of the scan.
    pub stage: ScanStage,
    /// Media files seen so far.
    pub files_found: u64,
    /// Done in the current step.
    pub processed: u64,
    /// Total of the current step, if known.
    pub total: Option<u64>,
}

/// A running metadata run.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct MetadataProgress {
    /// `titles` (TMDB, local anime database) or `anime` (AniList,
    /// Shikimori).
    pub stage: String,
    /// Works decided.
    pub done: u64,
    /// Works of the run.
    pub total: u64,
}

/// Outcome of the last metadata run.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, ToSchema)]
pub struct MetadataSummary {
    /// When it ended (ms since the epoch).
    pub finished_at_ms: i64,
    /// Works that needed metadata.
    pub works: u64,
    /// Matched with a provider.
    pub matched: u64,
    /// No provider knew them.
    pub not_found: u64,
    /// Failed (network); retried later.
    pub failed: u64,
    /// Why the run stopped, if it did.
    pub error: Option<String>,
}

/// An event of the libraries: the seam for the WebSocket events of SRV-011.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
#[serde(tag = "type")]
pub enum LibraryEvent {
    /// A scan made progress.
    #[serde(rename = "scan.progress")]
    ScanProgress(ScanProgress),
    /// A scan or a watcher rescan ended.
    #[serde(rename = "scan.done")]
    ScanDone {
        /// The library (`None`: every library).
        library_id: Option<i64>,
        /// Files new, changed or gone (watcher rescans; `None` after a
        /// full scan, which does not count them).
        changes: Option<u64>,
        /// The error of the scan, if it failed.
        error: Option<String>,
    },
    /// A metadata run made progress.
    #[serde(rename = "metadata.progress")]
    MetadataProgress(MetadataProgress),
    /// A metadata run ended.
    #[serde(rename = "metadata.done")]
    MetadataDone(MetadataSummary),
    /// Libraries were added, changed or removed.
    #[serde(rename = "library.updated")]
    LibrariesChanged,
}

#[derive(Debug, Default)]
struct RunState {
    scan: Option<ScanProgress>,
    queued: usize,
    metadata: Option<MetadataProgress>,
    last_metadata: Option<MetadataSummary>,
}

// --- the manager ---------------------------------------------------------------

/// Libraries on the server: scans, watcher, metadata worker (see the
/// [module docs](self)). Cheap to clone.
#[derive(Clone)]
pub struct Libraries {
    inner: Arc<Inner>,
}

struct Inner {
    catalog: Arc<Catalog>,
    library: Library,
    activity: Activity,
    roots: Vec<PathBuf>,
    /// What `GET /api/v1/folders/roots` offers first, where it exists.
    shortcuts: Vec<PathBuf>,
    /// `[folders] roots` as they were written.
    written: Vec<PathBuf>,
    /// The folders were named by the owner (`[folders] roots`, `--media`):
    /// inside them only hidden folders are refused.
    named: bool,
    /// `/` is shown as the list of `roots` ([`FoldersConfig::whole`]).
    ///
    /// [`FoldersConfig::whole`]: crate::config::FoldersConfig::whole
    whole: bool,
    /// With the whole computer: folders of `[folders] roots` that would be
    /// refused by their place (`/var/films`, `/mnt/.films`), so somebody
    /// named them (canonical).
    beside: Vec<PathBuf>,
    /// The server's own folders (canonical): no library may be in them.
    own: Vec<PathBuf>,
    /// The folders given to the container the server runs in.
    mounts: Vec<places::Mount>,
    container: bool,
    closed: places::Closed,
    chosen: crate::media::Roots,
    /// [`Libraries::keeps_files`].
    keep_files: bool,
    /// [`FoldersConfig::moved`](crate::config::FoldersConfig::moved).
    moved: Option<(PathBuf, PathBuf)>,
    config_paths: Vec<PathBuf>,
    metadata: MetadataConfig,
    /// The language of descriptions (BUG-771).
    language: crate::language::Language,
    /// AniDB by ed2k with the owner's account (SRV-024).
    anidb: crate::anidb::AnidbControl,
    cache_dir: PathBuf,
    cancel: CancelToken,
    events: broadcast::Sender<LibraryEvent>,
    state: Mutex<RunState>,
    /// Pending scans: `None` in the set means every library.
    pending: Mutex<BTreeSet<Option<i64>>>,
    /// A scan thread runs (or is about to). Changed only under `pending`'s
    /// lock, so a request either finds the thread still taking work or
    /// starts a new one (BUG-089: a library added while the last thread
    /// restarted the watcher was never scanned).
    scan_running: std::sync::atomic::AtomicBool,
    scanner: Mutex<Option<JoinHandle<()>>>,
    watcher: Mutex<Option<LibraryWatcher>>,
    /// Kicks the metadata worker.
    kick: Mutex<Option<mpsc::Sender<()>>>,
    worker: Mutex<Option<JoinHandle<()>>>,
    /// LIB-030: the last repair of the library database, for the admin
    /// page; kept until the server restarts.
    last_repair: Mutex<Option<RepairNotice>>,
    /// LIB-030: what the rest of the server does after a repair
    /// ([`Libraries::follow_repairs`]).
    follower: Mutex<Option<RepairFollower>>,
}

/// [`Libraries::follow_repairs`]: called with the report of a repair, or
/// with `None` to check that nothing of an earlier one is left undone.
pub type RepairFollower = Arc<dyn Fn(Option<&pa_catalog::RepairReport>) + Send + Sync>;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// When the core repaired the database: the time in the name of the
/// damaged file it kept (`<name>.corrupt-<unix ms>`), else now.
fn repaired_at_ms(report: &pa_catalog::RepairReport) -> i64 {
    report
        .kept
        .file_name()
        .and_then(|n| n.to_str())
        .and_then(|n| n.rsplit_once(".corrupt-"))
        .and_then(|(_, ms)| ms.parse().ok())
        .unwrap_or_else(now_ms)
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

impl Libraries {
    /// Prepares the libraries of `media`; nothing runs before
    /// [`start`](Self::start).
    ///
    /// BUG-080: with `[folders] roots` empty the administrator may pick any
    /// folder from the file system root ([`filesystem_roots`]); the picker
    /// starts at the shortcuts of [`default_roots`] and the file system
    /// root. With `[folders] roots` set, only those (and the folders of
    /// `[[libraries]]`) are reachable, as before.
    pub fn new(
        media: &Media,
        library: Library,
        activity: Activity,
        config: &crate::Config,
        cache_dir: &Path,
        anidb: crate::anidb::AnidbControl,
    ) -> Self {
        let config_paths = config.libraries.iter().map(|l| l.path.clone());
        let own: Vec<PathBuf> = [
            cache_dir.parent().map(Path::to_owned),
            Some(cache_dir.to_owned()),
            config
                .secrets
                .key_file
                .as_deref()
                .and_then(Path::parent)
                .map(Path::to_owned),
        ]
        .into_iter()
        .flatten()
        .filter_map(|p| std::fs::canonicalize(p).ok())
        .filter(|p| p.parent().is_some())
        .collect();
        // SRV-033: a container shows the folders it was given, not its own.
        let mounts = config
            .folders
            .container
            .then(|| places::mounted(&own))
            .flatten();
        let mut folders = config.folders.clone();
        let given = folders.roots.is_empty() && mounts.is_some();
        if given {
            folders.roots = mounts.iter().flatten().map(|m| m.at.clone()).collect();
            folders.whole = false;
        }
        let written = config.folders.roots.clone();
        for folder in not_there(&written) {
            tracing::warn!(
                folder = %folder.display(),
                "no such folder: it is named in {} or in [folders] roots{}",
                crate::config::ENV_ROOTS,
                if folders.container {
                    "; a container sees only the folders in its `volumes`"
                } else {
                    ""
                }
            );
        }
        let folders = &folders;
        let named = given || !folders.whole && !folders.roots.is_empty();
        // With `/` itself in reach there is nothing to put together.
        let whole = folders.whole
            && !folders.roots.is_empty()
            && !folders.roots.iter().any(|r| r.parent().is_none());
        let beside: Vec<PathBuf> = folders
            .roots
            .iter()
            .filter(|_| folders.whole)
            .filter_map(|r| std::fs::canonicalize(r).ok())
            .filter(|r| places::is_system(r) || places::is_hidden(Path::new("/"), r))
            .collect();
        let mut roots = folders.roots.clone();
        roots.extend(config_paths.clone());
        let roots = if folders.roots.is_empty() && !given {
            canonical_roots(&filesystem_roots())
        } else {
            canonical_roots(&roots)
        };
        let shortcuts = if named {
            roots.clone()
        } else {
            let mut first = Vec::new();
            if let Some(home) = &folders.home {
                first.push(home.clone());
                first.extend(USUAL_AT_HOME.iter().map(|n| home.join(n)));
            }
            let mut usual = default_roots();
            // The list of homes says nothing the own home does not.
            usual.retain(|p| folders.home.is_none() || p != Path::new("/home"));
            if whole {
                // Folders of the container itself are not the computer's.
                usual.retain(|p| roots.iter().any(|r| p.starts_with(r)));
                usual.extend(
                    roots
                        .iter()
                        .filter(|r| r.to_string_lossy().starts_with("/volume"))
                        .cloned(),
                );
            }
            first.extend(usual);
            first.extend(beside.iter().cloned());
            first.extend(config_paths);
            first.extend(filesystem_roots());
            first
        };
        let (events, _) = broadcast::channel(EVENTS);
        Self {
            inner: Arc::new(Inner {
                catalog: Arc::clone(media.catalog()),
                library,
                activity,
                roots,
                shortcuts,
                written,
                named,
                whole,
                beside,
                own,
                container: mounts.is_some(),
                mounts: mounts.unwrap_or_default(),
                closed: media.closed().clone(),
                chosen: media.chosen(),
                keep_files: folders.keep_files,
                moved: folders.moved.clone(),
                config_paths: config.libraries.iter().map(|l| l.path.clone()).collect(),
                metadata: config.metadata.clone(),
                language: crate::language::Language::open(
                    &config.metadata.language,
                    cache_dir.parent().unwrap_or(cache_dir),
                ),
                anidb,
                cache_dir: cache_dir.join(METADATA_CACHE_DIR),
                cancel: CancelToken::new(),
                events,
                state: Mutex::new(RunState::default()),
                pending: Mutex::new(BTreeSet::new()),
                scan_running: std::sync::atomic::AtomicBool::new(false),
                scanner: Mutex::new(None),
                watcher: Mutex::new(None),
                kick: Mutex::new(None),
                worker: Mutex::new(None),
                last_repair: Mutex::new(None),
                follower: Mutex::new(None),
            }),
        }
    }

    /// LIB-030: takes the catalog's report of a repair of the library
    /// database (on open or while open), keeps it for the admin page and
    /// queues a scan of every library: the rows of the damaged derived
    /// tables come back with a scan. Called at start, after each scan and
    /// by the status handler, so the rescan does not wait for the admin.
    ///
    /// Blocking: the follower ([`follow_repairs`](Self::follow_repairs))
    /// reopens the library connection and replays the sync journal.
    pub fn absorb_repair(&self) {
        if self.take_repair() {
            self.request_scan(None);
        }
    }

    /// LIB-030: `follower` runs after every repair of the library database,
    /// before the admin is told of it: the rest of the server follows the
    /// repaired file (its library connection, what the sync hub applied).
    /// Takes a repair made on open now, so it is followed before the server
    /// serves anyone. Blocking.
    pub fn follow_repairs(&self, follower: RepairFollower) {
        *lock(&self.inner.follower) = Some(Arc::clone(&follower));
        self.take_repair();
        follower(None);
    }

    /// Takes the catalog's report of a repair, has it followed and keeps
    /// the notice; `true` if there was one.
    fn take_repair(&self) -> bool {
        let Some(report) = self.inner.catalog.take_repair() else {
            return false;
        };
        let follower = lock(&self.inner.follower).clone();
        if let Some(follow) = follower {
            follow(Some(&report));
        }
        let notice = RepairNotice {
            repaired_at_ms: repaired_at_ms(&report),
            restored_from_ms: report.restored.as_ref().map(|r| r.made_at_ms),
            damaged_tables: report
                .tables
                .iter()
                .filter(|t| t.damaged)
                .map(|t| t.name.clone())
                .collect(),
            user_data_lost: report.user_data_lost,
        };
        tracing::info!(
            restored_from_ms = ?notice.restored_from_ms,
            user_data_lost = notice.user_data_lost,
            "library database was repaired: scanning every library again"
        );
        *lock(&self.inner.last_repair) = Some(notice);
        true
    }

    /// The last repair of the library database since the server started.
    pub fn last_repair(&self) -> Option<RepairNotice> {
        lock(&self.inner.last_repair).clone()
    }

    /// The library views the scans and runs work on.
    pub fn catalog(&self) -> &Arc<Catalog> {
        &self.inner.catalog
    }

    /// The allowed roots (canonical).
    pub fn roots(&self) -> &[PathBuf] {
        &self.inner.roots
    }

    /// The first step of the folder picker (canonical, BUG-080): those of
    /// the shortcuts that exist now. Blocking.
    pub fn shortcuts(&self) -> Vec<PathBuf> {
        canonical_shortcuts(&self.inner.shortcuts)
    }

    /// Whether canonical `dir` is shown to the administrator and may become
    /// a library (SRV-028): not a folder of the system, not hidden, not the
    /// server's own.
    fn is_offered(&self, dir: &Path) -> bool {
        let named = if self.inner.named {
            &self.inner.roots
        } else {
            &self.inner.beside
        };
        // Below a folder that somebody named only hidden ones are refused.
        let root = named.iter().find(|r| dir.starts_with(r));
        !self.inner.own.iter().any(|o| dir.starts_with(o))
            && !places::is_hidden(root.map_or(Path::new("/"), |r| r), dir)
            && (root.is_some() || !places::is_system(dir))
    }

    /// `path` as the folder of a library: inside the roots, offered,
    /// readable.
    fn library_folder(&self, path: &str) -> Result<PathBuf, AuthError> {
        if self.inner.whole && Path::new(path) == Path::new("/") {
            return Err(WHOLE_DISK);
        }
        let dir = self.confine(Path::new(path))?;
        if !dir.is_dir() {
            return Err(AuthError::Invalid(format!(
                "not a folder: {}",
                dir.display()
            )));
        }
        if !self.inner.named && dir.parent().is_none() && !cfg!(windows) {
            return Err(WHOLE_DISK);
        }
        if !self.is_offered(&dir) {
            return Err(AuthError::Forbidden(
                "folders of the system, hidden folders and the server's own data \
                 cannot be a library",
            ));
        }
        if places::is_closed(&dir) {
            return Err(AuthError::Forbidden(CLOSED));
        }
        Ok(dir)
    }

    /// The folders in `path` for the folder picker. Blocking.
    fn listing(&self, path: &Path) -> Result<FolderListing, AuthError> {
        let inner = &self.inner;
        if inner.whole && path == Path::new("/") {
            // The container sees the folders of the computer one by one, and
            // its own `/` is not the computer's.
            return Ok(FolderListing {
                path: "/".to_owned(),
                real_path: None,
                parent: None,
                folders: inner
                    .roots
                    .iter()
                    .map(|r| {
                        let name = r.to_string_lossy();
                        FolderEntry::new(name.trim_start_matches('/').to_owned(), r)
                    })
                    .collect(),
                truncated: false,
            });
        }
        let dir = self.confine(path)?;
        if !dir.is_dir() {
            return Err(AuthError::NotFound("no such folder"));
        }
        let top = dir.parent().is_none();
        if !top && !self.is_offered(&dir) {
            return Err(AuthError::Forbidden(
                "folders of the system, hidden folders and the server's own data are not shown",
            ));
        }
        let (mut folders, truncated) =
            list_dirs(&inner.roots, &dir).map_err(|_| AuthError::Forbidden(CLOSED))?;
        folders.retain(|f| {
            let real = Path::new(&f.path);
            self.is_offered(real) && !(top && places::is_dull(real))
        });
        // From /run/media up to /: /run is not shown.
        let parent = dir
            .ancestors()
            .skip(1)
            .filter(|p| inner.roots.iter().any(|r| p.starts_with(r)))
            .find(|p| p.parent().is_none() || self.is_offered(p))
            .map(|p| p.to_string_lossy().into_owned())
            .or_else(|| inner.whole.then(|| "/".to_owned()));
        Ok(FolderListing {
            path: dir.to_string_lossy().into_owned(),
            real_path: self.real_name(&dir),
            parent,
            folders,
            truncated,
        })
    }

    /// The folder of library `id` at `root` that keeps films away for lack
    /// of rights, if there is one, and how many there are. A folder opened
    /// since the last scan has the library scanned again. Blocking.
    fn closed_in(&self, id: i64, root: &Path) -> Option<(u64, PathBuf)> {
        let seen = self.inner.closed.get(id);
        if let Some(dir) = places::closed_on_the_way(root) {
            return Some((seen.map_or(1, |(n, _)| n.max(1)), dir));
        }
        let (n, rel) = seen?;
        let dir = root.join(rel);
        if let Some(dir) = places::closed_on_the_way(&dir) {
            return Some((n, dir));
        }
        self.inner.closed.forget(id);
        self.request_scan(Some(id));
        None
    }

    /// The same for the files in it (`chmod 600`): they are found and cannot
    /// be played. Looked at once after a scan, `files` are those of the
    /// library then. Blocking.
    fn closed_files(
        &self,
        id: i64,
        root: &Path,
        files: Option<&[String]>,
    ) -> Option<(u64, PathBuf)> {
        if let Some(files) = files {
            let mut closed = files
                .iter()
                .map(|f| root.join(f.trim_start_matches('/')))
                .filter(|f| places::is_closed_file(f));
            let first = closed.next();
            let n = closed.count() as u64 + u64::from(first.is_some());
            self.inner
                .closed
                .set_files(id, (n, first.unwrap_or_default()));
        }
        let (n, first) = self.inner.closed.files(id)?;
        if n == 0 || places::is_closed_file(&first) {
            return (n > 0).then_some((n, first));
        }
        self.inner.closed.forget(id);
        self.request_scan(Some(id));
        None
    }

    /// Events of scans, metadata runs and library changes.
    pub fn subscribe(&self) -> broadcast::Receiver<LibraryEvent> {
        self.inner.events.subscribe()
    }

    /// Nothing is deleted from the libraries (SRV-030):
    /// [`FoldersConfig::keep_files`](crate::config::FoldersConfig::keep_files).
    pub fn keeps_files(&self) -> bool {
        self.inner.keep_files
    }

    /// [`emit`](Self::emit) for what changes the libraries from outside.
    pub(crate) fn tell(&self, event: LibraryEvent) {
        self.emit(event);
    }

    fn emit(&self, event: LibraryEvent) {
        let _ = self.inner.events.send(event);
    }

    /// Adds the config libraries, starts the metadata worker and the first
    /// incremental scan of every library; the watcher starts after it.
    /// Blocks while the config libraries are added.
    pub fn start(&self, config_libraries: &[LibraryConfig], media: &Media) {
        if self.inner.cancel.is_cancelled() {
            return;
        }
        if !config_libraries.is_empty() {
            match media.add_config_libraries(config_libraries) {
                Ok(ids) => tracing::info!(libraries = ids.len(), "config libraries added"),
                Err(e) => tracing::warn!(error = %e, "config libraries"),
            }
        }
        if let Some((old, new)) = &self.inner.moved {
            self.follow_moved(old, new);
        }
        self.start_worker();
        // LIB-030: a repair on open queues the full scan itself.
        self.absorb_repair();
        let any = self
            .inner
            .catalog
            .sources()
            .map(|s| !s.is_empty())
            .unwrap_or(false);
        if any {
            self.request_scan(None);
        } else {
            self.restart_watcher();
        }
    }

    /// Libraries under `old` go to the same place under `new`, if their files
    /// are there and no longer here: the person's folder did not move, the
    /// container shows it by another name (SRV-033). The files keep their
    /// rows, so nothing is recognized again and no place in a film is lost.
    /// Anything unclear stays as it is.
    fn follow_moved(&self, old: &Path, new: &Path) {
        let sources = match self.inner.catalog.sources() {
            Ok(s) => s,
            Err(e) => return tracing::warn!(error = %e, "moved libraries"),
        };
        for s in sources {
            let Some(root) = s.local_root.as_deref().filter(|_| s.kind == "local") else {
                continue;
            };
            let Ok(rest) = root.strip_prefix(old) else {
                continue;
            };
            let Ok(there) = std::fs::canonicalize(new.join(rest)) else {
                continue;
            };
            if there == root || !self.is_offered(&there) || !self.reaches(&there) {
                continue;
            }
            // Those marked missing count too: a start without `new` may have
            // found the old place empty.
            let files: Vec<String> = self.inner.library.blocking(|c| {
                c.prepare("SELECT path FROM files WHERE source_id = ?1 ORDER BY id LIMIT 50")
                    .and_then(|mut q| q.query_map([s.id], |r| r.get(0))?.collect())
                    .unwrap_or_default()
            });
            let found = |dir: &Path| {
                files
                    .iter()
                    .filter(|f| dir.join(f.trim_start_matches('/')).exists())
                    .count()
            };
            if files.is_empty() || found(root) > 0 || found(&there) * 2 < files.len() {
                continue;
            }
            let to = there.to_string_lossy();
            match self
                .inner
                .catalog
                .add_source(Some(s.id), "local", &s.name, &to, None)
            {
                Ok(_) => {
                    tracing::info!(library = s.id, from = %root.display(), %to, "library follows its folder");
                    self.emit(LibraryEvent::LibrariesChanged);
                }
                Err(e) => tracing::warn!(library = s.id, error = %e, "library not moved"),
            }
        }
    }

    /// The place of `dir` on the computer, if the container calls it by
    /// another name.
    fn real_name(&self, dir: &Path) -> Option<String> {
        places::real_name(&self.inner.mounts, dir).map(|p| p.to_string_lossy().into_owned())
    }

    /// Whether `dir` is in one of the roots.
    fn reaches(&self, dir: &Path) -> bool {
        self.inner.roots.iter().any(|r| dir.starts_with(r))
    }

    /// SRV-016: the folder the server records Twitch broadcasts into becomes
    /// a library of personal videos, so finished recordings show up on every
    /// client. Once: `marker` remembers it, and a library the owner removed
    /// does not come back. A folder that already is in a library stays as it
    /// is. Returns whether a library was added. Blocking.
    #[cfg(feature = "twitch")]
    pub(crate) fn add_recordings(
        &self,
        dir: &Path,
        marker: &Path,
    ) -> Result<bool, Box<dyn std::error::Error + Send + Sync>> {
        static ONE: Mutex<()> = Mutex::new(());
        let _one = lock(&ONE);
        if marker.exists() {
            return Ok(false);
        }
        let dir = std::fs::canonicalize(dir)?;
        let taken = self.inner.catalog.sources()?.iter().any(|s| {
            s.local_root
                .as_ref()
                .is_some_and(|r| r.starts_with(&dir) || dir.starts_with(r))
        });
        if !taken {
            let source = self.inner.catalog.add_source(
                None,
                "local",
                RECORDINGS_LIBRARY,
                &dir.to_string_lossy(),
                None,
            )?;
            if let Err(e) = set_content(&self.inner.catalog, source.id, ContentType::Personal) {
                let _ = self.inner.catalog.remove_source(source.id);
                return Err(e.into());
            }
            tracing::info!(library = source.id, "library of Twitch recordings created");
            self.emit(LibraryEvent::LibrariesChanged);
            self.request_scan(Some(source.id));
        }
        std::fs::write(marker, b"")?;
        Ok(!taken)
    }

    /// Stops scans, the watcher and the metadata worker. Blocks for up to
    /// a few seconds (a provider request in flight is not waited for).
    pub fn stop(&self) {
        self.inner.cancel.cancel();
        if let Some(w) = lock(&self.inner.watcher).take() {
            w.stop();
        }
        lock(&self.inner.kick).take();
        let deadline = Instant::now() + Duration::from_secs(5);
        for slot in [&self.inner.scanner, &self.inner.worker] {
            let handle = lock(slot).take();
            if let Some(h) = handle {
                while !h.is_finished() && Instant::now() < deadline {
                    std::thread::sleep(Duration::from_millis(20));
                }
                if h.is_finished() {
                    let _ = h.join();
                }
            }
        }
    }

    /// The state of scans and metadata runs.
    /// A scan thread runs: scans are queued or running, or the change
    /// watcher is being started again after them. Once false, new files
    /// are seen by the watcher.
    pub fn scanning(&self) -> bool {
        self.inner
            .scan_running
            .load(std::sync::atomic::Ordering::SeqCst)
    }

    pub fn progress(
        &self,
    ) -> (
        Option<ScanProgress>,
        usize,
        Option<MetadataProgress>,
        Option<MetadataSummary>,
    ) {
        let s = lock(&self.inner.state);
        (
            s.scan.clone(),
            s.queued,
            s.metadata.clone(),
            s.last_metadata.clone(),
        )
    }

    /// Queues a scan of library `id` (`None`: every library) and starts the
    /// scan thread if it is idle.
    pub fn request_scan(&self, id: Option<i64>) {
        if self.inner.cancel.is_cancelled() {
            return;
        }
        let start = {
            let mut pending = lock(&self.inner.pending);
            if !pending.contains(&None) {
                if id.is_none() {
                    pending.clear();
                }
                pending.insert(id);
            }
            lock(&self.inner.state).queued = pending.len();
            // A running thread takes this request before it may leave.
            !self
                .inner
                .scan_running
                .swap(true, std::sync::atomic::Ordering::SeqCst)
        };
        if !start {
            return;
        }
        let mut scanner = lock(&self.inner.scanner);
        if let Some(h) = scanner.take()
            && h.is_finished()
        {
            let _ = h.join();
        }
        let this = self.clone();
        *scanner = std::thread::Builder::new()
            .name("srv-library-scan".into())
            .spawn(move || this.scan_loop())
            .map_err(|e| tracing::warn!(error = %e, "scan thread"))
            .ok();
    }

    fn scan_loop(&self) {
        let _guard = self.inner.activity.begin(ActivityKind::Scan);
        loop {
            self.scan_pending();
            if !self.inner.cancel.is_cancelled() {
                self.restart_watcher();
            }
            // Leave only with nothing queued, deciding under the queue's lock:
            // a request that came while the watcher restarted is taken here.
            let pending = lock(&self.inner.pending);
            if pending.is_empty() || self.inner.cancel.is_cancelled() {
                self.inner
                    .scan_running
                    .store(false, std::sync::atomic::Ordering::SeqCst);
                return;
            }
        }
    }

    /// Scans what is queued, one library after another.
    fn scan_pending(&self) {
        // The watcher is stopped while scans run: the sources may change
        // and its own rescans would only wait for the scan lock.
        if let Some(w) = lock(&self.inner.watcher).take() {
            w.stop();
        }
        loop {
            let next = {
                let mut pending = lock(&self.inner.pending);
                let next = pending.pop_first();
                lock(&self.inner.state).queued = pending.len();
                next
            };
            let Some(id) = next else { break };
            if self.inner.cancel.is_cancelled() {
                break;
            }
            let started = Instant::now();
            let mut error = None;
            let mut closed = self.inner.closed.follow(id);
            let result = self.inner.catalog.scan(id, &self.inner.cancel, &mut |u| {
                closed.note(&u);
                if let Some(e) = &u.error {
                    tracing::warn!(source = ?u.source_id, error = %e, "scan");
                    error = Some(e.clone());
                }
                if u.phase == ScanPhase::Done {
                    return;
                }
                let progress = ScanProgress {
                    library_id: u.source_id.or(id),
                    stage: ScanStage::of(u.phase, u.step),
                    files_found: u.files_found,
                    processed: u.processed,
                    total: u.total,
                };
                let changed = {
                    let mut s = lock(&self.inner.state);
                    let changed = s.scan.as_ref() != Some(&progress);
                    s.scan = Some(progress.clone());
                    changed
                };
                if changed {
                    self.emit(LibraryEvent::ScanProgress(progress));
                }
            });
            if let Err(e) = result {
                tracing::warn!(library = ?id, error = %e, "scan failed");
                error = Some(e.to_string());
            } else {
                tracing::info!(library = ?id, elapsed_ms = started.elapsed().as_millis(), "library scanned");
                if !self.inner.cancel.is_cancelled() {
                    closed.done();
                }
            }
            lock(&self.inner.state).scan = None;
            self.emit(LibraryEvent::ScanDone {
                library_id: id,
                changes: None,
                error,
            });
            self.kick_metadata();
            // LIB-030: the scan runs the daily check, which may repair.
            self.absorb_repair();
            crate::memory::give_back();
        }
    }

    /// (Re)starts the change watcher on the current sources, without a
    /// start-up scan (the scans of [`request_scan`](Self::request_scan)
    /// cover that).
    fn restart_watcher(&self) {
        let mut slot = lock(&self.inner.watcher);
        if let Some(w) = slot.take() {
            w.stop();
        }
        if self.inner.cancel.is_cancelled() {
            return;
        }
        let this = self.clone();
        let options = WatchOptions {
            scan_on_start: false,
            ..WatchOptions::default()
        };
        match LibraryWatcher::start(
            Arc::clone(&self.inner.catalog),
            options,
            Box::new(move |e| {
                if let Some(err) = &e.error {
                    tracing::warn!(library = e.source_id, error = %err, "watcher");
                }
                let changes =
                    e.report.added + e.report.changed + e.report.removed + e.report.restored;
                if e.may_have_changed() {
                    this.inner.closed.forget_files(Some(e.source_id));
                }
                if e.may_have_changed() || e.error.is_some() {
                    this.emit(LibraryEvent::ScanDone {
                        library_id: Some(e.source_id),
                        changes: Some(changes),
                        error: e.error.clone(),
                    });
                }
                if e.may_have_changed() {
                    this.kick_metadata();
                }
            }),
        ) {
            Ok(w) => *slot = Some(w),
            Err(e) => tracing::warn!(error = %e, "library watcher did not start"),
        }
    }

    /// Takes the fixes of recognition devices made in this server's
    /// libraries (SRV-032): every device then gets the right film with the
    /// list of files. Blocking.
    pub(crate) fn take_fixes(&self, fixes: &[pa_sync::Op]) {
        if fixes.is_empty() {
            return;
        }
        let catalog = self.catalog();
        let sources = match catalog.sources() {
            Ok(s) => s,
            Err(e) => {
                tracing::warn!(error = %e, "fixes of devices not taken");
                return;
            }
        };
        let listed: Vec<(i64, &str)> = sources.iter().map(|s| (s.id, s.name.as_str())).collect();
        let shown = pa_vfs::shown::library_folders(&listed);
        let mut changed = 0;
        for op in fixes {
            match catalog.apply_served_rule(op, &shown) {
                Ok(true) => changed += 1,
                Ok(false) => {}
                Err(e) => tracing::warn!(error = %e, "fix of a device not taken"),
            }
        }
        if changed > 0 {
            tracing::info!(changed, "libraries: fixes of devices taken");
            self.emit(LibraryEvent::LibrariesChanged);
            self.kick_metadata();
        }
    }

    /// A person decided what something is (SRV-034): devices hear of it, and
    /// the metadata worker reads the film they chose.
    pub(crate) fn recognition_changed(&self) {
        self.emit(LibraryEvent::LibrariesChanged);
        self.kick_metadata();
    }

    /// The providers for a search of a person (SRV-034). Blocking.
    pub(crate) fn search_providers(&self) -> Result<MetadataProviders, AuthError> {
        if !self.inner.metadata.enabled {
            return Err(AuthError::Conflict("metadata is off in the settings"));
        }
        self.providers().map_err(AuthError::Internal)
    }

    /// The language films are described in.
    pub(crate) fn language(&self) -> &crate::language::Language {
        &self.inner.language
    }

    /// Asks the metadata worker for a run.
    pub fn kick_metadata(&self) {
        if let Some(tx) = lock(&self.inner.kick).as_ref() {
            let _ = tx.send(());
        }
    }

    fn start_worker(&self) {
        if self.inner.cancel.is_cancelled() {
            return;
        }
        let (tx, rx) = mpsc::channel::<()>();
        *lock(&self.inner.kick) = Some(tx);
        if !self.inner.metadata.enabled {
            // The worker still runs for AniDB (SRV-024), if an account is
            // set: ed2k hashes and AniDB need no other provider.
            tracing::info!("metadata is off: libraries are scanned without providers");
        }
        let this = self.clone();
        let period = Duration::from_secs(self.inner.metadata.refresh_hours.max(1) * 3600);
        *lock(&self.inner.worker) = std::thread::Builder::new()
            .name("srv-metadata".into())
            .spawn(move || {
                // Runs on a kick and every `period`; ends when the sender
                // goes (stop).
                while let Ok(()) | Err(RecvTimeoutError::Timeout) = rx.recv_timeout(period) {
                    // Let a burst of changes settle.
                    std::thread::sleep(METADATA_DEBOUNCE);
                    while rx.try_recv().is_ok() {}
                    if this.inner.cancel.is_cancelled() {
                        break;
                    }
                    this.metadata_run();
                    crate::memory::give_back();
                }
            })
            .map_err(|e| tracing::warn!(error = %e, "metadata thread"))
            .ok();
    }

    /// What the providers said to `keys` and may be told on (SRV-032); with
    /// `along` also what a device asks next about the same titles.
    pub(crate) fn answers(&self, keys: Vec<String>, along: bool) -> Vec<crate::answers::Answer> {
        use pa_catalog::pa_metadata::cache::{ProviderCache, SqliteCache};
        use pa_catalog::pa_metadata::shared;
        // A server that never asked a provider has no cache, and makes none.
        let file = self.inner.cache_dir.join("provider-cache.sqlite");
        if !file.is_file() {
            return Vec::new();
        }
        let cache = match SqliteCache::open(&file) {
            Ok(c) => c,
            Err(e) => {
                tracing::warn!("provider cache: {e}");
                return Vec::new();
            }
        };
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_secs());
        let mut out = std::collections::BTreeMap::new();
        // A hundred questions at once get what fits into one answer.
        let mut room = shared::ALONG_BYTES * 4;
        for key in keys.into_iter().filter(|k| shared::is_shared(k)) {
            let Some(e) = cache.get(&key).ok().flatten() else {
                continue;
            };
            if along && room > 0 {
                for (k, e) in shared::along(&cache, &key, &e.body) {
                    room = room.saturating_sub(e.body.len());
                    out.insert(k, e);
                }
            }
            out.insert(key, e);
        }
        out.into_iter()
            .filter(|(_, e)| e.is_usable(now))
            .map(|(key, e)| crate::answers::Answer {
                key,
                body: e.body,
                fetched_at: e.fetched_at,
                expires_at: e.expires_at,
            })
            .collect()
    }

    /// The folder of every library, by its id (UI-086).
    pub(crate) fn folders(&self) -> Vec<(i64, PathBuf)> {
        self.inner
            .catalog
            .sources()
            .unwrap_or_default()
            .into_iter()
            .filter_map(|s| Some((s.id, s.local_root?)))
            .collect()
    }

    /// Whether the server runs in a container.
    pub(crate) fn in_container(&self) -> bool {
        self.inner.container
    }

    fn providers(&self) -> Result<MetadataProviders, String> {
        let m = &self.inner.metadata;
        let dir = &self.inner.cache_dir;
        std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
        let cache =
            pa_catalog::pa_metadata::cache::SqliteCache::open(&dir.join("provider-cache.sqlite"))
                .map_err(|e| format!("provider cache: {e}"))?;
        let key = |k: &Option<String>| k.clone().filter(|k| !k.trim().is_empty());
        let (tmdb, tvdb, pin, fanart) = (
            key(&m.tmdb_api_key),
            key(&m.tvdb_api_key),
            key(&m.tvdb_pin),
            key(&m.fanart_api_key),
        );
        let mut providers = MetadataProviders::live_with(
            Arc::new(cache),
            tmdb.as_deref(),
            tvdb.as_deref(),
            pin.as_deref(),
            fanart.as_deref(),
            &self.inner.language.get(),
        );
        if !providers.knows_titles() {
            // BUG-413: said once a run, or an empty library looks like a fault
            // of the person's files.
            tracing::warn!(
                "no TMDB key: posters, descriptions and most titles are not looked up; \
                 set ALPHA_MEDIA_TMDB_KEY or use an official build"
            );
        }
        let anime_dir = dir.join("anime-mappings");
        let lists = pa_catalog::AnimeLists::new(&anime_dir);
        let db = pa_catalog::AnimeDb::new(&anime_dir, None);
        if m.anime_data_updates {
            use pa_catalog::pa_metadata::http::UreqTransport;
            let transport = UreqTransport::with_timeout(
                pa_catalog::pa_metadata::USER_AGENT,
                Duration::from_secs(120),
            );
            let now = u64::try_from(now_ms() / 1000).unwrap_or(0);
            // A failed refresh keeps the last copy.
            let _ = lists.refresh(&transport, now, false);
            let _ = db.refresh(&transport, now, false);
        }
        providers.anime_mappings = lists.load().ok().flatten().map(Arc::new);
        providers.anime_titles = db
            .load()
            .ok()
            .flatten()
            .map(|loaded| Arc::new(pa_catalog::AnimeTitles::new(loaded.entries)));
        if m.title_translation {
            use pa_catalog::pa_metadata::http::UreqTransport;
            let transport = UreqTransport::with_timeout(
                pa_catalog::pa_metadata::USER_AGENT,
                Duration::from_secs(300),
            );
            providers.translator = Some(Arc::new(pa_catalog::TitleModels::new(
                self.inner.catalog.title_models_dir(),
                Some(Arc::new(transport)),
            )));
        }
        if let Some(tmdb) = &providers.tmdb {
            // TMDB terms: nothing cached for longer than six months.
            tmdb.purge_expired();
        }
        Ok(providers)
    }

    fn metadata_run(&self) {
        if self.inner.metadata.enabled {
            self.provider_run();
        }
        // BUG-152: the later episodes of every show and the extras, left by
        // the scan for after the titles and posters (LIB-023).
        if !self.inner.cancel.is_cancelled()
            && let Err(e) = self
                .inner
                .catalog
                .probe_deferred(&self.inner.cancel, &mut |u| {
                    if let Some(e) = &u.error {
                        tracing::warn!(source = ?u.source_id, error = %e, "deferred probe");
                    }
                })
        {
            tracing::warn!(error = %e, "deferred probe");
        }
        let anidb = self.inner.anidb.enabled();
        // ed2k (AniDB) reads whole files: in the background, without the
        // activity guard too (it resumes where it stopped).
        if ((self.inner.metadata.enabled && self.inner.metadata.ed2k) || anidb)
            && !self.inner.cancel.is_cancelled()
        {
            match self.inner.catalog.hash_ed2k(
                &Ed2kOptions::default(),
                &self.inner.cancel,
                &mut |_| {},
            ) {
                Ok(r) if r.hashed + r.failed > 0 => {
                    tracing::info!(hashed = r.hashed, failed = r.failed, "ed2k hashes");
                }
                Ok(_) => {}
                Err(e) => tracing::warn!(error = %e, "ed2k"),
            }
        }
        // SRV-024: the hashes by AniDB with the owner's account; the hash
        // wins over the name. Works the hashes moved are fetched again.
        if anidb && !self.inner.cancel.is_cancelled() {
            let report = self
                .inner
                .anidb
                .run(&self.inner.catalog, &self.inner.cancel);
            if report.is_some_and(|r| r.confirmed + r.corrected > 0) {
                if self.inner.metadata.enabled && !self.inner.cancel.is_cancelled() {
                    self.provider_run();
                }
                self.emit(LibraryEvent::LibrariesChanged);
            }
        }
    }

    /// Providers for works without metadata (or stale, or failed).
    fn provider_run(&self) {
        // No activity guard: with provider rate limits a first run can take
        // hours, and it resumes where it stopped after a reboot.
        let mut summary = MetadataSummary::default();
        // BUG-862: the anime lists take 3 s and 350 MB to read; an empty
        // library has nothing to look up in them.
        let empty = matches!(self.inner.catalog.has_files(), Ok(false));
        match if empty { None } else { Some(self.providers()) } {
            None => {}
            Some(Err(e)) => summary.error = Some(e),
            Some(Ok(providers)) => {
                let result = self.inner.catalog.fetch_metadata_with(
                    &providers,
                    &MetadataOptions::default(),
                    &self.inner.cancel,
                    &mut |p| {
                        let progress = MetadataProgress {
                            stage: match p.stage {
                                MetadataStage::Titles => "titles",
                                MetadataStage::Anime => "anime",
                            }
                            .to_owned(),
                            done: p.decided as u64,
                            total: p.works as u64,
                        };
                        let changed = {
                            let mut s = lock(&self.inner.state);
                            let changed = s.metadata.as_ref() != Some(&progress);
                            s.metadata = Some(progress.clone());
                            changed
                        };
                        if changed {
                            self.emit(LibraryEvent::MetadataProgress(progress));
                        }
                    },
                );
                match result {
                    Ok(r) => {
                        summary.works = r.works as u64;
                        summary.matched = r.matched as u64;
                        summary.not_found = r.not_found as u64;
                        summary.failed = r.failed as u64;
                        summary.error = r.error;
                    }
                    Err(e) => summary.error = Some(e.to_string()),
                }
            }
        }
        summary.finished_at_ms = now_ms();
        if summary.works > 0 || summary.error.is_some() {
            tracing::info!(
                works = summary.works,
                matched = summary.matched,
                not_found = summary.not_found,
                failed = summary.failed,
                error = ?summary.error,
                "metadata run"
            );
        }
        {
            let mut s = lock(&self.inner.state);
            s.metadata = None;
            s.last_metadata = Some(summary.clone());
        }
        self.emit(LibraryEvent::MetadataDone(summary));
    }

    // --- administration ---------------------------------------------------------

    /// `path` canonicalized, if it is inside a root.
    pub fn confine(&self, path: &Path) -> Result<PathBuf, AuthError> {
        confine(&self.inner.roots, path)
    }

    fn is_config(&self, root: Option<&Path>) -> bool {
        root.is_some_and(|r| self.inner.config_paths.iter().any(|p| p == r))
    }

    fn info(
        &self,
        s: &pa_catalog::Source,
        content: ContentType,
        scan: &ScanRow,
        closed: Option<&(u64, PathBuf)>,
        moved: bool,
    ) -> LibraryInfo {
        let how = closed.map(|(_, p)| places::opening(p)).unwrap_or_default();
        LibraryInfo {
            id: s.id,
            name: s.name.clone(),
            path: s
                .local_root
                .as_ref()
                .map(|p| p.to_string_lossy().into_owned()),
            real_path: s.local_root.as_deref().and_then(|p| self.real_name(p)),
            kind: s.kind.clone(),
            content: ContentKind::from(content),
            managed: if self.is_config(s.local_root.as_deref()) {
                Managed::Config
            } else {
                Managed::Api
            },
            files: scan.files,
            last_scan_finished_ms: scan.finished,
            last_error: if moved {
                Some(MOVED.to_owned())
            } else {
                scan.error.clone()
            },
            closed_folders: closed.map_or(0, |(n, _)| *n),
            closed_folder: closed.map(|(_, dir)| dir.to_string_lossy().into_owned()),
            open_command: how.command,
            closed_disk: how.disk,
        }
    }

    async fn infos(&self) -> Result<Vec<LibraryInfo>, AuthError> {
        let rows = self.scan_rows().await?;
        let mut files: HashMap<i64, Vec<String>> = HashMap::new();
        for id in rows.iter().map(|r| r.id) {
            if self.inner.closed.files(id).is_none() {
                files.insert(id, self.file_paths(id).await?);
            }
        }
        let this = self.clone();
        tokio::task::spawn_blocking(move || {
            let catalog = &this.inner.catalog;
            let mut out = Vec::new();
            for s in catalog.sources()? {
                let content = catalog.source_content(s.id).unwrap_or_default();
                let moved = this.inner.chosen.moved(&s);
                let root = s.local_root.as_deref().filter(|_| !moved);
                let closed = root.and_then(|root| {
                    this.closed_in(s.id, root).or_else(|| {
                        this.closed_files(s.id, root, files.get(&s.id).map(Vec::as_slice))
                    })
                });
                let row = rows.iter().find(|r| r.id == s.id).cloned();
                let row = row.unwrap_or_default();
                out.push(this.info(&s, content, &row, closed.as_ref(), moved));
            }
            Ok::<_, pa_catalog::Error>(out)
        })
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?
        .map_err(|e| AuthError::Internal(e.to_string()))
    }

    /// The files of library `id`, from its folder.
    async fn file_paths(&self, id: i64) -> Result<Vec<String>, AuthError> {
        Ok(self
            .inner
            .library
            .with(move |c| {
                let mut stmt = c.prepare(
                    "SELECT path FROM files WHERE source_id = ?1 AND missing_since_ms IS NULL",
                )?;
                let rows = stmt.query_map([id], |r| r.get(0))?;
                rows.collect()
            })
            .await?)
    }

    async fn scan_rows(&self) -> Result<Vec<ScanRow>, AuthError> {
        Ok(self
            .inner
            .library
            .with(|c| {
                let mut stmt = c.prepare(
                    "SELECT s.id, s.last_scan_finished_at_ms, s.last_error,
                            (SELECT count(*) FROM files f
                              WHERE f.source_id = s.id AND f.missing_since_ms IS NULL)
                       FROM sources s",
                )?;
                let rows = stmt.query_map(params![], |r| {
                    Ok(ScanRow {
                        id: r.get(0)?,
                        finished: r.get(1)?,
                        error: r.get(2)?,
                        files: u64::try_from(r.get::<_, i64>(3)?).unwrap_or(0),
                    })
                })?;
                rows.collect()
            })
            .await?)
    }

    /// Creates a library in `path` (inside a root, not inside or around
    /// another library).
    async fn create(&self, new: NewLibrary) -> Result<LibraryInfo, AuthError> {
        let name = clean_name(&new.name)?;
        let path = self.library_folder(&new.path)?;
        self.check_overlap(&path, None).await?;
        let catalog = Arc::clone(&self.inner.catalog);
        let content = new.content.unwrap_or(ContentKind::Video);
        let source = tokio::task::spawn_blocking(move || {
            let s = catalog.add_source(None, "local", &name, &path.to_string_lossy(), None)?;
            if content != ContentKind::Video
                && let Err(e) = set_content(&catalog, s.id, content.into())
            {
                let _ = catalog.remove_source(s.id);
                return Err(e);
            }
            Ok::<_, pa_catalog::Error>(s)
        })
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?
        .map_err(crate::media::catalog_error)?;
        tracing::info!(library = source.id, "library created");
        self.emit(LibraryEvent::LibrariesChanged);
        self.request_scan(Some(source.id));
        self.find(source.id).await
    }

    async fn find(&self, id: i64) -> Result<LibraryInfo, AuthError> {
        self.infos()
            .await?
            .into_iter()
            .find(|l| l.id == id)
            .ok_or(AuthError::NotFound("no such library"))
    }

    async fn check_overlap(&self, path: &Path, except: Option<i64>) -> Result<(), AuthError> {
        let catalog = Arc::clone(&self.inner.catalog);
        let sources = tokio::task::spawn_blocking(move || catalog.sources())
            .await
            .map_err(|e| AuthError::Internal(e.to_string()))?
            .map_err(crate::media::catalog_error)?;
        for s in sources {
            if Some(s.id) == except {
                continue;
            }
            if let Some(root) = &s.local_root
                && (root.starts_with(path) || path.starts_with(root))
            {
                return Err(AuthError::Conflict(
                    "the folder is already in a library, or holds one",
                ));
            }
        }
        Ok(())
    }

    async fn update(&self, id: i64, change: LibraryChange) -> Result<LibraryInfo, AuthError> {
        let current = self.find(id).await?;
        if current.managed == Managed::Config {
            return Err(AuthError::Conflict(
                "the library is declared in the server's config file: change it there",
            ));
        }
        let name = match &change.name {
            Some(n) => clean_name(n)?,
            None => current.name.clone(),
        };
        let path = match &change.path {
            Some(p) => {
                let path = self.library_folder(p)?;
                self.check_overlap(&path, Some(id)).await?;
                Some(path)
            }
            None => None,
        };
        let moved = path
            .as_ref()
            .is_some_and(|p| current.path.as_deref() != Some(&*p.to_string_lossy()));
        let location = path
            .map(|p| p.to_string_lossy().into_owned())
            .or(current.path.clone())
            .ok_or(AuthError::Conflict("not a folder library"))?;
        let catalog = Arc::clone(&self.inner.catalog);
        let content = change.content;
        tokio::task::spawn_blocking(move || {
            catalog.add_source(Some(id), "local", &name, &location, None)?;
            if let Some(content) = content {
                set_content(&catalog, id, content.into())?;
            }
            Ok::<_, pa_catalog::Error>(())
        })
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?
        .map_err(crate::media::catalog_error)?;
        self.emit(LibraryEvent::LibrariesChanged);
        if moved || content.is_some() {
            self.request_scan(Some(id));
        }
        self.find(id).await
    }

    async fn remove(&self, id: i64) -> Result<(), AuthError> {
        let current = self.find(id).await?;
        if current.managed == Managed::Config {
            return Err(AuthError::Conflict(
                "the library is declared in the server's config file: remove it there",
            ));
        }
        let catalog = Arc::clone(&self.inner.catalog);
        // Scans are serialized with removal by the catalog; the watcher
        // follows the remaining sources afterwards.
        tokio::task::spawn_blocking(move || catalog.remove_source(id))
            .await
            .map_err(|e| AuthError::Internal(e.to_string()))?
            .map_err(crate::media::catalog_error)?;
        tracing::info!(library = id, "library removed");
        self.emit(LibraryEvent::LibrariesChanged);
        let this = self.clone();
        tokio::task::spawn_blocking(move || {
            let idle = lock(&this.inner.scanner)
                .as_ref()
                .is_none_or(JoinHandle::is_finished);
            if idle {
                this.restart_watcher();
            }
        });
        Ok(())
    }
}

#[derive(Debug, Clone, Default)]
struct ScanRow {
    id: i64,
    finished: Option<i64>,
    error: Option<String>,
    files: u64,
}

/// A folder without the rights to read it.
const CLOSED: &str = "the folder cannot be read";
/// The folder of a library is not where it was, see [`places::is_moved`].
pub(crate) const MOVED: &str = "the folder of this library is a link to another place now: \
                     remove the library and choose its folder again";
/// The root of the disk is no library.
const WHOLE_DISK: AuthError =
    AuthError::Forbidden("the whole computer cannot be a library: choose a folder in it");

fn clean_name(name: &str) -> Result<String, AuthError> {
    let name = name.trim();
    if name.is_empty() || name.chars().count() > 100 || name.chars().any(char::is_control) {
        return Err(AuthError::Invalid(
            "a library name is 1 to 100 characters".to_owned(),
        ));
    }
    Ok(name.to_owned())
}

/// The existing ones of [`DEFAULT_ROOTS`] and the home folder.
pub fn default_roots() -> Vec<PathBuf> {
    let mut roots: Vec<PathBuf> = DEFAULT_ROOTS
        .iter()
        .map(PathBuf::from)
        .filter(|p| p.is_dir())
        .collect();
    let home = std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" })
        .map(PathBuf::from)
        .filter(|h| h.is_absolute() && h.parent().is_some() && h.is_dir())
        // The home folder of the service is its own data, not films.
        .filter(|h| !h.starts_with("/var"));
    roots.extend(home);
    roots
}

/// Roots of the file system: `/`, or the drives on Windows (BUG-080).
pub fn filesystem_roots() -> Vec<PathBuf> {
    if cfg!(windows) {
        (b'A'..=b'Z')
            .map(|d| PathBuf::from(format!("{}:\\", d as char)))
            .filter(|p| p.is_dir())
            .collect()
    } else {
        vec![PathBuf::from("/")]
    }
}

/// A folder that can be read and has nothing in it.
fn is_empty_dir(dir: &Path) -> bool {
    std::fs::read_dir(dir).is_ok_and(|mut d| d.next().is_none())
}

/// Canonical and existing, without duplicates, in the given order: the
/// shortcuts of the folder picker may lie inside one another.
fn canonical_shortcuts(paths: &[PathBuf]) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = Vec::new();
    for p in paths.iter().filter(|p| p.is_absolute()) {
        if let Ok(real) = std::fs::canonicalize(p)
            && real.is_dir()
            && !out.contains(&real)
        {
            out.push(real);
        }
    }
    out
}

/// Of the folders somebody named, those that are not there: a typing mistake,
/// or in a container a folder it was not given (SRV-033).
fn not_there(named: &[PathBuf]) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for folder in named {
        // A closed folder is there; the page tells how to open it.
        let gone = match std::fs::metadata(folder) {
            Ok(m) => !m.is_dir(),
            Err(e) => e.kind() != std::io::ErrorKind::PermissionDenied,
        };
        if (gone || !folder.is_absolute()) && !out.contains(folder) {
            out.push(folder.clone());
        }
    }
    out
}

/// Canonical, existing, without duplicates and without roots inside other
/// roots.
pub fn canonical_roots(roots: &[PathBuf]) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = roots
        .iter()
        .filter(|r| r.is_absolute())
        .filter_map(|r| std::fs::canonicalize(r).ok())
        .filter(|r| r.is_dir())
        .collect();
    out.sort();
    out.dedup();
    let all = out.clone();
    out.retain(|r| !all.iter().any(|o| o != r && r.starts_with(o)));
    out
}

/// `path` with `..` and links resolved, if it stays inside one of `roots`
/// (canonical).
pub fn confine(roots: &[PathBuf], path: &Path) -> Result<PathBuf, AuthError> {
    if !path.is_absolute() {
        return Err(AuthError::Invalid(format!(
            "not an absolute path: {}",
            path.display()
        )));
    }
    let real = std::fs::canonicalize(path).map_err(|e| {
        if e.kind() == std::io::ErrorKind::PermissionDenied {
            // A folder on the way is closed.
            AuthError::Forbidden(CLOSED)
        } else {
            AuthError::NotFound("no such folder")
        }
    })?;
    if roots.iter().any(|r| real.starts_with(r)) {
        Ok(real)
    } else {
        Err(AuthError::Forbidden(
            "the folder is outside the allowed roots",
        ))
    }
}

/// Folders right under `dir` (canonical, inside `roots`): hidden folders
/// and links leading out of the roots are left out. Sorted by name.
pub fn list_dirs(roots: &[PathBuf], dir: &Path) -> std::io::Result<(Vec<FolderEntry>, bool)> {
    let mut out = Vec::new();
    let mut truncated = false;
    for entry in std::fs::read_dir(dir)? {
        let Ok(entry) = entry else { continue };
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') {
            continue;
        }
        let path = entry.path();
        // Follows links: a link to a folder counts, but only where it leads
        // inside the roots.
        let Ok(real) = std::fs::canonicalize(&path) else {
            continue;
        };
        if !real.is_dir() || !roots.iter().any(|r| real.starts_with(r)) {
            continue;
        }
        if out.len() == MAX_DIRS {
            truncated = true;
            break;
        }
        out.push(FolderEntry::new(name, &real));
    }
    out.sort_by(|a, b| {
        a.name
            .to_lowercase()
            .cmp(&b.name.to_lowercase())
            .then_with(|| a.name.cmp(&b.name))
    });
    Ok((out, truncated))
}

// --- API types -----------------------------------------------------------------

/// What a library holds.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum ContentKind {
    /// Movies and shows: recognized and matched with providers.
    Video,
    /// Music: tags are read.
    Music,
    /// Own videos: never recognized, never sent to a provider.
    Personal,
}

impl From<ContentType> for ContentKind {
    fn from(c: ContentType) -> Self {
        match c {
            ContentType::Video => Self::Video,
            ContentType::Music => Self::Music,
            ContentType::Personal => Self::Personal,
        }
    }
}

impl From<ContentKind> for ContentType {
    fn from(c: ContentKind) -> Self {
        match c {
            ContentKind::Video => Self::Video,
            ContentKind::Music => Self::Music,
            ContentKind::Personal => Self::Personal,
        }
    }
}

/// Where a library is declared.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum Managed {
    /// Created through the API: can be changed and removed there.
    Api,
    /// `[[libraries]]` of the config file: read-only through the API.
    Config,
}

/// A library as the administrator sees it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct LibraryInfo {
    /// Library id (the same as in `GET /api/v1/libraries`).
    pub id: i64,
    /// Name.
    pub name: String,
    /// Folder on the server.
    pub path: Option<String>,
    /// Its place on the computer, when the container of the server shows it
    /// by another name (SRV-033); the beginning may be missing when it is on
    /// a disk of its own.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub real_path: Option<String>,
    /// Source kind (`local`).
    pub kind: String,
    /// What it holds.
    pub content: ContentKind,
    /// Where it is declared.
    pub managed: Managed,
    /// Media files in it.
    pub files: u64,
    /// When its last scan ended (ms since the epoch).
    pub last_scan_finished_ms: Option<i64>,
    /// The error of its last scan.
    pub last_error: Option<String>,
    /// Folders in it that the server has no rights to read (SRV-028): what
    /// is in them is missing. If there are none, such files: they are in the
    /// library and cannot be played.
    pub closed_folders: u64,
    /// The first of them, or a folder on the way to the library.
    pub closed_folder: Option<String>,
    /// The command for a terminal of the server's computer that lets the
    /// server into `closed_folder` (Linux).
    pub open_command: Option<String>,
    /// Its disk has no lists of rights (FAT, a network folder), so no command
    /// helps: it has to be mounted so that others may read it.
    pub closed_disk: bool,
}

/// The libraries with the state of scans and metadata runs.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct LibrariesStatus {
    /// The libraries.
    pub libraries: Vec<LibraryInfo>,
    /// The running scan.
    pub scan: Option<ScanProgress>,
    /// Scans waiting.
    pub queued_scans: u64,
    /// The running metadata run.
    pub metadata: Option<MetadataProgress>,
    /// The last metadata run.
    pub last_metadata: Option<MetadataSummary>,
    /// Metadata from providers is on (`[metadata] enabled`).
    pub metadata_enabled: bool,
    /// The installer asked the server to give up the right to change files,
    /// and this system does not let it (an older kernel was started): files on
    /// a disk plugged in later are not protected from it.
    pub may_change_files: bool,
    /// LIB-030: the library database was repaired since the server started.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub repair: Option<RepairNotice>,
}

/// LIB-030: the library database was repaired; kept until the server restarts.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct RepairNotice {
    /// When the repair was made (ms since the epoch).
    pub repaired_at_ms: i64,
    /// The intact copy the database was rolled back to (ms since the
    /// epoch); what was written after it is gone.
    pub restored_from_ms: Option<i64>,
    /// Tables with rows that could not be read; a scan brings back what
    /// they derive from the files.
    pub damaged_tables: Vec<String>,
    /// Some marks or progress are lost and no intact copy had them.
    pub user_data_lost: bool,
}

/// A new library.
#[derive(Debug, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct NewLibrary {
    /// Name shown in the apps.
    pub name: String,
    /// Absolute folder on the server, inside a root (`GET /api/v1/folders/roots`).
    pub path: String,
    /// What it holds; `video` by default.
    pub content: Option<ContentKind>,
}

/// Changes of a library; absent fields stay.
#[derive(Debug, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct LibraryChange {
    /// New name.
    pub name: Option<String>,
    /// New folder (inside a root); the library is scanned again.
    pub path: Option<String>,
    /// What it holds.
    pub content: Option<ContentKind>,
}

/// A folder.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct FolderEntry {
    /// Name.
    pub name: String,
    /// Absolute path on the server.
    pub path: String,
    /// As in `LibraryInfo`; only among the roots.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub real_path: Option<String>,
    /// The server has no rights to read it (SRV-028).
    pub closed: bool,
    /// The command for a terminal of the server's computer that lets the
    /// server into a closed folder (Linux).
    pub open_command: Option<String>,
    /// Closed, and its disk has no lists of rights (FAT, a network folder):
    /// it has to be mounted so that others may read it.
    pub closed_disk: bool,
}

impl FolderEntry {
    fn new(name: String, path: &Path) -> Self {
        let closed = places::is_closed(path);
        let how = if closed {
            places::opening(path)
        } else {
            places::Opening::default()
        };
        Self {
            name,
            path: path.to_string_lossy().into_owned(),
            real_path: None,
            closed,
            open_command: how.command,
            closed_disk: how.disk,
        }
    }
}

/// The roots that libraries may be created in.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct FolderRoots {
    /// The roots.
    pub roots: Vec<FolderEntry>,
    /// System account the server reads folders as, to give it access to a
    /// folder it cannot open (Linux).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub account: Option<String>,
    /// The server sees only folders named when it was installed (`--media`,
    /// `[folders] roots`); `false`: the whole computer (SRV-028).
    pub limited: bool,
    /// The server runs in a container: it sees only the folders the container
    /// was given (SRV-033). Without `roots` there are none.
    pub container: bool,
    /// Folders named in the settings (`ALPHA_MEDIA_ROOTS`, `[folders] roots`)
    /// that are not there (SRV-033); absent when all are.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub not_there: Vec<String>,
    /// The command that installed this server, to be run again with
    /// `--media` or `--whole-computer` at its end; absent when it was
    /// installed another way.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub install_command: Option<String>,
}

/// The folders inside a folder.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct FolderListing {
    /// The folder (canonical).
    pub path: String,
    /// As in `LibraryInfo`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub real_path: Option<String>,
    /// Its parent, if it is still inside a root.
    pub parent: Option<String>,
    /// Folders in it, sorted by name.
    pub folders: Vec<FolderEntry>,
    /// More than the listing holds.
    pub truncated: bool,
}

/// `GET /api/v1/folders` parameters.
#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub struct FolderQuery {
    /// Absolute folder inside a root.
    pub path: String,
}

// --- handlers --------------------------------------------------------------------

type Who = Option<Extension<Principal>>;

fn admin(auth: &Auth, who: Who, peer: std::net::SocketAddr) -> Result<(), AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())
}

fn parse<T: serde::de::DeserializeOwned>(body: &Bytes) -> Result<T, AuthError> {
    serde_json::from_slice(body).map_err(|e| AuthError::Invalid(format!("request body: {e}")))
}

/// Libraries with their folders and the state of scans.
///
/// For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/libraries/status",
    tag = "libraries",
    operation_id = "librariesStatus",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Libraries and scans", body = LibrariesStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn status(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
) -> Result<Json<LibrariesStatus>, AuthError> {
    admin(&auth, who, peer)?;
    {
        let libraries = libraries.clone();
        tokio::task::spawn_blocking(move || libraries.absorb_repair())
            .await
            .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
    }
    let infos = libraries.infos().await?;
    let (scan, queued, metadata, last_metadata) = libraries.progress();
    Ok(Json(LibrariesStatus {
        libraries: infos,
        scan,
        queued_scans: queued as u64,
        metadata,
        last_metadata,
        metadata_enabled: libraries.inner.metadata.enabled,
        may_change_files: crate::landlock::is_refused(),
        repair: libraries.last_repair(),
    }))
}

/// Creates a library and scans it.
///
/// The folder must be inside a root and must not be inside another library
/// or hold one.
#[utoipa::path(
    post,
    path = "/api/v1/libraries",
    tag = "libraries",
    operation_id = "createLibrary",
    request_body = NewLibrary,
    security((), ("bearer" = [])),
    responses(
        (status = 201, description = "Created; the scan runs in the background", body = LibraryInfo),
        (status = 400, description = "Bad name or not a folder", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or outside the roots", body = ApiError),
        (status = 404, description = "No such folder", body = ApiError),
        (status = 409, description = "The folder is in a library already", body = ApiError),
    )
)]
pub(crate) async fn create(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    body: Bytes,
) -> Result<Response, AuthError> {
    admin(&auth, who, peer)?;
    let new: NewLibrary = parse(&body)?;
    let info = libraries.create(new).await?;
    Ok((StatusCode::CREATED, Json(info)).into_response())
}

/// Renames a library, moves it to another folder or changes what it holds.
#[utoipa::path(
    patch,
    path = "/api/v1/libraries/{id}",
    tag = "libraries",
    operation_id = "updateLibrary",
    params(("id" = i64, Path, description = "Library id")),
    request_body = LibraryChange,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Changed", body = LibraryInfo),
        (status = 400, description = "Bad name or not a folder", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or outside the roots", body = ApiError),
        (status = 404, description = "No such library or folder", body = ApiError),
        (status = 409, description = "Declared in the config file, or the folder is taken", body = ApiError),
    )
)]
pub(crate) async fn update(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    UrlPath(id): UrlPath<i64>,
    body: Bytes,
) -> Result<Json<LibraryInfo>, AuthError> {
    admin(&auth, who, peer)?;
    let change: LibraryChange = parse(&body)?;
    Ok(Json(libraries.update(id, change).await?))
}

/// Removes a library with what was recognized in it (the files stay).
#[utoipa::path(
    delete,
    path = "/api/v1/libraries/{id}",
    tag = "libraries",
    operation_id = "deleteLibrary",
    params(("id" = i64, Path, description = "Library id")),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Removed"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such library", body = ApiError),
        (status = 409, description = "Declared in the config file", body = ApiError),
    )
)]
pub(crate) async fn delete(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    UrlPath(id): UrlPath<i64>,
) -> Result<StatusCode, AuthError> {
    admin(&auth, who, peer)?;
    libraries.remove(id).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Scans a library again (only what changed is read again).
#[utoipa::path(
    post,
    path = "/api/v1/libraries/{id}/scan",
    tag = "libraries",
    operation_id = "scanLibrary",
    params(("id" = i64, Path, description = "Library id")),
    security((), ("bearer" = [])),
    responses(
        (status = 202, description = "Queued"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such library", body = ApiError),
    )
)]
pub(crate) async fn scan(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    UrlPath(id): UrlPath<i64>,
) -> Result<StatusCode, AuthError> {
    admin(&auth, who, peer)?;
    libraries.find(id).await?;
    let l = libraries.clone();
    tokio::task::spawn_blocking(move || l.request_scan(Some(id)));
    Ok(StatusCode::ACCEPTED)
}

/// Scans every library again.
#[utoipa::path(
    post,
    path = "/api/v1/libraries/scan",
    tag = "libraries",
    operation_id = "scanLibraries",
    security((), ("bearer" = [])),
    responses(
        (status = 202, description = "Queued"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn scan_all(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, who, peer)?;
    let l = libraries.clone();
    tokio::task::spawn_blocking(move || l.request_scan(None));
    Ok(StatusCode::ACCEPTED)
}

/// Where picking a library folder starts.
///
/// For administrators: the first step of picking a library folder. Without
/// `[folders] roots` in the config these are shortcuts (the home folder,
/// `/media`, `/mnt`, …, and `/`) and any folder may be picked but those of
/// the system, hidden ones and the server's own data; with it, the
/// configured roots only.
#[utoipa::path(
    get,
    path = "/api/v1/folders/roots",
    tag = "libraries",
    operation_id = "folderRoots",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The roots", body = FolderRoots),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn roots(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
) -> Result<Json<FolderRoots>, AuthError> {
    admin(&auth, who, peer)?;
    tokio::task::spawn_blocking(move || {
        let all = libraries.shortcuts();
        // An empty `/media` or `/srv` is no place to look (SRV-026); checked
        // every time, a disk may be plugged in later.
        let mut shown: Vec<&PathBuf> = all
            .iter()
            .filter(|r| r.parent().is_none() || !is_empty_dir(r))
            .filter(|r| r.parent().is_none() || libraries.is_offered(r))
            .collect();
        if shown.is_empty() {
            shown = all.iter().collect();
        }
        Json(FolderRoots {
            roots: shown
                .into_iter()
                .map(|r| {
                    let name = r
                        .file_name()
                        .map_or_else(|| r.to_string_lossy(), |n| n.to_string_lossy());
                    FolderEntry {
                        real_path: libraries.real_name(r),
                        ..FolderEntry::new(name.into_owned(), r)
                    }
                })
                .collect(),
            container: libraries.inner.container,
            // Asked every time: the disk may have come back.
            not_there: not_there(&libraries.inner.written)
                .iter()
                .map(|f| f.to_string_lossy().into_owned())
                .collect(),
            account: places::account(),
            limited: libraries.inner.named,
            install_command: std::env::var(places::ENV_INSTALL_COMMAND)
                .ok()
                .filter(|c| !c.is_empty()),
        })
    })
    .await
    .map_err(|e| AuthError::Internal(e.to_string()))
}

/// The folders inside a folder.
///
/// For administrators. The path must be inside a root; `..` and links are
/// resolved first, and links leading out of the roots are not listed,
/// neither are hidden folders and folders of the system. A folder the server
/// has no rights to read is listed as `closed`; asking for it answers 403.
#[utoipa::path(
    get,
    path = "/api/v1/folders",
    tag = "libraries",
    operation_id = "listFolders",
    params(FolderQuery),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The folders", body = FolderListing),
        (status = 400, description = "Not an absolute path", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or outside the roots", body = ApiError),
        (status = 404, description = "No such folder", body = ApiError),
    )
)]
pub(crate) async fn folders(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    Query(q): Query<FolderQuery>,
) -> Result<Json<FolderListing>, AuthError> {
    admin(&auth, who, peer)?;
    let listing = tokio::task::spawn_blocking(move || libraries.listing(Path::new(&q.path)))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))??;
    Ok(Json(listing))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tree() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().join("media");
        let outside = tmp.path().join("secret");
        std::fs::create_dir_all(root.join("Movies/Arrival (2016)")).unwrap();
        std::fs::create_dir_all(root.join("TV")).unwrap();
        std::fs::create_dir_all(root.join(".hidden")).unwrap();
        std::fs::write(root.join("file.mkv"), b"x").unwrap();
        std::fs::create_dir_all(&outside).unwrap();
        (tmp, root, outside)
    }

    #[test]
    fn confine_keeps_paths_inside_the_roots() {
        let (_tmp, root, outside) = tree();
        let roots = canonical_roots(std::slice::from_ref(&root));
        let real = std::fs::canonicalize(&root).unwrap();
        assert_eq!(confine(&roots, &root).unwrap(), real);
        assert_eq!(
            confine(&roots, &root.join("Movies/../TV")).unwrap(),
            real.join("TV")
        );
        assert!(matches!(
            confine(&roots, &root.join("../secret")),
            Err(AuthError::Forbidden(_))
        ));
        assert!(matches!(
            confine(&roots, &root.join("..")),
            Err(AuthError::Forbidden(_))
        ));
        assert!(matches!(
            confine(&roots, &outside),
            Err(AuthError::Forbidden(_))
        ));
        assert!(matches!(
            confine(&roots, Path::new("media")),
            Err(AuthError::Invalid(_))
        ));
        assert!(matches!(
            confine(&roots, &root.join("nope")),
            Err(AuthError::NotFound(_))
        ));
    }

    #[cfg(unix)]
    #[test]
    fn links_out_of_the_roots_are_refused_and_not_listed() {
        let (_tmp, root, outside) = tree();
        std::os::unix::fs::symlink(&outside, root.join("escape")).unwrap();
        std::os::unix::fs::symlink(root.join("TV"), root.join("Series")).unwrap();
        let roots = canonical_roots(std::slice::from_ref(&root));
        assert!(matches!(
            confine(&roots, &root.join("escape")),
            Err(AuthError::Forbidden(_))
        ));
        let (dirs, truncated) = list_dirs(&roots, &roots[0]).unwrap();
        assert!(!truncated);
        let names: Vec<_> = dirs.iter().map(|d| d.name.as_str()).collect();
        assert_eq!(
            names,
            ["Movies", "Series", "TV"],
            "no files, hidden or escaping links"
        );
        assert_eq!(
            dirs[1].path,
            roots[0].join("TV").to_string_lossy(),
            "a link inside the roots is listed where it leads"
        );
    }

    /// SRV-033: a folder with a mistake in its name is named, a file is no
    /// folder either, and the good ones are not mentioned.
    #[test]
    fn a_folder_that_is_not_there_is_named() {
        let dir = tempfile::tempdir().unwrap();
        let films = dir.path().join("films");
        std::fs::create_dir(&films).unwrap();
        let file = dir.path().join("list.txt");
        std::fs::write(&file, "x").unwrap();
        let wrong = dir.path().join("fims");
        let named = [films, wrong.clone(), file.clone(), wrong.clone()];
        assert_eq!(not_there(&named), [wrong, file]);
    }

    #[test]
    fn roots_are_canonical_and_not_nested() {
        let (_tmp, root, outside) = tree();
        let roots = canonical_roots(&[
            root.join("Movies"),
            root.clone(),
            root.join("missing"),
            PathBuf::from("relative"),
            outside.clone(),
            root.join("."),
        ]);
        assert_eq!(roots, {
            let mut v = vec![
                std::fs::canonicalize(&root).unwrap(),
                std::fs::canonicalize(&outside).unwrap(),
            ];
            v.sort();
            v
        });
    }

    #[test]
    fn names_are_checked() {
        assert_eq!(clean_name("  Фильмы ").unwrap(), "Фильмы");
        assert!(clean_name("   ").is_err());
        assert!(clean_name("a\nb").is_err());
        assert!(clean_name(&"x".repeat(101)).is_err());
    }

    #[test]
    fn events_have_stable_names() {
        let e = serde_json::to_value(LibraryEvent::ScanDone {
            library_id: Some(1),
            changes: Some(2),
            error: None,
        })
        .unwrap();
        assert_eq!(e["type"], "scan.done");
        assert_eq!(
            serde_json::to_value(LibraryEvent::LibrariesChanged).unwrap()["type"],
            "library.updated"
        );
    }
}
