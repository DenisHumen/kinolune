// SPDX-License-Identifier: MPL-2.0
//! BUG-887: the router gave the own server another address. The source finds
//! it by the certificate it has pinned, and never takes another server.
//!
//! The "stand" answers `/health` over TLS on 127.0.0.2, .3 and .4 (Linux
//! routes all of 127/8 to loopback); a fake resolver plays mDNS.
#![cfg(target_os = "linux")]

use std::io::{BufRead, BufReader, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use pa_remote::Fingerprint;
use pa_secrets::{MemoryStore, SecretString};
use pa_sources::remote::{RelayChoice, RemoteSettings};
use pa_sources::{KinoluneAccount, LanResolver, Source, SourceKind, SourceManager};

/// A certificate of its own, as every server has.
#[derive(Clone)]
struct Cert {
    pin: Fingerprint,
    tls: Arc<rustls::ServerConfig>,
}

/// BUG-116: the ring provider on purpose, as everywhere.
#[allow(deprecated)]
fn ring() -> rustls::crypto::CryptoProvider {
    rustls::crypto::ring::default_provider()
}

fn cert() -> Cert {
    let c = rcgen::generate_simple_self_signed(vec!["localhost".to_owned()]).unwrap();
    let der = c.cert.der().to_vec();
    let key = rustls::pki_types::PrivateKeyDer::Pkcs8(c.signing_key.serialize_der().into());
    let pin = Fingerprint::of_der(&der);
    let tls = rustls::ServerConfig::builder_with_provider(Arc::new(ring()))
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![der.into()], key)
        .unwrap();
    Cert {
        pin,
        tls: Arc::new(tls),
    }
}

struct Stand {
    addr: SocketAddr,
    stop: Arc<AtomicBool>,
}

impl Stand {
    fn start(ip: &str, port: u16, cert: &Cert) -> Self {
        let listener = TcpListener::bind((ip, port)).expect("bind the stand");
        let addr = listener.local_addr().unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let (flag, tls) = (Arc::clone(&stop), Arc::clone(&cert.tls));
        std::thread::spawn(move || {
            for conn in listener.incoming() {
                if flag.load(Ordering::SeqCst) {
                    break;
                }
                let (Ok(conn), tls) = (conn, Arc::clone(&tls)) else {
                    continue;
                };
                std::thread::spawn(move || serve(conn, tls));
            }
        });
        Self { addr, stop }
    }

    fn url(&self) -> String {
        format!("https://{}", self.addr)
    }
}

impl Drop for Stand {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        let _ = TcpStream::connect_timeout(&self.addr, Duration::from_millis(200));
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn serve(conn: TcpStream, tls: Arc<rustls::ServerConfig>) {
    let _ = conn.set_read_timeout(Some(Duration::from_secs(5)));
    let mut s = rustls::StreamOwned::new(rustls::ServerConnection::new(tls).unwrap(), conn);
    let mut head = BufReader::new(&mut s);
    loop {
        let mut line = String::new();
        match head.read_line(&mut line) {
            Ok(n) if n > 0 && !line.trim_end().is_empty() => {}
            Ok(n) if n > 0 => break,
            _ => return,
        }
    }
    let body = r#"{"service":"alpha-media","version":"1.0.0","api":{"major":1,"minor":0,"version":"1.0"}}"#;
    let _ = write!(
        s,
        "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: application/json\r\n\
         Content-Length: {}\r\n\r\n{body}",
        body.len()
    );
    s.conn.send_close_notify();
    let _ = s.flush();
}

/// What the servers of the network announce, true or not.
#[derive(Default)]
struct FakeLan {
    announced: Mutex<Vec<String>>,
    asked: AtomicUsize,
}

impl LanResolver for FakeLan {
    fn host(&self, _: &str) -> Option<std::net::IpAddr> {
        None
    }
    fn media_server(&self, _: SourceKind, _: &str) -> Option<String> {
        None
    }
    fn dlna(&self, _: &str) -> Option<String> {
        None
    }
    fn name_of(&self, _: &Source, _: std::net::IpAddr) -> Option<String> {
        None
    }
    fn kinolune(&self, _: Fingerprint) -> Vec<String> {
        self.asked.fetch_add(1, Ordering::SeqCst);
        self.announced.lock().unwrap().clone()
    }
}

/// The last route of a source is known per process by its id, and every test
/// has a source 1: one test at a time.
fn alone() -> MutexGuard<'static, ()> {
    static ONE: Mutex<()> = Mutex::new(());
    ONE.lock().unwrap_or_else(PoisonError::into_inner)
}

fn manager() -> (SourceManager, Arc<FakeLan>) {
    let lan = Arc::new(FakeLan::default());
    let m = SourceManager::new(
        pa_library::open_in_memory().unwrap(),
        Arc::new(MemoryStore::new()),
    );
    m.set_lan_resolver(Arc::clone(&lan) as Arc<dyn LanResolver>);
    (m, lan)
}

fn add(m: &SourceManager, address: &str, pin: Fingerprint) -> i64 {
    m.create_kinolune(
        KinoluneAccount {
            address: address.to_owned(),
            fingerprint: Some(pin.to_string()),
            user: "kira".into(),
            refresh_token: SecretString::new("refresh"),
        },
        None,
    )
    .unwrap()
    .id
}

/// Where nobody answers.
fn empty_address() -> String {
    let stand = TcpListener::bind("127.0.0.2:0").unwrap();
    format!("https://{}", stand.local_addr().unwrap())
}

#[test]
fn a_server_with_another_address_is_found_by_its_certificate() {
    let _one = alone();
    let (m, lan) = manager();
    let (mine, other) = (cert(), cert());
    let old = empty_address();
    let id = add(&m, &old, mine.pin);
    // Somebody else says the same: believed is only the certificate.
    let liar = Stand::start("127.0.0.4", 0, &other);
    let server = Stand::start("127.0.0.3", 0, &mine);
    *lan.announced.lock().unwrap() = vec![liar.url(), server.url()];

    m.connect(id).unwrap();
    assert_eq!(m.get(id).unwrap().uri, server.url());
    let fs = m.kinolune(id).unwrap();
    assert_eq!(fs.client().health().unwrap().version, "1.0.0");
    // It answers now: no more searches.
    m.connect(id).unwrap();
    assert_eq!(lan.asked.load(Ordering::SeqCst), 1);
}

#[test]
fn another_server_is_never_taken() {
    let _one = alone();
    let (m, lan) = manager();
    let (mine, other) = (cert(), cert());
    let old = empty_address();
    let id = add(&m, &old, mine.pin);
    let liar = Stand::start("127.0.0.4", 0, &other);
    *lan.announced.lock().unwrap() = vec![
        liar.url(),
        liar.url().replace("https://", "http://"),
        old.clone(),
    ];
    let _ = m.connect(id);
    assert_eq!(lan.asked.load(Ordering::SeqCst), 1);
    assert_eq!(m.get(id).unwrap().uri, old);
}

#[test]
fn another_server_at_the_old_address_is_noticed() {
    let _one = alone();
    let (m, lan) = manager();
    let (mine, other) = (cert(), cert());
    let stranger = Stand::start("127.0.0.2", 0, &other);
    let id = add(&m, &stranger.url(), mine.pin);
    let server = Stand::start("127.0.0.3", 0, &mine);
    *lan.announced.lock().unwrap() = vec![server.url()];
    m.connect(id).unwrap();
    assert_eq!(m.get(id).unwrap().uri, server.url());
}

#[test]
fn a_server_that_answers_and_one_on_the_internet_are_left_alone() {
    let _one = alone();
    let (m, lan) = manager();
    let mine = cert();
    let server = Stand::start("127.0.0.3", 0, &mine);
    let here = add(&m, &server.url(), mine.pin);
    m.connect(here).unwrap();
    // `.invalid` never resolves (RFC 2606).
    let away = add(&m, "https://films.invalid:8487", cert().pin);
    let _ = m.connect(away);
    assert_eq!(lan.asked.load(Ordering::SeqCst), 0);
    assert_eq!(m.get(away).unwrap().uri, "https://films.invalid:8487");
}

/// With remote access on the films came the long way round, at home too.
#[test]
fn a_server_reached_from_outside_is_looked_for_at_home() {
    let _one = alone();
    let (m, lan) = manager();
    let mine = cert();
    let id = add(&m, &empty_address(), mine.pin);
    let outside = Stand::start("127.0.0.4", 0, &mine);
    let home = Stand::start("127.0.0.3", 0, &mine);
    *lan.announced.lock().unwrap() = vec![home.url()];
    m.set_kinolune_remote(
        id,
        RemoteSettings {
            auto: false,
            enabled: true,
            relay: RelayChoice::None,
            relay_url: None,
            direct: Some(outside.url()),
        },
    )
    .unwrap();
    m.connect(id).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    while m.get(id).unwrap().uri != home.url() {
        assert!(Instant::now() < deadline, "not found at home");
        std::thread::sleep(Duration::from_millis(20));
    }
    assert!(m.get(id).unwrap().options.remote.unwrap().enabled);
}
