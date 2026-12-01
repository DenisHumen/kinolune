// SPDX-License-Identifier: MPL-2.0
//! SRV-007: direct play — stream links a player opens without other
//! credentials, `Range` and `HEAD`, the end of a link with its session,
//! the playback activity while bytes flow, and path fuzzing over HTTP
//! (whatever path the library database holds, nothing outside the
//! library's root is served).

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::Path;
use std::time::Duration;

use pa_scanner::CancelToken;
use pa_server::activity::{Activity, ActivityKind};
use pa_server::{Config, Library, Server};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

const ADMIN_PASSWORD: &str = "correct horse battery";

fn media(root: &Path, rel: &str, seed: u8, len: u32) -> Vec<u8> {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..len)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, &data).unwrap();
    data
}

struct Reply {
    status: u16,
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

impl Reply {
    fn json(&self) -> Value {
        serde_json::from_slice(&self.body)
            .unwrap_or_else(|e| panic!("{e}: {}", String::from_utf8_lossy(&self.body)))
    }
}

fn request(
    method: &str,
    path: &str,
    token: Option<&str>,
    headers: &[(&str, &str)],
    body: Option<&Value>,
) -> String {
    let body = body.map(ToString::to_string).unwrap_or_default();
    let mut r = format!(
        "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\
         Content-Type: application/json\r\nContent-Length: {}\r\n",
        body.len()
    );
    if let Some(token) = token {
        r.push_str(&format!("Authorization: Bearer {token}\r\n"));
    }
    for (name, value) in headers {
        r.push_str(&format!("{name}: {value}\r\n"));
    }
    r.push_str("\r\n");
    r.push_str(&body);
    r
}

async fn read_head(reader: &mut BufReader<TcpStream>) -> (u16, HashMap<String, String>) {
    let mut line = String::new();
    reader.read_line(&mut line).await.unwrap();
    let status = line.split(' ').nth(1).unwrap().parse().unwrap();
    let mut headers = HashMap::new();
    loop {
        line.clear();
        reader.read_line(&mut line).await.unwrap();
        let header = line.trim_end();
        if header.is_empty() {
            return (status, headers);
        }
        if let Some((name, value)) = header.split_once(':') {
            headers.insert(name.to_ascii_lowercase(), value.trim().to_owned());
        }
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
    let mut stream = TcpStream::connect(addr).await.unwrap();
    stream
        .write_all(request(method, path, token, headers, body.as_ref()).as_bytes())
        .await
        .unwrap();
    let mut reader = BufReader::new(stream);
    let (status, headers) = read_head(&mut reader).await;
    let mut raw = Vec::new();
    if method != "HEAD" {
        reader.read_to_end(&mut raw).await.unwrap();
    }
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
    library: Library,
    activity: Activity,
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

    async fn stop(self) {
        self.stop.send(()).unwrap();
        self.task.await.unwrap().unwrap();
    }
}

async fn start(data: &Path, media_root: &Path) -> Running {
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: pa_server::config::TlsConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    std::fs::create_dir_all(data).unwrap();
    let server = Server::bind(&config, data).await.unwrap();
    let catalog = server.media().catalog().clone();
    let root = media_root.to_owned();
    tokio::task::spawn_blocking(move || {
        catalog
            .add_source(None, "local", "Films", root.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
    })
    .await
    .unwrap();
    let addr = server.local_addr().unwrap();
    let library = server.library().clone();
    let activity = server.activity().clone();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    Running {
        addr,
        library,
        activity,
        stop,
        task,
    }
}

/// Creates the administrator; returns (access, refresh) tokens.
async fn admin(server: &Running) -> (String, String) {
    let r = server
        .call(
            "POST",
            "/api/v1/auth/setup",
            None,
            Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
        )
        .await;
    assert_eq!(r.status, 201);
    let t = &r.json()["tokens"];
    (
        t["access_token"].as_str().unwrap().to_owned(),
        t["refresh_token"].as_str().unwrap().to_owned(),
    )
}

/// id of the media file whose path ends with `suffix`.
async fn file_id(server: &Running, token: &str, suffix: &str) -> i64 {
    let r = server
        .call("GET", "/api/v1/libraries", Some(token), None)
        .await;
    let library = r.json()["libraries"][0]["id"].as_i64().unwrap();
    let r = server
        .call(
            "GET",
            &format!("/api/v1/libraries/{library}/files?limit=500"),
            Some(token),
            None,
        )
        .await;
    r.json()["files"]
        .as_array()
        .unwrap()
        .iter()
        .find(|f| f["path"].as_str().unwrap().ends_with(suffix))
        .unwrap_or_else(|| panic!("no {suffix}"))["id"]
        .as_i64()
        .unwrap()
}

async fn link(server: &Running, token: &str, id: i64) -> Value {
    let r = server
        .call(
            "POST",
            &format!("/api/v1/files/{id}/stream"),
            Some(token),
            None,
        )
        .await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(r.headers["cache-control"], "private");
    r.json()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn stream_links_play_without_credentials() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    let dune = media(&root, "Movies/Dune (2021)/Dune 2021.mkv", 1, 300_000);
    media(&root, "Movies/Arrival.mp4", 2, 1000);
    std::fs::write(
        root.join("Movies/Dune (2021)/Dune 2021.ru.srt"),
        "1\n00:00:01,000 --> 00:00:02,000\nПривет\n",
    )
    .unwrap();
    let server = start(&tmp.path().join("data"), &root).await;
    let (access, refresh) = admin(&server).await;
    let id = file_id(&server, &access, "Dune 2021.mkv").await;

    // No sign-in, no link.
    let r = server
        .call("POST", &format!("/api/v1/files/{id}/stream"), None, None)
        .await;
    assert_eq!(r.status, 401);
    let r = server
        .call("POST", "/api/v1/files/999999/stream", Some(&access), None)
        .await;
    assert_eq!(r.status, 404);

    let l = link(&server, &access, id).await;
    let url = l["url"].as_str().unwrap().to_owned();
    assert!(url.starts_with("/api/v1/stream/"), "{url}");
    assert!(url.ends_with("/Dune%202021.mkv"), "{url}");
    assert_eq!(l["size"], 300_000);
    assert_eq!(l["content_type"], "video/x-matroska");
    assert!(l["expires_ms"].as_i64().unwrap() > 0);

    // The whole file, no credentials.
    let r = server.call("GET", &url, None, None).await;
    assert_eq!(r.status, 200);
    assert_eq!(r.headers["content-type"], "video/x-matroska");
    assert_eq!(r.headers["accept-ranges"], "bytes");
    assert_eq!(r.body, dune);
    // Ranges, as a player seeks.
    for (range, start, end) in [
        ("bytes=1000-1999", 1000usize, 1999usize),
        ("bytes=299990-", 299_990, 299_999),
        ("bytes=-16", 299_984, 299_999),
        ("bytes=150000-150000", 150_000, 150_000),
    ] {
        let r = http(server.addr, "GET", &url, None, &[("Range", range)], None).await;
        assert_eq!(r.status, 206, "{range}");
        assert_eq!(
            r.headers["content-range"],
            format!("bytes {start}-{end}/300000")
        );
        assert_eq!(r.body, &dune[start..=end], "{range}");
    }
    let r = http(
        server.addr,
        "GET",
        &url,
        None,
        &[("Range", "bytes=300000-")],
        None,
    )
    .await;
    assert_eq!(r.status, 416);
    assert_eq!(r.headers["content-range"], "bytes */300000");
    // HEAD: the headers a player probes with.
    let r = http(server.addr, "HEAD", &url, None, &[], None).await;
    assert_eq!(r.status, 200);
    assert_eq!(r.headers["content-length"], "300000");
    assert_eq!(r.headers["content-type"], "video/x-matroska");

    // The name segment is informational; the token is what counts.
    let token = url
        .trim_start_matches("/api/v1/stream/")
        .split('/')
        .next()
        .unwrap()
        .to_owned();
    let r = server
        .call("GET", &format!("/api/v1/stream/{token}/x.bin"), None, None)
        .await;
    assert_eq!(r.status, 200);
    assert_eq!(r.body, dune);
    // A tampered token or a token of another file does not open anything.
    let mut bad = token.clone().into_bytes();
    let last = bad.len() - 3;
    bad[last] = if bad[last] == b'A' { b'B' } else { b'A' };
    let bad = String::from_utf8(bad).unwrap();
    for path in [
        format!("/api/v1/stream/{bad}/Dune%202021.mkv"),
        "/api/v1/stream/AAAA/Dune.mkv".to_owned(),
        "/api/v1/stream/../../files/1".to_owned(),
    ] {
        let r = server.call("GET", &path, None, None).await;
        assert!(r.status == 401 || r.status == 404, "{path}: {}", r.status);
        assert_ne!(r.body, dune);
    }

    // A sidecar link (subtitles for an external player).
    let r = server
        .call("GET", "/api/v1/libraries", Some(&access), None)
        .await;
    let library = r.json()["libraries"][0]["id"].as_i64().unwrap();
    let r = server
        .call(
            "GET",
            &format!("/api/v1/libraries/{library}/sidecars"),
            Some(&access),
            None,
        )
        .await;
    let sub = r.json()["sidecars"]
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["path"].as_str().unwrap().ends_with(".srt"))
        .unwrap()["id"]
        .as_i64()
        .unwrap();
    let r = server
        .call(
            "POST",
            &format!("/api/v1/sidecars/{sub}/stream"),
            Some(&access),
            None,
        )
        .await;
    assert_eq!(r.status, 200);
    let sub_url = r.json()["url"].as_str().unwrap().to_owned();
    let r = server.call("GET", &sub_url, None, None).await;
    assert_eq!(r.status, 200);
    assert_eq!(r.headers["content-type"], "application/x-subrip");
    assert!(String::from_utf8_lossy(&r.body).contains("Привет"));

    // Signing out ends the session's links at once.
    let r = server
        .call(
            "POST",
            "/api/v1/auth/logout",
            None,
            Some(json!({"refresh_token": refresh})),
        )
        .await;
    assert!(r.status == 204 || r.status == 200, "{}", r.status);
    let r = server.call("GET", &url, None, None).await;
    assert_eq!(r.status, 401);
    let r = server.call("GET", &sub_url, None, None).await;
    assert_eq!(r.status, 401);

    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_running_stream_keeps_the_server_busy() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    // Sparse 256 MiB: far more than socket buffers hold.
    let big = std::fs::File::create(root.join("Movies/Big Film 2020.mkv")).unwrap();
    big.set_len(256 << 20).unwrap();
    drop(big);
    let server = start(&tmp.path().join("data"), &root).await;
    let (access, _) = admin(&server).await;
    let id = file_id(&server, &access, "Big Film 2020.mkv").await;
    let url = link(&server, &access, id).await["url"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_eq!(server.activity.count(ActivityKind::Playback), 0);

    let mut stream = TcpStream::connect(server.addr).await.unwrap();
    stream
        .write_all(request("GET", &url, None, &[], None).as_bytes())
        .await
        .unwrap();
    let mut reader = BufReader::new(stream);
    let (status, _) = read_head(&mut reader).await;
    assert_eq!(status, 200);
    let mut chunk = vec![0; 64 * 1024];
    reader.read_exact(&mut chunk).await.unwrap();
    assert_eq!(server.activity.count(ActivityKind::Playback), 1);
    // The player goes away: the activity ends.
    drop(reader);
    for _ in 0..100 {
        if server.activity.count(ActivityKind::Playback) == 0 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(server.activity.count(ActivityKind::Playback), 0);
    server.stop().await;
}

/// Tiny deterministic generator (no extra dependency for an async loop).
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }

    fn pick<'a>(&mut self, from: &[&'a str]) -> &'a str {
        from[usize::try_from(self.next() % from.len() as u64).unwrap()]
    }
}

/// Whatever path the database holds for a file (a broken scan, a hostile
/// edit), a stream link serves only files inside the library's root.
#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn fuzzed_paths_never_leave_the_library_root() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    let inside = media(&root, "Movies/Inside 2001.mkv", 7, 4096);
    std::fs::write(tmp.path().join("secret.txt"), b"outside the root").unwrap();
    let server = start(&tmp.path().join("data"), &root).await;
    // Links out of the root appear after the scan (the scanner does not
    // follow them anyway); the fuzzed paths try to go through them.
    std::os::unix::fs::symlink("../secret.txt", root.join("link_out")).unwrap();
    std::os::unix::fs::symlink(tmp.path(), root.join("dir_out")).unwrap();
    let (access, _) = admin(&server).await;
    let id = file_id(&server, &access, "Inside 2001.mkv").await;
    let url = link(&server, &access, id).await["url"]
        .as_str()
        .unwrap()
        .to_owned();
    let original: String = server
        .library
        .with(move |conn| {
            conn.query_row("SELECT path FROM files WHERE id = ?1", [id], |r| r.get(0))
        })
        .await
        .unwrap();
    let data = std::fs::canonicalize(tmp.path().join("data")).unwrap();
    let data = data.to_str().unwrap().to_owned();

    const PIECES: &[&str] = &[
        "..",
        ".",
        "",
        "Movies",
        "Inside 2001.mkv",
        "link_out",
        "dir_out",
        "secret.txt",
        "data",
        "auth.sqlite3",
        "library.sqlite3",
        "%2e%2e",
        "..\\..",
        "/etc/passwd",
        "\0",
        "~",
        "//",
        "Movies/../..",
        "media",
        "Movies/Inside 2001.mkv",
        "dir_out/media/Movies/Inside 2001.mkv",
    ];
    let mut rng = Rng(0x5eed_0007);
    let mut served = 0;
    let mut refused = 0;
    for case in 0..400u32 {
        let n = 1 + rng.next() % 6;
        let mut path: Vec<&str> = (0..n).map(|_| rng.pick(PIECES)).collect();
        if case.is_multiple_of(7) {
            path.insert(0, &data);
        }
        let mut rel = path.join("/");
        if rng.next().is_multiple_of(2) {
            rel.insert(0, '/');
        }
        let stored = rel.clone();
        let accepted = server
            .library
            .with(move |conn| {
                conn.execute("UPDATE files SET path = ?1 WHERE id = ?2", (stored, id))
                    .map(|_| ())
            })
            .await;
        // The schema itself refuses some paths (empty): nothing to serve.
        if accepted.is_err() {
            refused += 1;
            continue;
        }
        let r = server.call("GET", &url, None, None).await;
        match r.status {
            404 => {}
            200 => {
                assert_eq!(r.body, inside, "{rel:?} served something else");
                served += 1;
            }
            other => panic!("{rel:?}: status {other}"),
        }
        assert!(
            !String::from_utf8_lossy(&r.body).contains("outside the root"),
            "{rel:?} leaked"
        );
    }
    // Sanity: the generator does hit the real file sometimes.
    let fixed = original;
    server
        .library
        .with(move |conn| {
            conn.execute("UPDATE files SET path = ?1 WHERE id = ?2", (fixed, id))
                .map(|_| ())
        })
        .await
        .unwrap();
    let r = server.call("GET", &url, None, None).await;
    assert_eq!(r.status, 200);
    assert_eq!(r.body, inside);
    eprintln!(
        "fuzz: {served} of 400 paths resolved inside the root, {refused} refused by the schema"
    );
    assert!(refused < 100, "the fuzz must mostly reach the server");
    assert!(served > 0, "the fuzz must also hit legitimate paths");
    server.stop().await;
}
