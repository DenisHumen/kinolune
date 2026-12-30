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
        folders: pa_server::config::FoldersConfig {
            roots,
            ..Default::default()
        },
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
    let tmp = visible_dir();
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

/// A temporary folder that is not hidden (`tempdir` makes `.tmpXXXX`).
fn visible_dir() -> tempfile::TempDir {
    tempfile::Builder::new().prefix("kl-").tempdir().unwrap()
}

fn list(path: &Path) -> String {
    format!("/api/v1/folders?path={}", encode(path.to_str().unwrap()))
}

fn names(listing: &Value) -> Vec<String> {
    listing["folders"]
        .as_array()
        .unwrap()
        .iter()
        .map(|f| f["name"].as_str().unwrap().to_owned())
        .collect()
}

async fn add(server: &Running, token: &str, name: &str, path: &Path) -> Reply {
    let body = json!({"name": name, "path": path});
    server
        .call("POST", "/api/v1/libraries", Some(token), Some(body))
        .await
}

/// SRV-028: with the whole disk in reach, folders of the system, hidden ones
/// and the server's own data are neither shown nor taken as a library.
#[cfg(target_os = "linux")]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn secret_places_are_not_shown_and_not_taken() {
    let tmp = visible_dir();
    let home = tmp.path().join("home/anna");
    media(&home, "Videos/Arrival (2016)/Arrival.2016.mkv", 1);
    media(&home, ".ssh/keys/a.mkv", 2);
    media(&home, ".config/browser/b.mkv", 3);
    std::os::unix::fs::symlink(home.join(".ssh"), home.join("Holiday")).unwrap();
    let data = tmp.path().join("data");
    let (server, _s) = start(&config(Vec::new(), Vec::new()), &data).await;
    let admin = admin(&server).await;

    let r = server.get(&list(Path::new("/")), &admin).await;
    assert_eq!(r.status, 200, "{}", r.text());
    let top = names(&r.json());
    for system in ["etc", "proc", "root", "run", "sys", "usr", "var", "tmp"] {
        assert!(!top.iter().any(|n| n == system), "{system} in {top:?}");
    }
    let r = server.get(&list(&home), &admin).await;
    assert_eq!(names(&r.json()), ["Videos"], "nor a link to a hidden one");
    let r = server.get(&list(tmp.path()), &admin).await;
    assert_eq!(names(&r.json()), ["home"], "nor the data of the server");

    for secret in [
        PathBuf::from("/etc"),
        PathBuf::from("/var/lib"),
        PathBuf::from("/proc/self/root/etc"),
        home.join(".ssh"),
        home.join(".ssh/keys"),
        home.join("Holiday"),
        home.join(".config/browser"),
        data.clone(),
        data.join("cache"),
    ] {
        let r = server.get(&list(&secret), &admin).await;
        assert_eq!(r.status, 403, "shown: {}: {}", secret.display(), r.text());
        let r = add(&server, &admin, "x", &secret).await;
        assert_eq!(r.status, 403, "taken: {}: {}", secret.display(), r.text());
    }
    let r = add(&server, &admin, "x", Path::new("/")).await;
    assert_eq!(r.status, 403, "{}", r.text());
    assert!(r.text().contains("whole computer"), "{}", r.text());

    // A library cannot be moved there later either.
    let r = add(&server, &admin, "Films", &home.join("Videos")).await;
    assert_eq!(r.status, 201, "{}", r.text());
    let id = r.json()["id"].as_i64().unwrap();
    for path in [home.join(".ssh"), PathBuf::from("/")] {
        let r = server
            .call(
                "PATCH",
                &format!("/api/v1/libraries/{id}"),
                Some(&admin),
                Some(json!({"path": path})),
            )
            .await;
        assert_eq!(r.status, 403, "{}: {}", path.display(), r.text());
    }
    server.stop().await;
}

/// SRV-028: a container gets the folders of the computer one by one; the
/// picker shows them as `/` and begins at the person's home folder.
#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn mounted_folders_are_shown_as_the_whole_computer() {
    let tmp = visible_dir();
    let home = tmp.path().join("home");
    let anna = home.join("anna");
    let disk = tmp.path().join("disk");
    media(&anna, "Videos/a.mkv", 1);
    media(&disk, "Films/b.mkv", 2);
    std::fs::create_dir_all(tmp.path().join("container")).unwrap();
    // A place that is refused by itself, but somebody named it.
    let beside = tmp.path().join(".films");
    media(&beside, "Heat (1995)/Heat.1995.mkv", 3);
    std::fs::create_dir_all(beside.join(".secret")).unwrap();
    let mut config = config(vec![home.clone(), disk.clone(), beside.clone()], Vec::new());
    config.folders.whole = true;
    config.folders.home = Some(anna.clone());
    let (server, _s) = start(&config, &tmp.path().join("data")).await;
    let admin = admin(&server).await;

    let r = server.get("/api/v1/folders/roots", &admin).await;
    let v = r.json();
    let paths: Vec<&str> = v["roots"]
        .as_array()
        .unwrap()
        .iter()
        .map(|f| f["path"].as_str().unwrap())
        .collect();
    let real = |p: &Path| std::fs::canonicalize(p).unwrap();
    assert_eq!(paths[0], real(&anna).to_str().unwrap(), "{v}");
    assert_eq!(paths[1], real(&anna).join("Videos").to_str().unwrap());
    assert_eq!(*paths.last().unwrap(), "/");
    assert_eq!(v["limited"], false);

    let r = server.get(&list(Path::new("/")), &admin).await;
    assert_eq!(r.status, 200, "{}", r.text());
    let v = r.json();
    assert_eq!(v["folders"].as_array().unwrap().len(), 3, "{v}");
    assert_eq!(v["folders"][1]["path"], real(&disk).to_str().unwrap());
    assert!(
        paths.contains(&real(&beside).to_str().unwrap()),
        "{paths:?}"
    );
    let r = add(&server, &admin, "Heat", &beside).await;
    assert_eq!(r.status, 201, "named by the owner: {}", r.text());
    let r = add(&server, &admin, "x", &beside.join(".secret")).await;
    assert_eq!(r.status, 403, "{}", r.text());
    let r = server.get(&list(&disk), &admin).await;
    assert_eq!(r.json()["parent"], "/", "up to the whole computer");
    let r = server
        .get(&list(&tmp.path().join("container")), &admin)
        .await;
    assert_eq!(r.status, 403, "a folder of the container: {}", r.text());
    let r = add(&server, &admin, "x", Path::new("/")).await;
    assert_eq!(r.status, 403, "{}", r.text());
    let r = add(&server, &admin, "Films", &disk.join("Films")).await;
    assert_eq!(r.status, 201, "{}", r.text());
    server.stop().await;
}

/// SRV-028: a folder without the rights to read it is said to be closed, in
/// the picker and at the library, with the command that opens it; once it is
/// open the films appear without a word from anybody.
#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_closed_folder_is_never_silent() {
    use std::os::unix::fs::PermissionsExt;
    let mode = |p: &Path, m: u32| {
        std::fs::set_permissions(p, std::fs::Permissions::from_mode(m)).unwrap();
    };
    let tmp = visible_dir();
    let films = tmp.path().join("films");
    let private = films.join("Private");
    media(&films, "Arrival (2016)/Arrival.2016.mkv", 1);
    media(&private, "Dune (2021)/Dune.2021.mkv", 2);
    media(tmp.path(), "locked/a.mkv", 3);
    let locked = tmp.path().join("locked");
    mode(&private, 0o000);
    mode(&locked, 0o000);
    if std::fs::read_dir(&private).is_ok() {
        eprintln!("SKIPPED: root reads every folder, run this as a user");
        return;
    }
    let config = config(Vec::new(), Vec::new());
    let (server, _s) = start(&config, &tmp.path().join("data")).await;
    let admin = admin(&server).await;

    let real = std::fs::canonicalize(&films).unwrap();
    let r = server.get(&list(&films), &admin).await;
    let v = r.json();
    assert_eq!(names(&v), ["Arrival (2016)", "Private"], "{v}");
    assert_eq!(v["folders"][0]["closed"], false);
    assert_eq!(v["folders"][1]["closed"], true);
    if cfg!(target_os = "linux") {
        let command = v["folders"][1]["open_command"].as_str().unwrap();
        assert!(command.starts_with("sudo setfacl -m u:"), "{command}");
        assert!(command.ends_with("/films/Private'"), "{command}");
    }
    let r = server.get(&list(&private), &admin).await;
    assert_eq!(r.status, 403, "{}", r.text());
    let r = add(&server, &admin, "x", &locked).await;
    assert_eq!(r.status, 403, "an empty library in silence: {}", r.text());

    let r = add(&server, &admin, "Films", &films).await;
    assert_eq!(r.status, 201, "{}", r.text());
    let status = async |what: &str, f: &dyn Fn(&Value) -> bool| {
        let deadline = Instant::now() + Duration::from_secs(30);
        loop {
            let v = server.get("/api/v1/libraries/status", &admin).await.json();
            let l = v["libraries"][0].clone();
            if v["scan"].is_null() && v["queued_scans"] == 0 && f(&l) {
                return l;
            }
            assert!(Instant::now() < deadline, "{what}: {v}");
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    };
    let l = status("the closed folder is named", &|l| l["closed_folders"] == 1).await;
    assert_eq!(l["files"], 1, "{l}");
    assert_eq!(l["closed_folder"], real.join("Private").to_str().unwrap());

    // The person runs the command; nobody presses anything.
    mode(&private, 0o755);
    let l = status("the films appear", &|l| l["files"] == 2).await;
    assert_eq!(l["closed_folders"], 0, "{l}");
    assert_eq!(l["closed_folder"], Value::Null);

    // `chmod 700` on a folder above, long after the scan.
    mode(tmp.path(), 0o000);
    let l = status("closed again", &|l| l["closed_folders"] == 1).await;
    mode(tmp.path(), 0o755);
    assert_eq!(
        l["closed_folder"],
        real.parent().unwrap().to_str().unwrap(),
        "the folder to open is the one on the way"
    );
    mode(&locked, 0o755);
    server.stop().await;
}

/// SRV-028: a film that only its owner may read is in the list and cannot be
/// played. The library says so, and the player gets the reason.
#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_closed_film_is_named() {
    use std::os::unix::fs::PermissionsExt;
    let tmp = visible_dir();
    let films = tmp.path().join("films");
    media(&films, "Arrival (2016)/Arrival.2016.mkv", 1);
    media(&films, "Heat (1995)/Heat.1995.mkv", 2);
    let film = films.join("Heat (1995)/Heat.1995.mkv");
    let mode = |m| std::fs::set_permissions(&film, std::fs::Permissions::from_mode(m)).unwrap();
    mode(0o000);
    if std::fs::read(&film).is_ok() {
        eprintln!("SKIPPED: root reads every file, run this as a user");
        return;
    }
    let config = config(Vec::new(), Vec::new());
    let (server, mut s) = start(&config, &tmp.path().join("data")).await;
    let admin = admin(&server).await;
    let r = add(&server, &admin, "Films", &films).await;
    assert_eq!(r.status, 201, "{}", r.text());
    s.scans_done(Duration::from_secs(30)).await;
    let status = async || {
        let v = server.get("/api/v1/libraries/status", &admin).await.json();
        assert_eq!(v["may_change_files"], false);
        v["libraries"][0].clone()
    };
    let l = status().await;
    assert_eq!((&l["files"], &l["closed_folders"]), (&json!(2), &json!(1)));
    let real = std::fs::canonicalize(&film).unwrap();
    assert_eq!(l["closed_folder"], real.to_str().unwrap());
    if cfg!(target_os = "linux") {
        let command = l["open_command"].as_str().unwrap();
        assert!(command.contains(":r '"), "a file is read: {command}");
    }
    let mut answers = Vec::new();
    for n in 1..10 {
        let r = server
            .call(
                "POST",
                &format!("/api/v1/files/{n}/stream"),
                Some(&admin),
                None,
            )
            .await;
        answers.push(r.status);
        if r.status == 403 {
            assert!(r.text().contains("not allowed to read"), "{}", r.text());
        }
    }
    answers.sort_unstable();
    assert_eq!(answers[..3], [200, 403, 404], "{answers:?}");
    mode(0o644);
    let l = status().await;
    assert_eq!((&l["files"], &l["closed_folders"]), (&json!(2), &json!(0)));
    server.stop().await;
}

/// SRV-028: a library folder that became a link leads where nobody chose:
/// nothing is read or served from there, and the library says so.
#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_library_that_became_a_link_is_not_followed() {
    let tmp = visible_dir();
    let films = tmp.path().join("shared/films");
    let private = tmp.path().join("anna");
    media(&films, "Heat (1995)/Heat.1995.mkv", 1);
    media(&private, "Heat (1995)/Heat.1995.mkv", 9);
    media(&private, "Holiday (2020)/Holiday.2020.mkv", 9);
    // A link in the config file is the word of the owner.
    let linked = tmp.path().join("linked");
    media(tmp.path(), "real/Alien (1979)/Alien.1979.mkv", 3);
    std::os::unix::fs::symlink(tmp.path().join("real"), &linked).unwrap();
    let library = pa_server::config::LibraryConfig {
        name: "Linked".to_owned(),
        path: linked,
    };
    let config = config(Vec::new(), vec![library]);
    let (server, mut s) = start(&config, &tmp.path().join("data")).await;
    let admin = admin(&server).await;
    // The one of the config file first: its end is not that of the next one.
    s.scans_done(Duration::from_secs(30)).await;
    let r = add(&server, &admin, "Films", &films).await;
    assert_eq!(r.status, 201, "{}", r.text());
    s.scans_done(Duration::from_secs(30)).await;

    std::fs::rename(&films, tmp.path().join("shared/old")).unwrap();
    std::os::unix::fs::symlink(&private, &films).unwrap();
    let r = server
        .call("POST", "/api/v1/libraries/scan", Some(&admin), None)
        .await;
    assert_eq!(r.status, 202);
    tokio::time::sleep(Duration::from_secs(1)).await;
    s.scans_done(Duration::from_secs(30)).await;
    let v = server.get("/api/v1/libraries/status", &admin).await.json();
    let of = |name: &str| {
        let all = v["libraries"].as_array().unwrap();
        all.iter().find(|l| l["name"] == name).unwrap().clone()
    };
    assert_eq!(of("Films")["files"], 1, "{v}");
    let error = of("Films")["last_error"].as_str().unwrap().to_owned();
    assert!(error.contains("link to another place"), "{error}");
    assert_eq!(of("Linked")["files"], 1);
    assert_eq!(of("Linked")["last_error"], Value::Null, "{v}");
    let mut served = 0;
    for n in 1..10 {
        let r = server.get(&format!("/api/v1/files/{n}"), &admin).await;
        served += u32::from(r.status == 200);
    }
    assert_eq!(served, 1, "only the film of the linked library");
    server.stop().await;
}

/// SRV-028: whatever lies in a library or is linked from it, only media
/// files are given out.
#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn only_media_leaves_a_library() {
    let tmp = visible_dir();
    let home = tmp.path().join("anna");
    media(&home, "Arrival (2016)/Arrival.2016.mkv", 1);
    let secret = b"-----BEGIN OPENSSH PRIVATE KEY-----".repeat(200);
    for file in [".ssh/id_ed25519", ".ssh/kept.mkv", "passwords.txt"] {
        let file = home.join(file);
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(file, &secret).unwrap();
    }
    std::fs::write(tmp.path().join("outside.mkv"), &secret).unwrap();
    let dir = home.join("Arrival (2016)");
    for (link, to) in [
        ("Dune.2021.mkv", home.join(".ssh/id_ed25519")),
        ("Heat.1995.mkv", home.join(".ssh/kept.mkv")),
        ("Ronin.1998.mkv", home.join("passwords.txt")),
        ("Alien.1979.mkv", tmp.path().join("outside.mkv")),
        ("Arrival.2016.srt", home.join(".ssh/id_ed25519")),
        ("poster.jpg", home.join(".ssh/id_ed25519")),
        ("Arrival.2016.nfo", home.join("passwords.txt")),
    ] {
        std::os::unix::fs::symlink(to, dir.join(link)).unwrap();
    }
    let (server, mut s) = start(
        &config(vec![home.clone()], Vec::new()),
        &tmp.path().join("data"),
    )
    .await;
    let admin = admin(&server).await;
    let r = add(&server, &admin, "Home", &home).await;
    assert_eq!(r.status, 201, "{}", r.text());
    let id = r.json()["id"].as_i64().unwrap();
    s.scans_done(Duration::from_secs(30)).await;

    let leaks = |r: &Reply| r.body.windows(20).any(|w| w == &secret[..20]);
    let mut served = 0;
    // Ids are small numbers: ask for every one that can be there.
    for n in 1..40 {
        for path in [
            format!("/api/v1/files/{n}"),
            format!("/api/v1/sidecars/{n}"),
            format!("/api/v1/items/{n}/images/poster"),
        ] {
            let r = server.get(&path, &admin).await;
            assert!(!leaks(&r), "{path} gave the key away");
            served += u32::from(r.status == 200);
        }
        for path in [
            format!("/api/v1/files/{n}/stream"),
            format!("/api/v1/sidecars/{n}/stream"),
        ] {
            let r = server.call("POST", &path, Some(&admin), None).await;
            if r.status == 200 {
                let url = r.json()["url"].as_str().unwrap().to_owned();
                let r = server.call("GET", &url, None, None).await;
                assert!(!leaks(&r), "{path} gave the key away");
                served += 1;
            }
        }
    }
    let files = server
        .get(&format!("/api/v1/libraries/{id}/files"), &admin)
        .await;
    assert!(served >= 2, "the film itself is served: {}", files.text());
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

/// SRV-033: the container showed the folder as `/media`, now it has its real
/// path. The library follows, nothing is read again; a library whose files
/// are where they were stays.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_library_follows_a_folder_that_got_its_real_name() {
    let tmp = tempfile::tempdir().unwrap();
    let top = std::fs::canonicalize(tmp.path()).unwrap();
    let (old, new, other) = (top.join("media"), top.join("home/anna"), top.join("other"));
    library(&old.join("films"), 12);
    library(&other, 12);
    std::fs::create_dir_all(new.join("films")).unwrap();
    let data = top.join("data");
    let mut config = config(vec![top.clone()], Vec::new());
    let (server, mut s) = start(&config, &data).await;
    let admin = admin(&server).await;
    for (name, path) in [("Films", old.join("films")), ("Other", other.clone())] {
        add(&server, &admin, name, &path).await;
        s.scans_done(Duration::from_secs(300)).await;
    }
    let before = server.get("/api/v1/libraries", &admin).await.json();
    server.stop().await;

    // Asked for, but the files are still at the old place: nothing moves.
    config.folders.moved = Some((old.clone(), new.clone()));
    let (server, mut s) = start(&config, &data).await;
    s.scans_done(Duration::from_secs(300)).await;
    let status = server.get("/api/v1/libraries/status", &admin).await.json();
    assert_eq!(
        status["libraries"][0]["path"],
        old.join("films").to_str().unwrap()
    );
    server.stop().await;

    // The container is made anew: the old name is an empty folder now.
    std::fs::remove_dir(new.join("films")).unwrap();
    std::fs::rename(old.join("films"), new.join("films")).unwrap();
    std::fs::create_dir_all(old.join("films")).unwrap();
    let (server, mut s) = start(&config, &data).await;
    let events = s.scans_done(Duration::from_secs(300)).await;
    assert_eq!(analyzed(&events), 0, "read again: {events:?}");
    let after = server.get("/api/v1/libraries", &admin).await.json();
    let status = server.get("/api/v1/libraries/status", &admin).await.json();
    let path = |i: usize| status["libraries"][i]["path"].as_str().unwrap().to_owned();
    assert_eq!(path(0), new.join("films").to_str().unwrap());
    assert_eq!(path(1), other.to_str().unwrap());
    let (was, is) = (&before["libraries"], &after["libraries"]);
    for i in 0..2 {
        for same in ["id", "name", "movies", "shows"] {
            assert_eq!(was[i][same], is[i][same], "{same}: {after}");
        }
    }
    server.stop().await;
}

/// The done-when of SRV-005: 10 000 files. Slow in debug builds:
/// `cargo test -p pa-server --release --test libraries -- --ignored`.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "10 000 files: run by hand in release"]
async fn ten_thousand_files() {
    index_and_restart(10_000).await;
}

/// SRV-030: whatever is in a library can be deleted by the owner, with nothing
/// set up; it goes to the trash and comes back.
#[tokio::test(flavor = "multi_thread")]
async fn the_owner_deletes_films_and_brings_them_back() {
    let tmp = tempfile::tempdir().unwrap();
    let (open, closed) = (tmp.path().join("films"), tmp.path().join("archive"));
    media(&open, "Dune (2021)/Dune.2021.mkv", 1);
    std::fs::write(open.join("Dune (2021)/Dune.2021.ru.srt"), "1").unwrap();
    media(&open, "Dark/Season 1/Dark.S01E01.mkv", 2);
    media(&open, "Dark/Season 1/Dark.S01E02.mkv", 3);
    media(&closed, "Heat (1995)/Heat.1995.mkv", 4);
    let mut config = config(vec![tmp.path().to_owned()], Vec::new());
    let (server, mut own) = start(&config, &tmp.path().join("data")).await;
    let admin = admin(&server).await;
    for (name, dir) in [("Films", &open), ("Archive", &closed)] {
        assert_eq!(add(&server, &admin, name, dir).await.status, 201);
    }
    own.scans_done(Duration::from_secs(30)).await;
    wait_for(&server, &admin, "both libraries", |v| {
        let all = v["libraries"].as_array().unwrap();
        let sum = |key| all.iter().map(|l| l[key].as_u64().unwrap()).sum::<u64>();
        (sum("movies"), sum("shows")) == (2, 1)
    })
    .await;

    let find = async |kind: &str, title: &str| -> Option<String> {
        let list = server
            .get(&format!("/api/v1/items?kind={kind}"), &admin)
            .await
            .json();
        let found = list["items"].as_array().unwrap().iter();
        let mut found = found.filter(|i| i["title"] == title);
        found.next().map(|i| i["id"].as_str().unwrap().to_owned())
    };
    let ask = async |token: Option<&str>, path: &str, items: &[&str]| {
        server
            .call("POST", path, token, Some(json!({ "items": items })))
            .await
    };
    let dune = find("movie", "Dune").await.unwrap();
    let heat = find("movie", "Heat").await.unwrap();
    let dark = find("show", "Dark").await.unwrap();

    // Only the owner: nobody else, and nobody without a session.
    let kira = member(&server, &admin).await;
    for path in ["/api/v1/deletions", "/api/v1/deletions/plan"] {
        assert_eq!(ask(Some(&kira), path, &[&dune]).await.status, 403);
        assert_eq!(ask(None, path, &[&dune]).await.status, 401);
    }
    assert_eq!(server.get("/api/v1/deletions", &kira).await.status, 403);

    // The plan changes nothing and says what goes.
    let plan = ask(Some(&admin), "/api/v1/deletions/plan", &[&dune]).await;
    assert_eq!(plan.status, 200, "{}", plan.text());
    let plan = plan.json();
    assert_eq!(plan["entries"][0]["path"], "Dune (2021)");
    assert_eq!(plan["entries"][0]["folder"], true);
    assert_eq!(plan["trash_days"], 30);
    assert!(plan.get("blocked").is_none(), "{plan}");
    assert!(open.join("Dune (2021)/Dune.2021.mkv").exists());

    let item = server.get(&format!("/api/v1/items/{dune}"), &admin).await;
    assert_eq!(item.status, 200);
    let gone = ask(Some(&admin), "/api/v1/deletions", &[&dune]).await;
    assert_eq!(gone.status, 200, "{}", gone.text());
    assert!(!open.join("Dune (2021)").exists());
    assert_eq!(find("movie", "Dune").await, None, "at once, without a scan");
    assert!(find("movie", "Heat").await.is_some());

    // One episode: the show stays.
    let show = server.get(&format!("/api/v1/items/{dark}"), &admin).await;
    let first = show.json()["episodes"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_eq!(
        ask(Some(&admin), "/api/v1/deletions", &[&first])
            .await
            .status,
        200
    );
    assert!(!open.join("Dark/Season 1/Dark.S01E01.mkv").exists());
    assert!(open.join("Dark/Season 1/Dark.S01E02.mkv").exists());

    let trash = server.get("/api/v1/deletions", &admin).await.json();
    let trash = trash.as_array().unwrap();
    assert_eq!(trash.len(), 2, "{trash:?}");
    let film = trash.iter().find(|t| t["path"] == "Dune (2021)").unwrap();
    let days = film["expires_ms"].as_i64().unwrap() - film["deleted_ms"].as_i64().unwrap();
    assert_eq!(days, 30 * 24 * 60 * 60 * 1000);
    let back = format!(
        "/api/v1/deletions/{}/{}/restore",
        film["library_id"],
        encode(film["id"].as_str().unwrap())
    );
    assert_eq!(
        server.call("POST", &back, Some(&kira), None).await.status,
        403
    );
    let r = server.call("POST", &back, Some(&admin), None).await;
    assert_eq!(r.status, 204, "{}", r.text());
    assert!(open.join("Dune (2021)/Dune.2021.ru.srt").exists());
    assert_eq!(
        find("movie", "Dune").await.as_deref(),
        Some(&*dune),
        "the same film"
    );
    assert_eq!(
        server.call("POST", &back, Some(&admin), None).await.status,
        404
    );

    // For good, past the trash; and out of the trash for good.
    let body = json!({"items": [&dune], "permanent": true});
    let r = server
        .call("POST", "/api/v1/deletions", Some(&admin), Some(body))
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
    assert!(!open.join("Dune (2021)").exists());
    let trash = server.get("/api/v1/deletions", &admin).await.json();
    let left = trash.as_array().unwrap();
    assert_eq!(left.len(), 1, "only the episode: {left:?}");
    let episode = format!(
        "/api/v1/deletions/{}/{}",
        left[0]["library_id"],
        encode(left[0]["id"].as_str().unwrap())
    );
    for (token, status) in [(&kira, 403), (&admin, 204), (&admin, 404)] {
        let r = server.call("DELETE", &episode, Some(token), None).await;
        assert_eq!(r.status, status, "{}", r.text());
    }

    // Nothing but films and shows, and nothing outside of the trash.
    for bad in ["t1", "../x", ""] {
        assert_eq!(
            ask(Some(&admin), "/api/v1/deletions", &[bad]).await.status,
            400
        );
    }
    assert_eq!(
        ask(Some(&admin), "/api/v1/deletions", &[]).await.status,
        400
    );
    let out = "/api/v1/deletions/1/..%2F..%2Farchive/restore";
    assert_eq!(
        server.call("POST", out, Some(&admin), None).await.status,
        404
    );
    server.stop().await;

    // An owner who wants no film to go says so once, for all of them.
    config.folders.keep_files = true;
    let (server, _own) = start(&config, &tmp.path().join("data")).await;
    let ask = async |path: &str| {
        let login = json!({"name": "Admin", "password": ADMIN_PASSWORD});
        let r = server
            .call("POST", "/api/v1/auth/login", None, Some(login))
            .await;
        let token = r.json()["access_token"].as_str().unwrap().to_owned();
        let items = Some(json!({ "items": [&heat] }));
        server.call("POST", path, Some(&token), items).await
    };
    assert_eq!(ask("/api/v1/deletions/plan").await.json()["blocked"], "off");
    assert_eq!(ask("/api/v1/deletions").await.status, 403);
    assert!(closed.join("Heat (1995)/Heat.1995.mkv").exists());
    server.stop().await;
}
