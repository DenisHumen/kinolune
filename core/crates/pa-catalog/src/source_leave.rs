// SPDX-License-Identifier: MPL-2.0
//! A source leaves (SUB-043, ADR-0263 §8): the last word is written before
//! the way goes.
//!
//! The sync folder is on a source. When the user removes that very source,
//! its `source.delete` used to be recorded after the folder was gone, and
//! devices that met only there never heard of it. [`Catalog::leave_source`]
//! goes first: it records the deletion and writes everything that waits into
//! the folder, within [`LAST_WORD`]; a server that does not answer does not
//! stop the removal. The next folder starts with the whole state
//! (`cloud_state`), removals included, so nothing is lost then either.

use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_sync::backend::{FolderBackend, SyncBackend};
use pa_sync::folder::{Folder, FolderTrust};
use pa_sync::{Op, outbox};

use crate::{Catalog, Error, now_ms};

/// How long the removal of a source waits for its folder.
pub const LAST_WORD: Duration = Duration::from_secs(5);
/// Ops written in one go.
const BATCH: usize = 2_000;

impl Catalog {
    /// Call it before the source manager deletes source `id`: the other
    /// devices hear of the removal, also when the only way to them is a
    /// folder on this source. `trust` are the family's keys
    /// ([`Catalog::run_folder_sync`]). Without a family it does nothing.
    pub fn leave_source(
        self: &Arc<Self>,
        id: i64,
        trust: Option<Box<dyn FolderTrust>>,
    ) -> Result<(), Error> {
        self.leave_source_within(id, trust, LAST_WORD)
    }

    /// [`Self::leave_source`] waiting at most `limit` for the folder.
    pub fn leave_source_within(
        self: &Arc<Self>,
        id: i64,
        trust: Option<Box<dyn FolderTrust>>,
        limit: Duration,
    ) -> Result<(), Error> {
        // Without the replica nobody is told, now or later.
        if self.sync_device_id().is_none() {
            return Ok(());
        }
        let known = pa_sources::sync_leave::forget(&self.lock(), id)
            .map_err(|e| Error::Sync(e.to_string()))?;
        if known {
            self.sync_sources()?;
        }
        if let Some(trust) = trust {
            self.last_word(id, trust, limit)?;
        }
        Ok(())
    }

    /// Writes what waits for the folder of source `id`, if it has one.
    fn last_word(
        self: &Arc<Self>,
        id: i64,
        trust: Box<dyn FolderTrust>,
        limit: Duration,
    ) -> Result<(), Error> {
        // A round that runs now writes for itself first.
        let _serial = self.folder_lock();
        let Some(row) = self.folder_row()?.filter(|row| row.source_id == id) else {
            return Ok(());
        };
        let snapshot = row.snapshot_size.unsigned_abs();
        let (ops, last) = self.waiting_for_folder()?;
        let Some(last) = last else { return Ok(()) };
        let until = Instant::now() + limit;
        let (tell, told) = std::sync::mpsc::channel();
        let catalog = Arc::clone(self);
        // A share that went away may hold a request for a minute.
        std::thread::Builder::new()
            .name("pa-sync-leave".into())
            .spawn(move || {
                let written = catalog
                    .folder_connect(id)
                    .map_err(|e| crate::folder_sync::catalog_error_code(&e).to_owned())
                    .and_then(|vfs| {
                        let folder = Folder::with_trust(vfs.as_ref(), trust.as_ref());
                        let mut backend = FolderBackend::new(folder, snapshot);
                        let now = u64::try_from(now_ms()).unwrap_or(0);
                        for batch in ops.chunks(BATCH) {
                            if Instant::now() >= until {
                                return Err("late".to_owned());
                            }
                            backend
                                .send(trust.device_id(), batch, now)
                                .map_err(|e| e.code().to_owned())?;
                        }
                        Ok(())
                    });
                let _ = tell.send(written);
            })
            .map_err(|e| Error::Io(e.to_string()))?;
        match told.recv_timeout(limit) {
            Ok(Ok(())) => {
                self.lock()
                    .execute("DELETE FROM sync_folder_outbox WHERE seq <= ?1", [last])?;
            }
            // What was not written stays queued for the next folder.
            Ok(Err(code)) => tracing::info!(
                target: "pa_catalog::folder_sync",
                source = id,
                code,
                "the folder of a removed source did not take the last word"
            ),
            Err(_) => tracing::info!(
                target: "pa_catalog::folder_sync",
                source = id,
                "the folder of a removed source did not answer in time"
            ),
        }
        self.forget_folder_connection();
        Ok(())
    }

    /// Everything queued for the folder and the `seq` of the last op.
    fn waiting_for_folder(&self) -> Result<(Vec<Op>, Option<i64>), Error> {
        let conn = self.lock();
        let mut stmt = conn.prepare("SELECT seq, payload FROM sync_folder_outbox ORDER BY seq")?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))?;
        let (mut ops, mut last) = (Vec::new(), None);
        for row in rows {
            let (seq, payload) = row?;
            last = Some(seq);
            ops.extend(outbox::decode(&payload));
        }
        Ok((ops, last))
    }

    /// Queues the whole synced state for a new folder. Without a family key
    /// nothing goes into a folder anyway.
    pub(crate) fn queue_state_for_folder(&self, me: &str) -> Result<(), Error> {
        let Some(seal) = self.seal_key() else {
            return Ok(());
        };
        let ops = self.synced_state(me, &seal)?;
        self.queue_for_folder(&ops)
    }

    /// Sources of this device the family has removed (SUB-043), not asked
    /// about yet: `(id, name)`. They sync no more. «Убрать и здесь» is the
    /// ordinary removal, «Оставить» is [`Self::keep_source_here`].
    pub fn sources_left_here(&self) -> Result<Vec<(i64, String)>, Error> {
        pa_sources::sync_leave::list_left_here(&self.lock()).map_err(|e| Error::Sync(e.to_string()))
    }

    /// Source `id` stays on this device only; not asked about again.
    pub fn keep_source_here(&self, id: i64) -> Result<(), Error> {
        pa_sources::sync_leave::keep_here(&self.lock(), id).map_err(|e| Error::Sync(e.to_string()))
    }
}
