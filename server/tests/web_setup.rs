// SPDX-License-Identifier: MPL-2.0
//! SRV-026: the web page of a real server over real sockets. Plain HTTP on
//! the HTTPS port shows the network only the public pages, never the API;
//! on the machine itself it is enough for the whole setup; the app's client
//! then signs in with the account made in the browser and the network check
//! follows. The clicks themselves are `tools/qa/web-setup/` (Playwright).

use std::io::{Read as _, Write as _};
use std::net::{SocketAddr, TcpStream};
use std::time::{Duration, Instant};

use pa_remote::model::{ItemQuery, ListKind};
use pa_remote::{Client, Config as ClientConfig, Trust};
use pa_server::config::{DiscoveryConfig, FoldersConfig, MetadataConfig};
use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::sync::oneshot;

const PASSWORD: &str = "a long home password";

/// One plain HTTP request; status, lower-case headers, body.
fn plain(
    addr: SocketAddr,
    method: &str,
    path: &str,
    host: &str,
    token: Option<&str>,
    body: Option<&Value>,
) -> (u16, String, String) {
    let mut tcp = TcpStream::connect(addr).unwrap();
    tcp.set_read_timeout(Some(Duration::from_secs(20))).unwrap();
    let body = body.map(Value::to_string).unwrap_or_default();
    let auth = token.map_or_else(String::new, |t| format!("Authorization: Bearer {t}\r\n"));
    write!(
        tcp,
        "{method} {path} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n{auth}\
         Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    )
    .unwrap();
    let mut answer = Vec::new();
    tcp.read_to_end(&mut answer).unwrap();
    let answer = String::from_utf8_lossy(&answer).into_owned();
    let (head, body) = answer.split_once("\r\n\r\n").unwrap();
    let status = head.split(' ').nth(1).unwrap().parse().unwrap();
    (status, head.to_lowercase(), body.to_owned())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_page_sets_the_server_up_and_the_app_signs_in() {
    let tmp = tempfile::tempdir().unwrap();
    let films = tmp.path().join("media/Films");
    std::fs::create_dir_all(&films).unwrap();
    std::fs::create_dir_all(tmp.path().join("empty")).unwrap();
    std::fs::write(films.join("Paper Lanterns (2019).mkv"), vec![7u8; 150_000]).unwrap();
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        discovery: DiscoveryConfig {
            enabled: false,
            name: Some("Attic".to_owned()),
            address: Some("192.168.1.10".to_owned()),
            ..DiscoveryConfig::default()
        },
        folders: FoldersConfig {
            roots: vec![tmp.path().join("media"), tmp.path().join("empty")],
            ..Default::default()
        },
        metadata: MetadataConfig {
            enabled: false,
            ..MetadataConfig::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, &data).await.unwrap();
    let addr = server.local_addr().unwrap();
    let pin = server.fingerprint().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let code = std::fs::read_to_string(data.join("setup-code.txt")).unwrap();

    tokio::task::spawn_blocking(move || {
        let lan = format!("192.168.1.10:{}", addr.port());
        let here = format!("localhost:{}", addr.port());

        // 1. By the network address, plain HTTP: the pages and their facts.
        for path in ["/", "/app", "/web/js/app.js", "/web/i18n/uk.json"] {
            let (status, head, _) = plain(addr, "GET", path, &lan, None, None);
            assert_eq!(status, 200, "{path}");
            assert!(head.contains("script-src 'self'"), "{path}: {head}");
            assert!(head.contains("x-frame-options: deny"), "{path}");
        }
        let (status, _, body) = plain(addr, "GET", "/api/v1/web/info", &lan, None, None);
        assert_eq!(status, 200);
        let info: Value = serde_json::from_str(&body).unwrap();
        assert_eq!(info["name"], "Attic");
        assert_eq!(info["setup_required"], true);
        assert_eq!(info["sign_in_here"], false, "send the browser to HTTPS");
        assert_eq!(info["code_required"], true);
        assert!(!body.contains(code.trim()), "the code is never shown");
        // … and nothing that takes or gives a secret.
        let owner = json!({"name": "Anna", "password": PASSWORD, "setup_code": code.trim()});
        for (method, path, body) in [
            ("POST", "/api/v1/auth/setup", Some(&owner)),
            ("POST", "/api/v1/auth/login", Some(&owner)),
            ("GET", "/api/v1/users", None),
            ("GET", "/api/v1/folders/roots", None),
            ("GET", "/api/v1/system/network", None),
            ("GET", "/API/v1/users", None),
            ("GET", "//api/v1/users", None),
            ("GET", "/web/../api/v1/users", None),
        ] {
            let (status, _, _) = plain(addr, method, path, &lan, None, body);
            assert!(matches!(status, 403 | 404), "{method} {path}: {status}");
        }

        // 2. On the machine itself: no code, the whole setup.
        let (_, _, body) = plain(addr, "GET", "/api/v1/web/info", &here, None, None);
        let info: Value = serde_json::from_str(&body).unwrap();
        assert_eq!(info["sign_in_here"], true);
        assert_eq!(info["code_required"], false);
        let owner = json!({"name": "Anna", "password": PASSWORD});
        let (status, head, body) = plain(
            addr,
            "POST",
            "/api/v1/auth/setup",
            &here,
            None,
            Some(&owner),
        );
        assert_eq!(status, 201, "{body}");
        assert!(head.contains("cache-control: no-store") && !head.contains("set-cookie"));
        let answer: Value = serde_json::from_str(&body).unwrap();
        let token = answer["tokens"]["access_token"].as_str().unwrap();
        let get = |path: &str| -> Value {
            let (status, _, body) = plain(addr, "GET", path, &here, Some(token), None);
            assert_eq!(status, 200, "{path}: {body}");
            serde_json::from_str(&body).unwrap()
        };
        // The same token is refused over plain HTTP by the network address.
        let (status, _, _) = plain(addr, "GET", "/api/v1/users", &lan, Some(token), None);
        assert_eq!(status, 403);

        // 3. Folders: the empty one is not offered.
        let roots = get("/api/v1/folders/roots");
        let root = roots["roots"][0]["path"].as_str().unwrap().to_owned();
        assert_eq!(roots["roots"].as_array().unwrap().len(), 1, "{roots}");
        assert!(root.ends_with("media"));
        let library = json!({"name": "Films", "path": format!("{root}/Films"), "content": "video"});
        let (status, _, body) = plain(
            addr,
            "POST",
            "/api/v1/libraries",
            &here,
            Some(token),
            Some(&library),
        );
        assert_eq!(status, 201, "{body}");
        let deadline = Instant::now() + Duration::from_secs(60);
        loop {
            let s = get("/api/v1/libraries/status");
            if s["scan"].is_null() && s["libraries"][0]["files"] == 1 {
                break;
            }
            assert!(Instant::now() < deadline, "{s}");
            std::thread::sleep(Duration::from_millis(200));
        }

        // 4. The address and the QR code for the phone.
        let net = get("/api/v1/system/network");
        assert_eq!(net["app_address"], lan);
        assert_eq!(net["app_page"], format!("http://{lan}/app"));
        assert!(net["qr"]["path"].as_str().unwrap().starts_with("M4 4"));

        // 5. The app signs in with that account and shows the film.
        let address = format!("https://127.0.0.1:{}", addr.port());
        let app = Client::new(&ClientConfig::new(&address, Trust::Pinned(pin)).unwrap()).unwrap();
        app.login("Anna", PASSWORD).unwrap();
        let films = app
            .items(ItemQuery {
                kind: ListKind::Movies,
                ..ItemQuery::default()
            })
            .unwrap();
        assert!(
            films
                .items
                .iter()
                .any(|i| i.title.contains("Paper Lanterns")),
            "{:?}",
            films.items
        );
    })
    .await
    .unwrap();
    // A browser keeps its connections open: the server still stops.
    let idle = TcpStream::connect(addr).unwrap();
    stop.send(()).unwrap();
    tokio::time::timeout(Duration::from_secs(20), task)
        .await
        .expect("stops in time")
        .unwrap()
        .unwrap();
    drop(idle);
}
