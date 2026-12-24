// SPDX-License-Identifier: MPL-2.0
//! Our cloud's sync storage as a [`Vfs`] (SUB-012, Kinolune+): the shared
//! folder of cloud sync (`pa_sync::folder` with sealed lines). Every request
//! carries a Kinolune+ service token (`aud = sync`) and a proof by this
//! device's key ([`SyncAuth`]); the backend keeps the files per account
//! (`GET /v1/sync/files`, `/stat`, `GET`/`PUT`/`DELETE /v1/sync/file`).
//!
//! Directories are implicit on the server: a directory exists once it was
//! created here or holds a file.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fmt;
use std::io::Read;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use pa_vfs::{
    ByteSource, DirEntry, EntryKind, ErrorKind, Metadata, Vfs, VfsError, VfsPath, VfsWrite,
};
use serde::Deserialize;

use crate::http::{Http, Request, encode, status_error};

/// Largest body of one write (the backend takes 256 KiB).
const CHUNK: usize = 192 * 1024;
/// Largest read of one request (the backend serves 1 MiB).
const READ: u64 = 1024 * 1024;
/// Smallest read asked for.
const READ_MIN: u64 = 16 * 1024;
/// Largest piece kept between rounds, and how many of a file: its header
/// and its tail.
const KEEP_PIECE: usize = 64 * 1024;
const KEEP_PIECES: usize = 4;
/// How much of the known end is read again with what came after it: a
/// journal written anew differs there (sealed lines are never the same
/// twice).
const OVERLAP: usize = 128;
/// How long a server that is busy (429) is left alone when it does not say
/// how long, and the longest wait it is believed.
const BUSY: Duration = Duration::from_secs(15);
const BUSY_MAX: Duration = Duration::from_secs(300);

/// Credentials of the requests: the service token and the device proof.
pub trait SyncAuth: Send + Sync + fmt::Debug {
    /// A valid service token for `aud = sync`.
    fn token(&self) -> Result<String, VfsError>;
    /// The `Kinolune-Proof` header of a request: `path_query` exactly as
    /// sent (starting with `/`), the raw body and the token it carries.
    fn proof(
        &self,
        method: &str,
        path_query: &str,
        body: &[u8],
        token: &str,
    ) -> Result<String, VfsError>;
}

/// What is kept between rounds (SYNC-022): the connection, and the pieces
/// of journals already read. A round of a device with nothing new is one
/// request (the listing), a round that writes two; one that knows what it
/// was started for ([`KinoluneSyncFs::heard`]) saves the listing too. Cheap
/// to clone; one per account.
#[derive(Debug, Clone, Default)]
pub struct SyncCache {
    http: Http,
    files: Arc<Mutex<HashMap<String, CachedFile>>>,
    known: Arc<Mutex<Known>>,
}

/// What the last round knew of the storage (BUG-246).
#[derive(Debug, Default)]
struct Known {
    /// The number of the others' writes `dirs` is up to date with; `None`:
    /// not known, or a round is under way or failed.
    heard: Option<i64>,
    dirs: HashMap<String, Files>,
    /// The journal of another device that changed last.
    hot: Option<String>,
    /// The server is busy: no request before this.
    wait: Option<Instant>,
}

impl SyncCache {
    fn known(&self) -> MutexGuard<'_, Known> {
        self.known.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// How long the server still wants to be left alone (429).
    pub fn busy_for(&self) -> Option<Duration> {
        let left = self.known().wait?.checked_duration_since(Instant::now())?;
        (!left.is_zero()).then_some(left)
    }
}

/// Pieces of one file in one state of it.
#[derive(Debug, Default)]
struct CachedFile {
    size: u64,
    /// The server's time of that state; `None` after an own write, until
    /// the next listing tells it.
    updated_ms: Option<i64>,
    /// Only its new end was read, not its state: the pieces count until the
    /// next listing.
    peeked: bool,
    /// `(offset, bytes)`, the newest last.
    pieces: Vec<(u64, Vec<u8>)>,
}

impl CachedFile {
    fn get(&self, offset: u64, len: usize) -> Option<&[u8]> {
        self.pieces.iter().find_map(|(at, bytes)| {
            let from = usize::try_from(offset.checked_sub(*at)?).ok()?;
            bytes.get(from..from.checked_add(len)?)
        })
    }

    fn put(&mut self, offset: u64, bytes: Vec<u8>) {
        if bytes.len() > KEEP_PIECE {
            return;
        }
        if self.pieces.len() >= KEEP_PIECES {
            // The header is looked at in every round: it stays.
            let old = self.pieces.iter().position(|(at, _)| *at != 0);
            self.pieces.remove(old.unwrap_or(0));
        }
        self.pieces.push((offset, bytes));
    }

    /// The file after an own write of `data` at `offset`: the piece it
    /// continues (the tail the next write looks at) grows with it.
    fn wrote(&mut self, offset: u64, data: &[u8], size: u64) {
        if offset == 0 {
            self.pieces.clear();
            self.put(0, data.to_vec());
        } else {
            self.pieces.retain_mut(|(at, bytes)| {
                let end = *at + bytes.len() as u64;
                if end < offset {
                    return true;
                }
                if end > offset {
                    return false;
                }
                bytes.extend_from_slice(data);
                // Only the end of a piece that grew too long is kept.
                let cut = bytes.len().saturating_sub(KEEP_PIECE);
                bytes.drain(..cut);
                *at += cut as u64;
                true
            });
        }
        self.size = size;
        self.updated_ms = None;
    }
}

/// The sync storage of the signed-in account, for one round: the listing is
/// taken once, what changes after it is for the next round.
#[derive(Debug)]
pub struct KinoluneSyncFs {
    api: Arc<Api>,
    listed: Mutex<HashMap<String, Files>>,
    dirs: Mutex<HashSet<String>>,
    /// The number this round was started with, and the one the cache is of.
    heard: Option<i64>,
    then: Option<i64>,
}

/// Files of a folder: name → size and the server's time of the last change
/// (`None`: written by this round, the next listing tells).
type Files = BTreeMap<String, (u64, Option<i64>)>;

#[derive(Debug)]
struct Api {
    base: String,
    auth: Arc<dyn SyncAuth>,
    cache: SyncCache,
    /// A request of this round failed: what is known is not certain.
    failed: AtomicBool,
}

/// Folders of the journals (`pa_sync::folder::DIR`): the server has no
/// folders to make, these always exist.
const JOURNAL_DIRS: [&str; 2] = [".kinolune", ".kinolune/state"];

#[derive(Deserialize)]
struct FileInfo {
    path: String,
    size: u64,
    updated_ms: i64,
}

#[derive(Deserialize)]
struct Listing {
    files: Vec<FileInfo>,
}

/// The server's form of a path: no leading `/`.
fn rel(path: &VfsPath) -> &str {
    path.as_str().trim_start_matches('/')
}

fn file_meta(size: u64, modified_ms: Option<i64>) -> Metadata {
    Metadata {
        kind: EntryKind::File,
        size,
        modified_ms,
    }
}

fn dir_meta() -> Metadata {
    Metadata {
        kind: EntryKind::Dir,
        size: 0,
        modified_ms: None,
    }
}

impl Api {
    /// One authenticated request; non-2xx answers become errors (storage
    /// full: [`ErrorKind::StorageFull`]; read-only after the subscription:
    /// [`ErrorKind::PermissionDenied`]).
    fn call(
        &self,
        method: &'static str,
        path_query: &str,
        body: Vec<u8>,
    ) -> pa_vfs::Result<crate::http::Response> {
        let r = self.send(method, path_query, body);
        if r.is_err() {
            self.failed.store(true, Ordering::Relaxed);
        }
        r
    }

    fn send(
        &self,
        method: &'static str,
        path_query: &str,
        body: Vec<u8>,
    ) -> pa_vfs::Result<crate::http::Response> {
        if self.cache.busy_for().is_some() {
            return Err(VfsError::new(
                ErrorKind::Unavailable,
                "Kinolune+ cloud asked to wait",
            ));
        }
        let token = self.auth.token()?;
        let proof = self.auth.proof(method, path_query, &body, &token)?;
        let mut req = Request::get(format!("{}{path_query}", self.base))
            .bearer(&token)
            .header("kinolune-proof", proof);
        req.method = method;
        if !body.is_empty() || method == "PUT" {
            req = req.header("content-type", "application/octet-stream");
            req.body = body;
        }
        req.limit = READ + 1024;
        let r = self.cache.http.send(req)?;
        if r.ok() {
            return Ok(r);
        }
        if r.status == 429 {
            let wait = r.retry_after.map_or(BUSY, Duration::from_secs);
            let wait = wait.clamp(Duration::from_secs(1), BUSY_MAX);
            self.cache.known().wait = Some(Instant::now() + wait);
        }
        Err(match r.status {
            507 => VfsError::new(ErrorKind::StorageFull, "Kinolune+ cloud storage is full"),
            413 => VfsError::new(ErrorKind::StorageFull, "file too large for the cloud"),
            s => status_error("Kinolune+ cloud", s),
        })
    }

    fn files(&self) -> MutexGuard<'_, HashMap<String, CachedFile>> {
        self.cache
            .files
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }
}

/// Folder and name of a server path.
fn split(path: &str) -> (&str, &str) {
    path.rsplit_once('/').unwrap_or(("", path))
}

impl KinoluneSyncFs {
    /// `base`: the backend's origin (`https://…`, no trailing `/`).
    pub fn new(base: impl Into<String>, auth: Arc<dyn SyncAuth>) -> Self {
        Self::with_cache(base, auth, SyncCache::default())
    }

    /// One round that goes on from what earlier rounds of the same account
    /// left in `cache`.
    pub fn with_cache(base: impl Into<String>, auth: Arc<dyn SyncAuth>, cache: SyncCache) -> Self {
        // Certain again only after `done`.
        let then = cache.known().heard.take();
        Self {
            api: Arc::new(Api {
                base: base.into().trim_end_matches('/').to_owned(),
                auth,
                cache,
                failed: AtomicBool::new(false),
            }),
            listed: Mutex::default(),
            dirs: Mutex::new(JOURNAL_DIRS.map(str::to_owned).into()),
            heard: None,
            then,
        }
    }

    /// The round starts knowing how often the other devices wrote (`heard`,
    /// the number of the event stream). The same number as in the last round
    /// ([`Self::done`]): the storage holds what it held then plus the own
    /// writes, nothing is listed. One more: most likely the device that
    /// wrote last wrote again, so its journal is asked for its new end first.
    #[must_use]
    pub fn heard(mut self, heard: Option<i64>) -> Self {
        self.heard = heard;
        if heard.is_some() && heard == self.then {
            self.listed = Mutex::new(self.api.cache.known().dirs.clone());
        }
        self
    }

    /// The round is over: the next one goes on from what it saw, unless a
    /// request failed.
    pub fn done(&self) {
        if self.api.failed.load(Ordering::Relaxed) {
            return;
        }
        let listed = self.listed.lock().unwrap_or_else(PoisonError::into_inner);
        let mut known = self.api.cache.known();
        known.dirs.clone_from(&listed);
        known.heard = self.heard;
    }

    /// The files of `dir` when the one write since the last round went to
    /// the end of the journal that changed last; its new bytes are kept.
    /// `None`: it was something else, or the journal was written anew. A wrong guess (two devices wrote) is
    /// only late: the number of the other write finds nothing new there, and
    /// then the folder is listed.
    fn peek(&self, dir: &str) -> pa_vfs::Result<Option<Files>> {
        if self.heard.is_none() || self.heard != self.then.and_then(|n| n.checked_add(1)) {
            return Ok(None);
        }
        let (path, mut files) = {
            let known = self.api.cache.known();
            let Some(path) = known.hot.clone().filter(|p| split(p).0 == dir) else {
                return Ok(None);
            };
            let Some(files) = known.dirs.get(dir) else {
                return Ok(None);
            };
            (path, files.clone())
        };
        let Some(entry) = files.get_mut(split(&path).1) else {
            return Ok(None);
        };
        let had = entry.0;
        let Some(from) = had.checked_sub(OVERLAP as u64) else {
            return Ok(None);
        };
        let end = {
            let kept = self.api.files();
            let file = kept.get(&path).filter(|f| f.size == had);
            file.and_then(|f| f.get(from, OVERLAP)).map(<[u8]>::to_vec)
        };
        let Some(end) = end else {
            return Ok(None);
        };
        let r = self.api.call(
            "GET",
            &format!(
                "/v1/sync/file?path={}&start={from}&len={KEEP_PIECE}",
                encode(&path)
            ),
            Vec::new(),
        );
        let r = match r {
            Ok(r) => r,
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e),
        };
        let Some(added) = r.body.strip_prefix(end.as_slice()) else {
            return Ok(None);
        };
        let new = added.len() as u64;
        // Whole lines, all of them, and more than before.
        if r.file_size != Some(had + new) || added.last() != Some(&b'\n') {
            return Ok(None);
        }
        *entry = (had + new, None);
        let mut kept = self.api.files();
        let file = kept.entry(path).or_default();
        file.size = had + new;
        file.updated_ms = None;
        file.peeked = true;
        file.put(had, added.to_vec());
        Ok(Some(files))
    }

    fn known_dir(&self, path: &str) -> bool {
        path.is_empty() || self.dirs.lock().map(|d| d.contains(path)).unwrap_or(false)
    }

    /// The files of `dir`, asked once per round.
    fn list_rel(&self, dir: &str) -> pa_vfs::Result<Files> {
        let mut listed = self.listed.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(files) = listed.get(dir) {
            return Ok(files.clone());
        }
        if let Some(files) = self.peek(dir)? {
            listed.insert(dir.to_owned(), files.clone());
            return Ok(files);
        }
        let r = self.api.call(
            "GET",
            &format!("/v1/sync/files?dir={}", encode(dir)),
            Vec::new(),
        )?;
        let files: Files = r
            .json::<Listing>("Kinolune+ cloud listing")?
            .files
            .into_iter()
            .map(|f| (split(&f.path).1.to_owned(), (f.size, Some(f.updated_ms))))
            .collect();
        {
            let mut known = self.api.cache.known();
            let changed = known.dirs.get(dir).and_then(|before| {
                files.iter().find(|(name, (size, time))| {
                    name.ends_with(".jsonl")
                        && before.get(*name).is_none_or(|(had, then)| {
                            // Of an own write the time is not known.
                            had != size || (then.is_some() && then != time)
                        })
                })
            });
            if let Some((name, _)) = changed {
                known.hot = Some(format!("{dir}/{name}"));
            }
        }
        listed.insert(dir.to_owned(), files.clone());
        Ok(files)
    }

    /// An own write or removal (`None`) in the listing of this round.
    fn note(&self, path: &str, size: Option<u64>) {
        let (dir, name) = split(path);
        let mut listed = self.listed.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(files) = listed.get_mut(dir) {
            match size {
                Some(size) => {
                    files.insert(name.to_owned(), (size, None));
                }
                None => {
                    files.remove(name);
                }
            }
        }
    }

    /// One `PUT`; keeps the listing and the cache in step.
    fn put(&self, path: &str, offset: u64, data: Vec<u8>) -> pa_vfs::Result<()> {
        let sent = self.api.call(
            "PUT",
            &format!("/v1/sync/file?path={}&offset={offset}", encode(path)),
            data.clone(),
        );
        let mut files = self.api.files();
        if let Err(e) = sent {
            // Written or not, nobody knows: read it again.
            files.remove(path);
            return Err(e);
        }
        let file = files.entry(path.to_owned()).or_default();
        let end = offset + data.len() as u64;
        let size = if offset == 0 { end } else { file.size.max(end) };
        file.wrote(offset, &data, size);
        drop(files);
        self.note(path, Some(size));
        Ok(())
    }
}

impl Vfs for KinoluneSyncFs {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        let files = self.list_rel(rel(dir))?;
        if files.is_empty() && !self.known_dir(rel(dir)) {
            return Err(VfsError::new(
                ErrorKind::NotFound,
                "no such folder in the cloud",
            ));
        }
        files
            .into_iter()
            .map(|(name, (size, updated))| {
                Ok(DirEntry {
                    path: dir.join(&name)?,
                    name,
                    metadata: file_meta(size, updated),
                })
            })
            .collect()
    }

    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        let p = rel(path);
        if self.known_dir(p) {
            return Ok(dir_meta());
        }
        let (dir, name) = split(p);
        if let Some((size, updated)) = self.list_rel(dir)?.get(name) {
            return Ok(file_meta(*size, *updated));
        }
        // Next to the journals there are only files: no need to ask.
        if !JOURNAL_DIRS.contains(&dir) && !self.list_rel(p)?.is_empty() {
            return Ok(dir_meta());
        }
        Err(VfsError::new(
            ErrorKind::NotFound,
            "no such file in the cloud",
        ))
    }

    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        let meta = self.stat(path)?;
        if meta.is_dir() {
            return Err(VfsError::new(
                ErrorKind::IsADirectory,
                "a folder, not a file",
            ));
        }
        let p = rel(path).to_owned();
        {
            let mut files = self.api.files();
            let file = files.entry(p.clone()).or_default();
            // What is kept counts only for the very same state: size and
            // time. An own write is of unknown time until it is listed.
            let same = file.size == meta.size
                && match (file.updated_ms, meta.modified_ms) {
                    (Some(had), Some(now)) => had == now,
                    (None, Some(_)) => !file.peeked,
                    _ => true,
                };
            if !same {
                file.pieces.clear();
            }
            file.size = meta.size;
            file.updated_ms = meta.modified_ms;
            file.peeked &= meta.modified_ms.is_none();
        }
        Ok(Box::new(CloudFile {
            api: Arc::clone(&self.api),
            path: p,
            size: meta.size,
        }))
    }

    fn as_write(&self) -> Option<&dyn VfsWrite> {
        Some(self)
    }
}

impl VfsWrite for KinoluneSyncFs {
    /// Folders are implicit on the server: nothing to send.
    fn create_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        if let Ok(mut d) = self.dirs.lock() {
            d.insert(rel(path).to_owned());
        }
        Ok(())
    }

    fn write_file(
        &self,
        path: &VfsPath,
        offset: u64,
        data: &mut dyn Read,
        len: u64,
    ) -> pa_vfs::Result<u64> {
        let p = rel(path);
        // Offset 0 creates or truncates (an empty file too).
        if len == 0 {
            self.put(p, offset, Vec::new())?;
            return Ok(0);
        }
        let mut written = 0u64;
        while written < len {
            let mut piece = Vec::new();
            let want = (len - written).min(CHUNK as u64);
            data.take(want)
                .read_to_end(&mut piece)
                .map_err(|e| VfsError::new(ErrorKind::Other, format!("read: {}", e.kind())))?;
            if piece.is_empty() {
                break;
            }
            let got = piece.len() as u64;
            self.put(p, offset + written, piece)?;
            written += got;
        }
        Ok(written)
    }

    fn rename(&self, _: &VfsPath, _: &VfsPath) -> pa_vfs::Result<()> {
        Err(VfsError::new(
            ErrorKind::Unsupported,
            "the cloud does not rename",
        ))
    }

    fn remove_file(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        let p = rel(path);
        self.api.files().remove(p);
        self.api.call(
            "DELETE",
            &format!("/v1/sync/file?path={}", encode(p)),
            Vec::new(),
        )?;
        self.note(p, None);
        Ok(())
    }

    fn remove_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        if let Ok(mut d) = self.dirs.lock() {
            d.remove(rel(path));
        }
        Ok(())
    }
}

/// A file of the storage read by ranges.
#[derive(Debug)]
struct CloudFile {
    api: Arc<Api>,
    path: String,
    size: u64,
}

impl ByteSource for CloudFile {
    fn size(&self) -> u64 {
        self.size
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        if offset >= self.size || buf.is_empty() {
            return Ok(0);
        }
        let len = (buf.len() as u64).min(READ).min(self.size - offset);
        let want = usize::try_from(len).unwrap_or(buf.len());
        if let Some(bytes) = self
            .api
            .files()
            .get(&self.path)
            .and_then(|f| f.get(offset, want))
        {
            buf[..want].copy_from_slice(bytes);
            return Ok(want);
        }
        // A little more than asked: the next reads are of the same place.
        let ask = len.max(READ_MIN).min(self.size - offset);
        let r = self.api.call(
            "GET",
            &format!(
                "/v1/sync/file?path={}&start={offset}&len={ask}",
                encode(&self.path)
            ),
            Vec::new(),
        )?;
        let n = r.body.len().min(want);
        buf[..n].copy_from_slice(&r.body[..n]);
        // A short answer means the file changed under us: not kept.
        if r.body.len() as u64 == ask
            && let Some(f) = self.api.files().get_mut(&self.path)
            && f.size == self.size
        {
            f.put(offset, r.body);
        }
        Ok(n)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn server_paths_drop_the_leading_slash() {
        let p = VfsPath::parse("/.kinolune/state/k1.jsonl").unwrap();
        assert_eq!(rel(&p), ".kinolune/state/k1.jsonl");
        assert_eq!(encode(rel(&p)), ".kinolune%2Fstate%2Fk1.jsonl");
    }
}

/// Our relay's grant for this app and its home servers (SUB-011).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct RelayGrant {
    /// The relay's URL.
    pub url: String,
    /// When the grant runs out (ms since the epoch); the app renews it
    /// well before.
    pub expires_ms: i64,
    /// The endpoints granted: this app's first.
    pub endpoints: Vec<String>,
}

/// Grants this app's iroh node `device` and the node ids of its home
/// servers `servers` the use of our relay (`POST /v1/relay/session`, a
/// Kinolune+ service token `aud = relay` and a proof by this device's key).
/// `base`: the backend's origin.
///
/// # Errors
///
/// [`ErrorKind::PermissionDenied`] without Kinolune+, others as the
/// backend answers.
pub fn relay_session(
    base: &str,
    auth: &dyn SyncAuth,
    device: &str,
    servers: &[String],
) -> pa_vfs::Result<RelayGrant> {
    const PATH: &str = "/v1/relay/session";
    let body = serde_json::json!({"device": device, "servers": servers});
    let token = auth.token()?;
    let bytes = body.to_string().into_bytes();
    let proof = auth.proof("POST", PATH, &bytes, &token)?;
    let req = Request::post(format!("{}{PATH}", base.trim_end_matches('/')))
        .bearer(&token)
        .header("kinolune-proof", proof)
        .json(&body);
    let r = Http::default().send(req)?;
    if r.ok() {
        return r.json("Kinolune+ relay grant");
    }
    Err(status_error("Kinolune+ relay", r.status))
}
