// SPDX-License-Identifier: MPL-2.0
//! SUB-006: the client picks its transport through `RemoteAccess`; free
//! transports never ask `Entitlements` and always come before our relay.

use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use pa_remote::access::{
    Direct, Lan, Opened, OurRelay, Reach, Relay, Relayed, Tunnel, health_reach,
};
use pa_remote::{Access, AccessError, Client, RemoteAccess, Target, Transport, Trust};
use pa_runtime::{Entitlements, Feature, LocalFree};

/// Reaches only the addresses in the list; records every attempt.
fn reach(ok: &[&str], log: &Arc<Mutex<Vec<String>>>) -> Reach {
    let ok: Vec<String> = ok.iter().map(|s| (*s).to_owned()).collect();
    let log = Arc::clone(log);
    Arc::new(move |address: &str, _trust: Trust| {
        log.lock().unwrap().push(address.to_owned());
        if ok.iter().any(|o| o == address) {
            Ok(())
        } else {
            Err("connection refused".into())
        }
    })
}

/// Opens a tunnel unless told to fail; records the relays used and counts
/// guards that are still alive.
struct FakeTunnel {
    fail: bool,
    relays: Mutex<Vec<Relay>>,
    alive: Arc<AtomicUsize>,
}

struct Guard(Arc<AtomicUsize>);

impl Drop for Guard {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}

impl FakeTunnel {
    fn new(fail: bool) -> Arc<Self> {
        Arc::new(Self {
            fail,
            relays: Mutex::new(Vec::new()),
            alive: Arc::new(AtomicUsize::new(0)),
        })
    }
}

impl Tunnel for FakeTunnel {
    fn open(&self, node: &str, relay: &Relay) -> Result<Opened, String> {
        assert_eq!(node, "node-abc");
        self.relays.lock().unwrap().push(relay.clone());
        if self.fail {
            return Err("relay unreachable".into());
        }
        self.alive.fetch_add(1, Ordering::SeqCst);
        Ok(Opened {
            address: "127.0.0.1:41000".into(),
            guard: Arc::new(Guard(Arc::clone(&self.alive))),
            via_relay: None,
        })
    }
}

/// Allows exactly our relay, and counts how often it was asked.
#[derive(Default)]
struct Subscriber(AtomicUsize);

impl Entitlements for Subscriber {
    fn allows(&self, feature: Feature) -> bool {
        self.0.fetch_add(1, Ordering::SeqCst);
        feature == Feature::RemoteRelay
    }
}

/// Counts questions and allows nothing.
#[derive(Default)]
struct Counting(AtomicUsize);

impl Entitlements for Counting {
    fn allows(&self, _feature: Feature) -> bool {
        self.0.fetch_add(1, Ordering::SeqCst);
        false
    }
}

fn target() -> Target {
    Target {
        fingerprint: None,
        lan: Some("192.168.1.20".into()),
        direct: Some("media.example.net:443".into()),
        node: Some("node-abc".into()),
    }
}

const LAN: &str = "https://192.168.1.20:8487";
const DIRECT: &str = "https://media.example.net:443";
const OUR: &str = "https://relay.kinolune.invalid";

fn access(
    ok: &[&str],
    log: &Arc<Mutex<Vec<String>>>,
    tunnel: &Arc<FakeTunnel>,
    entitlements: Arc<dyn Entitlements>,
) -> Access {
    let tunnel: Arc<dyn Tunnel> = Arc::clone(tunnel) as Arc<dyn Tunnel>;
    Access::standard(
        reach(ok, log),
        Some(tunnel),
        Relay::None,
        entitlements,
        Some(OUR.into()),
    )
}

#[test]
fn at_home_the_lan_wins() {
    let log = Arc::default();
    let tunnel = FakeTunnel::new(false);
    let access = access(&[LAN, DIRECT], &log, &tunnel, Arc::new(LocalFree));
    let route = access.connect(&target()).unwrap();
    assert_eq!(route.transport, Transport::Lan);
    assert_eq!(route.address, LAN);
    assert!(!route.relayed());
    assert_eq!(*log.lock().unwrap(), [LAN]);
    assert!(tunnel.relays.lock().unwrap().is_empty());
}

#[test]
fn outside_the_direct_address_comes_next() {
    let log = Arc::default();
    let tunnel = FakeTunnel::new(false);
    let access = access(&[DIRECT], &log, &tunnel, Arc::new(LocalFree));
    let route = access.connect(&target()).unwrap();
    assert_eq!(route.transport, Transport::Direct);
    assert_eq!(route.address, DIRECT);
    assert_eq!(*log.lock().unwrap(), [LAN, DIRECT]);
}

#[test]
fn behind_cgnat_the_free_relay_carries_it() {
    let log = Arc::default();
    let tunnel = FakeTunnel::new(false);
    let access = access(&[], &log, &tunnel, Arc::new(LocalFree));
    let route = access.connect(&target()).unwrap();
    assert_eq!(route.transport, Transport::Relay);
    assert_eq!(route.address, "https://127.0.0.1:41000");
    assert!(route.relayed());
    assert_eq!(*tunnel.relays.lock().unwrap(), [Relay::None]);
    // The route keeps the tunnel open; it closes with the last copy.
    let copy = route.clone();
    drop(route);
    assert_eq!(tunnel.alive.load(Ordering::SeqCst), 1);
    drop(copy);
    assert_eq!(tunnel.alive.load(Ordering::SeqCst), 0);
}

#[test]
fn the_users_own_relay_is_free() {
    let log = Arc::new(Mutex::new(Vec::new()));
    let tunnel = FakeTunnel::new(false);
    let own = Relay::Url("https://relay.home.example".into());
    let asked = Arc::new(Counting::default());
    let access = Access::standard(
        reach(&[], &log),
        Some(Arc::clone(&tunnel) as Arc<dyn Tunnel>),
        own.clone(),
        Arc::clone(&asked) as Arc<dyn Entitlements>,
        None,
    );
    let route = access.connect(&target()).unwrap();
    assert_eq!(route.transport, Transport::Relay);
    assert_eq!(*tunnel.relays.lock().unwrap(), [own]);
    assert_eq!(asked.0.load(Ordering::SeqCst), 0);
}

#[test]
fn without_kinolune_plus_our_relay_is_never_used() {
    let log = Arc::default();
    let tunnel = FakeTunnel::new(true);
    let access = access(&[], &log, &tunnel, Arc::new(LocalFree));
    assert_eq!(
        access.usable(&target()),
        [Transport::Lan, Transport::Direct, Transport::Relay]
    );
    let Err(AccessError::Unreachable(tries)) = access.connect(&target()) else {
        panic!("expected unreachable");
    };
    let tried: Vec<_> = tries.iter().map(|(t, _)| *t).collect();
    assert_eq!(tried, [Transport::Lan, Transport::Direct, Transport::Relay]);
    assert_eq!(*tunnel.relays.lock().unwrap(), [Relay::None]);
}

#[test]
fn with_kinolune_plus_our_relay_is_the_last_resort() {
    // Free paths work: our relay is not even asked about.
    let log = Arc::default();
    let tunnel = FakeTunnel::new(false);
    let sub = Arc::new(Subscriber::default());
    let access = access(
        &[DIRECT],
        &log,
        &tunnel,
        Arc::clone(&sub) as Arc<dyn Entitlements>,
    );
    assert_eq!(
        access.connect(&target()).unwrap().transport,
        Transport::Direct
    );
    assert!(tunnel.relays.lock().unwrap().is_empty());

    // Everything free fails: our relay carries it.
    let log = Arc::default();
    let free_fails = FakeTunnel::new(false);
    let ours: Arc<dyn RemoteAccess> = Arc::new(OurRelay {
        entitlements: sub,
        tunnel: Some(Arc::clone(&free_fails) as Arc<dyn Tunnel>),
        url: Some(OUR.into()),
    });
    let access = Access::new(vec![
        // Given first, still tried last.
        ours,
        Arc::new(Lan(reach(&[], &log))),
        Arc::new(Direct(reach(&[], &log))),
        Arc::new(Relayed {
            tunnel: None,
            relay: Relay::None,
        }),
    ]);
    assert_eq!(
        access.usable(&target()),
        [Transport::Lan, Transport::Direct, Transport::OurRelay]
    );
    let route = access.connect(&target()).unwrap();
    assert_eq!(route.transport, Transport::OurRelay);
    assert!(route.relayed());
    assert_eq!(*free_fails.relays.lock().unwrap(), [Relay::Url(OUR.into())]);
}

#[test]
fn free_transports_never_ask_entitlements() {
    // They hold no Entitlements at all; only OurRelay does.
    let log = Arc::new(Mutex::new(Vec::new()));
    let reach = reach(&[DIRECT], &log);
    let tunnel = FakeTunnel::new(false);
    let free: [Arc<dyn RemoteAccess>; 3] = [
        Arc::new(Lan(Arc::clone(&reach))),
        Arc::new(Direct(reach)),
        Arc::new(Relayed {
            tunnel: Some(tunnel as Arc<dyn Tunnel>),
            relay: Relay::None,
        }),
    ];
    for t in &free {
        assert!(t.transport().is_free());
        let _ = t.usable(&target());
        let _ = t.connect(&target());
    }
    assert!(!Transport::OurRelay.is_free());
}

/// Answers at home after `delay`, or fails then.
fn slow_home(delay: Duration, ok: bool) -> Arc<dyn RemoteAccess> {
    Arc::new(Lan(Arc::new(move |_: &str, _: Trust| {
        thread::sleep(delay);
        if ok { Ok(()) } else { Err("timed out".into()) }
    })))
}

fn with_relay(home: Arc<dyn RemoteAccess>, tunnel: &Arc<FakeTunnel>) -> Access {
    Access::new(vec![
        home,
        Arc::new(OurRelay {
            entitlements: Arc::new(Subscriber::default()),
            tunnel: Some(Arc::clone(tunnel) as Arc<dyn Tunnel>),
            url: Some("https://relay.example".into()),
        }),
    ])
}

/// BUG-716: on mobile data the address of the house just keeps silent.
#[test]
fn a_silent_home_does_not_hold_the_way_from_outside() {
    let tunnel = FakeTunnel::new(false);
    let access = with_relay(slow_home(Duration::from_secs(4), false), &tunnel);
    let began = Instant::now();
    let route = access.connect(&target()).unwrap();
    assert_eq!(route.transport, Transport::OurRelay);
    assert!(
        began.elapsed() < Duration::from_secs(3),
        "{:?}",
        began.elapsed()
    );
}

#[test]
fn a_home_that_answers_a_bit_late_still_wins() {
    let tunnel = FakeTunnel::new(false);
    let access = with_relay(slow_home(Duration::from_millis(1000), true), &tunnel);
    let route = access.connect(&target()).unwrap();
    assert_eq!(route.transport, Transport::Lan);
    // The tunnel that is not needed is closed.
    assert_eq!(tunnel.alive.load(Ordering::SeqCst), 0);
}

#[test]
fn every_failure_is_told_in_order() {
    let tunnel = FakeTunnel::new(true);
    let access = with_relay(slow_home(Duration::from_millis(900), false), &tunnel);
    let Err(AccessError::Unreachable(tries)) = access.connect(&target()) else {
        panic!("nothing answers");
    };
    let order: Vec<_> = tries.iter().map(|(t, _)| *t).collect();
    assert_eq!(order, [Transport::Lan, Transport::OurRelay]);
}

#[test]
fn nothing_set_up_means_no_transport() {
    let log = Arc::default();
    let tunnel = FakeTunnel::new(false);
    let access = access(&[LAN], &log, &tunnel, Arc::new(LocalFree));
    let empty = Target {
        fingerprint: None,
        lan: None,
        direct: None,
        node: None,
    };
    assert!(access.usable(&empty).is_empty());
    assert_eq!(
        access.connect(&empty).unwrap_err(),
        AccessError::NoTransport
    );
}

/// A plain-HTTP Kinolune `/health` on loopback, answering `n` requests.
fn health_server(n: usize) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming().take(n) {
            let mut stream = stream.unwrap();
            let mut buf = [0u8; 4096];
            let _ = stream.read(&mut buf);
            let body = format!(
                r#"{{"service":"{}","version":"0.1.0","api":{{"major":{},"minor":0}}}}"#,
                pa_remote::SERVICE,
                pa_remote::API_MAJOR
            );
            let _ = write!(
                stream,
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
        }
    });
    format!("http://127.0.0.1:{port}")
}

#[test]
fn the_route_builds_the_usual_client() {
    let address = health_server(2);
    let closed = {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        format!("http://127.0.0.1:{}", l.local_addr().unwrap().port())
    };
    let access = Access::standard(
        health_reach(Duration::from_secs(5)),
        None,
        Relay::None,
        Arc::new(LocalFree),
        None,
    );
    let target = Target {
        fingerprint: None,
        lan: Some(closed),
        direct: Some(address.clone()),
        node: None,
    };
    let route = access.connect(&target).unwrap();
    assert_eq!(route.transport, Transport::Direct);
    assert_eq!(route.address, address);
    let client = Client::new(&route.config().unwrap()).unwrap();
    assert_eq!(client.health().unwrap().service, pa_remote::SERVICE);
}

/// A tunnel whose path the test switches between relay and direct.
struct PathTunnel(Arc<std::sync::atomic::AtomicBool>);

impl Tunnel for PathTunnel {
    fn open(&self, _node: &str, _relay: &Relay) -> Result<Opened, String> {
        let relayed = Arc::clone(&self.0);
        Ok(Opened {
            address: "127.0.0.1:41001".into(),
            guard: Arc::new(()),
            via_relay: Some(Arc::new(move || relayed.load(Ordering::SeqCst))),
        })
    }
}

#[test]
fn the_bitrate_cap_follows_the_tunnels_path() {
    let relayed = Arc::new(std::sync::atomic::AtomicBool::new(true));
    let tunnel: Arc<dyn Tunnel> = Arc::new(PathTunnel(Arc::clone(&relayed)));
    let access = Access::new(vec![Arc::new(Relayed {
        tunnel: Some(tunnel),
        relay: Relay::None,
    })]);
    let route = access.connect(&target()).unwrap();
    assert!(route.relayed());
    assert_eq!(
        route.max_bitrate_kbps(),
        Some(pa_remote::access::RELAY_MAX_BITRATE_KBPS)
    );
    // Hole punching found a direct path: no cap any more.
    relayed.store(false, Ordering::SeqCst);
    assert!(!route.relayed());
    assert_eq!(route.max_bitrate_kbps(), None);
    // LAN and direct routes are never capped.
    let log = Arc::default();
    let lan = Access::new(vec![Arc::new(Lan(reach(&[LAN], &log)))]);
    assert_eq!(lan.connect(&target()).unwrap().max_bitrate_kbps(), None);
}
