// SPDX-License-Identifier: MPL-2.0
//! The push relay seam (Kinolune+, off; SRV-023, ADR-NNNN).
//!
//! The relay is a small service of ours: a device registers its push token
//! (APNs/FCM), the relay keys it by a *network fingerprint* (a keyed hash
//! of the public IP it connects from, rotated daily; the IP is not kept)
//! for 24 hours. A fresh server says "I appeared" from the same network,
//! with no body, and the relay pushes `{"kind":"server.new"}` to the
//! devices with the same fingerprint. The push carries no server data:
//! behind CGNAT the neighbours share the IP, so the app looks for the
//! server over mDNS first and shows nothing if it is not on its own LAN.
//!
//! Needs our backend, so it is Kinolune+ only: [`RelayGate`] lets a device
//! talk to the relay only if `Entitlements` allows [`Feature::Push`] and
//! the user did not turn it off. Until accounts exist `Entitlements` is
//! `LocalFree` and nothing reaches the network. Real pushes also need the
//! owner's Apple Developer (APNs) and Firebase (FCM) accounts; the
//! prototype relay runs only in a test container with fake APNs/FCM
//! (`tools/crates/push-relay`).

use std::sync::Arc;
use std::time::Duration;

use pa_runtime::{Entitlements, Feature};
use serde::{Deserialize, Serialize};

/// The `kind` of the push that says "a new server appeared".
pub const PUSH_NEW_SERVER: &str = "server.new";

/// Which push service a token belongs to.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PushPlatform {
    /// Apple Push Notification service (iPhone, iPad, Apple TV, Mac).
    Apns,
    /// Firebase Cloud Messaging (Android).
    Fcm,
}

/// A device's push token.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeviceToken {
    /// Its push service.
    pub platform: PushPlatform,
    /// The token the platform gave the app.
    pub token: String,
}

/// Relay failure.
#[derive(Debug, thiserror::Error)]
pub enum RelayError {
    /// No relay (the default).
    #[error("the push relay is off")]
    Off,
    /// The relay answered with an error status.
    #[error("push relay: HTTP {0}")]
    Status(u16),
    /// Network or protocol failure.
    #[error("push relay: {0}")]
    Transport(String),
}

/// What talks to the relay.
pub trait PushRelay: Send + Sync {
    /// Registers (or refreshes, for 24 h) this device's token.
    fn register(&self, device: &DeviceToken) -> Result<(), RelayError>;
    /// Removes this device's token.
    fn unregister(&self, device: &DeviceToken) -> Result<(), RelayError>;
    /// A fresh server: "I appeared on this network" (no body).
    fn announce_new_server(&self) -> Result<(), RelayError>;
}

/// No relay: every call fails with [`RelayError::Off`].
#[derive(Debug, Clone, Copy, Default)]
pub struct DisabledRelay;

impl PushRelay for DisabledRelay {
    fn register(&self, _device: &DeviceToken) -> Result<(), RelayError> {
        Err(RelayError::Off)
    }
    fn unregister(&self, _device: &DeviceToken) -> Result<(), RelayError> {
        Err(RelayError::Off)
    }
    fn announce_new_server(&self) -> Result<(), RelayError> {
        Err(RelayError::Off)
    }
}

/// HTTP client of the relay prototype (`tools/crates/push-relay`).
pub struct HttpRelay {
    base: String,
    account: Option<String>,
    agent: ureq::Agent,
}

impl HttpRelay {
    /// Relay at `base` (`https://relay.example`); `account`: the Kinolune+
    /// account token for device calls (a fresh server has none).
    pub fn new(base: &str, account: Option<String>) -> Self {
        let agent = ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(10)))
            .http_status_as_error(false)
            .build()
            .new_agent();
        Self {
            base: base.trim_end_matches('/').to_owned(),
            account,
            agent,
        }
    }

    fn post(&self, path: &str, body: Option<&DeviceToken>) -> Result<(), RelayError> {
        let mut req = self.agent.post(format!("{}{path}", self.base));
        if let Some(account) = &self.account {
            req = req.header("authorization", format!("Bearer {account}"));
        }
        let res = match body {
            Some(body) => {
                let json = serde_json::to_string(body)
                    .map_err(|e| RelayError::Transport(e.to_string()))?;
                req.header("content-type", "application/json").send(json)
            }
            None => req.send_empty(),
        }
        .map_err(|e| RelayError::Transport(e.to_string()))?;
        let status = res.status().as_u16();
        if (200..300).contains(&status) {
            Ok(())
        } else {
            Err(RelayError::Status(status))
        }
    }
}

impl PushRelay for HttpRelay {
    fn register(&self, device: &DeviceToken) -> Result<(), RelayError> {
        self.post("/v1/devices", Some(device))
    }
    fn unregister(&self, device: &DeviceToken) -> Result<(), RelayError> {
        self.post("/v1/devices/remove", Some(device))
    }
    fn announce_new_server(&self) -> Result<(), RelayError> {
        self.post("/v1/servers/announce", None)
    }
}

/// The only way a device reaches the relay: asks `Entitlements` and the
/// user's setting first.
pub struct RelayGate {
    entitlements: Arc<dyn Entitlements>,
    relay: Arc<dyn PushRelay>,
    enabled: bool,
}

impl RelayGate {
    /// `enabled`: the user's "new servers by push" setting.
    pub fn new(
        entitlements: Arc<dyn Entitlements>,
        relay: Arc<dyn PushRelay>,
        enabled: bool,
    ) -> Self {
        Self {
            entitlements,
            relay,
            enabled,
        }
    }

    /// The defaults: `LocalFree`, no relay.
    pub fn local() -> Self {
        Self::new(
            Arc::new(pa_runtime::LocalFree),
            Arc::new(DisabledRelay),
            true,
        )
    }

    /// True if the relay may be used now.
    pub fn open(&self) -> bool {
        self.enabled && self.entitlements.allows(Feature::Push)
    }

    /// Registers the token if allowed; `Ok(false)` when the gate is shut
    /// (nothing was sent).
    pub fn register(&self, device: &DeviceToken) -> Result<bool, RelayError> {
        if !self.open() {
            return Ok(false);
        }
        self.relay.register(device).map(|()| true)
    }

    /// Removes the token. Always tries when there is a relay: turning the
    /// setting off or losing the subscription must not leave it registered.
    pub fn unregister(&self, device: &DeviceToken) -> Result<(), RelayError> {
        match self.relay.unregister(device) {
            Err(RelayError::Off) => Ok(()),
            other => other,
        }
    }
}

/// A push payload the app received.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct PushPayload {
    /// [`PUSH_NEW_SERVER`] or a future kind.
    pub kind: String,
}

impl PushPayload {
    /// True for "a new server appeared": verify over mDNS before showing
    /// anything.
    pub fn is_new_server(&self) -> bool {
        self.kind == PUSH_NEW_SERVER
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    #[derive(Default)]
    struct Counting(Mutex<Vec<&'static str>>);

    impl PushRelay for Counting {
        fn register(&self, _: &DeviceToken) -> Result<(), RelayError> {
            self.0.lock().unwrap().push("register");
            Ok(())
        }
        fn unregister(&self, _: &DeviceToken) -> Result<(), RelayError> {
            self.0.lock().unwrap().push("unregister");
            Ok(())
        }
        fn announce_new_server(&self) -> Result<(), RelayError> {
            self.0.lock().unwrap().push("announce");
            Ok(())
        }
    }

    struct Subscribed;

    impl Entitlements for Subscribed {
        fn allows(&self, feature: Feature) -> bool {
            feature == Feature::Push
        }
    }

    fn token() -> DeviceToken {
        DeviceToken {
            platform: PushPlatform::Fcm,
            token: "t".into(),
        }
    }

    #[test]
    fn without_subscription_or_with_the_setting_off_the_relay_is_not_called() {
        let relay = Arc::new(Counting::default());
        let free = RelayGate::new(Arc::new(pa_runtime::LocalFree), relay.clone(), true);
        assert!(!free.open());
        assert!(!free.register(&token()).unwrap());
        let off = RelayGate::new(Arc::new(Subscribed), relay.clone(), false);
        assert!(!off.open());
        assert!(!off.register(&token()).unwrap());
        assert!(relay.0.lock().unwrap().is_empty());

        let on = RelayGate::new(Arc::new(Subscribed), relay.clone(), true);
        assert!(on.register(&token()).unwrap());
        assert_eq!(*relay.0.lock().unwrap(), ["register"]);
    }

    #[test]
    fn the_default_gate_is_shut_and_unregister_is_quiet() {
        let gate = RelayGate::local();
        assert!(!gate.open());
        assert!(!gate.register(&token()).unwrap());
        gate.unregister(&token()).unwrap();
        assert!(matches!(
            DisabledRelay.announce_new_server(),
            Err(RelayError::Off)
        ));
    }

    #[test]
    fn payloads() {
        let p: PushPayload = serde_json::from_str(r#"{"kind":"server.new"}"#).unwrap();
        assert!(p.is_new_server());
        let p: PushPayload = serde_json::from_str(r#"{"kind":"other","x":1}"#).unwrap();
        assert!(!p.is_new_server());
        assert_eq!(
            serde_json::to_string(&token()).unwrap(),
            r#"{"platform":"fcm","token":"t"}"#
        );
    }
}
