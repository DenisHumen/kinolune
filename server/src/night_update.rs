// SPDX-License-Identifier: MPL-2.0
//! The nightly update of the server itself (SRV-035), as an app sees it.
//!
//! The server cannot replace itself: in a container it has no right to, as a
//! service its files belong to root. A timer of the computer does it
//! (`install-server.sh --nightly on`): at night, when nobody is watching, it
//! installs the next release, if it carries our signature. What came of it
//! the timer writes to `night-update.json` of the data directory. Here it is
//! read, and the owner's switch is the file `night-update.off` beside it,
//! which the timer looks at first. The server gains no right by this: it can
//! say «not tonight», and nothing else.
//!
//! Without the timer there is no such file, and `installed` is `false`.

use std::path::{Path, PathBuf};

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, State};
use axum::response::Json;
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;

/// Written by the timer (`night_says` in `install-server.sh`).
const STATE_FILE: &str = "night-update.json";
/// The switch: while it is there, the timer does nothing.
const OFF_FILE: &str = "night-update.off";

/// What the last night brought.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, ToSchema)]
pub struct NightUpdate {
    /// The timer is set up on this computer.
    pub installed: bool,
    /// The server updates itself at night.
    pub enabled: bool,
    /// `on` (no night yet), `current` (nothing newer), `updated`, `failed`
    /// (the new version did not start, the old one is back), `busy`
    /// (somebody used the server all night), `unverified` (no signature of
    /// ours) or `unreachable` (no internet); empty without the timer. New
    /// results may be added.
    pub result: String,
    /// The version before.
    pub from: String,
    /// The version it was about; empty when there was none.
    pub to: String,
    /// When, ms since 1970; 0 without the timer.
    #[schema(minimum = 0)]
    pub at_ms: u64,
}

/// Body of `PUT /api/v1/system/night-update`.
#[derive(Debug, Clone, Deserialize, ToSchema)]
pub struct NightUpdateSwitch {
    /// Update at night.
    pub enabled: bool,
}

/// The file of the timer.
#[derive(Deserialize)]
struct Said {
    result: String,
    #[serde(default)]
    from: String,
    #[serde(default)]
    to: String,
    /// Seconds since 1970.
    #[serde(default)]
    at: u64,
}

/// The nightly update of this server; clones look at the same files.
#[derive(Clone)]
pub struct NightUpdater {
    dir: PathBuf,
}

impl NightUpdater {
    /// Nothing is read before it is asked for: the timer writes while the
    /// server runs.
    pub fn new(data_dir: &Path) -> Self {
        Self {
            dir: data_dir.to_owned(),
        }
    }

    /// What is known (blocking).
    fn look(&self) -> NightUpdate {
        let Ok(json) = std::fs::read(self.dir.join(STATE_FILE)) else {
            return NightUpdate::default();
        };
        let said: Said = serde_json::from_slice(&json).unwrap_or_else(|error| {
            tracing::warn!(%error, "the result of the nightly update is not read");
            Said {
                result: String::new(),
                from: String::new(),
                to: String::new(),
                at: 0,
            }
        });
        NightUpdate {
            installed: true,
            enabled: !self.dir.join(OFF_FILE).exists(),
            result: said.result,
            from: said.from,
            to: said.to,
            at_ms: said.at.saturating_mul(1000),
        }
    }

    /// Turns it on or off (blocking).
    fn switch(&self, on: bool) -> std::io::Result<()> {
        let file = self.dir.join(OFF_FILE);
        if !on {
            return std::fs::write(file, b"");
        }
        match std::fs::remove_file(file) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        }
    }
}

/// Whether the server updates itself at night, and what the last night
/// brought.
///
/// For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/system/night-update",
    tag = "system",
    operation_id = "nightUpdate",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "What is known", body = NightUpdate),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn status(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(night): State<NightUpdater>,
    who: Option<Extension<Principal>>,
) -> Result<Json<NightUpdate>, AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())?;
    tokio::task::spawn_blocking(move || Json(night.look()))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))
}

/// Turns the nightly update on or off.
///
/// Only where its timer is set up (`installed`). For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/system/night-update",
    tag = "system",
    operation_id = "setNightUpdate",
    request_body = NightUpdateSwitch,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Kept", body = NightUpdate),
        (status = 400, description = "The timer is not set up here", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn set(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(night): State<NightUpdater>,
    who: Option<Extension<Principal>>,
    body: Bytes,
) -> Result<Json<NightUpdate>, AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())?;
    let body: NightUpdateSwitch = serde_json::from_slice(&body)
        .map_err(|_| AuthError::Invalid("request body: enabled (true or false)".into()))?;
    tokio::task::spawn_blocking(move || {
        if !night.look().installed {
            return Err(AuthError::Invalid(
                "the nightly update is not set up on this computer".into(),
            ));
        }
        night
            .switch(body.enabled)
            .map_err(|e| AuthError::Internal(format!("switch not saved: {e}")))?;
        tracing::info!(enabled = body.enabled, "the nightly update was switched");
        Ok(Json(night.look()))
    })
    .await
    .map_err(|e| AuthError::Internal(e.to_string()))?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn says_what_the_timer_wrote_and_keeps_the_switch() {
        let dir = tempfile::tempdir().unwrap();
        let night = NightUpdater::new(dir.path());
        assert_eq!(night.look(), NightUpdate::default());

        // As install-server.sh writes it.
        std::fs::write(
            dir.path().join(STATE_FILE),
            "{\"result\":\"updated\",\"from\":\"0.1.0-alpha.5\",\"to\":\"0.1.0-alpha.6\",\"at\":1798772400}\n",
        )
        .unwrap();
        let now = night.look();
        assert!(now.installed && now.enabled);
        assert_eq!(
            (now.result.as_str(), now.to.as_str()),
            ("updated", "0.1.0-alpha.6")
        );
        assert_eq!(now.at_ms, 1_798_772_400_000);

        night.switch(false).unwrap();
        night.switch(false).unwrap();
        assert!(!night.look().enabled);
        assert!(dir.path().join(OFF_FILE).exists());
        night.switch(true).unwrap();
        night.switch(true).unwrap();
        assert!(night.look().enabled);

        // A broken file does not hide the switch.
        std::fs::write(dir.path().join(STATE_FILE), "{").unwrap();
        assert!(night.look().installed);
        assert_eq!(night.look().result, "");
    }
}
