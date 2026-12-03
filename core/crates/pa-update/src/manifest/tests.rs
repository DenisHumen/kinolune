// SPDX-License-Identifier: MPL-2.0
//! Keys here are THROWAWAY TEST KEYS generated in the test run.

use super::*;
use crate::tests::TestSigner;

/// Written by tools/release/release_manifest.py (its test checks the same
/// file): the contract between the generator and the clients.
const FIXTURE: &str = include_str!("../../testdata/releases.json");

fn signed(body: &str) -> (TestSigner, String) {
    let s = TestSigner::generate();
    let sig = s.sign_file(body.as_bytes(), MANIFEST_FILE);
    (s, sig)
}

fn stable_body() -> String {
    FIXTURE
        .replace("0.1.0-alpha.24", "0.1.0")
        .replace("\"channel\": \"beta\"", "\"channel\": \"stable\"")
        .replace("\"prerelease\": true", "\"prerelease\": false")
}

#[test]
fn generator_output_verifies_on_beta() {
    let (s, sig) = signed(FIXTURE);
    let m = verify_manifest(
        FIXTURE.as_bytes(),
        Some(&sig),
        &s.public_b64(),
        Channel::Beta,
    )
    .unwrap();
    assert_eq!(m.version, "0.1.0-alpha.24");
    assert_eq!(m.channel, Channel::Beta);
    assert_eq!(m.assets.len(), 2);
    let a = m
        .asset("kinolune-0.1.0-alpha.24-linux-x86_64.AppImage")
        .unwrap();
    assert_eq!(a.size, 9);
}

#[test]
fn stable_client_refuses_a_prerelease() {
    let (s, sig) = signed(FIXTURE);
    let err = verify_manifest(
        FIXTURE.as_bytes(),
        Some(&sig),
        &s.public_b64(),
        Channel::Stable,
    )
    .unwrap_err();
    assert!(matches!(err, ManifestError::WrongChannel { .. }), "{err}");
}

#[test]
fn stable_release_is_for_both_channels() {
    let body = stable_body();
    let (s, sig) = signed(&body);
    for ch in [Channel::Stable, Channel::Beta] {
        let m = verify_manifest(body.as_bytes(), Some(&sig), &s.public_b64(), ch).unwrap();
        assert_eq!(m.channel, Channel::Stable);
    }
}

#[test]
fn unsigned_or_tampered_is_refused() {
    let (s, sig) = signed(FIXTURE);
    let key = s.public_b64();
    assert!(matches!(
        verify_manifest(FIXTURE.as_bytes(), None, &key, Channel::Beta),
        Err(ManifestError::SignatureMissing)
    ));
    let tampered = FIXTURE.replace("\"size\": 9", "\"size\": 10");
    assert!(matches!(
        verify_manifest(tampered.as_bytes(), Some(&sig), &key, Channel::Beta),
        Err(ManifestError::BadSignature(_))
    ));
    let other = TestSigner::generate();
    assert!(matches!(
        verify_manifest(
            FIXTURE.as_bytes(),
            Some(&sig),
            &other.public_b64(),
            Channel::Beta
        ),
        Err(ManifestError::BadSignature(_))
    ));
}

#[test]
fn signature_of_another_file_is_refused() {
    let s = TestSigner::generate();
    let sig = s.sign_file(FIXTURE.as_bytes(), crate::SUMS_FILE);
    assert!(matches!(
        verify_manifest(
            FIXTURE.as_bytes(),
            Some(&sig),
            &s.public_b64(),
            Channel::Beta
        ),
        Err(ManifestError::BadSignature(_))
    ));
}

#[test]
fn bad_key_is_reported() {
    let (_, sig) = signed(FIXTURE);
    assert!(matches!(
        verify_manifest(FIXTURE.as_bytes(), Some(&sig), "nonsense", Channel::Beta),
        Err(ManifestError::BadKey(_))
    ));
}

#[test]
fn newer_schema_is_unsupported() {
    let body = FIXTURE.replace("\"schema\": 1", "\"schema\": 2");
    let (s, sig) = signed(&body);
    assert!(matches!(
        verify_manifest(body.as_bytes(), Some(&sig), &s.public_b64(), Channel::Beta),
        Err(ManifestError::UnsupportedSchema(2))
    ));
}

#[test]
fn signed_but_inconsistent_is_invalid() {
    let cases = [
        FIXTURE.replace("\"product\": \"app\"", "\"product\": \"server\""),
        FIXTURE.replace(
            "\"tag\": \"app-v0.1.0-alpha.24\"",
            "\"tag\": \"app-v9.9.9\"",
        ),
        FIXTURE.replace("\"prerelease\": true", "\"prerelease\": false"),
        FIXTURE.replace("\"channel\": \"beta\"", "\"channel\": \"stable\""),
        FIXTURE.replace(
            "\"name\": \"kinolune-0.1.0-alpha.24-windows-x64-setup.exe\"",
            "\"name\": \"../setup.exe\"",
        ),
        FIXTURE.replace(
            "\"name\": \"kinolune-0.1.0-alpha.24-windows-x64-setup.exe\"",
            "\"name\": \"kinolune-0.1.0-alpha.24-linux-x86_64.AppImage\"",
        ),
        FIXTURE.replace("7e462834", "XXXXXXXX"),
        FIXTURE.replace(
            "https://github.com/DenisHumen/kinolune/releases/download",
            "http://example.invalid",
        ),
        FIXTURE.replace("\"version\": \"0.1.0-alpha.24\"", "\"version\": \"0.1\""),
    ];
    for body in cases {
        assert_ne!(body, FIXTURE, "case did not change the fixture");
        let (s, sig) = signed(&body);
        let r = verify_manifest(body.as_bytes(), Some(&sig), &s.public_b64(), Channel::Beta);
        assert!(matches!(r, Err(ManifestError::Invalid(_))), "{r:?}");
    }
}

#[test]
fn sha256sums_round_trip_through_the_sums_parser() {
    let (s, sig) = signed(FIXTURE);
    let m = verify_manifest(
        FIXTURE.as_bytes(),
        Some(&sig),
        &s.public_b64(),
        Channel::Beta,
    )
    .unwrap();
    let sums = crate::Sha256Sums::parse(m.sha256sums().as_bytes()).unwrap();
    assert_eq!(sums.names().count(), 2);
}

#[test]
fn urls_point_at_pages() {
    assert_eq!(
        manifest_url(Channel::Beta),
        "https://denishumen.github.io/kinolune/updates/app/beta/releases.json"
    );
    assert!(manifest_url(Channel::Stable).ends_with("/updates/app/stable/releases.json"));
}
