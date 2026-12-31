// SPDX-License-Identifier: MPL-2.0
//! Updates of Kinolune OS from the app (DIST-035).
//!
//! On a NAS with Kinolune OS the update agent of the system
//! (`alpha-updated`, DIST-009) listens on a unix socket. The server, on the
//! same machine, gives its administrators the agent's state and passes on
//! what they ask for: look for an update, install it now or in the
//! maintenance window, go back to the previous version, the channel. Only
//! these calls reach the agent, never a path or a body of the client's own
//! (as in `alpha-admin`, ADR-0165). Anywhere else there is no socket, and
//! the endpoints answer 404: the app shows nothing.
//!
//! The agent asks the server before an *automatic* reboot whether somebody
//! is watching ([`crate::activity`]). A person who presses «install now» is
//! not asked; [`OsUpdate::watching`] lets the app warn them.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Json, Response};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;
use crate::sync::Hub;

/// The agent's socket on Kinolune OS.
pub const DEFAULT_SOCKET: &str = "/run/alpha-updated/api.sock";
/// The agent answers at once; what it does takes place later.
const TIMEOUT: Duration = Duration::from_secs(20);
/// No answer of the agent is near this.
const MAX_ANSWER: u64 = 1 << 20;

/// What the updates of the system are doing.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "kebab-case")]
pub enum OsUpdateState {
    /// The newest version of the channel runs.
    UpToDate,
    /// There is a newer one.
    Available,
    /// It is on the disk, a restart does not install it yet.
    Downloaded,
    /// The next restart starts it.
    Staged,
    /// The next restart goes back to the previous version.
    RollbackQueued,
    /// The agent could not tell.
    #[serde(other)]
    Unknown,
}

/// Updates of the operating system (Kinolune OS).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct OsUpdate {
    pub state: OsUpdateState,
    /// The version that runs.
    pub version: Option<String>,
    /// The version an update brings.
    pub available_version: Option<String>,
    /// The version «go back» returns to; absent when there is none.
    pub previous_version: Option<String>,
    /// What the agent is doing now: `check`, `download`, `apply`,
    /// `rollback` or `switch`.
    pub operation: Option<String>,
    /// Why the last operation failed, in English.
    pub error: Option<String>,
    /// The update will be installed in the next maintenance window.
    pub install_later: bool,
    /// When that window starts (RFC 3339).
    pub next_window: Option<String>,
    /// When the agent last looked for an update (RFC 3339).
    pub last_check: Option<String>,
    /// `stable` or `beta`.
    pub channel: String,
    /// What happens by itself: `off` (only tell), `download` or `install`
    /// (in the maintenance window).
    pub auto: String,
    /// The maintenance window, `HH:MM-HH:MM` by the server's clock.
    pub window: String,
    /// Devices that are playing something of this server now: an update
    /// restarts it.
    pub watching: usize,
    /// Data is being copied between the disks: one is being replaced or a
    /// second copy is made. A restart may make it begin again.
    pub disks_busy: bool,
}

/// What to do.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum OsUpdateAction {
    /// Look for an update.
    Check,
    /// Download it without installing.
    Download,
    /// Install it and restart now.
    Install,
    /// Install it in the next maintenance window.
    InstallLater,
    /// Do not install it in the window after all.
    Cancel,
    /// Go back to the previous version and restart now.
    Rollback,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct OsUpdateRequest {
    pub action: OsUpdateAction,
}

/// New settings; a missing one stays.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct OsUpdateSettings {
    /// `stable` or `beta`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub channel: Option<String>,
    /// `off`, `download` or `install`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub auto: Option<String>,
    /// `HH:MM-HH:MM`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub window: Option<String>,
}

/// `GET /v1/status` of the agent, what is used of it.
#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct AgentStatus {
    os_version: String,
    rollback: Option<AgentVersion>,
    staged: Option<AgentVersion>,
    update: AgentUpdate,
    settings: AgentSettings,
    next_window: Option<String>,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct AgentVersion {
    version: String,
    timestamp: String,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct AgentUpdate {
    state: String,
    current_version: String,
    available: Option<AgentVersion>,
    pending_apply: bool,
    last_check: Option<String>,
    operation: Option<AgentOperation>,
    last_error: Option<AgentError>,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct AgentOperation {
    kind: String,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct AgentError {
    message: String,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct AgentSettings {
    channel: String,
    auto: String,
    window: String,
}

fn some(s: String) -> Option<String> {
    (!s.is_empty()).then_some(s)
}

/// An image without a version of its own is known by its day.
fn version_of(v: AgentVersion) -> Option<String> {
    some(v.version).or_else(|| some(v.timestamp.chars().take(10).collect()))
}

impl AgentStatus {
    fn into_update(self, watching: usize, disks_busy: bool) -> OsUpdate {
        let u = self.update;
        OsUpdate {
            state: serde_json::from_value(serde_json::Value::String(u.state))
                .unwrap_or(OsUpdateState::Unknown),
            version: some(u.current_version).or_else(|| some(self.os_version)),
            available_version: u.available.or(self.staged).and_then(version_of),
            previous_version: self.rollback.and_then(version_of),
            operation: u.operation.and_then(|o| some(o.kind)),
            error: u.last_error.and_then(|e| some(e.message)),
            install_later: u.pending_apply,
            next_window: self.next_window,
            last_check: u.last_check,
            channel: self.settings.channel,
            auto: self.settings.auto,
            window: self.settings.window,
            watching,
            disks_busy,
        }
    }
}

/// Whether the kernel moves data between disks: RAID (md) fills a disk, btrfs replaces a disk or makes the second copy (BUG-397). The files
/// of `sys` are readable to everyone and cost nothing.
fn disks_busy(sys: &Path) -> bool {
    let any = |dir: &str, file: &str, busy: &[&str]| {
        std::fs::read_dir(sys.join(dir))
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| std::fs::read_to_string(e.path().join(file)).ok())
            .any(|s| busy.contains(&s.trim()))
    };
    any("block", "md/sync_action", &["recover"])
        || any(
            "fs/btrfs",
            "exclusive_operation",
            &["device replace", "device remove", "balance"],
        )
}

/// Why a call to the agent failed.
#[derive(Debug)]
pub(crate) enum OsUpdateError {
    Auth(AuthError),
    /// Not Kinolune OS.
    Absent,
    /// The agent refused (its status and its words).
    Refused(StatusCode, String),
    /// It does not answer as it should.
    Silent(String),
}

impl From<AuthError> for OsUpdateError {
    fn from(e: AuthError) -> Self {
        Self::Auth(e)
    }
}

impl IntoResponse for OsUpdateError {
    fn into_response(self) -> Response {
        let (status, text) = match self {
            Self::Auth(e) => return e.into_response(),
            Self::Absent => (
                StatusCode::NOT_FOUND,
                "this server does not run on Kinolune OS".to_owned(),
            ),
            Self::Refused(status, text) => (status, text),
            Self::Silent(e) => {
                tracing::warn!(error = %e, "OS update agent");
                (
                    StatusCode::BAD_GATEWAY,
                    "the update agent of the system does not answer".to_owned(),
                )
            }
        };
        (status, Json(ApiError::new(text))).into_response()
    }
}

/// The update agent of the system, where there is one.
#[derive(Debug, Clone)]
pub struct OsUpdater {
    socket: Arc<PathBuf>,
}

impl OsUpdater {
    /// The agent at `socket`; it may appear and go away at any time.
    #[must_use]
    pub fn new(socket: PathBuf) -> Self {
        Self {
            socket: Arc::new(socket),
        }
    }

    /// Whether the agent of Kinolune OS is here.
    pub(crate) fn is_there(&self) -> bool {
        self.socket.exists()
    }

    async fn status(&self, watching: usize) -> Result<OsUpdate, OsUpdateError> {
        let body = self.call("GET", "/v1/status", None).await?;
        let status: AgentStatus = serde_json::from_slice(&body)
            .map_err(|e| OsUpdateError::Silent(format!("status: {e}")))?;
        Ok(status.into_update(watching, disks_busy(Path::new("/sys"))))
    }

    async fn act(&self, action: OsUpdateAction) -> Result<(), OsUpdateError> {
        let (method, path, body) = match action {
            OsUpdateAction::Check => ("POST", "/v1/update/check", None),
            OsUpdateAction::Download => ("POST", "/v1/update/download", None),
            OsUpdateAction::Install => ("POST", "/v1/update/apply", Some(r#"{"when":"now"}"#)),
            OsUpdateAction::InstallLater => (
                "POST",
                "/v1/update/apply",
                Some(r#"{"when":"maintenance"}"#),
            ),
            OsUpdateAction::Cancel => ("DELETE", "/v1/update/apply", None),
            OsUpdateAction::Rollback => ("POST", "/v1/rollback", Some(r#"{"reboot":true}"#)),
        };
        self.call(method, path, body).await.map(drop)
    }

    #[cfg(unix)]
    async fn call(
        &self,
        method: &str,
        path: &str,
        body: Option<&str>,
    ) -> Result<Vec<u8>, OsUpdateError> {
        use std::io::ErrorKind;

        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let exchange = async {
            let mut stream = tokio::net::UnixStream::connect(self.socket.as_ref()).await?;
            let body = body.unwrap_or("");
            // HTTP/1.0: the answer is whole and ends with the connection.
            let request = format!(
                "{method} {path} HTTP/1.0\r\nHost: alpha-updated\r\n\
                 Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
                body.len()
            );
            stream.write_all(request.as_bytes()).await?;
            let mut raw = Vec::new();
            stream.take(MAX_ANSWER).read_to_end(&mut raw).await?;
            Ok::<_, std::io::Error>(raw)
        };
        let raw = match tokio::time::timeout(TIMEOUT, exchange).await {
            Err(_) => return Err(OsUpdateError::Silent("no answer in time".into())),
            Ok(Err(e)) if e.kind() == ErrorKind::NotFound => return Err(OsUpdateError::Absent),
            Ok(Err(e)) => return Err(OsUpdateError::Silent(e.to_string())),
            Ok(Ok(raw)) => raw,
        };
        let (status, body) =
            answer(&raw).ok_or_else(|| OsUpdateError::Silent("not an HTTP answer".into()))?;
        if status.is_success() {
            return Ok(body.to_vec());
        }
        if status.is_server_error() {
            return Err(OsUpdateError::Silent(format!("{path}: {status}")));
        }
        Err(OsUpdateError::Refused(status, refusal(body)))
    }

    #[cfg(not(unix))]
    #[allow(clippy::unused_async)]
    async fn call(&self, _: &str, _: &str, _: Option<&str>) -> Result<Vec<u8>, OsUpdateError> {
        let _ = (&self.socket, TIMEOUT, MAX_ANSWER, answer, refusal);
        Err(OsUpdateError::Absent)
    }
}

/// Status and body of an HTTP/1.x answer.
fn answer(raw: &[u8]) -> Option<(StatusCode, &[u8])> {
    let end = raw.windows(4).position(|w| w == b"\r\n\r\n")?;
    let line = std::str::from_utf8(raw.get(..end)?).ok()?.lines().next()?;
    let code = line.strip_prefix("HTTP/1.")?.split(' ').nth(1)?;
    Some((code.parse().ok()?, raw.get(end + 4..)?))
}

/// The agent's own words: `{"error":"…","code":"busy"}`.
fn refusal(body: &[u8]) -> String {
    let v: serde_json::Value = serde_json::from_slice(body).unwrap_or_default();
    v.get("error")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("the update agent of the system refused")
        .to_owned()
}

type Who = Option<Extension<Principal>>;

fn admin(auth: &Auth, who: &Who, peer: std::net::SocketAddr) -> Result<(), AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())
}

async fn current(updater: &OsUpdater, hub: &Hub) -> Result<Response, OsUpdateError> {
    let mut response = Json(updater.status(hub.watching_now()).await?).into_response();
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    Ok(response)
}

/// Updates of the operating system.
///
/// Only on Kinolune OS. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/system/update",
    tag = "system",
    operation_id = "osUpdate",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The state", body = OsUpdate),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "Not Kinolune OS", body = ApiError),
        (status = 502, description = "The update agent does not answer", body = ApiError),
    )
)]
pub(crate) async fn status(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(updater): State<OsUpdater>,
    State(hub): State<Hub>,
    who: Who,
) -> Result<Response, OsUpdateError> {
    admin(&auth, &who, peer)?;
    current(&updater, &hub).await
}

/// Looks for an update, installs it or goes back.
///
/// The answer comes at once; the work goes on and is seen in the state.
/// `install` and `rollback` restart the machine. For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/system/update",
    tag = "system",
    operation_id = "osUpdateAction",
    request_body = OsUpdateRequest,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Started; the state now", body = OsUpdate),
        (status = 400, description = "An unknown action", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "Not Kinolune OS", body = ApiError),
        (status = 409, description = "Another operation runs, or there is nothing to do", body = ApiError),
        (status = 502, description = "The update agent does not answer", body = ApiError),
    )
)]
pub(crate) async fn act(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(updater): State<OsUpdater>,
    State(hub): State<Hub>,
    who: Who,
    body: Bytes,
) -> Result<Response, OsUpdateError> {
    admin(&auth, &who, peer)?;
    let request: OsUpdateRequest = parse(&body)?;
    updater.act(request.action).await?;
    tracing::info!(action = ?request.action, "OS update asked for by an administrator");
    current(&updater, &hub).await
}

/// Changes the channel, what happens by itself and the maintenance window.
///
/// For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/system/update",
    tag = "system",
    operation_id = "osUpdateSettings",
    request_body = OsUpdateSettings,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Changed; the state now", body = OsUpdate),
        (status = 400, description = "A wrong value", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "Not Kinolune OS", body = ApiError),
        (status = 409, description = "Another operation runs", body = ApiError),
        (status = 502, description = "The update agent does not answer", body = ApiError),
    )
)]
pub(crate) async fn configure(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(updater): State<OsUpdater>,
    State(hub): State<Hub>,
    who: Who,
    body: Bytes,
) -> Result<Response, OsUpdateError> {
    admin(&auth, &who, peer)?;
    let settings: OsUpdateSettings = parse(&body)?;
    let body = serde_json::to_string(&settings)
        .map_err(|e| OsUpdateError::from(AuthError::Internal(e.to_string())))?;
    updater.call("PUT", "/v1/settings", Some(&body)).await?;
    current(&updater, &hub).await
}

fn parse<T: serde::de::DeserializeOwned>(body: &[u8]) -> Result<T, OsUpdateError> {
    serde_json::from_slice(body)
        .map_err(|e| AuthError::Invalid(format!("request body: {e}")).into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_disk_being_filled_is_seen() {
        let sys = tempfile::tempdir().unwrap();
        assert!(!disks_busy(sys.path()), "a system without RAID and btrfs");
        let put = |file: &str, text: &str| {
            let file = sys.path().join(file);
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            std::fs::write(file, text).unwrap();
        };
        let (md, btrfs) = (
            "block/md0/md/sync_action",
            "fs/btrfs/ab-cd/exclusive_operation",
        );
        put("block/sda/size", "1\n");
        put("fs/btrfs/features/raid1c34", "0\n");
        put(md, "idle\n");
        put(btrfs, "none\n");
        assert!(!disks_busy(sys.path()));
        for (file, busy, still) in [
            (md, "recover\n", "check\n"),
            (btrfs, "device replace\n", "swap activate\n"),
            (btrfs, "balance\n", "balance paused\n"),
        ] {
            put(file, busy);
            assert!(disks_busy(sys.path()), "{busy}");
            put(file, still);
            assert!(!disks_busy(sys.path()), "{still}");
        }
    }

    #[test]
    fn the_agent_in_our_words() {
        let s: AgentStatus = serde_json::from_str(
            r#"{"os_version":"45.1","booted":{"digest":"sha256:a","version":"45.1"},
                "rollback":{"digest":"sha256:0","timestamp":"2026-12-01T10:00:00Z"},
                "rollback_queued":false,
                "update":{"state":"available","current_version":"45.1",
                  "available":{"digest":"sha256:b","version":"45.2"},"pending_apply":true,
                  "last_check":"2026-12-17T02:00:00Z","operation":{"kind":"download",
                  "started_at":"2026-12-17T02:00:01Z","auto":true},
                  "last_error":{"op":"check","message":"no route","at":"2026-12-16T02:00:00Z"}},
                "settings":{"channel":"stable","auto":"install","window":"03:00-05:00"},
                "next_window":"2026-12-18T03:00:00Z"}"#,
        )
        .unwrap();
        let u = s.into_update(2, false);
        assert_eq!(u.state, OsUpdateState::Available);
        assert_eq!(u.version.as_deref(), Some("45.1"));
        assert_eq!(u.available_version.as_deref(), Some("45.2"));
        assert_eq!(u.previous_version.as_deref(), Some("2026-12-01"));
        assert_eq!(u.operation.as_deref(), Some("download"));
        assert_eq!(u.error.as_deref(), Some("no route"));
        assert!(u.install_later);
        assert_eq!((u.channel.as_str(), u.watching), ("stable", 2));
    }

    #[test]
    fn a_state_of_tomorrow_is_unknown() {
        let s: AgentStatus =
            serde_json::from_str(r#"{"update":{"state":"healing"},"new":1}"#).unwrap();
        let u = s.into_update(0, false);
        assert_eq!(u.state, OsUpdateState::Unknown);
        assert_eq!((u.version, u.available_version), (None, None));
    }

    #[test]
    fn answers() {
        let (status, body) =
            answer(b"HTTP/1.0 409 Conflict\r\nA: b\r\n\r\n{\"error\":\"busy\"}").unwrap();
        assert_eq!(status, StatusCode::CONFLICT);
        assert_eq!(refusal(body), "busy");
        assert_eq!(refusal(b"oops"), "the update agent of the system refused");
        assert!(answer(b"HTTP/1.0 200 OK\r\n").is_none());
        assert!(answer(b"hello\r\n\r\n").is_none());
    }
}
