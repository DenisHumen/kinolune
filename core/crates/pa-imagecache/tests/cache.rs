// SPDX-License-Identifier: MPL-2.0
//! Behaviour of the disk image cache with a scripted fetcher (no network).

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_imagecache::{CacheOptions, Error, FetchError, Fetched, ImageCache, ImageFetcher};

const POSTER: &str = "https://image.tmdb.org/t/p/w500/poster.jpg";

fn jpeg(len: usize) -> Vec<u8> {
    let mut v = vec![0xFF, 0xD8, 0xFF, 0xE0];
    v.resize(len.max(4), 0x11);
    v
}

/// Serves `len`-byte JPEGs for every URL, counts requests per URL, can go
/// offline and can answer with custom bodies.
#[derive(Default)]
struct Fake {
    offline: AtomicBool,
    len: AtomicUsize,
    calls: Mutex<HashMap<String, usize>>,
    bodies: Mutex<HashMap<String, (u16, Vec<u8>)>>,
}

impl Fake {
    fn new(len: usize) -> Arc<Self> {
        let f = Arc::new(Self::default());
        f.len.store(len, Ordering::SeqCst);
        f
    }
    fn calls(&self, url: &str) -> usize {
        self.calls.lock().unwrap().get(url).copied().unwrap_or(0)
    }
    fn total_calls(&self) -> usize {
        self.calls.lock().unwrap().values().sum()
    }
}

impl ImageFetcher for Fake {
    fn fetch(&self, url: &str) -> Result<Fetched, FetchError> {
        *self
            .calls
            .lock()
            .unwrap()
            .entry(url.to_owned())
            .or_default() += 1;
        if self.offline.load(Ordering::SeqCst) {
            return Err(FetchError("host not found".into()));
        }
        if let Some((status, body)) = self.bodies.lock().unwrap().get(url) {
            return Ok(Fetched {
                status: *status,
                body: body.clone(),
            });
        }
        Ok(Fetched {
            status: 200,
            body: jpeg(self.len.load(Ordering::SeqCst)),
        })
    }
}

fn options(max_bytes: u64) -> CacheOptions {
    CacheOptions {
        max_bytes,
        ..CacheOptions::default()
    }
}

#[test]
fn downloads_once_and_serves_from_disk() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(1000);
    let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
    let a = cache.get(POSTER, None).unwrap();
    let b = cache.get(POSTER, None).unwrap();
    assert_eq!(a, b);
    assert!(a.starts_with(dir.path()));
    assert_eq!(std::fs::read(&a).unwrap(), jpeg(1000));
    assert_eq!(fake.calls(POSTER), 1);
    assert_eq!(cache.usage().files, 1);
    assert_eq!(cache.usage().bytes, 1000);
}

#[test]
fn asks_tmdb_for_the_size_on_screen() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(100);
    let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
    cache.get(POSTER, Some(240)).unwrap();
    assert_eq!(fake.calls("https://image.tmdb.org/t/p/w342/poster.jpg"), 1);
    assert_eq!(fake.calls(POSTER), 0);
}

#[test]
fn size_limit_evicts_least_recently_used() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(1000);
    let cache = ImageCache::open(dir.path(), options(5000), fake.clone()).unwrap();
    let url = |i: usize| format!("https://example.org/{i}.jpg");
    for i in 0..5 {
        cache.get(&url(i), None).unwrap();
        // Distinct access times.
        std::thread::sleep(Duration::from_millis(3));
    }
    assert_eq!(cache.usage().bytes, 5000);
    // Use 0 again: 1 is now the least recently used.
    cache.get(&url(0), None).unwrap();
    std::thread::sleep(Duration::from_millis(3));
    cache.get(&url(5), None).unwrap();
    let usage = cache.usage();
    assert!(usage.bytes <= 5000, "{usage:?}");
    // Down to 90 % of the limit: two files went (1 and 2).
    assert_eq!(usage.files, 4);
    assert!(cache.cached(&url(0), None).is_some());
    assert!(cache.cached(&url(1), None).is_none());
    assert!(cache.cached(&url(2), None).is_none());
    assert!(cache.cached(&url(5), None).is_some());
    let on_disk = std::fs::read_dir(dir.path()).unwrap().count();
    assert_eq!(on_disk, 4);
}

#[test]
fn limit_holds_for_many_images() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(700);
    let cache = ImageCache::open(dir.path(), options(50_000), fake.clone()).unwrap();
    for i in 0..1000 {
        cache
            .get(&format!("https://example.org/p{i}.jpg"), None)
            .unwrap();
        assert!(cache.usage().bytes <= 50_000);
    }
    let disk: u64 = std::fs::read_dir(dir.path())
        .unwrap()
        .map(|e| e.unwrap().metadata().unwrap().len())
        .sum();
    assert_eq!(disk, cache.usage().bytes);
    // Lowering the limit evicts at once.
    cache.set_max_bytes(10_000);
    assert!(cache.usage().bytes <= 10_000);
}

#[test]
fn offline_serves_cached_copies_of_any_size() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(100);
    let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
    let full = cache.get(POSTER, None).unwrap();
    fake.offline.store(true, Ordering::SeqCst);
    // A smaller variant was never downloaded: the full size stands in.
    assert_eq!(cache.get(POSTER, Some(150)).unwrap(), full);
    assert_eq!(cache.cached(POSTER, Some(150)), Some(full));
    // Nothing cached at all: an offline error.
    let err = cache.get("https://example.org/none.jpg", None).unwrap_err();
    assert!(matches!(err, Error::Offline(_)), "{err:?}");
    assert_eq!(cache.cached("https://example.org/none.jpg", None), None);
}

#[test]
fn survives_restart_and_purge() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(100);
    let path = {
        let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
        cache.get(POSTER, None).unwrap()
    };
    // A leftover of an interrupted download is removed on open.
    std::fs::write(dir.path().join("0123.tmp1-1"), b"x").unwrap();
    let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
    assert_eq!(cache.cached(POSTER, None), Some(path.clone()));
    assert!(!dir.path().join("0123.tmp1-1").exists());
    assert_eq!(fake.calls(POSTER), 1);
    // The OS purged the cache directory (tvOS Caches): downloaded again.
    std::fs::remove_dir_all(dir.path()).unwrap();
    assert_eq!(cache.cached(POSTER, None), None);
    let again = cache.get(POSTER, None).unwrap();
    assert!(again.is_file());
    assert_eq!(fake.calls(POSTER), 2);
    assert_eq!(cache.usage().files, 1);
}

/// BUG-610: the phone lost its power right after the download, the name is
/// there and the bytes are not.
#[test]
fn a_file_without_its_bytes_is_downloaded_again() {
    for lost in [Vec::new(), vec![0; 100]] {
        let dir = tempfile::tempdir().unwrap();
        let fake = Fake::new(100);
        let path = ImageCache::open(dir.path(), options(1 << 20), fake.clone())
            .unwrap()
            .get(POSTER, None)
            .unwrap();
        std::fs::write(&path, &lost).unwrap();
        let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
        assert_eq!(cache.cached(POSTER, None), None);
        let again = cache.get(POSTER, None).unwrap();
        assert_eq!(std::fs::read(&again).unwrap(), jpeg(100));
        assert_eq!(cache.cached(POSTER, None), Some(again));
        assert_eq!(fake.calls(POSTER), 2);
        assert_eq!(cache.usage().files, 1);
        assert_eq!(cache.usage().bytes, 100);
    }
}

#[test]
fn expired_files_are_fetched_again() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(100);
    let opts = CacheOptions {
        max_bytes: 1 << 20,
        max_age: Duration::ZERO,
    };
    let cache = ImageCache::open(dir.path(), opts, fake.clone()).unwrap();
    cache.get(POSTER, None).unwrap();
    // Age is counted in whole seconds.
    std::thread::sleep(Duration::from_millis(1100));
    assert_eq!(cache.cached(POSTER, None), None);
    cache.get(POSTER, None).unwrap();
    assert_eq!(fake.calls(POSTER), 2);
    // Expired and offline: nothing is served.
    std::thread::sleep(Duration::from_millis(1100));
    fake.offline.store(true, Ordering::SeqCst);
    assert!(cache.get(POSTER, None).is_err());
    drop(cache);
    // Expired files go on open.
    let cache = ImageCache::open(dir.path(), opts, fake.clone()).unwrap();
    assert_eq!(cache.usage().files, 0);
    assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 0);
}

#[test]
fn rejects_errors_and_non_images() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(100);
    let html = "https://example.org/page.jpg";
    let gone = "https://example.org/gone.jpg";
    fake.bodies
        .lock()
        .unwrap()
        .insert(html.into(), (200, b"<html>blocked</html>".to_vec()));
    fake.bodies
        .lock()
        .unwrap()
        .insert(gone.into(), (404, b"not found".to_vec()));
    let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
    assert!(matches!(cache.get(html, None), Err(Error::NotImage)));
    assert!(matches!(cache.get(gone, None), Err(Error::Status(404))));
    assert!(matches!(
        cache.get("ftp://example.org/x.jpg", None),
        Err(Error::Unsupported)
    ));
    assert_eq!(cache.usage().files, 0);
}

#[test]
fn local_art_is_not_copied() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(100);
    let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
    assert_eq!(
        cache
            .get("/media/Movie (2020)/poster.jpg", Some(200))
            .unwrap(),
        std::path::PathBuf::from("/media/Movie (2020)/poster.jpg")
    );
    assert_eq!(
        cache.cached("file:///media/a%20b/fanart.jpg", None),
        Some(std::path::PathBuf::from("/media/a b/fanart.jpg"))
    );
    assert_eq!(fake.total_calls(), 0);
    assert_eq!(cache.usage().files, 0);
}

#[test]
fn concurrent_requests_download_once() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(100);
    let cache = Arc::new(ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap());
    let threads: Vec<_> = (0..8)
        .map(|_| {
            let cache = Arc::clone(&cache);
            std::thread::spawn(move || cache.get(POSTER, None).unwrap())
        })
        .collect();
    let paths: Vec<_> = threads.into_iter().map(|t| t.join().unwrap()).collect();
    assert!(paths.windows(2).all(|w| w[0] == w[1]));
    assert_eq!(fake.calls(POSTER), 1);
}

#[test]
fn clear_removes_everything() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(100);
    let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
    cache.get(POSTER, None).unwrap();
    cache.get("https://example.org/x.png", None).unwrap();
    cache.clear().unwrap();
    assert_eq!(cache.usage().bytes, 0);
    assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 0);
}

/// BUG-735: one file that cannot be deleted does not keep the others.
#[test]
fn clear_goes_on_after_an_error() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(100);
    let cache = ImageCache::open(dir.path(), options(1 << 20), fake.clone()).unwrap();
    let paths: Vec<_> = (0..8)
        .map(|i| {
            cache
                .get(&format!("https://example.org/{i}.jpg"), None)
                .unwrap()
        })
        .collect();
    // A directory in place of the file: deleting it as a file fails.
    std::fs::remove_file(&paths[3]).unwrap();
    std::fs::create_dir(&paths[3]).unwrap();
    assert!(matches!(cache.clear(), Err(Error::Io(_))));
    assert_eq!(cache.usage().bytes, 0);
    assert_eq!(cache.usage().files, 0);
    let left: Vec<_> = std::fs::read_dir(dir.path())
        .unwrap()
        .map(|e| e.unwrap().path())
        .collect();
    assert_eq!(left, [paths[3].clone()]);
}

// --- A picture over the whole screen (BUG-260) -------------------------------

const BACKDROP: &str = "https://image.tmdb.org/t/p/w1280/b.jpg";
const ORIGINAL: &str = "https://image.tmdb.org/t/p/original/b.jpg";

/// A real JPEG, `width` x `width / 16`: left half dark, right half light.
fn picture(width: u16) -> Vec<u8> {
    let height = width / 16;
    let pixels: Vec<u8> = (0..height)
        .flat_map(|_| 0..width)
        .flat_map(|x| if x < width / 2 { [20; 3] } else { [220; 3] })
        .collect();
    let mut out = Vec::new();
    jpeg_encoder::Encoder::new(&mut out, 90)
        .encode(&pixels, width, height, jpeg_encoder::ColorType::Rgb)
        .unwrap();
    out
}

/// Width in the frame header of a JPEG.
fn width_of(path: &std::path::Path) -> u16 {
    let b = std::fs::read(path).unwrap();
    let mut i = 2;
    while !matches!(b[i + 1], 0xC0..=0xC2) {
        i += 2 + usize::from(u16::from_be_bytes([b[i + 2], b[i + 3]]));
    }
    u16::from_be_bytes([b[i + 7], b[i + 8]])
}

/// TMDB with one backdrop of `original` pixels in every size.
fn tmdb(original: u16) -> Arc<Fake> {
    let fake = Fake::new(100);
    let mut bodies = fake.bodies.lock().unwrap();
    for w in [300u16, 780, 1280] {
        bodies.insert(
            format!("https://image.tmdb.org/t/p/w{w}/b.jpg"),
            (200, picture(w)),
        );
    }
    bodies.insert(ORIGINAL.into(), (200, picture(original)));
    drop(bodies);
    fake
}

fn open(dir: &tempfile::TempDir, fake: &Arc<Fake>) -> ImageCache {
    ImageCache::open(dir.path(), options(1 << 30), fake.clone()).unwrap()
}

#[test]
fn each_screen_downloads_what_it_needs_once() {
    // Screen, what is asked for, the width of what stays on disk.
    for (screen, url, width) in [
        (1280, BACKDROP, 1280),
        (1920, ORIGINAL, 1920),
        (2560, ORIGINAL, 2560),
        (3840, ORIGINAL, 3840),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let fake = tmdb(3840);
        let cache = open(&dir, &fake);
        assert_eq!(cache.cached_screen(BACKDROP, screen), None);
        let path = cache.get_screen(BACKDROP, screen).unwrap();
        assert_eq!(width_of(&path), width, "screen {screen}");
        assert_eq!(cache.usage().files, 1, "screen {screen}");
        // The second time, and after a restart: from the disk.
        assert_eq!(cache.get_screen(BACKDROP, screen).unwrap(), path);
        drop(cache);
        assert_eq!(
            open(&dir, &fake).cached_screen(BACKDROP, screen),
            Some(path)
        );
        assert_eq!((fake.calls(url), fake.total_calls()), (1, 1), "{screen}");
    }
}

#[test]
fn ordinary_requests_never_ask_for_the_original() {
    let dir = tempfile::tempdir().unwrap();
    let fake = tmdb(3840);
    let cache = open(&dir, &fake);
    for width in [200, 700, 1280, 1920, 3840] {
        cache.get(BACKDROP, Some(width)).unwrap();
    }
    cache.get(BACKDROP, None).unwrap();
    assert_eq!(fake.calls(ORIGINAL), 0);
    assert_eq!(fake.total_calls(), 3, "w300, w780, w1280");
}

#[test]
fn a_small_copy_on_disk_does_not_stand_in_for_the_screen() {
    let dir = tempfile::tempdir().unwrap();
    let fake = tmdb(3840);
    let cache = open(&dir, &fake);
    let card = cache.get(BACKDROP, Some(700)).unwrap();
    assert_eq!(cache.cached(BACKDROP, Some(3840)), Some(card));
    for screen in [1280, 1920, 3840] {
        assert_eq!(cache.cached_screen(BACKDROP, screen), None);
    }
    // A larger one does, without a download; cards do not take it.
    let large = cache.get_screen(BACKDROP, 3840).unwrap();
    assert_eq!(cache.get_screen(BACKDROP, 1920).unwrap(), large);
    assert_eq!(fake.calls(ORIGINAL), 1);
    assert_eq!(width_of(&cache.get(BACKDROP, Some(1280)).unwrap()), 1280);
}

#[test]
fn a_small_original_is_kept_as_it_is() {
    let dir = tempfile::tempdir().unwrap();
    let fake = tmdb(1920);
    let cache = open(&dir, &fake);
    let path = cache.get_screen(BACKDROP, 2560).unwrap();
    assert_eq!(std::fs::read(&path).unwrap(), picture(1920));
    // It is all there is: no screen asks for it again.
    assert_eq!(cache.get_screen(BACKDROP, 3840).unwrap(), path);
    assert_eq!(cache.get_screen(BACKDROP, 1920).unwrap(), path);
    assert_eq!(fake.total_calls(), 1);
}

#[test]
fn without_the_original_it_is_an_error_and_asked_for_again() {
    let dir = tempfile::tempdir().unwrap();
    let fake = tmdb(3840);
    fake.bodies
        .lock()
        .unwrap()
        .insert(ORIGINAL.into(), (404, b"gone".to_vec()));
    let cache = open(&dir, &fake);
    // Not the ready size in its place: the app would keep that as the sharp
    // one. It shows the ready size itself.
    assert!(matches!(
        cache.get_screen(BACKDROP, 3840),
        Err(Error::Status(404))
    ));
    assert_eq!(width_of(&cache.get(BACKDROP, Some(3840)).unwrap()), 1280);
    // Offline: whatever is on disk, for the screen and for a card.
    fake.bodies
        .lock()
        .unwrap()
        .insert(ORIGINAL.into(), (200, picture(3840)));
    assert_eq!(width_of(&cache.get_screen(BACKDROP, 3840).unwrap()), 3840);
    let dir = tempfile::tempdir().unwrap();
    let cache = open(&dir, &fake);
    let large = cache.get_screen(BACKDROP, 1920).unwrap();
    fake.offline.store(true, Ordering::SeqCst);
    assert_eq!(cache.get(BACKDROP, Some(300)).unwrap(), large);
    let dir = tempfile::tempdir().unwrap();
    assert!(open(&dir, &fake).get_screen(BACKDROP, 3840).is_err());
}

#[test]
fn an_undecodable_original_is_kept() {
    let dir = tempfile::tempdir().unwrap();
    let fake = tmdb(3840);
    fake.bodies
        .lock()
        .unwrap()
        .insert(ORIGINAL.into(), (200, jpeg(500)));
    let cache = open(&dir, &fake);
    let path = cache.get_screen(BACKDROP, 1920).unwrap();
    assert_eq!(std::fs::read(path).unwrap(), jpeg(500));
}

#[test]
fn pictures_of_one_page_share_the_download() {
    let dir = tempfile::tempdir().unwrap();
    let fake = tmdb(3840);
    let cache = open(&dir, &fake);
    std::thread::scope(|s| {
        for screen in [3840, 3840, 3840] {
            let cache = &cache;
            s.spawn(move || cache.get_screen(BACKDROP, screen).unwrap());
        }
    });
    assert_eq!(fake.calls(ORIGINAL), 1);
}

#[test]
fn a_copy_of_an_original_serves_offline_at_any_width() {
    // The still of an episode as a season's backdrop is stored as `original`.
    let dir = tempfile::tempdir().unwrap();
    let fake = tmdb(3840);
    let cache = open(&dir, &fake);
    let copy = cache.get_screen(ORIGINAL, 1920).unwrap();
    // A small window and a card take the copy, without a download.
    assert_eq!(cache.cached_screen(ORIGINAL, 1000), Some(copy.clone()));
    assert_eq!(cache.get_screen(ORIGINAL, 1000).unwrap(), copy);
    assert_eq!(cache.get(ORIGINAL, Some(400)).unwrap(), copy);
    assert_eq!(fake.total_calls(), 1);
    // A wider screen offline: not the sharp one, but not nothing either.
    fake.offline.store(true, Ordering::SeqCst);
    assert_eq!(cache.cached_screen(ORIGINAL, 2560), None);
    assert!(cache.get_screen(ORIGINAL, 2560).is_err());
    assert_eq!(cache.cached(ORIGINAL, Some(2560)), Some(copy.clone()));
    assert_eq!(cache.get(ORIGINAL, Some(2560)).unwrap(), copy);
}

#[test]
fn a_wider_file_replaces_the_narrower_copies() {
    let dir = tempfile::tempdir().unwrap();
    let fake = tmdb(3840);
    let cache = open(&dir, &fake);
    for (screen, width) in [(1920, 1920), (2560, 2560), (3840, 3840)] {
        let path = cache.get_screen(BACKDROP, screen).unwrap();
        assert_eq!(width_of(&path), width);
        assert_eq!(cache.usage().files, 1, "screen {screen}");
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
        assert_eq!(cache.get_screen(BACKDROP, 1920).unwrap(), path);
    }
}

#[test]
fn whole_screen_pictures_do_not_push_out_the_posters() {
    let dir = tempfile::tempdir().unwrap();
    let fake = Fake::new(300);
    let poster = |i: usize| format!("https://image.tmdb.org/t/p/w342/p{i}.jpg");
    let posters = |cache: &ImageCache| {
        (0..100)
            .filter(|&i| cache.cached(&poster(i), None).is_some())
            .count()
    };
    let cache = ImageCache::open(dir.path(), options(100_000), fake.clone()).unwrap();
    for i in 0..100 {
        cache.get(&poster(i), None).unwrap();
    }
    fake.len.store(5_000, Ordering::SeqCst);
    let mut last = None;
    for i in 0..50 {
        let url = format!("https://image.tmdb.org/t/p/w1280/b{i}.jpg");
        last = Some(cache.get_screen(&url, 3840).unwrap());
        assert!(cache.usage().bytes <= 30_000 + 25_000);
    }
    assert!(last.unwrap().is_file());
    assert_eq!(posters(&cache), 100);
    // The share is known after a restart too.
    drop(cache);
    let cache = ImageCache::open(dir.path(), options(60_000), fake.clone()).unwrap();
    assert_eq!(posters(&cache), 100);
    assert!(cache.usage().bytes <= 30_000 + 15_000);
}
