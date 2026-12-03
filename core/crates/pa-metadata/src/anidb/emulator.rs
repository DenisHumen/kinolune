// SPDX-License-Identifier: MPL-2.0
//! An AniDB UDP server emulator for tests (feature `anidb-emulator`):
//! a real UDP socket on `127.0.0.1` that speaks the subset of the API our
//! client uses (`AUTH`, `FILE` by size + ed2k, `LOGOUT`) and enforces
//! AniDB's rules the way AniDB does.
//!
//! - Two packets closer than four seconds (by the injected clock) get
//!   `555 BANNED` — so a test that passes proves the client keeps the
//!   limit.
//! - `AUTH` checks the account, `protover=3` and the registered client.
//! - Sessions can be expired ([`Emulator::expire_sessions`]), the next
//!   reply can be a ban or "server busy", or be dropped.
//!
//! Every packet is logged ([`Emulator::received`]) with the clock time it
//! arrived, its command and its decoded parameters.

use std::collections::HashMap;
use std::net::{SocketAddr, UdpSocket};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Duration;

use super::ClientId;
use super::udp::PACKET_INTERVAL;
use crate::clock::Clock;

/// A packet the emulator received.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Received {
    /// Clock time of arrival.
    pub at: Duration,
    /// `AUTH`, `FILE`, `LOGOUT`…
    pub command: String,
    /// Decoded parameters in order.
    pub params: Vec<(String, String)>,
}

impl Received {
    /// Value of a parameter.
    pub fn param(&self, key: &str) -> Option<&str> {
        self.params
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.as_str())
    }
}

/// What the next reply does instead of answering.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Next {
    Ban(String),
    Busy,
    Drop,
}

#[derive(Debug, Default)]
struct World {
    received: Vec<Received>,
    sessions: Vec<String>,
    next: Vec<Next>,
    session_counter: u32,
    last_at: Option<Duration>,
    banned: bool,
}

/// The emulator. Stops when dropped.
pub struct Emulator {
    addr: SocketAddr,
    world: Arc<Mutex<World>>,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

/// Account, client and files the emulator knows.
#[derive(Debug, Clone, Default)]
pub struct EmulatorSetup {
    /// Accepted user name.
    pub username: String,
    /// Accepted password.
    pub password: String,
    /// The registered client.
    pub client: ClientId,
    /// `(size, ed2k)` → the data line of `220 FILE` (fields joined by
    /// `|`, in the order of our `fmask`/`amask`).
    pub files: HashMap<(u64, String), String>,
}

impl Emulator {
    /// Starts the emulator on a free local port; arrival times come from
    /// `clock` (the client's clock in tests).
    pub fn start(setup: EmulatorSetup, clock: Arc<dyn Clock>) -> std::io::Result<Self> {
        let socket = UdpSocket::bind("127.0.0.1:0")?;
        socket.set_read_timeout(Some(Duration::from_millis(20)))?;
        let addr = socket.local_addr()?;
        let world = Arc::new(Mutex::new(World::default()));
        let stop = Arc::new(AtomicBool::new(false));
        let thread = {
            let (world, stop) = (Arc::clone(&world), Arc::clone(&stop));
            std::thread::spawn(move || serve(&socket, &setup, &world, &stop, clock.as_ref()))
        };
        Ok(Self {
            addr,
            world,
            stop,
            thread: Some(thread),
        })
    }

    /// `127.0.0.1:port` to connect the client to.
    pub fn addr(&self) -> SocketAddr {
        self.addr
    }

    fn world(&self) -> std::sync::MutexGuard<'_, World> {
        self.world.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Packets received so far.
    pub fn received(&self) -> Vec<Received> {
        self.world().received.clone()
    }

    /// Every open session becomes invalid (`506`), like after 35 idle
    /// minutes at AniDB.
    pub fn expire_sessions(&self) {
        self.world().sessions.clear();
    }

    /// The next packet gets `555 BANNED` with `reason`.
    pub fn ban_next(&self, reason: &str) {
        self.world().next.push(Next::Ban(reason.to_owned()));
    }

    /// The next packet gets `602 SERVER BUSY`.
    pub fn busy_next(&self) {
        self.world().next.push(Next::Busy);
    }

    /// The next packet gets no reply.
    pub fn drop_next(&self) {
        self.world().next.push(Next::Drop);
    }

    /// `true` once the emulator banned the client for flooding.
    pub fn flood_banned(&self) -> bool {
        self.world().banned
    }
}

impl Drop for Emulator {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

fn decode_params(text: &str) -> Vec<(String, String)> {
    text.replace("&amp;", "\u{0}")
        .split('&')
        .filter(|p| !p.is_empty())
        .map(|p| {
            let (k, v) = p.split_once('=').unwrap_or((p, ""));
            (
                k.to_owned(),
                v.replace('\u{0}', "&").replace("<br />", "\n"),
            )
        })
        .collect()
}

fn serve(
    socket: &UdpSocket,
    setup: &EmulatorSetup,
    world: &Mutex<World>,
    stop: &AtomicBool,
    clock: &dyn Clock,
) {
    let mut buf = [0u8; 2048];
    while !stop.load(Ordering::SeqCst) {
        let Ok((n, from)) = socket.recv_from(&mut buf) else {
            continue;
        };
        let text = String::from_utf8_lossy(&buf[..n]).into_owned();
        let (command, rest) = text.split_once(' ').unwrap_or((&text, ""));
        let params = decode_params(rest);
        let at = clock.monotonic();
        let packet = Received {
            at,
            command: command.to_owned(),
            params,
        };
        let reply = {
            let mut w = world.lock().unwrap_or_else(|e| e.into_inner());
            w.received.push(packet.clone());
            let flood = w.last_at.is_some_and(|last| at < last + PACKET_INTERVAL);
            w.last_at = Some(at);
            if flood {
                w.banned = true;
            }
            answer(setup, &mut w, &packet, flood)
        };
        if let Some(reply) = reply {
            let tag = packet.param("tag").unwrap_or("");
            let out = if tag.is_empty() {
                reply
            } else {
                format!("{tag} {reply}")
            };
            let _ = socket.send_to(out.as_bytes(), from);
        }
    }
}

fn answer(setup: &EmulatorSetup, w: &mut World, p: &Received, flood: bool) -> Option<String> {
    if flood || w.banned {
        return Some("555 BANNED\nflooding".to_owned());
    }
    if let Some(next) = (!w.next.is_empty()).then(|| w.next.remove(0)) {
        return match next {
            Next::Ban(reason) => Some(format!("555 BANNED\n{reason}")),
            Next::Busy => Some("602 SERVER BUSY".to_owned()),
            Next::Drop => None,
        };
    }
    let session_ok = |w: &World| {
        p.param("s")
            .is_some_and(|s| w.sessions.iter().any(|k| k == s))
    };
    Some(match p.command.as_str() {
        "AUTH" => {
            if p.param("protover") != Some("3") {
                "505 ILLEGAL INPUT OR ACCESS DENIED".to_owned()
            } else if p.param("client") != Some(setup.client.name.as_str())
                || p.param("clientver") != Some(setup.client.version.to_string().as_str())
            {
                "504 CLIENT BANNED - unknown client".to_owned()
            } else if p.param("user") != Some(setup.username.as_str())
                || p.param("pass") != Some(setup.password.as_str())
            {
                "500 LOGIN FAILED".to_owned()
            } else {
                w.session_counter += 1;
                let key = format!("k{:04}", w.session_counter);
                w.sessions.push(key.clone());
                format!("200 {key} LOGIN ACCEPTED")
            }
        }
        "FILE" if p.param("s").is_none() => "501 LOGIN FIRST".to_owned(),
        "FILE" if !session_ok(w) => "506 INVALID SESSION".to_owned(),
        "FILE" => {
            let size = p.param("size").and_then(|s| s.parse().ok()).unwrap_or(0);
            let ed2k = p.param("ed2k").unwrap_or("").to_owned();
            match setup.files.get(&(size, ed2k)) {
                Some(line) => format!("220 FILE\n{line}"),
                None => "320 NO SUCH FILE".to_owned(),
            }
        }
        "LOGOUT" if session_ok(w) => {
            let s = p.param("s").unwrap_or("").to_owned();
            w.sessions.retain(|k| *k != s);
            "203 LOGGED OUT".to_owned()
        }
        "LOGOUT" => "403 NOT LOGGED IN".to_owned(),
        _ => "598 UNKNOWN COMMAND".to_owned(),
    })
}
