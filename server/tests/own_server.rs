// SPDX-License-Identifier: MPL-2.0
//! SUB-044 end to end: a new device signed in to the same Kinolune account
//! finds the family through the person's own server, though no other device
//! is open, and comes in only after a tap. Real sync services, a real server
//! over TLS, mDNS on the loopback and a private port.

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::Path;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_discovery::{DeviceClass, Fingerprint, Interfaces, MdnsConfig, PinnedVerifier};
use pa_pairing::{DeviceIdentity, DeviceKind};
use pa_secrets::MemoryStore;
use pa_server::join::{JoinDesk, PairRequest};
use pa_server::{Config, Server};
use pa_sync::lan::join::{AccountKey, JoinAsk};
use pa_sync::lan::pair::{self, JoinAs};
use pa_sync::lan::server::ServerAddress;
use pa_sync::lan::service::{OwnFamily, OwnSearch, ServiceConfig, SyncLibrary, SyncService};
use pa_sync::refused::{self, RefusedDevice};
use pa_sync::{Op, OpId};
use tokio::io::{AsyncReadExt as _, AsyncWriteExt as _};
use tokio::net::TcpStream;
use tokio::runtime::Runtime;
use tokio::sync::oneshot;
use tokio_rustls::TlsConnector;
use tokio_rustls::rustls::pki_types::ServerName;

const ACCOUNT: &str = "0d6b7a52-9a0e-4a53-8d0a-1f0a5c1d2e3f";
const OTHER: &str = "5f3a0c9e-7a50-4e0f-9f43-0c6a4c1f0f12";
const SETTLE: Duration = Duration::from_secs(25);

/// A library that keeps only what the family did not let in.
#[derive(Default)]
struct Library {
    refused: Mutex<Vec<RefusedDevice>>,
}

impl SyncLibrary for Library {
    fn enable(&self, _: &str) -> Result<(), String> {
        Ok(())
    }
    fn disable(&self) -> Result<(), String> {
        Ok(())
    }
    fn pending(&self) -> Result<Vec<Op>, String> {
        Ok(Vec::new())
    }
    fn ack(&self, _: OpId) -> Result<(), String> {
        Ok(())
    }
    fn apply(&self, op: &Op) -> Result<bool, String> {
        if let Some((_, Some(device))) = refused::parse(&op.body) {
            self.refused.lock().unwrap().push(device);
        }
        Ok(true)
    }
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

fn device(dir: &Path, name: &str, class: DeviceClass, mdns: &MdnsConfig) -> Device {
    let library = Arc::new(Library::default());
    let config = ServiceConfig {
        mdns: Some(mdns.clone()),
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        flush_interval: Duration::from_millis(200),
        ..ServiceConfig::new(dir.join(name), name, class)
    };
    let store = Arc::new(MemoryStore::new());
    let service =
        SyncService::open(config, store, Arc::clone(&library) as Arc<dyn SyncLibrary>).unwrap();
    Device { service, library }
}

impl Device {
    fn step(&self) -> OwnSearch {
        self.service
            .find_own_step(Duration::from_millis(100), None)
            .unwrap()
    }

    /// Signs in and looks for the others, as the first screen does.
    fn look(&self, account: &str) {
        self.service.set_account(Some(account)).unwrap();
        self.service.find_own().unwrap();
    }
}

struct Home {
    rt: Runtime,
    id: String,
    addr: SocketAddr,
    pin: Fingerprint,
    pairing: pa_server::pairing::Pairing,
    joins: JoinDesk,
    stop: Option<oneshot::Sender<()>>,
    task: Option<tokio::task::JoinHandle<Result<(), pa_server::Error>>>,
}

impl Home {
    fn start(data: &Path, mdns: &MdnsConfig) -> Self {
        std::fs::create_dir_all(data).unwrap();
        let rt = Runtime::new().unwrap();
        let config = Config {
            listen: "127.0.0.1:0".parse().unwrap(),
            ..Config::default()
        };
        let server = rt
            .block_on(Server::bind(&config, data))
            .unwrap()
            .with_mdns(mdns.clone());
        let id = server.server_id().to_owned();
        let addr = server.local_addr().unwrap();
        let pin = server.fingerprint().expect("TLS is on by default");
        let pairing = server.hub().pairing().clone();
        let joins = server.joins().clone();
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
            joins,
            stop: Some(stop),
            task: Some(task),
        }
    }

    fn connect(&self, device: &Device) {
        let url = format!("https://{}", self.addr);
        let address = ServerAddress::parse(&url, Some(&self.pin.to_string())).unwrap();
        let code = self.pairing.invite(false).unwrap().code;
        device
            .service
            .connect_server(&self.id, address, &code)
            .unwrap();
        wait("the server is connected", || {
            device
                .service
                .devices()
                .iter()
                .any(|d| d.device_id == self.id && d.online)
        });
    }

    /// Creates the administrator, as the first page does: until then the
    /// server answers nobody from the network.
    fn set_up(&self) {
        let url = format!("https://{}", self.addr);
        let config = pa_remote::Config::new(&url, pa_remote::Trust::Pinned(self.pin)).unwrap();
        let app = pa_remote::Client::new(&config).unwrap();
        app.setup("Owner", "a long home password", None).unwrap();
    }

    /// Waits until the server and `new` show the same four pictures.
    fn question(&self, new: &Device) -> (PairRequest, OwnFamily) {
        let (mut same, mut by) = (None, None);
        wait("the same pictures here and on the server", || {
            let OwnSearch::Asking {
                pictures: Some(p),
                family,
                ..
            } = new.step()
            else {
                return false;
            };
            by = Some(family);
            same = self
                .joins
                .list()
                .requests
                .into_iter()
                .find(|r| r.pictures.as_deref() == Some(&p[..]));
            same.is_some()
        });
        (same.unwrap(), by.unwrap())
    }

    /// `POST path` from the machine itself; the status.
    fn post(&self, path: &str) -> u16 {
        let request = format!(
            "POST {path} HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        );
        let answer = self.rt.block_on(async {
            let tls =
                TlsConnector::from(Arc::new(PinnedVerifier::client_config(self.pin).unwrap()));
            let tcp = TcpStream::connect(self.addr).await.unwrap();
            let name = ServerName::try_from("localhost").unwrap();
            let mut stream = tls.connect(name, tcp).await.unwrap();
            stream.write_all(request.as_bytes()).await.unwrap();
            let mut answer = vec![0u8; 12];
            stream.read_exact(&mut answer).await.unwrap();
            answer
        });
        String::from_utf8(answer).unwrap()[9..12].parse().unwrap()
    }

    fn stop(mut self) {
        let _ = self.stop.take().unwrap().send(());
        let task = self.task.take().unwrap();
        self.rt.block_on(task).unwrap().unwrap();
    }
}

fn wait(what: &str, mut ok: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ok() {
        assert!(start.elapsed() < SETTLE, "timed out: {what}");
        std::thread::sleep(Duration::from_millis(30));
    }
}

/// Nobody answers `new` for as long as an answer takes otherwise.
#[track_caller]
fn nobody_answers(home: &Home, new: &Device) {
    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(4) {
        let step = new.step();
        assert!(
            matches!(step, OwnSearch::Looking { .. }),
            "{step:?} after {:?}",
            start.elapsed()
        );
        assert!(home.joins.list().requests.is_empty());
    }
}

/// Whether a file under `dir` holds `text`.
fn written(dir: &Path, text: &str) -> bool {
    std::fs::read_dir(dir).unwrap().flatten().any(|e| {
        let path = e.path();
        if path.is_dir() {
            return written(&path, text);
        }
        std::fs::read(&path).is_ok_and(|b| b.windows(text.len()).any(|w| w == text.as_bytes()))
    })
}

/// The owner's case: the phone is in a pocket, its app closed. The laptop
/// signs in to the same account, one tap on the server's page, done.
#[test]
fn the_server_lets_in_a_device_of_the_same_account_after_a_tap() {
    let tmp = tempfile::tempdir().unwrap();
    let net = mdns();
    let home = Home::start(&tmp.path().join("server"), &net);
    home.set_up();
    let phone = device(tmp.path(), "Phone", DeviceClass::Mobile, &net);
    home.connect(&phone);
    phone.service.set_account(Some(ACCOUNT)).unwrap();
    std::thread::sleep(Duration::from_secs(1));
    drop(phone);

    let laptop = device(tmp.path(), "Laptop", DeviceClass::Desktop, &net);
    laptop.look(ACCOUNT);
    let (question, family) = home.question(&laptop);
    assert_eq!(family.server_id.as_deref(), Some(home.id.as_str()));
    assert_eq!(
        (question.name.as_str(), question.kind.as_str()),
        ("Laptop", "desktop")
    );
    assert!(!laptop.service.is_paired(), "nothing before the tap");

    let allow = format!("/api/v1/pair/requests/{}/allow", question.id);
    assert_eq!(home.post(&allow), 401, "only an administrator lets in");
    assert!(home.joins.allow(&question.id));
    let mut by = None;
    wait("let in", || match laptop.step() {
        OwnSearch::Joined(d) => {
            by = Some(d.device_id);
            true
        }
        _ => false,
    });
    assert_eq!(by.as_deref(), Some(home.id.as_str()));
    assert!(home.pairing.is_active(laptop.service.device_id()));
    wait("sync runs with the server", || {
        laptop
            .service
            .devices()
            .iter()
            .any(|d| d.device_id == home.id && d.online)
    });
    wait("the question is gone", || {
        home.joins.list().requests.is_empty()
    });
    assert!(!home.joins.allow(&question.id), "a tap counts once");

    // The key of the marks is only in the encrypted secrets.
    let key = AccountKey::new(ACCOUNT).unwrap().to_hex();
    home.stop();
    assert!(!written(&tmp.path().join("server"), &key));
}

#[test]
fn another_account_is_not_answered() {
    let tmp = tempfile::tempdir().unwrap();
    let net = mdns();
    let home = Home::start(&tmp.path().join("server"), &net);
    let phone = device(tmp.path(), "Phone", DeviceClass::Mobile, &net);
    phone.service.set_account(Some(ACCOUNT)).unwrap();
    home.connect(&phone);
    std::thread::sleep(Duration::from_secs(1));
    drop(phone);
    let guest = device(tmp.path(), "Guest", DeviceClass::Desktop, &net);
    guest.look(OTHER);
    nobody_answers(&home, &guest);
    home.stop();
}

/// Signed out, or removed from the family: the server knows the account no
/// more, also after a restart.
#[test]
fn a_device_that_left_takes_its_account_with_it() {
    let tmp = tempfile::tempdir().unwrap();
    let net = mdns();
    let home = Home::start(&tmp.path().join("server"), &net);
    let phone = device(tmp.path(), "Phone", DeviceClass::Mobile, &net);
    home.connect(&phone);
    phone.service.set_account(Some(ACCOUNT)).unwrap();
    std::thread::sleep(Duration::from_secs(1));
    phone.service.set_account(None).unwrap();
    std::thread::sleep(Duration::from_secs(1));
    let laptop = device(tmp.path(), "Laptop", DeviceClass::Desktop, &net);
    laptop.look(ACCOUNT);
    nobody_answers(&home, &laptop);

    phone.service.set_account(Some(ACCOUNT)).unwrap();
    home.question(&laptop);
    laptop.service.find_own_stop();
    let id = phone.service.device_id().to_owned();
    drop(phone);
    home.pairing.revoke(&id).unwrap();
    home.stop();

    // A goodbye on mDNS counts after a second.
    std::thread::sleep(Duration::from_secs(2));
    let home = Home::start(&tmp.path().join("server"), &net);
    laptop.look(ACCOUNT);
    nobody_answers(&home, &laptop);
    home.stop();
}

/// «No» on the server's page: the device is told, the family remembers it,
/// and nobody is asked about it again.
#[test]
fn a_refusal_on_the_server_is_the_familys() {
    let tmp = tempfile::tempdir().unwrap();
    let net = mdns();
    let home = Home::start(&tmp.path().join("server"), &net);
    let phone = device(tmp.path(), "Phone", DeviceClass::Mobile, &net);
    home.connect(&phone);
    phone.service.set_account(Some(ACCOUNT)).unwrap();
    let laptop = device(tmp.path(), "Laptop", DeviceClass::Desktop, &net);
    laptop.look(ACCOUNT);
    let (question, _) = home.question(&laptop);

    // Before the first administrator the machine itself may.
    let decline = format!("/api/v1/pair/requests/{}/decline", question.id);
    assert_eq!(home.post(&decline), 204);
    assert_eq!(home.post(&decline), 404);
    wait("told so", || matches!(laptop.step(), OwnSearch::Refused(_)));
    wait("the phone remembers it", || {
        let refused = phone.library.refused.lock().unwrap();
        refused
            .iter()
            .any(|d| d.key == question.id && d.name == "Laptop")
    });

    laptop.service.find_own_again().unwrap();
    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(4) {
        let step = laptop.step();
        assert!(!matches!(step, OwnSearch::Joined(_)), "{step:?}");
        assert!(home.joins.list().requests.is_empty());
    }
    home.stop();
}

/// The code of the invitation follows from the request, so anybody in the
/// network has it: only the key that asked gets in.
#[test]
fn a_stranger_with_the_same_request_is_turned_away() {
    let tmp = tempfile::tempdir().unwrap();
    let net = mdns();
    let home = Home::start(&tmp.path().join("server"), &net);
    home.set_up();
    let phone = device(tmp.path(), "Phone", DeviceClass::Mobile, &net);
    home.connect(&phone);
    phone.service.set_account(Some(ACCOUNT)).unwrap();
    let laptop = device(tmp.path(), "Laptop", DeviceClass::Desktop, &net);
    laptop.look(ACCOUNT);
    let (question, _) = home.question(&laptop);
    let txt = laptop.service.join_ask_txt().unwrap();
    let ask = JoinAsk::from_txt(|k| txt.iter().find(|(n, _)| n == k).map(|(_, v)| v)).unwrap();
    assert!(home.joins.allow(&question.id));

    for id in [
        laptop.service.device_id(),
        "0b1c2d3e-0000-4000-8000-000000000001",
    ] {
        let stranger = DeviceIdentity::generate(id).unwrap();
        let me = JoinAs {
            identity: &stranger,
            name: "Laptop",
            kind: DeviceKind::Desktop,
        };
        let refused = home
            .rt
            .block_on(pair::join(home.addr, me, &ask.code().unwrap(), None));
        assert!(refused.is_err());
        assert!(!home.pairing.is_active(id));
    }
    // The laptop still gets in.
    wait("let in", || matches!(laptop.step(), OwnSearch::Joined(_)));
    home.stop();
}
