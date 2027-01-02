// SPDX-License-Identifier: MPL-2.0
//! SUB-044: signing in to an account from a server, against a small fake of
//! the backend.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_cloud::account::{AccountClient, AccountError, Provider, Session};
use serde_json::json;

mod support;
use support::{Req, Resp, Server, serve};

fn session() -> Session {
    Session {
        account_id: "acc".into(),
        token: "secret-session".into(),
    }
}

fn prove(method: &str, path: &str, body: &[u8], token: &str) -> pa_vfs::Result<String> {
    Ok(format!("{method} {path} {} {token}", body.len()))
}

fn with(answer: impl Fn(&Req) -> Resp + Send + Sync + 'static) -> (Server, AccountClient) {
    let server = serve(answer);
    let client = AccountClient::new(&server.base).unwrap();
    (server, client)
}

fn refusal(status: u16, code: &str) -> Resp {
    Resp {
        status,
        ..Resp::json(&json!({ "error": code }))
    }
}

#[test]
fn signs_in_when_the_person_is_done() {
    let asked = Arc::new(AtomicUsize::new(0));
    let count = Arc::clone(&asked);
    let (_server, client) = with(move |r| match r.path.as_str() {
        "/v1/auth/providers" => Resp::json(&json!({"providers": ["google", "other"]})),
        "/v1/auth/google/browser" => Resp::json(&json!({
            "request_id": "secret-request", "url": "https://example.org/s/1",
            "user_code": "BCDF-GHJK", "interval_s": 0, "expires_in_s": 600,
        })),
        "/v1/auth/browser/poll" => {
            assert_eq!(r.json()["request_id"], "secret-request");
            if count.fetch_add(1, Ordering::SeqCst) == 0 {
                Resp::bytes(202, b"{}".to_vec())
            } else {
                Resp::json(&json!({"account_id": "acc", "session": "secret-session"}))
            }
        }
        _ => Resp::status(404),
    });
    assert_eq!(client.providers().unwrap(), [Provider::Google]);
    let page = client.start(Provider::Google).unwrap();
    assert_eq!(page.user_code, "BCDF-GHJK");
    // Never without a pause, whatever the backend says.
    assert_eq!(page.interval, Duration::from_secs(1));
    assert_eq!(client.poll(&page).unwrap(), None);
    let got = client.poll(&page).unwrap().unwrap();
    assert!(got == session());
    for text in [format!("{page:?}"), format!("{got:?}")] {
        assert!(!text.contains("secret"), "{text}");
    }
}

#[test]
fn a_page_without_a_code_or_with_a_strange_address_is_not_shown() {
    let pages = [
        json!({"request_id": "r", "url": "https://example.org/s"}),
        json!({"request_id": "r", "url": "https://example.org/s", "user_code": "<b>hi</b>"}),
        json!({"request_id": "r", "url": "http://example.org/s", "user_code": "BCDF-GHJK"}),
        json!({"request_id": "r", "url": "javascript:alert(1)", "user_code": "BCDF-GHJK"}),
        json!({"request_id": "", "url": "https://example.org/s", "user_code": "BCDF-GHJK"}),
    ];
    for page in pages {
        let answer = page.clone();
        let (_server, client) = with(move |_| Resp::json(&answer));
        let got = client.start(Provider::Apple);
        assert!(matches!(got, Err(AccountError::Unexpected(_))), "{page}");
    }
}

#[test]
fn requests_of_the_device_carry_a_proof_of_what_is_sent() {
    let log = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&log);
    let (_server, client) = with(move |r| {
        let expected = format!("POST {} {} secret-session", r.path, r.body.len());
        assert_eq!(r.header("kinolune-proof"), Some(expected.as_str()));
        assert_eq!(r.header("authorization"), Some("Bearer secret-session"));
        seen.lock().unwrap().push((r.path.clone(), r.json()));
        Resp::json(&json!({"device_id": "d", "token": "t", "exp_ms": 5, "read_only": true}))
    });
    client.register(&session(), "key", &prove).unwrap();
    let token = client.service_token(&session(), "sync", &prove).unwrap();
    assert_eq!((token.token.as_str(), token.expires_ms), ("t", 5));
    assert!(token.read_only);
    let log = log.lock().unwrap();
    assert_eq!(log[0].0, "/v1/devices");
    assert_eq!(log[0].1["public_key"], "key");
    assert_eq!(log[1], ("/v1/service-token".into(), json!({"aud": "sync"})));
}

#[test]
fn refusals_keep_their_meaning() {
    let cases = [
        (refusal(401, "unauthorized"), AccountError::SignedOut),
        (
            refusal(401, "proof_expired"),
            AccountError::Refused("proof_expired".into()),
        ),
        (
            refusal(403, "plus_required"),
            AccountError::Refused("plus_required".into()),
        ),
        (refusal(403, "denied"), AccountError::Denied),
        (refusal(410, "expired"), AccountError::Expired),
        (refusal(429, "rate_limited"), AccountError::Busy(None)),
        (
            Resp::status(503),
            AccountError::Unreachable("HTTP 503".into()),
        ),
        (
            refusal(400, "Some <text>"),
            AccountError::Unexpected("HTTP 400".into()),
        ),
    ];
    for (answer, expected) in cases {
        let (_server, client) = with(move |_| answer.clone());
        let got = client.service_token(&session(), "sync", &prove);
        assert_eq!(got.err(), Some(expected));
    }
}

#[test]
fn a_session_that_has_ended_is_signed_out() {
    let (_server, client) = with(|r| {
        assert_eq!(r.path, "/v1/auth/logout");
        refusal(401, "unauthorized")
    });
    client.sign_out(&session()).unwrap();
}

#[test]
fn a_session_goes_only_to_a_safe_address() {
    for bad in [
        "http://example.org",
        "ftp://localhost",
        "http://localhost.example.org",
        "https://user:pass@example.org",
        "",
    ] {
        assert!(AccountClient::new(bad).is_err(), "{bad}");
    }
    for good in [
        "https://example.org/",
        "http://127.0.0.1:8960",
        "http://[::1]:1",
    ] {
        assert!(AccountClient::new(good).is_ok(), "{good}");
    }
}
