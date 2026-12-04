// SPDX-License-Identifier: MPL-2.0
//! "New Kinolune server found" from the server's side (SRV-023, ADR-0192).
//!
//! - A set-up server watches the LAN for other, not yet set up Kinolune
//!   servers (TXT `setup=1`) and publishes `server.discovered` to its
//!   administrators' apps, once per server and run
//!   (`[discovery] watch_new_servers`, on by default).
//! - A fresh server may tell the push relay "I appeared" (Kinolune+,
//!   `[discovery] push_relay`, off by default; the request has no body).

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::RecvTimeoutError;
use std::thread::JoinHandle;
use std::time::Duration;

use pa_discovery::{Discovery, DiscoveryError, MdnsBackend, MdnsConfig, ServiceKind};
use pa_server_notice::NewServerWatcher;
use pa_server_notice::relay::{HttpRelay, PushRelay};

use crate::auth::Auth;
use crate::events::{Events, ServerDiscovered};

/// The running LAN watch; [`NewServers::stop`] ends it (blocking).
pub struct NewServers {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl NewServers {
    /// Starts browsing `_projectalpha._tcp` with `mdns` (blocking). Server
    /// `own_id` (this one) is ignored.
    pub fn start(
        mdns: &MdnsConfig,
        own_id: &str,
        events: Events,
        auth: Auth,
    ) -> Result<Self, DiscoveryError> {
        let backend = MdnsBackend::with_config(mdns.clone())?;
        let discovery = Discovery::new(backend, [own_id.to_owned()]);
        let found = discovery.subscribe();
        discovery.browse([ServiceKind::Server])?;
        let stop = Arc::new(AtomicBool::new(false));
        let own_id = own_id.to_owned();
        let thread = {
            let stop = Arc::clone(&stop);
            std::thread::Builder::new()
                .name("new-servers".into())
                .spawn(move || {
                    let mut watcher = NewServerWatcher::new([own_id]);
                    while !stop.load(Ordering::Relaxed) {
                        match found.recv_timeout(Duration::from_millis(250)) {
                            Ok(event) => {
                                let Some(server) = watcher.on_event(&event) else {
                                    continue;
                                };
                                let Some(address) = server.address() else {
                                    continue;
                                };
                                if !auth.has_admin() {
                                    // Nobody to tell yet; tell once set up.
                                    watcher.forget(&server.id);
                                    continue;
                                }
                                tracing::info!(
                                    server = %server.id,
                                    %address,
                                    "a new server on the LAN waits to be set up"
                                );
                                events.server_discovered(ServerDiscovered {
                                    server_id: server.id,
                                    name: server.name,
                                    address,
                                    fingerprint: server.fingerprint,
                                    api_major: server.api_version,
                                });
                            }
                            Err(RecvTimeoutError::Timeout) => {}
                            Err(RecvTimeoutError::Disconnected) => break,
                        }
                    }
                    drop(discovery);
                })
                .map_err(|e| DiscoveryError::Mdns(e.to_string()))?
        };
        Ok(Self {
            stop,
            thread: Some(thread),
        })
    }

    /// Stops browsing (blocking).
    pub fn stop(mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

/// Tells the push relay at `url` that a new server appeared on this
/// network (blocking). Failures are logged: the free paths still work.
pub fn announce_to_relay(url: &str) {
    match HttpRelay::new(url, None).announce_new_server() {
        Ok(()) => tracing::info!("told the push relay about this new server"),
        Err(e) => tracing::warn!(error = %e, "push relay announcement failed"),
    }
}
