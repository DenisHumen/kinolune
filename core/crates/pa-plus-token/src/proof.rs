// SPDX-License-Identifier: MPL-2.0
//! Device key of a cloud account and request proofs (ADR-0217 §4, in the
//! spirit of DPoP, RFC 9449).
//!
//! Every device signed in to a cloud account has its own Ed25519 key. The
//! private half stays in the device's secret store (`pa-secrets`, key
//! `SecretKey::cloud_device_key`); the backend knows the public half and
//! puts its [`thumbprint`] into the `cnf` claim of service tokens. Each
//! request to a paid service carries a proof header signed by that key, so
//! a stolen token alone is useless.
//!
//! This is a separate key, not the family key of the LAN (ADR-0026): the
//! cloud account is not tied to the family.
//!
//! Proof header (ASCII):
//!
//! ```text
//! kp1.<base64url(public key)>.<ts_ms>.<nonce>.<base64url(signature)>
//! ```
//!
//! The signature covers, separated by `\n`: `kp1`, the method (upper case),
//! the path with query, base64url SHA-256 of the body, base64url SHA-256 of
//! the bearer token (or `-`), `ts_ms` and the nonce. The verifier checks
//! the signature, the time window ([`PROOF_WINDOW_MS`]) and the thumbprint;
//! a nonce must not repeat within the window — that state lives in the
//! service ([`VerifiedProof::nonce`]).

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use ed25519_dalek::{Signature, Signer as _, SigningKey, VerifyingKey};
use sha2::{Digest as _, Sha256};

/// Version prefix of the proof header.
pub const PROOF_PREFIX: &str = "kp1";

/// HTTP header that carries the proof.
pub const PROOF_HEADER: &str = "kinolune-proof";

/// Allowed difference between the proof time and the verifier's clock.
pub const PROOF_WINDOW_MS: i64 = 60 * 1000;

/// Longest proof header accepted.
pub const MAX_PROOF_LEN: usize = 512;

/// Nonce length bounds (base64url characters).
const NONCE_MIN: usize = 16;
const NONCE_MAX: usize = 64;

/// Longest path with query that is signed.
const MAX_PATH_LEN: usize = 2048;

#[derive(Clone, Copy, Debug, thiserror::Error, PartialEq, Eq)]
pub enum ProofError {
    #[error("malformed request proof")]
    Malformed,
    #[error("request proof outside the time window")]
    Stale,
    #[error("request proof by another device key")]
    WrongKey,
    #[error("bad request proof signature")]
    BadSignature,
    #[error("no randomness available")]
    Random,
}

impl ProofError {
    /// Stable code for logs and APIs.
    pub fn code(self) -> &'static str {
        match self {
            Self::Malformed => "proof_malformed",
            Self::Stale => "proof_stale",
            Self::WrongKey => "proof_wrong_key",
            Self::BadSignature => "proof_bad_signature",
            Self::Random => "proof_random",
        }
    }
}

/// Thumbprint of a device public key: base64url SHA-256 of its 32 bytes.
/// This is the `cnf` claim of a token bound to the device.
pub fn thumbprint(public: &[u8; 32]) -> String {
    B64.encode(Sha256::digest(public))
}

fn hash_b64(data: &[u8]) -> String {
    B64.encode(Sha256::digest(data))
}

/// What a proof is about.
#[derive(Clone, Copy, Debug)]
pub struct ProofRequest<'a> {
    /// HTTP method, any case (signed upper case).
    pub method: &'a str,
    /// Path with query exactly as sent, starting with `/`.
    pub path: &'a str,
    /// Raw request body (empty for none).
    pub body: &'a [u8],
    /// The bearer token sent with the request (session or service token),
    /// if any: the proof is bound to it.
    pub token: Option<&'a str>,
}

impl ProofRequest<'_> {
    fn signing_input(&self, ts_ms: i64, nonce: &str) -> Result<String, ProofError> {
        if !self.path.starts_with('/')
            || self.path.len() > MAX_PATH_LEN
            || self
                .path
                .bytes()
                .any(|b| b.is_ascii_control() || !b.is_ascii())
            || self.method.is_empty()
            || self.method.len() > 16
            || !self.method.bytes().all(|b| b.is_ascii_alphabetic())
        {
            return Err(ProofError::Malformed);
        }
        let token = self
            .token
            .map_or_else(|| "-".to_owned(), |t| hash_b64(t.as_bytes()));
        Ok(format!(
            "{PROOF_PREFIX}\n{}\n{}\n{}\n{token}\n{ts_ms}\n{nonce}",
            self.method.to_ascii_uppercase(),
            self.path,
            hash_b64(self.body),
        ))
    }
}

fn valid_nonce(nonce: &str) -> bool {
    (NONCE_MIN..=NONCE_MAX).contains(&nonce.len())
        && nonce
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// The device key of a cloud account on this device.
pub struct DeviceKey(SigningKey);

impl DeviceKey {
    /// A new random key (at sign-in on this device).
    pub fn generate() -> Result<Self, ProofError> {
        let mut seed = [0u8; 32];
        getrandom::fill(&mut seed).map_err(|_| ProofError::Random)?;
        let key = Self(SigningKey::from_bytes(&seed));
        seed.fill(0);
        Ok(key)
    }

    /// From a 32-byte seed.
    pub fn from_seed(seed: &[u8; 32]) -> Self {
        Self(SigningKey::from_bytes(seed))
    }

    /// The seed as base64url, to keep in the secret store (`pa-secrets`
    /// `SecretString`). Never log it, never send it anywhere: whoever has
    /// it is this device for the backend. Keep it only in the platform's
    /// secret store and drop the returned string as soon as it is stored.
    pub fn to_secret(&self) -> String {
        B64.encode(self.0.to_bytes())
    }

    /// Back from [`DeviceKey::to_secret`].
    pub fn from_secret(secret: &str) -> Result<Self, ProofError> {
        let seed: [u8; 32] = B64
            .decode(secret.trim())
            .ok()
            .and_then(|b| b.try_into().ok())
            .ok_or(ProofError::Malformed)?;
        Ok(Self::from_seed(&seed))
    }

    pub fn public_key(&self) -> [u8; 32] {
        *self.0.verifying_key().as_bytes()
    }

    /// The `cnf` thumbprint of this key.
    pub fn thumbprint(&self) -> String {
        thumbprint(&self.public_key())
    }

    /// Proof header for `request` at `now_ms` with this `nonce`
    /// (base64url, 16–64 characters).
    pub fn prove_with_nonce(
        &self,
        request: &ProofRequest<'_>,
        now_ms: i64,
        nonce: &str,
    ) -> Result<String, ProofError> {
        if !valid_nonce(nonce) || now_ms < 0 {
            return Err(ProofError::Malformed);
        }
        let input = request.signing_input(now_ms, nonce)?;
        let sig = self.0.sign(input.as_bytes());
        Ok(format!(
            "{PROOF_PREFIX}.{}.{now_ms}.{nonce}.{}",
            B64.encode(self.public_key()),
            B64.encode(sig.to_bytes())
        ))
    }

    /// Proof header for `request` at `now_ms` with a fresh random nonce.
    pub fn prove(&self, request: &ProofRequest<'_>, now_ms: i64) -> Result<String, ProofError> {
        let mut raw = [0u8; 18];
        getrandom::fill(&mut raw).map_err(|_| ProofError::Random)?;
        self.prove_with_nonce(request, now_ms, &B64.encode(raw))
    }
}

impl std::fmt::Debug for DeviceKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Never print the private key.
        f.debug_tuple("DeviceKey")
            .field(&self.thumbprint())
            .finish()
    }
}

/// A proof that passed [`verify_proof`]. The caller must still reject a
/// repeated [`VerifiedProof::nonce`] within [`PROOF_WINDOW_MS`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedProof {
    pub public_key: [u8; 32],
    pub thumbprint: String,
    pub ts_ms: i64,
    pub nonce: String,
}

/// Checks a proof header for `request` at `now_ms`. With `expected_cnf`
/// (the `cnf` of the token or the thumbprint of a registered device), the
/// proof must be signed by exactly that key.
pub fn verify_proof(
    header: &str,
    request: &ProofRequest<'_>,
    now_ms: i64,
    expected_cnf: Option<&str>,
) -> Result<VerifiedProof, ProofError> {
    if header.len() > MAX_PROOF_LEN || !header.is_ascii() {
        return Err(ProofError::Malformed);
    }
    let mut parts = header.split('.');
    let (Some(version), Some(key), Some(ts), Some(nonce), Some(sig), None) = (
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
    ) else {
        return Err(ProofError::Malformed);
    };
    if version != PROOF_PREFIX || !valid_nonce(nonce) {
        return Err(ProofError::Malformed);
    }
    // One spelling per time: `007` and `7` would be two different headers
    // carrying the same signature.
    if ts.is_empty()
        || ts.len() > 16
        || !ts.bytes().all(|b| b.is_ascii_digit())
        || (ts.len() > 1 && ts.starts_with('0'))
    {
        return Err(ProofError::Malformed);
    }
    let ts_ms: i64 = ts.parse().map_err(|_| ProofError::Malformed)?;
    let public: [u8; 32] = B64
        .decode(key)
        .ok()
        .and_then(|k| k.try_into().ok())
        .ok_or(ProofError::Malformed)?;
    let sig: [u8; 64] = B64
        .decode(sig)
        .ok()
        .and_then(|s| s.try_into().ok())
        .ok_or(ProofError::Malformed)?;
    if now_ms.saturating_sub(ts_ms).saturating_abs() > PROOF_WINDOW_MS {
        return Err(ProofError::Stale);
    }
    let thumb = thumbprint(&public);
    if let Some(cnf) = expected_cnf
        && cnf != thumb
    {
        return Err(ProofError::WrongKey);
    }
    let verifying = VerifyingKey::from_bytes(&public).map_err(|_| ProofError::Malformed)?;
    let input = request.signing_input(ts_ms, nonce)?;
    verifying
        .verify_strict(input.as_bytes(), &Signature::from_bytes(&sig))
        .map_err(|_| ProofError::BadSignature)?;
    Ok(VerifiedProof {
        public_key: public,
        thumbprint: thumb,
        ts_ms,
        nonce: nonce.to_owned(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: i64 = 1_900_000_000_000;
    const NONCE: &str = "AAAAAAAAAAAAAAAAAAAAAAAA";

    fn req<'a>(body: &'a [u8], token: Option<&'a str>) -> ProofRequest<'a> {
        ProofRequest {
            method: "post",
            path: "/v1/relay/connect?x=1",
            body,
            token,
        }
    }

    #[test]
    fn round_trip() {
        let k = DeviceKey::from_seed(&[5; 32]);
        let r = req(b"{}", Some("kl2.tok"));
        let h = k.prove_with_nonce(&r, NOW, NONCE).unwrap();
        let v = verify_proof(&h, &r, NOW + 1000, Some(&k.thumbprint())).unwrap();
        assert_eq!(v.nonce, NONCE);
        assert_eq!(v.thumbprint, k.thumbprint());
        // Random nonce form.
        let h2 = k.prove(&r, NOW).unwrap();
        assert!(verify_proof(&h2, &r, NOW, None).is_ok());
    }

    #[test]
    fn secret_round_trip_and_debug() {
        let k = DeviceKey::generate().unwrap();
        let back = DeviceKey::from_secret(&k.to_secret()).unwrap();
        assert_eq!(k.public_key(), back.public_key());
        assert!(!format!("{k:?}").contains(&k.to_secret()));
        assert_eq!(
            DeviceKey::from_secret("short").err(),
            Some(ProofError::Malformed)
        );
    }
}
