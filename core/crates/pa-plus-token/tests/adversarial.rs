// SPDX-License-Identifier: MPL-2.0
//! Adversarial tests of the token and the request proof
//! (docs/dev/threat-model.md §12.1.4, items 2, 3 and 13). Each test is an
//! attempt to get around the check; the expected outcome is a refusal.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use pa_plus_token::proof::{PROOF_WINDOW_MS, verify_proof};
use pa_plus_token::{
    AUD_APP, Claims, DeviceKey, MAX_LEN, Plan, ProofError, ProofRequest, SYNC_READ_ONLY, Signer,
    TokenError, Verifier, service_feature, thumbprint,
};
use proptest::prelude::*;

const NOW: i64 = 1_900_000_000_000;
const APP_SEED: [u8; 32] = [7; 32];
const SERVICE_SEED: [u8; 32] = [8; 32];
const NONCE: &str = "nonce-nonce-nonce-01";

fn device() -> DeviceKey {
    DeviceKey::from_seed(&[42; 32])
}

fn app_claims() -> Claims {
    Claims {
        aud: AUD_APP.into(),
        sub: "acct".into(),
        plan: Plan::Plus,
        until_ms: Some(NOW + 30 * 86_400_000),
        grace_until_ms: Some(NOW + 44 * 86_400_000),
        ent: vec!["remote_relay".into()],
        cnf: None,
        dev: None,
        rev: 1,
        drev: None,
        jti: "jti-app".into(),
        iat_ms: NOW,
        exp_ms: NOW + 86_400_000,
    }
}

fn service_claims(aud: &str) -> Claims {
    Claims {
        aud: aud.into(),
        ent: vec![service_feature(aud).unwrap().into()],
        cnf: Some(device().thumbprint()),
        dev: Some("dev-1".into()),
        drev: Some(0),
        jti: "jti-svc".into(),
        exp_ms: NOW + 600_000,
        ..app_claims()
    }
}

fn app() -> (Signer, Verifier) {
    let s = Signer::from_seed(&APP_SEED);
    let v = Verifier::new(&[s.public_key()]).unwrap();
    (s, v)
}

fn service(aud: &str) -> (Signer, Verifier) {
    let s = Signer::from_seed(&SERVICE_SEED);
    let v = Verifier::for_audience(&[s.public_key()], aud).unwrap();
    (s, v)
}

/// Re-signs nothing: swaps the claims of a signed token for `claims`.
fn swap_claims(token: &str, claims: &Claims) -> String {
    let parts: Vec<&str> = token.split('.').collect();
    let body = B64.encode(serde_json::to_vec(claims).unwrap());
    format!("{}.{}.{body}.{}", parts[0], parts[1], parts[3])
}

// --- item 2: the token -------------------------------------------------------

#[test]
fn foreign_key_is_refused() {
    let (_, v) = app();
    let t = Signer::from_seed(&[9; 32]).sign(&app_claims());
    assert_eq!(v.verify(&t, NOW), Err(TokenError::UnknownKey));
}

#[test]
fn unknown_kid_is_refused() {
    let (s, v) = app();
    let t = s.sign(&app_claims());
    let forged = t.replacen(s.kid(), "AAAAAAAAAAA", 1);
    assert_eq!(v.verify(&forged, NOW), Err(TokenError::UnknownKey));
}

#[test]
fn changed_fields_are_refused() {
    let (s, v) = app();
    let t = s.sign(&app_claims());
    let changes: [fn(&mut Claims); 7] = [
        |c: &mut Claims| c.until_ms = None,
        |c: &mut Claims| c.plan = Plan::Free,
        |c: &mut Claims| c.aud = "relay".into(),
        |c: &mut Claims| c.sub = "victim".into(),
        |c: &mut Claims| c.exp_ms += 1,
        |c: &mut Claims| c.ent.push("ai".into()),
        |c: &mut Claims| c.rev += 1,
    ];
    for change in changes {
        let mut c = app_claims();
        change(&mut c);
        if c == app_claims() {
            continue;
        }
        assert_eq!(
            v.verify(&swap_claims(&t, &c), NOW),
            Err(TokenError::BadSignature)
        );
    }
}

#[test]
fn truncated_too_long_and_other_versions_are_refused() {
    let (s, v) = app();
    let t = s.sign(&app_claims());
    for cut in [1, 10, t.len() / 2, t.len() - 1] {
        assert!(v.verify(&t[..cut], NOW).is_err(), "cut at {cut}");
    }
    assert_eq!(
        v.verify(&format!("{t}{}", "A".repeat(MAX_LEN)), NOW),
        Err(TokenError::Malformed)
    );
    assert_eq!(
        v.verify(&t.replacen("kl2", "kl1", 1), NOW),
        Err(TokenError::Version)
    );
    assert_eq!(
        v.verify(&t.replacen("kl2", "kl3", 1), NOW),
        Err(TokenError::Version)
    );
    // Extra dots.
    assert_eq!(
        v.verify(&t.replacen("kl2.", "kl2..", 1), NOW),
        Err(TokenError::Malformed)
    );
    // Non-ASCII.
    assert_eq!(v.verify(&format!("{t}é"), NOW), Err(TokenError::Malformed));
}

#[test]
fn expired_and_future_tokens_are_refused() {
    let (s, v) = app();
    let t = s.sign(&app_claims());
    assert_eq!(
        v.verify(&t, NOW + 86_400_000 + 61_000),
        Err(TokenError::Expired)
    );
    assert_eq!(
        v.verify(&t, NOW - 5 * 60 * 1000 - 1),
        Err(TokenError::NotYetValid)
    );
    let mut c = app_claims();
    c.exp_ms = c.iat_ms;
    assert_eq!(v.verify(&s.sign(&c), NOW), Err(TokenError::Malformed));
}

/// QA-024: a correctly signed token that claims to live far longer than
/// the backend ever issues is refused — by the app and by a service.
#[test]
fn tokens_that_live_too_long_are_refused() {
    let (s, v) = app();
    let mut c = app_claims();
    c.exp_ms = c.iat_ms + pa_plus_token::MAX_APP_TOKEN_LIFE_MS;
    assert!(v.verify(&s.sign(&c), NOW).is_ok());
    c.exp_ms += 1;
    assert_eq!(v.verify(&s.sign(&c), NOW), Err(TokenError::Malformed));
    c.exp_ms = i64::MAX;
    assert_eq!(v.verify(&s.sign(&c), NOW), Err(TokenError::Malformed));
    let (s, v) = service("relay");
    let mut c = service_claims("relay");
    c.exp_ms = c.iat_ms + pa_plus_token::MAX_SERVICE_TOKEN_LIFE_MS;
    assert!(v.verify(&s.sign(&c), NOW).is_ok());
    c.exp_ms += 1;
    assert_eq!(v.verify(&s.sign(&c), NOW), Err(TokenError::Malformed));
}

/// QA-024: the app shows Kinolune+ only from a token issued to this
/// account and this device, and not with the clock set back to before the
/// token existed.
#[test]
fn a_copied_token_or_a_clock_set_back_shows_nothing() {
    let k = device();
    let mut c = app_claims();
    assert!(c.issued_to(&c.sub, None));
    assert!(c.issued_to(&c.sub, Some(&k.thumbprint())));
    assert!(!c.issued_to("another-account", None));
    c.cnf = Some(k.thumbprint());
    assert!(c.issued_to(&c.sub, Some(&k.thumbprint())));
    assert!(!c.issued_to(&c.sub, None));
    let other = DeviceKey::from_seed(&[43; 32]);
    assert!(!c.issued_to(&c.sub, Some(&other.thumbprint())));
    // Offline grace: fine at issue time and later, gone before `iat`.
    assert!(c.plus_with_grace_at(c.iat_ms));
    assert!(c.plus_with_grace_at(c.iat_ms - 60_000));
    assert!(!c.plus_with_grace_at(c.iat_ms - 6 * 60_000));
    assert!(!c.plus_with_grace_at(0));
}

#[test]
fn app_token_is_refused_by_a_service() {
    // Same key on both sides would be a deployment error; even then the
    // audience stops it. With separate keys, the kid stops it first.
    let (s, _) = app();
    let t = s.sign(&app_claims());
    let same_key = Verifier::for_audience(&[s.public_key()], "relay").unwrap();
    assert_eq!(same_key.verify(&t, NOW), Err(TokenError::Audience));
    let (_, relay) = service("relay");
    assert_eq!(relay.verify(&t, NOW), Err(TokenError::UnknownKey));
}

#[test]
fn service_token_is_refused_by_another_service_and_the_app() {
    let (s, relay) = service("relay");
    let t = s.sign(&service_claims("relay"));
    assert!(relay.verify(&t, NOW).is_ok());
    for aud in ["sync", "push", "proxy", "ai"] {
        let other = Verifier::for_audience(&[s.public_key()], aud).unwrap();
        assert_eq!(other.verify(&t, NOW), Err(TokenError::Audience), "{aud}");
    }
    let app = Verifier::new(&[s.public_key()]).unwrap();
    assert_eq!(app.verify(&t, NOW), Err(TokenError::Audience));
}

#[test]
fn unbound_or_overscoped_service_tokens_are_refused() {
    let (s, relay) = service("relay");
    let changes: [fn(&mut Claims); 7] = [
        |c: &mut Claims| c.cnf = None,
        |c: &mut Claims| c.cnf = Some(String::new()),
        |c: &mut Claims| c.dev = None,
        |c: &mut Claims| c.drev = None,
        |c: &mut Claims| c.ent = vec![],
        |c: &mut Claims| c.ent.push("ai".into()),
        |c: &mut Claims| c.ent = vec![SYNC_READ_ONLY.into()],
    ];
    for change in changes {
        let mut c = service_claims("relay");
        change(&mut c);
        assert_eq!(
            relay.verify(&s.sign(&c), NOW),
            Err(TokenError::Binding),
            "{c:?}"
        );
    }
    // The read-only scope is valid only for sync.
    let sync = Verifier::for_audience(&[s.public_key()], "sync").unwrap();
    let mut ro = service_claims("sync");
    ro.ent = vec![SYNC_READ_ONLY.into()];
    assert!(sync.verify(&s.sign(&ro), NOW).unwrap().sync_read_only());
    // An audience we do not know is never a valid service.
    let odd = Verifier::for_audience(&[s.public_key()], "billing").unwrap();
    let mut c = service_claims("relay");
    c.aud = "billing".into();
    assert_eq!(odd.verify(&s.sign(&c), NOW), Err(TokenError::Binding));
}

// --- item 13: keys -----------------------------------------------------------

#[test]
fn rotation_window_and_emergency_removal() {
    let old = Signer::from_seed(&[1; 32]);
    let new = Signer::from_seed(&[2; 32]);
    let during = Verifier::new(&[new.public_key(), old.public_key()]).unwrap();
    assert!(during.verify(&old.sign(&app_claims()), NOW).is_ok());
    assert!(during.verify(&new.sign(&app_claims()), NOW).is_ok());
    // After the window (or an emergency revocation) the old kid is gone.
    let after = Verifier::new(&[new.public_key()]).unwrap();
    assert_eq!(
        after.verify(&old.sign(&app_claims()), NOW),
        Err(TokenError::UnknownKey)
    );
}

// --- item 3: device binding --------------------------------------------------

fn request<'a>(token: &'a str, body: &'a [u8]) -> ProofRequest<'a> {
    ProofRequest {
        method: "POST",
        path: "/v1/relay/connect",
        body,
        token: Some(token),
    }
}

#[test]
fn request_without_or_with_a_foreign_proof_is_refused() {
    let (s, _) = service("relay");
    let c = service_claims("relay");
    let t = s.sign(&c);
    let r = request(&t, b"{}");
    // Garbage instead of a proof.
    assert_eq!(
        verify_proof("", &r, NOW, c.cnf.as_deref()),
        Err(ProofError::Malformed)
    );
    // Signed by another key.
    let thief = DeviceKey::from_seed(&[66; 32]);
    let h = thief.prove_with_nonce(&r, NOW, NONCE).unwrap();
    assert_eq!(
        verify_proof(&h, &r, NOW, c.cnf.as_deref()),
        Err(ProofError::WrongKey)
    );
    // The thief's key with the victim's public key in the header.
    let victim = device();
    let forged = format!(
        "kp1.{}.{}",
        B64.encode(victim.public_key()),
        h.splitn(3, '.').nth(2).unwrap()
    );
    assert_eq!(
        verify_proof(&forged, &r, NOW, c.cnf.as_deref()),
        Err(ProofError::BadSignature)
    );
}

#[test]
fn proof_is_bound_to_method_path_body_and_token() {
    let (s, _) = service("relay");
    let t = s.sign(&service_claims("relay"));
    let other_token = s.sign(&Claims {
        jti: "other".into(),
        ..service_claims("relay")
    });
    let k = device();
    let cnf = k.thumbprint();
    let r = request(&t, b"{\"a\":1}");
    let h = k.prove_with_nonce(&r, NOW, NONCE).unwrap();
    assert!(verify_proof(&h, &r, NOW, Some(&cnf)).is_ok());
    for changed in [
        ProofRequest { method: "GET", ..r },
        ProofRequest {
            path: "/v1/ai/complete",
            ..r
        },
        ProofRequest {
            body: b"{\"a\":2}",
            ..r
        },
        ProofRequest {
            token: Some(&other_token),
            ..r
        },
        ProofRequest { token: None, ..r },
    ] {
        assert_eq!(
            verify_proof(&h, &changed, NOW, Some(&cnf)),
            Err(ProofError::BadSignature)
        );
    }
}

#[test]
fn old_and_future_proofs_are_refused() {
    let k = device();
    let t = "kl2.x";
    let r = request(t, b"");
    let old = k
        .prove_with_nonce(&r, NOW - PROOF_WINDOW_MS - 1, NONCE)
        .unwrap();
    assert_eq!(
        verify_proof(&old, &r, NOW, Some(&k.thumbprint())),
        Err(ProofError::Stale)
    );
    let future = k
        .prove_with_nonce(&r, NOW + PROOF_WINDOW_MS + 1, NONCE)
        .unwrap();
    assert_eq!(
        verify_proof(&future, &r, NOW, Some(&k.thumbprint())),
        Err(ProofError::Stale)
    );
}

/// QA-024: one spelling per proof — a time with leading zeros would be a
/// second header with the same signature.
#[test]
fn proof_time_has_one_spelling() {
    let k = device();
    let r = request("t", b"");
    let h = k.prove_with_nonce(&r, NOW, NONCE).unwrap();
    let parts: Vec<&str> = h.split('.').collect();
    let padded = format!(
        "{}.{}.0{}.{}.{}",
        parts[0], parts[1], parts[2], parts[3], parts[4]
    );
    assert_eq!(
        verify_proof(&padded, &r, NOW, None),
        Err(ProofError::Malformed)
    );
    assert!(verify_proof(&h, &r, NOW, None).is_ok());
    assert_eq!(
        k.prove_with_nonce(&r, -1, NONCE),
        Err(ProofError::Malformed)
    );
}

#[test]
fn proof_header_shapes_are_refused() {
    let k = device();
    let r = request("t", b"");
    let h = k.prove_with_nonce(&r, NOW, NONCE).unwrap();
    for bad in [
        h.replacen("kp1", "kp2", 1),
        format!("{h}.x"),
        h.replacen(NONCE, "short", 1),
        h.replacen(&NOW.to_string(), "-1", 1),
        "x".repeat(600),
    ] {
        assert!(verify_proof(&bad, &r, NOW, None).is_err(), "{bad}");
    }
    // Bad nonce or path cannot even be signed.
    assert!(k.prove_with_nonce(&r, NOW, "bad nonce!").is_err());
    assert!(
        k.prove_with_nonce(
            &ProofRequest {
                path: "no-slash",
                ..r
            },
            NOW,
            NONCE
        )
        .is_err()
    );
}

#[test]
fn thumbprint_is_sha256_of_the_key() {
    let k = device();
    assert_eq!(k.thumbprint(), thumbprint(&k.public_key()));
    assert_eq!(k.thumbprint().len(), 43);
}

// --- fuzzing of the parsers (item 2: "Фаззинг разбора токена") ----------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(512))]

    #[test]
    fn arbitrary_tokens_never_panic_or_verify(s in "\\PC{0,600}") {
        let (_, v) = app();
        prop_assert!(v.verify(&s, NOW).is_err());
        let (_, relay) = service("relay");
        prop_assert!(relay.verify(&s, NOW).is_err());
    }

    #[test]
    fn structured_garbage_never_verifies(
        kid in "[A-Za-z0-9_-]{0,16}",
        body in "[A-Za-z0-9_-]{0,200}",
        sig in "[A-Za-z0-9_-]{0,100}",
    ) {
        let (_, v) = app();
        let token = format!("kl2.{kid}.{body}.{sig}");
        prop_assert!(v.verify(&token, NOW).is_err());
    }

    #[test]
    fn mutated_valid_tokens_never_verify(pos in 0usize..400, byte in 0x21u8..0x7f) {
        let (s, v) = app();
        let t = s.sign(&app_claims());
        let pos = pos % t.len();
        let mut b = t.clone().into_bytes();
        prop_assume!(b[pos] != byte);
        b[pos] = byte;
        let m = String::from_utf8(b).unwrap();
        // Base64 may decode two strings to the same bytes only in the
        // padding bits of the last character; anything else must fail.
        if let Ok(c) = v.verify(&m, NOW) {
            prop_assert_eq!(c, app_claims());
        }
    }

    #[test]
    fn arbitrary_proofs_never_panic_or_verify(s in "\\PC{0,600}") {
        let r = request("t", b"");
        prop_assert!(verify_proof(&s, &r, NOW, None).is_err());
    }
}
