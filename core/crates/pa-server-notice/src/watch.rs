// SPDX-License-Identifier: MPL-2.0
//! Picks new, not yet set up Kinolune servers out of discovery events.

use std::collections::{HashMap, HashSet};
use std::net::IpAddr;

use pa_discovery::{DiscoveredService, DiscoveryEvent, ServiceKind};

/// A Kinolune server on the LAN that has no owner yet (TXT `setup=1`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NewServer {
    /// TXT `id`.
    pub id: String,
    /// TXT `name`, else the instance name.
    pub name: String,
    /// Best address first.
    pub addresses: Vec<IpAddr>,
    /// Port of the API.
    pub port: u16,
    /// TXT `fp`: the certificate to pin; `None` without TLS.
    pub fingerprint: Option<String>,
    /// TXT `v`: API major.
    pub api_version: u32,
}

impl NewServer {
    /// The server of `service` if it is ours and waits to be set up.
    pub fn from_service(service: &DiscoveredService) -> Option<Self> {
        if service.kind != ServiceKind::Server {
            return None;
        }
        let txt = service.server_txt().ok()?;
        if !txt.needs_setup || !crate::link::valid_id(&txt.id) {
            return None;
        }
        Some(Self {
            name: txt
                .name
                .clone()
                .filter(|n| !n.trim().is_empty())
                .unwrap_or_else(|| service.instance.clone()),
            id: txt.id,
            addresses: service.addresses.clone(),
            port: service.port,
            fingerprint: txt.fingerprint,
            api_version: txt.api_version,
        })
    }

    /// `https://ip:port` (`http://` without a fingerprint); `None` before an
    /// address is known.
    pub fn address(&self) -> Option<String> {
        let ip = self.addresses.first()?;
        let scheme = if self.fingerprint.is_some() {
            "https"
        } else {
            "http"
        };
        Some(match ip {
            IpAddr::V4(v4) => format!("{scheme}://{v4}:{}", self.port),
            IpAddr::V6(v6) => format!("{scheme}://[{v6}]:{}", self.port),
        })
    }
}

/// Feeds on [`DiscoveryEvent`]s and reports each new server once.
#[derive(Debug, Default)]
pub struct NewServerWatcher {
    own: HashSet<String>,
    reported: HashSet<String>,
    /// Instance (lowercase) → id, so a server that comes back after it was
    /// set up and reset is not mistaken for another one.
    instances: HashMap<String, String>,
}

impl NewServerWatcher {
    /// A watcher that ignores servers `own_ids` (this server itself).
    pub fn new<I: Into<String>>(own_ids: impl IntoIterator<Item = I>) -> Self {
        Self {
            own: own_ids.into_iter().map(Into::into).collect(),
            ..Self::default()
        }
    }

    /// The server `event` makes newly visible, if it waits to be set up
    /// and was not reported before by this watcher.
    pub fn on_event(&mut self, event: &DiscoveryEvent) -> Option<NewServer> {
        let service = match event {
            DiscoveryEvent::Found(s) | DiscoveryEvent::Updated(s) => s,
            DiscoveryEvent::Lost { kind, instance } => {
                if *kind == ServiceKind::Server {
                    self.instances.remove(&instance.to_lowercase());
                }
                return None;
            }
        };
        let server = NewServer::from_service(service)?;
        if server.addresses.is_empty() || self.own.contains(&server.id) {
            return None;
        }
        self.instances
            .insert(service.instance.to_lowercase(), server.id.clone());
        self.reported.insert(server.id.clone()).then_some(server)
    }

    /// Forgets that `id` was reported (it may be reported again).
    pub fn forget(&mut self, id: &str) {
        self.reported.remove(id);
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use pa_discovery::{ServerTxt, Txt};

    pub(crate) fn server(instance: &str, id: &str, setup: bool) -> DiscoveredService {
        let txt = ServerTxt {
            id: id.to_owned(),
            api_version: 1,
            name: Some(instance.to_owned()),
            fingerprint: Some("sha256:00".to_owned()),
            needs_setup: setup,
            family: None,
        };
        DiscoveredService::new(
            ServiceKind::Server,
            instance,
            "kino.local.",
            8443,
            ["192.168.1.20".parse().unwrap()],
            Txt::from_pairs(txt.to_pairs()),
        )
    }

    #[test]
    fn reports_a_new_server_once() {
        let mut w = NewServerWatcher::new(["me"]);
        let found = w
            .on_event(&DiscoveryEvent::Found(server("Den", "new-1", true)))
            .unwrap();
        assert_eq!(found.id, "new-1");
        assert_eq!(found.name, "Den");
        assert_eq!(
            found.address().as_deref(),
            Some("https://192.168.1.20:8443")
        );
        // Re-announced (TTL refresh): not again.
        assert!(
            w.on_event(&DiscoveryEvent::Updated(server("Den", "new-1", true)))
                .is_none()
        );
        // Gone and back: still not again in this run.
        assert!(
            w.on_event(&DiscoveryEvent::Lost {
                kind: ServiceKind::Server,
                instance: "Den".into()
            })
            .is_none()
        );
        assert!(
            w.on_event(&DiscoveryEvent::Found(server("Den", "new-1", true)))
                .is_none()
        );
        w.forget("new-1");
        assert!(
            w.on_event(&DiscoveryEvent::Found(server("Den", "new-1", true)))
                .is_some()
        );
    }

    #[test]
    fn ignores_set_up_own_and_foreign_services() {
        let mut w = NewServerWatcher::new(["me"]);
        assert!(
            w.on_event(&DiscoveryEvent::Found(server("Old", "old", false)))
                .is_none()
        );
        assert!(
            w.on_event(&DiscoveryEvent::Found(server("Me", "me", true)))
                .is_none()
        );
        let mut smb = server("NAS", "nas", true);
        smb.kind = ServiceKind::Smb;
        assert!(w.on_event(&DiscoveryEvent::Found(smb)).is_none());
        let mut bad = server("Bad", "../../etc", true);
        bad.kind = ServiceKind::Server;
        assert!(w.on_event(&DiscoveryEvent::Found(bad)).is_none());
        // A set-up server that is reset later shows up as new.
        assert!(
            w.on_event(&DiscoveryEvent::Updated(server("Old", "old", true)))
                .is_some()
        );
    }
}
