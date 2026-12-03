// SPDX-License-Identifier: MPL-2.0
//! The server address the user typed → the Nextcloud it points at.

use std::time::Duration;

use pa_vfs::{ErrorKind, Result, VfsError};
use pa_vfs_webdav::{TlsTrust, WebDavConfig, WebDavFs, is_untrusted_certificate};
use serde::Deserialize;

/// What `status.php` says about a server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerInfo {
    /// Where Nextcloud lives, without a trailing slash:
    /// `https://cloud.example` or `https://example.org/nextcloud`.
    pub base_url: String,
    /// `Nextcloud` or `ownCloud` (the server's `productname`, which a
    /// themed server may rename; ownCloud is detected by
    /// [`is_owncloud`](Self::is_owncloud)).
    pub product: String,
    /// Human version, `31.0.4`.
    pub version: String,
    /// Major version (`31`); 0 when unknown.
    pub major: u32,
    /// The server is in maintenance mode (upgrading): try again later.
    pub maintenance: bool,
}

impl ServerInfo {
    /// ownCloud rather than Nextcloud: no Login Flow v2 (sign in with an
    /// app password instead) and no chunked upload v2.
    #[must_use]
    pub fn is_owncloud(&self) -> bool {
        self.product.eq_ignore_ascii_case("owncloud")
    }

    /// The WebDAV root of `user_id`'s files.
    #[must_use]
    pub fn dav_url(&self, user_id: &str) -> String {
        format!(
            "{}/remote.php/dav/files/{}/",
            self.base_url,
            crate::encode_segment(user_id)
        )
    }
}

#[derive(Deserialize)]
struct Status {
    installed: bool,
    #[serde(default)]
    maintenance: bool,
    #[serde(default)]
    version: String,
    #[serde(default)]
    versionstring: String,
    #[serde(default)]
    productname: String,
}

/// Path parts of a link copied from the browser that are not part of
/// where Nextcloud lives.
const MARKERS: &[&str] = &[
    "/index.php",
    "/remote.php",
    "/public.php",
    "/status.php",
    "/ocs/",
    "/apps/",
    "/login",
    "/s/",
    "/f/",
];

/// Base URLs to try for what the user typed, best first. Without a scheme:
/// `https://` first, then `http://`. A user name in the address is dropped
/// (the app never sends it), and so is everything from `/index.php`,
/// `/apps/…`, `/s/…`, `/remote.php…` on (a link copied from the browser).
#[must_use]
pub fn candidates(input: &str) -> Vec<String> {
    let mut s = input.trim();
    let mut schemes: &[&str] = &["https", "http"];
    if let Some((scheme, rest)) = s.split_once("://") {
        schemes = match scheme.to_ascii_lowercase().as_str() {
            "https" | "davs" | "webdavs" | "nextcloud" | "nc" => &["https"],
            "http" | "dav" | "webdav" => &["http"],
            _ => return Vec::new(),
        };
        s = rest;
    }
    let s = s.split(['?', '#']).next().unwrap_or_default();
    let (host, path) = match s.find('/') {
        Some(i) => (&s[..i], &s[i..]),
        None => (s, ""),
    };
    let host = host.rsplit('@').next().unwrap_or_default();
    if host.is_empty() || host.contains(char::is_whitespace) {
        return Vec::new();
    }
    let mut path = path.to_owned();
    for m in MARKERS {
        if let Some(i) = path.find(m) {
            path.truncate(i);
        }
    }
    let path = path.trim_end_matches('/');
    schemes
        .iter()
        .map(|scheme| format!("{scheme}://{host}{path}"))
        .collect()
}

/// A client for requests to the server itself (not to the user's files).
pub(crate) fn client(base_url: &str, tls: TlsTrust, timeout: Duration) -> Result<WebDavFs> {
    let mut c = WebDavConfig::new(format!("{base_url}/")).with_tls(tls);
    c.connect_timeout = timeout.min(Duration::from_secs(10));
    c.timeout = timeout;
    WebDavFs::new(c)
}

/// Finds the Nextcloud at `input` (what the user typed): tries
/// [`candidates`] and asks each for `status.php`. Redirects are followed,
/// so `http://` that moves to `https://` ends up there.
///
/// Errors: an untrusted (self-signed) certificate comes back at once with
/// the [`pa_vfs_webdav::UntrustedCertificate`] source, so the app can show
/// the fingerprint and retry with [`TlsTrust::Pinned`]; a server that
/// answers but is not Nextcloud is [`ErrorKind::Unsupported`]; one that
/// is not set up yet or is upgrading is [`ErrorKind::Unavailable`].
pub fn discover(input: &str, tls: TlsTrust) -> Result<ServerInfo> {
    let list = candidates(input);
    if list.is_empty() {
        return Err(VfsError::new(
            ErrorKind::InvalidPath,
            format!("{input:?} is not a server address"),
        ));
    }
    let mut last = None;
    for base in &list {
        match probe(base, tls) {
            Ok(info) => return Ok(info),
            Err(e) if is_untrusted_certificate(&e) => return Err(e),
            Err(e) => {
                // A server that answered tells more than one that did not.
                let better = last.as_ref().is_none_or(|l: &VfsError| {
                    l.kind() == ErrorKind::Unavailable || l.kind() == ErrorKind::TimedOut
                });
                if better {
                    last = Some(e);
                }
            }
        }
    }
    Err(last.unwrap_or_else(|| VfsError::new(ErrorKind::Unavailable, input.to_owned())))
}

fn probe(base: &str, tls: TlsTrust) -> Result<ServerInfo> {
    let http = client(base, tls, Duration::from_secs(15))?;
    let resp = http.request("GET", "status.php", &[], None, 64 * 1024)?;
    let not_nc = || {
        VfsError::new(
            ErrorKind::Unsupported,
            format!("{base}: not a Nextcloud server (no status.php)"),
        )
    };
    if !resp.is_success() {
        return Err(match resp.status {
            401 | 403 => VfsError::new(
                ErrorKind::PermissionDenied,
                format!("{base}: status.php is closed (HTTP {})", resp.status),
            ),
            502..=504 => VfsError::new(
                ErrorKind::Unavailable,
                format!("{base}: HTTP {}", resp.status),
            ),
            _ => not_nc(),
        });
    }
    let status: Status = serde_json::from_slice(&resp.body).map_err(|_| not_nc())?;
    if !status.installed {
        return Err(VfsError::new(
            ErrorKind::Unavailable,
            format!("{base}: Nextcloud is not set up yet"),
        ));
    }
    let base_url = resp
        .url
        .strip_suffix("status.php")
        .unwrap_or(&resp.url)
        .trim_end_matches('/')
        .to_owned();
    let version = if status.versionstring.is_empty() {
        status.version.clone()
    } else {
        status.versionstring
    };
    let major = status
        .version
        .split('.')
        .next()
        .and_then(|m| m.parse().ok())
        .unwrap_or(0);
    Ok(ServerInfo {
        base_url,
        product: if status.productname.is_empty() {
            "Nextcloud".into()
        } else {
            status.productname
        },
        version,
        major,
        maintenance: status.maintenance,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn typed_addresses() {
        assert_eq!(
            candidates(" cloud.example "),
            ["https://cloud.example", "http://cloud.example"]
        );
        assert_eq!(
            candidates("http://192.168.1.5:8080/"),
            ["http://192.168.1.5:8080"]
        );
        assert_eq!(
            candidates("https://example.org/nextcloud/index.php/apps/files/?dir=/Movies"),
            ["https://example.org/nextcloud"]
        );
        assert_eq!(
            candidates("https://anna@cloud.example/remote.php/dav/files/anna/"),
            ["https://cloud.example"]
        );
        assert_eq!(
            candidates("davs://cloud.example/s/AbCd"),
            ["https://cloud.example"]
        );
        assert!(candidates("").is_empty());
        assert!(candidates("ftp://x").is_empty());
        assert!(candidates("https:///x").is_empty());
    }

    #[test]
    fn dav_url_escapes_the_user() {
        let info = ServerInfo {
            base_url: "https://c.example/nc".into(),
            product: "Nextcloud".into(),
            version: "31.0.4".into(),
            major: 31,
            maintenance: false,
        };
        assert_eq!(
            info.dav_url("anna@mail.example"),
            "https://c.example/nc/remote.php/dav/files/anna%40mail.example/"
        );
        assert!(!info.is_owncloud());
    }
}
