// SPDX-License-Identifier: MPL-2.0
//! The change watcher (LIB-005) on a real local folder: a new file shows
//! up in the library in under 5 s, a removed one leaves it, and only the
//! changed folders are rescanned.

use std::path::Path;
use std::sync::Arc;
use std::sync::mpsc::{self, Receiver};
use std::time::{Duration, Instant};

use pa_catalog::watch::{LibraryWatcher, WatchEvent, WatchMode, WatchOptions, WatchReason};
use pa_catalog::{Catalog, RescanReport};
use pa_scanner::CancelToken;
use pa_vfs::VfsPath;

/// The `done when` of LIB-005.
const LIMIT: Duration = Duration::from_secs(5);

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

fn setup() -> (tempfile::TempDir, std::path::PathBuf, Arc<Catalog>) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, "Movies/Dune (2021)/Dune.2021.2160p.WEB-DL.mkv", 1);
    media(&root, "Movies/The Matrix 1999.mkv", 2);
    media(
        &root,
        "Shows/Dark/Season 1/Dark.S01E01.Secrets.1080p.mkv",
        3,
    );
    let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    (dir, root, Arc::new(cat))
}

fn start(cat: &Arc<Catalog>, options: WatchOptions) -> (LibraryWatcher, Receiver<WatchEvent>) {
    let (tx, rx) = mpsc::channel();
    let watcher = LibraryWatcher::start(
        Arc::clone(cat),
        options,
        Box::new(move |e| {
            let _ = tx.send(e);
        }),
    )
    .unwrap();
    (watcher, rx)
}

fn movie_titles(cat: &Catalog) -> Vec<String> {
    cat.movies().unwrap().into_iter().map(|m| m.title).collect()
}

/// Polls `cond` until it holds; returns how long that took.
fn wait_for(limit: Duration, mut cond: impl FnMut() -> bool) -> Option<Duration> {
    let t = Instant::now();
    while t.elapsed() < limit {
        if cond() {
            return Some(t.elapsed());
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    None
}

#[test]
fn a_new_file_appears_in_the_library_in_under_5_seconds() {
    let (_dir, root, cat) = setup();
    let (watcher, rx) = start(&cat, WatchOptions::default());
    assert_eq!(watcher.sources().len(), 1);
    assert_eq!(watcher.sources()[0].mode, WatchMode::Events);

    // The start-up scan.
    let first = rx.recv_timeout(Duration::from_secs(30)).unwrap();
    assert!(first.full && first.error.is_none(), "{first:?}");
    assert_eq!(movie_titles(&cat).len(), 2);

    // A new movie in a new folder.
    media(&root, "Movies/Arrival (2016)/Arrival.2016.1080p.mkv", 7);
    let took = wait_for(LIMIT, || {
        movie_titles(&cat).iter().any(|t| t.contains("Arrival"))
    });
    eprintln!("new file in the library after {took:?}");
    assert!(took.is_some(), "not in the library after {LIMIT:?}");

    let event = rx.recv_timeout(LIMIT).unwrap();
    assert!(!event.full, "an incremental rescan: {event:?}");
    assert!(
        event.report.added >= 1 && event.error.is_none(),
        "{event:?}"
    );
    assert!(
        event.folders.iter().all(|f| f.starts_with("/Movies")),
        "only the changed folder: {event:?}"
    );

    // A removed file leaves the library.
    std::fs::remove_file(root.join("Movies/The Matrix 1999.mkv")).unwrap();
    let took = wait_for(LIMIT, || {
        !movie_titles(&cat).iter().any(|t| t.contains("Matrix"))
    });
    assert!(took.is_some(), "still in the library after {LIMIT:?}");
    watcher.stop();
}

/// Writes into `file` for `time`, a piece every 100 ms, as a copy over the
/// network does.
#[cfg(target_os = "linux")]
fn write_for(file: &mut std::fs::File, time: Duration) {
    use std::io::Write as _;
    let t = Instant::now();
    while t.elapsed() < time {
        file.write_all(&[7; 20_000]).unwrap();
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// BUG-873: a film copied for minutes was scanned and looked up again every
/// three seconds.
#[cfg(target_os = "linux")]
#[test]
fn a_file_being_written_is_not_rescanned_all_the_time() {
    let (_dir, root, cat) = setup();
    let (watcher, rx) = start(&cat, WatchOptions::default());
    rx.recv_timeout(Duration::from_secs(30)).unwrap();

    let mut file = std::fs::File::create(root.join("Movies/Heat.1995.mkv")).unwrap();
    write_for(&mut file, Duration::from_secs(12));
    let during: Vec<WatchEvent> = rx.try_iter().collect();
    assert_eq!(during.len(), 1, "once, when it appeared: {during:?}");
    assert_eq!(during[0].report.added, 1, "{during:?}");
    assert!(movie_titles(&cat).iter().any(|t| t == "Heat"));

    // The end of the copy is seen at once.
    drop(file);
    let end = rx.recv_timeout(LIMIT).unwrap();
    assert_eq!((end.report.changed, end.full), (1, false), "{end:?}");
    assert!(rx.recv_timeout(Duration::from_secs(2)).is_err());
    watcher.stop();
}

/// A program may keep the file open for days (a torrent client): it is read
/// after [`WatchOptions::writing_delay`] all the same.
#[cfg(target_os = "linux")]
#[test]
fn a_file_that_stays_open_is_rescanned_now_and_then() {
    let (_dir, root, cat) = setup();
    let options = WatchOptions {
        writing_delay: Duration::from_secs(4),
        ..WatchOptions::default()
    };
    let (watcher, rx) = start(&cat, options);
    rx.recv_timeout(Duration::from_secs(30)).unwrap();

    let path = root.join("Movies/Heat.1995.mkv");
    let mut file = std::fs::File::create(&path).unwrap();
    write_for(&mut file, Duration::from_secs(5));
    assert_eq!(rx.recv_timeout(LIMIT).unwrap().report.added, 1);
    let later = rx.recv_timeout(Duration::from_secs(8)).unwrap();
    assert_eq!(later.report.changed, 1, "{later:?}");
    drop(file);
    watcher.stop();
}

#[test]
fn a_new_episode_joins_its_show() {
    let (_dir, root, cat) = setup();
    let (watcher, rx) = start(&cat, WatchOptions::default());
    rx.recv_timeout(Duration::from_secs(30)).unwrap();

    media(&root, "Shows/Dark/Season 1/Dark.S01E02.Lies.1080p.mkv", 8);
    let episodes = || {
        let shows = cat.shows().unwrap();
        cat.episodes(shows[0].id).unwrap().len()
    };
    assert!(wait_for(LIMIT, || episodes() == 2).is_some());
    let event = rx.recv_timeout(LIMIT).unwrap();
    assert_eq!(event.folders, vec!["/Shows/Dark/Season 1".to_owned()]);
    drop(watcher);
}

#[test]
fn hidden_and_unrelated_changes_rescan_nothing_visible() {
    let (_dir, root, cat) = setup();
    let (watcher, rx) = start(&cat, WatchOptions::default());
    rx.recv_timeout(Duration::from_secs(30)).unwrap();

    std::fs::write(root.join("Movies/.Dune.mkv.part"), b"partial").unwrap();
    std::fs::write(root.join("Movies/notes.txt"), b"text").unwrap();
    // notes.txt triggers a rescan of /Movies that finds nothing new.
    let event = rx.recv_timeout(LIMIT).unwrap();
    assert!(!event.full && !event.may_have_changed(), "{event:?}");
    assert_eq!(event.folders, vec!["/Movies".to_owned()]);
    drop(watcher);
}

#[test]
fn rescan_folders_without_changes_reports_none() {
    let (_dir, root, cat) = setup();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let id = cat.sources().unwrap()[0].id;
    let folders = [VfsPath::parse("/Movies").unwrap()];
    let r = cat
        .rescan_folders(id, &folders, &CancelToken::new())
        .unwrap();
    assert_eq!(
        r,
        RescanReport {
            files_seen: 2,
            ..RescanReport::default()
        }
    );
    assert!(!r.has_changes());

    media(&root, "Movies/Heat (1995)/Heat.1995.mkv", 9);
    let r = cat
        .rescan_folders(id, &folders, &CancelToken::new())
        .unwrap();
    assert_eq!((r.files_seen, r.added), (3, 1));
    assert!(movie_titles(&cat).iter().any(|t| t == "Heat"));

    // An offline root changes nothing.
    let away = root.with_file_name("media-offline");
    std::fs::rename(&root, &away).unwrap();
    let err = cat
        .rescan_folders(id, &folders, &CancelToken::new())
        .unwrap_err();
    assert!(err.to_string().contains("folder not found"), "{err}");
    std::fs::rename(&away, &root).unwrap();
    assert!(movie_titles(&cat).iter().any(|t| t == "Heat"));
}

#[test]
fn sources_without_auto_scan_are_not_followed() {
    let (_dir, _root, cat) = setup();
    let id = cat.sources().unwrap()[0].id;
    assert!(cat.sources().unwrap()[0].auto_scan);
    // NET-011's toggle, written as the source manager does.
    let conn = pa_library::open(cat.path()).unwrap();
    conn.execute("UPDATE sources SET auto_scan = 0 WHERE id = ?1", [id])
        .unwrap();
    assert!(!cat.sources().unwrap()[0].auto_scan);
    let (watcher, _rx) = start(&cat, WatchOptions::default());
    assert!(watcher.sources().is_empty());
}

/// BUG-221: the app restarts the watcher after every change of the sources,
/// which cancels the scan that runs. On an iPhone that was the first scan of
/// all: the files were stored, their albums never.
#[test]
fn a_cancelled_scan_is_finished_by_the_next_watcher() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, "Music/Artist/Album/01 - One.flac", 1);
    media(&root, "Music/Artist/Album/02 - Two.flac", 2);
    let cat = Arc::new(Catalog::open(dir.path().join("db/library.db")).unwrap());
    let id = cat
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap()
        .id;
    let cancel = CancelToken::new();
    cat.scan(None, &cancel, &mut |u| {
        if u.source_id.is_some() {
            cancel.cancel();
        }
    })
    .unwrap();
    assert!(cat.music_tracks().unwrap().is_empty());
    assert_eq!(cat.sources_to_finish().unwrap(), [id]);

    let quiet = WatchOptions {
        scan_on_start: false,
        ..WatchOptions::default()
    };
    let (watcher, rx) = start(&cat, quiet);
    let event = rx.recv_timeout(Duration::from_secs(30)).unwrap();
    assert_eq!(event.reason, WatchReason::Unfinished);
    assert_eq!(cat.music_tracks().unwrap().len(), 2);
    assert!(cat.sources_to_finish().unwrap().is_empty());
    drop(watcher);

    // The same for a rescan of some folders.
    let folder = VfsPath::parse("/Music").unwrap();
    cat.rescan_folders(id, &[folder], &cancel).unwrap();
    assert_eq!(cat.sources_to_finish().unwrap(), [id]);
}

/// Nobody may read `dir`, as the trash of another person.
#[cfg(target_os = "linux")]
fn lock_out(dir: &Path) {
    use std::os::unix::fs::PermissionsExt as _;
    std::fs::create_dir_all(dir).unwrap();
    std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o000)).unwrap();
}

/// BUG-897: one folder that may not be read switched the whole source to the
/// timer, and a new film came after fifteen minutes.
#[cfg(target_os = "linux")]
#[test]
fn folders_of_other_people_do_not_stop_the_watch() {
    use std::os::unix::fs::PermissionsExt as _;
    let (_dir, root, cat) = setup();
    let locked = [root.join(".trash/kira"), root.join("Private")];
    locked.iter().for_each(|d| lock_out(d));
    if std::fs::read_dir(&locked[0]).is_ok() {
        return; // root reads everything
    }
    let (watcher, rx) = start(&cat, WatchOptions::default());
    assert_eq!(watcher.sources()[0].mode, WatchMode::Events);
    let first = rx.recv_timeout(Duration::from_secs(30)).unwrap();
    assert!(first.full, "{first:?}");

    let seen = |title: &str| {
        let took = wait_for(LIMIT, || {
            movie_titles(&cat).iter().any(|t| t.contains(title))
        });
        assert!(took.is_some(), "{title} is not in the library");
    };
    media(&root, "Movies/Arrival (2016)/Arrival.2016.1080p.mkv", 7);
    seen("Arrival");
    // The new folder is watched too, and so is one with another name.
    media(&root, "Movies/Arrival (2016)/Heat.1995.1080p.mkv", 8);
    seen("Heat");
    std::fs::rename(root.join("Movies"), root.join("Films")).unwrap();
    std::thread::sleep(Duration::from_secs(2));
    media(&root, "Films/Arrival (2016)/Alien.1979.1080p.mkv", 9);
    seen("Alien");
    // Into the trash, and a new folder with the old name.
    std::fs::create_dir_all(root.join(".trash/me")).unwrap();
    std::fs::rename(root.join("Films"), root.join(".trash/me/Films")).unwrap();
    std::fs::create_dir_all(root.join("Films")).unwrap();
    std::thread::sleep(Duration::from_secs(2));
    std::fs::remove_dir_all(root.join(".trash/me")).unwrap();
    std::thread::sleep(Duration::from_secs(1));
    media(&root, "Films/Solaris.1972.1080p.mkv", 11);
    seen("Solaris");
    // Open to all from now on.
    std::fs::set_permissions(&locked[1], std::fs::Permissions::from_mode(0o755)).unwrap();
    std::thread::sleep(Duration::from_secs(2));
    media(&root, "Private/Tenet.2020.1080p.mkv", 10);
    seen("Tenet");
    watcher.stop();
    for d in locked {
        std::fs::set_permissions(d, std::fs::Permissions::from_mode(0o755)).unwrap();
    }
}

/// A server that is switched off: the call ends only after its own timeout.
#[derive(Debug)]
struct Silent {
    asked: mpsc::SyncSender<()>,
    timeout: Duration,
}

impl pa_catalog::Connector for Silent {
    fn connect(
        &self,
        source: &pa_catalog::Source,
    ) -> Result<Arc<dyn pa_vfs::Vfs>, pa_catalog::Error> {
        let _ = self.asked.try_send(());
        std::thread::sleep(self.timeout);
        Err(pa_catalog::Error::Io(format!("{}: timed out", source.id)))
    }
}

/// BUG-975: Android drops the library on its main thread. A server that does
/// not answer held it for half a minute, and the app did not open again.
#[test]
fn closing_does_not_wait_for_a_silent_server() {
    let dir = tempfile::tempdir().unwrap();
    let cat = Arc::new(Catalog::open(dir.path().join("library.db")).unwrap());
    cat.add_source(None, "smb", "NAS", "smb://nas.local/media", None)
        .unwrap();
    let (asked, called) = mpsc::sync_channel(1);
    let timeout = Duration::from_secs(6);
    cat.set_connector(Arc::new(Silent { asked, timeout }));
    let (watcher, _rx) = start(
        &cat,
        WatchOptions {
            scan_on_start: true,
            ..WatchOptions::default()
        },
    );
    called.recv_timeout(LIMIT).expect("the server is asked");
    let t = Instant::now();
    drop(watcher);
    assert!(t.elapsed() < Duration::from_secs(2), "{:?}", t.elapsed());
}
