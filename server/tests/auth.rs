// SPDX-License-Identifier: MPL-2.0
//! SRV-003 "done when": brute force locks, refresh tokens rotate and a reused
//! one ends the session, revoking a device kills its tokens. Plus the paths
//! around them: first-start setup, device sign-in with the paired key, PIN
//! profiles on a paired device, protected administration.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::Path;

use futures_util::{SinkExt, StreamExt};
use pa_pairing::pair::{Joiner, PairMessage, PairingCode};
use pa_pairing::{DeviceIdentity, DeviceKind, Family};
use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio::sync::oneshot;
use tokio_tungstenite::tungstenite::Message as WsMessage;

const ADMIN_PASSWORD: &str = "correct horse battery";

struct Running {
    addr: SocketAddr,
    stop: oneshot::Sender<()>,
    task: tokio::task::JoinHandle<Result<(), pa_server::Error>>,
    pairing: pa_server::pairing::Pairing,
}

impl Running {
    async fn start(data: &Path) -> Self {
        let server = Self::again(data).await;
        assert!(server.call("GET", "/health", None, None).await.json()["setup_required"] == true);
        server
    }

    /// The same without the question whether it is new.
    async fn again(data: &Path) -> Self {
        let config = Config {
            listen: "127.0.0.1:0".parse().unwrap(),
            tls: pa_server::config::TlsConfig {
                enabled: false,
                ..Default::default()
            },
            ..Config::default()
        };
        let server = Server::bind(&config, data).await.unwrap();
        let addr = server.local_addr().unwrap();
        let pairing = server.hub().pairing().clone();
        let (stop, stopped) = oneshot::channel::<()>();
        let task = tokio::spawn(server.run(async {
            let _ = stopped.await;
        }));
        Self {
            addr,
            stop,
            task,
            pairing,
        }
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
    ) -> Reply {
        http(self.addr, method, path, token, body).await
    }

    /// Creates the first administrator from loopback; returns its tokens.
    async fn setup_admin(&self) -> Value {
        let r = self
            .call(
                "POST",
                "/api/v1/auth/setup",
                None,
                Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
            )
            .await;
        assert_eq!(r.status, 201, "{}", r.body);
        assert_eq!(r.json()["user"]["role"], "admin");
        r.json()["tokens"].clone()
    }

    async fn login(&self, name: &str, password: &str) -> Reply {
        self.call(
            "POST",
            "/api/v1/auth/login",
            None,
            Some(json!({"name": name, "password": password})),
        )
        .await
    }
}

struct Reply {
    status: u16,
    headers: HashMap<String, String>,
    body: String,
}

impl Reply {
    fn json(&self) -> Value {
        serde_json::from_str(&self.body).unwrap_or_else(|e| panic!("{e}: {}", self.body))
    }
}

/// Minimal HTTP/1.1 client.
async fn http(
    addr: SocketAddr,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> Reply {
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
    let mut stream = TcpStream::connect(addr).await.unwrap();
    stream.write_all(request.as_bytes()).await.unwrap();
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).await.unwrap();
    let status = line.split(' ').nth(1).unwrap().parse().unwrap();
    let mut headers = HashMap::new();
    loop {
        line.clear();
        reader.read_line(&mut line).await.unwrap();
        let header = line.trim_end();
        if header.is_empty() {
            break;
        }
        if let Some((name, value)) = header.split_once(':') {
            headers.insert(name.to_ascii_lowercase(), value.trim().to_owned());
        }
    }
    let mut body = String::new();
    reader.read_to_string(&mut body).await.unwrap();
    Reply {
        status,
        headers,
        body,
    }
}

fn token<'a>(tokens: &'a Value, field: &str) -> &'a str {
    tokens[field].as_str().unwrap()
}

type Ws = tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<TcpStream>>;

async fn recv(ws: &mut Ws) -> PairMessage {
    loop {
        if let WsMessage::Text(text) = ws.next().await.unwrap().unwrap() {
            return PairMessage::decode(text.as_str()).unwrap();
        }
    }
}

/// Pairs a new device with an invitation of the server (SYNC-005).
async fn pair_device(server: &Running) -> Family {
    let invite = server.pairing.invite(false).unwrap();
    let code = PairingCode::parse(&invite.code).unwrap();
    let identity = DeviceIdentity::generate("living-room-tv").unwrap();
    let url = format!("ws://{}{}", server.addr, pa_server::pairing::PAIR_PATH);
    let mut ws = tokio_tungstenite::connect_async(url).await.unwrap().0;
    let (mut joiner, hello) =
        Joiner::start(&identity, "Living room TV", DeviceKind::Tv, &code, None).unwrap();
    ws.send(WsMessage::Text(hello.encode().into()))
        .await
        .unwrap();
    let theirs = recv(&mut ws).await;
    let intro = joiner.intro(&identity, &theirs).unwrap();
    ws.send(WsMessage::Text(intro.encode().into()))
        .await
        .unwrap();
    let welcome = recv(&mut ws).await;
    joiner
        .finish(&welcome)
        .unwrap()
        .into_family(identity)
        .unwrap()
}

/// Signs a paired device in with its key; returns the device tokens.
async fn device_login(server: &Running, family: &Family) -> Reply {
    let challenge = server
        .call("POST", "/api/v1/auth/challenge", None, None)
        .await;
    assert_eq!(challenge.status, 200, "{}", challenge.body);
    let challenge = challenge.json();
    let nonce = pa_pairing::auth::nonce().unwrap();
    let sig = pa_pairing::auth::prove(
        family.identity(),
        challenge["server_id"].as_str().unwrap(),
        &nonce,
        challenge["challenge"].as_str().unwrap(),
    );
    server
        .call(
            "POST",
            "/api/v1/auth/device",
            None,
            Some(json!({
                "device_id": family.identity().device_id(),
                "nonce": nonce,
                "challenge": challenge["challenge"],
                "sig": sig,
            })),
        )
        .await
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn brute_force_locks_the_account_then_the_address() {
    let tmp = tempfile::tempdir().unwrap();
    let server = Running::start(tmp.path()).await;
    let admin = server.setup_admin().await;
    let bearer = token(&admin, "access_token");
    let kid = server
        .call(
            "POST",
            "/api/v1/users",
            Some(bearer),
            Some(json!({"name": "Kid", "password": "kid's own password"})),
        )
        .await;
    assert_eq!(kid.status, 201, "{}", kid.body);

    // Five wrong passwords lock the account…
    for _ in 0..5 {
        let r = server.login("admin", "guess-guess").await;
        assert_eq!(r.status, 401, "{}", r.body);
        assert_eq!(
            r.headers.get("www-authenticate").map(String::as_str),
            Some("Bearer")
        );
    }
    // …even for the right password now, with a Retry-After.
    let locked = server.login("Admin", ADMIN_PASSWORD).await;
    assert_eq!(locked.status, 429, "{}", locked.body);
    let wait: u64 = locked.headers["retry-after"].parse().unwrap();
    assert!((1..=30).contains(&wait), "Retry-After {wait}");

    // Other accounts still work from this address (5 of 20 failures).
    let r = server.login("kid", "kid's own password").await;
    assert_eq!(r.status, 200, "{}", r.body);

    // Spraying many names from one address locks the address.
    for i in 0..15 {
        let r = server.login(&format!("nobody-{i}"), "guess-guess").await;
        assert_eq!(r.status, 401, "{}", r.body);
    }
    let r = server.login("kid", "kid's own password").await;
    assert_eq!(r.status, 429, "{}", r.body);

    // The administrator's existing session is not affected.
    let me = server
        .call("GET", "/api/v1/auth/me", Some(bearer), None)
        .await;
    assert_eq!(me.status, 200, "{}", me.body);
    server.stop().await;
}

/// BUG-425: the power went between "the server renewed the sign-in" and "the
/// device got the answer". The device comes back with the key it has.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_lost_answer_does_not_sign_the_device_out() {
    let tmp = tempfile::tempdir().unwrap();
    let server = Running::start(tmp.path()).await;
    let first = server.setup_admin().await;
    let renew = async |server: &Running, pair: &Value| {
        server
            .call(
                "POST",
                "/api/v1/auth/refresh",
                None,
                Some(json!({"refresh_token": pair["refresh_token"]})),
            )
            .await
    };
    let me = async |server: &Running, pair: &Value| {
        server
            .call(
                "GET",
                "/api/v1/auth/me",
                Some(token(pair, "access_token")),
                None,
            )
            .await
            .status
    };
    // The answer to this one is lost, and the server starts anew.
    let lost = renew(&server, &first).await;
    assert_eq!(lost.status, 200, "{}", lost.body);
    let lost = lost.json();
    server.stop().await;
    let server = Running::again(tmp.path()).await;
    let again = renew(&server, &first).await;
    assert_eq!(again.status, 200, "{}", again.body);
    let again = again.json();
    assert_eq!(me(&server, &again).await, 200);
    // From now on the device is known to have the new key: the first one, and
    // the one that was lost on the way, belong to somebody else.
    let stolen = renew(&server, &lost).await;
    assert_eq!(stolen.status, 401, "{}", stolen.body);
    assert_eq!(me(&server, &again).await, 401, "the session has ended");
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn refresh_rotates_and_reuse_revokes_the_session() {
    let tmp = tempfile::tempdir().unwrap();
    let server = Running::start(tmp.path()).await;
    let first = server.setup_admin().await;
    assert_eq!(first["token_type"], "Bearer");
    assert_eq!(first["expires_in"], 15 * 60);
    assert!(token(&first, "access_token").starts_with("v4.public."));

    // Rotation: a new pair, and the new access token works.
    let r = server
        .call(
            "POST",
            "/api/v1/auth/refresh",
            None,
            Some(json!({"refresh_token": first["refresh_token"]})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.body);
    let second = r.json();
    assert_ne!(second["refresh_token"], first["refresh_token"]);
    let me = server
        .call(
            "GET",
            "/api/v1/auth/me",
            Some(token(&second, "access_token")),
            None,
        )
        .await;
    assert_eq!(me.status, 200, "{}", me.body);
    assert_eq!(me.json()["method"], "password");
    assert_eq!(me.json()["user"]["name"], "Admin");

    // The old refresh token again: reuse. The whole session ends.
    let r = server
        .call(
            "POST",
            "/api/v1/auth/refresh",
            // A stale access token in the header does not matter here.
            Some(token(&first, "access_token")),
            Some(json!({"refresh_token": first["refresh_token"]})),
        )
        .await;
    assert_eq!(r.status, 401, "{}", r.body);
    assert!(r.json()["error"].as_str().unwrap().contains("reused"));
    for access in [
        token(&first, "access_token"),
        token(&second, "access_token"),
    ] {
        let me = server
            .call("GET", "/api/v1/auth/me", Some(access), None)
            .await;
        assert_eq!(me.status, 401, "{}", me.body);
    }
    let r = server
        .call(
            "POST",
            "/api/v1/auth/refresh",
            None,
            Some(json!({"refresh_token": second["refresh_token"]})),
        )
        .await;
    assert_eq!(r.status, 401, "{}", r.body);

    // Sign-out ends a session as well.
    let r = server.login("admin", ADMIN_PASSWORD).await;
    assert_eq!(r.status, 200, "{}", r.body);
    let third = r.json();
    let r = server
        .call(
            "POST",
            "/api/v1/auth/logout",
            None,
            Some(json!({"refresh_token": third["refresh_token"]})),
        )
        .await;
    assert_eq!(r.status, 204, "{}", r.body);
    let me = server
        .call(
            "GET",
            "/api/v1/auth/me",
            Some(token(&third, "access_token")),
            None,
        )
        .await;
    assert_eq!(me.status, 401, "{}", me.body);

    // Garbage tokens.
    for bad in ["v4.public.AAAA", "nonsense"] {
        let me = server.call("GET", "/api/v1/auth/me", Some(bad), None).await;
        assert_eq!(me.status, 401, "{}", me.body);
    }
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn device_pin_profiles_and_revocation() {
    let tmp = tempfile::tempdir().unwrap();
    let server = Running::start(tmp.path()).await;
    let admin = server.setup_admin().await;
    let admin_bearer = token(&admin, "access_token");

    // Administration is protected once an administrator exists.
    let r = server.call("POST", "/api/v1/pair/invite", None, None).await;
    assert_eq!(r.status, 401, "{}", r.body);
    let r = server.call("GET", "/api/v1/devices", None, None).await;
    assert_eq!(r.status, 401, "{}", r.body);
    let r = server
        .call("POST", "/api/v1/pair/invite", Some(admin_bearer), None)
        .await;
    assert_eq!(r.status, 200, "{}", r.body);
    let r = server
        .call(
            "POST",
            "/api/v1/auth/setup",
            None,
            Some(json!({"name": "Again", "password": ADMIN_PASSWORD})),
        )
        .await;
    assert_eq!(r.status, 409, "{}", r.body);

    // A household member with a PIN.
    let r = server
        .call(
            "POST",
            "/api/v1/users",
            Some(admin_bearer),
            Some(json!({"name": "Kid", "pin": "2468"})),
        )
        .await;
    assert_eq!(r.status, 201, "{}", r.body);
    let kid_id = r.json()["id"].as_str().unwrap().to_owned();
    assert_eq!(r.json()["has_pin"], true);
    assert_eq!(r.json()["has_password"], false);
    assert_eq!(r.json()["sessions"], 0);

    // The list tells who is signed in: the sign-in of the setup, a second
    // one with the password, and one less after it ends.
    let open = async || {
        let r = server
            .call("GET", "/api/v1/users", Some(admin_bearer), None)
            .await;
        let users = r.json()["users"].as_array().unwrap().clone();
        let of = |kid| {
            let of = |u: &&serde_json::Value| (u["id"] == kid_id.as_str()) == kid;
            users.iter().find(of).unwrap()["sessions"].clone()
        };
        (of(false), of(true))
    };
    assert_eq!(open().await, (json!(1), json!(0)));
    let second = server.login("Admin", ADMIN_PASSWORD).await.json();
    assert_eq!(open().await, (json!(2), json!(0)));
    let r = server
        .call(
            "POST",
            "/api/v1/auth/logout",
            None,
            Some(json!({"refresh_token": second["refresh_token"]})),
        )
        .await;
    assert_eq!(r.status, 204, "{}", r.body);
    assert_eq!(open().await, (json!(1), json!(0)));

    // The TV pairs (SYNC-005) and signs in with its device key.
    let family = pair_device(&server).await;
    let device_id = family.identity().device_id().to_owned();
    let r = device_login(&server, &family).await;
    assert_eq!(r.status, 200, "{}", r.body);
    let device = r.json();
    assert_eq!(device["scope"], "device");
    let device_bearer = token(&device, "access_token");

    // A stranger's key is refused.
    let stranger = Family::found(
        DeviceIdentity::generate("stranger").unwrap(),
        "Stranger",
        DeviceKind::Phone,
        1,
    )
    .unwrap();
    let r = device_login(&server, &stranger).await;
    assert_eq!(r.status, 401, "{}", r.body);

    // Profiles to pick, then the PIN.
    let r = server
        .call("GET", "/api/v1/auth/profiles", Some(device_bearer), None)
        .await;
    assert_eq!(r.status, 200, "{}", r.body);
    assert!(
        r.json()["users"]
            .as_array()
            .unwrap()
            .iter()
            .any(|u| u["name"] == "Kid")
    );
    let pin = |p: &'static str| json!({"user_id": kid_id, "pin": p});
    let r = server
        .call(
            "POST",
            "/api/v1/auth/pin",
            Some(device_bearer),
            Some(pin("0000")),
        )
        .await;
    assert_eq!(r.status, 401, "{}", r.body);
    // Not without a device…
    let r = server
        .call("POST", "/api/v1/auth/pin", None, Some(pin("2468")))
        .await;
    assert_eq!(r.status, 401, "{}", r.body);
    // …nor from a session that is not bound to one.
    let r = server
        .call(
            "POST",
            "/api/v1/auth/pin",
            Some(admin_bearer),
            Some(pin("2468")),
        )
        .await;
    assert_eq!(r.status, 403, "{}", r.body);
    let r = server
        .call(
            "POST",
            "/api/v1/auth/pin",
            Some(device_bearer),
            Some(pin("2468")),
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.body);
    let kid = r.json();
    let kid_bearer = token(&kid, "access_token");
    let me = server
        .call("GET", "/api/v1/auth/me", Some(kid_bearer), None)
        .await;
    assert_eq!(me.status, 200, "{}", me.body);
    assert_eq!(me.json()["method"], "pin");
    assert_eq!(me.json()["device_id"], device_id.as_str());
    assert_eq!(me.json()["user"]["name"], "Kid");

    // A member cannot administer.
    let r = server
        .call("GET", "/api/v1/users", Some(kid_bearer), None)
        .await;
    assert_eq!(r.status, 403, "{}", r.body);
    let r = server
        .call("GET", "/api/v1/devices", Some(device_bearer), None)
        .await;
    assert_eq!(r.status, 403, "{}", r.body);

    // The administrator revokes the TV: every token bound to it dies at once.
    let r = server
        .call(
            "DELETE",
            &format!("/api/v1/devices/{device_id}"),
            Some(admin_bearer),
            None,
        )
        .await;
    assert_eq!(r.status, 204, "{}", r.body);
    for access in [device_bearer, kid_bearer] {
        let me = server
            .call("GET", "/api/v1/auth/me", Some(access), None)
            .await;
        assert_eq!(me.status, 401, "{}", me.body);
    }
    for tokens in [&device, &kid] {
        let r = server
            .call(
                "POST",
                "/api/v1/auth/refresh",
                None,
                Some(json!({"refresh_token": tokens["refresh_token"]})),
            )
            .await;
        assert_eq!(r.status, 401, "{}", r.body);
    }
    // The revoked key cannot sign in again.
    let r = device_login(&server, &family).await;
    assert_eq!(r.status, 401, "{}", r.body);
    // The administrator, not bound to the TV, still works.
    let me = server
        .call("GET", "/api/v1/auth/me", Some(admin_bearer), None)
        .await;
    assert_eq!(me.status, 200, "{}", me.body);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn accounts_credentials_and_deletion() {
    let tmp = tempfile::tempdir().unwrap();
    let server = Running::start(tmp.path()).await;
    let admin = server.setup_admin().await;
    let admin_bearer = token(&admin, "access_token");
    let r = server
        .call(
            "POST",
            "/api/v1/users",
            Some(admin_bearer),
            Some(json!({"name": "Mom", "password": "mom's password"})),
        )
        .await;
    assert_eq!(r.status, 201, "{}", r.body);
    let mom_id = r.json()["id"].as_str().unwrap().to_owned();
    for (body, status) in [
        (json!({"name": "mom", "password": "another one"}), 409),
        (json!({"name": "Dad"}), 400),
        (json!({"name": "Dad", "role": "admin", "pin": "1234"}), 400),
        (json!({"name": "Dad", "password": "short"}), 400),
        (json!({"name": "Dad", "pin": "12"}), 400),
    ] {
        let r = server
            .call("POST", "/api/v1/users", Some(admin_bearer), Some(body))
            .await;
        assert_eq!(r.status, status, "{}", r.body);
    }

    // Mom has two sessions; changing her password keeps the one that did it.
    let one = server.login("mom", "mom's password").await.json();
    let two = server.login("mom", "mom's password").await.json();
    let r = server
        .call(
            "PATCH",
            &format!("/api/v1/users/{mom_id}"),
            Some(token(&one, "access_token")),
            Some(json!({"password": "a new password"})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.body);
    let me = |t: &Value| {
        let t = token(t, "access_token").to_owned();
        let server = &server;
        async move {
            server
                .call("GET", "/api/v1/auth/me", Some(&t), None)
                .await
                .status
        }
    };
    assert_eq!(me(&one).await, 200);
    assert_eq!(me(&two).await, 401);
    assert_eq!(server.login("mom", "mom's password").await.status, 401);
    assert_eq!(server.login("mom", "a new password").await.status, 200);
    // She cannot change somebody else.
    let admin_id = server
        .call("GET", "/api/v1/auth/me", Some(admin_bearer), None)
        .await
        .json()["user"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let r = server
        .call(
            "PATCH",
            &format!("/api/v1/users/{admin_id}"),
            Some(token(&one, "access_token")),
            Some(json!({"password": "taken over!"})),
        )
        .await;
    assert_eq!(r.status, 403, "{}", r.body);

    // The last administrator stays; a deleted user's sessions end.
    let r = server
        .call(
            "DELETE",
            &format!("/api/v1/users/{admin_id}"),
            Some(admin_bearer),
            None,
        )
        .await;
    assert_eq!(r.status, 409, "{}", r.body);
    let r = server
        .call(
            "DELETE",
            &format!("/api/v1/users/{mom_id}"),
            Some(admin_bearer),
            None,
        )
        .await;
    assert_eq!(r.status, 204, "{}", r.body);
    assert_eq!(me(&one).await, 401);
    let r = server
        .call("GET", "/api/v1/users", Some(admin_bearer), None)
        .await;
    assert_eq!(r.status, 200, "{}", r.body);
    assert_eq!(r.json()["users"].as_array().unwrap().len(), 1);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn accounts_and_keys_survive_a_restart() {
    let tmp = tempfile::tempdir().unwrap();
    let server = Running::start(tmp.path()).await;
    assert!(tmp.path().join(pa_server::auth::SETUP_CODE_FILE).exists());
    let admin = server.setup_admin().await;
    assert!(!tmp.path().join(pa_server::auth::SETUP_CODE_FILE).exists());
    server.stop().await;

    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: pa_server::config::TlsConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, tmp.path()).await.unwrap();
    assert!(server.auth().has_admin());
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    // The access token of the first run still verifies (same key, same
    // session), and loopback no longer administers without signing in.
    let me = http(
        addr,
        "GET",
        "/api/v1/auth/me",
        Some(token(&admin, "access_token")),
        None,
    )
    .await;
    assert_eq!(me.status, 200, "{}", me.body);
    let r = http(addr, "GET", "/api/v1/users", None, None).await;
    assert_eq!(r.status, 401, "{}", r.body);
    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}

/// SRV-029: a device the server has not heard of yet proves with the signed
/// list of the family that it was let in, and signs in as an account that
/// allowed it. It watches, but manages nothing.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_new_device_of_the_family_signs_in_as_the_owner() {
    let tmp = tempfile::tempdir().unwrap();
    let server = Running::start(tmp.path()).await;
    let admin = server.setup_admin().await;
    let bearer = token(&admin, "access_token").to_owned();
    let mut tv = pair_device(&server).await;
    // The TV lets a laptop in while the server does not hear of it.
    let laptop = DeviceIdentity::generate("laptop").unwrap();
    tv.admit("laptop", "Laptop", DeviceKind::Desktop, laptop.public(), 5)
        .unwrap();
    let list = tv.roster().to_json();
    // The tests speak plain HTTP: the certificate is only named here.
    let own = format!("sha256:{}", "cd".repeat(32));
    server.pairing.set_fingerprint(own.clone());
    let signed = async |who: &DeviceIdentity,
                        family: Option<&str>,
                        user: &str,
                        signed_user: &str,
                        seen: &str| {
        let asked = server
            .call("POST", "/api/v1/auth/challenge", None, None)
            .await
            .json();
        let nonce = pa_pairing::auth::nonce().unwrap();
        let sig = pa_pairing::auth::AccountSignIn {
            device_id: who.device_id(),
            server_id: asked["server_id"].as_str().unwrap(),
            nonce: &nonce,
            challenge: asked["challenge"].as_str().unwrap(),
            fingerprint: seen,
            user: signed_user,
        }
        .sign(who);
        let body = json!({
            "device_id": who.device_id(), "nonce": nonce, "challenge": asked["challenge"],
            "sig": sig, "family": family, "user": user,
        });
        server
            .call("POST", "/api/v1/auth/device", None, Some(body))
            .await
    };
    let sign_in = async |who: &DeviceIdentity, family: Option<&str>, user: &str| {
        signed(who, family, user, user, &own).await
    };
    let allow = async |bearer: &str, on: bool| {
        let body = json!({ "allowed": on });
        server
            .call(
                "PUT",
                "/api/v1/auth/family-devices",
                Some(bearer),
                Some(body),
            )
            .await
            .status
    };

    assert_eq!(sign_in(&laptop, None, "Admin").await.status, 401);
    // The list of another family, a list without the device, a stranger
    // under the name of the laptop.
    let other = Family::found(
        DeviceIdentity::generate("laptop").unwrap(),
        "Other",
        DeviceKind::Desktop,
        1,
    )
    .unwrap();
    let foreign = other.roster().to_json();
    assert_eq!(
        sign_in(other.identity(), Some(&foreign), "Admin")
            .await
            .status,
        401
    );
    assert_eq!(
        sign_in(other.identity(), Some(&list), "Admin").await.status,
        401
    );
    assert!(!server.pairing.is_active("laptop"), "nothing taken over");

    // The owner has not allowed it: whoever cannot sign in changes nothing.
    for user in ["Admin", "Nobody"] {
        let r = sign_in(&laptop, Some(&list), user).await;
        assert_eq!(r.status, 403, "{}", r.body);
        assert!(!server.pairing.is_active("laptop"));
    }

    assert_eq!(allow(&bearer, true).await, 200);
    let me = server
        .call("GET", "/api/v1/auth/me", Some(&bearer), None)
        .await;
    assert_eq!(me.json()["family_devices"], true);
    // Signed behind the certificate of another server that passes the
    // challenge on, or for another account: of no use here.
    let foreign_cert = format!("sha256:{}", "ab".repeat(32));
    for (as_signed, seen) in [("Admin", foreign_cert.as_str()), ("Kid", own.as_str())] {
        let r = signed(&laptop, Some(&list), "Admin", as_signed, seen).await;
        assert_eq!(r.status, 401, "{}", r.body);
    }
    let r = sign_in(&laptop, Some(&list), "admin").await;
    assert_eq!(r.status, 200, "{}", r.body);
    assert!(server.pairing.is_active("laptop"));
    let tokens = r.json();
    assert_eq!(tokens["scope"], "member");
    let device = token(&tokens, "access_token").to_owned();
    let get = async |path: &str| server.call("GET", path, Some(&device), None).await.status;
    assert_eq!(get("/api/v1/libraries").await, 200);
    for path in ["/api/v1/remote", "/api/v1/users", "/api/v1/family"] {
        assert_eq!(get(path).await, 403, "{path}");
    }
    assert_eq!(allow(&device, false).await, 403, "not from the device");

    // A new password asks every device again.
    let user = me.json()["user"]["id"].as_str().unwrap().to_owned();
    let body = json!({"password": "another long password"});
    let r = server
        .call(
            "PATCH",
            &format!("/api/v1/users/{user}"),
            Some(&bearer),
            Some(body),
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.body);
    assert_eq!(get("/api/v1/libraries").await, 401);
    assert_eq!(sign_in(&laptop, None, "Admin").await.status, 403);

    // BUG-638: the session of the password becomes the laptop's, only with
    // its key, for the account of the session, and once.
    let bind = async |who: &DeviceIdentity, user: &str| {
        let asked = server
            .call("POST", "/api/v1/auth/challenge", None, None)
            .await
            .json();
        let nonce = pa_pairing::auth::nonce().unwrap();
        let sig = pa_pairing::auth::AccountSignIn {
            device_id: who.device_id(),
            server_id: asked["server_id"].as_str().unwrap(),
            nonce: &nonce,
            challenge: asked["challenge"].as_str().unwrap(),
            fingerprint: &own,
            user,
        }
        .sign(who);
        let body = json!({
            "device_id": who.device_id(), "nonce": nonce, "challenge": asked["challenge"],
            "sig": sig, "user": user,
        });
        server
            .call(
                "PUT",
                "/api/v1/auth/session/device",
                Some(&bearer),
                Some(body),
            )
            .await
            .status
    };
    assert_eq!(bind(&laptop, "Nobody").await, 403);
    assert_eq!(bind(other.identity(), "Admin").await, 403, "a stranger");
    assert_eq!(bind(&laptop, "Admin").await, 204);
    assert_eq!(bind(&laptop, "Admin").await, 204, "asked again");
    assert_eq!(bind(tv.identity(), "Admin").await, 403, "not another's");
    let me = server
        .call("GET", "/api/v1/auth/me", Some(&bearer), None)
        .await;
    assert_eq!(me.json()["device_id"], "laptop");
    assert_eq!(me.json()["method"], "password", "it still manages");

    // Revoked, the list that let it in does not bring it back.
    assert_eq!(allow(&bearer, true).await, 200);
    server.pairing.revoke("laptop").unwrap();
    assert_eq!(sign_in(&laptop, Some(&list), "Admin").await.status, 401);
    server.stop().await;
}
