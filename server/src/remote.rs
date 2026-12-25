// SPDX-License-Identifier: MPL-2.0
//! Access from outside the home over iroh (SRV-013, ADR-NNNN).
//!
//! With `[remote] enabled = true` the server runs an iroh endpoint next to
//! its TCP listener. The node id is the public half of a key kept in the
//! encrypted secrets file, so it stays the same across restarts; `/health`
//! shows it ([`crate::api::RemoteHealth`]) for the apps to remember at
//! home. Every QUIC stream an app opens carries one HTTPS connection: TLS
//! with the server's usual certificate (the app pins it as at home), then
//! the same router.
//!
//! A tunnelled request comes from the internet: its peer is
//! [`crate::http::RELAYED`] (neither loopback nor LAN), so whatever is
//! reserved to the machine itself or to the home network stays closed to
//! it. The `clients` policy of the TCP listener does not apply: turning
//! remote access on is the owner's explicit choice.
//!
//! Relays (ADR-NNNN, owner's decision 2026-12-01, ADR-0136):
//! - `none` (the default): no relay, direct paths only;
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

use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use pa_secrets::{SecretKey, SecretStore, SecretString};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::sync::{mpsc, watch};
use tokio::task::JoinHandle;
use tokio_rustls::TlsAcceptor;

use crate::api::RemoteHealth;
use crate::config::RemoteConfig;

/// Name of the node key in the secrets file.
const KEY_NAME: &str = "remote.iroh_key";

/// How long a TLS handshake over a tunnel may take.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(15);

/// Handshakes running at once.
const MAX_HANDSHAKES: usize = 64;

/// What `/health` says about remote access; empty while it is off.
#[derive(Clone, Default)]
pub(crate) struct RemoteInfo(Option<(Arc<RemoteHealth>, Arc<pa_iroh::Gate>)>);

impl RemoteInfo {
    pub(crate) fn current(&self) -> Option<RemoteHealth> {
        let (health, relay) = self.0.as_ref()?;
        Some(RemoteHealth {
            relay_refused: relay.refused().map(|why| why.code().to_owned()),
            ..RemoteHealth::clone(health)
        })
    }
}

/// The running endpoint, until [`Remote::serve`] takes it.
pub(crate) struct Remote {
    listener: pa_iroh::Listener,
    relay: Option<pa_iroh::relay::BuiltinRelay>,
    info: RemoteInfo,
}

/// `relay` of `[remote]` and `/health.remote.relay_mode`.
pub(crate) const MODE_NONE: &str = "none";
pub(crate) const MODE_BUILTIN: &str = "builtin";
pub(crate) const MODE_CUSTOM: &str = "custom";
pub(crate) const MODE_PLUS: &str = "kinolune-plus";

/// `/health.remote.relay_unavailable`: no address of our relay is set, so
/// `relay = "kinolune-plus"` runs as `none`.
pub(crate) const UNAVAILABLE_PLUS: &str = "kinolune_plus_inactive";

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
    builtin: Option<&str>,
    plus: &dyn PlusRelay,
) -> Result<Resolved, String> {
    let mut unavailable = None;
    let (mode, relays) = match config.relay.trim() {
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
    /// Starts remote access as configured; `None` when it is off or cannot
    /// start (the server keeps serving the home network, the log says
    /// why).
    pub(crate) async fn start(
        config: &RemoteConfig,
        secrets: Arc<dyn SecretStore>,
        plus: &dyn PlusRelay,
    ) -> Option<Self> {
        if !config.enabled {
            return None;
        }
        match Self::try_start(config, secrets, plus).await {
            Ok(remote) => Some(remote),
            Err(e) => {
                tracing::warn!(error = %e, "remote access is not available");
                None
            }
        }
    }

    async fn try_start(
        config: &RemoteConfig,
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
        let gate = listener.gate();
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
            info: RemoteInfo(Some((
                Arc::new(RemoteHealth {
                    node_id,
                    relay_mode: mode.to_owned(),
                    relay_url,
                    relay_unavailable: unavailable.map(str::to_owned),
                    relay_refused: None,
                }),
                gate,
            ))),
        })
    }

    pub(crate) fn info(&self) -> RemoteInfo {
        self.info.clone()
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
        let (tx, ready) = mpsc::channel::<Box<dyn Io>>(MAX_HANDSHAKES);
        let mut accept_stop = stop.clone();
        let accept = tokio::spawn(async move {
            let acceptor = tls.map(TlsAcceptor::from);
            let permits = Arc::new(tokio::sync::Semaphore::new(MAX_HANDSHAKES));
            loop {
                let stream = tokio::select! {
                    _ = accept_stop.wait_for(|s| *s) => break,
                    stream = listener.accept() => match stream {
                        Some(stream) => stream,
                        None => break,
                    },
                };
                let Some(acceptor) = acceptor.clone() else {
                    if tx.send(Box::new(stream)).await.is_err() {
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
                            let _ = tx.send(Box::new(tls)).await;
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
/// [`crate::http::RELAYED`].
pub(crate) struct Tunnelled {
    ready: mpsc::Receiver<Box<dyn Io>>,
}

impl axum::serve::Listener for Tunnelled {
    type Io = Box<dyn Io>;
    type Addr = SocketAddr;

    async fn accept(&mut self) -> (Self::Io, Self::Addr) {
        match self.ready.recv().await {
            Some(io) => (io, crate::http::RELAYED),
            // The endpoint is closed (shutdown): nothing more will come.
            None => std::future::pending().await,
        }
    }

    fn local_addr(&self) -> std::io::Result<Self::Addr> {
        Ok(crate::http::RELAYED)
    }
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

    struct ActivePlus;

    impl PlusRelay for ActivePlus {
        fn relay_url(&self) -> Result<String, &'static str> {
            Ok("https://relay.plus.example.net".into())
        }
    }

    fn relays(config: &RemoteConfig, builtin: Option<&str>) -> Result<pa_iroh::Relays, String> {
        options(config, builtin, &NoPlusRelay).map(|r| r.options.relays)
    }

    #[test]
    fn relay_choices() {
        // Off and direct only by default: no relay of anyone.
        let mut config = RemoteConfig::default();
        assert!(!config.enabled);
        assert_eq!(config.relay, MODE_NONE);
        let resolved = options(&config, None, &NoPlusRelay).unwrap();
        assert_eq!(resolved.options.relays, pa_iroh::Relays::Disabled);
        assert_eq!(resolved.mode, MODE_NONE);
        assert_eq!(resolved.unavailable, None);
        // The old public default is gone: "default" is a bad relay URL now.
        config.relay = "default".into();
        assert!(relays(&config, None).is_err());
        config.relay = "builtin".into();
        assert!(relays(&config, None).is_err());
        assert_eq!(
            relays(&config, Some("http://media.example.net:3340")).unwrap(),
            pa_iroh::Relays::Url("http://media.example.net:3340".into())
        );
        config.relay = "https://relay.example.net".into();
        assert_eq!(
            relays(&config, None).unwrap(),
            pa_iroh::Relays::Url("https://relay.example.net".into())
        );
        assert_eq!(
            options(&config, None, &NoPlusRelay).unwrap().mode,
            MODE_CUSTOM
        );
        config.relay = "ftp://nope".into();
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
        let info = RemoteInfo(Some((Arc::new(health.clone()), Arc::clone(&gate))));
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
            relay: MODE_PLUS.into(),
            ..RemoteConfig::default()
        };
        let ours = ConfiguredPlusRelay(config.plus_relay_url.clone());
        let resolved = options(&config, None, &ours).unwrap();
        assert_eq!(
            resolved.options.relays,
            pa_iroh::Relays::Url(crate::config::DEFAULT_PLUS_RELAY_URL.into())
        );
        assert_eq!(resolved.unavailable, None);
        let none = ConfiguredPlusRelay("  ".into());
        let resolved = options(&config, None, &none).unwrap();
        assert_eq!(resolved.options.relays, pa_iroh::Relays::Disabled);
        assert_eq!(resolved.unavailable, Some(UNAVAILABLE_PLUS));
    }

    #[test]
    fn kinolune_plus_without_a_subscription_is_direct_only() {
        let config = RemoteConfig {
            relay: MODE_PLUS.into(),
            ..RemoteConfig::default()
        };
        let resolved = options(&config, None, &NoPlusRelay).unwrap();
        assert_eq!(resolved.options.relays, pa_iroh::Relays::Disabled);
        assert_eq!(resolved.mode, MODE_PLUS);
        assert_eq!(resolved.unavailable, Some(UNAVAILABLE_PLUS));
        let resolved = options(&config, None, &ActivePlus).unwrap();
        assert_eq!(
            resolved.options.relays,
            pa_iroh::Relays::Url("https://relay.plus.example.net".into())
        );
        assert_eq!(resolved.unavailable, None);
    }
}
