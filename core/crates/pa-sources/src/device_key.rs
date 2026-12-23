// SPDX-License-Identifier: MPL-2.0
//! The device key of a cloud account (SUB-033, ADR-0217 §4) and the
//! credentials of a cloud round, shared by the Flutter app (`pa-frb`) and
//! the Apple TV app (`pa-ffi`, SYNC-023).
//!
//! Each device signed in to a Kinolune+ account has its own Ed25519 key
//! ([`pa_plus_token::DeviceKey`]). Its private half is kept in the secret
//! store of the core (`SecretKey::cloud_device_key`) and never leaves Rust:
//! the app gets the public key to register the device and the
//! `Kinolune-Proof` header of each request it signs.

use std::sync::{Arc, Mutex, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
pub use pa_plus_token::ProofRequest;
use pa_plus_token::proof::PROOF_HEADER;
use pa_plus_token::{DeviceKey, ProofError};
use pa_secrets::{SecretError, SecretKey, SecretStore, SecretString};
use pa_vfs::{ErrorKind, VfsError};

/// Why a device key call failed. Never contains key material.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceKeyError {
    /// `invalid_account`, `no_key` (prove before [`ensure`]), `corrupted`
    /// (the stored key is unreadable), `malformed` (method or path cannot be
    /// signed), `random`, or a secret store code (`unavailable`, `locked`,
    /// `timeout`, `failed`…).
    pub code: &'static str,
    /// For logs.
    pub message: String,
}

impl std::fmt::Display for DeviceKeyError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for DeviceKeyError {}

impl DeviceKeyError {
    fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

impl From<SecretError> for DeviceKeyError {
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

impl From<ProofError> for DeviceKeyError {
    fn from(e: ProofError) -> Self {
        let code = match e {
            ProofError::Random => "random",
            _ => "malformed",
        };
        Self::new(code, e.to_string())
    }
}

type Result<T> = std::result::Result<T, DeviceKeyError>;

/// The public side of this device's key.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceKeyInfo {
    /// Ed25519 public key, base64url without padding (`POST /v1/devices`).
    pub public_key: String,
    /// `cnf` thumbprint of the key (base64url SHA-256 of the public key).
    pub thumbprint: String,
    /// The key was made by this call (a new registration is needed).
    pub created: bool,
}

/// Name of the proof header (`kinolune-proof`).
pub const fn proof_header() -> &'static str {
    PROOF_HEADER
}

/// Serialises key creation: two first calls must not make two keys.
static KEY_LOCK: Mutex<()> = Mutex::new(());

/// Where the key of `account_id` is kept.
pub fn key_name(account_id: &str) -> Result<SecretKey> {
    Ok(SecretKey::cloud_device_key(account_id)?)
}

fn load(store: &dyn SecretStore, account_id: &str) -> Result<Option<DeviceKey>> {
    match store.get(&key_name(account_id)?)? {
        None => Ok(None),
        Some(secret) => DeviceKey::from_secret(secret.expose())
            .map(Some)
            .map_err(|_| DeviceKeyError::new("corrupted", "the stored device key is unreadable")),
    }
}

fn info(key: &DeviceKey, created: bool) -> DeviceKeyInfo {
    DeviceKeyInfo {
        public_key: B64.encode(key.public_key()),
        thumbprint: key.thumbprint(),
        created,
    }
}

/// The key of `account_id` on this device: the stored one, or a new one made
/// and stored now (`created`). An unreadable stored key is replaced.
pub fn ensure(store: &dyn SecretStore, account_id: &str) -> Result<DeviceKeyInfo> {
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

/// Replaces the key of `account_id` (the backend refused the old one:
/// `device_key_taken`).
pub fn rotate(store: &dyn SecretStore, account_id: &str) -> Result<DeviceKeyInfo> {
    let _guard = KEY_LOCK.lock().unwrap_or_else(PoisonError::into_inner);
    let key = DeviceKey::generate()?;
    store.set(&key_name(account_id)?, &SecretString::new(key.to_secret()))?;
    Ok(info(&key, true))
}

/// The `Kinolune-Proof` header of `request`, signed at `now_ms` with a fresh
/// nonce.
pub fn prove(
    store: &dyn SecretStore,
    account_id: &str,
    request: &ProofRequest<'_>,
    now_ms: i64,
) -> Result<String> {
    let key = load(store, account_id)?
        .ok_or_else(|| DeviceKeyError::new("no_key", "no device key for this account"))?;
    Ok(key.prove(request, now_ms)?)
}

/// Deletes the key of `account_id` (the account was deleted); returns whether
/// there was one.
pub fn forget(store: &dyn SecretStore, account_id: &str) -> Result<bool> {
    let _guard = KEY_LOCK.lock().unwrap_or_else(PoisonError::into_inner);
    Ok(store.delete(&key_name(account_id)?)?)
}

/// Unix time of this device, ms.
pub fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

/// Whether account tokens may go to `base_url`: HTTPS, or plain HTTP to this
/// very device (a local test backend). The same rule as
/// `HttpAccountBackend.isAllowedBase` in the Flutter app.
pub fn allowed_backend(base_url: &str) -> bool {
    if base_url.starts_with("https://") {
        return true;
    }
    let Some(rest) = base_url.strip_prefix("http://") else {
        return false;
    };
    let authority = rest.split('/').next().unwrap_or_default();
    ["127.0.0.1", "localhost", "[::1]"].iter().any(|host| {
        authority.strip_prefix(host).is_some_and(|port| {
            port.is_empty()
                || port
                    .strip_prefix(':')
                    .is_some_and(|p| p.parse::<u16>().is_ok())
        })
    })
}

/// The credentials of one cloud round: the service token from the app and
/// proofs by this device's key.
pub struct CloudAuth {
    pub store: Arc<dyn SecretStore>,
    pub account_id: String,
    pub token: String,
}

impl std::fmt::Debug for CloudAuth {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CloudAuth").finish_non_exhaustive()
    }
}

impl pa_cloud::kinolune::SyncAuth for CloudAuth {
    fn token(&self) -> std::result::Result<String, VfsError> {
        Ok(self.token.clone())
    }

    fn proof(
        &self,
        method: &str,
        path_query: &str,
        body: &[u8],
        token: &str,
    ) -> std::result::Result<String, VfsError> {
        let request = ProofRequest {
            method,
            path: path_query,
            body,
            token: Some(token),
        };
        prove(self.store.as_ref(), &self.account_id, &request, now_ms())
            .map_err(|_| VfsError::new(ErrorKind::AuthenticationFailed, "no device key"))
    }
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
        let first = ensure(&store, ACCOUNT).unwrap();
        assert!(first.created);
        let again = ensure(&store, ACCOUNT).unwrap();
        assert!(!again.created);
        assert_eq!(first.public_key, again.public_key);
        assert_eq!(first.thumbprint, again.thumbprint);
        // Stored under the pa-secrets key of the account, nothing else.
        assert_eq!(
            store.keys(),
            vec![SecretKey::cloud_device_key(ACCOUNT).unwrap()]
        );
        // Another account gets another key.
        let other = ensure(&store, "other-account").unwrap();
        assert_ne!(other.public_key, first.public_key);
    }

    #[test]
    fn proofs_verify_against_the_registered_key() {
        let store = MemoryStore::new();
        let key = ensure(&store, ACCOUNT).unwrap();
        let body = br#"{"public_key":"k"}"#;
        let header = prove(&store, ACCOUNT, &request(body, Some("session")), NOW).unwrap();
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
        let second = prove(&store, ACCOUNT, &request(body, Some("session")), NOW).unwrap();
        assert_ne!(header, second);
    }

    #[test]
    fn prove_without_a_key_or_with_a_bad_path_fails() {
        let store = MemoryStore::new();
        let e = prove(&store, ACCOUNT, &request(b"", None), NOW).unwrap_err();
        assert_eq!(e.code, "no_key");
        ensure(&store, ACCOUNT).unwrap();
        let bad = ProofRequest {
            method: "GET",
            path: "v1/no-leading-slash",
            body: b"",
            token: None,
        };
        assert_eq!(
            prove(&store, ACCOUNT, &bad, NOW).unwrap_err().code,
            "malformed"
        );
    }

    #[test]
    fn rotate_and_forget() {
        let store = MemoryStore::new();
        let first = ensure(&store, ACCOUNT).unwrap();
        let rotated = rotate(&store, ACCOUNT).unwrap();
        assert!(rotated.created);
        assert_ne!(first.public_key, rotated.public_key);
        assert_eq!(
            ensure(&store, ACCOUNT).unwrap().public_key,
            rotated.public_key
        );
        assert!(forget(&store, ACCOUNT).unwrap());
        assert!(!forget(&store, ACCOUNT).unwrap());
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
            prove(&store, ACCOUNT, &request(b"", None), NOW)
                .unwrap_err()
                .code,
            "corrupted"
        );
        assert!(ensure(&store, ACCOUNT).unwrap().created);
        prove(&store, ACCOUNT, &request(b"", None), NOW).unwrap();
    }

    #[test]
    fn invalid_account_ids_are_refused() {
        let store = MemoryStore::new();
        assert_eq!(
            ensure(&store, "with space").unwrap_err().code,
            "invalid_account"
        );
    }

    #[test]
    fn errors_never_carry_the_key() {
        let store = MemoryStore::new();
        ensure(&store, ACCOUNT).unwrap();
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
        let e = prove(&store, ACCOUNT, &bad, NOW).unwrap_err();
        assert!(!format!("{e:?}").contains(secret.expose()));
    }

    #[test]
    fn account_tokens_go_over_https_or_to_this_device_only() {
        for ok in [
            "https://api.example.org",
            "http://127.0.0.1:8650",
            "http://localhost:1",
            "http://[::1]:8650",
            "http://127.0.0.1",
        ] {
            assert!(allowed_backend(ok), "{ok}");
        }
        for bad in [
            "http://api.example.org",
            "http://127.0.0.1.example.org",
            "http://127.0.0.1:80@example.org",
            "http://localhost.example.org:80",
            "ftp://127.0.0.1",
            "",
        ] {
            assert!(!allowed_backend(bad), "{bad}");
        }
    }

    #[test]
    fn credentials_do_not_print_the_token() {
        let auth = CloudAuth {
            store: Arc::new(MemoryStore::new()),
            account_id: ACCOUNT.into(),
            token: "made-up-token".into(),
        };
        let text = format!("{auth:?}");
        assert!(!text.contains("made-up-token") && !text.contains(ACCOUNT));
    }
}
