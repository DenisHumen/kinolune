// SPDX-License-Identifier: MPL-2.0
//! LIB-034: the same folder in the library twice, as a share and through the
//! user's own server. One file is one version, the server's way goes first,
//! and when it is gone the file goes on by the other way.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use pa_catalog::fingerprint::oshash_file;
use pa_catalog::{Catalog, Connector, Error, Item, ItemRef, ServerTitle, Source, SourceOpener};
use pa_library::rusqlite::{Connection, params};
use pa_scanner::CancelToken;
use pa_vfs::{
    ByteSource, DirEntry, ErrorKind, LocalFs, Metadata, Vfs, VfsError, VfsPath, VfsWrite,
};

/// How a source behaves now.
#[derive(Debug, Default)]
struct Mood {
    off: AtomicBool,
    /// Reads hang this long, ms.
    slow_ms: AtomicU64,
    /// Opening a file takes this long, ms.
    open_ms: AtomicU64,
    /// Bytes read from files.
    read: AtomicU64,
    opened: AtomicU64,
}

/// A share, or a server (reads only, knows its hashes) over a folder.
#[derive(Debug, Clone)]
struct Place {
    root: PathBuf,
    server: bool,
    /// Files whose hash the server has not computed yet.
    unhashed: Arc<Mutex<Vec<String>>>,
    mood: Arc<Mood>,
}

impl Place {
    fn new(root: &Path, server: bool) -> Self {
        Self {
            root: root.to_owned(),
            server,
            unhashed: Arc::default(),
            mood: Arc::default(),
        }
    }

    fn fs(&self) -> pa_vfs::Result<LocalFs> {
        if self.mood.off.load(Ordering::SeqCst) {
            return Err(VfsError::new(ErrorKind::Unavailable, "switched off"));
        }
        LocalFs::new(&self.root)
    }

    fn off(&self, off: bool) {
        self.mood.off.store(off, Ordering::SeqCst);
    }

    fn read(&self) -> u64 {
        self.mood.read.load(Ordering::SeqCst)
    }
}

#[derive(Debug)]
struct PlaceFile {
    file: Box<dyn ByteSource>,
    mood: Arc<Mood>,
}

impl ByteSource for PlaceFile {
    fn size(&self) -> u64 {
        self.file.size()
    }
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let slow = self.mood.slow_ms.load(Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(slow));
        if self.mood.off.load(Ordering::SeqCst) {
            return Err(VfsError::new(ErrorKind::Unavailable, "switched off"));
        }
        let n = self.file.read_at(offset, buf)?;
        self.mood.read.fetch_add(n as u64, Ordering::SeqCst);
        Ok(n)
    }
}

impl Vfs for Place {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.fs()?.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        self.fs()?.stat(path)
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        self.mood.opened.fetch_add(1, Ordering::SeqCst);
        let slow = self.mood.open_ms.load(Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(slow));
        Ok(Box::new(PlaceFile {
            file: self.fs()?.open(path)?,
            mood: Arc::clone(&self.mood),
        }))
    }
    fn as_write(&self) -> Option<&dyn VfsWrite> {
        (!self.server).then_some(self)
    }
    fn knows_hashes(&self) -> bool {
        self.server
    }
    fn known_oshash(&self, path: &VfsPath) -> Option<(u64, String)> {
        let rel = path.as_str().trim_start_matches('/');
        if !self.server || self.unhashed.lock().unwrap().iter().any(|u| u == rel) {
            return None;
        }
        let file = self.root.join(rel);
        Some((file.metadata().ok()?.len(), oshash_file(&file).ok()?))
    }
}

impl VfsWrite for Place {
    fn write_file(
        &self,
        path: &VfsPath,
        offset: u64,
        data: &mut dyn std::io::Read,
        len: u64,
    ) -> pa_vfs::Result<u64> {
        self.fs()?.write_file(path, offset, data, len)
    }
    fn create_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.fs()?.create_dir(path)
    }
    fn rename(&self, from: &VfsPath, to: &VfsPath) -> pa_vfs::Result<()> {
        self.fs()?.rename(from, to)
    }
    fn remove_file(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.fs()?.remove_file(path)
    }
    fn remove_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.fs()?.remove_dir(path)
    }
}

/// Sources by name.
#[derive(Debug, Default)]
struct Places(Mutex<HashMap<String, Place>>);

impl Connector for Places {
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        let place = self.0.lock().unwrap()[&source.name].clone();
        place.fs()?;
        Ok(Arc::new(place))
    }
}

struct Home {
    dir: tempfile::TempDir,
    cat: Arc<Catalog>,
    places: Arc<Places>,
}

/// Bytes that differ at both ends and in the middle for each `seed`.
fn data(seed: u32) -> Vec<u8> {
    (0..300_000u32)
        .map(|i| {
            (i.wrapping_mul(31).wrapping_add(seed.wrapping_mul(7919)) >> (i % 7)) as u8 ^ seed as u8
        })
        .collect()
}

fn put(root: &Path, rel: &str, seed: u32) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, data(seed)).unwrap();
}

const DUNE: &str = "Movies/Dune (2021)/Dune.2021.1080p.mkv";
const DUNE_4K: &str = "Movies/Dune (2021)/Dune.2021.2160p.mkv";
const HEAT: &str = "Movies/Heat (1995)/Heat.1995.720p.mkv";
const E1: &str = "Shows/Dark/Season 1/Dark.S01E01.mkv";
const E2: &str = "Shows/Dark/Season 1/Dark.S01E02.mkv";

impl Home {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let cat = Arc::new(Catalog::open(dir.path().join("db/library.db")).unwrap());
        let places = Arc::new(Places::default());
        cat.set_connector(Arc::clone(&places) as Arc<dyn Connector>);
        Self { dir, cat, places }
    }

    /// The usual folder.
    fn media(&self) -> PathBuf {
        let root = self.dir.path().join("media");
        for (n, rel) in [DUNE, HEAT, E1, E2].into_iter().enumerate() {
            put(&root, rel, n as u32 + 1);
        }
        root
    }

    fn sql(&self) -> Connection {
        Connection::open(self.dir.path().join("db/library.db")).unwrap()
    }

    fn add(&self, kind: &str, root: &Path) -> (i64, Place) {
        let place = Place::new(root, kind == "kinolune");
        let mut places = self.places.0.lock().unwrap();
        let name = format!("{kind}{}", places.len());
        places.insert(name.clone(), place.clone());
        let id = self
            .cat
            .add_source(None, "smb", &name, &format!("smb://{name}/media"), None)
            .unwrap()
            .id;
        self.sql()
            .execute(
                "UPDATE sources SET kind = ?2, uri = ?3 WHERE id = ?1",
                params![id, kind, format!("{kind}://{name}/media")],
            )
            .unwrap();
        (id, place)
    }

    fn scan(&self) {
        self.cat
            .scan(None, &CancelToken::new(), &mut |u| {
                assert!(u.error.is_none(), "{u:?}");
            })
            .unwrap();
    }

    /// As if FFmpeg had read every file (these are no real videos).
    fn probed(&self) {
        self.sql()
            .execute(
                "UPDATE files SET container = 'matroska', duration_ms = 8000000, probed_at_ms = 1",
                [],
            )
            .unwrap();
    }

    fn movie(&self, title: &str) -> Item {
        let all = self.cat.movies().unwrap();
        let found: Vec<_> = all.iter().filter(|m| m.title == title).collect();
        assert_eq!(found.len(), 1, "{title} in {all:?}");
        found[0].clone()
    }

    fn episodes(&self) -> Vec<Item> {
        let shows = self.cat.shows().unwrap();
        assert_eq!(shows.len(), 1, "{shows:?}");
        self.cat.episodes(shows[0].id).unwrap()
    }

    fn opener(&self) -> SourceOpener {
        SourceOpener::new(Arc::clone(&self.cat))
            .with_patience(Duration::from_millis(300), Duration::from_millis(300))
    }
}

fn at(file: &dyn ByteSource, offset: usize, len: usize) -> pa_vfs::Result<Vec<u8>> {
    let mut buf = vec![0; len];
    file.read_exact_at(offset as u64, &mut buf)?;
    Ok(buf)
}

fn path(rel: &str) -> VfsPath {
    VfsPath::parse(&format!("/{rel}")).unwrap()
}

#[test]
fn a_share_and_the_server_with_one_folder_are_one_version() {
    let h = Home::new();
    let root = h.media();
    let (smb, _) = h.add("smb", &root);
    h.scan();
    let before = h.movie("Dune");
    assert_eq!((before.source_id, before.version_count), (smb, 1));
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    h.cat
        .save_progress(before.id, 900_000, 8_000_000, now, false)
        .unwrap();

    h.probed();
    let (server, place) = h.add("kinolune", &root);
    h.scan();
    // The hashes came from the server, the lengths from the same files on
    // the share: nothing was read from the server.
    assert_eq!(place.read(), 0, "the server was read");

    // One card, no question, by the server; the title and its place are the
    // ones from before.
    let dune = h.movie("Dune");
    assert_eq!(dune.id, before.id);
    assert_eq!((dune.source_id, dune.version_count), (server, 1));
    assert_eq!(dune.duration_ms, Some(8_000_000));
    assert_eq!(
        h.cat.progress(dune.id).unwrap().unwrap().position_ms,
        900_000
    );
    let cont = h.cat.continue_watching(10).unwrap();
    assert_eq!(cont.len(), 1, "{cont:?}");
    assert_eq!(cont[0].item.source_id, server);
    let versions = h.cat.versions(dune.id).unwrap();
    assert_eq!(versions.len(), 1, "{versions:?}");
    assert!(versions[0].is_default);
    let ways: Vec<_> = versions[0]
        .ways
        .iter()
        .map(|w| (w.source_id, w.source_kind.as_str()))
        .collect();
    assert_eq!(ways, [(server, "kinolune"), (smb, "smb")]);

    let episodes = h.episodes();
    assert_eq!(episodes.len(), 2);
    for e in &episodes {
        assert_eq!((e.source_id, e.version_count), (server, 1), "{e:?}");
        assert_eq!(h.cat.versions(e.id).unwrap().len(), 1);
    }
    assert_eq!(h.cat.search("dune", 10).unwrap().len(), 1);
    assert_eq!(h.cat.shows().unwrap()[0].source_id, server);

    // The server goes away: the title stays with the share, and its place.
    h.cat
        .set_default_version(dune.id, Some(versions[0].file_id))
        .unwrap();
    h.cat.remove_source(server).unwrap();
    let after = h.movie("Dune");
    assert_eq!((after.id, after.source_id), (before.id, smb));
    assert!(h.cat.progress(after.id).unwrap().is_some());
    let kept: i64 = h
        .sql()
        .query_row("SELECT count(*) FROM version_prefs", [], |r| r.get(0))
        .unwrap();
    assert_eq!(kept, 1, "the choice stays with the other way");
}

#[test]
fn the_better_way_goes_first() {
    let h = Home::new();
    let root = h.media();
    let mut ids = HashMap::new();
    for kind in ["dropbox", "smb", "kinolune"] {
        ids.insert(kind, h.add(kind, &root).0);
    }
    h.scan();
    let kinds = |h: &Home| -> Vec<String> {
        let v = h.cat.versions(h.movie("Heat").id).unwrap();
        assert_eq!(v.len(), 1);
        v[0].ways.iter().map(|w| w.source_kind.clone()).collect()
    };
    assert_eq!(kinds(&h), ["kinolune", "smb", "dropbox"]);
    // A server that is turned off in the settings comes last.
    h.sql()
        .execute(
            "UPDATE sources SET enabled = 0 WHERE id = ?1",
            [ids["kinolune"]],
        )
        .unwrap();
    assert_eq!(kinds(&h), ["smb", "dropbox", "kinolune"]);
    assert_eq!(h.movie("Heat").source_id, ids["smb"]);
    assert_eq!(h.episodes()[0].source_id, ids["smb"]);
    assert_eq!(h.cat.shows().unwrap()[0].source_id, ids["smb"]);
}

#[test]
fn files_one_side_does_not_have_are_there_once() {
    let h = Home::new();
    let share = h.media();
    let server = h.dir.path().join("server");
    put(&server, HEAT, 2);
    put(&server, E1, 3);
    put(&server, "Movies/Alien (1979)/Alien.1979.mkv", 9);
    let (smb, _) = h.add("smb", &share);
    let (srv, _) = h.add("kinolune", &server);
    h.scan();
    let mut titles: Vec<_> = h
        .cat
        .movies()
        .unwrap()
        .into_iter()
        .map(|m| (m.title, m.source_id, m.version_count))
        .collect();
    titles.sort();
    assert_eq!(
        titles,
        [
            ("Alien".to_owned(), srv, 1),
            ("Dune".to_owned(), smb, 1),
            ("Heat".to_owned(), srv, 1)
        ]
    );
    let episodes: Vec<_> = h
        .episodes()
        .iter()
        .map(|e| (e.episode, e.source_id, e.version_count))
        .collect();
    assert_eq!(episodes, [(Some(1), srv, 1), (Some(2), smb, 1)]);
}

#[test]
fn two_qualities_stay_two_versions_with_an_identical_pair() {
    let h = Home::new();
    let root = h.media();
    put(&root, DUNE_4K, 50);
    let server = h.dir.path().join("server");
    put(&server, DUNE, 1);
    let (smb, _) = h.add("smb", &root);
    let (srv, _) = h.add("kinolune", &server);
    h.scan();
    let dune = h.movie("Dune");
    assert_eq!(dune.version_count, 2);
    let versions = h.cat.versions(dune.id).unwrap();
    let seen: Vec<_> = versions
        .iter()
        .map(|v| {
            let ways: Vec<_> = v.ways.iter().map(|w| w.source_id).collect();
            (v.label(), v.source_id, ways)
        })
        .collect();
    assert_eq!(
        seen,
        [
            ("4K".to_owned(), smb, vec![smb]),
            ("1080p".to_owned(), srv, vec![srv, smb])
        ]
    );
    // The card and the list of versions name the same one.
    let default = versions.iter().find(|v| v.is_default).unwrap();
    assert_eq!(
        (default.source_id, &default.rel_path),
        (dune.source_id, &dune.rel_path)
    );
    // The default may be named by any way; the best one plays.
    let pair = &versions[1];
    for way in &pair.ways {
        h.cat
            .set_default_version(dune.id, Some(way.file_id))
            .unwrap();
        assert_eq!(h.movie("Dune").source_id, srv);
        assert_eq!(h.movie("Dune").rel_path, DUNE);
    }
    h.cat
        .set_default_version(dune.id, Some(versions[0].file_id))
        .unwrap();
    assert_eq!(h.movie("Dune").rel_path, DUNE_4K);
}

#[test]
fn equal_size_or_name_alone_never_is_one_file() {
    let h = Home::new();
    let share = h.media();
    // The same names and sizes, other bytes: another dub of the film. And
    // the two episodes of one size are two episodes.
    let server = h.dir.path().join("server");
    put(&server, DUNE, 70);
    h.add("smb", &share);
    h.add("kinolune", &server);
    h.scan();
    assert_eq!(h.movie("Dune").version_count, 2);
    assert_eq!(h.cat.versions(h.movie("Dune").id).unwrap().len(), 2);
    let episodes = h.episodes();
    assert_eq!(episodes.len(), 2);
    assert!(episodes.iter().all(|e| e.version_count == 1));
}

#[test]
fn a_hash_the_server_does_not_know_yet_is_read_gently() {
    let h = Home::new();
    let root = h.media();
    h.add("smb", &root);
    h.scan();
    h.probed();
    let (srv, server) = h.add("kinolune", &root);
    server.unhashed.lock().unwrap().push(DUNE.to_owned());
    h.scan();
    // Two ends of 64 KiB of the one file nobody knew the hash of.
    assert_eq!(server.read(), 2 * 64 * 1024);
    let dune = h.movie("Dune");
    assert_eq!((dune.source_id, dune.version_count), (srv, 1));

    // Without a hash the two stay apart; nothing is guessed.
    h.sql()
        .execute(
            "UPDATE files SET oshash = NULL, fingerprint = NULL WHERE source_id = ?1 AND path = ?2",
            params![srv, format!("/{DUNE}")],
        )
        .unwrap();
    assert_eq!(h.movie("Dune").version_count, 2);
    // The next scan settles it, now from the server's own list.
    server.unhashed.lock().unwrap().clear();
    let read = server.read();
    h.scan();
    assert_eq!(server.read(), read);
    assert_eq!(h.movie("Dune").version_count, 1);
}

#[test]
fn the_server_goes_off_in_the_middle_of_a_film() {
    let h = Home::new();
    let root = h.media();
    let (_, share) = h.add("smb", &root);
    let (srv, server) = h.add("kinolune", &root);
    h.scan();
    let dune = h.movie("Dune");
    assert_eq!(dune.source_id, srv);
    let whole = data(1);
    let opener = h.opener();
    let (s0, r0) = (server.read(), share.read());
    let film = opener.open_file(srv, &path(DUNE)).unwrap();
    assert_eq!(film.size(), whole.len() as u64);
    assert_eq!(at(&*film, 0, 1000).unwrap(), whole[..1000]);
    assert!(server.read() > s0 && share.read() == r0);

    // Switched off: the same open file goes on from the share.
    server.off(true);
    assert_eq!(at(&*film, 150_000, 5000).unwrap(), whole[150_000..155_000]);
    // And a new request (a seek) does not wait for the server first.
    let opened = server.mood.opened.load(Ordering::SeqCst);
    let again = opener.open_file(srv, &path(DUNE)).unwrap();
    assert_eq!(at(&*again, 299_000, 1000).unwrap(), whole[299_000..]);
    assert_eq!(server.mood.opened.load(Ordering::SeqCst), opened);

    // Both gone is an error, and either one that comes back plays again.
    share.off(true);
    assert!(at(&*again, 0, 10).is_err());
    server.off(false);
    assert_eq!(at(&*again, 0, 10).unwrap(), whole[..10]);
}

#[test]
fn a_server_that_hangs_is_left_but_a_slow_one_alone_is_waited_for() {
    let h = Home::new();
    let root = h.media();
    let (_, share) = h.add("smb", &root);
    let (srv, server) = h.add("kinolune", &root);
    h.scan();
    let opener = h.opener();
    let film = opener.open_file(srv, &path(HEAT)).unwrap();
    server.mood.slow_ms.store(3000, Ordering::SeqCst);
    let since = Instant::now();
    assert_eq!(at(&*film, 10, 10).unwrap(), data(2)[10..20]);
    assert!(
        since.elapsed() < Duration::from_millis(2500),
        "{:?}",
        since.elapsed()
    );
    // No other way answers: the slow one gets its time.
    server.mood.slow_ms.store(600, Ordering::SeqCst);
    let opener = h.opener();
    let film = opener.open_file(srv, &path(HEAT)).unwrap();
    share.off(true);
    assert_eq!(at(&*film, 10, 10).unwrap(), data(2)[10..20]);
}

/// BUG-726: away from home the share is gone and the server needs longer
/// than the patience to open the film.
#[test]
fn a_server_slow_to_open_is_waited_for_when_nothing_else_answers() {
    let h = Home::new();
    let root = h.media();
    let (_, share) = h.add("smb", &root);
    let (srv, server) = h.add("kinolune", &root);
    h.scan();
    share.off(true);
    server.mood.open_ms.store(900, Ordering::SeqCst);
    let film = h.opener().open_file(srv, &path(HEAT)).unwrap();
    assert_eq!(at(&*film, 10, 10).unwrap(), data(2)[10..20]);
}

#[test]
fn a_film_deleted_by_the_share_goes_once_and_from_both() {
    let h = Home::new();
    let root = h.media();
    let (smb, _) = h.add("smb", &root);
    let (srv, _) = h.add("kinolune", &root);
    h.scan();
    let heat = h.movie("Heat").id;
    // The server only reads: it is not asked for, and not said.
    assert_eq!(h.cat.delete_sources(heat).unwrap(), [smb]);
    let plan = h.cat.plan_delete(&[heat]).unwrap();
    assert_eq!(plan.len(), 1, "{plan:?}");
    assert_eq!((plan[0].source_id, plan[0].plan.size()), (smb, 300_000));
    let report = h.cat.delete_items(&[heat], true).unwrap();
    assert_eq!(report.removed, 1);
    assert!(!root.join(HEAT).exists());
    assert!(h.cat.movies().unwrap().iter().all(|m| m.title != "Heat"));

    // A film only the server has: nothing has to be writable from here, the
    // server deletes itself (SRV-030). One that cannot is an error.
    let alone = "Movies/Alien (1979)/Alien.1979.mkv";
    let server = h.dir.path().join("other");
    put(&server, alone, 9);
    // And a copy of its own on another disk of the server stays.
    put(&server, DUNE, 1);
    let (other, _) = h.add("kinolune", &server);
    h.scan();
    let alien = h.movie("Alien").id;
    assert!(h.cat.delete_sources(alien).unwrap().is_empty());
    assert!(h.cat.delete_items(&[alien], true).is_err());
    assert!(server.join(alone).exists());
    let dune = h.movie("Dune").id;
    h.cat.delete_items(&[dune], true).unwrap();
    assert!(!root.join(DUNE).exists());
    assert_eq!(h.movie("Dune").source_id, other);
    assert_eq!(h.cat.versions(dune).unwrap()[0].ways.len(), 1);
    let _ = srv;
}

#[test]
fn a_film_on_two_ways_that_write_is_deleted_without_an_error() {
    let h = Home::new();
    let root = h.media();
    h.add("smb", &root);
    h.add("webdav", &root);
    h.scan();
    let heat = h.movie("Heat");
    assert_eq!(heat.version_count, 1);
    h.cat.delete_items(&[heat.id], false).unwrap();
    assert!(!root.join(HEAT).exists());
    assert!(h.cat.movies().unwrap().iter().all(|m| m.title != "Heat"));
}

#[test]
fn a_split_film_is_one_version_by_both_ways() {
    let h = Home::new();
    let root = h.dir.path().join("media");
    put(&root, "Movies/Heat (1995)/Heat.1995.cd1.avi", 1);
    put(&root, "Movies/Heat (1995)/Heat.1995.cd2.avi", 2);
    h.add("smb", &root);
    let (srv, _) = h.add("kinolune", &root);
    h.scan();
    let heat = h.movie("Heat");
    assert_eq!((heat.source_id, heat.version_count), (srv, 1));
    let versions = h.cat.versions(heat.id).unwrap();
    assert_eq!(versions.len(), 1, "{versions:?}");
    assert_eq!(versions[0].ways.len(), 2);
    assert_eq!(h.cat.play_parts(srv, &heat.rel_path).unwrap().len(), 2);
}

#[test]
fn what_the_user_corrected_holds_for_the_same_file_elsewhere() {
    let h = Home::new();
    let root = h.dir.path().join("media");
    put(&root, "Movies/Dnue 2021.mkv", 1);
    let (smb, _) = h.add("smb", &root);
    h.scan();
    let sql = h.sql();
    let work: i64 = sql
        .query_row(
            "SELECT m.work_id FROM matches m JOIN files f ON f.id = m.file_id WHERE f.source_id = ?1",
            [smb],
            |r| r.get(0),
        )
        .unwrap();
    sql.execute_batch(&format!(
        "UPDATE works SET title = 'Dune' WHERE id = {work};
         UPDATE matches SET state = 'user_set', decided_by = 'user' WHERE work_id = {work};"
    ))
    .unwrap();
    h.add("kinolune", &root);
    h.scan();
    assert_eq!(h.cat.movies().unwrap().len(), 1);
    let dune = h.movie("Dune");
    assert_eq!((dune.id, dune.version_count), (ItemRef::Movie(work), 1));
}

/// A minimal WAV with an `INFO` list: artist, album, title, number.
fn song(root: &Path, rel: &str, album: &str, n: u32) {
    let (title, number) = (format!("Song {n}"), n.to_string());
    let tags = [
        (b"IART", "Ann"),
        (b"IPRD", album),
        (b"INAM", title.as_str()),
        (b"ITRK", number.as_str()),
    ];
    wav(root, rel, &tags, n);
}

/// A minimal WAV of the sound `n` with an `INFO` list.
fn wav(root: &Path, rel: &str, tags: &[(&[u8; 4], &str)], n: u32) {
    let mut info = b"INFO".to_vec();
    for (id, text) in tags {
        let mut v = text.as_bytes().to_vec();
        v.push(0);
        info.extend_from_slice(*id);
        info.extend_from_slice(&(v.len() as u32).to_le_bytes());
        info.extend_from_slice(&v);
        if v.len() % 2 == 1 {
            info.push(0);
        }
    }
    let pcm: Vec<u8> = data(n)[..44_100].to_vec();
    let mut body = b"WAVEfmt ".to_vec();
    body.extend_from_slice(&16u32.to_le_bytes());
    for v in [1u16, 1] {
        body.extend_from_slice(&v.to_le_bytes());
    }
    body.extend_from_slice(&44_100u32.to_le_bytes());
    body.extend_from_slice(&88_200u32.to_le_bytes());
    body.extend_from_slice(&2u16.to_le_bytes());
    body.extend_from_slice(&16u16.to_le_bytes());
    for (id, chunk) in [(b"LIST", &info), (b"data", &pcm)] {
        body.extend_from_slice(id);
        body.extend_from_slice(&(chunk.len() as u32).to_le_bytes());
        body.extend_from_slice(chunk);
    }
    let mut out = b"RIFF".to_vec();
    out.extend_from_slice(&(body.len() as u32).to_le_bytes());
    out.extend_from_slice(&body);
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, out).unwrap();
}

#[test]
fn an_album_from_two_places_is_one_album() {
    let h = Home::new();
    let share = h.dir.path().join("share");
    let server = h.dir.path().join("server");
    for n in 1..=3 {
        song(&share, &format!("Ann/Blue/{n:02}.wav"), "Blue", n);
        // The server has only a part of it.
        if n < 3 {
            song(&server, &format!("Music/Ann/Blue/{n:02}.wav"), "Blue", n);
        }
    }
    let (smb, _) = h.add("smb", &share);
    let (srv, _) = h.add("kinolune", &server);
    h.scan();
    let tracks = h.cat.music_tracks().unwrap();
    let from: Vec<_> = tracks
        .iter()
        .map(|t| (t.item.title.as_str(), t.item.source_id))
        .collect();
    assert_eq!(from, [("Song 1", srv), ("Song 2", srv), ("Song 3", smb)]);
    assert!(tracks.iter().all(|t| t.album_id == tracks[0].album_id));
    assert_eq!(h.cat.tracks().unwrap().len(), 3);
    assert_eq!(h.cat.search("song", 10).unwrap().len(), 3);

    // A favourite made on the share's track is the one the list shows.
    let hidden: i64 = h
        .sql()
        .query_row(
            "SELECT t.id FROM music_tracks t JOIN files f ON f.id = t.file_id
             WHERE f.source_id = ?1 AND t.title = 'Song 1'",
            [smb],
            |r| r.get(0),
        )
        .unwrap();
    h.cat.set_favorite(ItemRef::Track(hidden), true).unwrap();
    let liked = h.cat.favorites(false).unwrap();
    assert_eq!(liked[0].id, tracks[0].item.id);

    h.cat.remove_source(srv).unwrap();
    let left = h.cat.music_tracks().unwrap();
    assert_eq!(left.len(), 3);
    assert!(left.iter().all(|t| t.item.source_id == smb));
    assert_eq!(h.cat.favorites(false).unwrap().len(), 1);
}

/// Songs without any tag, `<folder>/<number> Song<number>.wav`.
fn untagged(root: &Path, folder: &str, songs: &[u32]) {
    for n in songs {
        wav(root, &format!("{folder}/{n:02} Song{n}.wav"), &[], *n);
    }
}

/// Every listed song: its folder, its name and its album id, by path.
fn albums(h: &Home) -> Vec<(String, i64)> {
    let mut out: Vec<_> = h
        .cat
        .music_tracks()
        .unwrap()
        .into_iter()
        .map(|t| (t.item.rel_path, t.album_id.unwrap()))
        .collect();
    out.sort();
    out
}

#[test]
fn one_common_song_does_not_make_two_albums_one() {
    let h = Home::new();
    let share = h.dir.path().join("share");
    let server = h.dir.path().join("server");
    untagged(&share, "Ann/Blue", &[1, 2, 3, 4, 5]);
    untagged(&share, "Bob/Mixed", &[11, 12, 13]);
    // A party folder with one song of «Blue», another album with the name of
    // «Mixed» and one song of it, and a part of «Red» alone.
    untagged(&server, "Various/Party", &[3, 8]);
    untagged(&server, "Cid/Mixed", &[13, 14]);
    untagged(&share, "Dan/Red", &[21, 22, 23]);
    untagged(&server, "Dan/Red", &[22]);
    let (smb, _) = h.add("smb", &share);
    h.scan();
    let before = albums(&h);
    let blue = before[0].1;
    h.add("kinolune", &server);
    h.scan();
    let after = albums(&h);
    let of = |folder: &str| -> Vec<i64> {
        after
            .iter()
            .filter(|(path, _)| path.starts_with(folder))
            .map(|(_, album)| *album)
            .collect()
    };
    assert_eq!(of("Ann/Blue/"), [blue; 5], "{after:?}");
    let party = of("Various/Party/");
    assert_eq!(party.len(), 2);
    assert!(party[0] == party[1] && party[0] != blue);
    let (bob, cid) = (of("Bob/Mixed/"), of("Cid/Mixed/"));
    assert_eq!((bob.len(), cid.len()), (3, 2), "{after:?}");
    assert_ne!(bob[0], cid[0]);
    // The one song of «Red» the server has is all of its album there.
    let red = of("Dan/Red/");
    assert_eq!(red.len(), 3, "{after:?}");
    assert!(red.iter().all(|a| *a == red[0]));

    // The same for books: a file of one book in a folder of excerpts.
    h.sql()
        .execute_batch(
            "INSERT OR REPLACE INTO file_content_kinds
                 (file_id, kind, detected, version, score, reasons_json, classified_at_ms)
             SELECT file_id, 'audiobook', 'audiobook', 1, 1, '[]', 1 FROM music_tracks",
        )
        .unwrap();
    let books: Vec<_> = h
        .cat
        .audiobooks()
        .unwrap()
        .into_iter()
        .map(|b| (b.rel_path, b.parts.len()))
        .collect();
    let has = |path: &str, parts: usize| books.contains(&(path.to_owned(), parts));
    assert!(has("Ann/Blue", 5) && has("Various/Party", 2), "{books:?}");
    assert!(has("Bob/Mixed", 3) && has("Cid/Mixed", 2), "{books:?}");
    assert!(has("Dan/Red", 3), "{books:?}");
    assert_eq!(books.len(), 5, "{books:?}");
    let _ = smb;
}

#[test]
fn a_second_way_is_not_a_new_film() {
    let h = Home::new();
    let root = h.media();
    song(&root, "Music/Ann/Blue/01.wav", "Blue", 31);
    let new = "Movies/Alien (1979)/Alien.1979.mkv";
    put(&root, new, 9);
    h.add("smb", &root);
    h.scan();
    h.sql()
        .execute(
            "UPDATE files SET added_at_ms = CASE WHEN path = ?1 THEN 5000 ELSE 1000 END",
            [format!("/{new}")],
        )
        .unwrap();
    let dates = |h: &Home| {
        use pa_catalog::ItemKind::{Episode, Movie, Show, Track};
        [Movie, Show, Episode, Track].map(|kind| {
            h.cat
                .recently_added(kind, 10)
                .unwrap()
                .into_iter()
                .map(|i| (i.title, i.added_at_ms))
                .collect::<Vec<_>>()
        })
    };
    let before = dates(&h);
    assert_eq!(before[0][0], ("Alien".to_owned(), Some(5000)));
    assert_eq!(before[0][1], ("Dune".to_owned(), Some(1000)));
    h.add("kinolune", &root);
    h.scan();
    assert_eq!(dates(&h), before);
    // The grid sorts by the same date.
    let mut query = pa_catalog::LibraryQuery::new(pa_catalog::ItemKind::Movie);
    query.sort = pa_catalog::LibrarySort {
        field: pa_catalog::SortField::Added,
        descending: true,
    };
    let page = h.cat.query(&query, 0, 10).unwrap();
    assert_eq!(page.items[0].title, "Alien", "{:?}", page.items);
    // A film that came with the server is new.
    put(&root, "Movies/Up (2009)/Up.2009.mkv", 10);
    h.scan();
    assert_eq!(dates(&h)[0][0].0, "Up");
}

#[test]
fn a_known_song_is_not_opened_on_the_server() {
    let h = Home::new();
    let root = h.dir.path().join("media");
    for n in 1..=5 {
        song(&root, &format!("Ann/Blue/{n:02}.wav"), "Blue", n);
    }
    untagged(&root, "Bob/Red", &[6, 7]);
    let (smb, _) = h.add("smb", &root);
    h.scan();
    h.probed();
    let (srv, server) = h.add("kinolune", &root);
    // One the server has not hashed yet: read once for the hash, no more.
    server
        .unhashed
        .lock()
        .unwrap()
        .push("Ann/Blue/02.wav".to_owned());
    h.scan();
    assert_eq!(server.mood.opened.load(Ordering::SeqCst), 1);
    let rows = |source: i64| -> Vec<String> {
        let sql = h.sql();
        let mut stmt = sql
            .prepare(
                "SELECT json_array(f.path, t.title, t.track_number, t.duration_ms, t.codec,
                            t.sample_rate_hz, t.tags_failed, a.title,
                            (SELECT group_concat(ar.name) FROM music_track_artists ta
                               JOIN music_artists ar ON ar.id = ta.artist_id
                              WHERE ta.track_id = t.id))
                 FROM music_tracks t JOIN files f ON f.id = t.file_id
                 JOIN music_albums a ON a.id = t.album_id
                 WHERE f.source_id = ?1 ORDER BY f.path",
            )
            .unwrap();
        stmt.query_map([source], |r| r.get(0))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap()
    };
    assert_eq!(rows(srv).len(), 7);
    assert_eq!(rows(srv), rows(smb));
    let tracks = h.cat.music_tracks().unwrap();
    assert_eq!(tracks.len(), 7);
    assert!(tracks.iter().all(|t| t.item.source_id == srv));

    // Nothing is guessed: an untagged song in another folder is another
    // album there, and only the file can say so.
    let other = h.dir.path().join("other");
    wav(&other, "Eve/Green/06 Song6.wav", &[], 6);
    let (_, second) = h.add("kinolune", &other);
    h.scan();
    assert_eq!(second.mood.opened.load(Ordering::SeqCst), 1);
    assert!(albums(&h).iter().any(|(path, _)| path.starts_with("Eve/")));
}

#[test]
fn a_track_id_from_before_finds_the_song() {
    let h = Home::new();
    let root = h.dir.path().join("media");
    for n in 1..=3 {
        song(&root, &format!("Ann/Blue/{n:02}.wav"), "Blue", n);
    }
    h.add("smb", &root);
    h.scan();
    let old = h.cat.music_tracks().unwrap();
    let (srv, _) = h.add("kinolune", &root);
    h.scan();
    let now = h.cat.music_tracks().unwrap();
    for (old, now) in old.iter().zip(&now) {
        assert_ne!(old.item.id, now.item.id);
        let found = h.cat.item(old.item.id).unwrap().unwrap();
        assert_eq!((found.id, found.source_id), (now.item.id, srv));
    }
}

#[test]
fn subtitles_next_to_the_other_way_are_offered() {
    let h = Home::new();
    let share = h.media();
    let server = h.dir.path().join("server");
    put(&server, DUNE, 1);
    let folder = "Movies/Dune (2021)";
    let sub = |root: &Path, tail: &str| {
        std::fs::write(
            root.join(format!("{folder}/Dune.2021.1080p.{tail}.srt")),
            "1\n00:00:01,000 --> 00:00:02,000\nHi\n",
        )
        .unwrap();
    };
    sub(&share, "ru");
    sub(&share, "en");
    sub(&server, "en");
    let (smb, _) = h.add("smb", &share);
    let (srv, _) = h.add("kinolune", &server);
    h.scan();
    let dune = h.movie("Dune");
    assert_eq!((dune.source_id, dune.version_count), (srv, 1));
    let offered = |h: &Home| -> Vec<(Option<String>, i64)> {
        h.cat
            .sidecar_subtitles(srv, &dune.rel_path)
            .unwrap()
            .into_iter()
            .map(|s| (s.lang, s.source_id))
            .collect()
    };
    let (en, ru) = (Some("eng".to_owned()), Some("rus".to_owned()));
    assert_eq!(offered(&h), [(en.clone(), srv), (ru, smb)]);
    // Not from a source that is switched off.
    h.sql()
        .execute("UPDATE sources SET enabled = 0 WHERE id = ?1", [smb])
        .unwrap();
    assert_eq!(offered(&h), [(en, srv)]);
}

#[test]
fn the_correction_report_counts_a_file_once() {
    let h = Home::new();
    let root = h.media();
    h.add("smb", &root);
    h.add("kinolune", &root);
    h.scan();
    let ItemRef::Movie(work) = h.movie("Heat").id else {
        panic!("a film");
    };
    assert_eq!(h.cat.fix_report(work).unwrap().files, 1);
}

#[test]
fn a_home_video_is_in_its_library_once() {
    use pa_catalog::{ContentType, PersonalFilter, PersonalSort};
    let h = Home::new();
    let root = h.dir.path().join("home");
    put(&root, "Sea/one.mkv", 1);
    put(&root, "Sea/two.mkv", 2);
    // A copy the user keeps in another folder is theirs to keep.
    put(&root, "Best/one.mkv", 1);
    let library = h
        .cat
        .create_personal_library("Home", &pa_catalog::Lock::None)
        .unwrap()
        .id;
    let mut ids = Vec::new();
    for kind in ["smb", "kinolune"] {
        let id = h.add(kind, &root).0;
        h.cat
            .set_source_content(id, ContentType::Personal, Some(library))
            .unwrap();
        ids.push(id);
    }
    h.scan();
    let items = |h: &Home| -> Vec<(String, i64)> {
        h.cat
            .personal_items(library, &PersonalFilter::default(), PersonalSort::Title)
            .unwrap()
            .into_iter()
            .map(|i| (i.title, i.source_id))
            .collect()
    };
    let of = |source: i64| ["one", "one", "two"].map(|t| (t.to_owned(), source));
    assert_eq!(items(&h), of(ids[1]));
    assert_eq!(h.cat.personal_library(library).unwrap().item_count, Some(3));
    h.cat.remove_source(ids[1]).unwrap();
    assert_eq!(items(&h), of(ids[0]));
}

#[test]
fn search_gives_as_many_songs_as_asked_for() {
    let h = Home::new();
    let root = h.dir.path().join("media");
    for n in 1..=30 {
        song(&root, &format!("Ann/Blue/{n:02}.wav"), "Blue", n);
    }
    h.add("smb", &root);
    h.add("kinolune", &root);
    h.scan();
    for limit in [10, 25] {
        let found = h.cat.search("song", limit).unwrap();
        let ids: std::collections::HashSet<_> = found.iter().map(|i| i.id).collect();
        assert_eq!((found.len(), ids.len()), (limit, limit));
        let groups = h.cat.search_grouped("song", limit).unwrap();
        assert_eq!(groups.len(), 1);
        assert_eq!(groups[0].items.len(), limit);
    }
    assert_eq!(h.cat.search("song", 100).unwrap().len(), 30);
}

/// 20 000 videos and 20 000 songs in two sources: a list of both takes a few
/// times what a list of one does, not many times. Prints the times; the bound
/// leaves room for a busy machine.
#[test]
fn twenty_thousand_files() {
    let h = Home::new();
    let empty = h.dir.path().join("empty");
    std::fs::create_dir_all(&empty).unwrap();
    let (smb, _) = h.add("smb", &empty);
    let (srv, _) = h.add("kinolune", &empty);
    let fill = |source: i64| {
        let mut sql = h.sql();
        let tx = sql.transaction().unwrap();
        for i in 0..10_000i64 {
            let film = i < 5_000;
            let rel = if film {
                format!("/Movies/Film {i}/Film {i}.mkv")
            } else {
                format!("/Shows/Show {}/S01E{:03}.mkv", (i - 5_000) / 50, i % 50 + 1)
            };
            tx.execute(
                "INSERT INTO files (source_id, path, size_bytes, added_at_ms, scanned_at_ms,
                                    oshash, fingerprint)
                 VALUES (?1, ?2, ?3, ?4, 1, ?5, ?5)",
                params![source, rel, 1_000_000 + i % 100, i, format!("{i:016x}")],
            )
            .unwrap();
            let file = tx.last_insert_rowid();
            let work = if film {
                i + 1
            } else {
                10_001 + (i - 5_000) / 50
            };
            tx.execute(
                "INSERT OR IGNORE INTO works (id, kind, title, created_at_ms, updated_at_ms)
                 VALUES (?1, ?2, ?3, 1, 1)",
                params![
                    work,
                    if film { "movie" } else { "show" },
                    format!("T {work}")
                ],
            )
            .unwrap();
            tx.execute(
                "INSERT INTO matches (file_id, work_id, confidence, state, decided_by,
                                      created_at_ms, updated_at_ms)
                 VALUES (?1, ?2, 0.9, 'auto', 'rule', 1, 1)",
                params![file, work],
            )
            .unwrap();
            let live = tx.last_insert_rowid();
            if !film {
                tx.execute(
                    "INSERT OR IGNORE INTO episodes (id, work_id, season_number, episode_number)
                     VALUES (?1, ?2, 1, ?3)",
                    params![i, work, i % 50 + 1],
                )
                .unwrap();
                tx.execute(
                    "INSERT INTO match_episodes (match_id, position, episode_id) VALUES (?1, 0, ?2)",
                    params![live, i],
                )
                .unwrap();
            }
        }
        tx.commit().unwrap();
    };
    let songs = |source: i64| {
        let mut sql = h.sql();
        let tx = sql.transaction().unwrap();
        for i in 0..10_000i64 {
            let (album, n) = (i / 10, i % 10 + 1);
            tx.execute(
                "INSERT INTO files (source_id, path, size_bytes, added_at_ms, scanned_at_ms,
                                    oshash, fingerprint)
                 VALUES (?1, ?2, ?3, ?4, 1, ?5, ?5)",
                params![
                    source,
                    format!("/Music/Ann/Album {album}/{n:02}.flac"),
                    2_000_000 + i % 100,
                    i,
                    format!("{:016x}", 1_000_000 + i)
                ],
            )
            .unwrap();
            let file = tx.last_insert_rowid();
            tx.execute(
                "INSERT OR IGNORE INTO music_albums (album_key, title, created_at_ms, updated_at_ms)
                 VALUES (?1, ?2, 1, 1)",
                params![
                    format!("dir:{source}:/Music/Ann/Album {album}|album {album}"),
                    format!("Album {album}")
                ],
            )
            .unwrap();
            tx.execute(
                "INSERT INTO music_tracks (file_id, album_id, title, track_number,
                                           tagged_size_bytes, tagged_at_ms)
                 VALUES (?1, (SELECT id FROM music_albums WHERE album_key = ?2), ?3, ?4, 1, 1)",
                params![
                    file,
                    format!("dir:{source}:/Music/Ann/Album {album}|album {album}"),
                    format!("Tune {i}"),
                    n
                ],
            )
            .unwrap();
        }
        tx.commit().unwrap();
    };
    let one = std::cell::RefCell::new(HashMap::<String, Duration>::new());
    let time = |label: &str, what: &str, f: &dyn Fn() -> usize| {
        let since = Instant::now();
        let n = f();
        let took = since.elapsed();
        println!("{label} {what}: {n} in {took:?}");
        let first = *one.borrow_mut().entry(what.to_owned()).or_insert(took);
        assert!(
            took < first * 8 + Duration::from_secs(2),
            "{label} {what}: {took:?} after {first:?}"
        );
        n
    };
    let measure = |label: &str| {
        let movies = time(label, "movies", &|| h.cat.movies().unwrap().len());
        assert_eq!(movies, 5_000);
        let shows = time(label, "shows", &|| h.cat.shows().unwrap().len());
        assert_eq!(shows, 100);
        let show = ItemRef::Show(10_001);
        let eps = time(label, "season", &|| h.cat.episodes(show).unwrap().len());
        assert_eq!(eps, 50);
        let tunes = time(label, "songs", &|| h.cat.music_tracks().unwrap().len());
        assert_eq!(tunes, 10_000);
        let found = time(label, "search", &|| {
            h.cat.search("tune", 100).unwrap().len()
        });
        assert_eq!(found, 100);
        time(label, "versions", &|| {
            h.cat.versions(ItemRef::Movie(77)).unwrap().len()
        });
        time(label, "other ways", &|| {
            let opener = h.opener();
            opener
                .open_file(smb, &path("Movies/Film 76/Film 76.mkv"))
                .is_ok()
                .into()
        });
    };
    fill(smb);
    songs(smb);
    measure("one source");
    fill(srv);
    songs(srv);
    measure("two sources");
    let movies = h.cat.movies().unwrap();
    assert!(
        movies
            .iter()
            .all(|m| m.version_count == 1 && m.source_id == srv)
    );
}

/// The server says what its files are, as `pa-remote` shows it: NFO files.
fn known(root: &Path) {
    for (rel, tag, title, id) in [
        (
            "Movies/Dune (2021)/Dune.2021.1080p.nfo",
            "movie",
            "Dune",
            438_631,
        ),
        ("Shows/Dark/tvshow.nfo", "tvshow", "Dark", 70_523),
    ] {
        let nfo = format!(
            "<{tag}><title>{title}</title><uniqueid type=\"tmdb\" default=\"true\">{id}</uniqueid></{tag}>"
        );
        std::fs::write(root.join(rel), nfo).unwrap();
    }
}

fn dune(source_id: i64) -> ServerTitle {
    ServerTitle {
        source_id,
        path: DUNE.into(),
        series: false,
        tmdb_id: Some(438_631),
    }
}

fn dark(source_id: i64) -> ServerTitle {
    ServerTitle {
        source_id,
        path: "Shows/Dark".into(),
        series: true,
        tmdb_id: None,
    }
}

/// BUG-415: the titles a server knows are in the library before a single
/// video is opened over the network; the others wait as ever.
#[test]
fn titles_a_server_knows_come_before_its_files_are_read() {
    let home = Home::new();
    let root = home.media();
    known(&root);
    home.add("kinolune", &root);
    let mut before = None;
    home.cat
        .scan(None, &CancelToken::new(), &mut |u| {
            // The first news of the library. With the usual order it would
            // bring «Heat» as well, which is recognized after the reading.
            assert!(u.error.is_none(), "{u:?}");
            let movies = home.cat.movies().unwrap();
            if before.is_none() && !movies.is_empty() {
                let titles: Vec<_> = movies.into_iter().map(|m| m.title).collect();
                before = Some((titles, home.episodes().len()));
            }
        })
        .unwrap();
    assert_eq!(before, Some((vec!["Dune".to_owned()], 2)));
    home.movie("Heat");
}

/// A title the scan has not reached: its folder alone is read, and the rest
/// of the library waits for the scan it is owed.
#[test]
fn one_title_of_a_server_comes_at_once() {
    let home = Home::new();
    let root = home.media();
    known(&root);
    let (id, _) = home.add("kinolune", &root);
    let wait = Duration::from_millis(100);

    let item = home.cat.bring_server_title(&dune(id), wait).unwrap();
    assert_eq!(item.unwrap().to_string(), home.movie("Dune").id.to_string());
    assert!(home.cat.shows().unwrap().is_empty(), "only that folder");
    let show = home.cat.bring_server_title(&dark(id), wait).unwrap();
    assert!(matches!(show, Some(ItemRef::Show(_))), "{show:?}");
    assert_eq!(home.episodes().len(), 2, "with its episodes");
    // One the server has not recognized itself.
    let heat = ServerTitle {
        path: HEAT.into(),
        tmdb_id: None,
        ..dune(id)
    };
    let item = home.cat.bring_server_title(&heat, wait).unwrap();
    assert_eq!(item.unwrap().to_string(), home.movie("Heat").id.to_string());
    assert_eq!(
        home.cat.sources_to_finish().unwrap(),
        [id],
        "a scan is owed"
    );

    // Gone from the server meanwhile: nothing, and no error.
    let gone = ServerTitle {
        path: "Movies/Gone (1999)/Gone.mkv".into(),
        tmdb_id: Some(1),
        ..dune(id)
    };
    assert_eq!(home.cat.bring_server_title(&gone, wait).unwrap(), None);
}

/// While a scan reads the files, a title it has brought opens at once, and
/// one it has not does not hang the app.
#[test]
fn a_running_scan_does_not_hold_the_titles() {
    let home = Home::new();
    let root = home.media();
    known(&root);
    let (id, _) = home.add("kinolune", &root);
    let mut asked = false;
    home.cat
        .scan(None, &CancelToken::new(), &mut |u| {
            assert!(u.error.is_none(), "{u:?}");
            if !asked && !home.cat.movies().unwrap().is_empty() {
                asked = true;
                let wait = Duration::from_millis(300);
                let start = Instant::now();
                let item = home.cat.bring_server_title(&dune(id), wait).unwrap();
                assert!(item.is_some() && start.elapsed() < wait);
                let heat = ServerTitle {
                    path: HEAT.into(),
                    tmdb_id: None,
                    ..dune(id)
                };
                assert_eq!(home.cat.bring_server_title(&heat, wait).unwrap(), None);
            }
        })
        .unwrap();
    assert!(asked);
}

/// BUG-901: the person said the film of a server is a series. The server
/// still names a film; its card opens the page the library has for the file.
#[test]
fn a_title_opens_when_the_library_calls_it_another_kind() {
    let home = Home::new();
    let root = home.media();
    known(&root);
    let (id, _) = home.add("kinolune", &root);
    home.scan();
    let wait = Duration::from_millis(100);
    home.cat
        .set_work_kind(home.movie("Heat").id, "anime")
        .unwrap();

    let heat = ServerTitle {
        path: HEAT.into(),
        tmdb_id: None,
        ..dune(id)
    };
    let item = home.cat.bring_server_title(&heat, wait).unwrap();
    let shows = home.cat.shows().unwrap();
    let show = shows.iter().find(|s| s.title == "Heat").unwrap();
    assert_eq!(item, Some(show.id));
    // The server's card of it would be a second one; the others stay.
    let titles = [heat, dune(id), dark(id)];
    assert_eq!(
        home.cat.of_another_kind(&titles).unwrap(),
        [true, false, false]
    );

    // The other way round: the folder of a show that is films here.
    home.cat.set_work_kind(show.id, "movie").unwrap();
    let series = ServerTitle {
        path: "Movies/Heat (1995)".into(),
        series: true,
        ..titles[0].clone()
    };
    let item = home.cat.bring_server_title(&series, wait).unwrap();
    assert_eq!(item, Some(home.movie("Heat").id));
    // A folder of several films is none of them, and no second card either.
    let all = ServerTitle {
        path: "Movies".into(),
        ..series
    };
    assert_eq!(home.cat.bring_server_title(&all, wait).unwrap(), None);
    assert_eq!(home.cat.of_another_kind(&[all]).unwrap(), [true]);
}
