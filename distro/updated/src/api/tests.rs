// SPDX-License-Identifier: MPL-2.0

//! The real agent on a fake bootc, over a real unix socket.

use std::sync::Mutex;

use async_trait::async_trait;
use tempfile::TempDir;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::task::JoinHandle;

use super::*;
use crate::agent::{Config, Machine};
use crate::bootc;
use crate::log::Format;
use crate::log::tests::Buffer;
use crate::settings::AutoMode;
use crate::testing::fakebootc::{FakeBootc, Image, image};
use crate::veto;

const REF: &str = "ghcr.io/denishumen/alpha-os:stable";
const V2: Image = image("sha256:v2", "45.2");

struct Restarts(Arc<FakeBootc>);

#[async_trait]
impl Machine for Restarts {
    async fn reboot(&self, _: &CancellationToken) -> Result<(), String> {
        self.0.boot();
        Ok(())
    }
    async fn healthy(&self, _: &CancellationToken) -> bool {
        true
    }
}

/// Answers `allow` and remembers whom it was asked about.
#[derive(Default)]
struct FakeAuth {
    allow: bool,
    asked: Mutex<Vec<Peer>>,
}

#[async_trait]
impl Authorizer for FakeAuth {
    async fn allowed(&self, _: &CancellationToken, peer: Peer) -> Result<bool, String> {
        self.asked.lock().unwrap().push(peer);
        Ok(self.allow)
    }
}

struct Fixture {
    dir: TempDir,
    fb: Arc<FakeBootc>,
    agent: Arc<Agent>,
    logs: Buffer,
    stop: CancellationToken,
    /// The loop that accepts connections.
    accepts: JoinHandle<()>,
}

impl Fixture {
    async fn admin() -> Fixture {
        Fixture::new(Door::Admin).await
    }

    async fn session(auth: &Arc<FakeAuth>) -> Fixture {
        Fixture::new(Door::Session(auth.clone())).await
    }

    async fn new(door: Door) -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let fb = Arc::new(FakeBootc::new(REF, image("sha256:v1", "45.1")));
        let (logs, stop) = (Buffer::default(), CancellationToken::new());
        let config = Config {
            state_dir: dir.path().join("state"),
            default_auto: AutoMode::Install,
            check_interval: Duration::from_secs(3600),
            default_repo: String::new(),
            os_version: String::new(),
            log: logs.log(Format::Json),
            var_snap: None,
            rollout: None,
            veto: Box::new(veto::All(Vec::new())),
            machine: Box::new(Restarts(fb.clone())),
            now: jiff::Timestamp::now,
            cancel: stop.clone(),
        };
        let client = bootc::Client {
            runner: fb.clone(),
            enforce_signature_policy: false,
        };
        let agent = Agent::new(config, client);
        agent.start().await;
        let server = Server {
            agent: agent.clone(),
            log: logs.log(Format::Json),
            stop: stop.clone(),
            connections: TaskTracker::new(),
        };
        let listener = UnixListener::bind(dir.path().join("sock")).unwrap();
        let accepts = tokio::spawn(Arc::new(server).serve(listener, door));
        Fixture {
            dir,
            fb,
            agent,
            logs,
            stop,
            accepts,
        }
    }

    /// Sends bytes and returns the whole answer.
    async fn raw(&self, request: &str) -> String {
        let mut stream = UnixStream::connect(self.dir.path().join("sock"))
            .await
            .unwrap();
        stream.write_all(request.as_bytes()).await.unwrap();
        stream.shutdown().await.unwrap(); // the client says no more, and is answered
        let mut answer = String::new();
        stream.read_to_string(&mut answer).await.unwrap();
        answer
    }

    async fn ask(&self, method: &str, path: &str, body: &str) -> (u16, Value) {
        let length = body.len();
        let answer = self
            .raw(&format!(
                "{method} {path} HTTP/1.1\r\nHost: x\r\nContent-Length: {length}\r\n\r\n{body}"
            ))
            .await;
        let (head, body) = answer.split_once("\r\n\r\n").unwrap();
        let status: u16 = head.split(' ').nth(1).unwrap().parse().unwrap();
        if !matches!(status, 404 | 405) {
            assert!(
                head.contains("content-type: application/json\r\ncache-control: no-store"),
                "{head}"
            );
            assert!(body.ends_with("}\n"), "{body}");
        }
        (status, serde_json::from_str(body).unwrap_or_default())
    }

    /// Like `ask`, and waits for the operation it starts.
    async fn run(&self, method: &str, path: &str, body: &str) -> u16 {
        let (status, _) = self.ask(method, path, body).await;
        self.agent.wait().await;
        status
    }
}

#[tokio::test]
async fn health_and_status() {
    let f = Fixture::admin().await;
    assert_eq!(
        f.ask("GET", "/healthz", "").await,
        (200, json!({"service": "alpha-updated", "status": "ok"}))
    );
    let (code, mut m) = f.ask("GET", "/v1/status", "").await;
    assert_eq!(code, 200);
    assert!(m.as_object_mut().unwrap().remove("next_window").is_some());
    assert_eq!(
        m,
        json!({
            "tracking": REF,
            "booted": {"image": REF, "version": "45.1", "digest": "sha256:v1", "timestamp": "2026-11-20T03:00:00Z"},
            "rollback_queued": false,
            "update": {"state": "up-to-date", "current_version": "45.1", "pending_apply": false, "operation": null},
            "settings": {"channel": "stable", "auto": "install", "window": "03:00-05:00"},
        })
    );
}

#[tokio::test]
async fn check_download_install() {
    let f = Fixture::admin().await;
    f.fb.publish(REF, V2);
    let (code, m) = f.ask("POST", "/v1/update/check", "").await;
    assert_eq!(
        (code, &m["operation"]["kind"], &m["operation"]["auto"]),
        (202, &json!("check"), &json!(false))
    );
    f.agent.wait().await;
    let (_, m) = f.ask("GET", "/v1/update", "").await;
    assert_eq!(
        (&m["state"], &m["available"]["version"]),
        (&json!("available"), &json!("45.2"))
    );
    assert_eq!(f.run("POST", "/v1/update/download", "").await, 202);
    assert_eq!(
        f.ask("GET", "/v1/update", "").await.1["state"],
        "downloaded"
    );

    let apply = "/v1/update/apply";
    assert_eq!(
        f.ask("POST", apply, r#"{"when":"maintenance"}"#).await,
        (202, json!({"pending_apply": true}))
    );
    assert_eq!(
        f.ask("DELETE", apply, "").await,
        (200, json!({"pending_apply": false}))
    );
    let (code, m) = f.ask("POST", apply, r#"{"when":"later"}"#).await;
    assert_eq!((code, &m["code"]), (400, &json!("bad_request")));
    let (code, m) = f.ask("POST", apply, r#"{"older":true}"#).await;
    assert_eq!(
        (code, m),
        (
            409,
            json!({"error": "no update to apply", "code": "conflict"})
        )
    );
    assert_eq!(f.run("POST", apply, r#"{"when":"now"}"#).await, 202);
    assert_eq!(f.fb.booted(), "sha256:v2");
    // Changes are logged with the peer.
    let uid = rustix::process::getuid().as_raw();
    let want = format!(
        r#""msg":"api request","method":"POST","path":"/v1/update/apply","uid":{uid},"gid":"#
    );
    assert!(f.logs.text().contains(&want), "{}", f.logs.text());
}

#[tokio::test]
async fn rollback_without_a_body() {
    let f = Fixture::admin().await;
    for body in ["", r#"{"reboot":false}"#, "null"] {
        assert_eq!(f.run("POST", "/v1/rollback", body).await, 202, "{body}");
    }
    assert_eq!(
        f.ask("GET", "/v1/update", "").await.1["last_error"]["op"],
        "rollback"
    );
}

#[tokio::test]
async fn busy_is_409() {
    let f = Fixture::admin().await;
    let block = f.fb.block();
    assert_eq!(f.ask("POST", "/v1/update/check", "").await.0, 202);
    let (code, m) = f.ask("POST", "/v1/update/download", "").await;
    assert_eq!(
        (code, &m["code"], &m["operation"]["kind"]),
        (409, &json!("busy"), &json!("check"))
    );
    let (code, m) = f.ask("PUT", "/v1/settings", r#"{"channel":"beta"}"#).await;
    assert_eq!(
        (code, m),
        (
            409,
            json!({"error": "another operation is running", "code": "busy"})
        )
    );
    block.cancel();
    f.agent.wait().await;
}

#[tokio::test]
async fn settings() {
    let f = Fixture::admin().await;
    for body in [
        r#"{"channel":"nightly"}"#,
        r#"{"window":"25:00-01:00"}"#,
        r#"{"auto":"sometimes"}"#,
        r#"{"auto":7}"#,
        r#"{"colour":"red"}"#,
        "{",
        "",
        "[]",
    ] {
        let (code, m) = f.ask("PUT", "/v1/settings", body).await;
        assert_eq!((code, &m["code"]), (400, &json!("bad_request")), "{body}");
    }
    let want = json!({"channel": "stable", "auto": "off", "window": "23:30-01:00"});
    let answer = f
        .ask(
            "PUT",
            "/v1/settings",
            r#"{"auto":false,"window":"23:30-01:00"}"#,
        )
        .await;
    assert_eq!(answer, (200, json!({"settings": want, "operation": null})));
    assert_eq!(f.ask("GET", "/v1/settings", "").await, (200, want));
    // Another channel starts a switch.
    let beta = "ghcr.io/denishumen/alpha-os:beta";
    f.fb.publish(beta, image("sha256:b1", "45.3"));
    let (code, m) = f.ask("PUT", "/v1/settings", r#"{"channel":"beta"}"#).await;
    assert_eq!((code, &m["operation"]["kind"]), (200, &json!("switch")));
    f.agent.wait().await;
    assert_eq!(f.ask("GET", "/v1/status", "").await.1["tracking"], beta);
}

#[tokio::test]
async fn methods_and_bodies() {
    let f = Fixture::admin().await;
    for (method, path, allow) in [
        ("GET", "/v1/rollback", "POST"),
        ("POST", "/v1/status", "GET, HEAD"),
        ("DELETE", "/v1/settings", "GET, HEAD, PUT"),
        ("GET", "/v1/update/apply", "DELETE, POST"),
    ] {
        let answer = f
            .raw(&format!("{method} {path} HTTP/1.1\r\nHost: x\r\n\r\n"))
            .await;
        assert!(answer.starts_with("HTTP/1.1 405"), "{answer}");
        assert!(answer.contains(&format!("allow: {allow}\r\n")), "{answer}");
    }
    let answer = f.raw("GET /v1/nope HTTP/1.1\r\nHost: x\r\n\r\n").await;
    assert!(
        answer.starts_with("HTTP/1.1 404") && answer.ends_with("404 page not found\n"),
        "{answer}"
    );
    let answer = f.raw("HEAD /healthz HTTP/1.1\r\nHost: x\r\n\r\n").await;
    assert!(
        answer.starts_with("HTTP/1.1 200") && answer.ends_with("\r\n\r\n"),
        "{answer}"
    );
    let big = format!(r#"{{"when":"{}"}}"#, "x".repeat(MAX_BODY));
    assert_eq!(f.ask("POST", "/v1/update/apply", &big).await.0, 400);
}

/// A stop answers the request that is there and takes no more.
#[tokio::test]
async fn stop() {
    let mut f = Fixture::admin().await;
    let sock = f.dir.path().join("sock");
    let mut idle = UnixStream::connect(&sock).await.unwrap();
    idle.write_all(b"GET /healthz HTTP/1.1\r\nHost: x\r\n\r\n")
        .await
        .unwrap();
    let mut answer = [0; 15];
    idle.read_exact(&mut answer).await.unwrap();
    assert_eq!(&answer, b"HTTP/1.1 200 OK");
    f.stop.cancel();
    let mut rest = String::new();
    idle.read_to_string(&mut rest).await.unwrap(); // the connection is closed
    (&mut f.accepts).await.unwrap(); // and no other is taken
}

#[tokio::test]
async fn the_session_reads_without_asking() {
    let auth = Arc::new(FakeAuth::default());
    let f = Fixture::session(&auth).await;
    let (code, m) = f.ask("GET", "/v1/status", "").await;
    assert!(code == 200 && m["update"].is_object());
    assert!(auth.asked.lock().unwrap().is_empty());
}

#[tokio::test]
async fn the_session_updates_when_allowed() {
    let auth = Arc::new(FakeAuth {
        allow: true,
        ..Default::default()
    });
    let f = Fixture::session(&auth).await;
    f.fb.publish(REF, V2);
    assert_eq!(f.run("POST", "/v1/update/check", "").await, 202);
    assert_eq!(f.run("POST", "/v1/update/download", "").await, 202);
    assert_eq!(
        f.run("POST", "/v1/update/apply", r#"{"when":"now"}"#).await,
        202
    );
    assert_eq!(
        f.ask("GET", "/v1/status", "").await.1["booted"]["version"],
        "45.2"
    );
    // polkit was asked about this very process.
    let asked = auth.asked.lock().unwrap();
    assert_eq!(asked.len(), 3);
    assert_eq!(asked[0].pid.unsigned_abs(), std::process::id());
    assert_eq!(asked[0].uid, rustix::process::getuid().as_raw());
}

#[tokio::test]
async fn the_session_is_refused_without_polkit() {
    let f = Fixture::session(&Arc::default()).await;
    f.fb.publish(REF, V2);
    for (method, path, body) in [
        ("POST", "/v1/update/check", ""),
        ("POST", "/v1/update/download", ""),
        ("POST", "/v1/update/apply", r#"{"when":"now"}"#),
        ("DELETE", "/v1/update/apply", ""),
        ("POST", "/v1/rollback", r#"{"reboot":true}"#),
    ] {
        let (code, m) = f.ask(method, path, body).await;
        assert_eq!(
            (code, &m["code"]),
            (403, &json!("forbidden")),
            "{method} {path}"
        );
    }
    f.agent.wait().await;
    assert_eq!(f.fb.booted(), "sha256:v1");
    assert_eq!(
        f.ask("GET", "/v1/update", "").await.1["state"],
        "up-to-date"
    );
    assert!(
        f.logs
            .text()
            .contains(r#""msg":"session request refused","method":"POST""#)
    );
}

/// Never answers; says when it is asked and when nobody waits any more.
struct SilentAuth(tokio::sync::mpsc::UnboundedSender<&'static str>);

#[async_trait]
impl Authorizer for SilentAuth {
    async fn allowed(&self, gone: &CancellationToken, _: Peer) -> Result<bool, String> {
        self.0.send("asked").unwrap();
        gone.cancelled().await;
        self.0.send("gone").unwrap();
        Err("nobody waits".into())
    }
}

/// pkcheck and bootc that hang do not pile up behind clients that gave up.
#[tokio::test]
async fn a_client_that_goes_away_ends_its_question() {
    let (said, mut heard) = tokio::sync::mpsc::unbounded_channel();
    let f = Fixture::new(Door::Session(Arc::new(SilentAuth(said)))).await;
    let mut client = UnixStream::connect(f.dir.path().join("sock"))
        .await
        .unwrap();
    client
        .write_all(b"POST /v1/update/check HTTP/1.1\r\nHost: x\r\n\r\n")
        .await
        .unwrap();
    assert_eq!(heard.recv().await, Some("asked"));
    // It says no more, but waits for the answer.
    client.shutdown().await.unwrap();
    let early = timeout(Duration::from_millis(300), heard.recv()).await;
    assert!(early.is_err(), "{early:?}");
    drop(client);
    let gone = timeout(Duration::from_secs(10), heard.recv()).await;
    assert_eq!(gone, Ok(Some("gone")));
}

/// The channel, the automatic mode and the window are the administrator's.
#[tokio::test]
async fn the_session_has_no_settings() {
    let f = Fixture::session(&Arc::new(FakeAuth {
        allow: true,
        ..Default::default()
    }))
    .await;
    for method in ["GET", "PUT"] {
        assert_eq!(
            f.ask(method, "/v1/settings", r#"{"channel":"beta"}"#)
                .await
                .0,
            404
        );
    }
    assert_eq!(f.agent.settings().channel, "stable");
}
