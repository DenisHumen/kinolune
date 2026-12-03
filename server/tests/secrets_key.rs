// SPDX-License-Identifier: MPL-2.0
//! BUG-044 "done when": the key of the secrets file can live outside the
//! data directory, a copy of the data directory alone opens nothing, an old
//! data directory moves to the separate key, and `rotate-token-key` ends
//! every session.

use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use pa_server::config::{SecretsConfig, TlsConfig};
use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

const ADMIN_PASSWORD: &str = "correct horse battery";

fn config(key_file: Option<&Path>) -> Config {
    Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: TlsConfig {
            enabled: false,
            ..Default::default()
        },
        secrets: SecretsConfig {
            key_file: key_file.map(Path::to_owned),
            ..SecretsConfig::default()
        },
        ..Config::default()
    }
}

struct Running {
    addr: SocketAddr,
    stop: oneshot::Sender<()>,
    task: tokio::task::JoinHandle<Result<(), pa_server::Error>>,
}

impl Running {
    async fn start(data: &Path, key_file: Option<&Path>) -> Self {
        let server = Server::bind(&config(key_file), data).await.unwrap();
        let addr = server.local_addr().unwrap();
        let (stop, stopped) = oneshot::channel::<()>();
        let task = tokio::spawn(server.run(async {
            let _ = stopped.await;
        }));
        Self { addr, stop, task }
    }

    async fn stop(self) {
        self.stop.send(()).unwrap();
        self.task.await.unwrap().unwrap();
    }

    async fn call(
        &self,
        method: &str,
        path: &str,
        token: Option<&str>,
        body: Option<Value>,
    ) -> (u16, Value) {
        let body = body.map(|b| b.to_string()).unwrap_or_default();
        let mut request = format!(
            "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\
             Content-Type: application/json\r\nContent-Length: {}\r\n",
            body.len()
        );
        if let Some(token) = token {
            request.push_str(&format!("Authorization: Bearer {token}\r\n"));
        }
        request.push_str("\r\n");
        request.push_str(&body);
        let mut stream = TcpStream::connect(self.addr).await.unwrap();
        stream.write_all(request.as_bytes()).await.unwrap();
        let mut reply = String::new();
        stream.read_to_string(&mut reply).await.unwrap();
        let status = reply.split(' ').nth(1).unwrap().parse().unwrap();
        let body = reply.split_once("\r\n\r\n").map_or("", |(_, b)| b);
        (status, serde_json::from_str(body).unwrap_or(Value::Null))
    }

    /// Creates the administrator from loopback; returns access and refresh token.
    async fn setup_admin(&self) -> (String, String) {
        let (status, body) = self
            .call(
                "POST",
                "/api/v1/auth/setup",
                None,
                Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
            )
            .await;
        assert_eq!(status, 201, "{body}");
        let tokens = &body["tokens"];
        (
            tokens["access_token"].as_str().unwrap().to_owned(),
            tokens["refresh_token"].as_str().unwrap().to_owned(),
        )
    }

    async fn me(&self, access: &str) -> u16 {
        self.call("GET", "/api/v1/auth/me", Some(access), None)
            .await
            .0
    }

    async fn refresh(&self, refresh: &str) -> u16 {
        self.call(
            "POST",
            "/api/v1/auth/refresh",
            None,
            Some(json!({"refresh_token": refresh})),
        )
        .await
        .0
    }
}

/// A key file outside the data directory, as a Docker secret is.
fn key_file(dir: &Path, content: &str) -> PathBuf {
    let path = dir.join("kinolune-secrets.key");
    std::fs::write(&path, content).unwrap();
    path
}

fn copy_dir(from: &Path, to: &Path) {
    std::fs::create_dir_all(to).unwrap();
    for entry in std::fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        if entry.file_type().unwrap().is_dir() {
            copy_dir(&entry.path(), &to.join(entry.file_name()));
        } else {
            std::fs::copy(entry.path(), to.join(entry.file_name())).unwrap();
        }
    }
}

const KEY: &str = "4c1f0b5e9a7d3c2b8e6f1a0d5c9b7e3f2a8d6c4b1e9f7a5d3c0b8e6f4a2d1c9b\n";

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_copy_of_the_data_directory_without_the_key_opens_nothing() {
    let data = tempfile::tempdir().unwrap();
    let keys = tempfile::tempdir().unwrap();
    let key = key_file(keys.path(), KEY);

    let server = Running::start(data.path(), Some(&key)).await;
    let (access, _) = server.setup_admin().await;
    assert_eq!(server.me(&access).await, 200);
    server.stop().await;
    assert!(!data.path().join(pa_secrets::KEY_FILE).exists());

    // The stolen volume: no key file, no key next to the secrets.
    let copy = tempfile::tempdir().unwrap();
    copy_dir(data.path(), copy.path());
    let err = Server::bind(&config(None), copy.path())
        .await
        .err()
        .unwrap();
    assert!(
        err.to_string().contains("ALPHA_MEDIA_SECRETS_KEY_FILE"),
        "{err}"
    );
    assert!(
        !copy.path().join(pa_secrets::KEY_FILE).exists(),
        "no new key made"
    );
    let other_dir = tempfile::tempdir().unwrap();
    let other = key_file(other_dir.path(), &"x".repeat(40));
    assert!(
        Server::bind(&config(Some(&other)), copy.path())
            .await
            .is_err(),
        "another key does not open it"
    );

    // With its key the same copy works on another machine.
    let server = Running::start(copy.path(), Some(&key)).await;
    assert_eq!(server.me(&access).await, 200);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn an_old_data_directory_moves_to_the_separate_key() {
    let data = tempfile::tempdir().unwrap();
    let server = Running::start(data.path(), None).await;
    let (access, refresh) = server.setup_admin().await;
    server.stop().await;
    assert!(data.path().join(pa_secrets::KEY_FILE).exists());

    let keys = tempfile::tempdir().unwrap();
    let key = key_file(keys.path(), KEY);
    let server = Running::start(data.path(), Some(&key)).await;
    // Same signing key and family: tokens stay valid.
    assert_eq!(server.me(&access).await, 200);
    assert_eq!(server.refresh(&refresh).await, 200);
    server.stop().await;
    assert!(
        !data.path().join(pa_secrets::KEY_FILE).exists(),
        "the key next to the secrets is gone"
    );
}

/// Docker Compose: the server makes its key in a volume of its own on the
/// first start, keeps it afterwards and moves an old data volume to it.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_server_makes_a_missing_key_file_when_asked() {
    let data = tempfile::tempdir().unwrap();
    // An old data volume: the key next to the secrets.
    let server = Running::start(data.path(), None).await;
    let (access, _) = server.setup_admin().await;
    server.stop().await;

    let keys = tempfile::tempdir().unwrap();
    let key = keys.path().join("secrets.key");
    let mut with_create = config(Some(&key));
    with_create.secrets.create_key_file = true;
    // Without the switch a missing key file is an error.
    assert!(
        Server::bind(&config(Some(&key)), data.path())
            .await
            .is_err()
    );
    assert!(!key.exists());

    let server = Server::bind(&with_create, data.path()).await.unwrap();
    drop(server);
    let made = std::fs::read_to_string(&key).unwrap();
    assert_eq!(made.trim().len(), 64, "{made:?}");
    assert!(made.trim().bytes().all(|b| b.is_ascii_hexdigit()));
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        let mode = std::fs::metadata(&key).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o600, "{mode:o}");
    }
    assert!(!data.path().join(pa_secrets::KEY_FILE).exists(), "moved");

    // The next start keeps the key and opens the same secrets.
    let server = Server::bind(&with_create, data.path()).await.unwrap();
    drop(server);
    assert_eq!(std::fs::read_to_string(&key).unwrap(), made);
    let server = Running::start(data.path(), Some(&key)).await;
    assert_eq!(server.me(&access).await, 200);
    server.stop().await;

    // A lost key volume: a new key does not open the secrets, and the
    // server says so instead of starting over.
    std::fs::remove_file(&key).unwrap();
    assert!(Server::bind(&with_create, data.path()).await.is_err());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn rotating_the_token_key_ends_every_session() {
    let data = tempfile::tempdir().unwrap();
    let keys = tempfile::tempdir().unwrap();
    let key = key_file(keys.path(), KEY);
    let server = Running::start(data.path(), Some(&key)).await;
    let (access, refresh) = server.setup_admin().await;
    let before = server
        .call("GET", "/api/v1/auth/me", Some(&access), None)
        .await
        .1;
    server.stop().await;

    let secrets = SecretsConfig {
        key_file: Some(key.clone()),
        ..SecretsConfig::default()
    };
    let ended = tokio::task::spawn_blocking({
        let data = data.path().to_owned();
        move || pa_server::auth::Auth::rotate_signing_key(&data, &secrets)
    })
    .await
    .unwrap()
    .unwrap();
    assert!(ended >= 1, "{ended}");

    let server = Running::start(data.path(), Some(&key)).await;
    assert_eq!(server.me(&access).await, 401, "old access token");
    assert_eq!(server.refresh(&refresh).await, 401, "old refresh token");
    let (status, body) = server
        .call(
            "POST",
            "/api/v1/auth/login",
            None,
            Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
        )
        .await;
    assert_eq!(status, 200, "{body}");
    let access = body["access_token"]
        .as_str()
        .or(body["tokens"]["access_token"].as_str())
        .unwrap()
        .to_owned();
    let me = server
        .call("GET", "/api/v1/auth/me", Some(&access), None)
        .await;
    assert_eq!(me.0, 200);
    assert_eq!(me.1["user"], before["user"], "accounts are kept");
    server.stop().await;
}

/// The binary: `rotate-token-key` refuses to run beside a running server.
#[test]
fn rotate_command_waits_for_a_stopped_server() {
    let data = tempfile::tempdir().unwrap();
    let keys = tempfile::tempdir().unwrap();
    let key = key_file(keys.path(), KEY);
    let bin = env!("CARGO_BIN_EXE_alpha-media");
    let command = |args: &[&str]| {
        let mut c = Command::new(bin);
        c.args(args)
            .env_remove("ALPHA_MEDIA_CONFIG")
            .env_remove("CREDENTIALS_DIRECTORY")
            .env("ALPHA_MEDIA_DATA_DIR", data.path())
            .env("ALPHA_MEDIA_SECRETS_KEY_FILE", &key)
            .env("ALPHA_MEDIA_LISTEN", "127.0.0.1:0")
            .env("ALPHA_MEDIA_TLS", "off")
            .env("ALPHA_MEDIA_MDNS", "off")
            .env("ALPHA_MEDIA_METADATA", "off")
            .env("ALPHA_MEDIA_TRANSCODE", "off")
            .stdin(Stdio::null());
        c
    };

    let mut server = command(&[])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    // The lock is taken before the server opens its databases.
    let deadline = Instant::now() + Duration::from_secs(60);
    while !data.path().join("auth.sqlite3").exists() {
        assert!(Instant::now() < deadline, "the server did not start");
        assert!(server.try_wait().unwrap().is_none(), "the server exited");
        std::thread::sleep(Duration::from_millis(50));
    }
    let busy = command(&["rotate-token-key"]).output().unwrap();
    let _ = server.kill();
    let _ = server.wait();
    assert!(!busy.status.success());
    let stderr = String::from_utf8_lossy(&busy.stderr);
    assert!(stderr.contains("stop it first"), "{stderr}");

    let done = command(&["rotate-token-key"]).output().unwrap();
    let stdout = String::from_utf8_lossy(&done.stdout);
    assert!(
        done.status.success(),
        "{stdout}{}",
        String::from_utf8_lossy(&done.stderr)
    );
    assert!(stdout.contains("session(s) ended"), "{stdout}");
    // Never the key itself in the output.
    assert!(
        !stdout.contains(KEY.trim()) && !String::from_utf8_lossy(&done.stderr).contains(KEY.trim())
    );
}
