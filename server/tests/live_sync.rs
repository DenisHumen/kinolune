// SPDX-License-Identifier: MPL-2.0
//! SYNC-023 end to end: the app's sync service against a real server over
//! TLS. A phone connects the server, a TV of the family finds it by itself;
//! marks and the live position go through the server, and a device that lost
//! its library gets the marks back from it.
//!
//! The devices never learn each other's address, so there is no other way
//! than the server. mDNS runs on the loopback and a private port.

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_catalog::{Catalog, ProfileSettings};
use pa_discovery::{DeviceClass, Fingerprint, Interfaces, MdnsConfig, PinnedVerifier};
use pa_library::progress::{self, PositionReport, Thresholds};
use pa_library::rusqlite::Connection;
use pa_model::{MediaKey, MediaKind};
use pa_secrets::{MemoryStore, SecretStore};
use pa_server::config::{DiscoveryConfig, RelayServerConfig, RemoteConfig};
use pa_server::{Config, Server};
use pa_sync::lan::server::{ServerAddress, ServerTrust};
use pa_sync::lan::service::{ServiceConfig, ServiceEvent, SyncLibrary, SyncService};
use pa_sync::proto::PlayState;
use pa_sync::seal::SealKey;
use pa_sync::{Op, OpId, Replica, outbox};
use tokio::io::{AsyncReadExt as _, AsyncWriteExt as _};
use tokio::runtime::Runtime;
use tokio::sync::oneshot;
use tokio_rustls::rustls::pki_types::{CertificateDer, PrivateKeyDer, ServerName};
use tokio_rustls::{TlsAcceptor, TlsConnector, rustls};

/// What the card asks of a change on its way to another device.
const FAST: Duration = Duration::from_secs(2);
const SETTLE: Duration = Duration::from_secs(20);

struct Library {
    conn: Mutex<Connection>,
    replica: Mutex<Option<Replica>>,
    restored: AtomicU64,
}

impl Library {
    fn new(restored: u64) -> Arc<Self> {
        Arc::new(Self {
            conn: Mutex::new(pa_library::open_in_memory().unwrap()),
            replica: Mutex::new(None),
            restored: AtomicU64::new(restored),
        })
    }

    fn play(&self, key: &MediaKey, position_ms: u64) {
        let mut conn = self.conn.lock().unwrap();
        let mut replica = self.replica.lock().unwrap();
        let report = PositionReport {
            profile_id: 1,
            key: key.clone(),
            kind: MediaKind::Movie,
            position_ms,
            duration_ms: Some(6_000_000),
        };
        progress::report_position(
            &mut conn,
            replica.as_mut().expect("sync is on"),
            &Thresholds::default(),
            &report,
            now_ms(),
        )
        .unwrap();
    }

    fn watched(&self, key: &MediaKey) {
        let mut conn = self.conn.lock().unwrap();
        let mut replica = self.replica.lock().unwrap();
        let replica = replica.as_mut().expect("sync is on");
        progress::mark_watched(&mut conn, replica, 1, key, now_ms()).unwrap();
    }

    fn get(&self, key: &MediaKey) -> Option<(u64, bool)> {
        progress::get(&self.conn.lock().unwrap(), 1, key)
            .unwrap()
            .map(|p| (p.position_ms, p.watched))
    }
}

impl SyncLibrary for Library {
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
        outbox::ack(&self.conn.lock().unwrap(), op_id)
            .map(drop)
            .map_err(|e| e.to_string())
    }
    fn apply(&self, op: &Op) -> Result<bool, String> {
        let conn = self.conn.lock().unwrap();
        let mut r = self.replica.lock().unwrap();
        match r.as_mut() {
            Some(r) => r
                .receive_into(&conn, op, now_ms())
                .map_err(|e| e.to_string()),
            None => Ok(false),
        }
    }
    fn restored_at(&self) -> u64 {
        self.restored.load(Ordering::Relaxed)
    }
}

fn now_ms() -> i64 {
    let since = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
    i64::try_from(since.as_millis()).unwrap()
}

fn mdns() -> MdnsConfig {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .subsec_nanos();
    let n = nanos.wrapping_add(NEXT.fetch_add(7919, Ordering::Relaxed)) ^ std::process::id();
    MdnsConfig {
        port: Some(30_000 + u16::try_from(n % 20_000).unwrap()),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    }
}

struct Device {
    service: SyncService,
    library: Arc<Library>,
}

/// A device; the same `dir` and `store` give the same device again.
fn device_in(
    dir: PathBuf,
    store: Arc<dyn SecretStore>,
    name: &str,
    class: DeviceClass,
    mdns: Option<MdnsConfig>,
    restored: u64,
) -> Device {
    let config = ServiceConfig {
        mdns,
        ..ServiceConfig::new(dir, name, class)
    };
    device_with(config, store, restored)
}

fn device_with(config: ServiceConfig, store: Arc<dyn SecretStore>, restored: u64) -> Device {
    let library = Library::new(restored);
    let config = ServiceConfig {
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        flush_interval: Duration::from_millis(200),
        ..config
    };
    let service =
        SyncService::open(config, store, Arc::clone(&library) as Arc<dyn SyncLibrary>).unwrap();
    Device { service, library }
}

fn device(dir: &Path, name: &str, class: DeviceClass, mdns: Option<MdnsConfig>) -> Device {
    let store = Arc::new(MemoryStore::new());
    device_in(dir.join(name), store, name, class, mdns, 0)
}

struct Home {
    rt: Runtime,
    id: String,
    addr: SocketAddr,
    pin: Fingerprint,
    pairing: pa_server::pairing::Pairing,
    stop: Option<oneshot::Sender<()>>,
    task: Option<tokio::task::JoinHandle<Result<(), pa_server::Error>>>,
}

impl Home {
    fn start(data: &Path, listen: SocketAddr, mdns: Option<MdnsConfig>) -> Self {
        Self::start_with(data, listen, mdns, RemoteConfig::default())
    }

    fn start_with(
        data: &Path,
        listen: SocketAddr,
        mdns: Option<MdnsConfig>,
        remote: RemoteConfig,
    ) -> Self {
        std::fs::create_dir_all(data).unwrap();
        let rt = Runtime::new().unwrap();
        let config = Config {
            listen,
            discovery: DiscoveryConfig {
                enabled: mdns.is_some(),
                ..DiscoveryConfig::default()
            },
            remote,
            ..Config::default()
        };
        let mut server = rt.block_on(Server::bind(&config, data)).unwrap();
        if let Some(mdns) = mdns {
            server = server.with_mdns(mdns);
        }
        let id = server.hub().hub_id().to_owned();
        assert_eq!(id, server.server_id(), "mDNS and the roster name one id");
        let addr = server.local_addr().unwrap();
        let pin = server.fingerprint().expect("TLS is on by default");
        let pairing = server.hub().pairing().clone();
        let (stop, stopped) = oneshot::channel::<()>();
        let task = rt.spawn(server.run(async {
            let _ = stopped.await;
        }));
        Self {
            rt,
            id,
            addr,
            pin,
            pairing,
            stop: Some(stop),
            task: Some(task),
        }
    }

    fn address(&self) -> ServerAddress {
        let url = format!("https://{}", self.addr);
        ServerAddress::parse(&url, Some(&self.pin.to_string())).unwrap()
    }

    /// What the app does: asks for an invitation and connects.
    fn connect(&self, device: &Device) -> Result<(), String> {
        let code = self.pairing.invite(false).unwrap().code;
        device
            .service
            .connect_server(&self.id, self.address(), &code)
            .map(drop)
            .map_err(|e| {
                println!("not connected: {}", e.message);
                e.code.to_owned()
            })
    }

    fn sees(&self, device: &Device) -> bool {
        self.online(device.service.device_id())
    }

    fn online(&self, id: &str) -> bool {
        self.pairing
            .devices()
            .iter()
            .any(|d| d.device_id == id && d.revoked_ms.is_none())
    }

    fn stop(mut self) {
        let _ = self.stop.take().unwrap().send(());
        let task = self.task.take().unwrap();
        self.rt.block_on(task).unwrap().unwrap();
    }
}

fn any_port() -> SocketAddr {
    "127.0.0.1:0".parse().unwrap()
}

/// Waits for `ok`; returns how long it took.
fn wait(what: &str, limit: Duration, mut ok: impl FnMut() -> bool) -> Duration {
    let start = Instant::now();
    while !ok() {
        assert!(start.elapsed() < limit, "timed out: {what}");
        std::thread::sleep(Duration::from_millis(10));
    }
    start.elapsed()
}

fn linked(device: &Device, id: &str) -> bool {
    device
        .service
        .devices()
        .iter()
        .any(|d| d.device_id == id && d.online)
}

fn movie(n: u32) -> MediaKey {
    format!("tmdb:movie:{n}").parse().unwrap()
}

/// Phone and TV in one family, without a way to each other.
fn pair(phone: &Device, tv: &Device) {
    let invite = phone.service.invite().unwrap();
    tv.service.join(&invite.qr).unwrap();
    wait("the phone knows the TV", SETTLE, || {
        phone.service.devices().len() >= 2 && phone.service.is_running()
    });
}

/// Marks and the live position go both ways within the time of the card.
fn both_ways(a: &Device, b: &Device, first: u32) {
    for (n, (from, to)) in (first..).zip([(a, b), (b, a)]) {
        let (seen, done) = (movie(n * 10), movie(n * 10 + 1));
        from.library.play(&seen, 1_234_000);
        from.library.watched(&done);
        from.service.library_changed();
        let took = wait("a mark through the server", FAST, || {
            to.library.get(&seen) == Some((1_234_000, false))
                && to.library.get(&done).is_some_and(|p| p.1)
        });
        println!("marks through the server: {took:?}");

        // The bar moves every second: three beats, each one arrives.
        for beat in 1..=3u64 {
            let at = 1_234_000 + beat * 1000;
            from.service
                .heartbeat("1", &seen, at, Some(6_000_000), PlayState::Playing)
                .unwrap();
            let took = wait("the live position through the server", FAST, || {
                to.service
                    .playing_elsewhere()
                    .iter()
                    .any(|u| u.key == seen && u.position_ms == at)
            });
            println!("live position through the server: {took:?}");
        }
        from.service
            .heartbeat("1", &seen, 1_240_000, Some(6_000_000), PlayState::Stopped)
            .unwrap();
        wait("the end of playback", FAST, || {
            to.service.playing_elsewhere().is_empty()
        });
    }
}

#[test]
fn a_phone_connects_the_server_and_the_tv_finds_it() {
    let tmp = tempfile::tempdir().unwrap();
    let net = mdns();
    let home = Home::start(&tmp.path().join("home"), any_port(), Some(net.clone()));
    let phone = device(tmp.path(), "phone", DeviceClass::Mobile, None);
    let tv = device(tmp.path(), "tv", DeviceClass::Tv, Some(net));

    // The phone is alone: it joins the family of the server.
    home.connect(&phone).unwrap();
    wait("the phone is linked", SETTLE, || linked(&phone, &home.id));
    // Again: nothing to pair, the address is just kept.
    phone
        .service
        .connect_server(&home.id, home.address(), "000000")
        .unwrap();

    // The TV pairs with the phone only. The server learns about it from the
    // phone, and the TV finds the server on the network.
    pair(&phone, &tv);
    wait("the server knows the TV", SETTLE, || home.sees(&tv));
    wait("the TV is linked", SETTLE, || linked(&tv, &home.id));
    wait("the phone is linked again", SETTLE, || {
        linked(&phone, &home.id)
    });
    assert!(!linked(&tv, phone.service.device_id()), "no other way");
    both_ways(&phone, &tv, 1);

    // A device removed on the phone is out on the server, too.
    phone.service.unpair(tv.service.device_id()).unwrap();
    wait("the server drops the TV", SETTLE, || !home.sees(&tv));
    home.stop();
}

#[test]
fn the_server_joins_a_family_that_exists() {
    let tmp = tempfile::tempdir().unwrap();
    let net = mdns();
    let home = Home::start(&tmp.path().join("home"), any_port(), Some(net.clone()));
    let phone = device(tmp.path(), "phone", DeviceClass::Mobile, None);
    let tv = device(tmp.path(), "tv", DeviceClass::Tv, Some(net));
    pair(&phone, &tv);
    let family = phone.service.family_id().unwrap();
    assert_ne!(home.pairing.family_id(), family);

    // A wrong code changes nothing on either side.
    let code = home.pairing.invite(false).unwrap().code;
    let wrong = if code == "000000" { "111111" } else { "000000" };
    let err = phone
        .service
        .connect_server(&home.id, home.address(), wrong)
        .unwrap_err();
    assert_eq!(err.code, "wrong_code", "{}", err.message);
    assert_ne!(home.pairing.family_id(), family);

    home.connect(&phone).unwrap();
    assert_eq!(home.pairing.family_id(), family);
    wait("the phone is linked", SETTLE, || linked(&phone, &home.id));

    // The TV was told nothing, and there is no link to the phone to learn
    // about the server from: it needs one for a moment.
    let (at_phone, at_tv) = (
        phone.service.sync_addr().unwrap(),
        tv.service.sync_addr().unwrap(),
    );
    let phone_id = phone.service.device_id().to_owned();
    phone
        .service
        .peer_up(tv.service.device_id(), DeviceClass::Tv, at_tv);
    tv.service.peer_up(&phone_id, DeviceClass::Mobile, at_phone);
    wait("the TV hears about the server and finds it", SETTLE, || {
        linked(&tv, &home.id)
    });
    both_ways(&phone, &tv, 1);

    // Another family cannot take a server that is in use.
    let (pc, tablet) = (
        device(tmp.path(), "pc", DeviceClass::Desktop, None),
        device(tmp.path(), "tablet", DeviceClass::Mobile, None),
    );
    pair(&pc, &tablet);
    assert_eq!(home.connect(&pc), Err("server_in_use".to_owned()));
    assert_eq!(home.pairing.family_id(), family);
    home.stop();
}

#[test]
fn a_lost_library_comes_back_and_a_restarted_server_too() {
    let tmp = tempfile::tempdir().unwrap();
    let data = tmp.path().join("home");
    let home = Home::start(&data, any_port(), None);
    let store: Arc<dyn SecretStore> = Arc::new(MemoryStore::new());
    let dir = tmp.path().join("phone");
    let phone = device_in(
        dir.clone(),
        Arc::clone(&store),
        "phone",
        DeviceClass::Mobile,
        None,
        0,
    );
    home.connect(&phone).unwrap();
    wait("the phone is linked", SETTLE, || linked(&phone, &home.id));
    phone.library.play(&movie(1), 777_000);
    phone.library.watched(&movie(2));
    phone.service.library_changed();
    wait("the server has the marks", FAST, || {
        phone.library.pending().unwrap().is_empty()
    });

    // The server goes away and comes back at the same address: the app
    // connects again by itself, and what changed meanwhile arrives.
    let addr = home.addr;
    home.stop();
    wait("the link is gone", SETTLE, || {
        phone
            .service
            .devices()
            .iter()
            .all(|d| d.this_device || !d.online)
    });
    phone.library.watched(&movie(3));
    phone.service.library_changed();
    let home = Home::start(&data, addr, None);
    wait("the phone is back", SETTLE, || linked(&phone, &home.id));
    wait("the change made offline arrives", FAST, || {
        phone.library.pending().unwrap().is_empty()
    });
    drop(phone);

    // The same phone with an empty library (a rollback, LIB-030). The
    // server is the only other device.
    let lost_at = u64::try_from(now_ms()).unwrap();
    let phone = device_in(dir, store, "phone", DeviceClass::Mobile, None, lost_at);
    assert_eq!(phone.library.get(&movie(1)), None);
    let events = phone.service.subscribe();
    assert!(
        phone.service.start().unwrap(),
        "the server is in the family"
    );
    wait("the marks come back", SETTLE, || {
        phone.library.get(&movie(1)) == Some((777_000, false))
            && phone.library.get(&movie(2)).is_some_and(|p| p.1)
            && phone.library.get(&movie(3)).is_some_and(|p| p.1)
    });
    assert!(
        events
            .try_iter()
            .any(|e| matches!(e, ServiceEvent::LibraryChanged))
    );
    home.stop();
}

/// A man in the middle with a certificate of its own that passes every
/// byte on to the server.
fn middleman(home: &Home) -> SocketAddr {
    proxy(home, None).0
}

/// [`middleman`] that breaks the connection instead of passing on a chunk
/// from the server with `cut` in it. Also returns its certificate.
fn proxy(home: &Home, cut: Option<&'static [u8]>) -> (SocketAddr, Fingerprint) {
    let pair = rcgen::KeyPair::generate().unwrap();
    let cert = rcgen::CertificateParams::new(vec!["localhost".to_owned()])
        .unwrap()
        .self_signed(&pair)
        .unwrap();
    let pin = Fingerprint::of_der(cert.der());
    // Any side of a real TLS stack will do.
    let mut config = rustls::ServerConfig::builder_with_provider(Arc::new(ring_provider()))
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(
            vec![CertificateDer::from(cert.der().to_vec())],
            PrivateKeyDer::try_from(pair.serialize_der()).unwrap(),
        )
        .unwrap();
    config.alpn_protocols = vec![b"http/1.1".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(config));
    let connector = TlsConnector::from(Arc::new(PinnedVerifier::client_config(home.pin).unwrap()));
    let target = home.addr;
    let listener = home
        .rt
        .block_on(tokio::net::TcpListener::bind("127.0.0.1:0"))
        .unwrap();
    let addr = listener.local_addr().unwrap();
    home.rt.spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let (acceptor, connector) = (acceptor.clone(), connector.clone());
            tokio::spawn(async move {
                let Ok(mut a) = acceptor.accept(tcp).await else {
                    return;
                };
                let tcp = tokio::net::TcpStream::connect(target).await.unwrap();
                let name = ServerName::try_from("localhost").unwrap();
                let mut b = connector.connect(name, tcp).await.unwrap();
                let Some(cut) = cut else {
                    let _ = tokio::io::copy_bidirectional(&mut a, &mut b).await;
                    return;
                };
                let (mut from_a, mut to_a) = tokio::io::split(a);
                let (mut from_b, mut to_b) = tokio::io::split(b);
                let up = tokio::io::copy(&mut from_a, &mut to_b);
                let down = async {
                    let mut buf = vec![0u8; 64 * 1024];
                    loop {
                        let n = from_b.read(&mut buf).await.unwrap_or(0);
                        if n == 0 || buf[..n].windows(cut.len()).any(|w| w == cut) {
                            return;
                        }
                        to_a.write_all(&buf[..n]).await.unwrap();
                    }
                };
                tokio::select! {
                    _ = up => {}
                    () = down => {}
                }
            });
        }
    });
    (addr, pin)
}

/// SUB-043: the server was set up anew: another id, another certificate, the
/// same address. The phone connects it. The TV was off, never pairs and is
/// told nothing: it finds the new server where the old one was.
#[test]
fn a_server_set_up_anew_comes_back_on_every_device() {
    let tmp = tempfile::tempdir().unwrap();
    let home = Home::start(&tmp.path().join("home"), any_port(), None);
    let phone = device(tmp.path(), "phone", DeviceClass::Mobile, None);
    let tv = device(tmp.path(), "tv", DeviceClass::Tv, None);
    home.connect(&phone).unwrap();
    pair(&phone, &tv);
    wait("the server knows the TV", SETTLE, || home.sees(&tv));
    assert!(
        tv.service
            .set_server_address(&home.id, home.address())
            .unwrap()
    );
    wait("the TV is linked", SETTLE, || linked(&tv, &home.id));
    tv.service.stop();

    let (addr, old) = (home.addr, home.id.clone());
    home.stop();
    let home = Home::start(&tmp.path().join("anew"), addr, None);
    assert_ne!(home.id, old);
    home.connect(&phone).unwrap();
    wait("the phone is linked", SETTLE, || linked(&phone, &home.id));
    assert!(
        phone.service.devices().iter().all(|d| d.device_id != old),
        "the old server is no longer in the family"
    );
    assert!(home.sees(&tv), "the phone told of the TV");

    assert!(tv.service.devices().iter().all(|d| d.device_id != home.id));
    assert!(tv.service.start().unwrap());
    wait("the TV has the new server", SETTLE, || {
        linked(&tv, &home.id)
    });
    assert!(tv.service.devices().iter().all(|d| d.device_id != old));
    both_ways(&phone, &tv, 1);

    // After a restart of the app the address is still known.
    tv.service.stop();
    assert!(tv.service.start().unwrap());
    wait("the TV is linked again", SETTLE, || linked(&tv, &home.id));

    // Another server at that address, not let in by anybody, stays out.
    home.stop();
    let stranger = Home::start(&tmp.path().join("stranger"), addr, None);
    std::thread::sleep(Duration::from_secs(4));
    assert!(!linked(&tv, &stranger.id) && !linked(&phone, &stranger.id));
    assert!(!stranger.online(tv.service.device_id()));
    stranger.stop();
}

#[test]
fn a_server_removed_or_lost_on_the_way_can_be_connected_again() {
    let tmp = tempfile::tempdir().unwrap();
    let data = tmp.path().join("home");
    let home = Home::start(&data, any_port(), None);
    let phone = device(tmp.path(), "phone", DeviceClass::Mobile, None);
    let tv = device(tmp.path(), "tv", DeviceClass::Tv, None);
    pair(&phone, &tv);
    let family = phone.service.family_id().unwrap();
    let knows = |d: &Device| d.service.devices().iter().any(|x| x.device_id == home.id);

    // The server joins, but the phone never hears of it: an error, and no
    // server that only seems to be in the family.
    let (addr, pin) = proxy(&home, Some(b"pair.done"));
    let cut = ServerAddress::parse(&format!("https://{addr}"), Some(&pin.to_string())).unwrap();
    let code = home.pairing.invite(true).unwrap().code;
    phone
        .service
        .connect_server(&home.id, cut, &code)
        .unwrap_err();
    assert_eq!(home.pairing.family_id(), family, "the server has joined");
    assert!(!knows(&phone));
    home.connect(&phone).unwrap();
    wait("the phone is linked", SETTLE, || linked(&phone, &home.id));

    // Nobody tells the server that the phone removed it; the button works
    // again all the same.
    phone.service.unpair(&home.id).unwrap();
    assert!(!linked(&phone, &home.id));
    home.connect(&phone).unwrap();
    wait("the phone is linked again", SETTLE, || {
        linked(&phone, &home.id)
    });
    assert_eq!(home.pairing.family_id(), family);

    // What the server saved loads.
    home.stop();
    let home = Home::start(&data, any_port(), None);
    assert_eq!(home.pairing.family_id(), family);
    home.stop();
}

/// One end of a pairing with the server, as anybody in the network opens it.
async fn pairing_socket(
    addr: SocketAddr,
    pin: Fingerprint,
    path: &str,
) -> tokio_tungstenite::WebSocketStream<tokio_rustls::client::TlsStream<tokio::net::TcpStream>> {
    let connector = TlsConnector::from(Arc::new(PinnedVerifier::client_config(pin).unwrap()));
    let tcp = tokio::net::TcpStream::connect(addr).await.unwrap();
    let name = ServerName::try_from("localhost").unwrap();
    let stream = connector.connect(name, tcp).await.unwrap();
    tokio_tungstenite::client_async(format!("wss://localhost{path}"), stream)
        .await
        .unwrap()
        .0
}

#[test]
fn a_stranger_cannot_pair_the_server_with_itself() {
    use futures_util::{SinkExt as _, StreamExt as _};

    let tmp = tempfile::tempdir().unwrap();
    let data = tmp.path().join("home");
    let home = Home::start(&data, any_port(), None);
    let family = home.pairing.family_id();
    home.pairing.invite(true).unwrap();
    // The stranger has no code and only copies frames between the two sides.
    let answer = home.rt.block_on(async {
        let mut join = pairing_socket(home.addr, home.pin, "/api/v1/pair/join").await;
        let mut pair = pairing_socket(home.addr, home.pin, "/api/v1/pair").await;
        let limit = Duration::from_secs(10);
        for _ in 0..8 {
            tokio::select! {
                m = tokio::time::timeout(limit, join.next()) => match m.unwrap() {
                    Some(Ok(m)) if m.is_text() => pair.send(m).await.unwrap(),
                    _ => break,
                },
                m = tokio::time::timeout(limit, pair.next()) => match m.unwrap() {
                    Some(Ok(m)) if m.is_text() => {
                        let text = m.to_text().unwrap().to_owned();
                        if text.contains("pair.error") || text.contains("pair.welcome") {
                            return text;
                        }
                        join.send(m).await.unwrap();
                    }
                    _ => break,
                },
            }
        }
        String::new()
    });
    assert!(answer.contains("pair.denied"), "{answer}");
    assert_eq!(home.pairing.family_id(), family);
    // The server is whole: a phone connects, and it starts again.
    let phone = device(tmp.path(), "phone", DeviceClass::Mobile, None);
    home.connect(&phone).unwrap();
    home.stop();
    Home::start(&data, any_port(), None).stop();
}

/// The deprecated ring provider: see `pa_discovery::PinnedVerifier`.
#[allow(deprecated)]
fn ring_provider() -> rustls::crypto::CryptoProvider {
    rustls::crypto::ring::default_provider()
}

#[test]
fn a_server_found_by_itself_must_vouch_for_its_certificate() {
    let tmp = tempfile::tempdir().unwrap();
    let home = Home::start(&tmp.path().join("home"), any_port(), None);
    let phone = device(tmp.path(), "phone", DeviceClass::Mobile, None);
    let tv = device(tmp.path(), "tv", DeviceClass::Tv, None);
    home.connect(&phone).unwrap();
    pair(&phone, &tv);
    wait("the server knows the TV", SETTLE, || home.sees(&tv));

    let at = |addr: SocketAddr| ServerAddress {
        host: addr.ip().to_string(),
        port: addr.port(),
        trust: ServerTrust::Vouched,
    };
    // The bytes are the server's, the certificate is not.
    assert!(
        tv.service
            .set_server_address(&home.id, at(middleman(&home)))
            .unwrap()
    );
    let until = Instant::now() + Duration::from_secs(4);
    while Instant::now() < until {
        assert!(!linked(&tv, &home.id), "a man in the middle got a link");
        std::thread::sleep(Duration::from_millis(20));
    }
    // The server itself is fine without a pin.
    tv.service
        .set_server_address(&home.id, at(home.addr))
        .unwrap();
    wait("the TV is linked", SETTLE, || linked(&tv, &home.id));
    // Nobody pairs with a server that only vouches for itself.
    let pc = device(tmp.path(), "pc", DeviceClass::Desktop, None);
    let err = pc
        .service
        .connect_server(&home.id, at(home.addr), "123456")
        .unwrap_err();
    assert_eq!(err.code, "not_found");
    home.stop();
}

/// The library of the app, for what the bare one above has no notion of.
struct App(Arc<Catalog>);

impl SyncLibrary for App {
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
    fn restored_at(&self) -> u64 {
        u64::try_from(self.0.restored_at()).unwrap_or(0)
    }
}

/// What `CoreSync::connect_server` of the app does.
fn connect_app(home: &Home, catalog: &Catalog, service: &SyncService) {
    let joins = !service.is_paired();
    if joins {
        catalog.adopt_family_profiles().unwrap();
    }
    let code = home.pairing.invite(false).unwrap().code;
    service
        .connect_server(&home.id, home.address(), &code)
        .unwrap();
    if joins && service.devices().len() <= 2 {
        catalog.send_first_profile().unwrap();
    }
}

#[test]
fn the_first_device_gives_the_server_its_profile_and_the_next_one_takes_it() {
    let tmp = tempfile::tempdir().unwrap();
    let home = Home::start(&tmp.path().join("home"), any_port(), None);
    let app = |name: &str, class| {
        let dir = tmp.path().join(name);
        let catalog = Arc::new(Catalog::open(dir.join("library.db")).unwrap());
        let config = ServiceConfig {
            bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
            mdns: None,
            flush_interval: Duration::from_millis(200),
            ..ServiceConfig::new(dir.join("sync"), name, class)
        };
        let library = Arc::new(App(Arc::clone(&catalog)));
        let service = SyncService::open(config, Arc::new(MemoryStore::new()), library).unwrap();
        (catalog, service)
    };
    let first = |catalog: &Catalog| {
        let all = catalog.profiles().unwrap();
        all.iter()
            .find(|p| p.sync_id == "default")
            .unwrap()
            .name
            .clone()
    };

    let (phone, phone_sync) = app("phone", DeviceClass::Mobile);
    let mom = ProfileSettings {
        name: "Mom".into(),
        ..ProfileSettings::default()
    };
    let id = phone.profiles().unwrap()[0].id;
    phone.update_profile(id, &mom, None).unwrap();
    connect_app(&home, &phone, &phone_sync);

    let (tv, tv_sync) = app("tv", DeviceClass::Tv);
    assert_ne!(first(&tv), "Mom");
    connect_app(&home, &tv, &tv_sync);
    wait("the TV takes the profile", SETTLE, || first(&tv) == "Mom");
    // And its own blank one never goes out over it.
    std::thread::sleep(Duration::from_secs(2));
    assert_eq!((first(&phone), first(&tv)), ("Mom".into(), "Mom".into()));
    home.stop();
}

/// The door of the home network: the server's address as the phone knows it.
/// Shut, nobody is there and every connection through it is cut.
struct Door {
    addr: SocketAddr,
    open: Arc<AtomicU32>,
    task: Option<tokio::task::JoinHandle<()>>,
}

impl Door {
    fn open(home: &Home, at: SocketAddr) -> Self {
        let listener = home.rt.block_on(tokio::net::TcpListener::bind(at)).unwrap();
        let (addr, target) = (listener.local_addr().unwrap(), home.addr);
        let open = Arc::new(AtomicU32::new(0));
        let count = Arc::clone(&open);
        let task = home.rt.spawn(async move {
            let mut through = tokio::task::JoinSet::new();
            while let Ok((mut a, _)) = listener.accept().await {
                let count = Arc::clone(&count);
                through.spawn(async move {
                    let mut b = tokio::net::TcpStream::connect(target).await.unwrap();
                    count.fetch_add(1, Ordering::Relaxed);
                    let _ = tokio::io::copy_bidirectional(&mut a, &mut b).await;
                    count.fetch_sub(1, Ordering::Relaxed);
                });
            }
        });
        Self {
            addr,
            open,
            task: Some(task),
        }
    }

    fn shut(mut self, home: &Home) -> SocketAddr {
        let task = self.task.take().unwrap();
        task.abort();
        let _ = home.rt.block_on(task);
        self.addr
    }
}

/// The phone leaves home: its marks and its live position still go to the
/// TV through the server, by the relay that brings it the files. Back home
/// it takes the home network again.
#[test]
fn a_phone_away_from_home_syncs_through_the_relay() {
    use pa_iroh::{IrohTunnel, Options, Relays};
    use pa_sources::SourceManager;
    use pa_sources::remote::{self, RelayChoice, RemoteHooks, RemoteSettings};

    const PASSWORD: &str = "correct horse battery";
    let tmp = tempfile::tempdir().unwrap();
    let relay = RemoteConfig {
        enabled: Some(true),
        relay: Some("builtin".into()),
        direct: false,
        relay_server: Some(RelayServerConfig {
            listen: any_port(),
            url: None,
        }),
        ..RemoteConfig::default()
    };
    let home = Home::start_with(&tmp.path().join("home"), any_port(), None, relay);
    let door = Door::open(&home, any_port());
    let url = format!("https://{}", door.addr);
    let pin = home.pin.to_string();

    // The app: the server is a source with remote access, seen at home once.
    remote::set_remote_hooks(RemoteHooks {
        tunnel: Some(Arc::new(
            IrohTunnel::new(Options {
                relays: Relays::Disabled,
                direct: false,
                bind: None,
            })
            .unwrap(),
        )),
        our_relay: None,
    });
    let trust = pa_remote::Trust::Pinned(home.pin);
    pa_remote::Client::new(&pa_remote::Config::new(&url, trust).unwrap())
        .unwrap()
        .setup("Admin", PASSWORD, None)
        .unwrap();
    let catalog = Arc::new(Catalog::open(tmp.path().join("library.db")).unwrap());
    let secrets: Arc<dyn SecretStore> = Arc::new(MemoryStore::new());
    catalog.set_source_secrets(Arc::clone(&secrets));
    let manager = SourceManager::open(catalog.path(), secrets).unwrap();
    let password = pa_secrets::SecretString::new(PASSWORD);
    let account = pa_sources::kinolune_sign_in(&url, Some(&pin), "Admin", &password).unwrap();
    let source = manager.create_kinolune(account, Some("Home")).unwrap().id;
    let settings = RemoteSettings {
        enabled: true,
        relay: RelayChoice::Builtin,
        ..RemoteSettings::default()
    };
    manager.set_kinolune_remote(source, settings).unwrap();
    let seen = manager.check_kinolune_remote(source).unwrap();
    assert_eq!(seen.problem, None, "{seen:?}");

    let mut config = ServiceConfig {
        mdns: None,
        ..ServiceConfig::new(tmp.path().join("phone"), "phone", DeviceClass::Mobile)
    };
    config.lan.routes = Some(pa_catalog::server_ways::server_routes(Arc::downgrade(
        &catalog,
    )));
    let phone = device_with(config, Arc::new(MemoryStore::new()), 0);
    let tv = device(tmp.path(), "tv", DeviceClass::Tv, None);
    let code = home.pairing.invite(false).unwrap().code;
    let at_home = ServerAddress::parse(&url, Some(&pin)).unwrap();
    phone
        .service
        .connect_server(&home.id, at_home, &code)
        .unwrap();
    home.connect(&tv).unwrap();
    for device in [&phone, &tv] {
        wait("a link at home", SETTLE, || home.sees(device));
    }
    both_ways(&phone, &tv, 1);
    wait("a link through the door", SETTLE, || {
        door.open.load(Ordering::Relaxed) > 0
    });

    let addr = door.shut(&home);
    phone.service.network_changed();
    wait("the old link is gone", SETTLE, || !linked(&phone, &home.id));
    // Watched on the way, before there is a link again.
    let on_the_way = movie(900);
    phone.library.play(&on_the_way, 42_000);
    phone.service.library_changed();
    let took = wait("a link away from home", SETTLE, || {
        linked(&phone, &home.id) && tv.library.get(&on_the_way) == Some((42_000, false))
    });
    println!("away from home, a link after {took:?}");
    both_ways(&phone, &tv, 5);

    let door = Door::open(&home, addr);
    phone.service.network_changed();
    let took = wait("home again", SETTLE, || {
        door.open.load(Ordering::Relaxed) > 0 && linked(&phone, &home.id)
    });
    println!("at home again after {took:?}");
    both_ways(&phone, &tv, 9);
    drop((phone, tv));
    home.stop();
}
