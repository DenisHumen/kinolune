// SPDX-License-Identifier: MPL-2.0
//! The change watcher of the library (LIB-005).
//!
//! [`LibraryWatcher`] follows the auto-scan sources of a [`Catalog`]
//! ([`Source::auto_scan`](crate::Source::auto_scan)) on a background
//! thread and keeps the library in step with them:
//!
//! - **Local folders** are watched with the OS notification API through
//!   the `notify` crate (inotify on Linux and Android, FSEvents on macOS,
//!   ReadDirectoryChangesW on Windows). Events are debounced: a folder is
//!   rescanned once its events have been quiet for
//!   [`WatchOptions::debounce`], and at the latest
//!   [`WatchOptions::max_delay`] after the first one, so a long copy still
//!   shows up while it runs. Where the OS says that a file was closed after
//!   writing (Linux, Android), a file that only grows waits for that, at
//!   most [`WatchOptions::writing_delay`] (BUG-873). Only the
//!   folders that changed are rescanned
//!   ([`Catalog::rescan_folders`]); a burst touching more than
//!   [`WatchOptions::max_folders`] folders, an event queue overflow or a
//!   change at the source root rescans the whole source.
//! - **Network sources** (SMB, WebDAV; read through `pa-vfs`, LIB-018)
//!   send no change events, so they are rescanned on a timer
//!   ([`WatchOptions::network_interval`]). A local folder that cannot be
//!   watched (inotify watch limit, a network file system) falls back to
//!   the timer too. Hidden folders, and folders this program may not read
//!   (somebody else's trash), are not watched on Linux and Android: the
//!   scan does not see them either (BUG-897).
//! - On start every followed source is scanned once
//!   ([`WatchOptions::scan_on_start`]): changes made while the app was
//!   closed come in at once. Without it, sources a scan still owes work
//!   ([`Catalog::sources_to_finish`]: the last scan was killed, videos
//!   wait for recognition) are scanned anyway (LIB-024).
//! - The user's own server says itself when it has something new
//!   (SRV-028, [`Connector::news`](crate::Connector::news)): the watcher
//!   listens to it all the time and rescans the source then.
//! - [`LibraryWatcher::check_now`] scans every followed source not checked
//!   for a while at once: the app calls it when it comes back to the
//!   foreground and when the network returns (LIB-024, ADR-0097).
//!
//! Each rescan is reported as a [`WatchEvent`]; the app refreshes its views
//! on it. Rescans are serialized with [`Catalog::scan`].
//! [`LibraryWatcher::stop`] cancels a running rescan and waits for the
//! thread. Dropping the watcher cancels it too, but does not wait for a
//! server that does not answer (BUG-975).

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use notify::event::{AccessKind, AccessMode, EventKind, MetadataKind, ModifyKind};
use pa_scanner::CancelToken;
use pa_vfs::VfsPath;

use crate::news::{Heard, Pauses};
use crate::scan::{RescanReport, ScanPhase};
use crate::watch_tree::TreeWatcher;
use crate::{Catalog, Connector, Error, Source};

/// How a [`LibraryWatcher`] runs.
#[derive(Debug, Clone)]
pub struct WatchOptions {
    /// Quiet time after the last event of a folder before it is rescanned.
    pub debounce: Duration,
    /// Longest wait after the first event of a burst.
    pub max_delay: Duration,
    /// Longest wait for a file that is still being written, where the OS
    /// tells when it is closed: a film copied for twenty minutes is not read
    /// again every [`max_delay`](Self::max_delay).
    pub writing_delay: Duration,
    /// Rescan interval of network sources and of folders that cannot be
    /// watched. `None`: no timer, only [`scan_on_start`](Self::scan_on_start).
    pub network_interval: Option<Duration>,
    /// Scan every followed source when the watcher starts.
    pub scan_on_start: bool,
    /// More changed folders than this in one burst: the whole source is
    /// rescanned instead.
    pub max_folders: usize,
}

impl Default for WatchOptions {
    fn default() -> Self {
        Self {
            debounce: Duration::from_millis(1000),
            max_delay: Duration::from_secs(3),
            writing_delay: Duration::from_secs(60),
            network_interval: Some(Duration::from_secs(15 * 60)),
            scan_on_start: true,
            max_folders: 32,
        }
    }
}

/// How a source is followed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WatchMode {
    /// OS change notifications.
    Events,
    /// Rescans on [`WatchOptions::network_interval`].
    Timer,
}

/// A source the watcher follows.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WatchedSource {
    pub source_id: i64,
    /// Local path of the root of a local folder source; `None` for a
    /// network source.
    pub root: Option<PathBuf>,
    pub mode: WatchMode,
}

/// Why the watcher rescanned a source (LIB-024; diagnostics).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WatchReason {
    /// The watcher started ([`WatchOptions::scan_on_start`]).
    Start,
    /// The timer of a network source or of an unwatchable folder.
    Timer,
    /// Change notifications of a local folder.
    Changes,
    /// [`LibraryWatcher::check_now`] (foreground, network back).
    Check,
    /// The server of the source said that it has something new (SRV-028).
    News,
    /// Nothing was scanned: a disc was put into a drive of the server of the
    /// source or taken out, or the line to the server has just opened
    /// (PLAY-020).
    Discs,
    /// The last scan of the source never finished, or videos wait for
    /// recognition.
    Unfinished,
    /// Nothing was rescanned: films came from another device (BUG-725),
    /// without posters and descriptions yet.
    Ready,
}

/// A rescan done by the watcher.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WatchEvent {
    pub source_id: i64,
    /// Why it ran.
    pub reason: WatchReason,
    /// The whole source was scanned (start, timer, overflow, many folders).
    pub full: bool,
    /// Rescanned folders, relative to the source root (empty if `full`).
    pub folders: Vec<String>,
    /// What changed (incremental rescans only; zero after a full scan).
    pub report: RescanReport,
    /// Why the rescan or the watch failed (no secrets).
    pub error: Option<String>,
}

impl WatchEvent {
    fn new(source_id: i64, full: bool, reason: WatchReason) -> Self {
        Self {
            source_id,
            reason,
            full,
            folders: Vec::new(),
            report: RescanReport::default(),
            error: None,
        }
    }

    /// Whether the library may have changed: a full scan, or a rescan that
    /// found changes.
    #[must_use]
    pub fn may_have_changed(&self) -> bool {
        self.full || self.report.has_changes()
    }
}

/// Callback of the watcher, called on its thread.
pub type WatchCallback = Box<dyn FnMut(WatchEvent) + Send>;

enum Msg {
    Fs(notify::Result<notify::Event>),
    /// Scan the sources not scanned for this long.
    Check(Duration),
    /// Scan this source.
    CheckSource(i64),
    /// The server of this source has something new.
    News(i64),
    /// A disc was put into a drive of this source's server or taken out.
    Discs(i64),
    /// Films came from another device.
    Ready,
    Stop,
}

/// Follows the auto-scan sources of a catalog; see the [module docs](self).
pub struct LibraryWatcher {
    tx: Sender<Msg>,
    cancel: CancelToken,
    /// Ends the threads that listen to servers. Nobody waits for them: one
    /// may be in the middle of connecting.
    deaf: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
    sources: Vec<WatchedSource>,
}

impl std::fmt::Debug for LibraryWatcher {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LibraryWatcher")
            .field("sources", &self.sources)
            .finish_non_exhaustive()
    }
}

impl LibraryWatcher {
    /// Starts following the auto-scan sources of `catalog`: local folders
    /// by events, network sources (reached through the catalog's
    /// [`Connector`](crate::Connector)) on the timer. `on_event` is called
    /// on the watcher thread after every rescan.
    pub fn start(
        catalog: Arc<Catalog>,
        options: WatchOptions,
        mut on_event: WatchCallback,
    ) -> Result<Self, Error> {
        let (tx, rx) = mpsc::channel();
        let fs_tx = tx.clone();
        let mut watcher = TreeWatcher::new(move |e| {
            let _ = fs_tx.send(Msg::Fs(e));
        })
        .ok();

        let mut sources = Vec::new();
        let mut remote = Vec::new();
        let mut failures = Vec::new();
        for s in catalog.all_sources()? {
            if !s.auto_scan {
                continue;
            }
            let root = s.local_root.clone();
            let mode = match &root {
                Some(root) => match watcher.as_mut().map(|w| w.watch(root)) {
                    Some(Ok(())) => WatchMode::Events,
                    Some(Err(e)) => {
                        failures.push((s.id, format!("{}: cannot watch: {e}", s.name)));
                        WatchMode::Timer
                    }
                    None => WatchMode::Timer,
                },
                None => WatchMode::Timer,
            };
            sources.push(WatchedSource {
                source_id: s.id,
                root,
                mode,
            });
            if s.local_root.is_none() {
                remote.push(s);
            }
        }
        for (id, message) in failures {
            let mut e = WatchEvent::new(id, false, WatchReason::Start);
            e.error = Some(message);
            on_event(e);
        }

        // LIB-024: work a killed scan left behind is finished even when the
        // start-up scan is off (the watcher restarts after source edits).
        let unfinished = if options.scan_on_start {
            Vec::new()
        } else {
            catalog.sources_to_finish().unwrap_or_default()
        };
        let ready_tx = tx.clone();
        catalog.on_ready_undescribed(pa_sync::OnRecord::new(move || {
            let _ = ready_tx.send(Msg::Ready);
        }));
        let cancel = CancelToken::new();
        let connector = catalog.connector();
        let run = Run {
            sources: sources
                .iter()
                .map(|s| {
                    let mut f = Followed::new(s.clone(), &options);
                    if unfinished.contains(&s.source_id) {
                        mark(
                            &mut f.pending,
                            None,
                            Instant::now(),
                            WatchReason::Unfinished,
                        );
                    }
                    f
                })
                .collect(),
            catalog,
            options,
            cancel: cancel.clone(),
            on_event,
            watcher,
        };
        let thread = std::thread::Builder::new()
            .name("pa-library-watch".into())
            .spawn(move || run.run(&rx))
            .map_err(|e| Error::Io(e.to_string()))?;
        // Also what came before this watcher.
        let _ = tx.send(Msg::Ready);
        let deaf = Arc::new(AtomicBool::new(false));
        for s in remote {
            listen(connector.clone(), s, Arc::clone(&deaf), tx.clone());
        }
        Ok(Self {
            tx,
            cancel,
            deaf,
            thread: Some(thread),
            sources,
        })
    }

    /// The followed sources.
    #[must_use]
    pub fn sources(&self) -> &[WatchedSource] {
        &self.sources
    }

    /// Scans every followed source that was not scanned in the last
    /// `min_age` (and every source a scan still owes work) right away:
    /// the app came back to the foreground, the network returned
    /// (LIB-024). A running rescan finishes first; a source checked
    /// recently is skipped, so repeated calls stay cheap.
    pub fn check_now(&self, min_age: Duration) {
        let _ = self.tx.send(Msg::Check(min_age));
    }

    /// Scans one followed source now: its server has something new
    /// (BUG-415).
    pub fn check_source(&self, source_id: i64) {
        let _ = self.tx.send(Msg::CheckSource(source_id));
    }

    /// Cancels a running rescan and stops the watcher thread.
    pub fn stop(mut self) {
        self.cancel_all();
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }

    fn cancel_all(&self) {
        self.cancel.cancel();
        self.deaf.store(true, Ordering::Relaxed);
        let _ = self.tx.send(Msg::Stop);
    }
}

/// How long a dropped watcher waits for its thread.
const PARTING: Duration = Duration::from_millis(300);

impl Drop for LibraryWatcher {
    /// Runs on the main thread when Android closes the app: a call to a
    /// server that is switched off ends only after its own timeout, half a
    /// minute later, and the system says that the app hangs (BUG-975). The
    /// thread is left to end by itself: everything after the call sees the
    /// cancel.
    fn drop(&mut self) {
        let Some(t) = self.thread.take() else {
            return;
        };
        self.cancel_all();
        let until = Instant::now() + PARTING;
        while !t.is_finished() && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(5));
        }
        if t.is_finished() {
            let _ = t.join();
        }
    }
}

/// Listens to the server of `source` on a thread of its own, if it has news
/// at all. Without the thread the timer is left.
fn listen(connector: Arc<dyn Connector>, source: Source, deaf: Arc<AtomicBool>, tx: Sender<Msg>) {
    let spawned = std::thread::Builder::new()
        .name("pa-library-news".into())
        .spawn(move || {
            crate::news::follow(&*connector, &source, &deaf, Pauses::default(), &|heard| {
                if heard != Heard::Discs {
                    let _ = tx.send(Msg::News(source.id));
                }
                if heard != Heard::Library {
                    let _ = tx.send(Msg::Discs(source.id));
                }
            });
        });
    if let Err(e) = spawned {
        tracing::warn!(target: "pa_catalog::watch", error = %e, "no thread to listen to a server");
    }
}

/// Changes of one source waiting for their rescan.
#[derive(Debug, Default)]
struct Pending {
    folders: BTreeSet<VfsPath>,
    full: bool,
    first: Option<Instant>,
    last: Option<Instant>,
    /// Why the first full rescan was asked for.
    reason: Option<WatchReason>,
}

struct Followed {
    source: WatchedSource,
    /// The root as the OS reports it (FSEvents gives resolved paths).
    canonical: Option<PathBuf>,
    pending: Pending,
    /// Folders with a file being written, and since when they wait.
    writing: BTreeMap<VfsPath, Instant>,
    next_timer: Option<Instant>,
    /// When the last rescan of this source ended.
    last_scan: Option<Instant>,
}

impl Followed {
    fn new(source: WatchedSource, options: &WatchOptions) -> Self {
        let now = Instant::now();
        let next_timer = match source.mode {
            WatchMode::Timer => options.network_interval.map(|i| now + i),
            WatchMode::Events => None,
        };
        let mut pending = Pending::default();
        if options.scan_on_start {
            mark(&mut pending, None, now, WatchReason::Start);
        }
        Self {
            canonical: source
                .root
                .as_ref()
                .and_then(|r| std::fs::canonicalize(r).ok()),
            source,
            pending,
            writing: BTreeMap::new(),
            next_timer,
            last_scan: None,
        }
    }

    /// Path relative to the root, if `path` is inside it.
    fn relative<'p>(&self, path: &'p Path) -> Option<&'p Path> {
        let root = self.source.root.as_ref()?;
        path.strip_prefix(root).ok().or_else(|| {
            self.canonical
                .as_ref()
                .and_then(|c| path.strip_prefix(c).ok())
        })
    }

    fn due(&self, now: Instant, options: &WatchOptions) -> Option<Instant> {
        let p = &self.pending;
        let pending = match (p.first, p.last) {
            (Some(first), Some(last)) if p.full || !p.folders.is_empty() => {
                Some((last + options.debounce).min(first + options.max_delay))
            }
            _ => None,
        };
        let writing = self.writing.values().min();
        let writing = writing.map(|since| *since + options.writing_delay);
        let at = [pending, writing, self.next_timer].into_iter().flatten();
        at.min().map(|t| t.max(now))
    }

    /// A file of `folder` grew.
    fn grew(&mut self, folder: VfsPath, now: Instant) {
        if self.pending.folders.contains(&folder) {
            // Waits for its rescan already: a short copy is read once.
            self.pending.last = Some(now);
        }
        self.writing.entry(folder).or_insert(now);
    }

    /// Files written for long enough: their folders are due now.
    fn take_written(&mut self, now: Instant, options: &WatchOptions) {
        if !self
            .writing
            .values()
            .any(|since| now >= *since + options.writing_delay)
        {
            return;
        }
        let folders = std::mem::take(&mut self.writing);
        if folders.len() > options.max_folders {
            mark(&mut self.pending, None, now, WatchReason::Changes);
        } else {
            for folder in folders.into_keys() {
                mark(&mut self.pending, Some(folder), now, WatchReason::Changes);
            }
        }
        self.pending.first = Some(now.checked_sub(options.max_delay).unwrap_or(now));
    }
}

struct Run {
    catalog: Arc<Catalog>,
    sources: Vec<Followed>,
    options: WatchOptions,
    cancel: CancelToken,
    on_event: WatchCallback,
    /// Kept alive while the thread runs; dropping it ends the OS watch.
    watcher: Option<TreeWatcher>,
}

impl Run {
    fn run(mut self, rx: &Receiver<Msg>) {
        loop {
            let now = Instant::now();
            let next = self
                .sources
                .iter()
                .filter_map(|s| s.due(now, &self.options))
                .min();
            let msg = match next {
                Some(at) => rx.recv_timeout(at.saturating_duration_since(now)),
                None => rx.recv().map_err(|_| RecvTimeoutError::Disconnected),
            };
            match msg {
                Ok(Msg::Stop) | Err(RecvTimeoutError::Disconnected) => return,
                Ok(Msg::Fs(event)) => self.on_fs(event),
                Ok(Msg::Check(min_age)) => self.on_check(min_age),
                Ok(Msg::CheckSource(id)) => self.on_check_source(id),
                Ok(Msg::News(id)) => self.on_news(id),
                Ok(Msg::Discs(id)) => {
                    (self.on_event)(WatchEvent::new(id, false, WatchReason::Discs));
                }
                Ok(Msg::Ready) => self.on_ready(),
                Err(RecvTimeoutError::Timeout) => {}
            }
            self.rescan_due();
            if self.cancel.is_cancelled() {
                return;
            }
        }
    }

    fn on_check(&mut self, min_age: Duration) {
        let now = Instant::now();
        let owed = self.catalog.sources_to_finish().unwrap_or_default();
        for s in &mut self.sources {
            let stale = s
                .last_scan
                .is_none_or(|t| now.saturating_duration_since(t) >= min_age);
            if stale || owed.contains(&s.source.source_id) {
                due_at_once(&mut s.pending, now, self.options.max_delay);
            }
        }
        tracing::info!(
            target: "pa_catalog::watch",
            min_age_s = min_age.as_secs(),
            sources = self.sources.iter().filter(|s| s.pending.full).count(),
            "auto check requested"
        );
    }

    fn on_check_source(&mut self, id: i64) {
        let now = Instant::now();
        for s in self.sources.iter_mut().filter(|s| s.source.source_id == id) {
            due_at_once(&mut s.pending, now, self.options.max_delay);
        }
    }

    /// A server that has just scanned says so several times in a row: they
    /// are one rescan, as the changes of a folder are.
    fn on_news(&mut self, id: i64) {
        let now = Instant::now();
        for s in self.sources.iter_mut().filter(|s| s.source.source_id == id) {
            mark(&mut s.pending, None, now, WatchReason::News);
        }
    }

    /// The app fetches posters and descriptions after an event of the
    /// watcher: films no scan has found need one of their own.
    fn on_ready(&mut self) {
        for (id, files) in self.catalog.take_ready_undescribed() {
            let mut event = WatchEvent::new(id, false, WatchReason::Ready);
            event.report.added = u64::try_from(files).unwrap_or(u64::MAX);
            (self.on_event)(event);
        }
    }

    fn on_fs(&mut self, event: notify::Result<notify::Event>) {
        let now = Instant::now();
        let event = match event {
            Ok(e) => e,
            Err(e) => {
                // Lost events (queue overflow, a watch gone): rescan the
                // sources the error names, or all event-watched ones.
                let all = e.paths.is_empty();
                for s in &mut self.sources {
                    if s.source.mode == WatchMode::Events
                        && (all || e.paths.iter().any(|p| s.relative(p).is_some()))
                    {
                        mark(&mut s.pending, None, now, WatchReason::Changes);
                    }
                }
                return;
            }
        };
        if !relevant(&event.kind) {
            return;
        }
        let full = event.need_rescan();
        if let Some(watcher) = &mut self.watcher {
            watcher.follow(&event, |path| {
                self.sources.iter().any(|s| {
                    s.source.mode == WatchMode::Events
                        && s.relative(path).is_some_and(|rel| !hidden(rel))
                })
            });
        }
        for path in &event.paths {
            if !full && folder_touched(&event.kind, path) {
                continue;
            }
            for s in &mut self.sources {
                if s.source.mode != WatchMode::Events {
                    continue;
                }
                let Some(rel) = s.relative(path) else {
                    continue;
                };
                if full {
                    mark(&mut s.pending, None, now, WatchReason::Changes);
                } else if let Some(folder) = changed_folder(rel) {
                    if hidden(rel) {
                        continue;
                    }
                    if growing(&event.kind) {
                        s.grew(folder, now);
                        continue;
                    }
                    if s.pending.folders.len() >= self.options.max_folders {
                        mark(&mut s.pending, None, now, WatchReason::Changes);
                    } else {
                        mark(&mut s.pending, Some(folder), now, WatchReason::Changes);
                    }
                } else {
                    mark(&mut s.pending, None, now, WatchReason::Changes);
                }
            }
        }
    }

    fn rescan_due(&mut self) {
        let now = Instant::now();
        for i in 0..self.sources.len() {
            if self.cancel.is_cancelled() {
                return;
            }
            let s = &mut self.sources[i];
            s.take_written(now, &self.options);
            let p = &s.pending;
            let pending_due = match (p.first, p.last) {
                (Some(first), Some(last)) if p.full || !p.folders.is_empty() => {
                    now >= last + self.options.debounce || now >= first + self.options.max_delay
                }
                _ => false,
            };
            let timer_due = s.next_timer.is_some_and(|t| now >= t);
            if !pending_due && !timer_due {
                continue;
            }
            let pending = std::mem::take(&mut s.pending);
            // What this rescan reads anyway; a file still being written
            // starts to wait anew with its next write.
            if pending.full || timer_due {
                s.writing.clear();
            } else {
                s.writing
                    .retain(|f, _| !pending.folders.iter().any(|d| within(f, d)));
            }
            if let Some(interval) = self.options.network_interval
                && s.source.mode == WatchMode::Timer
            {
                s.next_timer = Some(now + interval);
            }
            let source = s.source.clone();
            let started = Instant::now();
            let event = if pending.full || timer_due {
                let reason = match pending.reason {
                    Some(r) if pending.full => r,
                    _ => WatchReason::Timer,
                };
                self.full_scan(&source, reason)
            } else {
                self.rescan(&source, pending.folders)
            };
            self.sources[i].last_scan = Some(Instant::now());
            if !self.cancel.is_cancelled() {
                // Diagnostics (LIB-024, CORE-016): every automatic check.
                tracing::info!(
                    target: "pa_catalog::watch",
                    source = event.source_id,
                    reason = ?event.reason,
                    full = event.full,
                    files = event.report.files_seen,
                    added = event.report.added,
                    changed = event.report.changed,
                    removed = event.report.removed,
                    error = ?event.error,
                    elapsed_ms = u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX),
                    "auto check"
                );
                (self.on_event)(event);
            }
        }
    }

    fn full_scan(&self, source: &WatchedSource, reason: WatchReason) -> WatchEvent {
        let mut event = WatchEvent::new(source.source_id, true, reason);
        let mut errors = Vec::new();
        // A panic must not kill the watcher thread: the automatic checks
        // would stop for the rest of the session.
        let result = crate::guard::per_source(|| {
            self.catalog
                .scan(Some(source.source_id), &self.cancel, &mut |u| {
                    if let Some(e) = u.error {
                        errors.push(e);
                    }
                    if u.phase == ScanPhase::Done {
                        event.report.files_seen = u.files_found;
                    }
                })
        });
        match result {
            Ok(Ok(())) => {}
            Ok(Err(e)) => errors.push(e.to_string()),
            Err(panic) => errors.push(format!("internal error: {panic}")),
        }
        if !errors.is_empty() {
            event.error = Some(errors.join("\n"));
        }
        event
    }

    fn rescan(&self, source: &WatchedSource, folders: BTreeSet<VfsPath>) -> WatchEvent {
        let folders = outermost(folders);
        let mut event = WatchEvent::new(source.source_id, false, WatchReason::Changes);
        event.folders = folders.iter().map(|f| f.as_str().to_owned()).collect();
        match self
            .catalog
            .rescan_folders(source.source_id, &folders, &self.cancel)
        {
            Ok(r) => event.report = r,
            Err(e) => event.error = Some(e.to_string()),
        }
        event
    }
}

/// A full scan without the debounce: an explicit check.
fn due_at_once(pending: &mut Pending, now: Instant, max_delay: Duration) {
    mark(pending, None, now, WatchReason::Check);
    pending.first = Some(now.checked_sub(max_delay).unwrap_or(now));
}

/// Adds a change: `folder`, or the whole source for `None`.
fn mark(p: &mut Pending, folder: Option<VfsPath>, now: Instant, reason: WatchReason) {
    match folder {
        Some(f) => {
            p.folders.insert(f);
        }
        None => {
            p.full = true;
            p.reason.get_or_insert(reason);
        }
    }
    p.first.get_or_insert(now);
    p.last = Some(now);
}

/// Events that can change what the scan sees. Reads (the scan's own
/// fingerprinting, players) and access-time updates are not.
fn relevant(kind: &EventKind) -> bool {
    match kind {
        EventKind::Access(AccessKind::Close(AccessMode::Write)) => true,
        EventKind::Access(_) => false,
        EventKind::Modify(ModifyKind::Metadata(m)) => !matches!(m, MetadataKind::AccessTime),
        _ => true,
    }
}

/// A write into an open file. Only where the OS tells of the end too
/// (`Close(Write)` of inotify): elsewhere every write counts as a change.
fn growing(kind: &EventKind) -> bool {
    cfg!(any(target_os = "linux", target_os = "android"))
        && matches!(kind, EventKind::Modify(ModifyKind::Data(_)))
}

/// Windows reports a change in a folder twice: the entry itself and "the
/// folder was modified" (its write time). The second would rescan the
/// folder's parent too, up to the whole source (BUG-119); the first is
/// enough.
fn folder_touched(kind: &EventKind, path: &Path) -> bool {
    cfg!(windows) && matches!(kind, EventKind::Modify(ModifyKind::Any)) && path.is_dir()
}

/// The folder to rescan for a change of `rel` (a path relative to the
/// source root): its parent folder, which also covers a new or removed
/// folder. `None`: the root itself changed, or the path is not valid
/// UTF-8: rescan everything.
fn changed_folder(rel: &Path) -> Option<VfsPath> {
    let mut names = Vec::new();
    for c in rel.components() {
        match c {
            Component::Normal(n) => names.push(n.to_str()?),
            Component::CurDir => {}
            _ => return None,
        }
    }
    names.pop()?;
    VfsPath::parse(&names.join("/")).ok()
}

/// A hidden file or folder (`.part` downloads, `.DS_Store`, `.Trash`):
/// the scan skips them anyway.
fn hidden(rel: &Path) -> bool {
    rel.components().any(
        |c| matches!(c, Component::Normal(n) if n.to_str().is_some_and(|s| s.starts_with('.'))),
    )
}

/// Drops folders inside another folder of the set.
fn outermost(folders: BTreeSet<VfsPath>) -> Vec<VfsPath> {
    let mut out: Vec<VfsPath> = Vec::new();
    // Sorted: a parent comes before its children (`/a` < `/a/b`), but
    // `/a b` sorts between them, so check every kept folder.
    for f in folders {
        if !out.iter().any(|o| within(&f, o)) {
            out.push(f);
        }
    }
    out
}

/// `path` is `dir` or inside it.
fn within(path: &VfsPath, dir: &VfsPath) -> bool {
    dir.is_root()
        || path == dir
        || path
            .as_str()
            .strip_prefix(dir.as_str())
            .is_some_and(|rest| rest.starts_with('/'))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vp(s: &str) -> VfsPath {
        VfsPath::parse(s).unwrap()
    }

    #[test]
    fn a_change_rescans_its_parent_folder() {
        assert_eq!(
            changed_folder(Path::new("Movies/Dune (2021)/Dune.mkv")),
            Some(vp("/Movies/Dune (2021)"))
        );
        assert_eq!(changed_folder(Path::new("Dune.mkv")), Some(VfsPath::root()));
        assert_eq!(changed_folder(Path::new("")), None);
    }

    #[test]
    fn nested_folders_collapse_to_the_outermost() {
        let set: BTreeSet<_> = ["/a", "/a/b", "/a b", "/a b/c", "/c"]
            .into_iter()
            .map(vp)
            .collect();
        assert_eq!(outermost(set), vec![vp("/a"), vp("/a b"), vp("/c")]);
        let with_root: BTreeSet<_> = ["/", "/x"].into_iter().map(vp).collect();
        assert_eq!(outermost(with_root), vec![VfsPath::root()]);
    }

    #[test]
    fn reads_are_not_changes() {
        assert!(!relevant(&EventKind::Access(AccessKind::Read)));
        assert!(relevant(&EventKind::Access(AccessKind::Close(
            AccessMode::Write
        ))));
        assert!(!relevant(&EventKind::Modify(ModifyKind::Metadata(
            MetadataKind::AccessTime
        ))));
        assert!(relevant(&EventKind::Create(
            notify::event::CreateKind::File
        )));
    }

    #[test]
    fn hidden_paths_are_ignored() {
        assert!(hidden(Path::new("Movies/.Dune.mkv.part")));
        assert!(hidden(Path::new(".Trash/x.mkv")));
        assert!(!hidden(Path::new("Movies/Dune.mkv")));
    }
}
