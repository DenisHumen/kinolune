// SPDX-License-Identifier: MPL-2.0
//! «Удалить» in the app (LIB-029): the files of a film, an episode, a whole
//! show or a track (an album is its tracks) leave their source together
//! with subtitles, covers and the folders they leave empty
//! (`pa_vfs::media_delete`), and the library forgets them. LIB-033: the watch history stays — "watched"
//! and the position are kept under the item's stable keys (TMDB ids, the
//! file fingerprint), so the same film or episode found again later (a new
//! download, another source) has them back, and other devices are not
//! touched; forgetting it is the separate "Mark unwatched".
//!
//! SRV-030: the user's own server is read-only for the app and deletes its
//! files itself when its owner asks ([`pa_vfs::MediaDeleter`]).
//!
//! LIB-034: a file may be in the library by several ways. A source that only
//! reads (the user's own server) does not stand in the way of deleting the
//! same file through one that writes, and is not a second line of the
//! confirmation; afterwards it is asked whether it still has the file.

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use pa_library::rusqlite::{self, Connection, params};
use pa_scanner::CancelToken;
use pa_vfs::files::Touched;
use pa_vfs::media_delete::{self, DeletionPlan};
use pa_vfs::{DeletionAnswer, ErrorKind, Vfs, VfsError, VfsPath};

use crate::items::ItemRef;
use crate::{Catalog, Error};

/// What deleting some items takes from one source.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SourceDeletion {
    pub source_id: i64,
    pub plan: DeletionPlan,
}

/// After [`Catalog::delete_items`].
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DeleteReport {
    /// Entries deleted (or moved to the trash): files and whole folders.
    pub entries: u64,
    /// Media files the library dropped.
    pub removed: u64,
}

const FILES_OF_WORK: &str =
    "SELECT DISTINCT f.source_id, f.path, f.id, f.size_bytes, f.oshash FROM matches m
    JOIN files f ON f.id = m.file_id
    WHERE m.work_id = ?1 AND m.state <> 'rejected' AND f.missing_since_ms IS NULL";

const FILES_OF_EPISODE: &str =
    "SELECT DISTINCT f.source_id, f.path, f.id, f.size_bytes, f.oshash FROM match_episodes me
    JOIN matches m ON m.id = me.match_id AND m.state <> 'rejected'
    JOIN files f ON f.id = m.file_id
    WHERE me.episode_id = ?1 AND f.missing_since_ms IS NULL";

/// With the other ways to the song: the lists show it once.
const FILES_OF_TRACK: &str = "SELECT f.source_id, f.path, f.id, f.size_bytes, f.oshash
    FROM music_tracks o JOIN files fo ON fo.id = o.file_id
    JOIN files f ON f.id = fo.id
                 OR (f.oshash = fo.oshash AND f.size_bytes = fo.size_bytes
                     AND EXISTS (SELECT 1 FROM music_tracks t WHERE t.file_id = f.id
                                   AND (t.album_id = o.album_id OR f.source_id <> fo.source_id)))
    WHERE o.id = ?1 AND f.missing_since_ms IS NULL";

const FILE: &str = "SELECT f.source_id, f.path, f.id, f.size_bytes, f.oshash FROM files f
    WHERE f.id = ?1 AND f.missing_since_ms IS NULL";

/// What to delete: whole items, and single media files by their `files` id.
#[derive(Debug, Clone, Copy, Default)]
pub struct DeleteTargets<'a> {
    pub items: &'a [ItemRef],
    /// A file of a film that has several (SRV-030: the app names files, the
    /// server's items may be cut differently).
    pub files: &'a [i64],
}

impl<'a> From<&'a [ItemRef]> for DeleteTargets<'a> {
    fn from(items: &'a [ItemRef]) -> Self {
        Self { items, files: &[] }
    }
}

impl<'a, const N: usize> From<&'a [ItemRef; N]> for DeleteTargets<'a> {
    fn from(items: &'a [ItemRef; N]) -> Self {
        items.as_slice().into()
    }
}

impl<'a> From<&'a Vec<ItemRef>> for DeleteTargets<'a> {
    fn from(items: &'a Vec<ItemRef>) -> Self {
        items.as_slice().into()
    }
}

/// The query of the present files of `item` and its id.
fn files_query(item: ItemRef) -> (&'static str, i64) {
    match item {
        ItemRef::Movie(w) | ItemRef::Show(w) => (FILES_OF_WORK, w),
        ItemRef::Episode(e) => (FILES_OF_EPISODE, e),
        ItemRef::Track(t) => (FILES_OF_TRACK, t),
    }
}

/// A present media file: where it is in its source and its `files` row.
struct MediaFile {
    path: VfsPath,
    id: i64,
    /// Size and OSHash: equal for the same file in two sources (LIB-034).
    same: Option<(i64, String)>,
}

/// The user's own server.
const SERVER_KIND: &str = "kinolune";

/// Source kinds that only read (`Vfs::as_write` is `None`).
const READ_ONLY_KINDS: &[&str] = &[
    "kinolune", "nfs", "jellyfin", "emby", "plex", "subsonic", "dlna", "playlist", "mega",
    "gdrive", "onedrive", "dropbox",
];

/// What deleting some items does.
struct Deletion {
    /// What goes from the sources, with the `files` rows.
    planned: Vec<(SourceDeletion, Vec<MediaFile>)>,
    /// Files of sources that only read; each goes through one of `planned`.
    seen: Vec<(i64, Vec<MediaFile>)>,
}

/// Takes the sources out of `files` that need no writing: `reads_only`, and
/// every file of theirs is also in one that writes.
fn take_seen(
    files: &mut BTreeMap<i64, Vec<MediaFile>>,
    reads_only: impl Fn(i64) -> bool,
) -> Vec<(i64, Vec<MediaFile>)> {
    if files.len() < 2 {
        return Vec::new();
    }
    let (readers, writers): (Vec<i64>, Vec<i64>) = files.keys().partition(|s| reads_only(**s));
    let mut out = Vec::new();
    for source in readers {
        let elsewhere = files[&source].iter().all(|f| {
            f.same.is_some()
                && writers
                    .iter()
                    .any(|w| files[w].iter().any(|o| o.same == f.same))
        });
        if elsewhere && let Some(list) = files.remove(&source) {
            out.push((source, list));
        }
    }
    out
}

/// The present media files of `targets`, by source.
fn media_files(
    conn: &Connection,
    targets: DeleteTargets<'_>,
) -> Result<BTreeMap<i64, Vec<MediaFile>>, Error> {
    let mut out: BTreeMap<i64, Vec<MediaFile>> = BTreeMap::new();
    let mut queries = Vec::with_capacity(targets.items.len() + targets.files.len());
    for &item in targets.items {
        crate::profiles::require_visible(conn, item)?;
        queries.push(files_query(item));
    }
    queries.extend(targets.files.iter().map(|&id| (FILE, id)));
    for (sql, id) in queries {
        let mut stmt = conn.prepare_cached(sql)?;
        let rows = stmt.query_map(params![id], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, i64>(2)?,
                r.get::<_, i64>(3)?,
                r.get::<_, Option<String>>(4)?,
            ))
        })?;
        for row in rows {
            let (source, path, id, size, oshash) = row?;
            let path = VfsPath::parse(&path)?;
            let files = out.entry(source).or_default();
            if !files.iter().any(|f| f.id == id) {
                files.push(MediaFile {
                    path,
                    id,
                    same: oshash.map(|h| (size, h)),
                });
            }
        }
    }
    Ok(out)
}

/// The files of `files` still on the source. One that is gone already
/// (deleted from another device) is nothing to delete; the library only
/// forgets it (BUG-126). A source that shows nothing at all (an unplugged
/// disk) is not "everything is gone": the error stays.
fn on_source(vfs: &dyn Vfs, files: &[MediaFile]) -> pa_vfs::Result<Vec<VfsPath>> {
    let mut out = Vec::with_capacity(files.len());
    for f in files {
        match vfs.stat(&f.path) {
            Ok(_) => out.push(f.path.clone()),
            Err(e) if e.kind() == ErrorKind::NotFound => {
                if vfs.list(&VfsPath::root())?.is_empty() {
                    return Err(e);
                }
            }
            Err(e) => return Err(e),
        }
    }
    Ok(out)
}

/// What deleting `files` takes from their source.
fn plan_on(vfs: &dyn Vfs, files: &[MediaFile]) -> Result<DeletionPlan, Error> {
    let Some(source) = vfs.as_media_deleter() else {
        let paths = on_source(vfs, files)?;
        return Ok(media_delete::plan(vfs, &paths, &VfsPath::root())?);
    };
    vfs.look_again();
    let paths = on_source(vfs, files).map_err(listing_error)?;
    if paths.is_empty() {
        return Ok(DeletionPlan::default());
    }
    match source.plan(&paths) {
        Ok(DeletionAnswer::Plan(plan)) => Ok(plan),
        Ok(DeletionAnswer::Off) => Err(Error::DeleteOff),
        Ok(DeletionAnswer::ReadOnly { folder }) => Err(Error::ReadOnly { folder }),
        Err(e) => Err(source_error(e)),
    }
}

/// Carries `plan` out; the folders to list again.
fn apply_on(
    vfs: &dyn Vfs,
    files: &[MediaFile],
    plan: &DeletionPlan,
    permanent: bool,
) -> Result<Vec<Touched>, Error> {
    let Some(source) = vfs.as_media_deleter() else {
        return media_delete::apply(vfs, plan, permanent).map_err(|e| match e.kind() {
            ErrorKind::PermissionDenied => Error::Denied(e.to_string()),
            _ => e.into(),
        });
    };
    if plan.entries.is_empty() {
        return Ok(Vec::new());
    }
    let paths = on_source(vfs, files).map_err(listing_error)?;
    source.delete(&paths, permanent).map_err(source_error)?;
    vfs.look_again();
    let mut dirs: Vec<Touched> = Vec::new();
    for e in &plan.entries {
        let dir = e.path.parent().unwrap_or_else(VfsPath::root);
        if !dirs.iter().any(|t| t.dir == dir) {
            dirs.push(Touched {
                dir,
                recursive: false,
            });
        }
    }
    Ok(dirs)
}

/// The server did not list its files. With an ended session only signing in
/// to the source again helps, not its owner's password (BUG-904).
fn listing_error(e: VfsError) -> Error {
    match e.kind() {
        ErrorKind::AuthenticationFailed => Error::SignedOut(e.to_string()),
        _ => e.into(),
    }
}

/// The server refused the deletion itself.
fn source_error(e: VfsError) -> Error {
    match e.kind() {
        // The session ended after the listing: the deletion can go through
        // the owner's (BUG-904).
        ErrorKind::PermissionDenied | ErrorKind::AuthenticationFailed => {
            Error::Denied(e.to_string())
        }
        ErrorKind::Unsupported => Error::Outdated(e.to_string()),
        _ => e.into(),
    }
}

/// The files as a plan, for closing them.
fn shown(files: &[MediaFile]) -> DeletionPlan {
    DeletionPlan {
        entries: files
            .iter()
            .map(|f| media_delete::PlannedEntry {
                path: f.path.clone(),
                is_dir: false,
                reason: media_delete::Reason::Media,
                size: 0,
            })
            .collect(),
    }
}

/// Whether a source that only reads still gives the file. Its list may be
/// from before the delete, so one byte is read. One that does not answer
/// counts as not having it: its next scan puts the file back if it is there.
fn still_reads(vfs: &dyn Vfs, path: &VfsPath) -> bool {
    vfs.open(path)
        .is_ok_and(|f| f.read_at(0, &mut [0]).is_ok_and(|n| n > 0))
}

/// How long a delete waits for its turn to write to the library, on top of
/// the usual busy wait: other devices' changes, a scan or another copy of
/// the app may be writing.
const FORGET_WAIT: Duration = Duration::from_secs(60);

/// A source with media files of an item.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MediaSource {
    pub source_id: i64,
    /// The user's own server: who owns it may delete there.
    pub own_server: bool,
    pub files: usize,
}

impl Catalog {
    /// What «Удалить» on `items` takes, by source: shown in the
    /// confirmation before anything goes. Reads the sources, writes nothing.
    pub fn plan_delete<'a>(
        &self,
        targets: impl Into<DeleteTargets<'a>>,
    ) -> Result<Vec<SourceDeletion>, Error> {
        Ok(self
            .plan_files(targets.into())?
            .planned
            .into_iter()
            .map(|(p, _)| p)
            .collect())
    }

    /// The sources that must be writable to delete `item`: without the ones
    /// that only show a file another one of them deletes (LIB-034). Asks no
    /// source.
    pub fn delete_sources(&self, item: ItemRef) -> Result<Vec<i64>, Error> {
        let conn = self.lock();
        let mut files = media_files(&conn, [item].as_slice().into())?;
        let mut reads_only = std::collections::HashSet::new();
        for id in files.keys() {
            if let Some(s) = crate::sources::get(&conn, *id)?
                && READ_ONLY_KINDS.contains(&s.kind.as_str())
            {
                reads_only.insert(*id);
            }
        }
        take_seen(&mut files, |s| reads_only.contains(&s));
        let mut out = Vec::new();
        for id in files.into_keys() {
            // The server needs no writing from here: it deletes itself.
            let own = crate::sources::get(&conn, id)?.is_some_and(|s| s.kind == SERVER_KIND);
            if !own {
                out.push(id);
            }
        }
        Ok(out)
    }

    /// The sources with media files of `item`, and how many there are
    /// (TV-024). Asks no source.
    pub fn media_sources(&self, item: ItemRef) -> Result<Vec<MediaSource>, Error> {
        let conn = self.lock();
        let mut out = Vec::new();
        for (source_id, files) in media_files(&conn, [item].as_slice().into())? {
            out.push(MediaSource {
                source_id,
                own_server: crate::sources::get(&conn, source_id)?
                    .is_some_and(|s| s.kind == SERVER_KIND),
                files: files.len(),
            });
        }
        Ok(out)
    }

    /// [`plan_delete`](Self::plan_delete) with the files it takes.
    fn plan_files(&self, targets: DeleteTargets<'_>) -> Result<Deletion, Error> {
        let mut files = media_files(&self.lock(), targets)?;
        let mut kinds = BTreeMap::new();
        for id in files.keys() {
            let kind = crate::sources::get(&self.lock(), *id)?.map(|s| s.kind);
            kinds.insert(*id, kind.unwrap_or_default());
        }
        // A server that is off now does not hold up the delete either.
        let seen = take_seen(&mut files, |s| {
            READ_ONLY_KINDS.contains(&kinds[&s].as_str())
        });
        let mut planned = Vec::new();
        for (source_id, files) in files {
            let vfs = self.connect(source_id)?;
            let plan = plan_on(vfs.as_ref(), &files)?;
            planned.push((SourceDeletion { source_id, plan }, files));
        }
        Ok(Deletion { planned, seen })
    }

    /// Deletes the files of `items` with their satellites and the folders
    /// they leave empty: to the trash of each source (30 days), or for good
    /// with `permanent`; then the library forgets them. Their watch history
    /// stays (LIB-033). Every source is connected and checked for
    /// writing first: when one of them cannot be written (an album with
    /// tracks on a laptop folder and on a read-only share), the call fails
    /// before anything goes from any source.
    ///
    /// The library may be written by others meanwhile (sync, a scan): the
    /// items leave it in one short write that waits for its turn, and the
    /// re-listing of the touched folders never holds or fails the delete.
    ///
    /// A file open elsewhere fails with [`Error::FileInUse`] after a few
    /// tries. An app that plays files deletes through
    /// [`SourceOpener::delete_items`](crate::SourceOpener::delete_items),
    /// which closes its own first (BUG-204).
    pub fn delete_items<'a>(
        &self,
        targets: impl Into<DeleteTargets<'a>>,
        permanent: bool,
    ) -> Result<DeleteReport, Error> {
        self.delete_items_with(targets.into(), permanent, |_, _| ())
    }

    /// [`delete_items`](Self::delete_items) that keeps what `close` returns
    /// for a source while the plan of that source is carried out.
    pub(crate) fn delete_items_with<G>(
        &self,
        targets: DeleteTargets<'_>,
        permanent: bool,
        close: impl Fn(i64, &DeletionPlan) -> G,
    ) -> Result<DeleteReport, Error> {
        let Deletion { planned, seen } = self.plan_files(targets)?;
        let mut sources = Vec::with_capacity(planned.len());
        for (SourceDeletion { source_id, plan }, files) in planned {
            let vfs = self.connect(source_id)?;
            if vfs.as_media_deleter().is_none() {
                pa_vfs::files::writer(vfs.as_ref())?;
            }
            sources.push((source_id, vfs, plan, files));
        }
        // Closed everywhere before anything goes: a player reading a film
        // through one way holds it for the others too (LIB-034).
        let _closed: Vec<G> = sources
            .iter()
            .map(|(source_id, _, plan, _)| close(*source_id, plan))
            .chain(seen.iter().map(|(id, files)| close(*id, &shown(files))))
            .collect();
        let mut report = DeleteReport::default();
        let mut gone: Vec<(i64, String)> = Vec::new();
        for (source_id, vfs, mut plan, files) in sources {
            // The same disk by another way: what went a moment ago is not
            // there to be deleted again.
            if files
                .iter()
                .any(|f| f.same.as_ref().is_some_and(|s| gone.contains(s)))
            {
                plan = plan_on(vfs.as_ref(), &files)?;
            }
            let touched = apply_on(vfs.as_ref(), &files, &plan, permanent)
                .inspect_err(|e| tracing::warn!(source_id, "delete of media failed: {e}"))?;
            report.entries += u64::try_from(plan.entries.len()).unwrap_or(u64::MAX);
            let ids: Vec<i64> = files.iter().map(|f| f.id).collect();
            report.removed += self.forget_files(&ids)?;
            gone.extend(files.into_iter().filter_map(|f| f.same));
            // Satellites and emptied folders. A scan that runs now sees the
            // change itself; the next one does otherwise.
            if touched.is_empty() || self.scan_lock.try_lock().is_err() {
                continue;
            }
            if let Err(e) = self.refresh_after_write(source_id, &touched, &CancelToken::new()) {
                tracing::warn!(source_id, "folders of deleted media not re-listed: {e}");
            }
        }
        for (source_id, files) in seen {
            // A copy of its own on the server stays, and so does the title.
            let vfs = self.connect(source_id).ok();
            let ids: Vec<i64> = files
                .iter()
                .filter(|f| {
                    !vfs.as_ref()
                        .is_some_and(|v| still_reads(v.as_ref(), &f.path))
                })
                .map(|f| f.id)
                .collect();
            self.forget_files(&ids)?;
        }
        Ok(report)
    }

    /// BUG-905: what somebody deleted at the own server `source_id` leaves the
    /// library at once, also while a scan or the titles and posters take
    /// their time: nothing here waits for them. Returns how many files left;
    /// what came is for a scan. Another kind of source: 0, asking it for
    /// every file takes long.
    pub fn forget_gone(&self, source_id: i64) -> Result<u64, Error> {
        let known: Vec<(i64, String)> = {
            let conn = self.lock();
            let Some(source) = crate::sources::get(&conn, source_id)? else {
                return Ok(0);
            };
            if source.kind != SERVER_KIND {
                return Ok(0);
            }
            let mut stmt = conn.prepare_cached(
                "SELECT id, path FROM files
                 WHERE source_id = ?1 AND missing_since_ms IS NULL",
            )?;
            stmt.query_map([source_id], |r| Ok((r.get(0)?, r.get(1)?)))?
                .collect::<rusqlite::Result<_>>()?
        };
        let vfs = self.connect(source_id)?;
        vfs.look_again();
        let mut gone = Vec::new();
        for (id, path) in &known {
            match vfs.stat(&VfsPath::parse(path)?) {
                Ok(_) => {}
                Err(e) if e.kind() == pa_vfs::ErrorKind::NotFound => gone.push(*id),
                // It stopped answering: nobody knows what is there.
                Err(e) => return Err(e.into()),
            }
        }
        // Everything at once is another order of the folders rather than a
        // deletion: a scan finds the files at their new places.
        if gone.is_empty() || (gone.len() == known.len() && known.len() > 1) {
            return Ok(0);
        }
        self.forget_files(&gone)
    }

    /// Marks the `files` rows `ids` missing, as a scan would; waits up to
    /// [`FORGET_WAIT`] while the library is busy. Returns how many left.
    fn forget_files(&self, ids: &[i64]) -> Result<u64, Error> {
        let since = Instant::now();
        loop {
            match mark_missing(&mut self.lock(), ids) {
                Err(e) if is_busy(&e) && since.elapsed() < FORGET_WAIT => {
                    std::thread::sleep(Duration::from_millis(50));
                }
                r => return Ok(r?),
            }
        }
    }
}

fn mark_missing(conn: &mut Connection, ids: &[i64]) -> rusqlite::Result<u64> {
    let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    let mut n = 0;
    {
        let mut mark = tx.prepare_cached(
            "UPDATE files SET missing_since_ms = ?2 WHERE id = ?1 AND missing_since_ms IS NULL",
        )?;
        for id in ids {
            n += mark.execute(params![id, crate::now_ms()])?;
        }
    }
    tx.commit()?;
    Ok(u64::try_from(n).unwrap_or(u64::MAX))
}

fn is_busy(e: &rusqlite::Error) -> bool {
    matches!(
        e.sqlite_error_code(),
        Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked)
    )
}
