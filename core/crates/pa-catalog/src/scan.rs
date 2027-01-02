// SPDX-License-Identifier: MPL-2.0
//! The scan pipeline of one or all sources.
//!
//! Per source: list (`pa_scanner::scan`), read music tags
//! (`pa_scanner::index_music`), analyze the folder structure
//! (`pa_scanner::analyze_folders`), fingerprint new files, probe them
//! (`pa-probe`, when FFmpeg is loadable) and follow moved ones
//! (LIB-004), decide what each file holds (LIB-025,
//! [`crate::content_kind`]), recognize new videos
//! ([`crate::recognize`]). Then orphans are removed and the search index is
//! brought up to date. The pipeline runs on its own database connection,
//! so queries on the catalog keep working while it runs (WAL).
//!
//! Every source is read through the catalog's [`Connector`](crate::Connector)
//! (LIB-018): local folders directly, SMB and WebDAV through `pa-vfs`
//! backends, nothing mounted.

use std::path::Path;

use pa_library::rusqlite::params;
use pa_scanner::{CancelToken, FolderOptions, MusicOptions, ScanError, ScanEvent, ScanOptions};
use pa_vfs::{Vfs, VfsPath};

use crate::for_you::Hidden;
use crate::{Catalog, Error, sources};

/// How long a scan waits while other devices of the owner send what they
/// know about its files (SYNC-027).
const READY_WAIT: std::time::Duration = std::time::Duration::from_secs(30);

/// Stage of a running scan.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ScanPhase {
    /// Opening the source root.
    Connecting,
    /// Listing folders.
    Scanning,
    /// Reading tags, fingerprinting and recognizing new files.
    Analyzing,
    /// Finished; errors were reported along the way.
    Done,
}

/// What a running scan does right now (LIB-023): the progress names the
/// step and counts within it, so a long step is never shown as a frozen bar.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ScanStep {
    /// Opening the source root.
    Connecting,
    /// Listing folders; `files_found` grows.
    Listing,
    /// Tags of new music files.
    MusicTags,
    /// Folder structure: discs, parts, extras, sidecars, NFO.
    Folders,
    /// Durations and streams of new files (headers only).
    Probing,
    /// OSHash of new files.
    Fingerprinting,
    /// Local recognition of new videos.
    Recognizing,
    /// Orphans and the search index.
    Finishing,
    /// Finished.
    Done,
}

/// Progress of [`Catalog::scan`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScanUpdate {
    pub phase: ScanPhase,
    /// The step within the phase.
    pub step: ScanStep,
    pub source_id: Option<i64>,
    /// Media files seen so far (all sources).
    pub files_found: u64,
    /// Done in the current step.
    pub processed: u64,
    /// Total of the current step, if known.
    pub total: Option<u64>,
    pub current_path: Option<String>,
    /// An error of this step; the scan goes on with the next source.
    pub error: Option<String>,
    /// Stable code of `error` (CORE-009, ADR-0121): `not_found` (no such
    /// source), `unreachable` (the source cannot be opened), `io` (a
    /// folder or file could not be read) or `internal` (a bug while
    /// analysing the source; the scan went on with the next one).
    pub error_code: Option<&'static str>,
    /// The folder of the source this error is about, when it is there and
    /// the rights to read it are missing (SRV-028): its owner can open it.
    pub denied_dir: Option<String>,
}

impl ScanUpdate {
    /// The update about folder `dir` (from the root of the source) that
    /// could not be read for lack of rights.
    #[must_use]
    pub fn folder_denied(source_id: i64, dir: &str) -> Self {
        let mut u = Self::new(ScanPhase::Scanning, Some(source_id), 0);
        u.fail("io", format!("{dir}: permission denied"));
        u.denied_dir = Some(dir.to_owned());
        u
    }

    /// Sets the error of this update with its code.
    pub(crate) fn fail(&mut self, code: &'static str, message: String) {
        self.error = Some(message);
        self.error_code = Some(code);
    }

    pub(crate) fn new(phase: ScanPhase, source_id: Option<i64>, files_found: u64) -> Self {
        Self {
            phase,
            step: match phase {
                ScanPhase::Connecting => ScanStep::Connecting,
                ScanPhase::Scanning => ScanStep::Listing,
                ScanPhase::Analyzing => ScanStep::Folders,
                ScanPhase::Done => ScanStep::Done,
            },
            source_id,
            files_found,
            processed: 0,
            total: None,
            current_path: None,
            error: None,
            error_code: None,
            denied_dir: None,
        }
    }
}

/// Start, end and fatal error of one source's scan in the `sources` status
/// columns (NET-011), shown by the Sources screen (UI-005). Written on a
/// short connection of its own; the end is written on drop, so every exit
/// of the pipeline (errors, cancel) closes the scan. Status writes are best
/// effort: a failure never fails the scan.
struct ScanStatus<'a> {
    db: &'a Path,
    id: i64,
    error: Option<String>,
    cancelled: bool,
}

impl<'a> ScanStatus<'a> {
    fn start(db: &'a Path, id: i64) -> Self {
        Self::write(
            db,
            "UPDATE sources SET last_scan_started_at_ms = ?2, last_scan_finished_at_ms = NULL
             WHERE id = ?1",
            id,
            None,
        );
        Self {
            db,
            id,
            error: None,
            cancelled: false,
        }
    }

    /// The source could not be scanned: `message` becomes its last error.
    fn fail(&mut self, message: String) {
        self.error = Some(message);
    }

    /// The scan was cancelled half-way: its end is not written, so the
    /// source stays owed a scan
    /// ([`Catalog::sources_to_finish`], BUG-221).
    fn cancel(&mut self) {
        self.cancelled = true;
    }

    fn write(db: &Path, sql: &str, id: i64, error: Option<&str>) {
        if let Ok(conn) = pa_library::open(db) {
            let now = crate::now_ms();
            let _ = match error {
                Some(e) => conn.execute(sql, params![id, now, e]),
                None => conn.execute(sql, params![id, now]),
            };
        }
    }
}

impl Drop for ScanStatus<'_> {
    fn drop(&mut self) {
        match self.error.take() {
            Some(e) => Self::write(
                self.db,
                "UPDATE sources SET last_scan_finished_at_ms = ?2, last_error = ?3,
                     last_error_at_ms = ?2
                 WHERE id = ?1",
                self.id,
                Some(&e),
            ),
            None if self.cancelled => {}
            None => Self::write(
                self.db,
                "UPDATE sources SET last_scan_finished_at_ms = ?2 WHERE id = ?1",
                self.id,
                None,
            ),
        }
    }
}

/// The text of a connection failure as the scan status shows it.
fn connect_error(e: &Error) -> String {
    match e {
        // Already a full sentence (`folder not found: …`, `source 3: …`).
        Error::Io(m) => m.clone(),
        e => e.to_string(),
    }
}

/// What the scan does after one source.
enum Flow {
    /// The next source.
    Next,
    /// Stop: the scan was cancelled.
    Stop,
}

fn n(v: usize) -> u64 {
    u64::try_from(v).unwrap_or(u64::MAX)
}

/// One song after another from the user's own server, which may be weak
/// (LIB-034); several at once from the rest.
fn music_options(vfs: &dyn Vfs) -> MusicOptions {
    let mut options = MusicOptions::default();
    if vfs.knows_hashes() {
        options.threads = 1;
    }
    options
}

impl Catalog {
    /// Scans source `source_id`, or every source, each through the
    /// [`Connector`](crate::Connector). Scans are serialized. Errors of one
    /// source (offline drive, unreachable share, rejected password) are
    /// reported as updates and the scan goes on; the last update is
    /// [`ScanPhase::Done`].
    ///
    /// BUG-076: the database is checked for damage once a day before a
    /// scan, and a scan that meets a damaged page repairs the database
    /// ([`Catalog::check_integrity`]) and runs once more on the repaired
    /// one, which recomputes what the repair lost.
    pub fn scan(
        &self,
        source_id: Option<i64>,
        cancel: &CancelToken,
        on_update: &mut dyn FnMut(ScanUpdate),
    ) -> Result<(), Error> {
        self.daily_check();
        let done = match self.scan_once(source_id, cancel, on_update) {
            Err(e) if e.is_corrupt() => {
                tracing::warn!(target: "pa_catalog::scan", "scan met a damaged database: {e}");
                match self.check_integrity(true) {
                    Ok(Some(_)) => self.scan_once(source_id, cancel, on_update),
                    _ => Err(e),
                }
            }
            r => r,
        };
        // BUG-725: what other devices sent meanwhile waited for the scan.
        if !cancel.is_cancelled()
            && let Err(e) = self.ready_show_due()
        {
            tracing::warn!(target: "pa_catalog::ready", "not laid out: {e}");
        }
        done
    }

    /// The daily integrity check (BUG-076); a failure only goes to the log.
    fn daily_check(&self) {
        if let Err(e) = self.check_integrity(false) {
            tracing::warn!(target: "pa_catalog::repair", "integrity check failed: {e}");
        }
    }

    fn scan_once(
        &self,
        source_id: Option<i64>,
        cancel: &CancelToken,
        on_update: &mut dyn FnMut(ScanUpdate),
    ) -> Result<(), Error> {
        // Diagnostics (CORE-016): each phase/step change and every error goes
        // to the opt-in log, not each progress tick.
        let mut last: Option<(ScanPhase, ScanStep, Option<i64>)> = None;
        let mut logged = |u: ScanUpdate| {
            if let Some(e) = &u.error {
                tracing::warn!(target: "pa_catalog::scan", source = ?u.source_id, phase = ?u.phase, "{e}");
            }
            let key = (u.phase, u.step, u.source_id);
            if last != Some(key) {
                tracing::info!(
                    target: "pa_catalog::scan",
                    source = ?u.source_id,
                    phase = ?u.phase,
                    step = ?u.step,
                    files = u.files_found,
                    processed = u.processed,
                    total = ?u.total,
                    "scan step"
                );
                last = Some(key);
            }
            on_update(u);
        };
        let on_update = &mut logged;
        let _serial = self.scan_lock.lock().unwrap_or_else(|e| e.into_inner());
        let mut conn = pa_library::open(&self.path)?;
        let all = sources::list(&conn)?;
        let selected: Vec<_> = match source_id {
            Some(id) => all.into_iter().filter(|s| s.id == id).collect(),
            None => all,
        };
        let mut found = 0u64;
        if let (Some(id), true) = (source_id, selected.is_empty()) {
            let mut u = ScanUpdate::new(ScanPhase::Done, Some(id), 0);
            u.fail("not_found", format!("unknown source {id}"));
            on_update(u);
            return Ok(());
        }
        for src in &selected {
            if cancel.is_cancelled() {
                break;
            }
            let fail = |found: u64, msg: String| {
                let mut u = ScanUpdate::new(ScanPhase::Connecting, Some(src.id), found);
                u.fail("unreachable", format!("{}: {msg}", src.name));
                u
            };
            let mut status = ScanStatus::start(&self.path, src.id);
            let mut u = ScanUpdate::new(ScanPhase::Connecting, Some(src.id), found);
            u.current_path = Some(src.uri.clone());
            on_update(u);
            // SYNC-027: what another device knows of it is on the shelves
            // before the source answers, and also when it does not.
            let laid = crate::guard::per_source(|| -> Result<usize, Error> {
                self.ready_await_first(&conn, src.id, cancel)?;
                self.ready_lay_out(&mut conn, src.id)
            });
            match laid {
                Ok(Ok(0)) => {}
                Ok(Ok(_)) => {
                    on_update(ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), found));
                }
                Ok(Err(e)) => {
                    tracing::warn!(target: "pa_catalog::ready", "not laid out: {e}");
                }
                Err(e) => {
                    tracing::warn!(target: "pa_catalog::ready", "not laid out: {e}");
                }
            }
            // Offline drive, unreachable share: the items are kept.
            let vfs = match self.connector().connect(src) {
                Ok(v) => v,
                Err(e) => {
                    let msg = connect_error(&e);
                    status.fail(msg.clone());
                    on_update(fail(found, msg));
                    continue;
                }
            };
            // Not the list of a minute ago: a film just added to the server,
            // or brought back from its trash (SRV-030), is there now
            // (BUG-451).
            vfs.look_again();
            let vfs: &dyn Vfs = vfs.as_ref();
            // A bug on one source (a panic) is that source's error: the
            // scan goes on and the next scans are not blocked by it.
            let found_ref = &mut found;
            let status_ref = &mut status;
            let flow = crate::guard::per_source(|| -> Result<Flow, Error> {
                let found = found_ref;
                let status = status_ref;

                let base = *found;
                let skip: Vec<_> = sources::nested(&conn, src)?
                    .into_iter()
                    .map(|(folder, _)| folder)
                    .collect();
                let mut on_event = |e: &ScanEvent| match e {
                    ScanEvent::Progress(p) => {
                        let mut u = ScanUpdate::new(
                            ScanPhase::Scanning,
                            Some(src.id),
                            base + n(p.files_seen),
                        );
                        u.current_path = Some(p.current_dir.to_string());
                        on_update(u);
                    }
                    ScanEvent::DirFailed {
                        path,
                        kind,
                        message,
                    } => {
                        let mut u = ScanUpdate::new(ScanPhase::Scanning, Some(src.id), base);
                        if *kind == pa_vfs::ErrorKind::PermissionDenied {
                            u.denied_dir = Some(path.to_string());
                        }
                        u.fail("io", format!("{}: {path}: {message}", src.name));
                        on_update(u);
                    }
                    _ => {}
                };
                let report = match pa_scanner::scan(
                    &mut conn,
                    src.id,
                    vfs,
                    &ScanOptions {
                        skip: skip.clone(),
                        empty_is_real: src.kind == "kinolune",
                        ..ScanOptions::default()
                    },
                    cancel,
                    &mut on_event,
                ) {
                    Ok(r) => r,
                    Err(ScanError::SourceUnavailable(e)) => {
                        status.fail(e.to_string());
                        on_update(fail(*found, e.to_string()));
                        return Ok(Flow::Next);
                    }
                    Err(e) => return Err(e.into()),
                };
                *found += n(report.files_seen);
                if report.cancelled {
                    return Ok(Flow::Stop);
                }
                // Taken out of the library, maybe while its files were read.
                if sources::outside_library(&conn, src.id)? {
                    pa_library::nested_sources::leave_library(&conn, src.id, crate::now_ms())?;
                    return Ok(Flow::Next);
                }

                // SYNC-027: what another device has read is not read again.
                self.ready_wait(READY_WAIT, cancel);
                self.ready_apply(&mut conn, src.id)?;

                // LIB-034: the hashes a server knows come before its music,
                // so that a song known from another source is not opened.
                if vfs.knows_hashes() {
                    crate::fingerprint::fill_missing(&mut conn, src.id, vfs, &mut |d, t| {
                        let mut u = ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), *found);
                        u.step = ScanStep::Fingerprinting;
                        u.processed = n(d);
                        u.total = Some(n(t));
                        on_update(u);
                    })?;
                }
                let mut on_tags = |e: &ScanEvent| {
                    if let ScanEvent::TagsProgress { done, total } = e {
                        let mut u = ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), *found);
                        u.step = ScanStep::MusicTags;
                        u.processed = n(*done);
                        u.total = Some(n(*total));
                        on_update(u);
                    }
                };
                // UI-025: personal media is not music either.
                if pa_library::personal::content_type(&conn, src.id)?
                    != Some(pa_library::personal::ContentType::Personal)
                    // BUG-750: the songs wait for the end of a film that is
                    // watched outside the home.
                    && !(pa_sources::film_first::link_is_taken(src.id) && src.kind != "local")
                {
                    pa_scanner::index_music(
                        &mut conn,
                        src.id,
                        vfs,
                        &music_options(vfs),
                        cancel,
                        &mut on_tags,
                    )?;
                }
                // LIB-007: folder structure (discs, parts, extras, sidecars,
                // NFO, local art) into `pa_library::groups`. A failure is
                // reported and the pipeline goes on.
                on_update(ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), *found));
                let named = crate::recognize::nfo_ids(&conn, src.id)?;
                let analyzed = pa_scanner::analyze_folders(
                    &mut conn,
                    src.id,
                    vfs,
                    &FolderOptions {
                        skip,
                        ..FolderOptions::default()
                    },
                    cancel,
                    &mut |_| {},
                );
                if let Err(e) = &analyzed {
                    let mut u = ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), *found);
                    u.fail("io", format!("{}: folder analysis: {e}", src.name));
                    on_update(u);
                }
                crate::recognize::replan_named(&mut conn, src.id, &named)?;
                // BUG-906: a scan that was stopped here has not seen the
                // folders; the next one puts right what was laid out.
                if analyzed.is_ok_and(|r| !r.cancelled) {
                    self.ready_listed(&mut conn, src.id)?;
                }
                // BUG-415: what the user's own server has recognized is in
                // the library before the first file is opened over the
                // network.
                if vfs.knows_hashes() {
                    crate::recognize::run_known(&mut conn, src.id)?;
                    pa_library::search::sync(&conn)?;
                    on_update(ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), *found));
                }
                let mut report_step = |step: ScanStep, done: usize, total: usize| {
                    let mut u = ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), *found);
                    u.step = step;
                    u.processed = n(done);
                    u.total = Some(n(total));
                    on_update(u);
                };
                // The hashes first (LIB-034): two small reads, or none from a
                // server that knows them. A file the library has elsewhere is
                // then not probed again.
                crate::fingerprint::fill_missing(&mut conn, src.id, vfs, &mut |d, t| {
                    report_step(ScanStep::Fingerprinting, d, t);
                })?;
                crate::ways::share_facts(&conn, src.id)?;
                self.ready_apply(&mut conn, src.id)?;
                // LIB-006: durations and streams before recognition (the
                // scorer uses the duration) and for the library filters.
                // LIB-023: the later episodes of series folders wait for
                // `probe_deferred`, after the metadata run.
                let probe_error = crate::probe::run(
                    &conn,
                    src.id,
                    vfs,
                    crate::probe::ProbeScope::First,
                    cancel,
                    &mut |d, t| report_step(ScanStep::Probing, d, t),
                )?;
                if cancel.is_cancelled() {
                    return Ok(Flow::Stop);
                }
                // LIB-004: a moved or renamed file keeps its row (matches,
                // offline copies, versions); BUG-075: its automatic match is
                // planned again at the new path.
                let moved = pa_library::fingerprints::follow_moves(&mut conn, src.id)?;
                // DSN-018: before the match of a file moved to a personal folder is
                // planned again, and says no more what it was.
                self.taste_forgets_hidden(&conn, Hidden::Any);
                crate::recognize::replan_moved(&mut conn, src.id, &moved)?;
                // LIB-015: v0 progress that waited for these fingerprints.
                crate::import_v0::apply_pending(&conn)?;
                // LIB-021: a disc whose main title moved keeps its match and
                // progress.
                crate::main_title::follow(&mut conn, src.id)?;
                // LIB-025: what each file holds; own videos are not recognized.
                crate::content_kind::classify(&mut conn, src.id)?;
                crate::recognize::run(&mut conn, src.id, &mut |d, t| {
                    report_step(ScanStep::Recognizing, d, t);
                })?;
                // META-022: known by its hash, whatever the name says.
                crate::hash_dataset::apply_known(&mut conn, Some(src.id))?;
                // MUS-012: the playlists of a music server, once its songs
                // are hashed. A failure is reported; the scan goes on.
                match self.connector().server_playlists(src) {
                    Ok(Some(lists)) => {
                        let r =
                            crate::server_playlists::sync(&mut conn, src, &lists, crate::now_ms())?;
                        tracing::info!(
                            target: "pa_catalog::scan",
                            source = src.id,
                            playlists = r.playlists,
                            created = r.created,
                            updated = r.updated,
                            removed = r.removed,
                            "server playlists"
                        );
                    }
                    Ok(None) => {}
                    Err(e) => {
                        let mut u = ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), *found);
                        u.fail("io", format!("{}: playlists: {e}", src.name));
                        on_update(u);
                    }
                }
                if let Some(e) = probe_error {
                    let mut u = ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), *found);
                    u.fail("io", format!("{}: {e}", src.name));
                    on_update(u);
                }
                Ok(Flow::Next)
            });
            match flow {
                Ok(Ok(Flow::Next)) => {}
                Ok(Ok(Flow::Stop)) => {
                    status.cancel();
                    break;
                }
                Ok(Err(e)) => return Err(e),
                Err(panic) => {
                    tracing::error!(target: "pa_catalog::scan", source = src.id, "internal error: {panic}");
                    // A panic inside a transaction leaves it open: the
                    // next step could not start its own.
                    if !conn.is_autocommit() {
                        let _ = conn.execute_batch("ROLLBACK");
                    }
                    let msg = format!("internal error: {panic}");
                    status.fail(msg.clone());
                    let mut u = ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), found);
                    u.fail("internal", format!("{}: {msg}", src.name));
                    on_update(u);
                }
            }
        }
        let mut finishing = ScanUpdate::new(ScanPhase::Analyzing, None, found);
        finishing.step = ScanStep::Finishing;
        on_update(finishing);
        {
            let tx = conn.transaction()?;
            crate::recognize::remove_orphans(&tx)?;
            // BUG-711: hearts and ratings of other devices came before the
            // films.
            crate::label_sync::retry_parked(&tx)?;
            tx.commit()?;
        }
        pa_library::search::sync(&conn)?;
        let mut done = ScanUpdate::new(ScanPhase::Done, None, found);
        done.processed = found;
        done.total = Some(found);
        on_update(done);
        Ok(())
    }
}

/// What [`Catalog::rescan_folders`] changed in `files`.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct RescanReport {
    /// Media files seen in the rescanned folders.
    pub files_seen: u64,
    /// New files.
    pub added: u64,
    /// Files whose size or mtime changed.
    pub changed: u64,
    /// Files seen again after they went missing.
    pub restored: u64,
    /// Files gone since the last scan (soft-deleted).
    pub removed: u64,
}

impl RescanReport {
    /// `true` if the media files of the library changed.
    #[must_use]
    pub fn has_changes(&self) -> bool {
        self.added + self.changed + self.restored + self.removed > 0
    }
}

impl Catalog {
    /// Incremental rescan of some folders of one source (the change
    /// watcher, LIB-005): lists only `folders` (paths relative to the
    /// source root, each with everything below it) and runs the rest of
    /// the pipeline on what changed: music tags, the folder structure of
    /// those folders, fingerprints and recognition of new files, the
    /// search index. The source is reached through the
    /// [`Connector`](crate::Connector).
    ///
    /// Serialized with [`scan`](Self::scan). A source that cannot be
    /// reached (offline drive, share down) is an error and nothing changes.
    pub fn rescan_folders(
        &self,
        source_id: i64,
        folders: &[VfsPath],
        cancel: &CancelToken,
    ) -> Result<RescanReport, Error> {
        let folders: Vec<(VfsPath, bool)> = folders.iter().map(|f| (f.clone(), true)).collect();
        self.rescan(source_id, &folders, cancel)
    }

    /// The library update after a write in a source (NET-023): the
    /// folders an operation of [`pa_vfs::files`] reports in
    /// [`Outcome::touched`](pa_vfs::files::Outcome::touched) are re-listed,
    /// each alone or with everything below it as the operation says, and
    /// the rest of the pipeline runs on what changed, as in
    /// [`rescan_folders`](Self::rescan_folders). No full scan.
    ///
    /// The folder structure (groups) is re-analyzed below the touched
    /// folders; for the source root touched alone it waits for the next
    /// scan, since analyzing it means walking the whole source.
    pub fn refresh_after_write(
        &self,
        source_id: i64,
        touched: &[pa_vfs::files::Touched],
        cancel: &CancelToken,
    ) -> Result<RescanReport, Error> {
        let folders: Vec<(VfsPath, bool)> = touched
            .iter()
            .map(|t| (t.dir.clone(), t.recursive))
            .collect();
        self.rescan(source_id, &folders, cancel)
    }

    /// Whether the source can be written now (NET-023): its backend writes
    /// and the share or account allows it (see
    /// [`pa_vfs::files::writability`]). The UI hides write actions
    /// otherwise.
    pub fn source_writable(&self, source_id: i64) -> Result<bool, Error> {
        let conn = pa_library::open(&self.path)?;
        let Some(source) = sources::get(&conn, source_id)? else {
            return Err(Error::NotFound(format!("source {source_id}")));
        };
        drop(conn);
        let vfs = self.connector().connect(&source)?;
        Ok(pa_vfs::files::writability(vfs.as_ref())?)
    }

    /// Whether the source deletes its media itself when its owner asks
    /// (SRV-030, [`pa_vfs::MediaDeleter`]). Asks no network.
    pub fn source_deletes(&self, source_id: i64) -> Result<bool, Error> {
        Ok(self.connect(source_id)?.as_media_deleter().is_some())
    }

    /// Rescan of `(folder, recursive)` pairs; a damaged database is
    /// repaired and the rescan runs once more (BUG-076, as in
    /// [`scan`](Self::scan)).
    fn rescan(
        &self,
        source_id: i64,
        folders: &[(VfsPath, bool)],
        cancel: &CancelToken,
    ) -> Result<RescanReport, Error> {
        self.daily_check();
        let done = match self.rescan_once(source_id, folders, cancel) {
            Err(e) if e.is_corrupt() => {
                tracing::warn!(target: "pa_catalog::scan", "rescan met a damaged database: {e}");
                match self.check_integrity(true) {
                    Ok(Some(_)) => self.rescan_once(source_id, folders, cancel),
                    _ => Err(e),
                }
            }
            r => r,
        };
        if cancel.is_cancelled() {
            self.owe_scan(source_id);
        }
        done
    }

    /// BUG-221: a rescan cancelled half-way may have stored files whose music
    /// tags, groups and titles nobody would read any more, as nothing changes
    /// in those folders. The source is owed a full scan.
    pub(crate) fn owe_scan(&self, source_id: i64) {
        if let Ok(conn) = pa_library::open(&self.path) {
            let _ = conn.execute(
                "UPDATE sources SET last_scan_finished_at_ms = NULL,
                     last_scan_started_at_ms = ifnull(last_scan_started_at_ms, ?2)
                 WHERE id = ?1",
                params![source_id, crate::now_ms()],
            );
        }
    }

    fn rescan_once(
        &self,
        source_id: i64,
        folders: &[(VfsPath, bool)],
        cancel: &CancelToken,
    ) -> Result<RescanReport, Error> {
        let serial = self.scan_lock.lock().unwrap_or_else(|e| e.into_inner());
        let mut conn = pa_library::open(&self.path)?;
        let Some(source) = sources::get(&conn, source_id)? else {
            return Err(Error::NotFound(format!("source {source_id}")));
        };
        // BUG-363: a folder below a nested source is that source's to rescan.
        let nested = sources::nested(&conn, &source)?;
        let (own, theirs): (Vec<_>, Vec<_>) = folders
            .iter()
            .map(|(folder, recursive)| (inside(folder, &nested), folder, *recursive))
            .partition(|(inner, ..)| inner.is_none());
        let folders: Vec<(VfsPath, bool)> =
            own.into_iter().map(|(_, f, r)| (f.clone(), r)).collect();
        let vfs = self.connector().connect(&source)?;
        // BUG-905: as in a full scan, not the list of a minute ago.
        vfs.look_again();
        let vfs: &dyn Vfs = vfs.as_ref();
        let skip: Vec<_> = nested.iter().map(|(folder, _)| folder.clone()).collect();
        let mut out = RescanReport::default();
        for (folder, recursive) in &folders {
            if cancel.is_cancelled() {
                return Ok(out);
            }
            let options = ScanOptions {
                subtree: Some(folder.clone()),
                shallow: !recursive,
                skip: skip.clone(),
                empty_is_real: source.kind == "kinolune",
                ..ScanOptions::default()
            };
            let r = pa_scanner::scan(&mut conn, source_id, vfs, &options, cancel, &mut |_| {})?;
            out.files_seen += n(r.files_seen);
            out.added += n(r.added);
            out.changed += n(r.changed);
            out.restored += n(r.restored);
            out.removed += n(r.marked_missing);
        }
        if out.has_changes() {
            if vfs.knows_hashes() {
                crate::fingerprint::fill_missing(&mut conn, source_id, vfs, &mut |_, _| {})?;
            }
            pa_scanner::index_music(
                &mut conn,
                source_id,
                vfs,
                &MusicOptions {
                    covers: false,
                    ..music_options(vfs)
                },
                cancel,
                &mut |_| {},
            )?;
        }
        let named = crate::recognize::nfo_ids(&conn, source_id)?;
        // Sidecars, NFO and art can change without a media file.
        for (folder, recursive) in &folders {
            if *recursive || !folder.is_root() {
                analyze_subtree(&mut conn, source_id, vfs, folder, &skip, cancel);
            }
        }
        let renamed = crate::recognize::replan_named(&mut conn, source_id, &named)?;
        if out.has_changes() || renamed > 0 {
            // BUG-415: as in a scan, before any file is opened.
            if vfs.knows_hashes() {
                crate::recognize::run_known(&mut conn, source_id)?;
                pa_library::search::sync(&conn)?;
            }
            // A failure here is retried by the next scan.
            crate::fingerprint::fill_missing(&mut conn, source_id, vfs, &mut |_, _| {})?;
            crate::ways::share_facts(&conn, source_id)?;
            let _ = crate::probe::run(
                &conn,
                source_id,
                vfs,
                crate::probe::ProbeScope::All,
                cancel,
                &mut |_, _| {},
            )?;
            let moved = pa_library::fingerprints::follow_moves(&mut conn, source_id)?;
            // DSN-018: before the match of a file moved to a personal folder is
            // planned again, and says no more what it was.
            self.taste_forgets_hidden(&conn, Hidden::Any);
            crate::recognize::replan_moved(&mut conn, source_id, &moved)?;
            crate::import_v0::apply_pending(&conn)?;
            crate::main_title::follow(&mut conn, source_id)?;
            crate::content_kind::classify(&mut conn, source_id)?;
            crate::recognize::run(&mut conn, source_id, &mut |_, _| {})?;
            crate::hash_dataset::apply_known(&mut conn, Some(source_id))?;
            {
                let tx = conn.transaction()?;
                crate::recognize::remove_orphans(&tx)?;
                crate::label_sync::retry_parked(&tx)?;
                tx.commit()?;
            }
            pa_library::search::sync(&conn)?;
        }
        drop(conn);
        drop(serial);
        for (inner, _, recursive) in theirs {
            let Some((id, folder)) = inner else { continue };
            let r = self.rescan_once(id, &[(folder, recursive)], cancel)?;
            out.files_seen += r.files_seen;
            out.added += r.added;
            out.changed += r.changed;
            out.restored += r.restored;
            out.removed += r.removed;
        }
        Ok(out)
    }
}

/// The nested source `folder` belongs to, and its path there.
fn inside(folder: &VfsPath, nested: &[(VfsPath, i64)]) -> Option<(i64, VfsPath)> {
    nested.iter().find_map(|(root, id)| {
        let rest = Path::new(folder.as_str())
            .strip_prefix(root.as_str())
            .ok()?;
        let mut path = VfsPath::root();
        for name in rest {
            path = path.join(name.to_str()?).ok()?;
        }
        Some((*id, path))
    })
}

/// Folder structure of one subtree. A failure leaves the groups as they
/// were until the next full scan.
pub(crate) fn analyze_subtree(
    conn: &mut pa_library::rusqlite::Connection,
    source_id: i64,
    vfs: &dyn Vfs,
    folder: &VfsPath,
    skip: &[VfsPath],
    cancel: &CancelToken,
) {
    let options = FolderOptions {
        subtree: Some(folder.clone()),
        skip: skip.to_vec(),
        ..FolderOptions::default()
    };
    let _ = pa_scanner::analyze_folders(conn, source_id, vfs, &options, cancel, &mut |_| {});
}
