// SPDX-License-Identifier: MPL-2.0
//! Addresses of the project's own services, in one place (ADR-0226, SUB-034).
//!
//! This is the only module of the core that may name `kinolune.com`
//! (`tools/ci/check_domain.py` fails CI otherwise). Every crate that talks to
//! a service of ours takes its address from here, so moving a service means
//! changing one constant.
//!
//! Three groups:
//!
//! - **Built into the app** (ADR-0226): [`API`] (the account, the
//!   subscription and the discovery document) and [`RELAY_DEFAULTS`]. Both
//!   are Kinolune+ only (ADR-0136, ADR-0228): free features never use them.
//! - **From the discovery document** (`GET {API}/v1/endpoints`): every
//!   other service (`auth`, `push`, `sync`, `stats`, …). [`Endpoints`] parses
//!   the document and fills what it lacks from the cached copy or from
//!   [`Endpoints::fallback`].
//! - **Static hosting in use today**: the update manifests and the remote
//!   config are served by GitHub Pages ([`UPDATES_BASE`], [`CONFIG_MIRRORS`]).
//!   Their future `kinolune.com` addresses are here too ([`planned`]); they
//!   are not used until the owner creates the DNS records, then the active
//!   constant is switched to the planned one (`docs/dev/endpoints.md`).
//!
//! No address here is fetched by this crate: it holds strings and parses the
//! discovery document; the callers own the network.

use serde::Deserialize;

/// The project's domain (ADR-0226). Every address of [`Endpoints`] must be
/// this host or one of its subdomains.
pub const DOMAIN: &str = "kinolune.com";

/// The single entry point of the app into our backend: account, subscription,
/// settings, discovery document. The API version lives in the path (`/v1/…`).
pub const API: &str = "https://api.kinolune.com";

/// Path of the discovery document under [`API`].
pub const DISCOVERY_PATH: &str = "/v1/endpoints";

/// Our iroh relays for access from outside the home (ADR-0225), Kinolune+
/// only. Regional relays (`relay-eu`, `relay-us`) come later from the
/// discovery document.
pub const RELAY_DEFAULTS: &[&str] = &["https://relay.kinolune.com"];

/// Root of the project's GitHub Pages: the site, the signed manifests and
/// the APT/RPM repositories today.
pub const PAGES_BASE: &str = "https://denishumen.github.io/kinolune";

/// Host of [`PAGES_BASE`] (the `parent` of the Twitch embed page).
pub const PAGES_HOST: &str = "denishumen.github.io";

/// Where the signed update manifests live **now**:
/// `{UPDATES_BASE}/app/{stable,beta}/releases.json` (+ `.minisig`).
/// Switch to [`planned::UPDATE`] once `update.kinolune.com` serves the same
/// files (`docs/dev/endpoints.md`).
pub const UPDATES_BASE: &str = "https://denishumen.github.io/kinolune/updates";

/// Raw files of `main`: the first mirror of the remote config.
pub const CONFIG_RAW: &str = "https://raw.githubusercontent.com/DenisHumen/kinolune/main/config";

/// The remote config on Pages: the second mirror.
pub const CONFIG_PAGES: &str = "https://denishumen.github.io/kinolune/config";

/// Mirrors of the signed remote config, tried in order **now**. Once
/// `config.kinolune.com` serves the files, [`planned::CONFIG`] goes first
/// here; GitHub stays as the fallback (the document is signed, so a mirror
/// cannot change it).
pub const CONFIG_MIRRORS: &[&str] = &[CONFIG_RAW, CONFIG_PAGES];

/// Addresses on `kinolune.com` that the DNS does not serve yet (2026-12-08:
/// the domain is delegated, no records). **Not used by any request** until
/// the owner creates the records and an active constant above is switched
/// to one of these.
pub mod planned {
    /// The site: download, donations, about (`www` redirects here).
    pub const SITE: &str = "https://kinolune.com";
    /// Documentation and guides.
    pub const DOCS: &str = "https://docs.kinolune.com";
    /// Builds; redirects to GitHub Releases at first.
    pub const DOWNLOAD: &str = "https://download.kinolune.com";
    /// Update manifests (replaces [`super::UPDATES_BASE`]); same layout:
    /// `/app/{stable,beta}/releases.json`.
    pub const UPDATE: &str = "https://update.kinolune.com";
    /// Remote config (goes first in [`super::CONFIG_MIRRORS`]).
    pub const CONFIG: &str = "https://config.kinolune.com";
}

/// The discovery document's URL.
pub fn discovery_url() -> String {
    format!("{API}{DISCOVERY_PATH}")
}

/// Addresses of the Kinolune+ services, as the discovery document gives them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Endpoints {
    /// Account, subscription, settings ([`API`]).
    pub api: String,
    /// Sign-in with Apple and Google, tokens (ADR-0222).
    pub auth: String,
    /// iroh relays, in order of preference.
    pub relays: Vec<String>,
    /// Push notifications (APNs, FCM).
    pub push: String,
    /// Cloud sync and backup (E2E).
    pub sync: String,
    /// Anonymous install statistics (ADR-0136).
    pub stats: String,
}

/// Wire form of the discovery document; every field is optional, so a new
/// backend may drop or add services without breaking old apps.
#[derive(Debug, Default, Deserialize)]
struct Document {
    #[serde(default)]
    api: Option<String>,
    #[serde(default)]
    auth: Option<String>,
    #[serde(default)]
    relays: Option<Vec<String>>,
    #[serde(default)]
    push: Option<String>,
    #[serde(default)]
    sync: Option<String>,
    #[serde(default)]
    stats: Option<String>,
}

/// Why a discovery document was refused.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DiscoveryError {
    /// Not JSON of the expected shape.
    Malformed(String),
    /// An address is not `https://` on [`DOMAIN`] or a subdomain of it.
    ForeignAddress(String),
}

impl std::fmt::Display for DiscoveryError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Malformed(e) => write!(f, "malformed discovery document: {e}"),
            Self::ForeignAddress(a) => write!(f, "discovery address outside {DOMAIN}: {a}"),
        }
    }
}

impl std::error::Error for DiscoveryError {}

impl Endpoints {
    /// The addresses built into this build, used when neither the discovery
    /// document nor its cached copy is available.
    pub fn fallback() -> Self {
        Self {
            api: API.to_owned(),
            auth: "https://auth.kinolune.com".to_owned(),
            relays: RELAY_DEFAULTS.iter().map(|r| (*r).to_owned()).collect(),
            push: "https://push.kinolune.com".to_owned(),
            sync: "https://sync.kinolune.com".to_owned(),
            stats: "https://stats.kinolune.com".to_owned(),
        }
    }

    /// Parses a discovery document; what it lacks comes from `base` (the
    /// cached copy, or [`Endpoints::fallback`]).
    ///
    /// # Errors
    ///
    /// [`DiscoveryError::Malformed`] for a document that is not JSON of the
    /// expected shape, [`DiscoveryError::ForeignAddress`] when an address is
    /// not HTTPS on [`DOMAIN`]: a document must not send the app's tokens to
    /// another host. Either way the caller keeps `base`.
    pub fn from_discovery(json: &str, base: &Self) -> Result<Self, DiscoveryError> {
        let doc: Document =
            serde_json::from_str(json).map_err(|e| DiscoveryError::Malformed(e.to_string()))?;
        let pick = |v: Option<String>, old: &str| -> Result<String, DiscoveryError> {
            match v {
                Some(a) => checked(a),
                None => Ok(old.to_owned()),
            }
        };
        let relays = match doc.relays {
            Some(list) if !list.is_empty() => {
                list.into_iter().map(checked).collect::<Result<_, _>>()?
            }
            _ => base.relays.clone(),
        };
        Ok(Self {
            api: pick(doc.api, &base.api)?,
            auth: pick(doc.auth, &base.auth)?,
            relays,
            push: pick(doc.push, &base.push)?,
            sync: pick(doc.sync, &base.sync)?,
            stats: pick(doc.stats, &base.stats)?,
        })
    }
}

/// Whether `url` is `https://` on [`DOMAIN`] or one of its subdomains (any
/// path, no user info, no port other than the default).
pub fn is_ours(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://") else {
        return false;
    };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or_default();
    if authority.contains(['@', ':']) {
        return false;
    }
    let host = authority.to_ascii_lowercase();
    let host = host.strip_suffix('.').unwrap_or(&host);
    host == DOMAIN
        || host
            .strip_suffix(DOMAIN)
            .and_then(|sub| sub.strip_suffix('.'))
            .is_some_and(|sub| {
                !sub.is_empty()
                    && sub.split('.').all(|l| {
                        !l.is_empty() && l.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
                    })
            })
}

fn checked(url: String) -> Result<String, DiscoveryError> {
    let url = url.trim().trim_end_matches('/').to_owned();
    if is_ours(&url) {
        Ok(url)
    } else {
        Err(DiscoveryError::ForeignAddress(url))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn built_in_addresses_are_ours() {
        assert!(is_ours(API));
        for r in RELAY_DEFAULTS {
            assert!(is_ours(r), "{r}");
        }
        let f = Endpoints::fallback();
        for a in [&f.api, &f.auth, &f.push, &f.sync, &f.stats] {
            assert!(is_ours(a), "{a}");
        }
        for p in [
            planned::SITE,
            planned::DOCS,
            planned::DOWNLOAD,
            planned::UPDATE,
            planned::CONFIG,
        ] {
            assert!(is_ours(p), "{p}");
        }
        assert_eq!(discovery_url(), "https://api.kinolune.com/v1/endpoints");
    }

    /// The DNS of kinolune.com has no records yet (2026-12-08): what the app
    /// fetches today must stay on GitHub. Flip this test together with the
    /// constants once the owner turns the records on (docs/dev/endpoints.md).
    #[test]
    fn active_static_hosting_is_still_github() {
        assert!(UPDATES_BASE.starts_with(PAGES_BASE));
        assert!(CONFIG_PAGES.starts_with(PAGES_BASE));
        assert!(PAGES_BASE.contains(PAGES_HOST));
        for m in CONFIG_MIRRORS {
            assert!(!m.contains(DOMAIN), "{m}");
        }
        assert!(!UPDATES_BASE.contains(DOMAIN));
    }

    #[test]
    fn is_ours_rejects_look_alikes() {
        for bad in [
            "http://api.kinolune.com",
            "https://kinolune.com.evil.example",
            "https://evilkinolune.com",
            "https://api.kinolune.com@evil.example",
            "https://api.kinolune.com:8443",
            "https://.kinolune.com",
            "https://a..kinolune.com",
            "https://api.kinolune.co",
            "https://a_b.kinolune.com",
            "kinolune.com",
        ] {
            assert!(!is_ours(bad), "{bad}");
        }
        for good in [
            "https://kinolune.com",
            "https://API.Kinolune.com/v1",
            "https://relay-eu.kinolune.com",
            "https://kinolune.com./x",
        ] {
            assert!(is_ours(good), "{good}");
        }
    }

    #[test]
    fn discovery_overrides_and_keeps_the_rest() {
        let base = Endpoints::fallback();
        let e = Endpoints::from_discovery(
            r#"{"push":"https://push-eu.kinolune.com/","relays":["https://relay-eu.kinolune.com"],"future":"x"}"#,
            &base,
        )
        .unwrap();
        assert_eq!(e.push, "https://push-eu.kinolune.com");
        assert_eq!(e.relays, vec!["https://relay-eu.kinolune.com".to_owned()]);
        assert_eq!(e.api, base.api);
        assert_eq!(e.auth, base.auth);
        // An empty relay list keeps the known ones.
        let e = Endpoints::from_discovery(r#"{"relays":[]}"#, &base).unwrap();
        assert_eq!(e.relays, base.relays);
    }

    #[test]
    fn discovery_refuses_foreign_hosts_and_garbage() {
        let base = Endpoints::fallback();
        assert_eq!(
            Endpoints::from_discovery(r#"{"auth":"https://auth.evil.example"}"#, &base),
            Err(DiscoveryError::ForeignAddress(
                "https://auth.evil.example".into()
            ))
        );
        assert!(matches!(
            Endpoints::from_discovery(r#"{"relays":["http://relay.kinolune.com"]}"#, &base),
            Err(DiscoveryError::ForeignAddress(_))
        ));
        assert!(matches!(
            Endpoints::from_discovery("not json", &base),
            Err(DiscoveryError::Malformed(_))
        ));
        assert!(matches!(
            Endpoints::from_discovery(r#"{"api":5}"#, &base),
            Err(DiscoveryError::Malformed(_))
        ));
    }
}
