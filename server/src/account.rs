// SPDX-License-Identifier: MPL-2.0
//! The server in the Kinolune account of its owner (SUB-044): an
//! administrator signs in with Apple or Google, and the server joins the
//! family of the devices of that account, as a phone does (SUB-051).
//!
//! - **Sign-in.** The backend makes a page; whoever asked for it opens the
//!   address on any device and types the short code shown next to it. The
//!   server asks the backend until the person is done. What it asks with and
//!   the session stay here: the API never gives them out, and the session
//!   lies in the encrypted secrets.
//! - **Family.** [`CloudRounds::account`] brings the server in. A server with
//!   devices of its own moves only when the administrator says so
//!   ([`Answer`]).
//! - **Afterwards** the server reads the letters of the family every
//!   [`EVERY`]: a device that signed in elsewhere is let in here, one that
//!   was removed is not. The devices sync with the server directly; the
//!   library does not go to the cloud from here.
//!
//! Needs Kinolune+, like everything that goes through our backend
//! (ADR-0136). Without the address of the backend there is no sign-in.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, Query, State};
use axum::http::{HeaderValue, header};
use axum::response::{IntoResponse, Json, Response};
use pa_catalog::Catalog;
use pa_catalog::cloud_rounds::{AccountStep, AccountWish, CloudAccess, CloudRounds};
use pa_secrets::{SecretKey, SecretStore, SecretString};
use pa_sources::device_key::{self, ProofRequest};
use pa_sources::pa_cloud::account::{AccountClient, AccountError, Provider, Session, SignIn};
use pa_vfs::{ErrorKind, VfsError};
use serde::{Deserialize, Serialize};
use tokio::sync::Notify;
use tokio::sync::broadcast::{self, error::RecvError};
use utoipa::{IntoParams, ToSchema};

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::config::AccountConfig;
use crate::http::PeerAddr;
use crate::pairing::{AccountDevice, FamilyEvent, Pairing};

/// How often the letters of the family are read.
const EVERY: Duration = Duration::from_secs(15 * 60);
/// How long the list of sign-ins is believed.
const PROVIDERS_FOR: Duration = Duration::from_secs(10 * 60);
/// How long the service is left alone when it did not answer.
const PROVIDERS_AGAIN: Duration = Duration::from_secs(30);
/// Where the session lies among the secrets.
const SESSION_SECRET: &str = "account.session";
/// Sessions nobody uses any more that the backend has not ended yet.
const ENDING_SECRET: &str = "account.ending";
/// More than that is not remembered.
const MAX_ENDING: usize = 16;

/// The session as it is kept.
#[derive(Serialize, Deserialize)]
struct Kept {
    account_id: String,
    token: String,
    provider: String,
}

/// A session that still has to be ended at the backend.
#[derive(Serialize, Deserialize)]
struct Ending {
    account_id: String,
    token: String,
}

/// How the server and the account stand.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum AccountState {
    /// Nobody signed in.
    SignedOut,
    /// The sign-in page waits for the person.
    SigningIn,
    /// Signed in; joining the family of the account.
    Joining,
    /// In the family: devices of the account find the server by themselves.
    Ready,
    /// The account has no Kinolune+.
    PlusRequired,
    /// The server has devices of its own: it moves to the account's family
    /// when told so (`moves`).
    Separate,
    /// The keys of the family go to our backend when told so (`agreed`).
    Ask,
    /// The account's other devices left no keys yet: one of them has to be
    /// opened once, or the server is told that there are none (`alone`).
    WaitingForDevice,
    /// Another device keeps the family's keys out of the account.
    Off,
    /// Another device removed this server; signing in again brings it back.
    Removed,
    /// The account service cannot be reached; tried again by itself.
    Unreachable,
    /// The backend does not know how.
    Unsupported,
}

/// The sign-in page that waits for the person.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct AccountPage {
    /// Open it on any device.
    pub url: String,
    /// The code the page asks for.
    pub user_code: String,
    /// Seconds the page can still be used.
    pub expires_in_secs: u64,
}

/// `GET /api/v1/system/account`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct AccountStatus {
    /// Whether this build knows the account service at all.
    pub available: bool,
    pub state: AccountState,
    /// The ways to sign in: `apple`, `google`. Empty: none, or the service
    /// cannot be reached.
    pub providers: Vec<String>,
    /// How it is signed in.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider: Option<String>,
    /// Whether a new device gets in by signing in to the account, without a
    /// code. Also when the server itself is signed out: a device of the
    /// family that is signed in opens it.
    pub lets_in: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub page: Option<AccountPage>,
    /// Why the last sign-in failed: `denied`, `expired`, `unreachable`,
    /// `busy` or `failed`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// `POST /api/v1/system/account/sign-in`.
#[derive(Debug, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AccountSignIn {
    /// `apple` or `google`.
    pub provider: String,
}

/// What the administrator answers to [`AccountState::Separate`],
/// [`AccountState::Ask`] and [`AccountState::WaitingForDevice`].
#[derive(Debug, Clone, Copy, Default, Deserialize, ToSchema)]
#[serde(default, deny_unknown_fields)]
pub struct Answer {
    /// Leave the devices of this server for the account's family.
    pub moves: bool,
    /// Keep the family's keys at the account service.
    pub agreed: bool,
    /// The account has no other devices any more.
    pub alone: bool,
}

/// `DELETE /api/v1/system/account`.
#[derive(Debug, Clone, Copy, Default, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub struct SignOut {
    /// The account lets no new devices in any more
    /// ([`AccountStatus::lets_in`]). Those that are in stay; a device that is
    /// still signed in to the account opens it again.
    #[serde(default)]
    pub close: bool,
}

struct Waiting {
    page: SignIn,
    until: Instant,
}

#[derive(Default)]
struct Now {
    waiting: Option<Waiting>,
    /// Counts sign-ins: the questions of an old one stop.
    round: u64,
    error: Option<&'static str>,
    step: Option<AccountState>,
    /// Until when they are believed, and the ways to sign in.
    providers: Option<(Instant, Vec<Provider>)>,
}

struct Inner {
    base: String,
    client: Option<AccountClient>,
    catalog: Arc<Catalog>,
    device: AccountDevice,
    pairing: Pairing,
    store: Arc<dyn SecretStore>,
    rounds: CloudRounds,
    now: Mutex<Now>,
    /// One step at a time; also keeps a sign-out from crossing one.
    turn: Mutex<()>,
    /// The list of [`ENDING_SECRET`].
    ending: Mutex<()>,
    wake: Notify,
}

/// Until a device is removed from the family.
async fn removed(events: &mut broadcast::Receiver<FamilyEvent>) {
    loop {
        match events.recv().await {
            Ok(FamilyEvent::Revoked(_)) | Err(RecvError::Lagged(_)) => return,
            Ok(FamilyEvent::Changed) => {}
            Err(RecvError::Closed) => std::future::pending().await,
        }
    }
}

/// The account of the server; cheap to clone.
#[derive(Clone)]
pub struct Account {
    inner: Arc<Inner>,
}

impl std::fmt::Debug for Account {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Account").finish_non_exhaustive()
    }
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

fn secret() -> SecretKey {
    SecretKey::new(SESSION_SECRET).expect("valid secret key")
}

fn ending_secret() -> SecretKey {
    SecretKey::new(ENDING_SECRET).expect("valid secret key")
}

fn name_of(e: &AccountError) -> &'static str {
    match e {
        AccountError::Denied => "denied",
        AccountError::Expired => "expired",
        AccountError::Unreachable(_) => "unreachable",
        AccountError::Busy(_) => "busy",
        _ => "failed",
    }
}

fn state_of(step: AccountStep) -> AccountState {
    match step {
        AccountStep::Ready | AccountStep::Joined | AccountStep::Created => AccountState::Ready,
        AccountStep::Waiting => AccountState::WaitingForDevice,
        AccountStep::Ask => AccountState::Ask,
        AccountStep::Off => AccountState::Off,
        AccountStep::Separate => AccountState::Separate,
        AccountStep::Removed => AccountState::Removed,
        AccountStep::Unsupported => AccountState::Unsupported,
    }
}

impl Account {
    pub(crate) fn new(config: &AccountConfig, catalog: Arc<Catalog>, pairing: &Pairing) -> Self {
        let client = (!config.url.is_empty())
            .then(|| AccountClient::new(&config.url))
            .and_then(|c| {
                c.inspect_err(|e| tracing::error!(error = %e, "[account] url is not used"))
                    .ok()
            });
        Self {
            inner: Arc::new(Inner {
                base: config.url.trim_end_matches('/').to_owned(),
                client,
                catalog,
                device: AccountDevice::new(pairing.clone()),
                store: pairing.secrets(),
                pairing: pairing.clone(),
                rounds: CloudRounds::default(),
                now: Mutex::default(),
                turn: Mutex::new(()),
                ending: Mutex::new(()),
                wake: Notify::new(),
            }),
        }
    }

    /// Keeps up with the family until the handle is dropped or aborted.
    /// Nothing is asked while nobody is signed in.
    pub fn start(&self) -> Option<tokio::task::JoinHandle<()>> {
        self.inner.client.as_ref()?;
        let account = self.clone();
        let mut events = account.inner.pairing.events();
        Some(tokio::spawn(async move {
            loop {
                let a = account.clone();
                let _ = tokio::task::spawn_blocking(move || {
                    a.end_sessions();
                    a.keep_up(AccountWish::default());
                })
                .await;
                tokio::select! {
                    () = tokio::time::sleep(EVERY) => {}
                    () = account.inner.wake.notified() => {}
                    // It may have kept the keys of the account: new ones.
                    () = removed(&mut events) => {}
                }
            }
        }))
    }

    /// Ends `session` at the backend, later when it cannot be reached: a
    /// session that nobody keeps must not live on.
    fn end(&self, session: &Session) {
        let Some(client) = &self.inner.client else {
            return;
        };
        let Err(e) = client.sign_out(session) else {
            return;
        };
        tracing::info!(error = %e, "account: the session ends later");
        let _one = lock(&self.inner.ending);
        let mut all = self.ending();
        all.push(Ending {
            account_id: session.account_id.clone(),
            token: session.token.clone(),
        });
        let old = all.len().saturating_sub(MAX_ENDING);
        self.keep_ending(&all[old..]);
    }

    fn ending(&self) -> Vec<Ending> {
        let kept = self.inner.store.get(&ending_secret());
        kept.ok()
            .flatten()
            .and_then(|all| serde_json::from_str(all.expose()).ok())
            .unwrap_or_default()
    }

    fn keep_ending(&self, all: &[Ending]) {
        let key = ending_secret();
        let done = match serde_json::to_string(all) {
            Ok(text) if !all.is_empty() => self.inner.store.set(&key, &SecretString::new(text)),
            _ => self.inner.store.delete(&key).map(drop),
        };
        if let Err(e) = done {
            tracing::warn!(error = %e, "account: what has to end is not kept");
        }
    }

    /// The sessions [`end`](Self::end) could not end. Blocking.
    fn end_sessions(&self) {
        let Some(client) = &self.inner.client else {
            return;
        };
        let _one = lock(&self.inner.ending);
        let mut all = self.ending();
        if all.is_empty() {
            return;
        }
        all.retain(|e| {
            let session = Session {
                account_id: e.account_id.clone(),
                token: e.token.clone(),
            };
            client.sign_out(&session).is_err()
        });
        self.keep_ending(&all);
    }

    fn kept(&self) -> Option<Kept> {
        let kept = self.inner.store.get(&secret()).ok()??;
        serde_json::from_str(kept.expose()).ok()
    }

    /// Takes the server into the family, or reads its letters. Blocking.
    fn keep_up(&self, wish: AccountWish) {
        let _turn = lock(&self.inner.turn);
        let Some(kept) = self.kept() else { return };
        let state = self.step(&kept, wish);
        if state == AccountState::SignedOut {
            tracing::info!("account: the session has ended");
            let _ = self.inner.store.delete(&secret());
        }
        lock(&self.inner.now).step = Some(state);
    }

    fn step(&self, kept: &Kept, wish: AccountWish) -> AccountState {
        let access = match self.access(kept) {
            Ok(access) => access,
            Err(AccountError::SignedOut) => return AccountState::SignedOut,
            Err(AccountError::Refused(code)) if code == "plus_required" => {
                return AccountState::PlusRequired;
            }
            // The account's list of devices, not the family.
            Err(AccountError::Refused(code)) if code == "device_revoked" => {
                return AccountState::SignedOut;
            }
            Err(e) => {
                tracing::info!(error = %e, "account: no access");
                return AccountState::Unreachable;
            }
        };
        let inner = &self.inner;
        let step = inner
            .rounds
            .account(&inner.catalog, &inner.device, access.clone(), wish);
        // Why it failed is in the log already.
        let Ok(step) = step else {
            return AccountState::Unreachable;
        };
        let state = state_of(step);
        if state == AccountState::Ready
            && let Err(e) = inner.rounds.letters(&inner.catalog, &inner.device, access)
        {
            tracing::info!(error = %e, "account: the family's letters wait");
        }
        state
    }

    fn prove(
        &self,
        account_id: &str,
        method: &str,
        path: &str,
        body: &[u8],
        token: &str,
    ) -> pa_vfs::Result<String> {
        let request = ProofRequest {
            method,
            path,
            body,
            token: Some(token),
        };
        device_key::prove(
            self.inner.store.as_ref(),
            account_id,
            &request,
            device_key::now_ms(),
        )
        .map_err(|e| VfsError::new(ErrorKind::Other, e.to_string()))
    }

    fn access(&self, kept: &Kept) -> Result<CloudAccess, AccountError> {
        let Some(client) = &self.inner.client else {
            return Err(AccountError::Unexpected("no account service".into()));
        };
        let session = Session {
            account_id: kept.account_id.clone(),
            token: kept.token.clone(),
        };
        let token = client.service_token(&session, "sync", &|m, p, b, t| {
            self.prove(&kept.account_id, m, p, b, t)
        })?;
        Ok(CloudAccess {
            base_url: self.inner.base.clone(),
            account_id: kept.account_id.clone(),
            service_token: token.token,
            store: Arc::clone(&self.inner.store),
            heard: None,
            changed: None,
        })
    }

    /// The person is done: registers the server's key and keeps the session.
    fn signed_in(&self, provider: Provider, session: &Session) -> Result<(), AccountError> {
        let Some(client) = &self.inner.client else {
            return Ok(());
        };
        let store = self.inner.store.as_ref();
        let own = |e: device_key::DeviceKeyError| AccountError::Unexpected(e.to_string());
        let id = &session.account_id;
        let prove = |m: &str, p: &str, b: &[u8], t: &str| self.prove(id, m, p, b, t);
        let key = device_key::ensure(store, id).map_err(own)?;
        match client.register(session, &key.public_key, &prove) {
            Err(AccountError::Refused(code))
                if code == "device_key_taken" || code == "device_revoked" =>
            {
                let key = device_key::rotate(store, id).map_err(own)?;
                client.register(session, &key.public_key, &prove)?;
            }
            other => other?,
        }
        let kept = Kept {
            account_id: id.clone(),
            token: session.token.clone(),
            provider: provider.as_str().to_owned(),
        };
        let text =
            serde_json::to_string(&kept).map_err(|e| AccountError::Unexpected(e.to_string()))?;
        store
            .set(&secret(), &SecretString::new(text))
            .map_err(|e| AccountError::Unexpected(e.to_string()))?;
        self.inner.device.forgive();
        tracing::info!(provider = provider.as_str(), "account: signed in");
        Ok(())
    }

    /// Asks for a page and then, until the person is done, how it goes.
    async fn sign_in(&self, provider: Provider) {
        // Taken first: a cancel that comes before the page counts, too.
        let round = {
            let mut now = lock(&self.inner.now);
            now.round += 1;
            now.waiting = None;
            now.error = None;
            now.round
        };
        let page = self.page(provider).await;
        let mut now = lock(&self.inner.now);
        if now.round != round {
            return;
        }
        match page {
            Ok(page) => {
                now.waiting = Some(Waiting {
                    until: Instant::now() + page.expires_in,
                    page: page.clone(),
                });
                tokio::spawn(self.clone().wait(round, page));
            }
            Err(e) => {
                tracing::info!(error = %e, "account: no sign-in page");
                now.error = Some(name_of(&e));
            }
        }
    }

    async fn page(&self, provider: Provider) -> Result<SignIn, AccountError> {
        let account = self.clone();
        tokio::task::spawn_blocking(move || match &account.inner.client {
            Some(client) => client.start(provider),
            None => Err(AccountError::Unexpected("no account service".into())),
        })
        .await
        .map_err(|e| AccountError::Unexpected(e.to_string()))?
    }

    async fn wait(self, round: u64, page: SignIn) {
        let until = Instant::now() + page.expires_in;
        let end = |error: Option<&'static str>| {
            let mut now = lock(&self.inner.now);
            if now.round == round {
                now.waiting = None;
                now.error = error;
            }
        };
        loop {
            tokio::time::sleep(page.interval).await;
            if lock(&self.inner.now).round != round {
                return;
            }
            if Instant::now() >= until {
                return end(Some("expired"));
            }
            let (account, asked) = (self.clone(), page.clone());
            let answer = tokio::task::spawn_blocking(move || {
                let client = account.inner.client.as_ref()?;
                Some(client.poll(&asked))
            });
            let session = match answer.await {
                Ok(Some(Ok(None))) => continue,
                Ok(Some(Ok(Some(session)))) => session,
                // The page is still there when the network comes back.
                Ok(Some(Err(AccountError::Unreachable(_)))) => continue,
                Ok(Some(Err(AccountError::Busy(secs)))) => {
                    tokio::time::sleep(Duration::from_secs(secs.unwrap_or(10).min(60))).await;
                    continue;
                }
                Ok(Some(Err(e))) => return end(Some(name_of(&e))),
                Ok(None) | Err(_) => return end(Some("failed")),
            };
            let account = self.clone();
            let provider = page.provider;
            let done = tokio::task::spawn_blocking(move || {
                let _turn = lock(&account.inner.turn);
                // Cancelled while the person was signing in, or another
                // sign-in was faster.
                let over = lock(&account.inner.now).round != round;
                if over || account.kept().is_some() {
                    account.end(&session);
                    let mut now = lock(&account.inner.now);
                    if now.round == round {
                        now.waiting = None;
                    }
                    return Ok(());
                }
                if let Err(e) = account.signed_in(provider, &session) {
                    account.end(&session);
                    return Err(e);
                }
                lock(&account.inner.now).step = Some(AccountState::Joining);
                Ok(())
            });
            match done.await {
                Ok(Ok(())) => {
                    end(None);
                    self.inner.wake.notify_one();
                }
                Ok(Err(e)) => {
                    let e: AccountError = e;
                    tracing::warn!(error = %e, "account: not signed in");
                    end(Some(name_of(&e)));
                }
                Err(_) => end(Some("failed")),
            }
            return;
        }
    }

    fn cancel(&self) {
        let mut now = lock(&self.inner.now);
        now.round += 1;
        now.waiting = None;
        now.error = None;
    }

    /// Ends the session here and at the backend. The server stays in the
    /// family: its devices go on as before. With `close` the account lets
    /// nobody new in. Blocking.
    fn sign_out(&self, close: bool) -> Result<(), AuthError> {
        self.cancel();
        let _turn = lock(&self.inner.turn);
        let kept = self.kept();
        if close {
            let closed = self.inner.pairing.close_account();
            closed.map_err(|e| AuthError::Internal(e.to_string()))?;
        }
        if let Some(kept) = kept {
            self.inner
                .store
                .delete(&secret())
                .map_err(|e| AuthError::Internal(e.to_string()))?;
            // Gone here whatever the network says.
            self.end(&Session {
                account_id: kept.account_id,
                token: kept.token,
            });
            tracing::info!("account: signed out");
        }
        lock(&self.inner.now).step = None;
        Ok(())
    }

    /// Blocking: may ask the backend for the ways to sign in.
    fn status(&self) -> AccountStatus {
        let providers = self.providers();
        let kept = self.kept();
        let now = lock(&self.inner.now);
        let page = now.waiting.as_ref().map(|w| AccountPage {
            url: w.page.url.clone(),
            user_code: w.page.user_code.clone(),
            expires_in_secs: w.until.saturating_duration_since(Instant::now()).as_secs(),
        });
        let state = match (&page, &kept) {
            (Some(_), _) => AccountState::SigningIn,
            (None, Some(_)) => now.step.unwrap_or(AccountState::Joining),
            (None, None) => AccountState::SignedOut,
        };
        AccountStatus {
            available: self.inner.client.is_some(),
            state,
            providers: providers.iter().map(|p| p.as_str().to_owned()).collect(),
            provider: kept.map(|k| k.provider),
            lets_in: self.inner.pairing.account_lets_in(),
            page,
            error: now.error.map(str::to_owned),
        }
    }

    fn providers(&self) -> Vec<Provider> {
        let Some(client) = &self.inner.client else {
            return Vec::new();
        };
        let before = lock(&self.inner.now).providers.clone();
        if let Some((until, known)) = &before
            && Instant::now() < *until
        {
            return known.clone();
        }
        match client.providers() {
            Ok(all) => {
                let until = Instant::now() + PROVIDERS_FOR;
                lock(&self.inner.now).providers = Some((until, all.clone()));
                all
            }
            Err(e) => {
                tracing::debug!(error = %e, "account: sign-ins not known");
                let known = before.map(|(_, known)| known).unwrap_or_default();
                let until = Instant::now() + PROVIDERS_AGAIN;
                lock(&self.inner.now).providers = Some((until, known.clone()));
                known
            }
        }
    }

    async fn answer(&self) -> Result<Response, AuthError> {
        let account = self.clone();
        let status = tokio::task::spawn_blocking(move || account.status())
            .await
            .map_err(|e| AuthError::Internal(e.to_string()))?;
        // The code of a sign-in is for the one who asked.
        let mut response = Json(status).into_response();
        response
            .headers_mut()
            .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
        Ok(response)
    }
}

type Who = Option<Extension<Principal>>;

fn admin(auth: &Auth, who: &Who, peer: std::net::SocketAddr) -> Result<(), AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())
}

fn parsed<T: serde::de::DeserializeOwned>(body: &Bytes) -> Result<T, AuthError> {
    serde_json::from_slice(body).map_err(|e| AuthError::Invalid(format!("request body: {e}")))
}

/// The server in the Kinolune account of its owner.
///
/// For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/system/account",
    tag = "system",
    operation_id = "account",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "How the server and the account stand", body = AccountStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn status(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(account): State<Account>,
    who: Who,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    account.answer().await
}

/// Starts a sign-in to the account.
///
/// The answer has the page to open and the code it asks for; a sign-in that
/// waited is over. For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/system/account/sign-in",
    tag = "system",
    operation_id = "accountSignIn",
    request_body = AccountSignIn,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The page to open", body = AccountStatus),
        (status = 400, description = "Unknown provider, or no account service", body = ApiError),
        (status = 409, description = "Signed in already", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn sign_in(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(account): State<Account>,
    who: Who,
    body: Bytes,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    let request: AccountSignIn = parsed(&body)?;
    let provider = Provider::parse(&request.provider)
        .ok_or_else(|| AuthError::Invalid("unknown provider".into()))?;
    if account.inner.client.is_none() {
        return Err(AuthError::Invalid("no account service".into()));
    }
    // Another account would leave the session of this one behind.
    let a = account.clone();
    let signed_in = tokio::task::spawn_blocking(move || a.kept().is_some())
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?;
    if signed_in {
        return Err(AuthError::Conflict("signed in already: sign out first"));
    }
    account.sign_in(provider).await;
    account.answer().await
}

/// Cancels the sign-in that waits.
///
/// For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/system/account/sign-in",
    tag = "system",
    operation_id = "accountSignInCancel",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "No sign-in waits", body = AccountStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn sign_in_cancel(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(account): State<Account>,
    who: Who,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    account.cancel();
    account.answer().await
}

/// Answers what joining the family of the account waits for.
///
/// For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/system/account",
    tag = "system",
    operation_id = "accountAnswer",
    request_body = Answer,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "How they stand now", body = AccountStatus),
        (status = 400, description = "Bad request", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn answer(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(account): State<Account>,
    who: Who,
    body: Bytes,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    let Answer {
        moves,
        agreed,
        alone,
    } = parsed(&body)?;
    let a = account.clone();
    tokio::task::spawn_blocking(move || {
        a.keep_up(AccountWish {
            agreed,
            alone,
            moves,
        });
    })
    .await
    .map_err(|e| AuthError::Internal(e.to_string()))?;
    account.answer().await
}

/// Signs the server out of the account.
///
/// The devices it knows stay. With `close` the account lets no new ones in,
/// also when the server is signed out already. For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/system/account",
    tag = "system",
    operation_id = "accountSignOut",
    params(SignOut),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Signed out", body = AccountStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn sign_out(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(account): State<Account>,
    who: Who,
    Query(SignOut { close }): Query<SignOut>,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    let a = account.clone();
    tokio::task::spawn_blocking(move || a.sign_out(close))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))??;
    account.answer().await
}
