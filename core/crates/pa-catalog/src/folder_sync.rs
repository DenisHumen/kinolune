// SPDX-License-Identifier: MPL-2.0
//! Sync through a shared folder of a source (SYNC-007, ADR-0129).
//!
//! The folder is one source's: picked by the core itself (SYNC-015,
//! `folder_auto`) or by the user ([`Catalog::set_folder_sync`]);
//! from then on every local op is also kept in `sync_folder_outbox` (a
//! trigger on `sync_outbox`, so LAN acks do not take them away), and
//! [`Catalog::run_folder_sync`] appends them to this device's journal in
//! `/.kinolune/state/`, reads the journals of the other devices from where
//! it stopped and applies their ops like ops from the LAN
//! ([`Catalog::apply_remote`]). A folder turns sync of this library on
//! (with the device id of the sync service), paired or not.
//!
//! Nothing secret goes into the folder ([`pa_sync::folder::for_folder`]).
//! A source that cannot be written only receives.
//!
//! BUG-040: ops go in and out only with the family's keys
//! ([`FolderTrust`]): own lines are signed, the others' applied only when a
//! member of the family signed them. Without a family a round reads and
//! writes no ops (the status says `unpaired`) and the own ops wait in the
//! queue. When the own journal was an older writer's, unsigned one, it is
//! replaced by a signed one and the ops still queued for the LAN
//! (`sync_outbox`, this device's own, trusted) go to the folder again.

use pa_library::rusqlite::{OptionalExtension, params};
use pa_library::twitch_chat::Dest;
use pa_sync::backend::{FolderBackend, Health, SyncBackend, codes};
use pa_sync::folder::{Cursors, Folder, FolderTrust};
use pa_sync::{Op, outbox};

use crate::{Catalog, Error, now_ms};

/// Ops written to the folder in one round at most; the rest goes next time.
const WRITE_BATCH: u32 = 2_000;

/// `last_error` of a round without the family's keys (BUG-040).
pub const FOLDER_UNPAIRED: &str = codes::UNPAIRED;

/// Who decides which folder syncs (SYNC-015).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum FolderSyncMode {
    /// The core picks the folder itself (the default).
    #[default]
    Auto,
    /// The user picked [`FolderSyncStatus::source_id`].
    Manual,
    /// The user turned folder sync off.
    Off,
}

impl FolderSyncMode {
    /// `auto`, `manual` or `off`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::Manual => "manual",
            Self::Off => "off",
        }
    }
}

/// What the app shows about folder sync.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct FolderSyncStatus {
    /// Who picks the folder. In [`FolderSyncMode::Auto`] the source is
    /// `None` while no folder was found yet.
    pub mode: FolderSyncMode,
    /// The source whose folder syncs; `None` while there is none.
    pub source_id: Option<i64>,
    /// End of the last round that reached the folder (Unix ms).
    pub last_sync_ms: Option<i64>,
    /// Why the last round failed: `unavailable` (no connection),
    /// `denied` (the share or account refused), `full`, `unpaired` (no
    /// family: ops are neither read nor written, BUG-040) or `other`.
    pub last_error: Option<String>,
    /// Other devices with a journal in the folder.
    pub devices: u32,
    /// The folder cannot be written: this device only receives.
    pub read_only: bool,
    /// Own changes not in the folder yet.
    pub pending: u64,
    /// Lines of the others skipped in the last round (broken, from a newer
    /// version, refused).
    pub skipped: u64,
}

/// Result of one round.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct FolderSyncRun {
    pub status: FolderSyncStatus,
    /// Own ops written to the folder.
    pub written: usize,
    /// Ops of other devices that changed this library.
    pub changed: usize,
}

pub(crate) struct Row {
    pub(crate) source_id: i64,
    cursors: String,
    pub(crate) snapshot_size: i64,
    /// Picked by the core (SYNC-015), not by the user.
    pub(crate) auto: bool,
    /// Other devices the last round that reached the folder saw.
    pub(crate) devices: u32,
    /// Since when rounds fail to reach the folder.
    pub(crate) failing_since_ms: Option<i64>,
}

pub(crate) fn catalog_error_code(e: &Error) -> &'static str {
    match e {
        Error::NotFound(_) => "unavailable",
        Error::Denied(_) => "denied",
        _ => "unavailable",
    }
}

fn signed(v: u64) -> i64 {
    i64::try_from(v).unwrap_or(i64::MAX)
}

impl Catalog {
    pub(crate) fn folder_row(&self) -> Result<Option<Row>, Error> {
        Ok(self
            .lock()
            .query_row(
                "SELECT source_id, cursors, snapshot_size, auto, devices, failing_since_ms
                 FROM sync_folder WHERE id = 1",
                [],
                |r| {
                    Ok(Row {
                        source_id: r.get(0)?,
                        cursors: r.get(1)?,
                        snapshot_size: r.get(2)?,
                        auto: r.get(3)?,
                        devices: r.get(4)?,
                        failing_since_ms: r.get(5)?,
                    })
                },
            )
            .optional()?)
    }

    /// The user turned folder sync off.
    pub(crate) fn folder_off(&self) -> Result<bool, Error> {
        Ok(self
            .lock()
            .query_row(
                "SELECT mode = 'off' FROM sync_folder_choice WHERE id = 1",
                [],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or(false))
    }

    /// Status of folder sync.
    pub fn folder_sync_status(&self) -> Result<FolderSyncStatus, Error> {
        let conn = self.lock();
        let pending: i64 =
            conn.query_row("SELECT count(*) FROM sync_folder_outbox", [], |r| r.get(0))?;
        let status = conn
            .query_row(
                "SELECT source_id, last_sync_ms, last_error, devices, read_only, skipped, auto
                 FROM sync_folder WHERE id = 1",
                [],
                |r| {
                    Ok(FolderSyncStatus {
                        mode: if r.get(6)? {
                            FolderSyncMode::Auto
                        } else {
                            FolderSyncMode::Manual
                        },
                        source_id: Some(r.get(0)?),
                        last_sync_ms: r.get(1)?,
                        last_error: r.get(2)?,
                        devices: r.get(3)?,
                        read_only: r.get(4)?,
                        pending: 0,
                        skipped: r.get::<_, i64>(5)?.unsigned_abs(),
                    })
                },
            )
            .optional()?;
        drop(conn);
        Ok(match status {
            Some(s) => FolderSyncStatus {
                pending: pending.unsigned_abs(),
                ..s
            },
            None => FolderSyncStatus {
                mode: if self.folder_off()? {
                    FolderSyncMode::Off
                } else {
                    FolderSyncMode::Auto
                },
                ..FolderSyncStatus::default()
            },
        })
    }

    /// The user picks the source whose folder syncs this library (`None`:
    /// folder sync off). The choice stays: the automatic pick (SYNC-015)
    /// leaves it alone until [`Catalog::set_folder_sync_auto`]; only if the
    /// picked source is removed does the folder pick itself again. Turns
    /// sync of this library on as `device_id` (the sync service's id) if
    /// it is not yet, and queues the changes not sent anywhere yet for the
    /// folder. Another source starts reading the new folder from scratch.
    /// Turning it off keeps library sync on (the LAN may use it) and
    /// forgets what was not written.
    pub fn set_folder_sync(
        &self,
        source_id: Option<i64>,
        device_id: &str,
    ) -> Result<FolderSyncStatus, Error> {
        let _serial = self.folder_lock();
        let Some(source_id) = source_id else {
            let conn = self.lock();
            conn.execute("DELETE FROM sync_folder", [])?;
            conn.execute("DELETE FROM sync_folder_outbox", [])?;
            conn.execute(
                "INSERT INTO sync_folder_choice (id, mode) VALUES (1, 'off')
                 ON CONFLICT (id) DO UPDATE SET mode = 'off'",
                [],
            )?;
            drop(conn);
            return self.folder_sync_status();
        };
        self.select_folder(source_id, device_id, false)?;
        self.lock().execute(
            "INSERT INTO sync_folder_choice (id, mode) VALUES (1, 'auto')
             ON CONFLICT (id) DO UPDATE SET mode = 'auto'",
            [],
        )?;
        self.folder_sync_status()
    }

    /// Lets the core pick the folder again (SYNC-015) and forgets the
    /// user's choice. A folder the user picked that the automatic rules
    /// could pick too stays, now as the automatic one (nothing is read
    /// again); any other is left. The next round
    /// ([`Catalog::run_folder_sync`]) looks around.
    pub fn set_folder_sync_auto(&self) -> Result<FolderSyncStatus, Error> {
        let _serial = self.folder_lock();
        let keep = match self.folder_row()? {
            Some(row) if !row.auto => self.auto_sources()?.iter().any(|s| s.id == row.source_id),
            _ => true,
        };
        {
            let conn = self.lock();
            if keep {
                conn.execute("UPDATE sync_folder SET auto = 1", [])?;
            } else {
                conn.execute("DELETE FROM sync_folder", [])?;
                conn.execute("DELETE FROM sync_folder_outbox", [])?;
            }
            conn.execute(
                "INSERT INTO sync_folder_choice (id, mode) VALUES (1, 'auto')
                 ON CONFLICT (id) DO UPDATE SET
                     mode = 'auto', evaluated_ms = NULL, sources = ''",
                [],
            )?;
        }
        self.folder_sync_status()
    }

    /// Makes `source_id` the folder (`auto`: picked by the core). The
    /// same source keeps its cursors; another starts from scratch.
    /// Callers hold [`Self::folder_lock`].
    pub(crate) fn select_folder(
        &self,
        source_id: i64,
        device_id: &str,
        auto: bool,
    ) -> Result<(), Error> {
        if !pa_sync::hlc::is_valid_device_id(device_id) {
            return Err(Error::Invalid("device id".into()));
        }
        let first;
        {
            let conn = self.lock();
            if crate::sources::get(&conn, source_id)?.is_none() {
                return Err(Error::NotFound(format!("source {source_id}")));
            }
            let same: Option<bool> = conn
                .query_row(
                    "SELECT source_id = ?1 FROM sync_folder WHERE id = 1",
                    [source_id],
                    |r| r.get(0),
                )
                .optional()?;
            first = same.is_none();
            if same == Some(true) {
                conn.execute("UPDATE sync_folder SET auto = ?1", [auto])?;
            } else {
                conn.execute(
                    "INSERT INTO sync_folder (id, source_id, enabled_at_ms, auto)
                     VALUES (1, ?1, ?2, ?3)
                     ON CONFLICT (id) DO UPDATE SET
                         source_id = excluded.source_id, cursors = '{}', snapshot_size = 0,
                         enabled_at_ms = excluded.enabled_at_ms, last_sync_ms = NULL,
                         last_error = NULL, devices = 0, read_only = 0, skipped = 0,
                         auto = excluded.auto, failing_since_ms = NULL",
                    params![source_id, now_ms(), auto],
                )?;
            }
        }
        // Ops recorded from here on reach `sync_folder_outbox` by the
        // trigger; the ones still queued for the LAN are copied.
        self.enable_sync(device_id)?;
        if first {
            // SUB-043: the folder before it left with its source, or there
            // was none: the new one tells everything, removals too.
            self.queue_state_for_folder(device_id)?;
        }
        self.lock().execute(
            "INSERT OR IGNORE INTO sync_folder_outbox (op_id, payload)
             SELECT op_id, payload FROM sync_outbox ORDER BY seq",
            [],
        )?;
        Ok(())
    }

    /// Queues `ops` (own ops read back from the folder left behind) for
    /// the folder; an op already queued is not queued twice.
    pub(crate) fn queue_for_folder(&self, ops: &[Op]) -> Result<(), Error> {
        let conn = self.lock();
        let mut stmt = conn
            .prepare("INSERT OR IGNORE INTO sync_folder_outbox (op_id, payload) VALUES (?1, ?2)")?;
        for op in ops {
            let payload = outbox::encode(op).map_err(|e| Error::Sync(e.to_string()))?;
            stmt.execute(params![op.op_id.to_string(), payload])?;
        }
        Ok(())
    }

    pub(crate) fn folder_lock(&self) -> std::sync::MutexGuard<'_, ()> {
        self.folder_sync.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// One round of folder sync as `device_id`: without a choice of the
    /// user first checks which folder (`folder_auto`), then
    /// writes the own changes, reads and applies the others', compacts the
    /// own journal when it grew. A folder that cannot be reached is not an
    /// error: the status says why and the next round tries again. Does
    /// nothing while folder sync is off or no folder was found.
    ///
    /// `trust` is the family's keys (BUG-040): own ops are signed with
    /// them and only ops signed by a member are applied. Without them (no
    /// family, or keys of another device) the round only announces this
    /// device in the folder and reports [`FOLDER_UNPAIRED`].
    pub fn run_folder_sync(
        &self,
        device_id: &str,
        trust: Option<&dyn FolderTrust>,
    ) -> Result<FolderSyncRun, Error> {
        let _serial = self.folder_lock();
        let trust = trust.filter(|t| t.device_id() == device_id);
        self.auto_pick(device_id, trust)?;
        let Some(row) = self.folder_row()? else {
            return Ok(FolderSyncRun {
                status: self.folder_sync_status()?,
                ..FolderSyncRun::default()
            });
        };
        self.enable_sync(device_id)?;
        let vfs = match self.folder_connect(row.source_id) {
            Ok(vfs) => vfs,
            Err(e) => {
                self.folder_failed(catalog_error_code(&e))?;
                return Ok(FolderSyncRun {
                    status: self.folder_sync_status()?,
                    ..FolderSyncRun::default()
                });
            }
        };
        // Own ops not written yet; an unreadable payload (a newer model
        // after a downgrade) is dropped.
        let (pending, last_seq) = {
            let conn = self.lock();
            let mut stmt =
                conn.prepare("SELECT seq, payload FROM sync_folder_outbox ORDER BY seq LIMIT ?1")?;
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
        let mut cursors: Cursors = serde_json::from_str(&row.cursors).unwrap_or_default();
        self.read_own_after_loss("sync_folder", device_id, &mut cursors)?;
        let now = now_ms();
        let now_u = u64::try_from(now).unwrap_or(0);
        let f = match trust {
            Some(t) => Folder::with_trust(vfs.as_ref(), t),
            None => Folder::new(vfs.as_ref()),
        };
        // The common sync interface (SUB-004): without the keys it writes
        // only an empty journal and holds the own ops; it compacts the own
        // journal when it grew.
        let mut backend = FolderBackend::new(f, row.snapshot_size.unsigned_abs());
        let last_seq = last_seq.filter(|_| trust.is_some());
        let sent = match backend.send(device_id, &pending, now_u) {
            Ok(s) => s,
            Err(e) => {
                // BUG-725: a full folder may have compacted the journal; the
                // next round must not do it again for nothing.
                self.lock().execute(
                    "UPDATE sync_folder SET snapshot_size = ?1 WHERE id = 1",
                    [i64::try_from(backend.snapshot_size()).unwrap_or(i64::MAX)],
                )?;
                self.folder_failed(e.code())?;
                return Ok(FolderSyncRun {
                    status: self.folder_sync_status()?,
                    ..FolderSyncRun::default()
                });
            }
        };
        if !sent.held
            && let Some(last) = last_seq
        {
            self.lock()
                .execute("DELETE FROM sync_folder_outbox WHERE seq <= ?1", [last])?;
        }
        if sent.resend_own {
            // The unsigned journal is gone: this device's own ops still
            // queued for the LAN go to the folder again, signed.
            self.lock().execute(
                "INSERT OR IGNORE INTO sync_folder_outbox (op_id, payload)
                 SELECT op_id, payload FROM sync_outbox ORDER BY seq",
                [],
            )?;
            tracing::info!(
                target: "pa_catalog::folder_sync",
                source = row.source_id,
                "own folder journal rewritten as a signed one"
            );
        }
        let received = backend.receive(device_id, &mut cursors, now_u, &mut |op| {
            self.apply_remote(op).map_err(|e| e.to_string())
        });
        if let Err(e) = received {
            self.save_cursors(&cursors)?;
            self.folder_failed(e.code())?;
            return Ok(FolderSyncRun {
                status: self.folder_sync_status()?,
                written: sent.ops,
                ..FolderSyncRun::default()
            });
        }
        let report = backend.last_report().cloned().unwrap_or_default();
        if report.unsigned + report.forged > 0 {
            // Device ids and counts only: never the content of the lines.
            tracing::warn!(
                target: "pa_catalog::folder_sync",
                source = row.source_id,
                unsigned = report.unsigned,
                forged = report.forged,
                devices = ?report.refused,
                "refused folder ops not signed by the family"
            );
        } else if trust.is_some() && report.untrusted > 0 {
            tracing::debug!(
                target: "pa_catalog::folder_sync",
                source = row.source_id,
                journals = report.untrusted,
                devices = ?report.refused,
                "journals of devices outside the family not read"
            );
        }
        let snapshot = backend.snapshot_size();
        let read_only = backend.status().health == Health::ReadOnly;
        // After the profiles: a conversation belongs to one (TWI-053).
        if let Some(trust) = trust {
            self.chat_round(Dest::Folder, trust, vfs.as_ref());
            self.ready_take(Dest::Folder, trust, vfs.as_ref());
            self.ready_give(Dest::Folder, trust, vfs.as_ref());
        }
        {
            let conn = self.lock();
            // Without a family the folder is reached but no op moves: the
            // status says so (not a failure: the folder is kept).
            conn.execute(
                "UPDATE sync_folder SET cursors = ?1, snapshot_size = ?2, last_sync_ms = ?3,
                     last_error = ?7, devices = ?4, read_only = ?5, skipped = ?6,
                     failing_since_ms = NULL
                 WHERE id = 1",
                params![
                    serde_json::to_string(&cursors).map_err(|e| Error::Sync(e.to_string()))?,
                    signed(snapshot),
                    now_ms(),
                    i64::try_from(report.devices.len().saturating_sub(report.untrusted))
                        .unwrap_or(i64::MAX),
                    read_only,
                    i64::try_from(report.skipped + report.newer).unwrap_or(i64::MAX),
                    trust.is_none().then_some(FOLDER_UNPAIRED),
                ],
            )?;
        }
        Ok(FolderSyncRun {
            status: self.folder_sync_status()?,
            written: sent.ops,
            changed: report.changed,
        })
    }

    fn save_cursors(&self, cursors: &Cursors) -> Result<(), Error> {
        self.lock().execute(
            "UPDATE sync_folder SET cursors = ?1 WHERE id = 1",
            [serde_json::to_string(cursors).map_err(|e| Error::Sync(e.to_string()))?],
        )?;
        Ok(())
    }

    /// The round could not reach the folder: the status says why, and the
    /// first such round in a row is remembered (an automatic folder away
    /// for long gives way, SYNC-015).
    fn folder_failed(&self, code: &str) -> Result<(), Error> {
        self.lock().execute(
            "UPDATE sync_folder SET last_error = ?1,
                 failing_since_ms = ifnull(failing_since_ms, ?2)
             WHERE id = 1",
            params![code, now_ms()],
        )?;
        Ok(())
    }
}
