// SPDX-License-Identifier: MPL-2.0
//! SYNC-027: a library one device has read and described is ready on the
//! next one: its files are not read and the providers not asked again. Over
//! a storage (a folder stands for the cloud) and over the home network.
//! Every film is invented.

#[path = "support/family.rs"]
mod family;

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, mpsc};
use std::time::Duration;

use pa_catalog::pa_metadata::anilist::{AniListClient, AniListConfig};
use pa_catalog::pa_metadata::cache::{CacheEntry, ProviderCache, SqliteCache};
use pa_catalog::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_catalog::pa_metadata::key::Keys;
use pa_catalog::pa_metadata::tmdb::{TmdbClient, TmdbConfig};
use pa_catalog::pa_sync::pages::LIBRARY;
use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::watch::{LibraryWatcher, WatchOptions, WatchReason};
use pa_catalog::{
    AnimeTitles, Catalog, Connector, Error, MetadataOptions, MetadataProviders, Source,
};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;
use pa_vfs::{ByteSource, DirEntry, ErrorKind, LocalFs, Metadata, Vfs, VfsError, VfsPath};

const FILMS: [&str; 3] = [
    "Copper Lantern (2014).mkv",
    "Marble Quay (2011).mkv",
    "Winter Signal (2013).mkv",
];

/// A share: counts what is opened, can be switched off.
#[derive(Debug, Clone)]
struct Share {
    root: PathBuf,
    opened: Arc<AtomicU64>,
    off: Arc<AtomicBool>,
}

impl Share {
    fn fs(&self) -> pa_vfs::Result<LocalFs> {
        if self.off.load(Ordering::SeqCst) {
            return Err(VfsError::new(ErrorKind::Unavailable, "switched off"));
        }
        LocalFs::new(&self.root)
    }
}

impl Vfs for Share {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.fs()?.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        self.fs()?.stat(path)
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        self.opened.fetch_add(1, Ordering::SeqCst);
        self.fs()?.open(path)
    }
}

impl Connector for Share {
    fn connect(&self, _source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        self.fs().map_err(|e| Error::Io(e.to_string()))?;
        Ok(Arc::new(self.clone()))
    }
}

/// TMDB for the three films; counts the questions.
#[derive(Default)]
struct Tmdb(AtomicU64);

impl HttpTransport for Tmdb {
    fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
        self.0.fetch_add(1, Ordering::SeqCst);
        let all: Vec<serde_json::Value> =
            FILMS.iter().enumerate().map(|(n, f)| film(n, f)).collect();
        let body = if r.path.ends_with("/search/movie") {
            let asked = format!("{r:?}").to_lowercase();
            let hit: Vec<_> = all
                .iter()
                .filter(|f| {
                    let title = f["title"].as_str().unwrap().to_lowercase();
                    title.split(' ').all(|w| asked.contains(w))
                })
                .collect();
            serde_json::json!({"page": 1, "results": hit, "total_results": hit.len()})
        } else {
            all.iter()
                .find(|f| r.path.ends_with(&format!("/movie/{}", f["id"])))
                .cloned()
                .unwrap_or_else(|| serde_json::json!({"id": 1, "translations": []}))
        };
        Ok(HttpResponse {
            status: 200,
            headers: vec![],
            body: body.to_string(),
        })
    }
    fn post_json(&self, _: &HttpRequest, _: &str) -> Result<HttpResponse, TransportError> {
        Err(TransportError("not here".into()))
    }
}

fn film(n: usize, file: &str) -> serde_json::Value {
    let (title, year) = file.trim_end_matches(").mkv").split_once(" (").unwrap();
    serde_json::json!({
        "id": 9001 + n, "title": title, "original_title": title, "original_language": "en",
        "release_date": format!("{year}-05-01"), "overview": format!("About {title}."),
        "images": {"posters": [], "backdrops": [], "logos": []},
        "poster_path": format!("/p{n}.jpg"), "popularity": 5.0, "vote_average": 7.0,
        "vote_count": 100, "runtime": 100, "genres": [],
    })
}

struct Device {
    id: &'static str,
    catalog: Arc<Catalog>,
    db: PathBuf,
    cache: PathBuf,
    share: Share,
    tmdb: Arc<Tmdb>,
    source: i64,
    _dir: tempfile::TempDir,
}

/// A device with the share as a source.
fn device(id: &'static str, films: &Path) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let (db, cache) = (dir.path().join("library.db"), dir.path().join("cache"));
    let catalog = Arc::new(Catalog::open(&db).unwrap());
    catalog.set_cloud_sync(true, id).unwrap();
    catalog.share_ready(&cache).unwrap();
    let share = Share {
        root: films.to_owned(),
        opened: Arc::default(),
        off: Arc::default(),
    };
    catalog.set_connector(Arc::new(share.clone()));
    let source = catalog
        .add_source(None, "smb", "Films", "smb://nas.test/films", None)
        .unwrap()
        .id;
    sql(&db, "UPDATE sources SET sync_id = 'the-nas'");
    Device {
        id,
        catalog,
        db,
        cache,
        share,
        tmdb: Arc::default(),
        source,
        _dir: dir,
    }
}

fn sql(db: &Path, text: &str) {
    pa_library::open(db).unwrap().execute_batch(text).unwrap();
}

fn key(epoch: u32) -> SealKey {
    SealKey::new("fam", epoch, &[u8::try_from(epoch).unwrap() + 3; 32])
}

impl Device {
    fn conn(&self) -> Connection {
        pa_library::open(&self.db).unwrap()
    }

    fn scan(&self) {
        self.catalog
            .scan(Some(self.source), &CancelToken::new(), &mut |_| {})
            .unwrap();
    }

    /// What FFmpeg would say: the test machine may have none.
    fn probed(&self) {
        sql(
            &self.db,
            "UPDATE files SET container = 'matroska', duration_ms = 6000000,
                 video_json = '{\"codec\":\"hevc\",\"width\":3840}', audio_langs = '[\"en\"]',
                 probed_at_ms = 1790000000000",
        );
    }

    fn describe(&self) {
        let cache = Arc::new(SqliteCache::open(&self.cache.join("provider-cache.sqlite")).unwrap());
        let clock = Arc::new(pa_catalog::pa_metadata::clock::SystemClock::default());
        let mut config = TmdbConfig::default();
        config.retry.max_retries = 0;
        let providers = MetadataProviders {
            tmdb: Some(Arc::new(TmdbClient::new(
                config,
                Keys::none().with_user_key(Some("test-key")),
                Arc::clone(&self.tmdb) as Arc<dyn HttpTransport>,
                cache,
                clock,
            ))),
            ..MetadataProviders::default()
        };
        let report = self
            .catalog
            .fetch_metadata(
                &providers,
                &MetadataOptions::default(),
                &CancelToken::new(),
                &mut |_, _| {},
            )
            .unwrap();
        assert_eq!(report.error, None);
    }

    fn round(&self, cloud: &dyn Vfs, key: &SealKey) {
        self.catalog.set_seal_key(Some(key.clone())).unwrap();
        let run = self
            .catalog
            .run_cloud_sync(self.id, family::trust(self.id), cloud)
            .unwrap();
        assert_eq!(run.status.last_error, None);
    }

    /// Days go by: what a provider said gets old.
    fn later(&self, days: u64) {
        let conn = Connection::open(self.cache.join("provider-cache.sqlite")).unwrap();
        conn.execute(
            "UPDATE provider_cache SET fetched_at = fetched_at - ?1, expires_at = expires_at - ?1",
            [i64::try_from(days * 24 * 3600).unwrap()],
        )
        .unwrap();
    }

    fn asked(&self) -> u64 {
        self.tmdb.0.load(Ordering::SeqCst)
    }

    fn opened(&self) -> u64 {
        self.share.opened.load(Ordering::SeqCst)
    }

    /// Title and description of every film on the shelves.
    fn shelves(&self) -> Vec<(String, Option<String>)> {
        let conn = self.conn();
        let mut stmt = conn
            .prepare(
                "SELECT w.title, w.overview
                 FROM works w WHERE EXISTS (SELECT 1 FROM matches m JOIN files f ON f.id = m.file_id
                                             WHERE m.work_id = w.id AND f.missing_since_ms IS NULL)
                 ORDER BY w.title",
            )
            .unwrap();
        let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        rows.map(Result::unwrap).collect()
    }

    fn known(&self) -> i64 {
        self.conn()
            .query_row(
                "SELECT count(*) FROM files WHERE oshash IS NOT NULL AND container = 'matroska'
                    AND missing_since_ms IS NULL",
                [],
                |r| r.get(0),
            )
            .unwrap()
    }
}

fn films() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    for (n, f) in FILMS.iter().enumerate() {
        write(dir.path(), f, n);
    }
    dir
}

fn write(dir: &Path, name: &str, n: usize) {
    let data: Vec<u8> = (0..200_000usize)
        .map(|i| ((i * (n + 7)) % 251) as u8)
        .collect();
    std::fs::write(dir.join(name), data).unwrap();
}

fn storage() -> (tempfile::TempDir, LocalFs) {
    let dir = tempfile::tempdir().unwrap();
    let fs = LocalFs::new(dir.path()).unwrap();
    (dir, fs)
}

/// A device that has read and described everything.
fn first(dir: &Path) -> Device {
    let d = device("laptop", dir);
    d.scan();
    d.probed();
    d.describe();
    assert!(d.opened() > 0 && d.asked() > 0);
    assert_eq!(d.shelves().len(), 3);
    assert!(d.shelves().iter().all(|(_, about)| about.is_some()));
    d
}

#[test]
fn the_next_device_reads_no_file_and_asks_nobody() {
    let (dir, (_c, cloud)) = (films(), storage());
    let pc = first(dir.path());
    pc.later(5);
    pc.round(&cloud, &key(1));

    // The computer is off: everything is in the cloud.
    let phone = device("phone", dir.path());
    phone.round(&cloud, &key(1));
    phone.scan();
    assert_eq!(phone.opened(), 0, "a file was read again");
    assert_eq!(phone.known(), 3);
    phone.describe();
    assert_eq!(phone.asked(), 0, "a provider was asked again");
    assert_eq!(phone.shelves(), pc.shelves());

    // What the phone took it does not write again.
    phone.round(&cloud, &key(1));
    assert_eq!(LIBRARY.list(&cloud).unwrap().len(), 1);
    // Nothing of it can be read in the cloud.
    let file = _c.path().join(".kinolune/state/laptop.library");
    let text = std::fs::read_to_string(file).unwrap();
    assert!(!text.contains("Copper") && !text.contains("matroska"));
}

#[test]
fn the_films_are_there_before_the_share_answers() {
    let (dir, (_c, cloud)) = (films(), storage());
    let pc = first(dir.path());
    pc.round(&cloud, &key(1));
    let phone = device("phone", dir.path());
    phone.share.off.store(true, Ordering::SeqCst);
    phone.round(&cloud, &key(1));
    phone.scan();
    phone.describe();
    assert_eq!(phone.shelves(), pc.shelves());
    assert_eq!((phone.asked(), phone.opened()), (0, 0));

    // It answers: what changed meanwhile is corrected, only that is read.
    std::fs::remove_file(dir.path().join(FILMS[0])).unwrap();
    write(dir.path(), "Quiet Harbor (2019).mkv", 9);
    phone.share.off.store(false, Ordering::SeqCst);
    phone.scan();
    let titles: Vec<String> = phone.shelves().into_iter().map(|s| s.0).collect();
    assert_eq!(titles, ["Marble Quay", "Quiet Harbor", "Winter Signal"]);
    assert!(phone.opened() > 0);
    assert_eq!(phone.known(), 2);
}

#[test]
fn a_file_that_is_another_one_by_now_is_read() {
    let (dir, (_c, cloud)) = (films(), storage());
    let pc = first(dir.path());
    pc.round(&cloud, &key(1));
    let path = dir.path().join(FILMS[1]);
    std::fs::write(&path, vec![5u8; 300_000]).unwrap();
    let phone = device("phone", dir.path());
    phone.round(&cloud, &key(1));
    phone.scan();
    assert!(phone.opened() > 0);
    assert_eq!(phone.known(), 2);
}

#[test]
fn a_device_that_leaves_takes_nothing_with_it() {
    let (dir, (c, cloud)) = (films(), storage());
    let pc = first(dir.path());
    pc.round(&cloud, &key(1));
    let phone = device("phone", dir.path());
    phone.round(&cloud, &key(1));
    phone.scan();
    phone.describe();
    // Another key of the family and the file of the computer is gone: the
    // phone writes all it knows.
    std::fs::remove_file(c.path().join(".kinolune/state/laptop.library")).unwrap();
    phone.round(&cloud, &key(2));
    let tv = device("tv", dir.path());
    tv.round(&cloud, &key(2));
    tv.scan();
    tv.describe();
    assert_eq!((tv.opened(), tv.asked()), (0, 0));
    assert_eq!(tv.shelves(), pc.shelves());
}

#[test]
fn personal_media_and_answers_under_an_own_key_stay() {
    let (dir, (_c, cloud)) = (films(), storage());
    let pc = first(dir.path());
    sql(&pc.db, "UPDATE sources SET content_type = 'personal'");
    let cache = SqliteCache::open(&pc.cache.join("provider-cache.sqlite")).unwrap();
    let entry = CacheEntry {
        body: "{\"secret\":1}".into(),
        fetched_at: 1_798_000_000,
        expires_at: 4_000_000_000,
    };
    cache.put("tvdb", "tvdb:/series/1", &entry).unwrap();
    cache.put("anidb", "anidb:/anime/1", &entry).unwrap();
    pc.round(&cloud, &key(1));
    let pages = LIBRARY.read(&cloud, &key(1), "laptop", None).unwrap().pages;
    let all: String = pages
        .iter()
        .map(|p| std::str::from_utf8(p).unwrap())
        .collect();
    assert!(all.contains("tmdb:"));
    for hidden in ["secret", "matroska", ".mkv"] {
        assert!(!all.contains(hidden), "{hidden}");
    }
}

#[test]
fn a_cut_off_file_goes_on_and_a_lost_cache_is_taken_again() {
    let (dir, (c, cloud)) = (films(), storage());
    let pc = first(dir.path());
    pc.round(&cloud, &key(1));
    let file = c.path().join(".kinolune/state/laptop.library");
    let whole = std::fs::read(&file).unwrap();
    std::fs::write(&file, &whole[..whole.len() - 40]).unwrap();
    let phone = device("phone", dir.path());
    phone.round(&cloud, &key(1));
    std::fs::write(&file, &whole).unwrap();
    phone.round(&cloud, &key(1));
    // The system emptied the cache.
    std::fs::remove_dir_all(&phone.cache).unwrap();
    phone.catalog.share_ready(&phone.cache).unwrap();
    phone.round(&cloud, &key(1));
    phone.scan();
    phone.describe();
    assert_eq!((phone.opened(), phone.asked()), (0, 0));

    // The own file is another one than noted: written anew, whole.
    std::fs::write(&file, &whole[..200]).unwrap();
    pc.round(&cloud, &key(1));
    let r = LIBRARY.read(&cloud, &key(1), "laptop", None).unwrap();
    assert_eq!(r.broken, 0);
    assert!(!r.pages.is_empty());
}

/// Passes the messages of the home network until nobody has anything to say.
fn talk(from: &Device, to: &Device) -> usize {
    let mut way: Vec<(bool, String)> = Vec::new();
    way.extend(
        from.catalog
            .chat_hello()
            .unwrap()
            .into_iter()
            .map(|b| (true, b)),
    );
    way.extend(
        to.catalog
            .chat_hello()
            .unwrap()
            .into_iter()
            .map(|b| (false, b)),
    );
    let mut n = 0;
    while let Some((to_second, body)) = (!way.is_empty()).then(|| way.remove(0)) {
        n += 1;
        assert!(n < 500 && body.len() <= pa_catalog::pa_sync::chat::MAX_BODY_LEN);
        let d = if to_second { to } else { from };
        way.extend(
            d.catalog
                .chat_receive(&body)
                .unwrap()
                .into_iter()
                .map(|b| (!to_second, b)),
        );
    }
    n
}

#[test]
fn over_the_home_network_without_a_cloud() {
    let dir = films();
    let pc = first(dir.path());
    // A big library: many deliveries.
    let cache = SqliteCache::open(&pc.cache.join("provider-cache.sqlite")).unwrap();
    for n in 0..3000u32 {
        let entry = CacheEntry {
            body: format!(
                "{{\"n\":{n},\"text\":\"{}\"}}",
                format!("{:x}", n.wrapping_mul(2_654_435_761)).repeat(60)
            ),
            fetched_at: 1_798_000_000,
            expires_at: 4_000_000_000,
        };
        cache
            .put("tmdb", &format!("tmdb:/movie/{n}?language=uk"), &entry)
            .unwrap();
    }
    let phone = device("phone", dir.path());
    talk(&pc, &phone);
    phone.scan();
    phone.describe();
    assert_eq!((phone.opened(), phone.asked()), (0, 0));
    assert_eq!(phone.shelves(), pc.shelves());
    let taken = SqliteCache::open(&phone.cache.join("provider-cache.sqlite")).unwrap();
    assert!(taken.stamp().unwrap().0 >= 3000);
    // The same on both: they compare and have nothing to ask.
    assert_eq!(talk(&pc, &phone), 2);
}

/// BUG-725: a library that came after the scan of a source out of reach was
/// laid out without a word: the shelves stayed empty, without posters.
#[test]
fn a_library_that_comes_after_the_scan_is_told_of() {
    let (dir, (_c, cloud)) = (films(), storage());
    let phone = device("phone", dir.path());
    phone.share.off.store(true, Ordering::SeqCst);
    phone.scan();
    assert!(phone.shelves().is_empty());
    // The watcher has nothing to scan.
    sql(&phone.db, "UPDATE sources SET auto_scan = 0");
    let (tx, events) = mpsc::channel();
    let watcher = LibraryWatcher::start(
        Arc::clone(&phone.catalog),
        WatchOptions::default(),
        Box::new(move |e| {
            let _ = tx.send(e);
        }),
    )
    .unwrap();

    let pc = first(dir.path());
    pc.round(&cloud, &key(1));
    assert!(
        !pc.catalog.take_ready_shown(),
        "nothing new on the computer"
    );
    phone.round(&cloud, &key(1));
    assert_eq!(phone.shelves().len(), 3);
    assert!(phone.catalog.take_ready_shown());
    let event = events.recv_timeout(Duration::from_secs(10)).unwrap();
    assert_eq!((event.source_id, event.full), (phone.source, false));
    assert_eq!((event.reason, event.report.added), (WatchReason::Ready, 3));
    assert!(event.may_have_changed());
    watcher.stop();

    // Once: the next round brings nothing.
    phone.round(&cloud, &key(1));
    assert!(!phone.catalog.take_ready_shown());
    assert!(phone.catalog.take_ready_undescribed().is_empty());
}

/// BUG-725: the same over the home network.
#[test]
fn a_library_from_the_home_network_is_told_of() {
    let dir = films();
    let pc = first(dir.path());
    let phone = device("phone", dir.path());
    phone.share.off.store(true, Ordering::SeqCst);
    phone.scan();
    talk(&pc, &phone);
    assert_eq!(phone.shelves().len(), 3);
    assert!(phone.catalog.take_ready_shown());
    let new = phone.catalog.take_ready_undescribed();
    assert_eq!(new.into_iter().collect::<Vec<_>>(), [(phone.source, 3)]);
    assert!(!pc.catalog.take_ready_shown());
}

/// BUG-725: a library that came in parts stayed at its first part until the
/// source could be reached.
#[test]
fn the_rest_of_a_library_comes_while_the_share_is_away() {
    let (dir, (_c, cloud)) = (films(), storage());
    std::fs::remove_file(dir.path().join(FILMS[2])).unwrap();
    let pc = device("laptop", dir.path());
    let more = |name: &str, n: usize| {
        write(dir.path(), name, n);
        pc.scan();
        pc.probed();
        pc.round(&cloud, &key(1));
    };
    pc.scan();
    pc.probed();
    pc.round(&cloud, &key(1));
    let phone = device("phone", dir.path());
    phone.share.off.store(true, Ordering::SeqCst);
    phone.round(&cloud, &key(1));
    phone.scan();
    assert_eq!(phone.shelves().len(), 2);
    assert!(phone.catalog.take_ready_shown());

    more(FILMS[2], 2);
    phone.round(&cloud, &key(1));
    assert_eq!(phone.shelves().len(), 3);
    assert!(phone.catalog.take_ready_shown());

    // Not in a source that is out of the library by now.
    sql(&phone.db, "UPDATE sources SET scan_into_library = 0");
    more("Quiet Harbor (2019).mkv", 9);
    phone.round(&cloud, &key(1));
    assert!(!phone.catalog.take_ready_shown());

    // The share answers: from then on it says itself what is there.
    sql(&phone.db, "UPDATE sources SET scan_into_library = 1");
    phone.share.off.store(false, Ordering::SeqCst);
    phone.scan();
    assert_eq!(phone.shelves().len(), 4);
    phone.share.off.store(true, Ordering::SeqCst);
    more("Amber Ferry (2016).mkv", 11);
    phone.round(&cloud, &key(1));
    assert_eq!(phone.shelves().len(), 4);
}

/// Episodes that say nothing but a number and a name.
const LESSONS: [&str; 3] = [
    "01 The Lesson Begins.m4v",
    "02 Enter the Rival.m4v",
    "03 Final Bell.m4v",
];

/// (kind, title, files) of every work on the shelves.
fn works(device: &Device) -> Vec<(String, String, i64)> {
    let conn = device.conn();
    let mut stmt = conn
        .prepare(
            "SELECT w.kind, w.title, count(*) FROM works w
             JOIN matches m ON m.work_id = w.id GROUP BY w.id ORDER BY w.title",
        )
        .unwrap();
    let rows = stmt
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
        .unwrap();
    rows.map(Result::unwrap).collect()
}

fn lessons() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    let season = dir.path().join("Night Teacher Mori/Season 1");
    std::fs::create_dir_all(&season).unwrap();
    for (n, f) in LESSONS.iter().enumerate() {
        write(&season, f, n);
    }
    dir
}

/// BUG-906: a show whose files have only numbers was films on the device
/// that got the library ready: each file was looked at without its folder.
#[test]
fn a_show_of_numbered_files_is_a_show_on_the_next_device() {
    let (dir, (_c, cloud)) = (lessons(), storage());
    let show = vec![("show".to_owned(), "Night Teacher Mori".to_owned(), 3)];
    let pc = device("laptop", dir.path());
    pc.scan();
    pc.probed();
    assert_eq!(works(&pc), show);
    pc.round(&cloud, &key(1));

    let tv = device("tv", dir.path());
    tv.share.off.store(true, Ordering::SeqCst);
    tv.round(&cloud, &key(1));
    assert_eq!(works(&tv), show);
    tv.share.off.store(false, Ordering::SeqCst);
    tv.scan();
    assert_eq!(works(&tv), show);
}

/// BUG-906: the list came in parts, and one numbered file alone is a film.
/// The scan that could put it right was stopped: the next one does.
#[test]
fn a_stopped_scan_leaves_the_review_to_the_next_one() {
    let (dir, (_c, cloud)) = (lessons(), storage());
    let season = dir.path().join("Night Teacher Mori/Season 1");
    let aside = tempfile::tempdir().unwrap();
    for f in &LESSONS[1..] {
        std::fs::rename(season.join(f), aside.path().join(f)).unwrap();
    }
    let pc = device("laptop", dir.path());
    pc.scan();
    pc.probed();
    pc.round(&cloud, &key(1));
    let tv = device("tv", dir.path());
    tv.share.off.store(true, Ordering::SeqCst);
    tv.round(&cloud, &key(1));
    assert_eq!(works(&tv)[0].0, "movie");

    for f in &LESSONS[1..] {
        std::fs::rename(aside.path().join(f), season.join(f)).unwrap();
    }
    tv.share.off.store(false, Ordering::SeqCst);
    let stop = CancelToken::new();
    tv.catalog
        .scan(Some(tv.source), &stop, &mut |u| {
            if u.phase == pa_catalog::ScanPhase::Analyzing {
                stop.cancel();
            }
        })
        .unwrap();
    tv.scan();
    assert_eq!(
        works(&tv),
        [("show".to_owned(), "Night Teacher Mori".to_owned(), 3)]
    );
    assert!(tv.catalog.sources_to_review().unwrap().is_empty());

    // Decided by an older version: a scan is due, and puts it right.
    sql(&tv.db, "UPDATE parse_results SET parser_version = '0.4.6'");
    assert_eq!(tv.catalog.sources_to_review().unwrap(), [tv.source]);
    tv.scan();
    assert!(tv.catalog.sources_to_review().unwrap().is_empty());
}

/// Recognition of every film fails until [`RELEASE`].
const HOLD: &str = "CREATE TRIGGER held BEFORE INSERT ON matches
    BEGIN SELECT RAISE(ABORT, 'held'); END";
const RELEASE: &str = "DROP TRIGGER held";

/// A phone whose films were laid out, but not recognized: the library was
/// held. The share is away.
fn half_laid(films: &Path, cloud: &LocalFs) -> Device {
    first(films).round(cloud, &key(1));
    let phone = device("phone", films);
    phone.share.off.store(true, Ordering::SeqCst);
    sql(&phone.db, HOLD);
    phone.round(cloud, &key(1));
    let files: i64 = phone
        .conn()
        .query_row("SELECT count(*) FROM files", [], |r| r.get(0))
        .unwrap();
    assert_eq!((files, phone.shelves().len()), (3, 0));
    assert!(!phone.catalog.take_ready_shown());
    sql(&phone.db, RELEASE);
    phone
}

/// BUG-725: films laid out while the library was held are recognized in the
/// next round, though it brings no new file.
#[test]
fn films_that_were_not_recognized_are_shown_by_the_next_round() {
    let (dir, (_c, cloud)) = (films(), storage());
    let phone = half_laid(dir.path(), &cloud);
    phone.round(&cloud, &key(1));
    assert_eq!(phone.shelves().len(), 3);
    assert!(phone.catalog.take_ready_shown());
    let new = phone.catalog.take_ready_undescribed();
    assert_eq!(new.into_iter().collect::<Vec<_>>(), [(phone.source, 3)]);

    phone.round(&cloud, &key(1));
    assert!(!phone.catalog.take_ready_shown());
}

/// BUG-725: the same by a scan after a restart, while the share is away.
#[test]
fn films_that_were_not_recognized_are_shown_by_a_scan_after_a_restart() {
    let (dir, (_c, cloud)) = (films(), storage());
    let mut phone = half_laid(dir.path(), &cloud);
    phone.catalog = Arc::new(Catalog::open(&phone.db).unwrap());
    phone.catalog.share_ready(&phone.cache).unwrap();
    phone.catalog.set_connector(Arc::new(phone.share.clone()));
    phone.scan();
    assert_eq!(phone.shelves().len(), 3);
}

/// AniList with one show: how often it is asked by number and by name.
#[derive(Default)]
struct AniList {
    by_id: AtomicU64,
    by_name: AtomicU64,
}

impl HttpTransport for AniList {
    fn get(&self, _: &HttpRequest) -> Result<HttpResponse, TransportError> {
        Err(TransportError("not here".into()))
    }
    fn post_json(&self, _: &HttpRequest, body: &str) -> Result<HttpResponse, TransportError> {
        let media = serde_json::json!({
            "id": 700_001, "idMal": 600_001, "format": "TV", "episodes": 2, "isAdult": false,
            "title": {"romaji": "Kitsune Relay", "english": "Fox Relay", "native": null},
            "synonyms": [], "startDate": {"year": 2018, "month": 4, "day": 1},
            "description": "Foxes run.", "status": "FINISHED",
        });
        let asked: serde_json::Value = serde_json::from_str(body).unwrap();
        let data = if asked["variables"]["id"].is_null() {
            self.by_name.fetch_add(1, Ordering::SeqCst);
            serde_json::json!({"Page": {"media": [media]}})
        } else {
            self.by_id.fetch_add(1, Ordering::SeqCst);
            serde_json::json!({"Media": media})
        };
        Ok(HttpResponse {
            status: 200,
            headers: vec![],
            body: serde_json::json!({"data": data}).to_string(),
        })
    }
}

/// A run with AniList alone; `database`: the anime database is on the device.
fn describe_anime(device: &Device, database: bool) -> Arc<AniList> {
    let anilist = Arc::new(AniList::default());
    let entry = serde_json::from_value(serde_json::json!({
        "anidb": 70_001, "anilist": 700_001, "mal": 600_001, "title": "Kitsune Relay",
        "type": "TV", "episodes": 2, "year": 2018, "synonyms": ["Лисья эстафета"],
    }))
    .unwrap();
    let cache = SqliteCache::open(&device.cache.join("provider-cache.sqlite")).unwrap();
    let providers = MetadataProviders {
        anilist: Some(Arc::new(AniListClient::new(
            AniListConfig::default(),
            Arc::clone(&anilist) as Arc<dyn HttpTransport>,
            Arc::new(cache),
            Arc::new(pa_catalog::pa_metadata::clock::SystemClock::default()),
        ))),
        anime_titles: database.then(|| Arc::new(AnimeTitles::new(vec![entry]))),
        ..MetadataProviders::default()
    };
    device
        .catalog
        .fetch_metadata(
            &providers,
            &MetadataOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    anilist
}

/// BUG-902: an Apple TV knew no anime database and asked AniList by name for
/// what the phone had asked by number: every title waited for its turn.
#[test]
fn the_next_device_with_the_anime_database_asks_anilist_nothing() {
    let (dir, (_c, cloud)) = (tempfile::tempdir().unwrap(), storage());
    let show = dir.path().join("Anime/Лисья эстафета");
    std::fs::create_dir_all(&show).unwrap();
    write(&show, "Лисья эстафета - 01.mkv", 1);
    write(&show, "Лисья эстафета - 02.mkv", 2);
    let phone = device("phone", dir.path());
    phone.scan();
    phone.probed();
    sql(&phone.db, "UPDATE works SET kind = 'anime'");
    let asked = describe_anime(&phone, true);
    assert_eq!(asked.by_name.load(Ordering::SeqCst), 0);
    assert!(asked.by_id.load(Ordering::SeqCst) > 0);
    phone.round(&cloud, &key(1));

    for (name, database) in [("tv", true), ("laptop", false)] {
        let tv = device(name, dir.path());
        tv.round(&cloud, &key(1));
        tv.scan();
        sql(&tv.db, "UPDATE works SET kind = 'anime'");
        let asked = describe_anime(&tv, database);
        let questions = asked.by_id.load(Ordering::SeqCst) + asked.by_name.load(Ordering::SeqCst);
        if database {
            assert_eq!(questions, 0, "AniList was asked again");
            assert_eq!(tv.shelves(), phone.shelves());
        } else {
            assert!(questions > 0, "then the database would not be needed");
        }
    }
}
