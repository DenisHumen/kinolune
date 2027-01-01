// SPDX-License-Identifier: MPL-2.0
//! How the catalog reaches the files of a source (LIB-018).
//!
//! The scan, the change watcher and playback read every source through a
//! [`Vfs`] that a [`Connector`] builds from the `sources` row:
//!
//! - [`LocalConnector`] (the default) opens `file://` folders only;
//! - [`SourcesConnector`] opens every kind the source manager knows
//!   (`pa-sources`, NET-011): local folders, SMB shares through libsmb2
//!   and WebDAV collections, with the password from the secret store
//!   (`pa-secrets`). Nothing is mounted; the app never sees the password;
//! - [`PendingConnector`] stands in while the app is starting (UI-076):
//!   its first screen does not wait for the secret store, so a poster or a
//!   film of a network source asked for by then waits here instead.
//!
//! [`SourceOpener`] serves files of any source to the loopback HTTP
//! proxy (`pa-proxy`, NET-007), so players that only take a URL can play
//! network files. A file with an offline copy on the device (NET-019) is
//! served from the copy, and one that is in several places from the next
//! one when a source does not answer (LIB-034, [`crate::ways`]).

use std::collections::{HashMap, VecDeque};
use std::fmt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, RwLock, Weak};
use std::time::{Duration, Instant};

use pa_metadata::cache::{CacheEntry, CacheError, ProviderCache};
use pa_metadata::shared::{AnswerSource, SharedCache};
use pa_vfs::{ByteSource, ErrorKind, LocalFs, Vfs, VfsError, VfsPath};

use crate::any_way::{AnyWay, Patience, Silent};
use crate::drive::{DRIVE_SOURCE, DiscShelf, DriveDisc};
use crate::news::{News, ServerNews};
use crate::{Catalog, DeleteReport, Error, ItemRef, Source};

/// Builds the [`Vfs`] of a source.
///
/// Errors are shown to the user (scan status, Sources screen), so their
/// text names the problem and never a secret. A local folder that is not
/// there must fail with a message starting with `folder not found:` (the
/// app classifies by it).
pub trait Connector: Send + Sync + fmt::Debug {
    /// The file system rooted at `source`'s root. May connect lazily: an
    /// unreachable server can also show up on the first call of the `Vfs`.
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error>;

    /// The music playlists the server of `source` keeps (MUS-012), with
    /// songs as paths of its tree; `None` (the default) for sources that
    /// have none. The scan mirrors them into audio playlists.
    fn server_playlists(
        &self,
        _source: &Source,
    ) -> Result<Option<Vec<pa_sources::ServerPlaylist>>, Error> {
        Ok(None)
    }

    /// What the server of `source` can tell instead of the providers
    /// (SRV-032); `None` (the default) for every other source. Asks nothing
    /// yet.
    fn answers(&self, _source: &Source) -> Option<Arc<dyn AnswerSource>> {
        None
    }

    /// The discs in the drives of the server of `source` (PLAY-020). `None`
    /// (the default): this source has no drives.
    fn discs(&self, _source: &Source) -> Option<Result<Vec<DriveDisc>, Error>> {
        None
    }

    /// Opens a line to the server of `source`, which says when it has
    /// something new (SRV-028). `None` (the default): this source has none
    /// and never will; an error: not now.
    fn news(&self, _source: &Source) -> Option<Result<Box<dyn News>, Error>> {
        None
    }
}

/// The user's own server as a source of answers; connected on the first
/// question.
struct ServerAnswers {
    manager: Arc<pa_sources::SourceManager>,
    source: i64,
}

impl AnswerSource for ServerAnswers {
    fn answers(&self, keys: &[String]) -> Result<HashMap<String, CacheEntry>, CacheError> {
        let lost = |e: String| CacheError(e);
        let fs = self
            .manager
            .kinolune(self.source)
            .map_err(|e| lost(e.to_string()))?;
        let found = fs.client().answers(keys).map_err(|e| lost(e.to_string()))?;
        Ok(found
            .into_iter()
            .map(|a| {
                let entry = CacheEntry {
                    body: a.body,
                    fetched_at: a.fetched_at,
                    expires_at: a.expires_at,
                };
                (a.key, entry)
            })
            .collect())
    }

    fn picture(&self, url: &str) -> Result<Option<Vec<u8>>, CacheError> {
        let lost = |e: String| CacheError(e);
        let fs = self
            .manager
            .kinolune(self.source)
            .map_err(|e| lost(e.to_string()))?;
        // Away from home through a relay the provider is nearer.
        if fs.client().route().is_some_and(|r| r.relayed()) {
            return Ok(None);
        }
        fs.client().picture(url).map_err(|e| lost(e.to_string()))
    }
}

/// A local folder source, or the error the scan reports for it.
fn local(source: &Source) -> Result<Arc<dyn Vfs>, Error> {
    let Some(root) = &source.local_root else {
        return Err(Error::Io(format!("not a local folder: {}", source.uri)));
    };
    if !root.is_dir() {
        // Offline drive, unmounted disk: the scan keeps the items.
        return Err(Error::Io(format!("folder not found: {}", root.display())));
    }
    Ok(Arc::new(LocalFs::new(root)?))
}

/// Local folders only: network sources fail with an `unsupported` error.
#[derive(Debug, Clone, Copy, Default)]
pub struct LocalConnector;

impl Connector for LocalConnector {
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        if source.local_root.is_some() {
            return local(source);
        }
        Err(Error::Io(format!(
            "{}: unsupported: no connection for {} sources here",
            source.name, source.kind
        )))
    }
}

/// Every source kind through [`pa_sources::SourceManager::connect`].
#[derive(Debug, Clone)]
pub struct SourcesConnector {
    manager: Arc<pa_sources::SourceManager>,
}

impl SourcesConnector {
    /// Connects through `manager`, which must work on the same library
    /// database as the catalog (the source ids are shared).
    #[must_use]
    pub fn new(manager: Arc<pa_sources::SourceManager>) -> Self {
        Self { manager }
    }
}

impl Connector for SourcesConnector {
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        if source.local_root.is_some() {
            return local(source);
        }
        self.manager
            .connect(source.id)
            .map(Arc::from)
            .map_err(|e| Error::Io(e.to_string()))
    }

    fn server_playlists(
        &self,
        source: &Source,
    ) -> Result<Option<Vec<pa_sources::ServerPlaylist>>, Error> {
        if source.local_root.is_some() {
            return Ok(None);
        }
        self.manager
            .server_playlists(source.id)
            .map_err(|e| Error::Io(e.to_string()))
    }

    fn answers(&self, source: &Source) -> Option<Arc<dyn AnswerSource>> {
        (source.kind == "kinolune").then(|| {
            Arc::new(ServerAnswers {
                manager: Arc::clone(&self.manager),
                source: source.id,
            }) as Arc<dyn AnswerSource>
        })
    }

    fn news(&self, source: &Source) -> Option<Result<Box<dyn News>, Error>> {
        (source.kind == "kinolune").then(|| {
            let lost = |e: String| Error::Io(e);
            // At home or away, as the files go (SRV-013).
            let fs = self
                .manager
                .kinolune(source.id)
                .map_err(|e| lost(e.to_string()))?;
            let events = fs.client().events().map_err(|e| lost(e.to_string()))?;
            Ok(Box::new(ServerNews::new(events, fs)) as Box<dyn News>)
        })
    }

    fn discs(&self, source: &Source) -> Option<Result<Vec<DriveDisc>, Error>> {
        (source.kind == "kinolune").then(|| {
            let lost = |e: String| Error::Io(e);
            let fs = self
                .manager
                .kinolune(source.id)
                .map_err(|e| lost(e.to_string()))?;
            let discs = fs.client().discs().map_err(|e| lost(e.to_string()))?;
            Ok(discs
                .into_iter()
                .filter_map(crate::drive::of_server)
                .collect())
        })
    }
}

/// Local folders at once; anything else waits for the connector that
/// [`settle`](Self::settle) brings, for `wait` at most (UI-076).
#[derive(Debug)]
pub struct PendingConnector {
    settled: Mutex<Option<Arc<dyn Connector>>>,
    changed: Condvar,
    wait: Duration,
}

impl PendingConnector {
    /// How long the app's own start may take to open the secret store: the
    /// keychain has deadlines of a few seconds (CORE-007).
    pub const WAIT: Duration = Duration::from_secs(10);

    /// A connector that lets network sources wait for `wait`.
    #[must_use]
    pub fn new(wait: Duration) -> Self {
        Self {
            settled: Mutex::new(None),
            changed: Condvar::new(),
            wait,
        }
    }

    /// Everything that waits, and every later call, goes to `connector`.
    pub fn settle(&self, connector: Arc<dyn Connector>) {
        *self.settled.lock().unwrap_or_else(|e| e.into_inner()) = Some(connector);
        self.changed.notify_all();
    }

    fn settled(&self) -> Arc<dyn Connector> {
        self.settled_yet()
            .unwrap_or_else(|| Arc::new(LocalConnector))
    }

    /// `None`: the wait is over and nothing came.
    fn settled_yet(&self) -> Option<Arc<dyn Connector>> {
        let guard = self.settled.lock().unwrap_or_else(|e| e.into_inner());
        let (guard, _) = self
            .changed
            .wait_timeout_while(guard, self.wait, |c| c.is_none())
            .unwrap_or_else(|e| e.into_inner());
        guard.clone()
    }
}

impl Connector for PendingConnector {
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        if source.local_root.is_some() {
            return local(source);
        }
        self.settled().connect(source)
    }

    fn server_playlists(
        &self,
        source: &Source,
    ) -> Result<Option<Vec<pa_sources::ServerPlaylist>>, Error> {
        if source.local_root.is_some() {
            return Ok(None);
        }
        self.settled().server_playlists(source)
    }

    fn answers(&self, source: &Source) -> Option<Arc<dyn AnswerSource>> {
        // Asked of every source after every scan: only the user's own server
        // is worth the wait.
        if source.kind != "kinolune" {
            return None;
        }
        self.settled().answers(source)
    }

    fn news(&self, source: &Source) -> Option<Result<Box<dyn News>, Error>> {
        if source.kind != "kinolune" {
            return None;
        }
        match self.settled_yet() {
            Some(c) => c.news(source),
            None => Some(Err(Error::Io("the secret store is not open yet".into()))),
        }
    }

    fn discs(&self, source: &Source) -> Option<Result<Vec<DriveDisc>, Error>> {
        if source.kind != "kinolune" {
            return None;
        }
        self.settled().discs(source)
    }
}

impl Catalog {
    /// `own`, asking the user's own servers before a provider (SRV-032).
    /// Without such a server `own` itself.
    pub fn shared_answers(&self, own: Arc<dyn ProviderCache>) -> Arc<dyn ProviderCache> {
        let connector = self.connector();
        let servers: Vec<_> = self
            .sources()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| connector.answers(s))
            .collect();
        if servers.is_empty() {
            return own;
        }
        Arc::new(SharedCache::new(own, servers))
    }

    /// Replaces how sources are reached (default: [`LocalConnector`]).
    pub fn set_connector(&self, connector: Arc<dyn Connector>) {
        *self
            .connector
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = connector;
    }

    /// The current connector.
    #[must_use]
    pub fn connector(&self) -> Arc<dyn Connector> {
        Arc::clone(
            &self
                .connector
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner),
        )
    }

    /// The file system of source `source_id`, through the connector.
    pub fn connect(&self, source_id: i64) -> Result<Arc<dyn Vfs>, Error> {
        let source = crate::sources::get(&self.lock(), source_id)?
            .ok_or_else(|| Error::NotFound(format!("source {source_id}")))?;
        self.connector().connect(&source)
    }
}

/// Opens a media file of a source for playing or probing: the file
/// itself, or for a `.strm` file (NET-018) the remote file of the link it
/// holds (checked under `pa_vfs_http::LinkPolicy::local_file`: the LAN
/// and the Internet, never this device).
pub fn open_media(vfs: &dyn Vfs, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
    let file = vfs.open(path)?;
    if path.file_name().is_some_and(pa_vfs_http::is_strm) {
        return Ok(Box::new(pa_vfs_http::open_strm(file.as_ref())?));
    }
    Ok(file)
}

/// Files recently opened by [`SourceOpener`], kept for the next ranges.
const OPEN_FILES: usize = 4;

/// A kept file nobody reads for this long is closed: an SMB server refuses
/// to delete a file while the app has it open, and a closed player does not
/// say goodbye (BUG-204). Long enough for the range requests of one seek.
const FILE_IDLE: Duration = Duration::from_secs(5);

/// A disc image is slower to open again: it is kept this many times longer.
const IMAGE_IDLE_FACTOR: u32 = 12;

/// A file handed out by [`SourceOpener`]. It can be taken back
/// ([`SourceOpener::close_files`]): the readers then get
/// [`ErrorKind::NotFound`] and the file on the source is closed.
#[derive(Debug)]
pub(crate) struct Lent {
    size: u64,
    file: RwLock<Option<Arc<dyn ByteSource>>>,
    last_read: Mutex<Instant>,
    /// The source does not have it any more: the next one who wants it opens
    /// it anew (a segment of a film whose server was restarted, BUG-802).
    gone: AtomicBool,
}

impl Lent {
    fn new(file: Box<dyn ByteSource>) -> Self {
        Self {
            size: file.size(),
            file: RwLock::new(Some(Arc::from(file))),
            last_read: Mutex::new(Instant::now()),
            gone: AtomicBool::new(false),
        }
    }

    fn file(&self) -> Option<Arc<dyn ByteSource>> {
        self.file.read().unwrap_or_else(|e| e.into_inner()).clone()
    }

    fn touch(&self) {
        *self.last_read.lock().unwrap_or_else(|e| e.into_inner()) = Instant::now();
    }

    fn idle(&self) -> Duration {
        let last = *self.last_read.lock().unwrap_or_else(|e| e.into_inner());
        last.elapsed()
    }

    /// [`take_back`](Self::take_back) was called.
    pub(crate) fn is_taken_back(&self) -> bool {
        self.file().is_none()
    }

    fn take_back(&self) {
        let file = self.file.write().unwrap_or_else(|e| e.into_inner()).take();
        drop(file);
    }
}

impl ByteSource for Lent {
    fn size(&self) -> u64 {
        self.size
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let file = self
            .file()
            .ok_or_else(|| VfsError::new(ErrorKind::NotFound, "the file is being deleted"))?;
        let r = file.read_at(offset, buf);
        if let Err(e) = &r
            && !matches!(e.kind(), ErrorKind::Unavailable | ErrorKind::TimedOut)
        {
            self.gone.store(true, Ordering::Relaxed);
        }
        self.touch();
        r
    }

    fn hint_random_access(&self) {
        if let Some(f) = self.file() {
            f.hint_random_access();
        }
    }
}

/// Serves `<source id>/<path inside the source>` to the loopback proxy
/// (`pa-proxy`): a player seeking in a network file sends a new range
/// request every time, so connections and open files are reused.
///
/// A source that fails is connected again on the next request (the share
/// came back, the password changed).
#[derive(Clone)]
pub struct SourceOpener {
    catalog: Arc<Catalog>,
    state: Arc<Mutex<OpenerState>>,
    idle: Duration,
    patience: Patience,
    /// The discs in the drives of this computer (PLAY-020).
    discs: Arc<RwLock<Option<Arc<DiscShelf>>>>,
}

#[derive(Default)]
struct OpenerState {
    vfs: HashMap<i64, Arc<dyn Vfs>>,
    files: VecDeque<(i64, VfsPath, Arc<Lent>)>,
    /// Disc images opened as file systems (PLAY-017).
    images: VecDeque<(i64, VfsPath, Arc<pa_vfs::iso::IsoFs>)>,
    /// Every file handed out and still held by somebody.
    lent: Vec<(i64, VfsPath, Weak<Lent>)>,
    /// Being deleted: not opened again meanwhile.
    closed: Vec<(i64, VfsPath)>,
    /// A thread closes idle files while there are any.
    sweeping: bool,
    /// Sources whose files were read from elsewhere lately (LIB-034).
    silent: Silent,
}

impl OpenerState {
    fn lent(&self, id: i64, path: &VfsPath) -> Option<Arc<Lent>> {
        self.lent
            .iter()
            .filter(|(s, p, _)| *s == id && p == path)
            .find_map(|(_, _, f)| f.upgrade())
    }

    fn is_closed(&self, id: i64, path: &VfsPath) -> bool {
        self.closed
            .iter()
            .any(|(s, p)| *s == id && is_at_or_below(path, p))
    }

    /// Takes the files nobody reads any more out of the cache.
    fn take_idle(&mut self, idle: Duration) -> Dropped {
        let (files, kept) = std::mem::take(&mut self.files)
            .into_iter()
            .partition(|(_, _, f)| Arc::strong_count(f) == 1 && f.idle() >= idle);
        self.files = kept;
        let image_idle = idle * IMAGE_IDLE_FACTOR;
        let (images, kept) = std::mem::take(&mut self.images)
            .into_iter()
            .partition(|(s, p, _)| self.lent(*s, p).is_none_or(|f| f.idle() >= image_idle));
        self.images = kept;
        self.lent.retain(|(_, _, f)| f.strong_count() > 0);
        Dropped {
            _files: files,
            _images: images,
        }
    }
}

/// Taken out of the cache, to be closed without holding its lock.
struct Dropped {
    _files: VecDeque<(i64, VfsPath, Arc<Lent>)>,
    _images: VecDeque<(i64, VfsPath, Arc<pa_vfs::iso::IsoFs>)>,
}

/// The film of a path that names a copy the own server made or makes of it
/// (`/.kinolune-optimized/4000/…`, `/.kinolune-live/4000-d/…/3.m4s`): what a
/// profile may see is decided by the film.
fn film_behind(path: &VfsPath) -> VfsPath {
    let film = |dir: &str, piece: bool| {
        let rest = path.as_str().strip_prefix('/')?.strip_prefix(dir)?;
        let (_, film) = rest.strip_prefix('/')?.split_once('/')?;
        let film = if piece {
            film.rsplit_once('/')?.0
        } else {
            film
        };
        VfsPath::parse(&format!("/{film}")).ok()
    };
    film(".kinolune-optimized", false)
        .or_else(|| film(".kinolune-live", true))
        .unwrap_or_else(|| path.clone())
}

fn is_at_or_below(path: &VfsPath, dir: &VfsPath) -> bool {
    path.as_str()
        .strip_prefix(dir.as_str())
        .is_some_and(|rest| rest.is_empty() || rest.starts_with('/'))
}

/// Closes the idle files of an opener until none is kept.
fn sweep(state: &Weak<Mutex<OpenerState>>, idle: Duration) {
    loop {
        std::thread::sleep(idle / 5);
        let Some(state) = state.upgrade() else { return };
        let mut st = state.lock().unwrap_or_else(|e| e.into_inner());
        let dropped = st.take_idle(idle);
        let done = st.files.is_empty() && st.images.is_empty();
        st.sweeping = !done;
        drop(st);
        drop(dropped);
        if done {
            return;
        }
    }
}

/// Files kept closed by [`SourceOpener::close_files`] until this is dropped.
#[must_use = "the files may be opened again as soon as this is dropped"]
pub struct ClosedFiles {
    state: Arc<Mutex<OpenerState>>,
    files: Vec<(i64, VfsPath)>,
}

impl fmt::Debug for ClosedFiles {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_tuple("ClosedFiles").field(&self.files).finish()
    }
}

impl Drop for ClosedFiles {
    fn drop(&mut self) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        for file in &self.files {
            if let Some(i) = st.closed.iter().position(|c| c == file) {
                st.closed.swap_remove(i);
            }
        }
    }
}

/// Disc images kept open by [`SourceOpener`].
const OPEN_IMAGES: usize = 2;

impl fmt::Debug for SourceOpener {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SourceOpener").finish_non_exhaustive()
    }
}

impl SourceOpener {
    /// An opener over the sources of `catalog`.
    #[must_use]
    pub fn new(catalog: Arc<Catalog>) -> Self {
        Self {
            catalog,
            state: Arc::new(Mutex::new(OpenerState::default())),
            idle: FILE_IDLE,
            patience: Patience::default(),
            discs: Arc::default(),
        }
    }

    /// Serves the discs of `shelf` as source
    /// [`DRIVE_SOURCE`](crate::drive::DRIVE_SOURCE).
    pub fn set_discs(&self, shelf: Arc<DiscShelf>) {
        *self.discs.write().unwrap_or_else(|e| e.into_inner()) = Some(shelf);
    }

    pub(crate) fn discs(&self) -> Option<Arc<DiscShelf>> {
        self.discs.read().unwrap_or_else(|e| e.into_inner()).clone()
    }

    /// Closes a file nobody reads after `idle` instead of the default 5 s.
    #[must_use]
    pub fn with_idle(mut self, idle: Duration) -> Self {
        self.idle = idle;
        self
    }

    /// How long a source may take to open a file and to answer a read before
    /// the same file is taken from another source (default 4 s and 10 s).
    #[must_use]
    pub fn with_patience(mut self, open: Duration, read: Duration) -> Self {
        self.patience = Patience { open, read };
        self
    }

    fn state(&self) -> std::sync::MutexGuard<'_, OpenerState> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub(crate) fn is_silent(&self, source: i64) -> bool {
        self.state().silent.is(source)
    }

    pub(crate) fn went_silent(&self, source: i64) {
        self.state().silent.failed(source);
    }

    pub(crate) fn answered(&self, source: i64) {
        self.state().silent.answered(source);
    }

    /// Closes the files at or below `paths` of source `id`, whoever reads
    /// them (the player, previews, skip marks), and keeps them closed until
    /// the result is dropped (BUG-204).
    pub fn close_files(&self, id: i64, paths: &[VfsPath]) -> ClosedFiles {
        let hit = |s: i64, p: &VfsPath| s == id && paths.iter().any(|x| is_at_or_below(p, x));
        let closed: Vec<_> = paths.iter().map(|p| (id, p.clone())).collect();
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.closed.extend(closed.iter().cloned());
        let lent: Vec<Arc<Lent>> = st
            .lent
            .iter()
            .filter(|(s, p, _)| hit(*s, p))
            .filter_map(|(_, _, f)| f.upgrade())
            .collect();
        st.files.retain(|(s, p, _)| !hit(*s, p));
        st.images.retain(|(s, p, _)| !hit(*s, p));
        drop(st);
        for f in &lent {
            f.take_back();
        }
        ClosedFiles {
            state: Arc::clone(&self.state),
            files: closed,
        }
    }

    /// [`Catalog::delete_items`] for an app that plays files: closes what it
    /// has open of the deleted files first, or an SMB server refuses the
    /// delete because of the app itself (BUG-204).
    pub fn delete_items(&self, items: &[ItemRef], permanent: bool) -> Result<DeleteReport, Error> {
        self.catalog
            .delete_items_with(items.into(), permanent, |id, plan| {
                let paths: Vec<_> = plan.entries.iter().map(|e| e.path.clone()).collect();
                self.close_files(id, &paths)
            })
    }

    /// Registers an open file, so that it can be taken back. Not when a
    /// delete of it began while it was being opened.
    fn lend(
        &self,
        id: i64,
        path: &VfsPath,
        file: Box<dyn ByteSource>,
    ) -> pa_vfs::Result<Arc<Lent>> {
        let lent = Arc::new(Lent::new(file));
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if st.is_closed(id, path) {
            drop(st);
            return Err(being_deleted(path));
        }
        st.lent.retain(|(_, _, f)| f.strong_count() > 0);
        st.lent.push((id, path.clone(), Arc::downgrade(&lent)));
        Ok(lent)
    }

    /// How a background reader of source `id` goes on beside a film
    /// (BUG-750): the analysis of intros.
    #[must_use]
    pub fn pace(&self, id: i64) -> pa_sources::film_first::Pace {
        let local = pa_library::open(self.catalog.path())
            .map_err(Error::from)
            .and_then(|conn| crate::sources::is_local(&conn, id))
            .unwrap_or(false);
        pa_sources::film_first::heavy(id, local)
    }

    /// A handle of `path` of its own, for a reader that seeks a lot next to
    /// the player (trickplay): not shared and not kept.
    pub fn open_own(&self, id: i64, path: &VfsPath) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        let file = self.vfs(id)?.open(path)?;
        Ok(self.lend(id, path, file)?)
    }

    fn start_sweep(&self, st: &mut OpenerState) {
        if st.sweeping {
            return;
        }
        let state = Arc::downgrade(&self.state);
        let idle = self.idle;
        st.sweeping = std::thread::Builder::new()
            .name("pa-open-files".into())
            .spawn(move || sweep(&state, idle))
            .is_ok();
    }

    /// The proxy resource of a file: `<source id>/<path>` (not encoded).
    #[must_use]
    pub fn resource(source_id: i64, path: &VfsPath) -> String {
        format!("{source_id}{}", path.as_str())
    }

    pub(crate) fn catalog(&self) -> &Catalog {
        &self.catalog
    }

    pub(crate) fn cached_image(&self, id: i64, image: &VfsPath) -> Option<Arc<pa_vfs::iso::IsoFs>> {
        let st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.images
            .iter()
            .find(|(s, p, _)| *s == id && p == image)
            .map(|(_, _, fs)| Arc::clone(fs))
    }

    pub(crate) fn keep_image(&self, id: i64, image: &VfsPath, fs: Arc<pa_vfs::iso::IsoFs>) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.images.retain(|(s, p, _)| !(*s == id && p == image));
        if st.is_closed(id, image) {
            return;
        }
        st.images.push_front((id, image.clone(), fs));
        st.images.truncate(OPEN_IMAGES);
        self.start_sweep(&mut st);
    }

    /// Opens `path` of source `id`, reusing a recent open of the same file.
    /// A file the active profile may not see (LIB-012) is not found. A
    /// path into a disc image (`Film.iso/BDMV/STREAM/00010.m2ts`) opens
    /// the file inside the image (PLAY-017).
    ///
    /// A file that is in several places (LIB-034) is read from `id` while it
    /// answers, then from the next best source.
    pub fn open_file(&self, id: i64, path: &VfsPath) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        if id == DRIVE_SOURCE {
            return self.open_in_drive(path);
        }
        if let Some(song) = crate::items::embedded_cover_of(path.as_str()) {
            return self.open_cover(id, &VfsPath::parse(song)?);
        }
        if let Some((image, inner)) = pa_vfs::iso::split_image_path(path) {
            return Ok(Arc::from(self.image(id, &image)?.open(&inner)?));
        }
        let allowed = self
            .catalog
            .may_open(id, film_behind(path).as_str())
            .map_err(|e| VfsError::new(ErrorKind::Unavailable, e.to_string()))?;
        if !allowed {
            return Err(VfsError::new(ErrorKind::NotFound, "not in this profile"));
        }
        // NET-019: a downloaded copy plays without the network.
        if let Ok(Some(file)) = self.catalog.open_offline(id, path) {
            return Ok(Arc::from(file));
        }
        // What a `.strm` file holds is another file.
        let others = if path.file_name().is_some_and(pa_vfs_http::is_strm) {
            Vec::new()
        } else {
            self.catalog.other_ways(id, path).unwrap_or_default()
        };
        if others.is_empty() || self.state().is_closed(id, path) {
            return Ok(self.open_way(id, path)?);
        }
        for (source, path) in &others {
            if let Ok(Some(file)) = self.catalog.open_offline(*source, path) {
                return Ok(Arc::from(file));
            }
        }
        let mut ways = vec![(id, path.clone())];
        ways.extend(others);
        Ok(Arc::new(AnyWay::open(self.clone(), ways, self.patience)?))
    }

    /// The picture inside a song (BUG-766). Who may not open the song does
    /// not see its picture either.
    fn open_cover(&self, id: i64, song: &VfsPath) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        let file = self.open_file(id, song)?;
        match pa_scanner::embedded_art(Box::new(file), song) {
            Ok(Some(art)) => Ok(Arc::new(Cover(art.data))),
            Err(pa_scanner::TagError::Vfs(e)) => Err(e),
            Ok(None) | Err(_) => Err(VfsError::new(
                ErrorKind::NotFound,
                format!("{song}: no picture inside"),
            )),
        }
    }

    /// `/<disc id>/BDMV/STREAM/00010.m2ts` of a disc in a drive.
    fn open_in_drive(&self, path: &VfsPath) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        let gone = || VfsError::new(ErrorKind::NotFound, "no disc in the drive");
        let (disc, file) = path
            .as_str()
            .trim_start_matches('/')
            .split_once('/')
            .ok_or_else(gone)?;
        self.discs()
            .ok_or_else(gone)?
            .open(disc, &VfsPath::parse(file)?)
    }

    /// The file `path` of source `id` itself, reusing a recent open of it.
    pub(crate) fn open_way(&self, id: i64, path: &VfsPath) -> pa_vfs::Result<Arc<Lent>> {
        let (cached_vfs, gone) = {
            let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if st.is_closed(id, path) {
                return Err(being_deleted(path));
            }
            let (gone, kept): (VecDeque<_>, _) = std::mem::take(&mut st.files)
                .into_iter()
                .partition(|(_, _, f)| f.gone.load(Ordering::Relaxed));
            st.files = kept;
            if let Some((_, _, f)) = st.files.iter().find(|(s, p, _)| *s == id && p == path) {
                f.touch();
                return Ok(Arc::clone(f));
            }
            (st.vfs.get(&id).cloned(), gone)
        };
        // Closed without holding the lock.
        drop(gone);
        let opened = match cached_vfs {
            Some(vfs) => match open_media(vfs.as_ref(), path) {
                Ok(f) => Ok(f),
                // A stale connection: connect once more below.
                Err(e) if e.kind() == ErrorKind::NotFound => Err(e),
                // A refused or broken link of a `.strm` file stays so.
                Err(e) if is_link_error(&e, path) => Err(e),
                Err(_) => open_media(self.fresh(id)?.as_ref(), path),
            },
            None => open_media(self.fresh(id)?.as_ref(), path),
        };
        let file = self.lend(id, path, opened?)?;
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if !st.is_closed(id, path) {
            st.files.push_front((id, path.clone(), Arc::clone(&file)));
            st.files.truncate(OPEN_FILES);
            self.start_sweep(&mut st);
        }
        Ok(file)
    }

    /// The connection to source `id` (cached, else a new one): for files
    /// next to a media file, such as trickplay previews (PLAY-009).
    pub fn vfs(&self, id: i64) -> pa_vfs::Result<Arc<dyn Vfs>> {
        let cached = {
            let st = self.state.lock().unwrap_or_else(|e| e.into_inner());
            st.vfs.get(&id).cloned()
        };
        match cached {
            Some(vfs) => Ok(vfs),
            None => self.fresh(id),
        }
    }

    fn fresh(&self, id: i64) -> pa_vfs::Result<Arc<dyn Vfs>> {
        let vfs = self.catalog.connect(id).map_err(|e| match e {
            Error::NotFound(m) => VfsError::new(ErrorKind::NotFound, m),
            e => VfsError::new(ErrorKind::Unavailable, e.to_string()),
        })?;
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.vfs.insert(id, Arc::clone(&vfs));
        st.files.retain(|(s, _, _)| *s != id);
        st.images.retain(|(s, _, _)| *s != id);
        Ok(vfs)
    }

    /// Forgets cached connections and open files (sources changed).
    pub fn reset(&self) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.vfs.clear();
        st.files.clear();
        st.images.clear();
    }
}

/// A picture read out of a song.
struct Cover(Vec<u8>);

impl fmt::Debug for Cover {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Cover({} bytes)", self.0.len())
    }
}

impl ByteSource for Cover {
    fn size(&self) -> u64 {
        self.0.len() as u64
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let rest = usize::try_from(offset)
            .ok()
            .and_then(|at| self.0.get(at..))
            .unwrap_or_default();
        let n = rest.len().min(buf.len());
        buf[..n].copy_from_slice(&rest[..n]);
        Ok(n)
    }
}

fn being_deleted(path: &VfsPath) -> VfsError {
    VfsError::new(ErrorKind::NotFound, format!("{path}: being deleted"))
}

/// A `.strm` link that the policy refused or that holds no link: a new
/// connection to the source would not change it.
fn is_link_error(e: &VfsError, path: &VfsPath) -> bool {
    path.file_name().is_some_and(pa_vfs_http::is_strm)
        && matches!(
            e.kind(),
            ErrorKind::PermissionDenied | ErrorKind::InvalidPath | ErrorKind::Unsupported
        )
}

impl pa_proxy::Opener for SourceOpener {
    fn open(&self, resource: &str) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        let (id, path) = resource
            .split_once('/')
            .ok_or_else(|| VfsError::new(ErrorKind::InvalidPath, "no source id"))?;
        let id: i64 = id
            .parse()
            .map_err(|_| VfsError::new(ErrorKind::InvalidPath, "bad source id"))?;
        self.open_file(id, &VfsPath::parse(path)?)
    }
}

#[cfg(test)]
mod gone_tests {
    use super::*;

    #[derive(Debug)]
    struct Fails(ErrorKind);
    impl ByteSource for Fails {
        fn size(&self) -> u64 {
            3
        }
        fn read_at(&self, _: u64, _: &mut [u8]) -> pa_vfs::Result<usize> {
            Err(VfsError::new(self.0, "no"))
        }
    }

    /// BUG-802: a segment whose server was restarted is not kept, one that
    /// waits for the network is: what arrived of it is not asked for twice.
    #[test]
    fn only_what_the_source_lost_is_opened_anew() {
        let gone = |kind| {
            let file = Lent::new(Box::new(Fails(kind)));
            file.read_at(0, &mut [0; 3]).unwrap_err();
            file.gone.load(Ordering::Relaxed)
        };
        assert!(gone(ErrorKind::NotFound));
        assert!(gone(ErrorKind::AuthenticationFailed));
        assert!(!gone(ErrorKind::Unavailable));
        assert!(!gone(ErrorKind::TimedOut));
    }
}
