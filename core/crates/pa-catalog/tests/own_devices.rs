// SPDX-License-Identifier: MPL-2.0
//! SUB-043: the devices of one person find each other after signing in, with
//! the real library on each: at home over mDNS without a request to our
//! backend, away from home through the mailbox of the account (a function
//! here; the backend has tests of its own).

use std::collections::BTreeMap;
use std::net::{IpAddr, Ipv4Addr};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::mpsc::Receiver;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_catalog::Catalog;
use pa_catalog::pa_sync::lan::join::{ASK_TTL_MS, MAX_TRIES_PER_ORIGIN};
use pa_catalog::pa_sync::lan::service::{
    JoinRequestInfo, OwnSearch, ServiceConfig, ServiceEvent, SyncLibrary, SyncService,
};
use pa_catalog::pa_sync::refused::RefusedDevice;
use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::pa_sync::{Op, OpId};
use pa_discovery::{DeviceClass, Interfaces, MdnsConfig};
use pa_runtime::{Entitlements, Feature};
use pa_secrets::{MemoryStore, SecretStore, SecretString};
use pa_sources::{NewSource, SourceKind, SourceManager, SourceSync};
use serde_json::{Value, json};

const ACCOUNT: &str = "7d0b8d1e-6b7e-4a3c-9d0f-2a5a7a2f9c01";
const OTHER_ACCOUNT: &str = "11c1f0aa-3f0e-4a55-8f5c-6a3f0f0d1b02";
const PASSWORD: &str = "test-only-secret";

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
    fn refuse_device(&self, key: &str, device: Option<&RefusedDevice>) -> Result<(), String> {
        self.0.refuse_device(key, device).map_err(|e| e.to_string())
    }
    fn refused_devices(&self) -> Vec<RefusedDevice> {
        self.0.refused_devices().unwrap()
    }
}

/// Kinolune+, or none. At home nobody may even ask.
struct Plus {
    active: bool,
    asked: AtomicBool,
}

impl Entitlements for Plus {
    fn allows(&self, feature: Feature) -> bool {
        assert_eq!(feature, Feature::CloudSync);
        self.asked.store(true, Ordering::SeqCst);
        self.active
    }
}

struct Device {
    catalog: Arc<Catalog>,
    sources: Arc<SourceManager>,
    service: SyncService,
    events: Receiver<ServiceEvent>,
    plus: Arc<Plus>,
    store: Arc<MemoryStore>,
    config: ServiceConfig,
    _dir: tempfile::TempDir,
}

fn device(name: &str, class: DeviceClass, mdns: Option<MdnsConfig>, plus: bool) -> Device {
    device_with(name, class, mdns, plus, ASK_TTL_MS)
}

fn device_with(
    name: &str,
    class: DeviceClass,
    mdns: Option<MdnsConfig>,
    plus: bool,
    ttl_ms: u64,
) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("db/library.db");
    let catalog = Arc::new(Catalog::open(&db).unwrap());
    let store = Arc::new(MemoryStore::new());
    catalog.set_source_secrets(Arc::clone(&store) as Arc<dyn SecretStore>);
    let sources = SourceManager::open(&db, Arc::clone(&store) as Arc<dyn SecretStore>).unwrap();
    let config = ServiceConfig {
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        mdns,
        flush_interval: Duration::from_millis(200),
        ask_ttl: Duration::from_millis(ttl_ms),
        ..ServiceConfig::new(dir.path().join("sync"), name, class)
    };
    let plus = Arc::new(Plus {
        active: plus,
        asked: AtomicBool::new(false),
    });
    let service = open(&config, &store, &catalog, &plus);
    Device {
        events: service.subscribe(),
        catalog,
        sources: Arc::new(sources),
        service,
        plus,
        store,
        config,
        _dir: dir,
    }
}

fn open(
    config: &ServiceConfig,
    store: &Arc<MemoryStore>,
    catalog: &Arc<Catalog>,
    plus: &Arc<Plus>,
) -> SyncService {
    let service = SyncService::open(
        config.clone(),
        Arc::clone(store) as Arc<dyn SecretStore>,
        Arc::new(Lib(Arc::clone(catalog))),
    )
    .unwrap();
    service.set_entitlements(Arc::clone(plus) as Arc<dyn Entitlements>);
    service
}

impl Device {
    /// The app was closed and opened again.
    fn restart(self) -> Self {
        let service = open(&self.config, &self.store, &self.catalog, &self.plus);
        Self {
            events: service.subscribe(),
            service,
            ..self
        }
    }

    fn sign_in(&self, account: &str) {
        self.service.set_account(Some(account)).unwrap();
        self.service.start().unwrap();
    }

    fn look(&self) {
        self.catalog.adopt_family_profiles().unwrap();
        self.service.find_own().unwrap();
    }

    fn step(&self) -> OwnSearch {
        self.service
            .find_own_step(Duration::from_millis(100), None)
            .unwrap()
    }

    fn question(&self) -> Option<JoinRequestInfo> {
        self.service.join_requests().into_iter().next()
    }

    fn names(&self) -> Vec<String> {
        let list = self.sources.list().unwrap();
        list.into_iter().map(|s| s.name).collect()
    }

    fn add_nas(&self) -> i64 {
        let mut new = NewSource::new(SourceKind::Smb, "NAS", "smb://nas.local/films")
            .with_login("anna", SecretString::new(PASSWORD));
        new.sync = SourceSync::WithPassword;
        let id = self.sources.create(new).unwrap().id;
        self.catalog.sync_sources().unwrap();
        self.service
            .set_source_marks(&["smb://nas.local/films".to_owned()]);
        id
    }
}

fn wait(what: &str, limit_s: u64, mut ok: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ok() {
        assert!(
            start.elapsed() < Duration::from_secs(limit_s),
            "timed out: {what}"
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn home() -> Option<MdnsConfig> {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .subsec_nanos();
    let n = nanos.wrapping_add(NEXT.fetch_add(7919, Ordering::Relaxed)) ^ std::process::id();
    Some(MdnsConfig {
        port: Some(30_000 + u16::try_from(n % 20_000).unwrap()),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    })
}

/// Waits until `new` and every one of `old` show the same four pictures.
fn same_pictures(new: &Device, old: &[&Device]) {
    pictures_match(new, old, false);
}

fn pictures_match(new: &Device, old: &[&Device], asks_here: bool) {
    let mut last = String::new();
    wait("the same pictures on every screen", 25, || {
        let shown = new.step();
        last = format!("{shown:?}");
        let OwnSearch::Asking {
            pictures: Some(p),
            confirm,
            ..
        } = shown
        else {
            return false;
        };
        assert_eq!(confirm, asks_here);
        old.iter().all(|d| {
            d.question()
                .is_some_and(|q| q.pictures == Some(p) && q.name == new.config.name)
        })
    });
}

fn joined(new: &Device) -> String {
    let mut by = None;
    wait("let in", 25, || match new.step() {
        OwnSearch::Joined(d) => {
            by = Some(d.name);
            true
        }
        _ => false,
    });
    by.unwrap()
}

/// The owner's case: the PC has everything, the laptop signs in, one tap on
/// the PC. Then a phone, let in on the laptop.
#[test]
fn at_home_one_tap_on_the_old_device_is_enough() {
    let net = home();
    let pc = device("PC", DeviceClass::Desktop, net.clone(), true);
    pc.add_nas();
    pc.sign_in(ACCOUNT);
    let laptop = device("MacBook Air", DeviceClass::Desktop, net.clone(), true);
    laptop.sign_in(ACCOUNT);
    laptop.look();
    same_pictures(&laptop, &[&pc]);
    // Before the tap: nothing.
    assert!(!laptop.service.is_paired() && laptop.names().is_empty());
    pc.service
        .join_allow(&pc.question().unwrap().request_id)
        .unwrap();
    assert_eq!(joined(&laptop), "PC");
    wait("the source with its password", 25, || {
        laptop.names() == ["NAS"] && laptop.sources.list().unwrap()[0].has_password
    });
    assert_eq!(
        laptop.service.find_own().unwrap_err().code,
        "already_paired"
    );

    // The third one is asked about on both, and let in on the laptop.
    let phone = device("iPhone", DeviceClass::Mobile, net, true);
    phone.sign_in(ACCOUNT);
    phone.look();
    same_pictures(&phone, &[&pc, &laptop]);
    laptop
        .service
        .join_allow(&laptop.question().unwrap().request_id)
        .unwrap();
    assert_eq!(joined(&phone), "MacBook Air");
    wait("the source on the phone", 25, || phone.names() == ["NAS"]);
    // The PC did not let it in: it says so once, also after a restart.
    wait("the PC tells of the phone", 25, || {
        !pc.service.new_devices().is_empty()
    });
    let news = pc.service.new_devices();
    assert_eq!(news.len(), 1);
    assert_eq!(news[0].name, "iPhone");
    assert_eq!(news[0].let_in_by.as_deref(), Some("MacBook Air"));
    assert!(laptop.service.new_devices().is_empty(), "it let it in");
    assert!(phone.service.new_devices().is_empty(), "it came last");
    let pc = pc.restart();
    assert_eq!(pc.service.new_devices(), news);
    pc.service.new_device_seen(&news[0].device_id);
    assert!(pc.service.new_devices().is_empty());

    // A source removed on one leaves all three.
    let id = laptop.sources.list().unwrap()[0].id;
    laptop.catalog.leave_source(id, None).unwrap();
    laptop.sources.delete(id).unwrap();
    laptop.service.flush();
    pc.service.start().unwrap();
    wait("the source is gone everywhere", 25, || {
        pc.names().is_empty() && phone.names().is_empty()
    });

    // Not one request to our backend, and nobody asked for a subscription.
    for d in [&pc, &laptop, &phone] {
        assert!(!d.plus.asked.load(Ordering::SeqCst), "{}", d.config.name);
        assert!(
            d.events
                .try_iter()
                .all(|e| !matches!(e, ServiceEvent::JoinAway(_) | ServiceEvent::RemoteAway(_)))
        );
    }
}

/// A phone that slept for a month. Meanwhile one source went, another came and
/// a laptop was let in; the PC that did it all is off when the phone wakes up.
/// The laptop, unknown to the phone, tells it everything, and nobody is asked.
#[test]
fn a_device_that_slept_catches_up_from_one_it_has_never_met() {
    let net = home();
    let pc = device("PC", DeviceClass::Desktop, net.clone(), false);
    let nas = pc.add_nas();
    pc.sign_in(ACCOUNT);
    let phone = device("iPhone", DeviceClass::Mobile, net.clone(), false);
    phone.sign_in(ACCOUNT);
    phone.look();
    same_pictures(&phone, &[&pc]);
    let ask = pc.question().unwrap();
    pc.service.join_allow(&ask.request_id).unwrap();
    joined(&phone);
    wait("the source on the phone", 25, || phone.names() == ["NAS"]);
    phone.service.stop();

    pc.catalog.leave_source(nas, None).unwrap();
    pc.sources.delete(nas).unwrap();
    let mut new = NewSource::new(SourceKind::Smb, "New NAS", "smb://new.local/films")
        .with_login("anna", SecretString::new(PASSWORD));
    new.sync = SourceSync::WithPassword;
    pc.sources.create(new).unwrap();
    pc.catalog.sync_sources().unwrap();
    pc.service.flush();
    let laptop = device("MacBook Air", DeviceClass::Desktop, net, false);
    laptop.sign_in(ACCOUNT);
    laptop.look();
    same_pictures(&laptop, &[&pc]);
    let ask = pc.question().unwrap();
    pc.service.join_allow(&ask.request_id).unwrap();
    joined(&laptop);
    wait("the laptop has it", 25, || laptop.names() == ["New NAS"]);
    pc.service.stop();

    let phone = phone.restart();
    phone.service.start().unwrap();
    wait("the phone has caught up", 40, || {
        phone.names() == ["New NAS"] && phone.sources.list().unwrap()[0].has_password
    });
    assert!(phone.service.is_paired() && phone.question().is_none());
    assert!(laptop.question().is_none());
    // The removed one does not come back with the phone.
    laptop.service.flush();
    std::thread::sleep(Duration::from_secs(1));
    assert_eq!(laptop.names(), ["New NAS"]);
}

/// The two devices of the owner when both are open on the search screen: one
/// asks, not both. The one without sources does.
#[test]
fn two_lone_devices_that_both_look_do_not_ask_each_other() {
    let net = home();
    let pc = device("PC", DeviceClass::Desktop, net.clone(), false);
    pc.add_nas();
    let laptop = device("Laptop", DeviceClass::Desktop, net, false);
    for d in [&pc, &laptop] {
        d.sign_in(ACCOUNT);
        d.look();
    }
    wait("the laptop asks", 60, || {
        laptop.step();
        let waits = matches!(pc.step(), OwnSearch::Looking { .. });
        waits && pc.question().is_some_and(|q| q.name == "Laptop")
    });
    assert!(laptop.question().is_none());
    pc.service
        .join_allow(&pc.question().unwrap().request_id)
        .unwrap();
    assert_eq!(joined(&laptop), "PC");
    wait("the source", 25, || laptop.names() == ["NAS"]);
}

/// BUG-492: the PC looked first and asked the laptop before the laptop looked,
/// too. Two questions with different pictures were open then; now the one that
/// should be asked takes its own back.
#[test]
fn the_first_to_look_takes_its_question_back() {
    let net = home();
    let pc = device("PC", DeviceClass::Desktop, net.clone(), false);
    pc.add_nas();
    let laptop = device("Laptop", DeviceClass::Desktop, net, false);
    for d in [&pc, &laptop] {
        d.sign_in(ACCOUNT);
    }
    pc.look();
    wait("the PC asks", 60, || {
        pc.step();
        laptop.question().is_some_and(|q| q.name == "PC")
    });

    laptop.look();
    wait("only the laptop asks", 60, || {
        laptop.step();
        let waits = matches!(pc.step(), OwnSearch::Looking { .. });
        waits && laptop.question().is_none() && pc.question().is_some_and(|q| q.name == "Laptop")
    });
    same_pictures(&laptop, &[&pc]);
    pc.service
        .join_allow(&pc.question().unwrap().request_id)
        .unwrap();
    assert_eq!(joined(&laptop), "PC");
    wait("the source", 25, || laptop.names() == ["NAS"]);
}

/// Somebody else's device in the same network finds nobody by itself.
/// BUG-675: the user leaves the page while the question is being asked.
#[test]
fn who_leaves_while_asking_leaves_no_question() {
    let net = home();
    let old = device("Desktop", DeviceClass::Desktop, net.clone(), false);
    let new = device("Phone", DeviceClass::Mobile, net, false);
    for d in [&old, &new] {
        d.sign_in(ACCOUNT);
    }
    new.service.find_own().unwrap();
    wait("the question", 20, || {
        new.service
            .find_own_step(Duration::from_millis(200), None)
            .is_ok_and(|s| matches!(s, OwnSearch::Asking { .. }))
    });
    new.service.find_own_stop();
    assert!(new.service.join_ask_txt().is_none());

    for us in (0..60).map(|n| n * 50) {
        new.service.find_own().unwrap();
        std::thread::scope(|s| {
            s.spawn(|| new.service.find_own_step(Duration::ZERO, None));
            std::thread::sleep(Duration::from_micros(us));
            new.service.find_own_stop();
        });
        assert!(
            new.service.join_ask_txt().is_none(),
            "left after {us} us, the question stayed"
        );
    }
}

#[test]
fn another_account_at_home_finds_nobody() {
    let net = home();
    let pc = device("PC", DeviceClass::Desktop, net.clone(), false);
    pc.sign_in(ACCOUNT);
    let guest = device("Guest", DeviceClass::Mobile, net, false);
    assert_eq!(guest.service.find_own().unwrap_err().code, "no_account");
    guest.sign_in(OTHER_ACCOUNT);
    guest.look();
    wait("the guest sees the PC", 25, || {
        guest.step();
        !guest.service.families_nearby().is_empty()
    });
    assert!(guest.service.families_nearby().iter().all(|f| !f.own));
    for _ in 0..10 {
        assert!(matches!(guest.step(), OwnSearch::Looking { .. }));
    }
    assert!(pc.question().is_none());
}

/// «Нет, не я» is told to the new device, holds on every device of the
/// family and after a restart, until it is taken back.
#[test]
fn a_refusal_is_remembered_by_the_family() {
    let net = home();
    let pc = device("PC", DeviceClass::Desktop, net.clone(), false);
    pc.sign_in(ACCOUNT);
    let tv = device("TV", DeviceClass::Tv, net.clone(), false);
    tv.sign_in(ACCOUNT);
    tv.look();
    same_pictures(&tv, &[&pc]);
    pc.service
        .join_allow(&pc.question().unwrap().request_id)
        .unwrap();
    joined(&tv);

    let thief = device("MacBook Air", DeviceClass::Desktop, net, false);
    thief.sign_in(ACCOUNT);
    thief.look();
    same_pictures(&thief, &[&pc, &tv]);
    pc.service.join_decline(&pc.question().unwrap().request_id);
    wait("it hears the no", 25, || {
        matches!(thief.step(), OwnSearch::Refused(_))
    });
    assert!(!thief.service.is_paired());
    wait("the question closes on the TV", 25, || {
        tv.question().is_none() && tv.service.refused_devices().len() == 1
    });
    assert_eq!(tv.service.refused_devices()[0].name, "MacBook Air");

    // It asks again, after a restart of the PC, too.
    let pc = pc.restart();
    pc.service.set_account(Some(ACCOUNT)).unwrap();
    pc.service.start().unwrap();
    thief.service.find_own_again().unwrap();
    wait("no again", 25, || {
        assert!(pc.question().is_none() && tv.question().is_none());
        matches!(thief.step(), OwnSearch::Refused(_))
    });

    // Taken back on the TV: the question comes everywhere.
    let key = tv.service.refused_devices()[0].key.clone();
    tv.service.forgive_device(&key).unwrap();
    wait("taken back on the PC", 25, || {
        pc.service.refused_devices().is_empty()
    });
    thief.service.find_own_again().unwrap();
    same_pictures(&thief, &[&pc, &tv]);
}

/// A device with sources gives their passwords to the family it joins: at
/// home, too, nothing goes before the user said here that the pictures are
/// the same.
#[test]
fn a_device_with_sources_joins_only_after_a_yes_on_it() {
    let net = home();
    let pc = device("PC", DeviceClass::Desktop, net.clone(), false);
    pc.sign_in(ACCOUNT);
    pc.add_nas();
    let laptop = device("Laptop", DeviceClass::Desktop, net, false);
    laptop.sign_in(ACCOUNT);
    laptop.add_nas();
    laptop.look();
    pictures_match(&laptop, &[&pc], true);
    pc.service
        .join_allow(&pc.question().unwrap().request_id)
        .unwrap();
    for _ in 0..20 {
        assert!(matches!(
            laptop.step(),
            OwnSearch::Asking { confirm: true, .. }
        ));
    }
    assert!(!laptop.service.is_paired());
    laptop.service.find_own_confirm();
    assert_eq!(joined(&laptop), "PC");
}

/// A stranger who signed in asks with a new key after every «Нет, не я»:
/// after the third the family is left alone, until one is taken back.
#[test]
fn after_three_refusals_nobody_is_asked_again() {
    let pc = device("PC", DeviceClass::Desktop, None, false);
    pc.sign_in(ACCOUNT);
    let family = pc.service.offered_family_id();
    let ask = |n: usize| {
        let new = device(&format!("Phone {n}"), DeviceClass::Mobile, None, false);
        new.service.join_ask(&family).unwrap();
        pc.service
            .note_join_request(&new.config.name, &new.service.join_ask_txt().unwrap());
        assert!(
            pc.service
                .join_acks_txt()
                .iter()
                .any(|txt| new.service.note_join_ack(txt))
        );
        pc.service
            .note_join_request(&new.config.name, &new.service.join_ask_txt().unwrap());
        new
    };
    for n in 0..3 {
        let _new = ask(n);
        let q = pc.question().expect("asked");
        pc.service.join_decline(&q.request_id);
    }
    let _fourth = ask(3);
    assert!(pc.question().is_none(), "asked a fourth time");
    let first = pc.service.refused_devices()[0].key.clone();
    pc.service.forgive_device(&first).unwrap();
    assert_eq!(pc.question().expect("asked again").name, "Phone 3");
}

/// The mailbox of the account: hands what one device posts to the others,
/// and keeps a copy, as a curious service would.
#[derive(Default)]
struct Mail {
    seen: Mutex<Vec<(String, Value)>>,
    /// Frames that get lost: the step and how many of them.
    lose: Mutex<BTreeMap<&'static str, usize>>,
}

impl Mail {
    fn event(from: &str, frame: &Value) -> String {
        json!({"from": from, "device": format!("account-{from}"), "platform": "test",
               "frame": frame})
        .to_string()
    }

    /// Carries until nobody has anything to send.
    fn carry(&self, devices: &[&Device]) {
        loop {
            let mut posts = Vec::new();
            for d in devices {
                for e in d.events.try_iter() {
                    if let ServiceEvent::JoinAway(body) = e {
                        let post: Value = serde_json::from_str(&body).unwrap();
                        posts.push((d.service.device_id().to_owned(), post));
                    }
                }
            }
            if posts.is_empty() {
                return;
            }
            for (from, post) in posts {
                self.seen.lock().unwrap().push((from.clone(), post.clone()));
                let step = post["frame"]["step"].as_str().unwrap().to_owned();
                let mut lose = self.lose.lock().unwrap();
                if let Some(n) = lose.get_mut(step.as_str()).filter(|n| **n > 0) {
                    *n -= 1;
                    if *n == 0 {
                        continue;
                    }
                }
                drop(lose);
                let event = Self::event(&from, &post["frame"]);
                for d in devices {
                    let id = d.service.device_id();
                    let to = post["to"].as_array();
                    if id != from && to.is_none_or(|to| to.iter().any(|t| t == id)) {
                        d.service.join_away_frame(&event);
                    }
                }
            }
        }
    }

    fn text(&self) -> String {
        format!("{:?}", self.seen.lock().unwrap())
    }
}

/// Steps `new` until it shows its pictures.
fn asks_away(mail: &Mail, new: &Device, all: &[&Device]) -> [u8; 4] {
    let mut shown = None;
    wait("the new device shows pictures", 25, || {
        let step = new.step();
        mail.carry(all);
        if let OwnSearch::Asking {
            pictures: Some(p),
            confirm: true,
            family,
            ..
        } = step
        {
            assert!(family.away);
            shown = Some(p);
        }
        shown.is_some()
    });
    shown.unwrap()
}

fn away(name: &str, class: DeviceClass) -> Device {
    let d = device(name, class, None, true);
    d.sign_in(ACCOUNT);
    d
}

#[test]
fn away_from_home_a_tap_on_both_and_the_service_reads_nothing() {
    let (pc, phone) = (
        away("PC", DeviceClass::Desktop),
        away("iPhone", DeviceClass::Mobile),
    );
    pc.add_nas();
    let all = [&pc, &phone];
    let mail = Mail::default();
    phone.look();
    let pictures = asks_away(&mail, &phone, &all);
    let question = pc.question().unwrap();
    assert_eq!(question.pictures, Some(pictures));
    assert_eq!(question.name, "iPhone");
    assert_eq!(
        question.away.as_ref().unwrap().device,
        format!("account-{}", phone.service.device_id())
    );
    // The PC has tapped, the phone has not: nothing happens.
    pc.service.join_allow(&question.request_id).unwrap();
    for _ in 0..5 {
        phone.step();
        mail.carry(&all);
    }
    assert!(!phone.service.is_paired() && !pc.service.is_paired());
    phone.service.find_own_confirm();
    mail.carry(&all);
    assert_eq!(joined(&phone), "PC");
    assert!(pc.service.is_paired());
    assert_eq!(pc.service.family_id(), phone.service.family_id());

    // What the service has seen: no name, no family, no key.
    let seen = mail.text();
    let family = pc.service.family_id().unwrap();
    let store = |d: &Device, key: &str| {
        let key = pa_secrets::SecretKey::new(key).unwrap();
        d.store.get(&key).unwrap().unwrap().expose().to_owned()
    };
    let kept: Value = serde_json::from_str(&store(&pc, "pairing.family_key")).unwrap();
    let family_key = kept["key"].as_str().unwrap().to_owned();
    assert_eq!(family_key.len(), 64);
    for secret in [
        "iPhone",
        "PC\"",
        family.as_str(),
        family_key.as_str(),
        PASSWORD,
        "nas.local",
        "pair.",
    ] {
        assert!(!seen.contains(secret), "the mailbox saw {secret}");
    }

    // The service plays everything back: no question, no new member.
    let before = pc.service.devices().len();
    let frames: Vec<(String, Value)> = mail.seen.lock().unwrap().clone();
    for (from, post) in &frames {
        let event = Mail::event(from, &post["frame"]);
        for d in all {
            d.service.join_away_frame(&event);
        }
    }
    assert_eq!(pc.service.devices().len(), before);
    assert_eq!(phone.service.devices().len(), before);
    assert!(pc.question().is_none() && phone.question().is_none());
}

/// Without Kinolune+ nothing goes to our backend.
#[test]
fn without_a_subscription_nothing_is_posted() {
    let phone = device("iPhone", DeviceClass::Mobile, None, false);
    phone.sign_in(ACCOUNT);
    phone.look();
    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(4) {
        assert!(matches!(phone.step(), OwnSearch::Looking { .. }));
    }
    assert!(phone.plus.asked.load(Ordering::SeqCst));
    let posts = phone.events.try_iter();
    assert_eq!(
        posts
            .filter(|e| matches!(e, ServiceEvent::JoinAway(_)))
            .count(),
        0
    );
}

/// A thief of the account alone: no tap, nothing; a no is remembered; many
/// requests are not answered.
#[test]
fn a_stranger_with_the_account_gets_nothing_without_a_tap() {
    let (pc, thief) = (
        away("PC", DeviceClass::Desktop),
        away("iPhone", DeviceClass::Mobile),
    );
    pc.add_nas();
    let all = [&pc, &thief];
    let mail = Mail::default();
    thief.look();
    asks_away(&mail, &thief, &all);
    thief.service.find_own_confirm();
    for _ in 0..5 {
        thief.step();
        mail.carry(&all);
    }
    assert!(!thief.service.is_paired() && thief.names().is_empty());
    pc.service.join_decline(&pc.question().unwrap().request_id);
    wait("the no arrives", 10, || {
        mail.carry(&all);
        matches!(thief.step(), OwnSearch::Refused(_))
    });
    // Again: no question, no again.
    thief.service.find_own_again().unwrap();
    wait("no again", 25, || {
        mail.carry(&all);
        assert!(pc.question().is_none());
        matches!(thief.step(), OwnSearch::Refused(_))
    });
    // Requests that never reveal anything are tries at the pictures.
    let identity = pa_pairing::DeviceIdentity::generate("kthief").unwrap();
    let mut answers = 0;
    for _ in 0..2 * MAX_TRIES_PER_ORIGIN {
        let asker = pa_catalog::pa_sync::lan::join_away::Asker::new(
            &identity,
            "iPhone",
            pa_pairing::DeviceKind::Phone,
        )
        .unwrap();
        let frame = serde_json::to_value(asker.ask()).unwrap();
        if pc.service.join_away_frame(&Mail::event("kthief", &frame)) {
            answers += 1;
        }
    }
    assert!(answers < MAX_TRIES_PER_ORIGIN, "{answers} answered");
    assert!(pc.question().is_none(), "nothing revealed, nothing shown");
}

/// The other half of the theft: the thief does not ask, he answers with a
/// family of his own. Without a tap on the new device it does not go there.
#[test]
fn a_family_of_a_thief_gets_nobody_without_a_tap() {
    let (thief, phone) = (
        away("PC", DeviceClass::Desktop),
        away("iPhone", DeviceClass::Mobile),
    );
    phone.add_nas();
    let all = [&thief, &phone];
    let mail = Mail::default();
    phone.look();
    asks_away(&mail, &phone, &all);
    let question = thief.question().unwrap();
    thief.service.join_allow(&question.request_id).unwrap();
    for _ in 0..10 {
        phone.step();
        mail.carry(&all);
    }
    assert!(!phone.service.is_paired());
    assert!(thief.names().is_empty());
    // «Нет»: asked anew, the old request is over.
    phone.service.find_own_again().unwrap();
    assert!(matches!(phone.step(), OwnSearch::Looking { .. }));
}

#[test]
fn two_families_of_one_person_are_a_choice() {
    let (home, work, phone) = (
        away("Home PC", DeviceClass::Desktop),
        away("Work PC", DeviceClass::Desktop),
        away("iPhone", DeviceClass::Mobile),
    );
    let all = [&home, &work, &phone];
    let mail = Mail::default();
    phone.look();
    let mut families = Vec::new();
    wait("a choice", 25, || {
        let step = phone.step();
        mail.carry(&all);
        if let OwnSearch::Choose(f) = step {
            families = f;
        }
        !families.is_empty()
    });
    assert_eq!(families.len(), 2);
    assert!(home.question().is_none() && work.question().is_none());
    let pick = families.iter().find(|f| f.devices == ["Work PC"]).unwrap();
    phone.service.find_own_choose(&pick.family_id);
    asks_away(&mail, &phone, &all);
    assert!(home.question().is_none(), "told only the chosen one");
    work.service
        .join_allow(&work.question().unwrap().request_id)
        .unwrap();
    phone.service.find_own_confirm();
    mail.carry(&all);
    assert_eq!(joined(&phone), "Work PC");
    assert!(!home.service.is_paired());
}

/// A request runs out: a late tap opens nothing, and the new device asks
/// again by itself. The last message lost on the way: no second question.
#[test]
fn a_late_tap_and_a_lost_welcome() {
    let pc = device_with("PC", DeviceClass::Desktop, None, true, 6_000);
    let phone = device_with("iPhone", DeviceClass::Mobile, None, true, 6_000);
    let all = [&pc, &phone];
    for d in all {
        d.sign_in(ACCOUNT);
    }
    let mail = Mail::default();
    phone.look();
    let first = asks_away(&mail, &phone, &all);
    let late = pc.question().unwrap();
    std::thread::sleep(Duration::from_millis(6_100));
    assert!(pc.question().is_none(), "run out");
    assert_eq!(
        pc.service.join_allow(&late.request_id).unwrap_err().code,
        "expired"
    );
    let mut again = first;
    wait("asked again", 25, || {
        again = asks_away(&mail, &phone, &all);
        again != first && pc.question().is_some_and(|q| q.pictures == Some(again))
    });
    // The third `pair` is the welcome.
    mail.lose.lock().unwrap().insert("pair", 3);
    pc.service
        .join_allow(&pc.question().unwrap().request_id)
        .unwrap();
    phone.service.find_own_confirm();
    mail.carry(&all);
    assert!(pc.service.is_paired(), "the PC has let it in");
    assert!(!phone.service.is_paired(), "the phone does not know");
    wait("in without a second question", 25, || {
        assert!(pc.question().is_none());
        let step = phone.step();
        mail.carry(&all);
        if matches!(step, OwnSearch::Asking { confirm: true, .. }) {
            phone.service.find_own_confirm();
            mail.carry(&all);
        }
        matches!(step, OwnSearch::Joined(_))
    });
    assert_eq!(pc.service.family_id(), phone.service.family_id());
}
