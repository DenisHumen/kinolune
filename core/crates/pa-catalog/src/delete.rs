// SPDX-License-Identifier: MPL-2.0
//! «Удалить» in the app (LIB-029): the files of a film, an episode, a whole
//! show or a track leave their source together with subtitles, covers and
//! the folders they leave empty (`pa_vfs::media_delete`), and the library
//! forgets them through `refresh_after_write`.

use std::collections::BTreeMap;

use pa_library::rusqlite::{Connection, params};
use pa_scanner::CancelToken;
use pa_vfs::VfsPath;
use pa_vfs::media_delete::{self, DeletionPlan};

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

const FILES_OF_WORK: &str = "SELECT DISTINCT f.source_id, f.path FROM matches m
    JOIN files f ON f.id = m.file_id
    WHERE m.work_id = ?1 AND m.state <> 'rejected' AND f.missing_since_ms IS NULL";

const FILES_OF_EPISODE: &str = "SELECT DISTINCT f.source_id, f.path FROM match_episodes me
    JOIN matches m ON m.id = me.match_id AND m.state <> 'rejected'
    JOIN files f ON f.id = m.file_id
    WHERE me.episode_id = ?1 AND f.missing_since_ms IS NULL";

const FILES_OF_TRACK: &str = "SELECT f.source_id, f.path FROM music_tracks t
    JOIN files f ON f.id = t.file_id
    WHERE t.id = ?1 AND f.missing_since_ms IS NULL";

/// The present media files of `items`, by source.
fn media_files(conn: &Connection, items: &[ItemRef]) -> Result<BTreeMap<i64, Vec<VfsPath>>, Error> {
    let mut out: BTreeMap<i64, Vec<VfsPath>> = BTreeMap::new();
    for &item in items {
        crate::profiles::require_visible(conn, item)?;
        let (sql, id) = match item {
            ItemRef::Movie(w) | ItemRef::Show(w) => (FILES_OF_WORK, w),
            ItemRef::Episode(e) => (FILES_OF_EPISODE, e),
            ItemRef::Track(t) => (FILES_OF_TRACK, t),
        };
        let mut stmt = conn.prepare_cached(sql)?;
        let rows = stmt.query_map(params![id], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
        })?;
        for row in rows {
            let (source, path) = row?;
            let path = VfsPath::parse(&path)?;
            let files = out.entry(source).or_default();
            if !files.contains(&path) {
                files.push(path);
            }
        }
    }
    Ok(out)
}

impl Catalog {
    /// What «Удалить» on `items` takes, by source: shown in the
    /// confirmation before anything goes. Reads the sources, writes nothing.
    pub fn plan_delete(&self, items: &[ItemRef]) -> Result<Vec<SourceDeletion>, Error> {
        let files = media_files(&self.lock(), items)?;
        let mut out = Vec::new();
        for (source_id, paths) in files {
            let vfs = self.connect(source_id)?;
            let plan = media_delete::plan(vfs.as_ref(), &paths, &VfsPath::root())?;
            out.push(SourceDeletion { source_id, plan });
        }
        Ok(out)
    }

    /// Deletes the files of `items` with their satellites and the folders
    /// they leave empty: to the trash of each source (30 days), or for good
    /// with `permanent`; then the library forgets them. A source that
    /// cannot be written fails the call before anything of it goes.
    pub fn delete_items(&self, items: &[ItemRef], permanent: bool) -> Result<DeleteReport, Error> {
        let mut report = DeleteReport::default();
        for SourceDeletion { source_id, plan } in self.plan_delete(items)? {
            let vfs = self.connect(source_id)?;
            pa_vfs::files::writer(vfs.as_ref())?;
            let touched = media_delete::apply(vfs.as_ref(), &plan, permanent)?;
            report.entries += u64::try_from(plan.entries.len()).unwrap_or(u64::MAX);
            let r = self.refresh_after_write(source_id, &touched, &CancelToken::new())?;
            report.removed += r.removed;
        }
        Ok(report)
    }
}
