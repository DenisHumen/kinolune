// SPDX-License-Identifier: MPL-2.0
//! Keys here are THROWAWAY TEST KEYS generated in the test run.

use super::*;
use crate::manifest::{Channel, MANIFEST_FILE, ManifestError, verify_manifest};
use crate::tests::TestSigner;

/// Written by tools/release/release_manifest.py (its test checks the same
/// file).
const FIXTURE: &str = include_str!("../../testdata/releases.json");

fn verified(body: &str) -> Result<ReleaseManifest, ManifestError> {
    let s = TestSigner::generate();
    let sig = s.sign_file(body.as_bytes(), MANIFEST_FILE);
    verify_manifest(body.as_bytes(), Some(&sig), &s.public_b64(), Channel::Beta)
}

fn api(major: u32) -> ServerApi {
    ServerApi {
        major,
        minor: 0,
        min_major: major.saturating_sub(1).max(1),
        max_major: major + 1,
    }
}

/// The fixture with the app's client at API `major`.
fn manifest(major: u32) -> ReleaseManifest {
    let mut m = verified(FIXTURE).unwrap();
    m.compat = Some(Compat {
        server_api: api(major),
        sync_protocol: SyncProtocol { version: 2, min: 1 },
    });
    m
}

#[test]
fn fixture_carries_the_compat_block() {
    let m = verified(FIXTURE).unwrap();
    let c = m.compat.expect("compat");
    assert_eq!(
        c.server_api,
        ServerApi {
            major: 1,
            minor: 9,
            min_major: 1,
            max_major: 2
        }
    );
    assert!(c.sync_protocol.accepts(1) && c.sync_protocol.accepts(2));
    assert!(!c.sync_protocol.accepts(3) && !c.sync_protocol.accepts(0));
}

#[test]
fn manifest_without_compat_still_verifies() {
    let v: serde_json::Value = serde_json::from_str(FIXTURE).unwrap();
    let mut v = v.as_object().unwrap().clone();
    v.remove("compat");
    let body = serde_json::to_string_pretty(&v).unwrap();
    let m = verified(&body).unwrap();
    assert!(m.compat.is_none());
    assert_eq!(server_advice(1, &m), ServerAdvice::Unknown);
}

#[test]
fn inconsistent_compat_is_invalid() {
    for (from, to) in [
        ("\"min_major\": 1", "\"min_major\": 3"),
        ("\"max_major\": 2", "\"max_major\": 0"),
        ("\"major\": 1,", "\"major\": 0,"),
        ("\"min\": 1", "\"min\": 3"),
        ("\"min\": 1", "\"min\": 0"),
    ] {
        let body = FIXTURE.replace(from, to);
        assert_ne!(body, FIXTURE, "{from}");
        let err = verified(&body).unwrap_err();
        assert!(matches!(err, ManifestError::Invalid(_)), "{from}: {err}");
    }
}

#[test]
fn client_and_server_within_one_major_are_compatible() {
    for server in [1, 2] {
        assert_eq!(
            client_advice(&api(1), server, Some(&manifest(1))),
            ClientAdvice::Compatible
        );
        assert_eq!(
            client_advice(&api(1), server, None),
            ClientAdvice::Compatible
        );
    }
}

#[test]
fn newer_server_asks_for_the_newer_app() {
    // App v1 window 1..=2; server v3; the newest app speaks v3 (2..=4).
    assert_eq!(
        client_advice(&api(1), 3, Some(&manifest(3))),
        ClientAdvice::UpdateApp {
            version: Some("0.1.0-alpha.24".into())
        }
    );
    // No published app speaks v5 yet.
    assert_eq!(
        client_advice(&api(1), 5, Some(&manifest(3))),
        ClientAdvice::UpdateApp { version: None }
    );
    assert_eq!(
        client_advice(&api(1), 3, None),
        ClientAdvice::UpdateApp { version: None }
    );
}

#[test]
fn old_server_asks_for_a_server_update() {
    // App v4 window 3..=5; server v1.
    assert_eq!(
        client_advice(&api(4), 1, Some(&manifest(4))),
        ClientAdvice::UpdateServer
    );
    assert_eq!(client_advice(&api(4), 1, None), ClientAdvice::UpdateServer);
}

#[test]
fn an_older_manifest_never_suggests_a_downgrade() {
    // App v4 cannot talk to server v1; the manifest's app (v2) could, but it
    // is older than us: the server must be updated, not the app downgraded.
    assert_eq!(
        client_advice(&api(4), 1, Some(&manifest(2))),
        ClientAdvice::UpdateServer
    );
}

#[test]
fn server_side_advice() {
    let m = manifest(2); // apps speak 1..=3
    for v in [1, 2, 3] {
        assert_eq!(server_advice(v, &m), ServerAdvice::Compatible, "v{v}");
    }
    let m = manifest(4); // apps speak 3..=5
    assert_eq!(
        server_advice(1, &m),
        ServerAdvice::UpdateServer {
            app_version: "0.1.0-alpha.24".into()
        }
    );
    assert_eq!(
        server_advice(7, &m),
        ServerAdvice::AheadOfApps {
            app_version: "0.1.0-alpha.24".into()
        }
    );
}
