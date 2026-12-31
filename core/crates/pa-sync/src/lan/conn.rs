// SPDX-License-Identifier: MPL-2.0
//! One link: TCP → TLS 1.3 → WebSocket → `hello` + `auth` → message loop.

use std::io;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpStream;
use tokio::sync::mpsc;
use tokio::time::timeout;
use tokio_rustls::{TlsAcceptor, TlsConnector};
use tokio_tungstenite::WebSocketStream;
use tokio_tungstenite::tungstenite::Message as Ws;
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;

use super::server::{self, ServerAddress, ServerRoutes, ServerTrust};
use super::state::{Shared, Side};
use super::tls::{self, TlsSide, channel_nonce, io_err};
use crate::proto::{self, Auth, ErrorFrame, Message, ProtoRange, code, negotiate};

/// Most that is kept of a peer nobody vouched for yet, in bytes.
const MAX_EARLY: usize = 4 << 20;

/// Whose `auth` is checked, over which nonces.
pub(crate) struct Proof<'a> {
    pub(crate) peer: &'a str,
    pub(crate) peer_nonce: &'a str,
    pub(crate) own_nonce: &'a str,
}

/// Path of the WebSocket endpoint.
const PATH: &str = "/sync";

/// Dials the hub `hub_id` at `addr` and serves the link until it breaks.
pub(crate) async fn dial(shared: Arc<Shared>, hub_id: String, addr: SocketAddr) {
    if let Err(e) = dial_inner(&shared, hub_id.clone(), addr).await {
        tracing::debug!(hub = %hub_id, error = %e, "lan sync: hub link closed");
    }
}

async fn dial_inner(shared: &Arc<Shared>, hub_id: String, addr: SocketAddr) -> io::Result<()> {
    let limit = shared.config.handshake_timeout;
    let (ws, nonces) = within(limit, async {
        let tcp = TcpStream::connect(addr).await?;
        tcp.set_nodelay(true)?;
        let stream = TlsConnector::from(Arc::clone(&shared.tls_client))
            .connect(tls::server_name(), tcp)
            .await?;
        let nonces = nonces(stream.get_ref().1, TlsSide::Client)?;
        let url = format!("wss://{}{PATH}", tls::SERVER_NAME);
        let (ws, _) = tokio_tungstenite::client_async_with_config(url, stream, Some(ws_config()))
            .await
            .map_err(io_err)?;
        Ok((ws, nonces))
    })
    .await?;
    run(shared, ws, Side::Up { hub_id }, nonces).await
}

/// How a link to a server was reached.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Served {
    /// There was none.
    No,
    /// At one of its addresses.
    Home,
    /// By a way of [`LanConfig::routes`](super::LanConfig::routes).
    Away,
}

/// Dials the user's server `hub_id` (SYNC-023) at the first of `addresses`
/// that answers, or else by one of `routes` (`routes_first`: the other way
/// round), and serves the link until it breaks.
pub(crate) async fn dial_server(
    shared: Arc<Shared>,
    hub_id: String,
    addresses: Vec<ServerAddress>,
    routes: Option<ServerRoutes>,
    routes_first: bool,
) -> Served {
    if routes_first && dial_routes(&shared, &hub_id, &addresses, routes.as_ref()).await {
        return Served::Away;
    }
    if dial_addresses(&shared, &hub_id, &addresses).await {
        return Served::Home;
    }
    if !routes_first && dial_routes(&shared, &hub_id, &addresses, routes.as_ref()).await {
        return Served::Away;
    }
    Served::No
}

/// The ways the app finds, without the `addresses` already known.
async fn dial_routes(
    shared: &Arc<Shared>,
    hub_id: &str,
    addresses: &[ServerAddress],
    routes: Option<&ServerRoutes>,
) -> bool {
    let Some(routes) = routes.cloned() else {
        return false;
    };
    let found = tokio::task::spawn_blocking(move || routes.find())
        .await
        .unwrap_or_default();
    for route in found {
        if addresses.contains(&route.address) {
            continue;
        }
        let result = serve_at(shared, hub_id, &route.address, true).await;
        if let Err(e) = result {
            tracing::debug!(hub = %hub_id, error = %e, "sync: server link away closed");
        }
        if shared.lock().take_served(hub_id) {
            return true;
        }
    }
    false
}

/// One link to the server `hub_id` at `address`, until it breaks. `exact`:
/// no other server may answer for it.
async fn serve_at(
    shared: &Arc<Shared>,
    hub_id: &str,
    address: &ServerAddress,
    exact: bool,
) -> io::Result<()> {
    let (ws, seen) = within(
        shared.config.handshake_timeout,
        server::connect(address, server::SYNC_PATH, ws_config()),
    )
    .await?;
    let nonces = Nonces::of_server(seen, address.trust == ServerTrust::Vouched)?;
    let side = Side::Server {
        hub_id: hub_id.to_owned(),
    };
    run(shared, ws, side, Nonces { exact, ..nonces }).await
}

/// Nobody is there: another trust would not change that.
fn nobody_there(e: &io::Error) -> bool {
    use io::ErrorKind as K;
    matches!(
        e.kind(),
        K::TimedOut | K::ConnectionRefused | K::HostUnreachable | K::NetworkUnreachable
    )
}

async fn dial_addresses(shared: &Arc<Shared>, hub_id: &str, addresses: &[ServerAddress]) -> bool {
    let mut empty: Vec<(&str, u16)> = Vec::new();
    // SUB-043: a server that was set up anew has another certificate. When
    // the confirmed one is not there, whoever answers may prove with its
    // paired key that it is a server of this family.
    let again = addresses.iter().filter(|a| {
        matches!(a.trust, ServerTrust::Pinned(_))
            && !addresses
                .iter()
                .any(|b| b.trust == ServerTrust::Vouched && (&b.host, b.port) == (&a.host, a.port))
    });
    let again: Vec<ServerAddress> = again
        .map(|a| ServerAddress {
            trust: ServerTrust::Vouched,
            ..a.clone()
        })
        .collect();
    for address in addresses.iter().chain(&again) {
        if empty.contains(&(address.host.as_str(), address.port)) {
            continue;
        }
        if let Err(e) = serve_at(shared, hub_id, address, false).await {
            if nobody_there(&e) {
                empty.push((&address.host, address.port));
            }
            tracing::debug!(hub = %hub_id, host = %address.host, error = %e, "sync: server link closed");
        }
        let mut state = shared.lock();
        if state.take_served(hub_id) || state.take_moved(hub_id) {
            return true;
        }
    }
    false
}

/// The nonces of a handshake.
struct Nonces {
    own: String,
    peer: PeerNonce,
    /// Only the server that was dialed may answer, not one that took its
    /// place: the address may be the one of another server of the family.
    exact: bool,
}

/// What the peer's nonce has to be.
enum PeerNonce {
    /// The one of this very TLS connection ([`channel_nonce`]).
    Exactly(String),
    /// The server's own. `vouches_for`: nobody checked the certificate with
    /// this fingerprint, the nonce must name it (`None` inside: no TLS).
    Server { vouches_for: Option<Option<String>> },
}

impl PeerNonce {
    fn accepts(&self, nonce: &str) -> bool {
        match self {
            Self::Exactly(n) => n == nonce,
            Self::Server { vouches_for: None } => nonce.len() == pa_pairing::auth::NONCE_LEN,
            Self::Server {
                vouches_for: Some(seen),
            } => seen
                .as_deref()
                .is_some_and(|fp| pa_pairing::auth::is_bound(nonce, fp)),
        }
    }
}

impl Nonces {
    fn of_server(seen: Option<String>, vouched: bool) -> io::Result<Self> {
        Ok(Self {
            own: pa_pairing::auth::nonce().map_err(io_err)?,
            peer: PeerNonce::Server {
                vouches_for: vouched.then_some(seen),
            },
            exact: false,
        })
    }
}

/// Serves a link a device opened to us.
pub(crate) async fn accept(shared: Arc<Shared>, tcp: TcpStream) -> io::Result<()> {
    tcp.set_nodelay(true)?;
    let limit = shared.config.handshake_timeout;
    let (ws, nonces) = within(limit, async {
        let stream = TlsAcceptor::from(Arc::clone(&shared.tls_server))
            .accept(tcp)
            .await?;
        let nonces = nonces(stream.get_ref().1, TlsSide::Server)?;
        let ws = tokio_tungstenite::accept_async_with_config(stream, Some(ws_config()))
            .await
            .map_err(io_err)?;
        Ok((ws, nonces))
    })
    .await?;
    run(&shared, ws, Side::Down, nonces).await
}

/// Frames above the protocol limit are refused before they are buffered.
fn ws_config() -> WebSocketConfig {
    WebSocketConfig::default()
        .max_message_size(Some(proto::MAX_FRAME_LEN))
        .max_frame_size(Some(proto::MAX_FRAME_LEN))
}

async fn within<T>(limit: Duration, f: impl Future<Output = io::Result<T>>) -> io::Result<T> {
    timeout(limit, f)
        .await
        .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "handshake timed out"))?
}

/// The nonces of a link between two devices, bound to its TLS connection.
fn nonces<D>(conn: &rustls::ConnectionCommon<D>, side: TlsSide) -> io::Result<Nonces> {
    Ok(Nonces {
        own: channel_nonce(conn, side).map_err(io_err)?,
        peer: PeerNonce::Exactly(channel_nonce(conn, side.peer()).map_err(io_err)?),
        exact: true,
    })
}

/// Removes the link from the node however the task ends (also on abort).
struct Registered<'a> {
    shared: &'a Shared,
    id: u64,
}

impl Drop for Registered<'_> {
    fn drop(&mut self) {
        self.shared.lock().unregister(self.id);
    }
}

fn reject(text: &str) -> io::Error {
    io::Error::new(io::ErrorKind::PermissionDenied, text.to_owned())
}

async fn run<S>(
    shared: &Arc<Shared>,
    ws: WebSocketStream<S>,
    side: Side,
    nonces: Nonces,
) -> io::Result<()>
where
    S: AsyncRead + AsyncWrite + Unpin + Send + 'static,
{
    let (mut sink, mut stream) = ws.split();
    let (tx, mut rx) = mpsc::unbounded_channel::<Option<String>>();
    let own_nonce = nonces.own;
    let exact = nonces.exact;
    // The way to a server may be a mobile network: not as nervous.
    let patience = if matches!(side, Side::Server { .. }) {
        3
    } else {
        1
    };
    let ping = shared.config.ping_interval * patience;
    let writer = tokio::spawn(async move {
        let mut tick = tokio::time::interval(ping);
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        loop {
            let out = tokio::select! {
                frame = rx.recv() => match frame {
                    Some(Some(text)) => Ws::text(text),
                    Some(None) | None => break,
                },
                _ = tick.tick() => Ws::Ping(Default::default()),
            };
            if sink.send(out).await.is_err() {
                return;
            }
        }
        let _ = sink.close().await;
    });
    let mut writer = super::AbortOnDrop(writer);
    let send = |msg: &Message| {
        if let Ok(text) = proto::encode(msg) {
            let _ = tx.send(Some(text));
        }
    };
    let fail = |code: &str| {
        send(&Message::Error(ErrorFrame {
            code: code.to_owned(),
            message: None,
            op_id: None,
        }));
        let _ = tx.send(None);
    };

    // Handshake: hello both ways, then auth both ways, all within one
    // deadline (a peer cannot stall it with junk frames).
    let limit = shared.config.handshake_timeout;
    let deadline = tokio::time::Instant::now() + limit;
    let mut first = async || {
        tokio::time::timeout_at(deadline, next(&mut stream, limit))
            .await
            .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "handshake timed out"))?
    };
    send(&Message::Hello(
        shared.lock().hello(&side, own_nonce.clone()),
    ));
    let hello = match first().await? {
        (_, Message::Hello(h)) => h,
        _ => {
            fail(code::HANDSHAKE);
            return Err(reject("expected hello"));
        }
    };
    if negotiate(ProtoRange::LOCAL, hello.proto).is_err() {
        fail(code::PROTO_UNSUPPORTED);
        return Err(reject("no common protocol version"));
    }
    // SUB-043: another server at the address of a known one may be the same
    // server set up anew; the roster has to say so below.
    let (side, replaced) = match side {
        Side::Server { hub_id } if hub_id != hello.device_id && !exact => {
            let side = Side::Server {
                hub_id: hello.device_id.clone(),
            };
            (side, Some(hub_id))
        }
        side => (side, None),
    };
    let wrong_hub = side.hub_id().is_some_and(|id| id != hello.device_id);
    let Some(peer_nonce) = hello
        .nonce
        .clone()
        .filter(|n| !wrong_hub && nonces.peer.accepts(n))
    else {
        fail(code::UNAUTHORIZED);
        return Err(reject("unexpected peer or unbound nonce"));
    };
    let sig = {
        let state = shared.lock();
        let identity = state.family.identity();
        pa_pairing::auth::prove(identity, &hello.device_id, &own_nonce, &peer_nonce)
    };
    send(&Message::Auth(Auth { sig }));
    let proof = Proof {
        peer: &hello.device_id,
        peer_nonce: &peer_nonce,
        own_nonce: &own_nonce,
    };
    // What a peer said before the roster that names it.
    let mut early: Vec<(String, Message)> = Vec::new();
    let mut told = false;
    let mut authorized = match first().await? {
        (_, Message::Auth(a)) => {
            let known = shared.lock().verify(&proof, &a.sig);
            match known {
                Ok(()) => true,
                // SUB-043: let in by another member while this device was
                // away. The peer sends the signed roster next: wait for it,
                // no longer than for the handshake.
                Err(pa_pairing::Error::Unknown(_)) => {
                    let mut held = 0;
                    loop {
                        match first().await? {
                            (_, Message::Family(f)) => {
                                break shared.lock().verify_by_roster(&proof, &a.sig, &f.body);
                            }
                            (_, Message::Error(_)) => break false,
                            (raw, msg) => {
                                held += raw.len();
                                if held > MAX_EARLY {
                                    break false;
                                }
                                early.push((raw, msg));
                            }
                        }
                    }
                }
                Err(_) => {
                    let notice = shared.lock().removal_notice(&proof, &a.sig);
                    if let Some(notice) = notice {
                        send(&notice);
                        told = true;
                    }
                    false
                }
            }
        }
        _ => false,
    };
    if let Some(old) = &replaced {
        authorized = authorized && shared.lock().replace_server(old, &hello.device_id);
    }
    if !authorized {
        fail(code::UNAUTHORIZED);
        if told {
            // Out before the connection goes down with this function.
            let _ = tokio::time::timeout(limit, &mut writer.0).await;
        }
        return Err(reject("peer is not a family member"));
    }

    drop(first);
    let id = shared.lock().register(side, &hello, tx.clone());
    let _registered = Registered { shared, id };
    for (raw, msg) in early {
        shared.lock().on_message(id, &raw, msg);
    }
    let dead_after = shared.config.dead_after * patience;
    // SYNC-017: anti-entropy now and then (the first tick fires at once,
    // but the handshake already exchanged vectors).
    let mut anti_entropy = tokio::time::interval(shared.config.anti_entropy);
    anti_entropy.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    anti_entropy.tick().await;
    // SYNC-018: the clock offset to the peer, at once and then now and
    // then (a peer that does not know `time` ignores it).
    let mut measure = tokio::time::interval(shared.config.measure);
    measure.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        tokio::select! {
            got = next(&mut stream, dead_after) => {
                let (raw, msg) = got?;
                shared.lock().on_message(id, &raw, msg);
            }
            _ = anti_entropy.tick() => shared.lock().anti_entropy(id),
            _ = measure.tick() => shared.lock().measure(id),
        }
    }
}

/// The next protocol message; pings and pongs count as liveness. Frames that
/// do not decode and unknown message types are skipped.
async fn next<S>(
    stream: &mut futures_util::stream::SplitStream<WebSocketStream<S>>,
    limit: Duration,
) -> io::Result<(String, Message)>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    loop {
        let frame = timeout(limit, stream.next())
            .await
            .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "link is silent"))?
            .ok_or_else(|| io::Error::from(io::ErrorKind::UnexpectedEof))?
            .map_err(io_err)?;
        match frame {
            Ws::Text(text) => match proto::decode(text.as_str()) {
                Ok(Message::Unknown) | Err(_) => {}
                Ok(msg) => return Ok((text.as_str().to_owned(), msg)),
            },
            Ws::Close(_) => return Err(io::Error::from(io::ErrorKind::ConnectionAborted)),
            _ => {}
        }
    }
}
