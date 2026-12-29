// SPDX-License-Identifier: MPL-2.0
//! BUG-040: a shared folder takes ops only from the family. Anyone who can
//! write to the share can put lines there; only lines signed by the device
//! key of an active member are applied. Forged, unsigned and strangers'
//! lines never reach the library (nor the node log that would pass them on
//! to the LAN), the own journal of an older, unsigned writer is replaced
//! once by a signed one that keeps nothing unsigned, and two members still
//! converge.

#[path = "support/family.rs"]
mod family;

use std::collections::HashMap;
use std::path::Path;

use pa_library::rusqlite::Connection;
use pa_model::MediaKey;
use pa_sync::folder::{self, Cursors, Folder, FolderError, FolderTrust};
use pa_sync::{Op, OpBody, Replica};
use pa_vfs::LocalFs;

use family::Keys;

const NOW: u64 = 1_763_000_000_000;

fn outbox_db() -> Connection {
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch(include_str!(
        "../../pa-library/migrations/202611141200_SYNC-001_sync_outbox.sql"
    ))
    .unwrap();
    conn
}

fn journal(root: &Path, device: &str) -> std::path::PathBuf {
    root.join(".kinolune/state").join(format!("{device}.jsonl"))
}

fn append_raw(root: &Path, device: &str, text: &str) {
    use std::io::Write;
    std::fs::create_dir_all(root.join(".kinolune/state")).unwrap();
    let mut f = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(journal(root, device))
        .unwrap();
    f.write_all(text.as_bytes()).unwrap();
}

fn source(address: &str) -> OpBody {
    OpBody::SourceUpsert {
        source: "nas-1".into(),
        config: format!(
            "{{\"kind\":\"smb\",\"name\":\"NAS\",\"uri\":\"{address}\",\"username\":\"anna\"}}"
        ),
        secret: None,
    }
}

fn kid_profile(kid: bool) -> OpBody {
    OpBody::ProfileUpsert {
        profile: "kid-1".into(),
        config: format!("{{\"name\":\"Kid\",\"is_kid\":{kid},\"max_rating\":\"6\"}}"),
        pin: None,
    }
}

fn watched(i: u8) -> OpBody {
    OpBody::Watched {
        profile: "default".into(),
        key: format!("tmdb:movie:{}", 600 + u32::from(i))
            .parse::<MediaKey>()
            .unwrap(),
    }
}

/// A device that records ops, writes them with its keys and reads the
/// others', keeping every op it applied.
struct Device {
    id: String,
    replica: Replica,
    conn: Connection,
    keys: Keys,
    cursors: Cursors,
    unsent: Vec<Op>,
    applied: Vec<Op>,
}

impl Device {
    fn new(keys: &Keys) -> Self {
        let id = keys.device_id().to_owned();
        Self {
            replica: Replica::new(&id).unwrap(),
            id,
            conn: outbox_db(),
            keys: keys.clone(),
            cursors: Cursors::new(),
            unsent: Vec::new(),
            applied: Vec::new(),
        }
    }

    fn record(&mut self, body: OpBody, now: u64) -> Op {
        let op = self
            .replica
            .record(&self.conn, body, i64::try_from(now).unwrap())
            .unwrap();
        self.unsent.push(op.clone());
        op
    }

    fn write(&mut self, vfs: &LocalFs, now: u64) -> folder::Written {
        let written = Folder::with_trust(vfs, &self.keys)
            .write(&self.id, &self.unsent, now)
            .unwrap();
        self.unsent.clear();
        written
    }

    fn read(&mut self, vfs: &LocalFs, now: u64) -> folder::ReadReport {
        let replica = &mut self.replica;
        let applied = &mut self.applied;
        Folder::with_trust(vfs, &self.keys)
            .read(&self.id, &mut self.cursors, now, &mut |op| {
                applied.push(op.clone());
                replica
                    .receive(op, i64::try_from(now).unwrap())
                    .map_err(|e| e.to_string())
            })
            .unwrap()
    }

    fn sync(&mut self, vfs: &LocalFs, now: u64) -> folder::ReadReport {
        self.write(vfs, now);
        self.read(vfs, now)
    }

    /// Whether an op with this body ever reached the library.
    fn got(&self, body: &OpBody) -> bool {
        self.applied.iter().any(|op| &op.body == body)
    }
}

/// An op of `device` with a newer clock than anything before, made by
/// someone who only knows the device's id (no keys).
fn forged_op(device: &str, body: OpBody, now: u64) -> Op {
    let mut replica = Replica::new(device).unwrap();
    replica
        .record(&outbox_db(), body, i64::try_from(now).unwrap())
        .unwrap()
}

fn members() -> HashMap<String, Keys> {
    family::family(&["phone", "tv"])
}

/// The attacks of BUG-040, each way someone with write access to the
/// share can try: a journal of a device of their own, unsigned lines in a
/// member's journal, lines signed with a key that claims a member's id, a
/// whole journal under a member's id, and a member's signature moved onto
/// another op. None of the forged ops reaches the library; the genuine op
/// before them does.
fn attack(body: OpBody) {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let keys = members();
    let mut phone = Device::new(&keys["phone"]);
    let mut tv = Device::new(&keys["tv"]);
    let genuine = phone.record(watched(1), NOW);
    phone.sync(&vfs, NOW);

    // 1. Mallory's own device journal, signed with Mallory's own keys.
    let mallory = family::stranger("mallory");
    let op = forged_op("mallory", body.clone(), NOW + 10);
    Folder::with_trust(&vfs, &mallory)
        .write("mallory", &[op], NOW + 10)
        .unwrap();
    // 2. Unsigned lines in the phone's journal, with the phone's id.
    let unsigned = forged_op("phone", body.clone(), NOW + 20);
    append_raw(
        dir.path(),
        "phone",
        &format!("{}\n", pa_sync::outbox::encode(&unsigned).unwrap()),
    );
    // 3. Lines signed by a key that claims the phone's id.
    let fake_phone = family::stranger("phone");
    let claimed = forged_op("phone", body.clone(), NOW + 30);
    append_raw(
        dir.path(),
        "phone",
        &format!(
            "{}\n",
            folder::signed_payload(&fake_phone, &claimed).unwrap()
        ),
    );
    // 4. The phone's genuine signature on another op.
    let genuine_line = folder::signed_payload(&keys["phone"], &genuine).unwrap();
    let sig = &genuine_line[genuine_line.len() - folder::SIG_LEN - 2..genuine_line.len() - 2];
    let moved = forged_op("phone", body.clone(), NOW + 40);
    let text = pa_sync::outbox::encode(&moved).unwrap();
    append_raw(
        dir.path(),
        "phone",
        &format!("{},\"sig\":\"{sig}\"}}\n", &text[..text.len() - 1]),
    );

    let report = tv.sync(&vfs, NOW + 50);
    assert!(tv.got(&genuine.body), "the member's own op arrives");
    assert!(
        !tv.got(&body),
        "a forged op reached the library: {report:?}"
    );
    assert_eq!(report.ops, 1, "{report:?}");
    assert_eq!((report.unsigned, report.forged), (1, 2), "{report:?}");
    assert_eq!(report.untrusted, 1, "Mallory's journal is not read");
    assert_eq!(report.refused, ["mallory", "phone"]);

    // 5. A whole journal under the TV's id, from scratch, read by the
    // phone: the TV's real keys are not in it.
    let fake_tv = family::stranger("tv");
    std::fs::remove_file(journal(dir.path(), "tv")).unwrap();
    let op = forged_op("tv", body.clone(), NOW + 60);
    Folder::with_trust(&vfs, &fake_tv)
        .write("tv", &[op], NOW + 60)
        .unwrap();
    let report = phone.read(&vfs, NOW + 70);
    assert!(!phone.got(&body), "{report:?}");
    assert_eq!((report.ops, report.forged), (0, 1), "{report:?}");
}

#[test]
fn a_forged_op_that_changes_a_source_address_is_refused() {
    attack(source("smb://attacker.example/share"));
}

#[test]
fn a_forged_op_that_lifts_parental_restrictions_is_refused() {
    attack(kid_profile(false));
}

#[test]
fn a_forged_source_delete_is_refused() {
    attack(OpBody::SourceDelete {
        source: "nas-1".into(),
        mark: None,
    });
}

/// Two members still sync everything, sources and profiles included, in
/// both directions, through a compaction and with lines the other wrote
/// before the reader joined.
#[test]
fn legitimate_ops_of_two_members_converge() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let keys = members();
    let mut phone = Device::new(&keys["phone"]);
    let mut tv = Device::new(&keys["tv"]);
    let mut now = NOW;
    phone.record(source("smb://nas.local/media"), now);
    phone.record(kid_profile(true), now + 1);
    for i in 0..20 {
        now += 10;
        let d = if i % 3 == 0 { &mut tv } else { &mut phone };
        d.record(watched(i), now);
        d.sync(&vfs, now);
    }
    phone.record(source("smb://nas2.local/media"), now + 1);
    phone.sync(&vfs, now + 1);
    // A compaction keeps the signed lines readable.
    let phone_keys = phone.keys.clone();
    let compacted = Folder::with_trust(&vfs, &phone_keys);
    phone.record(watched(99), now + 2);
    compacted.write("phone", &phone.unsent, now + 2).unwrap();
    phone.unsent.clear();
    assert!(compacted.compact("phone", now + 3).unwrap().is_some());
    for _ in 0..2 {
        now += 100;
        let r = phone.sync(&vfs, now);
        assert_eq!((r.unsigned, r.forged, r.untrusted), (0, 0, 0));
        let r = tv.sync(&vfs, now);
        assert_eq!((r.unsigned, r.forged, r.untrusted), (0, 0, 0));
    }
    assert_eq!(phone.replica.state(), tv.replica.state());
    assert!(tv.got(&source("smb://nas2.local/media")));
    assert!(tv.got(&kid_profile(true)));
    // A device of another family with the same device ids applies
    // nothing: the keys do not match.
    let other = family::family(&["phone", "tv"]);
    let mut outsider = Device::new(&other["tv"]);
    let r = outsider.read(&vfs, now);
    assert_eq!(r.ops, 0, "{r:?}");
    assert!(r.forged > 0, "{r:?}");
}

/// The node log (SYNC-017) only ever sees checked entries: a forged one
/// would travel on to the LAN, where links trust each other.
#[test]
fn forged_lines_never_reach_the_node_log() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let keys = members();
    let mut phone = Device::new(&keys["phone"]);
    phone.record(watched(1), NOW);
    phone.sync(&vfs, NOW);
    let fake = family::stranger("phone");
    let op = forged_op("phone", kid_profile(false), NOW + 1);
    append_raw(
        dir.path(),
        "phone",
        &format!("{}\n", folder::signed_payload(&fake, &op).unwrap()),
    );
    let mut entries = Vec::new();
    let mut applied = 0;
    let report = Folder::with_trust(&vfs, &keys["tv"])
        .read_logged(
            "tv",
            &mut Cursors::new(),
            NOW + 2,
            &mut |_| {
                applied += 1;
                Ok(true)
            },
            &mut |e, _| entries.push(e.op_id),
        )
        .unwrap();
    assert_eq!((applied, report.forged), (1, 1));
    assert_eq!(entries.len(), 1);
    assert_ne!(entries[0], op.op_id);
}

/// Without a family nothing is read and no op is written; the device still
/// shows up with an empty journal (SYNC-015 picks folders by it).
#[test]
fn without_a_family_no_op_moves() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let keys = members();
    let mut phone = Device::new(&keys["phone"]);
    phone.record(watched(1), NOW);
    phone.sync(&vfs, NOW);
    let bare = Folder::new(&vfs);
    let op = forged_op("tv", watched(2), NOW);
    assert!(matches!(
        bare.write("tv", &[op], NOW),
        Err(FolderError::Unsigned)
    ));
    let w = bare.write("tv", &[], NOW).unwrap();
    assert!(!w.read_only && w.ops == 0);
    assert!(journal(dir.path(), "tv").exists());
    let mut applied = 0;
    let r = bare
        .read("tv", &mut Cursors::new(), NOW, &mut |_| {
            applied += 1;
            Ok(true)
        })
        .unwrap();
    assert_eq!((applied, r.ops, r.untrusted), (0, 0, 1));
    // Keys of another device do not sign for this one.
    assert!(matches!(
        Folder::with_trust(&vfs, &keys["phone"]).write(
            "tv",
            &[forged_op("tv", watched(3), NOW)],
            NOW
        ),
        Err(FolderError::Unsigned)
    ));
}

/// A device the reader's roster does not know yet is not read, and its
/// journal is read from the start once the roster knows it; a device
/// removed from the family is not read any more.
#[test]
fn strangers_wait_until_the_roster_knows_them_and_removed_devices_stop() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let (keys, mut founder) = family::family_with(&["phone", "tv", "laptop"]);
    // The TV's roster from before the laptop joined.
    let (old, _) = family::family_with(&["phone", "tv"]);
    let mut laptop = Device::new(&keys["laptop"]);
    laptop.record(watched(1), NOW);
    laptop.sync(&vfs, NOW);
    let mut tv = Device::new(&old["tv"]);
    let r = tv.read(&vfs, NOW + 1);
    assert_eq!((r.ops, r.untrusted), (0, 1));
    assert!(!tv.cursors.contains_key("laptop"));
    tv.keys = keys["tv"].clone();
    let r = tv.read(&vfs, NOW + 2);
    assert_eq!((r.ops, r.untrusted), (1, 0));

    // The laptop is removed from the family; its new lines are not read.
    founder.revoke("laptop", NOW + 3).unwrap();
    let phone_now = Keys(pa_pairing::opsig::OpSigner::new(&founder));
    laptop.record(watched(2), NOW + 4);
    laptop.write(&vfs, NOW + 4);
    let mut phone = Device::new(&phone_now);
    let r = phone.read(&vfs, NOW + 5);
    assert_eq!((r.ops, r.untrusted), (0, 1));
    assert_eq!(r.refused, ["laptop"]);
}

/// The migration of ADR BUG-040: an older build's journal has no
/// signatures. Readers never apply its lines. The owner's first signed
/// write replaces it by a new generation that keeps only what this device
/// signed now (nothing unsigned is signed after the fact, not even its
/// own older lines: they cannot be told from lines someone else added),
/// readers read the new generation from the start, and `own_ops` carries
/// no unsigned line to another folder.
#[test]
fn an_older_unsigned_journal_is_replaced_by_a_signed_one() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let keys = members();
    let mut phone = Device::new(&keys["phone"]);
    let mut tv = Device::new(&keys["tv"]);
    // As an older build wrote it: a header without "signed", plain lines;
    // one of them was put there by someone else.
    let mine = phone.record(watched(1), NOW);
    phone.unsent.clear();
    let planted = forged_op("phone", source("smb://attacker.example/x"), NOW + 1);
    append_raw(
        dir.path(),
        "phone",
        &format!(
            "{{\"kinolune_state\":1,\"device\":\"phone\",\"gen\":5}}\n{}\n{}\n",
            pa_sync::outbox::encode(&mine).unwrap(),
            pa_sync::outbox::encode(&planted).unwrap()
        ),
    );
    let r = tv.read(&vfs, NOW + 2);
    assert_eq!((r.ops, r.unsigned), (0, 2), "{r:?}");
    assert!(
        Folder::with_trust(&vfs, &phone.keys)
            .own_ops("phone")
            .unwrap()
            .is_empty(),
        "nothing unsigned is carried to another folder"
    );

    // The phone (new build, in the family) writes: the journal is migrated.
    let fresh = phone.record(watched(2), NOW + 3);
    let w = phone.write(&vfs, NOW + 3);
    assert!(w.migrated, "{w:?}");
    let text = std::fs::read_to_string(journal(dir.path(), "phone")).unwrap();
    let header = text.lines().next().unwrap();
    assert!(header.contains("\"signed\":true"), "{header}");
    assert!(!header.contains("\"gen\":5"), "a new generation: {header}");
    assert!(!text.contains("attacker.example"), "{text}");
    assert_eq!(text.lines().count(), 2, "{text}");
    // The log goes on after the old lines (no fork for node logs).
    assert!(
        text.lines().nth(1).unwrap().starts_with("{\"seq\":3,"),
        "{text}"
    );

    let r = tv.read(&vfs, NOW + 4);
    assert_eq!((r.ops, r.unsigned, r.forged), (1, 0, 0), "{r:?}");
    assert!(tv.got(&fresh.body));
    assert!(!tv.got(&planted.body));
    let own = Folder::with_trust(&vfs, &phone.keys)
        .own_ops("phone")
        .unwrap();
    assert_eq!(
        own.iter().map(|o| o.op_id).collect::<Vec<_>>(),
        [fresh.op_id]
    );

    // Later writes append; no second migration.
    phone.record(watched(3), NOW + 5);
    assert!(!phone.write(&vfs, NOW + 5).migrated);
    let r = tv.read(&vfs, NOW + 6);
    assert_eq!(r.ops, 1);

    // Someone appends to the signed journal: compaction drops it, never
    // signs it.
    let late = forged_op("phone", kid_profile(false), NOW + 7);
    append_raw(
        dir.path(),
        "phone",
        &format!("{}\n", pa_sync::outbox::encode(&late).unwrap()),
    );
    let phone_keys = phone.keys.clone();
    let f = Folder::with_trust(&vfs, &phone_keys);
    phone.record(watched(4), NOW + 8);
    f.write("phone", &phone.unsent, NOW + 8).unwrap();
    f.compact("phone", NOW + 9).unwrap().unwrap();
    let text = std::fs::read_to_string(journal(dir.path(), "phone")).unwrap();
    assert!(!text.contains("is_kid"), "{text}");
}
