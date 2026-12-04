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

use std::sync::{Arc, Once, OnceLock};

use pa_remote::access::{Opened, OurRelay, Relay, RemoteAccess, Tunnel};
use pa_runtime::{Entitlements, Feature};
use pa_sources::remote as r;
use pa_vfs::{Prepared, Variant, VfsPath};

use super::library::CoreLibrary;
use super::sources::{CoreSources, SourcesError};

type SourcesResult<T> = Result<T, SourcesError>;

/// The app's subscription answer for our relay.
struct AppEntitlements;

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

/// Plugs the tunnel and our relay into the source managers; once.
pub(crate) fn install() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let tunnel: Arc<dyn Tunnel> = Arc::new(LazyIroh(OnceLock::new()));
        let ours = Arc::clone(&tunnel);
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
    /// `no_tunnel`, `unreachable`.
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
            problem_detail: s
                .problem
                .as_ref()
                .and_then(|p| p.detail())
                .map(Into::into),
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
        let kinolune = self
            .catalog()
            .sources()
            .is_ok_and(|all| all.iter().any(|s| s.id == source_id && s.kind == "kinolune"));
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
            .and_then(|p| {
                match vfs.prepare(&p, Variant::Optimized { bitrate_kbps: kbps }, true) {
                    Ok(Prepared::Ready(copy)) => {
                        Some(copy.as_str().trim_start_matches('/').to_owned())
                    }
                    _ => None,
                }
            });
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
