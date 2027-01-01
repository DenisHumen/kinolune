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
//! journals and applies their ops like ops from the LAN, in the order they
//! were made, profiles first (what was watched in a profile this device does
//! not have yet would be lost, whoever's journal the profile is in). The first round with a family key, and the first after the key
//! changed (a device was removed), starts the own journal anew with the
//! whole synced state (`cloud_state`), so a clean device gets everything
//! and nothing stays sealed with a key nobody has. Without a family
//! (no keys to sign, no family key to seal) a round reads and writes no
//! ops and the status says `unpaired`.
//! After the subscription ends the server is read-only: the round still
//! reads (restore on a new device) and reports `read_only`.

use pa_library::rusqlite::{OptionalExtension, params};
use pa_library::twitch_chat::Dest;
use pa_sync::backend::{BackendError, FolderBackend, Health, SyncBackend, codes};
use pa_sync::folder::{Cursors, DIR, Folder, FolderError, FolderTrust};
use pa_sync::seal::SealKey;
use pa_sync::{Op, OpBody, outbox};
use pa_vfs::{ErrorKind, Vfs, VfsPath};

use crate::{Catalog, Error, now_ms};

/// Own ops written per round at most.
const WRITE_BATCH: u32 = 2_000;
/// Ops the library did not take because it was held, before a round gives up:
/// each waits for seconds.
const MAX_BUSY: usize = 3;
/// A device's letters to the others, next to its journal
/// ([`Catalog::exchange_family_mail`]).
pub(crate) const MAIL_EXT: &str = ".family";
/// Ends the name in `sync_cloud.family` while nothing of a journal that was
/// started is in the cloud yet.
const UNSENT: &str = ":unsent";
/// Largest letter file read.
pub(crate) const MAX_MAIL: u64 = 1 << 20;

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
    /// The server asked to be left alone this long (BUG-246): a round before
    /// that fails without a request. Only from the round that learned it.
    pub retry_after_ms: Option<u64>,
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
        // SUB-043: remembered, so that it does not go on by itself again.
        if !on {
            self.set_cloud_choice("off")?;
            let conn = self.lock();
            conn.execute("DELETE FROM sync_cloud", [])?;
            conn.execute("DELETE FROM sync_cloud_outbox", [])?;
            drop(conn);
            return self.cloud_sync_status();
        }
        if !pa_sync::hlc::is_valid_device_id(device_id) {
            return Err(Error::Invalid("device id".into()));
        }
        self.set_cloud_choice("on")?;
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
                        retry_after_ms: None,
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

    pub(crate) fn cloud_failed(&self, code: &str) -> Result<CloudSyncRun, Error> {
        self.lock()
            .execute("UPDATE sync_cloud SET last_error = ?1 WHERE id = 1", [code])?;
        Ok(CloudSyncRun {
            status: self.cloud_sync_status()?,
            ..CloudSyncRun::default()
        })
    }

    /// The next round is in the cloud of another account (BUG-724): what the
    /// own journal and letter there hold is not known, they are written anew.
    pub(crate) fn cloud_moved(&self) -> Result<(), Error> {
        self.lock()
            .execute("UPDATE sync_cloud SET family = NULL, roster = NULL", [])?;
        Ok(())
    }

    /// The family's letters of the round on `vfs` (SYNC-022): hands every
    /// other device's text to `take` and leaves the own one (`mail`: its
    /// mark and text, `pa_pairing::mail`) when the others do not have it.
    /// Run it before [`Catalog::run_cloud_sync`]: a device admitted or
    /// removed elsewhere is known, and a new family key used, in the same
    /// round. Does nothing while cloud sync is off; a failure is logged and
    /// tried again in the next round.
    pub fn exchange_family_mail(
        &self,
        device_id: &str,
        vfs: &dyn Vfs,
        take: &mut dyn FnMut(&str) -> Result<(), String>,
        mail: &mut dyn FnMut() -> Result<Option<(String, String)>, String>,
    ) {
        if let Err(e) = self.family_mail_round(device_id, vfs, take, mail) {
            tracing::warn!(
                target: "pa_catalog::cloud_sync",
                error = %e,
                "family letters not exchanged"
            );
        }
    }

    fn family_mail_round(
        &self,
        device_id: &str,
        vfs: &dyn Vfs,
        take: &mut dyn FnMut(&str) -> Result<(), String>,
        mail: &mut dyn FnMut() -> Result<Option<(String, String)>, String>,
    ) -> Result<(), Error> {
        let _serial = self.folder_lock();
        let told: Option<Option<String>> = self
            .lock()
            .query_row("SELECT roster FROM sync_cloud WHERE id = 1", [], |r| {
                r.get(0)
            })
            .optional()?;
        let Some(told) = told else { return Ok(()) };
        let cloud = |e: pa_vfs::VfsError| Error::Sync(e.to_string());
        let dir = VfsPath::parse(DIR).map_err(cloud)?;
        let entries = match vfs.list(&dir) {
            Ok(entries) => entries,
            Err(e) if e.kind() == ErrorKind::NotFound => Vec::new(),
            Err(e) => return Err(cloud(e)),
        };
        let own = format!("{device_id}{MAIL_EXT}");
        let mut there = false;
        for e in entries.iter().filter(|e| e.name.ends_with(MAIL_EXT)) {
            if e.name == own {
                there = true;
                continue;
            }
            if e.metadata.size > MAX_MAIL {
                continue;
            }
            let file = vfs.open(&e.path).map_err(cloud)?;
            let mut text = vec![0; usize::try_from(file.size()).unwrap_or_default()];
            file.read_exact_at(0, &mut text).map_err(cloud)?;
            take(&String::from_utf8_lossy(&text)).map_err(Error::Sync)?;
        }
        // Asked only now: what was taken may be news for a third device.
        let Some((mark, text)) = mail().map_err(Error::Sync)? else {
            return Ok(());
        };
        if there && told.as_deref() == Some(mark.as_str()) {
            return Ok(());
        }
        let Some(w) = vfs.as_write() else {
            return Ok(());
        };
        let path = dir.join(&own).map_err(cloud)?;
        let make = || -> pa_vfs::Result<()> {
            let top = VfsPath::parse("/.kinolune")?;
            for d in [&top, &dir] {
                if vfs.stat(d).is_err() {
                    w.create_dir(d)?;
                }
            }
            w.write_file(&path, 0, &mut text.as_bytes(), text.len() as u64)?;
            Ok(())
        };
        match make() {
            Ok(()) => {}
            // The subscription ended: only reading.
            Err(e) if e.kind() == ErrorKind::PermissionDenied => return Ok(()),
            Err(e) => return Err(cloud(e)),
        }
        self.lock()
            .execute("UPDATE sync_cloud SET roster = ?1 WHERE id = 1", [mark])?;
        Ok(())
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
        let row: Option<(String, i64, Option<String>)> = self
            .lock()
            .query_row(
                "SELECT cursors, snapshot_size, family FROM sync_cloud WHERE id = 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?;
        let Some((mut cursors, mut snapshot, family)) = row else {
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
        // Before the sources of the others come: they are scanned at once
        // (SYNC-027).
        self.ready_take(Dest::Cloud, trust, vfs);
        // The name says what the journal holds, too. One of an older version
        // is written anew: without the PINs (SUB-032) or the passwords of the
        // sources (SUB-051), or with lines sealed by the cipher before
        // BUG-482, which iOS and tvOS do not have (BUG-710).
        let ours = format!(
            "{}:{}:passwords:{}",
            seal.family(),
            seal.epoch(),
            pa_sync::seal::FORM
        );
        // Also when the journal is gone: another account, or a server that
        // lost it. The whole state goes there again.
        let gone = || {
            Folder::journal(device_id)
                .is_ok_and(|p| matches!(vfs.stat(&p), Err(e) if e.kind() == ErrorKind::NotFound))
        };
        // BUG-724: the whole state waits already, a read-only cloud did not
        // take it. Queued again it would only grow, and every journal would be
        // read from its start in every round.
        let unsent = format!("{ours}{UNSENT}");
        let mut waits = family.as_deref() == Some(unsent.as_str());
        let (mut changed, mut own_held) = (0, false);
        if !waits && (family.as_deref() != Some(ours.as_str()) || gone()) {
            // LIB-030 (5): a library back on a copy that still names an
            // older family key would write its journal anew from the copy
            // and lose what the journal holds since the copy. When the key
            // changed after the copy, the journal was already written anew
            // with the current key: its own ops are read first.
            if self.lost_since_last_cloud_sync()? {
                let folder = Folder::with_trust(vfs, trust).with_seal(seal);
                match folder.own_ops(device_id) {
                    Ok(own) => {
                        let own = self.apply_cloud_ops(&own);
                        changed += own.changed;
                        // BUG-725: the journal is the only place that has it.
                        own_held = own.held;
                        if own.busy {
                            let mut run = self.cloud_failed(codes::OTHER)?;
                            run.changed = changed;
                            return Ok(run);
                        }
                    }
                    Err(e) => return self.cloud_failed(BackendError::from(e).code()),
                }
            }
            // A secret store may refuse for days: the round goes on with the
            // old journal, which is written anew once all of it is here.
            if !own_held {
                match self.start_cloud_journal(device_id, seal, &unsent, vfs) {
                    Ok(true) => (cursors, snapshot, waits) = ("{}".to_owned(), 0, true),
                    Ok(false) => {}
                    Err(JournalError::Cloud(e)) => {
                        return self.cloud_failed(BackendError::from(e).code());
                    }
                    Err(JournalError::Local(e)) => return Err(e),
                }
            }
        }
        let mut cursors: Cursors = serde_json::from_str(&cursors).unwrap_or_default();
        self.read_own_after_loss("sync_cloud", device_id, &mut cursors)?;
        let now_u = u64::try_from(now_ms()).unwrap_or(0);
        let folder = Folder::with_trust(vfs, trust).with_seal(seal);
        let mut backend = FolderBackend::new(folder, snapshot.unsigned_abs());
        let mut written = 0;
        // Everything that waits goes in one round: the first one of a big
        // library, or the one after a long time without a connection. What
        // is changed while the round runs is for the next one (BUG-246): a
        // film playing would add a write for every position it saves.
        let mut until = self.cloud_pending_until()?;
        let mut full = false;
        loop {
            let (pending, last_seq) = self.cloud_pending(until)?;
            let sent = match backend.send(device_id, &pending, now_u) {
                Ok(s) => s,
                // BUG-725: no room for the own ops, the others' still come.
                Err(e) if e.code() == codes::FULL => {
                    full = true;
                    break;
                }
                Err(e) => return self.cloud_failed(e.code()),
            };
            written += sent.ops;
            if waits && !sent.held {
                self.lock()
                    .execute("UPDATE sync_cloud SET family = ?1 WHERE id = 1", [&ours])?;
                waits = false;
            }
            if sent.resend_own {
                self.lock().execute(
                    "INSERT OR IGNORE INTO sync_cloud_outbox (op_id, payload)
                     SELECT op_id, payload FROM sync_outbox ORDER BY seq",
                    [],
                )?;
                until = self.cloud_pending_until()?;
            }
            let Some(last) = last_seq.filter(|_| !sent.held) else {
                break;
            };
            self.lock()
                .execute("DELETE FROM sync_cloud_outbox WHERE seq <= ?1", [last])?;
            if last >= until {
                break;
            }
        }
        // All journals first, then their ops in the order they were made:
        // one journal may hold what another one's ops are about. A round
        // that breaks off applies nothing and is read again.
        let mut ops: Vec<Op> = Vec::new();
        if let Err(e) = backend.receive(device_id, &mut cursors, now_u, &mut |op| {
            ops.push(op.clone());
            Ok(false)
        }) {
            let mut run = self.cloud_failed(e.code())?;
            run.written = written;
            return Ok(run);
        }
        // Profiles before everything: a profile edited today holds what was
        // watched in it last year.
        let late = |op: &Op| !matches!(op.body, OpBody::ProfileUpsert { .. });
        ops.sort_by(|a, b| (late(a), &a.hlc, a.op_id).cmp(&(late(b), &b.hlc, b.op_id)));
        let applied = self.apply_cloud_ops(&ops);
        changed += applied.changed;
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
        // After the profiles: a conversation belongs to one (TWI-053).
        self.chat_round(Dest::Cloud, trust, vfs);
        if !full {
            self.ready_give(Dest::Cloud, trust, vfs);
        }
        if applied.held || own_held {
            // BUG-725: the cursors and the time of the last round stay, the
            // next round reads the ops again.
            self.lock().execute(
                "UPDATE sync_cloud SET snapshot_size = ?1 WHERE id = 1",
                [signed(backend.snapshot_size())],
            )?;
            let mut run = self.cloud_failed(codes::OTHER)?;
            (run.written, run.changed) = (written, changed);
            return Ok(run);
        }
        self.lock().execute(
            "UPDATE sync_cloud SET cursors = ?1, snapshot_size = ?2, last_sync_ms = ?3,
                 devices = ?4, read_only = ?5, skipped = ?6, last_error = ?7
             WHERE id = 1",
            params![
                serde_json::to_string(&cursors).map_err(|e| Error::Sync(e.to_string()))?,
                signed(backend.snapshot_size()),
                now_ms(),
                i64::try_from(report.devices.len().saturating_sub(report.untrusted))
                    .unwrap_or(i64::MAX),
                read_only,
                i64::try_from(report.skipped + report.newer + applied.refused).unwrap_or(i64::MAX),
                full.then_some(codes::FULL),
            ],
        )?;
        Ok(CloudSyncRun {
            status: self.cloud_sync_status()?,
            written,
            changed,
        })
    }

    /// Writes `ops` into the library in their order (BUG-725). What failed
    /// for a reason that may pass is tried once more at the end.
    fn apply_cloud_ops(&self, ops: &[Op]) -> Applied {
        let mut done = Applied::default();
        let (mut again, mut busy) = (Vec::new(), 0);
        for op in ops {
            let Err(e) = self.apply_cloud_op(op, &mut done) else {
                continue;
            };
            again.push(op);
            busy += usize::from(matches!(e, Error::Library(_)));
            if busy == MAX_BUSY {
                (done.held, done.busy) = (true, true);
                return done;
            }
        }
        for op in again {
            if let Err(e) = self.apply_cloud_op(op, &mut done) {
                done.held = true;
                if matches!(e, Error::Library(_)) {
                    done.busy = true;
                    break;
                }
            }
        }
        done
    }

    /// An error is one that may pass; an op that can never be applied is
    /// counted as refused.
    fn apply_cloud_op(&self, op: &Op, done: &mut Applied) -> Result<(), Error> {
        match self.apply_remote(op) {
            Ok(changed) => done.changed += usize::from(changed),
            Err(e) => {
                let passing = e.is_passing();
                // The kind and the code only: never what the op says.
                let register = op.body.register();
                tracing::warn!(
                    target: "pa_catalog::cloud_sync",
                    op = register.split('\u{1f}').next().unwrap_or_default(),
                    code = e.code(),
                    passing,
                    "an op of another device not applied"
                );
                if passing {
                    return Err(e);
                }
                done.refused += 1;
            }
        }
        Ok(())
    }

    /// LIB-030 (5): the library lost user data in a repair after the last
    /// cloud round (it went back to a copy).
    fn lost_since_last_cloud_sync(&self) -> Result<bool, Error> {
        let lost = self.restored_at();
        if lost == 0 {
            return Ok(false);
        }
        let last: Option<i64> = self.lock().query_row(
            "SELECT last_sync_ms FROM sync_cloud WHERE id = 1",
            [],
            |r| r.get(0),
        )?;
        Ok(last.unwrap_or(0) < lost)
    }

    /// The `seq` of the newest own op that waits for the cloud, 0 if none.
    fn cloud_pending_until(&self) -> Result<i64, Error> {
        let sql = "SELECT coalesce(max(seq), 0) FROM sync_cloud_outbox";
        Ok(self.lock().query_row(sql, [], |r| r.get(0))?)
    }

    /// The oldest own ops the cloud has not taken up to `until`, at most
    /// [`WRITE_BATCH`], and the `seq` of the last one.
    fn cloud_pending(&self, until: i64) -> Result<(Vec<Op>, Option<i64>), Error> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT seq, payload FROM sync_cloud_outbox WHERE seq <= ?1 ORDER BY seq LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![until, WRITE_BATCH], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
        })?;
        let (mut ops, mut last) = (Vec::new(), None);
        for row in rows {
            let (seq, payload) = row?;
            last = Some(seq);
            if let Ok(op) = outbox::decode(&payload) {
                ops.push(op);
            }
        }
        Ok((ops, last))
    }

    /// Removes the own journal from the cloud and queues the whole synced
    /// state for a new one sealed with `seal` (`family`: its name in
    /// `sync_cloud`). The others' journals are read from their start.
    /// `false`: the cloud is read-only, nothing was done.
    fn start_cloud_journal(
        &self,
        me: &str,
        seal: &SealKey,
        family: &str,
        vfs: &dyn Vfs,
    ) -> Result<bool, JournalError> {
        let path = Folder::journal(me).map_err(JournalError::Cloud)?;
        let removed = vfs.stat(&path).and_then(|_| match vfs.as_write() {
            Some(w) => w.remove_file(&path),
            None => Ok(()),
        });
        match removed {
            Ok(()) => {}
            Err(e) if e.kind() == ErrorKind::NotFound => {}
            // The subscription ended: a later round tries again.
            Err(e) if e.kind() == ErrorKind::PermissionDenied => return Ok(false),
            Err(e) => return Err(JournalError::Cloud(e.into())),
        }
        let ops = self.synced_state(me, seal)?;
        let mut conn = self.lock();
        let tx = conn.transaction().map_err(Error::from)?;
        // What waits already is in the state, or (a deletion) goes after it.
        let later: Vec<String> = {
            let mut stmt = tx
                .prepare("SELECT payload FROM sync_cloud_outbox ORDER BY seq")
                .map_err(Error::from)?;
            stmt.query_map([], |r| r.get(0))
                .and_then(Iterator::collect)
                .map_err(Error::from)?
        };
        tx.execute("DELETE FROM sync_cloud_outbox", [])
            .map_err(Error::from)?;
        for op in &ops {
            let payload = outbox::encode(op).map_err(Error::from)?;
            tx.execute(
                "INSERT INTO sync_cloud_outbox (op_id, payload) VALUES (?1, ?2)",
                params![op.op_id.to_string(), payload],
            )
            .map_err(Error::from)?;
        }
        for payload in later {
            let Ok(op) = outbox::decode(&payload) else {
                continue;
            };
            tx.execute(
                "INSERT OR IGNORE INTO sync_cloud_outbox (op_id, payload) VALUES (?1, ?2)",
                params![op.op_id.to_string(), payload],
            )
            .map_err(Error::from)?;
        }
        tx.execute(
            "UPDATE sync_cloud SET family = ?1, cursors = '{}', snapshot_size = 0 WHERE id = 1",
            [family],
        )
        .map_err(Error::from)?;
        tx.commit().map_err(Error::from)?;
        Ok(true)
    }
}

/// What became of the ops of a round.
#[derive(Debug, Default)]
struct Applied {
    changed: usize,
    /// Never to be applied here.
    refused: usize,
    /// Something is not in the library yet, and may be later.
    held: bool,
    /// It is the library that did not take it, not the secret store.
    busy: bool,
}

/// Why a new journal could not be started.
enum JournalError {
    /// The cloud: a later round tries again.
    Cloud(FolderError),
    Local(Error),
}

impl From<Error> for JournalError {
    fn from(e: Error) -> Self {
        Self::Local(e)
    }
}
