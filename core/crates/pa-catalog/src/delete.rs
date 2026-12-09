// SPDX-License-Identifier: MPL-2.0
//! «Удалить» in the app (LIB-029): the files of a film, an episode, a whole
//! show or a track (an album is its tracks) leave their source together
//! with subtitles, covers and the folders they leave empty
//! (`pa_vfs::media_delete`), and the library forgets them through
//! `refresh_after_write`. An item that is gone from the library loses its
//! progress too: "watched" and the position are cleared with the
//! `unwatch` and `progress.upsert` ops of "Mark unwatched", so the other
//! devices of the profile forget it as well. An item that keeps another
//! copy (another version, another source) keeps its progress.

use std::collections::BTreeMap;

use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_model::MediaKey;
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
    /// Items (films, episodes, tracks) whose progress was cleared because
    /// they left the library.
    pub progress_cleared: u64,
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

/// The episodes of a show that have a present file.
const EPISODES_OF_SHOW: &str = "SELECT DISTINCT me.episode_id FROM match_episodes me
    JOIN matches m ON m.id = me.match_id AND m.state <> 'rejected'
    JOIN files f ON f.id = m.file_id
    WHERE m.work_id = ?1 AND f.missing_since_ms IS NULL";

/// The query of the present files of `item` and its id.
fn files_query(item: ItemRef) -> (&'static str, i64) {
    match item {
        ItemRef::Movie(w) | ItemRef::Show(w) => (FILES_OF_WORK, w),
        ItemRef::Episode(e) => (FILES_OF_EPISODE, e),
        ItemRef::Track(t) => (FILES_OF_TRACK, t),
    }
}

/// Whether `item` still has a present media file.
fn still_present(conn: &Connection, item: ItemRef) -> Result<bool, Error> {
    let (sql, id) = files_query(item);
    let mut stmt = conn.prepare_cached(sql)?;
    Ok(stmt
        .query_row(params![id], |_| Ok(()))
        .optional()?
        .is_some())
}

/// What may lose its progress: a film, an episode or a track, with the
/// keys its progress is stored under, read before the files go.
struct Progressed {
    item: ItemRef,
    keys: Vec<MediaKey>,
    aliases: Vec<String>,
}

/// The [`Progressed`] of `items`: a show by its episodes (a show has no
/// progress of its own).
fn progressed(conn: &Connection, items: &[ItemRef]) -> Result<Vec<Progressed>, Error> {
    let mut leaves = Vec::new();
    for &item in items {
        match item {
            ItemRef::Show(w) => {
                let mut stmt = conn.prepare_cached(EPISODES_OF_SHOW)?;
                let eps = stmt.query_map(params![w], |r| r.get::<_, i64>(0))?;
                for e in eps {
                    leaves.push(ItemRef::Episode(e?));
                }
            }
            other => leaves.push(other),
        }
    }
    let mut seen = std::collections::HashSet::new();
    let mut out = Vec::new();
    for item in leaves {
        if !seen.insert(item) {
            continue;
        }
        if let Some((keys, aliases)) = crate::progress::progress_keys(conn, item)? {
            out.push(Progressed {
                item,
                keys,
                aliases,
            });
        }
    }
    Ok(out)
}

/// The present media files of `items`, by source.
fn media_files(conn: &Connection, items: &[ItemRef]) -> Result<BTreeMap<i64, Vec<VfsPath>>, Error> {
    let mut out: BTreeMap<i64, Vec<VfsPath>> = BTreeMap::new();
    for &item in items {
        crate::profiles::require_visible(conn, item)?;
        let (sql, id) = files_query(item);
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
    /// with `permanent`; then the library forgets them, and the items that
    /// left it lose their progress here and, through sync, on the other
    /// devices of the profile. Every source is connected and checked for
    /// writing first: when one of them cannot be written (an album with
    /// tracks on a laptop folder and on a read-only share), the call fails
    /// before anything goes from any source.
    pub fn delete_items(&self, items: &[ItemRef], permanent: bool) -> Result<DeleteReport, Error> {
        let plans = self.plan_delete(items)?;
        let mut sources = Vec::with_capacity(plans.len());
        for SourceDeletion { source_id, plan } in plans {
            let vfs = self.connect(source_id)?;
            pa_vfs::files::writer(vfs.as_ref())?;
            sources.push((source_id, vfs, plan));
        }
        let progressed = progressed(&self.lock(), items)?;
        let mut report = DeleteReport::default();
        let deleted = || -> Result<(), Error> {
            for (source_id, vfs, plan) in sources {
                let touched = media_delete::apply(vfs.as_ref(), &plan, permanent)?;
                report.entries += u64::try_from(plan.entries.len()).unwrap_or(u64::MAX);
                let r = self.refresh_after_write(source_id, &touched, &CancelToken::new())?;
                report.removed += r.removed;
            }
            Ok(())
        };
        // A source that failed half way: what went from the others still
        // loses its progress. The delete's own result is what the call
        // returns: a progress that could not be cleared is only logged (the
        // files are gone either way).
        let outcome = deleted();
        match self.forget_progress(progressed) {
            Ok(n) => report.progress_cleared = n,
            Err(e) => tracing::warn!("delete: progress of deleted items not cleared: {e}"),
        }
        outcome.map(|()| report)
    }

    /// Clears the progress of the items of `progressed` that left the
    /// library; returns how many had some.
    fn forget_progress(&self, progressed: Vec<Progressed>) -> Result<u64, Error> {
        let now = crate::now_ms();
        let mut conn = self.lock();
        let mut cleared = 0;
        for p in progressed {
            if still_present(&conn, p.item)? {
                continue;
            }
            if self.clear_progress(&mut conn, &p.keys, p.aliases, now)? {
                cleared += 1;
            }
        }
        Ok(cleared)
    }
}
