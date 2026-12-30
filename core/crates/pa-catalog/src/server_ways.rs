// SPDX-License-Identifier: MPL-2.0
//! The sync service reaches the user's own server away from home (SYNC-023)
//! the way the files do: by the remote access of the Kinolune sources
//! (SRV-013), a direct address or a relay.

use std::any::Any;
use std::sync::{Arc, Weak};

use pa_sources::pa_remote::Trust;
use pa_sources::pa_remote::access::Route;
use pa_sync::lan::server::{ServerAddress, ServerRoute, ServerRoutes};

use crate::Catalog;

/// What to set as [`LanConfig::routes`](pa_sync::lan::LanConfig::routes) of
/// the service that syncs `catalog`.
#[must_use]
pub fn server_routes(catalog: Weak<Catalog>) -> ServerRoutes {
    ServerRoutes::new(move || {
        let Some(catalog) = catalog.upgrade() else {
            return Vec::new();
        };
        let Some(secrets) = catalog.source_secrets() else {
            return Vec::new();
        };
        let ways = pa_sources::SourceManager::open(catalog.path(), secrets)
            .and_then(|manager| manager.kinolune_ways());
        match ways {
            Ok(ways) => ways.into_iter().filter_map(sync_route).collect(),
            Err(e) => {
                tracing::debug!(error = %e, "sync: no ways to the own servers");
                Vec::new()
            }
        }
    })
}

fn sync_route(route: Route) -> Option<ServerRoute> {
    let pin = match route.trust {
        Trust::Pinned(pin) => Some(pin.to_string()),
        Trust::System => None,
    };
    let address = ServerAddress::parse(&route.address, pin.as_deref())?;
    let keep: Arc<dyn Any + Send + Sync> = Arc::new(route);
    Some(ServerRoute {
        address,
        keep: Some(keep),
    })
}
