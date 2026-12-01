// SPDX-License-Identifier: MPL-2.0
//! Prototype of the push relay for "new Kinolune server found" (SRV-023,
//! ADR-NNNN). Kinolune+ only; it runs **only in a test container** with
//! fake APNs/FCM until the owner's Apple Developer and Firebase accounts
//! and the backend (SUB-024) exist.
//!
//! - `POST /v1/devices` `{platform, token}` (account token in
//!   `Authorization: Bearer`): keep the device's push token under the
//!   *network fingerprint* of the address it connects from, for 24 hours.
//! - `POST /v1/devices/remove` `{platform, token}`: forget it.
//! - `POST /v1/servers/announce` (no body, no account): a fresh server says
//!   "I appeared"; every device with the same fingerprint gets the push
//!   `{"kind":"server.new"}`, which carries no server data.
//!
//! The fingerprint is SHA-256 of a random key and the IP address; the key
//! is replaced every [`KEY_PERIOD`] and the previous one kept for one more
//! period, so a fingerprint cannot be traced back to an address once its
//! key is gone, and the IP itself is never stored. Behind CGNAT neighbours
//! share the address: they get the push too, but the app shows nothing
//! unless it finds the new server over mDNS on its own LAN.

use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use axum::Json;
use axum::Router;
use axum::extract::{ConnectInfo, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// How long a registration lives (the app refreshes it while subscribed).
pub const REGISTRATION_TTL: Duration = Duration::from_secs(24 * 60 * 60);
/// How often the fingerprint key changes.
pub const KEY_PERIOD: Duration = Duration::from_secs(24 * 60 * 60);
/// One announcement per network per this period.
pub const ANNOUNCE_EVERY: Duration = Duration::from_secs(10 * 60);
/// The push payload.
pub const PAYLOAD_KIND: &str = "server.new";

/// Push service of a token.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Platform {
    /// Apple Push Notification service.
    Apns,
    /// Firebase Cloud Messaging.
    Fcm,
}

/// Body of the device calls.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Device {
    /// Its push service.
    pub platform: Platform,
    /// The token.
    pub token: String,
}

/// Delivers pushes.
pub trait Sender: Send + Sync {
    /// Sends `{"kind":"server.new"}` to `device`.
    fn send(&self, device: &Device) -> Result<(), String>;
}

/// Decides whether an account token belongs to a Kinolune+ subscriber.
pub trait Accounts: Send + Sync {
    /// True if `bearer` may register devices.
    fn subscribed(&self, bearer: &str) -> bool;
}

/// Accounts from a fixed list (prototype and tests).
pub struct StaticAccounts(pub HashSet<String>);

impl Accounts for StaticAccounts {
    fn subscribed(&self, bearer: &str) -> bool {
        self.0.contains(bearer)
    }
}

/// Sender to APNs/FCM-shaped HTTP endpoints. In the container they are the
/// fake gateway; real APNs needs a JWT from the owner's Apple key and FCM
/// an OAuth token of the Firebase project, which this prototype does not
/// have.
pub struct GatewaySender {
    apns: String,
    fcm: String,
    agent: ureq::Agent,
}

impl GatewaySender {
    /// Bases of APNs (`…/3/device/<token>`) and FCM
    /// (`…/v1/projects/kinolune/messages:send`).
    pub fn new(apns: &str, fcm: &str) -> Self {
        Self {
            apns: apns.trim_end_matches('/').to_owned(),
            fcm: fcm.trim_end_matches('/').to_owned(),
            agent: ureq::Agent::config_builder()
                .timeout_global(Some(Duration::from_secs(10)))
                .build()
                .new_agent(),
        }
    }
}

impl Sender for GatewaySender {
    fn send(&self, device: &Device) -> Result<(), String> {
        let (url, body) = match device.platform {
            // A background push: the app wakes up, checks the LAN and only
            // then shows a notification.
            Platform::Apns => (
                format!("{}/3/device/{}", self.apns, device.token),
                serde_json::json!({"aps": {"content-available": 1}, "kind": PAYLOAD_KIND}),
            ),
            Platform::Fcm => (
                format!("{}/v1/projects/kinolune/messages:send", self.fcm),
                serde_json::json!({"message": {
                    "token": device.token,
                    "data": {"kind": PAYLOAD_KIND},
                    "android": {"priority": "high"},
                }}),
            ),
        };
        self.agent
            .post(&url)
            .header("content-type", "application/json")
            .send(body.to_string())
            .map(|_| ())
            .map_err(|e| e.to_string())
    }
}

/// Seconds since the epoch.
pub type Clock = Arc<dyn Fn() -> u64 + Send + Sync>;

struct Entry {
    epoch: u64,
    fingerprint: [u8; 32],
    expires: u64,
}

struct Inner {
    keys: HashMap<u64, [u8; 32]>,
    devices: HashMap<Device, Entry>,
    announced: HashMap<[u8; 32], u64>,
}

/// The relay's state.
#[derive(Clone)]
pub struct Relay {
    inner: Arc<Mutex<Inner>>,
    sender: Arc<dyn Sender>,
    accounts: Arc<dyn Accounts>,
    clock: Clock,
    trust_forwarded: bool,
}

impl Relay {
    /// A relay delivering through `sender`. `trust_forwarded`: take the
    /// client address from `X-Forwarded-For` (behind our own proxy only).
    pub fn new(
        sender: Arc<dyn Sender>,
        accounts: Arc<dyn Accounts>,
        trust_forwarded: bool,
    ) -> Self {
        Self {
            inner: Arc::new(Mutex::new(Inner {
                keys: HashMap::new(),
                devices: HashMap::new(),
                announced: HashMap::new(),
            })),
            sender,
            accounts,
            clock: Arc::new(|| {
                SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map_or(0, |d| d.as_secs())
            }),
            trust_forwarded,
        }
    }

    /// Replaces the clock (tests).
    pub fn with_clock(mut self, clock: Clock) -> Self {
        self.clock = clock;
        self
    }

    /// The HTTP API.
    pub fn router(self) -> Router {
        Router::new()
            .route("/health", get(|| async { "ok" }))
            .route("/v1/devices", post(register))
            .route("/v1/devices/remove", post(unregister))
            .route("/v1/servers/announce", post(announce))
            .with_state(self)
    }

    /// Devices registered now (tests, metrics): no tokens, just a count.
    pub fn device_count(&self) -> usize {
        let now = (self.clock)();
        lock(&self.inner)
            .devices
            .values()
            .filter(|e| e.expires > now)
            .count()
    }

    fn epoch(&self, now: u64) -> u64 {
        now / KEY_PERIOD.as_secs()
    }

    fn fingerprint(inner: &mut Inner, epoch: u64, ip: IpAddr) -> [u8; 32] {
        // Keep the current and the previous key only.
        inner.keys.retain(|&e, _| e + 1 >= epoch);
        let key = *inner.keys.entry(epoch).or_insert_with(|| {
            let mut k = [0u8; 32];
            getrandom::fill(&mut k).expect("system random source");
            k
        });
        let mut h = Sha256::new();
        h.update(key);
        // Same network for an IPv4 address and its mapped IPv6 form.
        h.update(ip.to_canonical().to_string().as_bytes());
        h.finalize().into()
    }

    fn client_ip(&self, peer: SocketAddr, headers: &HeaderMap) -> IpAddr {
        if self.trust_forwarded
            && let Some(ip) = headers
                .get("x-forwarded-for")
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.split(',').next())
                .and_then(|v| v.trim().parse().ok())
        {
            return ip;
        }
        peer.ip()
    }

    fn authorized(&self, headers: &HeaderMap) -> bool {
        headers
            .get("authorization")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.strip_prefix("Bearer "))
            .is_some_and(|t| self.accounts.subscribed(t.trim()))
    }

    /// Registers `device` for the network of `ip`.
    pub fn register_from(&self, ip: IpAddr, device: Device) {
        let now = (self.clock)();
        let epoch = self.epoch(now);
        let mut inner = lock(&self.inner);
        let fingerprint = Self::fingerprint(&mut inner, epoch, ip);
        inner.devices.retain(|_, e| e.expires > now);
        inner.devices.insert(
            device,
            Entry {
                epoch,
                fingerprint,
                expires: now + REGISTRATION_TTL.as_secs(),
            },
        );
    }

    /// The devices to push for an announcement from `ip`; empty when the
    /// network announced within [`ANNOUNCE_EVERY`].
    pub fn targets_for(&self, ip: IpAddr) -> Vec<Device> {
        let now = (self.clock)();
        let epoch = self.epoch(now);
        let mut inner = lock(&self.inner);
        let current = Self::fingerprint(&mut inner, epoch, ip);
        if inner
            .announced
            .get(&current)
            .is_some_and(|&at| now.saturating_sub(at) < ANNOUNCE_EVERY.as_secs())
        {
            return Vec::new();
        }
        inner
            .announced
            .retain(|_, at| now.saturating_sub(*at) < ANNOUNCE_EVERY.as_secs());
        inner.announced.insert(current, now);
        let previous = inner
            .keys
            .contains_key(&(epoch.wrapping_sub(1)))
            .then(|| Self::fingerprint(&mut inner, epoch.wrapping_sub(1), ip));
        inner
            .devices
            .iter()
            .filter(|(_, e)| e.expires > now)
            .filter(|(_, e)| {
                (e.epoch == epoch && e.fingerprint == current)
                    || (Some(e.epoch) == epoch.checked_sub(1) && Some(e.fingerprint) == previous)
            })
            .map(|(d, _)| d.clone())
            .collect()
    }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

async fn register(
    State(relay): State<Relay>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(device): Json<Device>,
) -> StatusCode {
    if !relay.authorized(&headers) {
        return StatusCode::UNAUTHORIZED;
    }
    if device.token.is_empty() || device.token.len() > 4096 {
        return StatusCode::BAD_REQUEST;
    }
    let ip = relay.client_ip(peer, &headers);
    relay.register_from(ip, device);
    StatusCode::NO_CONTENT
}

async fn unregister(
    State(relay): State<Relay>,
    headers: HeaderMap,
    Json(device): Json<Device>,
) -> StatusCode {
    if !relay.authorized(&headers) {
        return StatusCode::UNAUTHORIZED;
    }
    lock(&relay.inner).devices.remove(&device);
    StatusCode::NO_CONTENT
}

async fn announce(
    State(relay): State<Relay>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
) -> StatusCode {
    let ip = relay.client_ip(peer, &headers);
    let targets = relay.targets_for(ip);
    let sender = Arc::clone(&relay.sender);
    let _ = tokio::task::spawn_blocking(move || {
        for device in &targets {
            if let Err(e) = sender.send(device) {
                eprintln!("push relay: delivery failed: {e}");
            }
        }
    })
    .await;
    StatusCode::ACCEPTED
}

/// The fake APNs/FCM of the test container: accepts every push and lists
/// what it got at `GET /deliveries`.
pub fn fake_gateway() -> Router {
    type Log = Arc<Mutex<Vec<serde_json::Value>>>;
    let log: Log = Arc::default();
    async fn apns(
        State(log): State<Log>,
        axum::extract::Path(token): axum::extract::Path<String>,
        Json(body): Json<serde_json::Value>,
    ) -> StatusCode {
        lock(&log).push(serde_json::json!({"platform": "apns", "token": token, "body": body}));
        StatusCode::OK
    }
    async fn fcm(State(log): State<Log>, Json(body): Json<serde_json::Value>) -> StatusCode {
        let token = body["message"]["token"].clone();
        lock(&log).push(serde_json::json!({"platform": "fcm", "token": token, "body": body}));
        StatusCode::OK
    }
    async fn deliveries(State(log): State<Log>) -> Json<Vec<serde_json::Value>> {
        Json(lock(&log).clone())
    }
    Router::new()
        .route("/3/device/{token}", post(apns))
        .route("/v1/projects/kinolune/messages:send", post(fcm))
        .route("/deliveries", get(deliveries))
        .with_state(log)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    struct Nobody;
    impl Sender for Nobody {
        fn send(&self, _: &Device) -> Result<(), String> {
            Ok(())
        }
    }

    fn device(t: &str) -> Device {
        Device {
            platform: Platform::Fcm,
            token: t.into(),
        }
    }

    #[test]
    fn same_network_only_and_registrations_expire() {
        // Near the end of a key period.
        let now = Arc::new(AtomicU64::new(11 * KEY_PERIOD.as_secs() - 100));
        let clock: Clock = {
            let now = Arc::clone(&now);
            Arc::new(move || now.load(Ordering::Relaxed))
        };
        let relay = Relay::new(
            Arc::new(Nobody),
            Arc::new(StaticAccounts(HashSet::new())),
            false,
        )
        .with_clock(clock);
        let home: IpAddr = "203.0.113.7".parse().unwrap();
        let other: IpAddr = "198.51.100.9".parse().unwrap();
        relay.register_from(home, device("a"));
        relay.register_from(other, device("b"));
        assert_eq!(relay.targets_for(home), [device("a")]);
        // One announcement per network per period.
        assert!(relay.targets_for(home).is_empty());
        // The key rotates; yesterday's registration still matches.
        now.fetch_add(ANNOUNCE_EVERY.as_secs() + 200, Ordering::Relaxed);
        assert_eq!(relay.targets_for(home), [device("a")]);
        // After 24 h the registration is gone.
        now.fetch_add(REGISTRATION_TTL.as_secs(), Ordering::Relaxed);
        assert!(relay.targets_for(home).is_empty());
        assert_eq!(relay.device_count(), 0);
        // An IPv4-mapped IPv6 address is the same network.
        relay.register_from("::ffff:203.0.113.7".parse().unwrap(), device("c"));
        now.fetch_add(ANNOUNCE_EVERY.as_secs() + 1, Ordering::Relaxed);
        assert_eq!(relay.targets_for(home), [device("c")]);
    }
}
