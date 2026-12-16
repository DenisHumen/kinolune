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
