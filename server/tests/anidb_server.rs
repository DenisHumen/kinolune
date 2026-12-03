// SPDX-License-Identifier: MPL-2.0
//! SRV-024 done-when (AniDB): an anime whose file name carries no title is
//! recognised by the server through AniDB UDP by the ed2k hash the server
//! computes itself — against the AniDB UDP emulator of META-011, which
//! bans a client that sends packets closer than four seconds. The account
//! is set by the administrator, kept in the secrets store (it survives a
//! restart) and its password is never shown back.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_metadata::anidb::ClientId;
use pa_metadata::anidb::emulator::{Emulator, EmulatorSetup};
use pa_metadata::anidb::udp::PACKET_INTERVAL;
use pa_metadata::clock::SystemClock;
use pa_server::config::{AnidbConfig, LibraryConfig, MetadataConfig, TlsConfig, TrickplayConfig};
use pa_server::{Config, Server};
use pa_vfs::{LocalFs, Vfs, VfsPath};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

const ADMIN_PASSWORD: &str = "correct horse battery";
/// No title in the name: a release group and a CRC32 only.
const NAMELESS: &str = "Downloads/[SubsPlease] [1A2B3C4D].mkv";
/// AniDB does not know it.
const UNKNOWN: &str = "Downloads/[SubsPlease] [55667788].mkv";
const ANIDB_PASSWORD: &str = "anidb-secret-pass";

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..300_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

/// `(ed2k, size)` as the server will compute it.
fn ed2k(root: &Path, rel: &str) -> (String, u64) {
    let vfs = LocalFs::new(root).unwrap();
    let source = vfs
        .open(&VfsPath::parse(&format!("/{rel}")).unwrap())
        .unwrap();
    let hash = pa_catalog::fingerprint::ed2k(source.as_ref(), &|| false, &mut |_| {})
        .unwrap()
        .unwrap();
    (hash.hash, std::fs::metadata(root.join(rel)).unwrap().len())
}

async fn http(
    addr: SocketAddr,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> (u16, Value, String) {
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
    let mut raw = Vec::new();
    stream.read_to_end(&mut raw).await.unwrap();
    let text = String::from_utf8_lossy(&raw).into_owned();
    let status = text.split(' ').nth(1).unwrap().parse().unwrap();
    let (head, rest) = text.split_once("\r\n\r\n").unwrap();
    let body = if head
        .to_ascii_lowercase()
        .contains("transfer-encoding: chunked")
    {
        // One or more chunks: keep only the data lines.
        let mut out = String::new();
        let mut lines = rest.split("\r\n");
        while let Some(size) = lines.next() {
            let n = usize::from_str_radix(size.trim(), 16).unwrap_or(0);
            if n == 0 {
                break;
            }
            out.push_str(lines.next().unwrap_or_default());
        }
        out
    } else {
        rest.to_owned()
    };
    let json = serde_json::from_str(&body).unwrap_or(Value::Null);
    (status, json, body)
}

struct Running {
    addr: SocketAddr,
    stop: oneshot::Sender<()>,
    task: tokio::task::JoinHandle<Result<(), pa_server::Error>>,
    libraries: pa_server::libraries::Libraries,
}

async fn start(config: &Config, data: &Path) -> Running {
    let server = Server::bind(config, data).await.unwrap();
    let addr = server.local_addr().unwrap();
    let libraries = server.libraries().clone();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    Running {
        addr,
        stop,
        task,
        libraries,
    }
}

impl Running {
    async fn stop(self) {
        self.stop.send(()).unwrap();
        self.task.await.unwrap().unwrap();
    }
}

async fn status(addr: SocketAddr, token: &str) -> Value {
    let (code, v, text) = http(addr, "GET", "/api/v1/anidb", Some(token), None).await;
    assert_eq!(code, 200, "{text}");
    assert!(!text.contains(ANIDB_PASSWORD), "{text}");
    v
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_nameless_anime_is_recognised_by_its_ed2k_through_anidb() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, NAMELESS, 1);
    media(&root, UNKNOWN, 2);
    let (hash, size) = ed2k(&root, NAMELESS);

    // AniDB: the nameless file is Frieren episode 7.
    let clock = Arc::new(SystemClock::default());
    let emu = Emulator::start(
        EmulatorSetup {
            username: "viewer".into(),
            password: ANIDB_PASSWORD.into(),
            client: ClientId::default(),
            files: HashMap::from([(
                (size, hash),
                "2714020|17617|271402|7|||2023|TV Series|Sousou no Frieren||Frieren|07|Episode 07"
                    .to_owned(),
            )]),
        },
        clock,
    )
    .unwrap();

    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: TlsConfig {
            enabled: false,
            ..Default::default()
        },
        // No network providers: only ed2k and AniDB.
        metadata: MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        anidb: AnidbConfig {
            server: emu.addr().to_string(),
            ..Default::default()
        },
        trickplay: TrickplayConfig {
            enabled: false,
            ..Default::default()
        },
        libraries: vec![LibraryConfig {
            name: "Anime".into(),
            path: root.clone(),
        }],
        ..Config::default()
    };
    let server = start(&config, &data).await;
    let (code, v, text) = http(
        server.addr,
        "POST",
        "/api/v1/auth/setup",
        None,
        Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
    )
    .await;
    assert_eq!(code, 201, "{text}");
    let token = v["tokens"]["access_token"].as_str().unwrap().to_owned();

    // No account: nothing goes to AniDB.
    let s = status(server.addr, &token).await;
    assert_eq!(s["enabled"], false, "{s}");
    tokio::time::sleep(Duration::from_secs(3)).await;
    assert!(emu.received().is_empty(), "{:?}", emu.received());

    // Bad input is refused; then the owner's account.
    let (code, _, _) = http(
        server.addr,
        "PUT",
        "/api/v1/anidb",
        Some(&token),
        Some(json!({"username": " ", "password": "x"})),
    )
    .await;
    assert_eq!(code, 400);
    let (code, v, text) = http(
        server.addr,
        "PUT",
        "/api/v1/anidb",
        Some(&token),
        Some(json!({"username": "viewer", "password": ANIDB_PASSWORD})),
    )
    .await;
    assert_eq!(code, 200, "{text}");
    assert!(!text.contains(ANIDB_PASSWORD), "{text}");
    assert_eq!(
        (v["enabled"].clone(), v["username"].clone()),
        (json!(true), json!("viewer"))
    );

    // The run: ed2k by the server, then AniDB (one packet every 4 s).
    let deadline = Instant::now() + Duration::from_secs(90);
    let run = loop {
        let s = status(server.addr, &token).await;
        if !s["last_run"].is_null() {
            break s;
        }
        assert!(Instant::now() < deadline, "no AniDB run: {s}");
        tokio::time::sleep(Duration::from_millis(250)).await;
    };
    let last = &run["last_run"];
    assert_eq!(last["error"], Value::Null, "{run}");
    assert_eq!(last["asked"], 2, "{run}");
    assert_eq!(last["unknown"], 1, "{run}");
    assert_eq!(
        last["confirmed"].as_u64().unwrap() + last["corrected"].as_u64().unwrap(),
        1,
        "{run}"
    );

    // The nameless file is Frieren now.
    let shows = server.libraries.catalog().shows().unwrap();
    assert!(
        shows.iter().any(|s| s.title.contains("Frieren")),
        "{:?}",
        shows.iter().map(|s| &s.title).collect::<Vec<_>>()
    );
    let (code, v, text) = http(
        server.addr,
        "GET",
        "/api/v1/search?q=Frieren",
        Some(&token),
        None,
    )
    .await;
    assert_eq!(code, 200, "{text}");
    assert!(
        v["items"]
            .as_array()
            .unwrap()
            .iter()
            .any(|i| i["title"].as_str().is_some_and(|t| t.contains("Frieren"))),
        "{v}"
    );

    // AniDB's limits: one login, packets at least four seconds apart, never
    // banned for flooding; the password only in the AUTH packet.
    let got = emu.received();
    assert!(!emu.flood_banned(), "the server flooded AniDB: {got:?}");
    assert_eq!(
        got.iter().filter(|p| p.command == "AUTH").count(),
        1,
        "{got:?}"
    );
    assert_eq!(
        got.iter().filter(|p| p.command == "FILE").count(),
        2,
        "{got:?}"
    );
    for pair in got.windows(2) {
        assert!(pair[1].at - pair[0].at >= PACKET_INTERVAL, "{got:?}");
    }
    let sent = got.len();
    server.stop().await;

    // The password is not written in clear anywhere in the data folder.
    for entry in walk(&data) {
        let bytes = std::fs::read(&entry).unwrap_or_default();
        assert!(
            !bytes
                .windows(ANIDB_PASSWORD.len())
                .any(|w| w == ANIDB_PASSWORD.as_bytes()),
            "password in clear in {}",
            entry.display()
        );
    }

    // After a restart the account is still set, and known files are not
    // asked again.
    let server = start(&config, &data).await;
    let (code, v, text) = http(
        server.addr,
        "POST",
        "/api/v1/auth/login",
        None,
        Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
    )
    .await;
    assert_eq!(code, 200, "{text}");
    let token = v["access_token"].as_str().unwrap().to_owned();
    let s = status(server.addr, &token).await;
    assert_eq!(
        (s["enabled"].clone(), s["username"].clone()),
        (json!(true), json!("viewer")),
        "{s}"
    );
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        let s = status(server.addr, &token).await;
        if !s["last_run"].is_null() {
            assert_eq!(s["last_run"]["asked"], 0, "{s}");
            break;
        }
        assert!(
            Instant::now() < deadline,
            "no AniDB run after the restart: {s}"
        );
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
    assert_eq!(emu.received().len(), sent);

    // Removing the account.
    let (code, _, _) = http(server.addr, "DELETE", "/api/v1/anidb", Some(&token), None).await;
    assert_eq!(code, 204);
    assert_eq!(status(server.addr, &token).await["enabled"], false);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn only_an_administrator_sets_the_account() {
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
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
        trickplay: TrickplayConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    let server = start(&config, &data).await;
    let (code, v, _) = http(
        server.addr,
        "POST",
        "/api/v1/auth/setup",
        None,
        Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
    )
    .await;
    assert_eq!(code, 201);
    let admin = v["tokens"]["access_token"].as_str().unwrap().to_owned();
    let (code, _, _) = http(
        server.addr,
        "POST",
        "/api/v1/users",
        Some(&admin),
        Some(json!({"name": "Kira", "password": "kira's own password"})),
    )
    .await;
    assert_eq!(code, 201);
    let (_, v, _) = http(
        server.addr,
        "POST",
        "/api/v1/auth/login",
        None,
        Some(json!({"name": "Kira", "password": "kira's own password"})),
    )
    .await;
    let member = v["access_token"].as_str().unwrap().to_owned();
    for (method, body) in [
        ("GET", None),
        ("PUT", Some(json!({"username": "viewer", "password": "x"}))),
        ("DELETE", None),
    ] {
        let (code, _, text) = http(server.addr, method, "/api/v1/anidb", Some(&member), body).await;
        assert_eq!(code, 403, "{method}: {text}");
    }
    server.stop().await;
}

fn walk(dir: &Path) -> Vec<std::path::PathBuf> {
    let mut out = Vec::new();
    if let Ok(entries) = std::fs::read_dir(dir) {
        for e in entries.flatten() {
            let p = e.path();
            if p.is_dir() {
                out.extend(walk(&p));
            } else {
                out.push(p);
            }
        }
    }
    out
}
