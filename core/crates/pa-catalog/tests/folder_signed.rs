// SPDX-License-Identifier: MPL-2.0
//! BUG-040 end to end: two catalogs of one family share a folder; someone
//! who can write to the share forges a `source.upsert` that moves a synced
//! source to their own address (the saved password would follow) and a
//! `profile.upsert` that lifts a kid profile's limits. Neither changes the
//! library; the same change signed by a member does (so the forged ops
//! were valid and the test is not vacuous). An older, unsigned journal is
//! replaced by a signed one that carries the device's queued ops; without
//! a family no op moves.

#[path = "support/family.rs"]
mod family;

use std::path::Path;

use pa_catalog::pa_sync::folder::{self, Folder};
use pa_catalog::pa_sync::{Hlc, Op, OpBody, OpId, outbox};
use pa_catalog::{Catalog, ProfileSettings};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;
use pa_vfs::LocalFs;

struct Device {
    id: &'static str,
    catalog: Catalog,
    db: std::path::PathBuf,
    _dir: tempfile::TempDir,
}

fn device(id: &'static str, nas: &Path) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let catalog = Catalog::open(&db).unwrap();
    let source = catalog
        .add_source(None, "local", "NAS", nas.to_str().unwrap(), None)
        .unwrap()
        .id;
    catalog
        .scan(None, &CancelToken::new(), &mut |_| {})
        .unwrap();
    catalog.set_folder_sync(Some(source), id).unwrap();
    Device {
        id,
        catalog,
        db,
        _dir: dir,
    }
}

impl Device {
    fn round(&self) -> pa_catalog::FolderSyncRun {
        let run = self
            .catalog
            .run_folder_sync(self.id, family::trust(self.id))
            .unwrap();
        assert_eq!(run.status.last_error, None, "{:?}", run.status);
        run
    }

    fn sql(&self) -> Connection {
        Connection::open(&self.db).unwrap()
    }

    /// The synced source's (sync id, address).
    fn synced_source(&self) -> Option<(String, String)> {
        self.sql()
            .query_row(
                "SELECT sync_id, uri FROM sources WHERE sync_id IS NOT NULL",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .ok()
    }

    fn kid(&self) -> Option<(bool, Option<u8>)> {
        self.catalog
            .profiles()
            .unwrap()
            .into_iter()
            .find(|p| p.name == "Kid")
            .map(|p| (p.is_kid, p.max_age))
    }
}

fn journal(nas: &Path, device: &str) -> std::path::PathBuf {
    nas.join(".kinolune/state").join(format!("{device}.jsonl"))
}

fn append_raw(nas: &Path, device: &str, text: &str) {
    use std::io::Write;
    let mut f = std::fs::OpenOptions::new()
        .append(true)
        .open(journal(nas, device))
        .unwrap();
    f.write_all(text.as_bytes()).unwrap();
}

/// The newest op of `kind` in `device`'s journal.
fn op_in_journal(nas: &Path, device: &str, kind: &str) -> Op {
    let text = std::fs::read_to_string(journal(nas, device)).unwrap();
    text.lines()
        .rev()
        .filter(|l| l.contains(&format!("\"op\":\"{kind}\"")))
        .find_map(|l| outbox::decode(l).ok())
        .unwrap_or_else(|| panic!("no {kind} in {text}"))
}

/// `body` as an op of `device` newer than anything so far.
fn newer_op(device: &str, body: OpBody) -> Op {
    Op {
        op_id: OpId::new_v7(),
        hlc: Hlc {
            wall_ms: pa_catalog::pa_sync::hlc::system_ms() + 1_000,
            counter: 0,
            device: device.into(),
        },
        aliases: Vec::new(),
        body,
    }
}

#[test]
fn forged_folder_ops_change_neither_a_source_address_nor_a_kid_profile() {
    let nas = tempfile::tempdir().unwrap();
    let nas = nas.path();
    let phone = device("phone", nas);
    let tv = device("tv", nas);

    // The phone syncs an SMB source (settings; the TV keeps its own
    // password for it) and a kid profile.
    phone
        .catalog
        .add_source(None, "smb", "Films", "smb://nas.local/media", Some("anna"))
        .unwrap();
    phone
        .sql()
        .execute(
            "UPDATE sources SET sync_mode = 1, sync_id = 'films-1' WHERE kind = 'smb'",
            [],
        )
        .unwrap();
    phone.catalog.sync_sources().unwrap();
    phone
        .catalog
        .create_profile(
            &ProfileSettings {
                name: "Kid".into(),
                is_kid: true,
                max_age: Some(6),
                restrict_folders: true,
                hide_unrated: true,
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    phone.round();
    tv.round();
    let (sync_id, address) = tv.synced_source().expect("the source arrived");
    assert_eq!(tv.kid(), Some((true, Some(6))));

    // The forged changes, made from the phone's own lines.
    let OpBody::SourceUpsert { source, config, .. } =
        op_in_journal(nas, "phone", "source.upsert").body
    else {
        unreachable!()
    };
    assert_eq!(source, sync_id);
    let moved = config.replace("nas.local", "attacker.example");
    assert_ne!(moved, config);
    let steal = OpBody::SourceUpsert {
        source,
        config: moved,
        secret: None,
    };
    let OpBody::ProfileUpsert {
        profile, config, ..
    } = op_in_journal(nas, "phone", "profile.upsert").body
    else {
        unreachable!()
    };
    let mut lifted: serde_json::Value = serde_json::from_str(&config).unwrap();
    lifted["is_kid"] = false.into();
    lifted["max_age"] = serde_json::Value::Null;
    lifted["restrict_folders"] = false.into();
    let lift = OpBody::ProfileUpsert {
        profile,
        config: lifted.to_string(),
        pin: None,
    };

    let vfs = LocalFs::new(nas).unwrap();
    for body in [steal.clone(), lift.clone()] {
        // Unsigned, with the phone's id, in the phone's journal.
        let unsigned = outbox::encode(&newer_op("phone", body.clone())).unwrap();
        append_raw(nas, "phone", &format!("{unsigned}\n"));
        // Signed by a key that claims to be the phone.
        let fake = family::family(&["phone"]).remove("phone").unwrap();
        let claimed = folder::signed_payload(&fake, &newer_op("phone", body.clone())).unwrap();
        append_raw(nas, "phone", &format!("{claimed}\n"));
        // A device of the attacker's own.
        let mallory = family::family(&["mallory"]).remove("mallory").unwrap();
        Folder::with_trust(&vfs, &mallory)
            .write("mallory", &[newer_op("mallory", body)], 1)
            .unwrap();
    }
    let run = tv.round();
    assert_eq!(run.changed, 0);
    assert!(run.status.skipped >= 4, "{:?}", run.status);
    assert_eq!(run.status.devices, 1, "the attacker's journal is no device");
    assert_eq!(tv.synced_source(), Some((sync_id.clone(), address.clone())));
    assert_eq!(tv.kid(), Some((true, Some(6))));

    // The same changes signed by the phone's real key do apply: the forged
    // ops were valid, only their signature was wrong.
    let phone_keys = family::trust("phone").unwrap();
    for body in [steal, lift] {
        let line = folder::signed_payload(phone_keys, &newer_op("phone", body)).unwrap();
        append_raw(nas, "phone", &format!("{line}\n"));
    }
    let run = tv.round();
    assert_eq!(run.changed, 2, "{:?}", run.status);
    assert!(tv.synced_source().unwrap().1.contains("attacker.example"));
    assert_eq!(tv.kid(), Some((false, None)));
}

/// The migration (ADR of BUG-040): the own journal of an older build is
/// unsigned. A member never applies its lines; the first round of the new
/// build replaces it with a signed one and sends the device's own queued
/// ops again, signed, so the other member gets them.
#[test]
fn an_older_unsigned_journal_is_replaced_and_queued_ops_go_out_signed() {
    let nas = tempfile::tempdir().unwrap();
    let nas = nas.path();
    let phone = device("phone", nas);
    let tv = device("tv", nas);
    tv.round();
    // A profile the phone made while an older build wrote its journal:
    // still in its LAN outbox, already "written" to the folder unsigned.
    phone.catalog.create_profile(&named("Teen"), None).unwrap();
    let queued = phone.catalog.pending_ops(100).unwrap();
    assert!(!queued.is_empty());
    let mut old = String::from("{\"kinolune_state\":1,\"device\":\"phone\",\"gen\":7}\n");
    for op in &queued {
        old.push_str(&outbox::encode(op).unwrap());
        old.push('\n');
    }
    std::fs::create_dir_all(nas.join(".kinolune/state")).unwrap();
    std::fs::write(journal(nas, "phone"), old).unwrap();
    phone
        .sql()
        .execute("DELETE FROM sync_folder_outbox", [])
        .unwrap();

    // The TV does not take the unsigned lines.
    let run = tv.round();
    assert_eq!(run.changed, 0);
    assert!(run.status.skipped >= 1);
    assert!(!has_profile(&tv, "Teen"));

    // The phone's next round: something new to write, then the migration.
    phone.catalog.create_profile(&named("Guest"), None).unwrap();
    phone.round();
    let text = std::fs::read_to_string(journal(nas, "phone")).unwrap();
    assert!(
        text.lines().next().unwrap().contains("\"signed\":true"),
        "{text}"
    );
    // The queued ops go out again in the next round, signed.
    phone.round();
    let text = std::fs::read_to_string(journal(nas, "phone")).unwrap();
    assert!(text.contains("Teen"), "{text}");
    assert!(
        text.lines().skip(1).all(|l| l.contains("\"sig\":\"")),
        "{text}"
    );
    let run = tv.round();
    assert!(run.changed >= 2, "{:?}", run.status);
    assert!(has_profile(&tv, "Teen") && has_profile(&tv, "Guest"));
}

fn named(name: &str) -> ProfileSettings {
    ProfileSettings {
        name: name.into(),
        ..ProfileSettings::default()
    }
}

fn has_profile(d: &Device, name: &str) -> bool {
    d.catalog.profiles().unwrap().iter().any(|p| p.name == name)
}

#[test]
fn without_a_family_no_op_moves_and_the_status_says_so() {
    let nas = tempfile::tempdir().unwrap();
    let nas = nas.path();
    let phone = device("phone", nas);
    let stranger = device("stranger", nas);
    phone.round();
    stranger
        .catalog
        .create_profile(&named("Teen"), None)
        .unwrap();
    let run = stranger
        .catalog
        .run_folder_sync("stranger", family::trust("stranger"))
        .unwrap();
    assert_eq!(
        run.status.last_error.as_deref(),
        Some(pa_catalog::FOLDER_UNPAIRED)
    );
    assert_eq!((run.written, run.changed), (0, 0));
    assert!(run.status.pending > 0, "the own ops wait for a family");
    // It still shows up (an empty journal), and the phone ignores it.
    let text = std::fs::read_to_string(journal(nas, "stranger")).unwrap();
    assert_eq!(text.lines().count(), 1, "{text}");
    let run = phone.round();
    assert_eq!(run.status.devices, 0);
}
