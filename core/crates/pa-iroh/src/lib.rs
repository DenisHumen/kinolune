// SPDX-License-Identifier: MPL-2.0
//! Remote access to the user's own server over iroh (SRV-013, ADR-NNNN).
//!
//! The server runs an iroh endpoint. Its node id is the public half of a
//! key the server keeps, so an app that met the server at home (its node id
//! comes in `/health`) can reach it from anywhere by that id: directly where
//! the networks allow (hole punching), otherwise through a relay. Relays
//! only pass end-to-end encrypted QUIC packets on.
//!
//! Over the QUIC connection every bidirectional stream carries one TCP
//! connection's bytes: the server feeds it to its usual HTTPS stack (TLS
//! with the pinned certificate, the same router), the app forwards a local
//! port into it ([`IrohTunnel`], feature `tunnel`). So HTTP, the event
//! WebSocket and range requests of the player work unchanged; only the
//! transport differs.
//!
//! Relays (ADR-NNNN): none by default (direct paths only), the relay built
//! into the server ([`relay::BuiltinRelay`], feature `relay-server`) or the
//! user's own relay by URL. All of them are free; our hosted relay is
//! Kinolune+ and not part of this crate.
//!
//! Nothing here talks to third-party infrastructure: no public relays of
//! n0 and no address lookup (n0 DNS/pkarr) — endpoints are built from the
//! `Minimal` preset with address lookup cleared and the relay set
//! explicitly. Only a relay the user configures is ever contacted.
//!
//! No UPnP or NAT-PMP: the server never opens ports on the router by
//! itself (the home network stays closed to the internet unless the owner
//! opens it).

use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use iroh::endpoint::{RecvStream, SendStream, presets};
use iroh::{Endpoint, EndpointId, RelayMode, RelayUrl, SecretKey};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;

mod refusal;
#[cfg(feature = "relay-server")]
pub mod relay;
#[cfg(feature = "tunnel")]
mod tunnel;

#[cfg(feature = "tunnel")]
pub use tunnel::IrohTunnel;

pub use refusal::{Gate, PAUSE, Refusal};

/// ALPN of the tunnel: raw bytes of one HTTPS connection per stream.
pub const ALPN: &[u8] = b"kinolune/https/1";

/// How long the app waits for the connection to the server.
pub const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);

/// Errors of this crate.
#[derive(Debug, thiserror::Error)]
#[non_exhaustive]
pub enum Error {
    /// A node id, a key or a relay URL that cannot be used.
    #[error("invalid {what}: {why}")]
    Invalid { what: &'static str, why: String },
    /// The endpoint or the relay could not start.
    #[error("cannot start: {0}")]
    Bind(String),
    /// The server could not be reached.
    #[error("cannot connect: {0}")]
    Connect(String),
    /// The relay is used up for now and no direct way is known
    /// ([`Refusal::code`]).
    #[error("{}", .0.code())]
    Refused(Refusal),
    #[error(transparent)]
    Io(#[from] std::io::Error),
}

/// Which relay an endpoint uses as its home and to reach others.
///
/// There is deliberately no "default public relays" choice (ADR-NNNN):
/// out-of-home access through someone else's infrastructure is not a free
/// path, and our own relay is Kinolune+ (outside this crate).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
#[non_exhaustive]
pub enum Relays {
    /// No relay: direct paths only (the default).
    #[default]
    Disabled,
    /// One relay by URL: the server's built-in relay or the user's own.
    Url(String),
}

impl Relays {
    fn mode(&self) -> Result<RelayMode, Error> {
        Ok(match self {
            Self::Disabled => RelayMode::Disabled,
            Self::Url(url) => RelayMode::custom([parse_relay(url)?]),
        })
    }
}

/// Settings of an endpoint.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Options {
    pub relays: Relays,
    /// Direct UDP paths. Off: everything goes through the relay (tests use
    /// it to force the relay path).
    pub direct: bool,
    /// UDP address to bind direct paths to; `None`: any free port.
    pub bind: Option<SocketAddr>,
}

impl Default for Options {
    fn default() -> Self {
        Self {
            relays: Relays::Disabled,
            direct: true,
            bind: None,
        }
    }
}

/// Parses a relay URL (`https://…` or, for a relay without TLS such as the
/// built-in one, `http://…`).
///
/// # Errors
///
/// [`Error::Invalid`] if it is not a usable URL.
pub fn parse_relay(url: &str) -> Result<RelayUrl, Error> {
    let url = url.trim();
    if !(url.starts_with("https://") || url.starts_with("http://")) {
        return Err(Error::Invalid {
            what: "relay URL",
            why: format!("{url:?} is not http(s)"),
        });
    }
    url.parse().map_err(|e| Error::Invalid {
        what: "relay URL",
        why: format!("{e}"),
    })
}

/// Parses a node id (the server's public key, as `/health` shows it).
///
/// # Errors
///
/// [`Error::Invalid`] if it is not a node id.
pub fn parse_node(node: &str) -> Result<EndpointId, Error> {
    node.trim().parse().map_err(|e| Error::Invalid {
        what: "node id",
        why: format!("{e}"),
    })
}

/// The server's identity: the secret half stays on the server, the public
/// half is its node id.
#[derive(Clone)]
pub struct NodeKey(SecretKey);

impl std::fmt::Debug for NodeKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("NodeKey").field(&self.node_id()).finish()
    }
}

impl NodeKey {
    /// A key derived from 32 secret bytes kept elsewhere (the app derives
    /// its relay endpoint from its account device key, SUB-011): the same
    /// bytes and `context` give the same node, different contexts unrelated
    /// ones.
    #[must_use]
    pub fn derive(secret: &[u8], context: &str) -> Self {
        let mut out = [0u8; 32];
        hkdf::Hkdf::<sha2::Sha256>::new(None, secret)
            .expand(context.as_bytes(), &mut out)
            .expect("32 bytes fit HKDF-SHA256");
        Self::from_bytes(&out)
    }

    /// A new random key.
    #[must_use]
    pub fn generate() -> Self {
        Self(SecretKey::generate())
    }

    /// The key from its 32 secret bytes.
    #[must_use]
    pub fn from_bytes(bytes: &[u8; 32]) -> Self {
        Self(SecretKey::from_bytes(bytes))
    }

    /// The 32 secret bytes, to keep.
    #[must_use]
    pub fn to_bytes(&self) -> [u8; 32] {
        self.0.to_bytes()
    }

    /// The node id.
    #[must_use]
    pub fn node_id(&self) -> String {
        self.0.public().to_string()
    }
}

/// Binds an endpoint with `options`, speaking `alpns` when accepting.
pub(crate) async fn bind(
    key: Option<SecretKey>,
    alpns: Vec<Vec<u8>>,
    options: &Options,
) -> Result<Endpoint, Error> {
    if !options.direct && options.relays == Relays::Disabled {
        return Err(Error::Bind("neither direct paths nor a relay".into()));
    }
    // `Minimal` sets only the crypto provider; address lookup is cleared
    // and the relay set explicitly anyway, so no default of iroh can bring
    // n0's relays or DNS in (ADR-NNNN).
    let mut builder = Endpoint::builder(presets::Minimal)
        .clear_address_lookup()
        .alpns(alpns)
        .relay_mode(options.relays.mode()?);
    if let Some(key) = key {
        builder = builder.secret_key(key);
    }
    if !options.direct {
        builder = builder.clear_ip_transports();
    } else if let Some(addr) = options.bind {
        builder = builder
            .clear_ip_transports()
            .bind_addr(addr)
            .map_err(|e| Error::Bind(format!("{addr}: {e}")))?;
    }
    builder.bind().await.map_err(|e| Error::Bind(e.to_string()))
}

/// Starts [`refusal::watch`] for an endpoint with a relay.
pub(crate) fn watch_relay(
    endpoint: &Endpoint,
    options: &Options,
    gate: &Arc<Gate>,
) -> Result<(), Error> {
    if let Relays::Url(url) = &options.relays {
        let relay = parse_relay(url)?;
        tokio::spawn(refusal::watch(endpoint.clone(), relay, Arc::clone(gate)));
    }
    Ok(())
}

/// One tunnelled byte stream: what one TCP connection of the app carries.
pub type Stream = tokio::io::Join<RecvStream, SendStream>;

/// How many accepted streams wait for the HTTP side at most.
const BACKLOG: usize = 64;

/// The server's endpoint: accepts tunnel connections from apps and hands
/// out their streams.
pub struct Listener {
    endpoint: Endpoint,
    streams: mpsc::Receiver<(Stream, [u8; 32])>,
    task: JoinHandle<()>,
    gate: Arc<Gate>,
}

impl Listener {
    /// Binds the endpoint of `key`.
    ///
    /// # Errors
    ///
    /// [`Error::Bind`] if the endpoint cannot start.
    pub async fn bind(key: &NodeKey, options: &Options) -> Result<Self, Error> {
        let endpoint = bind(Some(key.0.clone()), vec![ALPN.to_vec()], options).await?;
        let gate = Arc::default();
        watch_relay(&endpoint, options, &gate)?;
        let (tx, streams) = mpsc::channel(BACKLOG);
        let task = tokio::spawn(accept_loop(endpoint.clone(), tx));
        Ok(Self {
            endpoint,
            streams,
            task,
            gate,
        })
    }

    /// Says whether the relay refuses this server for now.
    #[must_use]
    pub fn gate(&self) -> Arc<Gate> {
        Arc::clone(&self.gate)
    }

    /// The node id apps connect to.
    #[must_use]
    pub fn node_id(&self) -> String {
        self.endpoint.id().to_string()
    }

    /// The iroh endpoint (its addresses, for tests and diagnostics).
    #[must_use]
    pub fn endpoint(&self) -> &Endpoint {
        &self.endpoint
    }

    /// Waits until the endpoint is connected to its home relay.
    pub async fn online(&self) {
        self.endpoint.online().await;
    }

    /// The next stream of any app; `None` once the endpoint is closed.
    pub async fn accept(&mut self) -> Option<Stream> {
        self.accept_from().await.map(|(stream, _)| stream)
    }

    /// [`accept`](Self::accept) with the public key of the node that opened
    /// the stream (proved by its QUIC handshake).
    pub async fn accept_from(&mut self) -> Option<(Stream, [u8; 32])> {
        self.streams.recv().await
    }

    /// Closes every connection and the endpoint.
    pub async fn close(self) {
        self.task.abort();
        self.endpoint.close().await;
    }
}

async fn accept_loop(endpoint: Endpoint, tx: mpsc::Sender<(Stream, [u8; 32])>) {
    while let Some(incoming) = endpoint.accept().await {
        let tx = tx.clone();
        tokio::spawn(async move {
            let connection = match incoming.accept() {
                Ok(accepting) => match accepting.await {
                    Ok(connection) => connection,
                    Err(e) => {
                        tracing::debug!(error = %e, "remote: handshake failed");
                        return;
                    }
                },
                Err(e) => {
                    tracing::debug!(error = %e, "remote: connection refused");
                    return;
                }
            };
            tracing::debug!(peer = %connection.remote_id().fmt_short(), "remote: app connected");
            let node = *connection.remote_id().as_bytes();
            while let Ok((send, recv)) = connection.accept_bi().await {
                let stream = tokio::io::join(recv, send);
                if tx.send((stream, node)).await.is_err() {
                    return;
                }
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::{NodeKey, Relays};

    /// Without address discovery (QUIC, UDP 7842) at the relay two homes
    /// behind NAT do not learn their outer addresses, and every film goes
    /// through the relay (BUG-349).
    #[test]
    fn a_relay_is_also_asked_for_the_outer_address() {
        let relays = Relays::Url("https://relay.example.org".into());
        let map = relays.mode().unwrap().relay_map();
        let relay = map.relays::<Vec<_>>().pop().unwrap();
        assert_eq!(relay.quic.as_ref().map(|q| q.port), Some(7842));
    }

    #[test]
    fn a_derived_key_is_stable_and_bound_to_its_context() {
        let a = NodeKey::derive(b"secret", "kinolune relay endpoint v1");
        let b = NodeKey::derive(b"secret", "kinolune relay endpoint v1");
        assert_eq!(a.node_id(), b.node_id());
        assert_ne!(
            a.node_id(),
            NodeKey::derive(b"secret", "something else").node_id()
        );
        assert_ne!(
            a.node_id(),
            NodeKey::derive(b"other", "kinolune relay endpoint v1").node_id()
        );
    }
}
