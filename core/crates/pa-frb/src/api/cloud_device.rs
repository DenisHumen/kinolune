// SPDX-License-Identifier: MPL-2.0
//! The device key of a cloud account (SUB-033, ADR-0217 §4) for Dart.
//!
//! Each device signed in to a Kinolune+ account has its own Ed25519 key
//! ([`pa_plus_token::DeviceKey`]). Its private half is kept in the secret
//! store of the core (`pa-secrets`, key `SecretKey::cloud_device_key`: the
//! Android Keystore, the Keychain, the OS keychain on desktops) and never
//! leaves Rust: Dart gets the public key to register the device and the
//! `Kinolune-Proof` header of each request it signs.
//!
//! None of the functions here is `#[frb(sync)]`: the platform secret store
//! answers through a Dart callback (see `secrets`).

use flutter_rust_bridge::frb;
use pa_secrets::SecretStore;
use pa_sources::device_key::{self, DeviceKeyError, DeviceKeyInfo, ProofRequest};

/// Error of a device key call; Dart receives it as an exception. Never
/// contains key material.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CloudDeviceError {
    /// `invalid_account`, `no_key` (prove before [`cloud_device_key_ensure`]),
    /// `corrupted` (the stored key is unreadable), `malformed` (method or
    /// path cannot be signed), `random`, or a secret store code
    /// (`unavailable`, `locked`, `timeout`, `failed`…).
    pub code: String,
    /// Human-readable message for logs.
    pub message: String,
}

impl From<DeviceKeyError> for CloudDeviceError {
    fn from(e: DeviceKeyError) -> Self {
        Self {
            code: e.code.into(),
            message: e.message,
        }
    }
}

impl From<crate::api::secrets::SecretsError> for CloudDeviceError {
    fn from(e: crate::api::secrets::SecretsError) -> Self {
        Self {
            code: e.code,
            message: e.message,
        }
    }
}

type DeviceResult<T> = std::result::Result<T, CloudDeviceError>;

/// The public side of this device's key.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CloudDeviceKeyInfo {
    /// Ed25519 public key, base64url without padding (`POST /v1/devices`).
    pub public_key: String,
    /// `cnf` thumbprint of the key (base64url SHA-256 of the public key).
    pub thumbprint: String,
    /// The key was made by this call (a new registration is needed).
    pub created: bool,
}

/// Name of the proof header (`kinolune-proof`).
#[frb(sync)]
pub fn cloud_device_proof_header() -> String {
    device_key::proof_header().to_owned()
}

impl From<DeviceKeyInfo> for CloudDeviceKeyInfo {
    fn from(i: DeviceKeyInfo) -> Self {
        Self {
            public_key: i.public_key,
            thumbprint: i.thumbprint,
            created: i.created,
        }
    }
}

/// This device's node for our relay (SUB-011): derived from the account's
/// device key, so it is known before any connection and changes with a
/// rotation of the key. `None` before the key exists.
pub(crate) fn relay_node_key_in(
    store: &dyn SecretStore,
    account_id: &str,
) -> DeviceResult<Option<pa_iroh::NodeKey>> {
    Ok(store
        .get(&device_key::key_name(account_id)?)
        .map_err(DeviceKeyError::from)?
        .map(|secret| pa_iroh::NodeKey::derive(secret.expose().as_bytes(), RELAY_NODE_CONTEXT)))
}

/// HKDF context of [`relay_node_key_in`].
const RELAY_NODE_CONTEXT: &str = "kinolune relay endpoint v1";

/// The device key of `account_id` on this device: the stored one, or a new
/// one made and stored now (`created`). An unreadable stored key is
/// replaced.
pub fn cloud_device_key_ensure(account_id: String) -> DeviceResult<CloudDeviceKeyInfo> {
    Ok(device_key::ensure(crate::api::secrets::store()?.as_ref(), &account_id)?.into())
}

/// Replaces the device key of `account_id` with a new one (the backend
/// refused the old one: `device_key_taken`).
pub fn cloud_device_key_rotate(account_id: String) -> DeviceResult<CloudDeviceKeyInfo> {
    Ok(device_key::rotate(crate::api::secrets::store()?.as_ref(), &account_id)?.into())
}

/// The `Kinolune-Proof` header for one request: `method`, `path` with the
/// query exactly as sent (starting with `/`), the raw `body`, and the
/// bearer `token` the request carries. Signed now with a fresh nonce.
pub fn cloud_device_prove(
    account_id: String,
    method: String,
    path: String,
    body: Vec<u8>,
    token: Option<String>,
) -> DeviceResult<String> {
    let request = ProofRequest {
        method: &method,
        path: &path,
        body: &body,
        token: token.as_deref(),
    };
    Ok(device_key::prove(
        crate::api::secrets::store()?.as_ref(),
        &account_id,
        &request,
        device_key::now_ms(),
    )?)
}

/// Deletes the device key of `account_id` (the account was deleted);
/// returns whether there was one.
pub fn cloud_device_key_forget(account_id: String) -> DeviceResult<bool> {
    Ok(device_key::forget(
        crate::api::secrets::store()?.as_ref(),
        &account_id,
    )?)
}
