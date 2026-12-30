// SPDX-License-Identifier: MPL-2.0
//! SRV-034: an administrator tells the server what a film is. A device that
//! had the wrong one before gets the right one with its next scan.

use std::net::SocketAddr;
use std::path::Path;
use std::sync::Arc;

use pa_catalog::{Catalog, Item, SourcesConnector};
use pa_scanner::CancelToken;
use pa_server::{Config, Server};
use pa_sources::SourceManager;
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

const RIGHT: i64 = 841;
const PASSWORD: &str = "correct horse battery";

fn video(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..200_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

async fn http(addr: SocketAddr, method: &str, path: &str, body: Value) -> (u16, Value) {
    let body = body.to_string();
    let request = format!(
        "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\
         Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    );
    let mut stream = TcpStream::connect(addr).await.unwrap();
    stream.write_all(request.as_bytes()).await.unwrap();
    let mut raw = String::new();
    stream.read_to_string(&mut raw).await.unwrap();
    let (head, body) = raw.split_once("\r\n\r\n").unwrap();
    let status = head.split(' ').nth(1).unwrap().parse().unwrap();
    (status, serde_json::from_str(body).unwrap_or(Value::Null))
}

/// A phone with this server as a source.
fn phone(dir: &Path, address: &str) -> (Catalog, Arc<SourceManager>) {
    let db = dir.join("library.db");
    let cat = Catalog::open(&db).unwrap();
    let secrets = Arc::new(pa_secrets::MemoryStore::new());
    let sources = Arc::new(SourceManager::open(&db, secrets).unwrap());
    cat.set_connector(Arc::new(SourcesConnector::new(Arc::clone(&sources))));
    let password = pa_secrets::SecretString::new(PASSWORD);
    let account = pa_sources::kinolune_sign_in(address, None, "Admin", &password).unwrap();
    sources.create_kinolune(account, Some("Home")).unwrap();
    (cat, sources)
}

fn scanned(cat: &Catalog) -> Vec<Item> {
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    cat.movies().unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_film_named_on_the_server_is_right_on_a_device() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    video(&root, "Odd Title (1999)/Odd.Title.1999.mkv", 1);
    video(&root, "Wedding (2020)/Wedding.2020.mkv", 2);
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let mut config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Config::default()
    };
    config.tls.enabled = false;
    config.discovery.enabled = false;
    config.metadata.enabled = false;
    config.auth.trust_loopback = true;
    let server = Server::bind(&config, &data).await.unwrap();
    let addr = server.local_addr().unwrap();
    let catalog = server.media().catalog().clone();
    let db = data.join("library.sqlite3");
    blocking(move || {
        catalog
            .add_source(None, "local", "Films", root.to_str().unwrap(), None)
            .unwrap();
        assert_eq!(scanned(&catalog).len(), 2);
        // The providers were asked and know neither.
        let conn = pa_library::rusqlite::Connection::open(db).unwrap();
        let n = conn
            .execute(
                "INSERT INTO work_metadata (work_id, outcome, fetched_at_ms)
                 SELECT id, 'not_found', 1 FROM works",
                [],
            )
            .unwrap();
        assert_eq!(n, 2);
    })
    .await;
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    let (status, _) = http(
        addr,
        "POST",
        "/api/v1/auth/setup",
        json!({"name": "Admin", "password": PASSWORD}),
    )
    .await;
    assert!((200..300).contains(&status), "{status}");
    let (dir, address) = (tmp.path().to_owned(), format!("http://{addr}"));
    let (cat, sources) = blocking(move || {
        let (cat, sources) = phone(&dir, &address);
        let movies = scanned(&cat);
        assert_eq!(movies.len(), 2);
        assert!(movies.iter().all(|m| m.tmdb_id.is_none()));
        (cat, sources)
    })
    .await;

    let (status, inbox) = http(addr, "GET", "/api/v1/review", Value::Null).await;
    assert_eq!(status, 200, "{inbox}");
    assert_eq!((&inbox["manual"], &inbox["check"]), (&json!(2), &json!(0)));
    let find = |title: &str| {
        let items = inbox["items"].as_array().unwrap();
        let item = items
            .iter()
            .find(|i| i["title"].as_str().unwrap().contains(title));
        item.unwrap_or_else(|| panic!("{title}: {inbox}")).clone()
    };
    let odd = find("Odd");
    assert_eq!(odd["state"], "manual");
    assert_eq!(odd["files"], 1);
    assert_eq!(odd["sample_path"], "Odd Title (1999)/Odd.Title.1999.mkv");
    let work = |i: &Value| format!("/api/v1/review/{}", i["work"]);

    // Nothing is shown yet that could be confirmed; no provider is asked.
    let confirm = json!({"decision": "confirm"});
    assert_eq!(http(addr, "PUT", &work(&odd), confirm).await.0, 400);
    let search = format!("{}/search", work(&odd));
    assert_eq!(
        http(addr, "POST", &search, json!({"text": "1984"})).await.0,
        409
    );

    let choose = json!({"decision": "choose", "provider": "tmdb", "kind": "movie",
                        "id": RIGHT.to_string()});
    let (status, body) = http(addr, "PUT", &work(&odd), choose).await;
    assert_eq!(status, 204, "{body}");
    let own = json!({"decision": "own_video"});
    let (status, body) = http(addr, "PUT", &work(&find("Wedding")), own).await;
    assert_eq!(status, 204, "{body}");
    let (_, inbox) = http(addr, "GET", "/api/v1/review", Value::Null).await;
    assert_eq!(inbox["items"], json!([]), "{inbox}");

    blocking(move || {
        let movies = scanned(&cat);
        assert!(
            movies.iter().any(|m| m.tmdb_id == Some(RIGHT)),
            "{movies:?}"
        );
        drop(sources);
    })
    .await;
    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}
