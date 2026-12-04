// SPDX-License-Identifier: MPL-2.0
//! Kinolune+ tokens (SUB-024, SUB-033; ADR-0219, ADR-0217 §4).
//!
//! The cloud backend signs short-lived tokens with Ed25519. Two kinds share
//! one wire format and differ by audience and by signing key:
//!
//! - the **entitlement token** (`aud = kinolune-app`, TTL about a day): the
//!   app checks it offline against public keys built into the build and
//!   uses it **only to decide what to show** (`Entitlements`, `pa-runtime`,
//!   ADR-0136). It protects nothing: a patched client can ignore it.
//! - the **service token** (`aud` = one paid service: `relay`, `sync`,
//!   `push`, `proxy`, `ai`; TTL minutes): a paid service checks it with the
//!   *service* key, together with a request proof by the device key whose
//!   thumbprint is in `cnf` ([`proof`]). A leaked app key cannot forge
//!   service tokens and the other way round.
//!
//! The decision whether a paid feature works is taken by the backend
//! services against their own database, never by the client (ADR-0217 §1).
//!
//! Wire format (ASCII, URL-safe base64 without padding):
//!
//! ```text
//! kl2.<kid>.<base64url(claims JSON)>.<base64url(Ed25519 signature)>
//! ```
//!
//! The signature covers everything before the last dot, so the key id and
//! the version are signed too. `kid` is the first 8 bytes of the public key.
//! There is no algorithm field: nothing to downgrade. `kl1` (SUB-024) is not
//! accepted any more; it was never issued outside tests.

pub mod proof;

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use ed25519_dalek::{Signature, Signer as _, SigningKey, VerifyingKey};
use serde::{Deserialize, Serialize};

pub use proof::{DeviceKey, ProofError, ProofRequest, VerifiedProof, thumbprint};

/// Version prefix of the wire format.
pub const PREFIX: &str = "kl2";

/// Longest token accepted by [`Verifier`]; real ones are about 500 bytes.
pub const MAX_LEN: usize = 4096;

/// How far `iat` may be ahead of the verifier's clock.
pub const CLOCK_SKEW_MS: i64 = 5 * 60 * 1000;

/// How long after `exp` a token is still accepted (clock drift between the
/// backend and a service).
pub const EXPIRY_LEEWAY_MS: i64 = 60 * 1000;

/// Longest life (`exp_ms - iat_ms`) of an entitlement token a verifier
/// accepts. The backend issues them for about a day; a token that claims
/// to live for years is refused whoever signed it, so one bad signature
/// (a bug, a leaked key before its `kid` is revoked) cannot be kept
/// forever.
pub const MAX_APP_TOKEN_LIFE_MS: i64 = 8 * 24 * 3600 * 1000;

/// Longest life of a service token a verifier accepts (issued for minutes).
pub const MAX_SERVICE_TOKEN_LIFE_MS: i64 = 2 * 3600 * 1000;

/// Audience of the entitlement token the app shows its interface from.
pub const AUD_APP: &str = "kinolune-app";

/// Audiences of service tokens: one paid service each (ADR-0217 §2).
pub const SERVICE_AUDIENCES: [&str; 5] = ["relay", "sync", "push", "proxy", "ai"];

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
    /// Audience: [`AUD_APP`] or one of [`SERVICE_AUDIENCES`].
    pub aud: String,
    /// Cloud account id.
    pub sub: String,
    pub plan: Plan,
    /// End of the paid period; `None` with [`Plan::Plus`] is lifetime.
    pub until_ms: Option<i64>,
    /// How long a client without network keeps showing Kinolune+ after
    /// `until_ms` (store billing retries, a trip without internet).
    /// `None` = lifetime. Interface only.
    pub grace_until_ms: Option<i64>,
    /// Features this token is about (`Feature::as_str` of `pa-runtime`).
    /// A service token carries exactly the feature of its service; the
    /// read-only cloud after expiry is `cloud_sync:read` (ADR-0217 §2.1).
    #[serde(default)]
    pub ent: Vec<String>,
    /// Thumbprint of the device key ([`thumbprint`]) the token is bound to.
    /// Required in service tokens.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cnf: Option<String>,
    /// Device id within the account. Required in service tokens.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dev: Option<String>,
    /// Revocation epoch of the account at issue time.
    pub rev: u64,
    /// Revocation epoch of the device at issue time (service tokens).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub drev: Option<u64>,
    /// Random token id, for revoking a single session.
    pub jti: String,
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

    /// Kinolune+ is still shown at `now_ms` counting the offline grace.
    ///
    /// A clock set back to before the token was issued shows nothing: the
    /// grace period cannot be stretched by turning the clock back past
    /// `iat_ms` (it is still only the interface; services decide
    /// themselves).
    pub fn plus_with_grace_at(&self, now_ms: i64) -> bool {
        self.plan == Plan::Plus
            && now_ms.saturating_add(CLOCK_SKEW_MS) >= self.iat_ms
            && self.grace_until_ms.is_none_or(|g| now_ms < g)
    }

    /// The token was issued to this account and, if it is bound to a
    /// device, to this device key. The app shows Kinolune+ only from its
    /// own token: one copied from another account or another device of the
    /// same account is not it. `device_thumbprint` is
    /// [`DeviceKey::thumbprint`] of the key on this device, if it has one.
    pub fn issued_to(&self, account_id: &str, device_thumbprint: Option<&str>) -> bool {
        self.sub == account_id
            && match (self.cnf.as_deref(), device_thumbprint) {
                (None, _) => true,
                (Some(cnf), Some(own)) => cnf == own,
                (Some(_), None) => false,
            }
    }

    /// The token names this feature in `ent`.
    pub fn grants(&self, feature: &str) -> bool {
        self.ent.iter().any(|f| f == feature)
    }
}

#[derive(Clone, Copy, Debug, thiserror::Error, PartialEq, Eq)]
pub enum TokenError {
    #[error("malformed token")]
    Malformed,
    #[error("unsupported token version")]
    Version,
    #[error("token signed by an unknown key")]
    UnknownKey,
    #[error("bad token signature")]
    BadSignature,
    #[error("token expired")]
    Expired,
    #[error("token issued in the future")]
    NotYetValid,
    #[error("bad public key")]
    BadKey,
    #[error("token for another audience")]
    Audience,
    #[error("token not bound to a device")]
    Binding,
}

impl TokenError {
    /// Stable code for logs, APIs and Dart (CORE-009).
    pub fn code(self) -> &'static str {
        match self {
            Self::Malformed => "malformed",
            Self::Version => "version",
            Self::UnknownKey => "unknown_key",
            Self::BadSignature => "bad_signature",
            Self::Expired => "expired",
            Self::NotYetValid => "not_yet_valid",
            Self::BadKey => "bad_key",
            Self::Audience => "audience",
            Self::Binding => "binding",
        }
    }
}

/// Key id of a public key: its first 8 bytes, base64url.
pub fn kid_of(public: &[u8; 32]) -> String {
    B64.encode(&public[..8])
}

/// Signs tokens (the backend). The backend keeps one signer for
/// entitlement tokens and another one, with a different key, for service
/// tokens.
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

/// Checks tokens of one audience.
///
/// [`Verifier::new`] checks entitlement tokens (the app);
/// [`Verifier::for_audience`] checks the service tokens of one service and
/// also requires the device binding (`cnf`, `dev`, `drev`).
#[derive(Clone)]
pub struct Verifier {
    keys: Vec<(String, VerifyingKey)>,
    audience: String,
    require_binding: bool,
}

impl Verifier {
    /// Trusts these Ed25519 public keys (current and previous ones while a
    /// key rotates) for entitlement tokens ([`AUD_APP`]).
    pub fn new(public_keys: &[[u8; 32]]) -> Result<Self, TokenError> {
        Self::for_audience(public_keys, AUD_APP)
    }

    /// Trusts these keys for tokens of `audience`. Any audience other than
    /// [`AUD_APP`] requires the device binding.
    pub fn for_audience(public_keys: &[[u8; 32]], audience: &str) -> Result<Self, TokenError> {
        let keys = public_keys
            .iter()
            .map(|k| {
                VerifyingKey::from_bytes(k)
                    .map(|v| (kid_of(k), v))
                    .map_err(|_| TokenError::BadKey)
            })
            .collect::<Result<_, _>>()?;
        Ok(Self {
            keys,
            audience: audience.to_owned(),
            require_binding: audience != AUD_APP,
        })
    }

    /// The audience this verifier accepts.
    pub fn audience(&self) -> &str {
        &self.audience
    }

    /// Signature, version, audience and binding; expiry not checked: for a
    /// client that decides about the offline grace with
    /// [`Claims::plus_with_grace_at`].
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
        let claims: Claims = serde_json::from_slice(&body).map_err(|_| TokenError::Malformed)?;
        if claims.aud != self.audience {
            return Err(TokenError::Audience);
        }
        if self.require_binding
            && (claims.cnf.as_deref().is_none_or(str::is_empty)
                || claims.dev.as_deref().is_none_or(str::is_empty)
                || claims.drev.is_none()
                || !claims.scope_matches_audience())
        {
            return Err(TokenError::Binding);
        }
        Ok(claims)
    }

    /// Full check at `now_ms`: signature, version, audience, binding, not
    /// expired (with [`EXPIRY_LEEWAY_MS`]), not issued in the future, and
    /// a life no longer than [`MAX_APP_TOKEN_LIFE_MS`] /
    /// [`MAX_SERVICE_TOKEN_LIFE_MS`].
    pub fn verify(&self, token: &str, now_ms: i64) -> Result<Claims, TokenError> {
        let claims = self.verify_signature(token)?;
        if claims.iat_ms > now_ms.saturating_add(CLOCK_SKEW_MS) {
            return Err(TokenError::NotYetValid);
        }
        if claims.exp_ms <= claims.iat_ms {
            return Err(TokenError::Malformed);
        }
        let max_life = if self.require_binding {
            MAX_SERVICE_TOKEN_LIFE_MS
        } else {
            MAX_APP_TOKEN_LIFE_MS
        };
        if claims.exp_ms.saturating_sub(claims.iat_ms) > max_life {
            return Err(TokenError::Malformed);
        }
        if now_ms >= claims.exp_ms.saturating_add(EXPIRY_LEEWAY_MS) {
            return Err(TokenError::Expired);
        }
        Ok(claims)
    }
}

impl Claims {
    /// A service token names exactly the feature of its audience in `ent`
    /// (or the read-only sync scope): a `relay` token cannot carry `ai`.
    fn scope_matches_audience(&self) -> bool {
        let Some(feature) = service_feature(&self.aud) else {
            return false;
        };
        !self.ent.is_empty()
            && self
                .ent
                .iter()
                .all(|e| e == feature || (self.aud == "sync" && e == SYNC_READ_ONLY))
    }
}

/// `Feature::as_str` of a service audience (ADR-0217 §2): the token of
/// that service must name it in `ent`. `sync` also accepts the read-only
/// form `cloud_sync:read`, see [`Claims::sync_read_only`].
pub fn service_feature(aud: &str) -> Option<&'static str> {
    Some(match aud {
        "relay" => "remote_relay",
        "sync" => "cloud_sync",
        "push" => "push",
        "proxy" => "provider_quota",
        "ai" => "ai",
        _ => return None,
    })
}

/// Read-only cloud sync after the subscription ended (ADR-0217 §2.1).
pub const SYNC_READ_ONLY: &str = "cloud_sync:read";

impl Claims {
    /// A `sync` token that only allows reading and export.
    pub fn sync_read_only(&self) -> bool {
        self.aud == "sync" && self.grants(SYNC_READ_ONLY) && !self.grants("cloud_sync")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SEED: [u8; 32] = [7; 32];
    const NOW: i64 = 1_900_000_000_000;

    fn claims() -> Claims {
        Claims {
            aud: AUD_APP.into(),
            sub: "acct".into(),
            plan: Plan::Plus,
            until_ms: Some(NOW + 30 * 86_400_000),
            grace_until_ms: Some(NOW + 44 * 86_400_000),
            ent: vec!["remote_relay".into(), "cloud_sync".into()],
            cnf: None,
            dev: None,
            rev: 3,
            drev: None,
            jti: "j1".into(),
            iat_ms: NOW,
            exp_ms: NOW + 86_400_000,
        }
    }

    fn service_claims(aud: &str) -> Claims {
        Claims {
            aud: aud.into(),
            ent: vec![service_feature(aud).unwrap().into()],
            cnf: Some(thumbprint(&[1; 32])),
            dev: Some("d1".into()),
            drev: Some(0),
            exp_ms: NOW + 600_000,
            ..claims()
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
        assert!(t.starts_with("kl2."));
        assert_eq!(v.verify(&t, NOW + 1).unwrap(), claims());
        assert!(claims().plus_at(NOW));
        assert!(claims().grants("cloud_sync") && !claims().grants("ai"));
    }

    #[test]
    fn service_round_trip() {
        let s = Signer::from_seed(&[3; 32]);
        let v = Verifier::for_audience(&[s.public_key()], "relay").unwrap();
        let c = service_claims("relay");
        assert_eq!(v.verify(&s.sign(&c), NOW).unwrap(), c);
        let mut ro = service_claims("sync");
        ro.ent = vec![SYNC_READ_ONLY.into()];
        assert!(ro.sync_read_only());
        assert!(!service_claims("sync").sync_read_only());
    }

    #[test]
    fn codes_are_stable() {
        assert_eq!(TokenError::Audience.code(), "audience");
        assert_eq!(TokenError::Binding.code(), "binding");
        assert_eq!(TokenError::UnknownKey.code(), "unknown_key");
    }

    #[test]
    fn grace_after_expiry() {
        let (s, v) = pair();
        let t = s.sign(&claims());
        // The grace decision still sees the claims of an expired token.
        assert!(
            v.verify_signature(&t)
                .unwrap()
                .plus_with_grace_at(NOW + 40 * 86_400_000)
        );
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
