// SPDX-License-Identifier: MPL-2.0
//! DIST-048: on Kinolune OS the computer and the films have one sign-in. The
//! web administration of the system comes in by a door of its own, the
//! password is checked by the helper of the system, and nobody else gets in.

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::sync::oneshot;

/// The people of a made-up computer: name, password, groups.
type People = Arc<Mutex<Vec<(&'static str, &'static str, Vec<&'static str>)>>>;

/// Stands in for `alpha-admin-auth`.
fn helper(socket: &Path, people: People) {
    let listener = UnixListener::bind(socket).unwrap();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let mut line = String::new();
            BufReader::new(stream.try_clone().unwrap())
                .read_line(&mut line)
                .unwrap();
            let ask: Value = serde_json::from_str(&line).unwrap();
            let people = people.lock().unwrap();
            let answer = people
                .iter()
                .find(|(name, password, _)| ask["user"] == *name && ask["password"] == *password)
                .map_or(
                    json!({ "ok": false, "error": "denied" }),
                    |(name, _, groups)| json!({ "ok": true, "user": name, "uid": 1000, "groups": groups }),
                );
            writeln!(stream, "{answer}").unwrap();
        }
    });
}

struct Running {
    addr: std::net::SocketAddr,
    door: PathBuf,
    people: People,
    stop: oneshot::Sender<()>,
    task: tokio::task::JoinHandle<Result<(), pa_server::Error>>,
    _dir: tempfile::TempDir,
}

struct Answer {
    status: u16,
    body: Value,
}

/// One request over any stream.
fn ask(
    mut stream: impl Read + Write,
    method: &str,
    path: &str,
    headers: &str,
    body: Option<Value>,
) -> Answer {
    let body = body.map(|b| b.to_string()).unwrap_or_default();
    write!(
        stream,
        "{method} {path} HTTP/1.1\r\nHost: kinolune.local\r\nConnection: close\r\n\
         Content-Type: application/json\r\nContent-Length: {}\r\n{headers}\r\n{body}",
        body.len()
    )
    .unwrap();
    let mut text = String::new();
    stream.read_to_string(&mut text).unwrap();
    let (head, body) = text.split_once("\r\n\r\n").unwrap();
    Answer {
        status: head.split(' ').nth(1).unwrap().parse().unwrap(),
        body: serde_json::from_str(body).unwrap_or(Value::Null),
    }
}

impl Running {
    /// `guest`: whom the door lets in; `None`: the account of this test.
    async fn start(guest: Option<&str>) -> Self {
        let dir = tempfile::tempdir().unwrap();
        Self::in_dir(dir, guest).await
    }

    async fn in_dir(dir: tempfile::TempDir, guest: Option<&str>) -> Self {
        use std::os::unix::fs::MetadataExt;
        let me = std::fs::metadata(dir.path()).unwrap().uid().to_string();
        let people: People = Arc::new(Mutex::new(vec![
            ("anna", "the system one", vec!["anna", "wheel"]),
            ("boris", "another one", vec!["boris", "alpha-users"]),
            ("guest", "a third one", vec!["guest"]),
        ]));
        let passwords = dir.path().join("passwords.sock");
        helper(&passwords, people.clone());
        let door = dir.path().join("door.sock");
        let mut config = Config {
            listen: "127.0.0.1:0".parse().unwrap(),
            tls: pa_server::config::TlsConfig {
                enabled: false,
                ..Default::default()
            },
            ..Config::default()
        };
        config.auth.system_door = Some(door.clone());
        config.auth.system_door_user = Some(guest.unwrap_or(&me).to_owned());
        config.auth.system_passwords = Some(passwords);
        let data = dir.path().join("data");
        std::fs::create_dir_all(&data).unwrap();
        let server = Server::bind(&config, &data).await.unwrap();
        let addr = server.local_addr().unwrap();
        let (stop, stopped) = oneshot::channel::<()>();
        let task = tokio::spawn(server.run(async {
            let _ = stopped.await;
        }));
        Self {
            addr,
            door,
            people,
            stop,
            task,
            _dir: dir,
        }
    }

    async fn stop(self) {
        self.stop.send(()).unwrap();
        self.task.await.unwrap().unwrap();
        assert!(UnixStream::connect(&self.door).is_err(), "the door is shut");
    }

    /// Through the door, as `user`.
    async fn door(&self, user: &str, method: &str, path: &str, body: Option<Value>) -> Answer {
        let (door, method, path) = (self.door.clone(), method.to_owned(), path.to_owned());
        let headers = if user.is_empty() {
            String::new()
        } else {
            format!("X-Kinolune-System-User: {user}\r\n")
        };
        tokio::task::spawn_blocking(move || {
            ask(
                UnixStream::connect(door).unwrap(),
                &method,
                &path,
                &headers,
                body,
            )
        })
        .await
        .unwrap()
    }

    /// From an app, over the network port.
    async fn net(&self, headers: &str, method: &str, path: &str, body: Option<Value>) -> Answer {
        let (addr, headers) = (self.addr, headers.to_owned());
        let (method, path) = (method.to_owned(), path.to_owned());
        tokio::task::spawn_blocking(move || {
            ask(
                std::net::TcpStream::connect(addr).unwrap(),
                &method,
                &path,
                &headers,
                body,
            )
        })
        .await
        .unwrap()
    }

    async fn login(&self, name: &str, password: &str) -> Answer {
        let body = json!({ "name": name, "password": password });
        self.net("", "POST", "/api/v1/auth/login", Some(body)).await
    }

    async fn me(&self, tokens: &Value) -> Answer {
        let token = tokens["access_token"].as_str().unwrap();
        let headers = format!("Authorization: Bearer {token}\r\n");
        self.net(&headers, "GET", "/api/v1/auth/me", None).await
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn one_account_for_the_computer_and_the_films() {
    let server = Running::start(None).await;
    // Nothing to set up: the system knows its administrator already, and
    // nobody in the network can become one first.
    let health = server.net("", "GET", "/health", None).await;
    assert_eq!(health.body["setup_required"], false);
    let setup = json!({ "name": "mallory", "password": "long enough" });
    let refused = server
        .net("", "POST", "/api/v1/auth/setup", Some(setup))
        .await;
    assert_eq!(refused.status, 409);

    // The administration of the system manages the films at once.
    let libraries = server.door("anna", "GET", "/api/v1/libraries", None).await;
    assert_eq!(libraries.status, 200);
    let me = server.door("anna", "GET", "/api/v1/auth/me", None).await;
    assert_eq!(me.body["user"]["name"], "anna");
    assert_eq!(me.body["user"]["role"], "admin");
    // It may ask whether somebody is watching (BUG-779).
    let busy = "/api/v1/system/activity";
    let activity = server.door("anna", "GET", busy, None).await;
    assert_eq!(
        (activity.status, &activity.body["busy"]),
        (200, &json!(false))
    );

    // The same name and password in the app is the same person, also with
    // the capital letter a phone puts in front.
    let signed = server.login("Anna", "the system one").await;
    assert_eq!(signed.status, 200);
    assert_eq!(signed.body["scope"], "admin");
    let app = server.me(&signed.body).await;
    assert_eq!(app.body["user"]["id"], me.body["user"]["id"]);

    // A person of the shares watches, a stranger and a wrong password do not.
    let boris = server.login("boris", "another one").await;
    assert_eq!(
        (boris.status, &boris.body["scope"]),
        (200, &json!("member"))
    );
    // Whether somebody is watching is the business of an administrator.
    for (tokens, status) in [(&signed.body, 200), (&boris.body, 403)] {
        let token = tokens["access_token"].as_str().unwrap();
        let headers = format!("Authorization: Bearer {token}\r\nX-Forwarded-For: 192.168.1.10\r\n");
        assert_eq!(server.net(&headers, "GET", busy, None).await.status, status);
    }
    assert_eq!(server.login("guest", "a third one").await.status, 401);
    assert_eq!(server.login("anna", "wrong").await.status, 401);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_door_opens_for_the_administration_only() {
    // Whoever knocks is somebody else: closed without a word.
    let server = Running::start(Some("4294967294")).await;
    let door = server.door.clone();
    let heard = tokio::task::spawn_blocking(move || {
        let mut stream = UnixStream::connect(door).unwrap();
        let _ = stream.write_all(
            b"GET /api/v1/libraries HTTP/1.1\r\nHost: x\r\nX-Kinolune-System-User: anna\r\n\r\n",
        );
        let mut heard = Vec::new();
        let _ = stream.read_to_end(&mut heard);
        heard
    })
    .await
    .unwrap();
    assert!(heard.is_empty());
    server.stop().await;

    let server = Running::start(None).await;
    // The header means nothing outside the door, and the door needs a name.
    let header = "X-Kinolune-System-User: anna\r\n";
    for path in ["/api/v1/libraries", "/api/v1/users"] {
        assert_eq!(server.net(header, "GET", path, None).await.status, 401);
    }
    let users = json!({ "users": [{ "name": "anna", "admin": true }] });
    let outside = server
        .net(header, "PUT", "/system/users", Some(users))
        .await;
    assert_eq!(outside.status, 404);
    assert_eq!(
        server
            .door("", "GET", "/api/v1/libraries", None)
            .await
            .status,
        401
    );
    assert_eq!(
        server
            .door("../etc", "GET", "/api/v1/libraries", None)
            .await
            .status,
        401
    );
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn who_leaves_the_computer_leaves_the_films() {
    let server = Running::start(None).await;
    let anna = server.login("anna", "the system one").await.body;
    let boris = server.login("boris", "another one").await.body;
    let id = server.me(&boris).await.body["user"]["id"].clone();

    // What the system holds is changed there.
    let path = format!("/api/v1/users/{}", id.as_str().unwrap());
    let new = json!({ "password": "a new password" });
    assert_eq!(
        server.door("anna", "PATCH", &path, Some(new)).await.status,
        409
    );
    assert_eq!(server.door("anna", "DELETE", &path, None).await.status, 409);
    // The PIN is for the sofa, and stays here.
    let pin = json!({ "pin": "1234" });
    assert_eq!(
        server.door("anna", "PATCH", &path, Some(pin)).await.status,
        200
    );
    let boris = server.login("boris", "another one").await.body;

    // Nobody at all is a fault, not news.
    let none = json!({ "users": [] });
    assert_eq!(
        server
            .door("", "PUT", "/system/users", Some(none))
            .await
            .status,
        400
    );
    assert_eq!(server.me(&boris).await.status, 200);

    // Gone from the system: signed out at once, the others are not.
    let left = json!({ "users": [{ "name": "anna", "admin": true }] });
    assert_eq!(
        server
            .door("", "PUT", "/system/users", Some(left))
            .await
            .status,
        204
    );
    assert_eq!(server.me(&boris).await.status, 401);
    assert_eq!(server.me(&anna).await.status, 200);
    // The same name back: the same account, with its PIN and its progress.
    let back = server.login("boris", "another one").await.body;
    assert_eq!(server.me(&back).await.body["user"]["id"], id);

    // A new password of the system asks the devices again.
    let changed = server
        .door("", "POST", "/system/users/anna/password-changed", None)
        .await;
    assert_eq!(changed.status, 204);
    assert_eq!(server.me(&anna).await.status, 401);

    // No longer an administrator there: no longer one here.
    server.people.lock().unwrap()[0].2 = vec!["anna", "alpha-users"];
    let anna = server.login("anna", "the system one").await.body;
    assert_eq!(anna["scope"], "member");
    server.stop().await;
}

/// DIST-073: what the system noticed reaches the app of its owner.
#[tokio::test(flavor = "multi_thread")]
async fn the_owner_hears_what_the_system_noticed() {
    let server = Running::start(None).await;
    let token = |login: Value| {
        let access = login["access_token"].as_str().unwrap().to_owned();
        format!("Authorization: Bearer {access}\r\n")
    };
    let anna = token(server.login("anna", "the system one").await.body);
    let boris = token(server.login("boris", "another one").await.body);
    let path = "/api/v1/system/notices";
    assert_eq!(
        server.net(&anna, "GET", path, None).await.body,
        json!({ "notices": [] })
    );

    let list = json!({ "notices": [{
        "id": "a1", "level": "critical", "at_ms": 1_800_000_000_000_i64,
        "texts": {
            "en": { "title": "A disk fails", "body": "Replace it." },
            "uk": { "title": "Диск виходить з ладу", "body": "Замініть його." },
        },
    }] });
    let bring = |body: Value| server.door("", "PUT", "/system/notices", Some(body));
    assert_eq!(bring(list.clone()).await.status, 204);
    assert_eq!(server.net(&anna, "GET", path, None).await.body, list);
    // For who looks after the server; nobody else, and nobody else brings.
    assert_eq!(server.net(&boris, "GET", path, None).await.status, 403);
    assert_eq!(server.net("", "GET", path, None).await.status, 401);
    let outside = server
        .net(&anna, "PUT", "/system/notices", Some(list))
        .await;
    assert_eq!(outside.status, 404);

    let wordless = json!({ "notices": [{ "id": "b", "level": "info", "at_ms": 1, "texts": {} }] });
    assert_eq!(bring(wordless).await.status, 400);
    assert_eq!(bring(json!({ "notices": [] })).await.status, 204);
    assert_eq!(
        server.net(&anna, "GET", path, None).await.body,
        json!({ "notices": [] })
    );
    server.stop().await;
}
