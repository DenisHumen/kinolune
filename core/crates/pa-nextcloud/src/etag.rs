// SPDX-License-Identifier: MPL-2.0
//! [`NextcloudFs`]: the source's [`Vfs`], with rescans by ETag.
//!
//! Nextcloud changes a folder's ETag whenever anything below it changes.
//! So a listing is kept with the folder's ETag, and on the next scan:
//!
//! - the root costs one `PROPFIND` with `Depth: 0`; if its ETag is the same,
//!   the cached listing is returned, and its subfolders are known to be
//!   unchanged too (their ETags came with the parent's listing);
//! - a subfolder whose ETag (as its parent just reported it) matches the
//!   cached one costs nothing;
//! - a changed folder is listed again (`Depth: 1`).
//!
//! An unchanged tree is rescanned with one request instead of one per
//! folder. The cache lives in memory for the life of the app, shared by
//! every connection to the same source ([`EtagCache::shared`]).
//!
//! Nextcloud refuses names ending in `.part` (and `.filepart`): they are
//! its own upload temporaries. The app's uploads (`pa_vfs::files::upload`)
//! write `name.part` and rename it when complete, so a last path component
//! ending in `.part` is stored as `….kinolune-part` and shown back as
//! `.part`.

use std::collections::HashMap;
use std::io::Read;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use pa_vfs::{ByteSource, DirEntry, EntryKind, Metadata, Result, Vfs, VfsPath, VfsWrite};
use pa_vfs_webdav::{TaggedEntry, WebDavConfig, WebDavFs};

use crate::upload;

/// How long an ETag learned from a parent's listing counts as current.
/// A scan walks from a folder to its subfolders within this time.
const FRESH: Duration = Duration::from_secs(120);

/// Listings kept per source at most (entries); beyond that the cache
/// starts over (a few hundred bytes per entry).
const MAX_ENTRIES: usize = 500_000;

#[derive(Debug, Clone)]
struct Cached {
    etag: String,
    entries: Vec<TaggedEntry>,
}

/// Listings by folder with their ETags; see the module docs.
#[derive(Debug, Default)]
pub struct EtagCache {
    dirs: HashMap<String, Cached>,
    /// ETags of folders as their parent last reported them.
    fresh: HashMap<String, (String, Instant)>,
    entries: usize,
}

impl EtagCache {
    /// The cache of the source with key `key` (its WebDAV URL and user),
    /// shared by every [`NextcloudFs`] of that source in this process.
    pub fn shared(key: &str) -> Arc<Mutex<EtagCache>> {
        static ALL: OnceLock<Mutex<HashMap<String, Arc<Mutex<EtagCache>>>>> = OnceLock::new();
        let mut all = ALL
            .get_or_init(Mutex::default)
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        Arc::clone(all.entry(key.to_owned()).or_default())
    }

    fn fresh_etag(&self, dir: &str) -> Option<&str> {
        self.fresh
            .get(dir)
            .filter(|(_, at)| at.elapsed() < FRESH)
            .map(|(e, _)| e.as_str())
    }

    fn cached(&self, dir: &str) -> Option<&Cached> {
        self.dirs.get(dir)
    }

    /// Remembers the ETags of the subfolders in `entries`.
    fn learn(&mut self, entries: &[TaggedEntry]) {
        let now = Instant::now();
        for t in entries {
            if t.entry.metadata.kind == EntryKind::Dir
                && let Some(e) = &t.etag
            {
                self.fresh
                    .insert(t.entry.path.to_string(), (e.clone(), now));
            }
        }
    }

    fn store(&mut self, dir: String, etag: String, entries: Vec<TaggedEntry>) {
        if self.entries + entries.len() > MAX_ENTRIES {
            self.dirs.clear();
            self.entries = 0;
        }
        self.entries += entries.len();
        if let Some(old) = self.dirs.insert(dir, Cached { etag, entries }) {
            self.entries -= old.entries.len();
        }
    }

    /// Forgets `path` and every folder above it (they all change on a
    /// write), and all ETags learned so far.
    fn invalidate(&mut self, path: &VfsPath) {
        self.fresh.clear();
        let mut at = Some(path.clone());
        while let Some(p) = at {
            if let Some(old) = self.dirs.remove(&p.to_string()) {
                self.entries -= old.entries.len();
            }
            at = p.parent();
        }
    }
}

/// A Nextcloud source as a [`Vfs`]: [`WebDavFs`] with rescans by ETag and
/// chunked uploads. Cheap to clone.
#[derive(Clone)]
pub struct NextcloudFs {
    dav: WebDavFs,
    cache: Arc<Mutex<EtagCache>>,
    /// `…/remote.php/dav/uploads/<user>/` for chunked upload v2; `None`:
    /// plain `PUT` (ownCloud, old servers, an unusual address).
    pub(crate) uploads: Option<WebDavFs>,
    propfinds: Arc<AtomicU64>,
    pub(crate) sent: Arc<AtomicU64>,
}

impl std::fmt::Debug for NextcloudFs {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("NextcloudFs")
            .field("dav", &self.dav)
            .finish_non_exhaustive()
    }
}

/// What a `.part` name is stored as on the server.
const PART_ON_SERVER: &str = ".kinolune-part";

/// The path as stored on the server (see the module docs).
fn to_server(path: &VfsPath) -> VfsPath {
    match (path.file_name(), path.parent()) {
        (Some(name), Some(parent)) if name.ends_with(".part") => {
            let stored = format!("{}{PART_ON_SERVER}", &name[..name.len() - 5]);
            parent.join(&stored).unwrap_or_else(|_| path.clone())
        }
        _ => path.clone(),
    }
}

/// A name from the server as the app sees it.
fn from_server_name(name: &str) -> Option<String> {
    name.strip_suffix(PART_ON_SERVER)
        .map(|stem| format!("{stem}.part"))
}

fn from_server(mut e: DirEntry) -> DirEntry {
    if let Some(name) = from_server_name(&e.name)
        && let Some(parent) = e.path.parent()
        && let Ok(path) = parent.join(&name)
    {
        e.name = name;
        e.path = path;
    }
    e
}

/// `https://c/nc/remote.php/dav/files/anna/` → `https://c/nc`, `anna`.
fn split_dav_url(url: &str) -> Option<(&str, &str)> {
    const MARK: &str = "/remote.php/dav/files/";
    let i = url.find(MARK)?;
    let user = url[i + MARK.len()..].split('/').next()?;
    (!user.is_empty()).then(|| (&url[..i], user))
}

impl NextcloudFs {
    /// The source at `config` (the WebDAV root of the user's files, with
    /// the app password). `chunked`: upload big files with chunked upload
    /// v2 (Nextcloud 26 and later; not ownCloud). Does not touch the
    /// network.
    pub fn new(config: WebDavConfig, chunked: bool) -> Result<Self> {
        let key = format!(
            "{}\u{0}{}",
            config.url,
            config
                .credentials
                .as_ref()
                .map(|c| c.username.as_str())
                .unwrap_or_default()
        );
        let uploads = match split_dav_url(&config.url) {
            Some((base, user)) if chunked => {
                let mut c = config.clone().with_preemptive_basic();
                c.url = format!("{base}/remote.php/dav/uploads/{user}/");
                c.etags = false;
                Some(WebDavFs::new(c)?)
            }
            _ => None,
        };
        let dav = WebDavFs::new(config.with_etags().with_preemptive_basic())?;
        Ok(Self {
            dav,
            cache: EtagCache::shared(&key),
            uploads,
            propfinds: Arc::new(AtomicU64::new(0)),
            sent: Arc::new(AtomicU64::new(0)),
        })
    }

    /// The plain WebDAV client underneath.
    #[must_use]
    pub fn webdav(&self) -> &WebDavFs {
        &self.dav
    }

    /// `PROPFIND` requests made by listings through this value (tests and
    /// diagnostics).
    #[must_use]
    pub fn propfinds(&self) -> u64 {
        self.propfinds.load(Ordering::Relaxed)
    }

    /// Bytes of upload chunks sent through this value (tests: a resumed
    /// upload sends only the missing chunks).
    #[must_use]
    pub fn chunk_bytes_sent(&self) -> u64 {
        self.sent.load(Ordering::Relaxed)
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, EtagCache> {
        self.cache.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn hit(&self, entries: &[TaggedEntry]) -> Vec<DirEntry> {
        self.lock().learn(entries);
        entries
            .iter()
            .map(|t| from_server(t.entry.clone()))
            .collect()
    }
}

impl Vfs for NextcloudFs {
    fn list(&self, dir: &VfsPath) -> Result<Vec<DirEntry>> {
        let server = to_server(dir);
        let dir = &server;
        let key = dir.to_string();
        let (cached, fresh) = {
            let c = self.lock();
            (
                c.cached(&key).cloned(),
                c.fresh_etag(&key).map(str::to_owned),
            )
        };
        if let Some(cached) = &cached {
            let current = match fresh {
                Some(e) if !dir.is_root() => Some(e),
                // The root (or a folder opened directly): ask for its ETag.
                _ => {
                    self.propfinds.fetch_add(1, Ordering::Relaxed);
                    self.dav.etag(dir)?
                }
            };
            if current.as_deref() == Some(cached.etag.as_str()) {
                return Ok(self.hit(&cached.entries));
            }
        }
        self.propfinds.fetch_add(1, Ordering::Relaxed);
        let (etag, entries) = self.dav.list_tagged(dir)?;
        let out = self.hit(&entries);
        if let Some(etag) = etag {
            self.lock().store(key, etag, entries);
        }
        Ok(out)
    }

    fn stat(&self, path: &VfsPath) -> Result<Metadata> {
        self.dav.stat(&to_server(path))
    }

    fn open(&self, path: &VfsPath) -> Result<Box<dyn ByteSource>> {
        self.dav.open(&to_server(path))
    }

    fn as_write(&self) -> Option<&dyn VfsWrite> {
        Some(self)
    }
}

impl VfsWrite for NextcloudFs {
    fn create_dir(&self, path: &VfsPath) -> Result<()> {
        let path = &to_server(path);
        let r = self.dav.create_dir(path);
        self.lock().invalidate(path);
        r
    }

    fn write_file(
        &self,
        path: &VfsPath,
        offset: u64,
        data: &mut dyn Read,
        len: u64,
    ) -> Result<u64> {
        let path = &to_server(path);
        let r = match &self.uploads {
            Some(uploads) if offset == 0 && len > upload::CHUNK_SIZE as u64 => {
                upload::chunked(self, uploads, path, data, len)
            }
            _ => self.dav.write_file(path, offset, data, len),
        };
        self.lock().invalidate(path);
        r
    }

    fn rename(&self, from: &VfsPath, to: &VfsPath) -> Result<()> {
        let (from, to) = (&to_server(from), &to_server(to));
        let r = self.dav.rename(from, to);
        let mut c = self.lock();
        c.invalidate(from);
        c.invalidate(to);
        r
    }

    fn server_copy(&self, from: &VfsPath, to: &VfsPath) -> Result<()> {
        let (from, to) = (&to_server(from), &to_server(to));
        let r = self.dav.server_copy(from, to);
        self.lock().invalidate(to);
        r
    }

    fn remove_file(&self, path: &VfsPath) -> Result<()> {
        let path = &to_server(path);
        let r = self.dav.remove_file(path);
        self.lock().invalidate(path);
        r
    }

    fn remove_dir(&self, path: &VfsPath) -> Result<()> {
        let path = &to_server(path);
        let r = self.dav.remove_dir(path);
        self.lock().invalidate(path);
        r
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dav_url_parts() {
        assert_eq!(
            split_dav_url("https://c/nc/remote.php/dav/files/anna%40x/"),
            Some(("https://c/nc", "anna%40x"))
        );
        assert_eq!(split_dav_url("https://c/webdav/"), None);
    }

    #[test]
    fn part_names_are_stored_otherwise() {
        let p = VfsPath::parse("/Movies/Dune.mkv.part").unwrap();
        let s = to_server(&p);
        assert_eq!(s.to_string(), "/Movies/Dune.mkv.kinolune-part");
        assert_eq!(
            from_server_name("Dune.mkv.kinolune-part").unwrap(),
            "Dune.mkv.part"
        );
        assert_eq!(
            to_server(&VfsPath::parse("/a.mkv").unwrap()).to_string(),
            "/a.mkv"
        );
        assert_eq!(to_server(&VfsPath::root()), VfsPath::root());
    }
}
