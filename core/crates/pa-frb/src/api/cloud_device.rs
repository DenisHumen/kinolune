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

use std::sync::{Mutex, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use flutter_rust_bridge::frb;
use pa_plus_token::proof::PROOF_HEADER;
use pa_plus_token::{DeviceKey, ProofError, ProofRequest};
use pa_secrets::{SecretError, SecretKey, SecretStore, SecretString};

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

impl CloudDeviceError {
    fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }
}

impl From<SecretError> for CloudDeviceError {
    fn from(e: SecretError) -> Self {
        let code = match &e {
            SecretError::InvalidKey(_) => "invalid_account",
            SecretError::Unavailable(_) => "unavailable",
            SecretError::Locked(_) => "locked",
            SecretError::Timeout(_) => "timeout",
            _ => "failed",
        };
        Self::new(code, e.to_string())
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

impl From<ProofError> for CloudDeviceError {
    fn from(e: ProofError) -> Self {
        let code = match e {
            ProofError::Random => "random",
            _ => "malformed",
        };
        Self::new(code, e.to_string())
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
    PROOF_HEADER.to_owned()
}

/// Serialises key creation: two first calls must not make two keys.
static KEY_LOCK: Mutex<()> = Mutex::new(());

fn key_name(account_id: &str) -> DeviceResult<SecretKey> {
    Ok(SecretKey::cloud_device_key(account_id)?)
}

fn load(store: &dyn SecretStore, account_id: &str) -> DeviceResult<Option<DeviceKey>> {
    match store.get(&key_name(account_id)?)? {
        None => Ok(None),
        Some(secret) => DeviceKey::from_secret(secret.expose())
            .map(Some)
            .map_err(|_| CloudDeviceError::new("corrupted", "the stored device key is unreadable")),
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
        .get(&key_name(account_id)?)?
        .map(|secret| pa_iroh::NodeKey::derive(secret.expose().as_bytes(), RELAY_NODE_CONTEXT)))
}

/// HKDF context of [`relay_node_key_in`].
const RELAY_NODE_CONTEXT: &str = "kinolune relay endpoint v1";

fn info(key: &DeviceKey, created: bool) -> CloudDeviceKeyInfo {
    CloudDeviceKeyInfo {
        public_key: B64.encode(key.public_key()),
        thumbprint: key.thumbprint(),
        created,
    }
}

pub(crate) fn ensure_in(
    store: &dyn SecretStore,
    account_id: &str,
) -> DeviceResult<CloudDeviceKeyInfo> {
    let _guard = KEY_LOCK.lock().unwrap_or_else(PoisonError::into_inner);
    // An unreadable key is replaced: the backend never accepts it again
    // anyway, and the new one is registered as a new device.
    match load(store, account_id) {
        Ok(Some(key)) => return Ok(info(&key, false)),
        Ok(None) => {}
        Err(e) if e.code == "corrupted" => {}
        Err(e) => return Err(e),
    }
    let key = DeviceKey::generate()?;
    store.set(&key_name(account_id)?, &SecretString::new(key.to_secret()))?;
    Ok(info(&key, true))
}

pub(crate) fn rotate_in(
    store: &dyn SecretStore,
    account_id: &str,
) -> DeviceResult<CloudDeviceKeyInfo> {
    let _guard = KEY_LOCK.lock().unwrap_or_else(PoisonError::into_inner);
    let key = DeviceKey::generate()?;
    store.set(&key_name(account_id)?, &SecretString::new(key.to_secret()))?;
    Ok(info(&key, true))
}

pub(crate) fn prove_in(
    store: &dyn SecretStore,
    account_id: &str,
    request: &ProofRequest<'_>,
    now_ms: i64,
) -> DeviceResult<String> {
    let key = load(store, account_id)?
        .ok_or_else(|| CloudDeviceError::new("no_key", "no device key for this account"))?;
    Ok(key.prove(request, now_ms)?)
}

pub(crate) fn forget_in(store: &dyn SecretStore, account_id: &str) -> DeviceResult<bool> {
    let _guard = KEY_LOCK.lock().unwrap_or_else(PoisonError::into_inner);
    Ok(store.delete(&key_name(account_id)?)?)
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

/// The device key of `account_id` on this device: the stored one, or a new
/// one made and stored now (`created`). An unreadable stored key is
/// replaced.
pub fn cloud_device_key_ensure(account_id: String) -> DeviceResult<CloudDeviceKeyInfo> {
    ensure_in(crate::api::secrets::store()?.as_ref(), &account_id)
}

/// Replaces the device key of `account_id` with a new one (the backend
/// refused the old one: `device_key_taken`).
pub fn cloud_device_key_rotate(account_id: String) -> DeviceResult<CloudDeviceKeyInfo> {
    rotate_in(crate::api::secrets::store()?.as_ref(), &account_id)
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
    prove_in(
        crate::api::secrets::store()?.as_ref(),
        &account_id,
        &request,
        now_ms(),
    )
}

/// Deletes the device key of `account_id` (the account was deleted);
/// returns whether there was one.
pub fn cloud_device_key_forget(account_id: String) -> DeviceResult<bool> {
    forget_in(crate::api::secrets::store()?.as_ref(), &account_id)
}

#[cfg(test)]
mod tests {
    use pa_plus_token::proof::verify_proof;
    use pa_secrets::MemoryStore;

    use super::*;

    const ACCOUNT: &str = "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b";
    const NOW: i64 = 1_800_000_000_000;

    fn request<'a>(body: &'a [u8], token: Option<&'a str>) -> ProofRequest<'a> {
        ProofRequest {
            method: "post",
            path: "/v1/devices?x=1",
            body,
            token,
        }
    }

    #[test]
    fn ensure_makes_one_key_and_keeps_it() {
        let store = MemoryStore::new();
        let first = ensure_in(&store, ACCOUNT).unwrap();
        assert!(first.created);
        let again = ensure_in(&store, ACCOUNT).unwrap();
        assert!(!again.created);
        assert_eq!(first.public_key, again.public_key);
        assert_eq!(first.thumbprint, again.thumbprint);
        // Stored under the pa-secrets key of the account, nothing else.
        assert_eq!(
            store.keys(),
            vec![SecretKey::cloud_device_key(ACCOUNT).unwrap()]
        );
        // Another account gets another key.
        let other = ensure_in(&store, "other-account").unwrap();
        assert_ne!(other.public_key, first.public_key);
    }

    #[test]
    fn proofs_verify_against_the_registered_key() {
        let store = MemoryStore::new();
        let key = ensure_in(&store, ACCOUNT).unwrap();
        let body = br#"{"public_key":"k"}"#;
        let header = prove_in(&store, ACCOUNT, &request(body, Some("session")), NOW).unwrap();
        let v = verify_proof(
            &header,
            &request(body, Some("session")),
            NOW,
            Some(&key.thumbprint),
        )
        .unwrap();
        assert_eq!(B64.encode(v.public_key), key.public_key);
        // Bound to the body and the token.
        assert!(verify_proof(&header, &request(b"{}", Some("session")), NOW, None).is_err());
        assert!(verify_proof(&header, &request(body, Some("other")), NOW, None).is_err());
        // Each proof has its own nonce.
        let second = prove_in(&store, ACCOUNT, &request(body, Some("session")), NOW).unwrap();
        assert_ne!(header, second);
    }

    #[test]
    fn prove_without_a_key_or_with_a_bad_path_fails() {
        let store = MemoryStore::new();
        let e = prove_in(&store, ACCOUNT, &request(b"", None), NOW).unwrap_err();
        assert_eq!(e.code, "no_key");
        ensure_in(&store, ACCOUNT).unwrap();
        let bad = ProofRequest {
            method: "GET",
            path: "v1/no-leading-slash",
            body: b"",
            token: None,
        };
        assert_eq!(
            prove_in(&store, ACCOUNT, &bad, NOW).unwrap_err().code,
            "malformed"
        );
    }

    #[test]
    fn rotate_and_forget() {
        let store = MemoryStore::new();
        let first = ensure_in(&store, ACCOUNT).unwrap();
        let rotated = rotate_in(&store, ACCOUNT).unwrap();
        assert!(rotated.created);
        assert_ne!(first.public_key, rotated.public_key);
        assert_eq!(
            ensure_in(&store, ACCOUNT).unwrap().public_key,
            rotated.public_key
        );
        assert!(forget_in(&store, ACCOUNT).unwrap());
        assert!(!forget_in(&store, ACCOUNT).unwrap());
        assert!(store.keys().is_empty());
    }

    #[test]
    fn an_unreadable_key_is_replaced() {
        let store = MemoryStore::new();
        store
            .set(
                &SecretKey::cloud_device_key(ACCOUNT).unwrap(),
                &SecretString::new("not a key"),
            )
            .unwrap();
        assert_eq!(
            prove_in(&store, ACCOUNT, &request(b"", None), NOW)
                .unwrap_err()
                .code,
            "corrupted"
        );
        assert!(ensure_in(&store, ACCOUNT).unwrap().created);
        prove_in(&store, ACCOUNT, &request(b"", None), NOW).unwrap();
    }

    #[test]
    fn invalid_account_ids_are_refused() {
        let store = MemoryStore::new();
        assert_eq!(
            ensure_in(&store, "with space").unwrap_err().code,
            "invalid_account"
        );
    }

    #[test]
    fn errors_never_carry_the_key() {
        let store = MemoryStore::new();
        ensure_in(&store, ACCOUNT).unwrap();
        let secret = store
            .get(&SecretKey::cloud_device_key(ACCOUNT).unwrap())
            .unwrap()
            .unwrap();
        let bad = ProofRequest {
            method: "G E T",
            path: "/",
            body: b"",
            token: None,
        };
        let e = prove_in(&store, ACCOUNT, &bad, NOW).unwrap_err();
        assert!(!format!("{e:?}").contains(secret.expose()));
    }
}
