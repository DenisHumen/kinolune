// SPDX-License-Identifier: MPL-2.0
//! Finding a LAN server again after its address changed (BUG-004).
//!
//! A source picked in «В этой сети» is saved by the IP that answered
//! (`smb://192.168.1.20/media`): connecting by IP is fast and works where
//! `.local` names do not resolve (Android). Its stable name is kept next to
//! it: [`SourceOptions::lan_name`](crate::SourceOptions::lan_name) (the
//! mDNS host `nas.local`, the NetBIOS or WS-Discovery computer name, or the
//! UDN of a DLNA server), or the server id of a Jellyfin, Emby or Plex
//! source. When the IP stops answering (DHCP gave the server another one),
//! [`SourceManager::connect`] asks a [`LanResolver`] for the server by that
//! name, saves the new address and connects there, without the user.
//!
//! Sources saved by IP before BUG-004 keep working; a check
//! ([`SourceManager::check`]) that reaches one asks the network for the
//! name of the computer at its IP and keeps it for next time.
//!
//! The own Kinolune server needs no name (BUG-887): it announces the
//! fingerprint of its certificate, and the source has that one pinned. An
//! address found this way is saved only after the server there has shown
//! this very certificate.

use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, ToSocketAddrs};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use pa_discovery::{Discovery, DiscoveryError, ServiceKind};
use pa_remote::{Fingerprint, Trust};
use pa_vfs::{Vfs, VfsPath};

use crate::{Source, SourceKind};

/// How long one search of the LAN waits for answers.
const SEARCH_WAIT: Duration = Duration::from_millis(2500);

/// How long the system resolver may take for a name.
const RESOLVE_TIMEOUT: Duration = Duration::from_secs(3);

/// How long a server found on the LAN may still name more of its addresses.
const MORE_ADDRESSES: Duration = Duration::from_millis(300);

/// How long a Kinolune server may take to show its certificate at an address
/// found on the LAN.
const SHOW_TIMEOUT: Duration = Duration::from_secs(2);

/// A Kinolune server that was asked whether it is still there is not asked
/// again for this long: a film is opened many times in a row.
const ASK_AGAIN: Duration = Duration::from_secs(10);

/// A Kinolune server reached from outside is looked for at home again after
/// this long in the same network: an answer over Wi-Fi may be lost, and on
/// Android none comes before the app holds the multicast lock.
const HOME_AGAIN: Duration = Duration::from_secs(5 * 60);

/// Finds LAN servers by their stable name. The default,
/// [`NetworkResolver`], asks the network; tests use their own.
pub trait LanResolver: Send + Sync {
    /// The current address of the computer called `name`: an mDNS host
    /// (`nas.local`) or a NetBIOS / WS-Discovery name (`NAS`).
    fn host(&self, name: &str) -> Option<IpAddr>;

    /// The current address (`http(s)://ip:port`) of the Jellyfin, Emby or
    /// Plex server with this id.
    fn media_server(&self, kind: SourceKind, id: &str) -> Option<String>;

    /// The current description URL of the DLNA server with this UDN.
    fn dlna(&self, udn: &str) -> Option<String>;

    /// The current addresses (`https://ip:port`) of the Kinolune servers that
    /// announce the certificate `pin`, best first. Anybody can announce it:
    /// the caller checks the certificate itself.
    fn kinolune(&self, _pin: Fingerprint) -> Vec<String> {
        Vec::new()
    }

    /// The stable name of the server behind the address of `source` (a
    /// source saved by IP before BUG-004): the computer name at its IP, or
    /// the UDN of a DLNA server.
    fn name_of(&self, source: &Source, ip: IpAddr) -> Option<String>;
}

/// Asks the network: the system resolver (mDNS `.local` names on Apple
/// systems, Windows, Android 12+ and Linux with nss-mdns; NetBIOS names on
/// Windows), then a NetBIOS / WS-Discovery search of the LAN (Samba and
/// Windows on every system), the UDP auto-discovery of Jellyfin, Emby and
/// Plex, SSDP for DLNA, and mDNS for our own server. Every call blocks for a
/// few seconds at most.
#[derive(Debug, Clone, Copy, Default)]
pub struct NetworkResolver;

impl NetworkResolver {
    fn lan(hosts: Vec<Ipv4Addr>) -> Vec<pa_lan_probe::LanService> {
        pa_lan_probe::discover(&pa_lan_probe::Options {
            wait: SEARCH_WAIT,
            hosts,
            ..pa_lan_probe::Options::default()
        })
        .unwrap_or_default()
    }

    fn dlna_servers() -> Vec<pa_dlna::MediaServer> {
        pa_dlna::discover(&pa_dlna::SearchOptions {
            wait: SEARCH_WAIT,
            ..pa_dlna::SearchOptions::default()
        })
        .unwrap_or_default()
    }
}

/// mDNS as the app itself browses it: the system's Bonjour where our own
/// multicast is refused (BUG-491).
fn mdns() -> Result<Discovery, DiscoveryError> {
    #[cfg(any(target_os = "ios", target_os = "tvos"))]
    let backend = pa_discovery::PlatformBackend::new(std::sync::Arc::new(
        pa_discovery::SystemBonjour::new().map_err(DiscoveryError::Platform)?,
    ));
    #[cfg(not(any(target_os = "ios", target_os = "tvos")))]
    let backend = pa_discovery::MdnsBackend::new()?;
    Ok(Discovery::new(backend, Vec::<String>::new()))
}

/// The addresses of the servers that announce `pin`, looked for during `wait`.
fn announced(discovery: &Discovery, pin: Fingerprint, wait: Duration) -> Vec<String> {
    let events = discovery.subscribe();
    if discovery.browse([ServiceKind::Server]).is_err() {
        return Vec::new();
    }
    let mut until = Instant::now() + wait;
    let mut found = Vec::new();
    while events
        .recv_timeout(until.saturating_duration_since(Instant::now()))
        .is_ok()
    {
        found = discovery
            .services_of(ServiceKind::Server)
            .iter()
            .filter(|s| {
                let txt = s.server_txt().ok().and_then(|t| t.fingerprint);
                txt.and_then(|fp| fp.parse().ok()) == Some(pin)
            })
            .flat_map(|s| s.addresses.iter().map(|ip| (*ip, s.port)))
            // Without its network card a link-local IPv6 address leads nowhere.
            .filter(|(ip, _)| !matches!(ip, IpAddr::V6(a) if a.is_unicast_link_local()))
            .map(|(ip, port)| format!("https://{}", SocketAddr::new(ip, port)))
            .collect();
        if !found.is_empty() {
            until = until.min(Instant::now() + MORE_ADDRESSES);
        }
    }
    found
}

/// The system resolver, given up after [`RESOLVE_TIMEOUT`] (a lookup that
/// hangs keeps its thread, not the caller).
fn system_resolve(name: &str) -> Option<IpAddr> {
    let (tx, rx) = mpsc::channel();
    let name = name.to_owned();
    std::thread::Builder::new()
        .name("pa-sources-resolve".into())
        .spawn(move || {
            let found = (name.as_str(), 0)
                .to_socket_addrs()
                .ok()
                .and_then(|mut a| a.next())
                .map(|a| a.ip());
            let _ = tx.send(found);
        })
        .ok()?;
    rx.recv_timeout(RESOLVE_TIMEOUT).ok().flatten()
}

/// Whether a computer name from the LAN is `name` (`NAS` for `nas.local`,
/// case-insensitive).
pub(crate) fn same_computer(found: &str, name: &str) -> bool {
    let short = |n: &str| {
        let n = n.trim_end_matches('.');
        n.strip_suffix(".local").unwrap_or(n).to_lowercase()
    };
    !found.is_empty() && short(found) == short(name)
}

impl LanResolver for NetworkResolver {
    fn host(&self, name: &str) -> Option<IpAddr> {
        if let Some(ip) = system_resolve(name) {
            return Some(ip);
        }
        Self::lan(Vec::new())
            .into_iter()
            .find(|s| s.kind == pa_lan_probe::ServiceKind::Smb && same_computer(&s.name, name))
            .map(|s| IpAddr::V4(s.host))
    }

    fn media_server(&self, kind: SourceKind, id: &str) -> Option<String> {
        let want = match kind {
            SourceKind::Jellyfin => pa_lan_probe::ServiceKind::Jellyfin,
            SourceKind::Emby => pa_lan_probe::ServiceKind::Emby,
            SourceKind::Plex => pa_lan_probe::ServiceKind::Plex,
            _ => return None,
        };
        Self::lan(Vec::new())
            .into_iter()
            .find(|s| s.kind == want && s.id.as_deref() == Some(id))
            .map(|s| s.url)
    }

    fn dlna(&self, udn: &str) -> Option<String> {
        Self::dlna_servers()
            .into_iter()
            .find(|s| s.udn.eq_ignore_ascii_case(udn))
            .map(|s| s.location.to_string())
    }

    fn kinolune(&self, pin: Fingerprint) -> Vec<String> {
        mdns().map_or_else(|_| Vec::new(), |d| announced(&d, pin, SEARCH_WAIT))
    }

    fn name_of(&self, source: &Source, ip: IpAddr) -> Option<String> {
        match source.kind {
            SourceKind::Dlna => Self::dlna_servers()
                .into_iter()
                .find(|s| s.location.as_str() == source.uri)
                .map(|s| s.udn),
            _ => {
                let IpAddr::V4(v4) = ip else { return None };
                Self::lan(vec![v4])
                    .into_iter()
                    .find(|s| {
                        s.kind == pa_lan_probe::ServiceKind::Smb
                            && s.host == v4
                            // A computer without a name is listed by its IP.
                            && s.name.parse::<IpAddr>().is_err()
                    })
                    .map(|s| s.name)
            }
        }
    }
}

/// How a source can be found again.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Identity {
    /// A computer name (SMB, WebDAV, SFTP, FTP, NFS).
    Host(String),
    /// The UDN of a DLNA server.
    Dlna(String),
    /// The id of a Jellyfin, Emby or Plex server.
    MediaServer(String),
}

/// The stable name of a source, if it has one.
pub(crate) fn identity(s: &Source) -> Option<Identity> {
    let name = s.options.lan_name.clone().filter(|n| !n.trim().is_empty());
    match s.kind {
        SourceKind::Smb
        | SourceKind::WebDav
        | SourceKind::Sftp
        | SourceKind::Ftp
        | SourceKind::Nfs => name.map(Identity::Host),
        SourceKind::Dlna => name.map(Identity::Dlna),
        SourceKind::Jellyfin | SourceKind::Emby => s
            .options
            .jellyfin
            .as_ref()
            .map(|j| j.server_id.clone())
            .filter(|id| !id.is_empty())
            .map(Identity::MediaServer),
        SourceKind::Plex => s
            .options
            .plex
            .as_ref()
            .map(|p| p.server_id.clone())
            .filter(|id| !id.is_empty())
            .map(Identity::MediaServer),
        _ => None,
    }
}

/// The IP in the address of a source, if it is saved by IP.
pub(crate) fn ip_of(uri: &str) -> Option<IpAddr> {
    // `smb://` is not a special scheme: its host is opaque text to `url`.
    let url = url::Url::parse(uri).ok()?;
    let host = url.host_str()?;
    host.trim_start_matches('[')
        .trim_end_matches(']')
        .parse()
        .ok()
}

/// `uri` with its host replaced by `ip` (port, path and the rest kept).
pub(crate) fn with_host(uri: &str, ip: IpAddr) -> Option<String> {
    let mut url = url::Url::parse(uri).ok()?;
    url.set_ip_host(ip).ok()?;
    Some(url.to_string())
}

/// Whether a probe failure means the server is not at this address (rather
/// than a refused login or a missing folder).
pub(crate) fn is_unreachable(e: &pa_vfs::VfsError) -> bool {
    e.kind().is_transient()
}

/// One cheap request that needs the server: the root of a file share, the
/// library list of a media server.
pub(crate) fn probe(kind: SourceKind, vfs: &dyn Vfs) -> pa_vfs::Result<()> {
    if matches!(
        kind,
        SourceKind::Jellyfin | SourceKind::Emby | SourceKind::Plex
    ) {
        vfs.list(&VfsPath::root()).map(|_| ())
    } else {
        vfs.stat(&VfsPath::root()).map(|_| ())
    }
}

/// The certificate by which the own server `s` is found again. `None`: it
/// has none of its own, or its address is not one of a home network. A name
/// on the internet or a VPN address must not give way to an address that
/// works only at home.
pub(crate) fn home_pin(s: &Source) -> Option<Fingerprint> {
    if s.kind != SourceKind::Kinolune || !s.uri.starts_with("https://") || !at_home(&s.uri) {
        return None;
    }
    s.options.tls_pin.as_deref()?.trim().parse().ok()
}

fn at_home(uri: &str) -> bool {
    match ip_of(uri) {
        Some(IpAddr::V4(a)) => a.is_private() || a.is_link_local() || a.is_loopback(),
        Some(IpAddr::V6(a)) => a.is_unique_local() || a.is_unicast_link_local() || a.is_loopback(),
        None => url::Url::parse(uri).is_ok_and(|url| {
            url.host_str().is_some_and(|name| {
                !name.contains('.')
                    || [".local", ".lan", ".home.arpa"]
                        .iter()
                        .any(|end| name.ends_with(end))
            })
        }),
    }
}

/// The new address of the own server `s` with certificate `pin`. The server
/// has shown that certificate there; nothing secret was sent.
pub(crate) fn find_kinolune(
    resolver: &dyn LanResolver,
    s: &Source,
    pin: Fingerprint,
) -> Option<String> {
    let shows = pa_remote::access::health_reach(SHOW_TIMEOUT);
    home_first(s, &resolver.kinolune(pin))
        .into_iter()
        .find(|a| shows(a, Trust::Pinned(pin)).is_ok())
}

/// The `announced` addresses to try for `s`. Those of a home network go
/// first: a source saved by a VPN address or a public IPv6 one is not looked
/// for again when that changes ([`home_pin`]).
fn home_first(s: &Source, announced: &[String]) -> Vec<String> {
    let mut to_try: Vec<String> = announced
        .iter()
        .filter_map(|a| crate::normalize_address(s.kind, a).ok())
        .filter(|a| a.starts_with("https://") && *a != s.uri)
        .collect();
    to_try.sort_by_key(|a| !at_home(a));
    to_try
}

/// What was already asked in this run.
#[derive(Debug, Default)]
pub(crate) struct Asked {
    /// Sources whose name was looked for (one search per source and run, so
    /// a NAS without a name does not slow every check).
    names: HashSet<i64>,
    /// When a Kinolune server was asked last whether it is still there.
    there: HashMap<i64, Instant>,
    /// When, and in which network epoch, a Kinolune server reached from
    /// outside was looked for at home.
    home: HashMap<i64, (u64, Instant)>,
}

impl Asked {
    /// `true` the first time for `id`.
    pub(crate) fn first(&mut self, id: i64) -> bool {
        self.names.insert(id)
    }

    /// `true` if server `id` was not asked in the last [`ASK_AGAIN`].
    pub(crate) fn still_there(&mut self, id: i64) -> bool {
        let now = Instant::now();
        if self
            .there
            .get(&id)
            .is_some_and(|t| now.duration_since(*t) < ASK_AGAIN)
        {
            return false;
        }
        self.there.insert(id, now);
        true
    }

    /// `true` if server `id` was not looked for at home in this network
    /// `epoch`, or [`HOME_AGAIN`] before `now`.
    pub(crate) fn at_home(&mut self, id: i64, epoch: u64, now: Instant) -> bool {
        if self
            .home
            .get(&id)
            .is_some_and(|(e, t)| *e == epoch && now.duration_since(*t) < HOME_AGAIN)
        {
            return false;
        }
        self.home.insert(id, (epoch, now));
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_match_without_case_and_local() {
        assert!(same_computer("NAS", "nas.local"));
        assert!(same_computer("nas", "NAS"));
        assert!(same_computer("Nas.local.", "nas"));
        assert!(!same_computer("NAS2", "nas.local"));
        assert!(!same_computer("", "nas"));
    }

    #[test]
    fn host_is_replaced_and_port_kept() {
        let ip: IpAddr = "192.168.1.30".parse().unwrap();
        assert_eq!(
            with_host("smb://192.168.1.20/media/Films", ip).unwrap(),
            "smb://192.168.1.30/media/Films"
        );
        assert_eq!(
            with_host("http://192.168.1.20:8080/dav", ip).unwrap(),
            "http://192.168.1.30:8080/dav"
        );
        let v6: IpAddr = "fd00::5".parse().unwrap();
        assert_eq!(
            with_host("smb://nas.local:1445/media", v6).unwrap(),
            "smb://[fd00::5]:1445/media"
        );
        assert_eq!(
            ip_of("smb://192.168.1.20/media"),
            "192.168.1.20".parse().ok()
        );
        assert_eq!(ip_of("smb://nas.local/media"), None);
    }

    #[test]
    fn only_a_home_address_gives_way_to_another() {
        for home in [
            "https://192.168.1.20:8487",
            "https://10.0.0.4:8487",
            "https://[fd00::5]:8487",
            "https://kinolune.local:8487",
            "https://nas:8487",
        ] {
            assert!(at_home(home), "{home}");
        }
        for other in [
            "https://films.example.com:8487",
            "https://203.0.113.9:8487",
            // Tailscale.
            "https://100.101.102.103:8487",
            "https://[2001:db8::5]:8487",
        ] {
            assert!(!at_home(other), "{other}");
        }
    }

    #[test]
    fn a_home_address_is_tried_before_a_vpn_or_public_one() {
        let m = crate::SourceManager::new(
            pa_library::open_in_memory().unwrap(),
            std::sync::Arc::new(pa_secrets::MemoryStore::new()),
        );
        let old = "https://192.168.1.20:8487";
        let s = m
            .create(crate::NewSource::new(SourceKind::Kinolune, "Home", old))
            .unwrap();
        let announced = [
            "https://100.101.102.103:8487",
            old,
            "http://192.168.1.30:8487",
            "https://192.168.1.30:8487",
            "https://[2001:db8::5]:8487",
            "https://[fd00::5]:8487",
        ]
        .map(str::to_owned);
        assert_eq!(
            home_first(&s, &announced),
            [
                "https://192.168.1.30:8487",
                "https://[fd00::5]:8487",
                "https://100.101.102.103:8487",
                "https://[2001:db8::5]:8487",
            ]
        );
    }

    #[test]
    fn a_server_reached_from_outside_is_looked_for_again_later() {
        let mut asked = Asked::default();
        let now = Instant::now();
        assert!(asked.at_home(1, 0, now));
        assert!(!asked.at_home(1, 0, now + Duration::from_secs(60)));
        assert!(
            asked.at_home(1, 1, now + Duration::from_secs(61)),
            "network"
        );
        assert!(asked.at_home(1, 1, now + Duration::from_secs(61) + HOME_AGAIN));
    }

    /// Two servers on a private mDNS port of the loopback interface.
    #[test]
    fn the_own_server_is_found_by_its_certificate() {
        use pa_discovery::{
            Advertiser, Announcement, Interfaces, MdnsBackend, MdnsConfig, ServerTxt,
        };
        let port = std::net::UdpSocket::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        let config = MdnsConfig {
            port: Some(port),
            interfaces: Interfaces::LoopbackOnly,
            multicast_lock: None,
        };
        let announcer = Advertiser::with_config(&config).unwrap();
        let (mine, other) = (Fingerprint::of_der(b"mine"), Fingerprint::of_der(b"other"));
        let announce = |name: &str, port: u16, fp: Fingerprint| {
            let txt = ServerTxt {
                id: name.to_owned(),
                api_version: 1,
                name: Some(name.to_owned()),
                fingerprint: Some(fp.to_string()),
                needs_setup: false,
                family: None,
            };
            announcer
                .announce(&Announcement::server(name, port, &txt))
                .unwrap()
        };
        let _other = announce("other", 8001, other);
        let _mine = announce("mine", 8002, mine);
        let look = |pin| {
            let d = Discovery::new(
                MdnsBackend::with_config(config.clone()).unwrap(),
                Vec::<String>::new(),
            );
            announced(&d, pin, Duration::from_secs(5))
        };
        assert_eq!(look(mine), ["https://127.0.0.1:8002"]);
        assert!(look(Fingerprint::of_der(b"nobody")).is_empty());
    }
}
