// SPDX-License-Identifier: MPL-2.0
//! The media server as a part of Kinolune OS (DIST-048): one address and one
//! sign-in for the computer and for the films.
//!
//! - **The door** (`[auth] system_door`): a unix socket where the web
//!   administration of the system brings the requests of the person who is
//!   signed in there. It opens only for the account of that service (the
//!   kernel says who knocks), and [`USER_HEADER`] says for whom. No password
//!   and no token crosses it, and a browser never gets one.
//! - **The passwords** (`[auth] system_passwords`): a helper of the system
//!   checks the password of an app that signs in here with the name from
//!   Kinolune OS. The server itself never sees `/etc/shadow`.
//!
//! Who the people are and which account is whose: [`crate::auth::system`].

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixStream as StdUnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;

use axum::extract::{ConnectInfo, Path as UrlPath, Request, State};
use axum::http::{HeaderName, StatusCode, header};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{post, put};
use axum::{Json, Router};
use serde::Deserialize;
use tokio::net::{UnixListener, UnixStream};

use crate::auth::system::SystemUser;
use crate::auth::{Auth, AuthError};
use crate::http::{PeerAddr, RELAYED};

/// Who is signed in to the system. Means something only at the door.
pub(crate) const USER_HEADER: HeaderName = HeaderName::from_static("x-kinolune-system-user");
/// Groups whose people administer Kinolune OS.
const ADMIN_GROUPS: [&str; 2] = ["wheel", "alpha-admin"];
/// The group of the people who use the shares, and with it the films.
const MEMBER_GROUP: &str = "alpha-users";
/// PAM waits a little after a wrong password.
const CHECK: Duration = Duration::from_secs(15);
/// The longest password the helper takes.
const MAX_PASSWORD: usize = 1024;

/// A login name of the system (the rule of `useradd`).
pub(crate) fn valid_name(name: &str) -> bool {
    let mut bytes = name.bytes();
    name.len() <= 32
        && bytes
            .next()
            .is_some_and(|b| b.is_ascii_lowercase() || b == b'_')
        && bytes.all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
}

/// What the system says about a name and a password.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Checked {
    /// Right, and administers the computer.
    Admin,
    /// Right, a person of this computer.
    Member,
    /// Wrong, unknown, locked, or nobody the films are for.
    No,
}

/// The helper of the system that checks passwords (`alpha-admin-auth`).
pub(crate) struct Passwords {
    socket: PathBuf,
}

#[derive(Deserialize)]
struct Answer {
    ok: bool,
    #[serde(default)]
    user: String,
    #[serde(default)]
    groups: Vec<String>,
    #[serde(default)]
    error: String,
}

impl Passwords {
    pub(crate) fn new(socket: PathBuf) -> Self {
        Self { socket }
    }

    /// Asks the helper. Blocking.
    pub(crate) fn check(&self, name: &str, password: &str) -> std::io::Result<Checked> {
        if !valid_name(name) || password.is_empty() || password.len() > MAX_PASSWORD {
            return Ok(Checked::No);
        }
        let mut stream = StdUnixStream::connect(&self.socket)?;
        stream.set_read_timeout(Some(CHECK))?;
        stream.set_write_timeout(Some(CHECK))?;
        let mut ask = serde_json::json!({ "user": name, "password": password }).to_string();
        ask.push('\n');
        stream.write_all(ask.as_bytes())?;
        let mut line = String::new();
        BufReader::new(stream.take(64 * 1024)).read_line(&mut line)?;
        let answer: Answer = serde_json::from_str(&line).map_err(std::io::Error::other)?;
        if !answer.ok {
            return if answer.error == "denied" {
                Ok(Checked::No)
            } else {
                Err(std::io::Error::other(answer.error))
            };
        }
        if answer.user != name {
            return Err(std::io::Error::other("an answer about somebody else"));
        }
        let has = |group: &str| answer.groups.iter().any(|g| g == group);
        Ok(if ADMIN_GROUPS.iter().any(|g| has(g)) {
            Checked::Admin
        } else if has(MEMBER_GROUP) {
            Checked::Member
        } else {
            Checked::No
        })
    }
}

/// The unix socket of the door: only one account gets through.
pub(crate) struct Door {
    listener: UnixListener,
    guest: String,
}

impl Door {
    /// Makes the socket at `path` for the account `guest` (a name or a
    /// number).
    pub(crate) fn open(path: &Path, guest: &str) -> std::io::Result<Self> {
        use std::os::unix::fs::{FileTypeExt, PermissionsExt};
        // A socket left by a killed server; anything else there is an error.
        if std::fs::symlink_metadata(path).is_ok_and(|m| m.file_type().is_socket()) {
            std::fs::remove_file(path)?;
        }
        let listener = UnixListener::bind(path)?;
        // Everybody may knock, `accept` hears only the guest: the account of
        // this service owns no group together with it.
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o666))?;
        Ok(Self {
            listener,
            guest: guest.to_owned(),
        })
    }
}

impl axum::serve::Listener for Door {
    type Io = UnixStream;
    type Addr = ();

    async fn accept(&mut self) -> (Self::Io, Self::Addr) {
        loop {
            match self.listener.accept().await {
                Ok((stream, _)) => {
                    let uid = stream.peer_cred().ok().map(|c| c.uid());
                    let guest = crate::keeper::uid_of(&self.guest);
                    if uid.is_some() && uid == guest {
                        return (stream, ());
                    }
                    tracing::warn!(?uid, "the door of the system: refused");
                }
                Err(e) => {
                    tracing::warn!(error = %e, "the door of the system: accept failed");
                    tokio::time::sleep(Duration::from_millis(200)).await;
                }
            }
        }
    }

    fn local_addr(&self) -> std::io::Result<Self::Addr> {
        Ok(())
    }
}

/// What the door leads to: the whole API (`full`) as the person named in
/// [`USER_HEADER`], news about the people themselves, and what the system
/// wants its owner to know.
pub(crate) fn router(full: Router, auth: &Auth, board: &crate::system_notices::Board) -> Router {
    let api = full.layer(middleware::from_fn_with_state(auth.clone(), vouch));
    let notices = Router::new()
        .route("/system/notices", put(crate::system_notices::bring))
        .with_state(board.clone());
    Router::new()
        .route("/system/users", put(users))
        .route("/system/users/{name}/password-changed", post(password))
        .with_state(auth.clone())
        .merge(notices)
        .fallback_service(api)
}

/// Puts the person of the system in place of an access token.
async fn vouch(State(auth): State<Auth>, mut request: Request, next: Next) -> Response {
    let name = request
        .headers()
        .get(USER_HEADER)
        .and_then(|v| v.to_str().ok())
        .map(str::to_owned);
    let Some(name) = name else {
        return AuthError::Unauthorized("nobody is signed in").into_response();
    };
    let who = match auth.door(name).await {
        Ok(who) => who,
        Err(e) => return e.into_response(),
    };
    request.headers_mut().remove(header::AUTHORIZATION);
    request.extensions_mut().insert(who);
    // Neither the machine itself nor a device of the network.
    request
        .extensions_mut()
        .insert(ConnectInfo(PeerAddr(RELAYED)));
    next.run(request).await
}

#[derive(Deserialize)]
struct People {
    users: Vec<SystemUser>,
}

async fn users(
    State(auth): State<Auth>,
    Json(people): Json<People>,
) -> Result<StatusCode, AuthError> {
    auth.system_users(people.users).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn password(
    State(auth): State<Auth>,
    UrlPath(name): UrlPath<String>,
) -> Result<StatusCode, AuthError> {
    auth.system_password_changed(name).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn login_names() {
        for good in ["anna", "_x", "a-1", "a_b"] {
            assert!(valid_name(good), "{good}");
        }
        for bad in [
            "",
            "Anna",
            "1a",
            "-a",
            "a b",
            "a/b",
            "анна",
            &"a".repeat(33),
        ] {
            assert!(!valid_name(bad), "{bad}");
        }
    }
}
