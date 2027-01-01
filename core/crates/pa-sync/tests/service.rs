// SPDX-License-Identifier: MPL-2.0
//! UI-019 end to end in one process: two apps pair by QR code and by a
//! typed code (found over mDNS on a private port), then a progress update
//! and a "watched" mark on one appear in the other's library; unpairing
//! stops it.

use std::net::{IpAddr, Ipv4Addr};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::mpsc::Receiver;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_discovery::{
    DeviceClass, Discovery, Interfaces, MdnsBackend, MdnsConfig, PlatformAdvertiser,
    PlatformBrowser, PlatformService, PlatformSink, ServiceKind,
};
use pa_library::progress::{self, PositionReport, Thresholds};
use pa_library::rusqlite::Connection;
use pa_model::{MediaKey, MediaKind};
use pa_secrets::{Backend, MemoryStore, SecretKey, SecretStore, SecretString};
use pa_sync::account::AccountPeer as _;
use pa_sync::input::{InputAction, InputField};
use pa_sync::lan::service::{
    ALONE_FILE, InputRequest, PlatformBonjour, RemoteControl, RemoteInput, RemoteMusic,
    RemoteTwitchWatch, ServiceConfig, ServiceEvent, SyncLibrary, SyncService, TXT_SOURCES,
    source_mark,
};
use pa_sync::music::MusicAction;
use pa_sync::remote::RemoteAction;
use pa_sync::twitch_auth::Left;
use pa_sync::twitch_watch::TwitchWatchAction;
use pa_sync::{Op, OpId, Replica, outbox};

/// A library like the app's catalog: one database and a replica while
/// sync is on.
struct TestLibrary {
    conn: Mutex<Connection>,
    replica: Mutex<Option<Replica>>,
    left: Mutex<Option<Left>>,
    /// Something new that was no op.
    brought: AtomicBool,
}

impl TestLibrary {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            conn: Mutex::new(pa_library::open_in_memory().unwrap()),
            replica: Mutex::new(None),
            left: Mutex::new(None),
            brought: AtomicBool::new(false),
        })
    }

    /// The player reports a position (what `Catalog::save_progress` does).
    fn play(&self, key: &MediaKey, position_ms: u64) {
        let mut conn = self.conn.lock().unwrap();
        let mut replica = self.replica.lock().unwrap();
        let replica = replica.as_mut().expect("sync is on");
        let report = PositionReport {
            profile_id: 1,
            key: key.clone(),
            kind: MediaKind::Movie,
            position_ms,
            duration_ms: Some(6_000_000),
        };
        progress::report_position(
            &mut conn,
            replica,
            &Thresholds::default(),
            &report,
            now_ms(),
        )
        .unwrap();
    }

    fn position(&self, key: &MediaKey) -> Option<(u64, bool)> {
        let conn = self.conn.lock().unwrap();
        progress::get(&conn, 1, key)
            .unwrap()
            .map(|p| (p.position_ms, p.watched))
    }
}

impl SyncLibrary for TestLibrary {
    fn enable(&self, device_id: &str) -> Result<(), String> {
        let mut r = self.replica.lock().unwrap();
        if r.as_ref().is_none_or(|r| r.device_id() != device_id) {
            *r = Some(Replica::new(device_id).map_err(|e| e.to_string())?);
        }
        Ok(())
    }

    fn disable(&self) -> Result<(), String> {
        *self.replica.lock().unwrap() = None;
        Ok(())
    }

    fn leave(&self, left: Left) -> Result<(), String> {
        *self.left.lock().unwrap() = Some(left);
        self.disable()
    }

    fn pending(&self) -> Result<Vec<Op>, String> {
        let conn = self.conn.lock().unwrap();
        outbox::compact(&conn).map_err(|e| e.to_string())?;
        Ok(outbox::due(&conn, i64::MAX, 256)
            .map_err(|e| e.to_string())?
            .into_iter()
            .map(|p| p.op)
            .collect())
    }

    fn ack(&self, op_id: OpId) -> Result<(), String> {
        let conn = self.conn.lock().unwrap();
        outbox::ack(&conn, op_id).map_err(|e| e.to_string())?;
        Ok(())
    }

    fn apply(&self, op: &Op) -> Result<bool, String> {
        let conn = self.conn.lock().unwrap();
        let mut r = self.replica.lock().unwrap();
        let Some(r) = r.as_mut() else {
            return Ok(false);
        };
        r.receive_into(&conn, op, now_ms())
            .map_err(|e| e.to_string())
    }

    fn chat_brought(&self) -> bool {
        self.brought.swap(false, Ordering::SeqCst)
    }
}

fn now_ms() -> i64 {
    i64::try_from(
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_millis(),
    )
    .unwrap()
}

fn private_port() -> u16 {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .subsec_nanos();
    let n = nanos.wrapping_add(NEXT.fetch_add(7919, Ordering::Relaxed)) ^ std::process::id();
    30_000 + u16::try_from(n % 20_000).unwrap()
}

struct App {
    service: SyncService,
    library: Arc<TestLibrary>,
    _dir: tempfile::TempDir,
}

fn app(name: &str, class: DeviceClass, mdns: Option<MdnsConfig>) -> App {
    app_with(name, class, mdns, Arc::new(MemoryStore::new()))
}

fn app_with(
    name: &str,
    class: DeviceClass,
    mdns: Option<MdnsConfig>,
    store: Arc<dyn SecretStore>,
) -> App {
    let dir = tempfile::tempdir().unwrap();
    let library = TestLibrary::new();
    let config = ServiceConfig {
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        mdns,
        flush_interval: Duration::from_millis(200),
        find_timeout: Duration::from_secs(5),
        ..ServiceConfig::new(dir.path(), name, class)
    };
    let service =
        SyncService::open(config, store, Arc::clone(&library) as Arc<dyn SyncLibrary>).unwrap();
    App {
        service,
        library,
        _dir: dir,
    }
}

/// Without mDNS the devices learn each other's sync address by hand.
fn introduce(a: &App, b: &App) {
    assert!(introduce_running(a, b), "both nodes run");
}

/// Like [`introduce`], for devices that may be restarting their node
/// (after admitting a new device): false, and nothing done, while one of
/// them has no node; the caller tries again.
fn introduce_running(a: &App, b: &App) -> bool {
    let (Some(pa), Some(pb)) = (a.service.sync_addr(), b.service.sync_addr()) else {
        return false;
    };
    a.service
        .peer_up(b.service.device_id(), DeviceClass::Mobile, pb);
    b.service
        .peer_up(a.service.device_id(), DeviceClass::Desktop, pa);
    true
}

fn wait(what: &str, limit: Duration, mut ok: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ok() {
        assert!(start.elapsed() < limit, "timed out: {what}");
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// Waits up to 5 s for an event matching `ok`, skipping others. Events
/// are emitted after the state change they report, so a test that has
/// seen the state must still wait for its event.
fn saw(events: &Receiver<ServiceEvent>, what: &str, ok: impl Fn(&ServiceEvent) -> bool) {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match events.recv_timeout(left) {
            Ok(e) if ok(&e) => return,
            Ok(_) => {}
            Err(_) => panic!("no {what}"),
        }
    }
}

fn movie(n: u32) -> MediaKey {
    format!("tmdb:movie:{n}").parse().unwrap()
}

#[test]
fn pair_by_qr_then_progress_and_watched_sync() {
    let pc = app("Desktop", DeviceClass::Desktop, None);
    let phone = app("Phone", DeviceClass::Mobile, None);
    let pc_events = pc.service.subscribe();
    assert!(pc.service.devices().is_empty());
    assert!(!pc.service.start().unwrap(), "nothing to sync alone");

    // A wrong code costs an attempt but keeps the invitation.
    let invite = pc.service.invite().unwrap();
    assert_eq!(invite.code.len(), 6);
    assert!(invite.qr.starts_with("projectalpha://pair?"));
    let wrong = if invite.code == "000000" {
        "111111"
    } else {
        "000000"
    };
    let qr_wrong = invite
        .qr
        .replace(&format!("c={}", invite.code), &format!("c={wrong}"));
    assert_eq!(
        phone.service.join(&qr_wrong).unwrap_err().code,
        "wrong_code"
    );
    assert!(pc.service.invite_addr().is_some());

    let inviter = phone.service.join(&invite.qr).unwrap();
    assert_eq!(inviter.device_id, pc.service.device_id());
    assert_eq!(inviter.name, "Desktop");
    assert!(phone.service.is_paired());
    wait("pc sees the pairing", Duration::from_secs(5), || {
        pc.service.is_paired() && pc.service.is_running()
    });
    assert!(phone.service.is_running());
    saw(
        &pc_events,
        "Paired event",
        |e| matches!(e, ServiceEvent::Paired { device_id, .. } if device_id == phone.service.device_id()),
    );

    let names: Vec<String> = pc.service.devices().into_iter().map(|d| d.name).collect();
    assert_eq!(names, ["Desktop", "Phone"]);
    assert!(pc.service.devices()[0].this_device);
    assert_eq!(
        phone.service.devices()[1].fingerprint,
        pc.service.fingerprint()
    );

    introduce(&pc, &phone);
    wait(
        "phone links to the desktop hub",
        Duration::from_secs(10),
        || phone.service.hub().as_deref() == Some(pc.service.device_id()),
    );
    wait("both online", Duration::from_secs(5), || {
        pc.service.devices().iter().all(|d| d.online)
            && phone.service.devices().iter().all(|d| d.online)
    });

    // Progress on the desktop shows up on the phone…
    let phone_events = phone.service.subscribe();
    pc.library.play(&movie(603), 1_200_000);
    pc.service.flush();
    wait(
        "progress reaches the phone",
        Duration::from_secs(10),
        || phone.library.position(&movie(603)) == Some((1_200_000, false)),
    );
    // The event follows the write the wait above saw.
    saw(&phone_events, "LibraryChanged", |e| {
        *e == ServiceEvent::LibraryChanged
    });
    // …and the other way round, with "watched" past 95 %.
    phone.library.play(&movie(604), 5_900_000);
    phone.service.flush();
    wait(
        "watched reaches the desktop",
        Duration::from_secs(10),
        || pc.library.position(&movie(604)) == Some((5_900_000, true)),
    );
    // The phone's ops were acknowledged by its hub.
    wait("outbox drained", Duration::from_secs(5), || {
        let conn = phone.library.conn.lock().unwrap();
        outbox::len(&conn).unwrap() == 0
    });

    // Unpairing the phone on the desktop: the desktop is alone, stops, and
    // its later changes stay local.
    pc.service.unpair(phone.service.device_id()).unwrap();
    assert_eq!(pc.service.devices().len(), 1);
    assert!(!pc.service.is_paired());
    assert!(!pc.service.is_running());
    // BUG-045: the library learns that it was the last other device.
    assert_eq!(*pc.library.left.lock().unwrap(), Some(Left::Alone));
}

/// BUG-641: a removed device hears of it when it connects next, and may
/// come back: the family never takes its old keys again, so it has new ones.
#[test]
fn a_removed_device_hears_of_it_and_can_come_back() {
    let pc = app("PC", DeviceClass::Desktop, None);
    let tv = app("TV", DeviceClass::Tv, None);
    let phone = app("Phone", DeviceClass::Mobile, None);
    for a in [&tv, &phone] {
        a.service.join(&pc.service.invite().unwrap().qr).unwrap();
        wait("paired", Duration::from_secs(10), || {
            [&pc, a]
                .iter()
                .all(|a| a.service.is_paired() && a.service.sync_addr().is_some())
        });
    }
    introduce(&pc, &tv);
    let old = phone.service.fingerprint();
    // The phone is away while the PC removes it.
    pc.service.unpair(phone.service.device_id()).unwrap();
    assert!(phone.service.is_paired());
    // The PC restarts its node after a removal, and a dial to the old one is
    // tried again only after a pause: on a busy machine, longer than the wait.
    let mut told = Instant::now();
    introduce(&pc, &phone);
    wait("the phone hears of it", Duration::from_secs(30), || {
        if told.elapsed() > Duration::from_secs(3) && introduce_running(&pc, &phone) {
            told = Instant::now();
        }
        !phone.service.is_paired() && !phone.service.is_running()
    });
    assert_eq!(*phone.library.left.lock().unwrap(), Some(Left::Removed));
    assert_ne!(phone.service.fingerprint(), old);
    // Let in once more, under its old name.
    phone
        .service
        .join(&pc.service.invite().unwrap().qr)
        .unwrap();
    wait("both are in", Duration::from_secs(10), || {
        [&pc, &phone]
            .iter()
            .all(|a| a.service.is_paired() && a.service.sync_addr().is_some())
    });
    introduce(&pc, &phone);
    pc.library.play(&movie(603), 1_200_000);
    pc.service.flush();
    wait(
        "progress reaches the phone",
        Duration::from_secs(10),
        || phone.library.position(&movie(603)) == Some((1_200_000, false)),
    );
}

/// BUG-641: the same for one that left by itself.
#[test]
fn a_device_that_left_can_come_back() {
    let pc = app("PC", DeviceClass::Desktop, None);
    let phone = app("Phone", DeviceClass::Mobile, None);
    phone
        .service
        .join(&pc.service.invite().unwrap().qr)
        .unwrap();
    phone.service.unpair(phone.service.device_id()).unwrap();
    pc.service.unpair(phone.service.device_id()).unwrap();
    phone
        .service
        .join(&pc.service.invite().unwrap().qr)
        .unwrap();
    wait("both are in", Duration::from_secs(10), || {
        phone.service.is_paired() && pc.service.is_paired()
    });
}

/// BUG-641: an app before it left the family but kept the keys. The first
/// start without a family gives new ones, once; in a family they stay.
#[test]
fn keys_left_over_from_a_family_are_replaced_once() {
    let store = Arc::new(MemoryStore::new());
    let dir = tempfile::tempdir().unwrap();
    let open = || {
        let config = ServiceConfig {
            bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
            ..ServiceConfig::new(dir.path(), "Phone", DeviceClass::Mobile)
        };
        SyncService::open(config, store.clone(), TestLibrary::new()).unwrap()
    };
    let mark = dir.path().join("own-keys");
    let phone = open();
    let (id, old) = (phone.device_id().to_owned(), phone.fingerprint());
    drop(phone);
    std::fs::remove_file(&mark).unwrap();
    let phone = open();
    let new = phone.fingerprint();
    assert_eq!(phone.device_id(), id);
    assert_ne!(new, old);
    drop(phone);
    let phone = open();
    assert_eq!(phone.fingerprint(), new);

    let pc = app("PC", DeviceClass::Desktop, None);
    phone.join(&pc.service.invite().unwrap().qr).unwrap();
    drop(phone);
    std::fs::remove_file(&mark).unwrap();
    let phone = open();
    assert!(phone.is_paired());
    assert_eq!(phone.fingerprint(), new);
}

/// BUG-724: the secrets outlive the files of an app that was in a family.
/// Under the old id it would take its journal in the cloud for its own and
/// begin it anew.
#[test]
fn a_reinstall_in_a_family_is_another_device() {
    let store = Arc::new(MemoryStore::new());
    let open = |dir: &std::path::Path| {
        let config = ServiceConfig {
            bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
            ..ServiceConfig::new(dir, "Phone", DeviceClass::Mobile)
        };
        SyncService::open(config, store.clone(), TestLibrary::new()).unwrap()
    };
    let (first, second, third) = (
        tempfile::tempdir().unwrap(),
        tempfile::tempdir().unwrap(),
        tempfile::tempdir().unwrap(),
    );
    let phone = open(first.path());
    let old = phone.device_id().to_owned();
    let pc = app("PC", DeviceClass::Desktop, None);
    phone.join(&pc.service.invite().unwrap().qr).unwrap();
    drop(phone);

    let phone = open(second.path());
    let id = phone.device_id().to_owned();
    assert_ne!(id, old);
    assert!(!phone.is_paired());
    // The journal under the old id is still its own.
    assert!(phone.account_state().devices.contains(&old));
    drop(phone);
    // Once, and only after a family.
    let phone = open(second.path());
    assert_eq!(phone.device_id(), id);
    drop(phone);
    assert_eq!(open(third.path()).device_id(), id);
}

#[test]
fn pair_by_typed_code_over_mdns() {
    let mdns = MdnsConfig {
        port: Some(private_port()),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    };
    let tv = app("TV", DeviceClass::Tv, Some(mdns.clone()));
    let phone = app("Phone", DeviceClass::Mobile, Some(mdns));
    let invite = tv.service.invite().unwrap();
    assert_eq!(
        phone.service.join("12345").unwrap_err().code,
        "invalid_code"
    );
    let inviter = phone.service.join(&invite.code).unwrap();
    assert_eq!(inviter.device_id, tv.service.device_id());
    wait("tv paired", Duration::from_secs(5), || {
        tv.service.is_running()
    });
    // The two find each other over mDNS and sync.
    wait("phone links to the TV", Duration::from_secs(15), || {
        phone.service.hub().as_deref() == Some(tv.service.device_id())
    });
    phone.library.play(&movie(1), 600_000);
    phone.service.flush();
    wait("progress reaches the TV", Duration::from_secs(10), || {
        tv.library.position(&movie(1)) == Some((600_000, false))
    });
    // A paired device cannot join another family before it unpairs.
    let other = app("Other", DeviceClass::Desktop, None);
    let qr = other.service.invite().unwrap().qr;
    assert_eq!(phone.service.join(&qr).unwrap_err().code, "already_paired");
    // Leaving: the phone forgets the family.
    phone.service.unpair(phone.service.device_id()).unwrap();
    assert!(phone.service.devices().is_empty());
    assert!(!phone.service.is_running());
    assert_eq!(*phone.library.left.lock().unwrap(), Some(Left::Removed));
}

/// SYNC-003: heartbeats reach the other device without touching the
/// outbox, "playing elsewhere" follows the state, a takeover reaches the
/// other device, and a pull before playing returns within its timeout.
#[test]
fn playback_session_heartbeat_and_takeover() {
    use pa_sync::handoff::{PULL_TIMEOUT_MS, ResumePoint};
    use pa_sync::proto::PlayState;

    let pc = app("Desktop", DeviceClass::Desktop, None);
    let phone = app("Phone", DeviceClass::Mobile, None);
    phone
        .service
        .join(&pc.service.invite().unwrap().qr)
        .unwrap();
    wait("pc running", Duration::from_secs(5), || {
        pc.service.is_running()
    });
    introduce(&pc, &phone);
    wait("phone links to the hub", Duration::from_secs(10), || {
        phone.service.hub().as_deref() == Some(pc.service.device_id())
    });
    let pc_events = pc.service.subscribe();
    let key = movie(603);

    // The phone plays: the desktop sees it playing, nothing is queued.
    phone
        .service
        .heartbeat(
            "default",
            &key,
            120_000,
            Some(6_000_000),
            PlayState::Playing,
        )
        .unwrap();
    wait(
        "heartbeat reaches the desktop",
        Duration::from_secs(5),
        || pc.service.playing_elsewhere().len() == 1,
    );
    let now = pc.service.playing_elsewhere()[0].clone();
    assert_eq!(now.hlc.device, phone.service.device_id());
    assert_eq!(now.ttl_ms, Some(pa_sync::handoff::PLAYING_TTL_MS));
    assert!(phone.service.playing_elsewhere().is_empty(), "not its own");
    let remote = pc.service.remote_playback("default", &key).unwrap();
    assert_eq!(remote.position_ms, 120_000);
    assert!(pc.service.remote_playback("kids", &key).is_none());
    for a in [&pc, &phone] {
        let conn = a.library.conn.lock().unwrap();
        assert_eq!(outbox::len(&conn).unwrap(), 0, "ephemeral");
        assert!(progress::get(&conn, 1, &key).unwrap().is_none());
    }
    // The node caches the heartbeat before the service reports it.
    saw(
        &pc_events,
        "Playback event",
        |e| matches!(e, ServiceEvent::Playback(u) if u.position_ms == 120_000),
    );

    // The desktop takes over: the phone hears it; its paused heartbeat
    // ends "playing elsewhere" but stays the resume point.
    let phone_events = phone.service.subscribe();
    pc.service.start_playing("default", &key).unwrap();
    let start = Instant::now();
    let takeover = loop {
        let left = Duration::from_secs(5).saturating_sub(start.elapsed());
        if let ServiceEvent::Takeover(t) = phone_events.recv_timeout(left).expect("takeover") {
            break t;
        }
    };
    assert_eq!(takeover.key, key);
    assert_eq!(takeover.hlc.device, pc.service.device_id());
    // The phone's clock has seen the desktop's stamp: its pause orders after.
    phone
        .service
        .heartbeat("default", &key, 125_000, Some(6_000_000), PlayState::Paused)
        .unwrap();
    wait("pause reaches the desktop", Duration::from_secs(5), || {
        pc.service
            .remote_playback("default", &key)
            .is_some_and(|u| u.state == PlayState::Paused)
    });
    let paused = pc.service.remote_playback("default", &key).unwrap();
    assert!(paused.hlc > takeover.hlc);
    assert!(pc.service.playing_elsewhere().is_empty());
    assert_eq!(
        ResumePoint::from_update(&paused).position_at(paused.hlc.wall_ms + 60_000),
        125_000
    );

    // A pull before playing: the phone asks its hub, which answers fast;
    // the hub itself has nobody to ask.
    let t = Instant::now();
    assert!(
        phone
            .service
            .refresh(Duration::from_millis(PULL_TIMEOUT_MS))
    );
    assert!(t.elapsed() < Duration::from_millis(PULL_TIMEOUT_MS + 200));
    assert!(pc.service.refresh(Duration::from_millis(PULL_TIMEOUT_MS)));
}

/// Waits up to 5 s for an `input` event matching `ok` and returns it.
fn input_event(
    events: &Receiver<ServiceEvent>,
    what: &str,
    ok: impl Fn(&RemoteInput) -> bool,
) -> RemoteInput {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match events.recv_timeout(left) {
            Ok(ServiceEvent::Input(i)) if ok(&i) => return i,
            Ok(_) => {}
            Err(_) => panic!("no {what}"),
        }
    }
}

fn text_of(i: &RemoteInput) -> Option<&str> {
    i.text.as_deref().map(String::as_str)
}

#[test]
fn remote_input_from_tv_to_phone() {
    // UI-027: a field focused on the TV opens input on the phone; text and
    // a password typed there reach the TV (the password sealed); a cancel
    // on either side ends the session on the other.
    let tv = app("TV", DeviceClass::Tv, None);
    let phone = app("Phone", DeviceClass::Mobile, None);
    let request = |field, label: Option<&str>, secret, text: &str| InputRequest {
        field,
        label: label.map(str::to_owned),
        secret,
        text: text.to_owned(),
    };
    assert_eq!(
        tv.service
            .input_request(&request(InputField::Search, None, false, ""))
            .unwrap(),
        None,
        "nobody to ask before pairing"
    );
    phone
        .service
        .join(&tv.service.invite().unwrap().qr)
        .unwrap();
    wait("tv running", Duration::from_secs(5), || {
        tv.service.is_running()
    });
    introduce(&tv, &phone);
    wait("phone links to the tv", Duration::from_secs(10), || {
        phone.service.hub().as_deref() == Some(tv.service.device_id())
    });
    let tv_events = tv.service.subscribe();
    let phone_events = phone.service.subscribe();

    // Search: the request carries what the field holds.
    let search = tv
        .service
        .input_request(&request(InputField::Search, Some("Search"), false, "mat"))
        .unwrap()
        .unwrap();
    let req = input_event(&phone_events, "search request", |i| {
        i.action == InputAction::Request
    });
    assert_eq!(req.session, search);
    assert_eq!(req.device_id, tv.service.device_id());
    assert_eq!(req.device_name.as_deref(), Some("TV"));
    assert_eq!(req.field, Some(InputField::Search));
    assert_eq!(req.label.as_deref(), Some("Search"));
    assert_eq!(text_of(&req), Some("mat"));
    let to = Some(tv.service.device_id());
    phone
        .service
        .input_send(&search, to, InputAction::Open, None, false)
        .unwrap();
    let open = input_event(&tv_events, "open", |i| i.action == InputAction::Open);
    assert_eq!(open.device_name.as_deref(), Some("Phone"));
    for text in ["matr", "matrix"] {
        phone
            .service
            .input_send(&search, to, InputAction::Text, Some(text), false)
            .unwrap();
    }
    let typed = input_event(&tv_events, "text", |i| text_of(i) == Some("matrix"));
    assert_eq!(typed.session, search);
    phone
        .service
        .input_send(&search, to, InputAction::Submit, Some("matrix"), false)
        .unwrap();
    input_event(&tv_events, "submit", |i| i.action == InputAction::Submit);

    // A password: the request is empty and secret, the text comes back
    // sealed, nothing prints or keeps it.
    let password = tv
        .service
        .input_request(&request(
            InputField::Password,
            Some("Password"),
            true,
            "old",
        ))
        .unwrap()
        .unwrap();
    let req = input_event(&phone_events, "password request", |i| i.session == password);
    assert!(req.secret);
    assert!(req.text.is_none(), "a secret field starts empty");
    phone
        .service
        .input_send(&password, to, InputAction::Text, Some("hunter2"), true)
        .unwrap();
    let got = input_event(&tv_events, "password", |i| i.session == password);
    assert_eq!(text_of(&got), Some("hunter2"));
    assert!(got.secret);
    assert!(!format!("{got:?}").contains("hunter2"));
    for a in [&tv, &phone] {
        assert!(
            a.service
                .journal_frames()
                .iter()
                .all(|f| !f.contains("hunter2") && !f.contains("\"input\"")),
            "ephemeral"
        );
        let conn = a.library.conn.lock().unwrap();
        assert_eq!(outbox::len(&conn).unwrap(), 0);
    }

    // Cancel on the TV (the field lost focus) closes the phone's sheet.
    tv.service
        .input_send(&password, None, InputAction::Cancel, None, false)
        .unwrap();
    input_event(&phone_events, "cancel from the tv", |i| {
        i.session == password && i.action == InputAction::Cancel
    });
    // And the other way round.
    let pin = tv
        .service
        .input_request(&request(InputField::Pin, None, true, ""))
        .unwrap()
        .unwrap();
    input_event(&phone_events, "pin request", |i| i.session == pin);
    phone
        .service
        .input_send(&pin, to, InputAction::Cancel, None, false)
        .unwrap();
    input_event(&tv_events, "cancel from the phone", |i| {
        i.session == pin && i.action == InputAction::Cancel
    });
}

/// SYNC-014 (ADR-0137): a progress save goes out at once (the library calls
/// `flush` after it), not with the next batch: with the default 2 s batch
/// interval both directions — desktop hub to phone and phone to hub — see
/// every position in under a second.
#[test]
fn progress_reaches_the_other_device_within_a_second() {
    let slow = |name: &str, class: DeviceClass| {
        let dir = tempfile::tempdir().unwrap();
        let library = TestLibrary::new();
        let config = ServiceConfig {
            bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
            mdns: None,
            ..ServiceConfig::new(dir.path(), name, class)
        };
        assert_eq!(config.flush_interval, Duration::from_secs(2));
        let service = SyncService::open(
            config,
            Arc::new(MemoryStore::new()),
            Arc::clone(&library) as Arc<dyn SyncLibrary>,
        )
        .unwrap();
        App {
            service,
            library,
            _dir: dir,
        }
    };
    let pc = slow("Desktop", DeviceClass::Desktop);
    let phone = slow("Phone", DeviceClass::Mobile);
    let invite = pc.service.invite().unwrap();
    phone.service.join(&invite.qr).unwrap();
    wait("pc sees the pairing", Duration::from_secs(5), || {
        pc.service.is_paired() && pc.service.is_running()
    });
    introduce(&pc, &phone);
    wait("phone links to the hub", Duration::from_secs(10), || {
        phone.service.hub().as_deref() == Some(pc.service.device_id())
    });
    let mut worst = Duration::ZERO;
    for (from, to) in [(&pc, &phone), (&phone, &pc)] {
        for second in 1..=5u64 {
            let position = 60_000 + second * 1_000;
            let start = Instant::now();
            from.library.play(&movie(700), position);
            from.service.flush();
            while to.library.position(&movie(700)).map(|p| p.0) != Some(position) {
                assert!(
                    start.elapsed() < Duration::from_secs(1),
                    "{position} took over a second"
                );
                std::thread::sleep(Duration::from_millis(5));
            }
            worst = worst.max(start.elapsed());
        }
    }
    println!("worst LAN progress latency: {worst:?}");
}

/// Waits up to 5 s for a `music` event matching `ok` and returns it.
fn music_event(
    events: &Receiver<ServiceEvent>,
    what: &str,
    ok: impl Fn(&RemoteMusic) -> bool,
) -> RemoteMusic {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match events.recv_timeout(left) {
            Ok(ServiceEvent::Music(m)) if ok(&m) => return m,
            Ok(_) => {}
            Err(_) => panic!("no {what}"),
        }
    }
}

#[test]
fn music_handoff_push_and_pull() {
    // MUS-015: the phone hands its queue to the TV (sealed, only the TV
    // gets it); the TV pulls it back and the phone answers in the same
    // session.
    let tv = app("TV", DeviceClass::Tv, None);
    let phone = app("Phone", DeviceClass::Mobile, None);
    assert_eq!(
        phone
            .service
            .music_send(tv.service.device_id(), MusicAction::Pull, None, None)
            .unwrap(),
        None,
        "nobody to hand to before pairing"
    );
    phone
        .service
        .join(&tv.service.invite().unwrap().qr)
        .unwrap();
    wait("tv running", Duration::from_secs(5), || {
        tv.service.is_running()
    });
    introduce(&tv, &phone);
    wait("phone links to the tv", Duration::from_secs(10), || {
        phone.service.hub().as_deref() == Some(tv.service.device_id())
    });
    let tv_events = tv.service.subscribe();
    let phone_events = phone.service.subscribe();

    let queue = r#"{"v":1,"tracks":[{"title":"Song","artist":"Band"}],"positionMs":61000}"#;
    let push = phone
        .service
        .music_send(tv.service.device_id(), MusicAction::Push, Some(queue), None)
        .unwrap()
        .unwrap();
    let got = music_event(&tv_events, "push", |m| m.action == MusicAction::Push);
    assert_eq!(got.session, push);
    assert_eq!(got.device_id, phone.service.device_id());
    assert_eq!(got.device_name.as_deref(), Some("Phone"));
    assert_eq!(got.queue.as_deref().map(String::as_str), Some(queue));
    assert!(!format!("{got:?}").contains("Song"));

    // A push without a queue is refused before it leaves.
    assert!(
        phone
            .service
            .music_send(tv.service.device_id(), MusicAction::Push, None, None)
            .is_err()
    );

    let pull = tv
        .service
        .music_send(phone.service.device_id(), MusicAction::Pull, None, None)
        .unwrap()
        .unwrap();
    let asked = music_event(&phone_events, "pull", |m| m.action == MusicAction::Pull);
    assert_eq!(asked.session, pull);
    assert_eq!(asked.queue, None);
    phone
        .service
        .music_send(
            tv.service.device_id(),
            MusicAction::Push,
            Some(queue),
            Some(&pull),
        )
        .unwrap();
    let back = music_event(&tv_events, "answer", |m| m.session == pull);
    assert_eq!(back.action, MusicAction::Push);

    // Frames for another device never reach this one.
    phone
        .service
        .music_send("someone-else", MusicAction::Pull, None, None)
        .unwrap();
    assert!(
        tv_events
            .recv_timeout(Duration::from_millis(500))
            .map(|e| !matches!(e, ServiceEvent::Music(_)))
            .unwrap_or(true)
    );
}

/// Phone and tablet of one family (paired by QR code, linked by hand).
fn family_of_two(mdns: Option<MdnsConfig>) -> (App, App) {
    let phone = app("Phone", DeviceClass::Mobile, mdns.clone());
    let tablet = app("Tablet", DeviceClass::Mobile, mdns);
    let invite = phone.service.invite().unwrap();
    tablet.service.join(&invite.qr).unwrap();
    wait("family of two runs", Duration::from_secs(5), || {
        phone.service.is_running() && tablet.service.is_running()
    });
    (phone, tablet)
}

/// SYNC-015: a new TV asks to join, the phone allows it with one tap
/// (after a stranger tried the invitation), and the TV gets progress.
/// Without the tap it gets nothing; a declined device is not shown again;
/// a flood of requests is capped.
#[test]
fn join_family_without_a_code_after_one_tap() {
    let (phone, tablet) = family_of_two(None);
    introduce(&phone, &tablet);
    let family = phone.service.family_id().unwrap();
    let tv = app("Living room TV", DeviceClass::Tv, None);
    let phone_events = phone.service.subscribe();

    // The TV asks; the phone answers; the TV reveals; both show the same
    // short code (BUG-043: no code before the answer).
    let shown = tv.service.join_ask(&family).unwrap();
    assert_eq!(shown.short_code, None);
    assert_eq!(tv.service.join_ask_code(), None);
    assert_eq!(tv.service.join_ask_pictures(), None);
    let txt = tv.service.join_ask_txt().unwrap();
    assert!(!phone.service.note_join_request("Living room TV abc", &txt));
    assert!(phone.service.join_requests().is_empty());
    let acks = phone.service.join_acks_txt();
    assert_eq!(acks.len(), 1);
    assert!(tv.service.note_join_ack(&acks[0]));
    assert!(!tv.service.note_join_ack(&acks[0]));
    let code = tv.service.join_ask_code().expect("code after the answer");
    assert_eq!(code.len(), 9);
    // SUB-043: and the same four pictures.
    let pictures = tv.service.join_ask_pictures().expect("both know them");
    let txt = tv.service.join_ask_txt().unwrap();
    assert!(phone.service.note_join_request("Living room TV abc", &txt));
    assert!(!phone.service.note_join_request("Living room TV abc", &txt));
    saw(&phone_events, "JoinRequestsChanged", |e| {
        matches!(e, ServiceEvent::JoinRequestsChanged)
    });
    assert_eq!(phone.service.join_requests()[0].pictures, Some(pictures));
    let requests = phone.service.join_requests();
    assert_eq!(requests.len(), 1);
    let request = &requests[0];
    assert_eq!(request.name, "Living room TV");
    assert_eq!(request.device_id, tv.service.device_id());
    assert_eq!(request.kind, pa_pairing::DeviceKind::Tv);
    assert_eq!(request.short_code, code);
    assert!(!request.duplicate_name);

    // Without a tap: nothing reaches the TV.
    assert!(
        tv.service
            .join_ask_wait(Duration::from_millis(600), None)
            .unwrap()
            .is_none()
    );
    assert!(tv.service.devices().is_empty());
    assert!(!tv.service.is_running());

    // One tap. A stranger on the LAN knows the (public) code and races
    // to the invitation first: refused, it is not the allowed key.
    phone.service.join_allow(&request.request_id).unwrap();
    assert!(phone.service.join_requests().is_empty());
    assert_eq!(
        phone
            .service
            .join_allow(&request.request_id)
            .unwrap_err()
            .code,
        "expired"
    );
    let addr = phone.service.invite_addr().unwrap();
    let ask = pa_sync::lan::join::JoinAsk::from_txt(|k| {
        txt.iter().find(|(n, _)| n == k).map(|(_, v)| v.as_str())
    })
    .unwrap();
    let stranger = pa_pairing::DeviceIdentity::generate("kstranger").unwrap();
    let rt = tokio::runtime::Runtime::new().unwrap();
    let raced = rt.block_on(pa_sync::lan::pair::join(
        addr,
        pa_sync::lan::pair::JoinAs {
            identity: &stranger,
            name: "Living room TV",
            kind: pa_pairing::DeviceKind::Tv,
        },
        &ask.code().expect("revealed"),
        None,
    ));
    assert!(raced.is_err(), "a stranger must not join");
    assert!(
        phone
            .service
            .devices()
            .iter()
            .all(|d| d.name != "Living room TV")
    );

    // The TV joins the family it asked for.
    let inviter = tv
        .service
        .join_ask_wait(Duration::from_secs(10), Some(addr))
        .unwrap()
        .expect("joined");
    assert_eq!(inviter.device_id, phone.service.device_id());
    assert!(tv.service.is_paired());
    assert_eq!(tv.service.family_id().as_deref(), Some(family.as_str()));
    assert!(tv.service.join_ask_txt().is_none());
    wait("phone admits the TV", Duration::from_secs(5), || {
        phone.service.devices().len() == 3
    });

    // Progress of the phone reaches the TV (the phone restarts its node
    // after admitting it: introduce them until they link; while the node
    // restarts it has no address).
    phone.library.play(&movie(15), 420_000);
    phone.service.flush();
    wait("progress reaches the TV", Duration::from_secs(15), || {
        introduce_running(&phone, &tv);
        std::thread::sleep(Duration::from_millis(200));
        tv.library.position(&movie(15)) == Some((420_000, false))
    });

    // A declined device is not shown again (a flood: see
    // join_requests_survive_a_flood).
    let pc = app("PC", DeviceClass::Desktop, None);
    pc.service.join_ask(&family).unwrap();
    let pc_txt = ask_answered(&pc, &phone, "PC 1", None);
    let id = phone.service.join_requests()[0].request_id.clone();
    phone.service.join_decline(&id);
    assert!(!phone.service.note_join_request("PC 1", &pc_txt));
    assert!(phone.service.join_requests().is_empty());
    // Another family's request is not shown at all.
    let other = app("Other", DeviceClass::Desktop, None);
    other
        .service
        .join_ask("ffeeddccbbaa99887766554433221100")
        .unwrap();
    assert!(
        !tablet
            .service
            .note_join_request("Other 1", &other.service.join_ask_txt().unwrap())
    );
    // A paired device does not ask.
    assert_eq!(
        tablet.service.join_ask(&family).unwrap_err().code,
        "already_paired"
    );
}

/// BUG-043: the three steps of a join request without mDNS: `new` asks
/// (already called `join_ask`), `member` answers, `new` reveals. Returns
/// the revealed TXT.
fn ask_answered(
    new: &App,
    member: &App,
    instance: &str,
    origin: Option<std::net::IpAddr>,
) -> Vec<(String, String)> {
    let txt = new.service.join_ask_txt().unwrap();
    member
        .service
        .note_join_request_from(instance, origin, &txt);
    let taken = member
        .service
        .join_acks_txt()
        .iter()
        .any(|ack| new.service.note_join_ack(ack));
    assert!(taken, "{instance}: answered");
    let txt = new.service.join_ask_txt().unwrap();
    member
        .service
        .note_join_request_from(instance, origin, &txt);
    txt
}

/// A request of a stranger (no app): asks, takes `member`'s answer and
/// reveals, all from `origin`. Returns its request id.
fn stranger_asks(member: &App, family: &str, n: usize, origin: std::net::IpAddr) -> String {
    use pa_sync::lan::join::{JoinAck, JoinAsk};
    let id = pa_pairing::DeviceIdentity::generate(format!("kflood{n}")).unwrap();
    let mut ask = JoinAsk::new(&id, "Living room TV", pa_pairing::DeviceKind::Tv, family).unwrap();
    let instance = format!("Flood {n}");
    member
        .service
        .note_join_request_from(&instance, Some(origin), &ask.to_txt());
    for txt in member.service.join_acks_txt() {
        if let Some(ack) =
            JoinAck::from_txt(|k| txt.iter().find(|(n, _)| n == k).map(|(_, v)| v.as_str()))
            && ask.take_ack(&ack)
        {
            break;
        }
    }
    member
        .service
        .note_join_request_from(&instance, Some(origin), &ask.to_txt());
    ask.key.iter().map(|b| format!("{b:02x}")).collect()
}

/// BUG-043: a flood of 100 lookalike requests from one host neither pushes
/// out a shown request nor keeps a real one out; a queued request shows
/// once a slot frees up; a new request of the same device gets a new
/// code; a forged answer to the new device does not get it shown.
#[test]
fn join_requests_survive_a_flood() {
    use pa_sync::lan::join::{MAX_KNOWN, MAX_PENDING, MAX_PER_ORIGIN};
    let (phone, tablet) = family_of_two(None);
    introduce(&phone, &tablet);
    let family = phone.service.family_id().unwrap();
    let attacker: std::net::IpAddr = "192.168.1.66".parse().unwrap();
    let tv_addr: std::net::IpAddr = "192.168.1.20".parse().unwrap();

    // A shown request stays through a flood.
    let tv = app("Living room TV", DeviceClass::Tv, None);
    tv.service.join_ask(&family).unwrap();
    ask_answered(&tv, &phone, "TV", Some(tv_addr));
    let code = tv.service.join_ask_code().unwrap();
    for n in 0..100 {
        stranger_asks(&phone, &family, n, attacker);
    }
    let shown = phone.service.join_requests();
    assert!(shown.len() <= MAX_PENDING);
    assert!(
        shown
            .iter()
            .any(|r| r.device_id == tv.service.device_id() && r.short_code == code)
    );
    // At most MAX_PER_ORIGIN of the flood are known at all.
    assert_eq!(phone.service.join_acks_txt().len(), 1 + MAX_PER_ORIGIN);
    // The lookalikes have the same name: the dialog warns, and their codes
    // differ from the TV's.
    assert!(shown.iter().all(|r| r.duplicate_name));
    assert_eq!(shown.iter().filter(|r| r.short_code == code).count(), 1);

    // A flood first: the real request still gets in.
    for n in 100..200 {
        stranger_asks(&tablet, &family, n, attacker);
    }
    let pc = app("PC", DeviceClass::Desktop, None);
    pc.service.join_ask(&family).unwrap();
    ask_answered(&pc, &tablet, "PC", Some("192.168.1.30".parse().unwrap()));
    let pc_code = pc.service.join_ask_code().unwrap();
    assert!(
        tablet
            .service
            .join_requests()
            .iter()
            .any(|r| r.device_id == pc.service.device_id() && r.short_code == pc_code)
    );

    // Many hosts fill the slots: the next request waits in the queue and
    // shows once the user answers one of the shown.
    let other = app("Other", DeviceClass::Desktop, None);
    let others: Vec<String> = (0..MAX_PENDING)
        .map(|n| {
            stranger_asks(
                &other,
                &other.service.offered_family_id(),
                300 + n,
                format!("10.0.0.{n}").parse().unwrap(),
            )
        })
        .collect();
    assert_eq!(other.service.join_requests().len(), MAX_PENDING);
    let laptop = app("Laptop", DeviceClass::Desktop, None);
    laptop
        .service
        .join_ask(&other.service.offered_family_id())
        .unwrap();
    ask_answered(&laptop, &other, "Laptop", Some("10.0.1.1".parse().unwrap()));
    assert!(laptop.service.join_ask_code().is_some());
    let requests = other.service.join_requests();
    assert_eq!(requests.len(), MAX_PENDING);
    assert!(
        requests
            .iter()
            .all(|r| r.device_id != laptop.service.device_id())
    );
    other.service.join_decline(&others[0]);
    assert!(
        other
            .service
            .join_requests()
            .iter()
            .any(|r| r.device_id == laptop.service.device_id())
    );
    // Never more known than MAX_KNOWN.
    for n in 0..40 {
        stranger_asks(
            &other,
            &other.service.offered_family_id(),
            400 + n,
            format!("10.0.2.{n}").parse().unwrap(),
        );
    }
    // (Besides them the declined one is told «no», SUB-043.)
    let (no, open): (Vec<_>, Vec<_>) = other
        .service
        .join_acks_txt()
        .into_iter()
        .partition(|txt| txt.iter().any(|(k, _)| k == "no"));
    assert_eq!((no.len(), open.len()), (1, MAX_KNOWN));

    // A new request of the same device (a new nonce): a new code.
    tv.service.join_ask(&family).unwrap();
    ask_answered(&tv, &phone, "TV", Some(tv_addr));
    let again = tv.service.join_ask_code().unwrap();
    assert_ne!(again, code);
    assert!(
        phone
            .service
            .join_requests()
            .iter()
            .any(|r| r.device_id == tv.service.device_id() && r.short_code == again)
    );

    // A forged answer reaches the TV first: it reveals with it, the phone
    // does not show that reveal (its own answer differs).
    let fresh = app("Fresh", DeviceClass::Tv, None);
    fresh.service.join_ask(&family).unwrap();
    let txt = fresh.service.join_ask_txt().unwrap();
    phone
        .service
        .note_join_request_from("Fresh", Some("192.168.1.40".parse().unwrap()), &txt);
    let commitment = txt.iter().find(|(k, _)| k == "c").unwrap().1.clone();
    let forged = vec![
        ("ack".to_owned(), commitment),
        ("mn".to_owned(), "00".repeat(16)),
    ];
    assert!(fresh.service.note_join_ack(&forged));
    let revealed = fresh.service.join_ask_txt().unwrap();
    phone
        .service
        .note_join_request_from("Fresh", Some("192.168.1.40".parse().unwrap()), &revealed);
    assert!(
        phone
            .service
            .join_requests()
            .iter()
            .all(|r| r.device_id != fresh.service.device_id())
    );
}

/// SYNC-015 over mDNS: the new device sees the family, asks, every
/// trusted device shows the request, one allows it, the request goes away
/// everywhere and progress syncs.
#[test]
fn join_family_found_over_mdns() {
    let mdns = MdnsConfig {
        port: Some(private_port()),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    };
    let (phone, tablet) = family_of_two(Some(mdns.clone()));
    let family = phone.service.family_id().unwrap();
    let tv = app("TV", DeviceClass::Tv, Some(mdns));
    let mut nearby = Vec::new();
    wait("TV sees the family", Duration::from_secs(15), || {
        nearby = tv.service.families_nearby();
        nearby.first().is_some_and(|f| f.devices.len() == 2)
    });
    assert_eq!(nearby[0].family_id, family);
    assert_eq!(nearby[0].devices, ["Phone", "Tablet"]);

    tv.service.join_ask(&family).unwrap();
    // BUG-043: a member answers, the TV reveals, both members show it.
    wait(
        "both members show the request",
        Duration::from_secs(15),
        || {
            let code = tv.service.join_ask_code();
            code.is_some()
                && [&phone, &tablet].iter().all(|m| {
                    m.service
                        .join_requests()
                        .first()
                        .is_some_and(|r| Some(&r.short_code) == code.as_ref())
                })
        },
    );
    let id = tablet.service.join_requests()[0].request_id.clone();
    tablet.service.join_allow(&id).unwrap();
    let inviter = tv
        .service
        .join_ask_wait(Duration::from_secs(15), None)
        .unwrap()
        .expect("joined over mDNS");
    assert_eq!(inviter.device_id, tablet.service.device_id());
    wait(
        "the request is gone everywhere",
        Duration::from_secs(15),
        || phone.service.join_requests().is_empty() && tablet.service.join_requests().is_empty(),
    );
    tablet.library.play(&movie(16), 90_000);
    tablet.service.flush();
    wait("progress reaches the TV", Duration::from_secs(20), || {
        tv.library.position(&movie(16)) == Some((90_000, false))
    });
}

/// SYNC-015 for the second device: a phone alone offers itself on mDNS,
/// a new TV sees «Phone» and asks; the phone allows it and founds the
/// family the TV asked for.
#[test]
fn second_device_joins_a_device_alone_over_mdns() {
    let mdns = MdnsConfig {
        port: Some(private_port()),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    };
    let phone = app("Phone", DeviceClass::Mobile, Some(mdns.clone()));
    assert!(!phone.service.start().unwrap());
    let tv = app("TV", DeviceClass::Tv, Some(mdns));
    let mut nearby = Vec::new();
    wait("TV sees the phone", Duration::from_secs(15), || {
        nearby = tv.service.families_nearby();
        !nearby.is_empty()
    });
    assert_eq!(nearby[0].devices, ["Phone"]);
    assert_eq!(nearby[0].family_id, phone.service.offered_family_id());
    tv.service.join_ask(&nearby[0].family_id).unwrap();
    wait(
        "the phone shows the request",
        Duration::from_secs(15),
        || {
            let code = tv.service.join_ask_code();
            phone
                .service
                .join_requests()
                .first()
                .is_some_and(|r| Some(&r.short_code) == code.as_ref() && r.name == "TV")
        },
    );
    let id = phone.service.join_requests()[0].request_id.clone();
    phone.service.join_allow(&id).unwrap();
    let inviter = tv
        .service
        .join_ask_wait(Duration::from_secs(15), None)
        .unwrap()
        .expect("joined");
    assert_eq!(inviter.device_id, phone.service.device_id());
    assert_eq!(phone.service.family_id(), Some(nearby[0].family_id.clone()));
    wait("both run", Duration::from_secs(5), || {
        phone.service.is_running() && tv.service.is_running()
    });
    // A paired device offers nothing any more.
    assert!(tv.service.families_nearby().is_empty());
}

/// Waits up to 5 s for a `tw` event matching `ok` and returns it.
fn twitch_event(
    events: &Receiver<ServiceEvent>,
    what: &str,
    ok: impl Fn(&RemoteTwitchWatch) -> bool,
) -> RemoteTwitchWatch {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match events.recv_timeout(left) {
            Ok(ServiceEvent::TwitchWatch(w)) if ok(&w) => return w,
            Ok(_) => {}
            Err(_) => panic!("no {what}"),
        }
    }
}

#[test]
fn twitch_watch_reaches_the_phone_sealed() {
    // TWI-038: the TV tells the family which stream it plays; the phone
    // gets the state (sealed on the wire), the end, and a link sent to it.
    let tv = app("TV", DeviceClass::Tv, None);
    let phone = app("Phone", DeviceClass::Mobile, None);
    let state = r#"{"v":1,"login":"cozy_caster","title":"Late night","latencyMs":4200}"#;
    assert!(
        !tv.service
            .twitch_watch_send(TwitchWatchAction::Watching, None, state)
            .unwrap(),
        "nobody to tell before pairing"
    );
    phone
        .service
        .join(&tv.service.invite().unwrap().qr)
        .unwrap();
    wait("tv running", Duration::from_secs(5), || {
        tv.service.is_running()
    });
    introduce(&tv, &phone);
    wait("phone links to the tv", Duration::from_secs(10), || {
        phone.service.hub().as_deref() == Some(tv.service.device_id())
    });
    let tv_events = tv.service.subscribe();
    let phone_events = phone.service.subscribe();

    assert!(
        tv.service
            .twitch_watch_send(TwitchWatchAction::Watching, None, state)
            .unwrap()
    );
    let got = twitch_event(&phone_events, "watching", |w| {
        w.action == TwitchWatchAction::Watching
    });
    assert_eq!(got.device_id, tv.service.device_id());
    assert_eq!(got.device_name.as_deref(), Some("TV"));
    assert_eq!(got.state, state);

    tv.service
        .twitch_watch_send(TwitchWatchAction::Ended, None, state)
        .unwrap();
    twitch_event(&phone_events, "ended", |w| {
        w.action == TwitchWatchAction::Ended
    });

    // A link for the phone; the TV never hears its own frames.
    let link = r#"{"v":1,"url":"https://shop.example.com/cozy"}"#;
    tv.service
        .twitch_watch_send(
            TwitchWatchAction::Link,
            Some(phone.service.device_id()),
            link,
        )
        .unwrap();
    let got = twitch_event(&phone_events, "link", |w| {
        w.action == TwitchWatchAction::Link
    });
    assert_eq!(got.state, link);
    assert!(
        tv_events
            .try_iter()
            .all(|e| !matches!(e, ServiceEvent::TwitchWatch(_))),
        "the sender does not get its own frames"
    );

    // Too long a state is refused before it leaves.
    let long = format!(r#"{{"v":1,"title":"{}"}}"#, "x".repeat(5000));
    assert!(
        tv.service
            .twitch_watch_send(TwitchWatchAction::Watching, None, &long)
            .is_err()
    );
}

/// BUG-072: two lone devices with the same network source: the new one
/// sees how many sources it shares with the other (marks only, the
/// addresses stay on the devices); the marks follow later changes.
#[test]
fn lone_devices_see_shared_sources_over_mdns() {
    let mdns = MdnsConfig {
        port: Some(private_port()),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    };
    let phone = app("Phone", DeviceClass::Mobile, Some(mdns.clone()));
    assert!(!phone.service.start().unwrap());
    let tv = app("TV", DeviceClass::Tv, Some(mdns));
    tv.service.set_source_marks(&[
        "smb://user@NAS/Movies/".to_owned(),
        "/home/tv/Videos".to_owned(),
    ]);
    let mut nearby = Vec::new();
    wait("TV sees the phone", Duration::from_secs(15), || {
        nearby = tv.service.families_nearby();
        !nearby.is_empty()
    });
    assert_eq!(nearby[0].shared_sources, 0);
    // The phone adds the same share after it went on the air.
    phone.service.set_source_marks(&[
        "smb://nas/Movies".to_owned(),
        "https://jellyfin.example/".to_owned(),
    ]);
    wait("TV sees the shared source", Duration::from_secs(15), || {
        nearby = tv.service.families_nearby();
        nearby.first().is_some_and(|f| f.shared_sources == 1)
    });
    assert_eq!(nearby[0].devices, ["Phone"]);
}

/// BUG-072: a family tells a lone device that it has the same source, but
/// announces no marks of its own: only the common ones, only while the lone
/// device is there. `alone.json` follows the family.
#[test]
fn a_family_answers_a_lone_device_with_the_same_source() {
    let mdns = MdnsConfig {
        port: Some(private_port()),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    };
    let alone = |a: &App| std::fs::read_to_string(a._dir.path().join(ALONE_FILE)).ok();
    let tv = app("TV", DeviceClass::Tv, Some(mdns.clone()));
    let pc = app("PC", DeviceClass::Desktop, Some(mdns.clone()));
    tv.service.start().unwrap();
    pc.service.start().unwrap();
    tv.service.set_source_marks(&[
        "smb://nas/Movies".to_owned(),
        "smb://nas/Private".to_owned(),
    ]);
    let mark = source_mark("smb://nas/Movies").unwrap();
    let private = source_mark("smb://nas/Private").unwrap();
    let text = alone(&tv).unwrap();
    assert!(text.contains(tv.service.device_id()) && text.contains(&mark));
    let invite = tv.service.invite().unwrap();
    pc.service.join(&invite.qr).unwrap();
    wait("both are joined", Duration::from_secs(15), || {
        tv.service.is_paired() && pc.service.is_paired()
    });
    // The file goes a moment after the family is there.
    wait("no lone device files", Duration::from_secs(5), || {
        alone(&tv).is_none() && alone(&pc).is_none()
    });

    // Everything the network hears of the marks.
    let ear = Discovery::new(
        MdnsBackend::with_config(mdns.clone()).unwrap(),
        Vec::<String>::new(),
    );
    ear.browse([ServiceKind::Pairing]).unwrap();
    let said_by_tv = || {
        ear.services_of(ServiceKind::Pairing)
            .into_iter()
            .filter(|s| s.txt.get("id") == Some(tv.service.device_id()))
            .find_map(|s| s.txt.get(TXT_SOURCES).map(str::to_owned))
    };
    wait(
        "the offer of the TV is gone",
        Duration::from_secs(15),
        || said_by_tv().is_none(),
    );

    let phone = app("Phone", DeviceClass::Mobile, Some(mdns));
    assert!(!phone.service.start().unwrap());
    phone
        .service
        .set_source_marks(&["smb://NAS/Movies/".to_owned(), "smb://nas/Music".to_owned()]);
    let shared = || {
        let nearby = phone.service.families_nearby();
        nearby
            .first()
            .map(|f| (f.devices.clone(), f.shared_sources))
    };
    let both = vec!["PC".to_owned(), "TV".to_owned()];
    wait(
        "the phone hears of the source",
        Duration::from_secs(20),
        || shared() == Some((both.clone(), 1)),
    );
    wait("the answer is on the air", Duration::from_secs(15), || {
        said_by_tv().is_some()
    });
    let said = said_by_tv().unwrap();
    assert_eq!(said, mark);
    assert!(!said.contains(&private));

    // The lone device drops the source: the family says nothing again.
    phone
        .service
        .set_source_marks(&["smb://nas/Music".to_owned()]);
    wait("the family is quiet", Duration::from_secs(20), || {
        said_by_tv().is_none()
    });
}

/// A phone's secret store (iOS, Android): it answers through the app's main
/// thread, and that thread may be asking the service something right now.
#[derive(Debug, Default)]
struct MainThreadStore {
    inner: MemoryStore,
    main: std::sync::Mutex<Option<std::sync::mpsc::Sender<std::sync::mpsc::Sender<()>>>>,
    stuck: std::sync::atomic::AtomicBool,
}

impl MainThreadStore {
    /// Waits for the main thread, as a platform call does.
    fn through_main(&self) {
        let main = self.main.lock().unwrap().clone();
        let Some(main) = main else { return };
        let (done, answer) = std::sync::mpsc::channel();
        if main.send(done).is_ok() && answer.recv_timeout(Duration::from_secs(3)).is_err() {
            self.stuck.store(true, Ordering::Relaxed);
        }
    }
}

impl SecretStore for MainThreadStore {
    fn get(&self, key: &SecretKey) -> pa_secrets::Result<Option<SecretString>> {
        self.through_main();
        self.inner.get(key)
    }
    fn set(&self, key: &SecretKey, value: &SecretString) -> pa_secrets::Result<()> {
        self.through_main();
        self.inner.set(key, value)
    }
    fn delete(&self, key: &SecretKey) -> pa_secrets::Result<bool> {
        self.through_main();
        self.inner.delete(key)
    }
    fn backend(&self) -> Backend {
        self.inner.backend()
    }
}

/// BUG-155: pairing on a phone saved the family key while it held the lock
/// the screen waited for; the app froze for 30 s and the pairing failed.
#[test]
fn a_store_that_needs_the_main_thread_never_waits_for_a_lock() {
    let stores = [
        Arc::new(MainThreadStore::default()),
        Arc::new(MainThreadStore::default()),
    ];
    let host = app_with("Mac", DeviceClass::Desktop, None, stores[0].clone());
    let phone = app_with("Phone", DeviceClass::Mobile, None, stores[1].clone());
    let over = std::sync::atomic::AtomicBool::new(false);
    /// Lets the "main threads" go also when an assertion fails: the scope
    /// would wait for them for ever.
    struct Over<'a>(&'a std::sync::atomic::AtomicBool);
    impl Drop for Over<'_> {
        fn drop(&mut self) {
            self.0.store(true, Ordering::Relaxed);
        }
    }
    std::thread::scope(|s| {
        let _over = Over(&over);
        for (store, app) in stores.iter().zip([&host, &phone]) {
            let (tx, calls) = std::sync::mpsc::channel::<std::sync::mpsc::Sender<()>>();
            *store.main.lock().unwrap() = Some(tx);
            let over = &over;
            // The app's main thread: draws the screen from the service, then
            // serves the store.
            s.spawn(move || {
                while !over.load(Ordering::Relaxed) {
                    if let Ok(done) = calls.recv_timeout(Duration::from_millis(20)) {
                        let _ = app.service.devices();
                        let _ = app.service.join_ask_code();
                        let _ = app.service.is_paired();
                        let _ = done.send(());
                    }
                }
            });
        }
        let invite = host.service.invite().unwrap();
        phone.service.join(&invite.qr).unwrap();
        // Paired comes before the node listens.
        wait("both are in and listen", Duration::from_secs(10), || {
            [&host, &phone]
                .iter()
                .all(|a| a.service.is_paired() && a.service.sync_addr().is_some())
        });
        introduce(&host, &phone);
        host.service.unpair(phone.service.device_id()).unwrap();
        assert!(!host.service.is_paired());
        phone.service.unpair(phone.service.device_id()).unwrap();
    });
    for store in &stores {
        assert!(
            !store.stuck.load(Ordering::Relaxed),
            "the store waited for the main thread, which waited for a lock"
        );
    }
}

/// Waits up to 5 s for a `remote` event of `action` and returns it.
fn remote_event(events: &Receiver<ServiceEvent>, action: RemoteAction) -> RemoteControl {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match events.recv_timeout(left) {
            Ok(ServiceEvent::Remote(r)) if r.action == action => return r,
            Ok(_) => {}
            Err(_) => panic!("no {action:?}"),
        }
    }
}

#[test]
fn a_phone_controls_the_tv() {
    // UI-050: the TV tells the family what plays; the phone's command
    // reaches the TV only, sealed, and neither is kept.
    let tv = app("TV", DeviceClass::Tv, None);
    let phone = app("Phone", DeviceClass::Mobile, None);
    let state = r#"{"v":1,"title":"Night train","positionMs":61000,"playing":true}"#;
    assert!(
        !tv.service
            .remote_send(RemoteAction::State, None, state)
            .unwrap(),
        "nobody to tell before pairing"
    );
    phone
        .service
        .join(&tv.service.invite().unwrap().qr)
        .unwrap();
    wait("tv running", Duration::from_secs(5), || {
        tv.service.is_running()
    });
    introduce(&tv, &phone);
    wait("phone links to the tv", Duration::from_secs(10), || {
        phone.service.hub().as_deref() == Some(tv.service.device_id())
    });
    let tv_events = tv.service.subscribe();
    let phone_events = phone.service.subscribe();

    assert!(
        tv.service
            .remote_send(RemoteAction::State, None, state)
            .unwrap()
    );
    let got = remote_event(&phone_events, RemoteAction::State);
    assert_eq!(got.device_id, tv.service.device_id());
    assert_eq!(got.device_name.as_deref(), Some("TV"));
    assert_eq!(got.body.as_str(), state);
    assert!(!format!("{got:?}").contains("Night train"));

    let pause = r#"{"v":1,"do":"pause"}"#;
    assert!(
        phone
            .service
            .remote_send(RemoteAction::Command, None, pause)
            .is_err(),
        "a command names its device"
    );
    phone
        .service
        .remote_send(RemoteAction::Command, Some("someone-else"), pause)
        .unwrap();
    let seek = r#"{"v":1,"do":"seek","ms":90000}"#;
    phone
        .service
        .remote_send(RemoteAction::Command, Some(tv.service.device_id()), seek)
        .unwrap();
    // The first command that arrives is the one for this device.
    let command = remote_event(&tv_events, RemoteAction::Command);
    assert_eq!(command.body.as_str(), seek);
    assert_eq!(command.device_id, phone.service.device_id());

    for a in [&tv, &phone] {
        assert!(
            a.service
                .journal_frames()
                .iter()
                .all(|f| !f.contains("\"remote\"")),
            "ephemeral"
        );
    }
}

/// The Bonjour of a system whose network the test plays.
#[derive(Default)]
struct FakeBonjour(Mutex<Option<Arc<PlatformSink>>>);

impl PlatformBrowser for FakeBonjour {
    fn start_browse(&self, service_type: String, sink: Arc<PlatformSink>) -> Result<(), String> {
        if service_type == ServiceKind::SyncPeer.service_type() {
            *self.0.lock().unwrap() = Some(sink);
        }
        Ok(())
    }
    fn stop_browse(&self, _service_type: String) {}
}

impl PlatformAdvertiser for FakeBonjour {
    fn announce(
        &self,
        _service_type: String,
        _instance: String,
        _port: u16,
        _txt: Vec<(String, String)>,
    ) -> Result<(), String> {
        Ok(())
    }
    fn withdraw(&self, _service_type: String, _instance: String) {}
}

/// EXT-005: a device that left the network while this app slept is not
/// "online" after it wakes.
#[test]
fn a_stopped_device_forgets_who_was_visible() {
    let bonjour = Arc::new(FakeBonjour::default());
    let dir = tempfile::tempdir().unwrap();
    let config = ServiceConfig {
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        mdns: None,
        platform: Some(PlatformBonjour {
            browser: bonjour.clone(),
            advertiser: bonjour.clone(),
        }),
        flush_interval: Duration::from_millis(200),
        ..ServiceConfig::new(dir.path(), "Phone", DeviceClass::Mobile)
    };
    let library = TestLibrary::new();
    let phone = SyncService::open(config, Arc::new(MemoryStore::new()), library).unwrap();
    let tv = app("TV", DeviceClass::Tv, None);
    tv.service.join(&phone.invite().unwrap().qr).unwrap();
    wait("phone running", Duration::from_secs(5), || {
        phone.is_running()
    });
    // No link: only the network tells about the TV.
    tv.service.stop();
    let tv_online = || {
        let devices = phone.devices();
        let tv = devices.iter().find(|d| !d.this_device);
        tv.expect("the TV is in the family").online
    };
    wait("no link to the TV", Duration::from_secs(15), || {
        !tv_online()
    });
    let sink = bonjour.0.lock().unwrap().clone().expect("browsing");
    // Without an address nobody connects to it.
    let id = tv.service.device_id().as_bytes().to_vec();
    sink.service_found(PlatformService {
        instance: "TV".into(),
        txt: vec![("id".into(), Some(id))],
        ..PlatformService::default()
    });
    wait("the TV is visible", Duration::from_secs(5), &tv_online);

    phone.stop();
    assert!(!tv_online());
    sink.service_lost("TV".into());
    assert!(phone.start().unwrap());
    std::thread::sleep(Duration::from_millis(500));
    assert!(!tv_online(), "it left while the phone slept");
}

/// BUG-657: a code shown right after a device joined stays open, and the
/// device that joined is synced with all the same.
#[test]
fn the_next_code_outlives_the_pairing_before_it() {
    for round in 0..15 {
        let pc = app("PC", DeviceClass::Desktop, None);
        let phone = app("Phone", DeviceClass::Mobile, None);
        let tv = app("TV", DeviceClass::Tv, None);
        phone
            .service
            .join(&pc.service.invite().unwrap().qr)
            .unwrap();
        // At once, or while the PC restarts its node.
        std::thread::sleep(Duration::from_millis(round % 5));
        let next = pc.service.invite().unwrap();
        wait("the PC syncs", Duration::from_secs(10), || {
            pc.service.is_running() && phone.service.is_running()
        });
        std::thread::sleep(Duration::from_millis(50));
        assert_eq!(
            pc.service.invite_addr(),
            Some(next.addr),
            "round {round}: the second code was closed"
        );
        tv.service.join(&next.qr).unwrap();
    }
}

/// BUG-725: what the library shows without an op (films another device has
/// read) is told to the app, too.
#[test]
fn what_came_without_an_op_is_told_to_the_app() {
    let (phone, _tablet) = family_of_two(None);
    let events = phone.service.subscribe();
    phone.library.brought.store(true, Ordering::SeqCst);
    saw(&events, "change of the library", |e| {
        matches!(e, ServiceEvent::LibraryChanged)
    });
    assert!(!phone.library.brought.load(Ordering::SeqCst));
}
