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
/// was started for ([`KinoluneSyncFs::heard`], [`KinoluneSyncFs::changed`])
/// saves the listing too. Cheap to clone; one per account.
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
    /// The number up to which nothing can be missing in `dirs`: less than
    /// `heard` after a guess ([`KinoluneSyncFs::peek`]).
    sure: Option<i64>,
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

/// What the event stream told about the writes of the other devices
/// (SYNC-025): the files written after the number `since`, each as it is now.
/// Deleted files are not in it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Changed {
    pub since: i64,
    pub files: Vec<ChangedFile>,
}

/// One file of [`Changed`]: its server path, size and time of the last write.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChangedFile {
    pub path: String,
    pub size: u64,
    pub updated_ms: i64,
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
        // What goes on from a piece joins it: a short journal is looked at
        // as a whole.
        let before = self.pieces.iter_mut().find(|(at, had)| {
            at.checked_add(had.len() as u64) == Some(offset)
                && had.len() + bytes.len() <= KEEP_PIECE
        });
        if let Some((_, had)) = before {
            had.extend_from_slice(&bytes);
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
    /// What the cache is certain of, see [`Known::sure`].
    sure: Option<i64>,
    /// This round took a guess ([`Self::peek`]) for the listing.
    guessed: AtomicBool,
    /// What was written up to `heard`, if the server said.
    changed: Option<Changed>,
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

/// The keys of the account as a member of the family (SUB-051), as the
/// backend keeps them.
#[derive(Clone, PartialEq, Eq)]
pub enum AccountKey {
    /// Nobody left any yet.
    None,
    /// The user does not want them there.
    Off,
    /// `id` of the member and the text with its keys.
    Kept { id: String, text: String },
}

impl AccountKey {
    /// What a change says it takes the place of.
    fn tag(&self) -> Option<&str> {
        match self {
            Self::None => None,
            Self::Off => Some("off"),
            Self::Kept { id, .. } => Some(id),
        }
    }
}

impl fmt::Debug for AccountKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "AccountKey({:?})", self.tag())
    }
}

const ACCOUNT_KEY: &str = "/v1/sync/key";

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
        let (then, sure) = {
            let mut known = cache.known();
            (known.heard.take(), known.sure)
        };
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
            sure,
            guessed: AtomicBool::new(false),
            changed: None,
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

    /// The files the others wrote up to the number of [`Self::heard`]. Told
    /// from the number of the last round on (or from before it), nothing is
    /// listed: only the new ends of these files are read. With a gap, or
    /// after a round that only guessed, it counts for nothing.
    #[must_use]
    pub fn changed(mut self, changed: Option<Changed>) -> Self {
        self.changed = changed;
        self
    }

    /// The keys of the account. `None`: a server that does not know them.
    pub fn account_key(&self) -> pa_vfs::Result<Option<AccountKey>> {
        #[derive(Deserialize)]
        struct Answer {
            state: String,
            id: Option<String>,
            key: Option<String>,
        }
        let r = match self.api.send("GET", ACCOUNT_KEY, Vec::new()) {
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
            r => r?,
        };
        let bad = || VfsError::new(ErrorKind::Other, "Kinolune+ cloud: unknown answer");
        let a: Answer = serde_json::from_slice(&r.body).map_err(|_| bad())?;
        match (a.state.as_str(), a.id, a.key) {
            ("none", ..) => Ok(Some(AccountKey::None)),
            ("off", ..) => Ok(Some(AccountKey::Off)),
            ("kept", Some(id), Some(text)) => Ok(Some(AccountKey::Kept { id, text })),
            _ => Err(bad()),
        }
    }

    /// Leaves `new` there in place of `old`. `false`: another device was
    /// faster, look again.
    pub fn set_account_key(&self, old: &AccountKey, new: &AccountKey) -> pa_vfs::Result<bool> {
        #[derive(Deserialize)]
        struct Answer {
            taken: bool,
        }
        let mut body = match new {
            AccountKey::Kept { id, text } => serde_json::json!({"id": id, "key": text}),
            AccountKey::None | AccountKey::Off => serde_json::json!({"off": true}),
        };
        body["instead"] = old.tag().into();
        let r = self
            .api
            .send("PUT", ACCOUNT_KEY, body.to_string().into_bytes())?;
        serde_json::from_slice::<Answer>(&r.body)
            .map(|a| a.taken)
            .map_err(|_| VfsError::new(ErrorKind::Other, "Kinolune+ cloud: unknown answer"))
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
        // The same number: nothing was looked at anew, a guess stays one.
        let same = self.heard.is_some() && self.heard == self.then;
        known.sure = if same || self.guessed.load(Ordering::Relaxed) {
            self.sure
        } else {
            self.heard
        };
    }

    /// The size of the journal at `path` now, if it still has the end known
    /// from when it was `had` long: what came after it is kept. `None`: that
    /// end is not known, the journal was written anew, or too much came.
    fn new_end(&self, path: &str, had: u64) -> pa_vfs::Result<Option<u64>> {
        let Some(from) = had.checked_sub(OVERLAP as u64) else {
            return Ok(None);
        };
        let end = {
            let kept = self.api.files();
            let file = kept.get(path).filter(|f| f.size == had);
            file.and_then(|f| f.get(from, OVERLAP)).map(<[u8]>::to_vec)
        };
        let Some(end) = end else {
            return Ok(None);
        };
        let r = self.api.call(
            "GET",
            &format!(
                "/v1/sync/file?path={}&start={from}&len={KEEP_PIECE}",
                encode(path)
            ),
            Vec::new(),
        )?;
        let Some(added) = r.body.strip_prefix(end.as_slice()) else {
            return Ok(None);
        };
        let size = had + added.len() as u64;
        // Whole lines, all of them.
        if r.file_size != Some(size) || added.last().is_some_and(|b| *b != b'\n') {
            return Ok(None);
        }
        if !added.is_empty() {
            let mut kept = self.api.files();
            let file = kept.entry(path.to_owned()).or_default();
            file.size = size;
            file.put(had, added.to_vec());
        }
        Ok(Some(size))
    }

    /// The files of `dir` after the writes the server named, without a
    /// listing. `None`: they do not follow on what is known, or one is gone.
    fn named(&self, dir: &str, changed: &Changed) -> pa_vfs::Result<Option<Files>> {
        // Named from before the last round is fine: they are as they are now.
        // A guess may have missed a write: they must reach back before it.
        let follows = |sure: i64| changed.since <= sure;
        if !self.sure.is_some_and(follows) || self.then.is_none() || self.heard <= self.then {
            return Ok(None);
        }
        let Some(mut files) = self.api.cache.known().dirs.get(dir).cloned() else {
            return Ok(None);
        };
        let mut newest: Option<&ChangedFile> = None;
        for f in &changed.files {
            let (folder, name) = split(&f.path);
            if folder != dir {
                continue;
            }
            if name.ends_with(".jsonl") && newest.is_none_or(|n| n.updated_ms <= f.updated_ms) {
                newest = Some(f);
            }
            let named = (f.size, Some(f.updated_ms));
            let known = files.get(name).copied();
            if known == Some(named) {
                continue;
            }
            let mut now = named;
            // The last round may have read more than was there when this was
            // told: a smaller size is not always a new journal.
            if let Some((had, at)) = known
                && (f.size >= had || at.is_none_or(|at| at > f.updated_ms))
                && f.size.saturating_sub(had) <= (KEEP_PIECE - OVERLAP) as u64
            {
                match self.new_end(&f.path, had) {
                    Ok(Some(size)) if size != f.size => {
                        now = (size, at.filter(|_| size == had));
                    }
                    Ok(Some(_)) => {}
                    Ok(None) => {
                        self.api.files().remove(&f.path);
                    }
                    Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
                    Err(e) => return Err(e),
                }
                if let Some(file) = self.api.files().get_mut(&f.path) {
                    file.updated_ms = now.1;
                    file.peeked = now.1.is_none();
                }
            }
            files.insert(name.to_owned(), now);
        }
        if let Some(f) = newest {
            self.api.cache.known().hot = Some(f.path.clone());
        }
        Ok(Some(files))
    }

    /// The files of `dir` when the one write since the last round went to
    /// the end of the journal that changed last; its new bytes are kept.
    /// `None`: it was something else, or the journal was written anew.
    ///
    /// The guess is wrong when two devices wrote. So the round does not count
    /// as certain of its number ([`Known::sure`]): names that begin there
    /// do not count, the folder is listed. Without names the number of the
    /// other write finds nothing new in this journal, then it is listed too.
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
        let size = match self.new_end(&path, entry.0) {
            Ok(Some(size)) if size > entry.0 => size,
            Ok(_) => return Ok(None),
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e),
        };
        *entry = (size, None);
        if let Some(file) = self.api.files().get_mut(&path) {
            file.updated_ms = None;
            file.peeked = true;
        }
        self.guessed.store(true, Ordering::Relaxed);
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
        let known = match &self.changed {
            Some(changed) => self.named(dir, changed)?,
            None => self.peek(dir)?,
        };
        if let Some(files) = known {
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

/// What an account used of our relay this month.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
pub struct RelayTraffic {
    pub used_bytes: i64,
    /// `None`: no limit.
    pub limit_bytes: Option<i64>,
    /// When the next month begins (ms since the epoch).
    pub resets_ms: i64,
}

/// Our relay does not serve this account for now (BUG-349). The grant is
/// kept: the relay lets its nodes in again by itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RelayRefusal {
    /// [`RELAY_LIMIT_REACHED`] or [`RELAY_FULL`].
    pub code: &'static str,
    pub traffic: Option<RelayTraffic>,
    /// `Retry-After`, seconds.
    pub retry_after: Option<u64>,
}

/// The account used up its traffic of the month at our relay (429).
pub const RELAY_LIMIT_REACHED: &str = "relay_limit_reached";
/// All subscribers together used up the relay's (503).
pub const RELAY_FULL: &str = "relay_full";
/// The backend has no relay to grant (503).
pub const RELAY_NOT_READY: &str = "relay_not_ready";

/// What the backend answered to [`relay_session`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RelaySession {
    Granted(RelayGrant),
    Refused(RelayRefusal),
    /// Our relay does not run yet ([`RELAY_NOT_READY`]): nothing to wait
    /// for or to look for at home.
    NotReady,
}

/// The refusal in a `429` or `503`; `None` for every other one of them (too
/// many requests, a backend that is starting).
fn relay_refusal(r: &crate::http::Response) -> Option<RelaySession> {
    #[derive(Deserialize)]
    struct Body {
        error: String,
        #[serde(default)]
        traffic: Option<serde_json::Value>,
    }
    let body: Body = serde_json::from_slice(&r.body).ok()?;
    let code = match (r.status, body.error.as_str()) {
        (429, RELAY_LIMIT_REACHED) => RELAY_LIMIT_REACHED,
        (503, RELAY_FULL) => RELAY_FULL,
        (503, RELAY_NOT_READY) => return Some(RelaySession::NotReady),
        _ => return None,
    };
    Some(RelaySession::Refused(RelayRefusal {
        code,
        // Numbers this build cannot read do not hide the refusal.
        traffic: body.traffic.and_then(|t| serde_json::from_value(t).ok()),
        retry_after: r.retry_after,
    }))
}

/// Grants this app's iroh node `device` and the node ids of its home
/// servers `servers` the use of our relay (`POST /v1/relay/session`, a
/// Kinolune+ service token `aud = relay` and a proof by this device's key).
/// `base`: the backend's origin. Asks once: a relay that is used up is an
/// answer ([`RelaySession::Refused`]), not a reason to try again; so is one
/// that does not run yet ([`RelaySession::NotReady`]).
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
) -> pa_vfs::Result<RelaySession> {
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
        return r.json("Kinolune+ relay grant").map(RelaySession::Granted);
    }
    if let Some(refusal) = relay_refusal(&r) {
        return Ok(refusal);
    }
    Err(status_error("Kinolune+ relay", r.status))
}

/// An answer of the metadata proxy ([`proxy_query`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProxyAnswer {
    pub status: u16,
    /// `Retry-After`, seconds.
    pub retry_after: Option<u64>,
    /// `Age`: how many seconds ago the provider said it.
    pub age: Option<u64>,
    pub body: String,
}

/// Largest answer of the metadata proxy.
const PROXY_LIMIT: u64 = 8 * 1024 * 1024;

/// The connections of the metadata proxy; one per account, cheap to clone.
#[derive(Debug, Clone)]
pub struct ProxyHttp(Http);

impl Default for ProxyHttp {
    fn default() -> Self {
        // Somebody waits for a poster: not as long as for a file.
        Self(Http::new(Duration::from_secs(5), Duration::from_secs(20)))
    }
}

/// One question to a metadata provider through our service
/// (`POST /v1/proxy/query`, SUB-014): `body` is `{provider, path, params}`,
/// the service token has `aud = proxy`. Every status is an answer.
/// `base`: the backend's origin.
///
/// # Errors
///
/// No answer: the token could not be got, the network.
pub fn proxy_query(
    http: &ProxyHttp,
    base: &str,
    auth: &dyn SyncAuth,
    body: &str,
) -> pa_vfs::Result<ProxyAnswer> {
    const PATH: &str = "/v1/proxy/query";
    let token = auth.token()?;
    let proof = auth.proof("POST", PATH, body.as_bytes(), &token)?;
    let mut req = Request::post(format!("{}{PATH}", base.trim_end_matches('/')))
        .bearer(&token)
        .header("kinolune-proof", proof)
        .header("content-type", "application/json");
    req.body = body.as_bytes().to_vec();
    req.limit = PROXY_LIMIT;
    let r = http.0.send(req)?;
    Ok(ProxyAnswer {
        status: r.status,
        retry_after: r.retry_after,
        age: r.age,
        body: String::from_utf8(r.body)
            .map_err(|_| VfsError::new(ErrorKind::Other, "Kinolune+ proxy: not a text"))?,
    })
}
