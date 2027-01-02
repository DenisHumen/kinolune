// SPDX-License-Identifier: MPL-2.0
//! Films and music sent to a library from the app (SRV-037).
//!
//! The app sends a file in pieces. They grow in a folder of their own
//! (`.kinolune-uploads`) on the disk the file is for, which no scan reads, and the
//! last piece puts the whole file where it belongs: nobody ever sees a half of
//! a film. What is there stays when the connection, the app or the server
//! goes away; the app asks how much came and goes on from there. The name of
//! the unfinished file is a key the app makes of its contents, so the same
//! film sent by two phones is one file, and two films of one name are two.
//!
//! Only who may delete may add: an administrator signed in with a password,
//! on a server that is allowed to change its folders ([`crate::deletion`]).

use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use axum::Json;
use axum::body::Body;
use axum::extract::{ConnectInfo, Extension, Path as UrlPath, Query, State};
use axum::http::StatusCode;
use pa_storage::{FsStats as _, SystemFs};
use pa_vfs::files::{PART_SUFFIX, Touched, UPLOADS_DIR};
use pa_vfs::{ErrorKind, Vfs, VfsError, VfsPath, VfsWrite};
use serde::{Deserialize, Serialize};
use utoipa::{IntoParams, ToSchema};

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;
use crate::libraries::{Libraries, LibraryEvent};
use crate::media::catalog_error;

/// The longest piece in one request.
const MAX_PIECE: usize = 16 * 1024 * 1024;
/// Room that stays free for the server itself.
const RESERVE: u64 = 512 * 1024 * 1024;
/// Folders above the file, and the file.
const MAX_DEPTH: usize = 8;
/// What nobody went on with leaves after this.
const KEEP_UNFINISHED: Duration = Duration::from_secs(7 * 24 * 60 * 60);

const OFF: &str = "this server does not change the folders of its libraries";
const READ_ONLY: &str = "the folder of the library is read-only for the server";

/// Where a file goes.
#[derive(Debug, Clone, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub struct UploadTarget {
    /// Path inside the library, folders and name: `Dune (2021)/Dune.mkv`.
    pub path: String,
    /// Bytes of the whole file.
    pub size: u64,
}

/// A piece of a file.
#[derive(Debug, Clone, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub struct UploadPiece {
    /// Path inside the library, folders and name.
    pub path: String,
    /// Bytes of the whole file.
    pub size: u64,
    /// Where the piece begins: what the server has of the file so far.
    pub offset: u64,
}

/// How far a file got.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct Upload {
    /// Bytes the server has.
    pub received: u64,
    /// The file is whole and in the library.
    pub done: bool,
    /// Where it is, inside the library, once it is done. Another name than
    /// asked for when a different file had that one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
}

/// One at a time: a piece goes in only at the end of what is there.
static WRITING: Mutex<()> = Mutex::new(());

/// A checked request.
struct Job {
    fs: Arc<dyn Vfs>,
    /// The folder of the disk it goes to.
    disk: PathBuf,
    path: VfsPath,
    part: VfsPath,
    size: u64,
}

fn vfs_error(e: &VfsError) -> AuthError {
    match e.kind() {
        ErrorKind::PermissionDenied => AuthError::Forbidden(READ_ONLY),
        ErrorKind::StorageFull => AuthError::Full,
        ErrorKind::AlreadyExists | ErrorKind::NotADirectory => {
            AuthError::Conflict("a file is in the way of the folder")
        }
        _ => AuthError::Internal(e.to_string()),
    }
}

/// `path` as a place for a film, a song or what goes with one.
fn place(path: &str) -> Result<VfsPath, AuthError> {
    let bad = |why: &str| AuthError::Invalid(format!("path: {why}"));
    let path = VfsPath::parse(path).map_err(|e| bad(&e.to_string()))?;
    let names: Vec<&str> = path.components().collect();
    if names.is_empty() || names.len() > MAX_DEPTH {
        return Err(bad("a file in a few folders"));
    }
    let odd = |n: &&str| {
        n.starts_with('.')
            || n.trim() != *n
            || n.len() > 255
            || n.contains('\\')
            || n.ends_with(PART_SUFFIX)
            || n.chars().any(char::is_control)
    };
    if names.iter().any(odd) {
        return Err(bad("hidden or unusual name"));
    }
    let name = names[names.len() - 1];
    let known = pa_scanner::media_kind(name).is_some()
        || pa_scanner::is_disc_file(name)
        || pa_vfs::media_delete::is_accessory(name);
    if !known {
        return Err(bad("not a film, music or what goes with them"));
    }
    Ok(path)
}

/// The disk `path` is on: the library itself or the innermost mount in it.
fn disk_of(path: &VfsPath, mounts: Vec<VfsPath>) -> VfsPath {
    let above = |m: &VfsPath| {
        let mut all = path.components();
        m.components().all(|c| all.next() == Some(c))
    };
    let mounts = mounts.into_iter().filter(above);
    mounts
        .max_by_key(|m| m.components().count())
        .unwrap_or_else(VfsPath::root)
}

/// The unfinished file of `key` on `disk`; keeps the extension of `path`.
fn part(key: &str, disk: &VfsPath, path: &VfsPath) -> Result<VfsPath, AuthError> {
    let plain = |b: u8| b.is_ascii_digit() || (b'a'..=b'f').contains(&b);
    if key.len() != 32 || !key.bytes().all(plain) {
        return Err(AuthError::Invalid("key: 32 hexadecimal digits".into()));
    }
    let name = path.file_name().unwrap_or_default();
    let ext = name.rsplit_once('.').map_or("", |(_, ext)| ext);
    disk.join(UPLOADS_DIR)
        .and_then(|dir| dir.join(&format!("{key}.{ext}{PART_SUFFIX}")))
        .map_err(|e| AuthError::Invalid(e.to_string()))
}

impl Job {
    fn new(
        libraries: &Libraries,
        library: i64,
        key: &str,
        path: &str,
        size: u64,
    ) -> Result<Self, AuthError> {
        if libraries.keeps_files() {
            return Err(AuthError::Forbidden(OFF));
        }
        if size == 0 || i64::try_from(size).is_err() {
            return Err(AuthError::Invalid("size: an empty file".into()));
        }
        let path = place(path)?;
        let catalog = libraries.catalog();
        let root = catalog
            .sources()
            .map_err(catalog_error)?
            .into_iter()
            .find(|s| s.id == library)
            .and_then(|s| s.local_root)
            .ok_or(AuthError::NotFound("no such library"))?;
        let fs = catalog.connect(library).map_err(catalog_error)?;
        let disk = disk_of(&path, fs.mounts());
        let part = part(key, &disk, &path)?;
        Ok(Self {
            fs,
            disk: disk.components().fold(root, |dir, name| dir.join(name)),
            path,
            part,
            size,
        })
    }

    fn writer(&self) -> Result<&dyn VfsWrite, AuthError> {
        self.fs.as_write().ok_or(AuthError::Forbidden(READ_ONLY))
    }

    /// Size of the file at `path`; `None` when there is none.
    fn size_of(&self, path: &VfsPath) -> Result<Option<u64>, AuthError> {
        match self.fs.stat(path) {
            Ok(m) => Ok(Some(m.size)),
            Err(e) if e.kind() == ErrorKind::NotFound => Ok(None),
            Err(e) => Err(vfs_error(&e)),
        }
    }

    /// The same name and the same size: it came whole, and only the answer
    /// was lost.
    fn is_there(&self) -> Result<bool, AuthError> {
        Ok(self.size_of(&self.path)? == Some(self.size))
    }

    fn done(&self, path: &VfsPath) -> Upload {
        Upload {
            received: self.size,
            done: true,
            path: Some(path.as_str().trim_start_matches('/').to_owned()),
        }
    }

    fn state(&self) -> Result<Upload, AuthError> {
        if self.is_there()? {
            return Ok(self.done(&self.path));
        }
        Ok(Upload {
            received: self.size_of(&self.part)?.unwrap_or(0),
            done: false,
            path: None,
        })
    }

    /// Makes `dir` with the folders above it.
    fn make_folders(&self, dir: &VfsPath) -> Result<(), AuthError> {
        let w = self.writer()?;
        let mut at = VfsPath::root();
        for name in dir.components() {
            at = at.join(name).map_err(|e| vfs_error(&e))?;
            if self.fs.stat(&at).is_ok_and(|m| m.is_dir()) {
                continue;
            }
            match w.create_dir(&at) {
                // Somebody else made it meanwhile.
                Err(e)
                    if e.kind() == ErrorKind::AlreadyExists
                        && self.fs.stat(&at).is_ok_and(|m| m.is_dir()) => {}
                r => r.map_err(|e| vfs_error(&e))?,
            }
        }
        Ok(())
    }

    /// The path asked for, or `name (2).mkv`, … when another file has it.
    fn free_path(&self) -> Result<VfsPath, AuthError> {
        if self.size_of(&self.path)?.is_none() {
            return Ok(self.path.clone());
        }
        let name = self.path.file_name().unwrap_or_default();
        let (stem, ext) = name.rsplit_once('.').unwrap_or((name, ""));
        let dir = self.path.parent().unwrap_or_else(VfsPath::root);
        for n in 2..1000 {
            let path = dir
                .join(&format!("{stem} ({n}).{ext}"))
                .map_err(|e| vfs_error(&e))?;
            if self.size_of(&path)?.is_none() {
                return Ok(path);
            }
        }
        Err(AuthError::Conflict("no free name"))
    }

    fn put(&self, offset: u64, piece: &[u8]) -> Result<Upload, AuthError> {
        let _one = WRITING.lock().unwrap_or_else(PoisonError::into_inner);
        if self.is_there()? {
            return Ok(self.done(&self.path));
        }
        let len = piece.len() as u64;
        let end = offset.checked_add(len).filter(|end| *end <= self.size);
        let end = end.ok_or_else(|| AuthError::Invalid("more than the whole file".into()))?;
        if self.size_of(&self.part)?.unwrap_or(0) != offset {
            return Err(AuthError::Conflict("the file goes on from another place"));
        }
        let w = self.writer()?;
        if len > 0 {
            let free = SystemFs
                .space(&self.disk)
                .map_err(|e| AuthError::Internal(e.to_string()))?
                .available;
            if free < (self.size - offset).saturating_add(RESERVE) {
                return Err(AuthError::Full);
            }
            if offset == 0 {
                self.make_folders(&self.part.parent().unwrap_or_else(VfsPath::root))?;
            }
            w.write_file(&self.part, offset, &mut &*piece, len)
                .map_err(|e| vfs_error(&e))?;
        }
        if end < self.size {
            return Ok(Upload {
                received: end,
                done: false,
                path: None,
            });
        }
        self.make_folders(&self.path.parent().unwrap_or_else(VfsPath::root))?;
        let path = self.free_path()?;
        w.rename(&self.part, &path).map_err(|e| vfs_error(&e))?;
        Ok(self.done(&path))
    }

    fn forget(&self) -> Result<(), AuthError> {
        let _one = WRITING.lock().unwrap_or_else(PoisonError::into_inner);
        match self.writer()?.remove_file(&self.part) {
            Err(e) if e.kind() != ErrorKind::NotFound => Err(vfs_error(&e)),
            _ => Ok(()),
        }
    }
}

/// The new file is in the library at once; the watcher would find it anyway.
fn show(libraries: &Libraries, library: i64, path: &str) {
    let dir = VfsPath::parse(path).ok().and_then(|p| p.parent());
    let touched = Touched {
        dir: dir.unwrap_or_else(VfsPath::root),
        recursive: false,
    };
    let cancel = pa_catalog::CancelToken::new();
    if let Err(e) = libraries
        .catalog()
        .refresh_after_write(library, &[touched], &cancel)
    {
        tracing::warn!(library, "uploaded, not listed yet: {e}");
        libraries.request_scan(Some(library));
    }
    // The title and the poster too: the watcher finds nothing new after this.
    libraries.recognition_changed();
}

/// Deletes unfinished files nobody went on with for [`KEEP_UNFINISHED`].
pub(crate) fn purge(fs: &dyn Vfs, now_ms: i64) -> Result<usize, VfsError> {
    let Some(w) = fs.as_write() else {
        return Ok(0);
    };
    let keep = i64::try_from(KEEP_UNFINISHED.as_millis()).unwrap_or(i64::MAX);
    let mut entries = Vec::new();
    for disk in std::iter::once(VfsPath::root()).chain(fs.mounts()) {
        match fs.list(&disk.join(UPLOADS_DIR)?) {
            Err(e) if e.kind() == ErrorKind::NotFound => {}
            r => entries.extend(r?),
        }
    }
    let mut gone = 0;
    for e in entries {
        let old = e.metadata.modified_ms.is_some_and(|at| now_ms - at > keep);
        if old && e.metadata.is_file() && e.name.ends_with(PART_SUFFIX) {
            w.remove_file(&e.path)?;
            gone += 1;
        }
    }
    Ok(gone)
}

// --- handlers -----------------------------------------------------------------

type Who = Option<Extension<Principal>>;

fn admin(auth: &Auth, who: Who, peer: std::net::SocketAddr) -> Result<(), AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())
}

async fn blocking<T: Send + 'static>(
    f: impl FnOnce() -> Result<T, AuthError> + Send + 'static,
) -> Result<T, AuthError> {
    tokio::task::spawn_blocking(f)
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
}

/// How much of a file the server has.
///
/// Asked before the first piece and after a broken connection. Refused where
/// the server cannot write. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/libraries/{id}/uploads/{key}",
    tag = "libraries",
    operation_id = "getUpload",
    params(
        ("id" = i64, Path, description = "Library id"),
        ("key" = String, Path, description = "32 hexadecimal digits the app makes of the contents of the file"),
        UploadTarget,
    ),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "How far it got", body = Upload),
        (status = 400, description = "Not a file of a library", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or the folder is read-only", body = ApiError),
        (status = 404, description = "No such library", body = ApiError),
    )
)]
pub(crate) async fn state(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    UrlPath((id, key)): UrlPath<(i64, String)>,
    Query(to): Query<UploadTarget>,
    who: Who,
) -> Result<Json<Upload>, AuthError> {
    admin(&auth, who, peer)?;
    let state = blocking(move || {
        let job = Job::new(&libraries, id, &key, &to.path, to.size)?;
        if !libraries
            .catalog()
            .source_writable(id)
            .map_err(catalog_error)?
        {
            return Err(AuthError::Forbidden(READ_ONLY));
        }
        job.state()
    })
    .await?;
    Ok(Json(state))
}

/// Takes the next piece of a file, at most 16 MiB.
///
/// `offset` is what the server has so far; anything else is refused with 409,
/// and the app asks how much there is. The last piece puts the file into the
/// library; when all bytes are there already, an empty piece does.
/// For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/libraries/{id}/uploads/{key}",
    tag = "libraries",
    operation_id = "putUpload",
    params(
        ("id" = i64, Path, description = "Library id"),
        ("key" = String, Path, description = "32 hexadecimal digits the app makes of the contents of the file"),
        UploadPiece,
    ),
    request_body(content = Vec<u8>, content_type = "application/octet-stream"),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Taken", body = Upload),
        (status = 400, description = "Not a file of a library, or too long a piece", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or the folder is read-only", body = ApiError),
        (status = 404, description = "No such library", body = ApiError),
        (status = 409, description = "The file goes on from another place", body = ApiError),
        (status = 507, description = "Not enough room on the disk", body = ApiError),
    )
)]
pub(crate) async fn piece(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    UrlPath((id, key)): UrlPath<(i64, String)>,
    Query(to): Query<UploadPiece>,
    who: Who,
    body: Body,
) -> Result<Json<Upload>, AuthError> {
    admin(&auth, who, peer)?;
    let bytes = axum::body::to_bytes(body, MAX_PIECE)
        .await
        .map_err(|e| AuthError::Invalid(format!("request body: {e}")))?;
    let state = blocking(move || {
        let done = Job::new(&libraries, id, &key, &to.path, to.size)?.put(to.offset, &bytes)?;
        if let Some(path) = done.path.clone() {
            tracing::info!(library = id, size = to.size, "a file came from the app");
            // Recognizing takes longer than the app should wait.
            std::thread::spawn(move || show(&libraries, id, &path));
        }
        Ok(done)
    })
    .await?;
    Ok(Json(state))
}

/// Forgets an unfinished file.
///
/// For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/libraries/{id}/uploads/{key}",
    tag = "libraries",
    operation_id = "cancelUpload",
    params(
        ("id" = i64, Path, description = "Library id"),
        ("key" = String, Path, description = "32 hexadecimal digits the app makes of the contents of the file"),
        UploadTarget,
    ),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Gone"),
        (status = 400, description = "Not a file of a library", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or the folder is read-only", body = ApiError),
        (status = 404, description = "No such library", body = ApiError),
    )
)]
pub(crate) async fn cancel(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    UrlPath((id, key)): UrlPath<(i64, String)>,
    Query(to): Query<UploadTarget>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, who, peer)?;
    blocking(move || Job::new(&libraries, id, &key, &to.path, to.size)?.forget()).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_places_for_films_are_taken() {
        for good in [
            "Dune.mkv",
            "Dark/Season 1/Dark.S01E01.mkv",
            "a/b.srt",
            "a/cover.jpg",
        ] {
            place(good).expect(good);
        }
        for bad in [
            "",
            "Dune",
            "run.sh",
            "../Dune.mkv",
            ".ssh/a.mkv",
            "a/.b.mkv",
            "a /b.mkv",
            "a\\b.mkv",
            "1/2/3/4/5/6/7/8/9.mkv",
            "Dune.mkv.part",
        ] {
            assert!(place(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn the_key_is_no_path() {
        let film = place("Dune.mkv").unwrap();
        let key = &"0123456789abcdef".repeat(2);
        assert_eq!(
            part(key, &VfsPath::root(), &film).unwrap().as_str(),
            format!("/.kinolune-uploads/{key}.mkv.part")
        );
        for bad in [
            "",
            "0",
            "../3456789abcdef0123456789abcdef",
            &key.to_uppercase(),
        ] {
            assert!(part(bad, &VfsPath::root(), &film).is_err(), "{bad}");
        }
    }

    #[test]
    fn a_file_grows_on_the_disk_it_is_for() {
        let p = |s: &str| VfsPath::parse(s).unwrap();
        let on = |s: &str| disk_of(&p(s), vec![p("/pool"), p("/pool/old"), p("/po")]);
        assert_eq!(on("/Dune.mkv"), VfsPath::root());
        assert_eq!(on("/pool/Dune.mkv"), p("/pool"));
        assert_eq!(on("/pool/old/Dune.mkv"), p("/pool/old"));
        assert_eq!(on("/pools/Dune.mkv"), VfsPath::root());
    }

    #[test]
    fn what_nobody_finished_leaves_after_a_week() {
        let tmp = tempfile::tempdir().unwrap();
        let fs = pa_vfs::LocalFs::new(tmp.path()).unwrap();
        let dir = tmp.path().join(UPLOADS_DIR);
        std::fs::create_dir(&dir).unwrap();
        std::fs::write(dir.join("a.mkv.part"), "x").unwrap();
        let day = 24 * 60 * 60 * 1000;
        assert_eq!(purge(&fs, pa_vfs::files::now_ms() + 6 * day).unwrap(), 0);
        assert_eq!(purge(&fs, pa_vfs::files::now_ms() + 8 * day).unwrap(), 1);
        assert!(!dir.join("a.mkv.part").exists());
    }
}
