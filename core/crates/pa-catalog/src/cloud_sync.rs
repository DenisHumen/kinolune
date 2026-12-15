// SPDX-License-Identifier: MPL-2.0
//! Sync through our cloud (SUB-012, Kinolune+).
//!
//! The cloud is used like the shared folder of SYNC-007 ([`pa_sync::folder`]):
//! every device appends its ops to its own journal and reads the others'.
//! The difference: every op line is sealed with the family key
//! ([`Folder::with_seal`]), so the server keeps ciphertext only, and the
//! storage is the backend's sync API (a [`pa_vfs::Vfs`] the caller builds,
//! authenticated with a Kinolune+ service token and the device key).
//!
//! [`Catalog::set_cloud_sync`] turns it on: from then on every local op is
//! also kept in `sync_cloud_outbox` (a trigger on `sync_outbox`), and
//! [`Catalog::run_cloud_sync`] writes them, reads the other devices'
//! journals and applies their ops like ops from the LAN. Without a family
//! (no keys to sign, no family key to seal) a round reads and writes no
//! ops and the status says `unpaired`.
//! After the subscription ends the server is read-only: the round still
//! reads (restore on a new device) and reports `read_only`.

use pa_library::rusqlite::{OptionalExtension, params};
use pa_sync::backend::{FolderBackend, Health, SyncBackend, codes};
use pa_sync::folder::{Cursors, Folder, FolderTrust};
use pa_sync::seal::SealKey;
use pa_sync::{Op, outbox};
use pa_vfs::Vfs;

use crate::{Catalog, Error, now_ms};

/// Own ops written per round at most.
const WRITE_BATCH: u32 = 2_000;

/// Status of cloud sync for the app.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CloudSyncStatus {
    pub enabled: bool,
    pub last_sync_ms: Option<i64>,
    /// Stable code ([`pa_sync::backend::codes`]) of the last failed round.
    pub last_error: Option<String>,
    /// Other family devices seen in the cloud.
    pub devices: i64,
    /// The subscription ended: the cloud is only read.
    pub read_only: bool,
    /// Own ops not in the cloud yet.
    pub pending: u64,
    /// Lines that could not be read (damaged, sealed by another family).
    pub skipped: u64,
}

/// What one round did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CloudSyncRun {
    pub status: CloudSyncStatus,
    pub written: usize,
    pub changed: usize,
}

fn signed(n: u64) -> i64 {
    i64::try_from(n).unwrap_or(i64::MAX)
}

impl Catalog {
    /// Turns cloud sync on (as `device_id`, turning library sync on) or
    /// off. On: the own ops still queued for the LAN go to the cloud too.
    /// Off: forgets what was not written; the cloud copy stays until the
    /// account is deleted.
    pub fn set_cloud_sync(&self, on: bool, device_id: &str) -> Result<CloudSyncStatus, Error> {
        let _serial = self.folder_lock();
        if !on {
            let conn = self.lock();
            conn.execute("DELETE FROM sync_cloud", [])?;
            conn.execute("DELETE FROM sync_cloud_outbox", [])?;
            drop(conn);
            return self.cloud_sync_status();
        }
        if !pa_sync::hlc::is_valid_device_id(device_id) {
            return Err(Error::Invalid("device id".into()));
        }
        self.lock().execute(
            "INSERT OR IGNORE INTO sync_cloud (id, enabled_at_ms) VALUES (1, ?1)",
            [now_ms()],
        )?;
        self.enable_sync(device_id)?;
        self.lock().execute(
            "INSERT OR IGNORE INTO sync_cloud_outbox (op_id, payload)
             SELECT op_id, payload FROM sync_outbox ORDER BY seq",
            [],
        )?;
        self.cloud_sync_status()
    }

    pub fn cloud_sync_status(&self) -> Result<CloudSyncStatus, Error> {
        let conn = self.lock();
        let pending: i64 =
            conn.query_row("SELECT count(*) FROM sync_cloud_outbox", [], |r| r.get(0))?;
        let row = conn
            .query_row(
                "SELECT last_sync_ms, last_error, devices, read_only, skipped
                 FROM sync_cloud WHERE id = 1",
                [],
                |r| {
                    Ok(CloudSyncStatus {
                        enabled: true,
                        last_sync_ms: r.get(0)?,
                        last_error: r.get(1)?,
                        devices: r.get(2)?,
                        read_only: r.get(3)?,
                        pending: 0,
                        skipped: r.get::<_, i64>(4)?.unsigned_abs(),
                    })
                },
            )
            .optional()?;
        Ok(
            row.map_or_else(CloudSyncStatus::default, |s| CloudSyncStatus {
                pending: pending.unsigned_abs(),
                ..s
            }),
        )
    }

    fn cloud_failed(&self, code: &str) -> Result<CloudSyncRun, Error> {
        self.lock()
            .execute("UPDATE sync_cloud SET last_error = ?1 WHERE id = 1", [code])?;
        Ok(CloudSyncRun {
            status: self.cloud_sync_status()?,
            ..CloudSyncRun::default()
        })
    }

    /// One round of cloud sync as `device_id` on `vfs` (the backend's sync
    /// storage): writes the own ops sealed with the family key
    /// ([`Catalog::set_seal_key`]), reads and applies
    /// the others', compacts the own journal when it grew. A cloud that
    /// cannot be reached is not an error: the status says why. Does
    /// nothing while cloud sync is off. Without `trust` (no family) no op
    /// moves and the status says `unpaired`.
    pub fn run_cloud_sync(
        &self,
        device_id: &str,
        trust: Option<&dyn FolderTrust>,
        vfs: &dyn Vfs,
    ) -> Result<CloudSyncRun, Error> {
        let _serial = self.folder_lock();
        let trust = trust.filter(|t| t.device_id() == device_id);
        let cursors: Option<(String, i64)> = self
            .lock()
            .query_row(
                "SELECT cursors, snapshot_size FROM sync_cloud WHERE id = 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        let Some((cursors, snapshot)) = cursors else {
            return Ok(CloudSyncRun::default());
        };
        let seal: Option<SealKey> = self.seal_key();
        let (Some(trust), Some(seal)) = (trust, seal.as_ref()) else {
            self.lock().execute(
                "UPDATE sync_cloud SET last_error = ?1 WHERE id = 1",
                [codes::UNPAIRED],
            )?;
            return Ok(CloudSyncRun {
                status: self.cloud_sync_status()?,
                ..CloudSyncRun::default()
            });
        };
        self.enable_sync(device_id)?;
        let (pending, last_seq) = {
            let conn = self.lock();
            let mut stmt =
                conn.prepare("SELECT seq, payload FROM sync_cloud_outbox ORDER BY seq LIMIT ?1")?;
            let rows = stmt.query_map([WRITE_BATCH], |r| {
                Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
            })?;
            let mut ops: Vec<Op> = Vec::new();
            let mut last = None;
            for row in rows {
                let (seq, payload) = row?;
                last = Some(seq);
                if let Ok(op) = outbox::decode(&payload) {
                    ops.push(op);
                }
            }
            (ops, last)
        };
        let mut cursors: Cursors = serde_json::from_str(&cursors).unwrap_or_default();
        let now_u = u64::try_from(now_ms()).unwrap_or(0);
        let folder = Folder::with_trust(vfs, trust).with_seal(seal);
        let mut backend = FolderBackend::new(folder, snapshot.unsigned_abs());
        let sent = match backend.send(device_id, &pending, now_u) {
            Ok(s) => s,
            Err(e) => return self.cloud_failed(e.code()),
        };
        if !sent.held
            && let Some(last) = last_seq
        {
            self.lock()
                .execute("DELETE FROM sync_cloud_outbox WHERE seq <= ?1", [last])?;
        }
        if sent.resend_own {
            self.lock().execute(
                "INSERT OR IGNORE INTO sync_cloud_outbox (op_id, payload)
                 SELECT op_id, payload FROM sync_outbox ORDER BY seq",
                [],
            )?;
        }
        let received = backend.receive(device_id, &mut cursors, now_u, &mut |op| {
            self.apply_remote(op).map_err(|e| e.to_string())
        });
        if let Err(e) = received {
            self.lock().execute(
                "UPDATE sync_cloud SET cursors = ?1 WHERE id = 1",
                [serde_json::to_string(&cursors).map_err(|e| Error::Sync(e.to_string()))?],
            )?;
            let mut run = self.cloud_failed(e.code())?;
            run.written = sent.ops;
            return Ok(run);
        }
        let report = backend.last_report().cloned().unwrap_or_default();
        if report.unsigned + report.forged > 0 {
            tracing::warn!(
                target: "pa_catalog::cloud_sync",
                unsigned = report.unsigned,
                forged = report.forged,
                "refused cloud ops not signed by the family"
            );
        }
        let read_only = backend.status().health == Health::ReadOnly;
        self.lock().execute(
            "UPDATE sync_cloud SET cursors = ?1, snapshot_size = ?2, last_sync_ms = ?3,
                 last_error = NULL, devices = ?4, read_only = ?5, skipped = ?6
             WHERE id = 1",
            params![
                serde_json::to_string(&cursors).map_err(|e| Error::Sync(e.to_string()))?,
                signed(backend.snapshot_size()),
                now_ms(),
                i64::try_from(report.devices.len().saturating_sub(report.untrusted))
                    .unwrap_or(i64::MAX),
                read_only,
                i64::try_from(report.skipped + report.newer).unwrap_or(i64::MAX),
            ],
        )?;
        Ok(CloudSyncRun {
            status: self.cloud_sync_status()?,
            written: sent.ops,
            changed: report.changed,
        })
    }
}
