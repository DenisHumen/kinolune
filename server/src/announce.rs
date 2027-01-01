// SPDX-License-Identifier: MPL-2.0
//! mDNS/DNS-SD announcement of the server: `_projectalpha._tcp` with the TXT
//! schema of `pa_discovery::ServerTxt` (SRV-004, ADR-0019).

use pa_discovery::{
    Advertiser, Announcement, DiscoveryError, Fingerprint, LABEL_MAX, MdnsConfig, Registration,
    ServerTxt,
};

/// Major version of the HTTP API (`/api/v1`), TXT `v`.
pub const API_VERSION: u32 = crate::api::API_MAJOR;

/// Name used when neither the config nor the OS gives one.
const FALLBACK_NAME: &str = "Kinolune";

/// A running announcement. Stop it with [`Announcer::stop`] (blocking: it
/// waits up to a second for the goodbye packet).
pub struct Announcer {
    advertiser: Advertiser,
    registration: Registration,
    instance: String,
    port: u16,
    txt: std::sync::Mutex<ServerTxt>,
}

impl Announcer {
    /// Starts announcing server `id` on `port`. `needs_setup`: no owner
    /// yet, TXT `setup=1` (SRV-021). `family`: the id of the server family
    /// this server is in, TXT `fam` (SRV-022).
    pub fn start(
        mdns: &MdnsConfig,
        name: &str,
        id: &str,
        port: u16,
        fingerprint: Option<Fingerprint>,
        needs_setup: bool,
        family: Option<String>,
    ) -> Result<Self, DiscoveryError> {
        let txt = ServerTxt {
            id: id.to_owned(),
            api_version: API_VERSION,
            name: Some(name.to_owned()),
            fingerprint: fingerprint.map(|fp| fp.to_string()),
            needs_setup,
            family,
        };
        let instance = instance_name(name);
        let advertiser = Advertiser::with_config(mdns)?;
        let registration =
            match advertiser.announce(&Announcement::server(instance.clone(), port, &txt)) {
                Ok(registration) => registration,
                Err(e) => {
                    advertiser.shutdown();
                    return Err(e);
                }
            };
        Ok(Self {
            advertiser,
            registration,
            instance,
            port,
            txt: std::sync::Mutex::new(txt),
        })
    }

    /// Whether the announcement says "not set up yet" (TXT `setup=1`).
    pub fn needs_setup(&self) -> bool {
        self.txt
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .needs_setup
    }

    /// Announces the server as set up or not (SRV-021): the apps on the
    /// LAN see the same service with the new TXT. Blocking.
    pub fn set_needs_setup(&self, needs_setup: bool) -> Result<(), DiscoveryError> {
        let mut txt = self
            .txt
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if txt.needs_setup == needs_setup {
            return Ok(());
        }
        let next = ServerTxt {
            needs_setup,
            ..txt.clone()
        };
        self.registration.update(&Announcement::server(
            self.instance.clone(),
            self.port,
            &next,
        ))?;
        *txt = next;
        Ok(())
    }

    /// Announces the new name, TXT `name` (UI-086). The instance keeps the
    /// old one until the next start: apps show the TXT. Blocking.
    pub fn set_name(&self, name: &str) -> Result<(), DiscoveryError> {
        let mut txt = self
            .txt
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if txt.name.as_deref() == Some(name) {
            return Ok(());
        }
        let next = ServerTxt {
            name: Some(name.to_owned()),
            ..txt.clone()
        };
        self.registration.update(&Announcement::server(
            self.instance.clone(),
            self.port,
            &next,
        ))?;
        *txt = next;
        Ok(())
    }

    /// Announces the server family this server is in, TXT `fam`
    /// (SRV-025: the owner changes it from an app). Blocking.
    pub fn set_family(&self, family: Option<&str>) -> Result<(), DiscoveryError> {
        let mut txt = self
            .txt
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if txt.family.as_deref() == family {
            return Ok(());
        }
        let next = ServerTxt {
            family: family.map(str::to_owned),
            ..txt.clone()
        };
        self.registration.update(&Announcement::server(
            self.instance.clone(),
            self.port,
            &next,
        ))?;
        *txt = next;
        Ok(())
    }

    /// DNS-SD full name as announced.
    pub fn fullname(&self) -> &str {
        self.registration.fullname()
    }

    /// Withdraws the service (goodbye packet) and stops the daemon.
    pub fn stop(self) {
        drop(self.registration);
        self.advertiser.shutdown();
    }
}

/// The configured name, else the host name, else "Kinolune".
pub fn display_name(configured: Option<&str>) -> String {
    configured
        .map(str::trim)
        .filter(|n| !n.is_empty())
        .map(str::to_owned)
        .or_else(host_name)
        .unwrap_or_else(|| FALLBACK_NAME.to_owned())
}

/// One DNS label: at most 63 bytes, cut on a character boundary.
pub fn instance_name(name: &str) -> String {
    let mut end = name.len().min(LABEL_MAX);
    while !name.is_char_boundary(end) {
        end -= 1;
    }
    let cut = name[..end].trim();
    if cut.is_empty() {
        FALLBACK_NAME.to_owned()
    } else {
        cut.to_owned()
    }
}

fn host_name() -> Option<String> {
    let from_file = ["/proc/sys/kernel/hostname", "/etc/hostname"]
        .iter()
        .find_map(|p| std::fs::read_to_string(p).ok());
    from_file
        .or_else(|| std::env::var("COMPUTERNAME").ok())
        .or_else(|| std::env::var("HOSTNAME").ok())
        .map(|n| n.trim().to_owned())
        .filter(|n| !n.is_empty() && n != "localhost" && !is_container_id(n))
}

/// Docker calls a container without a name of its own by twelve hex digits
/// (`84c11fbfd11f`): no name for a person (BUG-761).
fn is_container_id(name: &str) -> bool {
    name.len() == 12 && name.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        assert_eq!(display_name(Some(" Den ")), "Den");
        assert!(!display_name(Some("  ")).is_empty());
        assert!(!display_name(None).is_empty());
        let long = "ё".repeat(40); // 80 bytes
        let cut = instance_name(&long);
        assert!(cut.len() <= LABEL_MAX);
        assert_eq!(cut, "ё".repeat(31));
        assert_eq!(instance_name(" "), FALLBACK_NAME);
        assert!(is_container_id("84c11fbfd11f"));
        for name in ["nas", "deadbeef", "living-room1", "84C11FBFD11F"] {
            assert!(!is_container_id(name), "{name}");
        }
    }
}
