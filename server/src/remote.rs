// SPDX-License-Identifier: MPL-2.0
//! Access from outside the home over iroh (SRV-013, ADR-NNNN).
//!
//! With remote access on the server runs an iroh endpoint next to
//! its TCP listener. The node id is the public half of a key kept in the
//! encrypted secrets file, so it stays the same across restarts; `/health`
//! shows it ([`crate::api::RemoteHealth`]) for the apps to remember at
//! home. Every QUIC stream an app opens carries one HTTPS connection: TLS
//! with the server's usual certificate (the app pins it as at home), then
//! the same router.
//!
//! A tunnelled request comes from the internet: its peer is
//! [`crate::http::tunnelled`] (neither loopback nor LAN), so whatever is
//! reserved to the machine itself or to the home network stays closed to
//! it. The `clients` policy of the TCP listener does not apply: turning
//! remote access on is the owner's explicit choice.
//!
//! Who decides (SRV-029, ADR-0262): `enabled` and `relay` each come from
//! the config file (or the environment), else from the owner's app
//! (`PUT /api/v1/remote`, kept in [`FILE`]), else nobody chose. Nobody
//! chose `enabled`: off. Nobody chose `relay`: the built-in relay where one
//! is configured, otherwise our relay — and then the server **waits**: it
//! shows its node id in `/health` and does nothing else, no iroh port and
//! no connection to us, until an app whose account may use our relay says
//! so (`POST /api/v1/remote/plus`), and stops again [`PLUS_KEPT_MS`] after
//! the last such word. So a server of somebody without Kinolune+ never
//! contacts our relay. Changes apply without a restart
//! ([`RemoteControl::apply`]).
//!
//! Relays (ADR-NNNN, owner's decision 2026-12-01, ADR-0136):
//! - `none`: no relay, direct paths only;
//! - `builtin`: the relay built into the server (`[remote.relay_server]`);
//! - a URL: the owner's own relay;
//! - `kinolune-plus`: our relay (`plus_relay_url`, SUB-011), resolved
//!   through [`PlusRelay`]. Our relay admits the node while a Kinolune+
//!   subscriber's app has granted its node id; without an address it
//!   behaves like `none` and `/health` says why.
//!
//! The first three are free forever. There is no "public relays of a third
//! party" choice and no address lookup through third-party DNS: nothing
//! here talks to infrastructure the owner did not configure. No UPnP: the
//! server never opens router ports by itself.

use std::collections::BTreeMap;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, State};
use axum::response::Json;
use pa_secrets::{SecretKey, SecretStore, SecretString};
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::sync::{mpsc, watch};
use tokio::task::JoinHandle;
use tokio_rustls::TlsAcceptor;
use utoipa::ToSchema;

use crate::api::{ApiError, RemoteHealth};
use crate::auth::{Auth, AuthError, Principal};
use crate::config::RemoteConfig;
use crate::http::PeerAddr;

/// Name of the node key in the secrets file.
const KEY_NAME: &str = "remote.iroh_key";

/// How long a TLS handshake over a tunnel may take.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(15);

/// Handshakes running at once.
const MAX_HANDSHAKES: usize = 64;

/// What the owner chose in the app, in the data directory. No secret in it.
pub(crate) const FILE: &str = "remote.json";

/// How long the server stays at our relay after an app last said that its
/// account may use it (30 days): longer than a grant of the relay, so that
/// the server still answers an owner on a journey; every use from there
/// counts again.
const PLUS_KEPT_MS: i64 = 30 * 24 * 3_600_000;

/// The same word again within this time is not written to the disk.
const PLUS_FRESH_MS: i64 = 3_600_000;

/// How often the server looks whether [`PLUS_KEPT_MS`] is over, and tries
/// again what could not start.
const RECHECK: Duration = Duration::from_secs(3_600);

/// How long the old endpoint may take to finish.
const STOP_TIMEOUT: Duration = Duration::from_secs(10);

/// The running endpoint, until [`Remote::serve`] takes it.
pub(crate) struct Remote {
    listener: pa_iroh::Listener,
    relay: Option<pa_iroh::relay::BuiltinRelay>,
    health: RemoteHealth,
}

/// `relay` of `[remote]` and `/health.remote.relay_mode`.
pub(crate) const MODE_NONE: &str = "none";
pub(crate) const MODE_BUILTIN: &str = "builtin";
pub(crate) const MODE_CUSTOM: &str = "custom";
pub(crate) const MODE_PLUS: &str = "kinolune-plus";

/// `/health.remote.relay_unavailable`: no address of our relay is set, so
/// `relay = "kinolune-plus"` runs as `none`.
pub(crate) const UNAVAILABLE_PLUS: &str = "kinolune_plus_inactive";

/// `/health.remote.relay_unavailable`: our relay is what the server would
/// use, but no app with Kinolune+ has asked for it (SRV-029). Nothing runs.
pub(crate) const WAITING_PLUS: &str = "kinolune_plus_waiting";

/// Our relay (Kinolune+, SUB-011) for `relay = "kinolune-plus"`.
///
/// The open-source server has no implementation: our relay and the check
/// of the subscription live with the Kinolune+ backend (private repo).
/// Whatever plugs in here is a paid seam of ADR-0136 §2 and is the only
/// place that may ask about the subscription; the free modes never call
/// it.
pub(crate) trait PlusRelay: Send + Sync {
    /// Our relay's URL while Kinolune+ is active on this server.
    ///
    /// # Errors
    ///
    /// A `relay_unavailable` code for `/health` otherwise.
    fn relay_url(&self) -> Result<String, &'static str>;
}

/// Our relay at the configured address (SUB-011). The server itself never
/// checks a subscription: our relay admits this node while a Kinolune+
/// subscriber's app has granted its node id (the app does it whenever it
/// sees the server use our relay), and refuses it otherwise.
pub(crate) struct ConfiguredPlusRelay(pub(crate) String);

impl PlusRelay for ConfiguredPlusRelay {
    fn relay_url(&self) -> Result<String, &'static str> {
        let url = self.0.trim();
        if url.is_empty() {
            Err(UNAVAILABLE_PLUS)
        } else {
            Ok(url.to_owned())
        }
    }
}

/// No address of our relay: `kinolune-plus` runs as `none`.
#[cfg(test)]
pub(crate) struct NoPlusRelay;

#[cfg(test)]
impl PlusRelay for NoPlusRelay {
    fn relay_url(&self) -> Result<String, &'static str> {
        Err(UNAVAILABLE_PLUS)
    }
}

/// The endpoint settings for `config`, with what `/health` reports.
struct Resolved {
    options: pa_iroh::Options,
    mode: &'static str,
    unavailable: Option<&'static str>,
}

fn options(
    config: &RemoteConfig,
    relay: &str,
    builtin: Option<&str>,
    plus: &dyn PlusRelay,
) -> Result<Resolved, String> {
    let mut unavailable = None;
    let (mode, relays) = match relay.trim() {
        "" | MODE_NONE => (MODE_NONE, pa_iroh::Relays::Disabled),
        MODE_BUILTIN => (
            MODE_BUILTIN,
            pa_iroh::Relays::Url(
                builtin
                    .ok_or("relay = \"builtin\" needs [remote.relay_server]")?
                    .to_owned(),
            ),
        ),
        MODE_PLUS => match plus.relay_url() {
            Ok(url) => (MODE_PLUS, pa_iroh::Relays::Url(url)),
            Err(why) => {
                unavailable = Some(why);
                (MODE_PLUS, pa_iroh::Relays::Disabled)
            }
        },
        url => {
            pa_iroh::parse_relay(url).map_err(|e| e.to_string())?;
            (MODE_CUSTOM, pa_iroh::Relays::Url(url.to_owned()))
        }
    };
    Ok(Resolved {
        options: pa_iroh::Options {
            relays,
            direct: config.direct,
            bind: (config.port != 0).then(|| SocketAddr::from(([0, 0, 0, 0], config.port))),
        },
        mode,
        unavailable,
    })
}

/// The node key from the secrets file, made on first use.
fn node_key(secrets: &dyn SecretStore) -> Result<pa_iroh::NodeKey, String> {
    let name = SecretKey::new(KEY_NAME).expect("a valid secret name");
    if let Some(stored) = secrets.get(&name).map_err(|e| e.to_string())? {
        let bytes = decode_hex(stored.expose()).ok_or("stored node key is damaged")?;
        return Ok(pa_iroh::NodeKey::from_bytes(&bytes));
    }
    let key = pa_iroh::NodeKey::generate();
    secrets
        .set(&name, &SecretString::new(encode_hex(&key.to_bytes())))
        .map_err(|e| e.to_string())?;
    Ok(key)
}

fn encode_hex(bytes: &[u8; 32]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn decode_hex(text: &str) -> Option<[u8; 32]> {
    let text = text.trim();
    if text.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, byte) in out.iter_mut().enumerate() {
        *byte = u8::from_str_radix(text.get(2 * i..2 * i + 2)?, 16).ok()?;
    }
    Some(out)
}

impl Remote {
    /// Starts the endpoint with `relay` ([`Settings::relay`]).
    async fn start(
        config: &RemoteConfig,
        relay_choice: &str,
        secrets: Arc<dyn SecretStore>,
        plus: &dyn PlusRelay,
    ) -> Result<Self, String> {
        let key = tokio::task::spawn_blocking(move || node_key(secrets.as_ref()))
            .await
            .map_err(|e| e.to_string())??;
        let relay = match &config.relay_server {
            Some(relay) => {
                let started = match &relay.url {
                    Some(url) => pa_iroh::relay::BuiltinRelay::spawn(relay.listen, url).await,
                    None => {
                        let listener = std::net::TcpListener::bind(relay.listen)
                            .map_err(|e| format!("relay {}: {e}", relay.listen))?;
                        let url = format!(
                            "http://{}",
                            listener.local_addr().map_err(|e| e.to_string())?
                        );
                        pa_iroh::relay::BuiltinRelay::from_listener(listener, &url).await
                    }
                };
                Some(started.map_err(|e| e.to_string())?)
            }
            None => None,
        };
        let Resolved {
            options,
            mode,
            unavailable,
        } = options(
            config,
            relay_choice,
            relay.as_ref().map(pa_iroh::relay::BuiltinRelay::url),
            plus,
        )?;
        if let Some(why) = unavailable {
            tracing::warn!(
                why,
                "relay = \"kinolune-plus\" without plus_relay_url: direct paths only"
            );
        }
        let relay_url = match &options.relays {
            pa_iroh::Relays::Url(url) => Some(url.clone()),
            _ => None,
        };
        let listener = pa_iroh::Listener::bind(&key, &options)
            .await
            .map_err(|e| e.to_string())?;
        let node_id = listener.node_id();
        tracing::info!(
            node = %node_id,
            relay_mode = mode,
            relay = relay_url.as_deref().unwrap_or("none"),
            builtin_relay = relay.as_ref().map(pa_iroh::relay::BuiltinRelay::url),
            "remote access over iroh ready"
        );
        Ok(Self {
            listener,
            relay,
            health: RemoteHealth {
                node_id,
                relay_mode: mode.to_owned(),
                relay_url,
                relay_unavailable: unavailable.map(str::to_owned),
                relay_refused: None,
            },
        })
    }

    /// Serves `app` over the tunnel until `stop` turns true, then closes
    /// the endpoint and the built-in relay.
    pub(crate) fn serve(
        self,
        tls: Option<Arc<rustls::ServerConfig>>,
        app: axum::Router,
        stop: watch::Receiver<bool>,
    ) -> JoinHandle<()> {
        let Self {
            mut listener,
            relay,
            ..
        } = self;
        let (tx, ready) = mpsc::channel::<(Box<dyn Io>, SocketAddr)>(MAX_HANDSHAKES);
        let mut accept_stop = stop.clone();
        let accept = tokio::spawn(async move {
            let acceptor = tls.map(TlsAcceptor::from);
            let permits = Arc::new(tokio::sync::Semaphore::new(MAX_HANDSHAKES));
            loop {
                let (stream, node) = tokio::select! {
                    _ = accept_stop.wait_for(|s| *s) => break,
                    stream = listener.accept_from() => match stream {
                        Some(stream) => stream,
                        None => break,
                    },
                };
                let peer = crate::http::tunnelled(&node);
                let Some(acceptor) = acceptor.clone() else {
                    if tx.send((Box::new(stream), peer)).await.is_err() {
                        break;
                    }
                    continue;
                };
                let Ok(permit) = Arc::clone(&permits).acquire_owned().await else {
                    break;
                };
                let tx = tx.clone();
                tokio::spawn(async move {
                    let _permit = permit;
                    match tokio::time::timeout(HANDSHAKE_TIMEOUT, acceptor.accept(stream)).await {
                        Ok(Ok(tls)) => {
                            let _ = tx.send((Box::new(tls), peer)).await;
                        }
                        Ok(Err(e)) => tracing::debug!(error = %e, "remote: TLS handshake failed"),
                        Err(_) => tracing::debug!("remote: TLS handshake timed out"),
                    }
                });
            }
            listener.close().await;
            if let Some(relay) = relay {
                relay.shutdown().await;
            }
        });
        let mut serve_stop = stop;
        tokio::spawn(async move {
            let served = axum::serve(
                Tunnelled { ready },
                app.into_make_service_with_connect_info::<crate::http::PeerAddr>(),
            )
            .with_graceful_shutdown(async move {
                let _ = serve_stop.wait_for(|s| *s).await;
            })
            .await;
            if let Err(e) = served {
                tracing::warn!(error = %e, "remote: serve failed");
            }
            let _ = accept.await;
        })
    }
}

/// A tunnelled connection, with or without TLS.
pub(crate) trait Io: AsyncRead + AsyncWrite + Unpin + Send + 'static {}

impl<T: AsyncRead + AsyncWrite + Unpin + Send + 'static> Io for T {}

/// The tunnel's connections for `axum::serve`; every peer is
/// [`crate::http::tunnelled`].
pub(crate) struct Tunnelled {
    ready: mpsc::Receiver<(Box<dyn Io>, SocketAddr)>,
}

impl axum::serve::Listener for Tunnelled {
    type Io = Box<dyn Io>;
    type Addr = SocketAddr;

    async fn accept(&mut self) -> (Self::Io, Self::Addr) {
        match self.ready.recv().await {
            Some(accepted) => accepted,
            // The endpoint is closed (shutdown): nothing more will come.
            None => std::future::pending().await,
        }
    }

    fn local_addr(&self) -> std::io::Result<Self::Addr> {
        Ok(crate::http::RELAYED)
    }
}

/// Where a setting of remote access comes from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum SetBy {
    /// The config file or the environment: read-only in the app.
    Config,
    /// The owner, in the app.
    Owner,
    /// Nobody chose.
    Default,
}

/// What remote access does now.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum RemoteState {
    /// Off.
    Off,
    /// On, but our relay is the way and no app with Kinolune+ has asked for
    /// it yet: the server contacts nobody.
    Waiting,
    /// The endpoint runs.
    Running,
    /// It could not start ([`RemoteSettings::error`]); tried again later.
    Failed,
}

/// `GET /api/v1/remote`: access from outside the home and who set it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct RemoteSettings {
    pub enabled: bool,
    /// Who set `enabled`. `default`: nobody, and it is off.
    pub enabled_from: SetBy,
    /// `none`, `builtin`, `custom` or `kinolune-plus`.
    pub relay: String,
    /// The owner's own relay with `custom`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub relay_url: Option<String>,
    /// Who set `relay`.
    pub relay_from: SetBy,
    /// The server has a built-in relay to choose (`[remote.relay_server]`).
    pub builtin_available: bool,
    pub state: RemoteState,
    /// Why the endpoint did not start, for the log.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    /// Connections from the internet to the server's own address are let in
    /// (`clients = "any"`): without it a port forward or DDNS address does
    /// not work.
    pub internet_clients: bool,
    /// The accounts whose apps said that they have Kinolune+: because of
    /// them the server uses our relay.
    pub plus_users: Vec<String>,
}

/// `PUT /api/v1/remote`: absent fields stay as they are.
#[derive(Debug, Clone, Default, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RemoteChange {
    #[serde(default)]
    pub enabled: Option<bool>,
    /// `none`, `builtin`, `kinolune-plus`, the URL of the owner's own relay,
    /// or `auto` to take the choice back.
    #[serde(default)]
    pub relay: Option<String>,
}

/// `POST` and `DELETE /api/v1/remote/plus`: what the server does with it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct PlusRelayState {
    pub state: RemoteState,
}

/// Contents of [`FILE`].
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
struct Saved {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    enabled: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    relay: Option<String>,
    /// Who said that our relay may be used, and when (Unix ms). By account:
    /// somebody without Kinolune+ does not switch it off for the others.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    plus: BTreeMap<String, i64>,
}

impl Saved {
    /// A file that is there but cannot be read counts as the owner's "off":
    /// it may have said so, and "nobody chose" would let an app switch
    /// remote access on by itself.
    fn load(path: &Path) -> Self {
        match std::fs::read(path) {
            Ok(bytes) => serde_json::from_slice(&bytes).unwrap_or_else(|e| {
                tracing::warn!(error = %e, "remote access: the owner's choice is damaged; off");
                Self::unreadable()
            }),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Self::default(),
            Err(e) => {
                tracing::warn!(error = %e, "remote access: the owner's choice cannot be read; off");
                Self::unreadable()
            }
        }
    }

    fn unreadable() -> Self {
        Self {
            enabled: Some(false),
            ..Self::default()
        }
    }

    fn save(&self, path: &Path) -> std::io::Result<()> {
        use std::io::Write as _;
        let tmp = path.with_extension("tmp");
        let mut file = std::fs::File::create(&tmp)?;
        file.write_all(&serde_json::to_vec(self)?)?;
        file.sync_all()?;
        std::fs::rename(&tmp, path)
    }
}

/// The settings that count, and who set them.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Settings {
    enabled: (bool, SetBy),
    /// `none`, `builtin`, `kinolune-plus` or a URL.
    relay: (String, SetBy),
}

impl Settings {
    fn of(config: &RemoteConfig, saved: &Saved) -> Self {
        let enabled = match (config.enabled, saved.enabled) {
            (Some(on), _) => (on, SetBy::Config),
            (None, Some(on)) => (on, SetBy::Owner),
            (None, None) => (false, SetBy::Default),
        };
        let relay = match (&config.relay, &saved.relay) {
            (Some(relay), _) => (known_relay(relay), SetBy::Config),
            (None, Some(relay)) => (known_relay(relay), SetBy::Owner),
            // The owner's own relay is a free way: it comes first.
            (None, None) if config.relay_server.is_some() => {
                (MODE_BUILTIN.to_owned(), SetBy::Default)
            }
            (None, None) => (MODE_PLUS.to_owned(), SetBy::Default),
        };
        Self { enabled, relay }
    }

    fn plan(&self, saved: &Saved, now_ms: i64) -> Plan {
        if !self.enabled.0 {
            return Plan::Off;
        }
        // Both written in the file: the owner's explicit order (SRV-013).
        // Switched on by an app alone it waits for the grant.
        let asked = (self.relay.1 == SetBy::Config && self.enabled.1 == SetBy::Config)
            || saved
                .plus
                .values()
                .any(|at| now_ms.saturating_sub(*at) < PLUS_KEPT_MS);
        if self.relay.0 == MODE_PLUS && !asked {
            return Plan::Waiting;
        }
        Plan::Run(self.relay.0.clone())
    }
}

fn known_relay(relay: &str) -> String {
    match relay.trim() {
        "" => MODE_NONE.to_owned(),
        relay => relay.to_owned(),
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Plan {
    Off,
    Waiting,
    /// The endpoint with this relay.
    Run(String),
}

/// What `/health` says; empty while remote access is off.
#[derive(Default)]
struct Shown {
    health: Option<RemoteHealth>,
    gate: Option<Arc<pa_iroh::Gate>>,
    error: Option<String>,
}

impl Shown {
    fn current(&self) -> Option<RemoteHealth> {
        Some(RemoteHealth {
            relay_refused: self
                .gate
                .as_ref()
                .and_then(|g| g.refused())
                .map(|why| why.code().to_owned()),
            ..self.health.clone()?
        })
    }
}

/// What the endpoint serves, once the server runs.
struct Context {
    tls: Option<Arc<rustls::ServerConfig>>,
    app: axum::Router,
}

/// What runs now.
#[derive(Default)]
struct Run {
    /// What was applied last; `None`: nothing yet, or it did not start.
    plan: Option<Plan>,
    /// Started and not served yet: the server does not run.
    ready: Option<Remote>,
    serving: Option<(watch::Sender<bool>, JoinHandle<()>)>,
    context: Option<Context>,
    closed: bool,
}

impl Run {
    async fn stop(&mut self) {
        // Never served: dropped with its sockets.
        if let Some(remote) = self.ready.take() {
            remote.listener.close().await;
            if let Some(relay) = remote.relay {
                relay.shutdown().await;
            }
        }
        if let Some((stop, mut task)) = self.serving.take() {
            stop.send_replace(true);
            if tokio::time::timeout(STOP_TIMEOUT, &mut task).await.is_err() {
                task.abort();
            }
        }
    }

    /// Serves what is started, if the server runs already.
    fn serve(&mut self) {
        let Some(context) = &self.context else { return };
        if let Some(remote) = self.ready.take() {
            let (stop, stopped) = watch::channel(false);
            let task = remote.serve(context.tls.clone(), context.app.clone(), stopped);
            self.serving = Some((stop, task));
        }
    }
}

struct Inner {
    config: RemoteConfig,
    path: PathBuf,
    secrets: Arc<dyn SecretStore>,
    plus: Box<dyn PlusRelay>,
    internet_clients: bool,
    saved: Mutex<Saved>,
    shown: Mutex<Shown>,
    run: tokio::sync::Mutex<Run>,
}

/// Remote access of this server, switched at run time; cheap to clone.
#[derive(Clone)]
pub(crate) struct RemoteControl(Arc<Inner>);

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

impl RemoteControl {
    /// Reads what the owner chose. Nothing starts before [`Self::apply`].
    pub(crate) fn open(
        config: &RemoteConfig,
        data_dir: &Path,
        secrets: Arc<dyn SecretStore>,
        plus: Box<dyn PlusRelay>,
        internet_clients: bool,
    ) -> Self {
        let path = data_dir.join(FILE);
        Self(Arc::new(Inner {
            config: config.clone(),
            saved: Mutex::new(Saved::load(&path)),
            path,
            secrets,
            plus,
            internet_clients,
            shown: Mutex::default(),
            run: tokio::sync::Mutex::default(),
        }))
    }

    /// What `/health` says now.
    pub(crate) fn current(&self) -> Option<RemoteHealth> {
        lock(&self.0.shown).current()
    }

    fn plan(&self) -> Plan {
        let saved = lock(&self.0.saved);
        Settings::of(&self.0.config, &saved).plan(&saved, crate::sync::now_ms())
    }

    /// Makes what runs match the settings. Does nothing when it already
    /// does: a film on its way is not interrupted by the same choice.
    pub(crate) async fn apply(&self) {
        let mut run = self.0.run.lock().await;
        let plan = self.plan();
        if run.closed || run.plan.as_ref() == Some(&plan) {
            return;
        }
        run.stop().await;
        let shown = match &plan {
            Plan::Off => Shown::default(),
            Plan::Waiting => match self.node_id().await {
                Ok(node_id) => Shown {
                    health: Some(RemoteHealth {
                        node_id,
                        relay_mode: MODE_PLUS.to_owned(),
                        relay_url: None,
                        relay_unavailable: Some(WAITING_PLUS.to_owned()),
                        relay_refused: None,
                    }),
                    ..Shown::default()
                },
                Err(error) => Shown {
                    error: Some(error),
                    ..Shown::default()
                },
            },
            Plan::Run(relay) => {
                let secrets = Arc::clone(&self.0.secrets);
                match Remote::start(&self.0.config, relay, secrets, self.0.plus.as_ref()).await {
                    Ok(remote) => {
                        let shown = Shown {
                            health: Some(remote.health.clone()),
                            gate: Some(remote.listener.gate()),
                            error: None,
                        };
                        run.ready = Some(remote);
                        shown
                    }
                    Err(error) => Shown {
                        error: Some(error),
                        ..Shown::default()
                    },
                }
            }
        };
        if let Some(error) = &shown.error {
            // The home network is served all the same.
            tracing::warn!(error, "remote access is not available");
        }
        run.plan = shown.error.is_none().then_some(plan);
        *lock(&self.0.shown) = shown;
        run.serve();
    }

    async fn node_id(&self) -> Result<String, String> {
        let secrets = Arc::clone(&self.0.secrets);
        tokio::task::spawn_blocking(move || node_key(secrets.as_ref()))
            .await
            .map_err(|e| e.to_string())?
            .map(|key| key.node_id())
    }

    /// The server runs: `app` is served over the tunnel from now on. The
    /// task looks again every [`RECHECK`]; abort it at the end.
    pub(crate) async fn run(
        &self,
        tls: Option<Arc<rustls::ServerConfig>>,
        app: axum::Router,
    ) -> JoinHandle<()> {
        {
            let mut run = self.0.run.lock().await;
            run.context = Some(Context { tls, app });
            run.serve();
        }
        let control = self.clone();
        tokio::spawn(async move {
            loop {
                tokio::time::sleep(RECHECK).await;
                control.apply().await;
            }
        })
    }

    /// Stops for good and lets go of the router (it holds this control).
    pub(crate) async fn close(&self) {
        let mut run = self.0.run.lock().await;
        run.closed = true;
        run.context = None;
        run.stop().await;
    }

    pub(crate) fn settings(&self) -> RemoteSettings {
        let Settings { enabled, relay } = {
            let saved = lock(&self.0.saved);
            Settings::of(&self.0.config, &saved)
        };
        let (mode, url) = match relay.0.as_str() {
            MODE_NONE | MODE_BUILTIN | MODE_PLUS => (relay.0, None),
            _ => (MODE_CUSTOM.to_owned(), Some(relay.0)),
        };
        RemoteSettings {
            enabled: enabled.0,
            enabled_from: enabled.1,
            relay: mode,
            relay_url: url,
            relay_from: relay.1,
            builtin_available: self.0.config.relay_server.is_some(),
            state: self.state(),
            error: lock(&self.0.shown).error.clone(),
            internet_clients: self.0.internet_clients,
            plus_users: Vec::new(),
        }
    }

    /// [`Self::settings`] with the names of [`RemoteSettings::plus_users`].
    async fn settings_for_owner(&self, auth: &Auth) -> Result<RemoteSettings, AuthError> {
        let now = crate::sync::now_ms();
        let ids: Vec<String> = lock(&self.0.saved)
            .plus
            .iter()
            .filter(|(_, at)| now.saturating_sub(**at) < PLUS_KEPT_MS)
            .map(|(id, _)| id.clone())
            .collect();
        let mut settings = self.settings();
        for id in ids {
            if let Some(user) = auth.user(id).await? {
                settings.plus_users.push(user.name);
            }
        }
        Ok(settings)
    }

    fn state(&self) -> RemoteState {
        match self.plan() {
            Plan::Off => RemoteState::Off,
            _ if lock(&self.0.shown).error.is_some() => RemoteState::Failed,
            Plan::Waiting => RemoteState::Waiting,
            Plan::Run(_) => RemoteState::Running,
        }
    }

    /// Changes what the owner chose and saves it. Blocking.
    fn choose(&self, change: &RemoteChange) -> Result<(), AuthError> {
        const FIXED: AuthError =
            AuthError::Conflict("remote access is set in the server's config file");
        let mut saved = lock(&self.0.saved);
        let mut next = saved.clone();
        if let Some(on) = change.enabled {
            match self.0.config.enabled {
                Some(fixed) if fixed != on => return Err(FIXED),
                Some(_) => {}
                None => next.enabled = Some(on),
            }
        }
        if let Some(relay) = change.relay.as_deref().map(str::trim) {
            let relay = match relay {
                "auto" => None,
                MODE_NONE | MODE_PLUS => Some(relay.to_owned()),
                MODE_BUILTIN if self.0.config.relay_server.is_some() => Some(relay.to_owned()),
                MODE_BUILTIN => {
                    return Err(AuthError::Invalid(
                        "the server has no built-in relay ([remote.relay_server])".into(),
                    ));
                }
                url => {
                    pa_iroh::parse_relay(url).map_err(|e| AuthError::Invalid(e.to_string()))?;
                    Some(url.to_owned())
                }
            };
            match &self.0.config.relay {
                Some(fixed) if relay.as_ref() != Some(&known_relay(fixed)) => return Err(FIXED),
                Some(_) => {}
                None => next.relay = relay,
            }
        }
        self.keep(&mut saved, next)
    }

    fn keep(&self, saved: &mut Saved, next: Saved) -> Result<(), AuthError> {
        if *saved != next {
            next.save(&self.0.path)
                .map_err(|e| AuthError::Internal(format!("remote access not saved: {e}")))?;
            *saved = next;
        }
        Ok(())
    }

    /// `user`'s app got our relay for this server. Blocking.
    fn plus_granted(&self, user: &str, now_ms: i64) -> Result<(), AuthError> {
        let mut saved = lock(&self.0.saved);
        let settings = Settings::of(&self.0.config, &saved);
        if !settings.enabled.0 {
            return Err(AuthError::Conflict("remote access is off"));
        }
        if settings.relay.0 != MODE_PLUS {
            return Err(AuthError::Conflict("the server uses another relay"));
        }
        let mut next = saved.clone();
        next.plus
            .retain(|_, at| now_ms.saturating_sub(*at) < PLUS_KEPT_MS);
        let fresh = next
            .plus
            .get(user)
            .is_some_and(|at| (0..PLUS_FRESH_MS).contains(&now_ms.saturating_sub(*at)));
        if !fresh {
            next.plus.insert(user.to_owned(), now_ms);
        }
        self.keep(&mut saved, next)
    }

    /// `user` has no Kinolune+ any more. Blocking.
    fn plus_ended(&self, user: &str) -> Result<(), AuthError> {
        let mut saved = lock(&self.0.saved);
        let mut next = saved.clone();
        next.plus.remove(user);
        self.keep(&mut saved, next)
    }

    /// Changes the settings with `f` and applies them. A caller that came
    /// through the tunnel (or a proxy) gets its answer first: the change may
    /// close the very connection it waits on.
    async fn change(
        &self,
        peer: SocketAddr,
        f: impl FnOnce(&Self) -> Result<(), AuthError> + Send + 'static,
    ) -> Result<(), AuthError> {
        let control = self.clone();
        tokio::task::spawn_blocking(move || f(&control))
            .await
            .map_err(|e| AuthError::Internal(e.to_string()))??;
        let control = self.clone();
        let tunnelled = crate::http::from_elsewhere(peer);
        // A task of its own: a caller that goes away does not leave it half
        // done.
        let applied = tokio::spawn(async move {
            if tunnelled {
                tokio::time::sleep(Duration::from_secs(1)).await;
            }
            control.apply().await;
        });
        if !tunnelled {
            let _ = applied.await;
        }
        Ok(())
    }
}

// --- handlers --------------------------------------------------------------------

type Who = Option<Extension<Principal>>;

fn parse<T: serde::de::DeserializeOwned>(body: &Bytes) -> Result<T, AuthError> {
    serde_json::from_slice(body).map_err(|e| AuthError::Invalid(format!("request body: {e}")))
}

/// Access from outside the home: the settings and who set them.
///
/// For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/remote",
    tag = "remote",
    operation_id = "remoteSettings",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The settings", body = RemoteSettings),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn get_remote(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<RemoteControl>,
    who: Who,
) -> Result<Json<RemoteSettings>, AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())?;
    Ok(Json(control.settings_for_owner(&auth).await?))
}

/// Changes access from outside the home, without a restart.
///
/// What the owner switched off stays off, also after an update of the
/// server. A setting of the config file cannot be changed here. For
/// administrators.
#[utoipa::path(
    put,
    path = "/api/v1/remote",
    tag = "remote",
    operation_id = "setRemoteSettings",
    request_body = RemoteChange,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Changed", body = RemoteSettings),
        (status = 400, description = "Not a relay the server can use", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 409, description = "Set in the config file", body = ApiError),
    )
)]
pub(crate) async fn set_remote(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<RemoteControl>,
    who: Who,
    body: Bytes,
) -> Result<Json<RemoteSettings>, AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())?;
    let change: RemoteChange = parse(&body)?;
    control.change(peer, move |c| c.choose(&change)).await?;
    Ok(Json(control.settings_for_owner(&auth).await?))
}

/// Says that our relay (Kinolune+) admits this server now.
///
/// The app of a subscriber calls it after the account backend granted the
/// relay to this server's node id. A server that waited connects to our
/// relay from then on, for 30 days after the last call. The address of the
/// relay is the server's own setting, never part of the request. For any
/// signed-in user.
#[utoipa::path(
    post,
    path = "/api/v1/remote/plus",
    tag = "remote",
    operation_id = "plusRelayGranted",
    security(("bearer" = [])),
    responses(
        (status = 200, description = "Noted", body = PlusRelayState),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a user", body = ApiError),
        (status = 409, description = "Remote access is off, or uses another relay", body = ApiError),
    )
)]
pub(crate) async fn plus_granted(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(control): State<RemoteControl>,
    who: Who,
) -> Result<Json<PlusRelayState>, AuthError> {
    let user = crate::media::user(who)?.user_id.unwrap_or_default();
    control
        .change(peer, move |c| c.plus_granted(&user, crate::sync::now_ms()))
        .await?;
    Ok(Json(PlusRelayState {
        state: control.state(),
    }))
}

/// Says that the caller has no Kinolune+ any more.
///
/// The server leaves our relay unless another user of it still has
/// Kinolune+. For any signed-in user.
#[utoipa::path(
    delete,
    path = "/api/v1/remote/plus",
    tag = "remote",
    operation_id = "plusRelayEnded",
    security(("bearer" = [])),
    responses(
        (status = 200, description = "Noted", body = PlusRelayState),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a user", body = ApiError),
    )
)]
pub(crate) async fn plus_ended(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(control): State<RemoteControl>,
    who: Who,
) -> Result<Json<PlusRelayState>, AuthError> {
    let user = crate::media::user(who)?.user_id.unwrap_or_default();
    control.change(peer, move |c| c.plus_ended(&user)).await?;
    Ok(Json(PlusRelayState {
        state: control.state(),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hex_round_trip() {
        let bytes: [u8; 32] = std::array::from_fn(|i| (i * 7) as u8);
        assert_eq!(decode_hex(&encode_hex(&bytes)), Some(bytes));
        assert_eq!(decode_hex("zz"), None);
        assert_eq!(decode_hex(&"g".repeat(64)), None);
    }

    #[test]
    fn the_node_key_is_kept() {
        let secrets = pa_secrets::MemoryStore::new();
        let first = node_key(&secrets).unwrap();
        let second = node_key(&secrets).unwrap();
        assert_eq!(first.node_id(), second.node_id());
    }

    /// The owner may have switched it off: a file that cannot be read must
    /// not become "nobody chose", which an app may switch on.
    #[test]
    fn a_damaged_choice_stays_off() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        let of = |path: &Path| Settings::of(&RemoteConfig::default(), &Saved::load(path)).enabled;
        assert_eq!(of(&path), (false, SetBy::Default));
        std::fs::write(&path, b"{\"enabled\":fal").unwrap();
        assert_eq!(of(&path), (false, SetBy::Owner));
    }

    #[test]
    fn every_node_has_its_own_address() {
        let (a, b) = ([1u8; 32], [2u8; 32]);
        let (a, b) = (crate::http::tunnelled(&a), crate::http::tunnelled(&b));
        assert_ne!(a.ip(), b.ip());
        for peer in [a, b, crate::http::RELAYED] {
            assert!(crate::http::from_elsewhere(peer));
            assert!(!crate::net::is_lan(peer.ip()));
        }
        assert!(!crate::http::from_elsewhere(([192, 168, 1, 5], 1).into()));
    }

    struct ActivePlus;

    impl PlusRelay for ActivePlus {
        fn relay_url(&self) -> Result<String, &'static str> {
            Ok("https://relay.plus.example.net".into())
        }
    }

    fn relays(config: &RemoteConfig, builtin: Option<&str>) -> Result<pa_iroh::Relays, String> {
        let relay = config.relay.as_deref().unwrap_or(MODE_NONE);
        options(config, relay, builtin, &NoPlusRelay).map(|r| r.options.relays)
    }

    #[test]
    fn relay_choices() {
        // Nothing is written by default.
        let mut config = RemoteConfig::default();
        assert_eq!((config.enabled, config.relay.as_deref()), (None, None));
        let resolved = options(&config, MODE_NONE, None, &NoPlusRelay).unwrap();
        assert_eq!(resolved.options.relays, pa_iroh::Relays::Disabled);
        assert_eq!(resolved.mode, MODE_NONE);
        assert_eq!(resolved.unavailable, None);
        // The old public default is gone: "default" is a bad relay URL now.
        config.relay = Some("default".into());
        assert!(relays(&config, None).is_err());
        config.relay = Some("builtin".into());
        assert!(relays(&config, None).is_err());
        assert_eq!(
            relays(&config, Some("http://media.example.net:3340")).unwrap(),
            pa_iroh::Relays::Url("http://media.example.net:3340".into())
        );
        config.relay = Some("https://relay.example.net".into());
        assert_eq!(
            relays(&config, None).unwrap(),
            pa_iroh::Relays::Url("https://relay.example.net".into())
        );
        assert_eq!(
            options(&config, "https://relay.example.net", None, &NoPlusRelay)
                .unwrap()
                .mode,
            MODE_CUSTOM
        );
        config.relay = Some("ftp://nope".into());
        assert!(relays(&config, None).is_err());
    }

    #[test]
    fn health_says_that_the_relay_is_used_up_only_while_it_is() {
        let gate = Arc::<pa_iroh::Gate>::default();
        let health = RemoteHealth {
            node_id: "node".into(),
            relay_mode: MODE_PLUS.into(),
            relay_url: Some("https://relay.example.net".into()),
            relay_unavailable: None,
            relay_refused: None,
        };
        let info = Shown {
            health: Some(health.clone()),
            gate: Some(Arc::clone(&gate)),
            error: None,
        };
        assert_eq!(info.current(), Some(health.clone()));
        gate.refuse(pa_iroh::Refusal::Full, pa_iroh::PAUSE);
        let seen = info.current().unwrap();
        assert_eq!(seen.relay_refused.as_deref(), Some("relay_full"));
        // The app still learns the relay: it is used again later.
        assert_eq!(seen.relay_url, health.relay_url);
        assert_eq!(seen.relay_unavailable, None);
        gate.admit();
        assert_eq!(info.current(), Some(health));
    }

    #[test]
    fn our_relay_comes_from_the_settings() {
        let config = RemoteConfig {
            relay: Some(MODE_PLUS.into()),
            ..RemoteConfig::default()
        };
        let ours = ConfiguredPlusRelay(config.plus_relay_url.clone());
        let resolved = options(&config, MODE_PLUS, None, &ours).unwrap();
        assert_eq!(
            resolved.options.relays,
            pa_iroh::Relays::Url(crate::config::DEFAULT_PLUS_RELAY_URL.into())
        );
        assert_eq!(resolved.unavailable, None);
        let none = ConfiguredPlusRelay("  ".into());
        let resolved = options(&config, MODE_PLUS, None, &none).unwrap();
        assert_eq!(resolved.options.relays, pa_iroh::Relays::Disabled);
        assert_eq!(resolved.unavailable, Some(UNAVAILABLE_PLUS));
    }

    #[test]
    fn kinolune_plus_without_a_subscription_is_direct_only() {
        let config = RemoteConfig {
            relay: Some(MODE_PLUS.into()),
            ..RemoteConfig::default()
        };
        let resolved = options(&config, MODE_PLUS, None, &NoPlusRelay).unwrap();
        assert_eq!(resolved.options.relays, pa_iroh::Relays::Disabled);
        assert_eq!(resolved.mode, MODE_PLUS);
        assert_eq!(resolved.unavailable, Some(UNAVAILABLE_PLUS));
        let resolved = options(&config, MODE_PLUS, None, &ActivePlus).unwrap();
        assert_eq!(
            resolved.options.relays,
            pa_iroh::Relays::Url("https://relay.plus.example.net".into())
        );
        assert_eq!(resolved.unavailable, None);
    }
}
