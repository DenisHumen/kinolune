// SPDX-License-Identifier: MPL-2.0
//! SUB-043: a source removed on one device leaves the others, also when the
//! devices met only through a folder on that very source, and also when a
//! hub took the news before a device that was away came back.
//!
//! Ignored until SUB-043 step 1 (docs/tasks/SUB/SUB-043.md).

#[path = "support/family.rs"]
mod family;

use std::path::{Path, PathBuf};
use std::sync::Arc;

use pa_catalog::{Catalog, Connector, Error, Source};
use pa_secrets::{MemoryStore, SecretString};
use pa_sources::{NewSource, SourceKind, SourceManager, SourceSync, SourceUpdate};
use pa_vfs::{LocalFs, Vfs};

/// Every share is a folder here, named like the share.
#[derive(Debug)]
struct Shares(PathBuf);

impl Connector for Shares {
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        let share = source.uri.trim_end_matches('/').rsplit('/').next();
        let root = self.0.join(share.unwrap_or_default());
        Ok(Arc::new(LocalFs::new(root)?))
    }
}

struct Device {
    id: &'static str,
    catalog: Arc<Catalog>,
    sources: Arc<SourceManager>,
    _dir: tempfile::TempDir,
}

fn device(id: &'static str, nas: &Path) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let catalog = Arc::new(Catalog::open(&db).unwrap());
    let sources = Arc::new(SourceManager::open(&db, Arc::new(MemoryStore::new())).unwrap());
    catalog.set_connector(Arc::new(Shares(nas.to_owned())));
    catalog.enable_sync(id).unwrap();
    Device {
        id,
        catalog,
        sources,
        _dir: dir,
    }
}

impl Device {
    fn add(&self, share: &str, sync: SourceSync) -> i64 {
        let mut new = NewSource::new(SourceKind::Smb, share, format!("smb://nas.local/{share}"))
            .with_login("user", SecretString::new("test-only"));
        new.sync = sync;
        let id = self.sources.create(new).unwrap().id;
        self.catalog.sync_sources().unwrap();
        id
    }

    /// As the app does it (`CoreSources::delete`).
    fn remove(&self, id: i64) {
        self.sources.delete(id).unwrap();
        self.catalog.sync_sources().unwrap();
    }

    fn round(&self) {
        self.catalog
            .run_folder_sync(self.id, family::trust(self.id))
            .unwrap();
    }

    fn names(&self) -> Vec<String> {
        let mut names: Vec<String> = self
            .sources
            .list()
            .unwrap()
            .into_iter()
            .map(|s| s.name)
            .collect();
        names.sort();
        names
    }
}

fn shares(names: &[&str]) -> tempfile::TempDir {
    let nas = tempfile::tempdir().unwrap();
    for name in names {
        std::fs::create_dir(nas.path().join(name)).unwrap();
    }
    nas
}

/// The PC and the laptop with the same share, in step through its folder:
/// what the PC changes in the source reaches the laptop.
fn pair(nas: &Path) -> (Device, Device, i64) {
    let (pc, laptop) = (device("kpc", nas), device("laptop", nas));
    let share = pc.add("films", SourceSync::Settings);
    // Typed in by hand before the devices met: the op of the PC takes it.
    laptop.add("films", SourceSync::Off);
    let rounds = || {
        for _ in 0..3 {
            pc.round();
            laptop.round();
        }
    };
    rounds();
    let renamed = SourceUpdate {
        name: Some("Our films".into()),
        ..SourceUpdate::default()
    };
    pc.sources.update(share, renamed).unwrap();
    pc.catalog.sync_sources().unwrap();
    rounds();
    assert_eq!(laptop.names(), ["Our films"], "they do not sync at all");
    (pc, laptop, share)
}

#[test]
#[ignore = "SUB-043 step 1: the way goes before the word"]
fn the_word_is_written_before_the_way_goes() {
    let nas = shares(&["films"]);
    let (pc, laptop, share) = pair(nas.path());
    pc.remove(share);
    for _ in 0..3 {
        pc.round();
        laptop.round();
    }
    assert_eq!(pc.names(), Vec::<String>::new());
    assert_eq!(laptop.names(), Vec::<String>::new());
}

#[test]
#[ignore = "SUB-043 step 1: a removal is not part of the state"]
fn a_removal_a_hub_took_is_part_of_the_state() {
    let nas = shares(&["films"]);
    let (pc, laptop, share) = pair(nas.path());
    pc.remove(share);
    // A hub took it and was switched off before the laptop came.
    for op in pc.catalog.pending_ops(512).unwrap() {
        pc.catalog.ack_op(op.op_id).unwrap();
    }
    // What a device linked for the first time, or one that lost data, gets.
    pc.catalog
        .set_seal_key(Some(pa_sync::seal::SealKey::new("fam", 1, &[7; 32])))
        .unwrap();
    pc.catalog.restate().unwrap();
    for op in pc.catalog.pending_ops(4096).unwrap() {
        laptop.catalog.apply_remote(&op).unwrap();
    }
    assert_eq!(laptop.names(), Vec::<String>::new());
}
