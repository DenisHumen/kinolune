// SPDX-License-Identifier: MPL-2.0
//! SUB-039: the remote for devices away from home. The network between them
//! is a function here: what one service gives to post is what the other gets.

use std::net::{IpAddr, Ipv4Addr};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::Receiver;
use std::time::{Duration, Instant};

use pa_discovery::DeviceClass;
use pa_runtime::{Entitlements, Feature};
use pa_secrets::MemoryStore;
use pa_sync::hlc::{Hlc, system_ms};
use pa_sync::lan::service::{
    DeviceStatus, RemoteControl, ServiceConfig, ServiceEvent, SyncLibrary, SyncService, seal_key,
};
use pa_sync::remote::{COMMAND_TTL_MS, RemoteAction, RemoteFrame};
use pa_sync::{Op, OpId};

const PAUSE: &str = r#"{"v":1,"do":"pause"}"#;
const PLAYS: &str = r#"{"v":1,"title":"Night train","playing":true}"#;

/// A library with nothing in it: these tests are about the remote.
struct Empty;

impl SyncLibrary for Empty {
    fn enable(&self, _device_id: &str) -> Result<(), String> {
        Ok(())
    }
    fn disable(&self) -> Result<(), String> {
        Ok(())
    }
    fn pending(&self) -> Result<Vec<Op>, String> {
        Ok(Vec::new())
    }
    fn ack(&self, _op_id: OpId) -> Result<(), String> {
        Ok(())
    }
    fn apply(&self, _op: &Op) -> Result<bool, String> {
        Ok(false)
    }
}

/// A subscription that counts who asks.
#[derive(Default)]
struct Plus {
    active: AtomicBool,
    asked: AtomicUsize,
}

impl Plus {
    fn active() -> Arc<Self> {
        Arc::new(Self {
            active: AtomicBool::new(true),
            asked: AtomicUsize::new(0),
        })
    }

    fn asked(&self) -> usize {
        self.asked.load(Ordering::SeqCst)
    }
}

impl Entitlements for Plus {
    fn allows(&self, feature: Feature) -> bool {
        assert_eq!(feature, Feature::RemoteControl);
        self.asked.fetch_add(1, Ordering::SeqCst);
        self.active.load(Ordering::SeqCst)
    }
}

struct App {
    service: SyncService,
    events: Receiver<ServiceEvent>,
    store: Arc<MemoryStore>,
    dir: tempfile::TempDir,
}

impl App {
    fn new(name: &str, class: DeviceClass) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let store = Arc::new(MemoryStore::new());
        let config = ServiceConfig {
            bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
            mdns: None,
            ..ServiceConfig::new(dir.path(), name, class)
        };
        let service = SyncService::open(config, Arc::clone(&store) as _, Arc::new(Empty)).unwrap();
        let events = service.subscribe();
        Self {
            service,
            events,
            store,
            dir,
        }
    }

    fn id(&self) -> String {
        self.service.device_id().to_owned()
    }

    /// The remote's events so far: what to post, and what arrived.
    fn drain(&self) -> (Vec<serde_json::Value>, Vec<RemoteControl>) {
        let (mut posts, mut got) = (Vec::new(), Vec::new());
        for event in self.events.try_iter() {
            match event {
                ServiceEvent::RemoteAway(body) => posts.push(serde_json::from_str(&body).unwrap()),
                ServiceEvent::Remote(r) => got.push(r),
                _ => {}
            }
        }
        (posts, got)
    }

    /// Whether another device counts as being at home.
    fn somebody_at_home(&self) -> bool {
        let devices = self.service.devices();
        devices.iter().any(|d| !d.this_device && d.online)
    }

    fn device(&self, id: &str) -> DeviceStatus {
        let devices = self.service.devices();
        devices.into_iter().find(|d| d.device_id == id).unwrap()
    }
}

fn wait(what: &str, mut ok: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ok() {
        assert!(
            start.elapsed() < Duration::from_secs(10),
            "timed out: {what}"
        );
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// A TV and a phone of one family, linked at home.
fn at_home() -> (App, App) {
    let tv = App::new("TV", DeviceClass::Tv);
    let phone = App::new("Phone", DeviceClass::Mobile);
    phone
        .service
        .join(&tv.service.invite().unwrap().qr)
        .unwrap();
    // Admitting a device restarts the node: introduce them again then.
    let mut known = None;
    wait("linked", || {
        let now = (tv.service.sync_addr(), phone.service.sync_addr());
        if let (Some(at_tv), Some(at_phone)) = now
            && known != Some((at_tv, at_phone))
        {
            tv.service
                .peer_up(&phone.id(), DeviceClass::Mobile, at_phone);
            phone.service.peer_up(&tv.id(), DeviceClass::Tv, at_tv);
            known = Some((at_tv, at_phone));
        }
        phone.service.hub() == Some(tv.id()) && tv.device(&phone.id()).online
    });
    (tv, phone)
}

/// The same after the phone left: no link between them, both listen on the
/// event stream of the account and have Kinolune+.
fn apart() -> (App, App, Arc<Plus>) {
    let (tv, phone) = at_home();
    let plus = Plus::active();
    for (app, other) in [(&tv, &phone), (&phone, &tv)] {
        app.service.stop();
        app.service.set_entitlements(Arc::clone(&plus) as _);
        app.service
            .away_here(vec![other.id(), "someone-else".into()]);
    }
    for app in [&tv, &phone] {
        wait("no link", || !app.somebody_at_home());
    }
    tv.drain();
    phone.drain();
    (tv, phone, plus)
}

#[test]
fn a_command_and_a_state_go_away_from_home() {
    let (tv, phone, _) = apart();
    let there = phone.device(&tv.id());
    assert!(there.away && !there.online);
    assert!(!phone.device(&phone.id()).away, "this device is here");

    assert!(
        phone
            .service
            .remote_send(RemoteAction::Command, Some(&tv.id()), PAUSE)
            .unwrap()
    );
    let (posts, _) = phone.drain();
    let [post] = posts.as_slice() else {
        panic!("one request: {posts:?}");
    };
    assert_eq!(post["to"], serde_json::json!([tv.id()]));
    assert_eq!(post["frame"]["to"], tv.id());
    assert!(!post.to_string().contains("pause"), "sealed: {post}");
    let frame = post["frame"].to_string();
    assert!(tv.service.away_frame(&frame));
    assert!(!tv.service.away_frame(&frame), "once per stamp");
    let (_, got) = tv.drain();
    let [command] = got.as_slice() else {
        panic!("one command: {got:?}");
    };
    assert_eq!(command.action, RemoteAction::Command);
    assert_eq!(command.body.as_str(), PAUSE);
    assert_eq!(command.device_id, phone.id());
    assert_eq!(command.device_name.as_deref(), Some("Phone"));

    // What plays: for whoever listens, not for devices outside the family.
    assert!(
        tv.service
            .remote_send(RemoteAction::State, None, PLAYS)
            .unwrap()
    );
    let (posts, _) = tv.drain();
    assert_eq!(posts.len(), 1);
    assert_eq!(posts[0]["to"], serde_json::json!([phone.id()]));
    assert!(phone.service.away_frame(&posts[0]["frame"].to_string()));
    assert_eq!(phone.drain().1[0].body.as_str(), PLAYS);
}

#[test]
fn at_home_nobody_asks_for_the_subscription() {
    // The free app: `LocalFree` until somebody sets another.
    let (tv, phone) = at_home();
    let received = |tv: &App| {
        let mut got = Vec::new();
        wait("the command arrives at home", || {
            got.extend(tv.drain().1);
            !got.is_empty()
        });
        got
    };
    assert!(
        phone
            .service
            .remote_send(RemoteAction::Command, Some(&tv.id()), PAUSE)
            .unwrap()
    );
    assert_eq!(received(&tv)[0].body.as_str(), PAUSE);

    // The same with an ended subscription and both on the event stream.
    let ended = Arc::new(Plus::default());
    for (app, other) in [(&tv, &phone), (&phone, &tv)] {
        app.service.set_entitlements(Arc::clone(&ended) as _);
        app.service.away_here(vec![other.id()]);
    }
    phone.drain();
    assert!(
        phone
            .service
            .remote_send(RemoteAction::Command, Some(&tv.id()), PAUSE)
            .unwrap()
    );
    assert_eq!(received(&tv).len(), 1);
    assert!(phone.drain().0.is_empty(), "never both ways");
    assert!(
        tv.service
            .remote_send(RemoteAction::State, None, PLAYS)
            .unwrap()
    );
    assert_eq!(received(&phone)[0].body.as_str(), PLAYS);
    let device = phone.device(&tv.id());
    assert!(device.online && !device.away);
    assert_eq!(ended.asked(), 0, "home is free");
    assert!(tv.drain().0.is_empty(), "never both ways");
}

#[test]
fn without_the_subscription_there_is_no_second_way() {
    let (tv, phone, plus) = apart();
    plus.active.store(false, Ordering::SeqCst);
    assert!(!phone.device(&tv.id()).away);
    for (action, to) in [
        (RemoteAction::Command, Some(tv.id())),
        (RemoteAction::State, None),
    ] {
        let sent = phone
            .service
            .remote_send(action, to.as_deref(), PAUSE)
            .unwrap();
        assert!(!sent, "no way out");
    }
    assert!(phone.drain().0.is_empty());

    // With it, but the TV closed: nobody to reach, nobody asked.
    plus.active.store(true, Ordering::SeqCst);
    phone.service.away_here(Vec::new());
    let asked = plus.asked();
    assert!(!phone.device(&tv.id()).away);
    assert!(
        !phone
            .service
            .remote_send(RemoteAction::Command, Some(&tv.id()), PAUSE)
            .unwrap()
    );
    assert_eq!(plus.asked(), asked);
}

#[test]
fn a_frame_from_outside_is_checked_as_at_home() {
    let (tv, phone, _) = apart();
    // The family as the phone keeps it: its key seals frames by hand.
    let family =
        pa_pairing::Family::load(phone.store.as_ref(), &phone.dir.path().join("roster.json"))
            .unwrap()
            .unwrap();
    let key = seal_key(&family);
    let now = system_ms();
    let stamp = |device: &str, wall_ms: u64| Hlc {
        wall_ms,
        counter: 7,
        device: device.into(),
    };
    let sealed = |key, hlc, to: &str| {
        let frame = RemoteFrame::seal(key, RemoteAction::Command, hlc, Some(to), PAUSE).unwrap();
        serde_json::to_string(&frame).unwrap()
    };
    let take = |json: &str| tv.service.away_frame(json);
    let foreign = pa_sync::seal::SealKey::new("fam-other", 1, &[9; 32]);

    assert!(!take("not json"));
    assert!(!take(r#"{"action":"command"}"#));
    let late = now - COMMAND_TTL_MS - 1_000;
    assert!(
        !take(&sealed(&key, stamp(&phone.id(), late), &tv.id())),
        "late"
    );
    assert!(
        !take(&sealed(&key, stamp(&phone.id(), now), "another-tv")),
        "for another device"
    );
    assert!(
        !take(&sealed(&key, stamp("stranger", now), &tv.id())),
        "not in the roster"
    );
    assert!(
        !take(&sealed(&foreign, stamp(&phone.id(), now), &tv.id())),
        "another family's key"
    );
    let good = sealed(&key, stamp(&phone.id(), now), &tv.id());
    let mut moved: serde_json::Value = serde_json::from_str(&good).unwrap();
    moved["hlc"]["wall_ms"] = (now + 1).into();
    assert!(!take(&moved.to_string()), "a changed stamp");
    let (_, got) = tv.drain();
    assert!(got.is_empty(), "{got:?}");
    // The control: the same frame, untouched.
    assert!(take(&good));
    assert_eq!(tv.drain().1.len(), 1);
}

#[test]
fn who_listens_changes_the_devices() {
    let (tv, phone, _) = apart();
    let changed = |app: &App| {
        app.events
            .try_iter()
            .filter(|e| *e == ServiceEvent::DevicesChanged)
            .count()
    };
    phone
        .service
        .away_here(vec![tv.id(), "someone-else".into()]);
    assert_eq!(changed(&phone), 0, "the same as before");
    phone.service.away_here(Vec::new());
    assert_eq!(changed(&phone), 1);
    assert!(!phone.device(&tv.id()).away);
}
