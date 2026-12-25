// SPDX-License-Identifier: MPL-2.0
//! The app's side: a [`Tunnel`] of `pa-remote` over iroh.
//!
//! [`IrohTunnel::open`] connects to the server's node id and listens on a
//! loopback port; every TCP connection to that port becomes one QUIC stream
//! to the server. The usual `pa_remote::Client` then talks HTTPS to the
//! loopback address and checks the server's pinned certificate as at home.

use std::collections::HashMap;
use std::net::{Ipv4Addr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use iroh::endpoint::Connection;
use iroh::{Endpoint, EndpointAddr};
use pa_remote::access::{Opened, Relay, Tunnel};
use tokio::net::TcpListener;
use tokio::runtime::Runtime;
use tokio::task::JoinHandle;

use crate::{
    ALPN, CONNECT_TIMEOUT, Error, Gate, NodeKey, Options, Refusal, Relays, bind, parse_node,
    parse_relay, watch_relay,
};

/// How long a direct way is tried while the relay is refused.
const DIRECT_TIMEOUT: Duration = Duration::from_secs(3);

/// Opens tunnels to servers by node id. Blocking (ADR-0013): it runs its
/// own small runtime.
pub struct IrohTunnel {
    options: Options,
    runtime: Arc<Rt>,
    /// A fixed node key ([`Self::with_key`]); `None`: a new random node
    /// per tunnel.
    key: Option<NodeKey>,
    /// With a fixed key: one endpoint per relay, shared by its tunnels (a
    /// relay keeps one connection per node).
    endpoints: Mutex<HashMap<String, Endpoint>>,
    /// With a fixed key: whether the relay refuses this node for now.
    gate: Arc<Gate>,
}

/// The runtime, shut down without waiting when the last user goes (a
/// route may be dropped on any thread).
struct Rt(Option<Runtime>);

impl Rt {
    fn get(&self) -> &Runtime {
        self.0.as_ref().expect("runtime lives until drop")
    }
}

impl Drop for Rt {
    fn drop(&mut self) {
        if let Some(runtime) = self.0.take() {
            runtime.shutdown_background();
        }
    }
}

impl IrohTunnel {
    /// A tunnel with `options` (direct paths, bind address). The relay of
    /// each tunnel comes with [`Tunnel::open`]; [`Relay::None`] is refused
    /// (without a relay and without third-party address lookup a node id
    /// cannot be found).
    ///
    /// # Errors
    ///
    /// If the runtime cannot start.
    pub fn new(options: Options) -> std::io::Result<Self> {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("pa-iroh")
            .enable_all()
            .build()?;
        Ok(Self {
            options,
            runtime: Arc::new(Rt(Some(runtime))),
            key: None,
            endpoints: Mutex::new(HashMap::new()),
            gate: Arc::default(),
        })
    }

    /// Like [`Self::new`], but this app is always the node of `key`: a
    /// relay that admits nodes by id (our relay, SUB-011) knows it in
    /// advance. Its tunnels through one relay share one endpoint.
    ///
    /// # Errors
    ///
    /// If the runtime cannot start.
    pub fn with_key(options: Options, key: NodeKey) -> std::io::Result<Self> {
        let mut tunnel = Self::new(options)?;
        tunnel.key = Some(key);
        Ok(tunnel)
    }

    /// The node id of this app, with a fixed key.
    #[must_use]
    pub fn node_id(&self) -> Option<String> {
        self.key.as_ref().map(NodeKey::node_id)
    }

    /// The account backend said that the relay does not serve this node for
    /// `pause`: it is not asked before, only known direct ways are tried.
    pub fn refuse(&self, why: Refusal, pause: Duration) {
        self.gate.refuse(why, pause);
    }

    /// The account backend said that the relay serves this node.
    pub fn admit(&self) {
        self.gate.admit();
    }

    /// The endpoint for tunnels through `relay`: a fresh random one, or
    /// with a fixed key the shared one (made again once closed).
    async fn endpoint(&self, relay: &str, options: &Options) -> Result<Endpoint, Error> {
        let Some(key) = &self.key else {
            return bind(None, Vec::new(), options).await;
        };
        if let Some(e) = self
            .endpoints
            .lock()
            .expect("not poisoned")
            .get(relay)
            .filter(|e| !e.is_closed())
        {
            return Ok(e.clone());
        }
        let endpoint = bind(Some(key.0.clone()), Vec::new(), options).await?;
        // Two tunnels may have bound at once: keep the first, close ours.
        let kept = {
            let mut endpoints = self.endpoints.lock().expect("not poisoned");
            match endpoints.get(relay).filter(|e| !e.is_closed()) {
                Some(e) => Some(e.clone()),
                None => {
                    endpoints.insert(relay.to_owned(), endpoint.clone());
                    None
                }
            }
        };
        match kept {
            Some(kept) => {
                endpoint.close().await;
                Ok(kept)
            }
            None => {
                watch_relay(&endpoint, options, &self.gate)?;
                Ok(endpoint)
            }
        }
    }

    async fn connect(&self, node: &str, relay: &Relay) -> Result<Shared, Error> {
        let id = parse_node(node)?;
        let mut options = self.options.clone();
        let mut addr = EndpointAddr::new(id);
        match relay {
            Relay::Url(url) => {
                options.relays = Relays::Url(url.clone());
                addr = addr.with_relay_url(parse_relay(url)?);
            }
            // No relay and no address lookup (ADR-NNNN): a node id alone
            // cannot be found, say so instead of waiting for a timeout.
            _ => {
                return Err(Error::Connect(
                    "no relay is set up for this server (relay = \"none\"): \
                     use its direct address, the server's built-in relay or your own"
                        .into(),
                ));
            }
        }
        let relay_key = match relay {
            Relay::Url(url) => url.clone(),
            _ => String::new(),
        };
        let endpoint = self.endpoint(&relay_key, &options).await?;
        let connection = dial(&endpoint, &addr, &self.gate).await?;
        Ok(Shared {
            endpoint,
            addr,
            gate: Arc::clone(&self.gate),
            connection: Mutex::new(connection),
        })
    }
}

/// Connects to `addr`. While the relay refuses this node ([`Gate`]) only
/// direct ways the endpoint knows are tried, and briefly.
async fn dial(endpoint: &Endpoint, addr: &EndpointAddr, gate: &Gate) -> Result<Connection, Error> {
    if gate.refused().is_none() {
        let connect = tokio::time::timeout(CONNECT_TIMEOUT, endpoint.connect(addr.clone(), ALPN));
        tokio::select! {
            connected = connect => match connected {
                Ok(Ok(connection)) => return Ok(connection),
                Ok(Err(e)) => return Err(Error::Connect(e.to_string())),
                Err(_) => return Err(Error::Connect("timed out".into())),
            },
            _ = gate.wait_refused() => {}
        }
    }
    let direct = endpoint.connect(EndpointAddr::new(addr.id), ALPN);
    match (
        tokio::time::timeout(DIRECT_TIMEOUT, direct).await,
        gate.refused(),
    ) {
        (Ok(Ok(connection)), _) => Ok(connection),
        (_, Some(why)) => Err(Error::Refused(why)),
        (Ok(Err(e)), None) => Err(Error::Connect(e.to_string())),
        (Err(_), None) => Err(Error::Connect("timed out".into())),
    }
}

/// The connection to one server, made again when it breaks.
struct Shared {
    endpoint: Endpoint,
    addr: EndpointAddr,
    gate: Arc<Gate>,
    connection: Mutex<Connection>,
}

impl Shared {
    fn current(&self) -> Connection {
        self.connection.lock().expect("not poisoned").clone()
    }

    async fn live(&self) -> Result<Connection, Error> {
        let connection = self.current();
        if connection.close_reason().is_none() {
            return Ok(connection);
        }
        tracing::debug!("remote: connection lost, connecting again");
        let fresh = dial(&self.endpoint, &self.addr, &self.gate).await?;
        *self.connection.lock().expect("not poisoned") = fresh.clone();
        Ok(fresh)
    }

    /// True while the selected path goes through a relay.
    fn via_relay(&self) -> bool {
        let connection = self.current();
        let paths = connection.paths();
        let selected = paths.into_iter().find(|p| p.is_selected());
        selected.is_none_or(|p| p.is_relay())
    }
}

/// Lives as long as the route: stops forwarding and closes the connection.
struct Guard {
    shared: Arc<Shared>,
    task: JoinHandle<()>,
    _runtime: Arc<Rt>,
}

impl Drop for Guard {
    fn drop(&mut self) {
        self.task.abort();
        self.shared.current().close(0u32.into(), b"done");
    }
}

impl Tunnel for IrohTunnel {
    fn open(&self, node: &str, relay: &Relay) -> Result<Opened, String> {
        let runtime = self.runtime.get();
        let (shared, listener) = runtime
            .block_on(async {
                let shared = self.connect(node, relay).await?;
                let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await?;
                Ok::<_, Error>((Arc::new(shared), listener))
            })
            .map_err(|e| e.to_string())?;
        let local: SocketAddr = listener.local_addr().map_err(|e| e.to_string())?;
        let task = runtime.spawn(forward(listener, Arc::clone(&shared)));
        let probe = Arc::clone(&shared);
        Ok(Opened {
            address: local.to_string(),
            guard: Arc::new(Guard {
                shared,
                task,
                _runtime: Arc::clone(&self.runtime),
            }),
            via_relay: Some(Arc::new(move || probe.via_relay())),
        })
    }
}

async fn forward(listener: TcpListener, shared: Arc<Shared>) {
    loop {
        let Ok((mut tcp, _)) = listener.accept().await else {
            continue;
        };
        let shared = Arc::clone(&shared);
        tokio::spawn(async move {
            let opened = match shared.live().await {
                Ok(connection) => connection.open_bi().await.map_err(|e| e.to_string()),
                Err(e) => Err(e.to_string()),
            };
            let (send, recv) = match opened {
                Ok(stream) => stream,
                Err(e) => {
                    tracing::debug!(error = %e, "remote: cannot open a stream");
                    return;
                }
            };
            let mut quic = tokio::io::join(recv, send);
            let _ = tokio::io::copy_bidirectional(&mut tcp, &mut quic).await;
        });
    }
}
