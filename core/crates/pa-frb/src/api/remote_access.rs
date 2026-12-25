// SPDX-License-Identifier: MPL-2.0
//! Remote access to the own Kinolune server (SRV-013, ADR-0225) for Dart.
//!
//! «Настройки → Сервер → Удалённый доступ» of one server: the switch (off
//! by default), the relay (none, the server's built-in relay, the user's
//! own, Kinolune+) and what stands in the way, through
//! [`CoreSources::kinolune_remote`] and friends. The library reaches the
//! server through `pa_sources::remote` (home network, direct address,
//! tunnel); [`CoreLibrary::kinolune_relay_play`] gives the player the
//! server's 4 Mbit/s copy while the traffic goes through a relay, and
//! [`CoreLibrary::kinolune_network_changed`] makes the next connection
//! choose its route again.
//!
//! [`install`] plugs the iroh tunnel (`pa-iroh`, started on the first
//! tunnel) and our relay's transport into `pa-sources`. Our relay is the
//! only transport that asks the subscription (`OurRelay`, ADR-0136 §2);
//! the other ways are free and never ask.
//!
//! Calls block on the network unless said otherwise.

use std::sync::{Arc, Mutex, Once, OnceLock, PoisonError};

use pa_remote::access::{Opened, OurRelay, Relay, RemoteAccess, Tunnel};
use pa_runtime::{Entitlements, Feature};
use pa_sources::pa_cloud::kinolune::{RelayRefusal, RelaySession};
use pa_sources::remote as r;
use pa_vfs::{Prepared, Variant, VfsPath};

use super::library::CoreLibrary;
use super::sources::{CoreSources, SourcesError};

type SourcesResult<T> = Result<T, SourcesError>;

/// The app's subscription answer for our relay and the provider proxy.
pub(crate) struct AppEntitlements;

impl Entitlements for AppEntitlements {
    fn allows(&self, feature: Feature) -> bool {
        super::entitlements::service().allows(feature)
    }
}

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
/// [`CoreSources::kinolune_plus_relay_grant`] got. Set by the first grant
/// of an account, replaced when the node changes (another account, a
/// rotated key).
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

/// Plugs the tunnel and our relay into the source managers; once.
pub(crate) fn install() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let tunnel: Arc<dyn Tunnel> = Arc::new(LazyIroh(OnceLock::new()));
        let ours: Arc<dyn Tunnel> = Arc::new(PlusTunnel);
        r::set_remote_hooks(r::RemoteHooks {
            tunnel: Some(tunnel),
            our_relay: Some(Arc::new(move |url| {
                Arc::new(OurRelay {
                    entitlements: Arc::new(AppEntitlements),
                    tunnel: Some(Arc::clone(&ours)),
                    url: Some(url),
                }) as Arc<dyn RemoteAccess>
            })),
        });
    });
}

/// Remote access of one own server, for the settings.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreKinoluneRemote {
    /// The switch; off by default.
    pub enabled: bool,
    /// `none` (the home network and the direct address only), `builtin`
    /// (the server's relay), `custom` (the user's own relay) or `plus`
    /// (our relay, Kinolune+).
    pub relay: String,
    /// The user's own relay.
    pub relay_url: Option<String>,
    /// The server's address for outside the home.
    pub direct: Option<String>,
    /// The server's node id, once seen at home.
    pub node_id: Option<String>,
    /// The relay the server runs: `none`, `builtin`, `custom`,
    /// `kinolune-plus`.
    pub server_relay_mode: Option<String>,
    /// Its URL, if it has one.
    pub server_relay_url: Option<String>,
    /// The server answered at home without remote access.
    pub server_off: bool,
    /// The way used last in this run: `lan`, `direct`, `relay`,
    /// `our_relay`.
    pub transport: Option<String>,
    /// The traffic went through a relay.
    pub relayed: bool,
    /// The playback cap of that way, kbit/s.
    pub max_bitrate_kbps: Option<u32>,
    /// What stands in the way outside the home: `off`, `not_learned`,
    /// `server_off`, `no_path`, `no_server_relay`, `plus_inactive`,
    /// `no_tunnel`, `relay_limit_reached`, `relay_full` (our relay is used
    /// up for the month, BUG-349), `unreachable`.
    pub problem: Option<String>,
    /// Details of `unreachable`, for the log.
    pub problem_detail: Option<String>,
}

impl From<r::RemoteStatus> for CoreKinoluneRemote {
    fn from(s: r::RemoteStatus) -> Self {
        let o = s.options;
        Self {
            enabled: o.enabled,
            relay: o.relay.as_str().into(),
            relay_url: o.relay_url,
            direct: o.direct,
            node_id: o.server.as_ref().map(|v| v.node_id.clone()),
            server_relay_mode: o.server.as_ref().map(|v| v.relay_mode.clone()),
            server_relay_url: o.server.and_then(|v| v.relay_url),
            server_off: o.server_off,
            transport: s.route.map(|r| r.transport.as_str().into()),
            relayed: s.route.is_some_and(|r| r.relayed),
            max_bitrate_kbps: s.route.and_then(|r| r.max_bitrate_kbps),
            problem: s.problem.as_ref().map(|p| p.code().into()),
            problem_detail: s.problem.as_ref().and_then(|p| p.detail()).map(Into::into),
        }
    }
}

/// The user's settings of remote access.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreKinoluneRemoteSettings {
    pub enabled: bool,
    /// `none`, `builtin`, `custom` or `plus`.
    pub relay: String,
    pub relay_url: Option<String>,
    pub direct: Option<String>,
}

impl CoreSources {
    /// Remote access of Kinolune source `id` now. No network.
    pub fn kinolune_remote(&self, id: i64) -> SourcesResult<CoreKinoluneRemote> {
        Ok(self.inner.kinolune_remote(id)?.into())
    }

    /// Changes the settings of remote access of Kinolune source `id`.
    pub fn kinolune_set_remote(
        &self,
        id: i64,
        settings: CoreKinoluneRemoteSettings,
    ) -> SourcesResult<CoreKinoluneRemote> {
        let settings = r::RemoteSettings {
            enabled: settings.enabled,
            relay: r::RelayChoice::parse(&settings.relay)?,
            relay_url: settings.relay_url,
            direct: settings.direct,
        };
        let status = self.inner.set_kinolune_remote(id, settings)?;
        crate::shared::sources_changed(&self.db_path);
        Ok(status.into())
    }

    /// Checks remote access of Kinolune source `id` now: asks the server
    /// at home (remembering its node id and relay), then tries the ways.
    pub fn kinolune_check_remote(&self, id: i64) -> SourcesResult<CoreKinoluneRemote> {
        Ok(self.inner.check_kinolune_remote(id)?.into())
    }

    /// Our relay (SUB-011, Kinolune+): grants this device's relay node and
    /// the own servers that use our relay (`relay = "kinolune-plus"`,
    /// learned at home) for about a week, with a `relay` service token of
    /// `account_id` from `base_url` (the account backend). Without such a
    /// server nothing is sent. The app calls it at start, on coming to the
    /// front at most twice a day and after a server was checked; the
    /// server gets online at our relay within a minute of the grant.
    ///
    /// A relay that is used up is an answer ([`CorePlusRelayGrant::refused`],
    /// BUG-349): it is left alone until the date the backend gave, only
    /// direct ways are tried, and the next call asks again.
    pub fn kinolune_plus_relay_grant(
        &self,
        base_url: String,
        account_id: String,
        service_token: String,
    ) -> SourcesResult<CorePlusRelayGrant> {
        let invalid = |m: &str| SourcesError {
            code: "invalid".into(),
            message: m.into(),
        };
        if !pa_sources::device_key::allowed_backend(&base_url) {
            return Err(invalid("the backend must be https"));
        }
        let servers = self.inner.plus_relay_nodes()?;
        let store = crate::api::secrets::store().map_err(|e| SourcesError {
            code: "secrets".into(),
            message: e.message,
        })?;
        let key = crate::api::cloud_device::relay_node_key_in(store.as_ref(), &account_id)
            .map_err(|e| SourcesError {
                code: "secrets".into(),
                message: e.message,
            })?
            .ok_or_else(|| invalid("no device key of this account yet"))?;
        let tunnel = plus_tunnel_for(key).map_err(|e| SourcesError {
            code: "other".into(),
            message: e,
        })?;
        let device = tunnel.node_id().unwrap_or_default();
        if servers.is_empty() {
            return Ok(CorePlusRelayGrant {
                device,
                servers: 0,
                url: None,
                expires_ms: None,
                refused: None,
            });
        }
        let auth = pa_sources::device_key::CloudAuth {
            store,
            account_id,
            token: service_token,
        };
        let answer =
            pa_sources::pa_cloud::kinolune::relay_session(&base_url, &auth, &device, &servers)
                .map_err(|e| SourcesError {
                    code: match e.kind() {
                        pa_vfs::ErrorKind::PermissionDenied => "plus_required",
                        pa_vfs::ErrorKind::AuthenticationFailed => "unauthorized",
                        _ => "unreachable",
                    }
                    .into(),
                    message: e.to_string(),
                })?;
        let servers = u32::try_from(servers.len()).unwrap_or(u32::MAX);
        Ok(match answer {
            RelaySession::Granted(grant) => {
                tunnel.admit();
                CorePlusRelayGrant {
                    device,
                    servers,
                    url: Some(grant.url),
                    expires_ms: Some(grant.expires_ms),
                    refused: None,
                }
            }
            RelaySession::Refused(refusal) => {
                let refused = CorePlusRelayRefusal::at(&refusal, now_ms());
                if let Some(why) = pa_iroh::Refusal::parse(refusal.code) {
                    tunnel.refuse(why, refused.pause(now_ms()));
                }
                CorePlusRelayGrant {
                    device,
                    servers,
                    url: None,
                    expires_ms: None,
                    refused: Some(refused),
                }
            }
        })
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()
        .and_then(|d| i64::try_from(d.as_millis()).ok())
        .unwrap_or(0)
}

/// Our relay is used up for now (BUG-349).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlusRelayRefusal {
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

/// The longest pause after one refusal: the app asks again twice a day, a
/// limit may be raised before the month ends.
const MAX_PAUSE: std::time::Duration = std::time::Duration::from_secs(12 * 3600);

impl CorePlusRelayRefusal {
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
    fn pause(&self, now_ms: i64) -> std::time::Duration {
        self.resets_ms
            .and_then(|at| u64::try_from(at.saturating_sub(now_ms)).ok())
            .map_or(pa_iroh::PAUSE, std::time::Duration::from_millis)
            .min(MAX_PAUSE)
    }
}

/// What [`CoreSources::kinolune_plus_relay_grant`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlusRelayGrant {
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
    pub refused: Option<CorePlusRelayRefusal>,
}

/// How the player plays a file of the own server.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CoreRelayPlay {
    /// The traffic goes through a relay now.
    pub relayed: bool,
    /// The cap of the way, kbit/s.
    pub max_bitrate_kbps: Option<u32>,
    /// The path (same source) of the server's copy at the cap, when it is
    /// ready; the original plays otherwise (the server starts making the
    /// copy for the next time).
    pub path: Option<String>,
}

impl CoreLibrary {
    /// For file `rel_path` of source `source_id`: whether the own server
    /// is reached through a relay now and, if so, the path of its copy at
    /// the relay cap (SRV-013). Nothing for other sources. Never fails:
    /// the original plays when anything goes wrong.
    pub fn kinolune_relay_play(&self, source_id: i64, rel_path: String) -> CoreRelayPlay {
        let kinolune = self.catalog().sources().is_ok_and(|all| {
            all.iter()
                .any(|s| s.id == source_id && s.kind == "kinolune")
        });
        if !kinolune {
            return CoreRelayPlay::default();
        }
        // Connects if needed: the route is chosen with the connection.
        let Ok(vfs) = self.opener().vfs(source_id) else {
            return CoreRelayPlay::default();
        };
        let Some(route) = r::current_route(source_id) else {
            return CoreRelayPlay::default();
        };
        let Some(kbps) = route.max_bitrate_kbps.filter(|_| route.relayed) else {
            return CoreRelayPlay::default();
        };
        let path = VfsPath::parse(&format!("/{}", rel_path.trim_start_matches('/')))
            .ok()
            .and_then(
                |p| match vfs.prepare(&p, Variant::Optimized { bitrate_kbps: kbps }, true) {
                    Ok(Prepared::Ready(copy)) => {
                        Some(copy.as_str().trim_start_matches('/').to_owned())
                    }
                    _ => None,
                },
            );
        CoreRelayPlay {
            relayed: true,
            max_bitrate_kbps: Some(kbps),
            path,
        }
    }

    /// The device changed networks (Wi-Fi, mobile data, none): servers
    /// with remote access choose their route again on the next read.
    pub fn kinolune_network_changed(&self) {
        let had = r::any_route();
        r::network_changed();
        if had {
            self.opener().reset();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pa_sources::pa_cloud::kinolune::{RELAY_FULL, RELAY_LIMIT_REACHED, RelayTraffic};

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
        let r = CorePlusRelayRefusal::at(&refusal, hour);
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
        let r = CorePlusRelayRefusal::at(&refusal, hour);
        assert_eq!(r.resets_ms, Some(hour + 1000));
        refusal.retry_after = None;
        let r = CorePlusRelayRefusal::at(&refusal, hour);
        assert_eq!((r.resets_ms, r.pause(hour)), (None, pa_iroh::PAUSE));
    }

    #[test]
    fn settings_round_trip_through_the_facade() {
        let dir = tempfile::tempdir().unwrap();
        let sources = CoreSources {
            inner: pa_sources::SourceManager::open(
                dir.path().join("library.db"),
                Arc::new(pa_secrets::MemoryStore::new()),
            )
            .unwrap(),
            backend: "memory".into(),
            fallback_reason: None,
            db_path: dir.path().join("library.db"),
        };
        let source = sources
            .inner
            .create(pa_sources::NewSource::new(
                pa_sources::SourceKind::Kinolune,
                "Home",
                "https://nas.local:8487",
            ))
            .unwrap();
        let off = sources.kinolune_remote(source.id).unwrap();
        assert!(!off.enabled);
        assert_eq!(off.relay, "none");
        assert_eq!(off.problem.as_deref(), Some("off"));
        let on = sources
            .kinolune_set_remote(
                source.id,
                CoreKinoluneRemoteSettings {
                    enabled: true,
                    relay: "builtin".into(),
                    relay_url: None,
                    direct: Some("home.example".into()),
                },
            )
            .unwrap();
        assert!(on.enabled);
        assert_eq!(on.relay, "builtin");
        assert_eq!(on.direct.as_deref(), Some("https://home.example:8487"));
        // Not seen at home yet: the node id is not known.
        assert_eq!(on.problem.as_deref(), Some("not_learned"));
        assert!(
            sources
                .kinolune_set_remote(
                    source.id,
                    CoreKinoluneRemoteSettings {
                        enabled: true,
                        relay: "n0".into(),
                        relay_url: None,
                        direct: None,
                    },
                )
                .is_err()
        );
        // The source form keeps the remote settings.
        let mut input = super::super::sources::CoreSourceInput {
            kind: "kinolune".into(),
            name: "Home 2".into(),
            address: "https://nas.local:8487".into(),
            username: None,
            password: None,
            ssh_private_key: None,
            options: super::super::sources::CoreSourceOptions::default(),
            scan_into_library: true,
            auto_scan: true,
            enabled: true,
            sync: "off".into(),
        };
        input.options.smb_version = "any".into();
        sources.update(source.id, input).unwrap();
        assert!(sources.kinolune_remote(source.id).unwrap().enabled);
    }
}
