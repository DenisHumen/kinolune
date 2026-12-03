// SPDX-License-Identifier: MPL-2.0
//! Kinolune+ entitlement token (SUB-024, ADR-NNNN «Токен прав Kinolune+»).
//!
//! The cloud backend signs a short-lived token with Ed25519; clients check
//! it offline against public keys built into the app, without asking the
//! backend. The token says who the account is and until when it has
//! Kinolune+; the decision what that enables stays in `Entitlements`
//! (`pa-runtime`, ADR-0136).
//!
//! Wire format (ASCII, URL-safe base64 without padding):
//!
//! ```text
//! kl1.<kid>.<base64url(claims JSON)>.<base64url(Ed25519 signature)>
//! ```
//!
//! The signature covers everything before the last dot, so the key id and
//! the version are signed too. `kid` is the first 8 bytes of the public key.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use ed25519_dalek::{Signature, Signer as _, SigningKey, VerifyingKey};
use serde::{Deserialize, Serialize};

/// Version prefix of the wire format.
pub const PREFIX: &str = "kl1";

/// Longest token accepted by [`Verifier`]; real ones are about 300 bytes.
pub const MAX_LEN: usize = 4096;

/// How far `iat` may be ahead of the verifier's clock.
pub const CLOCK_SKEW_MS: i64 = 5 * 60 * 1000;

/// Plan in the token.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Plan {
    /// Signed in, no active subscription.
    Free,
    /// Kinolune+.
    Plus,
}

/// What the token asserts. Times are Unix milliseconds.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Claims {
    /// Cloud account id.
    pub sub: String,
    pub plan: Plan,
    /// End of the paid period; `None` with [`Plan::Plus`] is lifetime.
    pub until_ms: Option<i64>,
    /// How long a client without network keeps Kinolune+ after `until_ms`
    /// (store billing retries, a trip without internet). `None` = lifetime.
    pub grace_until_ms: Option<i64>,
    /// Issued at.
    pub iat_ms: i64,
    /// The token itself expires here (short TTL); clients fetch a new one.
    pub exp_ms: i64,
}

impl Claims {
    /// Kinolune+ is active at `now_ms` by the subscription itself.
    pub fn plus_at(&self, now_ms: i64) -> bool {
        self.plan == Plan::Plus && self.until_ms.is_none_or(|u| now_ms < u)
    }

    /// Kinolune+ is still usable at `now_ms` counting the offline grace.
    pub fn plus_with_grace_at(&self, now_ms: i64) -> bool {
        self.plan == Plan::Plus && self.grace_until_ms.is_none_or(|g| now_ms < g)
    }
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum TokenError {
    #[error("malformed entitlement token")]
    Malformed,
    #[error("unsupported entitlement token version")]
    Version,
    #[error("entitlement token signed by an unknown key")]
    UnknownKey,
    #[error("bad entitlement token signature")]
    BadSignature,
    #[error("entitlement token expired")]
    Expired,
    #[error("entitlement token issued in the future")]
    NotYetValid,
    #[error("bad public key")]
    BadKey,
}

/// Key id of a public key: its first 8 bytes, base64url.
pub fn kid_of(public: &[u8; 32]) -> String {
    B64.encode(&public[..8])
}

/// Signs tokens (the backend).
pub struct Signer {
    key: SigningKey,
    kid: String,
}

impl Signer {
    /// From the 32-byte Ed25519 seed.
    pub fn from_seed(seed: &[u8; 32]) -> Self {
        let key = SigningKey::from_bytes(seed);
        let kid = kid_of(key.verifying_key().as_bytes());
        Self { key, kid }
    }

    pub fn kid(&self) -> &str {
        &self.kid
    }

    pub fn public_key(&self) -> [u8; 32] {
        *self.key.verifying_key().as_bytes()
    }

    pub fn sign(&self, claims: &Claims) -> String {
        let body = serde_json::to_vec(claims).expect("claims serialize");
        let input = format!("{PREFIX}.{}.{}", self.kid, B64.encode(body));
        let sig = self.key.sign(input.as_bytes());
        format!("{input}.{}", B64.encode(sig.to_bytes()))
    }
}

/// Checks tokens offline (clients, and the backend's own tests).
#[derive(Clone, Default)]
pub struct Verifier {
    keys: Vec<(String, VerifyingKey)>,
}

impl Verifier {
    /// Trusts these Ed25519 public keys (current and previous ones while a
    /// key rotates).
    pub fn new(public_keys: &[[u8; 32]]) -> Result<Self, TokenError> {
        let keys = public_keys
            .iter()
            .map(|k| {
                VerifyingKey::from_bytes(k)
                    .map(|v| (kid_of(k), v))
                    .map_err(|_| TokenError::BadKey)
            })
            .collect::<Result<_, _>>()?;
        Ok(Self { keys })
    }

    /// Signature and version only, expiry not checked: for a client that
    /// decides about the offline grace with [`Claims::plus_with_grace_at`].
    pub fn verify_signature(&self, token: &str) -> Result<Claims, TokenError> {
        if token.len() > MAX_LEN || !token.is_ascii() {
            return Err(TokenError::Malformed);
        }
        let (input, sig) = token.rsplit_once('.').ok_or(TokenError::Malformed)?;
        let mut parts = input.split('.');
        let (Some(version), Some(kid), Some(body), None) =
            (parts.next(), parts.next(), parts.next(), parts.next())
        else {
            return Err(TokenError::Malformed);
        };
        if version != PREFIX {
            return Err(TokenError::Version);
        }
        let key = self
            .keys
            .iter()
            .find(|(k, _)| k == kid)
            .map(|(_, v)| v)
            .ok_or(TokenError::UnknownKey)?;
        let sig: [u8; 64] = B64
            .decode(sig)
            .ok()
            .and_then(|s| s.try_into().ok())
            .ok_or(TokenError::Malformed)?;
        key.verify_strict(input.as_bytes(), &Signature::from_bytes(&sig))
            .map_err(|_| TokenError::BadSignature)?;
        let body = B64.decode(body).map_err(|_| TokenError::Malformed)?;
        serde_json::from_slice(&body).map_err(|_| TokenError::Malformed)
    }

    /// Full check at `now_ms`: signature, version, not expired, not issued
    /// in the future.
    pub fn verify(&self, token: &str, now_ms: i64) -> Result<Claims, TokenError> {
        let claims = self.verify_signature(token)?;
        if claims.iat_ms > now_ms.saturating_add(CLOCK_SKEW_MS) {
            return Err(TokenError::NotYetValid);
        }
        if now_ms >= claims.exp_ms {
            return Err(TokenError::Expired);
        }
        Ok(claims)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SEED: [u8; 32] = [7; 32];
    const NOW: i64 = 1_900_000_000_000;

    fn claims() -> Claims {
        Claims {
            sub: "acct".into(),
            plan: Plan::Plus,
            until_ms: Some(NOW + 30 * 86_400_000),
            grace_until_ms: Some(NOW + 44 * 86_400_000),
            iat_ms: NOW,
            exp_ms: NOW + 86_400_000,
        }
    }

    fn pair() -> (Signer, Verifier) {
        let s = Signer::from_seed(&SEED);
        let v = Verifier::new(&[s.public_key()]).unwrap();
        (s, v)
    }

    #[test]
    fn round_trip() {
        let (s, v) = pair();
        let t = s.sign(&claims());
        assert!(t.starts_with("kl1."));
        assert_eq!(v.verify(&t, NOW + 1).unwrap(), claims());
        assert!(claims().plus_at(NOW));
    }

    #[test]
    fn expiry_and_future() {
        let (s, v) = pair();
        let t = s.sign(&claims());
        assert_eq!(v.verify(&t, NOW + 86_400_000), Err(TokenError::Expired));
        assert_eq!(
            v.verify(&t, NOW - CLOCK_SKEW_MS - 1),
            Err(TokenError::NotYetValid)
        );
        // The grace decision still sees the claims of an expired token.
        assert!(
            v.verify_signature(&t)
                .unwrap()
                .plus_with_grace_at(NOW + 40 * 86_400_000)
        );
    }

    #[test]
    fn tampering_is_rejected() {
        let (s, v) = pair();
        let t = s.sign(&claims());
        let (input, sig) = t.rsplit_once('.').unwrap();
        let mut other = claims();
        other.until_ms = None;
        let forged_body = B64.encode(serde_json::to_vec(&other).unwrap());
        let parts: Vec<&str> = input.split('.').collect();
        let forged = format!("{}.{}.{forged_body}.{sig}", parts[0], parts[1]);
        assert_eq!(v.verify(&forged, NOW), Err(TokenError::BadSignature));
        assert_eq!(
            v.verify(&t.replacen("kl1", "kl2", 1), NOW),
            Err(TokenError::Version)
        );
        assert_eq!(v.verify("kl1.a.b", NOW), Err(TokenError::Malformed));
        assert_eq!(
            v.verify(&"x".repeat(MAX_LEN + 1), NOW),
            Err(TokenError::Malformed)
        );
    }

    #[test]
    fn unknown_key() {
        let t = Signer::from_seed(&[9; 32]).sign(&claims());
        let (_, v) = pair();
        assert_eq!(v.verify(&t, NOW), Err(TokenError::UnknownKey));
    }

    #[test]
    fn rotation_accepts_both_keys() {
        let old = Signer::from_seed(&[1; 32]);
        let new = Signer::from_seed(&[2; 32]);
        let v = Verifier::new(&[new.public_key(), old.public_key()]).unwrap();
        assert!(v.verify(&old.sign(&claims()), NOW).is_ok());
        assert!(v.verify(&new.sign(&claims()), NOW).is_ok());
    }

    #[test]
    fn plans() {
        let mut c = claims();
        assert!(!c.plus_at(NOW + 31 * 86_400_000));
        c.until_ms = None;
        c.grace_until_ms = None;
        assert!(c.plus_at(i64::MAX - 1));
        c.plan = Plan::Free;
        assert!(!c.plus_at(NOW) && !c.plus_with_grace_at(NOW));
    }
}
