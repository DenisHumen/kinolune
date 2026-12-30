// SPDX-License-Identifier: MPL-2.0
//! SUB-032: profiles made without an account are linked to a cloud account
//! as they are. Nothing of them is lost or moved: not when sync is turned
//! on, not when the person signs out, takes another account or brings a
//! second device with a life of its own. The account is a storage here, as
//! in `cloud_sync.rs`: what a device keeps of it is only `sync_cloud`.

#[path = "support/family.rs"]
mod family;

use std::path::PathBuf;

use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::{Catalog, ProfileSettings};
use pa_library::profiles;
use pa_library::rusqlite::{Connection, types::Value};
use pa_vfs::LocalFs;

/// What a person has in the library by profile. Every column but the ids of
/// this database and what sync itself notes.
const OWNED: &[(&str, &str)] = &[
    (
        "profiles",
        "SELECT sync_id, name, avatar, is_kid, max_age, rating_country, hide_unrated,
                hide_artwork, restrict_folders, pin_hash FROM profiles ORDER BY sync_id",
    ),
    (
        "progress",
        // The length of a title watched to the end is not told: nothing of it
        // is left to continue.
        "SELECT p.sync_id, g.media_key, g.source_type, g.position_ms,
                CASE WHEN g.position_ms > 0 THEN g.duration_ms END,
                g.watched, g.updated_at_ms
         FROM progress g JOIN profiles p ON p.id = g.profile_id ORDER BY 1, 2",
    ),
    (
        "twitch channels",
        "SELECT p.sync_id, f.user_id FROM twitch_favorites f
         JOIN profiles p ON p.id = f.profile_id ORDER BY 1, 2",
    ),
    (
        "favourites",
        "SELECT p.sync_id, f.media_key, f.created_at_ms FROM favorites f
         JOIN profiles p ON p.id = f.profile_id ORDER BY 1, 2",
    ),
    (
        "playlists",
        "SELECT p.sync_id, l.name, l.kind FROM playlists l
         JOIN profiles p ON p.id = l.profile_id ORDER BY 1, 2",
    ),
];

/// Of [`OWNED`], what goes to the other devices of the account today.
/// Favourites and playlists stay on their device (no ops are recorded for
/// them yet).
const SYNCED: usize = 3;

struct Device {
    id: &'static str,
    catalog: Catalog,
    dir: tempfile::TempDir,
}

impl Device {
    fn new(id: &'static str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let catalog = Catalog::open(dir.path().join("library.db")).unwrap();
        Self { id, catalog, dir }
    }

    /// A clean device that joins the family.
    fn joining(id: &'static str) -> Self {
        let d = Self::new(id);
        d.join();
        d
    }

    fn join(&self) {
        self.catalog.adopt_family_profiles().unwrap();
        self.link();
    }

    fn db(&self) -> Connection {
        pa_library::open(self.path()).unwrap()
    }

    fn path(&self) -> PathBuf {
        self.dir.path().join("library.db")
    }

    /// The rows of the first `tables` of [`OWNED`].
    fn owned(&self, tables: usize) -> Vec<(&'static str, Vec<Vec<Value>>)> {
        let conn = self.db();
        let rows = |sql: &str| {
            let mut stmt = conn.prepare(sql).unwrap();
            let n = stmt.column_count();
            stmt.query_map([], |r| (0..n).map(|i| r.get(i)).collect())
                .unwrap()
                .collect::<Result<Vec<Vec<Value>>, _>>()
                .unwrap()
        };
        let tables = OWNED[..tables].iter();
        tables.map(|(name, sql)| (*name, rows(sql))).collect()
    }

    /// Signs in to an account and turns cloud sync on.
    fn link(&self) {
        self.catalog.set_seal_key(Some(key())).unwrap();
        self.catalog.set_cloud_sync(true, self.id).unwrap();
    }

    fn round(&self, cloud: &LocalFs) -> usize {
        let run = self
            .catalog
            .run_cloud_sync(self.id, family::trust(self.id), cloud)
            .unwrap();
        assert_eq!(run.status.last_error, None, "{:?}", run.status);
        assert_eq!(run.status.pending, 0);
        run.written
    }

    fn position(&self, profile: &str, key: &str) -> Option<i64> {
        let sql = "SELECT g.position_ms FROM progress g JOIN profiles p ON p.id = g.profile_id
                   WHERE p.sync_id = ?1 AND g.media_key = ?2";
        self.db().query_row(sql, [profile, key], |r| r.get(0)).ok()
    }

    fn watch(&self, profile: &str, key: &str, position: i64, watched: bool, at: i64) {
        let n = self
            .db()
            .execute(
                "INSERT INTO progress (profile_id, media_key, source_type, position_ms,
                     duration_ms, watched, updated_at_ms, device_id)
                 SELECT id, ?2, 'movie', ?3, 9000000, ?4, ?5, 'local' FROM profiles
                 WHERE sync_id = ?1",
                (profile, key, position, watched, at),
            )
            .unwrap();
        assert_eq!(n, 1, "{profile}");
    }
}

fn key() -> SealKey {
    SealKey::new("fam", 1, &[3; 32])
}

fn account() -> (tempfile::TempDir, LocalFs) {
    let dir = tempfile::tempdir().unwrap();
    let fs = LocalFs::new(dir.path()).unwrap();
    (dir, fs)
}

/// The files of an account: names and bytes.
fn stored(dir: &tempfile::TempDir) -> Vec<(PathBuf, Vec<u8>)> {
    let state = dir.path().join(".kinolune/state");
    let mut files: Vec<_> = std::fs::read_dir(state)
        .unwrap()
        .map(|e| e.unwrap().path())
        .map(|p| (p.clone(), std::fs::read(p).unwrap()))
        .collect();
    files.sort();
    files
}

fn row_of(d: &Device, profile: &str) -> i64 {
    let sql = "SELECT id FROM profiles WHERE sync_id = ?1";
    d.db().query_row(sql, [profile], |r| r.get(0)).unwrap()
}

/// A device used for a long time without any account: the first profile with
/// a name, a child with a PIN and an age limit, a guest; two of them watched
/// the same film. Returns the sync id of the child.
fn long_used() -> (Device, String) {
    let d = Device::new("phone");
    let anna = ProfileSettings {
        name: "Anna".into(),
        avatar: Some("3".into()),
        ..ProfileSettings::default()
    };
    d.catalog
        .update_profile(profiles::DEFAULT_PROFILE, &anna, None)
        .unwrap();
    let kid = ProfileSettings {
        name: "Kid".into(),
        is_kid: true,
        max_age: Some(12),
        rating_country: "DE".into(),
        hide_unrated: true,
        ..ProfileSettings::default()
    };
    let kid = d.catalog.create_profile(&kid, None).unwrap();
    profiles::set_pin(&d.db(), kid.id, Some("4321"), 1).unwrap();
    let guest = ProfileSettings {
        name: "Guest".into(),
        ..ProfileSettings::default()
    };
    d.catalog.create_profile(&guest, None).unwrap();
    d.watch("default", "tmdb:movie:1", 1_000_000, false, 100_000);
    d.watch("default", "tmdb:movie:2", 0, true, 200_000);
    d.watch(&kid.sync_id, "tmdb:movie:1", 2_000_000, false, 150_000);
    let conn = d.db();
    for (profile, channel) in [("default", "141981764"), (kid.sync_id.as_str(), "12826")] {
        conn.execute(
            "INSERT INTO twitch_favorites (profile_id, user_id, added_at_ms)
             SELECT id, ?2, 300000 FROM profiles WHERE sync_id = ?1",
            [profile, channel],
        )
        .unwrap();
    }
    conn.execute_batch(
        "INSERT INTO favorites (profile_id, media_key, created_at_ms)
             SELECT id, 'tmdb:movie:1', 400000 FROM profiles;
         INSERT INTO playlists (profile_id, name, kind, created_at_ms, updated_at_ms)
             SELECT id, 'Evening', 'video', 1, 1 FROM profiles;",
    )
    .unwrap();
    (d, kid.sync_id)
}

#[test]
fn profiles_without_an_account_are_linked_as_they_are() {
    let (phone, kid) = long_used();
    let before = phone.owned(OWNED.len());
    assert!(before.iter().all(|(_, rows)| rows.len() >= 2), "{before:?}");
    let (_dir, cloud) = account();
    phone.link();
    assert!(phone.round(&cloud) > 0);
    assert_eq!(phone.owned(OWNED.len()), before, "linking changes nothing");
    assert_eq!(phone.round(&cloud), 0, "and is done once");

    // A new device of the account has every profile with its own history.
    let tv = Device::joining("tv");
    tv.round(&cloud);
    assert_eq!(tv.owned(SYNCED), before[..SYNCED]);
    let conn = tv.db();
    let row = row_of(&tv, &kid);
    assert!(profiles::verify_pin(&conn, row, Some("4321")).unwrap());
    assert!(!profiles::verify_pin(&conn, row, Some("0000")).unwrap());
}

#[test]
fn leaving_the_account_and_taking_another_lose_nothing() {
    let (phone, kid) = long_used();
    let (old_dir, old) = account();
    phone.link();
    phone.round(&old);
    let before = phone.owned(OWNED.len());

    // Signed out: the profiles are local again and go on.
    assert!(
        !phone
            .catalog
            .set_cloud_sync(false, "phone")
            .unwrap()
            .enabled
    );
    assert_eq!(phone.owned(OWNED.len()), before);
    phone.watch(&kid, "tmdb:movie:7", 700_000, false, 500_000);
    let before = phone.owned(OWNED.len());
    let left = stored(&old_dir);

    // Another account gets all of it; the first one is not touched.
    let (_dir, new) = account();
    phone.link();
    phone.round(&new);
    assert_eq!(phone.owned(OWNED.len()), before);
    assert_eq!(stored(&old_dir), left);
    let tv = Device::joining("tv");
    tv.round(&new);
    assert_eq!(tv.owned(SYNCED), before[..SYNCED]);

    // The first account was deleted and made anew (an empty storage).
    let (_dir, again) = account();
    phone.round(&again);
    let laptop = Device::joining("laptop");
    laptop.round(&again);
    assert_eq!(laptop.owned(SYNCED), before[..SYNCED]);
}

/// The second device was used without an account too, and joins.
#[test]
fn two_devices_with_a_past_keep_both() {
    let (phone, kid) = long_used();
    let tv = Device::new("tv");
    let grandpa = ProfileSettings {
        name: "Grandpa".into(),
        ..ProfileSettings::default()
    };
    let grandpa = tv.catalog.create_profile(&grandpa, None).unwrap().sync_id;
    tv.watch("default", "tmdb:movie:1", 5_000_000, false, 900_000);
    tv.watch("default", "tmdb:movie:3", 3_000_000, false, 50_000);
    tv.watch(&grandpa, "tmdb:movie:1", 6_000_000, false, 60_000);
    let (_dir, cloud) = account();
    phone.link();
    phone.round(&cloud);
    tv.join();
    tv.round(&cloud);
    phone.round(&cloud);

    for d in [&phone, &tv] {
        let names: Vec<String> = d
            .catalog
            .profiles()
            .unwrap()
            .into_iter()
            .map(|p| p.name)
            .collect();
        for name in ["Anna", "Kid", "Guest", "Grandpa"] {
            assert!(names.iter().any(|n| n == name), "{}: {names:?}", d.id);
        }
        assert_eq!(names.len(), 4, "{}: {names:?}", d.id);
        // The first profile is one person on every device: the last position
        // counts, and what only one device had is there.
        assert_eq!(d.position("default", "tmdb:movie:1"), Some(5_000_000));
        assert_eq!(d.position("default", "tmdb:movie:3"), Some(3_000_000));
        assert!(d.position("default", "tmdb:movie:2").is_some());
        // The others never mix.
        assert_eq!(d.position(&kid, "tmdb:movie:1"), Some(2_000_000));
        assert_eq!(d.position(&grandpa, "tmdb:movie:1"), Some(6_000_000));
    }
    assert_eq!(phone.owned(SYNCED), tv.owned(SYNCED), "the same on both");
}

/// Gives `to` what `from` says as a journal without PINs gives it: a shared
/// folder, or a cloud journal begun before the PIN went there.
fn tell_without_pins(from: &Device, to: &Device) {
    for op in from.catalog.pending_ops(1000).unwrap() {
        if let Some(op) = pa_catalog::pa_sync::folder::for_folder(&op) {
            to.catalog.apply_remote(&op).unwrap();
        }
    }
}

fn pin_hash(d: &Device, profile: &str) -> Option<String> {
    let sql = "SELECT pin_hash FROM profiles WHERE sync_id = ?1";
    d.db().query_row(sql, [profile], |r| r.get(0)).unwrap()
}

/// A device that got a profile without the hash of its PIN must not tell the
/// family that the profile has none: a child's profile would open everywhere.
#[test]
fn a_device_that_never_got_the_pin_does_not_remove_it_elsewhere() {
    let (phone, kid) = long_used();
    let set = pin_hash(&phone, &kid);
    assert!(set.is_some());
    phone.link();
    let tv = Device::joining("tv");
    tell_without_pins(&phone, &tv);
    assert_eq!(pin_hash(&tv, &kid), None, "the sender kept it back");

    // The next start of the app has nothing to say about it.
    assert_eq!(tv.catalog.sync_profiles().unwrap(), 0);
    // The profile is changed there, and the TV begins a cloud journal.
    let renamed = ProfileSettings {
        name: "Teen".into(),
        ..ProfileSettings::default()
    };
    tv.catalog
        .update_profile(row_of(&tv, &kid), &renamed, None)
        .unwrap();
    tell_without_pins(&tv, &phone);
    assert_eq!(phone.owned(1), {
        let mut same = tv.owned(1);
        let kid_row = same[0]
            .1
            .iter_mut()
            .find(|r| r[0] == Value::Text(kid.clone()));
        *kid_row.unwrap().last_mut().unwrap() = Value::Text(set.clone().unwrap());
        same
    });
    let (_dir, cloud) = account();
    tv.round(&cloud);
    phone.round(&cloud);
    assert_eq!(pin_hash(&phone, &kid), set);

    // The hash comes with an older op than the name, and is taken.
    tv.round(&cloud);
    assert_eq!(pin_hash(&tv, &kid), set);
    assert!(
        tv.catalog
            .profiles()
            .unwrap()
            .iter()
            .any(|p| p.name == "Teen")
    );

    // A PIN that is really removed is removed there too.
    profiles::set_pin(&phone.db(), row_of(&phone, &kid), None, 2).unwrap();
    phone.catalog.sync_profiles().unwrap();
    phone.round(&cloud);
    tv.round(&cloud);
    assert_eq!(pin_hash(&tv, &kid), None);
    assert_eq!(tv.catalog.sync_profiles().unwrap(), 0);
}

/// A cloud journal begun before the PINs went there gets them once, without
/// being written anew.
#[test]
fn a_journal_begun_without_pins_gets_them() {
    let (phone, kid) = long_used();
    let (dir, cloud) = account();
    phone.link();
    phone.round(&cloud);
    // As the version before left it: its name, and a journal of no PINs.
    let journal = dir.path().join(".kinolune/state/phone.jsonl");
    let without = {
        let pin = pin_hash(&phone, &kid);
        let db = phone.db();
        db.execute("UPDATE profiles SET pin_hash = NULL", [])
            .unwrap();
        db.execute("UPDATE sync_cloud SET family = 'other:1'", [])
            .unwrap();
        phone.round(&cloud);
        db.execute(
            "UPDATE profiles SET pin_hash = ?2 WHERE sync_id = ?1",
            (&kid, pin),
        )
        .unwrap();
        db.execute("UPDATE sync_cloud SET family = 'fam:1'", [])
            .unwrap();
        std::fs::read(&journal).unwrap()
    };
    assert_eq!(phone.round(&cloud), 1, "only the profile with a PIN");
    assert!(std::fs::read(&journal).unwrap().starts_with(&without));
    assert_eq!(phone.round(&cloud), 0, "and once");

    let tv = Device::joining("tv");
    tv.round(&cloud);
    assert_eq!(pin_hash(&tv, &kid), pin_hash(&phone, &kid));
    assert!(pin_hash(&tv, &kid).is_some());
}
