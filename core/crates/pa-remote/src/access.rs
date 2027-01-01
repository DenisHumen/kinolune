// SPDX-License-Identifier: MPL-2.0
//! `RemoteAccess`: how the app reaches its own server, at home and outside
//! (SUB-006, ADR-0136 §2).
//!
//! One interface, several transports, tried in a fixed order by [`Access`]:
//!
//! 1. [`Lan`] — the server's address in the home network (mDNS, SRV-004).
//! 2. [`Direct`] — an address the user gave for outside the home: a port
//!    forward, DDNS or a reverse proxy with a real certificate.
//! 3. [`Relayed`] — a tunnel to the server's node id (iroh, SRV-013)
//!    through the relay built into the server or the user's own relay
//!    (never a third party's public relays, ADR-NNNN).
//! 4. [`OurRelay`] — the same tunnel through our relay (SUB-011). The only
//!    transport that needs our backend, so the only one that asks
//!    `Entitlements` ([`Feature::RemoteRelay`], Kinolune+).
//!
//! 1–3 are free forever and never ask. Free transports always come first:
//! our relay is tried only when none of them connects, and only when the
//! subscription allows it.
//!
//! A transport returns a [`Route`]: the address and trust to build the
//! usual [`Client`](crate::Client) with ([`Route::config`]), so everything
//! above the transport (Media API, `ServerFs`, events) is the same code at
//! home and outside. A relayed route says so ([`Route::relayed`]) for the
//! bitrate limit through a relay.
//!
//! The tunnel itself is not here: `pa-iroh` (SRV-013) plugs an iroh
//! endpoint in as a [`Tunnel`]. Without one the relayed transports are not
//! usable.
//!
//! Calls block on the network (ADR-0013).

use std::any::Any;
use std::fmt;
use std::sync::{Arc, mpsc};
use std::thread;
use std::time::{Duration, Instant};

use pa_runtime::{Entitlements, Feature};

use crate::{Client, Config, Fingerprint, Trust, normalize_address};

/// How long a transport waits for the server to answer.
pub const REACH_TIMEOUT: Duration = Duration::from_secs(4);

/// How long a way is tried alone before the next one is tried too
/// (BUG-716): outside the home the address of the house just keeps silent,
/// and a film does not wait for the end of [`REACH_TIMEOUT`].
pub const HEAD_START: Duration = Duration::from_millis(700);
/// How long an earlier way is still preferred to a later one that answered.
pub const PREFERENCE: Duration = Duration::from_millis(1500);

/// Bitrate cap while the traffic goes through a relay (SRV-013): a relay
/// (a home uplink or a shared hosted one) is the narrow part of the path,
/// so the player asks for the 4 Mbit/s optimized copy or transcode instead
/// of the original.
pub const RELAY_MAX_BITRATE_KBPS: u32 = 4000;

/// Says whether a tunnel's traffic goes through a relay right now.
pub type RelayProbe = Arc<dyn Fn() -> bool + Send + Sync>;

/// A way to reach the server.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum Transport {
    /// The home network.
    Lan,
    /// An address the user set up for outside the home.
    Direct,
    /// A tunnel through the server's or the user's own relay.
    Relay,
    /// A tunnel through our relay (Kinolune+).
    OurRelay,
}

impl Transport {
    /// Stable name for logs and settings.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Lan => "lan",
            Self::Direct => "direct",
            Self::Relay => "relay",
            Self::OurRelay => "our_relay",
        }
    }

    /// True for the transports that never need our backend.
    #[must_use]
    pub fn is_free(self) -> bool {
        !matches!(self, Self::OurRelay)
    }
}

impl fmt::Display for Transport {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// What the app knows about one server: from discovery, pairing and the
/// user's settings. Unknown parts are `None`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Target {
    /// The server certificate (SRV-004): every route checks it.
    pub fingerprint: Option<Fingerprint>,
    /// The address in the home network.
    pub lan: Option<String>,
    /// The address for outside the home.
    pub direct: Option<String>,
    /// The server's node id for a tunnel (SRV-013: its public key).
    pub node: Option<String>,
}

impl Target {
    /// The trust every route of this server uses.
    #[must_use]
    pub fn trust(&self) -> Trust {
        self.fingerprint.map_or(Trust::System, Trust::Pinned)
    }
}

/// How the app reaches the server now.
#[derive(Clone)]
pub struct Route {
    pub transport: Transport,
    /// `https://host:port` the client talks to (a local tunnel end for
    /// relayed routes).
    pub address: String,
    pub trust: Trust,
    /// Keeps a tunnel open while the route is used.
    guard: Option<Arc<dyn Any + Send + Sync>>,
    /// The tunnel's live path (direct after hole punching, or relayed).
    via_relay: Option<RelayProbe>,
}

impl fmt::Debug for Route {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Route")
            .field("transport", &self.transport)
            .field("address", &self.address)
            .field("trust", &self.trust)
            .field("tunnel", &self.guard.is_some())
            .field("probe", &self.via_relay.is_some())
            .finish()
    }
}

impl Route {
    /// The home address, taken as it is: nobody asked whether the server
    /// answers there.
    #[must_use]
    pub fn home(address: &str, trust: Trust) -> Self {
        Self {
            transport: Transport::Lan,
            address: address.to_owned(),
            trust,
            guard: None,
            via_relay: None,
        }
    }

    /// True when the traffic goes through a relay now (limit the bitrate).
    /// A tunnel that found a direct path (hole punching) is not relayed any
    /// more; without a probe a tunnel counts as relayed.
    #[must_use]
    pub fn relayed(&self) -> bool {
        matches!(self.transport, Transport::Relay | Transport::OurRelay)
            && self.via_relay.as_ref().is_none_or(|probe| probe())
    }

    /// The bitrate cap for playback on this route now:
    /// [`RELAY_MAX_BITRATE_KBPS`] through a relay, none otherwise.
    #[must_use]
    pub fn max_bitrate_kbps(&self) -> Option<u32> {
        self.relayed().then_some(RELAY_MAX_BITRATE_KBPS)
    }

    /// Client settings for this route, with the default timeouts.
    ///
    /// # Errors
    ///
    /// [`crate::Error::Address`] if the route's address cannot be used.
    pub fn config(&self) -> crate::Result<Config> {
        Config::new(&self.address, self.trust)
    }
}

/// Why no route was found.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[non_exhaustive]
pub enum AccessError {
    /// No transport can be tried for this server (nothing configured).
    #[error("no way to reach the server is set up")]
    NoTransport,
    /// Every usable transport was tried and failed, in order.
    #[error("server unreachable: {}", describe(.0))]
    Unreachable(Vec<(Transport, String)>),
}

fn describe(tries: &[(Transport, String)]) -> String {
    tries
        .iter()
        .map(|(t, why)| format!("{t}: {why}"))
        .collect::<Vec<_>>()
        .join("; ")
}

/// One transport.
pub trait RemoteAccess: Send + Sync {
    /// Which transport this is.
    fn transport(&self) -> Transport;

    /// True if it can be tried for `target` now (configured, and allowed
    /// for our relay). No network.
    fn usable(&self, target: &Target) -> bool;

    /// Reaches the server.
    ///
    /// # Errors
    ///
    /// Why it failed, in words for the log.
    fn connect(&self, target: &Target) -> Result<Route, String>;
}

/// Checks that a Kinolune server answers at an address with the expected
/// certificate. The default asks `/health` with [`Client`]; tests put a
/// fake in its place.
pub type Reach = Arc<dyn Fn(&str, Trust) -> Result<(), String> + Send + Sync>;

/// [`Reach`] through `/health`, checking the pinned certificate.
#[must_use]
pub fn health_reach(timeout: Duration) -> Reach {
    Arc::new(move |address, trust| {
        let mut config = Config::new(address, trust).map_err(|e| e.to_string())?;
        config.connect_timeout = timeout;
        config.timeout = timeout;
        Client::new(&config)
            .and_then(|client| client.health())
            .map(drop)
            .map_err(|e| e.to_string())
    })
}

fn reach_route(
    transport: Transport,
    address: Option<&str>,
    target: &Target,
    reach: &Reach,
) -> Result<Route, String> {
    let address = address.ok_or("no address")?;
    let address = normalize_address(address).map_err(|e| e.to_string())?;
    let trust = target.trust();
    reach(&address, trust)?;
    Ok(Route {
        transport,
        address,
        trust,
        guard: None,
        via_relay: None,
    })
}

/// The home network: [`Target::lan`].
pub struct Lan(pub Reach);

impl RemoteAccess for Lan {
    fn transport(&self) -> Transport {
        Transport::Lan
    }

    fn usable(&self, target: &Target) -> bool {
        target.lan.is_some()
    }

    fn connect(&self, target: &Target) -> Result<Route, String> {
        reach_route(Transport::Lan, target.lan.as_deref(), target, &self.0)
    }
}

/// An address the user set up for outside the home: [`Target::direct`].
pub struct Direct(pub Reach);

impl RemoteAccess for Direct {
    fn transport(&self) -> Transport {
        Transport::Direct
    }

    fn usable(&self, target: &Target) -> bool {
        target.direct.is_some()
    }

    fn connect(&self, target: &Target) -> Result<Route, String> {
        reach_route(Transport::Direct, target.direct.as_deref(), target, &self.0)
    }
}

/// Which relay a tunnel goes through.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum Relay {
    /// No relay: the tunnel may use direct paths only. There is no
    /// "public default relay": out-of-home access through someone else's
    /// infrastructure is not a free path (ADR-NNNN).
    None,
    /// A relay by URL: the one built into the server, the user's own, or
    /// ours (only through [`OurRelay`]).
    Url(String),
}

/// An open tunnel: the local address that forwards to the server, and
/// whatever must live while it is used (dropped with the last route).
pub struct Opened {
    pub address: String,
    pub guard: Arc<dyn Any + Send + Sync>,
    /// Whether the traffic goes through the relay now; `None`: always.
    pub via_relay: Option<RelayProbe>,
}

/// Opens tunnels to a node id through a relay (SRV-013: iroh, HTTP over a
/// QUIC stream; a direct path is taken where the networks allow it).
pub trait Tunnel: Send + Sync {
    /// Opens a tunnel to `node` through `relay`.
    ///
    /// # Errors
    ///
    /// Why it failed, in words for the log.
    fn open(&self, node: &str, relay: &Relay) -> Result<Opened, String>;
}

fn tunnel_route(
    transport: Transport,
    tunnel: Option<&Arc<dyn Tunnel>>,
    relay: &Relay,
    target: &Target,
) -> Result<Route, String> {
    let tunnel = tunnel.ok_or("no tunnel")?;
    let node = target.node.as_deref().ok_or("no node id")?;
    let opened = tunnel.open(node, relay)?;
    Ok(Route {
        transport,
        address: normalize_address(&opened.address).map_err(|e| e.to_string())?,
        trust: target.trust(),
        guard: Some(opened.guard),
        via_relay: opened.via_relay,
    })
}

/// A tunnel through the server's built-in or the user's own relay. Free
/// forever.
pub struct Relayed {
    pub tunnel: Option<Arc<dyn Tunnel>>,
    pub relay: Relay,
}

impl RemoteAccess for Relayed {
    fn transport(&self) -> Transport {
        Transport::Relay
    }

    fn usable(&self, target: &Target) -> bool {
        self.tunnel.is_some() && target.node.is_some()
    }

    fn connect(&self, target: &Target) -> Result<Route, String> {
        tunnel_route(Transport::Relay, self.tunnel.as_ref(), &self.relay, target)
    }
}

/// A tunnel through our relay (SUB-011): only with
/// [`Feature::RemoteRelay`]. The traffic stays end-to-end encrypted; the
/// relay only passes it on.
pub struct OurRelay {
    pub entitlements: Arc<dyn Entitlements>,
    pub tunnel: Option<Arc<dyn Tunnel>>,
    /// Our relay's URL; `None` until SUB-011 runs one.
    pub url: Option<String>,
}

impl OurRelay {
    fn allowed(&self) -> bool {
        self.entitlements.allows(Feature::RemoteRelay)
    }
}

impl RemoteAccess for OurRelay {
    fn transport(&self) -> Transport {
        Transport::OurRelay
    }

    fn usable(&self, target: &Target) -> bool {
        self.url.is_some() && self.tunnel.is_some() && target.node.is_some() && self.allowed()
    }

    fn connect(&self, target: &Target) -> Result<Route, String> {
        if !self.allowed() {
            return Err("needs Kinolune+".into());
        }
        let url = self.url.clone().ok_or("no relay")?;
        tunnel_route(
            Transport::OurRelay,
            self.tunnel.as_ref(),
            &Relay::Url(url),
            target,
        )
    }
}

/// The transports of the app, in the order they are tried.
pub struct Access {
    transports: Vec<Arc<dyn RemoteAccess>>,
}

impl Access {
    /// The app's set: LAN, direct, relayed (with `tunnel` and `relay`),
    /// then our relay (asks `entitlements`; no URL until SUB-011).
    #[must_use]
    pub fn standard(
        reach: Reach,
        tunnel: Option<Arc<dyn Tunnel>>,
        relay: Relay,
        entitlements: Arc<dyn Entitlements>,
        our_relay: Option<String>,
    ) -> Self {
        Self::new(vec![
            Arc::new(Lan(Arc::clone(&reach))),
            Arc::new(Direct(reach)),
            Arc::new(Relayed {
                tunnel: tunnel.clone(),
                relay,
            }),
            Arc::new(OurRelay {
                entitlements,
                tunnel,
                url: our_relay,
            }),
        ])
    }

    /// Any transports. Free ones are always tried before our relay,
    /// whatever the order given.
    #[must_use]
    pub fn new(mut transports: Vec<Arc<dyn RemoteAccess>>) -> Self {
        // Stable: keeps the given order inside the free and the paid group.
        transports.sort_by_key(|t| !t.transport().is_free());
        Self { transports }
    }

    /// The transports that can be tried for `target`, in order.
    #[must_use]
    pub fn usable(&self, target: &Target) -> Vec<Transport> {
        self.transports
            .iter()
            .filter(|t| t.usable(target))
            .map(|t| t.transport())
            .collect()
    }

    /// The first route that works, trying the usable transports in order. The
    /// next one starts when the one before failed, or kept silent for
    /// [`HEAD_START`]; an earlier one still wins within [`PREFERENCE`].
    ///
    /// # Errors
    ///
    /// [`AccessError::NoTransport`] if none is usable,
    /// [`AccessError::Unreachable`] with every failure otherwise.
    pub fn connect(&self, target: &Target) -> Result<Route, AccessError> {
        let usable: Vec<_> = self
            .transports
            .iter()
            .filter(|t| t.usable(target))
            .collect();
        let began = Instant::now();
        let (tx, rx) = mpsc::channel();
        let mut results: Vec<Option<Result<Route, String>>> = Vec::new();
        let mut started = Instant::now();
        loop {
            let silent = results.iter().any(Option::is_none);
            // Found: unless an earlier way may still answer.
            if let Some(i) = results.iter().position(|r| matches!(r, Some(Ok(_)))) {
                let earlier = results[..i].iter().any(Option::is_none);
                if (!earlier || began.elapsed() >= PREFERENCE)
                    && let Some(Ok(route)) = results.swap_remove(i)
                {
                    return Ok(route);
                }
            } else if results.len() < usable.len() && (!silent || started.elapsed() >= HEAD_START) {
                let i = results.len();
                let (tx, way, target) = (tx.clone(), Arc::clone(usable[i]), target.clone());
                // Nobody may listen any more: another way was faster.
                thread::spawn(move || drop(tx.send((i, way.connect(&target)))));
                results.push(None);
                started = Instant::now();
                continue;
            } else if !silent {
                break;
            }
            let found = results.iter().any(|r| matches!(r, Some(Ok(_))));
            let wait = if found {
                PREFERENCE.saturating_sub(began.elapsed())
            } else if results.len() < usable.len() {
                HEAD_START.saturating_sub(started.elapsed())
            } else {
                // The last ones: each ends by itself.
                Duration::from_secs(1)
            };
            if let Ok((i, result)) = rx.recv_timeout(wait) {
                results[i] = Some(result);
            }
        }
        let tries: Vec<_> = usable
            .iter()
            .zip(results)
            .filter_map(|(t, r)| Some((t.transport(), r?.err()?)))
            .collect();
        if tries.is_empty() {
            Err(AccessError::NoTransport)
        } else {
            Err(AccessError::Unreachable(tries))
        }
    }
}
