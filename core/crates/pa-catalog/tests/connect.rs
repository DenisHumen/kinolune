// SPDX-License-Identifier: MPL-2.0
//! Sources reached through a connector (LIB-018): a network source is
//! scanned, rescanned, followed by the watcher and played through the
//! loopback proxy without any local path; the source manager's connector
//! reaches local folders and reports unreachable shares without leaking
//! the password. Real Samba and WebDAV: `tests/servers.rs`.

use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::time::Duration;

use pa_catalog::watch::{LibraryWatcher, WatchMode, WatchOptions, WatchReason};
use pa_catalog::{
    Catalog, Connector, Error, LocalConnector, PendingConnector, ScanPhase, Source, SourceOpener,
    SourcesConnector,
};
use pa_proxy::{Proxy, ProxyOptions};
use pa_scanner::CancelToken;
use pa_secrets::{MemoryStore, SecretString};
use pa_sources::{NewSource, SourceKind, SourceManager};
use pa_vfs::{ByteSource, DirEntry, EntryKind, ErrorKind, Metadata, Vfs, VfsError, VfsPath};

/// A network share in memory: files by path, folders implied.
#[derive(Debug, Default)]
struct MemFs {
    files: Mutex<BTreeMap<String, Arc<Vec<u8>>>>,
}

#[derive(Debug)]
struct MemFile(Arc<Vec<u8>>);

impl ByteSource for MemFile {
    fn size(&self) -> u64 {
        self.0.len() as u64
    }
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let start = usize::try_from(offset)
            .unwrap_or(usize::MAX)
            .min(self.0.len());
        let n = buf.len().min(self.0.len() - start);
        buf[..n].copy_from_slice(&self.0[start..start + n]);
        Ok(n)
    }
}

fn content(seed: u8) -> Vec<u8> {
    (0..120_000u32)
        .map(|i| (i as u8).wrapping_mul(29).wrapping_add(seed))
        .collect()
}

impl MemFs {
    fn put(&self, path: &str, seed: u8) {
        self.files
            .lock()
            .unwrap()
            .insert(path.to_owned(), Arc::new(content(seed)));
    }

    fn file(size: usize) -> Metadata {
        Metadata {
            kind: EntryKind::File,
            size: size as u64,
            modified_ms: Some(1_700_000_000_000),
        }
    }

    fn dir() -> Metadata {
        Metadata {
            kind: EntryKind::Dir,
            size: 0,
            modified_ms: None,
        }
    }
}

impl Vfs for MemFs {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        let prefix = if dir.is_root() {
            "/".to_owned()
        } else {
            format!("{}/", dir.as_str())
        };
        let files = self.files.lock().unwrap();
        let mut out: BTreeMap<String, Metadata> = BTreeMap::new();
        for (path, data) in files.iter() {
            let Some(rest) = path.strip_prefix(&prefix) else {
                continue;
            };
            match rest.split_once('/') {
                Some((d, _)) => {
                    out.entry(d.to_owned()).or_insert_with(MemFs::dir);
                }
                None => {
                    out.insert(rest.to_owned(), MemFs::file(data.len()));
                }
            }
        }
        if out.is_empty() && !dir.is_root() {
            return Err(VfsError::new(ErrorKind::NotFound, dir.as_str()));
        }
        out.into_iter()
            .map(|(name, metadata)| {
                Ok(DirEntry {
                    path: dir.join(&name)?,
                    name,
                    metadata,
                })
            })
            .collect()
    }

    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        if path.is_root() {
            return Ok(MemFs::dir());
        }
        let files = self.files.lock().unwrap();
        if let Some(d) = files.get(path.as_str()) {
            return Ok(MemFs::file(d.len()));
        }
        let prefix = format!("{}/", path.as_str());
        if files.keys().any(|k| k.starts_with(&prefix)) {
            return Ok(MemFs::dir());
        }
        Err(VfsError::new(ErrorKind::NotFound, path.as_str()))
    }

    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        match self.files.lock().unwrap().get(path.as_str()) {
            Some(d) => Ok(Box::new(MemFile(Arc::clone(d)))),
            None => Err(VfsError::new(ErrorKind::NotFound, path.as_str())),
        }
    }
}

/// Connects `smb` sources to one shared [`MemFs`] and counts connections.
#[derive(Debug)]
struct MemConnector {
    fs: Arc<MemFs>,
    online: Mutex<bool>,
    connects: AtomicUsize,
}

impl Connector for MemConnector {
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        self.connects.fetch_add(1, Ordering::Relaxed);
        if source.kind != "smb" {
            return Err(Error::Invalid(source.kind.clone()));
        }
        if !*self.online.lock().unwrap() {
            return Err(Error::Io(format!(
                "source {}: source unavailable: connection refused",
                source.id
            )));
        }
        Ok(Arc::clone(&self.fs) as Arc<dyn Vfs>)
    }
}

fn share() -> Arc<MemFs> {
    let fs = Arc::new(MemFs::default());
    fs.put("/Movies/Dune (2021)/Dune.2021.2160p.WEB-DL.mkv", 1);
    fs.put("/Movies/The Matrix 1999.mkv", 2);
    fs.put("/Shows/Dark/Season 1/Dark.S01E01.Secrets.1080p.mkv", 3);
    fs
}

fn setup() -> (tempfile::TempDir, Arc<Catalog>, Arc<MemConnector>, i64) {
    let dir = tempfile::tempdir().unwrap();
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    let id = cat
        .add_source(None, "smb", "NAS", "smb://nas.local/media", Some("anna"))
        .unwrap()
        .id;
    let connector = Arc::new(MemConnector {
        fs: share(),
        online: Mutex::new(true),
        connects: AtomicUsize::new(0),
    });
    cat.set_connector(Arc::clone(&connector) as Arc<dyn Connector>);
    (dir, Arc::new(cat), connector, id)
}

fn titles(cat: &Catalog) -> Vec<String> {
    let mut t: Vec<_> = cat.movies().unwrap().into_iter().map(|m| m.title).collect();
    t.sort();
    t
}

fn scan_errors(cat: &Catalog) -> Vec<String> {
    let mut errors = Vec::new();
    cat.scan(None, &CancelToken::new(), &mut |u| errors.extend(u.error))
        .unwrap();
    errors
}

#[test]
fn a_network_source_is_scanned_through_the_connector() {
    let (_dir, cat, _c, _id) = setup();
    assert_eq!(scan_errors(&cat), Vec::<String>::new());
    assert_eq!(titles(&cat), ["Dune", "The Matrix"]);
    assert_eq!(cat.shows().unwrap().len(), 1);
    // Fingerprints were read through the connector too.
    let conn = pa_library::open(cat.path()).unwrap();
    let hashed: i64 = conn
        .query_row(
            "SELECT count(*) FROM files WHERE oshash IS NOT NULL",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(hashed, 3);
}

#[test]
fn without_a_network_connector_the_scan_reports_and_goes_on() {
    let dir = tempfile::tempdir().unwrap();
    let media = dir.path().join("media");
    std::fs::create_dir_all(media.join("Heat (1995)")).unwrap();
    std::fs::write(media.join("Heat (1995)/Heat.1995.mkv"), content(5)).unwrap();
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "smb", "NAS", "smb://nas.local/media", None)
        .unwrap();
    cat.add_source(None, "local", "Disk", media.to_str().unwrap(), None)
        .unwrap();
    let errors = scan_errors(&cat);
    assert_eq!(errors.len(), 1, "{errors:?}");
    assert!(errors[0].contains("unsupported"), "{errors:?}");
    assert_eq!(titles(&cat), ["Heat"]);
}

#[test]
fn an_offline_share_keeps_its_items_and_records_the_error() {
    let (_dir, cat, connector, id) = setup();
    scan_errors(&cat);
    *connector.online.lock().unwrap() = false;
    let errors = scan_errors(&cat);
    assert!(errors[0].contains("source unavailable"), "{errors:?}");
    assert_eq!(titles(&cat), ["Dune", "The Matrix"]);
    let conn = pa_library::open(cat.path()).unwrap();
    let last: Option<String> = conn
        .query_row("SELECT last_error FROM sources WHERE id = ?1", [id], |r| {
            r.get(0)
        })
        .unwrap();
    assert!(last.unwrap().contains("source unavailable"));
}

#[test]
fn folders_of_a_network_source_are_rescanned() {
    let (_dir, cat, connector, id) = setup();
    scan_errors(&cat);
    connector.fs.put("/Movies/Heat (1995)/Heat.1995.mkv", 9);
    let r = cat
        .rescan_folders(
            id,
            &[VfsPath::parse("/Movies").unwrap()],
            &CancelToken::new(),
        )
        .unwrap();
    assert_eq!((r.files_seen, r.added), (3, 1));
    assert_eq!(titles(&cat), ["Dune", "Heat", "The Matrix"]);
}

#[test]
fn the_watcher_follows_network_sources_on_the_timer() {
    let (_dir, cat, connector, id) = setup();
    let (tx, rx) = mpsc::channel();
    let watcher = LibraryWatcher::start(
        Arc::clone(&cat),
        WatchOptions {
            network_interval: Some(Duration::from_millis(300)),
            ..WatchOptions::default()
        },
        Box::new(move |e| {
            let _ = tx.send(e);
        }),
    )
    .unwrap();
    assert_eq!(watcher.sources().len(), 1);
    assert_eq!(watcher.sources()[0].mode, WatchMode::Timer);
    assert_eq!(watcher.sources()[0].root, None);

    let first = rx.recv_timeout(Duration::from_secs(10)).unwrap();
    assert!(first.full && first.error.is_none(), "{first:?}");
    assert_eq!(titles(&cat), ["Dune", "The Matrix"]);

    connector.fs.put("/Movies/Heat (1995)/Heat.1995.mkv", 9);
    let deadline = std::time::Instant::now() + Duration::from_secs(10);
    while !titles(&cat).contains(&"Heat".to_owned()) {
        assert!(std::time::Instant::now() < deadline, "not rescanned");
        let e = rx.recv_timeout(Duration::from_secs(5)).unwrap();
        assert_eq!(e.source_id, id);
    }
    drop(watcher);
}

fn get(proxy: &Proxy, url: &str, range: &str) -> (u16, Vec<u8>) {
    let path = &url[url.find("//").unwrap() + 2..];
    let path = &path[path.find('/').unwrap()..];
    let mut s = TcpStream::connect(proxy.local_addr()).unwrap();
    write!(
        s,
        "GET {path} HTTP/1.1\r\nHost: x\r\nRange: {range}\r\nConnection: close\r\n\r\n"
    )
    .unwrap();
    let mut reply = Vec::new();
    s.read_to_end(&mut reply).unwrap();
    let split = reply.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    let head = String::from_utf8_lossy(&reply[..split]).into_owned();
    let status = head.split_whitespace().nth(1).unwrap().parse().unwrap();
    (status, reply[split + 4..].to_vec())
}

#[test]
fn network_files_play_through_the_proxy() {
    let (_dir, cat, connector, id) = setup();
    let opener = Arc::new(SourceOpener::new(Arc::clone(&cat)));
    let proxy = Proxy::start(opener, ProxyOptions::default()).unwrap();
    let path = VfsPath::parse("/Movies/Dune (2021)/Dune.2021.2160p.WEB-DL.mkv").unwrap();
    let url = proxy.url(&SourceOpener::resource(id, &path));
    let all = content(1);

    let (status, body) = get(&proxy, &url, "bytes=1000-1999");
    assert_eq!(status, 206);
    assert_eq!(body, all[1000..2000]);
    // Seeking again reuses the connection and the open file.
    let before = connector.connects.load(Ordering::Relaxed);
    let (_, body) = get(&proxy, &url, "bytes=-100");
    assert_eq!(body, all[all.len() - 100..]);
    assert_eq!(connector.connects.load(Ordering::Relaxed), before);

    let missing = proxy.url(&SourceOpener::resource(
        id,
        &VfsPath::parse("/nope.mkv").unwrap(),
    ));
    assert_eq!(get(&proxy, &missing, "bytes=0-").0, 404);
    let unknown = proxy.url(&SourceOpener::resource(999, &path));
    assert_eq!(get(&proxy, &unknown, "bytes=0-").0, 404);
}

#[test]
fn the_source_manager_connector_reaches_local_folders_and_masks_passwords() {
    let dir = tempfile::tempdir().unwrap();
    let media = dir.path().join("media");
    std::fs::create_dir_all(media.join("Heat (1995)")).unwrap();
    std::fs::write(media.join("Heat (1995)/Heat.1995.mkv"), content(5)).unwrap();
    let db = dir.path().join("library.db");
    let cat = Catalog::open(&db).unwrap();
    let manager = Arc::new(SourceManager::open(&db, Arc::new(MemoryStore::new())).unwrap());
    manager
        .create(NewSource::new(
            SourceKind::Local,
            "Disk",
            pa_sources::path_to_file_uri(&media),
        ))
        .unwrap();
    // Nothing listens on port 9: the connection is refused at once.
    let secret = "pa55-very-secret";
    manager
        .create(
            NewSource::new(SourceKind::WebDav, "DAV", "http://127.0.0.1:9/dav/")
                .with_login("anna", SecretString::new(secret)),
        )
        .unwrap();
    cat.set_connector(Arc::new(SourcesConnector::new(manager)));
    let errors = scan_errors(&cat);
    assert_eq!(titles(&cat), ["Heat"]);
    assert_eq!(errors.len(), 1, "{errors:?}");
    assert!(errors[0].starts_with("DAV: "), "{errors:?}");
    assert!(!errors[0].contains(secret));
    let conn = pa_library::open(&db).unwrap();
    let stored: Vec<String> = conn
        .prepare("SELECT ifnull(last_error, '') FROM sources")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert!(stored.iter().all(|e| !e.contains(secret)));
}

fn watch(
    cat: &Arc<Catalog>,
    options: WatchOptions,
) -> (
    LibraryWatcher,
    mpsc::Receiver<pa_catalog::watch::WatchEvent>,
) {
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

/// LIB-024: the app comes back to the foreground (or the network returns)
/// and asks the watcher to check now: a file added to the share while the
/// app was away shows up without a manual rescan and without waiting for
/// the timer. A second check right after is skipped (cheap).
#[test]
fn check_now_picks_up_a_new_file_on_a_network_source() {
    let (_dir, cat, connector, id) = setup();
    let (watcher, rx) = watch(
        &cat,
        WatchOptions {
            // No timer: only the start-up scan and the checks.
            network_interval: None,
            ..WatchOptions::default()
        },
    );
    let first = rx.recv_timeout(Duration::from_secs(10)).unwrap();
    assert_eq!(first.reason, WatchReason::Start);
    assert_eq!(titles(&cat), ["Dune", "The Matrix"]);

    connector.fs.put("/Movies/Heat (1995)/Heat.1995.mkv", 9);
    assert!(
        rx.recv_timeout(Duration::from_millis(500)).is_err(),
        "nothing scans without a timer or a check"
    );
    watcher.check_now(Duration::ZERO);
    let e = rx.recv_timeout(Duration::from_secs(10)).unwrap();
    assert_eq!((e.source_id, e.reason), (id, WatchReason::Check));
    assert!(e.error.is_none(), "{e:?}");
    assert_eq!(titles(&cat), ["Dune", "Heat", "The Matrix"]);
    let p = cat.pending_work("ru-RU", false).unwrap();
    assert_eq!(p.unrecognized_files, 0, "{p:?}");

    // Checked a moment ago: a check asking for an hour's age does nothing.
    watcher.check_now(Duration::from_secs(3600));
    assert!(rx.recv_timeout(Duration::from_millis(500)).is_err());

    // BUG-415: its server has something new: that source, whatever its age.
    connector.fs.put("/Movies/Alien (1979)/Alien.1979.mkv", 11);
    watcher.check_source(id + 1);
    assert!(rx.recv_timeout(Duration::from_millis(500)).is_err());
    watcher.check_source(id);
    let e = rx.recv_timeout(Duration::from_secs(10)).unwrap();
    assert_eq!((e.source_id, e.reason), (id, WatchReason::Check));
    assert_eq!(titles(&cat), ["Alien", "Dune", "Heat", "The Matrix"]);
    drop(watcher);
}

/// LIB-024: the app is killed while a scan of the share runs, after the
/// listing and before recognition. On the next start the watcher scans the
/// source again even with the start-up scan off (it restarts that way
/// after a source edit) and without a timer: the scan never finished and
/// videos wait for recognition.
#[test]
fn a_scan_killed_before_recognition_is_finished_on_the_next_start() {
    let (_dir, cat, _connector, id) = setup();
    let cancel = CancelToken::new();
    cat.scan(None, &cancel, &mut |u| {
        if u.phase == ScanPhase::Analyzing {
            cancel.cancel();
        }
    })
    .unwrap();
    assert!(titles(&cat).is_empty(), "stopped before recognition");
    // A kill never writes the end of the scan.
    pa_library::open(cat.path())
        .unwrap()
        .execute("UPDATE sources SET last_scan_finished_at_ms = NULL", [])
        .unwrap();
    let p = cat.pending_work("ru-RU", false).unwrap();
    assert_eq!(p.unrecognized_files, 3, "{p:?}");
    assert_eq!(p.unfinished_scans, [id], "{p:?}");
    assert_eq!(cat.sources_to_finish().unwrap(), [id]);

    let (watcher, rx) = watch(
        &cat,
        WatchOptions {
            network_interval: None,
            scan_on_start: false,
            ..WatchOptions::default()
        },
    );
    let e = rx.recv_timeout(Duration::from_secs(10)).unwrap();
    assert_eq!((e.source_id, e.reason), (id, WatchReason::Unfinished));
    assert_eq!(titles(&cat), ["Dune", "The Matrix"]);
    let p = cat.pending_work("ru-RU", false).unwrap();
    assert_eq!(p.unrecognized_files, 0, "{p:?}");
    assert!(p.unfinished_scans.is_empty(), "{p:?}");
    assert!(cat.sources_to_finish().unwrap().is_empty());
    drop(watcher);
}

/// A share whose listing hits a bug: every `list` panics.
#[derive(Debug)]
struct PanicFs;

impl Vfs for PanicFs {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        panic!("bug while listing {dir}");
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        Err(VfsError::new(ErrorKind::NotFound, path.as_str()))
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        Err(VfsError::new(ErrorKind::NotFound, path.as_str()))
    }
}

/// `Broken` gets [`PanicFs`], every other source the shared [`MemFs`].
#[derive(Debug)]
struct SplitConnector(Arc<MemFs>);

impl Connector for SplitConnector {
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        if source.name == "Broken" {
            Ok(Arc::new(PanicFs))
        } else {
            Ok(Arc::clone(&self.0) as Arc<dyn Vfs>)
        }
    }
}

/// Regression (owner's SMB share, 2026-11-21): a bug on one file or one
/// source must never cost the library. Names with a non-ASCII letter
/// right before the extension (`Брат.mkv`) used to panic the scan in the
/// probe (`is_strm`), so none of the 1021 files of the share reached the
/// library. Now they are recognized, and a source whose backend panics
/// (here while listing; before, the walker hung forever on it) is reported
/// as that source's error while the other sources are scanned.
#[test]
fn a_bug_on_one_source_does_not_cost_the_library() {
    let dir = tempfile::tempdir().unwrap();
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    // The broken source first: the scan must go on to the share after it.
    cat.add_source(None, "smb", "Broken", "smb://nas.local/broken", None)
        .unwrap();
    cat.add_source(
        None,
        "smb",
        "downloads",
        "smb://nas.local/shared/torrents/downloads",
        Some("anna"),
    )
    .unwrap();
    let fs = Arc::new(MemFs::default());
    fs.put("/Брат (1997)/Брат.mkv", 1);
    fs.put("/Сталкер 1979 BDRip/Сталкер.avi", 2);
    fs.put("/Dune.2021.2160p.WEB-DL.mkv", 3);
    cat.set_connector(Arc::new(SplitConnector(fs)));

    let mut errors = Vec::new();
    let mut codes = Vec::new();
    let mut done = false;
    cat.scan(None, &CancelToken::new(), &mut |u| {
        if let Some(e) = u.error {
            errors.push(e);
            codes.extend(u.error_code);
        }
        done |= u.phase == ScanPhase::Done;
    })
    .unwrap();
    assert!(done, "the scan finished");
    // The walker turns the panic into this folder's error (the root:
    // the source cannot be read) instead of hanging every worker.
    assert_eq!(codes, ["unreachable"], "{errors:?}");
    assert!(
        errors[0].starts_with("Broken: ") && errors[0].contains("internal error while listing"),
        "{errors:?}"
    );

    let mut t = titles(&cat);
    t.dedup();
    assert_eq!(
        t.len(),
        3,
        "every file of the share reached the library: {t:?}"
    );
    let conn = pa_library::open(cat.path()).unwrap();
    let (last_error, finished): (Option<String>, Option<i64>) = conn
        .query_row(
            "SELECT last_error, last_scan_finished_at_ms FROM sources WHERE name = 'Broken'",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert!(last_error.is_some_and(|e| e.contains("internal error while listing")));
    assert!(finished.is_some(), "the broken source's scan is closed");
}

/// UI-076: the first screen is there before the secret store is open.
#[test]
fn a_network_file_asked_for_during_the_start_waits_for_the_sources() {
    let (_dir, cat, network, id) = setup();
    let path = VfsPath::parse("/Movies/The Matrix 1999.mkv").unwrap();
    let pending = Arc::new(PendingConnector::new(Duration::from_secs(20)));
    cat.set_connector(pending.clone());
    let opener = Arc::new(SourceOpener::new(Arc::clone(&cat)));

    let (tx, rx) = mpsc::channel();
    let asked = std::thread::spawn({
        let (opener, path) = (Arc::clone(&opener), path.clone());
        move || {
            tx.send(opener.open_file(id, &path).map(|f| f.size()))
                .unwrap()
        }
    });
    assert!(
        rx.recv_timeout(Duration::from_millis(200)).is_err(),
        "it must wait, not fail"
    );
    cat.set_connector(network.clone());
    pending.settle(network);
    let size = rx.recv_timeout(Duration::from_secs(10)).unwrap().unwrap();
    assert_eq!(size, 120_000);
    asked.join().unwrap();
}

/// UI-076: a secret store that never opens costs the wait once, not a hang;
/// one that failed costs nothing.
#[test]
fn a_start_without_a_secret_store_fails_network_sources_and_not_local_ones() {
    let (_dir, cat, _network, id) = setup();
    let pending = Arc::new(PendingConnector::new(Duration::from_millis(100)));
    cat.set_connector(pending.clone());
    assert!(cat.connect(id).is_err());

    let folder = tempfile::tempdir().unwrap();
    let slow = Arc::new(PendingConnector::new(Duration::from_secs(60)));
    cat.set_connector(slow.clone());
    let local = cat
        .add_source(
            None,
            "local",
            "Films",
            folder.path().to_str().unwrap(),
            None,
        )
        .unwrap()
        .id;
    let from = std::time::Instant::now();
    assert!(cat.connect(local).is_ok(), "a local folder never waits");
    // SRV-032: nor does the metadata run after a scan, whose sources have no
    // answers to give.
    let own: Arc<dyn pa_catalog::pa_metadata::cache::ProviderCache> =
        Arc::new(pa_catalog::pa_metadata::cache::MemoryCache::default());
    let shared = cat.shared_answers(Arc::clone(&own));
    assert!(Arc::ptr_eq(&shared, &own));
    assert!(
        from.elapsed() < Duration::from_secs(5),
        "it waited for the network sources"
    );
    slow.settle(Arc::new(LocalConnector));
    assert!(cat.connect(id).is_err());
    assert!(from.elapsed() < Duration::from_secs(30));
}
