// SPDX-License-Identifier: MPL-2.0
//! The own Kinolune server from outside the home (SRV-013, ADR-0225).
//!
//! On by default (SRV-029, ADR-0262): who chose nothing gets the way the
//! server runs ([`RemoteOptions::effective`]) — its own relay, otherwise our
//! relay, which works only with Kinolune+ and is not contacted without it.
//! What somebody chose stays. A Kinolune source is reached
//! through `pa_remote::access::Access`: the home network first (its
//! `/health` also tells the node id, relay mode and relay of the server,
//! remembered in [`RemoteOptions::server`]), then the user's direct
//! address, then a tunnel to the node id through the relay the user chose:
//!
//! - [`RelayChoice::None`]: no relay, only the home network and the direct
//!   address (port forward, DDNS, reverse proxy);
//! - [`RelayChoice::Builtin`]: the relay built into the server;
//! - [`RelayChoice::Custom`]: the user's own relay;
//! - [`RelayChoice::Plus`]: our relay (Kinolune+, SUB-011).
//!
//! The first three are free forever and never ask about a subscription.
//! This crate never does (it is on the "free forever" list of ADR-0136):
//! the tunnel and our relay's transport come from the app facade through
//! [`set_remote_hooks`], and only that transport asks about the
//! subscription.
//!
//! The route a source uses is chosen when its tree is made and kept with
//! it; [`network_changed`] makes the next connection choose again (the
//! app calls it when the device changes networks).

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError, RwLock};

use pa_cloud::kinolune::{RELAY_FULL, RELAY_LIMIT_REACHED};
use pa_remote::access::{
    self, Access, AccessError, Direct, Lan, Reach, Relay, Relayed, RemoteAccess, Route, Target,
    Transport, Tunnel,
};
use pa_remote::away::SetBy;
use pa_remote::model::ServerRemote;
use pa_remote::{Client, Config, Trust};
use pa_vfs::{ErrorKind, VfsError};
use serde::{Deserialize, Serialize};

use crate::{Error, Result, SourceKind, SourceManager, SourceUpdate};

/// Access from outside the home as the server has it.
pub type RemoteServer = pa_remote::away::RemoteSettings;

/// `relay_mode` of `/health.remote` for the server's built-in relay.
const MODE_BUILTIN: &str = "builtin";
/// `relay_mode` for the owner's own relay.
const MODE_CUSTOM: &str = "custom";
/// `relay_mode` for our relay.
const MODE_PLUS: &str = "kinolune-plus";
/// `relay_unavailable`: the server waits for the word of an app with
/// Kinolune+ and contacts nobody until then (SRV-029).
const WAITING_PLUS: &str = "kinolune_plus_waiting";

/// Which relay the app uses to reach the server from outside the home.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RelayChoice {
    /// No relay: the home network and the direct address only.
    #[default]
    None,
    /// The relay built into the server.
    Builtin,
    /// The user's own relay ([`RemoteOptions::relay_url`], or the one the
    /// server uses).
    Custom,
    /// Our relay (Kinolune+): works only with the subscription.
    Plus,
}

impl RelayChoice {
    /// Stable name for settings: `none`, `builtin`, `custom`, `plus`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::Builtin => "builtin",
            Self::Custom => "custom",
            Self::Plus => "plus",
        }
    }

    /// The choice named `name` ([`as_str`](Self::as_str)).
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] for another name.
    pub fn parse(name: &str) -> Result<Self> {
        Ok(match name {
            "" | "none" => Self::None,
            "builtin" => Self::Builtin,
            "custom" => Self::Custom,
            "plus" => Self::Plus,
            other => return Err(Error::Invalid(format!("relay {other:?}"))),
        })
    }
}

/// What the server said about remote access in its `/health` at home.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct ServerRemoteInfo {
    /// The server's node id (its public key).
    pub node_id: String,
    /// `none`, `builtin`, `custom` or `kinolune-plus`.
    pub relay_mode: String,
    /// The relay the server is reachable through, if it has one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub relay_url: Option<String>,
    /// Why the server's configured relay is not used
    /// (`kinolune_plus_inactive`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub relay_unavailable: Option<String>,
}

impl From<ServerRemote> for ServerRemoteInfo {
    fn from(r: ServerRemote) -> Self {
        Self {
            node_id: r.node_id,
            relay_mode: r.relay_mode,
            relay_url: r.relay_url.filter(|u| !u.is_empty()),
            relay_unavailable: r.relay_unavailable.filter(|u| !u.is_empty()),
        }
    }
}

#[allow(clippy::trivially_copy_pass_by_ref)] // serde's signature
fn is_false(b: &bool) -> bool {
    !*b
}

/// Remote access of one Kinolune source (`SourceOptions::remote`).
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct RemoteOptions {
    /// Whether the user chose `enabled` and `relay` (SRV-029). `None`: a
    /// record from before; it counts as chosen when anything in it is set
    /// ([`Self::is_chosen`]).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub chosen: Option<bool>,
    /// When `chosen`, the switch, the relay and the address were set (Unix
    /// ms). Between the devices the newest choice wins, whatever else was
    /// written later ([`Self::merge`]).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub chosen_ms: Option<i64>,
    /// The person was told that this server is reachable from outside the
    /// home by default now, or added it when it was so already.
    #[serde(skip_serializing_if = "is_false")]
    pub told: bool,
    /// The user's switch. Off as long as nobody chose: an older app that
    /// gets this source does not switch anything on by itself. Read
    /// [`Self::effective`].
    pub enabled: bool,
    pub relay: RelayChoice,
    /// The user's own relay ([`RelayChoice::Custom`]).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub relay_url: Option<String>,
    /// An address of the server for outside the home (port forward, DDNS,
    /// reverse proxy).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub direct: Option<String>,
    /// Remembered from `/health` at home.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub server: Option<ServerRemoteInfo>,
    /// The server answered at home without `remote`: its owner has not
    /// turned remote access on.
    #[serde(skip_serializing_if = "is_false")]
    pub server_off: bool,
    /// When `server` and `server_off` last changed here (Unix ms).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seen_ms: Option<i64>,
}

impl RemoteOptions {
    /// Of a source added now: nothing chosen, nothing to tell.
    pub(crate) fn fresh() -> Self {
        Self {
            chosen: Some(false),
            told: true,
            ..Self::default()
        }
    }

    /// This record (the older one by the stamp of the whole source) with
    /// `newer` of another device. The person's choice, what the server said
    /// and "told" are three things: a device that shows the one line or
    /// visits the server does not bring an old choice back with it. Records
    /// without a time of choice: a choice wins over none.
    #[must_use]
    pub(crate) fn merge(&self, newer: &Self) -> Self {
        let rank = |r: &Self| (r.chosen_ms.unwrap_or(0), r.is_chosen());
        let choice = if rank(self) > rank(newer) {
            self
        } else {
            newer
        };
        let facts = |r: &Self| (r.seen_ms.unwrap_or(0), r.server.is_some());
        let seen = if facts(self) > facts(newer) {
            self
        } else {
            newer
        };
        Self {
            // Said out loud: the address alone would count as a choice.
            chosen: choice.chosen.or_else(|| choice.is_chosen().then_some(true)),
            chosen_ms: choice.chosen_ms,
            told: self.told || newer.told,
            enabled: choice.enabled,
            relay: choice.relay,
            relay_url: choice.relay_url.clone(),
            direct: choice.direct.clone(),
            server: seen.server.clone(),
            server_off: seen.server_off,
            seen_ms: seen.seen_ms,
        }
    }

    /// Whether the user chose the switch and the relay. A record from
    /// before SRV-029 with everything at its old default was never touched
    /// (or switched on and off again, which looks the same: such a person
    /// sees the one line that tells about the new default).
    #[must_use]
    pub fn is_chosen(&self) -> bool {
        self.chosen.unwrap_or_else(|| {
            self.enabled
                || self.relay != RelayChoice::None
                || self.relay_url.is_some()
                || self.direct.is_some()
        })
    }

    /// The settings that count: the user's, or on with the relay the server
    /// runs — its built-in one or its owner's, both free — and otherwise
    /// ours.
    #[must_use]
    pub fn effective(&self) -> Self {
        if self.is_chosen() {
            return self.clone();
        }
        let relay = match self.server.as_ref().map(|s| s.relay_mode.as_str()) {
            Some(MODE_BUILTIN) => RelayChoice::Builtin,
            Some(MODE_CUSTOM) => RelayChoice::Custom,
            _ => RelayChoice::Plus,
        };
        Self {
            enabled: true,
            relay,
            ..self.clone()
        }
    }

    /// The server waits for an app with Kinolune+.
    #[must_use]
    pub fn server_waits(&self) -> bool {
        !self.server_off
            && self
                .server
                .as_ref()
                .is_some_and(|s| s.relay_unavailable.as_deref() == Some(WAITING_PLUS))
    }

    /// The user's settings without what the server said (the part that
    /// decides whether a connection must be made again).
    pub(crate) fn settings_only(&self) -> Self {
        Self {
            server: None,
            server_off: false,
            seen_ms: None,
            chosen_ms: None,
            told: false,
            ..self.clone()
        }
    }

    /// Remembers the `remote` of a `/health` at home; true if it changed.
    pub(crate) fn learn(&mut self, remote: Option<ServerRemote>) -> bool {
        let server = remote.map(ServerRemoteInfo::from);
        let off = server.is_none();
        // A server that turned remote access off keeps its node id (it
        // comes back with the same key); only the flag changes.
        let changed = off != self.server_off || (server.is_some() && server != self.server);
        if let Some(s) = server {
            self.server = Some(s);
        }
        self.server_off = off;
        if changed {
            self.seen_ms = Some(later(self.seen_ms));
        }
        changed
    }
}

/// Now in Unix ms, but after `before`: a clock that went back does not make
/// a new choice older than the last one.
fn later(before: Option<i64>) -> i64 {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()
        .and_then(|d| i64::try_from(d.as_millis()).ok())
        .unwrap_or(0);
    now.max(before.map_or(0, |b| b.saturating_add(1)))
}

/// The user's settings of remote access, for
/// [`SourceManager::set_kinolune_remote`].
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct RemoteSettings {
    /// Nothing chosen: `enabled` and `relay` do not count, the server's way
    /// is used ([`RemoteOptions::effective`]). The address below does.
    pub auto: bool,
    pub enabled: bool,
    pub relay: RelayChoice,
    pub relay_url: Option<String>,
    pub direct: Option<String>,
}

/// What stands in the way of reaching the server from outside the home.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum RemoteProblem {
    /// The switch is off.
    Off,
    /// The app has not seen the server at home since the switch went on:
    /// it does not know the node id yet.
    NotLearned,
    /// The server's owner has not turned remote access on (`[remote]`).
    ServerOff,
    /// No relay and no direct address: nothing to try outside the home.
    NoPath,
    /// The chosen relay is not set up on the server (or no URL is given).
    NoServerRelay,
    /// Our relay needs an active Kinolune+.
    PlusInactive,
    /// This account has Kinolune+, the server does not know it yet: open
    /// the app at home once.
    Waiting,
    /// This build of the app cannot open tunnels.
    NoTunnel,
    /// Our relay is the only way left, and the account used up its traffic
    /// of the month there.
    RelayLimitReached,
    /// The same, used up by all subscribers together.
    RelayFull,
    /// Every way was tried and failed.
    Unreachable(String),
}

impl RemoteProblem {
    /// Stable name for the app: `off`, `not_learned`, `server_off`,
    /// `no_path`, `no_server_relay`, `plus_inactive`, `waiting`, `no_tunnel`,
    /// `relay_limit_reached`, `relay_full`, `unreachable`.
    #[must_use]
    pub fn code(&self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::NotLearned => "not_learned",
            Self::ServerOff => "server_off",
            Self::NoPath => "no_path",
            Self::NoServerRelay => "no_server_relay",
            Self::PlusInactive => "plus_inactive",
            Self::Waiting => "waiting",
            Self::NoTunnel => "no_tunnel",
            Self::RelayLimitReached => RELAY_LIMIT_REACHED,
            Self::RelayFull => RELAY_FULL,
            Self::Unreachable(_) => "unreachable",
        }
    }

    /// What it means that no way worked: a used up relay of ours says so
    /// (BUG-349), so the person does not look for a fault at home.
    fn of(e: &AccessError) -> Self {
        let ours = match e {
            AccessError::Unreachable(tries) => tries
                .iter()
                .find(|(t, _)| *t == Transport::OurRelay)
                .map(|(_, why)| why.as_str()),
            _ => None,
        };
        match ours {
            Some(RELAY_LIMIT_REACHED) => Self::RelayLimitReached,
            Some(RELAY_FULL) => Self::RelayFull,
            _ => Self::Unreachable(e.to_string()),
        }
    }

    /// Details for the log ([`Self::Unreachable`]).
    #[must_use]
    pub fn detail(&self) -> Option<&str> {
        match self {
            Self::Unreachable(why) => Some(why),
            _ => None,
        }
    }
}

/// Makes our relay's transport for a relay URL (the app facade: the only
/// place that asks the subscription).
pub type OurRelayFactory = Arc<dyn Fn(String) -> Arc<dyn RemoteAccess> + Send + Sync>;

/// What the app plugs in for remote access.
#[derive(Clone, Default)]
pub struct RemoteHooks {
    /// Opens tunnels to node ids (`pa-iroh`).
    pub tunnel: Option<Arc<dyn Tunnel>>,
    /// Our relay (Kinolune+); `None` in builds without it.
    pub our_relay: Option<OurRelayFactory>,
}

static HOOKS: RwLock<Option<RemoteHooks>> = RwLock::new(None);
static EPOCH: AtomicU64 = AtomicU64::new(0);
static ROUTES: Mutex<Vec<(i64, Known)>> = Mutex::new(Vec::new());

/// Sets the tunnel and our relay for every source manager of the process.
pub fn set_remote_hooks(hooks: RemoteHooks) {
    *HOOKS.write().unwrap_or_else(PoisonError::into_inner) = Some(hooks);
}

pub(crate) fn hooks() -> RemoteHooks {
    HOOKS
        .read()
        .unwrap_or_else(PoisonError::into_inner)
        .clone()
        .unwrap_or_default()
}

/// The device changed networks: the next connection to a server with
/// remote access chooses its route again (home network, direct, relay).
pub fn network_changed() {
    EPOCH.fetch_add(1, Ordering::Relaxed);
}

pub(crate) fn epoch() -> u64 {
    EPOCH.load(Ordering::Relaxed)
}

/// A route a source used last.
#[derive(Clone)]
enum Known {
    /// The route of the source's tree: its relay state is live.
    Live(Route),
    /// What a check found.
    Seen(RouteInfo),
}

/// How the app reaches a server now.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RouteInfo {
    pub transport: Transport,
    /// The traffic goes through a relay now.
    pub relayed: bool,
    /// The bit rate cap for playback on this route, kbit/s.
    pub max_bitrate_kbps: Option<u32>,
}

impl From<&Route> for RouteInfo {
    fn from(r: &Route) -> Self {
        Self {
            transport: r.transport,
            relayed: r.relayed(),
            max_bitrate_kbps: r.max_bitrate_kbps(),
        }
    }
}

fn routes() -> std::sync::MutexGuard<'static, Vec<(i64, Known)>> {
    ROUTES.lock().unwrap_or_else(PoisonError::into_inner)
}

fn remember(id: i64, known: Option<Known>) {
    let mut routes = routes();
    routes.retain(|(s, _)| *s != id);
    if let Some(k) = known {
        routes.push((id, k));
    }
}

/// True if some source reached its server with remote access in this run.
#[must_use]
pub fn any_route() -> bool {
    !routes().is_empty()
}

/// The route Kinolune source `id` uses now, if it has remote access and
/// was reached in this run of the app.
#[must_use]
pub fn current_route(id: i64) -> Option<RouteInfo> {
    routes()
        .iter()
        .find(|(s, _)| *s == id)
        .map(|(_, k)| match k {
            Known::Live(r) => RouteInfo::from(r),
            Known::Seen(i) => *i,
        })
}

/// Remote access of a source now, for the settings.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteStatus {
    pub options: RemoteOptions,
    /// The last route, if the server was reached in this run.
    pub route: Option<RouteInfo>,
    /// What stands in the way outside the home, if anything.
    pub problem: Option<RemoteProblem>,
}

/// `/health` that remembers the server's `remote` in `slot`.
fn learning_reach(slot: Arc<Mutex<Option<Option<ServerRemote>>>>) -> Reach {
    Arc::new(move |address, trust| {
        let mut config = Config::new(address, trust).map_err(|e| e.to_string())?;
        config.connect_timeout = access::REACH_TIMEOUT;
        config.timeout = access::REACH_TIMEOUT;
        let health = Client::new(&config)
            .and_then(|c| c.health())
            .map_err(|e| e.to_string())?;
        *slot.lock().unwrap_or_else(PoisonError::into_inner) = Some(health.remote);
        Ok(())
    })
}

/// The node ids of servers on our relay among `remotes`, sorted, once each.
fn plus_nodes<'a>(remotes: impl Iterator<Item = &'a RemoteOptions>) -> Vec<String> {
    let mut nodes: Vec<String> = remotes
        .filter_map(|o| o.server.as_ref())
        .filter(|s| s.relay_mode == MODE_PLUS)
        .map(|s| s.node_id.clone())
        .collect();
    nodes.sort();
    nodes.dedup();
    nodes
}

/// The relay URL of `choice` for this server, if there is one.
fn relay_url(options: &RemoteOptions, choice: RelayChoice) -> Option<String> {
    let server = options.server.as_ref();
    let server_url = |mode: &str| {
        server
            .filter(|s| s.relay_mode == mode)
            .and_then(|s| s.relay_url.clone())
    };
    match choice {
        RelayChoice::None => None,
        RelayChoice::Builtin => server_url(MODE_BUILTIN),
        RelayChoice::Custom => options
            .relay_url
            .clone()
            .or_else(|| server_url(MODE_CUSTOM)),
        RelayChoice::Plus => server
            .filter(|s| s.relay_mode == MODE_PLUS && s.relay_unavailable.is_none())
            .and_then(|s| s.relay_url.clone()),
    }
}

/// How the app tries to reach a server: the transports, what it knows of
/// the server, and what stands in the way outside the home.
pub(crate) struct Plan {
    pub access: Access,
    pub target: Target,
    pub problem: Option<RemoteProblem>,
}

/// The plan for a server at home address `lan` with `trust`. `slot` gets
/// the `remote` of a `/health` at home.
pub(crate) fn plan(
    lan: &str,
    trust: Trust,
    options: &RemoteOptions,
    hooks: &RemoteHooks,
    slot: Arc<Mutex<Option<Option<ServerRemote>>>>,
) -> Plan {
    let options = &options.effective();
    let target = Target {
        fingerprint: match trust {
            Trust::Pinned(fp) => Some(fp),
            Trust::System => None,
        },
        lan: Some(lan.to_owned()),
        direct: options.direct.clone(),
        node: options.server.as_ref().map(|s| s.node_id.clone()),
    };
    let mut transports: Vec<Arc<dyn RemoteAccess>> = vec![Arc::new(Lan(learning_reach(slot)))];
    if !options.enabled {
        return Plan {
            access: Access::new(transports),
            target,
            problem: Some(RemoteProblem::Off),
        };
    }
    transports.push(Arc::new(Direct(access::health_reach(
        access::REACH_TIMEOUT,
    ))));
    let url = relay_url(options, options.relay);
    let mut problem = match (&options.server, options.relay, &url) {
        _ if options.server_off => Some(RemoteProblem::ServerOff),
        (None, RelayChoice::None, _) if options.direct.is_none() => Some(RemoteProblem::NoPath),
        (None, RelayChoice::None, _) => None,
        (None, _, _) => Some(RemoteProblem::NotLearned),
        (_, RelayChoice::None, _) if options.direct.is_none() => Some(RemoteProblem::NoPath),
        (_, RelayChoice::None, _) => None,
        (Some(_), RelayChoice::Plus, None) if options.server_waits() => {
            // No address yet; the transport still knows the subscription.
            let allowed = hooks
                .our_relay
                .as_ref()
                .is_some_and(|make| make(String::new()).usable(&target));
            Some(if allowed {
                RemoteProblem::Waiting
            } else {
                RemoteProblem::PlusInactive
            })
        }
        (Some(s), RelayChoice::Plus, None) if s.relay_unavailable.is_some() => {
            Some(RemoteProblem::PlusInactive)
        }
        (_, _, None) => Some(RemoteProblem::NoServerRelay),
        (_, _, Some(_)) if hooks.tunnel.is_none() => Some(RemoteProblem::NoTunnel),
        _ => None,
    };
    if let Some(url) = url {
        match options.relay {
            RelayChoice::Plus => match &hooks.our_relay {
                Some(make) => {
                    let ours = make(url);
                    if !ours.usable(&target) && problem.is_none() {
                        problem = Some(RemoteProblem::PlusInactive);
                    }
                    transports.push(ours);
                }
                None => problem = problem.or(Some(RemoteProblem::PlusInactive)),
            },
            _ => transports.push(Arc::new(Relayed {
                tunnel: hooks.tunnel.clone(),
                relay: Relay::Url(url),
            })),
        }
    }
    Plan {
        access: Access::new(transports),
        target,
        problem,
    }
}

fn unavailable(message: String) -> VfsError {
    VfsError::new(ErrorKind::Unavailable, message)
}

impl SourceManager {
    /// The route to Kinolune source `id` (home address `lan`) with remote
    /// access `options` on; remembers what `/health` said at home.
    pub(crate) fn kinolune_route(
        &self,
        id: i64,
        lan: &str,
        trust: Trust,
        options: &RemoteOptions,
    ) -> pa_vfs::Result<Route> {
        let slot = Arc::default();
        let plan = plan(lan, trust, options, &hooks(), Arc::clone(&slot));
        let result = plan.access.connect(&plan.target);
        self.learn(id, &slot);
        match result {
            Ok(route) => {
                remember(id, Some(Known::Live(route.clone())));
                Ok(route)
            }
            Err(e) => {
                remember(id, None);
                let why = match plan.problem {
                    Some(p) => format!("{e} ({})", p.code()),
                    None => e.to_string(),
                };
                Err(unavailable(format!("the server cannot be reached: {why}")))
            }
        }
    }

    /// The ways to the own servers from where this device is now, one per
    /// source that has one (SYNC-023): the sync service reaches its server
    /// away from home as the files do. A source without remote access gives
    /// its home address, not tried. Blocks: it uses the network.
    ///
    /// # Errors
    ///
    /// If the sources cannot be read.
    pub fn kinolune_ways(&self) -> Result<Vec<Route>> {
        let hooks = hooks();
        let mut ways = Vec::new();
        for source in self.list()? {
            if source.kind != SourceKind::Kinolune || !source.enabled {
                continue;
            }
            let Ok(trust) = crate::kinolune::trust(&source.uri, source.options.tls_pin.as_deref())
            else {
                continue;
            };
            let options = source.options.remote.clone().unwrap_or_default();
            if !options.effective().enabled {
                ways.push(Route::home(&source.uri, trust));
                continue;
            }
            let slot = Arc::default();
            let plan = plan(&source.uri, trust, &options, &hooks, Arc::clone(&slot));
            let result = plan.access.connect(&plan.target);
            self.learn(source.id, &slot);
            ways.extend(result);
        }
        Ok(ways)
    }

    /// Stores what a `/health` at home said, if it changed.
    fn learn(&self, id: i64, slot: &Mutex<Option<Option<ServerRemote>>>) {
        let Some(remote) = slot.lock().unwrap_or_else(PoisonError::into_inner).take() else {
            return;
        };
        let Ok(source) = self.get(id) else { return };
        let mut options = source.options;
        let mut current = options.remote.clone().unwrap_or_default();
        if !current.learn(remote) && options.remote.is_some() {
            return;
        }
        options.remote = Some(current);
        // A failed write only means it is learned again next time.
        let _ = self.update(
            id,
            SourceUpdate {
                options: Some(options),
                ..SourceUpdate::default()
            },
        );
    }

    /// Node ids of the own servers that use our relay (their `/health`
    /// said `relay_mode = kinolune-plus`): the app grants them our relay
    /// together with its own node (SUB-011). No network.
    ///
    /// # Errors
    ///
    /// If the sources cannot be read.
    pub fn plus_relay_nodes(&self) -> Result<Vec<String>> {
        let sources = self.list()?;
        Ok(plus_nodes(
            sources
                .iter()
                .filter(|s| s.kind == SourceKind::Kinolune)
                .filter_map(|s| s.options.remote.as_ref()),
        ))
    }

    fn remote_of(&self, id: i64) -> Result<(crate::Source, RemoteOptions)> {
        let source = self.get(id)?;
        if source.kind != SourceKind::Kinolune {
            return Err(Error::Invalid(format!(
                "source {id} is not a Kinolune server"
            )));
        }
        let options = source.options.remote.clone().unwrap_or_default();
        Ok((source, options))
    }

    /// Remote access of Kinolune source `id`: the settings, what the
    /// server said at home, the last route and what stands in the way.
    /// No network.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] if the source is not a Kinolune server.
    pub fn kinolune_remote(&self, id: i64) -> Result<RemoteStatus> {
        let (source, options) = self.remote_of(id)?;
        let trust = crate::kinolune::trust(&source.uri, source.options.tls_pin.as_deref())?;
        let problem = plan(&source.uri, trust, &options, &hooks(), Arc::default()).problem;
        Ok(RemoteStatus {
            route: options
                .effective()
                .enabled
                .then(|| current_route(id))
                .flatten(),
            options,
            problem,
        })
    }

    /// Changes the user's settings of remote access of Kinolune source
    /// `id`; what the server said is kept. The next connection chooses its
    /// route again.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] if the source is not a Kinolune server or an
    /// address is not usable.
    pub fn set_kinolune_remote(&self, id: i64, settings: RemoteSettings) -> Result<RemoteStatus> {
        let (source, current) = self.remote_of(id)?;
        let clean = |s: Option<String>| s.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty());
        let relay_url = clean(settings.relay_url);
        if let Some(url) = &relay_url
            && !(url.starts_with("https://") || url.starts_with("http://"))
        {
            return Err(Error::Invalid(format!("relay {url:?}: not an http(s) URL")));
        }
        let direct = clean(settings.direct)
            .map(|d| pa_remote::normalize_address(&d).map_err(|e| Error::Invalid(e.to_string())))
            .transpose()?;
        let mut options = source.options;
        let (enabled, relay) = if settings.auto {
            (false, RelayChoice::None)
        } else {
            (settings.enabled, settings.relay)
        };
        options.remote = Some(RemoteOptions {
            chosen: Some(!settings.auto),
            chosen_ms: Some(later(current.chosen_ms)),
            // Who opened the settings needs no line about them.
            told: true,
            enabled,
            relay,
            relay_url,
            direct,
            ..current
        });
        self.update(
            id,
            SourceUpdate {
                options: Some(options),
                ..SourceUpdate::default()
            },
        )?;
        remember(id, None);
        network_changed();
        self.kinolune_remote(id)
    }

    /// Checks remote access of Kinolune source `id` now: asks the server
    /// at home (and remembers its node id and relay), then, with the
    /// switch on, tries the ways in order. Blocks on the network (a few
    /// seconds per way that does not answer).
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] if the source is not a Kinolune server.
    pub fn check_kinolune_remote(&self, id: i64) -> Result<RemoteStatus> {
        let (source, options) = self.remote_of(id)?;
        let trust = crate::kinolune::trust(&source.uri, source.options.tls_pin.as_deref())?;
        let slot = Arc::default();
        let found = {
            let plan = plan(&source.uri, trust, &options, &hooks(), Arc::clone(&slot));
            plan.access.connect(&plan.target)
        };
        self.learn(id, &slot);
        let mut status = self.kinolune_remote(id)?;
        if status.options.effective().enabled {
            match found {
                Ok(route) => {
                    let info = RouteInfo::from(&route);
                    remember(id, Some(Known::Seen(info)));
                    status.route = Some(info);
                }
                Err(e) => {
                    remember(id, None);
                    status.route = None;
                    if status.problem.is_none() {
                        status.problem = Some(RemoteProblem::of(&e));
                    }
                }
            }
        }
        Ok(status)
    }
}

/// What the server did when the app told it about our relay.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct PlusConfirmed {
    /// Servers that use our relay now.
    pub told: u32,
    /// Servers on our relay that could not be told now (not at home, too
    /// old, remote access switched off there).
    pub missed: u32,
}

impl SourceManager {
    /// Whether the person still has to hear that this server is reachable
    /// from outside the home by default now. Only for a source from before
    /// where nobody chose anything, until [`remote_told`](Self::remote_told).
    /// No network.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] if the source is not a Kinolune server.
    pub fn remote_to_tell(&self, id: i64) -> Result<bool> {
        let (_, options) = self.remote_of(id)?;
        Ok(!options.is_chosen() && !options.told)
    }

    /// The person saw that line. Goes to the other devices with the source:
    /// one line for all of them.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] if the source is not a Kinolune server.
    pub fn remote_told(&self, id: i64) -> Result<()> {
        let (source, current) = self.remote_of(id)?;
        if current.told {
            return Ok(());
        }
        let chosen = Some(current.is_chosen());
        self.save_remote(
            source,
            RemoteOptions {
                told: true,
                chosen,
                ..current
            },
        )
    }

    fn save_remote(&self, source: crate::Source, remote: RemoteOptions) -> Result<()> {
        let id = source.id;
        let mut options = source.options;
        options.remote = Some(remote);
        self.update(
            id,
            SourceUpdate {
                options: Some(options),
                ..SourceUpdate::default()
            },
        )?;
        Ok(())
    }

    /// What the system of server `id` wants its owner to know (DIST-073).
    /// Blocks on the network.
    ///
    /// # Errors
    ///
    /// [`Error::Server`] with [`ErrorKind::PermissionDenied`] for anybody
    /// but an administrator.
    pub fn kinolune_system_notices(&self, id: i64) -> Result<Vec<pa_remote::admin::SystemNotice>> {
        self.kinolune(id)?
            .client()
            .system_notices()
            .map_err(|e| crate::kinolune::server_error(&e, None))
    }

    /// Access from outside the home as server `id` itself has it. `None`:
    /// the server is too old to be switched from the app. For its owner,
    /// signed in with the password. Blocks on the network.
    ///
    /// # Errors
    ///
    /// [`Error::Server`] with [`ErrorKind::PermissionDenied`] for anybody
    /// but the owner.
    pub fn kinolune_server_remote(&self, id: i64) -> Result<Option<RemoteServer>> {
        self.kinolune(id)?
            .client()
            .remote_settings()
            .map_err(|e| crate::kinolune::server_error(&e, None))
    }

    /// Switches it on the server; `None` stays. `relay` as in
    /// `Client::set_remote_settings`. Then learns what the server says.
    ///
    /// # Errors
    ///
    /// As [`kinolune_server_remote`](Self::kinolune_server_remote);
    /// [`Error::Invalid`] for a relay the server cannot use or a setting of
    /// its config file.
    pub fn set_kinolune_server_remote(
        &self,
        id: i64,
        enabled: Option<bool>,
        relay: Option<&str>,
    ) -> Result<Option<RemoteServer>> {
        let fs = self.kinolune(id)?;
        let set = fs
            .client()
            .set_remote_settings(enabled, relay)
            .map_err(|e| match e {
                pa_remote::Error::Status(409, _) => {
                    Error::Invalid("set in the server's config file".into())
                }
                pa_remote::Error::Status(400, m) => Error::Invalid(m),
                e => crate::kinolune::server_error(&e, None),
            })?;
        self.learn_from(id, fs.client());
        Ok(set)
    }

    /// Remembers what the server says about itself now.
    fn learn_from(&self, id: i64, client: &Client) {
        if let Ok(health) = client.health() {
            self.learn(id, &Mutex::new(Some(health.remote)));
        }
    }

    /// Makes the server follow the app (SRV-029): when remote access is on
    /// here, nobody ever chose anything on the server, and this is its
    /// owner's app, it is switched on there. What the owner or the config
    /// file said is never changed. `true` if the server was switched on.
    /// Blocks on the network; call it after adding a server and when the
    /// app comes to the front at home.
    ///
    /// # Errors
    ///
    /// If the server cannot be reached. An older server and somebody who is
    /// not its owner are not errors.
    pub fn kinolune_remote_follow(&self, id: i64) -> Result<bool> {
        let (_, options) = self.remote_of(id)?;
        if !options.effective().enabled {
            return Ok(false);
        }
        let now = match self.kinolune_server_remote(id) {
            Ok(Some(now)) => now,
            Ok(None) => return Ok(false),
            Err(Error::Server {
                kind: ErrorKind::PermissionDenied,
                ..
            }) => return Ok(false),
            Err(e) => return Err(e),
        };
        if now.enabled || now.enabled_from != SetBy::Default {
            return Ok(false);
        }
        Ok(self
            .set_kinolune_server_remote(id, Some(true), None)?
            .is_some_and(|s| s.enabled))
    }

    /// Kinolune sources that use our relay here and on the server.
    fn plus_sources(&self) -> Result<Vec<i64>> {
        Ok(self
            .list()?
            .into_iter()
            .filter(|s| s.kind == SourceKind::Kinolune && s.enabled)
            .filter(|s| {
                s.options.remote.as_ref().is_some_and(|r| {
                    let e = r.effective();
                    e.enabled
                        && e.relay == RelayChoice::Plus
                        && r.server.as_ref().is_some_and(|v| v.relay_mode == MODE_PLUS)
                })
            })
            .map(|s| s.id)
            .collect())
    }

    /// The account backend granted our relay to
    /// [`plus_relay_nodes`](Self::plus_relay_nodes): tells each of those
    /// servers, so that one that waited connects to the relay. Only over
    /// ways that work now; a server that is out of reach is told next time.
    /// Blocks on the network.
    ///
    /// # Errors
    ///
    /// If the sources cannot be read.
    pub fn confirm_plus_relay(&self) -> Result<PlusConfirmed> {
        let mut done = PlusConfirmed::default();
        for id in self.plus_sources()? {
            let told = self.kinolune(id).is_ok_and(|fs| {
                let told = fs.client().plus_relay_granted().unwrap_or(false);
                if told {
                    self.learn_from(id, fs.client());
                }
                told
            });
            if told {
                done.told += 1;
            } else {
                done.missed += 1;
            }
        }
        Ok(done)
    }

    /// The account has no Kinolune+ any more: tells the servers within
    /// reach. One that nobody else keeps leaves our relay. A server that is
    /// not told leaves by itself later. Blocks on the network.
    ///
    /// # Errors
    ///
    /// If the sources cannot be read.
    pub fn end_plus_relay(&self) -> Result<PlusConfirmed> {
        let mut done = PlusConfirmed::default();
        for id in self.plus_sources()? {
            let told = self.kinolune(id).is_ok_and(|fs| {
                let told = fs.client().plus_relay_ended().unwrap_or(false);
                if told {
                    self.learn_from(id, fs.client());
                }
                told
            });
            if told {
                done.told += 1;
            } else {
                done.missed += 1;
            }
        }
        Ok(done)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn learned(mode: &str, url: Option<&str>) -> RemoteOptions {
        RemoteOptions {
            enabled: true,
            server: Some(ServerRemoteInfo {
                node_id: "node".into(),
                relay_mode: mode.into(),
                relay_url: url.map(Into::into),
                relay_unavailable: None,
            }),
            ..RemoteOptions::default()
        }
    }

    fn problem(options: &RemoteOptions, hooks: &RemoteHooks) -> Option<RemoteProblem> {
        plan(
            "https://nas:8487",
            Trust::System,
            options,
            hooks,
            Arc::default(),
        )
        .problem
    }

    struct NoTunnel;
    impl Tunnel for NoTunnel {
        fn open(&self, _: &str, _: &Relay) -> std::result::Result<access::Opened, String> {
            Err("no".into())
        }
    }

    fn with_tunnel() -> RemoteHooks {
        RemoteHooks {
            tunnel: Some(Arc::new(NoTunnel)),
            our_relay: None,
        }
    }

    #[test]
    fn switched_off_only_the_home_network_is_used() {
        let o = RemoteOptions {
            chosen: Some(true),
            ..RemoteOptions::default()
        };
        let p = plan(
            "https://nas:8487",
            Trust::System,
            &o,
            &with_tunnel(),
            Arc::default(),
        );
        assert_eq!(p.problem, Some(RemoteProblem::Off));
        assert_eq!(p.access.usable(&p.target), [Transport::Lan]);
    }

    #[test]
    fn a_used_up_relay_is_not_a_server_that_does_not_answer() {
        let tried = |why: &str| {
            AccessError::Unreachable(vec![
                (Transport::Lan, "timed out".into()),
                (Transport::OurRelay, why.into()),
            ])
        };
        let limit = RemoteProblem::of(&tried("relay_limit_reached"));
        assert_eq!(limit, RemoteProblem::RelayLimitReached);
        assert_eq!(limit.code(), "relay_limit_reached");
        assert_eq!(limit.detail(), None);
        let full = RemoteProblem::of(&tried("relay_full"));
        assert_eq!(full, RemoteProblem::RelayFull);
        assert_eq!(full.code(), "relay_full");
        assert_eq!(RemoteProblem::of(&tried("timed out")).code(), "unreachable");
        // Another relay's words are not ours.
        let other =
            AccessError::Unreachable(vec![(Transport::Relay, "relay_limit_reached".into())]);
        assert_eq!(RemoteProblem::of(&other).code(), "unreachable");
        // The error of a source carries the code: the app reads it there.
        assert!(tried("relay_full").to_string().contains("relay_full"));
    }

    #[test]
    fn relay_choices_use_the_relay_the_server_has() {
        let hooks = with_tunnel();
        let mut o = learned("builtin", Some("http://home.example:3340"));
        o.relay = RelayChoice::Builtin;
        assert_eq!(problem(&o, &hooks), None);
        assert_eq!(
            relay_url(&o, RelayChoice::Builtin).as_deref(),
            Some("http://home.example:3340")
        );
        // The server runs no built-in relay.
        let mut o = learned("none", None);
        o.relay = RelayChoice::Builtin;
        assert_eq!(problem(&o, &hooks), Some(RemoteProblem::NoServerRelay));
        // The user's own relay wins over the server's.
        let mut o = learned("custom", Some("https://relay.server.example"));
        o.relay = RelayChoice::Custom;
        o.relay_url = Some("https://relay.mine.example".into());
        assert_eq!(
            relay_url(&o, RelayChoice::Custom).as_deref(),
            Some("https://relay.mine.example")
        );
        // No relay: the direct address only.
        let mut o = learned("builtin", Some("http://home.example:3340"));
        o.relay = RelayChoice::None;
        assert_eq!(problem(&o, &hooks), Some(RemoteProblem::NoPath));
        o.direct = Some("https://home.example:8487".into());
        assert_eq!(problem(&o, &hooks), None);
        let p = plan(
            "https://nas:8487",
            Trust::System,
            &o,
            &hooks,
            Arc::default(),
        );
        assert_eq!(
            p.access.usable(&p.target),
            [Transport::Lan, Transport::Direct]
        );
    }

    #[test]
    fn problems_say_what_is_missing() {
        let hooks = with_tunnel();
        let mut o = RemoteOptions {
            enabled: true,
            relay: RelayChoice::Builtin,
            ..RemoteOptions::default()
        };
        assert_eq!(problem(&o, &hooks), Some(RemoteProblem::NotLearned));
        o.server_off = true;
        assert_eq!(problem(&o, &hooks), Some(RemoteProblem::ServerOff));
        let mut o = learned("builtin", Some("http://home.example:3340"));
        o.relay = RelayChoice::Builtin;
        assert_eq!(
            problem(&o, &RemoteHooks::default()),
            Some(RemoteProblem::NoTunnel)
        );
    }

    #[test]
    fn our_relay_follows_the_subscription_of_the_facade() {
        struct Ours(bool);
        impl RemoteAccess for Ours {
            fn transport(&self) -> Transport {
                Transport::OurRelay
            }
            fn usable(&self, _: &Target) -> bool {
                self.0
            }
            fn connect(&self, _: &Target) -> std::result::Result<Route, String> {
                Err("test".into())
            }
        }
        let mut o = learned(MODE_PLUS, Some("https://relay.plus.example"));
        o.relay = RelayChoice::Plus;
        let factory = |allowed: bool| -> OurRelayFactory {
            Arc::new(move |_url| Arc::new(Ours(allowed)) as Arc<dyn RemoteAccess>)
        };
        let mut hooks = with_tunnel();
        hooks.our_relay = Some(factory(false));
        assert_eq!(problem(&o, &hooks), Some(RemoteProblem::PlusInactive));
        hooks.our_relay = Some(factory(true));
        assert_eq!(problem(&o, &hooks), None);
        let p = plan(
            "https://nas:8487",
            Trust::System,
            &o,
            &hooks,
            Arc::default(),
        );
        assert_eq!(
            p.access.usable(&p.target),
            [Transport::Lan, Transport::OurRelay]
        );
        // The server says its Kinolune+ is not active.
        o.server.as_mut().unwrap().relay_unavailable = Some("kinolune_plus_inactive".into());
        assert_eq!(problem(&o, &hooks), Some(RemoteProblem::PlusInactive));
        // A build without our relay.
        hooks.our_relay = None;
        let o = learned(MODE_PLUS, Some("https://relay.plus.example"));
        let o = RemoteOptions {
            relay: RelayChoice::Plus,
            ..o
        };
        assert_eq!(problem(&o, &hooks), Some(RemoteProblem::PlusInactive));
    }

    #[test]
    fn servers_on_our_relay_are_granted() {
        let mut a = learned(MODE_PLUS, Some("https://relay.plus.example"));
        a.server.as_mut().unwrap().node_id = "b-node".into();
        let mut b = learned(MODE_PLUS, None);
        b.server.as_mut().unwrap().node_id = "a-node".into();
        // The user's own relay and a server not seen at home yet: nothing.
        let c = learned("custom", Some("https://relay.mine.example"));
        let d = RemoteOptions::default();
        let same = a.clone();
        assert_eq!(
            plus_nodes([&a, &b, &c, &d, &same].into_iter()),
            ["a-node", "b-node"]
        );
    }

    #[test]
    fn learning_keeps_the_node_of_a_server_that_turned_it_off() {
        let mut o = RemoteOptions::default();
        let remote = ServerRemote {
            node_id: "node".into(),
            relay_mode: "builtin".into(),
            relay_url: Some("http://home.example:3340".into()),
            relay_unavailable: None,
        };
        assert!(o.learn(Some(remote.clone())));
        assert!(!o.learn(Some(remote)));
        assert!(o.learn(None));
        assert!(o.server_off);
        assert_eq!(o.server.as_ref().unwrap().node_id, "node");
        assert_eq!(o.settings_only().server, None);
    }

    #[test]
    fn options_round_trip_and_old_rows_read() {
        let o = learned("builtin", Some("http://home.example:3340"));
        let json = serde_json::to_string(&o).unwrap();
        assert_eq!(serde_json::from_str::<RemoteOptions>(&json).unwrap(), o);
        assert_eq!(
            serde_json::from_str::<RemoteOptions>("{}").unwrap(),
            RemoteOptions::default()
        );
        for c in [
            RelayChoice::None,
            RelayChoice::Builtin,
            RelayChoice::Custom,
            RelayChoice::Plus,
        ] {
            assert_eq!(RelayChoice::parse(c.as_str()).unwrap(), c);
        }
        assert!(RelayChoice::parse("n0").is_err());
    }
}
