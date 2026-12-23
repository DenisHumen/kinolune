// SPDX-License-Identifier: MPL-2.0
//! The device key of a cloud account (SUB-033, ADR-0217 §4) for the Apple TV
//! app (SYNC-023): the same key and proofs as `cloud_device` of `pa-frb`.
//! The private half stays in the secret store of the core.

use pa_sources::device_key::{self, DeviceKeyError, DeviceKeyInfo, ProofRequest};

/// Why a device key call failed. Never contains key material.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum CloudDeviceError {
    /// `reason`: `no_key`, `invalid_account`, `corrupted`, `malformed`,
    /// `random`, or a secret store code (`unavailable`, `locked`…).
    #[error("{reason}: {details}")]
    Failed { reason: String, details: String },
}

impl From<DeviceKeyError> for CloudDeviceError {
    fn from(e: DeviceKeyError) -> Self {
        Self::Failed {
            reason: e.code.into(),
            details: e.message,
        }
    }
}

type Result<T> = std::result::Result<T, CloudDeviceError>;

fn store() -> Result<std::sync::Arc<dyn pa_secrets::SecretStore>> {
    crate::secrets::store().map_err(|e| CloudDeviceError::Failed {
        reason: "unavailable".into(),
        details: e.to_string(),
    })
}

/// The public side of this device's key.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CloudDeviceKey {
    /// Ed25519 public key, base64url without padding (`POST /v1/devices`).
    pub public_key: String,
    /// Its thumbprint (base64url SHA-256).
    pub thumbprint: String,
    /// The key was made just now: it still has to be registered.
    pub created: bool,
}

impl From<DeviceKeyInfo> for CloudDeviceKey {
    fn from(i: DeviceKeyInfo) -> Self {
        Self {
            public_key: i.public_key,
            thumbprint: i.thumbprint,
            created: i.created,
        }
    }
}

/// The key of `account_id` on this device, made and stored on first use.
#[uniffi::export]
pub fn cloud_device_key(account_id: String) -> Result<CloudDeviceKey> {
    Ok(device_key::ensure(store()?.as_ref(), &account_id)?.into())
}

/// A new key for `account_id` (the backend will not take the old one).
#[uniffi::export]
pub fn cloud_device_key_rotate(account_id: String) -> Result<CloudDeviceKey> {
    Ok(device_key::rotate(store()?.as_ref(), &account_id)?.into())
}

/// The `Kinolune-Proof` header of one request: `method`, `path` with the
/// query exactly as sent, the raw `body` and the bearer `token` it carries.
#[uniffi::export]
pub fn cloud_device_prove(
    account_id: String,
    method: String,
    path: String,
    body: Vec<u8>,
    token: Option<String>,
) -> Result<String> {
    let request = ProofRequest {
        method: &method,
        path: &path,
        body: &body,
        token: token.as_deref(),
    };
    let now = device_key::now_ms();
    Ok(device_key::prove(
        store()?.as_ref(),
        &account_id,
        &request,
        now,
    )?)
}
