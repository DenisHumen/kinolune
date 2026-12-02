// SPDX-License-Identifier: MPL-2.0
//! AniDB UDP on the server with the owner's account (SRV-024,
//! ADR-0197-anidb-account; the client is META-011).
//!
//! The server already computes ed2k hashes of local files in the
//! background ([`crate::libraries`]). With an AniDB account set, every
//! metadata run then asks AniDB about the hashes of eligible files
//! ([`pa_catalog::Catalog::identify_by_anidb`]): the hash confirms a match
//! or wins over the name, and the user gets a notice. The client is
//! [`AnidbUdp`]: one packet every four seconds, bans and pauses kept in the
//! library database, so they outlive a restart.
//!
//! - **Account.** Set by an administrator signed in with a password
//!   (`PUT /api/v1/anidb`), kept in the server's encrypted secrets file
//!   (`server.anidb.username`, `server.anidb.password`), never in logs and
//!   never sent back: `GET /api/v1/anidb` shows the user name only. Like
//!   the family key, the password travels only inside TLS (or from the
//!   machine itself).
//! - **Opt-in.** Without an account nothing is sent to AniDB (research 03
//!   §3.2: AniDB counts limits per account and device).
//! - **Config** (`[anidb]`): `server` (AniDB's UDP address), `local_port`
//!   (AniDB asks clients to keep the same port), `max_files` per run.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Json, Response};
use pa_catalog::anidb::{AnidbReport, AnidbRunOptions};
use pa_catalog::pa_metadata::anidb::AnidbAccount;
use pa_catalog::pa_metadata::anidb::udp::{AnidbUdp, StdUdpTransport, UdpConfig};
use pa_catalog::pa_metadata::clock::SystemClock;
use pa_catalog::{CancelToken, Catalog};
use pa_secrets::{SecretKey, SecretStore, SecretString};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::config::AnidbConfig;
use crate::http::PeerAddr;
use crate::libraries::Libraries;

/// Secret with the AniDB user name.
const SECRET_USER: &str = "server.anidb.username";
/// Secret with the AniDB password.
const SECRET_PASSWORD: &str = "server.anidb.password";
/// Longest user name or password accepted.
const MAX_LEN: usize = 256;

/// The last AniDB run (`GET /api/v1/anidb`).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct AnidbRun {
    /// Files that qualified (an ed2k hash, anime or unmatched).
    pub files: u64,
    /// Files asked (one packet each).
    pub asked: u64,
    /// Matches the hash confirmed.
    pub confirmed: u64,
    /// Files the hash moved to another work.
    pub corrected: u64,
    /// Files AniDB does not know.
    pub unknown: u64,
    /// AniDB paused us until then (Unix seconds): a ban or a busy server.
    pub paused_until: Option<u64>,
    /// Why the run stopped early (a refused login, …).
    pub error: Option<String>,
    /// When the run ended (Unix ms).
    pub finished_at_ms: i64,
}

impl AnidbRun {
    fn of(r: &AnidbReport, finished_at_ms: i64) -> Self {
        let n = |v: usize| v as u64;
        Self {
            files: n(r.files),
            asked: n(r.asked),
            confirmed: n(r.confirmed),
            corrected: n(r.corrected),
            unknown: n(r.unknown),
            paused_until: r.paused_until,
            error: r.error.clone(),
            finished_at_ms,
        }
    }
}

/// `GET /api/v1/anidb`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct AnidbStatus {
    /// An account is set: the server asks AniDB by hash.
    pub enabled: bool,
    /// The AniDB user name; the password is never shown.
    pub username: Option<String>,
    /// The last run since the server started.
    pub last_run: Option<AnidbRun>,
    /// Files AniDB moved to another work that nobody has seen yet.
    pub unseen_notices: u64,
}

/// `PUT /api/v1/anidb`.
#[derive(Clone, Deserialize, ToSchema)]
pub struct AnidbLogin {
    /// AniDB user name.
    pub username: String,
    /// AniDB password.
    pub password: String,
}

impl std::fmt::Debug for AnidbLogin {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AnidbLogin")
            .field("username", &self.username)
            .finish_non_exhaustive()
    }
}

struct Inner {
    secrets: Arc<dyn SecretStore>,
    config: AnidbConfig,
    tls: bool,
    account: Mutex<Option<AnidbAccount>>,
    /// The client of the account, kept between runs: its queue keeps four
    /// seconds between the packets of consecutive runs too.
    client: Mutex<Option<Arc<AnidbUdp>>>,
    last: Mutex<Option<AnidbRun>>,
}

/// The AniDB account of the server and its runs; cheap to clone.
#[derive(Clone)]
pub struct AnidbControl {
    inner: Arc<Inner>,
}

impl std::fmt::Debug for AnidbControl {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AnidbControl")
            .field("enabled", &lock(&self.inner.account).is_some())
            .finish_non_exhaustive()
    }
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

fn secret_key(name: &str) -> SecretKey {
    SecretKey::new(name).expect("a valid secret name")
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

impl AnidbControl {
    /// Reads the account from `secrets` (blocking). `tls`: the server
    /// speaks HTTPS, so the password may come over the network.
    pub fn open(secrets: Arc<dyn SecretStore>, config: &AnidbConfig, tls: bool) -> Self {
        let get = |name| match secrets.get(&secret_key(name)) {
            Ok(v) => v,
            Err(e) => {
                tracing::warn!(error = %e, "AniDB account not readable");
                None
            }
        };
        let account = match (get(SECRET_USER), get(SECRET_PASSWORD)) {
            (Some(user), Some(password)) => AnidbAccount::new(user.expose(), password.expose()),
            _ => None,
        };
        if let Some(a) = &account {
            tracing::info!(user = %a.username, "AniDB account set: files are matched by hash");
        }
        Self {
            inner: Arc::new(Inner {
                secrets,
                config: config.clone(),
                tls,
                account: Mutex::new(account),
                client: Mutex::new(None),
                last: Mutex::new(None),
            }),
        }
    }

    /// An account is set.
    pub fn enabled(&self) -> bool {
        lock(&self.inner.account).is_some()
    }

    /// Sets the account (blocking: saves the secrets).
    pub fn set_account(&self, username: &str, password: &str) -> Result<(), AuthError> {
        if username.len() > MAX_LEN || password.len() > MAX_LEN {
            return Err(AuthError::Invalid(format!("at most {MAX_LEN} bytes")));
        }
        let account = AnidbAccount::new(username, password)
            .ok_or_else(|| AuthError::Invalid("user name and password are required".into()))?;
        let store = &self.inner.secrets;
        store
            .set(
                &secret_key(SECRET_USER),
                &SecretString::new(account.username.clone()),
            )
            .and_then(|()| {
                store.set(
                    &secret_key(SECRET_PASSWORD),
                    &SecretString::new(password.to_owned()),
                )
            })
            .map_err(|e| AuthError::Internal(format!("AniDB account not saved: {e}")))?;
        tracing::info!(user = %account.username, "AniDB account set");
        *lock(&self.inner.account) = Some(account);
        lock(&self.inner.client).take();
        Ok(())
    }

    /// Removes the account (blocking): nothing more goes to AniDB.
    pub fn clear(&self) -> Result<(), AuthError> {
        for name in [SECRET_USER, SECRET_PASSWORD] {
            self.inner
                .secrets
                .delete(&secret_key(name))
                .map_err(|e| AuthError::Internal(format!("AniDB account not removed: {e}")))?;
        }
        lock(&self.inner.client).take();
        if lock(&self.inner.account).take().is_some() {
            tracing::info!("AniDB account removed");
        }
        Ok(())
    }

    /// The last run.
    pub fn last_run(&self) -> Option<AnidbRun> {
        lock(&self.inner.last).clone()
    }

    /// One AniDB run over `catalog` (blocking; one packet every four
    /// seconds). `None` without an account or without a socket (offline:
    /// the next run tries again).
    pub fn run(&self, catalog: &Catalog, cancel: &CancelToken) -> Option<AnidbReport> {
        let client = self.client()?;
        let options = AnidbRunOptions {
            max_files: self.inner.config.max_files.max(1),
            ..AnidbRunOptions::default()
        };
        let report = catalog.identify_by_anidb(client.as_ref(), &options, cancel, &mut |_, _| {});
        client.logout();
        match report {
            Ok(r) => {
                if r.asked > 0 || r.error.is_some() {
                    tracing::info!(
                        files = r.files,
                        asked = r.asked,
                        confirmed = r.confirmed,
                        corrected = r.corrected,
                        unknown = r.unknown,
                        paused_until = ?r.paused_until,
                        error = ?r.error,
                        "AniDB run"
                    );
                }
                *lock(&self.inner.last) = Some(AnidbRun::of(&r, now_ms()));
                Some(r)
            }
            Err(e) => {
                tracing::warn!(error = %e, "AniDB run failed");
                *lock(&self.inner.last) = Some(AnidbRun {
                    error: Some(e.to_string()),
                    finished_at_ms: now_ms(),
                    ..AnidbRun::default()
                });
                None
            }
        }
    }

    /// The client of the account, made on first use.
    fn client(&self) -> Option<Arc<AnidbUdp>> {
        let account = lock(&self.inner.account).clone()?;
        let mut slot = lock(&self.inner.client);
        if let Some(c) = slot.as_ref() {
            return Some(Arc::clone(c));
        }
        let transport =
            match StdUdpTransport::connect(&self.inner.config.server, self.inner.config.local_port)
            {
                Ok(t) => t,
                Err(e) => {
                    tracing::warn!(error = %e, "AniDB is not reachable");
                    return None;
                }
            };
        let client = Arc::new(AnidbUdp::new(
            account,
            UdpConfig::default(),
            Box::new(transport),
            Arc::new(SystemClock::default()),
        ));
        *slot = Some(Arc::clone(&client));
        Some(client)
    }

    fn status(&self, unseen_notices: u64) -> AnidbStatus {
        AnidbStatus {
            enabled: self.enabled(),
            username: lock(&self.inner.account)
                .as_ref()
                .map(|a| a.username.clone()),
            last_run: self.last_run(),
            unseen_notices,
        }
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

async fn status_of(control: &AnidbControl, libraries: &Libraries) -> AnidbStatus {
    let catalog = Arc::clone(libraries.catalog());
    let unseen = tokio::task::spawn_blocking(move || {
        catalog
            .match_notices()
            .map(|n| {
                n.iter()
                    .filter(|n| n.provider == pa_catalog::anidb::PROVIDER)
                    .count() as u64
            })
            .unwrap_or(0)
    })
    .await
    .unwrap_or(0);
    control.status(unseen)
}

/// AniDB on this server.
///
/// Whether an account is set (its user name, never the password) and the
/// last run. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/anidb",
    tag = "anidb",
    operation_id = "anidbStatus",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "AniDB on this server", body = AnidbStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn status(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<AnidbControl>,
    State(libraries): State<Libraries>,
    who: Who,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    Ok(no_store(
        Json(status_of(&control, &libraries).await).into_response(),
    ))
}

/// Sets the AniDB account of the server.
///
/// From now on files with an ed2k hash are matched by AniDB (one packet
/// every four seconds); a run starts at once. The password is kept in the
/// server's encrypted secrets and travels only over HTTPS. For
/// administrators.
#[utoipa::path(
    put,
    path = "/api/v1/anidb",
    tag = "anidb",
    operation_id = "setAnidbAccount",
    request_body = AnidbLogin,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The account is set", body = AnidbStatus),
        (status = 400, description = "An empty user name or password", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or plain HTTP", body = ApiError),
    )
)]
pub(crate) async fn set(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<AnidbControl>,
    State(libraries): State<Libraries>,
    who: Who,
    body: Bytes,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    if !(control.inner.tls || peer.ip().is_loopback()) {
        return Err(AuthError::Forbidden(
            "the AniDB password travels only over HTTPS",
        ));
    }
    let login: AnidbLogin = serde_json::from_slice(&body)
        .map_err(|_| AuthError::Invalid("request body: username and password".into()))?;
    let c = control.clone();
    tokio::task::spawn_blocking(move || c.set_account(&login.username, &login.password))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))??;
    libraries.kick_metadata();
    Ok(no_store(
        Json(status_of(&control, &libraries).await).into_response(),
    ))
}

/// Removes the AniDB account of the server.
///
/// Nothing more is sent to AniDB; matches made by hash stay. For
/// administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/anidb",
    tag = "anidb",
    operation_id = "removeAnidbAccount",
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "No account"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn remove(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<AnidbControl>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, &who, peer)?;
    tokio::task::spawn_blocking(move || control.clear())
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))??;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn login_debug_hides_the_password() {
        let login = AnidbLogin {
            username: "viewer".into(),
            password: "hunter2".into(),
        };
        let shown = format!("{login:?}");
        assert!(shown.contains("viewer") && !shown.contains("hunter2"));
    }

    #[test]
    fn status_json_has_no_password() {
        let status = AnidbStatus {
            enabled: true,
            username: Some("viewer".into()),
            last_run: Some(AnidbRun::default()),
            unseen_notices: 0,
        };
        let json = serde_json::to_string(&status).unwrap();
        assert!(!json.contains("password"), "{json}");
    }
}
