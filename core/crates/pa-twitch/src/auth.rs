// SPDX-License-Identifier: MPL-2.0
//! Sign-in with the OAuth Device Code Flow (TWI-002).
//!
//! One flow on every device (research 06 §1.3): the app is a **public
//! client** — it has a client id and never a client secret. The device asks
//! Twitch for a `user_code`, shows it together with a QR code of
//! [`DeviceAuthorization::verification_uri`] (TV) or an "Open in browser"
//! button (phone, desktop), and polls the token endpoint until the user
//! confirms on `twitch.tv/activate`.
//!
//! Token rules (research 04 §5.1.1):
//!
//! - **Per device.** Every device signs in on its own and keeps its own
//!   tokens in the OS secret store ([`SecretKey::twitch_tokens`]). Tokens are
//!   never synchronised, never put in the sync journal, URLs or logs;
//!   `Debug` of every type here is redacted and the values are registered
//!   with [`pa_secrets::redact`].
//! - **Refresh early and one at a time.** The access token is refreshed when
//!   it has less than [`AuthConfig::refresh_margin`] (10 minutes) left. The
//!   refresh token of a public client is single-use, so two parallel
//!   refreshes would invalidate each other: refreshes are serialised and a
//!   caller that waited for a running refresh reuses its result.
//! - **30 days.** A public-client refresh token dies after 30 days of
//!   inactivity. Twitch then answers `Invalid refresh token`; the stored
//!   tokens are deleted and [`AuthError::ReauthRequired`] tells the app to
//!   ask the user to sign in again.
//! - **Validate** on start and hourly ([`TwitchAuth::validate_if_due`]), as
//!   Twitch requires from apps that use OAuth.
//! - **One sign-in for follows and chat (BUG-108)**: [`DEFAULT_SCOPES`]
//!   asks for the followed channels, reading chat and sending chat messages
//!   in the first Device Code sign-in, so chat works without a second
//!   authorisation (owner 2026-12-09, ADR-NNNN). [`SCOPE_CLIPS_EDIT`] is still
//!   asked only on the first "Clip" press (TWI-040).
//!
//! - **Family devices (TWI-045, ADR-0205).** With a [`TokenSync`] hook the
//!   pair is shared with the user's own paired devices over `pa-sync`,
//!   sealed with the family key (`pa_sync::twitch_auth`): a new pair (sign
//!   in, refresh) is published, a pair of another device is taken with
//!   [`TwitchAuth::adopt`]. The single-use refresh token makes two devices
//!   race: the loser gets `invalid_grant`, takes the newest pair of the
//!   family and retries; while the family has not delivered it yet it
//!   answers [`AuthError::AwaitingSync`] for up to
//!   [`AuthConfig::peer_grace`] before asking to sign in again. The start
//!   of that wait is stored with the pair, so a restart does not start it
//!   again (BUG-108). Still never in clear text anywhere but the OS secret
//!   store and memory.
//! - **A pair the family missed (BUG-108).** A refresh whose publish did
//!   not go out (no family key yet, a process without the hook) leaves
//!   this device with a newer pair than the family's register. The family's
//!   older pair never replaces it ([`TwitchAuth::adopt`] answers
//!   [`Adoption::KeptLocal`] and hands the local pair out again), a pair
//!   another process of this device stored is picked up
//!   ([`TwitchAuth::reload_stored`]), and a process without the hook may be
//!   told not to spend the shared refresh token at all
//!   ([`TwitchAuth::hold_refresh_without_sync`]).
//! - **A device removed from the family (BUG-045).** It has opened the
//!   shared pair before, so a new family key alone does not lock it out:
//!   the first remaining device rotates the pair ([`TwitchAuth::rotate`]),
//!   which spends the refresh token the removed device knows, and
//!   publishes the new pair under the new key. It then checks that Twitch
//!   really refuses the old refresh token ([`OldRefresh`]); if Twitch
//!   still accepts it, the app offers "Sign out on all devices".
//!
//! [`AuthorizedHelix`] ties this to [`HelixClient`]: it hands the client a
//! fresh token before each call and, when Helix answers `401`
//! ([`Error::Unauthorized`]), refreshes once and retries.

use std::future::Future;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use pa_secrets::{SecretKey, SecretStore, SecretString, redact, register_known};
use serde::{Deserialize, Serialize};

use crate::client::{AccessToken, ClientId, HelixClient};
use crate::error::Error;
use crate::transport::{Clock, HttpRequest, HttpResponse, Method, SystemClock, Transport};
use crate::util::encode_query_component;

/// Production base URL of the Twitch identity service.
pub const DEFAULT_ID_BASE_URL: &str = "https://id.twitch.tv/oauth2";
/// Read the followed channels and live streams.
pub const SCOPE_READ_FOLLOWS: &str = "user:read:follows";
/// Read chat as the user (EventSub `channel.chat.message`, TWI-010).
pub const SCOPE_READ_CHAT: &str = "user:read:chat";
/// Send chat messages; part of [`DEFAULT_SCOPES`] since BUG-108 (accounts
/// signed in before ask for it once with an upgrade sign-in).
pub const SCOPE_WRITE_CHAT: &str = "user:write:chat";
/// Make clips of live streams (TWI-040); request on the first "Clip" press.
pub const SCOPE_CLIPS_EDIT: &str = "clips:edit";
/// Scopes requested by the first sign-in: follows and the whole chat, so
/// one sign-in is enough (BUG-108).
pub const DEFAULT_SCOPES: &[&str] = &[SCOPE_READ_FOLLOWS, SCOPE_READ_CHAT, SCOPE_WRITE_CHAT];
/// Refresh the access token when less than this is left.
pub const REFRESH_MARGIN: Duration = Duration::from_secs(10 * 60);
/// How often Twitch wants an app to validate its token.
pub const VALIDATE_INTERVAL: Duration = Duration::from_secs(60 * 60);
/// How long a device whose refresh token another family device spent waits
/// for that device's new pair before asking to sign in again (TWI-045).
pub const PEER_GRACE: Duration = Duration::from_secs(2 * 60);
/// A local pair counts as newer than the family's only when it was
/// obtained this much later: clocks of two devices may differ a little,
/// a refresh comes hours after the pair it replaces (BUG-108).
pub const NEWER_SLACK: Duration = Duration::from_secs(10 * 60);

const DEVICE_GRANT: &str = "urn:ietf:params:oauth:grant-type:device_code";
/// Extra wait Twitch asks for on `slow_down` (RFC 8628 §3.5).
const SLOW_DOWN_STEP: Duration = Duration::from_secs(5);
const STORED_VERSION: u32 = 1;

/// Result alias of the sign-in API.
pub type AuthResult<T> = std::result::Result<T, AuthError>;

/// Everything sign-in, refresh and authorised calls can fail with. No
/// variant carries a token; Twitch messages pass through [`redact`].
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum AuthError {
    /// The request never got a response.
    #[error("network error: {0}")]
    Transport(String),
    /// No account is signed in on this device.
    #[error("not signed in to Twitch")]
    NotSignedIn,
    /// The user declined the authorisation on `twitch.tv/activate`.
    #[error("the sign-in was declined")]
    AccessDenied,
    /// The `user_code` expired before the user confirmed; start again.
    #[error("the sign-in code expired")]
    DeviceCodeExpired,
    /// The refresh token is no longer valid (30 days of inactivity, revoked
    /// in the Twitch settings, password change): sign in again.
    #[error("Twitch sign-in expired, please sign in again")]
    ReauthRequired,
    /// Another of the user's devices refreshed the shared pair and its new
    /// pair has not arrived yet (TWI-045): try again in a moment; after
    /// [`AuthConfig::peer_grace`] (counted across restarts, BUG-108) this
    /// becomes [`AuthError::ReauthRequired`]. Also the answer of a process
    /// told not to refresh the shared pair without the family hook
    /// ([`TwitchAuth::hold_refresh_without_sync`]). Not a network error.
    #[error("waiting for the Twitch sign-in from another device")]
    AwaitingSync,
    /// Any other answer of the identity service.
    #[error("Twitch identity error {status}: {message}")]
    Twitch {
        /// HTTP status.
        status: u16,
        /// Twitch message (redacted).
        message: String,
    },
    /// The body is not the JSON we expect.
    #[error("unexpected Twitch identity response: {0}")]
    Decode(String),
    /// The secret store failed (locked keychain, no storage).
    #[error("cannot access stored Twitch tokens: {0}")]
    Secrets(String),
    /// A Helix call failed for another reason than an expired token.
    #[error(transparent)]
    Helix(#[from] Error),
}

/// Sign-in configuration; nothing is hard-coded.
#[derive(Debug, Clone)]
pub struct AuthConfig {
    /// Public application id (no secret exists).
    pub client_id: ClientId,
    /// [`DEFAULT_ID_BASE_URL`] in production, a mock in tests.
    pub id_base_url: String,
    /// Scopes to request.
    pub scopes: Vec<String>,
    /// `User-Agent`: the product name, never "… for Twitch".
    pub user_agent: String,
    /// Refresh when less than this is left ([`REFRESH_MARGIN`]).
    pub refresh_margin: Duration,
    /// Interval of [`TwitchAuth::validate_if_due`] ([`VALIDATE_INTERVAL`]).
    pub validate_interval: Duration,
    /// Wait for another device's pair after a spent refresh token
    /// ([`PEER_GRACE`]); only with a [`TokenSync`] hook.
    pub peer_grace: Duration,
}

impl AuthConfig {
    /// Production defaults with [`DEFAULT_SCOPES`].
    pub fn new(client_id: ClientId) -> Self {
        Self {
            client_id,
            id_base_url: DEFAULT_ID_BASE_URL.to_owned(),
            scopes: DEFAULT_SCOPES.iter().map(|s| (*s).to_owned()).collect(),
            user_agent: format!("Kinolune/{}", env!("CARGO_PKG_VERSION")),
            refresh_margin: REFRESH_MARGIN,
            validate_interval: VALIDATE_INTERVAL,
            peer_grace: PEER_GRACE,
        }
    }
}

/// A pending device sign-in: what to show the user.
pub struct DeviceAuthorization {
    /// Code the user types on the activation page.
    pub user_code: String,
    /// Activation page; encode it in the QR code on TVs (it already carries
    /// the code, so scanning is enough).
    pub verification_uri: String,
    /// When the code stops working.
    pub expires_at: SystemTime,
    /// Current polling interval (grows on `slow_down`).
    pub interval: Duration,
    // Whoever has it can collect the tokens: kept private and redacted.
    device_code: SecretString,
    /// Scopes asked for, space-separated (repeated in the token request).
    scopes: String,
}

impl std::fmt::Debug for DeviceAuthorization {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DeviceAuthorization")
            .field("user_code", &self.user_code)
            .field("verification_uri", &self.verification_uri)
            .field("expires_at", &self.expires_at)
            .field("interval", &self.interval)
            .finish_non_exhaustive()
    }
}

/// The signed-in account on this device (no secrets).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Account {
    /// Twitch user id; also the name of the stored secret.
    pub user_id: String,
    /// Login name.
    pub login: String,
    /// Granted scopes.
    pub scopes: Vec<String>,
    /// When the current access token expires.
    pub expires_at: SystemTime,
}

/// Answer of `GET /oauth2/validate`.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Validation {
    /// Application the token belongs to.
    pub client_id: String,
    /// Login of the token owner.
    #[serde(default)]
    pub login: String,
    /// User id of the token owner.
    #[serde(default)]
    pub user_id: String,
    /// Granted scopes.
    #[serde(default)]
    pub scopes: Vec<String>,
    /// Seconds the access token has left.
    pub expires_in: u64,
}

#[derive(Clone)]
struct Tokens {
    access: AccessToken,
    refresh: SecretString,
    expires_at: u64,
    scopes: Vec<String>,
    user_id: String,
    login: String,
    /// Unix seconds when Twitch handed out the pair (0: unknown, a pair
    /// stored before BUG-108). Orders pairs of the family.
    obtained_at: u64,
    /// Unix seconds since when the refresh token is known to be spent by
    /// another device and its new pair has not arrived (BUG-108: kept in
    /// the store so a restart does not restart the wait). Local only:
    /// never in the shared payload.
    awaiting_since: Option<u64>,
}

impl Tokens {
    fn account(&self) -> Account {
        Account {
            user_id: self.user_id.clone(),
            login: self.login.clone(),
            scopes: self.scopes.clone(),
            expires_at: UNIX_EPOCH + Duration::from_secs(self.expires_at),
        }
    }

    fn register(&self) {
        register_known(&SecretString::new(self.access.secret()));
        register_known(&self.refresh);
    }

    fn same_pair(&self, other: &Tokens) -> bool {
        self.access == other.access && self.refresh.expose() == other.refresh.expose()
    }

    fn from_stored(stored: Stored) -> Self {
        Self {
            access: AccessToken::new(stored.access_token),
            refresh: SecretString::new(stored.refresh_token),
            expires_at: stored.expires_at,
            scopes: stored.scopes,
            user_id: stored.user_id,
            login: stored.login,
            obtained_at: stored.obtained_at,
            awaiting_since: stored.awaiting_since,
        }
    }

    /// Obtained clearly later than `other`. A pair without a time (stored
    /// by a version before BUG-108) is never older: mixed families keep
    /// the old "the family's pair wins" rule.
    fn newer_than(&self, other: &Tokens) -> bool {
        other.obtained_at != 0
            && self.obtained_at > other.obtained_at.saturating_add(NEWER_SLACK.as_secs())
    }
}

/// The JSON of the secret store; `local` adds what only this device keeps
/// (the start of a wait for the family), never part of a shared payload.
fn stored_json(tokens: &Tokens, local: bool) -> AuthResult<String> {
    serde_json::to_string(&StoredRef {
        v: STORED_VERSION,
        access_token: tokens.access.secret(),
        refresh_token: tokens.refresh.expose(),
        expires_at: tokens.expires_at,
        scopes: &tokens.scopes,
        user_id: &tokens.user_id,
        login: &tokens.login,
        obtained_at: tokens.obtained_at,
        awaiting_since: if local { tokens.awaiting_since } else { None },
    })
    .map_err(|_| AuthError::Decode("tokens".to_owned()))
}

/// A token pair to hand to the user's other devices (TWI-045): `pa-sync`
/// seals [`SharedTokens::to_payload`] with the family key, the receiver
/// reads it back with [`SharedTokens::from_payload`] and passes it to
/// [`TwitchAuth::adopt`]. `Debug` shows only the account.
#[derive(Clone)]
pub struct SharedTokens {
    tokens: Tokens,
}

impl std::fmt::Debug for SharedTokens {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SharedTokens")
            .field("user_id", &self.tokens.user_id)
            .field("login", &self.tokens.login)
            .field("expires_at", &self.tokens.expires_at)
            .finish_non_exhaustive()
    }
}

impl PartialEq for SharedTokens {
    fn eq(&self, other: &Self) -> bool {
        self.tokens.same_pair(&other.tokens)
    }
}

impl SharedTokens {
    /// When Twitch handed the pair out (unix seconds of the device that got
    /// it; 0: not known).
    pub fn obtained_at(&self) -> u64 {
        self.tokens.obtained_at
    }

    /// Twitch user id of the pair.
    pub fn user_id(&self) -> &str {
        &self.tokens.user_id
    }

    /// Login of the pair.
    pub fn login(&self) -> &str {
        &self.tokens.login
    }

    /// The account of the pair (no secrets).
    pub fn account(&self) -> Account {
        self.tokens.account()
    }

    /// The pair as the bytes to seal (the JSON of the secret store).
    pub fn to_payload(&self) -> AuthResult<SecretString> {
        stored_json(&self.tokens, false).map(SecretString::new)
    }

    /// A pair from opened bytes of another device. The tokens are
    /// registered with [`redact`] at once.
    pub fn from_payload(payload: &[u8]) -> AuthResult<Self> {
        let stored: Stored = serde_json::from_slice(payload)
            .map_err(|_| AuthError::Decode("shared tokens".to_owned()))?;
        let mut tokens = Tokens::from_stored(stored);
        // Another device's wait is not ours.
        tokens.awaiting_since = None;
        tokens.register();
        Ok(Self { tokens })
    }
}

/// The hook between [`TwitchAuth`] and the family sync (TWI-045). The app
/// implements it over `pa_sync::twitch_auth`; calls must not block long
/// (they run on the async workers).
pub trait TokenSync: Send + Sync {
    /// This device has a new pair (sign-in or refresh): share it. `true`
    /// when it went out (recorded for the family); `false` (no family key
    /// yet, the database failed) keeps it pending:
    /// [`TwitchAuth::publish_pending`] hands it out again (BUG-108).
    fn publish(&self, tokens: &SharedTokens) -> bool;
    /// The newest pair the family knows for `user_id`, if any.
    fn latest(&self, user_id: &str) -> Option<SharedTokens>;
}

#[derive(Serialize)]
struct StoredRef<'a> {
    v: u32,
    access_token: &'a str,
    refresh_token: &'a str,
    expires_at: u64,
    scopes: &'a [String],
    user_id: &'a str,
    login: &'a str,
    obtained_at: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    awaiting_since: Option<u64>,
}

#[derive(Deserialize)]
struct Stored {
    access_token: String,
    refresh_token: String,
    expires_at: u64,
    #[serde(default)]
    scopes: Vec<String>,
    user_id: String,
    #[serde(default)]
    login: String,
    #[serde(default)]
    obtained_at: u64,
    #[serde(default)]
    awaiting_since: Option<u64>,
}

#[derive(Deserialize)]
struct DeviceResponse {
    device_code: String,
    user_code: String,
    verification_uri: String,
    expires_in: u64,
    #[serde(default = "default_interval")]
    interval: u64,
}

fn default_interval() -> u64 {
    5
}

#[derive(Deserialize)]
struct TokenResponse {
    access_token: String,
    refresh_token: String,
    expires_in: u64,
    #[serde(default)]
    scope: Vec<String>,
}

#[derive(Deserialize, Default)]
struct ErrorBody {
    #[serde(default)]
    message: String,
    #[serde(default)]
    error: String,
}

#[derive(Default)]
struct State {
    tokens: Option<Tokens>,
    validated_at: Option<SystemTime>,
    /// The current pair was made here (sign-in, refresh) and the family
    /// hook did not take it (BUG-108).
    unpublished: bool,
}

/// What [`TwitchAuth::adopt`] did with a pair of the family.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Adoption {
    /// Stored and used from now on.
    Taken,
    /// This device already uses that pair.
    Same,
    /// This device's pair is newer (a refresh the family missed): kept and
    /// handed out to the family again (BUG-108).
    KeptLocal,
}

/// What Twitch says about the refresh token of the pair before a
/// [`TwitchAuth::rotate`] (BUG-045).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OldRefresh {
    /// Refused: whoever kept the old pair can no longer refresh it.
    Spent,
    /// Accepted again: Twitch did not spend it, so a removed device could
    /// still refresh it. Offer "Sign out on all devices".
    StillValid,
    /// Not checked: another family device rotated first (our own refresh
    /// token was already spent), or the check did not reach Twitch.
    Unknown,
}

/// Result of [`TwitchAuth::rotate`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rotation {
    /// The account, now with the new pair.
    pub account: Account,
    /// Whether the old refresh token is dead.
    pub old_refresh: OldRefresh,
}

/// How one refresh request ended.
enum Refresh {
    Fresh(Tokens),
    /// Twitch says the refresh token is no longer valid.
    Spent,
}

/// Twitch sign-in of this device: Device Code Flow, refresh, validation,
/// revocation and token storage. Share it behind an `Arc`.
pub struct TwitchAuth {
    config: AuthConfig,
    transport: Arc<dyn Transport>,
    clock: Arc<dyn Clock>,
    store: Arc<dyn SecretStore>,
    state: Mutex<State>,
    refresh_lock: tokio::sync::Mutex<()>,
    sync: Mutex<Option<Arc<dyn TokenSync>>>,
    /// Do not spend the shared refresh token without the family hook.
    hold_refresh: std::sync::atomic::AtomicBool,
}

impl std::fmt::Debug for TwitchAuth {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TwitchAuth")
            .field("config", &self.config)
            .field("account", &self.account())
            .field("store", &self.store.backend())
            .finish_non_exhaustive()
    }
}

impl TwitchAuth {
    /// Sign-in over an injected transport, with the system clock.
    pub fn new(
        config: AuthConfig,
        transport: Arc<dyn Transport>,
        store: Arc<dyn SecretStore>,
    ) -> Self {
        Self::with_clock(config, transport, Arc::new(SystemClock), store)
    }

    /// Sign-in over an injected transport and clock (tests).
    pub fn with_clock(
        config: AuthConfig,
        transport: Arc<dyn Transport>,
        clock: Arc<dyn Clock>,
        store: Arc<dyn SecretStore>,
    ) -> Self {
        Self {
            config,
            transport,
            clock,
            store,
            state: Mutex::new(State::default()),
            refresh_lock: tokio::sync::Mutex::new(()),
            sync: Mutex::new(None),
            hold_refresh: std::sync::atomic::AtomicBool::new(false),
        }
    }

    /// Sign-in over HTTPS (reqwest + rustls/ring).
    #[cfg(feature = "reqwest")]
    pub fn with_default_transport(
        config: AuthConfig,
        store: Arc<dyn SecretStore>,
    ) -> AuthResult<Self> {
        let transport = crate::ReqwestTransport::new(Duration::from_secs(30))
            .map_err(|e| AuthError::Transport(e.0))?;
        Ok(Self::new(config, Arc::new(transport), store))
    }

    /// Configuration in use.
    pub fn config(&self) -> &AuthConfig {
        &self.config
    }

    /// The signed-in account, if any.
    pub fn account(&self) -> Option<Account> {
        self.lock().tokens.as_ref().map(Tokens::account)
    }

    /// Loads the tokens this device stored for `user_id` (the app keeps the
    /// id of the last account in its settings; it is not a secret). No
    /// network: call [`TwitchAuth::validate`] afterwards.
    pub async fn restore(&self, user_id: &str) -> AuthResult<Option<Account>> {
        let key = secret_key(user_id)?;
        let Some(value) = self.blocking(move |s| s.get(&key)).await? else {
            return Ok(None);
        };
        // serde messages may quote the value: never pass them on.
        let stored: Stored = serde_json::from_str(value.expose())
            .map_err(|_| AuthError::Decode("stored tokens".to_owned()))?;
        let tokens = Tokens::from_stored(stored);
        let account = tokens.account();
        self.replace(Some(tokens));
        Ok(Some(account))
    }

    // ----- Device Code Flow ----------------------------------------------

    /// Starts a sign-in: `POST /device`. Show `user_code` and a QR code of
    /// `verification_uri`, then call [`TwitchAuth::complete_device_login`].
    pub async fn start_device_login(&self) -> AuthResult<DeviceAuthorization> {
        self.start_device_login_with(&[]).await
    }

    /// [`TwitchAuth::start_device_login`] asking for `extra` scopes on top
    /// of the configured ones, e.g. [`SCOPE_WRITE_CHAT`] when the user
    /// turns on sending chat messages.
    pub async fn start_device_login_with(&self, extra: &[&str]) -> AuthResult<DeviceAuthorization> {
        let mut scopes = self.config.scopes.clone();
        for s in extra {
            if !scopes.iter().any(|have| have == s) {
                scopes.push((*s).to_owned());
            }
        }
        let scopes = scopes.join(" ");
        let request = self.form(
            "device",
            &[
                ("client_id", self.config.client_id.as_str()),
                ("scopes", &scopes),
            ],
        );
        let response = self.send(request).await?;
        if !is_success(&response) {
            return Err(twitch_error(&response));
        }
        let device: DeviceResponse = decode(&response, "device")?;
        Ok(DeviceAuthorization {
            user_code: device.user_code,
            verification_uri: device.verification_uri,
            expires_at: self.clock.now() + Duration::from_secs(device.expires_in),
            interval: Duration::from_secs(device.interval.max(1)),
            device_code: SecretString::new(device.device_code),
            scopes,
        })
    }

    /// Polls once. `Ok(None)` while the user has not confirmed yet; on
    /// `slow_down` the interval in `device` grows.
    pub async fn poll_device_login(
        &self,
        device: &mut DeviceAuthorization,
    ) -> AuthResult<Option<Account>> {
        if self.clock.now() >= device.expires_at {
            return Err(AuthError::DeviceCodeExpired);
        }
        let request = self.form(
            "token",
            &[
                ("client_id", self.config.client_id.as_str()),
                ("scopes", &device.scopes),
                ("device_code", device.device_code.expose()),
                ("grant_type", DEVICE_GRANT),
            ],
        );
        let response = self.send(request).await?;
        if !is_success(&response) {
            let message = error_text(&response).to_ascii_lowercase();
            return if message.contains("authorization_pending") {
                Ok(None)
            } else if message.contains("slow_down") {
                device.interval += SLOW_DOWN_STEP;
                Ok(None)
            } else if message.contains("access_denied") || message.contains("denied") {
                Err(AuthError::AccessDenied)
            } else if message.contains("expired") || message.contains("invalid device code") {
                Err(AuthError::DeviceCodeExpired)
            } else {
                Err(twitch_error(&response))
            };
        }
        let token: TokenResponse = decode(&response, "token")?;
        let access = AccessToken::new(token.access_token);
        // Who signed in: the token endpoint does not say, `validate` does.
        let validation = self
            .validate_token(&access)
            .await?
            .ok_or_else(|| AuthError::Twitch {
                status: 401,
                message: "the new token was rejected".to_owned(),
            })?;
        let tokens = Tokens {
            access,
            refresh: SecretString::new(token.refresh_token),
            expires_at: self.unix_now() + token.expires_in,
            scopes: if token.scope.is_empty() {
                validation.scopes
            } else {
                token.scope
            },
            user_id: validation.user_id,
            login: validation.login,
            obtained_at: self.unix_now(),
            awaiting_since: None,
        };
        self.persist(&tokens).await?;
        let account = tokens.account();
        self.replace(Some(tokens.clone()));
        self.lock().validated_at = Some(self.clock.now());
        self.publish(&tokens);
        Ok(Some(account))
    }

    /// Polls at the interval Twitch asks for until the user confirms, the
    /// code expires or the user declines. Drop the future to cancel.
    pub async fn complete_device_login(
        &self,
        mut device: DeviceAuthorization,
    ) -> AuthResult<Account> {
        loop {
            self.clock.sleep(device.interval).await;
            if let Some(account) = self.poll_device_login(&mut device).await? {
                return Ok(account);
            }
        }
    }

    // ----- tokens --------------------------------------------------------

    /// A usable access token, refreshed first when it has less than the
    /// refresh margin left. Parallel callers share a single refresh.
    pub async fn access_token(&self) -> AuthResult<AccessToken> {
        let tokens = self.current()?;
        if !self.needs_refresh(&tokens) {
            return Ok(tokens.access);
        }
        self.refresh_if(|t| self.needs_refresh(t))
            .await
            .map(|t| t.access)
    }

    /// Refreshes after Twitch rejected `rejected` with `401`. If another
    /// caller has already replaced that token, its result is returned
    /// without a second refresh.
    pub async fn refresh_after_unauthorized(
        &self,
        rejected: &AccessToken,
    ) -> AuthResult<AccessToken> {
        self.refresh_if(|t| &t.access == rejected)
            .await
            .map(|t| t.access)
    }

    /// Refreshes now, whatever the expiry.
    pub async fn refresh(&self) -> AuthResult<Account> {
        let before = self.current()?.access;
        self.refresh_if(|t| t.access == before)
            .await
            .map(|t| t.account())
    }

    /// Rotates the pair after a device was removed from the family
    /// (BUG-045): refreshes now, so the refresh token the removed device
    /// has opened is spent, and publishes the new pair through the
    /// [`TokenSync`] hook (which seals it with the new family key). Then
    /// asks Twitch once more with the old refresh token to learn whether
    /// it is really dead ([`OldRefresh`]); a pair Twitch hands out for that
    /// check is revoked at once and never kept.
    ///
    /// When another remaining device rotated first, our refresh token is
    /// spent too: its pair is taken from the family, or
    /// [`AuthError::AwaitingSync`] until it arrives, like any refresh race.
    pub async fn rotate(&self) -> AuthResult<Rotation> {
        let _guard = self.refresh_lock.lock().await;
        let old = self.current()?;
        match self.refresh_once(&old).await? {
            Refresh::Fresh(fresh) => {
                let old_refresh = self.check_spent(&old).await;
                Ok(Rotation {
                    account: fresh.account(),
                    old_refresh,
                })
            }
            Refresh::Spent => match self.newer_from_family(&old) {
                Some(newer) => {
                    self.install(newer.clone()).await?;
                    Ok(Rotation {
                        account: newer.account(),
                        old_refresh: OldRefresh::Unknown,
                    })
                }
                None => self.spent(&old).await.map(|t| Rotation {
                    account: t.account(),
                    old_refresh: OldRefresh::Unknown,
                }),
            },
        }
    }

    /// Spends a pair this device no longer uses but a removed device may
    /// know (BUG-045): the family's pair took its place, and nobody else
    /// may have refreshed it. Best effort; nothing is kept. A pair in use
    /// here is left alone.
    pub async fn retire(&self, old: &SharedTokens) {
        let _guard = self.refresh_lock.lock().await;
        let in_use = self
            .lock()
            .tokens
            .as_ref()
            .is_some_and(|t| t.refresh.expose() == old.tokens.refresh.expose());
        if !in_use {
            self.check_spent(&old.tokens).await;
        }
    }

    /// Asks Twitch to refresh `old` once more, without keeping anything.
    async fn check_spent(&self, old: &Tokens) -> OldRefresh {
        let request = self.form(
            "token",
            &[
                ("client_id", self.config.client_id.as_str()),
                ("grant_type", "refresh_token"),
                ("refresh_token", old.refresh.expose()),
            ],
        );
        let Ok(response) = self.send(request).await else {
            return OldRefresh::Unknown;
        };
        if is_success(&response) {
            // Twitch accepted it again: drop the pair it made for the
            // check (revoking the access token revokes its refresh token).
            if let Ok(probe) = decode::<TokenResponse>(&response, "refresh") {
                let access = SecretString::new(probe.access_token);
                register_known(&access);
                register_known(&SecretString::new(probe.refresh_token));
                let revoke = self.form(
                    "revoke",
                    &[
                        ("client_id", self.config.client_id.as_str()),
                        ("token", access.expose()),
                    ],
                );
                let _ = self.send(revoke).await;
            }
            return OldRefresh::StillValid;
        }
        if is_spent_refresh(&response) {
            OldRefresh::Spent
        } else {
            OldRefresh::Unknown
        }
    }

    /// `GET /validate`. On `401` refreshes once and validates the new
    /// token.
    pub async fn validate(&self) -> AuthResult<Validation> {
        let token = self.access_token().await?;
        let validation = match self.validate_token(&token).await? {
            Some(v) => v,
            None => {
                let fresh = self.refresh_after_unauthorized(&token).await?;
                self.validate_token(&fresh)
                    .await?
                    .ok_or(AuthError::ReauthRequired)?
            }
        };
        self.lock().validated_at = Some(self.clock.now());
        Ok(validation)
    }

    /// [`TwitchAuth::validate`] when the last validation is older than the
    /// validate interval; `Ok(None)` when it is not due.
    pub async fn validate_if_due(&self) -> AuthResult<Option<Validation>> {
        let last = self.lock().validated_at;
        let due = match last {
            None => true,
            // A clock that went backwards counts as due.
            Some(at) => {
                self.clock.now().duration_since(at).unwrap_or(Duration::MAX)
                    >= self.config.validate_interval
            }
        };
        if due {
            self.validate().await.map(Some)
        } else {
            Ok(None)
        }
    }

    /// Signs out: revokes the access token at Twitch (best effort: a network
    /// failure does not keep the tokens) and deletes them from the store.
    pub async fn sign_out(&self) -> AuthResult<()> {
        self.sign_out_confirmed().await.map(|_| ())
    }

    /// [`TwitchAuth::sign_out`] that says whether Twitch confirmed the
    /// revocation (BUG-045); `false` also when nobody was signed in.
    pub async fn sign_out_confirmed(&self) -> AuthResult<bool> {
        let _guard = self.refresh_lock.lock().await;
        let Some(tokens) = self.lock().tokens.clone() else {
            return Ok(false);
        };
        let request = self.form(
            "revoke",
            &[
                ("client_id", self.config.client_id.as_str()),
                ("token", tokens.access.secret()),
            ],
        );
        // A failure is no error: the local copy goes away in any case.
        let revoked = self.send(request).await.is_ok_and(|r| is_success(&r));
        self.forget_tokens(&tokens).await?;
        Ok(revoked)
    }

    // ----- family devices (TWI-045) ----------------------------------------

    /// Connects (or with `None` disconnects) the family sync hook.
    pub fn set_token_sync(&self, sync: Option<Arc<dyn TokenSync>>) {
        *self.sync.lock().unwrap_or_else(PoisonError::into_inner) = sync;
    }

    /// The current pair to share, if signed in.
    pub fn export(&self) -> Option<SharedTokens> {
        self.lock()
            .tokens
            .clone()
            .map(|tokens| SharedTokens { tokens })
    }

    /// Takes a pair another family device published: stores it and uses it
    /// from now on. The same pair again changes nothing
    /// ([`Adoption::Same`]). Waits for a running refresh, so it never undoes
    /// it; and a local pair of the same account that is clearly newer (a
    /// refresh whose publish did not reach the family) is kept and handed
    /// out again instead ([`Adoption::KeptLocal`], BUG-108).
    pub async fn adopt(&self, shared: SharedTokens) -> AuthResult<Adoption> {
        let _guard = self.refresh_lock.lock().await;
        let local = self.lock().tokens.clone();
        if let Some(local) = local {
            if local.same_pair(&shared.tokens) {
                return Ok(Adoption::Same);
            }
            if local.user_id == shared.tokens.user_id && local.newer_than(&shared.tokens) {
                self.publish(&local);
                return Ok(Adoption::KeptLocal);
            }
        }
        self.install(shared.tokens).await?;
        Ok(Adoption::Taken)
    }

    /// Hands the current pair to the family again when its publish did not
    /// go out (no family key yet, a database error). `true` when it went
    /// out now (BUG-108).
    pub fn publish_pending(&self) -> bool {
        let pending = {
            let state = self.lock();
            state.unpublished.then(|| state.tokens.clone()).flatten()
        };
        match pending {
            Some(tokens) if self.token_sync().is_some() => {
                self.publish(&tokens);
                !self.lock().unpublished
            }
            _ => false,
        }
    }

    /// Picks up the pair another process of this device stored meanwhile
    /// (Android's background live check refreshes on its own): when the
    /// store holds another pair of the signed-in account, it is used from
    /// now on. `true` when it changed (BUG-108).
    pub async fn reload_stored(&self) -> AuthResult<bool> {
        let _guard = self.refresh_lock.lock().await;
        let Some(current) = self.lock().tokens.clone() else {
            return Ok(false);
        };
        match self.stored_pair(&current.user_id).await? {
            // Another pair, not an older one (a refresh of ours whose
            // store write failed must not be undone).
            Some(stored)
                if !stored.same_pair(&current) && stored.obtained_at >= current.obtained_at =>
            {
                // Written by another process, which has no family hook.
                self.replace(Some(stored));
                self.lock().unpublished = true;
                Ok(true)
            }
            _ => Ok(false),
        }
    }

    /// Tells this process not to spend the shared refresh token while no
    /// family hook is connected: a refresh would hand a new pair to this
    /// device only and leave the family's devices waiting (BUG-108). For
    /// background work (the Android live check) on a device with a family;
    /// such a call answers [`AuthError::AwaitingSync`] instead.
    pub fn hold_refresh_without_sync(&self, hold: bool) {
        self.hold_refresh
            .store(hold, std::sync::atomic::Ordering::SeqCst);
    }

    /// "Sign out on this device": deletes the local copy without revoking
    /// it (the other devices keep using the shared pair).
    pub async fn forget_local(&self) -> AuthResult<()> {
        let _guard = self.refresh_lock.lock().await;
        let Some(tokens) = self.lock().tokens.clone() else {
            return Ok(());
        };
        self.forget_tokens(&tokens).await
    }

    /// [`TwitchAuth::forget_local`] for a pair that could not be read from
    /// the store at start: deletes what is stored for `user_id`.
    pub async fn forget_stored(&self, user_id: &str) -> AuthResult<()> {
        let _guard = self.refresh_lock.lock().await;
        let key = secret_key(user_id)?;
        self.blocking(move |s| s.delete(&key)).await.map(|_| ())
    }

    /// When Twitch first refused the refresh token of the current pair, if
    /// this device waits for the family's newer one (unix seconds).
    pub fn waiting_since(&self) -> Option<u64> {
        self.lock().tokens.as_ref()?.awaiting_since
    }

    /// The time of this sign-in's clock (unix seconds), as in
    /// [`SharedTokens::obtained_at`].
    pub fn unix_now(&self) -> u64 {
        self.clock
            .now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_secs())
    }

    // ----- internals -----------------------------------------------------

    fn token_sync(&self) -> Option<Arc<dyn TokenSync>> {
        self.sync
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    fn publish(&self, tokens: &Tokens) {
        let sent = self.token_sync().is_some_and(|sync| {
            sync.publish(&SharedTokens {
                tokens: tokens.clone(),
            })
        });
        let mut state = self.lock();
        if state.tokens.as_ref().is_some_and(|t| t.same_pair(tokens)) {
            state.unpublished = !sent;
        }
    }

    /// Stores and uses a pair of another device.
    async fn install(&self, mut tokens: Tokens) -> AuthResult<()> {
        tokens.awaiting_since = None;
        self.replace(Some(tokens.clone()));
        self.lock().unpublished = false;
        self.persist(&tokens).await
    }

    /// The pair the secret store holds for `user_id` (maybe written by
    /// another process of this device).
    async fn stored_pair(&self, user_id: &str) -> AuthResult<Option<Tokens>> {
        let key = secret_key(user_id)?;
        let Some(value) = self.blocking(move |s| s.get(&key)).await? else {
            return Ok(None);
        };
        let stored: Stored = serde_json::from_str(value.expose())
            .map_err(|_| AuthError::Decode("stored tokens".to_owned()))?;
        let tokens = Tokens::from_stored(stored);
        tokens.register();
        Ok(Some(tokens))
    }

    /// The family's newest pair for the account of `spent`, if it is
    /// another pair than the spent one.
    fn newer_from_family(&self, spent: &Tokens) -> Option<Tokens> {
        let latest = self.token_sync()?.latest(&spent.user_id)?;
        (latest.tokens.user_id == spent.user_id
            && latest.tokens.refresh.expose() != spent.refresh.expose())
        .then_some(latest.tokens)
    }

    /// The refresh token is spent and the family has nothing newer: wait
    /// for it a while (with a sync hook), then sign out and ask again. The
    /// start of the wait is stored with the pair, so the grace counts
    /// across restarts (BUG-108).
    async fn spent(&self, current: &Tokens) -> AuthResult<Tokens> {
        if self.token_sync().is_some() {
            let now = self.unix_now();
            let since = match current.awaiting_since {
                // A start in the future (the clock went back): start now.
                Some(since) if since <= now => since,
                _ => {
                    let mut waiting = current.clone();
                    waiting.awaiting_since = Some(now);
                    self.replace(Some(waiting.clone()));
                    // Best effort: without the store the wait is per run.
                    let _ = self.persist(&waiting).await;
                    now
                }
            };
            if now - since < self.config.peer_grace.as_secs() {
                return Err(AuthError::AwaitingSync);
            }
        }
        self.forget_tokens(current).await?;
        Err(AuthError::ReauthRequired)
    }

    async fn refresh_if(&self, still_needed: impl Fn(&Tokens) -> bool) -> AuthResult<Tokens> {
        let _guard = self.refresh_lock.lock().await;
        let mut current = self.current()?;
        // Refresh tokens Twitch refused in this call: each one is tried
        // once, so at most our pair, the store's and the family's.
        let mut refused: Vec<SecretString> = Vec::new();
        loop {
            if !still_needed(&current) {
                return Ok(current);
            }
            if self.hold_refresh.load(std::sync::atomic::Ordering::SeqCst)
                && self.token_sync().is_none()
            {
                // Background work: the family's devices would be left with
                // a spent refresh token (BUG-108).
                return Err(AuthError::AwaitingSync);
            }
            match self.refresh_once(&current).await? {
                Refresh::Fresh(fresh) => return Ok(fresh),
                Refresh::Spent => {
                    refused.push(current.refresh.clone());
                    let untried =
                        |t: &Tokens| !refused.iter().any(|r| r.expose() == t.refresh.expose());
                    // Another process of this device (the background live
                    // check) may have refreshed: its pair is in the store.
                    let stored = self
                        .stored_pair(&current.user_id)
                        .await
                        .ok()
                        .flatten()
                        .filter(|t| untried(t));
                    if let Some(stored) = stored {
                        self.replace(Some(stored.clone()));
                        current = stored;
                        continue;
                    }
                    match self.newer_from_family(&current).filter(|t| untried(t)) {
                        Some(newer) => {
                            self.install(newer.clone()).await?;
                            current = newer;
                        }
                        None => return self.spent(&current).await,
                    }
                }
            }
        }
    }

    async fn refresh_once(&self, current: &Tokens) -> AuthResult<Refresh> {
        let request = self.form(
            "token",
            &[
                ("client_id", self.config.client_id.as_str()),
                ("grant_type", "refresh_token"),
                ("refresh_token", current.refresh.expose()),
            ],
        );
        let response = self.send(request).await?;
        if !is_success(&response) {
            if is_spent_refresh(&response) {
                return Ok(Refresh::Spent);
            }
            return Err(twitch_error(&response));
        }
        let token: TokenResponse = decode(&response, "refresh")?;
        let fresh = Tokens {
            access: AccessToken::new(token.access_token),
            refresh: SecretString::new(token.refresh_token),
            expires_at: self.unix_now() + token.expires_in,
            scopes: if token.scope.is_empty() {
                current.scopes.clone()
            } else {
                token.scope
            },
            user_id: current.user_id.clone(),
            login: current.login.clone(),
            obtained_at: self.unix_now(),
            awaiting_since: None,
        };
        // The old refresh token is spent: keep the new pair in memory and
        // share it even if the store fails, then report the store error.
        self.replace(Some(fresh.clone()));
        self.publish(&fresh);
        self.persist(&fresh).await?;
        Ok(Refresh::Fresh(fresh))
    }

    async fn validate_token(&self, token: &AccessToken) -> AuthResult<Option<Validation>> {
        let request = HttpRequest {
            method: Method::Get,
            url: self.url("validate"),
            headers: vec![
                (
                    "Authorization".to_owned(),
                    format!("OAuth {}", token.secret()),
                ),
                ("User-Agent".to_owned(), self.config.user_agent.clone()),
            ],
            body: None,
        };
        let response = self.send(request).await?;
        if response.status == 401 {
            return Ok(None);
        }
        if !is_success(&response) {
            return Err(twitch_error(&response));
        }
        decode(&response, "validate").map(Some)
    }

    async fn persist(&self, tokens: &Tokens) -> AuthResult<()> {
        let key = secret_key(&tokens.user_id)?;
        let value = SecretString::new(stored_json(tokens, true)?);
        self.blocking(move |s| s.set(&key, &value)).await
    }

    async fn forget_tokens(&self, tokens: &Tokens) -> AuthResult<()> {
        self.replace(None);
        {
            let mut state = self.lock();
            state.validated_at = None;
            state.unpublished = false;
        }
        let key = secret_key(&tokens.user_id)?;
        self.blocking(move |s| s.delete(&key)).await.map(|_| ())
    }

    fn replace(&self, tokens: Option<Tokens>) {
        // Replaced and signed-out tokens stay registered with `redact`: a
        // revoked token in a log line is still a token. One pair per ~4 h
        // refresh is a negligible amount of memory.
        if let Some(new) = &tokens {
            new.register();
        }
        self.lock().tokens = tokens;
    }

    fn current(&self) -> AuthResult<Tokens> {
        self.lock().tokens.clone().ok_or(AuthError::NotSignedIn)
    }

    fn needs_refresh(&self, tokens: &Tokens) -> bool {
        self.unix_now() + self.config.refresh_margin.as_secs() >= tokens.expires_at
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn url(&self, path: &str) -> String {
        format!("{}/{}", self.config.id_base_url.trim_end_matches('/'), path)
    }

    /// Form POST; secrets go in the body, never in the URL.
    fn form(&self, path: &str, fields: &[(&str, &str)]) -> HttpRequest {
        let body = fields
            .iter()
            .map(|(k, v)| format!("{k}={}", encode_query_component(v)))
            .collect::<Vec<_>>()
            .join("&");
        HttpRequest {
            method: Method::Post,
            url: self.url(path),
            headers: vec![
                (
                    "Content-Type".to_owned(),
                    "application/x-www-form-urlencoded".to_owned(),
                ),
                ("User-Agent".to_owned(), self.config.user_agent.clone()),
                ("Accept".to_owned(), "application/json".to_owned()),
            ],
            body: Some(body.into_bytes()),
        }
    }

    async fn send(&self, request: HttpRequest) -> AuthResult<HttpResponse> {
        self.transport
            .send(request)
            .await
            .map_err(|e| AuthError::Transport(redact(&e.0)))
    }

    /// Secret stores block (a keychain may prompt): run them off the
    /// async workers.
    async fn blocking<T: Send + 'static>(
        &self,
        op: impl FnOnce(&dyn SecretStore) -> pa_secrets::Result<T> + Send + 'static,
    ) -> AuthResult<T> {
        let store = self.store.clone();
        tokio::task::spawn_blocking(move || op(&*store))
            .await
            .map_err(|e| AuthError::Secrets(e.to_string()))?
            .map_err(|e| AuthError::Secrets(e.to_string()))
    }
}

fn secret_key(user_id: &str) -> AuthResult<SecretKey> {
    SecretKey::twitch_tokens(user_id).map_err(|e| AuthError::Secrets(e.to_string()))
}

fn is_success(response: &HttpResponse) -> bool {
    (200..300).contains(&response.status)
}

fn decode<T: serde::de::DeserializeOwned>(response: &HttpResponse, what: &str) -> AuthResult<T> {
    // serde messages may quote the body: never let a token through.
    serde_json::from_slice(&response.body)
        .map_err(|e| AuthError::Decode(redact(&format!("{what}: {e}"))))
}

/// Twitch refused a refresh token: spent, revoked or expired.
fn is_spent_refresh(response: &HttpResponse) -> bool {
    let message = error_text(response).to_ascii_lowercase();
    response.status == 401
        || message.contains("invalid refresh token")
        || message.contains("invalid_grant")
}

fn error_text(response: &HttpResponse) -> String {
    let body: ErrorBody = serde_json::from_slice(&response.body).unwrap_or_default();
    if body.message.is_empty() {
        body.error
    } else {
        body.message
    }
}

fn twitch_error(response: &HttpResponse) -> AuthError {
    AuthError::Twitch {
        status: response.status,
        message: redact(&error_text(response)),
    }
}

/// [`HelixClient`] with tokens from [`TwitchAuth`]: a fresh token before
/// every call, one refresh and retry when Helix answers `401`.
#[derive(Debug, Clone)]
pub struct AuthorizedHelix {
    auth: Arc<TwitchAuth>,
    helix: Arc<HelixClient>,
}

impl AuthorizedHelix {
    /// Binds a client to a sign-in.
    pub fn new(auth: Arc<TwitchAuth>, helix: Arc<HelixClient>) -> Self {
        Self { auth, helix }
    }

    /// The sign-in.
    pub fn auth(&self) -> &Arc<TwitchAuth> {
        &self.auth
    }

    /// The Helix client.
    pub fn helix(&self) -> &Arc<HelixClient> {
        &self.helix
    }

    /// Runs a Helix call with a valid token:
    ///
    /// ```no_run
    /// # async fn demo(api: pa_twitch::AuthorizedHelix) -> pa_twitch::AuthResult<()> {
    /// let me = api.call(|helix| async move { helix.get_current_user().await }).await?;
    /// # Ok(()) }
    /// ```
    pub async fn call<T, F, Fut>(&self, op: F) -> AuthResult<T>
    where
        F: Fn(Arc<HelixClient>) -> Fut,
        Fut: Future<Output = crate::Result<T>>,
    {
        let token = self.with_session_end(self.auth.access_token().await)?;
        self.helix.set_access_token(token.clone());
        match op(self.helix.clone()).await {
            Err(Error::Unauthorized { .. }) => {
                let fresh =
                    self.with_session_end(self.auth.refresh_after_unauthorized(&token).await)?;
                self.helix.set_access_token(fresh);
                Ok(op(self.helix.clone()).await?)
            }
            other => Ok(other?),
        }
    }

    /// Signs out of Twitch and clears the Helix token and caches.
    pub async fn sign_out(&self) -> AuthResult<()> {
        self.helix.sign_out();
        self.auth.sign_out().await
    }

    /// When the session is over, the Helix client must forget the user too.
    fn with_session_end<T>(&self, result: AuthResult<T>) -> AuthResult<T> {
        if matches!(
            result,
            Err(AuthError::ReauthRequired | AuthError::NotSignedIn)
        ) {
            self.helix.sign_out();
        }
        result
    }
}

#[cfg(test)]
mod family_tests {
    use super::*;
    use crate::testing::{FixtureTransport, ManualClock};
    use pa_secrets::MemoryStore;

    fn payload(access: &str, refresh: &str) -> Vec<u8> {
        serde_json::json!({
            "v": 1, "access_token": access, "refresh_token": refresh,
            "expires_at": 1_764_100_000_u64, "scopes": ["user:read:follows"],
            "user_id": "141981764", "login": "twitchdev"
        })
        .to_string()
        .into_bytes()
    }

    fn auth() -> (TwitchAuth, Arc<FixtureTransport>, Arc<MemoryStore>) {
        let transport = Arc::new(FixtureTransport::new());
        let store = Arc::new(MemoryStore::new());
        let auth = TwitchAuth::with_clock(
            AuthConfig::new(ClientId::new("kinolunetest").unwrap()),
            transport.clone(),
            Arc::new(ManualClock::at_unix(1_764_000_000)),
            store.clone(),
        );
        (auth, transport, store)
    }

    #[test]
    fn shared_tokens_round_trip_and_hide_in_debug() {
        let access = "a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5";
        let shared = SharedTokens::from_payload(&payload(access, "r1")).unwrap();
        assert_eq!(
            (shared.user_id(), shared.login()),
            ("141981764", "twitchdev")
        );
        assert!(!format!("{shared:?}").contains(access));
        let back =
            SharedTokens::from_payload(shared.to_payload().unwrap().expose().as_bytes()).unwrap();
        assert_eq!(back, shared);
        assert!(
            !redact(&format!("x {access} y")).contains(access),
            "registered"
        );
        assert!(SharedTokens::from_payload(b"{not json").is_err());
    }

    #[test]
    fn the_wait_for_the_family_stays_on_this_device() {
        let mut shared = SharedTokens::from_payload(&payload("aaa", "rrr")).unwrap();
        shared.tokens.awaiting_since = Some(1_764_000_005);
        let local = stored_json(&shared.tokens, true).unwrap();
        assert!(
            local.contains("\"awaiting_since\":1764000005"),
            "kept in the store"
        );
        let out = shared.to_payload().unwrap();
        assert!(!out.expose().contains("awaiting_since"), "never shared");
        // A payload that carries one (a buggy peer) does not make us wait.
        let back = SharedTokens::from_payload(local.as_bytes()).unwrap();
        assert_eq!(back.tokens.awaiting_since, None);
    }

    #[tokio::test]
    async fn adopt_stores_once_and_forget_local_does_not_revoke() {
        let (auth, transport, store) = auth();
        let shared = SharedTokens::from_payload(&payload("aaa", "rrr")).unwrap();
        assert_eq!(auth.adopt(shared.clone()).await.unwrap(), Adoption::Taken);
        assert_eq!(
            auth.adopt(shared.clone()).await.unwrap(),
            Adoption::Same,
            "same pair: no-op"
        );
        assert_eq!(auth.export(), Some(shared));
        let key = SecretKey::twitch_tokens("141981764").unwrap();
        assert!(store.get(&key).unwrap().is_some());
        auth.forget_local().await.unwrap();
        assert!(auth.account().is_none());
        assert!(store.get(&key).unwrap().is_none());
        assert!(transport.requests().is_empty(), "no /oauth2/revoke");
    }
}
