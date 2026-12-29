// SPDX-License-Identifier: MPL-2.0
//! SUB-012 end to end: two catalogs of one family sync through the cloud
//! storage (here a local folder standing for the backend's sync API). A
//! profile made on one device appears on the other; the storage holds no
//! plain op; a device of another family key reads nothing.

#[path = "support/family.rs"]
mod family;

use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::{Catalog, ProfileSettings};
use pa_vfs::LocalFs;

struct Device {
    id: &'static str,
    catalog: Catalog,
    _dir: tempfile::TempDir,
}

fn device(id: &'static str) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let catalog = Catalog::open(dir.path().join("library.db")).unwrap();
    let st = catalog.set_cloud_sync(true, id).unwrap();
    assert!(st.enabled);
    Device {
        id,
        catalog,
        _dir: dir,
    }
}

fn named(name: &str) -> ProfileSettings {
    ProfileSettings {
        name: name.into(),
        ..ProfileSettings::default()
    }
}

impl Device {
    fn round(&self, cloud: &LocalFs, key: &SealKey) -> pa_catalog::CloudSyncRun {
        self.catalog.set_seal_key(Some(key.clone())).unwrap();
        self.catalog
            .run_cloud_sync(self.id, family::trust(self.id), cloud)
            .unwrap()
    }

    fn has(&self, name: &str) -> bool {
        self.catalog
            .profiles()
            .unwrap()
            .iter()
            .any(|p| p.name == name)
    }
}

#[test]
fn a_change_reaches_the_other_device_through_sealed_journals() {
    let cloud_dir = tempfile::tempdir().unwrap();
    let cloud = LocalFs::new(cloud_dir.path()).unwrap();
    let key = SealKey::new("fam", 1, &[3; 32]);
    let phone = device("phone");
    let tv = device("tv");
    phone.catalog.create_profile(&named("Teen"), None).unwrap();
    let run = phone.round(&cloud, &key);
    assert_eq!(run.status.last_error, None, "{:?}", run.status);
    assert!(run.written > 0);
    assert_eq!(phone.catalog.cloud_sync_status().unwrap().pending, 0);
    let run = tv.round(&cloud, &key);
    assert_eq!(run.status.last_error, None, "{:?}", run.status);
    assert!(tv.has("Teen"));

    // Only ciphertext in the storage.
    for e in std::fs::read_dir(cloud_dir.path().join(".kinolune/state")).unwrap() {
        let text = std::fs::read_to_string(e.unwrap().path()).unwrap();
        assert!(!text.contains("Teen"), "{text}");
    }

    // Another family key: nothing opens.
    let stranger = device("tv");
    let other = SealKey::new("fam", 2, &[4; 32]);
    stranger.round(&cloud, &other);
    assert!(!stranger.has("Teen"));

    // Off: nothing more is queued for the cloud.
    let st = phone.catalog.set_cloud_sync(false, "phone").unwrap();
    assert!(!st.enabled);
    phone.catalog.create_profile(&named("Kid2"), None).unwrap();
    assert_eq!(phone.catalog.cloud_sync_status().unwrap().pending, 0);
}

/// BUG-128: signed in to Twitch on one device, the others of the account
/// are signed in through the cloud, without ever being on one network; the
/// storage sees neither the tokens nor the login. A later refresh wins.
#[test]
fn the_twitch_sign_in_reaches_the_other_device_through_the_cloud() {
    use pa_catalog::pa_sync::twitch_auth::{self, Action};
    let cloud_dir = tempfile::tempdir().unwrap();
    let cloud = LocalFs::new(cloud_dir.path()).unwrap();
    let key = SealKey::new("fam", 1, &[3; 32]);
    let (phone, tv) = (device("phone"), device("tv"));
    let taken = || {
        tv.catalog
            .with_twitch_auth(|state, key, me| {
                match twitch_auth::plan(state, key.unwrap(), "default", me, false).unwrap() {
                    Action::Adopt { login, tokens, .. } => (login, tokens.to_vec()),
                    other => panic!("{other:?}"),
                }
            })
            .unwrap()
    };
    for pair in [b"pair-one".as_slice(), b"pair-two"] {
        let op = twitch_auth::set_op(&key, "default", "141981764", "streamfan", pair).unwrap();
        assert!(phone.catalog.record_twitch_auth(op).unwrap());
        phone.round(&cloud, &key);
        tv.round(&cloud, &key);
        assert_eq!(taken(), ("streamfan".to_owned(), pair.to_vec()));
    }
    for e in std::fs::read_dir(cloud_dir.path().join(".kinolune/state")).unwrap() {
        let text = std::fs::read_to_string(e.unwrap().path()).unwrap();
        assert!(
            !text.contains("pair-") && !text.contains("streamfan") && !text.contains("twitch"),
            "{text}"
        );
    }
}

/// A clean device gets the whole history from the cloud: what was watched
/// before there was any sync, and what the LAN had taken already, each with
/// its own time (a newer change on the reader stays).
#[test]
fn a_clean_device_gets_what_was_there_before_cloud_sync() {
    let cloud_dir = tempfile::tempdir().unwrap();
    let cloud = LocalFs::new(cloud_dir.path()).unwrap();
    let key = SealKey::new("fam", 1, &[3; 32]);
    let dir = tempfile::tempdir().unwrap();
    let catalog = Catalog::open(dir.path().join("library.db")).unwrap();
    catalog.create_profile(&named("Teen"), None).unwrap();
    let db = |dir: &tempfile::TempDir| pa_library::open(dir.path().join("library.db")).unwrap();
    for (film, position, watched, at) in [
        ("tmdb:movie:1", 1000, false, 100_000),
        ("tmdb:movie:2", 0, true, 200_000),
    ] {
        db(&dir)
            .execute(
                "INSERT INTO progress (profile_id, media_key, source_type, position_ms,
                     duration_ms, watched, updated_at_ms, device_id)
                 SELECT id, ?1, 'movie', ?2, 9000, ?3, ?4, 'x' FROM profiles
                 WHERE name = 'Teen'",
                (film, position, watched, at),
            )
            .unwrap();
    }
    // The LAN took everything: nothing waits in the outbox.
    catalog.enable_sync("phone").unwrap();
    for op in catalog.pending_ops(1000).unwrap() {
        catalog.ack_op(op.op_id).unwrap();
    }
    catalog.set_cloud_sync(true, "phone").unwrap();
    let phone = Device {
        id: "phone",
        catalog,
        _dir: dir,
    };
    let run = phone.round(&cloud, &key);
    assert_eq!(run.status.last_error, None);
    assert_eq!(run.status.pending, 0);

    let tv = device("tv");
    tv.round(&cloud, &key);
    assert!(tv.has("Teen"));
    let conn = db(&tv._dir);
    let mut stmt = conn
        .prepare(
            "SELECT media_key, source_type, position_ms, watched, updated_at_ms
             FROM progress ORDER BY media_key",
        )
        .unwrap();
    let rows: Vec<(String, String, i64, bool, i64)> = stmt
        .query_map([], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    let movie = || "movie".to_owned();
    assert_eq!(
        rows,
        [
            ("tmdb:movie:1".to_owned(), movie(), 1000, false, 100_000),
            ("tmdb:movie:2".to_owned(), movie(), 0, true, 200_000),
        ]
    );
    // Only once: the next round has nothing to write.
    assert_eq!(phone.round(&cloud, &key).written, 0);
}

/// A device was removed from the family: the key changes, every device
/// writes its journal anew, and a device that joins later reads all of it.
#[test]
fn a_new_family_key_starts_the_journals_anew() {
    let cloud_dir = tempfile::tempdir().unwrap();
    let cloud = LocalFs::new(cloud_dir.path()).unwrap();
    let old = SealKey::new("fam", 1, &[3; 32]);
    let new = SealKey::new("fam", 2, &[4; 32]);
    let (phone, tv) = (device("phone"), device("tv"));
    phone.catalog.create_profile(&named("Teen"), None).unwrap();
    phone.round(&cloud, &old);
    tv.round(&cloud, &old);
    assert!(tv.has("Teen"));
    phone.round(&cloud, &new);
    let text =
        std::fs::read_to_string(cloud_dir.path().join(".kinolune/state/phone.jsonl")).unwrap();
    assert!(
        text.contains("sb1.2.") && !text.contains("sb1.1."),
        "nothing left under the old key"
    );
    let clean = device("tv");
    clean.round(&cloud, &new);
    assert!(clean.has("Teen"));
}

/// SUB-013: a push sealed by one device opens on another of the family,
/// not with another family key, not without a family.
#[test]
fn pushes_open_only_in_the_family() {
    let phone = device("phone");
    let tv = device("tv");
    let key = SealKey::new("fam", 1, &[5; 32]);
    assert!(
        phone.catalog.seal_push(b"x").is_none(),
        "no family: no push"
    );
    phone.catalog.set_seal_key(Some(key.clone())).unwrap();
    tv.catalog.set_seal_key(Some(key)).unwrap();
    let sealed = phone.catalog.seal_push(br#"{"title":"Ready"}"#).unwrap();
    assert!(sealed.starts_with("sb1.") && !sealed.contains("Ready"));
    assert_eq!(
        tv.catalog.open_push(&sealed).unwrap(),
        br#"{"title":"Ready"}"#
    );
    let other = device("tv");
    other
        .catalog
        .set_seal_key(Some(SealKey::new("fam", 2, &[6; 32])))
        .unwrap();
    assert!(other.catalog.open_push(&sealed).is_none());
}

/// SYNC-022: the family's letters lie next to the journals; they are read
/// every round and written only when there is something to say.
#[test]
fn family_letters_go_along_and_only_when_they_changed() {
    let cloud_dir = tempfile::tempdir().unwrap();
    let cloud = LocalFs::new(cloud_dir.path()).unwrap();
    let (phone, tv) = (device("phone"), device("tv"));
    let round = |d: &Device, mark: &str, text: &str| {
        let mut got = Vec::new();
        d.catalog.exchange_family_mail(
            d.id,
            &cloud,
            &mut |t| {
                got.push(t.to_owned());
                Ok(())
            },
            &mut || Ok(Some((mark.to_owned(), text.to_owned()))),
        );
        got
    };
    let file = cloud_dir.path().join(".kinolune/state/phone.family");
    assert!(round(&phone, "m1", "one").is_empty());
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "one");
    assert_eq!(round(&tv, "t1", "tv"), ["one"]);
    // The same mark: not written again (the text differs every time).
    assert_eq!(round(&phone, "m1", "one again"), ["tv"]);
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "one");
    round(&phone, "m2", "two");
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "two");
    // Gone from the cloud (another account): written again.
    std::fs::remove_file(&file).unwrap();
    round(&phone, "m2", "two");
    assert!(file.exists());
}

/// LIB-030 (5): a device with one film on a local source of its own, for
/// the rollback tests: progress needs a fingerprinted file.
fn device_with_a_film(id: &'static str, media: &std::path::Path) -> Device {
    let path = media.join("Movies/The Matrix 1999.mkv");
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(2))
        .collect();
    std::fs::write(&path, data).unwrap();
    let d = device(id);
    d.catalog
        .add_source(None, "local", "Films", media.to_str().unwrap(), None)
        .unwrap();
    d.catalog
        .scan(None, &pa_scanner::CancelToken::new(), &mut |_| {})
        .unwrap();
    d
}

fn the_film(cat: &Catalog) -> pa_catalog::ItemRef {
    cat.movies()
        .unwrap()
        .iter()
        .find(|m| m.title.contains("Matrix"))
        .unwrap()
        .id
}

fn position(d: &Device) -> Option<i64> {
    d.catalog
        .progress(the_film(&d.catalog))
        .unwrap()
        .map(|p| p.position_ms)
}

fn save(d: &Device, position: i64) {
    std::thread::sleep(std::time::Duration::from_millis(3));
    let now = pa_catalog::pa_sync::hlc::system_ms() as i64;
    assert!(
        d.catalog
            .save_progress(the_film(&d.catalog), position, 8_160_000, now, false)
            .unwrap()
    );
}

/// Makes a daily copy of the device's library; returns its path.
fn copy(d: &Device) -> std::path::PathBuf {
    let db = d.catalog.path().to_path_buf();
    let conn = pa_library::open(&db).unwrap();
    pa_library::backups::make_copy(&conn, &db, pa_library::backups::CopyKind::Daily).unwrap()
}

/// Breaks the header of the device's database and opens it again: the
/// newest copy takes its place.
fn roll_back(d: &mut Device) -> pa_catalog::RepairReport {
    let db = d.catalog.path().to_path_buf();
    d.catalog = Catalog::open(d._dir.path().join("other.db")).unwrap();
    for suffix in ["-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", db.display()));
    }
    let mut bytes = std::fs::read(&db).unwrap();
    bytes[..100].fill(0);
    std::fs::write(&db, bytes).unwrap();
    d.catalog = Catalog::open(&db).unwrap();
    d.catalog.take_repair().unwrap()
}

/// LIB-030 (5): what was saved after the copy comes back from the device's
/// own journal in the cloud, once.
#[test]
fn a_rolled_back_library_reads_its_own_cloud_journal() {
    let cloud_dir = tempfile::tempdir().unwrap();
    let cloud = LocalFs::new(cloud_dir.path()).unwrap();
    let key = SealKey::new("fam", 1, &[3; 32]);
    let media = tempfile::tempdir().unwrap();
    let mut d = device_with_a_film("phone", media.path());
    save(&d, 1_000_000);
    d.round(&cloud, &key);
    let copy = copy(&d);
    save(&d, 5_000_000);
    d.round(&cloud, &key);

    let report = roll_back(&mut d);
    assert_eq!(report.restored.unwrap().copy, copy);
    assert_eq!(position(&d), Some(1_000_000));

    let run = d.round(&cloud, &key);
    assert_eq!(run.status.last_error, None, "{:?}", run.status);
    assert_eq!(position(&d), Some(5_000_000));
    // Once: the next round has nothing to read.
    assert_eq!(d.round(&cloud, &key).changed, 0);
    assert_eq!(position(&d), Some(5_000_000));
}

/// LIB-030 (5): the family key changed after the copy (a device left the
/// family), and the journal was written anew with the new key. The copy
/// still names the old key; what was saved after it is read from the
/// journal before the journal is written anew.
#[test]
fn a_rollback_after_a_key_change_keeps_what_came_after_the_copy() {
    let cloud_dir = tempfile::tempdir().unwrap();
    let cloud = LocalFs::new(cloud_dir.path()).unwrap();
    let old = SealKey::new("fam", 1, &[3; 32]);
    let new = SealKey::new("fam", 2, &[4; 32]);
    let media = tempfile::tempdir().unwrap();
    let mut d = device_with_a_film("phone", media.path());
    save(&d, 1_000_000);
    d.round(&cloud, &old);
    copy(&d);
    d.round(&cloud, &new);
    save(&d, 5_000_000);
    let run = d.round(&cloud, &new);
    assert_eq!(run.status.last_error, None, "{:?}", run.status);

    let report = roll_back(&mut d);
    assert!(report.restored.is_some());
    assert_eq!(position(&d), Some(1_000_000));

    let run = d.round(&cloud, &new);
    assert_eq!(run.status.last_error, None, "{:?}", run.status);
    assert_eq!(position(&d), Some(5_000_000));
    // The journal is the new key's, and the next device reads 5_000_000.
    let text =
        std::fs::read_to_string(cloud_dir.path().join(".kinolune/state/phone.jsonl")).unwrap();
    assert!(text.contains("sb1.2.") && !text.contains("sb1.1."));
    assert_eq!(d.round(&cloud, &new).changed, 0);
    assert_eq!(position(&d), Some(5_000_000));
}

/// SUB-043: cloud sync goes on by itself for a subscriber with two devices,
/// and never against the user.
#[test]
fn the_cloud_goes_on_by_itself_and_stays_off_when_switched_off() {
    use pa_catalog::CloudNews;
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let catalog = Catalog::open(&db).unwrap();
    // No subscription, no second device: nothing.
    assert_eq!(
        catalog.cloud_by_itself(false, "phone").unwrap(),
        CloudNews::None
    );
    assert!(!catalog.cloud_sync_status().unwrap().enabled);
    // A new install: on, told once.
    assert_eq!(
        catalog.cloud_by_itself(true, "phone").unwrap(),
        CloudNews::TurnedOn
    );
    assert!(catalog.cloud_sync_status().unwrap().enabled);
    assert_eq!(
        catalog.cloud_by_itself(true, "phone").unwrap(),
        CloudNews::None
    );
    // Switched off: off for good, after a restart, too.
    catalog.set_cloud_sync(false, "phone").unwrap();
    drop(catalog);
    let catalog = Catalog::open(&db).unwrap();
    for _ in 0..2 {
        assert_eq!(
            catalog.cloud_by_itself(true, "phone").unwrap(),
            CloudNews::None
        );
    }
    assert!(!catalog.cloud_sync_status().unwrap().enabled);

    // An install from before the choice was kept: the line first, nothing
    // is sent in this run, and the next start counts as an answer.
    let conn = pa_library::rusqlite::Connection::open(&db).unwrap();
    conn.execute("UPDATE sync_cloud_choice SET choice = 'ask'", [])
        .unwrap();
    drop(conn);
    for _ in 0..2 {
        assert_eq!(
            catalog.cloud_by_itself(true, "phone").unwrap(),
            CloudNews::Ask
        );
    }
    assert!(!catalog.cloud_sync_status().unwrap().enabled);
    drop(catalog);
    let catalog = Catalog::open(&db).unwrap();
    assert_eq!(
        catalog.cloud_by_itself(true, "phone").unwrap(),
        CloudNews::TurnedOn
    );
}

/// SUB-043: what the upgrade makes of the installs there are.
#[test]
fn an_upgrade_asks_where_the_cloud_may_have_been_switched_off() {
    use pa_library::rusqlite::Connection;
    let choice = |before: &str| {
        let mut conn = Connection::open_in_memory().unwrap();
        pa_library::configure(&mut conn).unwrap();
        let last = pa_library::MIGRATIONS
            .iter()
            .position(|m| m.name.contains("SUB-043"))
            .unwrap();
        for m in &pa_library::MIGRATIONS[..last] {
            conn.execute_batch(m.sql).unwrap();
        }
        conn.execute_batch(before).unwrap();
        conn.execute_batch(pa_library::MIGRATIONS[last].sql)
            .unwrap();
        let tx = conn.transaction().unwrap();
        tx.query_row("SELECT choice FROM sync_cloud_choice", [], |r| {
            r.get::<_, String>(0)
        })
        .unwrap()
    };
    assert_eq!(choice(""), "auto");
    assert_eq!(
        choice("INSERT INTO sync_cloud (id, enabled_at_ms) VALUES (1, 1)"),
        "on"
    );
    assert_eq!(
        choice(
            "INSERT INTO sources (kind, name, uri, position, created_at_ms, updated_at_ms)
             VALUES ('local', 'Films', 'file:///films', 1, 1, 1)"
        ),
        "ask"
    );
}
