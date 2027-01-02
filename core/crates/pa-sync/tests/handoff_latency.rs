// SPDX-License-Identifier: MPL-2.0
//! SYNC-012 done-when, part 2: handoff latency p95 ≤ 1 s in a LAN.
//!
//! Three apps of one family run the real sync service (`SyncService`, as
//! in the app): a desktop that is the hub, a phone and a TV. The phone and
//! the TV reach the hub through a relay that delays every chunk by 5–40 ms
//! each way (a busy home Wi-Fi; loopback alone would be too kind), so a
//! message from the phone to the TV crosses the Wi-Fi twice, as it does
//! at home.
//!
//! One sample: the user pauses on device A. The player saves the position
//! (the progress op, flushed at once) and sends the paused heartbeat — what
//! `Catalog::save_progress` and the player's pause do. Measured on device B:
//! - **banner**: B gets the paused `pb.update` (the "Continue from 41:11"
//!   offer reads it through `remote_playback`);
//! - **position**: B's library holds the new position (what "Continue"
//!   plays from, even after the heartbeat expires).
//!
//! Directions: phone → TV (through the hub), TV → phone, desktop (hub) →
//! phone. p50, p95 and max of each kind are printed; p95 of both must be
//! ≤ 1 s.

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::mpsc::Receiver;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_discovery::DeviceClass;
use pa_library::progress::{self, PositionReport, Thresholds};
use pa_library::rusqlite::Connection;
use pa_model::{MediaKey, MediaKind};
use pa_secrets::MemoryStore;
use pa_sync::lan::service::{ServiceConfig, ServiceEvent, SyncLibrary, SyncService};
use pa_sync::proto::PlayState;
use pa_sync::{Op, OpId, Replica, handoff, outbox};

/// Samples per direction.
const SAMPLES: usize = 40;
/// The done-when.
const P95_LIMIT: Duration = Duration::from_secs(1);
/// One-way delay of the simulated Wi-Fi.
const WIFI_MIN_MS: u64 = 5;
const WIFI_MAX_MS: u64 = 40;
const DURATION_MS: u64 = 6_000_000;

fn now_ms() -> i64 {
    i64::try_from(
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_millis(),
    )
    .unwrap()
}

/// A library like the app's catalog: one database and a replica while
/// sync is on (as in `tests/service.rs`).
struct TestLibrary {
    conn: Mutex<Connection>,
    replica: Mutex<Option<Replica>>,
}

impl TestLibrary {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            conn: Mutex::new(pa_library::open_in_memory().unwrap()),
            replica: Mutex::new(None),
        })
    }

    /// The player saves the position (what `Catalog::save_progress` does).
    fn save(&self, key: &MediaKey, position_ms: u64) {
        let mut conn = self.conn.lock().unwrap();
        let mut replica = self.replica.lock().unwrap();
        let replica = replica.as_mut().expect("sync is on");
        let report = PositionReport {
            profile_id: 1,
            key: key.clone(),
            kind: MediaKind::Movie,
            position_ms,
            duration_ms: Some(DURATION_MS),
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

    fn position(&self, key: &MediaKey) -> Option<u64> {
        let conn = self.conn.lock().unwrap();
        progress::get(&conn, 1, key).unwrap().map(|p| p.position_ms)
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
}

struct App {
    service: SyncService,
    library: Arc<TestLibrary>,
    _dir: tempfile::TempDir,
}

/// An app with the default flush interval (2 s): a saved position must
/// not wait for it.
fn app(name: &str, class: DeviceClass) -> App {
    let dir = tempfile::tempdir().unwrap();
    let library = TestLibrary::new();
    let config = ServiceConfig {
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        mdns: None,
        ..ServiceConfig::new(dir.path(), name, class)
    };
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
}

fn wait(what: &str, limit: Duration, mut ok: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ok() {
        assert!(start.elapsed() < limit, "timed out: {what}");
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// A TCP relay that holds every chunk for a random 5–40 ms before passing
/// it on, in order: the Wi-Fi between a device and the hub.
async fn wifi(target: SocketAddr) -> SocketAddr {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let mut seed = 0x5EED_u64;
        while let Ok((inbound, _)) = listener.accept().await {
            let Ok(outbound) = tokio::net::TcpStream::connect(target).await else {
                continue;
            };
            let (ri, wi) = inbound.into_split();
            let (ro, wo) = outbound.into_split();
            seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1);
            tokio::spawn(delayed(ri, wo, seed));
            tokio::spawn(delayed(ro, wi, seed ^ 0xFFFF));
        }
    });
    addr
}

async fn delayed(
    mut from: tokio::net::tcp::OwnedReadHalf,
    mut to: tokio::net::tcp::OwnedWriteHalf,
    mut seed: u64,
) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<(tokio::time::Instant, Vec<u8>)>();
    tokio::spawn(async move {
        while let Some((at, chunk)) = rx.recv().await {
            tokio::time::sleep_until(at).await;
            if to.write_all(&chunk).await.is_err() {
                return;
            }
        }
    });
    let mut buf = vec![0u8; 16 * 1024];
    let mut last = tokio::time::Instant::now();
    loop {
        let n = match from.read(&mut buf).await {
            Ok(0) | Err(_) => return,
            Ok(n) => n,
        };
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let delay = WIFI_MIN_MS + seed % (WIFI_MAX_MS - WIFI_MIN_MS + 1);
        // TCP keeps order: a chunk never overtakes the one before it.
        let at = (tokio::time::Instant::now() + Duration::from_millis(delay)).max(last);
        last = at;
        if tx.send((at, buf[..n].to_vec())).is_err() {
            return;
        }
    }
}

/// Waits for B's paused `pb.update` at `position`.
fn banner(events: &Receiver<ServiceEvent>, position: u64, limit: Duration) -> Option<Instant> {
    let deadline = Instant::now() + limit;
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match events.recv_timeout(left) {
            Ok(ServiceEvent::Playback(u))
                if u.position_ms == position && u.state == PlayState::Paused =>
            {
                return Some(Instant::now());
            }
            Ok(_) => {}
            Err(_) => return None,
        }
    }
}

#[derive(Default)]
struct Samples {
    banner: Vec<Duration>,
    position: Vec<Duration>,
}

fn percentile(sorted: &[Duration], p: usize) -> Duration {
    sorted[(sorted.len() - 1) * p / 100]
}

fn report(name: &str, mut v: Vec<Duration>) -> Duration {
    v.sort_unstable();
    let p95 = percentile(&v, 95);
    println!(
        "{name}: n={} p50 {:?} p95 {p95:?} max {:?}",
        v.len(),
        percentile(&v, 50),
        v[v.len() - 1]
    );
    p95
}

/// `n` pauses on `a`, each seen on `b`.
fn measure(a: &App, b: &App, key: &MediaKey, base: u64, n: usize, out: &mut Samples) {
    let events = b.service.subscribe();
    for i in 0..n as u64 {
        let position = base + i * 1_000;
        // The user pauses: the player saves the position and tells the
        // others it is paused.
        let start = Instant::now();
        a.library.save(key, position);
        a.service.flush();
        a.service
            .heartbeat(
                "default",
                key,
                position,
                Some(DURATION_MS),
                PlayState::Paused,
            )
            .unwrap();
        let shown = banner(&events, position, Duration::from_secs(5))
            .unwrap_or_else(|| panic!("no paused update at {position} on the other device"));
        out.banner.push(shown - start);
        // The offer on B reads the update B holds.
        let remote = b.service.remote_playback("default", key).unwrap();
        assert_eq!(remote.position_ms, position);
        assert!(handoff::is_current(
            &remote,
            u64::try_from(now_ms()).unwrap()
        ));
        while b.library.position(key) != Some(position) {
            assert!(
                start.elapsed() < Duration::from_secs(5),
                "position {position} did not reach the other device"
            );
            std::thread::sleep(Duration::from_millis(1));
        }
        out.position.push(start.elapsed());
        // The next pause comes a little later, as a user's would.
        std::thread::sleep(Duration::from_millis(30 + (i * 37) % 120));
    }
}

#[test]
fn pause_on_one_device_shows_on_another_within_a_second() {
    let rt = tokio::runtime::Runtime::new().unwrap();
    let pc = app("Desktop", DeviceClass::Desktop);
    let phone = app("Phone", DeviceClass::Mobile);
    let tv = app("TV", DeviceClass::Tv);
    phone
        .service
        .join(&pc.service.invite().unwrap().qr)
        .unwrap();
    tv.service.join(&pc.service.invite().unwrap().qr).unwrap();
    wait("a family of three runs", Duration::from_secs(10), || {
        [&pc, &phone, &tv]
            .iter()
            .all(|a| a.service.is_running() && a.service.devices().len() >= 2)
            && pc.service.devices().len() == 3
    });

    // The phone and the TV reach the desktop hub over the Wi-Fi relay.
    // The second device to join restarts the node of the desktop: for a
    // moment it has no address, and it comes back on the same port.
    let mut hub_addr = None;
    wait(
        "the desktop has an address",
        Duration::from_secs(10),
        || {
            hub_addr = pc.service.sync_addr();
            hub_addr.is_some()
        },
    );
    let hub_addr = hub_addr.unwrap();
    let via_wifi = rt.block_on(wifi(hub_addr));
    let pc_id = pc.service.device_id().to_owned();
    wait(
        "phone and TV link to the hub",
        Duration::from_secs(15),
        || {
            // Every time: a node that restarts forgets what it was told.
            for (a, class) in [(&phone, DeviceClass::Mobile), (&tv, DeviceClass::Tv)] {
                pc.service
                    .peer_up(a.service.device_id(), class, a.service.sync_addr().unwrap());
                if a.service.hub().as_deref() != Some(pc_id.as_str()) {
                    a.service.peer_up(&pc_id, DeviceClass::Desktop, via_wifi);
                }
            }
            phone.service.hub().as_deref() == Some(pc_id.as_str())
                && tv.service.hub().as_deref() == Some(pc_id.as_str())
        },
    );
    // The TV learns about the phone through the hub's roster.
    wait("everyone knows everyone", Duration::from_secs(10), || {
        [&pc, &phone, &tv]
            .iter()
            .all(|a| a.service.devices().len() == 3)
    });

    let key: MediaKey = "tmdb:movie:603".parse().unwrap();
    let mut samples = Samples::default();
    // Warm-up: the first links settle (TLS sessions, caches).
    let mut warm = Samples::default();
    measure(
        &phone,
        &tv,
        &"tmdb:movie:1".parse().unwrap(),
        10_000,
        5,
        &mut warm,
    );
    let started = Instant::now();
    measure(&phone, &tv, &key, 100_000, SAMPLES, &mut samples);
    measure(&tv, &phone, &key, 200_000, SAMPLES, &mut samples);
    measure(&pc, &phone, &key, 300_000, SAMPLES, &mut samples);
    println!(
        "{} pauses in {:?} (Wi-Fi {WIFI_MIN_MS}–{WIFI_MAX_MS} ms each way)",
        3 * SAMPLES,
        started.elapsed()
    );
    let banner = report("pause → banner on the other device", samples.banner);
    let position = report("pause → position in the other library", samples.position);
    assert!(banner <= P95_LIMIT, "banner p95 {banner:?}");
    assert!(position <= P95_LIMIT, "position p95 {position:?}");
}
