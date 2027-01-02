// SPDX-License-Identifier: MPL-2.0
//! SUB-012: on the cloud every op line of a journal is sealed with the
//! family key. Members read each other; the storage holds no plain op, a
//! line moved to another journal or sealed by another family does not
//! open, and plain lines are not read where sealing is on.

#[path = "support/family.rs"]
mod family;

use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};

use pa_library::rusqlite::Connection;
use pa_model::MediaKey;
use pa_sync::backend::{FolderBackend, SyncBackend as _, codes};
use pa_sync::folder::{Cursors, Folder, FolderTrust as _};
use pa_sync::seal::SealKey;
use pa_sync::{Op, OpBody, Replica};
use pa_vfs::{
    ByteSource, DirEntry, ErrorKind, LocalFs, Metadata, Vfs, VfsError, VfsPath, VfsWrite,
};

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

/// An op longer than a sealed password may be (a playlist) goes to the
/// cloud like any other; before, sealing it failed and with it every round
/// from then on.
#[test]
fn a_long_op_is_sealed_and_an_impossible_one_does_not_stop_the_rest() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let keys = family::family(&["phone", "tv"]);
    let key = SealKey::new("fam1", 1, &[9; 32]);
    let phone = keys["phone"].clone();
    let id = phone.device_id().to_owned();
    let mut replica = Replica::new(&id).unwrap();
    let playlist = |name: &str, n: u32| OpBody::PlaylistItems {
        profile: "default".into(),
        playlist: name.into(),
        items: (0..n)
            .map(|i| format!("tmdb:movie:{}", 1000 + i).parse().unwrap())
            .collect(),
        also: Vec::new(),
    };
    let bodies = [
        playlist("long", 1_000),
        playlist("absurd", 20_000),
        watched(1),
    ];
    let ops: Vec<Op> = bodies
        .iter()
        .map(|b| {
            replica
                .record(&outbox_db(), b.clone(), i64::try_from(NOW).unwrap())
                .unwrap()
        })
        .collect();
    let written = Folder::with_trust(&vfs, &phone)
        .with_seal(&key)
        .write(&id, &ops, NOW)
        .unwrap();
    assert_eq!(written.ops, 2);
    let tv = keys["tv"].clone();
    let got = read_all(&vfs, &tv, tv.device_id(), Some(&key));
    let got: Vec<_> = got.into_iter().map(|op| op.body).collect();
    assert_eq!(got, [bodies[0].clone(), bodies[2].clone()]);
}

/// SUB-032, SUB-051: the PIN of a profile and the password of a source go to
/// the cloud, sealed a second time inside their lines, and never into a
/// shared folder.
#[test]
fn a_pin_and_a_password_go_only_where_the_line_is_sealed() {
    use pa_sync::OpBody;
    use pa_sync::folder::{for_folder, for_sealed};
    use pa_sync::seal::seal;
    let key = SealKey::new("fam1", 1, &[9; 32]);
    let secret = |context: &str| Some(seal(&key, context, b"argon2id$made-up").unwrap());
    let mut replica = Replica::new("phone").unwrap();
    let mut op = |body| {
        let now = i64::try_from(NOW).unwrap();
        replica.record(&outbox_db(), body, now).unwrap()
    };
    let profile = op(OpBody::ProfileUpsert {
        profile: "kid".into(),
        config: r#"{"name":"Kid"}"#.into(),
        pin: secret("profile-pin:kid"),
    });
    assert_eq!(for_sealed(&profile).as_ref(), Some(&profile));
    let plain = for_folder(&profile).unwrap();
    assert!(matches!(
        plain.body,
        OpBody::ProfileUpsert { pin: None, .. }
    ));
    let source = op(OpBody::SourceUpsert {
        source: "nas".into(),
        config: "{}".into(),
        secret: secret("source:nas"),
    });
    assert_eq!(for_sealed(&source).as_ref(), Some(&source));
    let plain = for_folder(&source).unwrap();
    assert!(matches!(
        plain.body,
        OpBody::SourceUpsert { secret: None, .. }
    ));
}

/// A cloud that takes no file over `most` bytes.
#[derive(Debug)]
struct Capped {
    fs: LocalFs,
    most: AtomicU64,
    /// Compactions that got as far as their first write.
    rewrites: AtomicUsize,
}

impl Vfs for Capped {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.fs.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        self.fs.stat(path)
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        self.fs.open(path)
    }
    fn as_write(&self) -> Option<&dyn VfsWrite> {
        Some(self)
    }
}

impl VfsWrite for Capped {
    fn create_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.fs.create_dir(path)
    }
    fn write_file(
        &self,
        path: &VfsPath,
        offset: u64,
        data: &mut dyn std::io::Read,
        len: u64,
    ) -> pa_vfs::Result<u64> {
        if path.to_string().ends_with(".part") {
            self.rewrites.fetch_add(1, Ordering::SeqCst);
        }
        if offset + len > self.most.load(Ordering::SeqCst) {
            return Err(VfsError::new(ErrorKind::StorageFull, "too large"));
        }
        self.fs.write_file(path, offset, data, len)
    }
    fn rename(&self, from: &VfsPath, to: &VfsPath) -> pa_vfs::Result<()> {
        self.fs.rename(from, to)
    }
    fn remove_file(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.fs.remove_file(path)
    }
    fn remove_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.fs.remove_dir(path)
    }
}

/// BUG-725: a journal at the limit of the cloud was never compacted, as that
/// came only after a write that worked. One that has nothing to give up is
/// not rewritten every round.
#[test]
fn a_journal_at_the_limit_is_compacted_and_written_again() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = Capped {
        fs: LocalFs::new(dir.path()).unwrap(),
        most: AtomicU64::new(u64::MAX),
        rewrites: AtomicUsize::new(0),
    };
    let keys = family::family(&["phone", "tv"]);
    let key = SealKey::new("fam1", 1, &[9; 32]);
    let phone = keys["phone"].clone();
    let id = phone.device_id().to_owned();
    let mut replica = Replica::new(&id).unwrap();
    let db = outbox_db();
    // The same mark over and over: one line of them counts.
    let mut op = |i: u32| {
        let at = i64::try_from(NOW).unwrap() + i64::from(i);
        replica.record(&db, watched(i % 2), at).unwrap()
    };
    let many: Vec<Op> = (0..40).map(&mut op).collect();
    let last = op(41);
    let backend = |snapshot: u64| {
        let folder = Folder::with_trust(&vfs, &phone).with_seal(&key);
        FolderBackend::new(folder, snapshot)
    };
    backend(0).send(&id, &many, NOW).unwrap();
    let path = dir.path().join(format!(".kinolune/state/{id}.jsonl"));
    let size = std::fs::metadata(&path).unwrap().len();
    vfs.most.store(size, Ordering::SeqCst);

    // Compacted to this size already: nothing to gain.
    let before = std::fs::read(&path).unwrap();
    let mut idle = backend(size);
    let e = idle.send(&id, std::slice::from_ref(&last), NOW + 100);
    assert_eq!(e.unwrap_err().code(), codes::FULL);
    assert_eq!(std::fs::read(&path).unwrap(), before);

    let mut full = backend(0);
    let sent = full.send(&id, std::slice::from_ref(&last), NOW + 100);
    assert_eq!(sent.unwrap().ops, 1);
    assert!(full.snapshot_size() > 0 && full.snapshot_size() < size / 2);
    let tv = keys["tv"].clone();
    let got = read_all(&vfs.fs, &tv, tv.device_id(), Some(&key));
    assert!(got.iter().any(|o| o.op_id == last.op_id));
    assert!(got.len() <= 3, "{}", got.len());
}

/// BUG-725: an account without any room refuses the rewrite, too: it is not
/// tried again, with the whole journal read, in every round.
#[test]
fn a_full_account_is_not_asked_for_a_rewrite_every_round() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = Capped {
        fs: LocalFs::new(dir.path()).unwrap(),
        most: AtomicU64::new(u64::MAX),
        rewrites: AtomicUsize::new(0),
    };
    let keys = family::family(&["phone", "tv"]);
    let key = SealKey::new("fam1", 1, &[9; 32]);
    let phone = keys["phone"].clone();
    let id = phone.device_id().to_owned();
    let mut replica = Replica::new(&id).unwrap();
    let db = outbox_db();
    let mut op = |i: u32| {
        let at = i64::try_from(NOW).unwrap() + i64::from(i);
        replica.record(&db, watched(i), at).unwrap()
    };
    let (first, second) = (op(0), op(1));
    let backend = |snapshot: u64| {
        let folder = Folder::with_trust(&vfs, &phone).with_seal(&key);
        FolderBackend::new(folder, snapshot)
    };
    backend(0).send(&id, &[first], NOW).unwrap();

    vfs.most.store(0, Ordering::SeqCst);
    let mut snapshot = 0;
    for round in 1..=3 {
        let mut full = backend(snapshot);
        let e = full.send(&id, std::slice::from_ref(&second), NOW + round);
        assert_eq!(e.unwrap_err().code(), codes::FULL);
        snapshot = full.snapshot_size();
    }
    assert_eq!(vfs.rewrites.load(Ordering::SeqCst), 1);

    vfs.most.store(u64::MAX, Ordering::SeqCst);
    let sent = backend(snapshot).send(&id, &[second], NOW + 10);
    assert_eq!(sent.unwrap().ops, 1);
}
