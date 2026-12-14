// SPDX-License-Identifier: MPL-2.0
//! SUB-007 done-when: without the user turning AI on not a single request
//! leaves the device; names only with consent, paths never.

use std::sync::{Arc, Mutex};

use pa_ai::rank::{Candidate, parse_rank_reply, rank_request};
use pa_ai::{AiError, AiGate, AiProvider, AiRequest, AiSettings, AiTask, ProviderKind};
use pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_metadata::key_source::KeyFailure;
use pa_runtime::{Entitlements, Feature};

const PATH: &str = "/home/alice/Videos/Heat (1995)/Heat.1995.1080p.BluRay.mkv";
const FAKE_KEY: &str = "sk-test-not-a-real-key-0000"; // gitleaks:allow

/// Records every request; answers like an OpenAI-compatible endpoint.
#[derive(Default)]
struct Recorder {
    sent: Mutex<Vec<(HttpRequest, String)>>,
    status: u16,
}

impl Recorder {
    fn ok() -> Arc<Self> {
        Arc::new(Self {
            status: 200,
            ..Self::default()
        })
    }

    fn with_status(status: u16) -> Arc<Self> {
        Arc::new(Self {
            status,
            ..Self::default()
        })
    }

    fn count(&self) -> usize {
        self.sent.lock().unwrap().len()
    }

    fn last(&self) -> (HttpRequest, String) {
        self.sent.lock().unwrap().last().cloned().unwrap()
    }
}

impl HttpTransport for Recorder {
    fn get(&self, request: &HttpRequest) -> Result<HttpResponse, TransportError> {
        self.sent
            .lock()
            .unwrap()
            .push((request.clone(), String::new()));
        Err(TransportError("GET is not expected".into()))
    }

    fn post_json(&self, request: &HttpRequest, body: &str) -> Result<HttpResponse, TransportError> {
        self.sent
            .lock()
            .unwrap()
            .push((request.clone(), body.to_owned()));
        Ok(HttpResponse {
            status: self.status,
            headers: vec![("retry-after".into(), "7".into())],
            body: r#"{"choices":[{"message":{"role":"assistant","content":" {\"pick\": 1, \"confidence\": 0.9} "}}]}"#.into(),
        })
    }
}

struct Subscribed;

impl Entitlements for Subscribed {
    fn allows(&self, feature: Feature) -> bool {
        feature == Feature::Ai
    }
}

fn plain() -> AiRequest {
    AiRequest::new(AiTask::RankCandidates, "Answer 1.").text("1. Heat (1995)")
}

#[test]
fn nothing_is_sent_by_default() {
    let net = Recorder::ok();
    let gate = AiGate::local_free(AiSettings::default(), net.clone())
        .with_user_key(Some(FAKE_KEY))
        .with_service("https://ai.invalid/v1");
    assert_eq!(gate.kind(), ProviderKind::Off);
    assert!(!gate.is_on());
    assert_eq!(gate.name_clue(PATH, 2), None);
    let err = gate.complete(&plain()).unwrap_err();
    assert_eq!(err, AiError::Off);
    assert!(err.nothing_sent());
    assert_eq!(net.count(), 0);
}

#[test]
fn our_service_needs_the_entitlement_and_a_url() {
    let net = Recorder::ok();
    let free = AiGate::local_free(AiSettings::service(), net.clone())
        .with_service("https://ai.invalid/v1");
    assert_eq!(free.kind(), ProviderKind::Off);
    assert_eq!(free.complete(&plain()), Err(AiError::NotAllowed));

    let unconfigured = AiGate::new(AiSettings::service(), Arc::new(Subscribed), net.clone());
    assert_eq!(unconfigured.complete(&plain()), Err(AiError::NotAllowed));

    let plain_http = AiGate::new(AiSettings::service(), Arc::new(Subscribed), net.clone())
        .with_service("http://ai.invalid/v1");
    assert!(matches!(
        plain_http.complete(&plain()),
        Err(AiError::BadEndpoint(_))
    ));
    assert_eq!(net.count(), 0);

    let subscribed = AiGate::new(AiSettings::service(), Arc::new(Subscribed), net.clone())
        .with_service("https://ai.invalid/v1");
    assert_eq!(subscribed.kind(), ProviderKind::Service);
    let reply = subscribed.complete(&plain()).unwrap();
    assert_eq!(reply.via, ProviderKind::Service);
    assert_eq!(net.count(), 1);
    assert_eq!(net.last().0.url(), "https://ai.invalid/v1/chat/completions");
}

#[test]
fn own_key_mode_sends_nothing_without_a_key_or_over_plain_http() {
    let net = Recorder::ok();
    let settings = AiSettings::own_key("https://api.invalid/v1", "small");
    let no_key = AiGate::local_free(settings.clone(), net.clone()).with_user_key(Some("  "));
    assert_eq!(
        no_key.complete(&plain()),
        Err(AiError::Key(KeyFailure::NoKey))
    );
    let placeholder =
        AiGate::local_free(settings.clone(), net.clone()).with_user_key(Some("changeme"));
    assert_eq!(
        placeholder.complete(&plain()),
        Err(AiError::Key(KeyFailure::NoKey))
    );
    let lan = AiGate::local_free(
        AiSettings::own_key("http://192.168.1.5:8080/v1", "small"),
        net.clone(),
    )
    .with_user_key(Some(FAKE_KEY));
    assert!(matches!(
        lan.complete(&plain()),
        Err(AiError::BadEndpoint(_))
    ));
    assert_eq!(net.count(), 0);

    let gate = AiGate::local_free(settings, net.clone()).with_user_key(Some(FAKE_KEY));
    assert!(!format!("{gate:?}").contains(FAKE_KEY));
    assert!(!format!("{:?}", gate.provider().unwrap()).contains(FAKE_KEY));
    let reply = gate.complete(&plain()).unwrap();
    assert_eq!(reply.via, ProviderKind::OwnKey);
    let (request, body) = net.last();
    assert_eq!(request.url(), "https://api.invalid/v1/chat/completions");
    assert!(
        request
            .headers
            .contains(&("authorization".into(), format!("Bearer {FAKE_KEY}")))
    );
    assert!(!body.contains(FAKE_KEY));
    let json: serde_json::Value = serde_json::from_str(&body).unwrap();
    assert_eq!(json["model"], "small");
    assert_eq!(json["messages"][0]["content"], "Answer 1.");
}

#[test]
fn local_model_needs_no_key_and_may_use_the_lan() {
    let net = Recorder::ok();
    let gate = AiGate::local_free(
        AiSettings::local("http://192.168.1.5:11434/v1", "qwen"),
        net.clone(),
    );
    let reply = gate.complete(&plain()).unwrap();
    assert_eq!(reply.via, ProviderKind::Local);
    assert_eq!(reply.text, r#"{"pick": 1, "confidence": 0.9}"#);
    let (request, _) = net.last();
    assert!(request.headers.is_empty(), "no key, no header");

    // A key set for a local model goes to this machine only.
    let keyed = AiGate::local_free(
        AiSettings::local("http://192.168.1.5:11434/v1", "qwen"),
        net.clone(),
    )
    .with_user_key(Some(FAKE_KEY));
    assert!(matches!(
        keyed.complete(&plain()),
        Err(AiError::BadEndpoint(_))
    ));
    assert_eq!(net.count(), 1);
}

#[test]
fn names_only_with_consent_paths_never() {
    let net = Recorder::ok();
    let no_consent = AiGate::local_free(
        AiSettings::local("http://localhost:11434/v1", "qwen"),
        net.clone(),
    );
    assert_eq!(no_consent.name_clue(PATH, 2), None);

    let gate = AiGate::local_free(
        AiSettings::local("http://localhost:11434/v1", "qwen").with_names(true),
        net.clone(),
    );
    let leaky = plain().text(&format!("File: {PATH}"));
    assert_eq!(gate.complete(&leaky), Err(AiError::PathInRequest));
    let leaky_system = AiRequest::new(AiTask::RankCandidates, r"Look in C:\Users\Bob\Videos");
    assert_eq!(gate.complete(&leaky_system), Err(AiError::PathInRequest));
    assert_eq!(net.count(), 0);

    let clue = gate.name_clue(PATH, 2).unwrap();
    assert_eq!(clue.text(), "Videos/Heat (1995)/Heat.1995.1080p.BluRay.mkv");
    let candidates = [
        Candidate::new("Heat").year(1995).kind("movie"),
        Candidate::new("Heat").year(1986).kind("movie"),
    ];
    let request = rank_request(clue, &candidates).unwrap();
    let reply = gate.complete(&request).unwrap();
    let hint = parse_rank_reply(&reply.text, candidates.len()).unwrap();
    assert_eq!(hint.pick, Some(0));

    let (_, body) = net.last();
    assert!(body.contains("Heat.1995.1080p.BluRay.mkv"), "{body}");
    for private in ["/home", "alice", PATH] {
        assert!(!body.contains(private), "{private} leaked: {body}");
    }
}

/// META-020: the recognition fallback asks through the gate only with AI on
/// and consent to send names; the full path never goes into the request.
#[test]
fn rank_assistant_needs_ai_and_consent() {
    let net = Recorder::ok();
    let candidates = [
        Candidate::new("Heat").year(1995).kind("movie"),
        Candidate::new("Heat").year(1986).kind("movie"),
    ];

    let off = AiGate::local_free(AiSettings::default().with_names(true), net.clone());
    assert!(!off.rank_assistant().is_on());
    assert_eq!(
        off.rank_assistant().rank(PATH, &candidates),
        Err(AiError::Off)
    );

    let no_consent = AiGate::local_free(
        AiSettings::local("http://localhost:11434/v1", "qwen"),
        net.clone(),
    );
    assert!(!no_consent.rank_assistant().is_on());
    let err = no_consent
        .rank_assistant()
        .rank(PATH, &candidates)
        .unwrap_err();
    assert_eq!(err, AiError::NamesNotShared);
    assert!(err.nothing_sent());
    assert_eq!(net.count(), 0);

    let gate = AiGate::local_free(
        AiSettings::local("http://localhost:11434/v1", "qwen").with_names(true),
        net.clone(),
    );
    let assistant = gate.rank_assistant();
    assert!(assistant.is_on());
    assert_eq!(assistant.rank(PATH, &[]), Ok(None));
    assert_eq!(net.count(), 0, "no candidates, no request");
    let hint = assistant.rank(PATH, &candidates).unwrap().unwrap();
    assert_eq!(hint.pick, Some(0));
    assert_eq!(net.count(), 1);
    let (_, body) = net.last();
    assert!(
        body.contains("Heat (1995)/Heat.1995.1080p.BluRay.mkv"),
        "{body}"
    );
    for private in ["/home", "alice", PATH] {
        assert!(!body.contains(private), "{private} leaked: {body}");
    }
}

#[test]
fn key_and_http_errors_keep_the_shared_codes() {
    let gate = |status| {
        AiGate::local_free(
            AiSettings::own_key("https://api.invalid/v1", "small"),
            Recorder::with_status(status),
        )
        .with_user_key(Some(FAKE_KEY))
    };
    assert_eq!(
        gate(401).complete(&plain()),
        Err(AiError::Key(KeyFailure::Rejected))
    );
    let limited = gate(429).complete(&plain()).unwrap_err();
    assert_eq!(
        limited,
        AiError::Key(KeyFailure::RateLimited {
            retry_after: Some(std::time::Duration::from_secs(7))
        })
    );
    assert!(!limited.nothing_sent());
    assert_eq!(
        gate(500).complete(&plain()),
        Err(AiError::Http { status: 500 })
    );
}
