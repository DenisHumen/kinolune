// SPDX-License-Identifier: MPL-2.0
//! BUG-246: what cloud sync costs in requests. Real libraries and the real
//! storage client over HTTP against a fake of the sync API that counts; only
//! the clock of the apps is simulated, with the pace of the Flutter app's
//! `CloudSyncController`. SYNC-025: the same against a server that names the
//! files the others changed (`names`) and against one that does not.

#[path = "support/family.rs"]
mod family;
// Shared with the tests of the account.
#[allow(dead_code)]
#[path = "support/sync_api.rs"]
mod sync_api;

use std::cell::Cell;
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, AtomicUsize, Ordering};

use pa_catalog::cloud_rounds::{Changed, CloudAccess, CloudRounds};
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

/// The id, and how often it heard that the library changed.
struct Peer(&'static str, AtomicUsize);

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
    fn library_changed(&self) {
        self.1.fetch_add(1, Ordering::SeqCst);
    }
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
    /// The last number it was told ([`Device::hear`]).
    told: Cell<Option<i64>>,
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
        let peer = Arc::new(Peer(id, AtomicUsize::new(0)));
        let store: Arc<dyn SecretStore> = Arc::new(MemoryStore::new());
        device_key::ensure(store.as_ref(), "account").unwrap();
        Self {
            rounds: CloudRounds::start(&catalog, &peer),
            peer,
            catalog,
            store,
            told: Cell::new(None),
            _dir: dir,
        }
    }

    fn round(&self, api: &FakeApi, heard: Option<i64>) -> CloudSyncStatus {
        self.round_for(api, heard, None)
    }

    /// A round for the number the server tells now; `names`: with the files
    /// written since the number before.
    fn hear(&self, api: &FakeApi, names: bool) -> CloudSyncStatus {
        let n = api.others(self.peer.0);
        let since = self.told.replace(Some(n)).filter(|s| names && *s < n);
        let changed = since.and_then(|s| api.changed(self.peer.0, s));
        self.round_for(api, Some(n), changed)
    }

    fn round_for(
        &self,
        api: &FakeApi,
        heard: Option<i64>,
        changed: Option<Changed>,
    ) -> CloudSyncStatus {
        let access = CloudAccess {
            base_url: api.base.clone(),
            account_id: "account".into(),
            // The fake knows a device by its token.
            service_token: self.peer.0.into(),
            store: Arc::clone(&self.store),
            heard,
            changed,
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
    /// What was named up to `heard` and not read yet.
    changed: Option<Changed>,
}

impl App {
    fn wants(&mut self, now: u64, settle: u64) {
        if self.due.is_none() {
            let paced = self.last.map_or(0, |l| l + GAP);
            self.due = Some((now + settle).max(paced));
        }
    }

    /// An event of the stream, as `CloudSyncController` takes it.
    fn event(&mut self, n: i64, changed: Option<Changed>) {
        self.changed = match (self.changed.take(), changed) {
            (Some(mut had), Some(new)) if new.since == self.heard => {
                had.files
                    .retain(|f| new.files.iter().all(|g| g.path != f.path));
                had.files.extend(new.files);
                Some(had)
            }
            (_, new) => new,
        };
        self.heard = n;
    }
}

/// What a simulation took.
struct Cost {
    /// The most requests of a minute.
    minute: usize,
    /// How often the folder was listed.
    lists: usize,
    /// Rounds of the first device.
    rounds: usize,
    /// The longest wait of a position for another device, in ms.
    worst: u64,
}

/// Runs the devices for `ms`: `change` is asked every 10 ms who has a new
/// position (positions only grow).
fn simulate(
    api: &FakeApi,
    apps: &mut [App],
    ms: u64,
    tell: Tell,
    names: bool,
    change: impl Fn(u64) -> Option<(usize, i64)>,
) -> Cost {
    api.take_log();
    let (mut requests, mut lists, mut rounds, mut worst) = (Vec::<u64>::new(), 0, 0, 0);
    let mut told: Vec<(u64, usize, i64, Option<Changed>)> = Vec::new();
    // The last number sent to each.
    let mut sent: Vec<i64> = apps.iter().map(|a| a.heard).collect();
    // Positions not seen by device `i` yet.
    let mut waiting: Vec<(u64, usize, i64)> = Vec::new();
    for now in (0..ms).step_by(10) {
        if let Some((who, position)) = change(now) {
            save(&apps[who].device.catalog, position);
            let others = (0..apps.len()).filter(|i| *i != who);
            waiting.extend(others.map(|i| (now, i, position)));
            apps[who].wants(now, SETTLE);
        }
        told.retain_mut(|(at, i, n, changed)| {
            if *at <= now {
                apps[*i].event(*n, changed.take());
                apps[*i].wants(now, 0);
            }
            *at > now
        });
        for i in 0..apps.len() {
            if apps[i].due.is_none_or(|d| d > now) {
                continue;
            }
            (apps[i].due, apps[i].last) = (None, Some(now));
            let before = api.writes();
            let changed = apps[i].changed.take();
            let status = apps[i].device.round_for(api, Some(apps[i].heard), changed);
            assert_eq!(status.last_error, None);
            rounds += usize::from(i == 0);
            let log = api.take_log();
            lists += log.iter().filter(|l| l.contains("/v1/sync/files?")).count();
            requests.extend(vec![now; log.len()]);
            if api.writes() != before {
                for other in (0..apps.len()).filter(|o| *o != i) {
                    let id = apps[other].device.peer.0;
                    let n = api.others(id);
                    let since = std::mem::replace(&mut sent[other], n);
                    let changed = names.then(|| api.changed(id, since)).flatten();
                    told.push((tell(now), other, n, changed));
                }
            }
            let at = apps[i].device.position();
            waiting.retain(|&(since, who, position)| {
                if who == i && position <= at {
                    worst = worst.max(now - since);
                }
                who != i || position > at
            });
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
    Cost {
        minute,
        lists,
        rounds,
        worst: worst.max(oldest),
    }
}

impl Cost {
    fn print(&self, what: &str) {
        eprintln!(
            "{what}: {} requests a minute, {} lists, {} rounds, at most {} ms",
            self.minute, self.lists, self.rounds, self.worst
        );
    }
}

fn household(api: &FakeApi, media: &std::path::Path, ids: &[&'static str]) -> Vec<App> {
    let mut apps: Vec<App> = ids
        .iter()
        .map(|id| App {
            device: Device::new(id, media),
            last: None,
            due: None,
            heard: 0,
            changed: None,
        })
        .collect();
    for _ in 0..2 {
        for app in &mut apps {
            assert_eq!(app.device.round(api, None).last_error, None);
        }
    }
    for app in &mut apps {
        app.heard = api.others(app.device.peer.0);
        app.device.told.set(Some(app.heard));
    }
    apps
}

#[test]
fn three_devices_and_a_film_stay_within_the_budget() {
    let media = film();
    for names in [false, true] {
        let api = FakeApi::start();
        let mut apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
        let cost = simulate(&api, &mut apps, 152_000, at_once, names, |now| {
            (now % 1_000 == 0 && now < 150_000).then(|| (0, at(now)))
        });
        cost.print(&format!("film, names {names}"));
        let Cost { minute, worst, .. } = cost;
        assert!(minute <= BUDGET, "{minute} requests a minute");
        assert!(worst <= 2_000, "a position waited {worst} ms");
    }
}

/// SYNC-025: films on two devices, a third one open. Without the names every
/// round of a device that heard of two writes lists the folder.
#[test]
fn two_films_at_once_list_nothing_when_the_files_are_named() {
    let media = film();
    let mut minutes = Vec::new();
    for names in [false, true] {
        let api = FakeApi::start();
        let mut apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
        let cost = simulate(&api, &mut apps, 122_000, at_once, names, |now| {
            let who = usize::from(now % 1_000 == 500);
            (now % 500 == 0 && now < 120_000).then(|| (who, at(now)))
        });
        cost.print(&format!("two films, names {names}"));
        // Who reads writes as well, so its next round may be a gap away.
        assert!(cost.worst <= 3_000, "a position waited {} ms", cost.worst);
        if names {
            // Each one's first round: it does not know the folder yet.
            assert!(cost.lists <= 3, "{} lists", cost.lists);
        }
        minutes.push(cost.minute);
    }
    assert!(minutes[1] < minutes[0], "{minutes:?}");
}

/// A position that grows with the time.
fn at(now: u64) -> i64 {
    1_000_000 + i64::try_from(now).unwrap()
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
        let cost = simulate(&api, &mut apps, 63_000, tell, false, |now| {
            (now % 1_000 == 0 && now < 60_000).then(|| (0, at(now)))
        });
        cost.print("looks");
        let Cost { minute, worst, .. } = cost;
        assert!(minute <= BUDGET, "{minute} requests a minute");
        assert!(worst <= 2_500, "a position waited {worst} ms");
    }
}

#[test]
fn a_hundred_changes_in_a_row_cost_a_few_rounds() {
    let media = film();
    let api = FakeApi::start();
    let mut apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
    let cost = simulate(&api, &mut apps, 6_000, at_once, true, |now| {
        (now % 20 == 0 && now < 2_000).then(|| (0, at(now)))
    });
    cost.print("burst");
    let Cost {
        minute,
        rounds,
        worst,
        ..
    } = cost;
    assert!(rounds <= 3 && minute <= 20, "{rounds} rounds, {minute}");
    assert!(worst <= 2_000, "a change waited {worst} ms");
}

/// Two devices write at the same moment: a round that looks only where the
/// last change was must not miss the other one.
#[test]
fn nothing_is_missed_when_two_devices_write() {
    two_devices_write(false);
    two_devices_write(true);
}

fn two_devices_write(names: bool) {
    let media = film();
    let api = FakeApi::start();
    let apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
    let [phone, tv, laptop] = [&apps[0].device, &apps[1].device, &apps[2].device];
    let round = |d: &Device| {
        assert_eq!(d.hear(&api, names).last_error, None);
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
    let since = laptop.told.replace(Some(heard)).unwrap();
    let changed = names.then(|| api.changed("laptop", since)).flatten();
    save(&phone.catalog, 2_500_000);
    round(phone);
    // Told of the TV's write only, but the phone wrote as well by now.
    let status = laptop.round_for(&api, Some(heard), changed);
    assert_eq!(status.last_error, None);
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

/// SYNC-025: a number without names makes the laptop guess, and the guess is
/// wrong. The next event names only what came after that number: it must not
/// hide what the guess missed.
#[test]
fn a_wrong_guess_is_made_good_by_the_next_event() {
    // With a round of its own in between, which looks at nothing anew.
    for own_round in [false, true] {
        for names in [false, true] {
            let media = film();
            let api = FakeApi::start();
            let apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
            let [phone, tv, laptop] = [&apps[0].device, &apps[1].device, &apps[2].device];
            let ok = |s: CloudSyncStatus| assert_eq!(s.last_error, None);
            // The laptop learns that the phone is the one that writes.
            for at in [1, 2] {
                save(&phone.catalog, 1_000_000 * at);
                ok(phone.round(&api, None));
                ok(laptop.hear(&api, true));
            }
            let guest = ProfileSettings {
                name: "Guests".to_owned(),
                ..ProfileSettings::default()
            };
            tv.catalog.create_profile(&guest, None).unwrap();
            ok(tv.round(&api, None));
            let first = api.others("laptop");
            save(&phone.catalog, 2_500_000);
            ok(phone.round(&api, None));
            let second = api.others("laptop");
            assert_eq!(second, first + 1);
            let guests = || {
                let all = laptop.catalog.profiles().unwrap();
                all.iter().filter(|p| p.name == "Guests").count()
            };
            let lists = || {
                let log = api.take_log();
                log.iter().filter(|l| l.contains("/v1/sync/files?")).count()
            };
            lists();
            ok(laptop.round_for(&api, Some(first), None));
            assert_eq!((lists(), guests()), (0, 0), "it was to guess wrong");
            if own_round {
                ok(laptop.round_for(&api, Some(first), None));
                assert_eq!(lists(), 0);
            }
            let changed = names.then(|| api.changed("laptop", first)).flatten();
            ok(laptop.round_for(&api, Some(second), changed));
            assert_eq!((lists(), guests()), (1, 1), "names {names}");
            assert_eq!(laptop.position(), 2_500_000);
            // Certain again: the next names are enough.
            save(&phone.catalog, 2_600_000);
            ok(phone.round(&api, None));
            lists();
            let changed = api.changed("laptop", second);
            ok(laptop.round_for(&api, Some(second + 1), changed));
            assert_eq!((lists(), laptop.position()), (0, 2_600_000));
        }
    }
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
    rewritten_journal(false);
    rewritten_journal(true);
}

fn rewritten_journal(names: bool) {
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
        assert_eq!(tv.hear(&api, names).last_error, None);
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
    longer_journal(false);
    longer_journal(true);
}

fn longer_journal(names: bool) {
    let media = film();
    let api = FakeApi::start();
    let apps = household(&api, media.path(), &["phone", "tv"]);
    let (phone, tv) = (&apps[0].device, &apps[1].device);
    // The TV learns that the phone is the one that writes.
    for at in [1, 2, 3] {
        save(&phone.catalog, 1_000_000 * at);
        phone.round(&api, Some(0));
        tv.hear(&api, names);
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
    let status = tv.hear(&api, names);
    assert_eq!((status.last_error, status.skipped), (None, 0));
    assert_eq!(tv.position(), 4_000_000);
}

/// SYNC-025: names count only when they go on from what the device knows.
#[test]
fn a_gap_in_the_names_lists_the_folder() {
    let media = film();
    let api = FakeApi::start();
    let apps = household(&api, media.path(), &["phone", "tv", "laptop"]);
    let [phone, tv, laptop] = [&apps[0].device, &apps[1].device, &apps[2].device];
    let lists = || {
        let log = api.take_log();
        log.iter().filter(|l| l.contains("/v1/sync/files?")).count()
    };
    tv.hear(&api, true);
    lists();
    // Named from where the TV is: no list, one read.
    save(&phone.catalog, 1_100_000);
    phone.round(&api, None);
    api.take_log();
    assert_eq!(tv.hear(&api, true).last_error, None);
    let log = api.take_log();
    assert!(log.len() == 1 && log[0].contains("/file?"), "{log:?}");
    assert_eq!(tv.position(), 1_100_000);

    // The event about the phone is lost, the next one names the laptop only.
    save(&phone.catalog, 1_200_000);
    phone.round(&api, None);
    let missed = api.others("tv");
    laptop.round(&api, None);
    let name = "Guests".to_owned();
    let profile = ProfileSettings {
        name,
        ..ProfileSettings::default()
    };
    laptop.catalog.create_profile(&profile, None).unwrap();
    laptop.round(&api, None);
    let (n, changed) = (api.others("tv"), api.changed("tv", missed));
    assert!(changed.is_some() && n > missed);
    lists();
    assert_eq!(tv.round_for(&api, Some(n), changed).last_error, None);
    assert_eq!(lists(), 1);
    assert_eq!(tv.position(), 1_200_000);

    // Named from before the last round: what is known already costs nothing.
    let early = api.changed("tv", missed);
    save(&phone.catalog, 1_300_000);
    phone.round(&api, None);
    let all = api.changed("tv", missed);
    api.take_log();
    assert_ne!(early, all);
    let status = tv.round_for(&api, Some(api.others("tv")), all);
    assert_eq!(status.last_error, None);
    assert_eq!(api.take_log().len(), 1);
    assert_eq!(tv.position(), 1_300_000);
}

/// SYNC-025: an event on its way is older than what a listing just showed.
/// The smaller size it names is no new journal, and nothing is read twice.
#[test]
fn an_event_older_than_the_listing_takes_nothing_back() {
    let media = film();
    let api = FakeApi::start();
    let apps = household(&api, media.path(), &["phone", "tv"]);
    let (phone, tv) = (&apps[0].device, &apps[1].device);
    let before = api.others("tv");
    save(&phone.catalog, 1_100_000);
    phone.round(&api, None);
    let (first, named) = (api.others("tv"), api.changed("tv", before));
    save(&phone.catalog, 1_200_000);
    phone.round(&api, None);
    // The listing of the round for `before` shows both writes.
    tv.round(&api, Some(before));
    assert_eq!(tv.position(), 1_200_000);
    api.take_log();
    assert_eq!(tv.round_for(&api, Some(first), named).last_error, None);
    assert_eq!(api.take_log().len(), 1);
    // And the event about the second write names what is known.
    let status = tv.round_for(&api, Some(first + 1), api.changed("tv", first));
    assert_eq!((status.last_error, status.skipped), (None, 0));
    assert_eq!(api.take_log().len(), 0);
    save(&phone.catalog, 1_300_000);
    phone.round(&api, None);
    let changed = api.changed("tv", first + 1);
    tv.round_for(&api, Some(first + 2), changed);
    assert_eq!(
        api.take_log().iter().filter(|l| l.contains(" tv ")).count(),
        1
    );
    assert_eq!(tv.position(), 1_300_000);
}

/// BUG-725: films of a ready library are no ops, and the app was not told
/// when a round brought nothing else.
#[test]
fn a_round_that_brings_only_a_ready_library_tells_the_app() {
    let media = film();
    let api = FakeApi::start();
    let (pc, tv) = (
        Device::new("laptop", media.path()),
        Device::new("tv", media.path()),
    );
    let sql = |d: &Device, text: &str| {
        let conn = pa_library::open(d.catalog.path()).unwrap();
        conn.execute_batch(text).unwrap();
    };
    for d in [&pc, &tv] {
        sql(d, "UPDATE sources SET sync_id = 'the-disk'");
    }
    sql(
        &pc,
        "UPDATE files SET container = 'matroska', duration_ms = 6000000,
             video_json = '{\"codec\":\"hevc\"}', probed_at_ms = 1790000000000",
    );
    // Its disk has never been read.
    sql(&tv, "DELETE FROM files");
    for d in [&pc, &tv, &pc, &tv] {
        d.round(&api, None);
    }
    let told = tv.peer.1.load(Ordering::SeqCst);
    tv.round(&api, None);
    assert_eq!(tv.peer.1.load(Ordering::SeqCst), told);

    for d in [&pc, &tv] {
        d.catalog.share_ready(&d._dir.path().join("cache")).unwrap();
        d.round(&api, None);
    }
    assert_eq!(tv.catalog.movies().unwrap().len(), 1);
    assert_eq!(tv.peer.1.load(Ordering::SeqCst), told + 1);
}
