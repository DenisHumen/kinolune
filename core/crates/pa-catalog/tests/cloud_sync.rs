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
