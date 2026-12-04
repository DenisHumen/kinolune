// SPDX-License-Identifier: MPL-2.0
//! Kinolune+ entitlement tokens (SUB-016 / SUB-024, ADR-0219) for Dart: the
//! offline check of the token our backend signs (`pa-plus-token`).
//!
//! The app's Kinolune+ grant from the backend comes only from a token that
//! passed this check: Dart never trusts the JSON fields next to the token.
//! The trusted public keys are part of the build (Dart passes them from
//! `--dart-define=KINOLUNE_PLUS_TOKEN_KEYS`), never fetched from the same
//! backend that signs.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use pa_plus_token::{Plan, TokenError, Verifier};

/// What a verified token asserts. Times are Unix milliseconds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlusTokenClaims {
    /// Cloud account id.
    pub account_id: String,
    /// The token grants Kinolune+ (`plan == plus`); false is a signed-in
    /// account without a subscription.
    pub plus: bool,
    /// End of the paid period; `None` with `plus` is lifetime.
    pub until_ms: Option<i64>,
    /// Until when the app keeps Kinolune+ offline after `until_ms`; `None`
    /// with `plus` is lifetime.
    pub grace_until_ms: Option<i64>,
    pub issued_at_ms: i64,
    /// The token itself expires here; the app fetches a new one.
    pub expires_at_ms: i64,
    /// Kinolune+ is usable at the `now_ms` of the check, counting the
    /// offline grace (`Claims::plus_with_grace_at`).
    pub plus_now: bool,
}

/// Why a token was refused; Dart receives it as an exception.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlusTokenError {
    /// Stable code (CORE-009): `malformed`, `version`, `unknown_key`,
    /// `bad_signature`, `expired`, `not_yet_valid`, `bad_key`, `audience`
    /// (not an app token, e.g. a service token), `binding`, `no_keys`.
    pub code: String,
    /// Detail for logs (no token content).
    pub message: String,
}

impl PlusTokenError {
    fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }
}

impl From<TokenError> for PlusTokenError {
    fn from(e: TokenError) -> Self {
        let code = e.code();
        Self::new(code, e.to_string())
    }
}

fn verifier(public_keys: &[String]) -> Result<Verifier, PlusTokenError> {
    if public_keys.is_empty() {
        return Err(PlusTokenError::new(
            "no_keys",
            "no trusted entitlement token keys in this build",
        ));
    }
    let keys = public_keys
        .iter()
        .map(|k| {
            B64.decode(k.trim().trim_end_matches('='))
                .ok()
                .and_then(|b| <[u8; 32]>::try_from(b).ok())
                .ok_or_else(|| {
                    PlusTokenError::new("bad_key", "public key is not 32 bytes base64url")
                })
        })
        .collect::<Result<Vec<_>, _>>()?;
    // `Verifier::new` accepts only app tokens (`aud` = `kinolune-app`):
    // service tokens bound to a device key are not for the app.
    Ok(Verifier::new(&keys)?)
}

/// Checks `token` against `public_keys` (Ed25519, base64url, the current
/// and the previous key while one rotates) at `now_ms`.
///
/// `allow_expired = false`: the full check — signature, version, not
/// expired, not issued in the future; for a token fresh from the backend.
/// `allow_expired = true`: signature and version only; for the token kept
/// from the last exchange when there is no network, where `plus_now` (the
/// offline grace) decides.
#[flutter_rust_bridge::frb(sync)]
pub fn plus_token_verify(
    token: String,
    public_keys: Vec<String>,
    now_ms: i64,
    allow_expired: bool,
) -> Result<PlusTokenClaims, PlusTokenError> {
    let v = verifier(&public_keys)?;
    let c = if allow_expired {
        v.verify_signature(&token)?
    } else {
        v.verify(&token, now_ms)?
    };
    Ok(PlusTokenClaims {
        plus: c.plan == Plan::Plus,
        plus_now: c.plus_with_grace_at(now_ms),
        account_id: c.sub,
        until_ms: c.until_ms,
        grace_until_ms: c.grace_until_ms,
        issued_at_ms: c.iat_ms,
        expires_at_ms: c.exp_ms,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use pa_plus_token::{Claims, Signer};

    const NOW: i64 = 1_900_000_000_000;
    const DAY: i64 = 86_400_000;

    fn signer() -> Signer {
        Signer::from_seed(&[3; 32])
    }

    fn key(s: &Signer) -> String {
        B64.encode(s.public_key())
    }

    fn claims(plan: Plan) -> Claims {
        Claims {
            aud: pa_plus_token::AUD_APP.into(),
            sub: "acct-1".into(),
            plan,
            ent: vec![],
            cnf: None,
            dev: None,
            rev: 0,
            drev: None,
            jti: "t".into(),
            until_ms: Some(NOW + 30 * DAY),
            grace_until_ms: Some(NOW + 44 * DAY),
            iat_ms: NOW,
            exp_ms: NOW + DAY,
        }
    }

    #[test]
    fn verified_claims() {
        let s = signer();
        let t = s.sign(&claims(Plan::Plus));
        let c = plus_token_verify(t, vec![key(&s)], NOW + 1, false).unwrap();
        assert_eq!(c.account_id, "acct-1");
        assert!(c.plus && c.plus_now);
        assert_eq!(c.until_ms, Some(NOW + 30 * DAY));
        assert_eq!(c.grace_until_ms, Some(NOW + 44 * DAY));
        assert_eq!((c.issued_at_ms, c.expires_at_ms), (NOW, NOW + DAY));

        let free = s.sign(&claims(Plan::Free));
        let c = plus_token_verify(free, vec![key(&s)], NOW, false).unwrap();
        assert!(!c.plus && !c.plus_now);
    }

    #[test]
    fn expired_only_with_allow_expired() {
        let s = signer();
        let t = s.sign(&claims(Plan::Plus));
        // Inside the 60 s expiry leeway the token still verifies.
        assert!(plus_token_verify(t.clone(), vec![key(&s)], NOW + DAY, false).is_ok());
        let later = NOW + 40 * DAY;
        let e = plus_token_verify(t.clone(), vec![key(&s)], later, false).unwrap_err();
        assert_eq!(e.code, "expired");
        let c = plus_token_verify(t.clone(), vec![key(&s)], later, true).unwrap();
        assert!(c.plus_now, "inside the offline grace");
        let c = plus_token_verify(t, vec![key(&s)], NOW + 45 * DAY, true).unwrap();
        assert!(!c.plus_now, "after the grace");
    }

    #[test]
    fn refusals() {
        let s = signer();
        let t = s.sign(&claims(Plan::Plus));
        let other = B64.encode(Signer::from_seed(&[4; 32]).public_key());
        let code = |t: &str, keys: Vec<String>| {
            plus_token_verify(t.into(), keys, NOW, true)
                .unwrap_err()
                .code
        };
        assert_eq!(code(&t, vec![]), "no_keys");
        assert_eq!(code(&t, vec!["short".into()]), "bad_key");
        assert_eq!(code(&t, vec![other.clone()]), "unknown_key");
        assert_eq!(code("kl1.a.b", vec![key(&s)]), "malformed");
        // Flip one signature character in the middle (always a real change).
        let mut forged = t.clone().into_bytes();
        let i = forged.len() - 10;
        forged[i] = if forged[i] == b'A' { b'B' } else { b'A' };
        let forged = String::from_utf8(forged).unwrap();
        assert_eq!(code(&forged, vec![key(&s)]), "bad_signature");
        // Service tokens (another audience) are refused by the app.
        let mut svc = claims(Plan::Plus);
        svc.aud = "relay".into();
        assert_eq!(code(&s.sign(&svc), vec![key(&s)]), "audience");
        // Rotation: either key of the build verifies.
        assert!(plus_token_verify(t, vec![other, format!("{}==", key(&s))], NOW, false).is_ok());
    }
}
