// SPDX-License-Identifier: MPL-2.0
//! The anonymous count of installs (SUB-030, ADR-0228 §3, §5): once a UTC
//! day the server tells our backend that it is there.
//!
//! - **What goes.** `{id, kind: "server", platform, version, first}`: a
//!   random id made for that day only, so two days cannot be linked;
//!   nothing about the libraries, the people or the network. [`Mark`] is
//!   the whole body.
//! - **When.** Only in builds that know the backend (`KINOLUNE_ACCOUNT_URL`
//!   at build time or `[stats] url`), and only after an administrator saw
//!   the notice of the web page and left the count on
//!   (`GET`/`PUT /api/v1/system/install-count`).
//! - **Off.** The switch on the web page, `[stats] install_count = false`
//!   or `ALPHA_MEDIA_INSTALL_COUNT=off`.
//!
//! The answer is kept in `install-count.json` of the data directory. The
//! daily task is started by the server program ([`InstallCount::start`]);
//! tests and embedders never touch the network.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, State};
use axum::http::{HeaderValue, header};
use axum::response::{IntoResponse, Json, Response};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::config::StatsConfig;
use crate::http::PeerAddr;

/// The administrator's answer and the day counted last.
const STATE_FILE: &str = "install-count.json";
/// A new day is looked for this often; a failed mark is tried again then.
const CHECK_EVERY: Duration = Duration::from_secs(3600);
const DAY_SECS: u64 = 86_400;

/// One mark, as the backend takes it. A new field here needs a row in
/// ADR-0228 §3 and in the privacy policy §5.1 first.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Mark {
    /// Random, for one UTC day only.
    pub id: String,
    /// Always `server`.
    pub kind: &'static str,
    /// `linux`, `windows`, `macos` or `docker`.
    pub platform: &'static str,
    /// Version of the server.
    pub version: &'static str,
    /// The first mark of this install.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub first: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
struct Saved {
    /// The administrator turned the count off.
    off: bool,
    /// An administrator saw the notice and answered it.
    answered: bool,
    /// The UTC day (since 1970) of `id`, or the day counted last.
    day: u64,
    /// The id of `day` until the backend took it: a retry is not counted
    /// twice.
    id: Option<String>,
    /// The backend took a mark of this install before.
    known: bool,
}

/// `GET /api/v1/system/install-count`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct InstallCountStatus {
    /// This server can count installs: the build knows our backend and the
    /// configuration allows it. Otherwise there is nothing to show.
    pub available: bool,
    /// The count is on (the default).
    pub on: bool,
    /// An administrator answered the notice. Before that nothing is sent.
    pub answered: bool,
}

/// `PUT /api/v1/system/install-count`.
#[derive(Debug, Clone, Copy, Deserialize, ToSchema)]
pub struct InstallCountChoice {
    /// Count this server.
    pub on: bool,
}

struct Inner {
    /// Where marks go; `None`: no count in this server.
    url: Option<String>,
    platform: Option<&'static str>,
    file: PathBuf,
    saved: Mutex<Saved>,
}

/// The count of this server; cheap to clone.
#[derive(Clone)]
pub struct InstallCount {
    inner: Arc<Inner>,
}

impl std::fmt::Debug for InstallCount {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("InstallCount")
            .field("status", &self.status())
            .finish_non_exhaustive()
    }
}

/// The backend's name of the system, `None` for one it does not count.
fn platform() -> Option<&'static str> {
    let container = ["/.dockerenv", "/run/.containerenv"]
        .iter()
        .any(|p| Path::new(p).exists());
    if container {
        return Some("docker");
    }
    match std::env::consts::OS {
        os @ ("linux" | "windows" | "macos") => Some(os),
        _ => None,
    }
}

/// `{base}/v1/stats/ping` over HTTPS; plain HTTP only to this machine
/// (a test backend).
fn ping_url(base: &str) -> Option<String> {
    let base = base.trim().trim_end_matches('/');
    let local = ["http://127.0.0.1", "http://localhost", "http://[::1]"]
        .iter()
        .any(|p| {
            base.strip_prefix(p)
                .is_some_and(|rest| rest.is_empty() || rest.starts_with([':', '/']))
        });
    let https = base.strip_prefix("https://").is_some_and(|h| !h.is_empty());
    (https || local).then(|| format!("{base}/v1/stats/ping"))
}

fn today() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() / DAY_SECS)
}

fn new_id() -> String {
    let mut bytes = [0u8; 16];
    getrandom::fill(&mut bytes).expect("system random source");
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Sends one mark (blocking).
fn post(url: &str, mark: &Mark) -> Result<(), String> {
    let agent = ureq::Agent::config_builder()
        .timeout_global(Some(Duration::from_secs(15)))
        .http_status_as_error(false)
        .max_redirects(0)
        .user_agent("Kinolune-server")
        .build()
        .new_agent();
    let json = serde_json::to_string(mark).map_err(|e| e.to_string())?;
    let answer = agent
        .post(url)
        .header("content-type", "application/json")
        .send(json)
        .map_err(|e| e.to_string())?;
    match answer.status().as_u16() {
        204 => Ok(()),
        status => Err(format!("HTTP {status}")),
    }
}

impl InstallCount {
    /// Reads the answer kept in `data_dir` (blocking).
    pub fn open(config: &StatsConfig, data_dir: &Path) -> Self {
        let file = data_dir.join(STATE_FILE);
        let saved = match std::fs::read(&file) {
            Ok(bytes) => serde_json::from_slice(&bytes).unwrap_or_else(|e| {
                // Unreadable: ask again rather than send without an answer.
                tracing::warn!(error = %e, file = %file.display(), "install count answer not read");
                Saved::default()
            }),
            Err(_) => Saved::default(),
        };
        Self {
            inner: Arc::new(Inner {
                url: config
                    .install_count
                    .then(|| ping_url(&config.url))
                    .flatten(),
                platform: platform(),
                file,
                saved: Mutex::new(saved),
            }),
        }
    }

    fn saved(&self) -> MutexGuard<'_, Saved> {
        self.inner
            .saved
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    /// Changes the kept state, on disk first (blocking).
    fn change(&self, f: impl FnOnce(&mut Saved)) -> std::io::Result<()> {
        let mut saved = self.saved();
        let mut next = saved.clone();
        f(&mut next);
        let json = serde_json::to_vec(&next).map_err(std::io::Error::other)?;
        crate::tls::write_atomic(&self.inner.file, &json, true)?;
        *saved = next;
        Ok(())
    }

    /// What the web page shows.
    pub fn status(&self) -> InstallCountStatus {
        let saved = self.saved();
        InstallCountStatus {
            available: self.inner.url.is_some() && self.inner.platform.is_some(),
            on: !saved.off,
            answered: saved.answered,
        }
    }

    /// The administrator's answer (blocking).
    pub fn set(&self, on: bool) -> std::io::Result<()> {
        self.change(|s| {
            s.off = !on;
            s.answered = true;
            if !on {
                s.id = None;
            }
        })
    }

    /// The mark to send on `day`; `None` when there is none to send
    /// (blocking).
    fn due(&self, day: u64) -> std::io::Result<Option<Mark>> {
        let (Some(_), Some(platform)) = (&self.inner.url, self.inner.platform) else {
            return Ok(None);
        };
        {
            let saved = self.saved();
            if saved.off || !saved.answered || (saved.day == day && saved.id.is_none()) {
                return Ok(None);
            }
        }
        // Kept before it is sent: a restart in between repeats the id.
        self.change(|s| {
            if s.day != day || s.id.is_none() {
                s.day = day;
                s.id = Some(new_id());
            }
        })?;
        let saved = self.saved();
        Ok(saved.id.clone().map(|id| Mark {
            id,
            kind: "server",
            platform,
            version: crate::VERSION,
            first: !saved.known,
        }))
    }

    /// Sends the mark of `day` with `send` unless it was sent (blocking).
    /// `true`: a mark went out and was taken.
    pub fn count_with(
        &self,
        day: u64,
        send: impl FnOnce(&str, &Mark) -> Result<(), String>,
    ) -> bool {
        let mark = match self.due(day) {
            Ok(Some(mark)) => mark,
            Ok(None) => return false,
            Err(e) => {
                tracing::warn!(error = %e, "install count not kept, so not sent");
                return false;
            }
        };
        let url = self.inner.url.as_deref().unwrap_or_default();
        if let Err(e) = send(url, &mark) {
            tracing::info!(error = %e, "install count not sent; tried again later");
            return false;
        }
        tracing::debug!(
            platform = mark.platform,
            version = mark.version,
            "install counted"
        );
        if let Err(e) = self.change(|s| {
            s.known = true;
            if s.day == day {
                s.id = None;
            }
        }) {
            tracing::warn!(error = %e, "install count not kept");
        }
        true
    }

    /// Counts now and then looks for a new day every hour, on the Tokio
    /// runtime. `None`: no count in this server.
    pub fn start(&self) -> Option<tokio::task::JoinHandle<()>> {
        let status = self.status();
        if !status.available {
            return None;
        }
        if !status.answered {
            tracing::info!(
                "this server can be counted once a day (platform, version, a random number of \
                 the day); nothing is sent until the administrator answers on the web page, \
                 off with ALPHA_MEDIA_INSTALL_COUNT=off"
            );
        }
        let count = self.clone();
        Some(tokio::spawn(async move {
            let mut tick = tokio::time::interval(CHECK_EVERY);
            loop {
                tick.tick().await;
                let count = count.clone();
                let _ = tokio::task::spawn_blocking(move || count.count_with(today(), post)).await;
            }
        }))
    }
}

// --- handlers --------------------------------------------------------------------

type Who = Option<Extension<Principal>>;

fn answer(count: &InstallCount) -> Response {
    let mut response = Json(count.status()).into_response();
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response
}

/// The anonymous count of installs.
///
/// Whether this server can be counted, whether it is, and whether an
/// administrator was told. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/system/install-count",
    tag = "system",
    operation_id = "installCount",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The count of this server", body = InstallCountStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn status(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(count): State<InstallCount>,
    who: Who,
) -> Result<Response, AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())?;
    Ok(answer(&count))
}

/// Turns the count on or off.
///
/// Also the answer to the notice: after `on = true` the server sends one
/// mark a UTC day, after `on = false` none. For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/system/install-count",
    tag = "system",
    operation_id = "setInstallCount",
    request_body = InstallCountChoice,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Kept", body = InstallCountStatus),
        (status = 400, description = "Not a choice", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn set(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(count): State<InstallCount>,
    who: Who,
    body: Bytes,
) -> Result<Response, AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())?;
    let choice: InstallCountChoice = serde_json::from_slice(&body)
        .map_err(|_| AuthError::Invalid("request body: on (true or false)".into()))?;
    let c = count.clone();
    tokio::task::spawn_blocking(move || c.set(choice.on))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?
        .map_err(|e| AuthError::Internal(format!("install count not saved: {e}")))?;
    tracing::info!(on = choice.on, "install count answered");
    Ok(answer(&count))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config(url: &str) -> StatsConfig {
        StatsConfig {
            install_count: true,
            url: url.to_owned(),
        }
    }

    fn open(dir: &Path) -> InstallCount {
        InstallCount::open(&config("https://example.org/"), dir)
    }

    /// Counts `day`; what was sent, and whether the backend is there.
    fn count(c: &InstallCount, day: u64, online: bool) -> Option<Mark> {
        let mut sent = None;
        c.count_with(day, |url, mark| {
            assert_eq!(url, "https://example.org/v1/stats/ping");
            sent = Some(mark.clone());
            if online {
                Ok(())
            } else {
                Err("offline".into())
            }
        });
        sent
    }

    #[test]
    fn nothing_before_the_answer_then_the_agreed_fields() {
        let dir = tempfile::tempdir().unwrap();
        let c = open(dir.path());
        assert_eq!(count(&c, 1, true), None);
        c.set(true).unwrap();
        let mark = count(&c, 1, true).unwrap();
        let json = serde_json::to_value(&mark).unwrap();
        let mut keys: Vec<_> = json.as_object().unwrap().keys().cloned().collect();
        keys.sort();
        assert_eq!(keys, ["first", "id", "kind", "platform", "version"]);
        assert_eq!(json["kind"], "server");
        assert_eq!(json["version"], crate::VERSION);
        assert_eq!(mark.id.len(), 32);
        // The id is not kept once the day was counted.
        let kept = std::fs::read_to_string(dir.path().join(STATE_FILE)).unwrap();
        assert!(!kept.contains(&mark.id));
    }

    #[test]
    fn once_a_day_with_a_new_id() {
        let dir = tempfile::tempdir().unwrap();
        let c = open(dir.path());
        c.set(true).unwrap();
        let one = count(&c, 1, true).unwrap();
        assert_eq!(count(&c, 1, true), None);
        // Also after a restart.
        let c = open(dir.path());
        assert_eq!(count(&c, 1, true), None);
        let two = count(&c, 2, true).unwrap();
        assert_ne!(one.id, two.id);
        assert!(one.first && !two.first);
        assert!(
            serde_json::to_value(&two).unwrap().get("first").is_none(),
            "only when true"
        );
    }

    #[test]
    fn offline_repeats_the_id_of_the_day() {
        let dir = tempfile::tempdir().unwrap();
        let c = open(dir.path());
        c.set(true).unwrap();
        let one = count(&c, 1, false).unwrap();
        let c = open(dir.path());
        assert_eq!(count(&c, 1, false).unwrap(), one);
        let next = count(&c, 2, true).unwrap();
        assert_ne!(next.id, one.id);
        assert!(next.first, "the backend saw none before");
    }

    #[test]
    fn off_sends_nothing_and_survives_a_restart() {
        let dir = tempfile::tempdir().unwrap();
        let c = open(dir.path());
        c.set(true).unwrap();
        count(&c, 1, false).unwrap();
        c.set(false).unwrap();
        assert_eq!(count(&c, 1, true), None);
        let c = open(dir.path());
        assert_eq!(count(&c, 2, true), None);
        let s = c.status();
        assert!(s.available && s.answered && !s.on);
        c.set(true).unwrap();
        assert!(count(&c, 2, true).is_some());
    }

    #[test]
    fn a_broken_file_asks_again() {
        let dir = tempfile::tempdir().unwrap();
        open(dir.path()).set(true).unwrap();
        std::fs::write(dir.path().join(STATE_FILE), "{").unwrap();
        let c = open(dir.path());
        assert!(!c.status().answered);
        assert_eq!(count(&c, 1, true), None);
    }

    #[tokio::test]
    async fn no_backend_or_switched_off_no_count() {
        let dir = tempfile::tempdir().unwrap();
        for config in [
            config(""),
            config("http://example.org"),
            config("http://localhost.example.org"),
            StatsConfig {
                install_count: false,
                ..config("https://example.org")
            },
        ] {
            let c = InstallCount::open(&config, dir.path());
            c.set(true).unwrap();
            assert!(!c.status().available, "{config:?}");
            assert!(c.start().is_none());
            assert_eq!(count(&c, 1, true), None);
        }
        assert_eq!(
            ping_url("http://127.0.0.1:8080").as_deref(),
            Some("http://127.0.0.1:8080/v1/stats/ping")
        );
    }

    #[test]
    fn over_http_one_post_with_the_body() {
        use std::io::{BufRead, BufReader, Read, Write};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let backend = std::thread::spawn(move || {
            let (tcp, _) = listener.accept().unwrap();
            let mut reader = BufReader::new(tcp);
            let (mut head, mut length) = (String::new(), 0);
            loop {
                let mut line = String::new();
                reader.read_line(&mut line).unwrap();
                if line == "\r\n" {
                    break;
                }
                let lower = line.to_lowercase();
                if let Some(n) = lower.strip_prefix("content-length:") {
                    length = n.trim().parse().unwrap();
                }
                head.push_str(&lower);
            }
            let mut body = vec![0; length];
            reader.read_exact(&mut body).unwrap();
            reader
                .get_mut()
                .write_all(b"HTTP/1.1 204 No Content\r\nconnection: close\r\n\r\n")
                .unwrap();
            (
                head,
                serde_json::from_slice::<serde_json::Value>(&body).unwrap(),
            )
        });
        let dir = tempfile::tempdir().unwrap();
        let c = InstallCount::open(&config(&format!("http://{addr}")), dir.path());
        c.set(true).unwrap();
        assert!(c.count_with(1, post));
        let (head, body) = backend.join().unwrap();
        assert!(head.starts_with("post /v1/stats/ping "), "{head}");
        assert!(!head.contains("cookie") && !head.contains("authorization"));
        assert!(!head.contains(crate::VERSION), "only in the body: {head}");
        assert_eq!(body["kind"], "server");
        assert!(!c.count_with(1, post), "once a day");
    }
}
