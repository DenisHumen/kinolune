// SPDX-License-Identifier: MPL-2.0
//! The person's own Kinolune server away from home (SUB-053) for the Apple
//! TV app: the same ways as the phone has (`pa-away`, ADR-0225, ADR-0262).
//!
//! The direct address and the relay of the server itself are free. Our
//! relay needs Kinolune+: the app says so with
//! [`CoreLibraryBrowser::set_relay_allowed`] and then asks for the grant
//! with [`CoreLibraryBrowser::relay_grant`].
//!
//! Nothing here returns or logs the service token. The URL of
//! [`CoreLibraryBrowser::live_uri`] carries the proxy's token: do not log
//! it.

use std::sync::{Arc, OnceLock, PoisonError};

use pa_runtime::{EntitlementService, Entitlements, Feature, Granted, LocalFree};
use pa_sources::pa_remote::{Transport, live};
use pa_sources::remote;
use pa_vfs::VfsPath;

use crate::CoreLibraryBrowser;

/// What the subscription covers here: nothing until the app says so.
fn service() -> &'static EntitlementService {
    static SERVICE: OnceLock<EntitlementService> = OnceLock::new();
    SERVICE.get_or_init(EntitlementService::local_free)
}

/// The answer for our relay's transport, asked at each connection.
struct RelayEntitlements;

impl Entitlements for RelayEntitlements {
    fn allows(&self, feature: Feature) -> bool {
        service().allows(feature)
    }
}

/// Plugs the ways away from home into the source managers; once.
pub(crate) fn install() {
    pa_away::install(Arc::new(RelayEntitlements));
}

/// Why [`CoreLibraryBrowser::relay_grant`] failed. Never contains the token
/// or key material.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum RelayGrantError {
    /// `reason`: `plus_required`, `unauthorized` (the token was refused),
    /// `unreachable`, `relay_not_ready` (we run no relay yet), `invalid`
    /// (the backend is not https, or there is no device key yet), `secrets`,
    /// `sources` or `other`.
    #[error("{reason}: {details}")]
    Failed { reason: String, details: String },
}

impl RelayGrantError {
    fn failed(reason: &str, details: impl Into<String>) -> Self {
        Self::Failed {
            reason: reason.into(),
            details: details.into(),
        }
    }
}

impl From<pa_away::GrantError> for RelayGrantError {
    fn from(e: pa_away::GrantError) -> Self {
        match e {
            pa_away::GrantError::Sources(e) => Self::failed("sources", e.to_string()),
            pa_away::GrantError::Failed { code, message } => Self::failed(code, message),
        }
    }
}

/// Our relay is used up for now (BUG-349).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RelayRefused {
    /// `relay_limit_reached` (this account's traffic of the month) or
    /// `relay_full` (that of all subscribers together).
    pub reason: String,
    /// When the relay works again, Unix ms.
    pub resets_ms: Option<i64>,
}

/// What [`CoreLibraryBrowser::relay_grant`] did.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RelayGrant {
    /// Own servers granted (0: none uses our relay, nothing was sent).
    pub servers: u32,
    /// Our relay's URL, when granted.
    pub url: Option<String>,
    /// When the grant runs out, Unix ms.
    pub expires_ms: Option<i64>,
    /// Servers that heard of the grant just now (SRV-029).
    pub told: u32,
    /// Own servers that still wait: an app must be opened at home once.
    pub waiting: u32,
    /// Nothing was granted anew: the relay is used up for now.
    pub refused: Option<RelayRefused>,
}

impl From<pa_away::Grant> for RelayGrant {
    fn from(g: pa_away::Grant) -> Self {
        Self {
            servers: g.servers,
            url: g.url,
            expires_ms: g.expires_ms,
            told: g.told,
            waiting: g.waiting,
            refused: g.refused.map(|r| RelayRefused {
                reason: r.reason,
                resets_ms: r.resets_ms,
            }),
        }
    }
}

/// The way to the own server while a film plays (SRV-031).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, uniffi::Record)]
pub struct AwayLink {
    /// Not in the home network: by a direct address or a tunnel.
    pub away: bool,
    /// The traffic goes through a relay now.
    pub relayed: bool,
    /// The cap of a relayed way, kbit/s.
    pub cap_kbps: Option<u32>,
    /// How fast the server has been sending lately; `None`: little was read.
    pub link_kbps: Option<u32>,
}

/// `rel_path` of a library item as a path of its source.
fn film_path(rel_path: &str) -> Option<VfsPath> {
    VfsPath::parse(&format!("/{}", rel_path.trim_start_matches('/'))).ok()
}

impl CoreLibraryBrowser {
    fn on_own_server(&self, source_id: i64) -> bool {
        self.source_row(source_id)
            .is_some_and(|s| s.kind == "kinolune")
    }
}

#[uniffi::export]
impl CoreLibraryBrowser {
    /// Whether the subscription covers our relay, and until when (Unix ms;
    /// `None`: until the next call). Not before this call. It counts for
    /// the whole app. Asks nothing.
    pub fn set_relay_allowed(&self, allowed: bool, until_ms: Option<i64>) {
        service().replace(if allowed {
            Arc::new(Granted::new([Feature::RemoteRelay], until_ms))
        } else {
            Arc::new(LocalFree)
        });
    }

    /// Our relay (Kinolune+, SUB-011): grants this TV and the own servers
    /// that use our relay for about a week, with a `relay` service token of
    /// `account_id` from `base_url` (the account backend). Sends nothing
    /// without the subscription
    /// ([`set_relay_allowed`](Self::set_relay_allowed)) or without such a
    /// server. Call it at start and on coming to the front, at most twice a
    /// day: until the first call of a run our relay does not work. Blocks on
    /// the network.
    pub fn relay_grant(
        &self,
        base_url: String,
        account_id: String,
        service_token: String,
    ) -> Result<RelayGrant, RelayGrantError> {
        if !service().allows(Feature::RemoteRelay) {
            return Err(RelayGrantError::failed("plus_required", "no Kinolune+"));
        }
        let manager = self
            .manager()
            .ok_or_else(|| RelayGrantError::failed("sources", "sources are not connected"))?;
        let store = crate::secrets::store()
            .map_err(|e| RelayGrantError::failed("secrets", e.to_string()))?;
        let done = pa_away::grant(&manager, store, &base_url, account_id, service_token)?;
        if done.url.is_some() {
            self.sources_edited();
        }
        Ok(done.into())
    }

    /// Node ids of the own servers that use our relay, as they said at home:
    /// without one [`relay_grant`](Self::relay_grant) sends nothing, and a new
    /// one needs a grant. Asks nothing over the network; reads the library, so
    /// do not call it on the main thread.
    pub fn relay_servers(&self) -> Vec<String> {
        self.manager()
            .and_then(|m| m.plus_relay_nodes().ok())
            .unwrap_or_default()
    }

    /// The TV changed networks: the own servers choose their way again on
    /// the next read, and the sync of the family looks for them anew. Asks
    /// nothing over the network.
    pub fn network_changed(&self) {
        let had = remote::any_route();
        remote::network_changed();
        if had {
            self.opener.reset();
        }
        let family = self
            .family
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .upgrade();
        if let Some(service) = family {
            service.network_changed();
        }
    }

    /// How the server of source `source_id` is reached now and how fast it
    /// sends; all `false` and `None` at home, for other sources and before
    /// the first read. While a film plays it asks nothing; after
    /// [`network_changed`](Self::network_changed) it may connect again, so
    /// do not call it on the main thread.
    pub fn away_link(&self, source_id: i64) -> AwayLink {
        let route = remote::current_route(source_id).filter(|r| r.transport != Transport::Lan);
        let Some(route) = route else {
            return AwayLink::default();
        };
        AwayLink {
            away: true,
            relayed: route.relayed,
            cap_kbps: route.max_bitrate_kbps.filter(|_| route.relayed),
            link_kbps: self.opener.vfs(source_id).ok().and_then(|v| v.link_kbps()),
        }
    }

    /// Size of film `rel_path` of the own server `source_id` in bytes, as
    /// the server lists it; `None` for other sources or files. Blocks on the
    /// network.
    pub fn server_file_size(&self, source_id: i64, rel_path: String) -> Option<u64> {
        if !self.on_own_server(source_id) {
            return None;
        }
        let film = film_path(&rel_path)?;
        let found = self.opener.vfs(source_id).ok()?.stat(&film).ok()?;
        (found.size > 0).then_some(found.size)
    }

    /// URL of film `rel_path` of the own server as HLS that it makes at
    /// `kbps` while the film plays (SRV-031), with the audio stream `audio`
    /// (position among the audio streams; `None`: the default one) and the
    /// subtitle stream `subtitle`. Asks the server to begin; `None` when it
    /// is busy, refuses or is not an own server: the film goes on as it is.
    /// The URL carries the proxy's token: do not log it. Blocks on the
    /// network.
    pub fn live_uri(
        &self,
        source_id: i64,
        rel_path: String,
        kbps: u32,
        audio: Option<u32>,
        subtitle: Option<u32>,
    ) -> Option<String> {
        if !self.on_own_server(source_id) {
            return None;
        }
        let path = live::live_path(&film_path(&rel_path)?, kbps, audio, subtitle).ok()?;
        self.opener.open_file(source_id, &path).ok()?;
        self.file_uri(source_id, path.as_str(), None).ok()
    }
}

#[cfg(test)]
#[path = "away_tests.rs"]
mod tests;
