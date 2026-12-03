// SPDX-License-Identifier: MPL-2.0
//! Compatibility of the app and the media server by `releases.json`
//! (PKG-001, ADR-0212).
//!
//! Every signed release manifest ([`crate::manifest`]) carries a `compat`
//! block written from the source tree by `tools/release/release_manifest.py`:
//! the server API major the app's client speaks and the window of server
//! majors it works with (ADR-0118: within one), and the sync protocol
//! version with the oldest one still spoken.
//!
//! Both sides read the newest manifest of their channel and ask one question:
//!
//! - the **app**, when its own client and a server do not get along
//!   ([`client_advice`]): is there a newer app that would — then «update the
//!   app to X» — or is the server too old for every current app — then
//!   «update the server»;
//! - the **server** ([`server_advice`]): do the current apps still speak its
//!   API, or must the administrator update it.
//!
//! The advice functions are pure: signature checks are
//! [`crate::manifest::verify_manifest`]'s job, so a forged manifest never
//! gets here. [`fetch_latest`] downloads and verifies the manifest of a
//! channel through the `pa-remote-config` fetcher seam.

use pa_remote_config::ConfigFetcher;
use serde::{Deserialize, Serialize};

use crate::manifest::{
    Channel, MANIFEST_SIGNATURE_FILE, ManifestError, ReleaseManifest, manifest_url,
    verify_manifest,
};

/// Server API the release speaks.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServerApi {
    /// API major of the app's client (`/api/v<major>`, mDNS TXT `v`).
    pub major: u32,
    /// API minor of the server built from the same tree (informational).
    pub minor: u32,
    /// Oldest server major the app works with.
    pub min_major: u32,
    /// Newest server major the app works with.
    pub max_major: u32,
}

impl ServerApi {
    /// The window of a client speaking API `major` (ADR-0118: servers
    /// within one major), the same rule `release_manifest.py` writes.
    pub fn of_client(major: u32) -> Self {
        Self {
            major,
            minor: 0,
            min_major: major.saturating_sub(1).max(1),
            max_major: major + 1,
        }
    }

    /// The app of this release works with a server of API `major`.
    pub fn accepts(&self, major: u32) -> bool {
        (self.min_major..=self.max_major).contains(&major)
    }
}

/// LAN and folder sync protocol of the release (`pa_sync::proto`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct SyncProtocol {
    /// `PROTOCOL_VERSION`.
    pub version: u32,
    /// `MIN_PROTOCOL_VERSION`: the oldest still spoken.
    pub min: u32,
}

impl SyncProtocol {
    /// A peer speaking `version` can sync with the app of this release.
    pub fn accepts(&self, version: u32) -> bool {
        (self.min..=self.version).contains(&version)
    }
}

/// The `compat` block of `releases.json`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Compat {
    pub server_api: ServerApi,
    pub sync_protocol: SyncProtocol,
}

impl Compat {
    /// Shape check, run by `verify_manifest` after the signature.
    pub(crate) fn validate(&self) -> Result<(), String> {
        let a = &self.server_api;
        if a.major == 0 || !(a.min_major <= a.major && a.major <= a.max_major) {
            return Err(format!(
                "server_api window {}..={} does not hold v{}",
                a.min_major, a.max_major, a.major
            ));
        }
        let s = &self.sync_protocol;
        if s.min == 0 || s.min > s.version {
            return Err(format!("sync_protocol {}..={}", s.min, s.version));
        }
        Ok(())
    }
}

/// What the app tells the user about a server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClientAdvice {
    /// The app and the server work together.
    Compatible,
    /// A newer app release works with this server: update the app.
    /// `version` is that release, `None` when no manifest knows one (the
    /// server is newer than every published app, e.g. a development build).
    UpdateApp { version: Option<String> },
    /// The server is older than every app the manifest knows: update the
    /// server.
    UpdateServer,
}

impl ClientAdvice {
    /// Stable code for APIs and logs: `compatible`, `update_app`,
    /// `update_server`.
    pub fn code(&self) -> &'static str {
        match self {
            Self::Compatible => "compatible",
            Self::UpdateApp { .. } => "update_app",
            Self::UpdateServer => "update_server",
        }
    }
}

/// The app's view. `own` is the app's own server API window (its build's
/// `compat`, or the constants of `pa-remote`), `server_major` the API major
/// of the server's `/health` or TXT `v`, `latest` the newest verified
/// manifest of the app's channel, if it could be read.
pub fn client_advice(
    own: &ServerApi,
    server_major: u32,
    latest: Option<&ReleaseManifest>,
) -> ClientAdvice {
    if own.accepts(server_major) {
        return ClientAdvice::Compatible;
    }
    // A newer (never an older) app that speaks this server's API.
    if let Some(m) = latest
        && let Some(c) = &m.compat
        && c.server_api.major >= own.major
        && c.server_api.accepts(server_major)
    {
        return ClientAdvice::UpdateApp {
            version: Some(m.version.clone()),
        };
    }
    if server_major < own.min_major {
        ClientAdvice::UpdateServer
    } else {
        ClientAdvice::UpdateApp { version: None }
    }
}

/// What the server tells its administrator about the current apps.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ServerAdvice {
    /// The newest app release works with this server.
    Compatible,
    /// The newest app (`app_version`) no longer speaks this server's API:
    /// update the server.
    UpdateServer { app_version: String },
    /// This server is newer than the newest app release (a development or
    /// pre-release server): published apps cannot use it yet.
    AheadOfApps { app_version: String },
    /// The manifest predates PKG-001 and says nothing about compatibility.
    Unknown,
}

impl ServerAdvice {
    /// Stable code for APIs and logs: `compatible`, `update_server`,
    /// `ahead_of_apps`, `unknown`.
    pub fn code(&self) -> &'static str {
        match self {
            Self::Compatible => "compatible",
            Self::UpdateServer { .. } => "update_server",
            Self::AheadOfApps { .. } => "ahead_of_apps",
            Self::Unknown => "unknown",
        }
    }

    /// The app release the advice is about.
    pub fn app_version(&self) -> Option<&str> {
        match self {
            Self::UpdateServer { app_version } | Self::AheadOfApps { app_version } => {
                Some(app_version)
            }
            Self::Compatible | Self::Unknown => None,
        }
    }
}

/// The server's view: `server_major` is its own `API_MAJOR`, `latest` the
/// newest verified manifest of the channel it follows.
pub fn server_advice(server_major: u32, latest: &ReleaseManifest) -> ServerAdvice {
    let Some(c) = &latest.compat else {
        return ServerAdvice::Unknown;
    };
    let app_version = latest.version.clone();
    if c.server_api.accepts(server_major) {
        ServerAdvice::Compatible
    } else if server_major < c.server_api.min_major {
        ServerAdvice::UpdateServer { app_version }
    } else {
        ServerAdvice::AheadOfApps { app_version }
    }
}

/// Why the newest manifest of a channel could not be used.
#[derive(Debug, thiserror::Error)]
pub enum LatestError {
    /// No response: offline, DNS, TLS, timeout.
    #[error("manifest not reachable: {0}")]
    Offline(String),
    /// A response other than 200 (no manifest published yet: 404).
    #[error("manifest answered HTTP {0}")]
    Status(u16),
    /// Downloaded, but refused by [`verify_manifest`].
    #[error(transparent)]
    Manifest(#[from] ManifestError),
}

/// Downloads `releases.json` of `channel` and its signature from GitHub
/// Pages ([`manifest_url`], or `url` when set: a mirror or a test server)
/// and verifies it with `release_key`. Blocking; a plain `GET` of two
/// public files, nothing about the caller is sent.
pub fn fetch_latest(
    fetcher: &dyn ConfigFetcher,
    url: Option<&str>,
    release_key: &str,
    channel: Channel,
) -> Result<ReleaseManifest, LatestError> {
    let url = url.map_or_else(|| manifest_url(channel), str::to_owned);
    let get = |url: &str| {
        let r = fetcher
            .get(url, None)
            .map_err(|e| LatestError::Offline(e.0))?;
        if r.status == 200 {
            Ok(r.body)
        } else {
            Err(LatestError::Status(r.status))
        }
    };
    let body = get(&url)?;
    // The signature sits next to the manifest (`releases.json.minisig`).
    let sig_url = match url.rsplit_once('/') {
        Some((dir, _)) => format!("{dir}/{MANIFEST_SIGNATURE_FILE}"),
        None => MANIFEST_SIGNATURE_FILE.to_owned(),
    };
    let signature = match get(&sig_url) {
        Ok(sig) => Some(String::from_utf8_lossy(&sig).into_owned()),
        Err(LatestError::Status(404)) => None,
        Err(e) => return Err(e),
    };
    Ok(verify_manifest(
        &body,
        signature.as_deref(),
        release_key,
        channel,
    )?)
}

#[cfg(test)]
mod tests;
