// SPDX-License-Identifier: MPL-2.0
//! Container probe of new and changed files in the scan pipeline (LIB-006).
//!
//! Every file the scan left unprobed is read through the source's [`Vfs`]
//! (local, SMB, WebDAV alike) and gets `duration_ms`, `container`,
//! `video_json`, `audio_langs`, `sub_langs` and `audio_formats`
//! ([`pa_probe::store`]). Recognition uses the duration, the library
//! queries (LIB-009) the video and audio columns.
//!
//! LIB-023 (large network libraries):
//! - files are probed [`WORKERS`] at a time, each on its own connection of
//!   the source's pool, and written by this thread;
//! - a probe reads only the head and the tail window of `pa-probe`: the
//!   source is opened for random access, so a network backend does not
//!   stream read-ahead blocks of a 60 GB remux behind libavformat;
//! - before recognition only what recognition needs is probed
//!   ([`ProbeScope::First`]): every file except the later episodes of a
//!   series folder, whose first episode stands for them. The rest is probed
//!   after the metadata run ([`Catalog::probe_deferred`]), so titles and
//!   posters of a library of thousands of episodes do not wait for
//!   thousands of probes;
//! - every file is tried **once per run**. A file that fails with an error
//!   that may pass (timeout, dropped connection) stays pending for the next
//!   scan; before LIB-023 such files were picked again by every batch, so a
//!   few unreachable files slowed the probe of the rest to a crawl and 32 of
//!   them stopped it.
//!
//! BUG-152: extras in a folder of their own (`Featurettes/`) have no `files`
//! row; [`ProbeScope::All`] reads their duration last, into `group_assets`.
//!
//! FFmpeg is loaded at run time; without it the step is skipped and the
//! files stay pending for a later scan.

use std::collections::HashSet;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, mpsc};
use std::time::Duration;

use pa_library::rusqlite::{Connection, params};
use pa_probe::store::{mark_unreadable, store};
use pa_probe::{Ffmpeg, MediaInfo, ProbeError, ProbeErrorKind, ProbeOptions};
use pa_scanner::CancelToken;
use pa_sources::film_first::{self, Pace};
use pa_vfs::{Vfs, VfsPath};

use crate::scan::{ScanPhase, ScanStep, ScanUpdate};
use crate::{Catalog, Error, sources};

/// Which pending files a probe run takes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ProbeScope {
    /// Before recognition: all but the later episodes of series folders.
    First,
    /// Everything pending.
    All,
}

/// Later episodes of the series folders of `source_id`: probed after the
/// metadata run.
fn deferred(conn: &Connection, source_id: i64) -> Result<HashSet<String>, Error> {
    let mut out = HashSet::new();
    for g in pa_library::groups::source_groups(conn, source_id)? {
        if g.group.kind != pa_library::groups::GroupKind::SeriesFolder {
            continue;
        }
        let mut videos: Vec<&str> = g.group.playable().map(|e| e.path.as_str()).collect();
        videos.sort_unstable();
        out.extend(videos.into_iter().skip(1).map(str::to_owned));
    }
    Ok(out)
}

/// Files probed at once. A network source pools a handful of connections
/// (SMB: 6); four probes keep them busy without starving playback.
pub(crate) const WORKERS: usize = 4;

/// How often a run looks whether it has to give way to a film (BUG-750).
const LOOK_EVERY: Duration = Duration::from_millis(500);

/// Files written per transaction.
const WRITE_BATCH: usize = 16;

/// What happened to one file.
enum Probed {
    Info(Box<MediaInfo>),
    /// libavformat cannot read it, or the source refuses it for good:
    /// marked probed without data until the file changes.
    Unreadable,
    /// May pass (timeout, connection dropped): left for the next scan.
    Later,
    /// FFmpeg failed as a whole or the run was cancelled.
    Stop(ProbeError),
}

fn probe_one(vfs: &dyn Vfs, ffmpeg: &Ffmpeg, options: &ProbeOptions, path: &str) -> Probed {
    let src = match VfsPath::parse(path).and_then(|p| crate::connect::open_media(vfs, &p)) {
        Ok(src) => src,
        Err(e) => return source_failure(&e),
    };
    // Head and tail only: no read-ahead behind libavformat.
    src.hint_random_access();
    match ffmpeg.probe(Arc::from(src), options) {
        Ok(info) => Probed::Info(Box::new(info)),
        Err(e) if e.kind() == ProbeErrorKind::Source => {
            if e.is_retryable() {
                Probed::Later
            } else {
                Probed::Unreadable
            }
        }
        Err(e) if e.is_retryable() => Probed::Stop(e),
        Err(_) => Probed::Unreadable,
    }
}

/// A file the source would not open: later if that may pass.
fn source_failure(e: &pa_vfs::VfsError) -> Probed {
    if e.kind().is_transient() {
        Probed::Later
    } else {
        Probed::Unreadable
    }
}

/// Probes the pending files of `source_id`. Returns a message for the user
/// when probing stopped early (FFmpeg failed mid-way) or files are left for
/// the next scan; `None` when done or FFmpeg is not installed.
pub(crate) fn run(
    conn: &Connection,
    source_id: i64,
    vfs: &dyn Vfs,
    scope: ProbeScope,
    cancel: &CancelToken,
    on_progress: &mut dyn FnMut(usize, usize),
) -> Result<Option<String>, Error> {
    let mut files = pa_probe::store::pending_files(conn, source_id, usize::MAX)?;
    if scope == ProbeScope::First && !files.is_empty() {
        let later = deferred(conn, source_id)?;
        files.retain(|(_, path)| !later.contains(path));
    }
    let extras = match scope {
        ProbeScope::First => Vec::new(),
        ProbeScope::All => pending_extras(conn, source_id)?,
    };
    if files.is_empty() && extras.is_empty() {
        return Ok(None);
    }
    // BUG-750: outside the home the link belongs to the film.
    let local = sources::is_local(conn, source_id)?;
    let pace = move || film_first::heavy(source_id, local);
    if pace() == Pace::NotNow {
        tracing::info!(
            target: "pa_catalog::probe",
            source_id,
            pending = files.len() + extras.len(),
            "probe put off: outside the home"
        );
        return Ok(None);
    }
    let ffmpeg = match Ffmpeg::shared() {
        Ok(f) => f,
        Err(e) => {
            // No FFmpeg here (tests, a build without it): durations stay
            // empty. Said in the log: a client that ships FFmpeg where the
            // loader does not look loses every duration silently (BUG-088).
            tracing::warn!(
                target: "pa_catalog::probe",
                pending = files.len() + extras.len(),
                "probe skipped, FFmpeg not loaded: {e}"
            );
            return Ok(None);
        }
    };
    let stop = Arc::new(AtomicBool::new(false));
    let options = ProbeOptions {
        cancel: Some(Arc::clone(&stop)),
        ..ProbeOptions::default()
    };
    let probe = |path: &str| probe_one(vfs, ffmpeg, &options, path);
    let total = files.len() + extras.len();
    let message = run_with(
        conn,
        &probe,
        &save_file,
        &stop,
        &pace,
        &files,
        cancel,
        &mut |d, _| {
            on_progress(d, total);
        },
    )?;
    // FFmpeg itself failed, or the run was cancelled: the rest is for later.
    if stop.load(Ordering::Relaxed) || cancel.is_cancelled() {
        return Ok(message);
    }
    let of_extras = run_with(
        conn,
        &probe,
        &save_extra,
        &stop,
        &pace,
        &extras,
        cancel,
        &mut |d, _| on_progress(files.len() + d, total),
    )?;
    Ok(message.or(of_extras))
}

/// Writes what a probe found; `Later` and `Stop` write nothing.
type Save = dyn Fn(&Connection, i64, Probed, i64) -> Result<(), Error>;

fn save_file(conn: &Connection, id: i64, probed: Probed, now_ms: i64) -> Result<(), Error> {
    match probed {
        Probed::Info(info) => store(conn, id, &info, now_ms)?,
        Probed::Unreadable => mark_unreadable(conn, id, now_ms)?,
        Probed::Later | Probed::Stop(_) => {}
    }
    Ok(())
}

/// An extra without a `files` row: its duration is all the card shows.
fn save_extra(conn: &Connection, id: i64, probed: Probed, now_ms: i64) -> Result<(), Error> {
    let duration = match probed {
        Probed::Info(info) => info
            .duration_ms
            .and_then(|ms| i64::try_from(ms).ok())
            .filter(|ms| *ms > 0),
        Probed::Unreadable => None,
        Probed::Later | Probed::Stop(_) => return Ok(()),
    };
    conn.prepare_cached(
        "UPDATE group_assets SET duration_ms = ?2, probed_at_ms = ?3 WHERE id = ?1",
    )?
    .execute(params![id, duration, now_ms])?;
    Ok(())
}

const PENDING_EXTRAS: &str = "FROM group_assets ga JOIN file_groups g ON g.id = ga.group_id
     WHERE g.source_id = ?1 AND ga.role = 'extra' AND ga.file_id IS NULL
       AND ga.probed_at_ms IS NULL";

/// Extras of `source_id` the probe has not read.
fn pending_extras(conn: &Connection, source_id: i64) -> Result<Vec<(i64, String)>, Error> {
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT ga.id, ga.path {PENDING_EXTRAS} ORDER BY ga.id"
    ))?;
    let rows = stmt.query_map([source_id], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

#[allow(clippy::too_many_arguments)] // Each is a part of one run.
fn run_with(
    conn: &Connection,
    probe: &(dyn Fn(&str) -> Probed + Sync),
    save: &Save,
    stop: &AtomicBool,
    pace: &(dyn Fn() -> Pace + Sync),
    files: &[(i64, String)],
    cancel: &CancelToken,
    on_progress: &mut dyn FnMut(usize, usize),
) -> Result<Option<String>, Error> {
    let total = files.len();
    if total == 0 {
        return Ok(None);
    }
    let next = AtomicUsize::new(0);
    let (tx, rx) = mpsc::channel::<(usize, Probed)>();
    on_progress(0, total);
    std::thread::scope(|scope| -> Result<Option<String>, Error> {
        for worker in 0..WORKERS.clamp(1, total) {
            let tx = tx.clone();
            let next = &next;
            scope.spawn(move || {
                while !stop.load(Ordering::Relaxed) && !cancel.is_cancelled() {
                    // While a film plays at home, one of them goes on.
                    if worker > 0
                        && pace() == Pace::OneByOne
                        && next.load(Ordering::Relaxed) < total
                    {
                        std::thread::sleep(LOOK_EVERY);
                        continue;
                    }
                    let i = next.fetch_add(1, Ordering::Relaxed);
                    let Some((_, path)) = files.get(i) else { break };
                    // A bug on one file costs that file, not the scan.
                    let probed = crate::guard::per_file("probe", path, || probe(path))
                        .unwrap_or(Probed::Unreadable);
                    if tx.send((i, probed)).is_err() {
                        break;
                    }
                }
            });
        }
        drop(tx);
        let mut done = 0;
        let mut later = 0;
        let mut message = None;
        let mut pending: Vec<(i64, Probed)> = Vec::with_capacity(WRITE_BATCH);
        let write = |pending: &mut Vec<(i64, Probed)>| -> Result<(), Error> {
            if pending.is_empty() {
                return Ok(());
            }
            let now = crate::now_ms();
            let tx = conn.unchecked_transaction()?;
            pending
                .drain(..)
                .try_for_each(|(id, p)| save(&tx, id, p, now))?;
            tx.commit()?;
            Ok(())
        };
        let result = (|| -> Result<(), Error> {
            loop {
                // A run that has to give way stops in the middle of a file
                // too; what it has not read stays pending.
                if cancel.is_cancelled() || pace() == Pace::NotNow {
                    stop.store(true, Ordering::Relaxed);
                }
                let (i, probed) = match rx.recv_timeout(LOOK_EVERY) {
                    Ok(found) => found,
                    Err(mpsc::RecvTimeoutError::Timeout) => continue,
                    Err(mpsc::RecvTimeoutError::Disconnected) => break,
                };
                match probed {
                    Probed::Stop(e) => {
                        if !stop.swap(true, Ordering::Relaxed) && !cancel.is_cancelled() {
                            message = Some(format!("probe: {e}"));
                        }
                        continue;
                    }
                    Probed::Later => later += 1,
                    _ => {}
                }
                pending.push((files[i].0, probed));
                done += 1;
                if pending.len() >= WRITE_BATCH {
                    write(&mut pending)?;
                }
                on_progress(done, total);
            }
            write(&mut pending)
        })();
        if result.is_err() {
            stop.store(true, Ordering::Relaxed);
        }
        result?;
        if message.is_none() && later > 0 {
            message = Some(format!(
                "probe: {later} files could not be read now, they are tried again on the next scan"
            ));
        }
        Ok(message)
    })
}

/// Number of files and extras of `source_id` waiting for a probe.
fn pending_count(conn: &Connection, source_id: i64) -> Result<i64, Error> {
    let files: i64 = conn.query_row(
        "SELECT count(*) FROM files
         WHERE source_id = ?1 AND probed_at_ms IS NULL AND missing_since_ms IS NULL",
        [source_id],
        |r| r.get(0),
    )?;
    let extras: i64 = conn.query_row(
        &format!("SELECT count(*) {PENDING_EXTRAS}"),
        [source_id],
        |r| r.get(0),
    )?;
    Ok(files + extras)
}

impl Catalog {
    /// Probes what the scans left for later ([`ProbeScope::First`]): the
    /// later episodes of series folders, extras without a `files` row, and
    /// files that could not be read last time. Run it after the metadata run; serialized with scans.
    /// Updates are [`ScanStep::Probing`]; a source that cannot be reached
    /// is reported and skipped.
    pub fn probe_deferred(
        &self,
        cancel: &CancelToken,
        on_update: &mut dyn FnMut(ScanUpdate),
    ) -> Result<(), Error> {
        let _serial = self.scan_lock.lock().unwrap_or_else(|e| e.into_inner());
        let mut conn = pa_library::open(&self.path)?;
        for src in sources::list(&conn)? {
            if cancel.is_cancelled() {
                break;
            }
            self.ready_apply(&mut conn, src.id)?;
            // Nothing to do: do not wake a network share up.
            if pending_count(&conn, src.id)? == 0 {
                continue;
            }
            let update = |processed: usize, total: usize| {
                let mut u = ScanUpdate::new(ScanPhase::Analyzing, Some(src.id), 0);
                u.step = ScanStep::Probing;
                u.processed = processed as u64;
                u.total = Some(total as u64);
                u
            };
            let vfs = match self.connector().connect(&src) {
                Ok(v) => v,
                Err(e) => {
                    let mut u = update(0, 0);
                    u.fail("unreachable", format!("{}: {e}", src.name));
                    on_update(u);
                    continue;
                }
            };
            let message = run(
                &conn,
                src.id,
                vfs.as_ref(),
                ProbeScope::All,
                cancel,
                &mut |d, t| {
                    on_update(update(d, t));
                },
            )?;
            if let Some(m) = message {
                let mut u = update(0, 0);
                u.fail("io", format!("{}: {m}", src.name));
                on_update(u);
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pa_vfs::{ErrorKind, VfsError};
    use std::sync::Mutex;
    use std::time::Duration;

    /// BUG-152: an extra in its own folder gets a duration; a file that
    /// cannot be read is not tried again, one that timed out is.
    #[test]
    fn extras_without_a_files_row_get_a_duration() {
        let (conn, _) = library(0, 0);
        conn.execute_batch(
            "INSERT INTO file_groups (id, source_id, kind, root_path, skeleton)
             VALUES (1, 1, 'movie_folder', '/M', 'm');
             INSERT INTO group_assets (id, group_id, path, role, extra_type) VALUES
                 (1, 1, '/M/Featurettes/a.mkv', 'extra', 'featurette'),
                 (2, 1, '/M/Featurettes/b.mkv', 'extra', 'featurette'),
                 (3, 1, '/M/Featurettes/c.mkv', 'extra', 'featurette'),
                 (4, 1, '/M/poster.jpg', 'art', NULL);",
        )
        .unwrap();
        let extras = pending_extras(&conn, 1).unwrap();
        assert_eq!(extras.len(), 3, "art is not probed");
        assert_eq!(pending_count(&conn, 1).unwrap(), 3);
        let probe = |path: &str| match path {
            "/M/Featurettes/a.mkv" => Probed::Info(Box::new(MediaInfo {
                duration_ms: Some(95_000),
                ..MediaInfo::default()
            })),
            "/M/Featurettes/b.mkv" => Probed::Unreadable,
            _ => Probed::Later,
        };
        run_with(
            &conn,
            &probe,
            &save_extra,
            &AtomicBool::new(false),
            &|| Pace::Free,
            &extras,
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
        let duration: i64 = conn
            .query_row(
                "SELECT duration_ms FROM group_assets WHERE id = 1",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(duration, 95_000);
        let left = pending_extras(&conn, 1).unwrap();
        assert_eq!(left, [(3, "/M/Featurettes/c.mkv".to_owned())]);
    }

    fn library(n_slow: usize, n_ok: usize) -> (Connection, Vec<(i64, String)>) {
        let conn = pa_library::open_in_memory().unwrap();
        conn.execute(
            "INSERT INTO sources (id, kind, name, uri, created_at_ms)
             VALUES (1, 'smb', 'NAS', 'smb://nas/media', 0)",
            [],
        )
        .unwrap();
        for i in 0..n_slow + n_ok {
            let name = if i < n_slow {
                format!("/slow/{i:03}.mkv")
            } else {
                format!("/ok/{i:03}.mkv")
            };
            conn.execute(
                "INSERT INTO files (source_id, path, size_bytes, added_at_ms) VALUES (1, ?1, 1000, 0)",
                params![name],
            )
            .unwrap();
        }
        let files = pa_probe::store::pending_files(&conn, 1, usize::MAX).unwrap();
        (conn, files)
    }

    /// LIB-023 regression: files that time out used to be picked again by
    /// every batch of 32 (oldest first), so each batch re-read them before
    /// any new file and 32 of them stopped the probe for good. Now each
    /// file is opened once per run and the rest of the library is probed.
    #[test]
    fn unreachable_files_do_not_hold_up_the_rest() {
        let (conn, files) = library(40, 60);
        let opens = Mutex::new(Vec::new());
        let probe = |path: &str| {
            opens.lock().unwrap().push(path.to_owned());
            std::thread::sleep(Duration::from_millis(2));
            let e = if path.contains("slow") {
                VfsError::new(ErrorKind::TimedOut, "share did not answer")
            } else {
                VfsError::new(ErrorKind::PermissionDenied, "no access")
            };
            source_failure(&e)
        };
        let mut last = (0, 0);
        let message = run_with(
            &conn,
            &probe,
            &save_file,
            &AtomicBool::new(false),
            &|| Pace::Free,
            &files,
            &CancelToken::new(),
            &mut |d, t| last = (d, t),
        )
        .unwrap();
        assert_eq!(opens.lock().unwrap().len(), 100, "every file opened once");
        assert_eq!(last, (100, 100), "progress reaches the end");
        // The 60 refused files are settled; the 40 slow ones wait for the
        // next scan.
        let left = pa_probe::store::pending_files(&conn, 1, usize::MAX).unwrap();
        assert_eq!(left.len(), 40);
        assert!(left.iter().all(|(_, p)| p.contains("slow")));
        assert!(message.unwrap().contains("40 files"));
    }

    /// A panic on one file (a bug, like the `str` slice inside a Cyrillic
    /// letter of `is_strm`) used to unwind through the workers and fail the
    /// whole scan, so nothing of the source was ever recognized. Now that
    /// file is marked unreadable and the rest is probed.
    #[test]
    fn a_panic_on_one_file_costs_only_that_file() {
        let (conn, files) = library(0, 20);
        let probe = |path: &str| {
            assert!(!path.ends_with("007.mkv"), "bug on {path}");
            Probed::Unreadable
        };
        let mut last = (0, 0);
        let message = run_with(
            &conn,
            &probe,
            &save_file,
            &AtomicBool::new(false),
            &|| Pace::Free,
            &files,
            &CancelToken::new(),
            &mut |d, t| last = (d, t),
        )
        .unwrap();
        assert_eq!(message, None);
        assert_eq!(last, (20, 20), "every file settled");
        assert!(
            pa_probe::store::pending_files(&conn, 1, usize::MAX)
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn cancel_stops_the_workers() {
        let (conn, files) = library(0, 50);
        let cancel = CancelToken::new();
        let stop = AtomicBool::new(false);
        let probe = |_: &str| {
            cancel.cancel();
            Probed::Unreadable
        };
        run_with(
            &conn,
            &probe,
            &save_file,
            &stop,
            &|| Pace::Free,
            &files,
            &cancel,
            &mut |_, _| {},
        )
        .unwrap();
        let left = pa_probe::store::pending_files(&conn, 1, usize::MAX).unwrap();
        assert!(left.len() > 30, "stopped early, {} left", left.len());
    }

    /// BUG-750: a film at home leaves one reader, a film outside none; what
    /// was not read stays pending.
    #[test]
    fn a_film_comes_first() {
        let (conn, files) = library(40, 0);
        let (busy, most, read) = (
            AtomicUsize::new(0),
            AtomicUsize::new(0),
            AtomicUsize::new(0),
        );
        let probe = |_: &str| {
            most.fetch_max(busy.fetch_add(1, Ordering::SeqCst) + 1, Ordering::SeqCst);
            std::thread::sleep(Duration::from_millis(5));
            busy.fetch_sub(1, Ordering::SeqCst);
            read.fetch_add(1, Ordering::SeqCst);
            Probed::Info(Box::default())
        };
        let run = |pace: &(dyn Fn() -> Pace + Sync)| {
            run_with(
                &conn,
                &probe,
                &save_file,
                &AtomicBool::new(false),
                pace,
                &files,
                &CancelToken::new(),
                &mut |_, _| {},
            )
            .unwrap()
        };
        // Away after ten files: the run ends without an error.
        let away = || {
            if read.load(Ordering::SeqCst) < 10 {
                Pace::Free
            } else {
                Pace::NotNow
            }
        };
        assert_eq!(run(&away), None);
        let first = read.load(Ordering::SeqCst);
        assert!((10..40).contains(&first), "{first} files read");
        assert_eq!(pending_count(&conn, 1).unwrap(), 40 - first as i64);

        // At home: all of them, one at a time.
        most.store(0, Ordering::SeqCst);
        assert_eq!(run(&|| Pace::OneByOne), None);
        assert_eq!(most.load(Ordering::SeqCst), 1);
        assert_eq!(pending_count(&conn, 1).unwrap(), 0);
    }
}
