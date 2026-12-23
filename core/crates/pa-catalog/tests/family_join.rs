// SPDX-License-Identifier: MPL-2.0
//! SYNC-015: a second device joins the family in the LAN without a code.
//! The phone (alone, a kid's profile with a PIN) and a new TV with the
//! same files. The TV asks to join; until the phone allows it, the TV gets
//! nothing: no family, no profiles, no progress. After one "Allow" on the
//! phone the TV is in the family, gets the profiles (PIN as the same hash)
//! and the phone's progress lands in its "Continue watching". Folder sync
//! is on its automatic mode on the TV without anybody touching it.

use std::net::{IpAddr, Ipv4Addr};
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_catalog::pa_sync::lan::service::{ServiceConfig, SyncLibrary, SyncService};
use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::pa_sync::{Op, OpBody, OpId};
use pa_catalog::{Catalog, FolderSyncMode, ItemRef, ProfileSettings};
use pa_discovery::DeviceClass;
use pa_library::backups::{self, CopyKind};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;
use pa_secrets::MemoryStore;

const KID_PIN: &str = "1357";

struct Lib(Arc<Catalog>);

impl SyncLibrary for Lib {
    fn enable(&self, device_id: &str) -> Result<(), String> {
        self.0.enable_sync(device_id).map_err(|e| e.to_string())
    }
    fn disable(&self) -> Result<(), String> {
        self.0.disable_sync().map_err(|e| e.to_string())
    }
    fn pending(&self) -> Result<Vec<Op>, String> {
        self.0.pending_ops(512).map_err(|e| e.to_string())
    }
    fn ack(&self, op_id: OpId) -> Result<(), String> {
        self.0.ack_op(op_id).map(drop).map_err(|e| e.to_string())
    }
    fn apply(&self, op: &Op) -> Result<bool, String> {
        self.0.apply_remote(op).map_err(|e| e.to_string())
    }
    fn set_seal_key(&self, key: Option<SealKey>) {
        self.0.set_seal_key(key).unwrap();
    }
    fn restate(&self) -> Result<usize, String> {
        self.0.restate().map_err(|e| e.to_string())
    }
    fn restored_at(&self) -> u64 {
        u64::try_from(self.0.restored_at()).unwrap_or(0)
    }
}

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

struct Device {
    catalog: Arc<Catalog>,
    service: SyncService,
    _dir: tempfile::TempDir,
}

fn device(name: &str, class: DeviceClass) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, "Movies/The Matrix 1999.mkv", 2);
    let catalog = Arc::new(Catalog::open(dir.path().join("db/library.db")).unwrap());
    catalog
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    catalog
        .scan(None, &CancelToken::new(), &mut |_| {})
        .unwrap();
    let config = ServiceConfig {
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        mdns: None,
        flush_interval: Duration::from_millis(200),
        ..ServiceConfig::new(dir.path().join("sync"), name, class)
    };
    let service = SyncService::open(
        config,
        Arc::new(MemoryStore::new()),
        Arc::new(Lib(Arc::clone(&catalog))),
    )
    .unwrap();
    Device {
        catalog,
        service,
        _dir: dir,
    }
}

fn matrix(cat: &Catalog) -> ItemRef {
    let movies = cat.movies().unwrap();
    movies
        .iter()
        .find(|m| m.title.contains("Matrix"))
        .unwrap()
        .id
}

fn wait(what: &str, mut ok: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ok() {
        assert!(
            start.elapsed() < Duration::from_secs(20),
            "timed out: {what}"
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn link(a: &Device, b: &Device) {
    if let (Some(pa), Some(pb)) = (a.service.sync_addr(), b.service.sync_addr()) {
        a.service
            .peer_up(b.service.device_id(), DeviceClass::Tv, pb);
        b.service
            .peer_up(a.service.device_id(), DeviceClass::Mobile, pa);
    }
}

#[test]
fn second_device_joins_after_one_tap_and_gets_profiles_and_progress() {
    // The phone, alone: a kid's profile with a PIN.
    let phone = device("Phone", DeviceClass::Mobile);
    let kid = phone
        .catalog
        .create_profile(
            &ProfileSettings {
                name: "Kids".into(),
                is_kid: true,
                max_age: Some(6),
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    phone
        .catalog
        .set_profile_pin(kid.id, Some(KID_PIN), None)
        .unwrap();
    let phone_kid_hash: String = pa_library::open(phone.catalog.path())
        .unwrap()
        .query_row(
            "SELECT pin_hash FROM profiles WHERE id = ?1",
            [kid.id],
            |r| r.get(0),
        )
        .unwrap();
    assert!(!phone.service.start().unwrap(), "alone: nothing runs");

    // The new TV asks to join the family the phone offers (its id is the
    // hash of the phone's key: the phone founds it on "Allow").
    let tv = device("Living room TV", DeviceClass::Tv);
    assert!(tv.catalog.adopt_family_profiles().unwrap());
    assert_eq!(
        tv.catalog.folder_sync_status().unwrap().mode,
        FolderSyncMode::Auto
    );
    assert!(phone.service.family_id().is_none());
    // What the phone announces as `fam` (the TV reads it from mDNS:
    // `families_nearby`).
    let offered = phone.service.offered_family_id();
    tv.service.join_ask(&offered).unwrap();
    // The phone answers, the TV reveals (BUG-043; mDNS carries both).
    let txt = tv.service.join_ask_txt().unwrap();
    assert!(!phone.service.note_join_request("Living room TV x-j", &txt));
    let acks = phone.service.join_acks_txt();
    assert!(tv.service.note_join_ack(&acks[0]));
    let txt = tv.service.join_ask_txt().unwrap();
    assert!(phone.service.note_join_request("Living room TV x-j", &txt));
    let request = phone.service.join_requests().remove(0);
    assert_eq!(Some(request.short_code.clone()), tv.service.join_ask_code());
    assert_eq!(request.name, "Living room TV");

    // Without the tap: nothing.
    assert!(
        tv.service
            .join_ask_wait(Duration::from_millis(800), None)
            .unwrap()
            .is_none()
    );
    assert!(!tv.service.is_paired() && !tv.service.is_running());
    assert!(
        tv.catalog
            .profiles()
            .unwrap()
            .iter()
            .all(|p| p.name != "Kids")
    );
    assert!(tv.catalog.continue_watching(10).unwrap().is_empty());

    // One tap on the phone.
    phone.service.join_allow(&request.request_id).unwrap();
    let addr = phone.service.invite_addr().unwrap();
    let inviter = tv
        .service
        .join_ask_wait(Duration::from_secs(15), Some(addr))
        .unwrap()
        .expect("joined");
    assert_eq!(inviter.name, "Phone");
    assert!(tv.service.is_paired());
    wait("both run", || {
        tv.service.is_running() && phone.service.is_running()
    });

    // Profiles: the kid's PIN as the same hash.
    wait("profiles reach the TV", || {
        link(&phone, &tv);
        tv.catalog
            .profiles()
            .unwrap()
            .iter()
            .any(|p| p.name == "Kids" && p.has_pin)
    });
    let tv_kid = tv
        .catalog
        .profiles()
        .unwrap()
        .into_iter()
        .find(|p| p.name == "Kids")
        .unwrap();
    let tv_kid_hash: String = pa_library::open(tv.catalog.path())
        .unwrap()
        .query_row(
            "SELECT pin_hash FROM profiles WHERE id = ?1",
            [tv_kid.id],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(tv_kid_hash, phone_kid_hash);

    // Progress: played on the phone, continued on the TV.
    let now = pa_catalog::pa_sync::hlc::system_ms() as i64;
    assert!(
        phone
            .catalog
            .save_progress(matrix(&phone.catalog), 1_234_000, 8_160_000, now, false)
            .unwrap()
    );
    phone.service.flush();
    let movie_tv = matrix(&tv.catalog);
    wait("progress reaches the TV", || {
        link(&phone, &tv);
        tv.catalog
            .progress(movie_tv)
            .unwrap()
            .is_some_and(|p| p.position_ms == 1_234_000)
    });
    assert_eq!(
        tv.catalog.continue_watching(10).unwrap()[0].item.id,
        movie_tv
    );

    // Folder sync: still automatic, nobody set anything.
    assert_eq!(
        tv.catalog.folder_sync_status().unwrap().mode,
        FolderSyncMode::Auto
    );
}

/// BUG-155: what was watched before the devices met, on either of them,
/// reaches the other one; so does what a third device missed while the hub
/// was restarted (its journal is in memory).
#[test]
fn history_from_before_the_family_reaches_a_new_device() {
    let phone = device("Phone", DeviceClass::Mobile);
    let long_ago = pa_catalog::pa_sync::hlc::system_ms() as i64 - 30 * 86_400_000;
    phone
        .catalog
        .save_progress(
            matrix(&phone.catalog),
            2_345_000,
            8_160_000,
            long_ago,
            false,
        )
        .unwrap();
    phone
        .catalog
        .create_profile(
            &ProfileSettings {
                name: "Guest".into(),
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();

    let join = |new: &Device| {
        new.catalog.adopt_family_profiles().unwrap();
        let invite = phone.service.invite().unwrap();
        let code = invite.qr.clone();
        new.service.join(&code).unwrap();
    };
    let has_it = |d: &Device, what: &str| {
        wait(what, || {
            link(&phone, d);
            d.catalog
                .progress(matrix(&d.catalog))
                .unwrap()
                .is_some_and(|p| p.position_ms == 2_345_000)
                && d.catalog
                    .profiles()
                    .unwrap()
                    .iter()
                    .any(|p| p.name == "Guest")
        });
        let p = d.catalog.progress(matrix(&d.catalog)).unwrap().unwrap();
        assert_eq!(p.updated_at_ms, long_ago, "the time of the change stays");
    };
    let tv = device("TV", DeviceClass::Tv);
    join(&tv);
    has_it(&tv, "history reaches the TV");

    // Everything was taken by the TV; the phone starts anew.
    wait("the outbox is empty", || {
        phone.catalog.outbox_len().unwrap() == 0
    });
    phone.service.stop();
    tv.service.stop();
    assert!(phone.service.start().unwrap());
    let tablet = device("Tablet", DeviceClass::Mobile);
    join(&tablet);
    has_it(&tablet, "history reaches the third device");
}

/// Breaks the root page of `table` under an open library.
fn break_table(db: &Path, table: &str) {
    use std::io::{Seek, SeekFrom, Write};
    let (page_size, root): (i64, i64) = {
        let conn = Connection::open(db).unwrap();
        conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
            .unwrap();
        (
            conn.query_row("PRAGMA page_size", [], |r| r.get(0))
                .unwrap(),
            conn.query_row(
                "SELECT rootpage FROM sqlite_schema WHERE name = ?1",
                [table],
                |r| r.get(0),
            )
            .unwrap(),
        )
    };
    let mut f = std::fs::OpenOptions::new().write(true).open(db).unwrap();
    f.seek(SeekFrom::Start(((root - 1) * page_size) as u64))
        .unwrap();
    f.write_all(&[0x42, 0xff, 0xff, 0xff]).unwrap();
    f.sync_all().unwrap();
}

/// LIB-030: the library of a device went back to a copy. What it had sent
/// to the family since comes back from the others, once.
#[test]
fn what_a_rollback_lost_comes_back_from_the_family() {
    let phone = device("Phone", DeviceClass::Mobile);
    let tv = device("TV", DeviceClass::Tv);
    tv.catalog.adopt_family_profiles().unwrap();
    let code = phone.service.invite().unwrap().qr;
    tv.service.join(&code).unwrap();
    let at = |d: &Device| {
        d.catalog
            .progress(matrix(&d.catalog))
            .unwrap()
            .map(|p| p.position_ms)
    };
    let save = |position: i64, ago_ms: i64| {
        let now = pa_catalog::pa_sync::hlc::system_ms() as i64;
        phone
            .catalog
            .save_progress(
                matrix(&phone.catalog),
                position,
                8_160_000,
                now - ago_ms,
                false,
            )
            .unwrap();
        phone.service.flush();
    };
    save(1_000_000, 60_000);
    wait("the first place reaches the TV", || {
        link(&phone, &tv);
        at(&tv) == Some(1_000_000)
    });
    // The copy of the phone, then it is watched on.
    let db = phone.catalog.path().to_path_buf();
    {
        let conn = pa_library::open(&db).unwrap();
        backups::make_copy(&conn, &db, CopyKind::Daily).unwrap();
    }
    save(5_000_000, 0);
    wait("the second place reaches the TV", || {
        link(&phone, &tv);
        at(&tv) == Some(5_000_000)
    });
    wait("the TV acknowledged it", || {
        phone.catalog.outbox_len().unwrap() == 0
    });

    // Both were closed meanwhile: nobody holds the change in memory.
    phone.service.stop();
    tv.service.stop();
    break_table(&db, "profiles");
    let report = phone
        .catalog
        .check_integrity(true)
        .unwrap()
        .expect("repaired");
    assert!(report.restored.is_some(), "{report:?}");
    assert!(phone.catalog.restored_at() > 0);
    assert_eq!(at(&phone), Some(1_000_000));
    assert!(phone.service.start().unwrap());
    assert!(tv.service.start().unwrap());
    wait("the second place comes back", || {
        link(&phone, &tv);
        at(&phone) == Some(5_000_000)
    });
}

/// BUG-236: a device that just joined hands everything it has to the family
/// (BUG-155), but not its first profile while the family's is on its way:
/// told with the time of now it would replace it.
#[test]
fn a_joined_device_does_not_restate_its_own_first_profile() {
    let tv = device("TV", DeviceClass::Tv);
    let told = |d: &Device| {
        d.catalog.restate().unwrap();
        d.catalog.pending_ops(512).unwrap().iter().any(
            |op| matches!(&op.body, OpBody::ProfileUpsert { profile, .. } if profile == "default"),
        )
    };
    assert!(tv.catalog.adopt_family_profiles().unwrap());
    tv.catalog.enable_sync("tv").unwrap();
    tv.catalog
        .set_seal_key(Some(SealKey::new("family-1", 1, &[7; 32])))
        .unwrap();
    assert!(!told(&tv));
    // It starts a family of its own instead: the profile goes out.
    assert!(tv.catalog.forget_adopted_profiles().unwrap());
    assert!(told(&tv));
}
