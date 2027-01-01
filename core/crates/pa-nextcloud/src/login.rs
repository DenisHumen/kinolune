// SPDX-License-Identifier: MPL-2.0
//! Login Flow v2: sign-in in the browser, an app password for the app.
//!
//! 1. [`LoginFlow::start`] asks the server for a login page and a poll
//!    token. The app opens [`LoginFlow::login_url`] in the browser.
//! 2. The user signs in there and grants access; meanwhile the app calls
//!    [`LoginFlow::poll`] every second or two.
//! 3. `poll` returns the [`LoginGrant`]: the login name and a new app
//!    password, which [`Account::connect`](crate::Account::connect) turns
//!    into the user id and the WebDAV address. The token expires on the
//!    server after 20 minutes.

use std::fmt;
use std::time::Duration;

use pa_vfs::{ErrorKind, Result, VfsError};
use pa_vfs_webdav::{TlsTrust, WebDavFs};
use serde::Deserialize;

use crate::address::{ServerInfo, client};

/// What the user granted in the browser. `Debug` hides the app password.
#[derive(Clone, PartialEq, Eq)]
pub struct LoginGrant {
    /// The server as it calls itself (`https://cloud.example`).
    pub server: String,
    /// What the user signed in with (a user name or an e-mail address; the
    /// user id may differ, see [`Account`](crate::Account)).
    pub login_name: String,
    /// The new app password (a revocable token, not the user's password).
    pub app_password: String,
}

impl fmt::Debug for LoginGrant {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LoginGrant")
            .field("server", &self.server)
            .field("login_name", &self.login_name)
            .field("app_password", &"<redacted>")
            .finish()
    }
}

#[derive(Deserialize)]
struct Start {
    poll: Poll,
    login: String,
}

#[derive(Deserialize)]
struct Poll {
    token: String,
    endpoint: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Grant {
    server: String,
    login_name: String,
    app_password: String,
}

/// A Login Flow v2 sign-in in progress. `Debug` hides the poll token.
pub struct LoginFlow {
    http: WebDavFs,
    login_url: String,
    endpoint: String,
    token: String,
}

impl fmt::Debug for LoginFlow {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LoginFlow")
            .field("login_url", &self.login_url)
            .finish_non_exhaustive()
    }
}

/// `http(s)://…` only: the app opens it in the browser.
fn web_url(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    (lower.starts_with("https://") || lower.starts_with("http://"))
        && !url.contains(char::is_whitespace)
}

impl LoginFlow {
    /// Starts a sign-in at `server`. `app_name` names the app password in
    /// the user's security settings (`Kinolune (Pixel 9)`).
    pub fn start(server: &ServerInfo, tls: TlsTrust, app_name: &str) -> Result<Self> {
        let http = client(&server.base_url, tls, Duration::from_secs(20))?;
        let ua = app_name.replace(['\r', '\n'], " ");
        let resp = http.request(
            "POST",
            "index.php/login/v2",
            &[("User-Agent", ua.as_str())],
            Some(b""),
            crate::MAX_JSON,
        )?;
        if !resp.is_success() {
            return Err(VfsError::new(
                if resp.status == 404 {
                    ErrorKind::Unsupported
                } else {
                    ErrorKind::Other
                },
                format!(
                    "{}: browser sign-in is not available (HTTP {})",
                    server.base_url, resp.status
                ),
            ));
        }
        let start: Start = serde_json::from_slice(&resp.body).map_err(|e| {
            VfsError::new(ErrorKind::Other, format!("bad Login Flow v2 reply: {e}"))
        })?;
        if !web_url(&start.login) || !web_url(&start.poll.endpoint) {
            return Err(VfsError::new(
                ErrorKind::Other,
                "bad Login Flow v2 reply: not an http(s) link",
            ));
        }
        Ok(Self {
            http,
            login_url: start.login,
            endpoint: start.poll.endpoint,
            token: start.poll.token,
        })
    }

    /// The page to open in the browser.
    #[must_use]
    pub fn login_url(&self) -> &str {
        &self.login_url
    }

    /// `Ok(None)` while the user has not granted access yet (or the token
    /// expired: the app gives up after 20 minutes); the grant once they
    /// have. A grant is returned once: the server forgets it.
    pub fn poll(&self) -> Result<Option<LoginGrant>> {
        let body = format!("token={}", crate::encode_segment(&self.token));
        let resp = self.http.request(
            "POST",
            &self.endpoint,
            &[("Content-Type", "application/x-www-form-urlencoded")],
            Some(body.as_bytes()),
            crate::MAX_JSON,
        )?;
        match resp.status {
            404 => Ok(None),
            200 => {
                let g: Grant = serde_json::from_slice(&resp.body).map_err(|e| {
                    VfsError::new(ErrorKind::Other, format!("bad Login Flow v2 grant: {e}"))
                })?;
                Ok(Some(LoginGrant {
                    server: g.server.trim_end_matches('/').to_owned(),
                    login_name: g.login_name,
                    app_password: g.app_password,
                }))
            }
            s => Err(VfsError::new(
                status_kind(s),
                format!("Login Flow v2 poll: HTTP {s}"),
            )),
        }
    }
}

/// The kind of an unexpected status during the sign-in: a busy server (429,
/// 5xx, maintenance) may be asked again (BUG-732).
pub(crate) fn status_kind(status: u16) -> ErrorKind {
    match status {
        429 | 500..=599 => ErrorKind::Unavailable,
        _ => ErrorKind::Other,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_busy_server_is_asked_again() {
        for status in [429, 500, 502, 503, 504] {
            assert!(status_kind(status).is_transient(), "{status}");
        }
        assert!(!status_kind(400).is_transient());
    }

    #[test]
    fn debug_hides_secrets() {
        let g = LoginGrant {
            server: "https://c".into(),
            login_name: "anna".into(),
            app_password: "s3cr3t-app-pass".into(),
        };
        assert!(!format!("{g:?}").contains("s3cr3t"));
    }

    #[test]
    fn only_web_links() {
        assert!(web_url("https://c.example/login/v2/flow/x"));
        assert!(!web_url("javascript:alert(1)"));
        assert!(!web_url("file:///etc/passwd"));
    }
}
