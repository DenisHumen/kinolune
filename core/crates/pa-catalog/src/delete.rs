// SPDX-License-Identifier: MPL-2.0
//! «Удалить» in the app (LIB-029): the files of a film, an episode, a whole
//! show or a track (an album is its tracks) leave their source together
//! with subtitles, covers and the folders they leave empty
//! (`pa_vfs::media_delete`), and the library forgets them. LIB-033: the watch history stays — "watched"
//! and the position are kept under the item's stable keys (TMDB ids, the
//! file fingerprint), so the same film or episode found again later (a new
//! download, another source) has them back, and other devices are not
//! touched; forgetting it is the separate "Mark unwatched".

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use pa_library::rusqlite::{self, Connection, params};
use pa_scanner::CancelToken;
use pa_vfs::media_delete::{self, DeletionPlan};
use pa_vfs::{ErrorKind, Vfs, VfsPath};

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

const FILES_OF_WORK: &str = "SELECT DISTINCT f.source_id, f.path, f.id FROM matches m
    JOIN files f ON f.id = m.file_id
    WHERE m.work_id = ?1 AND m.state <> 'rejected' AND f.missing_since_ms IS NULL";

const FILES_OF_EPISODE: &str = "SELECT DISTINCT f.source_id, f.path, f.id FROM match_episodes me
    JOIN matches m ON m.id = me.match_id AND m.state <> 'rejected'
    JOIN files f ON f.id = m.file_id
    WHERE me.episode_id = ?1 AND f.missing_since_ms IS NULL";

const FILES_OF_TRACK: &str = "SELECT f.source_id, f.path, f.id FROM music_tracks t
    JOIN files f ON f.id = t.file_id
    WHERE t.id = ?1 AND f.missing_since_ms IS NULL";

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
}

/// The present media files of `items`, by source.
fn media_files(
    conn: &Connection,
    items: &[ItemRef],
) -> Result<BTreeMap<i64, Vec<MediaFile>>, Error> {
    let mut out: BTreeMap<i64, Vec<MediaFile>> = BTreeMap::new();
    for &item in items {
        crate::profiles::require_visible(conn, item)?;
        let (sql, id) = files_query(item);
        let mut stmt = conn.prepare_cached(sql)?;
        let rows = stmt.query_map(params![id], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, i64>(2)?,
            ))
        })?;
        for row in rows {
            let (source, path, id) = row?;
            let path = VfsPath::parse(&path)?;
            let files = out.entry(source).or_default();
            if !files.iter().any(|f| f.id == id) {
                files.push(MediaFile { path, id });
            }
        }
    }
    Ok(out)
}

/// The files of `files` still on the source. One that is gone already
/// (deleted from another device) is nothing to delete; the library only
/// forgets it (BUG-126). A source that shows nothing at all (an unplugged
/// disk) is not "everything is gone": the error stays.
fn on_source(vfs: &dyn Vfs, files: &[MediaFile]) -> Result<Vec<VfsPath>, Error> {
    let mut out = Vec::with_capacity(files.len());
    for f in files {
        match vfs.stat(&f.path) {
            Ok(_) => out.push(f.path.clone()),
            Err(e) if e.kind() == ErrorKind::NotFound => {
                if vfs.list(&VfsPath::root())?.is_empty() {
                    return Err(e.into());
                }
            }
            Err(e) => return Err(e.into()),
        }
    }
    Ok(out)
}

/// How long a delete waits for its turn to write to the library, on top of
/// the usual busy wait: other devices' changes, a scan or another copy of
/// the app may be writing.
const FORGET_WAIT: Duration = Duration::from_secs(60);

impl Catalog {
    /// What «Удалить» on `items` takes, by source: shown in the
    /// confirmation before anything goes. Reads the sources, writes nothing.
    pub fn plan_delete(&self, items: &[ItemRef]) -> Result<Vec<SourceDeletion>, Error> {
        Ok(self
            .plan_files(items)?
            .into_iter()
            .map(|(p, _)| p)
            .collect())
    }

    /// [`plan_delete`](Self::plan_delete) with the `files` rows it takes.
    fn plan_files(&self, items: &[ItemRef]) -> Result<Vec<(SourceDeletion, Vec<i64>)>, Error> {
        let files = media_files(&self.lock(), items)?;
        let mut out = Vec::new();
        for (source_id, files) in files {
            let vfs = self.connect(source_id)?;
            let paths = on_source(vfs.as_ref(), &files)?;
            let plan = media_delete::plan(vfs.as_ref(), &paths, &VfsPath::root())?;
            let ids = files.iter().map(|f| f.id).collect();
            out.push((SourceDeletion { source_id, plan }, ids));
        }
        Ok(out)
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
    pub fn delete_items(&self, items: &[ItemRef], permanent: bool) -> Result<DeleteReport, Error> {
        self.delete_items_with(items, permanent, |_, _| ())
    }

    /// [`delete_items`](Self::delete_items) that keeps what `close` returns
    /// for a source while the plan of that source is carried out.
    pub(crate) fn delete_items_with<G>(
        &self,
        items: &[ItemRef],
        permanent: bool,
        close: impl Fn(i64, &DeletionPlan) -> G,
    ) -> Result<DeleteReport, Error> {
        let plans = self.plan_files(items)?;
        let mut sources = Vec::with_capacity(plans.len());
        for (SourceDeletion { source_id, plan }, ids) in plans {
            let vfs = self.connect(source_id)?;
            pa_vfs::files::writer(vfs.as_ref())?;
            sources.push((source_id, vfs, plan, ids));
        }
        let mut report = DeleteReport::default();
        for (source_id, vfs, plan, ids) in sources {
            let _closed = close(source_id, &plan);
            let touched = media_delete::apply(vfs.as_ref(), &plan, permanent)
                .inspect_err(|e| tracing::warn!(source_id, "delete of media failed: {e}"))?;
            report.entries += u64::try_from(plan.entries.len()).unwrap_or(u64::MAX);
            report.removed += self.forget_files(&ids)?;
            // Satellites and emptied folders. A scan that runs now sees the
            // change itself; the next one does otherwise.
            if touched.is_empty() || self.scan_lock.try_lock().is_err() {
                continue;
            }
            if let Err(e) = self.refresh_after_write(source_id, &touched, &CancelToken::new()) {
                tracing::warn!(source_id, "folders of deleted media not re-listed: {e}");
            }
        }
        Ok(report)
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
