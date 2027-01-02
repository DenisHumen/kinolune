// SPDX-License-Identifier: MPL-2.0
//! Sync of progress and "watched" between paired devices (UI-019), of
//! sources (SYNC-010), profiles (SYNC-009), labels (SYNC-013) and
//! interface settings (SYNC-021).
//!
//! The catalog does not talk to the network: a transport (the LAN node of
//! `pa-sync`) takes [`Catalog::pending_ops`], hands back acknowledgements
//! ([`Catalog::ack_op`]) and the ops of other devices
//! ([`Catalog::apply_remote`]).

use std::sync::{Arc, MutexGuard};

use pa_library::progress as lib_progress;
use pa_library::rusqlite::OptionalExtension;
use pa_model::MediaKey;
use pa_secrets::SecretStore;
use pa_sync::handoff::ResumePoint;
use pa_sync::matching::ItemKeys;
use pa_sync::seal::SealKey;
use pa_sync::twitch_auth::Left;
use pa_sync::{Op, OpBody, OpId, Replica, outbox};

use crate::items::ItemRef;
use crate::progress::{item_of_key, key_of, local_duration, profile};
use crate::{Catalog, Error, now_ms};

/// What the source list sync needs besides the replica (SYNC-010).
#[derive(Debug, Default)]
pub(crate) struct SourceSyncCtx {
    /// Where source passwords live (the source manager's store).
    secrets: Option<Arc<dyn SecretStore>>,
    /// The family's key for the E2E password container.
    seal: Option<SealKey>,
}

fn is_profile_op(body: &OpBody) -> bool {
    matches!(
        body,
        OpBody::ProfileUpsert { .. } | OpBody::ProfileDelete { .. }
    )
}

fn is_source_op(body: &OpBody) -> bool {
    matches!(
        body,
        OpBody::SourceUpsert { .. } | OpBody::SourceDelete { .. }
    )
}

/// Context of sealed pushes (SUB-013): a container moved from another
/// use (a source password, a journal line) does not open as a push.
const PUSH_CONTEXT: &str = "push";

impl Catalog {
    pub(crate) fn sync_lock(&self) -> MutexGuard<'_, Option<Replica>> {
        self.sync.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn source_sync_lock(&self) -> MutexGuard<'_, SourceSyncCtx> {
        self.source_sync.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// The secret store of source passwords (the one the source manager
    /// uses): received passwords go there, synced ones are read from it.
    pub fn set_source_secrets(&self, secrets: Arc<dyn SecretStore>) {
        self.source_sync_lock().secrets = Some(secrets);
    }

    /// The secret store of source passwords, if one was set: the setup of a
    /// new device (UI-046) adds the phone's sources with it.
    pub fn source_secrets(&self) -> Option<Arc<dyn SecretStore>> {
        self.source_sync_lock().secrets.clone()
    }

    /// Call before a device joins a family: its first profile takes the
    /// family's instead of overwriting it, unless the family's is blank
    /// ([`pa_sync::profiles::adopt_family`]).
    pub fn adopt_family_profiles(&self) -> Result<bool, Error> {
        let conn = self.lock();
        Ok(pa_sync::profiles::adopt_family(&conn)?)
    }

    /// The join after [`Self::adopt_family_profiles`] did not happen and this
    /// device starts a family: its first profile goes out like any other
    /// ([`pa_sync::profiles::forget_adopted`]).
    pub fn forget_adopted_profiles(&self) -> Result<bool, Error> {
        let conn = self.lock();
        Ok(pa_sync::profiles::forget_adopted(&conn)?)
    }

    /// This device joined after [`Self::adopt_family_profiles`] and is the
    /// first one there: a server has no profiles of its own (SYNC-023). Its
    /// first profile becomes the family's. Without this it would wait for
    /// one that never comes, and so would the next device.
    pub fn send_first_profile(&self) -> Result<(), Error> {
        self.forget_adopted_profiles()?;
        self.sync_profiles()?;
        Ok(())
    }

    /// The family's key for sealing source passwords (SYNC-010), `None`
    /// when the device has no family. A new key (another epoch) seals the
    /// synced passwords again.
    pub fn set_seal_key(&self, key: Option<SealKey>) -> Result<(), Error> {
        let changed = {
            let mut ctx = self.source_sync_lock();
            let changed = ctx.seal != key;
            ctx.seal = key;
            changed
        };
        if changed {
            self.sync_sources()?;
            self.sync_profiles()?;
        }
        Ok(())
    }

    /// SUB-013: `content` sealed with the family key for a push through our
    /// backend (which never opens it); `None` without a family.
    pub fn seal_push(&self, content: &[u8]) -> Option<String> {
        let key = self.seal_key()?;
        pa_sync::seal::seal(&key, PUSH_CONTEXT, content).ok()
    }

    /// SUB-013: the content of a push sealed by a device of this family;
    /// `None` when it does not open (another family, an old family key,
    /// damage, no family here).
    pub fn open_push(&self, sealed: &str) -> Option<Vec<u8>> {
        let key = self.seal_key()?;
        pa_sync::seal::open(&key, PUSH_CONTEXT, sealed)
            .ok()
            .map(|p| p.to_vec())
    }

    /// SUB-048: the epoch and the key that open pushes of this family and
    /// nothing else; `None` without a family.
    pub fn push_key(&self) -> Option<(u32, [u8; 32])> {
        let key = self.seal_key()?;
        Some((key.epoch(), *key.context_key(PUSH_CONTEXT)))
    }

    /// The family's sealing key, if the device has a family (TWI-045 seals
    /// the shared Twitch sign-in with it).
    pub(crate) fn seal_key(&self) -> Option<SealKey> {
        self.source_sync_lock().seal.clone()
    }

    /// Records ops for the label changes of the main library (categories,
    /// their items, tags, ratings; SYNC-013) not sent yet, and writes the
    /// parked label ops of other devices whose profile, category or item is
    /// here now. Every label change of the main library calls it; so does
    /// sync start. Returns the number of ops queued; 0 while sync is off.
    pub fn sync_labels(&self) -> Result<usize, Error> {
        let mut conn = self.lock();
        let mut sync = self.sync_lock();
        let Some(replica) = sync.as_mut() else {
            return Ok(0);
        };
        let tx = conn.transaction()?;
        let now = now_ms();
        let n = crate::label_sync::reconcile(&tx, &mut |c, body, aliases, since| {
            let Some(since) = since.and_then(|ms| u64::try_from(ms).ok()) else {
                return Ok(replica.record_aliased(c, body, aliases, now)?);
            };
            let changed = pa_sync::Hlc {
                wall_ms: since,
                counter: 0,
                device: replica.device_id().to_owned(),
            };
            Ok(replica.record_after(c, body, &changed, now)?)
        })?;
        tx.commit()?;
        Ok(n)
    }

    /// Writes a label op of another device (SYNC-013).
    fn apply_remote_label(&self, op: &Op) -> Result<bool, Error> {
        let mut conn = self.lock();
        let mut sync = self.sync_lock();
        let Some(replica) = sync.as_mut() else {
            return Ok(false);
        };
        // Orders this device's next ops after it; the durable last-writer-
        // wins check is against the registers in `label_sync`.
        replica.receive_saved(&conn, op, now_ms())?;
        let tx = conn.transaction()?;
        let changed = crate::label_sync::apply_remote(&tx, op)?;
        tx.commit()?;
        Ok(changed)
    }

    /// Records ops for local changes of synced sources (new, edited,
    /// deleted, sync switched on) that were not sent yet. Call it after
    /// the source manager changed a source; sync start calls it too.
    /// Returns the number of ops queued; 0 while sync is off.
    pub fn sync_sources(&self) -> Result<usize, Error> {
        if self.sync_lock().is_none() {
            return Ok(0);
        }
        let seal = self.seal_key();
        let due = {
            let conn = self.lock();
            pa_sources::sync::passwords_due(&conn, seal.as_ref(), false)
                .map_err(|e| Error::Sync(e.to_string()))?
        };
        self.with_secrets(due, |secrets| {
            let mut conn = self.lock();
            let mut sync = self.sync_lock();
            let Some(replica) = sync.as_mut() else {
                return Ok(0);
            };
            let seal = self.seal_key();
            let tx = conn.transaction()?;
            let now = now_ms();
            let n = pa_sources::sync::reconcile(&tx, secrets, seal.as_ref(), &mut |c, body| {
                replica.record(c, body, now).map(|op| (op.hlc, op.op_id))
            })
            .map_err(|e| Error::Sync(e.to_string()))?;
            tx.commit()?;
            Ok(n)
        })
    }

    /// Runs `work`, which takes the locks of the library itself, with a
    /// secret store that never asks the keychain under them (BUG-735).
    /// `due` is read before. `work` runs again after each password it
    /// missed or has to save first.
    pub(crate) fn with_secrets<T>(
        &self,
        due: Vec<pa_secrets::SecretKey>,
        mut work: impl FnMut(Option<&dyn SecretStore>) -> Result<T, Error>,
    ) -> Result<T, Error> {
        let Some(store) = self.source_secrets() else {
            return work(None);
        };
        // One at a time: the same change may arrive over the LAN and through
        // the cloud at once, and both would save its password under one key.
        // Taken before every other lock, and never on the interface thread.
        let _turn = self.secret_work.lock().unwrap_or_else(|e| e.into_inner());
        let later = pa_sources::sync::Later::new(store.as_ref());
        let run = || {
            later.read(due).map_err(crate::error::source_op)?;
            loop {
                match work(Some(&later)) {
                    Err(e) if !later.settle().map_err(crate::error::source_op)? => return Err(e),
                    Err(_) => {}
                    done => return done,
                }
            }
        };
        let result = run();
        later.finish(result.is_ok());
        result
    }

    /// The owner let a device into the family and left «Передать источники
    /// и пароли» on: every network source that can travel goes with its
    /// password, sealed with the family key (SYNC-010). Local folders and
    /// personal media stay. Returns the number of sources switched on.
    pub fn share_sources(&self) -> Result<usize, Error> {
        let n = self.lock().execute(
            "UPDATE sources SET sync_mode = 2,
                    sync_id = ifnull(sync_id, lower(hex(randomblob(16))))
             WHERE kind IN ('smb', 'webdav', 'subsonic') AND sync_mode <> 2
               AND ifnull(content_type, '') <> 'personal'
               AND id NOT IN (SELECT source_id FROM source_left_here)",
            [],
        )?;
        self.sync_sources()?;
        Ok(n)
    }

    /// Records ops for local profile changes (new, edited, PIN set or
    /// removed, deleted) not sent yet (SYNC-009); with the family key the
    /// PIN hash goes sealed. Returns the number of ops; 0 while sync is off.
    pub fn sync_profiles(&self) -> Result<usize, Error> {
        let mut conn = self.lock();
        let mut sync = self.sync_lock();
        let Some(replica) = sync.as_mut() else {
            return Ok(0);
        };
        let seal = self.seal_key();
        let tx = conn.transaction()?;
        let now = now_ms();
        let n = pa_sync::profiles::reconcile(&tx, seal.as_ref(), &mut |c, body| {
            replica.record(c, body, now).map(|op| (op.hlc, op.op_id))
        })?;
        tx.commit()?;
        Ok(n)
    }

    /// Writes a `profile.*` op of another device.
    fn apply_remote_profile(&self, op: &Op) -> Result<bool, Error> {
        let mut conn = self.lock();
        let mut sync = self.sync_lock();
        let Some(replica) = sync.as_mut() else {
            return Ok(false);
        };
        replica.receive_saved(&conn, op, now_ms())?;
        let seal = self.seal_key();
        let tx = conn.transaction()?;
        let applied = pa_sync::profiles::apply_remote(&tx, seal.as_ref(), op, now_ms())?;
        if applied == pa_sync::profiles::Applied::Changed {
            // Labels and progress of this profile that came before it.
            crate::label_sync::retry_parked(&tx)?;
            pa_library::progress_parts::write_waiting(&tx)?;
        }
        if applied == pa_sync::profiles::Applied::Kept {
            pa_sync::profiles::send_kept(&tx, seal.as_ref(), &mut |c, body| {
                replica
                    .record_after(c, body, &op.hlc, now_ms())
                    .map(|op| (op.hlc, op.op_id))
            })?;
        }
        tx.commit()?;
        if applied == pa_sync::profiles::Applied::Deleted {
            // Its recent chat too (TWI-053).
            self.chat_drop_strangers(&conn);
            self.taste_drop_strangers(&conn);
        }
        Ok(matches!(
            applied,
            pa_sync::profiles::Applied::Changed | pa_sync::profiles::Applied::Deleted
        ))
    }

    /// Writes a `source.*` op of another device (with its password, if
    /// sealed for this family, into the secret store only).
    fn apply_remote_source(&self, op: &Op) -> Result<bool, Error> {
        let (applied, answer) = self.with_secrets(Vec::new(), |secrets| {
            let mut conn = self.lock();
            let mut sync = self.sync_lock();
            let Some(replica) = sync.as_mut() else {
                return Ok((pa_sources::sync::Applied::Unchanged, false));
            };
            // Orders this device's next ops after it; the durable last-writer-
            // wins check is against the stamps in `sources`.
            replica.receive_saved(&conn, op, now_ms())?;
            let seal = self.seal_key();
            let tx = conn.transaction()?;
            let applied = pa_sources::sync::apply_remote(&tx, secrets, seal.as_ref(), op)
                .map_err(crate::error::source_op)?;
            if applied == pa_sources::sync::Applied::Deleted {
                crate::recognize::remove_orphans(&tx)?;
                pa_library::music::remove_orphans(&tx)?;
            }
            tx.commit()?;
            if applied == pa_sources::sync::Applied::Deleted {
                pa_library::search::sync(&conn)?;
            }
            // SUB-043: one share under two ids became one, or a source the
            // family removed stays here only: the others have to hear of it.
            let answer =
                pa_sources::sync_leave::has_pending(&conn).map_err(crate::error::source_op)?;
            Ok((applied, answer))
        })?;
        if answer {
            self.sync_sources()?;
        }
        Ok(applied != pa_sources::sync::Applied::Unchanged)
    }

    /// Turns sync on for this device: from now on progress changes are
    /// recorded as ops of `device_id` in the outbox. The clock continues
    /// after the newest queued op. Calling it again with the same id keeps
    /// the replica.
    pub fn enable_sync(&self, device_id: &str) -> Result<(), Error> {
        let conn = self.lock();
        let mut sync = self.sync_lock();
        if sync.as_ref().is_some_and(|r| r.device_id() == device_id) {
            return Ok(());
        }
        let mut replica = Replica::new(device_id)?;
        replica.set_on_record(
            self.on_record
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone(),
        );
        if let Some(hlc) = outbox::newest_hlc(&conn)? {
            let now = u64::try_from(now_ms()).unwrap_or(0);
            // A stamp from a clock far ahead is ignored, not fatal.
            let _ = replica.clock_mut().observe(&hlc, now);
        }
        // BUG-908: a sign-in that came before this start is sent by nobody
        // again. One that is not taken (a clock far ahead) is no error.
        for op in crate::cloud_state::twitch_auth(&conn)? {
            let _ = replica.receive(&op, now_ms());
        }
        outbox::compact(&conn)?;
        pa_library::progress_parts::write_waiting(&conn)?;
        *sync = Some(replica);
        drop(sync);
        drop(conn);
        // Sources, profiles and labels added or changed while unpaired go
        // out now.
        self.sync_sources()?;
        self.sync_profiles()?;
        self.sync_labels()?;
        self.sync_folder_rules()?;
        Ok(())
    }

    /// `call` hears of every change of this device that syncs, from now on
    /// ([`pa_sync::OnRecord`]).
    pub fn set_on_record(&self, call: pa_sync::OnRecord) {
        self.chat.set_ask(call.clone());
        let mut sync = self.sync_lock();
        if let Some(replica) = sync.as_mut() {
            replica.set_on_record(Some(call.clone()));
        }
        *self.on_record.lock().unwrap_or_else(|e| e.into_inner()) = Some(call);
    }

    /// Turns sync off (the device left its family) and drops the outbox:
    /// nobody is left to send it to.
    pub fn disable_sync(&self) -> Result<(), Error> {
        self.leave_sync(None)
    }

    /// [`Self::disable_sync`], remembering how the family ended until the
    /// shared Twitch sign-in is dealt with ([`Self::twitch_left`]).
    pub fn leave_sync(&self, left: Option<Left>) -> Result<(), Error> {
        let conn = self.lock();
        *self.sync_lock() = None;
        conn.execute("DELETE FROM sync_outbox", [])?;
        pa_sources::sync::reset(&conn).map_err(|e| Error::Sync(e.to_string()))?;
        pa_sync::profiles::reset(&conn)?;
        crate::label_sync::reset(&conn)?;
        pa_library::progress_parts::forget_waiting(&conn)?;
        // Folder rules (META-017) go out again after the next pairing.
        conn.execute("DELETE FROM folder_rule_sync", [])?;
        crate::cloud_state::forget_twitch_auth(&conn, left)?;
        // The next family's journal in the cloud starts anew (SYNC-022).
        conn.execute("UPDATE sync_cloud SET family = NULL", [])?;
        Ok(())
    }

    /// Device id of the sync replica, if sync is on.
    pub fn sync_device_id(&self) -> Option<String> {
        self.sync_lock().as_ref().map(|r| r.device_id().to_owned())
    }

    /// Queued local ops, oldest first, after dropping the ones a newer op of
    /// the same register replaced.
    pub fn pending_ops(&self, limit: u32) -> Result<Vec<Op>, Error> {
        let conn = self.lock();
        outbox::compact(&conn)?;
        Ok(outbox::due(&conn, i64::MAX, limit)?
            .into_iter()
            .map(|p| p.op)
            .collect())
    }

    /// Own changes no other device has acknowledged yet: the LAN outbox,
    /// what waits on this device while the family is out of reach (UI-053).
    pub fn outbox_len(&self) -> Result<u64, Error> {
        let conn = self.lock();
        let n: i64 = conn.query_row("SELECT count(*) FROM sync_outbox", [], |r| r.get(0))?;
        Ok(n.unsigned_abs())
    }

    /// Removes an op another device holds now. `false` if it was not queued.
    pub fn ack_op(&self, op_id: OpId) -> Result<bool, Error> {
        let conn = self.lock();
        Ok(outbox::ack(&conn, op_id)?)
    }

    /// Writes an op of another device into the library. Returns whether
    /// anything changed. Without sync on, nothing is applied.
    pub fn apply_remote(&self, op: &Op) -> Result<bool, Error> {
        if is_source_op(&op.body) {
            return self.apply_remote_source(op);
        }
        if is_profile_op(&op.body) {
            return self.apply_remote_profile(op);
        }
        if crate::label_sync::is_label_op(&op.body) {
            return self.apply_remote_label(op);
        }
        if matches!(op.body, OpBody::FolderRule { .. }) {
            return self.apply_remote_folder_rule(op);
        }
        if matches!(op.body, OpBody::UploadEvent { .. }) {
            return self.apply_remote_upload(op);
        }
        if crate::refused::is_refused_op(&op.body) {
            return self.apply_remote_refused(op);
        }
        if crate::ui_settings::is_ui_setting_op(&op.body) {
            return self.apply_remote_ui_setting(op);
        }
        let conn = self.lock();
        let mut sync = self.sync_lock();
        let Some(replica) = sync.as_mut() else {
            return Ok(false);
        };
        crate::cloud_state::keep_twitch_auth(&conn, op)?;
        Ok(replica.receive_into(&conn, op, now_ms())?)
    }

    /// Sync id of the profile progress is stored for (`profiles.sync_id`,
    /// the `profile` of ops and `pb.*` messages).
    pub fn sync_profile(&self) -> Result<String, Error> {
        let conn = self.lock();
        Ok(conn
            .query_row(
                "SELECT sync_id FROM profiles WHERE id = ?1",
                [profile(&conn)?],
                |r| r.get::<_, String>(0),
            )
            .optional()?
            .unwrap_or_else(|| "default".to_owned()))
    }

    /// The media key progress of `item` is synced under (SYNC-003: the key
    /// of `pb.update`); `None` until its file is fingerprinted.
    pub fn sync_key(&self, item: ItemRef) -> Result<Option<MediaKey>, Error> {
        let conn = self.lock();
        Ok(key_of(&conn, item)?.map(|(key, _)| key))
    }

    /// Every key of `item` (SYNC-004): the one ops and `pb.*` messages are
    /// about ([`sync_key`](Self::sync_key)) and the others as aliases —
    /// provider ids, `file:` and `ed2k:` keys of its versions.
    pub fn sync_keys(&self, item: ItemRef) -> Result<Option<ItemKeys>, Error> {
        let conn = self.lock();
        crate::matching::item_keys(&conn, item)
    }

    /// The item of this library a synced key belongs to, if any: by the key,
    /// else by the keys other devices linked to it (SYNC-004).
    pub fn item_for_key(&self, key: &MediaKey) -> Result<Option<ItemRef>, Error> {
        let conn = self.lock();
        item_of_key(&conn, key)
    }

    /// The item a message about `key` with `aliases` (`pb.*`, SYNC-004) is
    /// about here: the key, its aliases by priority, then linked keys.
    /// Aliases of kinds this build does not know are skipped.
    pub fn item_for_keys(
        &self,
        key: &MediaKey,
        aliases: &[String],
    ) -> Result<Option<ItemRef>, Error> {
        let conn = self.lock();
        crate::matching::resolve(&conn, key, &pa_sync::matching::parse_aliases(aliases))
    }

    /// The film or episode another device asks to open here (EXT-005):
    /// [`item_for_keys`](Self::item_for_keys), but only one the active
    /// profile sees and whose file is present. A hidden title is the same
    /// `None` as a missing one: the answer goes to another device.
    pub fn title_for_keys(
        &self,
        key: &MediaKey,
        aliases: &[String],
    ) -> Result<Option<ItemRef>, Error> {
        let conn = self.lock();
        let aliases = pa_sync::matching::parse_aliases(aliases);
        let Some(item @ (ItemRef::Movie(_) | ItemRef::Episode(_))) =
            crate::matching::resolve(&conn, key, &aliases)?
        else {
            return Ok(None);
        };
        Ok(crate::items::item(&conn, item)?.map(|i| i.id))
    }

    /// Changes when the library file is made anew (EXT-005): then the same
    /// item ids name other titles. The creation time of the first profile,
    /// which every library file gets when it is made.
    pub fn library_id(&self) -> Result<String, Error> {
        let created: i64 = self.lock().query_row(
            "SELECT created_at_ms FROM profiles ORDER BY id LIMIT 1",
            [],
            |r| r.get(0),
        )?;
        Ok(format!("{created:x}"))
    }

    /// Duration of the file `item` plays here (its default version), if
    /// known: a point of another version is carried onto it with
    /// [`ResumePoint::for_version`] (SYNC-004).
    pub fn local_duration_ms(&self, item: ItemRef) -> Result<Option<u64>, Error> {
        let conn = self.lock();
        local_duration(&conn, item)
    }

    /// Stored progress of `item` as a resume point (SYNC-003): the last
    /// change on any device under any of its keys (SYNC-004), stamped with
    /// its time and device, carried onto this device's version.
    pub fn resume_point(&self, item: ItemRef) -> Result<Option<ResumePoint>, Error> {
        let conn = self.lock();
        crate::profiles::require_visible(&conn, item)?;
        let Some(p) = crate::matching::merged(&conn, profile(&conn)?, item)? else {
            return Ok(None);
        };
        if p.watched {
            return Ok(None);
        }
        Ok(Some(
            ResumePoint::from_progress(&p).for_version(local_duration(&conn, item)?),
        ))
    }

    /// Stored progress under a media key that is not a catalog item (a
    /// Twitch VOD, TWI-005) as a resume point.
    pub fn resume_point_for_key(&self, key: &MediaKey) -> Result<Option<ResumePoint>, Error> {
        let conn = self.lock();
        Ok(lib_progress::get(&conn, profile(&conn)?, key)?
            .filter(|p| !p.watched)
            .map(|p| ResumePoint::from_progress(&p)))
    }
}
