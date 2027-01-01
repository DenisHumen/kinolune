// SPDX-License-Identifier: MPL-2.0
//! NET-019 on a simulated share: a movie with subtitles and a poster is
//! copied, linked to the source file and served by the stream opener with
//! the share offline; a dropped connection resumes from the offset (in the
//! same run and after a retry); a killed process resumes from the `.part`
//! file; seasons and albums queue one job per item; watched copies are
//! deleted by the retention rule; Wi-Fi only holds the jobs on a metered
//! network; an optimized copy the source makes first (SRV-012) is
//! downloaded in place of the original. Real Samba and WebDAV:
//! `tests/servers.rs`.

mod common;

use std::process::Command;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

use common::{Env, content, open, put, test_copy_config};
use pa_catalog::{ItemRef, SourceOpener};
use pa_jobs::{Conditions, JobState, Network};
use pa_offline::{CopyConfig, DownloadOptions, DownloadState, Selection, TARGET};
use pa_vfs::{ByteSource, VfsPath};

const MOVIE: &str = "Movies/Dune (2021)/Dune.2021.1080p.WEB-DL.mkv";

fn movie_env(size: usize) -> (tempfile::TempDir, Env, Vec<u8>) {
    let dir = tempfile::tempdir().unwrap();
    let env = open(dir.path(), test_copy_config());
    let data = content(size, 7);
    put(&env.share, MOVIE, &data);
    put(
        &env.share,
        "Movies/Dune (2021)/Dune.2021.1080p.WEB-DL.en.srt",
        b"1\n00:00:01,000 --> 00:00:02,000\nHi\n",
    );
    put(
        &env.share,
        "Movies/Dune (2021)/poster.jpg",
        &content(3000, 1),
    );
    env.scan();
    (dir, env, data)
}

fn movie(env: &Env) -> ItemRef {
    let movies = env.catalog.movies().unwrap();
    assert_eq!(movies.len(), 1, "{movies:?}");
    movies[0].id
}

fn read_all(file: &dyn ByteSource) -> Vec<u8> {
    let mut out = vec![0u8; usize::try_from(file.size()).unwrap()];
    file.read_exact_at(0, &mut out).unwrap();
    out
}

/// Ticks the queue until the job is in `state` (retries are due later, so
/// `run_until_idle` alone returns early).
fn wait_for(env: &Env, job: i64, state: JobState) {
    let deadline = Instant::now() + Duration::from_secs(60);
    loop {
        env.queue.run_until_idle(Duration::from_secs(5)).unwrap();
        let now = env.queue.get(job).unwrap().state;
        if now == state {
            return;
        }
        assert!(
            Instant::now() < deadline,
            "job {job} is {now}, not {state}: {:?}",
            env.queue.get(job).unwrap().error
        );
        std::thread::sleep(Duration::from_millis(30));
    }
}

#[test]
fn a_movie_is_copied_with_its_sidecars_and_plays_offline() {
    let (_dir, env, data) = movie_env(700_000);
    let item = movie(&env);
    let jobs = env
        .offline
        .download(&Selection::Item(item), &DownloadOptions::default())
        .unwrap();
    assert_eq!(jobs.len(), 1);
    wait_for(&env, jobs[0], JobState::Done);

    let copies = env.offline.copies().unwrap();
    assert_eq!(copies.len(), 1);
    let copy = &copies[0];
    assert_eq!(copy.item, item.to_string());
    assert!(copy.size_bytes >= data.len() as u64);
    assert!(copy.folder.starts_with(&env.offline_dir));
    assert_eq!(std::fs::read(copy.folder.join(MOVIE)).unwrap(), data);
    assert!(copy.folder.join("Movies/Dune (2021)/poster.jpg").is_file());
    assert!(
        copy.folder
            .join("Movies/Dune (2021)/Dune.2021.1080p.WEB-DL.en.srt")
            .is_file()
    );
    // Linked, not a new item: the library still has one movie.
    assert_eq!(env.catalog.movies().unwrap().len(), 1);
    let state = env.offline.state(&item.to_string()).unwrap().unwrap();
    assert_eq!(state.state, DownloadState::Done);
    // Queued again: nothing new.
    let again = env
        .offline
        .download(&Selection::Item(item), &DownloadOptions::default())
        .unwrap();
    assert!(again.is_empty());

    // The server goes away: the opener plays the copy, subtitles and art
    // included.
    env.ctl.offline.store(true, Ordering::SeqCst);
    let opener = SourceOpener::new(env.catalog.clone());
    let file = opener
        .open_file(env.source, &VfsPath::parse(MOVIE).unwrap())
        .unwrap();
    assert_eq!(read_all(file.as_ref()), data);
    for rel in [
        "Movies/Dune (2021)/Dune.2021.1080p.WEB-DL.en.srt",
        "Movies/Dune (2021)/poster.jpg",
    ] {
        assert!(
            opener
                .open_file(env.source, &VfsPath::parse(rel).unwrap())
                .is_ok(),
            "{rel}"
        );
    }
    let before = env.ctl.read.load(Ordering::SeqCst);
    let _ = read_all(file.as_ref());
    assert_eq!(
        env.ctl.read.load(Ordering::SeqCst),
        before,
        "read the share"
    );

    // Deleted: the network file again (and offline, nothing).
    let freed = env.offline.delete_copy(copy.id).unwrap();
    assert!(freed > 0);
    assert!(!copy.folder.exists());
    assert!(env.offline.copies().unwrap().is_empty());
    assert!(
        opener
            .open_file(env.source, &VfsPath::parse(MOVIE).unwrap())
            .is_err()
    );
}

#[test]
fn a_dropped_connection_resumes_in_the_same_run() {
    let mut config = test_copy_config();
    config.reconnect_window = Duration::from_secs(20);
    let dir = tempfile::tempdir().unwrap();
    let env = open(dir.path(), config);
    let data = content(2_000_000, 3);
    put(&env.share, MOVIE, &data);
    env.scan();
    env.ctl.read.store(0, Ordering::SeqCst);
    env.ctl.cut_after.store(600_000, Ordering::SeqCst);
    let job = env
        .offline
        .download(&Selection::Item(movie(&env)), &DownloadOptions::default())
        .unwrap()[0];
    let ctl = env.ctl.clone();
    let back = std::thread::spawn(move || {
        while !ctl.offline.load(Ordering::SeqCst) {
            std::thread::sleep(Duration::from_millis(5));
        }
        std::thread::sleep(Duration::from_millis(400));
        ctl.offline.store(false, Ordering::SeqCst);
    });
    wait_for(&env, job, JobState::Done);
    back.join().unwrap();
    let j = env.queue.get(job).unwrap();
    assert_eq!(j.attempts, 1, "reconnected within the run");
    let first = env.ctl.first_reads.lock().unwrap().clone();
    assert!(first.len() >= 2, "{first:?}");
    assert!(first[1] >= 500_000, "resumed at {first:?}");
    let copy = &env.offline.copies().unwrap()[0];
    assert_eq!(std::fs::read(copy.folder.join(MOVIE)).unwrap(), data);
    assert!(env.ctl.read.load(Ordering::SeqCst) < data.len() as u64 + 200_000);
}

#[test]
fn a_long_outage_retries_and_resumes_from_the_offset() {
    let dir = tempfile::tempdir().unwrap();
    let env = open(dir.path(), test_copy_config());
    let data = content(2_000_000, 4);
    put(&env.share, MOVIE, &data);
    env.scan();
    env.ctl.read.store(0, Ordering::SeqCst);
    env.ctl.cut_after.store(900_000, Ordering::SeqCst);
    let job = env
        .offline
        .download(&Selection::Item(movie(&env)), &DownloadOptions::default())
        .unwrap()[0];
    // Longer than the reconnect window: the queue retries it.
    wait_for(&env, job, JobState::Retrying);
    let j = env.queue.get(job).unwrap();
    assert!(j.bytes_done >= 800_000, "{}", j.bytes_done);
    assert!(
        j.error.as_deref().unwrap_or("").contains("unavailable"),
        "{:?}",
        j.error
    );
    let progress = env.offline.state(&j_item(&env)).unwrap().unwrap();
    assert_eq!(progress.state, DownloadState::Retrying);
    env.ctl.offline.store(false, Ordering::SeqCst);
    wait_for(&env, job, JobState::Done);
    let copy = &env.offline.copies().unwrap()[0];
    assert_eq!(std::fs::read(copy.folder.join(MOVIE)).unwrap(), data);
    assert!(env.ctl.read.load(Ordering::SeqCst) < data.len() as u64 + 200_000);
}

fn j_item(env: &Env) -> String {
    movie(env).to_string()
}

#[test]
fn pause_resume_and_cancel() {
    let dir = tempfile::tempdir().unwrap();
    let env = open(dir.path(), test_copy_config());
    let data = content(3_000_000, 5);
    put(&env.share, MOVIE, &data);
    env.scan();
    env.ctl.throttle_ms.store(5, Ordering::SeqCst);
    let item = movie(&env);
    let job = env
        .offline
        .download(&Selection::Item(item), &DownloadOptions::default())
        .unwrap()[0];
    let driver = env.queue.start();
    let deadline = Instant::now() + Duration::from_secs(30);
    while env.queue.get(job).unwrap().bytes_done < 500_000 {
        assert!(Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(10));
    }
    env.offline.control(job, "pause").unwrap();
    while env.queue.get(job).unwrap().state != JobState::Paused {
        assert!(Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(10));
    }
    let paused_at = env.queue.get(job).unwrap().bytes_done;
    env.ctl.throttle_ms.store(0, Ordering::SeqCst);
    env.offline.control(job, "resume").unwrap();
    while env.queue.get(job).unwrap().state != JobState::Done {
        assert!(
            Instant::now() < deadline,
            "{:?}",
            env.queue.get(job).unwrap()
        );
        std::thread::sleep(Duration::from_millis(10));
    }
    drop(driver);
    assert!(paused_at > 0);
    let copy = &env.offline.copies().unwrap()[0];
    assert_eq!(std::fs::read(copy.folder.join(MOVIE)).unwrap(), data);

    // A cancelled download leaves nothing behind.
    env.offline.delete_item(&item.to_string()).unwrap();
    env.ctl.throttle_ms.store(5, Ordering::SeqCst);
    let job = env
        .offline
        .download(&Selection::Item(item), &DownloadOptions::default())
        .unwrap()[0];
    let driver = env.queue.start();
    while env.queue.get(job).unwrap().bytes_done < 300_000 {
        assert!(Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(10));
    }
    env.offline.control(job, "cancel").unwrap();
    // The running handler sees the cancel at its next chunk and deletes its
    // folder; a loaded machine may take longer than a fixed sleep.
    let tmp = env.offline_dir.join(".tmp").join(format!("job-{job}"));
    let deadline = Instant::now() + Duration::from_secs(10);
    while tmp.exists() {
        assert!(Instant::now() < deadline, "{tmp:?} left");
        std::thread::sleep(Duration::from_millis(20));
    }
    drop(driver);
    assert!(env.offline.downloads().unwrap().is_empty());
}

/// BUG-089: a cancel that lands while a chunk is being read removes the job
/// row, so the checkpoint after that chunk fails (the row is gone) and the
/// run ends as a retry, not an interruption. The temp folder still goes.
#[test]
fn a_cancel_during_a_read_leaves_no_temp_folder() {
    let dir = tempfile::tempdir().unwrap();
    let env = open(
        dir.path(),
        CopyConfig {
            // A checkpoint after every chunk: the one after the held read.
            checkpoint_every: Duration::ZERO,
            ..test_copy_config()
        },
    );
    put(&env.share, MOVIE, &content(3_000_000, 3));
    env.scan();
    env.ctl.throttle_ms.store(5, Ordering::SeqCst);
    let job = env
        .offline
        .download(&Selection::Item(movie(&env)), &DownloadOptions::default())
        .unwrap()[0];
    let driver = env.queue.start();
    let deadline = Instant::now() + Duration::from_secs(30);
    while env.queue.get(job).unwrap().bytes_done < 200_000 {
        assert!(Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(10));
    }
    // The handler is inside a read, past its stop check.
    env.ctl.hold_reads.store(true, Ordering::SeqCst);
    while !env.ctl.held.load(Ordering::SeqCst) {
        assert!(Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(2));
    }
    env.offline.control(job, "cancel").unwrap();
    assert!(
        env.queue.get(job).is_err(),
        "the cancel removes the job row"
    );
    env.ctl.hold_reads.store(false, Ordering::SeqCst);
    let tmp = env.offline_dir.join(".tmp").join(format!("job-{job}"));
    let deadline = Instant::now() + Duration::from_secs(10);
    while tmp.exists() {
        assert!(Instant::now() < deadline, "{tmp:?} left");
        std::thread::sleep(Duration::from_millis(20));
    }
    drop(driver);
    assert!(env.offline.downloads().unwrap().is_empty());
}

/// Child process of the kill test: downloads slowly until killed.
#[test]
#[ignore = "run by a_killed_process_resumes_from_the_part_file"]
fn kill_child_entry() {
    let Ok(dir) = std::env::var("PA_OFFLINE_KILL_DIR") else {
        return;
    };
    let env = open(std::path::Path::new(&dir), test_copy_config());
    env.ctl.throttle_ms.store(4, Ordering::SeqCst);
    let job: i64 = std::env::var("PA_OFFLINE_KILL_JOB")
        .unwrap()
        .parse()
        .unwrap();
    let _ = job;
    let _driver = env.queue.start();
    std::thread::sleep(Duration::from_secs(120));
    panic!("the parent did not kill the child");
}

#[test]
fn a_killed_process_resumes_from_the_part_file() {
    let dir = tempfile::tempdir().unwrap();
    let data = content(8_000_000, 9);
    let (job, item) = {
        let env = open(dir.path(), test_copy_config());
        put(&env.share, MOVIE, &data);
        env.scan();
        let item = movie(&env);
        let job = env
            .offline
            .download(&Selection::Item(item), &DownloadOptions::default())
            .unwrap()[0];
        (job, item)
    };
    let exe = std::env::current_exe().unwrap();
    let mut child = Command::new(exe)
        .args(["--exact", "kill_child_entry", "--ignored", "--nocapture"])
        .env("PA_OFFLINE_KILL_DIR", dir.path())
        .env("PA_OFFLINE_KILL_JOB", job.to_string())
        .spawn()
        .unwrap();
    let part = dir
        .path()
        .join("offline/.tmp")
        .join(format!("job-{job}"))
        .join("out")
        .join(format!("{MOVIE}.part"));
    let deadline = Instant::now() + Duration::from_secs(60);
    let killed_at = loop {
        let len = std::fs::metadata(&part).map(|m| m.len()).unwrap_or(0);
        if len >= 2_500_000 {
            child.kill().unwrap();
            break len;
        }
        assert!(Instant::now() < deadline, "child made no progress");
        std::thread::sleep(Duration::from_millis(5));
    };
    child.wait().unwrap();

    // The next start: the job left `running` goes back to the queue and
    // continues from the length of the `.part` file.
    let env = open(dir.path(), test_copy_config());
    env.storage.clean_tmp(&env.queue).unwrap();
    assert!(
        part.exists(),
        "the startup cleanup kept the running job's tmp"
    );
    env.ctl.read.store(0, Ordering::SeqCst);
    wait_for(&env, job, JobState::Done);
    let first = env.ctl.first_reads.lock().unwrap().clone();
    assert!(first[0] >= killed_at - 200_000, "{first:?} vs {killed_at}");
    let read = env.ctl.read.load(Ordering::SeqCst);
    assert!(
        read <= data.len() as u64 - killed_at + 300_000,
        "read {read} after the kill at {killed_at}"
    );
    let copy = &env.offline.copies().unwrap()[0];
    assert_eq!(copy.item, item.to_string());
    assert_eq!(std::fs::read(copy.folder.join(MOVIE)).unwrap(), data);
}

/// BUG-195: a copy whose film left the library does not stop the cleanup of
/// the others.
#[test]
fn cleanup_goes_on_when_an_item_is_gone() {
    let dir = tempfile::tempdir().unwrap();
    let env = open(dir.path(), test_copy_config());
    for (name, seed) in [("Alien (1979)", 1), ("Heat (1995)", 2)] {
        put(
            &env.share,
            &format!("Movies/{name}/{name}.mkv"),
            &content(100_000, seed),
        );
    }
    env.scan();
    let movies = env.catalog.movies().unwrap();
    assert_eq!(movies.len(), 2);
    for m in &movies {
        let job = env
            .offline
            .download(&Selection::Item(m.id), &DownloadOptions::default())
            .unwrap()[0];
        wait_for(&env, job, JobState::Done);
    }
    let heat = movies.iter().find(|m| m.title == "Heat").unwrap();
    env.catalog
        .save_progress(
            heat.id,
            3_000_000,
            3_000_000,
            pa_jobs::system_now_ms() - 1000,
            true,
        )
        .unwrap();
    std::fs::remove_dir_all(env.share.join("Movies/Alien (1979)")).unwrap();
    env.scan();
    env.offline.set_delete_watched(Some(0)).unwrap();
    let report = env.offline.cleanup().unwrap();
    assert_eq!(report.trashed.len(), 1, "{report:?}");
    let left = env.offline.copies().unwrap();
    assert_eq!(left.len(), 1);
    assert_eq!(left[0].title, "Alien");
}

#[test]
fn a_season_queues_one_job_per_episode_and_retention_deletes_watched() {
    let dir = tempfile::tempdir().unwrap();
    let env = open(dir.path(), test_copy_config());
    for (e, name) in [(1, "Secrets"), (2, "Lies"), (3, "Past")] {
        put(
            &env.share,
            &format!("Shows/Dark/Season 1/Dark.S01E0{e}.{name}.1080p.mkv"),
            &content(100_000, e),
        );
    }
    put(
        &env.share,
        "Shows/Dark/Season 2/Dark.S02E01.Ghosts.1080p.mkv",
        &content(100_000, 9),
    );
    env.scan();
    let show = env.catalog.shows().unwrap()[0].id;
    let jobs = env
        .offline
        .download(
            &Selection::Season { show, season: 1 },
            &DownloadOptions::default(),
        )
        .unwrap();
    assert_eq!(jobs.len(), 3);
    for &job in &jobs {
        wait_for(&env, job, JobState::Done);
    }
    let copies = env.offline.copies().unwrap();
    assert_eq!(copies.len(), 3);
    // BUG-185: an episode is named with its show, with or without a title.
    let mut titles: Vec<String> = copies.iter().map(|c| c.title.clone()).collect();
    titles.sort();
    for (t, n) in titles.iter().zip(1..) {
        assert!(t.starts_with(&format!("Dark · S1 · E{n}")), "{titles:?}");
    }
    // The whole show: only the missing episode is new.
    let more = env
        .offline
        .download(&Selection::Item(show), &DownloadOptions::default())
        .unwrap();
    assert_eq!(more.len(), 1);
    wait_for(&env, more[0], JobState::Done);
    assert_eq!(env.offline.copies().unwrap().len(), 4);

    // Watch one, then the cleanup trashes it with "delete watched".
    let episodes = env.catalog.episodes(show).unwrap();
    let first = &episodes[0];
    env.catalog
        .save_progress(
            first.id,
            3_000_000,
            3_000_000,
            pa_jobs::system_now_ms() - 1000,
            true,
        )
        .unwrap();
    env.offline.set_delete_watched(Some(0)).unwrap();
    assert_eq!(
        env.offline.settings().unwrap().delete_watched_after_days,
        Some(0)
    );
    let report = env.offline.cleanup().unwrap();
    assert_eq!(report.trashed.len(), 1, "{report:?}");
    let left: Vec<String> = env
        .offline
        .copies()
        .unwrap()
        .into_iter()
        .map(|c| c.item)
        .collect();
    assert_eq!(left.len(), 3);
    assert!(!left.contains(&first.id.to_string()));
    env.offline.set_delete_watched(None).unwrap();
    assert_eq!(
        env.offline.settings().unwrap().delete_watched_after_days,
        None
    );
}

/// BUG-357: the page said "Queued" for a download the user had paused
/// while it waited for others.
#[test]
fn a_waiting_download_paused_by_the_user_is_paused() {
    let (_dir, env, _) = movie_env(200_000);
    let job = env
        .offline
        .download(&Selection::Item(movie(&env)), &DownloadOptions::default())
        .unwrap()[0];
    let shown = || {
        let d = env.offline.downloads().unwrap().remove(0);
        (d.state, d.waiting_for)
    };
    let waits = |why: &str| (DownloadState::Waiting, Some(why.to_owned()));
    let paused = (DownloadState::Paused, Some("user".to_owned()));

    // Other downloads go first.
    let kind = env.queue.get(job).unwrap().kind;
    env.queue.set_limit(&kind, 0);
    env.queue.tick().unwrap();
    assert_eq!(shown(), waits("limit"));
    env.offline.control(job, "pause").unwrap();
    assert_eq!(shown(), paused);

    // It waits for its disk, is paused, and the disk is back.
    env.offline.control(job, "resume").unwrap();
    env.queue.set_limit(&kind, 1);
    env.fs.remove_volume(&env.offline_dir);
    env.queue.tick().unwrap();
    assert_eq!(shown(), waits("disk_unavailable"));
    env.offline.control(job, "pause").unwrap();
    assert_eq!(shown(), paused);
    env.fs.add_volume(&env.offline_dir, 100 << 30);
    env.queue.tick().unwrap();
    assert_eq!(shown(), paused);

    env.offline.control(job, "resume").unwrap();
    wait_for(&env, job, JobState::Done);
}

#[test]
fn wifi_only_waits_on_a_metered_network() {
    let (_dir, env, _) = movie_env(200_000);
    assert_eq!(env.offline.set_wifi_only(true).unwrap(), 0);
    env.queue.set_conditions(Conditions {
        network: Network::Metered,
        on_battery: false,
    });
    let job = env
        .offline
        .download(&Selection::Item(movie(&env)), &DownloadOptions::default())
        .unwrap()[0];
    env.run();
    let j = env.queue.get(job).unwrap();
    assert_ne!(j.state, JobState::Done);
    assert_eq!(j.network, pa_jobs::NetworkPolicy::Unmetered);
    // Wi-Fi only off: the same job goes on mobile data.
    assert_eq!(env.offline.set_wifi_only(false).unwrap(), 1);
    wait_for(&env, job, JobState::Done);
}

/// BUG-750. What the app tells is of the whole process: a process of its
/// own, so that the other tests do not wait.
#[test]
fn a_film_watched_outside_goes_before_a_download() {
    let child = std::process::Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "film_child_entry", "--ignored", "--nocapture"])
        .status()
        .unwrap();
    assert!(child.success());
}

#[test]
#[ignore = "run by a_film_watched_outside_goes_before_a_download"]
fn film_child_entry() {
    let (_dir, env, _) = movie_env(200_000);
    pa_sources::film_first::tell(true, true);
    let job = env
        .offline
        .download(&Selection::Item(movie(&env)), &DownloadOptions::default())
        .unwrap()[0];
    env.queue.run_until_idle(Duration::from_secs(1)).unwrap();
    let waiting = env.queue.get(job).unwrap();
    pa_sources::film_first::tell(false, true);
    assert_ne!(waiting.state, JobState::Done);
    assert_eq!(waiting.error, None, "waiting is not a failure");
    // The film is over: the download goes on by itself.
    wait_for(&env, job, JobState::Done);
}

#[test]
fn the_folder_does_not_move_under_copies_and_local_items_are_refused() {
    let (dir, env, _) = movie_env(100_000);
    let item = movie(&env);
    let job = env
        .offline
        .download(&Selection::Item(item), &DownloadOptions::default())
        .unwrap()[0];
    assert!(matches!(
        env.offline.set_folder(&dir.path().join("elsewhere")),
        Err(pa_offline::Error::Busy(_))
    ));
    wait_for(&env, job, JobState::Done);
    assert!(matches!(
        env.offline.set_folder(&dir.path().join("elsewhere")),
        Err(pa_offline::Error::Busy("copies"))
    ));
    assert_eq!(env.offline.folder().unwrap(), env.offline_dir);
    assert!(env.storage.target(TARGET).is_ok());

    // A local folder source: nothing to download.
    let local = dir.path().join("local");
    put(&local, "Film (2000)/Film.2000.mkv", &content(1000, 1));
    let id = env
        .catalog
        .add_source(None, "local", "Disk", local.to_str().unwrap(), None)
        .unwrap()
        .id;
    let mut errors = Vec::new();
    env.catalog
        .scan(Some(id), &pa_catalog::CancelToken::new(), &mut |u| {
            errors.extend(u.error)
        })
        .unwrap();
    let film = env
        .catalog
        .movies()
        .unwrap()
        .into_iter()
        .find(|m| m.source_id == id)
        .unwrap();
    assert!(matches!(
        env.offline
            .download(&Selection::Item(film.id), &DownloadOptions::default()),
        Err(pa_offline::Error::Local(_))
    ));
}

/// SRV-012: the source (a Kinolune server) makes an optimized copy first;
/// the job waits for it, telling how far it got, then downloads it in
/// place of the original, and the item plays from it offline.
#[test]
fn an_optimized_copy_is_downloaded_in_place_of_the_original() {
    let (_dir, env, _original) = movie_env(700_000);
    let small = content(90_000, 42);
    put(&env.share, &format!(".optimized/4000/{MOVIE}"), &small);
    env.ctl.prepare_pending.store(3, Ordering::SeqCst);
    let item = movie(&env);
    // A share does not make copies; a Kinolune server does.
    assert!(!env.offline.can_optimize(&Selection::Item(item)).unwrap());
    env.as_kinolune_server();
    assert!(env.offline.can_optimize(&Selection::Item(item)).unwrap());
    let jobs = env
        .offline
        .download(
            &Selection::Item(item),
            &DownloadOptions {
                optimize_kbps: Some(4000),
                ..DownloadOptions::default()
            },
        )
        .unwrap();
    assert_eq!(jobs.len(), 1);
    wait_for(&env, jobs[0], JobState::Done);
    // Asked once, then only looked; subtitles and the poster are copied
    // as they are.
    let prepares = env.ctl.prepares.lock().unwrap().clone();
    assert_eq!(prepares.len(), 4, "{prepares:?}");
    assert!(prepares[0].1 && prepares[1..].iter().all(|(_, start)| !start));
    assert!(prepares.iter().all(|(p, _)| p == &format!("/{MOVIE}")));
    let state = env.offline.state(&item.to_string()).unwrap().unwrap();
    assert_eq!(state.state, DownloadState::Done);
    // The stream opener plays the optimized bytes with the share offline.
    env.ctl.offline.store(true, Ordering::SeqCst);
    let opener = SourceOpener::new(std::sync::Arc::clone(&env.catalog));
    let file = opener
        .open_file(env.source, &VfsPath::parse(MOVIE).unwrap())
        .unwrap();
    assert_eq!(read_all(file.as_ref()), small);
}

/// SRV-012: a copy the source cannot make fails the download with the
/// source's reason.
#[test]
fn a_failed_optimization_fails_the_download() {
    let (_dir, env, _original) = movie_env(50_000);
    env.as_kinolune_server();
    env.ctl.prepare_fails.store(true, Ordering::SeqCst);
    let item = movie(&env);
    let jobs = env
        .offline
        .download(
            &Selection::Item(item),
            &DownloadOptions {
                optimize_kbps: Some(8000),
                ..DownloadOptions::default()
            },
        )
        .unwrap();
    wait_for(&env, jobs[0], JobState::Failed);
    let error = env.queue.get(jobs[0]).unwrap().error.unwrap();
    assert!(error.contains("ffmpeg failed"), "{error}");
}

/// SRV-012: on a source that makes no copies the option is ignored: the
/// original is downloaded.
#[test]
fn other_sources_download_the_original() {
    let (_dir, env, original) = movie_env(60_000);
    let item = movie(&env);
    let jobs = env
        .offline
        .download(
            &Selection::Item(item),
            &DownloadOptions {
                optimize_kbps: Some(4000),
                ..DownloadOptions::default()
            },
        )
        .unwrap();
    wait_for(&env, jobs[0], JobState::Done);
    assert!(env.ctl.prepares.lock().unwrap().is_empty());
    let opener = SourceOpener::new(std::sync::Arc::clone(&env.catalog));
    env.ctl.offline.store(true, Ordering::SeqCst);
    let file = opener
        .open_file(env.source, &VfsPath::parse(MOVIE).unwrap())
        .unwrap();
    assert_eq!(read_all(file.as_ref()), original);
}

fn tmp_of(env: &Env, job: i64) -> std::path::PathBuf {
    env.offline_dir.join(".tmp").join(format!("job-{job}"))
}

/// BUG-234: a source file whose name the disk of this device may not hold
/// (`?` on Windows) is downloaded under another name and found again.
#[test]
fn a_name_the_disk_refuses_is_downloaded() {
    let dir = tempfile::tempdir().unwrap();
    let env = open(dir.path(), test_copy_config());
    let data = content(200_000, 6);
    // Served as `Who Framed Roger Rabbit? (1988)`.
    let film = "Movies/Who Framed Roger Rabbit？ (1988)/Who Framed Roger Rabbit？ (1988).mkv";
    put(&env.share, film, &data);
    env.scan();
    let job = env
        .offline
        .download(&Selection::Item(movie(&env)), &DownloadOptions::default())
        .unwrap()[0];
    wait_for(&env, job, JobState::Done);

    let served = film.replace('？', "?");
    let file = env
        .catalog
        .offline_file(env.source, &served)
        .unwrap()
        .expect("the copy is found");
    let copy = &env.offline.copies().unwrap()[0];
    let rel = file.strip_prefix(&copy.folder).unwrap();
    assert!(!rel.to_string_lossy().contains('?'), "{rel:?}");
    env.ctl.offline.store(true, Ordering::SeqCst);
    let opened = SourceOpener::new(env.catalog.clone())
        .open_file(env.source, &VfsPath::parse(&served).unwrap())
        .unwrap();
    assert_eq!(read_all(opened.as_ref()), data);
}

/// BUG-234: the copies and downloads of a removed source go with it.
#[test]
fn copies_of_a_removed_source_are_deleted() {
    let dir = tempfile::tempdir().unwrap();
    let env = open(dir.path(), test_copy_config());
    for (name, seed) in [("Alien (1979)", 1), ("Heat (1995)", 2)] {
        put(
            &env.share,
            &format!("Movies/{name}/{name}.mkv"),
            &content(600_000, seed),
        );
    }
    env.scan();
    let movies = env.catalog.movies().unwrap();
    let download = |i: usize| {
        env.offline
            .download(&Selection::Item(movies[i].id), &DownloadOptions::default())
            .unwrap()[0]
    };
    let done = download(0);
    wait_for(&env, done, JobState::Done);
    let folder = env.offline.copies().unwrap()[0].folder.clone();
    // The other one stopped halfway.
    env.ctl.read.store(0, Ordering::SeqCst);
    env.ctl.cut_after.store(200_000, Ordering::SeqCst);
    let half = download(1);
    wait_for(&env, half, JobState::Retrying);
    assert!(tmp_of(&env, half).exists());

    // Nothing is touched while the source is there.
    assert_eq!(env.offline.sweep().unwrap(), 0);
    assert!(folder.exists());

    env.catalog.remove_source(env.source).unwrap();
    assert!(env.offline.sweep().unwrap() > 0);
    assert!(env.storage.items(TARGET).unwrap().is_empty());
    assert!(!folder.exists());
    assert!(!tmp_of(&env, half).exists());
    assert!(env.offline.downloads().unwrap().is_empty());
    assert!(env.queue.get(half).is_err());
}

/// BUG-234: a copy committed by a run that was killed before it was
/// recorded belongs to an unfinished job: the sweep leaves it.
#[test]
fn the_sweep_keeps_a_copy_its_job_has_yet_to_record() {
    let (_dir, env, data) = movie_env(300_000);
    let job = env
        .offline
        .download(&Selection::Item(movie(&env)), &DownloadOptions::default())
        .unwrap()[0];
    wait_for(&env, job, JobState::Done);
    let db = pa_library::open(&env.db).unwrap();
    db.execute("DELETE FROM offline_copies", []).unwrap();
    db.execute("UPDATE jobs SET state = 'queued'", []).unwrap();
    assert_eq!(env.offline.sweep().unwrap(), 0);
    wait_for(&env, job, JobState::Done);
    let copy = &env.offline.copies().unwrap()[0];
    assert_eq!(std::fs::read(copy.folder.join(MOVIE)).unwrap(), data);
}

/// BUG-234: no handler runs for a paused, waiting or failed download, so
/// `cancel` and `remove` delete its partial data themselves.
#[test]
fn a_stopped_download_leaves_no_partial_data() {
    let dir = tempfile::tempdir().unwrap();
    let env = open(dir.path(), test_copy_config());
    put(&env.share, MOVIE, &content(2_000_000, 5));
    env.scan();
    let item = movie(&env);
    let halfway = || {
        env.ctl.offline.store(false, Ordering::SeqCst);
        env.ctl.read.store(0, Ordering::SeqCst);
        env.ctl.cut_after.store(600_000, Ordering::SeqCst);
        let job = env
            .offline
            .download(&Selection::Item(item), &DownloadOptions::default())
            .unwrap()[0];
        wait_for(&env, job, JobState::Retrying);
        assert!(tmp_of(&env, job).exists());
        job
    };

    let retrying = halfway();
    env.offline.control(retrying, "cancel").unwrap();
    assert!(!tmp_of(&env, retrying).exists(), "cancelled while retrying");

    let paused = halfway();
    env.offline.control(paused, "pause").unwrap();
    assert!(tmp_of(&env, paused).exists(), "a pause keeps the data");
    env.offline.control(paused, "cancel").unwrap();
    assert!(!tmp_of(&env, paused).exists(), "cancelled while paused");

    for remove in [true, false] {
        let failed = halfway();
        // Its attempts ran out.
        pa_library::open(&env.db)
            .unwrap()
            .execute("UPDATE jobs SET state = 'failed' WHERE id = ?1", [failed])
            .unwrap();
        if remove {
            env.offline.control(failed, "remove").unwrap();
        } else {
            env.offline.delete_item(&item.to_string()).unwrap();
        }
        assert!(!tmp_of(&env, failed).exists(), "removed after it failed");
    }
}
