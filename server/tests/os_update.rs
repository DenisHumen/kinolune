// SPDX-License-Identifier: MPL-2.0
//! DIST-035: the server of a NAS with Kinolune OS passes the updates of the
//! system to its administrators — against a fake update agent that speaks
//! the API of `distro/updated` over a unix socket. Anything else of the
//! agent stays out of reach; without the agent there is nothing (404).
#![cfg(unix)]

use std::net::SocketAddr;
use std::path::Path;
use std::sync::{Arc, Mutex};

use pa_server::config::{MetadataConfig, TlsConfig, UpdatesConfig};
use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpStream, UnixListener};
use tokio::sync::oneshot;

const PATH: &str = "/api/v1/system/update";

/// What the fake agent was asked, as `METHOD path body`.
type Asked = Arc<Mutex<Vec<String>>>;

/// The agent: one update waits, `download` is refused as busy.
fn agent(socket: &Path) -> Asked {
    let listener = UnixListener::bind(socket).unwrap();
    let asked = Asked::default();
    let log = asked.clone();
    let state = Arc::new(Mutex::new(json!({
        "os_version": "45.1",
        "booted": {"digest": "sha256:a", "version": "45.1"},
        "rollback": {"digest": "sha256:0", "version": "45.0"},
        "rollback_queued": false,
        "update": {
            "state": "available",
            "current_version": "45.1",
            "available": {"digest": "sha256:b", "version": "45.2"},
            "pending_apply": false,
            "operation": null,
        },
        "settings": {"channel": "stable", "auto": "download", "window": "03:00-05:00"},
    })));
    tokio::spawn(async move {
        loop {
            let (mut stream, _) = listener.accept().await.unwrap();
            let (log, state) = (log.clone(), state.clone());
            tokio::spawn(async move {
                let request = read_request(&mut stream).await;
                let (head, body) = request.split_once("\r\n\r\n").unwrap();
                let line = head.lines().next().unwrap();
                let call = line.rsplit_once(' ').unwrap().0.to_owned();
                if call != "GET /v1/status" {
                    log.lock().unwrap().push(format!("{call} {body}"));
                }
                let (status, answer) = {
                    let mut s = state.lock().unwrap();
                    match call.as_str() {
                        "GET /v1/status" => ("200 OK", s.clone()),
                        "POST /v1/update/download" => (
                            "409 Conflict",
                            json!({"error": "another operation is in progress", "code": "busy"}),
                        ),
                        "POST /v1/update/apply" if body.contains("maintenance") => {
                            s["update"]["pending_apply"] = json!(true);
                            ("202 Accepted", json!({}))
                        }
                        "DELETE /v1/update/apply" => {
                            s["update"]["pending_apply"] = json!(false);
                            ("200 OK", json!({}))
                        }
                        "PUT /v1/settings" => {
                            let new: Value = serde_json::from_str(body).unwrap();
                            if new["channel"] == "nightly" {
                                (
                                    "400 Bad Request",
                                    json!({"error": "unknown channel", "code": "bad_request"}),
                                )
                            } else {
                                for (k, v) in new.as_object().unwrap() {
                                    s["settings"][k] = v.clone();
                                }
                                ("200 OK", s["settings"].clone())
                            }
                        }
                        _ => ("202 Accepted", json!({})),
                    }
                };
                let answer = answer.to_string();
                let text = format!(
                    "HTTP/1.0 {status}\r\nContent-Type: application/json\r\n\
                     Content-Length: {}\r\n\r\n{answer}",
                    answer.len()
                );
                let _ = stream.write_all(text.as_bytes()).await;
            });
        }
    });
    asked
}

async fn read_request(stream: &mut tokio::net::UnixStream) -> String {
    let mut raw = Vec::new();
    let mut chunk = [0u8; 1024];
    loop {
        let n = stream.read(&mut chunk).await.unwrap();
        raw.extend_from_slice(&chunk[..n]);
        let text = String::from_utf8_lossy(&raw).into_owned();
        if let Some((head, body)) = text.split_once("\r\n\r\n") {
            let length: usize = head
                .lines()
                .find_map(|l| l.strip_prefix("Content-Length: "))
                .map_or(0, |l| l.parse().unwrap());
            if body.len() >= length || n == 0 {
                return text;
            }
        }
    }
}

async fn http(
    addr: SocketAddr,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> (u16, Value) {
    let body = body.map(|b| b.to_string()).unwrap_or_default();
    // HTTP/1.0: the answer is never chunked.
    let mut request = format!(
        "{method} {path} HTTP/1.0\r\nHost: localhost\r\n\
         Content-Type: application/json\r\nContent-Length: {}\r\n",
        body.len()
    );
    if let Some(token) = token {
        request.push_str(&format!("Authorization: Bearer {token}\r\n"));
    }
    request.push_str("\r\n");
    request.push_str(&body);
    let mut stream = TcpStream::connect(addr).await.unwrap();
    stream.write_all(request.as_bytes()).await.unwrap();
    let mut raw = Vec::new();
    stream.read_to_end(&mut raw).await.unwrap();
    let text = String::from_utf8_lossy(&raw).into_owned();
    let status = text.split(' ').nth(1).unwrap().parse().unwrap();
    let body = text.split_once("\r\n\r\n").unwrap().1;
    (status, serde_json::from_str(body).unwrap_or(Value::Null))
}

/// A server with an administrator and a user; their tokens.
async fn server(dir: &Path, socket: &Path) -> (SocketAddr, String, String, oneshot::Sender<()>) {
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: TlsConfig {
            enabled: false,
            ..Default::default()
        },
        metadata: MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        updates: UpdatesConfig {
            compat_check: false,
            os_agent: socket.to_owned(),
            ..Default::default()
        },
        ..Config::default()
    };
    let data = dir.join("data");
    std::fs::create_dir_all(&data).unwrap();
    let server = Server::bind(&config, &data).await.unwrap();
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let (code, v) = http(
        addr,
        "POST",
        "/api/v1/auth/setup",
        None,
        Some(json!({"name": "Admin", "password": "correct horse battery"})),
    )
    .await;
    assert_eq!(code, 201, "{v}");
    let admin = v["tokens"]["access_token"].as_str().unwrap().to_owned();
    let kira = json!({"name": "Kira", "password": "kira's own password"});
    let (code, v) = http(
        addr,
        "POST",
        "/api/v1/users",
        Some(&admin),
        Some(kira.clone()),
    )
    .await;
    assert_eq!(code, 201, "{v}");
    let (_, v) = http(addr, "POST", "/api/v1/auth/login", None, Some(kira)).await;
    let user = v["access_token"]
        .as_str()
        .or_else(|| v["tokens"]["access_token"].as_str())
        .unwrap()
        .to_owned();
    (addr, admin, user, stop)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn an_administrator_updates_the_system() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("api.sock");
    let asked = agent(&socket);
    let (addr, admin, _, _stop) = server(dir.path(), &socket).await;

    let (code, v) = http(addr, "GET", PATH, Some(&admin), None).await;
    assert_eq!(code, 200, "{v}");
    assert_eq!(v["state"], "available");
    assert_eq!(v["version"], "45.1");
    assert_eq!(v["available_version"], "45.2");
    assert_eq!(v["previous_version"], "45.0");
    assert_eq!(v["channel"], "stable");
    assert_eq!(v["watching"], 0);
    assert!(v["disks_busy"].is_boolean(), "{v}");

    let act = |action: &'static str| {
        let admin = admin.clone();
        async move {
            http(
                addr,
                "POST",
                PATH,
                Some(&admin),
                Some(json!({"action": action})),
            )
            .await
        }
    };
    assert_eq!(act("check").await.0, 200);
    let (code, v) = act("install_later").await;
    assert_eq!((code, &v["install_later"]), (200, &json!(true)));
    let (code, v) = act("cancel").await;
    assert_eq!((code, &v["install_later"]), (200, &json!(false)));
    assert_eq!(act("install").await.0, 200);
    assert_eq!(act("rollback").await.0, 200);
    // The agent's refusal comes in its own words.
    let (code, v) = act("download").await;
    assert_eq!(code, 409);
    assert_eq!(v["error"], "another operation is in progress");

    let (code, v) = http(
        addr,
        "PUT",
        PATH,
        Some(&admin),
        Some(json!({"channel": "beta"})),
    )
    .await;
    assert_eq!(code, 200, "{v}");
    assert_eq!(
        (&v["channel"], &v["auto"]),
        (&json!("beta"), &json!("download"))
    );
    let (code, v) = http(
        addr,
        "PUT",
        PATH,
        Some(&admin),
        Some(json!({"channel": "nightly"})),
    )
    .await;
    assert_eq!((code, &v["error"]), (400, &json!("unknown channel")));

    assert_eq!(
        *asked.lock().unwrap(),
        [
            "POST /v1/update/check ",
            r#"POST /v1/update/apply {"when":"maintenance"}"#,
            "DELETE /v1/update/apply ",
            r#"POST /v1/update/apply {"when":"now"}"#,
            r#"POST /v1/rollback {"reboot":true}"#,
            "POST /v1/update/download ",
            r#"PUT /v1/settings {"channel":"beta"}"#,
            r#"PUT /v1/settings {"channel":"nightly"}"#,
        ]
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn nobody_else_reaches_the_agent() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("api.sock");
    let asked = agent(&socket);
    let (addr, admin, user, _stop) = server(dir.path(), &socket).await;

    let install = || Some(json!({"action": "install"}));
    for (token, want) in [(None, 401), (Some(user.as_str()), 403)] {
        assert_eq!(http(addr, "GET", PATH, token, None).await.0, want);
        assert_eq!(http(addr, "POST", PATH, token, install()).await.0, want);
        let off = Some(json!({"auto": "off"}));
        assert_eq!(http(addr, "PUT", PATH, token, off).await.0, want);
    }
    // Only what the API knows goes on.
    for (method, body) in [
        ("POST", json!({"action": "/v1/settings"})),
        ("POST", json!({"action": "install", "when": "now"})),
        ("PUT", json!({"channel": "beta", "image": "evil"})),
    ] {
        let (code, _) = http(addr, method, PATH, Some(&admin), Some(body)).await;
        assert_eq!(code, 400);
    }
    assert!(asked.lock().unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn without_the_system_there_is_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("api.sock");
    let (addr, admin, _, _stop) = server(dir.path(), &socket).await;
    let (code, v) = http(addr, "GET", PATH, Some(&admin), None).await;
    assert_eq!(code, 404);
    assert_eq!(v["error"], "this server does not run on Kinolune OS");

    // A socket nobody listens on: the agent is broken, not absent.
    drop(std::os::unix::net::UnixListener::bind(&socket).unwrap());
    let (code, _) = http(addr, "GET", PATH, Some(&admin), None).await;
    assert_eq!(code, 502);
}
