// SPDX-License-Identifier: MPL-2.0
//! Films and episodes deleted from the server by its owner (SRV-030).
//!
//! Whatever is in a library can be deleted, with nothing to set up first; the
//! owner may forbid it (`[folders] keep_files`). What is deleted goes to the
//! trash of its disk (`.kinolune-trash` in the library) with its subtitles and pictures,
//! comes back from there with its history, and leaves for good after
//! [`TRASH_KEEP`]. With `permanent` it goes at once.
//!
//! Only an administrator signed in with a password may do it: the devices of
//! the household sign in without one, a child's tablet among them.

use std::sync::Arc;
use std::time::Duration;

use axum::Json;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, Extension, Path as UrlPath, State};
use axum::http::StatusCode;
use pa_catalog::{Catalog, DeleteTargets, ItemRef, Source};
use pa_vfs::files::{self, Conflict, TRASH_KEEP, TrashItem};
use pa_vfs::media_delete::Reason;
use pa_vfs::{Vfs, VfsPath};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;
use crate::libraries::{Libraries, LibraryEvent};
use crate::media::catalog_error;

/// Items in one request: a long season fits, a whole library does not.
const MAX_ITEMS: usize = 2000;
/// How often what is old leaves the trash.
const PURGE_EVERY: Duration = Duration::from_secs(24 * 60 * 60);

/// Why the server does not delete here.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum DeletionBlock {
    /// The owner has forbidden it for the whole server.
    Off,
    /// The folder is mounted read-only, or its rights keep the server out.
    ReadOnly,
}

/// What to delete.
#[derive(Debug, Clone, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct DeletionRequest {
    /// Item ids: movies, shows, episodes (`m12`, `s3`, `e40`).
    #[serde(default)]
    pub items: Vec<String>,
    /// Media files by their id, as the list of files of a library gives
    /// them: one copy of a film that has several.
    #[serde(default)]
    pub files: Vec<i64>,
    /// At once and for good, past the trash.
    #[serde(default)]
    pub permanent: bool,
}

/// A file or folder that goes to the trash.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DeletionEntry {
    /// Library id.
    pub library_id: i64,
    /// Path inside the library.
    pub path: String,
    /// A folder that keeps nothing else.
    pub folder: bool,
    /// Bytes.
    pub size: u64,
    /// Why it goes.
    pub reason: DeletionReason,
}

/// Why something goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum DeletionReason {
    /// Asked for.
    Media,
    /// Subtitles, a cover or an info file of it.
    Satellite,
    /// A folder it leaves empty.
    Folder,
}

/// What a deletion takes, before anything goes.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DeletionPlan {
    /// The files and folders.
    pub entries: Vec<DeletionEntry>,
    /// Bytes of all of them.
    pub size: u64,
    /// Why it cannot be done; absent when it can.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub blocked: Option<DeletionBlock>,
    /// The folder [`blocked`](Self::blocked) is about.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub blocked_folder: Option<String>,
    /// Days it can be brought back.
    pub trash_days: u64,
}

/// What was deleted.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct Deleted {
    /// Files and folders.
    pub entries: u64,
}

/// Something in the trash of a library.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct TrashedItem {
    /// Library id.
    pub library_id: i64,
    /// Id inside that library's trash.
    pub id: String,
    /// Where it was, inside the library.
    pub path: String,
    /// A folder.
    pub folder: bool,
    /// When it was deleted, Unix ms.
    pub deleted_ms: i64,
    /// When it leaves for good, Unix ms.
    pub expires_ms: i64,
}

/// Whether the server may delete in library `source`.
fn block(
    catalog: &Catalog,
    keep_files: bool,
    source: &Source,
) -> Result<Option<DeletionBlock>, AuthError> {
    if keep_files {
        return Ok(Some(DeletionBlock::Off));
    }
    // No answer is not «read-only»: the disk or the helper that deletes is
    // away, and the advice is another one (BUG-833).
    let writable = catalog
        .source_writable(source.id)
        .map_err(|e| AuthError::Away(e.to_string()))?;
    Ok((!writable).then_some(DeletionBlock::ReadOnly))
}

fn parse_items(request: &DeletionRequest) -> Result<Vec<ItemRef>, AuthError> {
    let n = request.items.len() + request.files.len();
    if n == 0 || n > MAX_ITEMS {
        return Err(AuthError::Invalid(format!(
            "1 to {MAX_ITEMS} items or files"
        )));
    }
    request
        .items
        .iter()
        .map(|id| match id.parse() {
            Ok(ItemRef::Track(_)) | Err(_) => {
                Err(AuthError::Invalid(format!("bad item id {id:?}")))
            }
            Ok(item) => Ok(item),
        })
        .collect()
}

fn plan(
    catalog: &Catalog,
    keep_files: bool,
    targets: DeleteTargets<'_>,
) -> Result<DeletionPlan, AuthError> {
    let mut out = DeletionPlan {
        entries: Vec::new(),
        size: 0,
        blocked: None,
        blocked_folder: None,
        trash_days: TRASH_KEEP.as_secs() / 86_400,
    };
    let sources = catalog.sources().map_err(catalog_error)?;
    for part in catalog.plan_delete(targets).map_err(catalog_error)? {
        out.size += part.plan.size();
        out.entries
            .extend(part.plan.entries.iter().map(|e| DeletionEntry {
                library_id: part.source_id,
                path: e.path.as_str().trim_start_matches('/').to_owned(),
                folder: e.is_dir,
                size: e.size,
                reason: match e.reason {
                    Reason::Media => DeletionReason::Media,
                    Reason::Satellite => DeletionReason::Satellite,
                    Reason::EmptyFolder => DeletionReason::Folder,
                },
            }));
        let Some(source) = sources.iter().find(|s| s.id == part.source_id) else {
            continue;
        };
        if out.blocked.is_none()
            && let Some(why) = block(catalog, keep_files, source)?
        {
            out.blocked = Some(why);
            out.blocked_folder = source
                .local_root
                .as_ref()
                .map(|p| p.to_string_lossy().into_owned());
        }
    }
    if out.entries.is_empty() {
        return Err(AuthError::NotFound("no such item"));
    }
    Ok(out)
}

/// A library id and its folder.
type OpenLibrary = (i64, Arc<dyn Vfs>);

/// The libraries the server may delete in, with their folders.
fn open_libraries(catalog: &Catalog, keep_files: bool) -> Result<Vec<OpenLibrary>, AuthError> {
    let mut out = Vec::new();
    for source in catalog.sources().map_err(catalog_error)? {
        match block(catalog, keep_files, &source) {
            Ok(None) => {}
            Ok(Some(_)) => continue,
            Err(e) => {
                tracing::warn!(library = source.id, "trash not read: {e:?}");
                continue;
            }
        }
        match catalog.connect(source.id) {
            Ok(fs) => out.push((source.id, fs)),
            Err(e) => tracing::warn!(library = source.id, "trash not read: {e}"),
        }
    }
    Ok(out)
}

fn trash_of(libraries: &Libraries, library: i64) -> Result<Arc<dyn Vfs>, AuthError> {
    open_libraries(libraries.catalog(), libraries.keeps_files())?
        .into_iter()
        .find(|(l, _)| *l == library)
        .map(|(_, fs)| fs)
        .ok_or(AuthError::NotFound("no such item in the trash"))
}

fn trashed(library_id: i64, item: TrashItem) -> TrashedItem {
    let keep = i64::try_from(TRASH_KEEP.as_millis()).unwrap_or(i64::MAX);
    TrashedItem {
        library_id,
        id: item.id,
        path: item.original.as_str().trim_start_matches('/').to_owned(),
        folder: item.metadata.kind == pa_vfs::EntryKind::Dir,
        deleted_ms: item.deleted_ms,
        expires_ms: item.deleted_ms.saturating_add(keep),
    }
}

fn vfs_error(e: &pa_vfs::VfsError) -> AuthError {
    match e.kind() {
        pa_vfs::ErrorKind::NotFound => AuthError::NotFound("no such item in the trash"),
        pa_vfs::ErrorKind::AlreadyExists => AuthError::Conflict("a file is in the way"),
        pa_vfs::ErrorKind::PermissionDenied | pa_vfs::ErrorKind::ReadOnly => {
            AuthError::Forbidden(READ_ONLY)
        }
        pa_vfs::ErrorKind::InUse => AuthError::InUse(IN_USE),
        pa_vfs::ErrorKind::Unavailable => AuthError::Away(e.to_string()),
        _ => AuthError::Internal(e.to_string()),
    }
}

/// Why the server did not delete what the plan promised. Not a 403: that one
/// is about who asks, and an app answers it with a sign-in.
fn refused(e: pa_catalog::Error) -> AuthError {
    use pa_catalog::Error as E;
    match e {
        E::ReadOnly { .. } | E::Denied(_) => AuthError::Conflict(READ_ONLY),
        E::FileInUse(_) => AuthError::InUse(IN_USE),
        e => catalog_error(e),
    }
}

const IN_USE: &str = "another program is using the file";
const READ_ONLY: &str = "the folder of the library is read-only for the server";
const OFF: &str = "deleting from the libraries is switched off on this server";

async fn blocking<T: Send + 'static>(
    f: impl FnOnce() -> Result<T, AuthError> + Send + 'static,
) -> Result<T, AuthError> {
    tokio::task::spawn_blocking(f)
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
}

/// Empties what is older than [`TRASH_KEEP`], now and once a day.
pub(crate) fn schedule_purge(libraries: Libraries) -> Option<tokio::task::JoinHandle<()>> {
    if libraries.keeps_files() {
        return None;
    }
    Some(tokio::spawn(async move {
        let mut every = tokio::time::interval(PURGE_EVERY);
        loop {
            every.tick().await;
            let l = libraries.clone();
            let done = blocking(move || {
                for (id, fs) in open_libraries(l.catalog(), l.keeps_files())? {
                    if let Err(e) = crate::upload::purge(fs.as_ref(), files::now_ms()) {
                        tracing::warn!(library = id, "unfinished uploads not looked at: {e}");
                    }
                    match files::purge_trash(fs.as_ref(), files::now_ms(), TRASH_KEEP) {
                        Ok(0) => {}
                        Ok(n) => tracing::info!(library = id, items = n, "trash emptied"),
                        Err(e) => tracing::warn!(library = id, "trash not emptied: {e}"),
                    }
                }
                Ok(())
            });
            if let Err(e) = done.await {
                tracing::warn!("trash not looked at: {e}");
            }
        }
    }))
}

// --- handlers -----------------------------------------------------------------

type Who = Option<Extension<Principal>>;

fn admin(auth: &Auth, who: Who, peer: std::net::SocketAddr) -> Result<(), AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())
}

/// A checked [`DeletionRequest`].
struct Wanted {
    items: Vec<ItemRef>,
    files: Vec<i64>,
    permanent: bool,
}

impl Wanted {
    fn targets(&self) -> DeleteTargets<'_> {
        DeleteTargets {
            items: &self.items,
            files: &self.files,
        }
    }
}

fn parse(body: &Bytes) -> Result<Wanted, AuthError> {
    let request: DeletionRequest = serde_json::from_slice(body)
        .map_err(|e| AuthError::Invalid(format!("request body: {e}")))?;
    Ok(Wanted {
        items: parse_items(&request)?,
        files: request.files,
        permanent: request.permanent,
    })
}

/// Tells what deleting some items takes.
///
/// The files with their subtitles and pictures, and whether the server may
/// delete them. Changes nothing. For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/deletions/plan",
    tag = "libraries",
    operation_id = "planDeletion",
    request_body = DeletionRequest,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "What goes, or why it cannot", body = DeletionPlan),
        (status = 400, description = "Bad item ids", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such items", body = ApiError),
        (status = 503, description = "The disk, or the helper that deletes, does not answer", body = ApiError),
    )
)]
pub(crate) async fn plan_deletion(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    body: Bytes,
) -> Result<Json<DeletionPlan>, AuthError> {
    admin(&auth, who, peer)?;
    let wanted = parse(&body)?;
    let out = blocking(move || {
        plan(
            libraries.catalog(),
            libraries.keeps_files(),
            wanted.targets(),
        )
    })
    .await?;
    Ok(Json(out))
}

/// Deletes films, shows or episodes, to the trash or for good.
///
/// With their subtitles and pictures; their history stays. All of them or
/// none: a folder the server cannot change refuses the whole request.
/// For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/deletions",
    tag = "libraries",
    operation_id = "deleteItems",
    request_body = DeletionRequest,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Deleted", body = Deleted),
        (status = 400, description = "Bad item ids", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or switched off", body = ApiError),
        (status = 404, description = "No such items", body = ApiError),
        (status = 409, description = "The folder is read-only for the server", body = ApiError),
        (status = 423, description = "Another program is using a file", body = ApiError),
        (status = 503, description = "The disk, or the helper that deletes, does not answer", body = ApiError),
    )
)]
pub(crate) async fn delete_items(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    body: Bytes,
) -> Result<Json<Deleted>, AuthError> {
    admin(&auth, who, peer)?;
    let wanted = parse(&body)?;
    let entries = blocking(move || {
        let what = plan(
            libraries.catalog(),
            libraries.keeps_files(),
            wanted.targets(),
        )?;
        match what.blocked {
            Some(DeletionBlock::Off) => return Err(AuthError::Forbidden(OFF)),
            Some(DeletionBlock::ReadOnly) => return Err(AuthError::Conflict(READ_ONLY)),
            None => {}
        }
        let done = libraries
            .catalog()
            .delete_items(wanted.targets(), wanted.permanent)
            .map_err(refused)?;
        tracing::info!(
            entries = done.entries,
            permanent = wanted.permanent,
            "deleted from the libraries"
        );
        libraries.tell(LibraryEvent::LibrariesChanged);
        Ok(done.entries)
    })
    .await?;
    Ok(Json(Deleted { entries }))
}

/// The trash of the libraries, what was deleted last first.
///
/// For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/deletions",
    tag = "libraries",
    operation_id = "listDeletions",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The trash", body = Vec<TrashedItem>),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn trash(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
) -> Result<Json<Vec<TrashedItem>>, AuthError> {
    admin(&auth, who, peer)?;
    let items = blocking(move || {
        let mut out = Vec::new();
        for (id, fs) in open_libraries(libraries.catalog(), libraries.keeps_files())? {
            let items = files::list_trash(fs.as_ref()).map_err(|e| vfs_error(&e))?;
            out.extend(items.into_iter().map(|i| trashed(id, i)));
        }
        out.sort_by_key(|i| std::cmp::Reverse(i.deleted_ms));
        Ok(out)
    })
    .await?;
    Ok(Json(items))
}

/// Brings something back from the trash.
///
/// To the place it was at; a file already there is not overwritten (409).
/// For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/deletions/{library}/{id}/restore",
    tag = "libraries",
    operation_id = "restoreDeletion",
    params(
        ("library" = i64, Path, description = "Library id"),
        ("id" = String, Path, description = "Id in the trash"),
    ),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "It is back"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or the folder is read-only", body = ApiError),
        (status = 404, description = "Not in the trash", body = ApiError),
        (status = 409, description = "A file is in the way", body = ApiError),
    )
)]
pub(crate) async fn restore(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    UrlPath((library, id)): UrlPath<(i64, String)>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, who, peer)?;
    blocking(move || {
        let fs = trash_of(&libraries, library)?;
        let back = files::restore(fs.as_ref(), &id, Conflict::Skip).map_err(|e| vfs_error(&e))?;
        if back.skipped {
            return Err(AuthError::Conflict("a file is in the way"));
        }
        // The film is there again at once; a scan would find it anyway.
        let folder = back.path.parent().unwrap_or_else(VfsPath::root);
        if let Err(e) =
            libraries
                .catalog()
                .rescan_folders(library, &[folder], &pa_catalog::CancelToken::new())
        {
            tracing::warn!(library, "restored, not listed yet: {e}");
            libraries.request_scan(Some(library));
        }
        libraries.tell(LibraryEvent::LibrariesChanged);
        Ok(())
    })
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Deletes something in the trash for good.
///
/// For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/deletions/{library}/{id}",
    tag = "libraries",
    operation_id = "purgeDeletion",
    params(
        ("library" = i64, Path, description = "Library id"),
        ("id" = String, Path, description = "Id in the trash"),
    ),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Gone"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or the folder is read-only", body = ApiError),
        (status = 404, description = "Not in the trash", body = ApiError),
    )
)]
pub(crate) async fn purge(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    UrlPath((library, id)): UrlPath<(i64, String)>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, who, peer)?;
    blocking(move || {
        let fs = trash_of(&libraries, library)?;
        files::delete_from_trash(fs.as_ref(), &id).map_err(|e| vfs_error(&e))?;
        Ok(())
    })
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use axum::http::StatusCode;
    use axum::response::IntoResponse as _;

    use super::*;

    /// BUG-833: what is in the way has a status of its own, and none of them
    /// is the one of a person who is not the owner.
    #[test]
    fn what_is_in_the_way_has_its_own_status() {
        use pa_vfs::{ErrorKind, VfsError};
        let status = |e: pa_catalog::Error| refused(e).into_response().status();
        let busy = VfsError::new(ErrorKind::InUse, "x");
        assert_eq!(status(busy.into()), StatusCode::LOCKED);
        let fixed = std::io::Error::from(std::io::ErrorKind::ReadOnlyFilesystem);
        let fixed = VfsError::from_io(fixed, "x");
        assert_eq!(status(fixed.into()), StatusCode::CONFLICT);
        let kept = pa_catalog::Error::Denied("x".into());
        assert_eq!(status(kept), StatusCode::CONFLICT);
        let away = vfs_error(&VfsError::new(ErrorKind::Unavailable, "x"));
        let away = away.into_response().status();
        assert_eq!(away, StatusCode::SERVICE_UNAVAILABLE);
    }
}
