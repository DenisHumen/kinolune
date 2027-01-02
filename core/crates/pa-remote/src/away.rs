// SPDX-License-Identifier: MPL-2.0
//! SRV-029 (ADR-0262): the server's side of access from outside the home,
//! switched from the owner's app, and the sign-in of the family's devices.
//!
//! - [`Client::remote_settings`] and [`Client::set_remote_settings`]: the
//!   settings of the server and who made them (administrators);
//! - [`Client::plus_relay_granted`] and [`Client::plus_relay_ended`]: the
//!   app of a subscriber says that our relay admits the server now, or not
//!   any more (any user);
//! - [`Client::with_device_sign_in`]: a client that signs in with the key
//!   of this device, without a password, where the account allows it
//!   ([`Client::set_family_devices`]).
//!
//! All of it is API 1.20: an older server answers `None` or an error that
//! leaves everything as it was.

use std::sync::Arc;
use std::time::Duration;

use reqwest::StatusCode;
use reqwest::header::{AUTHORIZATION, CONTENT_TYPE};
use serde::{Deserialize, Deserializer};

use crate::client::{read_json, status_error};
use crate::model::Tokens;
use crate::{Client, Error, Result};

/// After a sign-in with the device key that did not work, how long the
/// client does not try again.
pub(crate) const DEVICE_RETRY: Duration = Duration::from_secs(60);

/// Who made a setting of the server.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum SetBy {
    /// Its config file: read-only here.
    Config,
    /// The owner, in an app.
    Owner,
    /// Nobody.
    Default,
}

impl SetBy {
    /// `config`, `owner` or `default`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Config => "config",
            Self::Owner => "owner",
            Self::Default => "default",
        }
    }
}

impl<'de> Deserialize<'de> for SetBy {
    fn deserialize<D: Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        Ok(match String::deserialize(d)?.as_str() {
            "owner" => Self::Owner,
            "default" => Self::Default,
            // Something newer: do not touch it.
            _ => Self::Config,
        })
    }
}

/// `GET /api/v1/remote`.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct RemoteSettings {
    pub enabled: bool,
    pub enabled_from: SetBy,
    /// `none`, `builtin`, `custom` or `kinolune-plus`.
    pub relay: String,
    /// The owner's own relay with `custom`.
    #[serde(default)]
    pub relay_url: Option<String>,
    pub relay_from: SetBy,
    /// The server has a built-in relay to choose.
    #[serde(default)]
    pub builtin_available: bool,
    /// `off`, `waiting` (for an app with Kinolune+), `running` or `failed`.
    pub state: String,
    /// Why it did not start, for the log.
    #[serde(default)]
    pub error: Option<String>,
    /// The server's own address lets the internet in: without it a port
    /// forward or a DDNS address does not work.
    #[serde(default)]
    pub internet_clients: bool,
    /// Names of the accounts whose Kinolune+ keeps the server on our relay.
    #[serde(default)]
    pub plus_users: Vec<String>,
}

/// What a device gives to sign in with its key.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceProof {
    pub device_id: String,
    /// The device's own fresh nonce, hex.
    pub nonce: String,
    /// `pa_pairing::auth::AccountSignIn` over the server's challenge, the
    /// certificate and the account, hex.
    pub sig: String,
    /// The signed device list of the family, JSON: a server that has not
    /// heard of this device learns it from there.
    pub family: String,
}

/// What a server that wants a [`DeviceProof`] said, and where.
#[derive(Debug, Clone, Copy)]
pub struct DeviceAsk<'a> {
    /// Who the server says it is.
    pub server_id: &'a str,
    pub challenge: &'a str,
    /// Its signature over the challenge and its certificate
    /// (`pa_pairing::auth::prove_challenge`), hex.
    pub server_sig: &'a str,
    /// The certificate this client is really connected to, `sha256:<hex>`.
    pub fingerprint: &'a str,
    /// The account to sign in as.
    pub user: &'a str,
}

/// Signs a server's challenge with the key of this device. `None` when that
/// server is not in this device's family, or did not prove that the
/// certificate is its own: any server a person added can ask, and one of a
/// friend could pass on the challenge of the home server. Nothing, not even
/// the list of the family's devices, goes to such a one.
pub type DeviceProver = Arc<dyn Fn(&DeviceAsk<'_>) -> Option<DeviceProof> + Send + Sync>;

/// `POST /api/v1/auth/challenge`.
#[derive(Deserialize)]
struct Challenge {
    challenge: String,
    server_id: String,
    #[serde(default)]
    sig: Option<String>,
}

/// Whether the devices of the family sign in as an account without its
/// password ([`Client::family_devices`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FamilyDevices {
    pub allowed: bool,
    /// This session came from the password: it may change it.
    pub can_change: bool,
}

/// The part of `GET /api/v1/auth/me` for [`Client::family_devices`].
#[derive(Deserialize)]
struct Me {
    #[serde(default)]
    family_devices: Option<bool>,
    #[serde(default)]
    method: String,
}

/// The server did not sign this device in.
pub(crate) struct Refused {
    /// It is of a version that cannot do it at all.
    pub too_old: bool,
}

/// How a client signs in without a password.
#[derive(Clone)]
pub(crate) struct DeviceSignIn {
    pub user: String,
    pub prove: DeviceProver,
}

impl Client {
    /// The proof for `asked`. Only over a pinned certificate: behind a
    /// certificate of a public CA the server cannot tell which one the
    /// device sees, so the password is needed there.
    fn device_proof(
        &self,
        prove: &DeviceProver,
        asked: &Challenge,
        user: &str,
    ) -> Option<DeviceProof> {
        prove(&DeviceAsk {
            server_id: &asked.server_id,
            challenge: &asked.challenge,
            server_sig: asked.sig.as_deref()?,
            fingerprint: &self.pinned?.to_string(),
            user,
        })
    }

    /// Signs in as `user` with the key of this device when there is no
    /// session or it ended. The new refresh token goes to the sink of
    /// [`with_refresh_token`](Self::with_refresh_token) or
    /// [`with_sink`](Self::with_sink).
    #[must_use]
    pub fn with_device_sign_in(mut self, user: &str, prove: DeviceProver) -> Self {
        self.device = Some(DeviceSignIn {
            user: user.to_owned(),
            prove,
        });
        self
    }

    /// Whether the server and this device are in one device family (as the
    /// device sees it); `false` for a server too old to sign devices in.
    pub fn knows_device(&self, prove: &DeviceProver) -> Result<bool> {
        match self.post_open::<Challenge>("/api/v1/auth/challenge", String::new()) {
            Ok(c) => Ok(self.device_proof(prove, &c, "").is_some()),
            Err(Error::NotFound(_)) => Ok(false),
            Err(e) => Err(e),
        }
    }

    /// Tokens by the key of this device. `Ok(Err(_))`: not in the server's
    /// family, the account does not allow it, or an older server; the
    /// password is needed then.
    pub(crate) fn device_tokens(
        &self,
        sign_in: &DeviceSignIn,
    ) -> Result<std::result::Result<Tokens, Refused>> {
        let refused = |e: &Error| {
            matches!(
                e,
                Error::Unauthorized(_)
                    | Error::Forbidden(_)
                    | Error::NotFound(_)
                    | Error::Status(400 | 405 | 422, _)
            )
        };
        let asked: Challenge = match self.post_open("/api/v1/auth/challenge", String::new()) {
            Err(e) if refused(&e) => return Ok(Err(Refused { too_old: true })),
            other => other?,
        };
        // A server that signs devices in proves its certificate first.
        let too_old = asked.sig.is_none() && self.pinned.is_some();
        let Some(proof) = self.device_proof(&sign_in.prove, &asked, &sign_in.user) else {
            return Ok(Err(Refused { too_old }));
        };
        let body = serde_json::json!({
            "device_id": proof.device_id,
            "nonce": proof.nonce,
            "challenge": asked.challenge,
            "sig": proof.sig,
            "family": proof.family,
            "user": sign_in.user,
        });
        match self.post_open("/api/v1/auth/device", body.to_string()) {
            Err(e) if refused(&e) => Ok(Err(Refused { too_old })),
            other => other.map(Ok),
        }
    }

    /// Binds the session to this device, so that a device taken off the
    /// server's family loses the films at once too (BUG-638): the password
    /// is typed before the device is in the family. Best effort; `access` is
    /// the token in use. `now`: also right after a try that did not work.
    pub(crate) fn bind_to_device(&self, access: &str, now: bool) {
        let Some(device) = self.device.as_ref().filter(|_| self.may_bind(now)) else {
            return;
        };
        let Ok(asked) = self.post_open::<Challenge>("/api/v1/auth/challenge", String::new()) else {
            return;
        };
        let Some(proof) = self.device_proof(&device.prove, &asked, &device.user) else {
            return;
        };
        let body = serde_json::json!({
            "device_id": proof.device_id,
            "nonce": proof.nonce,
            "challenge": asked.challenge,
            "sig": proof.sig,
            "family": proof.family,
            "user": device.user,
        });
        let sent = self
            .http
            .put(self.url("/api/v1/auth/session/device"))
            .header(CONTENT_TYPE, "application/json")
            .header(AUTHORIZATION, format!("Bearer {access}"))
            .body(body.to_string())
            .send();
        // 404, 405: a server before API 1.29 cannot do it.
        if let Ok(r) = sent
            && matches!(r.status().as_u16(), 200..=299 | 404 | 405)
        {
            self.bind_done();
        }
    }

    /// Lets the devices of the device family sign in as the signed-in user
    /// without the password, or stops it. The session must come from the
    /// password. `false`: the server is too old for it.
    ///
    /// # Errors
    ///
    /// [`Error::Forbidden`] for a session without the password.
    pub fn set_family_devices(&self, allowed: bool) -> Result<bool> {
        if let Some(access) = self.access() {
            self.bind_to_device(&access, true);
        }
        let url = self.url("/api/v1/auth/family-devices");
        let body = serde_json::json!({ "allowed": allowed }).to_string();
        let response = self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?;
        done(response)
    }

    /// Whether the family's devices sign in as the signed-in user without
    /// the password, and whether this session may change it. `None`: the
    /// server is too old for it.
    pub fn family_devices(&self) -> Result<Option<FamilyDevices>> {
        let me: Me = self.get_json("/api/v1/auth/me")?;
        Ok(me.family_devices.map(|allowed| FamilyDevices {
            allowed,
            can_change: me.method == "password",
        }))
    }

    /// What Kinolune OS wants its owner to know, the newest first; empty for
    /// a server that has nothing to tell or is too old.
    ///
    /// # Errors
    ///
    /// [`Error::Forbidden`] for anybody but an administrator.
    pub fn system_notices(&self) -> Result<Vec<crate::admin::SystemNotice>> {
        #[derive(Deserialize)]
        struct List {
            notices: Vec<crate::admin::SystemNotice>,
        }
        match self.get_json::<List>("/api/v1/system/notices") {
            Ok(list) => Ok(list.notices),
            Err(Error::NotFound(_)) => Ok(Vec::new()),
            Err(e) => Err(e),
        }
    }

    /// Access from outside the home as the server has it; `None` for a
    /// server that cannot be switched from an app yet. For its owner.
    ///
    /// # Errors
    ///
    /// [`Error::Forbidden`] for anybody else.
    pub fn remote_settings(&self) -> Result<Option<RemoteSettings>> {
        match self.get_json("/api/v1/remote") {
            Ok(s) => Ok(Some(s)),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Switches access from outside the home on the server; `None` stays as
    /// it is. `relay`: `none`, `builtin`, `kinolune-plus`, a URL, or `auto`
    /// to take the choice back.
    ///
    /// # Errors
    ///
    /// `Status(409)`: the config file of the server says otherwise;
    /// `Status(400)`: not a relay it can use; [`Error::Forbidden`] for
    /// anybody but the owner.
    pub fn set_remote_settings(
        &self,
        enabled: Option<bool>,
        relay: Option<&str>,
    ) -> Result<Option<RemoteSettings>> {
        let mut body = serde_json::Map::new();
        if let Some(on) = enabled {
            body.insert("enabled".into(), on.into());
        }
        if let Some(relay) = relay {
            body.insert("relay".into(), relay.into());
        }
        let body = serde_json::Value::Object(body).to_string();
        let url = self.url("/api/v1/remote");
        let response = self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?;
        match read_json(response) {
            Ok(s) => Ok(Some(s)),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Our relay admits the server now: one that waited connects to it.
    /// `false`: the server is too old, or does not use our relay.
    pub fn plus_relay_granted(&self) -> Result<bool> {
        let url = self.url("/api/v1/remote/plus");
        done(self.send(&|h| h.post(&url))?)
    }

    /// This user has no Kinolune+ any more: the server leaves our relay
    /// unless another user of it has. `false`: the server is too old.
    pub fn plus_relay_ended(&self) -> Result<bool> {
        let url = self.url("/api/v1/remote/plus");
        done(self.send(&|h| h.delete(&url))?)
    }
}

/// `false` for "no such route" and "not now" (409).
fn done(response: reqwest::blocking::Response) -> Result<bool> {
    match response.status() {
        s if s.is_success() => Ok(true),
        StatusCode::NOT_FOUND | StatusCode::METHOD_NOT_ALLOWED | StatusCode::CONFLICT => Ok(false),
        _ => Err(status_error(response)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_unknown_setter_is_left_alone() {
        let json = r#"{"enabled":false,"enabled_from":"default","relay":"kinolune-plus",
            "relay_from":"policy","state":"off"}"#;
        let s: RemoteSettings = serde_json::from_str(json).unwrap();
        assert_eq!(s.enabled_from, SetBy::Default);
        assert_eq!(s.relay_from, SetBy::Config);
        assert!(!s.internet_clients);
    }
}
