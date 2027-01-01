// SPDX-License-Identifier: MPL-2.0
//! SUB-051: with Kinolune+ a new device that signs in has the library, the
//! history and the passwords of the sources while all the others are off.
//! Real sync services and libraries, a fake of the backend's sync API, no
//! network between the devices.

// Shared with the rounds, which use all of it.
#[allow(dead_code)]
#[path = "support/sync_api.rs"]
mod sync_api;

use std::net::{IpAddr, Ipv4Addr};
use std::sync::Arc;

use pa_catalog::cloud_rounds::{AccountStep, AccountWish, CloudAccess, CloudRounds};
use pa_catalog::pa_sync::account::AccountPeer as _;
use pa_catalog::pa_sync::lan::service::{ServiceConfig, SyncLibrary, SyncService};
use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::pa_sync::twitch_auth::Left;
use pa_catalog::pa_sync::{Op, OpId};
use pa_catalog::{Catalog, ItemRef, ProfileSettings};
use pa_discovery::DeviceClass;
use pa_secrets::{MemoryStore, SecretKey, SecretStore, SecretString};
use pa_sources::{NewSource, SourceKind, SourceManager, device_key};
use sync_api::FakeApi;

const PASSWORD: &str = "made-up-n4s-password";
const ACCOUNT: &str = "made-up-account";
const SAID: AccountWish = AccountWish {
    agreed: true,
    alone: false,
    moves: false,
};

struct Lib(Arc<Catalog>);

impl SyncLibrary for Lib {
    fn enable(&self, device_id: &str) -> Result<(), String> {
        self.0.enable_sync(device_id).map_err(|e| e.to_string())
    }
    fn disable(&self) -> Result<(), String> {
        self.0.disable_sync().map_err(|e| e.to_string())
    }
    fn leave(&self, left: Left) -> Result<(), String> {
        self.0.leave_sync(Some(left)).map_err(|e| e.to_string())
    }
    fn pending(&self) -> Result<Vec<Op>, String> {
        self.0.pending_ops(u32::MAX).map_err(|e| e.to_string())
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
}

struct Device {
    catalog: Arc<Catalog>,
    sources: SourceManager,
    store: Arc<dyn SecretStore>,
    service: Arc<SyncService>,
    rounds: CloudRounds,
    dir: tempfile::TempDir,
}

impl Device {
    fn new(name: &str) -> Self {
        Self::with_store(name, Arc::new(MemoryStore::new()))
    }

    /// An empty data folder and the secrets of `store`.
    fn with_store(name: &str, store: Arc<dyn SecretStore>) -> Self {
        let dir = tempfile::tempdir().unwrap();
        device_key::ensure(store.as_ref(), ACCOUNT).unwrap();
        let db = dir.path().join("library.db");
        let catalog = Arc::new(Catalog::open(&db).unwrap());
        catalog.set_source_secrets(Arc::clone(&store));
        // The same small film everywhere: the file names it.
        let film = dir
            .path()
            .join("media/Amber Road (2001)/Amber Road (2001).mkv");
        std::fs::create_dir_all(film.parent().unwrap()).unwrap();
        std::fs::write(&film, vec![7u8; 150_000]).unwrap();
        let sources = SourceManager::open(&db, Arc::clone(&store)).unwrap();
        let config = ServiceConfig {
            bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
            mdns: None,
            ..ServiceConfig::new(dir.path().join("sync"), name, DeviceClass::Desktop)
        };
        let lib = Arc::new(Lib(Arc::clone(&catalog)));
        let service = Arc::new(SyncService::open(config, Arc::clone(&store), lib).unwrap());
        Self {
            rounds: CloudRounds::start(&catalog, &service),
            catalog,
            sources,
            store,
            service,
            dir,
        }
    }

    fn scan(&self) {
        let media = self.dir.path().join("media");
        self.catalog
            .add_source(None, "local", "Media", media.to_str().unwrap(), None)
            .unwrap();
        self.catalog
            .scan(None, &pa_scanner::CancelToken::new(), &mut |_| {})
            .unwrap();
    }

    fn film(&self) -> ItemRef {
        self.catalog.movies().unwrap()[0].id
    }

    fn watched_to(&self) -> i64 {
        let p = self.catalog.progress(self.film()).unwrap();
        p.map_or(0, |p| p.position_ms)
    }

    fn access(&self, api: &FakeApi) -> CloudAccess {
        CloudAccess {
            base_url: api.base.clone(),
            account_id: ACCOUNT.into(),
            service_token: self.service.device_id().into(),
            store: Arc::clone(&self.store),
            heard: None,
            changed: None,
        }
    }

    fn account(&self, api: &FakeApi, wish: AccountWish) -> AccountStep {
        let access = self.access(api);
        self.rounds
            .account(&self.catalog, &*self.service, access, wish)
            .unwrap()
    }

    /// Signed in to another account than [`ACCOUNT`], whose cloud is `api`.
    fn access_as(&self, api: &FakeApi, account: &str) -> CloudAccess {
        device_key::ensure(self.store.as_ref(), account).unwrap();
        CloudAccess {
            account_id: account.into(),
            ..self.access(api)
        }
    }

    fn account_as(&self, api: &FakeApi, account: &str, wish: AccountWish) -> AccountStep {
        let access = self.access_as(api, account);
        self.rounds
            .account(&self.catalog, &*self.service, access, wish)
            .unwrap()
    }

    fn keys(&self, api: &FakeApi, on: bool) -> AccountStep {
        let access = self.access(api);
        self.rounds
            .account_keys(&self.catalog, &*self.service, access, on)
            .unwrap()
    }

    /// The app does this by itself once the family is there.
    fn cloud(&self, api: &FakeApi) {
        self.catalog
            .set_cloud_sync(true, self.service.device_id())
            .unwrap();
        self.round(api);
    }

    fn round(&self, api: &FakeApi) {
        let status = self
            .rounds
            .round(&self.catalog, &*self.service, self.access(api))
            .unwrap();
        assert_eq!(status.last_error, None);
    }

    fn password(&self, id: i64) -> Option<String> {
        let conn = pa_library::open(self.catalog.path()).unwrap();
        let kept: Option<String> = conn
            .query_row(
                "SELECT credential_ref FROM sources WHERE id = ?1",
                [id],
                |r| r.get(0),
            )
            .unwrap();
        let secret = self.store.get(&SecretKey::new(kept?).unwrap()).unwrap()?;
        Some(secret.expose().to_owned())
    }

    fn has_profile(&self, name: &str) -> bool {
        let all = self.catalog.profiles().unwrap();
        all.iter().any(|p| p.name == name)
    }

    fn names(&self) -> Vec<String> {
        let mut names: Vec<_> = self.service.devices().into_iter().map(|d| d.name).collect();
        names.sort();
        names
    }
}

fn person(name: &str) -> ProfileSettings {
    ProfileSettings {
        name: name.into(),
        ..ProfileSettings::default()
    }
}

/// The computer with everything on it.
fn computer(api: &FakeApi) -> Device {
    let pc = Device::new("PC");
    pc.scan();
    pc.catalog
        .save_progress(pc.film(), 1_800_000, 5_400_000, 1_000, false)
        .unwrap();
    pc.catalog.create_profile(&person("Kid"), None).unwrap();
    let nas = NewSource::new(SourceKind::Smb, "NAS", "smb://nas.invalid/films")
        .with_login("anna", SecretString::new(PASSWORD));
    pc.sources.create(nas).unwrap();
    assert_eq!(
        pc.account(api, AccountWish::default()),
        AccountStep::Created,
        "nothing of it was in the cloud before: nothing to ask"
    );
    pc.cloud(api);
    pc
}

#[test]
fn a_phone_that_signs_in_has_everything_while_the_computer_is_off() {
    let api = FakeApi::start();
    api.knows_keys();
    let pc = computer(&api);
    assert_eq!(pc.names(), ["PC"], "the account is no device");
    pc.service.stop();

    let phone = Device::new("Phone");
    assert_eq!(
        phone.account(&api, AccountWish::default()),
        AccountStep::Joined
    );
    phone.cloud(&api);
    assert!(phone.has_profile("Kid"));
    let nas = phone.sources.list().unwrap();
    let nas = nas.iter().find(|s| s.name == "NAS").expect("the source");
    assert!(!phone.sources.password_missing(nas.id).unwrap());
    assert_eq!(phone.password(nas.id).as_deref(), Some(PASSWORD));
    // The history, too: the film is known by its file.
    phone.scan();
    phone.round(&api);
    assert_eq!(phone.watched_to(), 1_800_000);

    // Nothing is asked any more.
    api.take_log();
    assert_eq!(
        phone.account(&api, AccountWish::default()),
        AccountStep::Ready
    );
    assert!(api.take_log().is_empty());

    // The computer is on again: it knows the phone and hears of it.
    pc.service.start().unwrap();
    phone
        .catalog
        .save_progress(phone.film(), 2_400_000, 5_400_000, now(), false)
        .unwrap();
    phone.round(&api);
    pc.round(&api);
    pc.round(&api);
    assert_eq!(pc.watched_to(), 2_400_000);
    assert_eq!(pc.names(), ["PC", "Phone"]);
    let news = pc.service.new_devices();
    assert_eq!(news.len(), 1, "«Phone теперь среди ваших устройств»");
    assert_eq!(news[0].let_in_by, None);
}

fn now() -> i64 {
    device_key::now_ms()
}

#[test]
fn a_phone_waits_for_a_computer_of_an_older_version() {
    let api = FakeApi::start();
    // The backend and the computer from before: a family of two in the cloud.
    let (pc, mac) = (Device::new("PC"), Device::new("Mac"));
    pair(&pc, &mac);
    pc.scan();
    pc.catalog
        .save_progress(pc.film(), 1_800_000, 5_400_000, 1_000, false)
        .unwrap();
    assert_eq!(
        pc.account(&api, AccountWish::default()),
        AccountStep::Unsupported
    );
    pc.cloud(&api);
    mac.cloud(&api);

    api.knows_keys();
    let phone = Device::new("Phone");
    let step = phone.account(&api, AccountWish::default());
    assert_eq!(step, AccountStep::Waiting);
    assert!(phone.service.family_id().is_none(), "no family of its own");
    assert!(api.account_key().is_none());

    // The computer is updated: the user is told before the keys go.
    assert_eq!(pc.account(&api, AccountWish::default()), AccountStep::Ask);
    assert!(api.account_key().is_none());
    assert_eq!(pc.account(&api, SAID), AccountStep::Created);
    pc.round(&api);
    assert_eq!(mac.account(&api, SAID), AccountStep::Ready);

    assert_eq!(
        phone.account(&api, AccountWish::default()),
        AccountStep::Joined
    );
    phone.cloud(&api);
    phone.scan();
    phone.round(&api);
    assert_eq!(phone.watched_to(), 1_800_000);
    assert_eq!(phone.names(), ["Mac", "PC", "Phone"]);
}

/// BUG-721: nobody told them that the cloud cannot be read by us.
#[test]
fn a_family_that_never_used_the_cloud_is_asked_nothing() {
    let api = FakeApi::start();
    api.knows_keys();
    let (pc, mac) = (Device::new("PC"), Device::new("Mac"));
    pair(&pc, &mac);
    pc.scan();
    assert_eq!(
        pc.account(&api, AccountWish::default()),
        AccountStep::Created
    );
    let phone = Device::new("Phone");
    assert_eq!(
        phone.account(&api, AccountWish::default()),
        AccountStep::Joined
    );
}

#[test]
fn a_phone_with_a_small_family_of_its_own_moves_to_the_one_with_the_library() {
    let api = FakeApi::start();
    // As happened to the owner: the phone let a device in, that one left
    // again, and the phone began to write to the cloud by itself.
    let (phone, guest) = (Device::new("Phone"), Device::new("Guest"));
    pair(&phone, &guest);
    phone.cloud(&api);
    // It left without a word: the phone still counts it.
    guest.service.unpair(guest.service.device_id()).unwrap();
    let (pc, mac) = (Device::new("PC"), Device::new("Mac"));
    pair(&pc, &mac);
    pc.scan();
    for n in 0..20 {
        let name = person(&format!("Person {n}"));
        pc.catalog.create_profile(&name, None).unwrap();
    }
    pc.cloud(&api);

    api.knows_keys();
    assert_eq!(phone.account(&api, SAID), AccountStep::Waiting);
    assert_eq!(pc.account(&api, SAID), AccountStep::Created);
    assert_eq!(phone.account(&api, SAID), AccountStep::Joined);
    phone.cloud(&api);
    assert!(phone.has_profile("Person 7"));
    assert_eq!(phone.names(), ["Mac", "PC", "Phone"]);
}

#[test]
fn whoever_is_removed_does_not_come_back_by_itself_and_the_keys_change() {
    let api = FakeApi::start();
    api.knows_keys();
    let pc = computer(&api);
    let (old_id, old) = api.account_key().unwrap();
    let phone = Device::new("Phone");
    phone.account(&api, AccountWish::default());
    phone.cloud(&api);
    pc.round(&api);
    pc.service.unpair(phone.service.device_id()).unwrap();

    assert_eq!(
        pc.account(&api, AccountWish::default()),
        AccountStep::Created
    );
    let (id, text) = api.account_key().unwrap();
    assert!(id != old_id && text != old);
    pc.round(&api);
    // It reads there that it is out.
    let access = phone.access(&api);
    phone
        .rounds
        .round(&phone.catalog, &*phone.service, access)
        .unwrap();
    assert!(phone.service.family_id().is_none());
    let step = phone.account(&api, AccountWish::default());
    assert_eq!(step, AccountStep::Removed);

    // Only when the user asks for it.
    phone.service.account_forgive();
    let step = phone.account(&api, AccountWish::default());
    assert_eq!(step, AccountStep::Joined);
    assert!(phone.service.is_paired());
}

#[test]
fn switched_off_the_keys_are_gone_and_the_family_goes_on() {
    let api = FakeApi::start();
    api.knows_keys();
    let pc = computer(&api);
    let phone = Device::new("Phone");
    phone.account(&api, AccountWish::default());
    phone.cloud(&api);
    pc.round(&api);

    assert_eq!(phone.keys(&api, false), AccountStep::Off);
    assert_eq!(api.account_key().unwrap(), ("off".into(), String::new()));
    phone.round(&api);
    pc.round(&api);
    assert_eq!(pc.account(&api, SAID), AccountStep::Off, "nor from another");
    pc.catalog.create_profile(&person("Guest"), None).unwrap();
    pc.round(&api);
    phone.round(&api);
    assert!(phone.has_profile("Guest"), "both have the new key");

    let tv = Device::new("TV");
    let step = tv.account(&api, AccountWish::default());
    assert_eq!(step, AccountStep::Off, "asks the others, as before");

    assert_eq!(pc.keys(&api, true), AccountStep::Created);
    assert_eq!(
        tv.account(&api, AccountWish::default()),
        AccountStep::Joined
    );
}

#[test]
fn a_family_whose_devices_all_left_makes_room() {
    let api = FakeApi::start();
    api.knows_keys();
    let pc = computer(&api);
    let (old, _) = api.account_key().unwrap();
    // Asked by a server at home it moves there, with everything it has.
    let server = Device::new("Server");
    pair(&server, &pc);
    let step = pc.account(&api, SAID);
    assert_eq!(step, AccountStep::Created);
    assert_ne!(api.account_key().unwrap().0, old);
    pc.round(&api);
    let phone = Device::new("Phone");
    assert_eq!(
        phone.account(&api, AccountWish::default()),
        AccountStep::Joined
    );
    phone.cloud(&api);
    assert!(phone.has_profile("Kid"));
    assert_eq!(phone.names(), ["PC", "Phone", "Server"]);
}

/// `b` joins `a` with a code.
fn pair(a: &Device, b: &Device) {
    let invite = a.service.invite().unwrap();
    b.service.join(&invite.qr).unwrap();
    let start = std::time::Instant::now();
    while !(a.service.is_paired() && b.service.is_paired()) {
        assert!(start.elapsed().as_secs() < 20, "not paired");
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
}

/// The owner's case: the third computer had cloud sync on for itself with the
/// version before, and nobody to share it with.
#[test]
fn a_device_whose_cloud_sync_was_on_alone_goes_on_after_it_joined() {
    let api = FakeApi::start();
    let (pc, mac) = (Device::new("PC"), Device::new("Mac"));
    pair(&pc, &mac);
    pc.scan();
    pc.catalog
        .save_progress(pc.film(), 1_800_000, 5_400_000, 1_000, false)
        .unwrap();
    pc.cloud(&api);
    mac.cloud(&api);
    let phone = Device::new("Phone");
    phone
        .catalog
        .set_cloud_sync(true, phone.service.device_id())
        .unwrap();
    let alone = |d: &Device| {
        d.rounds
            .round(&d.catalog, &*d.service, d.access(&api))
            .unwrap()
            .last_error
    };
    assert_eq!(alone(&phone).as_deref(), Some("unpaired"));

    api.knows_keys();
    let step = phone.account(&api, AccountWish::default());
    assert_eq!(step, AccountStep::Waiting);
    assert_eq!(alone(&phone).as_deref(), Some("unpaired"));
    assert_eq!(pc.account(&api, SAID), AccountStep::Created);
    pc.round(&api);
    let step = phone.account(&api, AccountWish::default());
    assert_eq!(step, AccountStep::Joined);
    assert_eq!(alone(&phone), None);
    phone.scan();
    phone.round(&api);
    assert_eq!(phone.watched_to(), 1_800_000);
}

/// BUG-705: the home network did not come up after the joining and the
/// library was left without the key of the family. The next round gives it.
#[test]
fn a_round_gives_the_library_the_key_of_its_family() {
    let api = FakeApi::start();
    api.knows_keys();
    let pc = computer(&api);
    let phone = Device::new("Phone");
    let step = phone.account(&api, AccountWish::default());
    assert_eq!(step, AccountStep::Joined);
    phone.catalog.set_seal_key(None).unwrap();
    phone.cloud(&api);
    phone.scan();
    phone.round(&api);
    assert_eq!(phone.watched_to(), pc.watched_to());
}

/// BUG-724: an iPhone after a reinstall, an Apple TV whose caches were
/// cleared. The secrets stay, the files are gone, and there is no other
/// device: what it had comes back from its own journal.
#[test]
fn a_reinstalled_device_gets_its_own_history_back() {
    let api = FakeApi::start();
    api.knows_keys();
    let old = computer(&api);
    let id = old.service.device_id().to_owned();
    let store = Arc::clone(&old.store);
    drop(old);

    let new = Device::with_store("PC", store);
    assert_ne!(new.service.device_id(), id);
    assert!(new.service.family_id().is_none());
    assert_eq!(
        new.account(&api, AccountWish::default()),
        AccountStep::Joined
    );
    new.cloud(&api);
    assert!(new.has_profile("Kid"));
    let nas = new.sources.list().unwrap();
    let nas = nas.iter().find(|s| s.name == "NAS").expect("the source");
    assert_eq!(new.password(nas.id).as_deref(), Some(PASSWORD));
    new.scan();
    new.round(&api);
    assert_eq!(new.watched_to(), 1_800_000);
}

/// BUG-724: what is left of this device from before is no other device, after
/// the second time too: nobody has to agree to anything for its sake.
#[test]
fn a_reinstalled_device_is_still_alone() {
    let api = FakeApi::start();
    api.knows_keys();
    let old = computer(&api);
    let store = Arc::clone(&old.store);
    drop(old);
    let wish = AccountWish::default();
    let again = Device::with_store("PC", Arc::clone(&store));
    assert_eq!(again.account(&api, wish), AccountStep::Joined);
    drop(again);
    let pc = Device::with_store("PC", store);
    assert_eq!(pc.account(&api, wish), AccountStep::Joined);
    pc.cloud(&api);
    assert!(pc.has_profile("Kid"));
    assert_eq!(pc.service.account_state().others, 0);
    assert!(!pc.service.has_devices());

    // It may join others, and leaves nobody behind in the account's family.
    let (key, _) = api.account_key().unwrap();
    let server = Device::new("Server");
    pair(&server, &pc);
    assert_eq!(pc.service.account_state().others, 1);
    assert_eq!(pc.account(&api, SAID), AccountStep::Created);
    assert_ne!(api.account_key().unwrap().0, key);
}

/// BUG-724: signed in with the wrong account first. The family made for it is
/// not one of the second account.
#[test]
fn another_account_brings_its_own_library() {
    let (first, second) = (FakeApi::start(), FakeApi::start());
    first.knows_keys();
    second.knows_keys();
    let _pc = computer(&second);
    let phone = Device::new("Phone");
    let wish = AccountWish::default();
    assert_eq!(
        phone.account_as(&first, "made-up-first", wish),
        AccountStep::Created
    );
    let id = phone.service.device_id();
    phone.catalog.set_cloud_sync(true, id).unwrap();
    let access = phone.access_as(&first, "made-up-first");
    let status = phone.rounds.round(&phone.catalog, &*phone.service, access);
    assert_eq!(status.unwrap().last_error, None);

    // Not before it is known whose family is there.
    let writes = second.writes();
    let access = phone.access(&second);
    let status = phone.rounds.round(&phone.catalog, &*phone.service, access);
    assert_eq!(status.unwrap().last_error.as_deref(), Some("unpaired"));
    assert_eq!(second.writes(), writes);

    assert_eq!(phone.account(&second, wish), AccountStep::Joined);
    phone.cloud(&second);
    assert!(phone.has_profile("Kid"));
    phone.scan();
    phone.round(&second);
    assert_eq!(phone.watched_to(), 1_800_000);
}

#[test]
fn another_account_without_keys_gets_them_only_when_the_user_agrees() {
    let (first, second) = (FakeApi::start(), FakeApi::start());
    first.knows_keys();
    second.knows_keys();
    let pc = computer(&first);
    let other = "made-up-second";
    let wish = AccountWish::default();
    assert_eq!(pc.account_as(&second, other, wish), AccountStep::Ask);
    assert!(second.account_key().is_none());
    // Nothing has changed for the first one.
    assert_eq!(pc.account(&first, wish), AccountStep::Ready);
    pc.round(&first);

    assert_eq!(pc.account_as(&second, other, SAID), AccountStep::Created);
    assert!(second.account_key().is_some());
    first.take_log();
    second.take_log();
    assert_eq!(pc.account_as(&second, other, wish), AccountStep::Ready);
    assert!(second.take_log().is_empty(), "known by now");
}

/// BUG-724: an install from before the account was noted.
#[test]
fn an_older_install_finds_out_once_which_account_it_is_in() {
    let api = FakeApi::start();
    api.knows_keys();
    let pc = computer(&api);
    std::fs::remove_file(pc.dir.path().join("sync/account.json")).unwrap();
    api.take_log();
    let wish = AccountWish::default();
    assert_eq!(pc.account(&api, wish), AccountStep::Ready);
    assert_eq!(api.take_log().len(), 1);
    assert_eq!(pc.account(&api, wish), AccountStep::Ready);
    assert!(api.take_log().is_empty());
}

/// BUG-724: the backend kept the key, its answer got lost.
#[test]
fn a_key_whose_answer_got_lost_still_brings_the_account_in() {
    let api = FakeApi::start();
    api.knows_keys();
    let (pc, mac) = (Device::new("PC"), Device::new("Mac"));
    pair(&pc, &mac);
    pc.scan();
    api.lose_key_answer();
    let access = pc.access(&api);
    let wish = AccountWish::default();
    let step = pc.rounds.account(&pc.catalog, &*pc.service, access, wish);
    assert!(step.is_err());
    let kept = api.account_key().expect("the key is there");
    assert_eq!(pc.account(&api, wish), AccountStep::Ready);
    assert_eq!(api.account_key().unwrap(), kept, "the same key");
    pc.cloud(&api);

    let phone = Device::new("Phone");
    assert_eq!(phone.account(&api, wish), AccountStep::Joined);
    phone.cloud(&api);
    phone.scan();
    phone
        .catalog
        .save_progress(phone.film(), 2_400_000, 5_400_000, now(), false)
        .unwrap();
    phone.round(&api);
    pc.round(&api);
    pc.round(&api);
    assert!(pc.names().contains(&"Phone".to_owned()));
    assert_eq!(pc.watched_to(), 2_400_000);
}

/// BUG-724: the month after the subscription ended is for getting everything
/// back, on a new device too.
#[test]
fn a_new_device_joins_while_the_cloud_is_read_only() {
    let api = FakeApi::start();
    api.knows_keys();
    let pc = computer(&api);
    api.read_only(true);
    let phone = Device::new("Phone");
    let wish = AccountWish::default();
    assert_eq!(phone.account(&api, wish), AccountStep::Joined);
    phone.cloud(&api);
    assert!(phone.has_profile("Kid"));
    phone.scan();
    phone.round(&api);
    assert_eq!(phone.watched_to(), 1_800_000);

    phone
        .catalog
        .create_profile(&person("Guest"), None)
        .unwrap();
    phone.round(&api);

    // What it could not write waits once, not once more in every round.
    let waits = phone.catalog.cloud_sync_status().unwrap();
    assert!(waits.read_only && waits.pending > 0);
    phone.round(&api);
    phone.round(&api);
    let later = phone.catalog.cloud_sync_status().unwrap();
    assert_eq!(later.pending, waits.pending);
    pc.round(&api);
    assert_eq!(pc.names(), ["PC"]);

    // The subscription goes on: the others hear of it.
    api.read_only(false);
    phone
        .catalog
        .save_progress(phone.film(), 2_400_000, 5_400_000, now(), false)
        .unwrap();
    phone.round(&api);
    assert_eq!(phone.catalog.cloud_sync_status().unwrap().pending, 0);
    pc.round(&api);
    pc.round(&api);
    assert_eq!(pc.names(), ["PC", "Phone"]);
    assert!(pc.has_profile("Guest"));
    assert_eq!(pc.watched_to(), 2_400_000);
}

/// BUG-724: the letter of the first joining still waited when the device left
/// and joined again with new keys. Only the new letter counts.
#[test]
fn a_letter_that_waited_does_not_replace_the_one_of_a_later_joining() {
    let api = FakeApi::start();
    api.knows_keys();
    let pc = computer(&api);
    api.read_only(true);
    let phone = Device::new("Phone");
    let wish = AccountWish::default();
    assert_eq!(phone.account(&api, wish), AccountStep::Joined);
    phone.cloud(&api);
    phone.service.unpair(phone.service.device_id()).unwrap();
    assert!(!phone.dir.path().join("sync/account.json").exists());

    api.read_only(false);
    phone.service.account_forgive();
    assert_eq!(phone.account(&api, wish), AccountStep::Joined);
    phone.cloud(&api);
    phone.scan();
    phone
        .catalog
        .save_progress(phone.film(), 2_400_000, 5_400_000, now(), false)
        .unwrap();
    phone.round(&api);
    pc.round(&api);
    pc.round(&api);
    assert_eq!(pc.names(), ["PC", "Phone"]);
    assert_eq!(pc.watched_to(), 2_400_000);
}
