// SPDX-License-Identifier: MPL-2.0
//! SUB-043: a source removed on one device leaves the others, also when the
//! devices met only through a folder on that very source, and also when a
//! hub took the news before a device that was away came back.

#[path = "support/family.rs"]
mod family;

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use pa_catalog::{Catalog, Connector, Error, Source};
use pa_secrets::{MemoryStore, SecretString};
use pa_sources::{NewSource, SourceKind, SourceManager, SourceSync, SourceUpdate};
use pa_vfs::{LocalFs, Vfs};

/// Every share is a folder here, named like the share.
#[derive(Debug)]
struct Shares {
    root: PathBuf,
    /// The server is switched off: a request hangs.
    hangs: Arc<AtomicBool>,
}

impl Connector for Shares {
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        let share = source.uri.trim_end_matches('/').rsplit('/').next();
        if self.hangs.load(Ordering::Acquire) {
            std::thread::sleep(Duration::from_secs(3));
            return Err(Error::NotFound("the server is off".into()));
        }
        let root = self.root.join(share.unwrap_or_default());
        Ok(Arc::new(LocalFs::new(root)?))
    }
}

struct Device {
    id: &'static str,
    catalog: Arc<Catalog>,
    sources: Arc<SourceManager>,
    hangs: Arc<AtomicBool>,
    _dir: tempfile::TempDir,
}

fn device(id: &'static str, nas: &Path) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let catalog = Arc::new(Catalog::open(&db).unwrap());
    let sources = Arc::new(SourceManager::open(&db, Arc::new(MemoryStore::new())).unwrap());
    let hangs = Arc::new(AtomicBool::new(false));
    catalog.set_connector(Arc::new(Shares {
        root: nas.to_owned(),
        hangs: Arc::clone(&hangs),
    }));
    catalog
        .set_seal_key(Some(pa_sync::seal::SealKey::new("fam", 1, &[7; 32])))
        .unwrap();
    catalog.enable_sync(id).unwrap();
    Device {
        id,
        catalog,
        sources,
        hangs,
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
        let trust = family::family_trust(self.id);
        self.catalog
            .leave_source_within(id, trust, Duration::from_millis(1500))
            .unwrap();
        self.remove_without_a_word(id);
    }

    /// As the app did it before SUB-043.
    fn remove_without_a_word(&self, id: i64) {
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

/// Everything the devices have for each other goes over, as at home.
fn meet(devices: &[&Device]) {
    for _ in 0..20 {
        let mut any = false;
        for from in devices {
            for op in from.catalog.pending_ops(4096).unwrap() {
                any = true;
                for to in devices.iter().filter(|to| to.id != from.id) {
                    to.catalog.apply_remote(&op).unwrap();
                }
                from.catalog.ack_op(op.op_id).unwrap();
            }
        }
        if !any {
            return;
        }
    }
    panic!("they never come to rest");
}

fn rounds(devices: &[&Device]) {
    for _ in 0..3 {
        devices.iter().for_each(|d| d.round());
    }
}

const NONE: [&str; 0] = [];

#[test]
fn the_word_is_written_before_the_way_goes() {
    let nas = shares(&["films"]);
    let (pc, laptop, share) = pair(nas.path());
    pc.remove(share);
    rounds(&[&pc, &laptop]);
    assert_eq!(pc.names(), NONE);
    assert_eq!(laptop.names(), NONE);
}

/// The cause: without the last word the folder never tells. If this fails,
/// the test above proves nothing any more.
#[test]
fn without_the_word_the_laptop_never_hears_of_it() {
    let nas = shares(&["films"]);
    let (pc, laptop, share) = pair(nas.path());
    pc.remove_without_a_word(share);
    rounds(&[&pc, &laptop]);
    assert_eq!(pc.names(), NONE);
    assert_eq!(laptop.names(), ["Our films"]);
}

#[test]
fn a_removal_a_hub_took_is_part_of_the_state() {
    let nas = shares(&["films"]);
    let (pc, laptop, share) = pair(nas.path());
    pc.remove(share);
    // A hub took it and was switched off before the laptop came.
    for op in pc.catalog.pending_ops(512).unwrap() {
        pc.catalog.ack_op(op.op_id).unwrap();
    }
    // What a device linked for the first time, or one that lost data, gets.
    pc.catalog.restate().unwrap();
    for op in pc.catalog.pending_ops(4096).unwrap() {
        laptop.catalog.apply_remote(&op).unwrap();
    }
    assert_eq!(laptop.names(), NONE);
}

/// The server is off: the removal does not wait for it, and the next folder
/// tells the others.
#[test]
fn a_server_that_is_off_does_not_stop_the_removal() {
    let nas = shares(&["films", "music"]);
    let (pc, laptop, share) = pair(nas.path());
    pc.hangs.store(true, Ordering::Release);
    let began = Instant::now();
    pc.remove(share);
    assert!(
        began.elapsed() < Duration::from_millis(2900),
        "waited it out"
    );
    assert_eq!(pc.names(), NONE);
    pc.hangs.store(false, Ordering::Release);
    rounds(&[&pc, &laptop]);
    assert_eq!(laptop.names(), ["Our films"], "nobody could tell it yet");
    // Both have another share: the folder moves there.
    pc.add("music", SourceSync::Settings);
    laptop.add("music", SourceSync::Settings);
    let films = laptop.sources.list().unwrap().remove(0);
    laptop
        .catalog
        .set_folder_sync(
            laptop.sources.list().unwrap().last().map(|s| s.id),
            laptop.id,
        )
        .unwrap();
    assert_eq!(films.name, "Our films");
    rounds(&[&pc, &laptop]);
    assert_eq!(laptop.names(), ["music"]);
    assert_eq!(pc.names(), ["music"]);
}

/// The owner's laptop when it was alone: it joins with the share the family
/// has removed. The share does not come back, and stays on the laptop until
/// the user decides.
#[test]
fn a_removed_share_does_not_come_back_with_a_device_that_joins() {
    let nas = shares(&["films"]);
    let (pc, tv, laptop) = (
        device("kpc", nas.path()),
        device("tv", nas.path()),
        device("laptop", nas.path()),
    );
    let there = laptop.add("films", SourceSync::Settings);
    let share = pc.add("films", SourceSync::Settings);
    std::thread::sleep(Duration::from_millis(5));
    meet(&[&pc, &tv]);
    assert_eq!(tv.names(), ["films"]);
    pc.remove(share);
    meet(&[&pc, &tv]);
    assert_eq!(tv.names(), NONE);
    // The laptop is let in: the whole state of each goes to the others.
    pc.catalog.restate().unwrap();
    laptop.catalog.restate().unwrap();
    meet(&[&pc, &tv, &laptop]);
    assert_eq!(pc.names(), NONE);
    assert_eq!(tv.names(), NONE);
    assert_eq!(laptop.names(), ["films"], "not removed without a word");
    assert_eq!(
        laptop.catalog.sources_left_here().unwrap(),
        [(there, "films".to_owned())]
    );
    // Letting another device in later does not send it out again.
    assert_eq!(laptop.catalog.share_sources().unwrap(), 0);
    laptop.catalog.keep_source_here(there).unwrap();
    assert!(laptop.catalog.sources_left_here().unwrap().is_empty());
    meet(&[&pc, &tv, &laptop]);
    assert_eq!(pc.names(), NONE);
}

#[test]
fn a_share_added_again_after_the_removal_goes_to_everybody() {
    let nas = shares(&["films"]);
    let (pc, tv) = (device("kpc", nas.path()), device("tv", nas.path()));
    let share = pc.add("films", SourceSync::Settings);
    meet(&[&pc, &tv]);
    std::thread::sleep(Duration::from_millis(5));
    pc.remove(share);
    meet(&[&pc, &tv]);
    assert_eq!(tv.names(), NONE);
    std::thread::sleep(Duration::from_millis(5));
    tv.add("films", SourceSync::Settings);
    meet(&[&pc, &tv]);
    assert_eq!(pc.names(), ["films"]);
    assert!(pc.catalog.sources_left_here().unwrap().is_empty());
}

/// Removed and added again in the family, then a laptop joins that had the
/// share all the time: it is the family's source, not one left behind.
#[test]
fn a_share_the_family_took_back_is_shared_with_a_device_that_joins() {
    let nas = shares(&["films"]);
    let (pc, laptop) = (device("kpc", nas.path()), device("laptop", nas.path()));
    laptop.add("films", SourceSync::Settings);
    let share = pc.add("films", SourceSync::Settings);
    std::thread::sleep(Duration::from_millis(5));
    pc.remove(share);
    std::thread::sleep(Duration::from_millis(5));
    let again = pc.add("films", SourceSync::Settings);
    pc.catalog.restate().unwrap();
    laptop.catalog.restate().unwrap();
    meet(&[&pc, &laptop]);
    assert_eq!(pc.names(), ["films"]);
    assert_eq!(laptop.names(), ["films"]);
    assert!(laptop.catalog.sources_left_here().unwrap().is_empty());
    // One source: a change on one device is a change on the other.
    let renamed = SourceUpdate {
        name: Some("Our films".into()),
        ..SourceUpdate::default()
    };
    pc.sources.update(again, renamed).unwrap();
    pc.catalog.sync_sources().unwrap();
    meet(&[&pc, &laptop]);
    assert_eq!(laptop.names(), ["Our films"]);
}

/// Another account of the same share is another source.
#[test]
fn the_removal_of_one_account_leaves_the_other() {
    let nas = shares(&["films"]);
    let (pc, tv) = (device("kpc", nas.path()), device("tv", nas.path()));
    let share = pc.add("films", SourceSync::Settings);
    let mut anna = NewSource::new(SourceKind::Smb, "Anna", "smb://nas.local/films")
        .with_login("anna", SecretString::new("test-only"));
    anna.sync = SourceSync::Settings;
    pc.sources.create(anna).unwrap();
    pc.catalog.sync_sources().unwrap();
    meet(&[&pc, &tv]);
    assert_eq!(tv.names(), ["Anna", "films"]);
    std::thread::sleep(Duration::from_millis(5));
    pc.remove(share);
    meet(&[&pc, &tv]);
    assert_eq!(pc.names(), ["Anna"]);
    assert_eq!(tv.names(), ["Anna"]);
    assert!(tv.catalog.sources_left_here().unwrap().is_empty());
}

/// The same share typed in on three devices that already sync is one source
/// on each, whoever hears first, and its removal reaches all of them.
#[test]
fn one_share_is_one_source() {
    let nas = shares(&["films"]);
    let all = [
        device("kpc", nas.path()),
        device("tv", nas.path()),
        device("laptop", nas.path()),
    ];
    let all: Vec<&Device> = all.iter().collect();
    for d in &all {
        d.add("films", SourceSync::Settings);
    }
    meet(&all);
    for d in &all {
        assert_eq!(d.names(), ["films"], "{}", d.id);
        assert!(d.catalog.sources_left_here().unwrap().is_empty());
    }
    std::thread::sleep(Duration::from_millis(5));
    all[2].remove(all[2].sources.list().unwrap()[0].id);
    meet(&all);
    for d in &all {
        assert_eq!(d.names(), NONE, "{}", d.id);
    }
}
