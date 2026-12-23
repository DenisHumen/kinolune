// SPDX-License-Identifier: MPL-2.0
//! SRV-005: libraries on the server — created, changed and removed through
//! the API, folder browsing confined to the roots, scans, the watcher, and
//! a restart that does not scan everything again.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use pa_server::libraries::{LibraryEvent, ScanStage};
use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio::sync::{broadcast, oneshot};

const ADMIN_PASSWORD: &str = "correct horse battery";

/// A small fake media file with content unique to `seed`.
fn media(root: &Path, rel: &str, seed: u32) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let mut data = vec![0u8; 4096];
    data[..4].copy_from_slice(&seed.to_le_bytes());
    std::fs::write(path, &data).unwrap();
}

fn encode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'/' => {
                (b as char).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}

struct Reply {
    status: u16,
    #[allow(dead_code)]
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

impl Reply {
    fn json(&self) -> Value {
        serde_json::from_slice(&self.body)
            .unwrap_or_else(|e| panic!("{e}: {}", String::from_utf8_lossy(&self.body)))
    }

    fn text(&self) -> String {
        String::from_utf8_lossy(&self.body).into_owned()
    }
}

async fn http(
    addr: SocketAddr,
    method: &str,
    path: &str,
    token: Option<&str>,
    headers: &[(&str, &str)],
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
    for (name, value) in headers {
        request.push_str(&format!("{name}: {value}\r\n"));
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
    let mut raw = Vec::new();
    reader.read_to_end(&mut raw).await.unwrap();
    let body = if headers
        .get("transfer-encoding")
        .is_some_and(|t| t.eq_ignore_ascii_case("chunked"))
    {
        dechunk(&raw)
    } else {
        raw
    };
    Reply {
        status,
        headers,
        body,
    }
}

fn dechunk(mut raw: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    loop {
        let end = raw.windows(2).position(|w| w == b"\r\n").unwrap();
        let size =
            usize::from_str_radix(std::str::from_utf8(&raw[..end]).unwrap().trim(), 16).unwrap();
        raw = &raw[end + 2..];
        if size == 0 {
            return out;
        }
        out.extend_from_slice(&raw[..size]);
        raw = &raw[size + 2..];
    }
}

struct Running {
    addr: SocketAddr,
    stop: oneshot::Sender<()>,
    task: tokio::task::JoinHandle<Result<(), pa_server::Error>>,
}

impl Running {
    async fn call(
        &self,
        method: &str,
        path: &str,
        token: Option<&str>,
        body: Option<Value>,
    ) -> Reply {
        http(self.addr, method, path, token, &[], body).await
    }

    async fn get(&self, path: &str, token: &str) -> Reply {
        self.call("GET", path, Some(token), None).await
    }

    async fn stop(self) {
        self.stop.send(()).unwrap();
        self.task.await.unwrap().unwrap();
    }
}

fn config(roots: Vec<PathBuf>, libraries: Vec<pa_server::config::LibraryConfig>) -> Config {
    Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: pa_server::config::TlsConfig {
            enabled: false,
            ..Default::default()
        },
        folders: pa_server::config::FoldersConfig { roots },
        metadata: pa_server::config::MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        libraries,
        ..Config::default()
    }
}

async fn start(config: &Config, data: &Path) -> (Running, Server2) {
    std::fs::create_dir_all(data).unwrap();
    let server = Server::bind(config, data).await.unwrap();
    let addr = server.local_addr().unwrap();
    let events = server.libraries().subscribe();
    let libraries = server.libraries().clone();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    (Running { addr, stop, task }, Server2 { events, libraries })
}

struct Server2 {
    events: broadcast::Receiver<LibraryEvent>,
    libraries: pa_server::libraries::Libraries,
}

impl Server2 {
    /// Waits until no scan runs or waits, after at least one `scan.done`;
    /// returns the events seen.
    async fn scans_done(&mut self, timeout: Duration) -> Vec<LibraryEvent> {
        let deadline = Instant::now() + timeout;
        let mut seen = Vec::new();
        let mut done = false;
        loop {
            while let Ok(e) = self.events.try_recv() {
                done |= matches!(e, LibraryEvent::ScanDone { .. });
                seen.push(e);
            }
            let (scan, queued, _, _) = self.libraries.progress();
            if done && scan.is_none() && queued == 0 {
                return seen;
            }
            assert!(Instant::now() < deadline, "scans did not end: {seen:?}");
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    }
}

async fn admin(server: &Running) -> String {
    let r = server
        .call(
            "POST",
            "/api/v1/auth/setup",
            None,
            Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
        )
        .await;
    assert_eq!(r.status, 201, "{}", r.text());
    r.json()["tokens"]["access_token"]
        .as_str()
        .unwrap()
        .to_owned()
}

async fn member(server: &Running, admin: &str) -> String {
    let r = server
        .call(
            "POST",
            "/api/v1/users",
            Some(admin),
            Some(json!({"name": "Kira", "password": "kira's own password"})),
        )
        .await;
    assert_eq!(r.status, 201, "{}", r.text());
    let r = server
        .call(
            "POST",
            "/api/v1/auth/login",
            None,
            Some(json!({"name": "Kira", "password": "kira's own password"})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
    r.json()["access_token"].as_str().unwrap().to_owned()
}

async fn wait_for<F: Fn(&Value) -> bool>(server: &Running, token: &str, what: &str, f: F) -> Value {
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        let r = server.get("/api/v1/libraries", token).await;
        assert_eq!(r.status, 200, "{}", r.text());
        let v = r.json();
        if f(&v) {
            return v;
        }
        assert!(Instant::now() < deadline, "{what}: {v}");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

/// The folder picker of the setup wizard: roots, then folders, never out
/// of the roots (`..`, links); only administrators.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn folders_are_browsed_inside_the_roots_only() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    let secret = tmp.path().join("secret");
    std::fs::create_dir_all(root.join("Movies/Arrival (2016)")).unwrap();
    std::fs::create_dir_all(root.join("Сериалы")).unwrap();
    std::fs::create_dir_all(&secret).unwrap();
    #[cfg(unix)]
    std::os::unix::fs::symlink(&secret, root.join("escape")).unwrap();
    let real = std::fs::canonicalize(&root).unwrap();
    let (server, _s) = start(
        &config(vec![root.clone()], Vec::new()),
        &tmp.path().join("data"),
    )
    .await;
    let admin = admin(&server).await;

    let r = server.get("/api/v1/folders/roots", &admin).await;
    assert_eq!(r.status, 200, "{}", r.text());
    let roots = r.json()["roots"].clone();
    assert_eq!(roots.as_array().unwrap().len(), 1, "{roots}");
    assert_eq!(roots[0]["path"], real.to_str().unwrap());
    assert_eq!(roots[0]["name"], "media");

    let list = |p: &Path| format!("/api/v1/folders?path={}", encode(p.to_str().unwrap()));
    let r = server.get(&list(&root), &admin).await;
    assert_eq!(r.status, 200, "{}", r.text());
    let v = r.json();
    let names: Vec<&str> = v["folders"]
        .as_array()
        .unwrap()
        .iter()
        .map(|f| f["name"].as_str().unwrap())
        .collect();
    assert_eq!(
        names,
        ["Movies", "Сериалы"],
        "the escaping link is not listed"
    );
    assert_eq!(v["parent"], Value::Null, "the root has no parent to go to");
    let r = server.get(&list(&root.join("Movies")), &admin).await;
    assert_eq!(r.json()["parent"], real.to_str().unwrap());
    assert_eq!(r.json()["folders"][0]["name"], "Arrival (2016)");

    for outside in [
        root.join(".."),
        root.join("Movies/../../secret"),
        secret.clone(),
        PathBuf::from("/"),
    ] {
        let r = server.get(&list(&outside), &admin).await;
        assert_eq!(r.status, 403, "{}: {}", outside.display(), r.text());
    }
    #[cfg(unix)]
    {
        let r = server.get(&list(&root.join("escape")), &admin).await;
        assert_eq!(r.status, 403, "a link out of the roots: {}", r.text());
    }
    let r = server.get(&list(&root.join("missing")), &admin).await;
    assert_eq!(r.status, 404, "{}", r.text());
    let r = server.get("/api/v1/folders?path=media", &admin).await;
    assert_eq!(r.status, 400, "{}", r.text());

    let kira = member(&server, &admin).await;
    for path in [
        "/api/v1/folders/roots",
        &list(&root),
        "/api/v1/libraries/status",
    ] {
        let r = server.get(path, &kira).await;
        assert_eq!(r.status, 403, "{path}: {}", r.text());
    }
    server.stop().await;
}

/// BUG-080: without `[folders] roots` the administrator picks any folder the
/// server can read, from `/`: a folder outside the shortcuts (`/media`,
/// `/mnt`, the home folder) becomes a library and is scanned. Members still
/// cannot browse.
#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn without_configured_roots_any_folder_can_be_picked() {
    let tmp = tempfile::tempdir().unwrap();
    // Like `/home/user/media`: not under any default shortcut.
    let media_dir = tmp.path().join("home/user/media");
    media(&media_dir, "Movies/Arrival (2016)/Arrival.2016.mkv", 1);
    let real = std::fs::canonicalize(&media_dir).unwrap();
    let (server, _s) = start(&config(Vec::new(), Vec::new()), &tmp.path().join("data")).await;
    let admin = admin(&server).await;

    let r = server.get("/api/v1/folders/roots", &admin).await;
    assert_eq!(r.status, 200, "{}", r.text());
    let roots = r.json()["roots"].clone();
    assert!(
        roots
            .as_array()
            .unwrap()
            .iter()
            .any(|r| r["path"] == "/" && r["name"] == "/"),
        "the file system root is offered: {roots}"
    );

    let list = |p: &Path| format!("/api/v1/folders?path={}", encode(p.to_str().unwrap()));
    let r = server.get(&list(Path::new("/")), &admin).await;
    assert_eq!(r.status, 200, "{}", r.text());
    let r = server
        .get(&list(&media_dir.join("Movies/..")), &admin)
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
    assert_eq!(r.json()["path"], real.to_str().unwrap(), "`..` is resolved");
    assert_eq!(r.json()["folders"][0]["name"], "Movies");

    let r = server
        .call(
            "POST",
            "/api/v1/libraries",
            Some(&admin),
            Some(json!({"name": "Фильмы", "path": media_dir})),
        )
        .await;
    assert_eq!(r.status, 201, "{}", r.text());
    let id = r.json()["id"].as_i64().unwrap();
    wait_for(&server, &admin, "the picked folder is scanned", |v| {
        v["libraries"]
            .as_array()
            .unwrap()
            .iter()
            .any(|l| l["id"] == id && l["movies"] == 1)
    })
    .await;

    let kira = member(&server, &admin).await;
    for path in ["/api/v1/folders/roots".to_owned(), list(Path::new("/"))] {
        let r = server.get(&path, &kira).await;
        assert_eq!(r.status, 403, "{path}: {}", r.text());
    }
    server.stop().await;
}

/// Libraries are created, scanned, renamed, moved and removed through the
/// API; config libraries are read-only there; the watcher picks up new
/// files.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn libraries_are_managed_through_the_api() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    media(&root, "Movies/Arrival (2016)/Arrival.2016.mkv", 1);
    media(&root, "Movies/Dune (2021)/Dune.2021.mkv", 2);
    media(&root, "Shows/Dark/Season 1/Dark.S01E01.mkv", 3);
    media(&root, "Shows/Dark/Season 1/Dark.S01E02.mkv", 4);
    media(&root, "Config/Heat (1995)/Heat.1995.mkv", 5);
    std::fs::create_dir_all(tmp.path().join("outside")).unwrap();
    let config = config(
        vec![root.clone()],
        vec![pa_server::config::LibraryConfig {
            name: "Из конфига".to_owned(),
            path: root.join("Config"),
        }],
    );
    let (server, mut s) = start(&config, &tmp.path().join("data")).await;
    s.scans_done(Duration::from_secs(30)).await;
    let admin = admin(&server).await;
    let kira = member(&server, &admin).await;

    let r = server
        .call(
            "POST",
            "/api/v1/libraries",
            Some(&kira),
            Some(json!({"name": "Фильмы", "path": root.join("Movies")})),
        )
        .await;
    assert_eq!(
        r.status,
        403,
        "members do not manage libraries: {}",
        r.text()
    );
    let r = server
        .call(
            "POST",
            "/api/v1/libraries",
            Some(&admin),
            Some(json!({"name": "Фильмы", "path": root.join("Movies")})),
        )
        .await;
    assert_eq!(r.status, 201, "{}", r.text());
    let movies = r.json();
    let movies_id = movies["id"].as_i64().unwrap();
    assert_eq!(movies["managed"], "api");
    assert_eq!(movies["content"], "video");
    let v = wait_for(&server, &kira, "movies scanned", |v| {
        v["libraries"]
            .as_array()
            .unwrap()
            .iter()
            .any(|l| l["id"] == movies_id && l["movies"] == 2)
    })
    .await;
    assert_eq!(v["libraries"].as_array().unwrap().len(), 2, "{v}");

    for (body, status) in [
        (json!({"name": "Again", "path": root.join("Movies")}), 409),
        (
            json!({"name": "Inside", "path": root.join("Movies/Dune (2021)")}),
            409,
        ),
        (json!({"name": "Around", "path": root}), 409),
        (
            json!({"name": "Out", "path": tmp.path().join("outside")}),
            403,
        ),
        (
            json!({"name": "Up", "path": root.join("Movies/../..")}),
            403,
        ),
        (json!({"name": "Gone", "path": root.join("nope")}), 404),
        (json!({"name": " ", "path": root.join("Shows")}), 400),
        (
            json!({"name": "x", "path": root.join("Shows"), "extra": 1}),
            400,
        ),
    ] {
        let r = server
            .call(
                "POST",
                "/api/v1/libraries",
                Some(&admin),
                Some(body.clone()),
            )
            .await;
        assert_eq!(r.status, status, "{body}: {}", r.text());
    }

    let r = server
        .call(
            "POST",
            "/api/v1/libraries",
            Some(&admin),
            Some(json!({"name": "Сериалы", "path": root.join("Shows")})),
        )
        .await;
    assert_eq!(r.status, 201, "{}", r.text());
    let shows_id = r.json()["id"].as_i64().unwrap();
    wait_for(&server, &kira, "shows scanned", |v| {
        v["libraries"]
            .as_array()
            .unwrap()
            .iter()
            .any(|l| l["id"] == shows_id && l["shows"] == 1)
    })
    .await;

    // Rename.
    let r = server
        .call(
            "PATCH",
            &format!("/api/v1/libraries/{movies_id}"),
            Some(&admin),
            Some(json!({"name": "Кино"})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
    assert_eq!(r.json()["name"], "Кино");

    // Own videos: never recognized, still listed for the clients; and back.
    for content in ["personal", "video"] {
        let r = server
            .call(
                "PATCH",
                &format!("/api/v1/libraries/{shows_id}"),
                Some(&admin),
                Some(json!({"content": content})),
            )
            .await;
        assert_eq!(r.status, 200, "{}", r.text());
        assert_eq!(r.json()["content"], content);
        let r = server
            .get(&format!("/api/v1/libraries/{shows_id}/files"), &kira)
            .await;
        assert_eq!(r.status, 200, "{}", r.text());
        assert!(
            !r.json()["files"].as_array().unwrap().is_empty(),
            "{}",
            r.text()
        );
    }

    // Status for the administrator.
    let r = server.get("/api/v1/libraries/status", &admin).await;
    assert_eq!(r.status, 200, "{}", r.text());
    let status = r.json();
    let config_lib = status["libraries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|l| l["managed"] == "config")
        .unwrap()
        .clone();
    assert_eq!(config_lib["name"], "Из конфига");
    assert_eq!(config_lib["files"], 1);
    assert!(config_lib["last_scan_finished_ms"].as_i64().is_some());
    assert_eq!(status["metadata_enabled"], false);
    let config_id = config_lib["id"].as_i64().unwrap();

    // Config libraries are read-only here.
    let r = server
        .call(
            "PATCH",
            &format!("/api/v1/libraries/{config_id}"),
            Some(&admin),
            Some(json!({"name": "x"})),
        )
        .await;
    assert_eq!(r.status, 409, "{}", r.text());
    let r = server
        .call(
            "DELETE",
            &format!("/api/v1/libraries/{config_id}"),
            Some(&admin),
            None,
        )
        .await;
    assert_eq!(r.status, 409, "{}", r.text());

    // The watcher sees a new movie without a scan request. It is started
    // again after the scans above; on macOS (FSEvents) that takes a moment,
    // and a file written before it would only be seen by the next scan.
    let deadline = Instant::now() + Duration::from_secs(30);
    while s.libraries.scanning() {
        assert!(Instant::now() < deadline, "the scans did not end");
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    media(&root, "Movies/Heat 2 (2027)/Heat.2.2027.mkv", 6);
    wait_for(&server, &kira, "new file picked up by the watcher", |v| {
        v["libraries"]
            .as_array()
            .unwrap()
            .iter()
            .any(|l| l["id"] == movies_id && l["movies"] == 3)
    })
    .await;

    // A rescan on request.
    let r = server
        .call(
            "POST",
            &format!("/api/v1/libraries/{movies_id}/scan"),
            Some(&admin),
            None,
        )
        .await;
    assert_eq!(r.status, 202, "{}", r.text());
    let r = server
        .call("POST", "/api/v1/libraries/scan", Some(&admin), None)
        .await;
    assert_eq!(r.status, 202, "{}", r.text());
    let r = server
        .call("POST", "/api/v1/libraries/999/scan", Some(&admin), None)
        .await;
    assert_eq!(r.status, 404, "{}", r.text());

    // Remove: the library and what was recognized in it go, files stay.
    let r = server
        .call(
            "DELETE",
            &format!("/api/v1/libraries/{shows_id}"),
            Some(&admin),
            None,
        )
        .await;
    assert_eq!(r.status, 204, "{}", r.text());
    let v = server.get("/api/v1/libraries", &kira).await.json();
    assert!(
        v["libraries"]
            .as_array()
            .unwrap()
            .iter()
            .all(|l| l["id"] != shows_id),
        "{v}"
    );
    assert!(root.join("Shows/Dark/Season 1/Dark.S01E01.mkv").exists());
    let r = server
        .call(
            "DELETE",
            &format!("/api/v1/libraries/{shows_id}"),
            Some(&admin),
            None,
        )
        .await;
    assert_eq!(r.status, 404, "{}", r.text());
    server.stop().await;
}

/// Builds a library of `n` files: movies and shows with episodes.
fn library(root: &Path, n: u32) {
    let mut i = 0;
    let mut show = 0;
    while i < n {
        if show % 5 == 0 {
            media(
                root,
                &format!(
                    "Movies/Film {show} ({})/Film.{show}.{}.mkv",
                    1950 + show % 70,
                    1950 + show % 70
                ),
                i,
            );
            i += 1;
        } else {
            for e in 1..=24 {
                if i >= n {
                    break;
                }
                media(
                    root,
                    &format!("Shows/Series {show}/Season 1/Series.{show}.S01E{e:02}.mkv"),
                    i,
                );
                i += 1;
            }
        }
        show += 1;
    }
}

/// Largest count of files of the analyzing and recognizing steps.
fn analyzed(events: &[LibraryEvent]) -> u64 {
    events
        .iter()
        .filter_map(|e| match e {
            LibraryEvent::ScanProgress(p)
                if matches!(p.stage, ScanStage::Analyzing | ScanStage::Recognizing) =>
            {
                p.total
            }
            _ => None,
        })
        .max()
        .unwrap_or(0)
}

/// Indexes a library, then starts again: the second start reads no file
/// again (nothing new to analyze or recognize).
async fn index_and_restart(n: u32) {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    library(&root, n);
    let data = tmp.path().join("data");
    let config = config(
        vec![root.clone()],
        vec![pa_server::config::LibraryConfig {
            name: "Медиа".to_owned(),
            path: root.clone(),
        }],
    );
    let first = Instant::now();
    let (server, mut s) = start(&config, &data).await;
    let events = s.scans_done(Duration::from_secs(1800)).await;
    let first = first.elapsed();
    assert!(
        analyzed(&events) > 0,
        "the first start analyzes the files: {events:?}"
    );
    let admin = admin(&server).await;
    let status = server.get("/api/v1/libraries/status", &admin).await.json();
    assert_eq!(status["libraries"][0]["files"], u64::from(n), "{status}");
    let libs = server.get("/api/v1/libraries", &admin).await.json();
    let (movies, shows) = (
        libs["libraries"][0]["movies"].as_u64().unwrap(),
        libs["libraries"][0]["shows"].as_u64().unwrap(),
    );
    assert!(movies > 0 && shows > 0, "{libs}");
    server.stop().await;

    let second = Instant::now();
    let (server, mut s) = start(&config, &data).await;
    let events = s.scans_done(Duration::from_secs(1800)).await;
    let second = second.elapsed();
    eprintln!(
        "{n} files: first start {first:?}, second start {second:?}, {movies} movies, {shows} shows"
    );
    assert_eq!(
        analyzed(&events),
        0,
        "nothing is analyzed again: {events:?}"
    );
    let libs = server.get("/api/v1/libraries", &admin).await.json();
    assert_eq!(libs["libraries"][0]["movies"].as_u64().unwrap(), movies);
    assert_eq!(libs["libraries"][0]["shows"].as_u64().unwrap(), shows);
    assert!(
        second < first,
        "the second start is faster: {second:?} vs {first:?}"
    );
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_restart_does_not_scan_everything_again() {
    index_and_restart(600).await;
}

/// The done-when of SRV-005: 10 000 files. Slow in debug builds:
/// `cargo test -p pa-server --release --test libraries -- --ignored`.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "10 000 files: run by hand in release"]
async fn ten_thousand_files() {
    index_and_restart(10_000).await;
}
