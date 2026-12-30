// SPDX-License-Identifier: MPL-2.0
//! The link to the user's own server (SYNC-023): the hub of
//! `docs/api/sync-protocol.md` §8 at `/api/v1/sync`.
//!
//! A server of the family is a device like any other, but it is not in the
//! LAN election: a [`LanNode`](super::LanNode) keeps a link to it besides
//! the one to the elected hub, at home and away. What comes over either way
//! goes on to the other, and op ids and stamps drop the repeats.
//!
//! Where the server is, the user said when they connected it (the address
//! and the pinned certificate of the source), or this device found out by
//! itself over mDNS, by the id the family's roster has. In the second case
//! nobody vouches for the certificate, so the server does: its nonce names
//! the certificate ([`pa_pairing::auth::bound_nonce`]) and its paired key
//! signs the nonce.
//!
//! Away from home neither works. Then the app is asked for other ways
//! ([`ServerRoutes`]): a direct address, or a tunnel through a relay.

use std::any::Any;
use std::fmt;
use std::io;
use std::sync::Arc;
use std::time::Duration;

use pa_discovery::{Fingerprint, PinnedVerifier};
use pa_pairing::pair::{Invitation, Joined, PairingCode};
use rustls::pki_types::ServerName;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpStream;
use tokio::time::timeout;
use tokio_rustls::TlsConnector;
use tokio_tungstenite::WebSocketStream;
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;

use super::pair::{Admit, JoinAs, JoinError};
use super::tls::{self, io_err};

/// The hub.
pub(crate) const SYNC_PATH: &str = "/api/v1/sync";
/// Pairing: this device joins the server's family.
const PAIR_PATH: &str = "/api/v1/pair";
/// Pairing: the server joins this device's family.
const PAIR_JOIN_PATH: &str = "/api/v1/pair/join";
/// `pair.error` of a server that has devices of another family.
pub const IN_USE: &str = "pair.in_use";
/// Limit for TCP, TLS and the WebSocket upgrade of a pairing.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);

/// What makes the certificate of a server the right one.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ServerTrust {
    /// This fingerprint (`sha256:<hex>`): the user confirmed it.
    Pinned(String),
    /// A certificate the system trusts (a domain behind a proxy).
    System,
    /// Any, if the server itself vouches for it with its paired key. For
    /// syncing only: pairing needs one of the others.
    Vouched,
    /// No TLS: the user turned it off on the server.
    Plain,
}

/// Where a server is.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServerAddress {
    pub host: String,
    pub port: u16,
    pub trust: ServerTrust,
}

impl ServerAddress {
    /// From the address of a source (`https://host:port`, `[v6]` in
    /// brackets) and its pinned fingerprint. `None` for anything else.
    #[must_use]
    pub fn parse(url: &str, pin: Option<&str>) -> Option<Self> {
        let (scheme, rest) = url.trim().split_once("://")?;
        let authority = rest.split(['/', '?', '#']).next()?;
        let (host, port) = authority.rsplit_once(':')?;
        let host = host.trim_start_matches('[').trim_end_matches(']');
        if host.is_empty() || host.contains('@') {
            return None;
        }
        let trust = match (scheme, pin) {
            ("https", Some(pin)) => {
                ServerTrust::Pinned(pin.parse::<Fingerprint>().ok()?.to_string())
            }
            ("https", None) => ServerTrust::System,
            ("http", _) => ServerTrust::Plain,
            _ => return None,
        };
        Some(Self {
            host: host.to_owned(),
            port: port.parse().ok()?,
            trust,
        })
    }

    /// Whether nobody on the way can read what goes there: TLS, or a
    /// server on this very device.
    #[must_use]
    pub fn is_private(&self) -> bool {
        self.trust != ServerTrust::Plain
            || self.host.eq_ignore_ascii_case("localhost")
            || self
                .host
                .parse::<std::net::IpAddr>()
                .is_ok_and(|ip| ip.is_loopback())
    }

    fn authority(&self) -> String {
        if self.host.contains(':') {
            format!("[{}]:{}", self.host, self.port)
        } else {
            format!("{}:{}", self.host, self.port)
        }
    }
}

/// A way to one of the user's servers that is not among its known
/// addresses.
#[derive(Clone)]
pub struct ServerRoute {
    pub address: ServerAddress,
    /// Held while the way is used (the open tunnel).
    pub keep: Option<Arc<dyn Any + Send + Sync>>,
}

/// Finds the ways to the user's servers from where this device is now. It
/// may take seconds and use the network. It need not know which server of
/// the family is which: the paired key tells.
#[derive(Clone)]
pub struct ServerRoutes(Arc<dyn Fn() -> Vec<ServerRoute> + Send + Sync>);

impl ServerRoutes {
    pub fn new(find: impl Fn() -> Vec<ServerRoute> + Send + Sync + 'static) -> Self {
        Self(Arc::new(find))
    }

    /// The ways nobody can read along. Blocks.
    pub(crate) fn find(&self) -> Vec<ServerRoute> {
        let mut found = (self.0)();
        found.retain(|r| r.address.is_private());
        found
    }
}

impl fmt::Debug for ServerRoutes {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("ServerRoutes")
    }
}

/// Any byte stream under a WebSocket.
pub(crate) trait Stream: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> Stream for T {}
pub(crate) type BoxStream = Box<dyn Stream>;

fn tls_config(trust: &ServerTrust) -> io::Result<Option<rustls::ClientConfig>> {
    Ok(match trust {
        ServerTrust::Plain => None,
        ServerTrust::Vouched => Some(tls::client_config()?),
        ServerTrust::Pinned(fp) => {
            let pin = fp.parse::<Fingerprint>().map_err(io_err)?;
            Some(PinnedVerifier::client_config(pin).map_err(io_err)?)
        }
        ServerTrust::System => {
            use rustls_platform_verifier::BuilderVerifierExt as _;
            Some(
                rustls::ClientConfig::builder_with_provider(tls::provider())
                    .with_safe_default_protocol_versions()
                    .map_err(io_err)?
                    .with_platform_verifier()
                    .map_err(io_err)?
                    .with_no_client_auth(),
            )
        }
    })
}

/// A WebSocket to `path` of the server, and the fingerprint of the
/// certificate it showed (`None` without TLS). No time limit of its own.
pub(crate) async fn connect(
    server: &ServerAddress,
    path: &str,
    ws: WebSocketConfig,
) -> io::Result<(WebSocketStream<BoxStream>, Option<String>)> {
    let config = tls_config(&server.trust)?;
    let tcp = TcpStream::connect((server.host.as_str(), server.port)).await?;
    tcp.set_nodelay(true)?;
    let (stream, seen, scheme): (BoxStream, _, _) = match config {
        None => (Box::new(tcp), None, "ws"),
        Some(config) => {
            let name = ServerName::try_from(server.host.clone()).map_err(io_err)?;
            let stream = TlsConnector::from(Arc::new(config))
                .connect(name, tcp)
                .await?;
            let seen = stream
                .get_ref()
                .1
                .peer_certificates()
                .and_then(|chain| chain.first())
                .map(|leaf| Fingerprint::of_der(leaf).to_string());
            (Box::new(stream), seen, "wss")
        }
    };
    let url = format!("{scheme}://{}{path}", server.authority());
    let (ws, _) = tokio_tungstenite::client_async_with_config(url, stream, Some(ws))
        .await
        .map_err(io_err)?;
    Ok((ws, seen))
}

async fn open_pairing(
    server: &ServerAddress,
    path: &str,
) -> Result<WebSocketStream<BoxStream>, JoinError> {
    if server.trust == ServerTrust::Vouched {
        return Err(JoinError::Unreachable("nobody vouches for it yet".into()));
    }
    timeout(
        CONNECT_TIMEOUT,
        connect(server, path, super::pair::ws_config()),
    )
    .await
    .map_err(|_| JoinError::Unreachable("timed out".into()))?
    .map(|(ws, _)| ws)
    .map_err(|e| JoinError::Unreachable(e.to_string()))
}

/// This device joins the family of the server at `server`, whose open
/// invitation has `code`. Returns the family to save.
pub(crate) async fn join(
    server: &ServerAddress,
    me: JoinAs<'_>,
    code: &PairingCode,
) -> Result<Joined, JoinError> {
    let ws = open_pairing(server, PAIR_PATH).await?;
    super::pair::join_over(ws, me, code, None, false)
        .await
        .map(|(joined, _)| joined)
}

/// The server at `server`, whose open invitation has `code`, joins the
/// family of this device, `family`: `admit` takes it in. Returns its device
/// id once it has saved the family.
pub(crate) async fn bring_in(
    server: &ServerAddress,
    code: PairingCode,
    family: &str,
    admit: &Admit,
) -> Result<String, JoinError> {
    let path = format!("{PAIR_JOIN_PATH}?family={family}");
    let ws = open_pairing(server, &path).await?;
    let invitation = Invitation::with_code(code, crate::hlc::system_ms());
    super::pair::invite_over(ws, invitation, admit).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_of_sources() {
        let fp = Fingerprint::of_der(b"cert").to_string();
        let a = ServerAddress::parse("https://nas.lan:8487", Some(&fp)).unwrap();
        assert_eq!((a.host.as_str(), a.port), ("nas.lan", 8487));
        assert_eq!(a.trust, ServerTrust::Pinned(fp));
        let a = ServerAddress::parse("https://[fd00::1]:8487/", None).unwrap();
        assert_eq!(
            (a.host.as_str(), a.trust.clone()),
            ("fd00::1", ServerTrust::System)
        );
        assert_eq!(a.authority(), "[fd00::1]:8487");
        let a = ServerAddress::parse("http://127.0.0.1:80", None).unwrap();
        assert_eq!(a.trust, ServerTrust::Plain);
        assert!(a.is_private(), "the same device");
        let lan = ServerAddress::parse("http://192.168.1.20:80", None).unwrap();
        assert!(!lan.is_private());
        let tls = ServerAddress::parse("https://192.168.1.20:80", None).unwrap();
        assert!(tls.is_private());
        for bad in [
            "nas.lan",
            "https://nas.lan",
            "smb://nas:1",
            "https://u@h:1",
            "https://nas:x",
        ] {
            assert_eq!(ServerAddress::parse(bad, None), None, "{bad}");
        }
        assert_eq!(ServerAddress::parse("https://nas:1", Some("junk")), None);
    }
}
