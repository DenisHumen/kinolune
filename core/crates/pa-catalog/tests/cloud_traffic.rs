// SPDX-License-Identifier: MPL-2.0
//! BUG-246: what cloud sync costs in requests. Real libraries and the real
//! storage client over HTTP against a fake of the sync API that counts; only
//! the clock of the apps is simulated, with the pace of the Flutter app's
//! `CloudSyncController`.

#[path = "support/family.rs"]
mod family;
#[path = "support/sync_api.rs"]
mod sync_api;

use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};

use pa_catalog::cloud_rounds::{CloudAccess, CloudRounds};
use pa_catalog::pa_sync::folder::{CloudPeer, FolderPeer, FolderTrust};
use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::{Catalog, CloudSyncStatus, ProfileSettings};
use pa_secrets::{MemoryStore, SecretStore};
use pa_sources::device_key;
use sync_api::FakeApi;

/// The account's requests in any minute with three open devices, one of them
/// playing. Our own budget, far from anything a server may object to.
const BUDGET: usize = 150;
/// The pace of the app (`gap` and `settle` of `CloudSyncController`).
const GAP: u64 = 1_500;
const SETTLE: u64 = 300;
/// From the end of a round to the others being told, and to their round.
const TOLD: u64 = 200;
/// A server of several parts may look for the writes of its other parts only
/// this often: the others are told at its next look.
const LOOKS: u64 = 1_000;

/// When a device is told of a write made at `now`.
type Tell = fn(u64) -> u64;

fn at_once(now: u64) -> u64 {
    now + TOLD
}

struct Peer(&'static str);

/// The family's keys of the test, owned.
struct Keys(&'static dyn FolderTrust);

impl FolderTrust for Keys {
    fn device_id(&self) -> &str {
        self.0.device_id()
    }
    fn sign(&self, text: &str) -> String {
        self.0.sign(text)
    }
    fn check_device(&self, device: &str) -> Result<(), pa_catalog::pa_sync::folder::Refusal> {
        self.0.check_device(device)
    }
    fn verify(
        &self,
        device: &str,
        text: &str,
        sig: &str,
    ) -> Result<(), pa_catalog::pa_sync::folder::Refusal> {
        self.0.verify(device, text, sig)
    }
}

impl FolderPeer for Peer {
    fn device_id(&self) -> &str {
        self.0
    }
    fn folder_trust(&self) -> Option<Box<dyn FolderTrust>> {
        Some(Box::new(Keys(family::trust(self.0)?)))
    }
    fn library_changed(&self) {}
}

impl CloudPeer for Peer {
    fn cloud_pending(&self) {}
    fn family_mail(&self) -> Result<Option<(String, String)>, String> {
        Ok(None)
    }
    fn take_family_mail(&self, _: &str) -> Result<bool, String> {
        Ok(false)
    }
}

struct Device {
    peer: Arc<Peer>,
    catalog: Arc<Catalog>,
    rounds: CloudRounds,
    store: Arc<dyn SecretStore>,
    _dir: tempfile::TempDir,
}

impl Device {
    fn new(id: &'static str, media: &std::path::Path) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let catalog = Arc::new(Catalog::open(dir.path().join("library.db")).unwrap());
        catalog
            .add_source(None, "local", "Films", media.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &pa_scanner::CancelToken::new(), &mut |_| {})
            .unwrap();
        catalog.set_cloud_sync(true, id).unwrap();
        catalog
            .set_seal_key(Some(SealKey::new("fam", 1, &[3; 32])))
            .unwrap();
        let peer = Arc::new(Peer(id));
        let store: Arc<dyn SecretStore> = Arc::new(MemoryStore::new());
        device_key::ensure(store.as_ref(), "account").unwrap();
        Self {
            rounds: CloudRounds::start(&catalog, &peer),
            peer,
            catalog,
            store,
            _dir: dir,
        }
    }

    fn round(&self, api: &FakeApi, heard: Option<i64>) -> CloudSyncStatus {
        let access = CloudAccess {
            base_url: api.base.clone(),
            account_id: "account".into(),
            // The fake knows a device by its token.
            service_token: self.peer.0.into(),
            store: Arc::clone(&self.store),
            heard,
        };
        self.rounds
            .round(&self.catalog, &*self.peer, access)
            .unwrap()
    }

    fn position(&self) -> i64 {
        let film = self.catalog.movies().unwrap()[0].id;
        let at = self.catalog.progress(film).unwrap();
        at.map_or(0, |p| p.position_ms)
    }
}

fn save(catalog: &Catalog, position: i64) {
    // Later than the one before, also on a coarse clock.
    static LAST: AtomicI64 = AtomicI64::new(0);
    let now = device_key::now_ms();
    let now = LAST.fetch_max(now, Ordering::SeqCst).max(now - 1) + 1;
    LAST.fetch_max(now, Ordering::SeqCst);
    let film = catalog.movies().unwrap()[0].id;
    catalog
        .save_progress(film, position, 8_160_000, now, false)
        .unwrap();
}

fn film() -> tempfile::TempDir {
    let media = tempfile::tempdir().unwrap();
    let path = media.path().join("Movies/The Matrix 1999.mkv");
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(2))
        .collect();
    std::fs::write(&path, data).unwrap();
    media
}

/// Changes made while a round runs wait for the next one: a round writes the
/// journal once, however long the changes go on.
#[test]
fn a_round_writes_its_journal_once() {
    let media = film();
    let api = FakeApi::start();
    let phone = Device::new("phone", media.path());
    phone.round(&api, None);
    save(&phone.catalog, 1_000_000);
    api.take_log();
    // A new position while each write is under way.
    let (catalog, left) = (Arc::clone(&phone.catalog), AtomicI64::new(20));
    api.on_put(move || {
        let n = left.fetch_sub(1, Ordering::SeqCst);
        if n > 0 {
            save(&catalog, 2_000_000 - n * 1_000);
        }
    });
    let status = phone.round(&api, None);
    assert_eq!(status.last_error, None);
    let puts = api.count("PUT");
    assert_eq!(puts, 1, "{:?}", api.take_log());
    // Nothing is lost: it is the next round's.
    assert!(status.pending > 0);
    api.on_put(|| {});
    assert_eq!(phone.round(&api, None).pending, 0);
    let tv = Device::new("tv", media.path());
    tv.round(&api, None);
    assert_eq!(tv.position(), phone.position());
}

/// One device of the simulation: when its next round is due.
struct App {
    device: Device,
    last: Option<u64>,
    due: Option<u64>,
    heard: i64,
}

impl App {
    fn wants(&mut self, now: u64, settle: u64) {
        if self.due.is_none() {
            let paced = self.last.map_or(0, |l| l + GAP);
            self.due = Some((now + settle).max(paced));
        }
    }
}

/// Runs the devices for `ms`: `change` is asked every 10 ms for the first
/// one's new position. Returns the most requests of a minute, the rounds of
/// the first device and the longest wait of a position for each other one.
fn simulate(
    api: &FakeApi,
    apps: &mut [App],
    ms: u64,
    tell: Tell,
    change: impl Fn(u64) -> Option<i64>,
) -> (usize, usize, u64) {
    api.take_log();
    let (mut requests, mut rounds, mut worst) = (Vec::<u64>::new(), 0, 0);
    let mut told: Vec<(u64, usize, i64)> = Vec::new();
    // Positions not seen by device `i` yet.
    let mut waiting: Vec<(u64, usize, i64)> = Vec::new();
    for now in (0..ms).step_by(10) {
        if let Some(position) = change(now) {
            save(&apps[0].device.catalog, position);
            waiting.extend((1..apps.len()).map(|i| (now, i, position)));
            apps[0].wants(now, SETTLE);
        }
        told.retain(|&(at, i, n)| {
            if at <= now {
                apps[i].heard = n;
                apps[i].wants(now, 0);
            }
            at > now
        });
        for i in 0..apps.len() {
            if apps[i].due.is_none_or(|d| d > now) {
                continue;
            }
            (apps[i].due, apps[i].last) = (None, Some(now));
            let before = api.writes();
            let status = apps[i].device.round(api, Some(apps[i].heard));
            assert_eq!(status.last_error, None);
            rounds += usize::from(i == 0);
            requests.extend(vec![now; api.take_log().len()]);
            if api.writes() != before {
                for other in (0..apps.len()).filter(|o| *o != i) {
                    let n = api.others(apps[other].device.peer.0);
                    told.push((tell(now), other, n));
                }
            }
            if i > 0 {
                let at = apps[i].device.position();
                waiting.retain(|&(since, who, position)| {
                    if who == i && position <= at {
                        worst = worst.max(now - since);
                    }
                    who != i || position > at
                });
            }
        }
    }
    let oldest = waiting.iter().map(|w| ms - w.0).max().unwrap_or(0);
    let minute = requests
        .iter()
        .map(|from| {
            let within = |t: &&u64| **t >= *from && **t < from + 60_000;
            requests.iter().filter(within).count()
        })
        .max()
        .unwrap_or(0);
    (minute, rounds, worst.max(oldest))
}

fn household(api: &FakeApi, media: &std::path::Path, ids: &[&'static str]) -> Vec<App> {
    let mut apps: Vec<App> = ids
        .iter()
        .map(|id| App {
            device: Device::new(id, media),
            last: None,
            due: None,
            heard: 0,
        })
        .collect();
    for _ in 0..2 {
        for app in &mut apps {
            assert_eq!(app.device.round(api, None).last_error, None);
        }
    }
    for app in &mut apps {
        app.heard = api.others(app.device.peer.0);
    }
    apps
}

#[test]
fn three_devices_and_a_film_stay_within_the_budget() {
    let media = film();
    let api = FakeApi::start();
    let mut apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
    let (minute, rounds, worst) = simulate(&api, &mut apps, 152_000, at_once, |now| {
        (now % 1_000 == 0 && now < 150_000).then(|| 1_000_000 + i64::try_from(now).unwrap())
    });
    eprintln!("film: {minute} requests a minute, {rounds} rounds, at most {worst} ms");
    assert!(minute <= BUDGET, "{minute} requests a minute");
    assert!(worst <= 2_000, "a position waited {worst} ms");
}

/// The same film when the server tells of a write only at its next look: the
/// price is the same, a position comes up to 2.5 s late instead of 2.
#[test]
fn a_server_that_looks_once_a_second_tells_later() {
    let media = film();
    let looks: [Tell; 3] = [
        |now| (now / LOOKS + 1) * LOOKS,
        |now| ((now + 300) / LOOKS + 1) * LOOKS - 300,
        |now| ((now + 700) / LOOKS + 1) * LOOKS - 700,
    ];
    for tell in looks {
        let api = FakeApi::start();
        let mut apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
        let (minute, rounds, worst) = simulate(&api, &mut apps, 63_000, tell, |now| {
            (now % 1_000 == 0 && now < 60_000).then(|| 1_000_000 + i64::try_from(now).unwrap())
        });
        eprintln!("looks: {minute} requests a minute, {rounds} rounds, at most {worst} ms");
        assert!(minute <= BUDGET, "{minute} requests a minute");
        assert!(worst <= 2_500, "a position waited {worst} ms");
    }
}

#[test]
fn a_hundred_changes_in_a_row_cost_a_few_rounds() {
    let media = film();
    let api = FakeApi::start();
    let mut apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
    let (minute, rounds, worst) = simulate(&api, &mut apps, 6_000, at_once, |now| {
        (now % 20 == 0 && now < 2_000).then(|| 3_000_000 + i64::try_from(now).unwrap())
    });
    eprintln!("burst: {minute} requests, {rounds} rounds, at most {worst} ms");
    assert!(rounds <= 3 && minute <= 20, "{rounds} rounds, {minute}");
    assert!(worst <= 2_000, "a change waited {worst} ms");
}

/// Two devices write at the same moment: a round that looks only where the
/// last change was must not miss the other one.
#[test]
fn nothing_is_missed_when_two_devices_write() {
    let media = film();
    let api = FakeApi::start();
    let apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
    let [phone, tv, laptop] = [&apps[0].device, &apps[1].device, &apps[2].device];
    let round = |d: &Device| {
        let status = d.round(&api, Some(api.others(d.peer.0)));
        assert_eq!(status.last_error, None);
    };
    // The laptop learns that the phone is the one that writes.
    for at in [1, 2] {
        save(&phone.catalog, 1_000_000 * at);
        round(phone);
        round(laptop);
    }
    api.take_log();
    save(&tv.catalog, 3_000_000);
    round(tv);
    let heard = api.others("laptop");
    save(&phone.catalog, 2_500_000);
    round(phone);
    // Told of the TV's write only, but the phone wrote as well by now.
    assert_eq!(laptop.round(&api, Some(heard)).last_error, None);
    round(laptop);
    round(phone);
    round(tv);
    let all = [phone.position(), tv.position(), laptop.position()];
    assert_eq!(all, [2_500_000; 3]);
    // The journals are whole: a clean device reads the same.
    let clean = Device::new("ktv", media.path());
    let status = clean.round(&api, None);
    assert_eq!((status.last_error, status.skipped), (None, 0));
    assert_eq!(clean.position(), 2_500_000);
}

/// Told to wait: not one request before the time is over, changes made here
/// stay in the library and go out after it.
#[test]
fn a_busy_server_is_left_alone_as_long_as_it_says() {
    let media = film();
    let api = FakeApi::start();
    let apps = household(&api, media.path(), &["phone", "tv"]);
    let (phone, tv) = (&apps[0].device, &apps[1].device);
    save(&phone.catalog, 1_000_000);
    api.take_log();
    api.busy(Some("1"));
    let status = phone.round(&api, None);
    assert_eq!(status.last_error.as_deref(), Some("unavailable"));
    let wait = status.retry_after_ms.unwrap();
    assert!((1..=1_000).contains(&wait), "{wait}");
    assert_eq!(api.take_log().len(), 1);
    api.busy(None);
    save(&phone.catalog, 1_100_000);
    assert_eq!(phone.position(), 1_100_000);
    let status = phone.round(&api, None);
    assert_eq!((api.take_log().len(), status.pending), (0, 2));
    std::thread::sleep(std::time::Duration::from_millis(1_050));
    let status = phone.round(&api, None);
    assert_eq!((status.last_error, status.pending), (None, 0));
    assert_eq!(status.retry_after_ms, None);
    tv.round(&api, None);
    assert_eq!(tv.position(), 1_100_000);
}

/// The server lost the journal (or the account was emptied) while the device
/// thought it knew it: the round fails, the next one writes everything anew.
#[test]
fn a_journal_that_is_gone_is_written_again() {
    let media = film();
    let api = FakeApi::start();
    let apps = household(&api, media.path(), &["phone", "tv"]);
    let phone = &apps[0].device;
    save(&phone.catalog, 1_000_000);
    let heard = Some(api.others("phone"));
    phone.round(&api, heard);
    api.forget_files();
    save(&phone.catalog, 1_200_000);
    assert!(phone.round(&api, heard).last_error.is_some());
    assert_eq!(phone.round(&api, heard).last_error, None);
    let clean = Device::new("ktv", media.path());
    clean.round(&api, None);
    assert_eq!(clean.position(), 1_200_000);
}

/// The device that plays rewrites its journal as a snapshot in the middle:
/// the one that only looks at its end must notice and lose nothing.
#[test]
fn a_rewritten_journal_is_read_on() {
    let media = film();
    let api = FakeApi::start();
    let apps = household(&api, media.path(), &["phone", "tv"]);
    let (phone, tv) = (&apps[0].device, &apps[1].device);
    api.take_log();
    let mut position = 1_000_000;
    let mut rewritten = false;
    for _ in 0..16 {
        for _ in 0..100 {
            position += 1_000;
            save(&phone.catalog, position);
        }
        assert_eq!(phone.round(&api, Some(0)).last_error, None);
        assert_eq!(tv.round(&api, Some(api.others("tv"))).last_error, None);
        assert_eq!(tv.position(), position);
        let log = api.take_log();
        rewritten |= log.iter().any(|l| l.contains(".part&offset=0"));
    }
    assert!(rewritten, "the journal was not rewritten in this test");
}

/// The server lost the journal and it is written anew: with what waited it is
/// longer than the old one. The number grows by one, as for an append, but
/// the start is new too and must be read.
#[test]
fn a_longer_journal_written_anew_is_no_append() {
    let media = film();
    let api = FakeApi::start();
    let apps = household(&api, media.path(), &["phone", "tv"]);
    let (phone, tv) = (&apps[0].device, &apps[1].device);
    // The TV learns that the phone is the one that writes.
    for at in [1, 2, 3] {
        save(&phone.catalog, 1_000_000 * at);
        phone.round(&api, Some(0));
        tv.round(&api, Some(api.others("tv")));
    }
    assert_eq!(tv.position(), 3_000_000);
    save(&phone.catalog, 4_000_000);
    for i in 0..20 {
        let profile = ProfileSettings {
            name: format!("P{i}"),
            ..ProfileSettings::default()
        };
        phone.catalog.create_profile(&profile, None).unwrap();
    }
    let heard = api.others("tv");
    api.forget_files();
    assert_eq!(phone.round(&api, None).last_error, None);
    assert_eq!(api.others("tv"), heard + 1);
    let status = tv.round(&api, Some(heard + 1));
    assert_eq!((status.last_error, status.skipped), (None, 0));
    assert_eq!(tv.position(), 4_000_000);
}
