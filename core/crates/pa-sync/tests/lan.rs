// SPDX-License-Identifier: MPL-2.0
//! LAN P2P transport (SYNC-006) end to end on loopback: three devices of one
//! family converge, a lost hub is replaced in under 10 s, a returning device
//! catches up, strangers and revoked devices are refused, and the whole
//! thing also works with real mDNS on a private port.

use std::collections::HashSet;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_discovery::{
    Advertiser, DeviceClass, Discovery, Interfaces, MdnsBackend, MdnsConfig, ServiceKind,
};
use pa_library::rusqlite::Connection;
use pa_model::{MediaKey, MediaKind};
use pa_pairing::{DeviceIdentity, DeviceKind, Family, FamilyKey, Roster};
use pa_secrets::MemoryStore;
use pa_sync::backend::{Cursors, SyncBackend};
use pa_sync::lan::backend::LanBackend;
use pa_sync::lan::{LanConfig, LanEvent, LanNode};
use pa_sync::proto::{PlayState, PlaybackUpdate};
use pa_sync::{OpBody, OpId, Replica};

const T0: i64 = 1_763_000_000_000;

/// Wall clock of every device in this process: `T0` plus monotonic time
/// since the first call. It never goes back (a clock that wrapped or
/// stepped back would look like drift to `Replica::receive`).
fn now_ms() -> i64 {
    static START: OnceLock<Instant> = OnceLock::new();
    let start = *START.get_or_init(Instant::now);
    T0 + i64::try_from(start.elapsed().as_millis()).unwrap()
}

fn now_u() -> u64 {
    now_ms().unsigned_abs()
}

fn title(n: u32) -> MediaKey {
    format!("tmdb:movie:{n}").parse().unwrap()
}

fn progress(n: u32, position_ms: u64) -> OpBody {
    OpBody::ProgressUpsert {
        profile: "default".into(),
        key: title(n),
        kind: MediaKind::Movie,
        position_ms,
        duration_ms: Some(8_160_000),
    }
}

/// Keys of the devices, kept in stores so a device can restart.
struct Keys {
    roster: Roster,
    stores: Vec<(String, DeviceClass, MemoryStore)>,
}

impl Keys {
    /// A family of `devices`; the first one founds it.
    fn new(devices: &[(&str, DeviceClass)]) -> Self {
        let kind = |c: DeviceClass| match c {
            DeviceClass::Server => DeviceKind::Server,
            DeviceClass::Desktop => DeviceKind::Desktop,
            DeviceClass::Tv => DeviceKind::Tv,
            _ => DeviceKind::Phone,
        };
        let ids: Vec<DeviceIdentity> = devices
            .iter()
            .map(|(id, _)| DeviceIdentity::generate(*id).unwrap())
            .collect();
        let mut roster = Roster::found(&ids[0], devices[0].0, kind(devices[0].1), 1).unwrap();
        for (i, (id, class)) in devices.iter().enumerate().skip(1) {
            roster
                .admit(&ids[0], id, id, kind(*class), ids[i].public(), 2)
                .unwrap();
        }
        let stores = devices
            .iter()
            .zip(ids)
            .map(|((id, class), identity)| {
                let store = MemoryStore::new();
                identity.save(&store).unwrap();
                ((*id).to_owned(), *class, store)
            })
            .collect();
        Self { roster, stores }
    }

    fn family(&self, id: &str) -> Family {
        let (_, _, store) = self.stores.iter().find(|(d, _, _)| d == id).unwrap();
        let identity = DeviceIdentity::load(store).unwrap().unwrap();
        Family::new(
            identity,
            self.roster.clone(),
            FamilyKey::generate(1).unwrap(),
        )
        .unwrap()
    }

    fn class(&self, id: &str) -> DeviceClass {
        self.stores.iter().find(|(d, _, _)| d == id).unwrap().1
    }
}

/// One app: its LAN path (through the common `SyncBackend`, SUB-004),
/// its replica and library, and what it was told.
struct Dev {
    id: String,
    lan: LanBackend,
    replica: Replica,
    conn: Connection,
    acked: HashSet<OpId>,
    playback: Vec<PlaybackUpdate>,
}

fn config(class: DeviceClass) -> LanConfig {
    LanConfig {
        bind: SocketAddr::from(([127, 0, 0, 1], 0)),
        ..LanConfig::new(class)
    }
}

impl Dev {
    async fn start(keys: &Keys, id: &str) -> Self {
        Self::start_with(keys, id, config(keys.class(id))).await
    }

    async fn start_with(keys: &Keys, id: &str, config: LanConfig) -> Self {
        let lan = LanBackend::start(config, keys.family(id)).await.unwrap();
        Self {
            id: id.to_owned(),
            lan,
            replica: Replica::new(id).unwrap(),
            conn: pa_library::open_in_memory().unwrap(),
            acked: HashSet::new(),
            playback: Vec::new(),
        }
    }

    fn sees(&self, other: &Dev, class: DeviceClass) {
        self.lan
            .node()
            .peer_up(&other.id, class, other.lan.node().local_addr());
    }

    fn record(&mut self, body: OpBody) -> OpId {
        let op = self.replica.record(&self.conn, body, now_ms()).unwrap();
        self.lan
            .send(&self.id, std::slice::from_ref(&op), now_u())
            .unwrap();
        op.op_id
    }

    fn pump(&mut self) {
        let replica = &mut self.replica;
        let received = self
            .lan
            .receive(&self.id, &mut Cursors::new(), now_u(), &mut |op| {
                replica.receive(op, now_ms()).map_err(|e| e.to_string())
            })
            .unwrap();
        assert_eq!(received.skipped, 0, "an op was refused");
        self.acked.extend(received.acked);
        for event in self.lan.take_events() {
            if let LanEvent::Playback(u) = event {
                self.playback.push(u);
            }
        }
    }
}

/// Wires every pair, as mDNS would.
fn mesh(keys: &Keys, devs: &[&Dev]) {
    for a in devs {
        for b in devs {
            if a.id != b.id {
                a.sees(b, keys.class(&b.id));
            }
        }
    }
}

async fn wait_until(devs: &mut [&mut Dev], what: &str, cond: impl Fn(&[&mut Dev]) -> bool) {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        for d in devs.iter_mut() {
            d.pump();
        }
        if cond(devs) {
            return;
        }
        assert!(Instant::now() < deadline, "timed out waiting: {what}");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

fn same_state(devs: &[&mut Dev], titles: u32) -> bool {
    let first = devs[0].replica.state();
    first.progress.len() == titles as usize && devs.iter().all(|d| d.replica.state() == first)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn three_devices_converge_and_replace_a_lost_hub() {
    let keys = Keys::new(&[
        ("pc", DeviceClass::Desktop),
        ("tv", DeviceClass::Tv),
        ("phone", DeviceClass::Mobile),
    ]);
    let mut pc = Dev::start(&keys, "pc").await;
    let mut tv = Dev::start(&keys, "tv").await;
    let mut phone = Dev::start(&keys, "phone").await;
    mesh(&keys, &[&pc, &tv, &phone]);

    // The desktop wins the election on every device. A dialer counts the
    // link as up once it has checked the hub's `auth`, the hub once it has
    // checked the dialer's: either may come first, so wait for both sides.
    wait_until(&mut [&mut pc, &mut tv, &mut phone], "hub = pc", |d| {
        d[1].lan.node().hub().as_deref() == Some("pc")
            && d[2].lan.node().hub().as_deref() == Some("pc")
            && d[0].lan.node().links() == ["phone", "tv"]
    })
    .await;
    assert_eq!(pc.lan.node().hub(), None);
    assert_eq!(pc.lan.node().links(), ["phone", "tv"]);

    // Each device writes; everyone converges, the same title included.
    pc.record(progress(1, 1_000));
    let tv_op = tv.record(progress(2, 2_000));
    let phone_op = phone.record(progress(3, 3_000));
    phone.record(progress(1, 41_000));
    wait_until(
        &mut [&mut pc, &mut tv, &mut phone],
        "3 devices converge",
        |d| same_state(d, 3) && d[1].acked.contains(&tv_op) && d[2].acked.contains(&phone_op),
    )
    .await;
    let pos = &pc.replica.state().progress[&("default".to_owned(), title(1))];
    assert_eq!(pos.value.position_ms, 41_000);

    // Instant resume: what the phone plays reaches the others at once.
    let update = PlaybackUpdate {
        aliases: Vec::new(),
        profile: "default".into(),
        key: title(1),
        position_ms: 41_500,
        duration_ms: Some(8_160_000),
        rate: 1.0,
        state: PlayState::Paused,
        hlc: phone
            .replica
            .clock_mut()
            .tick(u64::try_from(now_ms()).unwrap()),
        ttl_ms: None,
    };
    phone.lan.node().playback(update.clone()).unwrap();
    wait_until(&mut [&mut pc, &mut tv], "pb.update fan-out", |d| {
        d.iter().all(|d| d.playback.last() == Some(&update))
    })
    .await;

    // The hub goes away; the TV takes over well within 10 s.
    let lost = Instant::now();
    drop(pc);
    wait_until(&mut [&mut tv, &mut phone], "hub = tv", |d| {
        d[0].lan.node().hub().is_none() && d[1].lan.node().hub().as_deref() == Some("tv")
    })
    .await;
    let failover = lost.elapsed();
    assert!(
        failover < Duration::from_secs(10),
        "failover took {failover:?}"
    );
    eprintln!("closed hub replaced in {failover:?}");

    // Writes keep flowing through the new hub.
    let late = phone.record(progress(4, 4_000));
    tv.record(progress(2, 22_000));
    wait_until(&mut [&mut tv, &mut phone], "2 devices converge", |d| {
        same_state(d, 4) && d[1].acked.contains(&late)
    })
    .await;

    // The desktop restarts with nothing: it becomes the hub again and the
    // others push everything it lacks.
    let mut pc = Dev::start(&keys, "pc").await;
    mesh(&keys, &[&pc, &tv, &phone]);
    wait_until(
        &mut [&mut pc, &mut tv, &mut phone],
        "restarted pc catches up",
        |d| {
            d[1].lan.node().hub().as_deref() == Some("pc")
                && d[2].lan.node().hub().as_deref() == Some("pc")
                && same_state(d, 4)
        },
    )
    .await;
    let pos = &pc.replica.state().progress[&("default".to_owned(), title(2))];
    assert_eq!(pos.value.position_ms, 22_000);
}

/// A hub that restarts at a new address before the others' election tick
/// has noticed its old link is gone: the failure of the old address must
/// not put the new one on the dead cooldown (that left the TV without a
/// hub for 20 s, the rare "restarted pc catches up" timeout above).
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn hub_back_at_a_new_address_before_the_next_tick_is_dialed() {
    let keys = Keys::new(&[("pc", DeviceClass::Desktop), ("tv", DeviceClass::Tv)]);
    // A slow tick makes the window wide: the restart lands inside it.
    let slow = LanConfig {
        tick: Duration::from_secs(3),
        ..config(DeviceClass::Tv)
    };
    let mut pc = Dev::start(&keys, "pc").await;
    let mut tv = Dev::start_with(&keys, "tv", slow).await;
    mesh(&keys, &[&pc, &tv]);
    wait_until(&mut [&mut pc, &mut tv], "hub = pc", |d| {
        d[1].lan.node().hub().as_deref() == Some("pc") && d[0].lan.node().links() == ["tv"]
    })
    .await;

    let old = pc.lan.node().local_addr();
    drop(pc);
    // The link closes at once; the supervisor sees it only on its tick.
    wait_until(&mut [&mut tv], "link to the old pc closed", |d| {
        d[0].lan.node().hub().is_none()
    })
    .await;
    let mut pc = Dev::start(&keys, "pc").await;
    assert_ne!(pc.lan.node().local_addr(), old);
    mesh(&keys, &[&pc, &tv]);
    let back = Instant::now();
    wait_until(&mut [&mut pc, &mut tv], "tv dials the restarted pc", |d| {
        d[1].lan.node().hub().as_deref() == Some("pc") && d[0].lan.node().links() == ["tv"]
    })
    .await;
    let took = back.elapsed();
    assert!(took < Duration::from_secs(10), "relinked after {took:?}");
}

/// A hub that restarts at the same address (`SyncService` reuses its port):
/// its announcement does not change, so only a retry of the dead hub brings
/// it back. Without one the others stayed on the next hub for the whole
/// 20 s dead cooldown.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn hub_back_at_the_same_address_is_dialed_again_quickly() {
    let keys = Keys::new(&[
        ("pc", DeviceClass::Desktop),
        ("tv", DeviceClass::Tv),
        ("phone", DeviceClass::Mobile),
    ]);
    let mut pc = Dev::start(&keys, "pc").await;
    let mut tv = Dev::start(&keys, "tv").await;
    let mut phone = Dev::start(&keys, "phone").await;
    mesh(&keys, &[&pc, &tv, &phone]);
    wait_until(&mut [&mut pc, &mut tv, &mut phone], "hub = pc", |d| {
        d[1].lan.node().hub().as_deref() == Some("pc")
            && d[2].lan.node().hub().as_deref() == Some("pc")
            && d[0].lan.node().links() == ["phone", "tv"]
    })
    .await;

    let addr = pc.lan.node().local_addr();
    drop(pc);
    wait_until(&mut [&mut tv, &mut phone], "hub = tv", |d| {
        d[0].lan.node().hub().is_none() && d[1].lan.node().hub().as_deref() == Some("tv")
    })
    .await;
    // Several election ticks: both have marked the old pc dead by now.
    tokio::time::sleep(Duration::from_secs(1)).await;

    // Same address, same announcement: nothing for the election to see.
    // The others may get through while it is still starting: time it all.
    let back = Instant::now();
    let same = LanConfig {
        bind: addr,
        ..config(DeviceClass::Desktop)
    };
    let mut pc = Dev::start_with(&keys, "pc", same).await;
    assert_eq!(pc.lan.node().local_addr(), addr);
    mesh(&keys, &[&pc, &tv, &phone]);
    wait_until(
        &mut [&mut pc, &mut tv, &mut phone],
        "tv and phone dial the restarted pc",
        |d| {
            d[1].lan.node().hub().as_deref() == Some("pc")
                && d[2].lan.node().hub().as_deref() == Some("pc")
                && d[0].lan.node().links() == ["phone", "tv"]
        },
    )
    .await;
    let took = back.elapsed();
    assert!(took < Duration::from_secs(10), "relinked after {took:?}");
    eprintln!("hub back at the same address relinked in {took:?}");

    // And sync goes through it again.
    let op = phone.record(progress(6, 6_000));
    wait_until(
        &mut [&mut pc, &mut tv, &mut phone],
        "converge through the restarted pc",
        |d| same_state(d, 1) && d[2].acked.contains(&op),
    )
    .await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn strangers_and_revoked_devices_are_refused() {
    let keys = Keys::new(&[("pc", DeviceClass::Desktop), ("phone", DeviceClass::Mobile)]);
    let other = Keys::new(&[("pc", DeviceClass::Desktop), ("evil", DeviceClass::Mobile)]);
    let mut pc = Dev::start(&keys, "pc").await;
    let mut evil = Dev::start(&other, "evil").await;
    // The stranger claims to see our desktop; its own "pc" has other keys,
    // and our desktop does not know it.
    evil.sees(&pc, DeviceClass::Desktop);
    evil.record(progress(9, 9_000));
    tokio::time::sleep(Duration::from_secs(2)).await;
    pc.pump();
    evil.pump();
    assert_eq!(evil.lan.node().hub(), None);
    assert!(pc.lan.node().links().is_empty());
    assert!(pc.replica.state().progress.is_empty());

    // A revoked phone cannot connect either.
    let revoked = Keys::new(&[("pc", DeviceClass::Desktop), ("phone", DeviceClass::Mobile)]);
    let phone_family = revoked.family("phone");
    let mut pc_family = revoked.family("pc");
    pc_family.revoke("phone", 3).unwrap();
    let (pc2, _rx) = LanNode::start(config(DeviceClass::Desktop), pc_family)
        .await
        .unwrap();
    let (phone2, _rx2) = LanNode::start(config(DeviceClass::Mobile), phone_family)
        .await
        .unwrap();
    phone2.peer_up("pc", DeviceClass::Desktop, pc2.local_addr());
    tokio::time::sleep(Duration::from_secs(2)).await;
    assert_eq!(phone2.hub(), None);
    assert!(pc2.links().is_empty());
}

/// SUB-043: the phone was let in while the PC was off. The PC has never
/// heard of it, the phone brings the roster the laptop signed; a stranger
/// with a roster of the family but no place in it stays outside.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_member_let_in_by_another_is_known_by_the_signed_roster() {
    let mut keys = Keys::new(&[
        ("pc", DeviceClass::Desktop),
        ("laptop", DeviceClass::Desktop),
    ]);
    let before = keys.family("pc");
    let laptop = keys.family("laptop");
    let phone = DeviceIdentity::generate("phone").unwrap();
    keys.roster
        .admit(
            laptop.identity(),
            "phone",
            "phone",
            DeviceKind::Phone,
            phone.public(),
            5,
        )
        .unwrap();
    let store = MemoryStore::new();
    phone.save(&store).unwrap();
    keys.stores
        .push(("phone".into(), DeviceClass::Mobile, store));
    assert!(before.authorize("phone").is_err(), "not known yet");

    // Somebody who copied the roster (it is no secret) under the name of
    // the phone, with keys of its own.
    let evil = DeviceIdentity::generate("phone").unwrap();
    let mut stolen = Roster::from_json(&keys.roster.to_json()).unwrap();
    assert!(
        Family::new(evil.duplicate(), stolen, FamilyKey::generate(1).unwrap()).is_err(),
        "no family with keys that are not in it"
    );
    stolen = Roster::found(&evil, "phone", DeviceKind::Phone, 1).unwrap();
    stolen
        .admit(
            &evil,
            "pc",
            "pc",
            DeviceKind::Desktop,
            before.identity().public(),
            2,
        )
        .unwrap();
    let evil = Family::new(evil, stolen, FamilyKey::generate(1).unwrap()).unwrap();

    let (pc, mut heard) = LanNode::start(config(DeviceClass::Desktop), before)
        .await
        .unwrap();
    let (evil, _rx) = LanNode::start(config(DeviceClass::Mobile), evil)
        .await
        .unwrap();
    evil.peer_up("pc", DeviceClass::Desktop, pc.local_addr());
    tokio::time::sleep(Duration::from_secs(2)).await;
    assert!(pc.links().is_empty(), "a family of its own is not ours");
    drop(evil);

    let (phone, _rx) = LanNode::start(config(DeviceClass::Mobile), keys.family("phone"))
        .await
        .unwrap();
    phone.peer_up("pc", DeviceClass::Desktop, pc.local_addr());
    let deadline = Instant::now() + Duration::from_secs(10);
    while pc.links() != ["phone"] || phone.hub().as_deref() != Some("pc") {
        assert!(Instant::now() < deadline, "the PC does not let it in");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(pc.with_family(|f| f.authorize("phone").is_ok()));
    let mut told = false;
    while let Ok(e) = heard.try_recv() {
        told |= e == LanEvent::FamilyChanged;
    }
    assert!(told, "the app saves the family");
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

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn devices_find_each_other_over_mdns() {
    let keys = Keys::new(&[
        ("pc", DeviceClass::Desktop),
        ("tv", DeviceClass::Tv),
        ("phone", DeviceClass::Mobile),
    ]);
    let mdns = MdnsConfig {
        port: Some(private_port()),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    };
    let mut devs = Vec::new();
    let mut keep = Vec::new();
    for id in ["pc", "tv", "phone"] {
        let dev = Dev::start(&keys, id).await;
        let advertiser = Advertiser::with_config(&mdns).unwrap();
        let registration = advertiser
            .announce(&dev.lan.node().announcement(id))
            .unwrap();
        let discovery = Discovery::new(MdnsBackend::with_config(mdns.clone()).unwrap(), [id]);
        let watcher = dev.lan.node().watch_discovery(discovery.subscribe());
        discovery.browse([ServiceKind::SyncPeer]).unwrap();
        keep.push((advertiser, registration, discovery, watcher));
        devs.push(dev);
    }
    let [pc, tv, phone] = devs.as_mut_slice() else {
        unreachable!()
    };
    wait_until(&mut [pc, tv, phone], "hub = pc over mDNS", |d| {
        d[1].lan.node().hub().as_deref() == Some("pc")
            && d[2].lan.node().hub().as_deref() == Some("pc")
    })
    .await;
    phone.record(progress(7, 7_000));
    tv.record(progress(8, 8_000));
    wait_until(&mut [pc, tv, phone], "converge over mDNS", |d| {
        same_state(d, 2)
    })
    .await;
    assert_eq!(
        pc.lan.node().peer_txt().fingerprint,
        Some(keys.family("pc").identity().public().fingerprint())
    );
}

/// A TCP relay that can go silent without closing anything: what a hub that
/// lost power or Wi-Fi looks like to its peers.
async fn freezable_relay(target: SocketAddr) -> (SocketAddr, Arc<AtomicBool>) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let frozen = Arc::new(AtomicBool::new(false));
    let flag = Arc::clone(&frozen);
    tokio::spawn(async move {
        while let Ok((inbound, _)) = listener.accept().await {
            let Ok(outbound) = tokio::net::TcpStream::connect(target).await else {
                continue;
            };
            let (ri, wi) = inbound.into_split();
            let (ro, wo) = outbound.into_split();
            tokio::spawn(pipe(ri, wo, Arc::clone(&flag)));
            tokio::spawn(pipe(ro, wi, Arc::clone(&flag)));
        }
    });
    (addr, frozen)
}

async fn pipe(
    mut from: tokio::net::tcp::OwnedReadHalf,
    mut to: tokio::net::tcp::OwnedWriteHalf,
    frozen: Arc<AtomicBool>,
) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let mut buf = vec![0u8; 16 * 1024];
    loop {
        if frozen.load(Ordering::SeqCst) {
            // Hold both sockets open and never forward again.
            tokio::time::sleep(Duration::from_secs(3600)).await;
        }
        let n = match tokio::time::timeout(Duration::from_millis(50), from.read(&mut buf)).await {
            Err(_) => continue,
            Ok(Ok(0) | Err(_)) => return,
            Ok(Ok(n)) => n,
        };
        if !frozen.load(Ordering::SeqCst) && to.write_all(&buf[..n]).await.is_err() {
            return;
        }
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn silent_hub_is_replaced_within_10_s() {
    let keys = Keys::new(&[
        ("pc", DeviceClass::Desktop),
        ("tv", DeviceClass::Tv),
        ("phone", DeviceClass::Mobile),
    ]);
    let mut pc = Dev::start(&keys, "pc").await;
    let mut tv = Dev::start(&keys, "tv").await;
    let mut phone = Dev::start(&keys, "phone").await;
    // The others reach the desktop only through the relay.
    let (relay, frozen) = freezable_relay(pc.lan.node().local_addr()).await;
    for d in [&tv, &phone] {
        d.lan.node().peer_up("pc", DeviceClass::Desktop, relay);
    }
    tv.sees(&phone, DeviceClass::Mobile);
    phone.sees(&tv, DeviceClass::Tv);
    wait_until(&mut [&mut pc, &mut tv, &mut phone], "hub = pc", |d| {
        d[1].lan.node().hub().as_deref() == Some("pc")
            && d[2].lan.node().hub().as_deref() == Some("pc")
    })
    .await;

    // No FIN, no RST: the links just go quiet.
    let lost = Instant::now();
    frozen.store(true, Ordering::SeqCst);
    wait_until(&mut [&mut tv, &mut phone], "hub = tv", |d| {
        d[0].lan.node().hub().is_none() && d[1].lan.node().hub().as_deref() == Some("tv")
    })
    .await;
    let failover = lost.elapsed();
    assert!(
        failover < Duration::from_secs(10),
        "failover took {failover:?}"
    );
    eprintln!("silent hub replaced in {failover:?}");

    phone.record(progress(5, 5_000));
    wait_until(&mut [&mut tv, &mut phone], "converge after failover", |d| {
        same_state(d, 1)
    })
    .await;
}

/// A device on its own clock (SYNC-018): the node measures offsets into
/// `time`, the replica stamps and checks ops with it.
struct Clocked {
    dev: Dev,
    time: pa_sync::skew::ClusterTime,
}

impl Clocked {
    async fn start(keys: &Keys, id: &str, ahead_ms: u64) -> Self {
        let time = pa_sync::skew::ClusterTime::with_clock(Arc::new(move || {
            pa_sync::hlc::system_ms() + ahead_ms
        }));
        let config = LanConfig {
            time: time.clone(),
            ..config(keys.class(id))
        };
        let mut dev = Dev::start_with(keys, id, config).await;
        dev.replica = Replica::with_time(id, time.clone()).unwrap();
        Self { dev, time }
    }

    fn physical(&self) -> i64 {
        i64::try_from(self.time.physical_ms()).unwrap()
    }

    fn record(&mut self, body: OpBody) -> pa_sync::Op {
        let now = self.physical();
        let op = self.dev.replica.record(&self.dev.conn, body, now).unwrap();
        let id = self.dev.id.clone();
        self.dev
            .lan
            .send(&id, std::slice::from_ref(&op), now.unsigned_abs())
            .unwrap();
        op
    }

    fn pump(&mut self) {
        let now = self.physical();
        let replica = &mut self.dev.replica;
        let received = self
            .dev
            .lan
            .receive(
                &self.dev.id,
                &mut Cursors::new(),
                now.unsigned_abs(),
                &mut |op| replica.receive(op, now).map_err(|e| e.to_string()),
            )
            .unwrap();
        assert_eq!(received.skipped, 0, "an op was refused");
        self.dev.lan.take_events();
    }
}

async fn wait_clocked(
    devs: &mut [&mut Clocked],
    what: &str,
    cond: impl Fn(&[&mut Clocked]) -> bool,
) {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        for d in devs.iter_mut() {
            d.pump();
        }
        if cond(devs) {
            return;
        }
        assert!(Instant::now() < deadline, "timed out waiting: {what}");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_clock_five_years_ahead_is_flagged_within_a_minute_and_loses_later_writes() {
    const YEARS_5: u64 = 5 * 365 * 24 * 3_600_000;
    let keys = Keys::new(&[
        ("pc", DeviceClass::Desktop),
        ("tv", DeviceClass::Tv),
        ("phone", DeviceClass::Mobile),
    ]);
    let mut pc = Clocked::start(&keys, "pc", 0).await;
    let mut tv = Clocked::start(&keys, "tv", 0).await;
    let mut phone = Clocked::start(&keys, "phone", YEARS_5).await;
    let started = Instant::now();
    mesh(&keys, &[&pc.dev, &tv.dev, &phone.dev]);

    // The links measure the offsets right after the handshake: the hub
    // shows «часы расходятся» for the phone, the phone knows it is off and
    // runs on the cluster time.
    wait_clocked(
        &mut [&mut pc, &mut tv, &mut phone],
        "clocks measured",
        |d| {
            d[0].time.diverged("phone")
                && d[2].time.status().diverged
                && d[2].time.now().abs_diff(pa_sync::hlc::system_ms()) < 3_000
        },
    )
    .await;
    assert!(started.elapsed() < Duration::from_secs(60));
    assert!(!pc.time.status().diverged);
    assert!(!pc.time.diverged("tv"));

    // The phone writes first, the TV a moment later: the TV wins
    // everywhere, the phone's clock in 2031 notwithstanding.
    let early = phone.record(progress(1, 1_000));
    tokio::time::sleep(Duration::from_millis(50)).await;
    let late = tv.record(progress(1, 2_000));
    assert!(early.hlc < late.hlc);
    wait_clocked(&mut [&mut pc, &mut tv, &mut phone], "converge", |d| {
        d.iter().all(|d| {
            d.dev
                .replica
                .state()
                .progress
                .get(&("default".to_owned(), title(1)))
                .is_some_and(|r| r.value.position_ms == 2_000)
        })
    })
    .await;
    assert!(pc.time.conflicts().is_empty());
}
