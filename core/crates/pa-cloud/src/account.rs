// SPDX-License-Identifier: MPL-2.0
//! Signing in to a Kinolune account without a screen of its own (SUB-044):
//! a home server asks the backend for a sign-in page, its web control shows
//! the address and the short code, and the server asks until the person is
//! done (ADR-0222 §1; the app does the same in `account_backend.dart`).
//!
//! The `request_id` of a sign-in and the session are secrets: they never
//! leave the server and no `Debug` shows them.

use std::fmt;
use std::time::Duration;

use pa_vfs::{ErrorKind, VfsError};
use serde::Deserialize;

use crate::http::{Http, Request, Response};

/// Header of a request proof (`pa-plus-token` `PROOF_HEADER`).
const PROOF: &str = "kinolune-proof";
/// Largest answer: every one here is a few fields.
const MAX_ANSWER: u64 = 64 * 1024;
/// Bounds of what the backend says about the pace of the questions.
const INTERVAL: (u64, u64) = (1, 30);
const EXPIRES: (u64, u64) = (30, 3600);

/// Who knows the person.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Provider {
    Apple,
    Google,
}

impl Provider {
    /// Its name in the backend's API.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Apple => "apple",
            Self::Google => "google",
        }
    }

    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "apple" => Some(Self::Apple),
            "google" => Some(Self::Google),
            _ => None,
        }
    }
}

/// Why the backend did not do what it was asked.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum AccountError {
    /// No answer: the network, or the backend is down.
    #[error("the account service cannot be reached: {0}")]
    Unreachable(String),
    /// The session ended: sign in again.
    #[error("the sign-in to the account has ended")]
    SignedOut,
    /// The sign-in page was not used in time.
    #[error("the sign-in has expired")]
    Expired,
    /// The person or the provider said no.
    #[error("the sign-in was refused")]
    Denied,
    /// Too many questions; seconds to wait, when the backend says.
    #[error("the account service asks to wait")]
    Busy(Option<u64>),
    /// Anything the backend names: `plus_required`, `device_revoked`…
    #[error("the account service refused: {0}")]
    Refused(String),
    /// An answer this build does not understand.
    #[error("unexpected answer of the account service: {0}")]
    Unexpected(String),
}

type Result<T> = std::result::Result<T, AccountError>;

impl From<VfsError> for AccountError {
    fn from(e: VfsError) -> Self {
        match e.kind() {
            ErrorKind::TimedOut | ErrorKind::Unavailable => Self::Unreachable(e.to_string()),
            _ => Self::Unexpected(e.to_string()),
        }
    }
}

/// A sign-in that waits for the person.
#[derive(Clone)]
pub struct SignIn {
    request_id: String,
    pub provider: Provider,
    /// The page to open, on any device.
    pub url: String,
    /// The code the page asks for.
    pub user_code: String,
    /// How long to wait between two questions.
    pub interval: Duration,
    /// How long the page can be used.
    pub expires_in: Duration,
}

impl fmt::Debug for SignIn {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SignIn")
            .field("provider", &self.provider)
            .field("interval", &self.interval)
            .field("expires_in", &self.expires_in)
            .finish_non_exhaustive()
    }
}

/// A session of an account.
#[derive(Clone, PartialEq, Eq)]
pub struct Session {
    pub account_id: String,
    /// The bearer token: a secret.
    pub token: String,
}

impl fmt::Debug for Session {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Session").finish_non_exhaustive()
    }
}

/// A token for one paid service.
#[derive(Clone, PartialEq, Eq)]
pub struct ServiceToken {
    pub token: String,
    pub expires_ms: i64,
    /// Kinolune+ has ended: what is in the cloud can be read, not written.
    pub read_only: bool,
}

impl fmt::Debug for ServiceToken {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ServiceToken")
            .field("expires_ms", &self.expires_ms)
            .field("read_only", &self.read_only)
            .finish_non_exhaustive()
    }
}

/// Signs `(method, path, body, token)` with the device's key and returns the
/// value of the proof header.
pub type Prove<'a> = &'a dyn Fn(&str, &str, &[u8], &str) -> pa_vfs::Result<String>;

/// The backend of the accounts.
#[derive(Debug, Clone)]
pub struct AccountClient {
    base: String,
    http: Http,
}

#[derive(Deserialize)]
struct StartBody {
    request_id: String,
    url: String,
    user_code: Option<String>,
    interval_s: Option<u64>,
    expires_in_s: Option<u64>,
}

#[derive(Deserialize)]
struct SessionBody {
    account_id: String,
    session: String,
}

#[derive(Deserialize)]
struct TokenBody {
    token: String,
    exp_ms: i64,
    #[serde(default)]
    read_only: bool,
}

#[derive(Deserialize)]
struct Refusal {
    error: String,
}

impl AccountClient {
    /// `base`: the backend's origin. Only `https`, or this very machine: the
    /// session goes there.
    ///
    /// # Errors
    ///
    /// [`AccountError::Unexpected`] for any other address.
    pub fn new(base: &str) -> Result<Self> {
        if !safe(base) {
            return Err(AccountError::Unexpected(
                "the address of the account service is not safe".into(),
            ));
        }
        Ok(Self {
            base: base.trim_end_matches('/').to_owned(),
            http: Http::one_host(Duration::from_secs(10), Duration::from_secs(30)),
        })
    }

    fn send(&self, mut req: Request) -> Result<Response> {
        req.limit = MAX_ANSWER;
        let r = self.http.send(req)?;
        if r.ok() { Ok(r) } else { Err(refused(&r)) }
    }

    fn post(&self, path: &str, body: &serde_json::Value) -> Request {
        Request::post(format!("{}{path}", self.base)).json(body)
    }

    /// A request of a signed-in device: the body it signs is the one sent.
    fn signed(
        &self,
        path: &str,
        body: &serde_json::Value,
        token: &str,
        prove: Prove<'_>,
    ) -> Result<Response> {
        let req = self.post(path, body).bearer(token);
        let proof = prove("POST", path, &req.body, token)
            .map_err(|e| AccountError::Unexpected(e.to_string()))?;
        self.send(req.header(PROOF, proof))
    }

    /// The ways to sign in that the backend offers now.
    ///
    /// # Errors
    ///
    /// No answer, or not one this build understands.
    pub fn providers(&self) -> Result<Vec<Provider>> {
        #[derive(Deserialize)]
        struct Body {
            providers: Vec<String>,
        }
        let r = self.send(Request::get(format!("{}/v1/auth/providers", self.base)))?;
        let body: Body = r.json("sign-ins")?;
        Ok(body
            .providers
            .iter()
            .filter_map(|p| Provider::parse(p))
            .collect())
    }

    /// Asks for a sign-in page.
    ///
    /// # Errors
    ///
    /// The backend refuses or cannot be reached, or its page has no code:
    /// without one, somebody else's link would sign this server in.
    pub fn start(&self, provider: Provider) -> Result<SignIn> {
        let path = format!("/v1/auth/{}/browser", provider.as_str());
        let r = self.send(self.post(&path, &serde_json::json!({})))?;
        let b: StartBody = r.json("sign-in page")?;
        let bad = |what: &str| AccountError::Unexpected(what.to_owned());
        // Plain http only for a test backend on this machine.
        let plain = b.url.starts_with("http:") && !self.base.starts_with("http:");
        if b.request_id.is_empty() || !safe(&b.url) || plain {
            return Err(bad("bad sign-in page"));
        }
        let user_code = b
            .user_code
            .filter(|c| plain_code(c))
            .ok_or_else(|| bad("no confirmation code"))?;
        let seconds = |v: Option<u64>, default: u64, (min, max): (u64, u64)| {
            Duration::from_secs(v.unwrap_or(default).clamp(min, max))
        };
        Ok(SignIn {
            request_id: b.request_id,
            provider,
            url: b.url,
            user_code,
            interval: seconds(b.interval_s, 2, INTERVAL),
            expires_in: seconds(b.expires_in_s, 600, EXPIRES),
        })
    }

    /// Whether the person is done; `None`: not yet.
    ///
    /// # Errors
    ///
    /// [`AccountError::Denied`] and [`AccountError::Expired`] end the
    /// sign-in; after the others it can be asked again.
    pub fn poll(&self, sign_in: &SignIn) -> Result<Option<Session>> {
        let body = serde_json::json!({ "request_id": sign_in.request_id });
        let r = self.send(self.post("/v1/auth/browser/poll", &body))?;
        if r.status == 202 {
            return Ok(None);
        }
        let b: SessionBody = r.json("sign-in")?;
        if b.account_id.is_empty() || b.session.is_empty() {
            return Err(AccountError::Unexpected("no session".into()));
        }
        Ok(Some(Session {
            account_id: b.account_id,
            token: b.session,
        }))
    }

    /// Registers the device's key with the account (`POST /v1/devices`).
    ///
    /// # Errors
    ///
    /// `Refused("device_key_taken")`: the key belongs to another account,
    /// make a new one. Others as the backend answers.
    pub fn register(&self, session: &Session, public_key: &str, prove: Prove<'_>) -> Result<()> {
        let body = serde_json::json!({ "public_key": public_key, "platform": "server" });
        self.signed("/v1/devices", &body, &session.token, prove)
            .map(drop)
    }

    /// A short-lived token for the service `audience` (`sync`…).
    ///
    /// # Errors
    ///
    /// `Refused("plus_required")` without Kinolune+.
    pub fn service_token(
        &self,
        session: &Session,
        audience: &str,
        prove: Prove<'_>,
    ) -> Result<ServiceToken> {
        let body = serde_json::json!({ "aud": audience });
        let r = self.signed("/v1/service-token", &body, &session.token, prove)?;
        let b: TokenBody = r.json("service token")?;
        if b.token.is_empty() {
            return Err(AccountError::Unexpected("no service token".into()));
        }
        Ok(ServiceToken {
            token: b.token,
            expires_ms: b.exp_ms,
            read_only: b.read_only,
        })
    }

    /// Ends the session. One that has ended already is no error.
    ///
    /// # Errors
    ///
    /// The backend cannot be reached: the session goes on there.
    pub fn sign_out(&self, session: &Session) -> Result<()> {
        let req = Request::post(format!("{}/v1/auth/logout", self.base)).bearer(&session.token);
        match self.send(req) {
            Ok(_) | Err(AccountError::SignedOut) => Ok(()),
            Err(e) => Err(e),
        }
    }
}

/// `https`, or plain `http` to this machine (a test backend).
fn safe(url: &str) -> bool {
    let Ok(url) = url::Url::parse(url) else {
        return false;
    };
    if !url.username().is_empty() || url.password().is_some() {
        return false;
    }
    match (url.scheme(), url.host_str()) {
        ("https", Some(_)) => true,
        ("http", Some(host)) => matches!(host, "localhost" | "127.0.0.1" | "[::1]"),
        _ => false,
    }
}

/// Only short plain codes are shown: nothing else of the answer reaches the
/// page.
fn plain_code(code: &str) -> bool {
    let parts: Vec<&str> = code.split('-').collect();
    parts.len() <= 2
        && parts.iter().all(|p| {
            (2..=8).contains(&p.len())
                && p.bytes()
                    .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
        })
}

fn refused(r: &Response) -> AccountError {
    let named = serde_json::from_slice::<Refusal>(&r.body)
        .ok()
        .map(|b| b.error)
        // A name, not a text: it may reach a log.
        .filter(|e| {
            (1..=40).contains(&e.len()) && e.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
        });
    match (r.status, named.as_deref()) {
        (_, Some("rate_limited" | "device_rotation_limit")) | (429, _) => {
            AccountError::Busy(r.retry_after)
        }
        // A refused proof is not a lost session (a clock that is wrong).
        (_, Some(code)) if code.starts_with("proof_") => AccountError::Refused(code.into()),
        (401, _) => AccountError::SignedOut,
        (410, _) => AccountError::Expired,
        (_, Some(code)) if code.contains('_') => AccountError::Refused(code.into()),
        (403, _) => AccountError::Denied,
        (500..=599, _) => AccountError::Unreachable(format!("HTTP {}", r.status)),
        (status, _) => AccountError::Unexpected(format!("HTTP {status}")),
    }
}
