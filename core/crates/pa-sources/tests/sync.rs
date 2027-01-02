// SPDX-License-Identifier: MPL-2.0
//! SYNC-010: the source list between two devices without a network: ops
//! go from one library to the other by hand. Last writer wins by HLC,
//! deletion propagates and wins over older upserts, the password travels
//! only sealed and lands in the receiver's secret store.

use std::path::Path;
use std::sync::Arc;

use pa_library::rusqlite::Connection;
use pa_secrets::{MemoryStore, SecretKey, SecretStore, SecretString};
use pa_sources::sync::{self, Applied};
use pa_sources::{NewSource, PasswordChange, SourceKind, SourceManager, SourceSync, SourceUpdate};
use pa_sync::folder::for_folder;
use pa_sync::seal::SealKey;
use pa_sync::{Op, OpBody, Replica, outbox};

const PASSWORD: &str = "Tr0ub4dor&3-sync010";

struct Device {
    manager: SourceManager,
    conn: Connection,
    store: Arc<MemoryStore>,
    replica: Replica,
    seal: Option<SealKey>,
    clock_ms: i64,
    _dir: tempfile::TempDir,
}

fn family_key(epoch: u32) -> SealKey {
    SealKey::new("family-1", epoch, &[0x42; 32])
}

fn device(id: &str) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let store = Arc::new(MemoryStore::new());
    let manager = SourceManager::open(&db, Arc::clone(&store) as Arc<dyn SecretStore>).unwrap();
    Device {
        manager,
        conn: pa_library::open(&db).unwrap(),
        store,
        replica: Replica::new(id).unwrap(),
        seal: Some(family_key(1)),
        clock_ms: 1_763_000_000_000,
        _dir: dir,
    }
}

impl Device {
    /// Records ops for local changes and returns them.
    fn outgoing(&mut self) -> Vec<Op> {
        self.clock_ms += 1_000;
        let now = self.clock_ms;
        let tx = self.conn.transaction().unwrap();
        let replica = &mut self.replica;
        sync::reconcile(
            &tx,
            Some(self.store.as_ref() as &dyn SecretStore),
            self.seal.as_ref(),
            &mut |c, body| replica.record(c, body, now).map(|op| (op.hlc, op.op_id)),
        )
        .unwrap();
        tx.commit().unwrap();
        let ops: Vec<Op> = outbox::due(&self.conn, i64::MAX, 100)
            .unwrap()
            .into_iter()
            .map(|p| p.op)
            .collect();
        for op in &ops {
            outbox::ack(&self.conn, op.op_id).unwrap();
        }
        ops
    }

    fn apply(&mut self, op: &Op) -> Applied {
        self.clock_ms += 1_000;
        self.replica.receive(op, self.clock_ms).unwrap();
        let tx = self.conn.transaction().unwrap();
        let applied = sync::apply_remote(
            &tx,
            Some(self.store.as_ref() as &dyn SecretStore),
            self.seal.as_ref(),
            op,
        )
        .unwrap();
        tx.commit().unwrap();
        applied
    }

    fn password_of(&self, id: i64) -> Option<String> {
        let cred: Option<String> = self
            .conn
            .query_row(
                "SELECT credential_ref FROM sources WHERE id = ?1",
                [id],
                |r| r.get(0),
            )
            .unwrap();
        cred.and_then(|c| self.store.get(&SecretKey::new(c).unwrap()).unwrap())
            .map(|p| p.expose().to_owned())
    }
}

fn smb(sync: SourceSync, password: &str) -> NewSource {
    NewSource::new(SourceKind::Smb, "NAS", "smb://nas.local/media/Movies")
        .with_login("anna", SecretString::new(password))
        .with_sync(sync)
}

fn bytes_under(dir: &Path) -> Vec<u8> {
    let mut all = Vec::new();
    for entry in std::fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            all.extend(bytes_under(&path));
        } else {
            all.extend(std::fs::read(&path).unwrap());
        }
    }
    all
}

fn contains(hay: &[u8], needle: &str) -> bool {
    hay.windows(needle.len()).any(|w| w == needle.as_bytes())
}

#[test]
fn password_travels_sealed_and_lands_in_the_receivers_store() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    let created = phone
        .manager
        .create(smb(SourceSync::WithPassword, PASSWORD))
        .unwrap();
    assert_eq!(created.sync, SourceSync::WithPassword);

    let ops = phone.outgoing();
    assert_eq!(ops.len(), 1);
    let wire = pa_sync::outbox::encode(&ops[0]).unwrap();
    assert!(!wire.contains(PASSWORD), "op in clear: {wire}");
    assert!(
        wire.contains("\"secret\":\"sb1."),
        "sealed container: {wire}"
    );
    assert_eq!(tv.apply(&ops[0]), Applied::Changed);

    let tv_sources = tv.manager.list().unwrap();
    assert_eq!(tv_sources.len(), 1);
    let s = &tv_sources[0];
    assert_eq!(
        (
            s.kind,
            s.name.as_str(),
            s.uri.as_str(),
            s.username.as_deref()
        ),
        (
            SourceKind::Smb,
            "NAS",
            "smb://nas.local/media/Movies",
            Some("anna")
        )
    );
    assert!(s.has_password);
    assert_eq!(s.sync, SourceSync::WithPassword);
    assert_eq!(tv.password_of(s.id).as_deref(), Some(PASSWORD));

    // Applied ops are not echoed back.
    assert!(tv.outgoing().is_empty());
    assert!(phone.outgoing().is_empty());

    // Not in the databases (WAL included), not in the outbox.
    for dev in [&phone, &tv] {
        dev.conn
            .execute_batch("PRAGMA wal_checkpoint(FULL);")
            .unwrap();
        assert!(!contains(&bytes_under(dev._dir.path()), PASSWORD));
    }
}

#[test]
fn settings_only_keeps_the_receivers_own_password() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::Settings, PASSWORD))
        .unwrap();
    let ops = phone.outgoing();
    assert!(!outbox::encode(&ops[0]).unwrap().contains("secret"));
    tv.apply(&ops[0]);
    let id = tv.manager.list().unwrap()[0].id;
    assert!(!tv.manager.get(id).unwrap().has_password);
    tv.manager
        .update(
            id,
            SourceUpdate {
                password: PasswordChange::Set(SecretString::new("tv-own")),
                ..Default::default()
            },
        )
        .unwrap();
    // A settings change from the phone does not touch it.
    let pid = phone.manager.list().unwrap()[0].id;
    phone
        .manager
        .update(
            pid,
            SourceUpdate {
                name: Some("NAS 2".into()),
                ..Default::default()
            },
        )
        .unwrap();
    tv.outgoing(); // the TV's own password change: settings only, no secret
    phone.clock_ms = tv.clock_ms + 60_000;
    for op in phone.outgoing() {
        tv.apply(&op);
    }
    assert_eq!(tv.manager.get(id).unwrap().name, "NAS 2");
    assert_eq!(tv.password_of(id).as_deref(), Some("tv-own"));
}

/// BUG-040: a source moved to another address (or account) by another
/// device, without a password in the op, does not take the receiver's own
/// password along: it would go to an address nobody confirmed here.
#[test]
fn a_new_address_without_a_password_drops_the_local_one() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::Settings, PASSWORD))
        .unwrap();
    tv.apply(&phone.outgoing()[0]);
    let id = tv.manager.list().unwrap()[0].id;
    tv.manager
        .update(
            id,
            SourceUpdate {
                password: PasswordChange::Set(SecretString::new("tv-own")),
                ..Default::default()
            },
        )
        .unwrap();
    tv.outgoing();
    let cred: String = tv
        .conn
        .query_row(
            "SELECT credential_ref FROM sources WHERE id = ?1",
            [id],
            |r| r.get(0),
        )
        .unwrap();

    let pid = phone.manager.list().unwrap()[0].id;
    phone
        .manager
        .update(
            pid,
            SourceUpdate {
                address: Some("smb://elsewhere.example/media".into()),
                ..Default::default()
            },
        )
        .unwrap();
    phone.clock_ms = tv.clock_ms + 60_000;
    for op in phone.outgoing() {
        tv.apply(&op);
    }
    let s = tv.manager.get(id).unwrap();
    assert!(s.uri.contains("elsewhere.example"), "{}", s.uri);
    assert!(!s.has_password, "the password stays with the old address");
    assert_eq!(tv.password_of(id), None);
    // And it is gone from the secret store, not just unlinked.
    assert!(
        tv.store
            .get(&SecretKey::new(cred).unwrap())
            .unwrap()
            .is_none()
    );

    // A password typed here for the new address stays on the next change
    // of settings only.
    tv.manager
        .update(
            id,
            SourceUpdate {
                password: PasswordChange::Set(SecretString::new("tv-new")),
                ..Default::default()
            },
        )
        .unwrap();
    tv.outgoing();
    phone
        .manager
        .update(
            pid,
            SourceUpdate {
                name: Some("NAS 3".into()),
                ..Default::default()
            },
        )
        .unwrap();
    phone.clock_ms = tv.clock_ms + 60_000;
    for op in phone.outgoing() {
        tv.apply(&op);
    }
    assert_eq!(tv.password_of(id).as_deref(), Some("tv-new"));
}

#[test]
fn last_writer_wins_and_deletion_propagates() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::WithPassword, PASSWORD))
        .unwrap();
    let create = phone.outgoing().remove(0);
    tv.apply(&create);
    let pid = phone.manager.list().unwrap()[0].id;
    let tid = tv.manager.list().unwrap()[0].id;

    // Both edit; the TV edits later (its clock is ahead), so it wins.
    phone
        .manager
        .update(
            pid,
            SourceUpdate {
                name: Some("Phone name".into()),
                ..Default::default()
            },
        )
        .unwrap();
    let from_phone = phone.outgoing().remove(0);
    tv.clock_ms = phone.clock_ms + 60_000;
    tv.manager
        .update(
            tid,
            SourceUpdate {
                name: Some("TV name".into()),
                ..Default::default()
            },
        )
        .unwrap();
    let from_tv = tv.outgoing().remove(0);
    assert_eq!(phone.apply(&from_tv), Applied::Changed);
    assert_eq!(
        tv.apply(&from_phone),
        Applied::Unchanged,
        "older edit loses"
    );
    assert_eq!(phone.apply(&from_phone), Applied::Unchanged, "duplicate");
    assert_eq!(phone.manager.get(pid).unwrap().name, "TV name");
    assert_eq!(tv.manager.get(tid).unwrap().name, "TV name");
    // The password survives a settings edit on the other device.
    assert_eq!(tv.password_of(tid).as_deref(), Some(PASSWORD));

    // Delete on the TV: the phone loses the source and its password.
    let phone_cred: String = phone
        .conn
        .query_row(
            "SELECT credential_ref FROM sources WHERE id = ?1",
            [pid],
            |r| r.get(0),
        )
        .unwrap();
    tv.manager.delete(tid).unwrap();
    let delete = tv.outgoing();
    assert_eq!(delete.len(), 1);
    assert!(matches!(
        delete[0].body,
        pa_sync::OpBody::SourceDelete { .. }
    ));
    assert_eq!(phone.apply(&delete[0]), Applied::Deleted);
    assert!(phone.manager.list().unwrap().is_empty());
    assert!(
        phone
            .store
            .get(&SecretKey::new(phone_cred).unwrap())
            .unwrap()
            .is_none()
    );
    // The phone does not send the delete back.
    assert!(phone.outgoing().is_empty());

    // A late, older upsert does not bring it back; a newer one does.
    assert_eq!(phone.apply(&from_tv), Applied::Unchanged);
    assert_eq!(phone.apply(&create), Applied::Unchanged);
    assert!(phone.manager.list().unwrap().is_empty());
}

#[test]
fn a_newer_upsert_restores_a_deleted_source() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::Settings, PASSWORD))
        .unwrap();
    tv.apply(&phone.outgoing()[0]);
    let tid = tv.manager.list().unwrap()[0].id;
    tv.manager.delete(tid).unwrap();
    let delete = tv.outgoing().remove(0);

    // The phone edits after the delete (its clock is ahead): the edit wins.
    let pid = phone.manager.list().unwrap()[0].id;
    phone.clock_ms = tv.clock_ms + 60_000;
    phone
        .manager
        .update(
            pid,
            SourceUpdate {
                name: Some("Still here".into()),
                ..Default::default()
            },
        )
        .unwrap();
    let edit = phone.outgoing().remove(0);
    assert_eq!(phone.apply(&delete), Applied::Unchanged);
    assert_eq!(tv.apply(&edit), Applied::Changed);
    assert_eq!(tv.manager.list().unwrap()[0].name, "Still here");
}

#[test]
fn another_key_epoch_keeps_the_local_password() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    tv.seal = Some(family_key(2));
    phone
        .manager
        .create(smb(SourceSync::WithPassword, PASSWORD))
        .unwrap();
    tv.apply(&phone.outgoing()[0]);
    let s = &tv.manager.list().unwrap()[0];
    assert_eq!(s.username.as_deref(), Some("anna"), "settings still apply");
    assert!(!s.has_password, "the container does not open");
    assert!(tv.outgoing().is_empty(), "nothing empty goes back");

    // After the key rotation reaches the phone, it seals again.
    phone.seal = Some(family_key(2));
    let again = phone.outgoing();
    assert_eq!(again.len(), 1);
    tv.apply(&again[0]);
    let s = &tv.manager.list().unwrap()[0];
    assert_eq!(tv.password_of(s.id).as_deref(), Some(PASSWORD));
}

/// BUG-482: a password sealed by a version before the change of the cipher.
#[test]
fn a_password_sealed_by_an_older_version_still_arrives() {
    const ID: &str = "0190d3c4-5b6a-7c8d-9e0f-112233445566";
    const SEALED: &str =
        "sb1.1.BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHi7jsZ2EJSYgh9NZpeXgH_rFQF1Lfs7PWvSA4_ey7";
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::WithPassword, PASSWORD))
        .unwrap();
    let mut op = phone.outgoing().remove(0);
    if let OpBody::SourceUpsert { source, secret, .. } = &mut op.body {
        *source = ID.into();
        *secret = Some(SEALED.into());
    }
    assert_eq!(tv.apply(&op), Applied::Changed);
    let id = tv.manager.list().unwrap()[0].id;
    assert_eq!(tv.password_of(id).as_deref(), Some("hunter2 of old"));
}

/// BUG-482: what an older version sent goes out once more in the new form,
/// for the devices that cannot open the old one, and only once.
#[test]
fn a_password_goes_out_again_in_the_new_form_once() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::WithPassword, PASSWORD))
        .unwrap();
    tv.apply(&phone.outgoing()[0]);
    for dev in [&phone, &tv] {
        let old = format!("\u{1f}1/{}", pa_sync::seal::FORM);
        let changed = dev
            .conn
            .execute(
                "UPDATE sources SET sync_seen = replace(sync_seen, ?1, ?2)
                 WHERE instr(sync_seen, ?1) > 0",
                [old.as_str(), "\u{1f}1"],
            )
            .unwrap();
        assert_eq!(changed, 1);
    }
    let again = phone.outgoing();
    assert_eq!(again.len(), 1);
    assert_eq!(tv.apply(&again[0]), Applied::Changed);
    // The other device has the new form now and does not answer with its own.
    assert!(tv.outgoing().is_empty());
    assert!(phone.outgoing().is_empty());
    let id = tv.manager.list().unwrap()[0].id;
    assert_eq!(tv.password_of(id).as_deref(), Some(PASSWORD));
}

#[test]
fn opt_in_rules() {
    let mut phone = device("phone");
    let dir = tempfile::tempdir().unwrap();
    let local = NewSource::new(SourceKind::Local, "Here", dir.path().to_str().unwrap())
        .with_sync(SourceSync::Settings);
    assert!(
        phone.manager.create(local).is_err(),
        "local folders never sync"
    );

    // Off: nothing goes out; switching it on later sends it.
    let s = phone
        .manager
        .create(smb(SourceSync::Off, PASSWORD))
        .unwrap();
    assert!(phone.outgoing().is_empty());
    phone
        .manager
        .update(
            s.id,
            SourceUpdate {
                sync: Some(SourceSync::Settings),
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(phone.outgoing().len(), 1);
    // Deleting a source that does not sync sends nothing.
    let other = phone
        .manager
        .create(NewSource::new(
            SourceKind::WebDav,
            "Dav",
            "https://dav.local/m",
        ))
        .unwrap();
    phone.manager.delete(other.id).unwrap();
    assert!(phone.outgoing().is_empty());
}

#[test]
fn a_hand_added_copy_is_adopted_not_duplicated() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    tv.manager
        .create(NewSource::new(
            SourceKind::Smb,
            "Mine",
            "smb://nas.local/media/Movies",
        ))
        .unwrap();
    phone
        .manager
        .create(smb(SourceSync::WithPassword, PASSWORD))
        .unwrap();
    tv.apply(&phone.outgoing()[0]);
    let all = tv.manager.list().unwrap();
    assert_eq!(all.len(), 1);
    assert_eq!(all[0].name, "NAS");
    assert_eq!(tv.password_of(all[0].id).as_deref(), Some(PASSWORD));
}

#[test]
fn leaving_the_family_resends_everything_later() {
    let mut phone = device("phone");
    phone
        .manager
        .create(smb(SourceSync::Settings, PASSWORD))
        .unwrap();
    assert_eq!(phone.outgoing().len(), 1);
    assert!(phone.outgoing().is_empty());
    sync::reset(&phone.conn).unwrap();
    assert_eq!(phone.outgoing().len(), 1);
}

/// UI-034: a source that already synced and became personal media leaves
/// the other devices; while personal it is never sent again and ops of
/// other devices do not touch it.
#[test]
fn a_source_that_becomes_personal_leaves_the_other_devices() {
    use pa_library::personal::{self, ContentType};
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::WithPassword, PASSWORD))
        .unwrap();
    let create = phone.outgoing().remove(0);
    assert_eq!(tv.apply(&create), Applied::Changed);
    let pid = phone.manager.list().unwrap()[0].id;

    // The phone makes it personal media.
    personal::set_content_type(&phone.conn, pid, ContentType::Personal).unwrap();
    let ops = phone.outgoing();
    assert_eq!(ops.len(), 1, "{ops:?}");
    assert!(
        matches!(ops[0].body, pa_sync::OpBody::SourceDelete { .. }),
        "{:?}",
        ops[0].body
    );
    // The TV loses it; the phone keeps it.
    assert_eq!(tv.apply(&ops[0]), Applied::Deleted);
    assert!(tv.manager.list().unwrap().is_empty());
    assert_eq!(phone.manager.list().unwrap().len(), 1);
    assert!(phone.outgoing().is_empty(), "sent once");

    // A rename on the phone does not go out while it is personal.
    phone
        .manager
        .update(
            pid,
            SourceUpdate {
                name: Some("Home videos".into()),
                ..Default::default()
            },
        )
        .unwrap();
    assert!(phone.outgoing().is_empty());

    // Late ops of a device that had it (an edit, then a delete) leave the
    // personal source alone.
    let mut tablet = device("tablet");
    assert_eq!(tablet.apply(&create), Applied::Changed);
    let t = tablet.manager.list().unwrap()[0].id;
    tablet.clock_ms = phone.clock_ms + 60_000;
    tablet
        .manager
        .update(
            t,
            SourceUpdate {
                name: Some("Tablet name".into()),
                ..Default::default()
            },
        )
        .unwrap();
    let edit = tablet.outgoing().remove(0);
    assert_eq!(phone.apply(&edit), Applied::Unchanged);
    tablet.manager.delete(t).unwrap();
    let delete = tablet.outgoing().remove(0);
    assert_eq!(phone.apply(&delete), Applied::Unchanged);
    assert_eq!(phone.manager.get(pid).unwrap().name, "Home videos");
    assert_eq!(phone.password_of(pid).as_deref(), Some(PASSWORD));

    // The same share from a device that never saw this source is not added
    // next to the personal one (its files would reach the main library).
    let mut laptop = device("laptop");
    laptop
        .manager
        .create(smb(SourceSync::Settings, PASSWORD))
        .unwrap();
    let foreign = laptop.outgoing().remove(0);
    assert_eq!(phone.apply(&foreign), Applied::Unchanged);
    assert_eq!(phone.manager.list().unwrap().len(), 1);

    // Movies and shows again: it goes out again, newer than the delete.
    personal::set_content_type(&phone.conn, pid, ContentType::Video).unwrap();
    let ops = phone.outgoing();
    assert_eq!(ops.len(), 1, "{ops:?}");
    assert!(matches!(ops[0].body, pa_sync::OpBody::SourceUpsert { .. }));
    assert_eq!(tv.apply(&ops[0]), Applied::Changed);
    assert_eq!(tv.manager.list().unwrap()[0].name, "Home videos");
}

// --- the own Kinolune server (SRV-029) ------------------------------------------

const TOKEN: &str = "single-use-refresh-token-srv029";
const PIN: &str = "sha256:2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae";
const NEW_PIN: &str = "sha256:fcde2b2edba56bf408601fb721fe9b5c338d10ee429ea04fae5511b68fbf8fb9";

fn account(address: &str, pin: &str, user: &str) -> pa_sources::KinoluneAccount {
    pa_sources::KinoluneAccount {
        address: address.into(),
        fingerprint: Some(pin.into()),
        user: user.into(),
        refresh_token: SecretString::new(TOKEN),
    }
}

const HOME: &str = "https://192.168.1.5:8487";

#[test]
fn the_own_server_goes_to_every_device_and_its_session_to_none() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    let id = phone
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), Some("Home"))
        .unwrap()
        .id;
    let ops = phone.outgoing();
    assert_eq!(ops.len(), 1);
    let wire = outbox::encode(&ops[0]).unwrap();
    assert!(
        !wire.contains(TOKEN) && !wire.contains("\"secret\""),
        "{wire}"
    );
    assert_eq!(tv.apply(&ops[0]), Applied::Changed);
    let s = tv.manager.list().unwrap().remove(0);
    assert_eq!(s.kind, SourceKind::Kinolune);
    assert_eq!((s.name.as_str(), s.uri.as_str()), ("Home", HOME));
    assert_eq!(s.username.as_deref(), Some("Anna"));
    assert_eq!(s.options.tls_pin.as_deref(), Some(PIN));
    assert!(!s.has_password);
    // An older app reads `enabled` as it is written: off.
    let remote = s.options.remote.unwrap();
    assert!(!remote.enabled && !remote.is_chosen() && remote.told);
    assert!(remote.effective().enabled);
    // Even with "with the password", as an older setting or a form may say.
    phone
        .manager
        .update(
            id,
            SourceUpdate {
                sync: Some(SourceSync::WithPassword),
                ..SourceUpdate::default()
            },
        )
        .unwrap();
    let ops = phone.outgoing();
    assert!(!outbox::encode(&ops[0]).unwrap().contains("\"secret\""));
    // A new session is no news for the others.
    phone
        .manager
        .update_kinolune(id, account(HOME, PIN, "Anna"), None)
        .unwrap();
    assert!(phone.outgoing().is_empty());
    // Deleted here, deleted there.
    phone.manager.delete(id).unwrap();
    let ops = phone.outgoing();
    assert_eq!(tv.apply(&ops[0]), Applied::Deleted);
    // And added again: the late deletion does not take it.
    phone
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), None)
        .unwrap();
    let ops = phone.outgoing();
    assert_eq!(ops.len(), 1);
    assert_eq!(tv.apply(&ops[0]), Applied::Changed);
    phone
        .manager
        .delete(phone.manager.list().unwrap()[0].id)
        .unwrap();
    phone
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), None)
        .unwrap();
    let ops = phone.outgoing();
    assert_eq!(ops.len(), 1, "deleted and added at once: {ops:?}");
    assert_eq!(tv.apply(&ops[0]), Applied::Changed);
    assert_eq!(tv.manager.list().unwrap().len(), 1);
}

/// A server that was set up anew, or signed in to twice, is no second entry
/// beside a dead one.
#[test]
fn a_known_server_takes_its_old_place() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    let old = phone
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), Some("Home"))
        .unwrap()
        .id;
    for op in phone.outgoing() {
        tv.apply(&op);
    }
    // The same account once more, by another address of the server.
    let again = phone
        .manager
        .create_kinolune(account("https://nas.local:8487", PIN, "anna"), None)
        .unwrap();
    assert_eq!((again.id, again.name.as_str()), (old, "Home"));
    // Another account of it is a source of its own.
    let kid = phone
        .manager
        .create_kinolune(account(HOME, PIN, "Kid"), Some("Kid"))
        .unwrap()
        .id;
    assert_ne!(kid, old);
    phone
        .manager
        .update(
            kid,
            SourceUpdate {
                enabled: Some(false),
                ..SourceUpdate::default()
            },
        )
        .unwrap();
    for op in phone.outgoing() {
        tv.apply(&op);
    }
    // Set up anew: another certificate, another owner, the same address.
    let new = phone
        .manager
        .create_kinolune(account(HOME, NEW_PIN, "Denys"), Some("New"))
        .unwrap();
    assert_eq!(new.id, kid, "the entry at this address");
    assert!(new.enabled);
    assert_eq!(new.options.tls_pin.as_deref(), Some(NEW_PIN));
    assert_eq!(new.username.as_deref(), Some("Denys"));
    assert_eq!(phone.manager.list().unwrap().len(), 2);
    for op in phone.outgoing() {
        tv.apply(&op);
    }
    let there = tv.manager.list().unwrap();
    let pins: Vec<_> = there
        .iter()
        .filter(|s| s.uri == HOME)
        .map(|s| s.options.tls_pin.as_deref())
        .collect();
    assert_eq!(pins, [Some(NEW_PIN)], "{there:?}");
}

#[test]
fn two_devices_that_added_the_server_themselves_have_it_once() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), Some("Home"))
        .unwrap();
    let own = tv
        .manager
        .create_kinolune(account("https://nas.local:8487", PIN, "anna"), Some("NAS"))
        .unwrap();
    tv.outgoing();
    for op in phone.outgoing() {
        tv.apply(&op);
    }
    let all = tv.manager.list().unwrap();
    assert_eq!(all.len(), 1);
    assert_eq!(all[0].id, own.id);
    // Another address of the same certificate: the session stays.
    assert_eq!(tv.password_of(own.id).as_deref(), Some(TOKEN));
}

#[test]
fn a_device_with_another_account_of_the_server_keeps_its_own() {
    let mut phone = device("phone");
    let mut tablet = device("tablet");
    phone
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), None)
        .unwrap();
    let kid = tablet
        .manager
        .create_kinolune(account("https://nas.local:8487", PIN, "Kid"), None)
        .unwrap();
    tablet.outgoing();
    for op in phone.outgoing() {
        assert_eq!(tablet.apply(&op), Applied::Unchanged);
    }
    let all = tablet.manager.list().unwrap();
    assert_eq!(all.len(), 1);
    assert_eq!(all[0].username.as_deref(), Some("Kid"));
    assert_eq!(tablet.password_of(kid.id).as_deref(), Some(TOKEN));
}

#[test]
fn a_new_certificate_comes_over_but_does_not_get_the_old_session() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    let id = phone
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), None)
        .unwrap()
        .id;
    let own = tv
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), None)
        .unwrap()
        .id;
    phone.outgoing();
    tv.outgoing();
    phone
        .manager
        .update_kinolune(id, account(HOME, NEW_PIN, "Anna"), None)
        .unwrap();
    for op in phone.outgoing() {
        assert_eq!(tv.apply(&op), Applied::Changed);
    }
    let all = tv.manager.list().unwrap();
    assert_eq!((all.len(), all[0].id), (1, own));
    assert_eq!(all[0].options.tls_pin.as_deref(), Some(NEW_PIN));
    assert_eq!(tv.password_of(own), None, "the token was for the old one");
    // An op cannot put another server under an id that has a session.
    let op = phone
        .replica
        .record(
            &phone.conn,
            pa_sync::OpBody::SourceUpsert {
                source: "k1000000000000000000000000000000".into(),
                config: serde_json::json!({
                    "kind": "kinolune", "name": "x", "uri": "https://evil.example:8487",
                    "username": "Anna", "options": {}, "scan_into_library": true,
                    "auto_scan": true, "enabled": true, "sync": "settings",
                })
                .to_string(),
                secret: None,
            },
            phone.clock_ms + 10_000,
        )
        .unwrap();
    let refused = sync::apply_remote(&tv.conn, None, None, &op);
    assert!(refused.is_err(), "{refused:?}");
}

/// Sources from before: with a random id and never synced. Nobody chose
/// that, so they go out now; what somebody chose about the way outside the
/// home stays.
#[test]
fn a_source_from_before_goes_out_and_keeps_its_choices() {
    let mut phone = device("phone");
    let id = phone
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), None)
        .unwrap()
        .id;
    let old = |options: &str| {
        phone
            .conn
            .execute(
                "UPDATE sources SET sync_id = lower(hex(randomblob(16))), sync_mode = 0,
                     options_json = ?2 WHERE id = ?1",
                pa_library::rusqlite::params![id, options],
            )
            .unwrap();
    };
    // Never touched.
    old(&format!(
        r#"{{"tls_pin":"{PIN}","remote":{{"enabled":false,"relay":"none"}}}}"#
    ));
    assert!(phone.manager.remote_to_tell(id).unwrap());
    let status = phone.manager.kinolune_remote(id).unwrap();
    assert!(status.options.effective().enabled);
    phone.manager.remote_told(id).unwrap();
    assert!(!phone.manager.remote_to_tell(id).unwrap());
    // Chosen: the own address, or a relay.
    old(&format!(
        r#"{{"tls_pin":"{PIN}","remote":{{"enabled":false,"relay":"none","direct":"https://d:1"}}}}"#
    ));
    assert!(!phone.manager.remote_to_tell(id).unwrap());
    let status = phone.manager.kinolune_remote(id).unwrap();
    assert!(!status.options.effective().enabled);
    old(&format!(
        r#"{{"tls_pin":"{PIN}","remote":{{"enabled":true,"relay":"builtin"}}}}"#
    ));
    let effective = phone
        .manager
        .kinolune_remote(id)
        .unwrap()
        .options
        .effective();
    assert!(effective.enabled);
    assert_eq!(effective.relay.as_str(), "builtin");

    let ops = phone.outgoing();
    assert_eq!(ops.len(), 1);
    let mut tv = device("tv");
    assert_eq!(tv.apply(&ops[0]), Applied::Changed);
    // Switched off for this source by hand, it stays off.
    phone
        .manager
        .update(
            id,
            SourceUpdate {
                sync: Some(SourceSync::Off),
                ..SourceUpdate::default()
            },
        )
        .unwrap();
    assert!(phone.outgoing().is_empty());
    assert_eq!(phone.manager.get(id).unwrap().sync, SourceSync::Off);
}

fn remote_settings(enabled: bool, auto: bool) -> pa_sources::remote::RemoteSettings {
    pa_sources::remote::RemoteSettings {
        auto,
        enabled,
        ..Default::default()
    }
}

/// Everything `from` has to say goes to `to`.
fn send(from: &mut Device, to: &mut Device) {
    for op in from.outgoing() {
        to.apply(&op);
    }
}

fn enabled(d: &Device) -> bool {
    let id = d.manager.list().unwrap()[0].id;
    let remote = d.manager.kinolune_remote(id).unwrap().options;
    remote.effective().enabled
}

/// SRV-029: "off" on the phone is not undone by a TV that has not heard of
/// it and writes something else about the server at the same time.
#[test]
fn switched_off_stays_off_whatever_another_device_writes() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    let id = phone
        .manager
        .create_kinolune(account(HOME, PIN, "Anna"), None)
        .unwrap()
        .id;
    // A source from before: nobody chose and nobody was told.
    phone
        .conn
        .execute(
            "UPDATE sources SET options_json = ?2 WHERE id = ?1",
            pa_library::rusqlite::params![id, format!(r#"{{"tls_pin":"{PIN}","remote":{{}}}}"#)],
        )
        .unwrap();
    send(&mut phone, &mut tv);
    assert!(enabled(&tv));
    let there = tv.manager.list().unwrap()[0].id;

    for late_word in ["told", "learned"] {
        let off = remote_settings(false, false);
        phone.manager.set_kinolune_remote(id, off).unwrap();
        let from_phone = phone.outgoing();
        if late_word == "told" {
            tv.manager.remote_told(there).unwrap();
        } else {
            // A visit at home, as `learn` writes it.
            let mut options = tv.manager.get(there).unwrap().options;
            let remote = options.remote.as_mut().unwrap();
            remote.server_off = true;
            remote.seen_ms = Some(i64::MAX / 2);
            tv.manager
                .update(
                    there,
                    SourceUpdate {
                        options: Some(options),
                        ..SourceUpdate::default()
                    },
                )
                .unwrap();
        }
        let from_tv = tv.outgoing();
        assert_eq!(from_tv.len(), 1);
        for op in &from_phone {
            tv.apply(op);
        }
        for op in &from_tv {
            phone.apply(op);
        }
        for _ in 0..3 {
            send(&mut phone, &mut tv);
            send(&mut tv, &mut phone);
        }
        assert!(!enabled(&phone) && !enabled(&tv), "{late_word}");
        assert!(phone.outgoing().is_empty() && tv.outgoing().is_empty());
        // What the TV said is not lost either.
        let remote = phone.manager.get(id).unwrap().options.remote.unwrap();
        assert!(remote.told);
        assert_eq!(remote.server_off, late_word == "learned");

        // "Automatic", chosen later on the other device, does count.
        tv.manager
            .set_kinolune_remote(there, remote_settings(false, true))
            .unwrap();
        send(&mut tv, &mut phone);
        assert!(enabled(&phone) && enabled(&tv));
    }
}

fn mark_kept(d: &Device) -> Option<String> {
    d.conn
        .query_row("SELECT mark FROM source_removed", [], |r| r.get(0))
        .unwrap()
}

/// SUB-043: two devices remove one source, the other one with a build that
/// tells no mark. What this device knows of the share stays, whether its own
/// removal was written down already or not.
#[test]
fn a_removal_without_a_mark_keeps_the_known_one() {
    for told_first in [true, false] {
        let mut phone = device("phone");
        let mut tv = device("tv");
        phone
            .manager
            .create(smb(SourceSync::Settings, PASSWORD))
            .unwrap();
        tv.apply(&phone.outgoing()[0]);
        for d in [&phone, &tv] {
            let id = d.manager.list().unwrap()[0].id;
            d.manager.delete(id).unwrap();
        }
        let mut older = tv.outgoing().remove(0);
        let OpBody::SourceDelete { mark, .. } = &mut older.body else {
            panic!("{older:?}");
        };
        let known = mark.take();
        assert!(known.is_some());
        if told_first {
            phone.outgoing();
        }
        phone.apply(&older);
        assert_eq!(mark_kept(&phone), known, "told first: {told_first}");
    }
}

/// A removal without a mark of a source that is here says that only its id
/// goes: the share itself may come back at once.
#[test]
fn a_removal_of_an_id_alone_leaves_no_mark() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::Settings, PASSWORD))
        .unwrap();
    tv.apply(&phone.outgoing()[0]);
    let id = tv.manager.list().unwrap()[0].id;
    tv.manager.delete(id).unwrap();
    let mut only_id = tv.outgoing().remove(0);
    if let OpBody::SourceDelete { mark, .. } = &mut only_id.body {
        *mark = None;
    }
    assert_eq!(phone.apply(&only_id), Applied::Deleted);
    assert_eq!(mark_kept(&phone), None);
}

/// BUG-793: a shared folder brings the source without its password, before
/// the same op comes with it over another way.
#[test]
fn a_password_that_comes_after_the_folder_is_taken() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::WithPassword, PASSWORD))
        .unwrap();
    let op = phone.outgoing().remove(0);
    assert_eq!(tv.apply(&for_folder(&op).unwrap()), Applied::Changed);
    let id = tv.manager.list().unwrap()[0].id;
    assert!(!tv.manager.get(id).unwrap().has_password);

    assert_eq!(tv.apply(&op), Applied::Changed);
    assert!(tv.manager.get(id).unwrap().has_password);
    assert_eq!(tv.password_of(id).as_deref(), Some(PASSWORD));
    assert!(tv.outgoing().is_empty(), "nothing goes back");
    assert_eq!(tv.apply(&op), Applied::Unchanged, "once is enough");
}

/// BUG-793: a change made here between the two still goes out.
#[test]
fn a_late_password_does_not_hide_a_change_made_here() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    phone
        .manager
        .create(smb(SourceSync::WithPassword, PASSWORD))
        .unwrap();
    let op = phone.outgoing().remove(0);
    tv.apply(&for_folder(&op).unwrap());
    let id = tv.manager.list().unwrap()[0].id;
    let name = SourceUpdate {
        name: Some("NAS (TV)".into()),
        ..Default::default()
    };
    tv.manager.update(id, name).unwrap();
    assert_eq!(tv.apply(&op), Applied::Changed);
    assert_eq!(tv.manager.get(id).unwrap().name, "NAS (TV)");
    assert_eq!(tv.password_of(id).as_deref(), Some(PASSWORD));
    assert_eq!(tv.outgoing().len(), 1, "the new name goes out");
}

/// BUG-793: only the password of the very op the source came with.
#[test]
fn a_late_password_of_another_op_or_address_is_not_taken() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    let id = phone
        .manager
        .create(smb(SourceSync::WithPassword, "outdated"))
        .unwrap()
        .id;
    let old = phone.outgoing().remove(0);
    let password = SourceUpdate {
        password: PasswordChange::Set(SecretString::new(PASSWORD)),
        ..Default::default()
    };
    phone.manager.update(id, password).unwrap();
    let op = phone.outgoing().remove(0);
    tv.apply(&for_folder(&op).unwrap());
    let id = tv.manager.list().unwrap()[0].id;

    assert_eq!(tv.apply(&old), Applied::Unchanged);
    let mut elsewhere = op.clone();
    if let OpBody::SourceUpsert { config, .. } = &mut elsewhere.body {
        *config = config.replace("nas.local", "elsewhere.example");
    }
    assert_eq!(tv.apply(&elsewhere), Applied::Unchanged);
    assert_eq!(tv.password_of(id), None);
}

/// BUG-793: a second copy of a share stays here, for removing it would take
/// the share from the other devices.
#[test]
fn a_new_source_is_shared_unless_it_is_a_copy() {
    let mut phone = device("phone");
    let mut tv = device("tv");
    let add = |d: &Device| {
        let id = d.manager.create(smb(SourceSync::Off, PASSWORD)).unwrap().id;
        d.manager.share_new(id).unwrap()
    };
    assert_eq!(add(&phone).sync, SourceSync::WithPassword);
    tv.apply(&phone.outgoing()[0]);
    let here = tv.manager.list().unwrap()[0].id;
    assert_eq!(tv.password_of(here).as_deref(), Some(PASSWORD));

    let copy = add(&phone);
    assert_eq!(copy.sync, SourceSync::Off);
    phone.manager.delete(copy.id).unwrap();
    assert!(phone.outgoing().is_empty());
}
