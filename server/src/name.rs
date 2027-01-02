// SPDX-License-Identifier: MPL-2.0
//! The name of this server, in one place (UI-086). The owner gives it when
//! installing (`[discovery] name`, `ALPHA_MEDIA_NAME`, else the host name)
//! and may change it from an app. The web page, the announcement on the LAN
//! and the other servers of the family all take it from here.
//!
//! The name chosen in an app is kept in `name.json` of the data directory
//! and wins over the configuration; an empty one goes back to it. Servers
//! are told apart by `server_id`, never by the name.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, State};
use axum::response::Json;
use serde::{Deserialize, Serialize};
use tokio::sync::watch;
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;

/// The longest name, characters.
const MAX: usize = 40;

/// The name as `/api/v1/system/name` takes and gives it, and as the file
/// keeps it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct ServerNameBody {
    /// Up to 40 characters on one line; empty: the name given when the
    /// server was installed.
    pub name: String,
}

/// The name of the server; clones share it.
#[derive(Clone)]
pub struct ServerName {
    inner: Arc<Inner>,
}

struct Inner {
    file: PathBuf,
    /// The configuration gives no name: it is that of the computer.
    of_host: bool,
    /// One change at a time: the file and the value agree.
    given: Mutex<Given>,
    now: watch::Sender<String>,
}

struct Given {
    /// From the configuration or the host.
    installed: String,
    /// Somebody gave another one in an app.
    chosen: bool,
}

/// `name` as it is shown: trimmed, one line, not too long.
fn tidy(name: &str) -> Result<String, &'static str> {
    let name = name.trim();
    if name.chars().any(char::is_control) {
        return Err("name: one line of text");
    }
    if name.chars().count() > MAX {
        return Err("name: at most 40 characters");
    }
    Ok(name.to_owned())
}

impl ServerName {
    /// Reads the chosen name (blocking).
    pub fn open(configured: Option<&str>, data_dir: &Path) -> Self {
        let installed = crate::announce::display_name(configured);
        let file = data_dir.join("name.json");
        let chosen = match std::fs::read(&file) {
            Ok(json) => serde_json::from_slice::<ServerNameBody>(&json)
                .map_err(|e| e.to_string())
                .and_then(|b| tidy(&b.name).map_err(str::to_owned))
                .unwrap_or_else(|error| {
                    tracing::warn!(error, file = %file.display(), "name of the server not read");
                    String::new()
                }),
            Err(_) => String::new(),
        };
        let given = Given {
            installed: installed.clone(),
            chosen: !chosen.is_empty(),
        };
        let now = if given.chosen { chosen } else { installed };
        Self {
            inner: Arc::new(Inner {
                file,
                of_host: configured.is_none_or(|n| n.trim().is_empty()),
                given: Mutex::new(given),
                now: watch::channel(now).0,
            }),
        }
    }

    /// The name now.
    #[must_use]
    pub fn get(&self) -> String {
        self.inner.now.borrow().clone()
    }

    /// Follows the name.
    #[must_use]
    pub fn changes(&self) -> watch::Receiver<String> {
        self.inner.now.subscribe()
    }

    /// Keeps `name`, on disk first (blocking). Expects a tidy one.
    fn set(&self, name: &str) -> std::io::Result<()> {
        let mut given = self.lock();
        let body = ServerNameBody {
            name: name.to_owned(),
        };
        let json = serde_json::to_vec(&body).map_err(std::io::Error::other)?;
        crate::tls::write_atomic(&self.inner.file, &json, true)?;
        given.chosen = !name.is_empty();
        self.show(if given.chosen { name } else { &given.installed });
        Ok(())
    }

    /// The computer may get another name while the server works (BUG-788):
    /// reads it again (blocking). A name from an app or the configuration
    /// stays.
    pub fn follow_host(&self) {
        if self.inner.of_host {
            self.host_is(crate::announce::display_name(None));
        }
    }

    fn host_is(&self, name: String) {
        let mut given = self.lock();
        given.installed = name;
        if !given.chosen {
            self.show(&given.installed);
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Given> {
        self.inner
            .given
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    fn show(&self, next: &str) {
        self.inner.now.send_if_modified(|now| {
            let changed = now != next;
            next.clone_into(now);
            changed
        });
    }
}

/// The name of the server, for anybody who signed in: every device of the
/// family calls it the same (BUG-761).
#[utoipa::path(
    get,
    path = "/api/v1/system/name",
    tag = "system",
    operation_id = "serverName",
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The name now", body = ServerNameBody),
        (status = 401, description = "Sign-in required", body = ApiError),
    )
)]
pub(crate) async fn get(
    State(name): State<ServerName>,
    who: Option<Extension<Principal>>,
) -> Result<Json<ServerNameBody>, AuthError> {
    let Some(_) = who else {
        return Err(AuthError::Unauthorized("sign-in required"));
    };
    Ok(Json(ServerNameBody { name: name.get() }))
}

/// Changes the name of the server.
///
/// Apps, the web page and the other servers of the family see it at once.
/// Answers with the name now. For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/system/name",
    tag = "system",
    operation_id = "setServerName",
    request_body = ServerNameBody,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Kept", body = ServerNameBody),
        (status = 400, description = "Not a name", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn set(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(name): State<ServerName>,
    who: Option<Extension<Principal>>,
    body: Bytes,
) -> Result<Json<ServerNameBody>, AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())?;
    let body: ServerNameBody = serde_json::from_slice(&body)
        .map_err(|_| AuthError::Invalid("request body: name (text)".into()))?;
    let next = tidy(&body.name).map_err(|e| AuthError::Invalid(e.into()))?;
    let n = name.clone();
    tokio::task::spawn_blocking(move || n.set(&next))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?
        .map_err(|e| AuthError::Internal(format!("name not saved: {e}")))?;
    tracing::info!("the server was renamed");
    Ok(Json(ServerNameBody { name: name.get() }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_chosen_name_is_kept_and_an_empty_one_goes_back() {
        let dir = tempfile::tempdir().unwrap();
        let name = ServerName::open(Some("Den"), dir.path());
        assert_eq!(name.get(), "Den");
        let mut seen = name.changes();
        name.set("Living room").unwrap();
        assert!(seen.has_changed().unwrap());
        assert_eq!(*seen.borrow_and_update(), "Living room");
        // The same again is not a change.
        name.set("Living room").unwrap();
        assert!(!seen.has_changed().unwrap());
        // After a restart, over the configuration.
        let again = ServerName::open(Some("Den"), dir.path());
        assert_eq!(again.get(), "Living room");
        again.set("").unwrap();
        assert_eq!(again.get(), "Den");
        assert_eq!(ServerName::open(Some("Den"), dir.path()).get(), "Den");
    }

    #[test]
    fn the_name_of_the_computer_is_followed_until_one_is_chosen() {
        let dir = tempfile::tempdir().unwrap();
        let name = ServerName::open(None, dir.path());
        name.host_is("attic".into());
        assert_eq!(name.get(), "attic");
        name.set("Living room").unwrap();
        name.host_is("cellar".into());
        assert_eq!(name.get(), "Living room");
        name.set("").unwrap();
        assert_eq!(name.get(), "cellar");
        // One from the configuration is not that of the computer.
        let given = ServerName::open(Some("Den"), dir.path());
        given.follow_host();
        assert_eq!(given.get(), "Den");
    }

    #[test]
    fn a_broken_file_and_odd_names() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("name.json"), b"{oops").unwrap();
        assert_eq!(ServerName::open(Some("Den"), dir.path()).get(), "Den");
        assert_eq!(tidy("  Дім  ").unwrap(), "Дім");
        assert!(tidy(&"я".repeat(40)).is_ok());
        assert!(tidy(&"я".repeat(41)).is_err());
        assert!(tidy("a\nb").is_err());
    }
}
