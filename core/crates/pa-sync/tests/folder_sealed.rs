// SPDX-License-Identifier: MPL-2.0
//! SUB-012: on the cloud every op line of a journal is sealed with the
//! family key. Members read each other; the storage holds no plain op, a
//! line moved to another journal or sealed by another family does not
//! open, and plain lines are not read where sealing is on.

#[path = "support/family.rs"]
mod family;

use pa_library::rusqlite::Connection;
use pa_model::MediaKey;
use pa_sync::folder::{Cursors, Folder, FolderTrust as _};
use pa_sync::seal::SealKey;
use pa_sync::{Op, OpBody, Replica};
use pa_vfs::LocalFs;

const NOW: u64 = 1_763_000_000_000;

fn outbox_db() -> Connection {
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch(include_str!(
        "../../pa-library/migrations/202611141200_SYNC-001_sync_outbox.sql"
    ))
    .unwrap();
    conn
}

fn watched(i: u32) -> OpBody {
    OpBody::Watched {
        profile: "default".into(),
        key: format!("tmdb:movie:{}", 700 + i)
            .parse::<MediaKey>()
            .unwrap(),
    }
}

fn read_all(vfs: &LocalFs, keys: &family::Keys, id: &str, seal: Option<&SealKey>) -> Vec<Op> {
    let mut got = Vec::new();
    let f = Folder::with_trust(vfs, keys);
    let f = match seal {
        Some(k) => f.with_seal(k),
        None => f,
    };
    f.read(id, &mut Cursors::new(), NOW, &mut |op| {
        got.push(op.clone());
        Ok(true)
    })
    .unwrap();
    got
}

#[test]
fn members_read_sealed_journals_and_the_storage_sees_no_plain_op() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let keys = family::family(&["phone", "tv"]);
    let key = SealKey::new("fam1", 1, &[9; 32]);
    let phone = keys["phone"].clone();
    let id = phone.device_id().to_owned();
    let mut replica = Replica::new(&id).unwrap();
    let ops: Vec<Op> = (0..3)
        .map(|i| {
            replica
                .record(&outbox_db(), watched(i), i64::try_from(NOW).unwrap())
                .unwrap()
        })
        .collect();
    Folder::with_trust(&vfs, &phone)
        .with_seal(&key)
        .write(&id, &ops, NOW)
        .unwrap();
    let raw =
        std::fs::read_to_string(dir.path().join(format!(".kinolune/state/{id}.jsonl"))).unwrap();
    assert!(
        !raw.contains("tmdb:movie"),
        "plain op in the cloud journal: {raw}"
    );
    assert!(
        raw.lines()
            .skip(1)
            .all(|l| l.starts_with("{\"sealed\":\"sb1.")),
        "{raw}"
    );

    let tv = keys["tv"].clone();
    let tv_id = tv.device_id().to_owned();
    let got = read_all(&vfs, &tv, &tv_id, Some(&key));
    assert_eq!(got.len(), 3);
    assert_eq!(got[0].body, watched(0));
    // Without the key, or with another family's: nothing opens.
    assert!(read_all(&vfs, &tv, &tv_id, None).is_empty());
    let other = SealKey::new("fam2", 1, &[9; 32]);
    assert!(read_all(&vfs, &tv, &tv_id, Some(&other)).is_empty());

    // A line moved into another device's journal does not open there.
    let line = raw.lines().nth(1).unwrap().to_owned();
    let header = raw.lines().next().unwrap().replace(&id, &tv_id);
    std::fs::write(
        dir.path().join(format!(".kinolune/state/{tv_id}.jsonl")),
        format!("{header}\n{line}\n"),
    )
    .unwrap();
    let phone_reads = read_all(&vfs, &phone, &id, Some(&key));
    assert!(phone_reads.is_empty(), "{phone_reads:?}");
}
