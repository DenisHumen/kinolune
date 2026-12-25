// SPDX-License-Identifier: MPL-2.0
//! BUG-349: a relay that is used up for the month. A real relay on this
//! machine refuses nodes with the codes of ours; nothing goes to the
//! internet.

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::net::TcpStream;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use iroh_relay::server::{Access, AccessControl, ClientRequest, RelayConfig, RelayUrls};
use iroh_relay::server::{Server, ServerConfig};
use pa_iroh::{IrohTunnel, Listener, NodeKey, Options, Refusal, Relays};
use pa_remote::access::{Relay, Tunnel};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt};
use tokio::runtime::Runtime;

/// Who is refused and why, and how often each node knocked.
#[derive(Debug, Default)]
struct Door {
    refused: Mutex<HashMap<String, &'static str>>,
    knocks: Mutex<HashMap<String, usize>>,
}

impl Door {
    fn refuse(&self, node: &str, why: &'static str) {
        self.refused.lock().unwrap().insert(node.into(), why);
    }

    fn admit(&self, node: &str) {
        self.refused.lock().unwrap().remove(node);
    }

    fn knocks(&self, node: &str) -> usize {
        self.knocks.lock().unwrap().get(node).copied().unwrap_or(0)
    }
}

#[derive(Debug)]
struct Guard(Arc<Door>);

impl AccessControl for Guard {
    async fn on_connect(&self, request: &ClientRequest) -> Access {
        let node = request.endpoint_id().to_string();
        *self
            .0
            .knocks
            .lock()
            .unwrap()
            .entry(node.clone())
            .or_default() += 1;
        match self.0.refused.lock().unwrap().get(&node) {
            Some(why) => Access::Deny {
                reason: Some((*why).to_owned()),
            },
            None => Access::Allow,
        }
    }
}

fn relay(runtime: &Runtime) -> (String, Arc<Door>, Server) {
    let door = Arc::<Door>::default();
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let server = runtime.block_on(async {
        let mut relay = RelayConfig::from_http_listener(listener).unwrap();
        relay.relay_urls = Some(RelayUrls::new([url.parse().unwrap()]).unwrap());
        relay.access = Arc::new(Guard(Arc::clone(&door)));
        let mut config = ServerConfig::default();
        config.relay = Some(relay);
        Server::spawn(config).await.unwrap()
    });
    (url, door, server)
}

fn options(relays: Relays, direct: bool) -> Options {
    Options {
        relays,
        direct,
        bind: direct.then(|| "127.0.0.1:0".parse().unwrap()),
    }
}

/// A home server that answers every line with `pong <line>`.
fn home(runtime: &Runtime, url: &str, direct: bool) -> String {
    runtime.block_on(async {
        let options = options(Relays::Url(url.into()), direct);
        let mut listener = Listener::bind(&NodeKey::generate(), &options)
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(20), listener.online())
            .await
            .expect("the server reaches the relay");
        let node = listener.node_id();
        tokio::spawn(async move {
            while let Some(stream) = listener.accept().await {
                tokio::spawn(async move {
                    let (read, mut write) = tokio::io::split(stream);
                    let mut lines = tokio::io::BufReader::new(read).lines();
                    while let Ok(Some(line)) = lines.next_line().await {
                        let _ = write.write_all(format!("pong {line}\n").as_bytes()).await;
                        let _ = write.flush().await;
                    }
                });
            }
        });
        node
    })
}

fn app(direct: bool) -> (IrohTunnel, String) {
    let key = NodeKey::generate();
    let node = key.node_id();
    let tunnel = IrohTunnel::with_key(options(Relays::Disabled, direct), key).unwrap();
    (tunnel, node)
}

fn ping(address: &str, text: &str) -> String {
    let mut tcp = TcpStream::connect(address).unwrap();
    tcp.set_read_timeout(Some(Duration::from_secs(20))).unwrap();
    writeln!(tcp, "{text}").unwrap();
    let mut line = String::new();
    BufReader::new(tcp).read_line(&mut line).unwrap();
    line.trim_end().to_owned()
}

#[test]
fn a_used_up_relay_says_so_and_is_left_alone() {
    let runtime = Runtime::new().unwrap();
    let (url, door, _relay) = relay(&runtime);
    let home = home(&runtime, &url, false);
    for why in [Refusal::LimitReached, Refusal::Full] {
        let (tunnel, me) = app(false);
        door.refuse(&me, why.code());
        let relay = Relay::Url(url.clone());
        let started = Instant::now();
        assert_eq!(tunnel.open(&home, &relay).err().unwrap(), why.code());
        // Not after the 20 s of a server that does not answer.
        assert!(started.elapsed() < Duration::from_secs(10));
        // The next films do not wait for it.
        let started = Instant::now();
        for _ in 0..3 {
            assert_eq!(tunnel.open(&home, &relay).err().unwrap(), why.code());
        }
        assert!(started.elapsed() < Duration::from_secs(20));
        // A new month: the backend says so, and the relay is used again.
        door.admit(&me);
        tunnel.admit();
        let route = tunnel.open(&home, &relay).unwrap();
        assert_eq!(ping(&route.address, "again"), "pong again");
    }
}

#[test]
fn a_relay_that_does_not_know_the_node_yet_is_asked_again() {
    // A fresh grant reaches the relay seconds later: not a pause.
    let runtime = Runtime::new().unwrap();
    let (url, door, _relay) = relay(&runtime);
    let home = home(&runtime, &url, false);
    let (tunnel, me) = app(false);
    door.refuse(&me, "kinolune_plus_required");
    let granted = Arc::clone(&door);
    let node = me.clone();
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_secs(1));
        granted.admit(&node);
    });
    let route = tunnel.open(&home, &Relay::Url(url)).unwrap();
    assert_eq!(ping(&route.address, "hello"), "pong hello");
    assert!(door.knocks(&me) > 1);
}

#[test]
fn a_direct_connection_works_without_the_relay() {
    let runtime = Runtime::new().unwrap();
    let (url, door, _relay) = relay(&runtime);
    let home = home(&runtime, &url, true);
    let (tunnel, me) = app(true);
    let relay = Relay::Url(url);
    let first = tunnel.open(&home, &relay).unwrap();
    let via_relay = first.via_relay.clone().unwrap();
    let deadline = Instant::now() + Duration::from_secs(30);
    while via_relay() {
        assert!(Instant::now() < deadline, "no direct path within 30 s");
        assert_eq!(ping(&first.address, "a"), "pong a");
        std::thread::sleep(Duration::from_millis(200));
    }
    // The month ends in the middle of the film.
    door.refuse(&me, Refusal::LimitReached.code());
    tunnel.refuse(Refusal::LimitReached, Duration::from_secs(600));
    assert_eq!(ping(&first.address, "b"), "pong b");
    // The next film finds the way that is known.
    let second = tunnel.open(&home, &relay).unwrap();
    assert_eq!(ping(&second.address, "c"), "pong c");
    assert!(!(second.via_relay.unwrap())());
}

#[test]
fn a_home_server_knows_it_and_comes_back() {
    let runtime = Runtime::new().unwrap();
    let (url, door, _relay) = relay(&runtime);
    let key = NodeKey::generate();
    let me = key.node_id();
    door.refuse(&me, Refusal::LimitReached.code());
    runtime.block_on(async {
        let listener = Listener::bind(&key, &options(Relays::Url(url), true))
            .await
            .unwrap();
        let gate = listener.gate();
        let refused = async {
            while gate.refused().is_none() {
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        };
        tokio::time::timeout(Duration::from_secs(20), refused)
            .await
            .expect("the refusal is seen");
        assert_eq!(gate.refused(), Some(Refusal::LimitReached));
        // The relay is taken off the endpoint.
        let off = async {
            while listener.endpoint().addr().relay_urls().next().is_some() {
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        };
        tokio::time::timeout(Duration::from_secs(20), off)
            .await
            .expect("the relay is left alone");
        // After the pause.
        door.admit(&me);
        gate.admit();
        tokio::time::timeout(Duration::from_secs(20), listener.online())
            .await
            .expect("the server is back at the relay");
        assert_eq!(gate.refused(), None);
        listener.close().await;
    });
}

/// iroh forgets a relay taken off the endpoint a minute later and knocks a
/// few times until then; after that nobody does.
#[test]
#[ignore = "takes a minute and a half: cargo test -- --ignored"]
fn the_knocking_ends() {
    let runtime = Runtime::new().unwrap();
    let (url, door, _relay) = relay(&runtime);
    let key = NodeKey::generate();
    let me = key.node_id();
    door.refuse(&me, Refusal::Full.code());
    runtime.block_on(async {
        let listener = Listener::bind(&key, &options(Relays::Url(url), true))
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_secs(70)).await;
        let knocks = door.knocks(&me);
        assert!((1..20).contains(&knocks), "{knocks}");
        // iroh's longest pause between two tries is 16 s.
        tokio::time::sleep(Duration::from_secs(25)).await;
        assert_eq!(door.knocks(&me), knocks);
        listener.close().await;
    });
}
