// SPDX-License-Identifier: MPL-2.0
//! Twitch jobs on the server (SRV-016, full builds only; research 04
//! §5.1.1, 06 §4.2).
//!
//! The server records broadcasts by itself, without a computer of the
//! household being on:
//!
//! - **Sign-in.** The owner signs in from the admin with the Device Code
//!   Flow (`POST /api/v1/twitch/login`: a code to type on
//!   `twitch.tv/activate`), as on a TV (TWI-002). The tokens live in the
//!   server's encrypted secrets file (`pa_twitch::TwitchAuth` over the
//!   secrets store), never in logs, responses or the config.
//! - **Monitor.** `pa_twitch_live::LiveMonitor` (TWI-009) watches the
//!   channels of the household's record rules (every profile's): EventSub
//!   WebSocket with the owner's token plus polling at the mains interval.
//!   Broadcast timelines go to the library (TWI-008) for chapters.
//! - **Recording.** Each `stream.online` / timeline start goes through
//!   `AutoRecord` (TWI-019 rules) and queues a `twitch_live_record` job
//!   (TWI-018) on the server's job queue into storage target
//!   `twitch_live` (kind `recordings`, SRV-015 quotas and retention). The
//!   jobs show in `/api/v1/jobs` and on the event stream like any other.
//! - **Allowed.** Recording follows the same gate as the apps: full build,
//!   the signed remote config's `twitch.archive` and native playback
//!   (ADR-0041). The admin shows why when it is off.
//!
//! Without the `twitch` cargo feature (or without a Twitch application
//! id) the endpoints exist and say so (`available: false`, `409`), so the
//! API contract is the same in every build.

#[cfg(feature = "twitch")]
pub mod engine;

use std::sync::Arc;

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, Path, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Json, Response};
use pa_library::twitch as lib;
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use crate::Library;
use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};

/// Storage target of the server's recordings.
pub const LIVE_TARGET: &str = "twitch_live";

/// `GET /api/v1/twitch`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct TwitchStatus {
    /// Twitch jobs can run here: a full build with the `twitch` feature, a
    /// Twitch application id and `[twitch] enabled`.
    pub available: bool,
    /// Why not available: `not_in_this_build`, `no_client_id`, `disabled`.
    pub unavailable_reason: Option<String>,
    /// The owner is signed in.
    pub signed_in: bool,
    /// Twitch login of the signed-in account.
    pub login: Option<String>,
    /// Twitch user id of the signed-in account.
    pub user_id: Option<String>,
    /// A sign-in waiting for the code to be typed.
    pub pending_login: Option<TwitchDeviceLogin>,
    /// The last sign-in failed: `access_denied`, `expired`, …
    pub login_error: Option<String>,
    /// Recording is allowed now (flavor, remote config, native playback).
    pub recording_allowed: bool,
    /// Why recording is not allowed (an error code), when signed in.
    pub recording_blocked: Option<String>,
    /// The live monitor runs.
    pub monitoring: bool,
    /// Channels of enabled rules the monitor watches.
    pub watched_channels: u32,
    /// Recordings started by the server since it started.
    pub recordings_started: u32,
}

/// A pending Device Code Flow sign-in: what the admin shows.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct TwitchDeviceLogin {
    /// The code to type on the activation page.
    pub user_code: String,
    /// The activation page (it carries the code: a QR code of it is enough).
    pub verification_uri: String,
    /// When the code stops working (Unix ms).
    pub expires_at_ms: i64,
}

/// A record rule of the household (`GET /api/v1/twitch/rules`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct TwitchRule {
    /// Library profile the rule belongs to.
    pub profile_id: i64,
    /// Twitch user id of the channel.
    pub user_id: String,
    /// Login of the channel, when known.
    pub login: Option<String>,
    /// Display name of the channel, when known.
    pub display_name: Option<String>,
    /// `best`, `1080p60`, `720p`, `audio_only`…
    pub quality: String,
    /// Record the chat alongside.
    pub with_chat: bool,
    /// Keep recordings this many days.
    pub retention_days: Option<u32>,
    /// Keep this many latest recordings.
    pub keep_last_n: Option<u32>,
    /// Record only these categories (game ids).
    pub categories: Option<Vec<String>>,
    /// The rule records.
    pub enabled: bool,
}

/// `PUT /api/v1/twitch/rules/{channel}` (a login): every field optional.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(default, deny_unknown_fields)]
pub struct TwitchRuleRequest {
    /// Default `best`.
    pub quality: Option<String>,
    /// Default `true`.
    pub with_chat: Option<bool>,
    /// Default 14 (TWI-019); 0 keeps recordings of any age.
    pub retention_days: Option<u32>,
    /// Default 10 (TWI-019); 0 keeps any number.
    pub keep_last_n: Option<u32>,
    /// Record only these categories (game ids); default all.
    pub categories: Option<Vec<String>>,
    /// Default `true`.
    pub enabled: Option<bool>,
}

impl TwitchRule {
    fn of(r: lib::RecordRule, conn: &pa_library::rusqlite::Connection) -> Self {
        let known = lib::streamer(conn, &r.user_id).ok().flatten();
        Self {
            profile_id: r.profile_id,
            login: known.as_ref().map(|s| s.login.clone()),
            display_name: known.map(|s| s.display_name),
            user_id: r.user_id,
            quality: r.quality,
            with_chat: r.with_chat,
            retention_days: r.retention_days,
            keep_last_n: r.keep_last_n,
            categories: r.categories,
            enabled: r.enabled,
        }
    }
}

/// Whether a login looks like a Twitch login (4–25 of `[a-z0-9_]`).
pub(crate) fn valid_login(login: &str) -> bool {
    (1..=25).contains(&login.len())
        && login
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

struct Inner {
    library: Library,
    unavailable: Option<&'static str>,
    #[cfg(feature = "twitch")]
    engine: Option<Arc<engine::Engine>>,
}

/// Twitch on this server; cheap to clone.
#[derive(Clone)]
pub struct TwitchControl {
    inner: Arc<Inner>,
}

impl std::fmt::Debug for TwitchControl {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TwitchControl")
            .field("unavailable", &self.inner.unavailable)
            .finish_non_exhaustive()
    }
}

/// What [`TwitchControl::open`] needs from the server (blocking).
pub struct TwitchDeps<'a> {
    pub config: &'a crate::config::TwitchConfig,
    pub data_dir: &'a std::path::Path,
    pub library_path: &'a std::path::Path,
    pub library: Library,
    pub secrets: Arc<dyn pa_secrets::SecretStore>,
    pub queue: pa_jobs::JobQueue,
    pub storage: pa_storage::StorageManager,
    pub trickplay: &'a crate::config::TrickplayConfig,
    pub transcode: &'a crate::config::TranscodeConfig,
}

impl TwitchControl {
    /// Opens Twitch on the server (blocking): restores a stored sign-in
    /// without network. Nothing runs until [`start`](Self::start).
    pub fn open(deps: TwitchDeps<'_>) -> Self {
        let library = deps.library.clone();
        let reason = if !cfg!(feature = "twitch") {
            Some("not_in_this_build")
        } else if !deps.config.enabled {
            Some("disabled")
        } else if deps.config.client_id().is_none() {
            Some("no_client_id")
        } else {
            None
        };
        #[cfg(feature = "twitch")]
        let (engine, reason) = match reason {
            Some(r) => (None, Some(r)),
            None => match engine::Engine::open(deps) {
                Ok(e) => (Some(e), None),
                Err(e) => {
                    tracing::warn!(error = %e, "Twitch is not available");
                    (None, Some("no_client_id"))
                }
            },
        };
        #[cfg(not(feature = "twitch"))]
        let _ = deps;
        if let Some(r) = reason {
            tracing::info!(reason = r, "Twitch jobs are off");
        }
        Self {
            inner: Arc::new(Inner {
                library,
                unavailable: reason,
                #[cfg(feature = "twitch")]
                engine,
            }),
        }
    }

    /// Starts the monitor when signed in (inside the server's runtime).
    pub(crate) async fn start(&self, libraries: crate::libraries::Libraries) {
        #[cfg(feature = "twitch")]
        if let Some(e) = &self.inner.engine {
            e.start(libraries).await;
        }
        #[cfg(not(feature = "twitch"))]
        drop(libraries);
    }

    /// Stops the monitor.
    pub fn stop(&self) {
        #[cfg(feature = "twitch")]
        if let Some(e) = &self.inner.engine {
            e.stop();
        }
    }

    /// The engine (tests drive the monitor with a made-up Twitch).
    #[cfg(feature = "twitch")]
    #[doc(hidden)]
    pub fn engine(&self) -> Option<&Arc<engine::Engine>> {
        self.inner.engine.as_ref()
    }

    /// Status for the admin.
    pub fn status(&self) -> TwitchStatus {
        #[cfg(feature = "twitch")]
        if let Some(e) = &self.inner.engine {
            return e.status();
        }
        TwitchStatus {
            available: false,
            unavailable_reason: self.inner.unavailable.map(str::to_owned),
            ..TwitchStatus::default()
        }
    }

    fn unavailable(&self) -> AuthError {
        AuthError::Conflict(match self.inner.unavailable {
            Some("not_in_this_build") => "Twitch jobs are not in this build",
            Some("disabled") => "Twitch jobs are turned off ([twitch] enabled)",
            _ => "no Twitch application id ([twitch] client_id)",
        })
    }

    async fn rules(&self) -> Result<Vec<TwitchRule>, AuthError> {
        self.inner
            .library
            .with_result(|conn| {
                Ok(lib::record_rules(conn, None)?
                    .into_iter()
                    .map(|r| TwitchRule::of(r, conn))
                    .collect())
            })
            .await
            .map_err(|e| AuthError::Internal(e.to_string()))
    }

    async fn delete_rule(&self, user_id: String) -> Result<bool, AuthError> {
        let removed = self
            .inner
            .library
            .with_result(move |conn| {
                let mut n = false;
                for r in lib::record_rules(conn, None)?
                    .into_iter()
                    .filter(|r| r.user_id == user_id)
                {
                    n |= lib::delete_record_rule(conn, r.profile_id, &r.user_id)?;
                }
                Ok(n)
            })
            .await
            .map_err(|e| AuthError::Internal(e.to_string()))?;
        #[cfg(feature = "twitch")]
        if let Some(e) = &self.inner.engine {
            e.rules_changed().await;
        }
        Ok(removed)
    }
}

// --- handlers --------------------------------------------------------------------

type Who = Option<Extension<Principal>>;

fn admin(auth: &Auth, who: &Who, peer: std::net::SocketAddr) -> Result<(), AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())
}

fn no_store(mut response: Response) -> Response {
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response
}

/// Twitch on this server.
///
/// Whether Twitch jobs can run here, the signed-in account (login only,
/// never a token), a pending sign-in, whether recording is allowed now and
/// what the monitor watches. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/twitch",
    tag = "twitch",
    operation_id = "twitchStatus",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Twitch on this server", body = TwitchStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn status(
    ConnectInfo(crate::http::PeerAddr(peer)): ConnectInfo<crate::http::PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<TwitchControl>,
    who: Who,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    Ok(no_store(Json(control.status()).into_response()))
}

/// Starts the owner's Twitch sign-in (Device Code Flow).
///
/// Answers the code to type on the activation page; the server waits for
/// the confirmation by itself and starts the monitor. A new call replaces
/// a pending sign-in. For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/twitch/login",
    tag = "twitch",
    operation_id = "startTwitchLogin",
    security((), ("bearer" = [])),
    responses(
        (status = 202, description = "Type the code on the activation page", body = TwitchDeviceLogin),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 409, description = "Twitch jobs are not available here", body = ApiError),
        (status = 500, description = "Twitch did not answer", body = ApiError),
    )
)]
pub(crate) async fn login(
    ConnectInfo(crate::http::PeerAddr(peer)): ConnectInfo<crate::http::PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<TwitchControl>,
    who: Who,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    #[cfg(feature = "twitch")]
    if let Some(e) = control.inner.engine.clone() {
        let device = e.start_login().await?;
        return Ok(no_store(
            (StatusCode::ACCEPTED, Json(device)).into_response(),
        ));
    }
    Err(control.unavailable())
}

/// Signs the server out of Twitch.
///
/// The monitor stops and the tokens are revoked and deleted; recordings
/// running now end. For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/twitch",
    tag = "twitch",
    operation_id = "twitchSignOut",
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Signed out"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn sign_out(
    ConnectInfo(crate::http::PeerAddr(peer)): ConnectInfo<crate::http::PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<TwitchControl>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, &who, peer)?;
    #[cfg(feature = "twitch")]
    if let Some(e) = &control.inner.engine {
        e.sign_out().await;
    }
    let _ = &control;
    Ok(StatusCode::NO_CONTENT)
}

/// The household's record rules.
///
/// Rules of every profile: the server records a channel when any enabled
/// rule covers it. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/twitch/rules",
    tag = "twitch",
    operation_id = "twitchRules",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Record rules", body = [TwitchRule]),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn rules(
    ConnectInfo(crate::http::PeerAddr(peer)): ConnectInfo<crate::http::PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<TwitchControl>,
    who: Who,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    Ok(no_store(Json(control.rules().await?).into_response()))
}

/// Records a channel on the server.
///
/// Creates or replaces the rule of the caller's profile for the channel
/// with the login `channel` (resolved through Helix, so the server must
/// be signed in). The monitor watches it at once. Defaults follow TWI-019: `best`, chat on,
/// 14 days or 10 broadcasts. For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/twitch/rules/{channel}",
    tag = "twitch",
    operation_id = "setTwitchRule",
    params(("channel" = String, Path, description = "Twitch login of the channel")),
    request_body = TwitchRuleRequest,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The rule", body = TwitchRule),
        (status = 400, description = "A bad login or rule", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such channel", body = ApiError),
        (status = 409, description = "Twitch is not available or not signed in", body = ApiError),
    )
)]
pub(crate) async fn set_rule(
    ConnectInfo(crate::http::PeerAddr(peer)): ConnectInfo<crate::http::PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<TwitchControl>,
    Path(login): Path<String>,
    who: Who,
    body: Bytes,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    let login = login.trim().to_ascii_lowercase();
    if !valid_login(&login) {
        return Err(AuthError::Invalid("login: 1–25 of a-z, 0-9, _".into()));
    }
    let request: TwitchRuleRequest = if body.is_empty() {
        TwitchRuleRequest::default()
    } else {
        serde_json::from_slice(&body)
            .map_err(|e| AuthError::Invalid(format!("request body: {e}")))?
    };
    #[cfg(feature = "twitch")]
    if let Some(e) = control.inner.engine.clone() {
        let profile = caller_profile(&auth, &control.inner.library, who).await?;
        let rule = e.set_rule(&login, profile, request).await?;
        return Ok(no_store(Json(rule).into_response()));
    }
    let _ = (request, who);
    Err(control.unavailable())
}

/// Stops recording a channel on the server.
///
/// Removes the rules of every profile for the channel with the user id
/// `channel`; a recording running now goes on to the end of the
/// broadcast. For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/twitch/rules/{channel}",
    tag = "twitch",
    operation_id = "deleteTwitchRule",
    params(("channel" = String, Path, description = "Twitch user id of the channel")),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Removed"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No rule for the channel", body = ApiError),
    )
)]
pub(crate) async fn delete_rule(
    ConnectInfo(crate::http::PeerAddr(peer)): ConnectInfo<crate::http::PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<TwitchControl>,
    Path(user_id): Path<String>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, &who, peer)?;
    if control.delete_rule(user_id).await? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(AuthError::NotFound("no rule for the channel"))
    }
}

/// The caller's library profile; the default profile for the machine
/// itself before the first account exists.
#[cfg(feature = "twitch")]
async fn caller_profile(auth: &Auth, library: &Library, who: Who) -> Result<i64, AuthError> {
    let Some(user_id) = who.and_then(|Extension(p)| p.user_id) else {
        return Ok(pa_library::profiles::DEFAULT_PROFILE);
    };
    let name = auth
        .user(user_id.clone())
        .await?
        .map_or_else(|| user_id.clone(), |u| u.name);
    library
        .with(move |conn| crate::media::profile_of(conn, &user_id, &name, crate::twitch::now_ms()))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))
}

#[cfg(feature = "twitch")]
pub(crate) fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn logins() {
        assert!(valid_login("twitchdev"));
        assert!(valid_login("a_b_9"));
        assert!(!valid_login(""));
        assert!(!valid_login("../etc"));
        assert!(!valid_login(&"a".repeat(26)));
    }

    #[test]
    fn rule_request_defaults_and_unknown_fields() {
        let r: TwitchRuleRequest = serde_json::from_str("{}").unwrap();
        assert_eq!(r, TwitchRuleRequest::default());
        assert!(serde_json::from_str::<TwitchRuleRequest>(r#"{"token":"x"}"#).is_err());
    }
}
