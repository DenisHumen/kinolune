// SPDX-License-Identifier: MPL-2.0
//! Disk cache of artwork for Kinolune (LIB-013).
//!
//! Posters, backdrops and episode stills from providers (TMDB, AniList,
//! Shikimori; `artwork` table, META-027) are downloaded once over the core's
//! HTTPS stack (`ureq` + rustls, as `pa-metadata`) into the platform cache
//! directory (`PlatformDirs::cache`, `pa-runtime`) and handed to the UI as
//! local file paths. The UI decodes them at display size off its UI thread
//! (Flutter `ResizeImage`), so this crate decodes nothing but the originals
//! of [`ImageCache::get_screen`].
//!
//! - **Size variants** — provider size URLs ([`size`]): a grid of TMDB
//!   posters downloads `w185`/`w342`, not the stored `w500`.
//! - **Whole screen** — [`ImageCache::get_screen`]: a backdrop over the
//!   whole width of a big screen comes from the provider's original,
//!   decoded once; a copy as wide as the screen stays on disk (BUG-260).
//! - **LRU with a size limit** — [`CacheOptions::max_bytes`]; when it is
//!   exceeded, least recently used files go first, down to 90 % of the
//!   limit. The order survives restarts: the last access is the file's
//!   modification time. Originals and whole-screen copies weigh as much as
//!   dozens of posters, so they share a quarter of the limit and only push
//!   out each other.
//! - **Offline** — [`ImageCache::get`] serves a cached copy (of any size
//!   variant) when the network fails; [`ImageCache::cached`] never touches
//!   the network.
//! - **Provider terms** — files stay in the user's own cache, are never
//!   served to other devices, and expire after [`CacheOptions::max_age`]
//!   (six months by default, the limit of TMDB's API terms; see also the
//!   `ProviderCache` of `pa-metadata`).
//! - **Local art** (`poster.jpg` next to the media, LIB-007) is not copied:
//!   local paths and `file://` URLs come back as paths.
//!
//! On tvOS the cache directory is `Library/Caches`, which the system may
//! purge; the cache then simply starts empty.
//!
//! ```
//! use std::sync::Arc;
//! use pa_imagecache::{CacheOptions, Fetched, FetchError, ImageCache, ImageFetcher};
//!
//! struct OneJpeg;
//! impl ImageFetcher for OneJpeg {
//!     fn fetch(&self, _url: &str) -> Result<Fetched, FetchError> {
//!         Ok(Fetched { status: 200, body: vec![0xFF, 0xD8, 0xFF, 0xE0, 0, 0] })
//!     }
//! }
//!
//! let dir = tempfile::tempdir().unwrap();
//! let cache = ImageCache::open(dir.path(), CacheOptions::default(), Arc::new(OneJpeg)).unwrap();
//! let path = cache.get("https://image.tmdb.org/t/p/w500/x.jpg", Some(300)).unwrap();
//! assert!(path.extension().is_some_and(|e| e == "jpg"));
//! assert_eq!(cache.cached("https://image.tmdb.org/t/p/w500/x.jpg", Some(300)), Some(path));
//! ```

pub mod fetch;
mod shrink;
pub mod size;

use std::collections::HashMap;
use std::fs;
use std::io::{self, Read as _};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};

pub use fetch::{FetchError, Fetched, ImageFetcher, MAX_IMAGE_BYTES};

#[cfg(feature = "http")]
pub use fetch::UreqFetcher;

/// Default size limit: 256 MiB, about 10 000 grid posters.
pub const DEFAULT_MAX_BYTES: u64 = 256 * 1024 * 1024;

/// Default age limit: 180 days (TMDB API terms: no cached content older
/// than six months).
pub const DEFAULT_MAX_AGE: Duration = Duration::from_secs(180 * 24 * 60 * 60);

/// A hit refreshes the file's modification time at most this often, so
/// scrolling a grid does not write to the disk for every frame.
const TOUCH_INTERVAL_MS: u64 = 10 * 60 * 1000;

/// Originals and whole-screen copies take at most this part of the limit
/// (BUG-260): 64 MiB of the default, about 25 originals of 2.5 MB.
const WIDE_SHARE: u64 = 4;

/// Error of a cache call.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// Reading or writing the cache directory failed.
    #[error("image cache I/O: {0}")]
    Io(#[from] io::Error),
    /// Neither an `http(s)` URL nor a local path.
    #[error("unsupported image URL scheme")]
    Unsupported,
    /// The server answered with a non-success status.
    #[error("image request failed with HTTP {0}")]
    Status(u16),
    /// The response is not an image we know (JPEG, PNG, WebP, GIF, AVIF).
    #[error("response is not an image")]
    NotImage,
    /// No network and no cached copy.
    #[error("image not cached and the download failed: {0}")]
    Offline(String),
}

/// Result of a cache call.
pub type Result<T> = std::result::Result<T, Error>;

/// Limits of an [`ImageCache`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CacheOptions {
    /// Total size of the cached files, in bytes.
    pub max_bytes: u64,
    /// Files older than this (since download) are fetched again, or dropped
    /// if that fails.
    pub max_age: Duration,
}

impl Default for CacheOptions {
    fn default() -> Self {
        Self {
            max_bytes: DEFAULT_MAX_BYTES,
            max_age: DEFAULT_MAX_AGE,
        }
    }
}

/// Size of the cache.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Usage {
    /// Bytes of all cached files.
    pub bytes: u64,
    /// Number of cached files.
    pub files: u64,
    /// The current limit.
    pub max_bytes: u64,
}

#[derive(Debug, Clone)]
struct Entry {
    file: String,
    size: u64,
    /// Download time, seconds since the epoch (part of the file name).
    fetched_s: u64,
    /// Last access, ms since the epoch.
    access_ms: u64,
    /// Last time the file's mtime was set, ms since the epoch.
    touched_ms: u64,
    /// An original or a whole-screen copy ([`WIDE_SHARE`]).
    wide: bool,
    /// The file is known to be a picture. One of an earlier run is not until
    /// its first use (BUG-610).
    checked: bool,
}

#[derive(Debug)]
struct State {
    entries: HashMap<String, Entry>,
    total: u64,
    options: CacheOptions,
}

/// The disk image cache. Cheap to share behind an `Arc`; every method may
/// be called from several threads.
pub struct ImageCache {
    dir: PathBuf,
    fetcher: Arc<dyn ImageFetcher>,
    state: Mutex<State>,
    /// One download per key at a time.
    downloads: Mutex<HashMap<String, Arc<Mutex<()>>>>,
    /// Held while an original is decoded.
    decoding: Mutex<()>,
}

impl std::fmt::Debug for ImageCache {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ImageCache")
            .field("dir", &self.dir)
            .field("usage", &self.usage())
            .finish_non_exhaustive()
    }
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX))
}

fn ms_of(t: SystemTime) -> u64 {
    t.duration_since(UNIX_EPOCH)
        .map_or(0, |d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX))
}

/// Cache key of a (variant) URL: 32 hex digits of its SHA-256.
fn key_of(url: &str) -> String {
    let digest = Sha256::digest(url.as_bytes());
    let mut s = String::with_capacity(32);
    for b in &digest[..16] {
        s.push_str(&format!("{b:02x}"));
    }
    s
}

/// Cache key of our copy of `original`, `width` pixels wide.
fn copy_key(original: &str, width: u32) -> String {
    key_of(&format!("{original}#w{width}"))
}

/// Parses `<key>-<fetched_s>.<ext>`, with a `w` before the dot when the
/// file is [`Entry::wide`].
fn parse_name(name: &str) -> Option<(String, u64, bool)> {
    let (stem, _ext) = name.rsplit_once('.')?;
    let (key, fetched) = stem.split_once('-')?;
    if key.len() != 32 || !key.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let (fetched, wide) = match fetched.strip_suffix('w') {
        Some(fetched) => (fetched, true),
        None => (fetched, false),
    };
    Some((key.to_owned(), fetched.parse().ok()?, wide))
}

/// File extension of a known image format, by its magic bytes.
pub fn sniff_image(body: &[u8]) -> Option<&'static str> {
    if body.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some("jpg")
    } else if body.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("png")
    } else if body.len() >= 12 && &body[..4] == b"RIFF" && &body[8..12] == b"WEBP" {
        Some("webp")
    } else if body.starts_with(b"GIF87a") || body.starts_with(b"GIF89a") {
        Some("gif")
    } else if body.len() >= 12
        && &body[4..8] == b"ftyp"
        && (&body[8..12] == b"avif" || &body[8..12] == b"avis")
    {
        Some("avif")
    } else {
        None
    }
}

/// Whether the file at `path` starts as a picture does. A phone that lost its
/// power soon after the download has the name but not the bytes: the file is
/// empty or full of zeros, and its picture would be missing until it expires.
fn is_picture(path: &Path) -> bool {
    let mut head = Vec::with_capacity(12);
    fs::File::open(path)
        .and_then(|f| f.take(12).read_to_end(&mut head))
        .is_ok()
        && sniff_image(&head).is_some()
}

/// Local path of a `file://` URL or a plain absolute path; `None` for
/// anything else.
pub fn local_path(url: &str) -> Option<PathBuf> {
    if let Some(rest) = url.strip_prefix("file://") {
        // `file:///x` and `file://localhost/x`.
        let rest = rest.strip_prefix("localhost").unwrap_or(rest);
        if !rest.starts_with('/') {
            return None;
        }
        let decoded = percent_decode(rest)?;
        // `file:///C:/x` on Windows.
        let b = decoded.as_bytes();
        if b.len() > 3 && b[2] == b':' && b[1].is_ascii_alphabetic() {
            return Some(PathBuf::from(&decoded[1..]));
        }
        return Some(PathBuf::from(decoded));
    }
    let b = url.as_bytes();
    let windows_drive = b.len() > 2 && b[0].is_ascii_alphabetic() && b[1] == b':';
    if url.starts_with('/') || windows_drive {
        return Some(PathBuf::from(url));
    }
    None
}

fn percent_decode(s: &str) -> Option<String> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            let hex = s.get(i + 1..i + 3)?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

fn is_remote(url: &str) -> bool {
    url.starts_with("https://") || url.starts_with("http://")
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

impl ImageCache {
    /// Opens (creating) the cache in `dir`: indexes the files already there,
    /// drops leftovers of interrupted downloads and expired files, and
    /// enforces the size limit.
    pub fn open(
        dir: impl Into<PathBuf>,
        options: CacheOptions,
        fetcher: Arc<dyn ImageFetcher>,
    ) -> Result<Self> {
        let dir = dir.into();
        fs::create_dir_all(&dir)?;
        let now = now_ms();
        let max_age_s = options.max_age.as_secs();
        let mut entries: HashMap<String, Entry> = HashMap::new();
        let mut total = 0;
        for item in fs::read_dir(&dir)? {
            let item = item?;
            let name = item.file_name().to_string_lossy().into_owned();
            let meta = match item.metadata() {
                Ok(m) if m.is_file() => m,
                _ => continue,
            };
            if name.contains(".tmp") {
                let _ = fs::remove_file(item.path());
                continue;
            }
            let Some((key, fetched_s, wide)) = parse_name(&name) else {
                continue;
            };
            if (now / 1000).saturating_sub(fetched_s) > max_age_s {
                let _ = fs::remove_file(item.path());
                continue;
            }
            let access_ms = meta.modified().map_or(fetched_s * 1000, ms_of);
            let entry = Entry {
                file: name,
                size: meta.len(),
                fetched_s,
                access_ms,
                touched_ms: access_ms,
                wide,
                checked: false,
            };
            // Two files of one key (a crash between rename and delete):
            // keep the newer.
            if let Some(old) = entries.get(&key)
                && old.fetched_s >= entry.fetched_s
            {
                let _ = fs::remove_file(dir.join(&entry.file));
                continue;
            }
            total += entry.size;
            if let Some(old) = entries.insert(key, entry) {
                total -= old.size;
                let _ = fs::remove_file(dir.join(&old.file));
            }
        }
        let cache = Self {
            dir,
            fetcher,
            state: Mutex::new(State {
                entries,
                total,
                options,
            }),
            downloads: Mutex::new(HashMap::new()),
            decoding: Mutex::new(()),
        };
        let gone = Self::evict(&mut lock(&cache.state), None);
        // What cannot be deleted now is indexed again at the next start.
        let _ = cache.delete(&gone);
        Ok(cache)
    }

    /// The cache directory.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// Local path of the image at `url`, shown `width` physical pixels wide
    /// (`None`: the stored size).
    ///
    /// Local paths and `file://` URLs come back as paths. Remote images are
    /// served from the cache or downloaded (the provider size variant for
    /// `width`, see [`size::variant_url`]). When the download fails without
    /// an HTTP response (offline), any cached size variant is served.
    pub fn get(&self, url: &str, width: Option<u32>) -> Result<PathBuf> {
        if let Some(p) = local_path(url) {
            return Ok(p);
        }
        if !is_remote(url) {
            return Err(Error::Unsupported);
        }
        let variant = size::variant_url(url, width);
        let key = key_of(&variant);
        let result = self.once(
            &key,
            || self.hit(&key).or_else(|| self.copy_of(url)),
            || self.download(&variant, &key),
        );
        match result {
            Ok(p) => Ok(p),
            Err(e @ (Error::Offline(_) | Error::Status(500..))) => self
                .any_variant(url)
                .or_else(|| self.screen_hit(&size::screen_size(url, size::BACKDROP_MAX + 1)?))
                .ok_or(e),
            Err(e) => Err(e),
        }
    }

    /// Local path of the image at `url` shown over the whole width of a
    /// screen `width` physical pixels wide (BUG-260).
    ///
    /// Where the ready sizes of the provider are too small
    /// ([`size::screen_size`]), the original is downloaded and decoded once
    /// and a copy for the screen is kept instead of it; an original no wider
    /// than the copy (or one we cannot decode) is kept as it is. For every
    /// other URL and screen this is [`get`](Self::get).
    ///
    /// When the original cannot be had, this is an error even if a smaller
    /// size is on disk: the caller shows that one ([`cached`](Self::cached),
    /// [`get`](Self::get)) and must not take it for the sharp picture, or it
    /// would never ask again.
    pub fn get_screen(&self, url: &str, width: u32) -> Result<PathBuf> {
        let Some(screen) = size::screen_size(url, width) else {
            return self.get(url, Some(width));
        };
        // One slot for all widths: the hero and a smaller picture of the same
        // page share a download.
        self.once(
            &key_of(&screen.original),
            || self.screen_hit(&screen),
            || self.download_screen(&screen),
        )
    }

    /// Cached path for [`get_screen`](Self::get_screen) without touching the
    /// network. Unlike [`cached`](Self::cached) it never settles for a
    /// smaller size: a card's `w780` must not stay stretched over the screen.
    pub fn cached_screen(&self, url: &str, width: u32) -> Option<PathBuf> {
        if let Some(p) = local_path(url) {
            return Some(p);
        }
        match size::screen_size(url, width) {
            Some(screen) => self.screen_hit(&screen),
            None => self
                .hit(&key_of(&size::variant_url(url, Some(width))))
                .or_else(|| self.copy_of(url)),
        }
    }

    /// `hit`, else `make`, by one thread per `key` at a time.
    fn once(
        &self,
        key: &str,
        hit: impl Fn() -> Option<PathBuf>,
        make: impl FnOnce() -> Result<PathBuf>,
    ) -> Result<PathBuf> {
        if let Some(p) = hit() {
            return Ok(p);
        }
        let slot = Arc::clone(lock(&self.downloads).entry(key.to_owned()).or_default());
        let result = {
            let _download = lock(&slot);
            hit().map_or_else(make, Ok)
        };
        let mut downloads = lock(&self.downloads);
        if Arc::strong_count(&slot) <= 2 {
            downloads.remove(key);
        }
        result
    }

    /// Cached path for `url` at `width` without touching the network: the
    /// exact variant, else any cached size of the same image (for an
    /// `original` also the copies made of it). Local paths come back as they
    /// are.
    pub fn cached(&self, url: &str, width: Option<u32>) -> Option<PathBuf> {
        if let Some(p) = local_path(url) {
            return Some(p);
        }
        if !is_remote(url) {
            return None;
        }
        self.hit(&key_of(&size::variant_url(url, width)))
            .or_else(|| self.any_variant(url))
            .or_else(|| self.copy_of(url))
    }

    /// Current size and limit.
    pub fn usage(&self) -> Usage {
        let s = lock(&self.state);
        Usage {
            bytes: s.total,
            files: s.entries.len() as u64,
            max_bytes: s.options.max_bytes,
        }
    }

    /// Changes the size limit and evicts down to it.
    pub fn set_max_bytes(&self, max_bytes: u64) {
        let gone = {
            let mut s = lock(&self.state);
            s.options.max_bytes = max_bytes;
            Self::evict(&mut s, None)
        };
        let _ = self.delete(&gone);
    }

    /// Deletes every cached file. A file that cannot be deleted does not
    /// stop the others; the first error is returned at the end.
    pub fn clear(&self) -> Result<()> {
        let gone: Vec<String> = {
            let mut s = lock(&self.state);
            s.total = 0;
            s.entries.drain().map(|(_, e)| e.file).collect()
        };
        Ok(self.delete(&gone)?)
    }

    /// Deletes `files`, which are no longer in the index, and returns the
    /// first error once all were tried.
    ///
    /// Call it without the `state` lock: the UI thread waits for that lock
    /// in [`cached`](Self::cached) and [`usage`](Self::usage), and thousands
    /// of files take a while (BUG-735).
    fn delete(&self, files: &[String]) -> io::Result<()> {
        let mut result = Ok(());
        for file in files {
            // Downloaded again within the same second: the name is in use.
            let in_use = parse_name(file).is_some_and(|(key, ..)| {
                lock(&self.state)
                    .entries
                    .get(&key)
                    .is_some_and(|e| e.file == *file)
            });
            if in_use {
                continue;
            }
            match fs::remove_file(self.dir.join(file)) {
                Err(e) if e.kind() != io::ErrorKind::NotFound && result.is_ok() => {
                    result = Err(e);
                }
                _ => {}
            }
        }
        result
    }

    /// Path of a fresh cached file of `key`, refreshing its LRU position.
    fn hit(&self, key: &str) -> Option<PathBuf> {
        let mut s = lock(&self.state);
        let max_age_s = s.options.max_age.as_secs();
        let now = now_ms();
        let entry = s.entries.get_mut(key)?;
        let path = self.dir.join(&entry.file);
        if (now / 1000).saturating_sub(entry.fetched_s) > max_age_s || !path.is_file() {
            // Expired, or deleted behind our back (OS cache purge).
            self.remove(&mut s, key);
            return None;
        }
        if !entry.checked {
            if !is_picture(&path) {
                self.remove(&mut s, key);
                return None;
            }
            entry.checked = true;
        }
        entry.access_ms = now.max(entry.access_ms);
        if now.saturating_sub(entry.touched_ms) >= TOUCH_INTERVAL_MS {
            entry.touched_ms = now;
            let _ = fs::File::options()
                .write(true)
                .open(&path)
                .and_then(|f| f.set_modified(SystemTime::now()));
        }
        Some(path)
    }

    fn any_variant(&self, url: &str) -> Option<PathBuf> {
        size::variants(url)
            .iter()
            .find_map(|v| self.hit(&key_of(v)))
    }

    /// A copy made of `url`, when that is an original itself: the original
    /// was not kept, but it need not be downloaded again for less than a
    /// wider screen. A `w1280` backdrop does not take one: a card would
    /// decode a picture many times its size.
    fn copy_of(&self, url: &str) -> Option<PathBuf> {
        let screen = size::screen_size(url, size::BACKDROP_MAX + 1)?;
        (screen.original == url).then(|| self.screen_hit(&screen))?
    }

    /// The smallest copy wide enough for the screen, else the original.
    fn screen_hit(&self, screen: &size::ScreenSize) -> Option<PathBuf> {
        screen
            .copies
            .iter()
            .find_map(|&w| self.hit(&copy_key(&screen.original, w)))
            .or_else(|| self.hit(&key_of(&screen.original)))
    }

    fn download_screen(&self, screen: &size::ScreenSize) -> Result<PathBuf> {
        let (ext, body) = self.fetch(&screen.original)?;
        if let Some(&width) = screen.copies.first() {
            // One original in memory at a time: 25 MB decoded for 3840x2160,
            // at most 50 MB (`shrink::MAX_PIXELS`).
            let _decode = lock(&self.decoding);
            if let Some(copy) = shrink::jpeg(&body, width) {
                let path = self.store(&copy_key(&screen.original, width), "jpg", &copy, true)?;
                self.drop_copies(&screen.original, width);
                return Ok(path);
            }
        }
        let path = self.store(&key_of(&screen.original), ext, &body, true)?;
        self.drop_copies(&screen.original, u32::MAX);
        Ok(path)
    }

    /// Deletes the copies of `original` narrower than `width`: the wider
    /// file just stored serves their screens too.
    fn drop_copies(&self, original: &str, width: u32) {
        let mut s = lock(&self.state);
        for &w in size::SCREEN_COPIES.iter().filter(|&&w| w < width) {
            self.remove(&mut s, &copy_key(original, w));
        }
    }

    fn download(&self, url: &str, key: &str) -> Result<PathBuf> {
        let (ext, body) = self.fetch(url)?;
        self.store(key, ext, &body, size::is_original(url))
    }

    fn fetch(&self, url: &str) -> Result<(&'static str, Vec<u8>)> {
        let fetched = self.fetcher.fetch(url).map_err(|e| Error::Offline(e.0))?;
        if !(200..300).contains(&fetched.status) {
            return Err(Error::Status(fetched.status));
        }
        let ext = sniff_image(&fetched.body).ok_or(Error::NotImage)?;
        Ok((ext, fetched.body))
    }

    fn store(&self, key: &str, ext: &str, body: &[u8], wide: bool) -> Result<PathBuf> {
        static SEQ: AtomicU64 = AtomicU64::new(0);
        let now = now_ms();
        let fetched_s = now / 1000;
        let mark = if wide { "w" } else { "" };
        let name = format!("{key}-{fetched_s}{mark}.{ext}");
        let tmp = self.dir.join(format!(
            "{key}.tmp{}-{}",
            std::process::id(),
            SEQ.fetch_add(1, Ordering::Relaxed)
        ));
        let path = self.dir.join(&name);
        // The directory may have been purged by the OS since `open`.
        fs::create_dir_all(&self.dir)?;
        fs::write(&tmp, body)
            .and_then(|()| fs::rename(&tmp, &path))
            .inspect_err(|_| {
                let _ = fs::remove_file(&tmp);
            })?;
        let entry = Entry {
            file: name.clone(),
            size: body.len() as u64,
            fetched_s,
            access_ms: now,
            touched_ms: now,
            wide,
            checked: true,
        };
        let gone = {
            let mut s = lock(&self.state);
            s.total += entry.size;
            let old = s.entries.insert(key.to_owned(), entry);
            if let Some(old) = &old {
                s.total -= old.size;
            }
            let mut gone = Self::evict(&mut s, Some(key));
            gone.extend(old.map(|o| o.file).filter(|f| *f != name));
            gone
        };
        let _ = self.delete(&gone);
        Ok(path)
    }

    /// Drops least recently used files until the total is at most 90 % of
    /// the limit, and the wide ones among them at most 90 % of their share.
    /// `keep` (the file just stored) is never dropped. Returns the files to
    /// [`delete`](Self::delete) once the lock is released.
    #[must_use]
    fn evict(s: &mut State, keep: Option<&str>) -> Vec<String> {
        let mut gone = Vec::new();
        let max = s.options.max_bytes;
        let share = max / WIDE_SHARE;
        let wide: u64 = s.entries.values().filter(|e| e.wide).map(|e| e.size).sum();
        if wide > share {
            gone.extend(Self::drop_oldest(s, keep, true, wide - share / 10 * 9));
        }
        if s.total > max {
            let excess = s.total - max / 10 * 9;
            gone.extend(Self::drop_oldest(s, keep, false, excess));
        }
        gone
    }

    /// Drops least recently used files (only the wide ones with
    /// `wide_only`) from the index until `excess` bytes are gone; the names
    /// of their files.
    #[must_use]
    fn drop_oldest(s: &mut State, keep: Option<&str>, wide_only: bool, excess: u64) -> Vec<String> {
        let mut order: Vec<(u64, String)> = s
            .entries
            .iter()
            .filter(|(k, e)| Some(k.as_str()) != keep && (e.wide || !wide_only))
            .map(|(k, e)| (e.access_ms, k.clone()))
            .collect();
        order.sort_unstable();
        let mut freed = 0;
        let mut files = Vec::new();
        for (_, key) in order {
            if freed >= excess {
                break;
            }
            if let Some(e) = Self::forget(s, &key) {
                freed += e.size;
                files.push(e.file);
            }
        }
        files
    }

    /// Takes `key` out of the index; its file stays.
    fn forget(s: &mut State, key: &str) -> Option<Entry> {
        let e = s.entries.remove(key)?;
        s.total -= e.size;
        Some(e)
    }

    /// Takes `key` out of the index and deletes its file, under the lock:
    /// for a single file only.
    fn remove(&self, s: &mut State, key: &str) {
        if let Some(e) = Self::forget(s, key) {
            let _ = fs::remove_file(self.dir.join(&e.file));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sniffs_formats() {
        assert_eq!(sniff_image(&[0xFF, 0xD8, 0xFF, 0xDB]), Some("jpg"));
        assert_eq!(sniff_image(b"\x89PNG\r\n\x1a\n...."), Some("png"));
        assert_eq!(sniff_image(b"RIFF\0\0\0\0WEBPVP8 "), Some("webp"));
        assert_eq!(sniff_image(b"GIF89a.."), Some("gif"));
        assert_eq!(sniff_image(b"\0\0\0\x1cftypavif\0\0"), Some("avif"));
        assert_eq!(sniff_image(b"<!doctype html>"), None);
        assert_eq!(sniff_image(b""), None);
    }

    #[test]
    fn local_paths() {
        assert_eq!(
            local_path("file:///media/My%20Movie/poster.jpg"),
            Some(PathBuf::from("/media/My Movie/poster.jpg"))
        );
        assert_eq!(
            local_path("file://localhost/a.png"),
            Some(PathBuf::from("/a.png"))
        );
        assert_eq!(
            local_path("file:///C:/m/p.jpg"),
            Some(PathBuf::from("C:/m/p.jpg"))
        );
        assert_eq!(local_path("/m/p.jpg"), Some(PathBuf::from("/m/p.jpg")));
        assert_eq!(
            local_path("C:\\m\\p.jpg"),
            Some(PathBuf::from("C:\\m\\p.jpg"))
        );
        assert_eq!(local_path("https://x/p.jpg"), None);
        assert_eq!(local_path("file://host/p.jpg"), None);
        assert_eq!(local_path("file:///bad%zz"), None);
    }

    #[test]
    fn names_round_trip() {
        let key = key_of("https://example.org/a.jpg");
        assert_eq!(key.len(), 32);
        assert_eq!(
            parse_name(&format!("{key}-1700000000.jpg")),
            Some((key.clone(), 1_700_000_000, false))
        );
        assert_eq!(
            parse_name(&format!("{key}-1700000000w.jpg")),
            Some((key.clone(), 1_700_000_000, true))
        );
        assert_eq!(parse_name(&format!("{key}.tmp1-2")), None);
        assert_eq!(parse_name("README"), None);
    }

    /// BUG-735: files are deleted after the lock is released, so one may
    /// have been stored again under the same name by then.
    #[test]
    fn a_file_stored_again_is_not_deleted() {
        struct NoNetwork;
        impl ImageFetcher for NoNetwork {
            fn fetch(&self, _url: &str) -> std::result::Result<Fetched, FetchError> {
                Err(FetchError("offline".into()))
            }
        }
        let dir = tempfile::tempdir().unwrap();
        let cache =
            ImageCache::open(dir.path(), CacheOptions::default(), Arc::new(NoNetwork)).unwrap();
        let key = key_of("https://example.org/a.jpg");
        let body = [0xFF, 0xD8, 0xFF, 0xE0];
        let path = cache.store(&key, "jpg", &body, false).unwrap();
        let name = path.file_name().unwrap().to_string_lossy().into_owned();
        cache.delete(std::slice::from_ref(&name)).unwrap();
        assert!(path.is_file());
        // Out of the index it goes.
        lock(&cache.state).entries.clear();
        cache.delete(&[name]).unwrap();
        assert!(!path.exists());
    }
}
