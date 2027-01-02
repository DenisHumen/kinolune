// SPDX-License-Identifier: MPL-2.0

use std::cell::Cell;
use std::sync::Arc;

use super::*;
use crate::testing::{HttpServer, plain_server};

const STABLE: &[u8] = include_bytes!("../../testdata/rollout/stable.json");
const STABLE_SIG: &[u8] = include_bytes!("../../testdata/rollout/stable.json.minisig");
const LEGACY: &[u8] = include_bytes!("../../testdata/rollout/legacy.json");
const LEGACY_SIG: &[u8] = include_bytes!("../../testdata/rollout/legacy.json.minisig");
const OTHER_SIG: &[u8] = include_bytes!("../../testdata/rollout/other.json.minisig");
const TEST_PUB: &str = include_str!("../../testdata/rollout/test.pub");
const OTHER_PUB: &str = include_str!("../../testdata/rollout/other.pub");

/// A manifest for the tests of the agent.
pub fn manifest(digest: &str, percent: i64, halt: bool) -> Manifest {
    Manifest {
        version: 1,
        channel: "stable".into(),
        digest: digest.into(),
        percent,
        halt,
        issued_at: DateTime::from_timestamp(1, 0),
        ..Default::default()
    }
}

fn key(text: &str) -> PublicKey {
    PublicKey::decode(text).unwrap()
}

fn changed(data: &[u8], from: &str, to: &str) -> Vec<u8> {
    String::from_utf8(data.to_vec())
        .unwrap()
        .replacen(from, to, 1)
        .into_bytes()
}

/// Signatures made by minisign itself verify; anything changed does not.
#[test]
fn verify_minisign_signatures() {
    let keys = [key(TEST_PUB)];
    assert_eq!(verify(STABLE, STABLE_SIG, &keys), Ok(()), "prehashed");
    assert_eq!(verify(LEGACY, LEGACY_SIG, &keys), Ok(()), "legacy");
    let bad = Err("minisign signature does not verify");
    assert_eq!(
        verify(
            &changed(STABLE, r#""percent":30"#, r#""percent":100"#),
            STABLE_SIG,
            &keys
        ),
        bad
    );
    assert_eq!(
        verify(
            STABLE,
            &changed(STABLE_SIG, "kinolune test", "kinolune tost"),
            &keys
        ),
        bad,
        "trusted comment"
    );
    assert!(verify(STABLE, OTHER_SIG, &keys).is_err(), "another key");
    assert_eq!(
        verify(STABLE, OTHER_SIG, &[key(TEST_PUB), key(OTHER_PUB)]),
        Ok(()),
        "a second trusted key"
    );
    assert_eq!(
        verify(STABLE, b"<html>", &keys),
        Err("not a minisign signature")
    );
}

#[test]
fn cohort_is_stable_and_spread() {
    assert_eq!(
        cohort("abc", "sha256:1"),
        cohort("abc\n", "sha256:1"),
        "the newline of machine-id counts"
    );
    // The same places as the agent in Go gave: nobody moves in a rollout.
    assert_eq!(
        (cohort("abc", "sha256:1"), cohort("machine-0", "sha256:v2")),
        GO_COHORTS
    );
    let mut seen = [0; 10];
    let mut moved = 0;
    for i in 0..1000 {
        let id = format!("{i:032x}");
        let c = cohort(&id, "sha256:1");
        seen[usize::try_from(c / 10).unwrap()] += 1;
        moved += usize::from(c != cohort(&id, "sha256:2"));
    }
    assert!(seen.iter().all(|n| (60..=140).contains(n)), "{seen:?}");
    assert!(moved >= 900, "{moved} of 1000 moved");
}

const GO_COHORTS: (i64, i64) = (13, 4);

/// Outside the released share a device does not update, inside it does; halt
/// stops everyone; another digest is not released.
#[test]
fn decide() {
    let find = |inside| {
        (0..)
            .map(|i| format!("device-{i}"))
            .find(|id| (cohort(id, "sha256:new") < 20) == inside)
            .unwrap()
    };
    let (inside, outside) = (find(true), find(false));
    let why = |percent, halt, id: &str, digest| {
        manifest("sha256:new", percent, halt)
            .decide(id, digest)
            .reason
    };
    assert_eq!(why(20, false, &inside, "sha256:new"), None);
    assert_eq!(why(20, false, &outside, "sha256:new"), Some(Reason::Cohort));
    assert_eq!(
        why(20, false, &inside, "sha256:other"),
        Some(Reason::NotReleased)
    );
    assert_eq!(why(100, true, &inside, "sha256:new"), Some(Reason::Halted));
    assert_eq!(why(0, false, &inside, "sha256:new"), Some(Reason::Cohort));
    assert_eq!(why(100, false, &outside, "sha256:new"), None);
    assert!(
        manifest("sha256:new", 100, false)
            .decide(&outside, "sha256:new")
            .allowed
    );
}

/// DIST-036: the release notes and the size go with the released image only.
#[test]
fn decide_carries_notes_of_the_released_image() {
    let m = Manifest::parse(
        r#"{"version":1,"channel":"stable","digest":"sha256:new","percent":100,"issued_at":"2026-12-18T10:00:00Z",
        "size":734003200,"notes":{"ru":"Быстрее сканирование","en":"Faster scans"}}"#
            .as_bytes(),
    )
    .unwrap();
    let d = m.decide("device", "sha256:new");
    assert_eq!(
        (d.size, d.notes["ru"].as_str(), d.notes["en"].as_str()),
        (734003200, "Быстрее сканирование", "Faster scans")
    );
    let d = m.decide("device", "sha256:other");
    assert!(d.notes.is_empty() && d.size == 0, "{d:?}");
}

/// Serves the manifest `stable` at /channels/ and its signature.
async fn signed_server(body: Arc<Mutex<Vec<u8>>>) -> HttpServer {
    plain_server(move |path| match path {
        "/channels/stable.json" => (200, body.lock().unwrap().clone()),
        "/channels/stable.json.minisig" => (200, STABLE_SIG.to_vec()),
        // A manifest signed for stable, served as the one of beta.
        "/wrong/beta.json" => (200, STABLE.to_vec()),
        "/wrong/beta.json.minisig" => (200, STABLE_SIG.to_vec()),
        _ => (404, Vec::new()),
    })
    .await
}

thread_local!(static NOW: Cell<i64> = const { Cell::new(1000) });

fn source(url: String) -> Source {
    Source {
        url,
        keys: vec![key(TEST_PUB)],
        machine_id: "m".into(),
        now: || DateTime::from_timestamp(NOW.get(), 0).unwrap(),
        seen: Mutex::default(),
    }
}

#[tokio::test]
async fn source_fetches_verifies_and_caches() {
    let body = Arc::new(Mutex::new(STABLE.to_vec()));
    let srv = signed_server(body.clone()).await;
    let s = source(format!("{}/channels/{{channel}}.json", srv.url));
    let m = s.manifest("stable").await.unwrap();
    assert_eq!(m.percent, 30);
    s.manifest("stable").await.unwrap();
    assert_eq!(srv.hits(), 2, "the second answer comes from memory");
    // Another channel has nothing here: no manifest, no update.
    assert_eq!(
        s.decide("beta", &m.digest).await.reason,
        Some(Reason::NoManifest)
    );
    // A changed manifest is refused once the one in memory is old.
    NOW.set(1000 + 3600);
    let forged = changed(STABLE, r#""percent":30"#, r#""percent":100"#);
    *body.lock().unwrap() = forged;
    let d = s.decide("stable", &m.digest).await;
    assert_eq!((d.allowed, d.reason), (false, Some(Reason::NoManifest)));
    assert!(d.error.contains("signature"), "{}", d.error);
}

/// An older manifest, signed as well, does not lift a halt.
#[tokio::test]
async fn source_keeps_the_newest() {
    let srv = signed_server(Arc::new(Mutex::new(STABLE.to_vec()))).await;
    let s = source(format!("{}/channels/{{channel}}.json", srv.url));
    let mut halted = manifest("sha256:1", 100, true);
    halted.issued_at = Some("2026-12-19T10:00:00Z".parse().unwrap());
    let long_ago = DateTime::from_timestamp(0, 0).unwrap();
    s.seen.lock().unwrap().insert(
        "stable".into(),
        Seen {
            manifest: halted,
            at: long_ago,
        },
    );
    assert_eq!(
        s.decide("stable", "sha256:1").await.reason,
        Some(Reason::Halted)
    );
    assert_eq!(srv.hits(), 2, "it was asked for");
}

#[tokio::test]
async fn source_checks_the_channel() {
    let srv = signed_server(Arc::default()).await;
    let s = source(format!("{}/wrong/{{channel}}.json", srv.url));
    assert!(s.manifest("beta").await.unwrap_err().contains("channel"));
}

#[test]
fn parse_rejects_bad_manifests() {
    let long = format!(r#""notes":{{"ru":"{}"}}"#, "x".repeat(9000));
    for rest in [
        r#""version":2,"channel":"stable","digest":"sha256:1","percent":1"#,
        r#""version":1,"digest":"sha256:1","percent":1"#,
        r#""version":1,"channel":"stable","digest":"md5:1","percent":1"#,
        r#""version":1,"channel":"stable","digest":"sha256:1","percent":101"#,
        r#""version":1,"channel":"stable","digest":"sha256:1","percent":1,"size":-1"#,
        &format!(r#""version":1,"channel":"stable","digest":"sha256:1","percent":1,{long}"#),
    ] {
        let body = format!(r#"{{"issued_at":"2026-12-18T10:00:00Z",{rest}}}"#);
        assert!(Manifest::parse(body.as_bytes()).is_err(), "{body}");
    }
    let no_date = br#"{"version":1,"channel":"stable","digest":"sha256:1","percent":1}"#;
    assert!(Manifest::parse(no_date).is_err());
    // A halt needs no digest.
    let halt = br#"{"version":1,"channel":"stable","halt":true,"percent":0,"issued_at":"2026-12-18T10:00:00Z"}"#;
    assert!(Manifest::parse(halt).is_ok());
}

/// DIST-012: the rollout is on only with a URL, a key and a machine id.
#[test]
fn open() {
    let dir = tempfile::tempdir().unwrap();
    let (keys, id) = (
        dir.path().join("channels.pub"),
        dir.path().join("machine-id"),
    );
    let url = "https://x/{channel}.json";
    assert!(Source::open(url, &keys, &id).is_err(), "on without a key");
    fs::write(&keys, format!("{TEST_PUB}\n{OTHER_PUB}")).unwrap();
    assert!(
        Source::open(url, &keys, &id).is_err(),
        "on without a machine id"
    );
    fs::write(&id, "0123456789abcdef\n").unwrap();
    let s = Source::open(url, &keys, &id).unwrap();
    assert_eq!(
        (s.keys.len(), s.machine_id.as_str()),
        (2, "0123456789abcdef")
    );
    assert!(Source::open("", &keys, &id).is_err(), "on without a URL");
    fs::write(&keys, "# nothing\n").unwrap();
    assert!(
        Source::open(url, &keys, &id).is_err(),
        "on with an empty key file"
    );
}
