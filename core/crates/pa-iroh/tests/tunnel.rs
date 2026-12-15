// SPDX-License-Identifier: MPL-2.0
//! SRV-013: the app reaches a server by node id through a relay (direct
//! paths off, as behind CGNAT) and directly where the networks allow, all
//! through `pa-remote`'s `RemoteAccess`. Everything runs on this machine
//! with the relay built into the server; nothing goes to the internet.

use std::io::{BufRead, BufReader, Write};
use std::net::TcpStream;
use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_iroh::relay::BuiltinRelay;
use pa_iroh::{IrohTunnel, Listener, NodeKey, Options, Relays};
use pa_remote::access::{Lan, Reach, Relay, Relayed, Tunnel};
use pa_remote::{Access, Target, Transport, Trust};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt};

/// A relay on loopback and a server that answers every line with
/// `pong <line>` on each stream. Returns the relay URL and the node id.
fn start_server(runtime: &tokio::runtime::Runtime, direct: bool) -> (String, String) {
    runtime.block_on(async {
        let socket = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", socket.local_addr().unwrap());
        let relay = BuiltinRelay::from_listener(socket, &url).await.unwrap();
        let options = Options {
            relays: Relays::Url(url.clone()),
            direct,
            bind: direct.then(|| "127.0.0.1:0".parse().unwrap()),
        };
        let mut listener = Listener::bind(&NodeKey::generate(), &options)
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(20), listener.online())
            .await
            .expect("the server reaches its relay");
        let node = listener.node_id();
        tokio::spawn(async move {
            let _relay = relay;
            while let Some(stream) = listener.accept().await {
                tokio::spawn(async move {
                    let (read, mut write) = tokio::io::split(stream);
                    let mut lines = tokio::io::BufReader::new(read).lines();
                    while let Ok(Some(line)) = lines.next_line().await {
                        let reply = format!("pong {line}\n");
                        if write.write_all(reply.as_bytes()).await.is_err() {
                            break;
                        }
                        let _ = write.flush().await;
                    }
                });
            }
        });
        (url, node)
    })
}

fn ping(address: &str, text: &str) -> String {
    let host = address.trim_start_matches("https://");
    let mut tcp = TcpStream::connect(host).unwrap();
    tcp.set_read_timeout(Some(Duration::from_secs(20))).unwrap();
    writeln!(tcp, "{text}").unwrap();
    let mut line = String::new();
    BufReader::new(tcp).read_line(&mut line).unwrap();
    line.trim_end().to_owned()
}

fn never_reached() -> Reach {
    Arc::new(|_: &str, _: Trust| Err("not at home".into()))
}

fn target(node: &str) -> Target {
    Target {
        fingerprint: None,
        lan: Some("192.168.1.20".into()),
        direct: None,
        node: Some(node.into()),
    }
}

#[test]
fn behind_cgnat_the_relay_carries_the_tunnel() {
    let runtime = tokio::runtime::Runtime::new().unwrap();
    let (url, node) = start_server(&runtime, false);
    let tunnel = IrohTunnel::new(Options {
        relays: Relays::Disabled,
        direct: false,
        bind: None,
    })
    .unwrap();
    let tunnel: Arc<dyn Tunnel> = Arc::new(tunnel);
    // The free transports only: this crate never asks about Kinolune+.
    let access = Access::new(vec![
        Arc::new(Lan(never_reached())),
        Arc::new(Relayed {
            tunnel: Some(tunnel),
            relay: Relay::Url(url),
        }),
    ]);
    // The LAN fails (not at home), the free relay carries it.
    let route = access.connect(&target(&node)).unwrap();
    assert_eq!(route.transport, Transport::Relay);
    assert!(route.relayed());
    assert_eq!(
        route.max_bitrate_kbps(),
        Some(pa_remote::access::RELAY_MAX_BITRATE_KBPS)
    );
    // Several connections over the same tunnel, one stream each.
    assert_eq!(ping(&route.address, "one"), "pong one");
    assert_eq!(ping(&route.address, "two"), "pong two");
    let copy = route.clone();
    drop(route);
    assert_eq!(ping(&copy.address, "three"), "pong three");
    // Direct paths are off on the app's side: still relayed.
    assert!(copy.relayed());
}

#[test]
fn a_direct_path_is_taken_where_possible() {
    let runtime = tokio::runtime::Runtime::new().unwrap();
    let (url, node) = start_server(&runtime, true);
    let tunnel = IrohTunnel::new(Options {
        relays: Relays::Disabled,
        direct: true,
        bind: Some("127.0.0.1:0".parse().unwrap()),
    })
    .unwrap();
    // Only the relay is known at first; the endpoints find the direct
    // path through it (hole punching on loopback always works).
    let route = tunnel.open(&node, &Relay::Url(url)).unwrap();
    assert_eq!(ping(&route.address, "hello"), "pong hello");
    let probe = route
        .via_relay
        .clone()
        .expect("the iroh tunnel reports its path");
    let deadline = Instant::now() + Duration::from_secs(30);
    while probe() {
        assert!(Instant::now() < deadline, "no direct path within 30 s");
        assert_eq!(ping(&route.address, "again"), "pong again");
        std::thread::sleep(Duration::from_millis(200));
    }
    assert_eq!(ping(&route.address, "direct"), "pong direct");
}

#[test]
fn a_wrong_node_id_is_refused_quickly() {
    let tunnel = IrohTunnel::new(Options::default()).unwrap();
    let error = tunnel
        .open("not-a-node-id", &Relay::None)
        .err()
        .expect("invalid node id");
    assert!(error.contains("node id"), "{error}");
}

#[test]
fn without_a_relay_a_node_id_alone_is_refused_quickly() {
    let tunnel = IrohTunnel::new(Options::default()).unwrap();
    let node = NodeKey::generate().node_id();
    let started = Instant::now();
    let error = tunnel
        .open(&node, &Relay::None)
        .err()
        .expect("no relay, no address lookup");
    assert!(error.contains("no relay"), "{error}");
    assert!(started.elapsed() < Duration::from_secs(2));
}

/// ADR-NNNN: no code path reaches n0's relays or DNS unless the user puts
/// such a URL in as their own relay. iroh's `Minimal` preset has neither;
/// this keeps anyone from adding them back.
#[test]
fn nothing_reaches_third_party_relays_or_dns() {
    assert_eq!(Options::default().relays, Relays::Disabled);
    let src = concat!(env!("CARGO_MANIFEST_DIR"), "/src");
    for entry in std::fs::read_dir(src).unwrap() {
        let path = entry.unwrap().path();
        let text = std::fs::read_to_string(&path).unwrap();
        let code: String = text
            .lines()
            .filter(|l| !l.trim_start().starts_with("//"))
            .collect::<Vec<_>>()
            .join("\n");
        for banned in [
            "presets::N0",
            "RelayMode::Default",
            "RelayMode::Staging",
            "default_relay_mode",
            "n0_dns",
            "PkarrPublisher",
            "PkarrResolver",
            "DnsAddressLookup",
            ".address_lookup(",
        ] {
            assert!(!code.contains(banned), "{}: {banned}", path.display());
        }
    }
}

#[test]
fn a_fixed_node_reaches_several_servers_through_one_relay() {
    // SUB-011: the app is always the same node (our relay admits it by
    // id), and its tunnels through one relay share one endpoint.
    let runtime = tokio::runtime::Runtime::new().unwrap();
    let (url, node) = start_server(&runtime, false);
    let key = NodeKey::derive(b"device key of the account", "kinolune relay endpoint v1");
    let expected = key.node_id();
    let tunnel = IrohTunnel::with_key(
        Options {
            relays: Relays::Disabled,
            direct: false,
            bind: None,
        },
        key,
    )
    .unwrap();
    assert_eq!(tunnel.node_id().as_deref(), Some(expected.as_str()));
    let relay = Relay::Url(url);
    let first = tunnel.open(&node, &relay).unwrap();
    let second = tunnel.open(&node, &relay).unwrap();
    assert_eq!(ping(&first.address, "a"), "pong a");
    assert_eq!(ping(&second.address, "b"), "pong b");
    drop(first);
    // The shared endpoint outlives one tunnel.
    assert_eq!(ping(&second.address, "c"), "pong c");
    let third = tunnel.open(&node, &relay).unwrap();
    assert_eq!(ping(&third.address, "d"), "pong d");
}
