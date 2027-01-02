// SPDX-License-Identifier: MPL-2.0
//! Filling the library on Apple TV itself (TV-008): adding an SMB or WebDAV
//! source, reading its files and fetching posters and descriptions. The
//! same core calls as the Flutter app's (`pa-frb` `sources.rs`,
//! `library.rs`).

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError, Weak};
use std::time::{Duration, Instant};

use pa_catalog as c;
use pa_secrets::SecretString;
use pa_sources::{NewSource, SourceKind, SourceStatus};
use pa_sync::lan::service::SyncService;

use crate::{CoreLibraryBrowser, LibraryBrowseError, PlayCheck};

/// Kinds of sources the TV's own form adds.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum NewSourceKind {
    Smb,
    WebDav,
}

/// The form. Nothing prints the password.
#[derive(Clone, uniffi::Record)]
pub struct NewSourceForm {
    pub kind: NewSourceKind,
    /// `nas.local/Movies`, `smb://192.168.1.2/Movies`,
    /// `https://host/dav`; without a login in it.
    pub address: String,
    /// Empty: a guest.
    pub username: String,
    pub password: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AddedSource {
    /// `None`: nothing was added, see `check`.
    pub source_id: Option<i64>,
    pub check: PlayCheck,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FillStage {
    Connecting,
    /// Listing folders: `files` grows.
    Listing,
    /// Recognising files: `done` of `total`.
    Reading,
    /// Posters and descriptions: `done` of `total`.
    Details,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FillProgress {
    pub stage: FillStage,
    pub files: u64,
    pub done: u64,
    /// 0 while unknown.
    pub total: u64,
}

/// Called on a core thread: return fast.
#[uniffi::export(with_foreign)]
pub trait FillListener: Send + Sync {
    fn on_progress(&self, progress: FillProgress);
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FillReport {
    pub files: u64,
    /// What went wrong along the way, one line per source; secrets masked.
    pub errors: Vec<String>,
    /// The titles, posters and descriptions did not all come: worth another
    /// try ([`CoreLibraryBrowser::describe_library`]). A folder that could
    /// not be read is not this.
    pub details_failed: bool,
    pub cancelled: bool,
}

/// Films of a ready library that appeared after the last fill (BUG-725).
#[derive(Default)]
pub(crate) struct Arrived {
    /// The cache folder and the language of the last fill.
    how: Mutex<Option<(String, String)>>,
    /// Stops the run that describes them.
    stop: Mutex<Option<c::CancelToken>>,
    /// One run of details at a time.
    turn: Mutex<()>,
    /// The last run of details ended with an error (BUG-806).
    owed: AtomicBool,
}

impl Arrived {
    /// BUG-806: after a run that lost the network, the next one asks at once
    /// for the works it failed on, not an hour later.
    fn options(&self) -> c::MetadataOptions {
        let mut options = c::MetadataOptions::default();
        if self.owed.load(Ordering::Relaxed) {
            options.retry_failed_after_ms = -1;
        }
        options
    }

    /// A run ended. One that was stopped says nothing about the rest.
    fn ended(&self, failed: bool, cancelled: bool) {
        if failed || !cancelled {
            self.owed.store(failed, Ordering::Relaxed);
        }
    }
}

/// On a new device the run of details waits this long for the list that is
/// being downloaded: with it a title is known at once, without it each anime waits
/// for its turn at AniList.
const ANIME_PATIENCE: Duration = Duration::from_secs(20);

/// The anime database and the Anime-Lists list, as the Flutter app has them
/// (BUG-902): an anime is asked for by its number, and the answers of the
/// phone are of use here. Without them AniList is searched by name, thirty
/// questions a minute.
#[derive(Default)]
pub(crate) struct AnimeData {
    /// The cache folder of the app, for «Fix match» (TV-026).
    cache: Mutex<Option<String>>,
    /// The database shipped with the app.
    bundled: Mutex<Option<PathBuf>>,
    state: Mutex<AnimeState>,
    loaded: Condvar,
}

#[derive(Default)]
struct AnimeState {
    /// The app asked for it ([`CoreLibraryBrowser::prepare_anime_data`]).
    wanted: bool,
    /// A download goes on.
    running: bool,
    /// The list is not through yet; the database comes after it.
    lists: bool,
    /// The end of the last download, and whether there was a list then.
    last: Option<(Instant, bool)>,
}

/// What is there is not asked for again so soon; without the network the
/// list is missed once, not before every run.
const ANIME_PAUSE: Duration = Duration::from_secs(10 * 60);

/// Without any list the titles found meanwhile would stay as they are for
/// weeks: the next run, a minute later, asks again.
const ANIME_RETRY: Duration = Duration::from_secs(30);

impl AnimeData {
    fn state(&self) -> MutexGuard<'_, AnimeState> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Downloads what is new, on a thread of its own.
    fn refresh(self: &Arc<Self>, cache_dir: &Path) {
        let dir = c::anime_run::updates_dir(cache_dir);
        let db = self.db(cache_dir);
        let has = {
            let dir = dir.clone();
            move || c::anime_run::has_lists(&dir)
        };
        let lists = move || c::anime_run::refresh_lists(&dir);
        self.refresh_with(has, lists, move || {
            c::anime_run::refresh_titles(&db);
            // Built now, not when the first films wait for it.
            let _ = c::anime_run::titles(&db);
        });
    }

    /// The list first, it is small and without it a Russian name has no
    /// number; then the rest. One download at a time.
    fn refresh_with(
        self: &Arc<Self>,
        has: impl Fn() -> bool + Send + 'static,
        lists: impl FnOnce() + Send + 'static,
        rest: impl FnOnce() + Send + 'static,
    ) {
        let there = has();
        let mut state = self.state();
        let pause = if there { ANIME_PAUSE } else { ANIME_RETRY };
        let lately = |(at, had): (Instant, bool)| at.elapsed() < pause && had == there;
        if !state.wanted || state.running || state.last.is_some_and(lately) {
            return;
        }
        state.running = true;
        state.lists = true;
        drop(state);
        // Also after a panic: nobody waits for what does not come.
        struct Done<F: Fn() -> bool>(Arc<AnimeData>, F);
        impl<F: Fn() -> bool> Drop for Done<F> {
            fn drop(&mut self) {
                let has = (self.1)();
                let mut state = self.0.state();
                state.running = false;
                state.lists = false;
                state.last = Some((Instant::now(), has));
                drop(state);
                self.0.loaded.notify_all();
            }
        }
        let done = Done(Arc::clone(self), has);
        std::thread::spawn(move || {
            lists();
            done.0.state().lists = false;
            done.0.loaded.notify_all();
            rest();
        });
    }

    /// Until the list is through.
    fn wait(&self, most: Duration, cancel: &c::CancelToken) {
        let start = Instant::now();
        let mut state = self.state();
        while state.lists && start.elapsed() < most && !cancel.is_cancelled() {
            state = self
                .loaded
                .wait_timeout(state, Duration::from_millis(200))
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
    }

    fn db(&self, cache_dir: &Path) -> c::AnimeDb {
        let bundled = self.bundled.lock().unwrap_or_else(PoisonError::into_inner);
        c::AnimeDb::new(c::anime_run::updates_dir(cache_dir), bundled.clone())
    }

    /// Gives a run what the device has.
    fn give(&self, cache_dir: &Path, to: &mut c::MetadataProviders) {
        to.anime_mappings = c::anime_run::lists(&c::anime_run::updates_dir(cache_dir));
        to.anime_titles = c::anime_run::titles(&self.db(cache_dir));
    }
}

/// What a person types, as an address of the kind.
fn address_of(kind: NewSourceKind, typed: &str) -> Result<String, LibraryBrowseError> {
    let typed = typed.trim().trim_start_matches(r"\\").replace('\\', "/");
    let typed = typed.trim_start_matches("//");
    // Only in front of the host: a folder may have `@` in its name (BUG-266).
    let rest = typed.split_once("://").map_or(typed, |(_, r)| r);
    let host = rest.split(['/', '?', '#']).next().unwrap_or(rest);
    if typed.is_empty() || host.contains('@') {
        return Err(LibraryBrowseError::Invalid {
            details: "the address is empty or has a login in it".into(),
        });
    }
    Ok(match typed.split_once("://") {
        Some(_) => typed.to_owned(),
        None if kind == NewSourceKind::Smb => format!("smb://{typed}"),
        // A bare name is our guess: the safe one.
        None => format!("https://{typed}"),
    })
}

/// Whether the source is still to be read: no scan of it ended, or the last
/// one ended with an error (its server was off or asleep, BUG-266). An error
/// after a good scan counts too: one scan too many, never one too few.
fn unread(status: &SourceStatus) -> bool {
    match (status.last_scan_finished_at_ms, status.last_error_at_ms) {
        (None, _) => true,
        (Some(end), Some(error)) => error >= end,
        (Some(_), None) => false,
    }
}

/// `Movies` of `smb://nas/media/Movies`, else the host.
fn name_of(address: &str) -> String {
    let rest = address.split_once("://").map_or(address, |(_, r)| r);
    let last = rest.trim_end_matches('/').rsplit('/').next();
    last.unwrap_or(rest).to_owned()
}

impl CoreLibraryBrowser {
    /// The sync to tell about edited sources.
    pub(crate) fn set_family(&self, service: &Arc<SyncService>) {
        *self.family.lock().unwrap_or_else(PoisonError::into_inner) = Arc::downgrade(service);
    }

    /// Sources were added or changed: files open anew, and the devices of
    /// the family hear of a source that syncs.
    pub(crate) fn sources_edited(&self) {
        self.opener.reset();
        if self.catalog.sync_sources().is_ok_and(|n| n > 0) {
            let family: Weak<SyncService> = self
                .family
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .clone();
            if let Some(service) = family.upgrade() {
                service.flush();
            }
        }
    }

    /// BUG-725: films another device brought have neither posters nor
    /// descriptions, and no scan follows. Fetches them as the last fill did
    /// and calls `done`, on a thread of its own; does nothing when there are
    /// none. Before the first fill they wait for it.
    pub(crate) fn describe_arrived(self: &Arc<Self>, done: impl FnOnce() + Send + 'static) {
        let how = self.arrived.how.lock();
        let how = how.unwrap_or_else(PoisonError::into_inner).clone();
        let Some((cache_dir, language)) = how else {
            return;
        };
        if self.catalog.take_ready_undescribed().is_empty() {
            return;
        }
        let token = c::CancelToken::new();
        let mut stop = self
            .arrived
            .stop
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        *stop = Some(token.clone());
        drop(stop);
        let this = Arc::clone(self);
        std::thread::spawn(move || {
            // Without a connection the next fill fetches them.
            let _ = this.details(&cache_dir, &language, &token, &mut |_, _| {});
            done();
        });
    }

    fn token(&self) -> c::CancelToken {
        let token = c::CancelToken::new();
        *self.filling.lock().unwrap_or_else(PoisonError::into_inner) = Some(token.clone());
        token
    }
}

#[uniffi::export]
impl CoreLibraryBrowser {
    /// The shared folders of an SMB server, for the form. Blocks on the
    /// network.
    pub fn smb_shares(
        &self,
        host: String,
        username: String,
        password: String,
    ) -> Result<Vec<String>, LibraryBrowseError> {
        let login = smb_login(&host, &username, password)?;
        let shares = pa_sources::smb_shares(&login).map_err(|e| LibraryBrowseError::Failed {
            details: e.to_string(),
        })?;
        Ok(shares.into_iter().map(|s| s.name).collect())
    }

    /// Adds a source and opens it once. If it does not open it is not kept
    /// and `check` says why, so the form stays as it was typed. The
    /// password goes into the secret store only. Blocks on the network.
    pub fn add_source(&self, form: NewSourceForm) -> Result<AddedSource, LibraryBrowseError> {
        let manager = self
            .manager()
            .ok_or_else(|| LibraryBrowseError::Unavailable {
                details: "sources are not connected".into(),
            })?;
        let address = address_of(form.kind, &form.address)?;
        let kind = match form.kind {
            NewSourceKind::Smb => SourceKind::Smb,
            NewSourceKind::WebDav => SourceKind::WebDav,
        };
        let mut new = NewSource::new(kind, name_of(&address), address);
        let username = form.username.trim();
        if !username.is_empty() {
            new = new.with_login(username, SecretString::new(form.password));
        }
        let source = manager
            .create(new)
            .map_err(|e| LibraryBrowseError::Invalid {
                details: e.to_string(),
            })?;
        let check = self.check_source(source.id);
        if check != PlayCheck::Ready {
            let _ = manager.delete(source.id);
            return Ok(AddedSource {
                source_id: None,
                check,
            });
        }
        // BUG-793: only now that it opened, see `share_new`. If this fails,
        // the source still works on this device.
        let _ = manager.share_new(source.id);
        self.sources_edited();
        Ok(AddedSource {
            source_id: Some(source.id),
            check,
        })
    }

    /// Reads the files of `source_id` (`None`: of every source), then
    /// fetches titles, posters and descriptions in `language` (`ru-RU`)
    /// with a cache in `cache_dir` (empty: files only). Blocks until it is
    /// done or [`stop_filling`](Self::stop_filling); what was found by then
    /// stays.
    pub fn fill_library(
        &self,
        source_id: Option<i64>,
        cache_dir: String,
        language: String,
        listener: Arc<dyn FillListener>,
    ) -> Result<FillReport, LibraryBrowseError> {
        let token = self.token();
        if !cache_dir.is_empty() {
            *self
                .arrived
                .how
                .lock()
                .unwrap_or_else(PoisonError::into_inner) =
                Some((cache_dir.clone(), language.clone()));
        }
        let mut report = FillReport {
            files: 0,
            errors: Vec::new(),
            details_failed: false,
            cancelled: false,
        };
        self.catalog.scan(source_id, &token, &mut |u| {
            report.files = report.files.max(u.files_found);
            report.errors.extend(u.error);
            let stage = match u.phase {
                c::ScanPhase::Connecting => FillStage::Connecting,
                c::ScanPhase::Scanning => FillStage::Listing,
                c::ScanPhase::Analyzing => FillStage::Reading,
                c::ScanPhase::Done => return,
            };
            listener.on_progress(FillProgress {
                stage,
                files: u.files_found,
                done: u.processed,
                total: u.total.unwrap_or(0),
            });
        })?;
        if !cache_dir.is_empty() && !token.is_cancelled() {
            let files = report.files;
            if let Err(e) = self.details(&cache_dir, &language, &token, &mut |done, total| {
                listener.on_progress(FillProgress {
                    stage: FillStage::Details,
                    files,
                    done: done as u64,
                    total: total as u64,
                });
            }) {
                // The files are in the library; posters can come later.
                report.errors.push(e);
                report.details_failed = true;
            }
        }
        if !token.is_cancelled() {
            // BUG-152: the later episodes of every show and the extras are
            // probed after the titles and posters (LIB-023). What cannot be
            // read now is tried again on the next scan: no error here.
            let files = report.files;
            self.catalog.probe_deferred(&token, &mut |u| {
                if u.error.is_some() {
                    return;
                }
                listener.on_progress(FillProgress {
                    stage: FillStage::Reading,
                    files,
                    done: u.processed,
                    total: u.total.unwrap_or(0),
                });
            })?;
        }
        report.cancelled = token.is_cancelled();
        Ok(report)
    }

    /// The second half of [`fill_library`](Self::fill_library) alone: titles,
    /// posters and descriptions of what is in the library (BUG-806). The
    /// sources are not read again.
    pub fn describe_library(
        &self,
        cache_dir: String,
        language: String,
        listener: Arc<dyn FillListener>,
    ) -> Result<FillReport, LibraryBrowseError> {
        let token = self.token();
        let failed = self
            .details(&cache_dir, &language, &token, &mut |done, total| {
                listener.on_progress(FillProgress {
                    stage: FillStage::Details,
                    files: 0,
                    done: done as u64,
                    total: total as u64,
                });
            })
            .err();
        Ok(FillReport {
            files: 0,
            details_failed: failed.is_some(),
            errors: failed.into_iter().collect(),
            cancelled: token.is_cancelled(),
        })
    }

    /// The last run of details did not bring everything, whoever began it:
    /// worth a [`describe_library`](Self::describe_library) (BUG-909).
    pub fn details_owed(&self) -> bool {
        self.arrived.owed.load(Ordering::Relaxed)
    }

    /// Sources whose files were never read to the end on this device: they
    /// came from another device of the family, the app was closed during the
    /// scan, or the server did not answer; and the ones an older version of
    /// the app recognized. A source without its password waits for it.
    pub fn sources_to_fill(&self) -> Result<Vec<i64>, LibraryBrowseError> {
        let Some(manager) = self.manager() else {
            return Ok(Vec::new());
        };
        let all = manager.list().map_err(|e| LibraryBrowseError::Failed {
            details: e.to_string(),
        })?;
        // BUG-906: what an older version decided is reviewed by a scan.
        let review = self.catalog.sources_to_review().unwrap_or_default();
        Ok(all
            .into_iter()
            .filter(|s| s.enabled && s.scan_into_library)
            .filter(|s| unread(&s.status) || review.contains(&s.id))
            .map(|s| s.id)
            .filter(|id| !manager.password_missing(*id).unwrap_or(true))
            .collect())
    }

    /// Passes what is known about the library on to the other devices of the
    /// person, and takes what they know (SYNC-027). `cache_dir` as for
    /// [`fill_library`](Self::fill_library); call it before the family sync
    /// starts.
    pub fn share_ready(&self, cache_dir: String) -> Result<(), LibraryBrowseError> {
        self.catalog
            .share_ready(std::path::Path::new(&cache_dir))
            .map_err(|e| LibraryBrowseError::Unavailable {
                details: e.to_string(),
            })
    }

    /// Makes the anime data ready in the background: `bundled` is the
    /// database shipped with the app, if any; upstream is asked at most once
    /// a day (BUG-902). `cache_dir` as for
    /// [`fill_library`](Self::fill_library); call it when the app opens.
    pub fn prepare_anime_data(&self, cache_dir: String, bundled: Option<String>) {
        *self
            .anime
            .bundled
            .lock()
            .unwrap_or_else(PoisonError::into_inner) = bundled.map(PathBuf::from);
        *self
            .anime
            .cache
            .lock()
            .unwrap_or_else(PoisonError::into_inner) = Some(cache_dir.clone());
        self.anime.state().wanted = true;
        self.anime.refresh(Path::new(&cache_dir));
    }

    /// Ends [`fill_library`](Self::fill_library) soon.
    pub fn stop_filling(&self) {
        for running in [&self.filling, &self.arrived.stop] {
            if let Some(token) = &*running.lock().unwrap_or_else(PoisonError::into_inner) {
                token.cancel();
            }
        }
    }
}

impl CoreLibraryBrowser {
    /// The cache folder «Fix match» works with (TV-026).
    pub(crate) fn match_dir(&self) -> Result<String, LibraryBrowseError> {
        let dir = self.anime.cache.lock();
        dir.unwrap_or_else(PoisonError::into_inner)
            .clone()
            .ok_or_else(|| LibraryBrowseError::Unavailable {
                details: "no cache folder yet".into(),
            })
    }

    /// The providers of a search by hand: what the device has, nothing is
    /// downloaded for it.
    pub(crate) fn match_providers(
        &self,
        language: &str,
    ) -> Result<c::MetadataProviders, LibraryBrowseError> {
        let dir = PathBuf::from(self.match_dir()?);
        self.providers(&dir, language)
            .map_err(|details| LibraryBrowseError::Failed { details })
    }

    fn providers(&self, dir: &Path, language: &str) -> Result<c::MetadataProviders, String> {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        let cache = pa_metadata::cache::SqliteCache::open(&dir.join("provider-cache.sqlite"))
            .map_err(|e| e.to_string())?;
        // SRV-032: the own server knows most of it already.
        let cache = self.catalog.shared_answers(Arc::new(cache));
        let mut providers = c::MetadataProviders::live(cache, None, language);
        self.anime.give(dir, &mut providers);
        Ok(providers)
    }

    pub(crate) fn details(
        &self,
        cache_dir: &str,
        language: &str,
        token: &c::CancelToken,
        on_progress: &mut dyn FnMut(usize, usize),
    ) -> Result<(), String> {
        let _turn = self
            .arrived
            .turn
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        // This run describes what came until now.
        self.catalog.take_ready_undescribed();
        let result = self.fetch_details(cache_dir, language, token, on_progress);
        self.arrived.ended(result.is_err(), token.is_cancelled());
        result
    }

    fn fetch_details(
        &self,
        cache_dir: &str,
        language: &str,
        token: &c::CancelToken,
        on_progress: &mut dyn FnMut(usize, usize),
    ) -> Result<(), String> {
        let dir = PathBuf::from(cache_dir);
        // Once a day at most; again at once after the cache was cleared.
        self.anime.refresh(&dir);
        if !c::anime_run::has_lists(&c::anime_run::updates_dir(&dir)) {
            self.anime.wait(ANIME_PATIENCE, token);
        }
        let providers = self.providers(&dir, language)?;
        if let Some(tmdb) = &providers.tmdb {
            // TMDB terms: nothing cached for longer than six months.
            tmdb.purge_expired();
        }
        let options = self.arrived.options();
        let report = self
            .catalog
            .fetch_metadata(&providers, &options, token, on_progress)
            .map_err(|e| e.to_string())?;
        // BUG-909: AniList did not answer about a few works: TMDB may have
        // no poster of them, and nobody asks again for them alone.
        let waits = !token.is_cancelled()
            && self
                .catalog
                .pending_work(language, true)
                .is_ok_and(|p| p.anime_pending > 0);
        let missed = waits.then(|| "AniList did not answer about every title".to_owned());
        report.error.or(missed).map_or(Ok(()), Err)
    }
}

fn smb_login(
    host: &str,
    username: &str,
    password: String,
) -> Result<pa_sources::SmbLogin, LibraryBrowseError> {
    let address = address_of(NewSourceKind::Smb, host)?;
    let username = username.trim();
    Ok(pa_sources::SmbLogin {
        server: name_host(&address),
        username: (!username.is_empty()).then(|| username.to_owned()),
        password: (!username.is_empty()).then(|| SecretString::new(password)),
        options: pa_sources::SourceOptions::default(),
    })
}

/// `nas.local` of `smb://nas.local/Movies`.
fn name_host(address: &str) -> String {
    let rest = address.split_once("://").map_or(address, |(_, r)| r);
    rest.split('/').next().unwrap_or(rest).to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// BUG-806: films that failed without a network are asked for again by
    /// the next run, until one ends well.
    #[test]
    fn a_lost_network_is_made_up_for() {
        let hour = c::MetadataOptions::default().retry_failed_after_ms;
        let arrived = Arrived::default();
        assert_eq!(arrived.options().retry_failed_after_ms, hour);
        arrived.ended(true, false);
        assert_eq!(arrived.options().retry_failed_after_ms, -1);
        // Stopped before it was through.
        arrived.ended(false, true);
        assert_eq!(arrived.options().retry_failed_after_ms, -1);
        arrived.ended(false, false);
        assert_eq!(arrived.options(), c::MetadataOptions::default());
    }

    /// BUG-902: the details wait for the anime data that is on its way, not
    /// for ever, and not at all when nothing comes.
    #[test]
    fn the_details_wait_for_the_anime_data_a_little() {
        let token = c::CancelToken::new();
        let data = Arc::new(AnimeData::default());
        let spent = |most: Duration| {
            let start = std::time::Instant::now();
            data.wait(most, &token);
            start.elapsed()
        };
        assert!(spent(Duration::from_secs(5)) < Duration::from_secs(1));
        // Not before the app asked for it.
        data.refresh_with(|| false, || unreachable!(), || unreachable!());
        data.state().wanted = true;
        let (done, wait) = std::sync::mpsc::channel::<()>();
        let (end, rest) = std::sync::mpsc::channel::<()>();
        let lists = move || {
            let _ = wait.recv();
        };
        data.refresh_with(
            || false,
            lists,
            move || {
                let _ = rest.recv();
            },
        );
        // One at a time: this one is not run.
        data.refresh_with(|| false, || unreachable!(), || unreachable!());
        assert!(spent(Duration::from_millis(300)) >= Duration::from_millis(300));
        drop(done);
        // The large database is still on its way.
        assert!(spent(Duration::from_secs(20)) < Duration::from_secs(10));
        assert!(data.state().running);
        drop(end);
        let over = |data: &AnimeData| {
            while data.state().running {
                std::thread::sleep(Duration::from_millis(5));
            }
        };
        over(&data);
        // Not again so soon, unless the list is gone or has come.
        data.refresh_with(|| false, || unreachable!(), || unreachable!());
        assert!(!data.state().running);
        // Without a list the next run asks again much sooner than with one.
        let ago = |past: Duration, had: bool| {
            data.state().last = Instant::now().checked_sub(past).map(|t| (t, had));
        };
        ago(ANIME_RETRY * 2, true);
        data.refresh_with(|| true, || unreachable!(), || unreachable!());
        ago(ANIME_RETRY * 2, false);
        let (asked, hears) = std::sync::mpsc::channel();
        data.refresh_with(|| false, move || asked.send(()).unwrap(), || ());
        assert!(hears.recv_timeout(Duration::from_secs(10)).is_ok());
        over(&data);
        // A download that broke does not hold the next run.
        data.refresh_with(|| true, || panic!("broken"), || ());
        assert!(spent(Duration::from_secs(20)) < Duration::from_secs(10));
        over(&data);
        // Nothing was downloaded: a run goes on without it.
        let dir = tempfile::tempdir().unwrap();
        let mut providers = c::MetadataProviders::default();
        data.give(dir.path(), &mut providers);
        assert!(providers.anime_titles.is_none() && providers.anime_mappings.is_none());
    }

    #[test]
    fn what_people_type_becomes_an_address() {
        let smb = |t: &str| address_of(NewSourceKind::Smb, t).unwrap();
        assert_eq!(smb(" nas.local/Movies "), "smb://nas.local/Movies");
        assert_eq!(smb(r"\\NAS\Movies\New"), "smb://NAS/Movies/New");
        assert_eq!(smb("smb://nas/Movies"), "smb://nas/Movies");
        let dav = address_of(NewSourceKind::WebDav, "host/dav").unwrap();
        assert_eq!(dav, "https://host/dav");
        assert!(address_of(NewSourceKind::Smb, "smb://me:secret@nas/Movies").is_err());
        assert!(address_of(NewSourceKind::Smb, "me@nas/Movies").is_err());
        assert!(address_of(NewSourceKind::WebDav, "https://me:secret@host/dav").is_err());
        assert!(address_of(NewSourceKind::Smb, "  ").is_err());
        // BUG-266: `@` in a folder is no login.
        assert_eq!(smb("nas/Movies/@new"), "smb://nas/Movies/@new");
        let mail = "https://host/dav/files/me@example.com/";
        assert_eq!(address_of(NewSourceKind::WebDav, mail).unwrap(), mail);
        assert_eq!(name_of("smb://nas/media/Movies/"), "Movies");
        assert_eq!(name_of("smb://nas"), "nas");
        assert_eq!(name_host("smb://nas.local/Movies"), "nas.local");
    }
}
