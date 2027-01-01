// SPDX-License-Identifier: MPL-2.0
//! The ways of an app to the person's own Kinolune server away from home
//! (SUB-053, ADR-0225, ADR-0247, ADR-0262), shared by the Flutter app
//! (`pa-frb`) and the Apple TV app (`pa-ffi`).
//!
//! [`install`] plugs the iroh tunnel (`pa-iroh`, started on the first
//! tunnel) and our relay's transport into `pa-sources`. Our relay is the
//! only transport that asks the subscription ([`OurRelay`], ADR-0136 §2);
//! the other ways are free and never ask. [`grant`] gets the right to use
//! our relay from the account backend.
//!
//! Nothing here logs the service token or key material.

use std::sync::{Arc, Mutex, Once, OnceLock, PoisonError};
use std::time::Duration;

use pa_remote::access::{Opened, OurRelay, Relay, RemoteAccess, Tunnel};
use pa_runtime::Entitlements;
use pa_secrets::SecretStore;
use pa_sources::SourceManager;
use pa_sources::device_key::{self, DeviceKeyError};
use pa_sources::pa_cloud::kinolune::{RELAY_NOT_READY, RelayRefusal, RelaySession, relay_session};
use pa_sources::remote as r;

/// The iroh tunnel, started on the first use (its runtime has threads).
struct LazyIroh(OnceLock<Result<pa_iroh::IrohTunnel, String>>);

impl Tunnel for LazyIroh {
    fn open(&self, node: &str, relay: &Relay) -> Result<Opened, String> {
        self.0
            .get_or_init(|| {
                pa_iroh::IrohTunnel::new(pa_iroh::Options::default()).map_err(|e| e.to_string())
            })
            .as_ref()
            .map_err(Clone::clone)?
            .open(node, relay)
    }
}

/// Our relay's tunnel (SUB-011): always this device's relay node (derived
/// from the account's device key), so our relay admits it by the grant
/// [`grant`] got. Set by the first grant of an account, replaced when the
/// node changes (another account, a rotated key).
static PLUS_TUNNEL: Mutex<Option<Arc<pa_iroh::IrohTunnel>>> = Mutex::new(None);

fn plus_tunnel() -> Option<Arc<pa_iroh::IrohTunnel>> {
    PLUS_TUNNEL
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .clone()
}

/// The keyed tunnel for `key`, made once per node.
fn plus_tunnel_for(key: pa_iroh::NodeKey) -> Result<Arc<pa_iroh::IrohTunnel>, String> {
    let mut slot = PLUS_TUNNEL.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some(t) = slot.as_ref()
        && t.node_id().as_deref() == Some(key.node_id().as_str())
    {
        return Ok(Arc::clone(t));
    }
    let t = Arc::new(
        pa_iroh::IrohTunnel::with_key(pa_iroh::Options::default(), key)
            .map_err(|e| e.to_string())?,
    );
    *slot = Some(Arc::clone(&t));
    Ok(t)
}

/// Opens tunnels through our relay as this device's relay node.
struct PlusTunnel;

impl Tunnel for PlusTunnel {
    fn open(&self, node: &str, relay: &Relay) -> Result<Opened, String> {
        plus_tunnel()
            .ok_or("our relay has not admitted this device yet (needs a Kinolune+ account)")?
            .open(node, relay)
    }
}

/// Plugs the tunnel and our relay into the source managers of the process.
/// Our relay asks `entitlements` each time. The first call wins: later ones
/// do nothing, whatever they pass. Contacts nobody.
pub fn install(entitlements: Arc<dyn Entitlements>) {
    static ONCE: Once = Once::new();
    ONCE.call_once(move || {
        let tunnel: Arc<dyn Tunnel> = Arc::new(LazyIroh(OnceLock::new()));
        let ours: Arc<dyn Tunnel> = Arc::new(PlusTunnel);
        r::set_remote_hooks(r::RemoteHooks {
            tunnel: Some(tunnel),
            our_relay: Some(Arc::new(move |url| {
                Arc::new(OurRelay {
                    entitlements: Arc::clone(&entitlements),
                    tunnel: Some(Arc::clone(&ours)),
                    url: Some(url),
                }) as Arc<dyn RemoteAccess>
            })),
        });
    });
}

/// HKDF context of [`relay_node_key`]. Never change it: every device would
/// become a new node.
const RELAY_NODE_CONTEXT: &str = "kinolune relay endpoint v1";

/// This device's node for our relay (SUB-011): derived from the account's
/// device key, so it is known before any connection and changes with a
/// rotation of the key. `None` before the key exists.
///
/// # Errors
///
/// A bad account id, or the secret store failed.
pub fn relay_node_key(
    store: &dyn SecretStore,
    account_id: &str,
) -> Result<Option<pa_iroh::NodeKey>, DeviceKeyError> {
    Ok(store
        .get(&device_key::key_name(account_id)?)
        .map_err(DeviceKeyError::from)?
        .map(|secret| pa_iroh::NodeKey::derive(secret.expose().as_bytes(), RELAY_NODE_CONTEXT)))
}

/// The longest pause after one refusal: the app asks again twice a day, a
/// limit may be raised before the month ends.
const MAX_PAUSE: Duration = Duration::from_secs(12 * 3600);

/// Our relay is used up for now (BUG-349).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refused {
    /// `relay_limit_reached` (this account's traffic of the month) or
    /// `relay_full` (that of all subscribers together).
    pub reason: String,
    /// What the account used this month, bytes.
    pub used_bytes: Option<i64>,
    /// Its limit, bytes; the backend decides it.
    pub limit_bytes: Option<i64>,
    /// When the relay works again, ms since the epoch.
    pub resets_ms: Option<i64>,
}

impl Refused {
    fn at(r: &RelayRefusal, now_ms: i64) -> Self {
        let later = r
            .retry_after
            .and_then(|s| i64::try_from(s).ok())
            .map(|s| now_ms.saturating_add(s.saturating_mul(1000)));
        Self {
            reason: r.code.into(),
            used_bytes: r.traffic.map(|t| t.used_bytes),
            limit_bytes: r.traffic.and_then(|t| t.limit_bytes),
            resets_ms: r.traffic.map(|t| t.resets_ms).or(later),
        }
    }

    /// How long the relay is left alone from `now_ms`.
    fn pause(&self, now_ms: i64) -> Duration {
        self.resets_ms
            .and_then(|at| u64::try_from(at.saturating_sub(now_ms)).ok())
            .map_or(pa_iroh::PAUSE, Duration::from_millis)
            .min(MAX_PAUSE)
    }
}

/// What [`grant`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Grant {
    /// This device's node at our relay.
    pub device: String,
    /// Own servers granted (0: none uses our relay, nothing was sent).
    pub servers: u32,
    /// Our relay's URL, when granted.
    pub url: Option<String>,
    /// When the grant runs out, ms.
    pub expires_ms: Option<i64>,
    /// Our relay is used up for now: nothing was granted anew, what was
    /// granted before works again later by itself.
    pub refused: Option<Refused>,
    /// Servers that heard of the grant just now (SRV-029).
    pub told: u32,
    /// Own servers that still wait: the app must be opened at home once.
    pub waiting: u32,
}

/// Why [`grant`] failed. Never contains the token or key material.
#[derive(Debug, thiserror::Error)]
pub enum GrantError {
    /// The sources cannot be read.
    #[error(transparent)]
    Sources(#[from] pa_sources::Error),
    /// `code`: `invalid` (the backend is not https, or there is no device
    /// key yet), `secrets`, `other`, `plus_required`, `unauthorized`,
    /// `unreachable` or `relay_not_ready`.
    #[error("{message}")]
    Failed {
        /// Stable code for the app.
        code: &'static str,
        /// For logs.
        message: String,
    },
}

impl GrantError {
    fn failed(code: &'static str, message: impl Into<String>) -> Self {
        Self::Failed {
            code,
            message: message.into(),
        }
    }
}

/// Our relay (SUB-011, Kinolune+): grants this device's relay node and the
/// own servers that use our relay for about a week, with a `relay` service
/// token of `account_id` from `base_url` (the account backend), and tells
/// those servers. Without such a server nothing is sent. After a grant
/// ([`Grant::url`]) the caller says that the sources changed. Blocks on the
/// network.
///
/// # Errors
///
/// See [`GrantError`]. A relay that is used up is an answer
/// ([`Grant::refused`]).
pub fn grant(
    manager: &SourceManager,
    store: Arc<dyn SecretStore>,
    base_url: &str,
    account_id: String,
    service_token: String,
) -> Result<Grant, GrantError> {
    if !device_key::allowed_backend(base_url) {
        return Err(GrantError::failed("invalid", "the backend must be https"));
    }
    let servers = manager.plus_relay_nodes()?;
    let key = relay_node_key(store.as_ref(), &account_id)
        .map_err(|e| GrantError::failed("secrets", e.message))?
        .ok_or_else(|| GrantError::failed("invalid", "no device key of this account yet"))?;
    let tunnel = plus_tunnel_for(key).map_err(|e| GrantError::failed("other", e))?;
    let device = tunnel.node_id().unwrap_or_default();
    if servers.is_empty() {
        return Ok(Grant {
            device,
            servers: 0,
            url: None,
            expires_ms: None,
            refused: None,
            told: 0,
            waiting: 0,
        });
    }
    let auth = device_key::CloudAuth {
        store,
        account_id,
        token: service_token,
    };
    let answer = relay_session(base_url, &auth, &device, &servers).map_err(|e| {
        let code = match e.kind() {
            pa_vfs::ErrorKind::PermissionDenied => "plus_required",
            pa_vfs::ErrorKind::AuthenticationFailed => "unauthorized",
            _ => "unreachable",
        };
        GrantError::failed(code, e.to_string())
    })?;
    let servers = u32::try_from(servers.len()).unwrap_or(u32::MAX);
    match answer {
        RelaySession::Granted(granted) => {
            tunnel.admit();
            let done = manager.confirm_plus_relay()?;
            Ok(Grant {
                told: done.told,
                waiting: waiting_servers(manager)?,
                device,
                servers,
                url: Some(granted.url),
                expires_ms: Some(granted.expires_ms),
                refused: None,
            })
        }
        RelaySession::Refused(refusal) => {
            let now = device_key::now_ms();
            let refused = Refused::at(&refusal, now);
            if let Some(why) = pa_iroh::Refusal::parse(refusal.code) {
                tunnel.refuse(why, refused.pause(now));
            }
            Ok(Grant {
                device,
                servers,
                url: None,
                expires_ms: None,
                refused: Some(refused),
                told: 0,
                waiting: waiting_servers(manager)?,
            })
        }
        RelaySession::NotReady => Err(GrantError::failed(
            RELAY_NOT_READY,
            "our relay does not run yet",
        )),
    }
}

/// Own servers that still wait for an app with Kinolune+ at home.
fn waiting_servers(manager: &SourceManager) -> Result<u32, pa_sources::Error> {
    let waiting = manager
        .list()?
        .iter()
        .filter(|s| s.enabled && s.options.remote.as_ref().is_some_and(|r| r.server_waits()))
        .count();
    Ok(u32::try_from(waiting).unwrap_or(u32::MAX))
}

#[cfg(test)]
mod tests {
    use super::*;
    use pa_secrets::MemoryStore;
    use pa_sources::pa_cloud::kinolune::{RELAY_FULL, RELAY_LIMIT_REACHED, RelayTraffic};

    const ACCOUNT: &str = "acc-1";

    fn manager(dir: &tempfile::TempDir) -> SourceManager {
        SourceManager::open(dir.path().join("library.db"), Arc::new(MemoryStore::new())).unwrap()
    }

    fn ask(manager: &SourceManager, store: Arc<dyn SecretStore>) -> Result<Grant, GrantError> {
        // Nobody listens there: a request would be `unreachable`.
        let base = "http://127.0.0.1:1";
        grant(manager, store, base, ACCOUNT.into(), "made-up".into())
    }

    #[test]
    fn without_an_own_server_nothing_is_sent() {
        let dir = tempfile::tempdir().unwrap();
        let store: Arc<dyn SecretStore> = Arc::new(MemoryStore::new());
        device_key::ensure(store.as_ref(), ACCOUNT).unwrap();
        let node = relay_node_key(store.as_ref(), ACCOUNT).unwrap().unwrap();
        let got = ask(&manager(&dir), store).unwrap();
        assert_eq!((got.servers, got.told, got.waiting), (0, 0, 0));
        assert_eq!((got.url, got.refused), (None, None));
        // The same node every time.
        assert_eq!(got.device, node.node_id());
    }

    #[test]
    fn a_grant_needs_the_device_key_and_https() {
        let dir = tempfile::tempdir().unwrap();
        let manager = manager(&dir);
        let code = |got: Result<Grant, GrantError>| match got {
            Err(GrantError::Failed { code, .. }) => code,
            _ => "no failure",
        };
        let store = || Arc::new(MemoryStore::new()) as Arc<dyn SecretStore>;
        assert_eq!(code(ask(&manager, store())), "invalid");
        let base = "http://cloud.example";
        let plain = grant(&manager, store(), base, ACCOUNT.into(), "made-up".into());
        assert_eq!(code(plain), "invalid");
    }

    #[test]
    fn a_used_up_relay_is_left_alone_until_its_date() {
        // The relay, the backend and the app speak of the same two codes.
        for code in [RELAY_LIMIT_REACHED, RELAY_FULL] {
            assert_eq!(pa_iroh::Refusal::parse(code).unwrap().code(), code);
        }
        let hour = 3_600_000;
        let mut refusal = RelayRefusal {
            code: RELAY_LIMIT_REACHED,
            traffic: Some(RelayTraffic {
                used_bytes: 7,
                limit_bytes: Some(6),
                resets_ms: 3 * hour,
            }),
            retry_after: Some(1),
        };
        let r = Refused::at(&refusal, hour);
        assert_eq!(r.reason, "relay_limit_reached");
        assert_eq!((r.used_bytes, r.limit_bytes), (Some(7), Some(6)));
        assert_eq!(r.resets_ms, Some(3 * hour));
        assert_eq!(r.pause(hour).as_secs(), 2 * 3600);
        // Days ahead: asked twice a day all the same.
        assert_eq!(r.pause(-90 * hour), MAX_PAUSE);
        // A clock behind or ahead does not make it forever or never.
        assert_eq!(r.pause(4 * hour), pa_iroh::PAUSE);
        // Only `Retry-After`, and nothing at all.
        refusal.traffic = None;
        let r = Refused::at(&refusal, hour);
        assert_eq!(r.resets_ms, Some(hour + 1000));
        refusal.retry_after = None;
        let r = Refused::at(&refusal, hour);
        assert_eq!((r.resets_ms, r.pause(hour)), (None, pa_iroh::PAUSE));
    }
}
