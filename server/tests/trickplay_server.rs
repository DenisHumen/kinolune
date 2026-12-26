// SPDX-License-Identifier: MPL-2.0
//! SRV-024 done-when (trickplay): after a scan a movie has previews on the
//! server, and a client gets the frame for a time over the Media API in
//! well under 100 ms.
//!
//! - `previews_next_to_the_media_are_served_fast` always runs: a BIF of
//!   another server next to the movie is served as it is.
//! - `the_server_makes_previews_after_a_scan` needs FFmpeg shared libraries
//!   and a video:
//!
//! ```text
//! PA_FFMPEG_LIB_DIR=<dir with libavformat.so.61 …> \
//! KINOLUNE_TEST_TRICKPLAY_CLIP=<a video of a minute or more> \
//!   cargo nextest run -p pa-server --test trickplay_server
//! ```
//!
//!   Without them it is skipped, or fails with `PA_TEST_REQUIRE_LIBS=1`
//!   (CI: real-libs.yml).

use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use pa_server::config::{LibraryConfig, MetadataConfig, TlsConfig, TrickplayConfig};
use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

const ADMIN_PASSWORD: &str = "correct horse battery";
/// What a LAN client may wait for one preview.
const BUDGET: Duration = Duration::from_millis(100);

struct Reply {
    status: u16,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

impl Reply {
    fn json(&self) -> Value {
        serde_json::from_slice(&self.body)
            .unwrap_or_else(|e| panic!("{e}: {}", String::from_utf8_lossy(&self.body)))
    }

    fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(n, _)| n == name)
            .map(|(_, v)| v.as_str())
    }
}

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
    let mut raw = Vec::new();
    stream.read_to_end(&mut raw).await.unwrap();
    let end = raw.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    let head = String::from_utf8_lossy(&raw[..end]).into_owned();
    let mut lines = head.split("\r\n");
    let status = lines
        .next()
        .unwrap()
        .split(' ')
        .nth(1)
        .unwrap()
        .parse()
        .unwrap();
    let headers: Vec<(String, String)> = lines
        .filter_map(|l| l.split_once(':'))
        .map(|(n, v)| (n.to_ascii_lowercase(), v.trim().to_owned()))
        .collect();
    let mut body = raw[end + 4..].to_vec();
    if headers
        .iter()
        .any(|(n, v)| n == "transfer-encoding" && v.eq_ignore_ascii_case("chunked"))
    {
        body = dechunk(&body);
    }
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
    server: (pa_server::jobs::Jobs, pa_server::trickplay::Previews),
}

fn config(root: &Path, trickplay: TrickplayConfig) -> Config {
    Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: TlsConfig {
            enabled: false,
            ..Default::default()
        },
        metadata: MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        trickplay,
        libraries: vec![LibraryConfig {
            name: "Movies".into(),
            path: root.to_owned(),
        }],
        ..Config::default()
    }
}

async fn start(config: &Config, data: &Path) -> (Running, String) {
    std::fs::create_dir_all(data).unwrap();
    let server = Server::bind(config, data).await.unwrap();
    let addr = server.local_addr().unwrap();
    let parts = (server.jobs().clone(), server.previews().clone());
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let r = http(
        addr,
        "POST",
        "/api/v1/auth/setup",
        None,
        Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
    )
    .await;
    assert_eq!(r.status, 201, "{}", String::from_utf8_lossy(&r.body));
    let token = r.json()["tokens"]["access_token"]
        .as_str()
        .unwrap()
        .to_owned();
    (
        Running {
            addr,
            stop,
            task,
            server: parts,
        },
        token,
    )
}

impl Running {
    async fn stop(self) {
        self.stop.send(()).unwrap();
        self.task.await.unwrap().unwrap();
    }

    /// The id of the media file whose path ends with `name`, once scanned.
    async fn file_id(&self, token: &str, name: &str) -> i64 {
        let deadline = Instant::now() + Duration::from_secs(30);
        loop {
            let libs = http(self.addr, "GET", "/api/v1/libraries", Some(token), None).await;
            assert_eq!(libs.status, 200);
            for lib in libs.json()["libraries"].as_array().unwrap() {
                let id = lib["id"].as_i64().unwrap();
                let files = http(
                    self.addr,
                    "GET",
                    &format!("/api/v1/libraries/{id}/files"),
                    Some(token),
                    None,
                )
                .await;
                if files.status != 200 {
                    continue;
                }
                if let Some(f) = files.json()["files"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .find(|f| f["path"].as_str().is_some_and(|p| p.ends_with(name)))
                {
                    return f["id"].as_i64().unwrap();
                }
            }
            assert!(Instant::now() < deadline, "{name} was not scanned");
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }

    /// Frames at many positions: every one within the budget.
    async fn scrub(&self, token: &str, id: i64, duration_ms: u64) -> Vec<Duration> {
        let mut took = Vec::new();
        for i in 0..40u64 {
            let at = duration_ms * i / 40;
            let started = Instant::now();
            let r = http(
                self.addr,
                "GET",
                &format!("/api/v1/files/{id}/trickplay/{at}"),
                Some(token),
                None,
            )
            .await;
            took.push(started.elapsed());
            assert_eq!(
                r.status,
                200,
                "at {at}: {}",
                String::from_utf8_lossy(&r.body)
            );
            assert_eq!(r.header("content-type"), Some("image/jpeg"));
            assert_eq!(&r.body[..2], &[0xFF, 0xD8], "not a JPEG at {at}");
            let pos: u64 = r.header("x-trickplay-position").unwrap().parse().unwrap();
            assert!(pos <= duration_ms, "{pos} past the end");
        }
        took
    }
}

/// A tiny JPEG (SOI … EOI) unique to `n`.
fn jpeg(n: u8) -> Vec<u8> {
    vec![0xFF, 0xD8, 0xFF, 0xE0, n, n, 0xFF, 0xD9]
}

fn assert_fast(took: &[Duration]) {
    let mut sorted = took.to_vec();
    sorted.sort();
    let median = sorted[sorted.len() / 2];
    let worst = *sorted.last().unwrap();
    eprintln!("trickplay frames: median {median:?}, worst {worst:?}");
    assert!(worst < BUDGET, "a frame took {worst:?} (median {median:?})");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn previews_next_to_the_media_are_served_fast() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    std::fs::create_dir_all(root.join("Dune (2021)")).unwrap();
    std::fs::write(
        root.join("Dune (2021)/Dune (2021).mkv"),
        vec![7u8; 64 * 1024],
    )
    .unwrap();
    // A BIF of Plex/Emby next to it: 60 thumbnails every 10 s.
    let frames: Vec<Vec<u8>> = (0..60u8).map(jpeg).collect();
    let index: Vec<(u32, &[u8])> = frames
        .iter()
        .enumerate()
        .map(|(i, j)| (i as u32, j.as_slice()))
        .collect();
    std::fs::write(
        root.join("Dune (2021)/Dune (2021).bif"),
        pa_trickplay::bif::write(10_000, &index),
    )
    .unwrap();

    let (server, token) = start(
        &config(
            &root,
            TrickplayConfig {
                enabled: false,
                ..Default::default()
            },
        ),
        &dir.path().join("data"),
    )
    .await;
    let id = server.file_id(&token, "Dune (2021).mkv").await;
    let info = http(
        server.addr,
        "GET",
        &format!("/api/v1/files/{id}/trickplay"),
        Some(&token),
        None,
    )
    .await;
    assert_eq!(info.status, 200);
    let info = info.json();
    assert_eq!(
        (
            info["state"].clone(),
            info["origin"].clone(),
            info["interval_ms"].clone()
        ),
        (json!("ready"), json!("sidecar_bif"), json!(10_000)),
        "{info}"
    );
    // The frame at 125 s is the thumbnail of 120 s, byte for byte.
    let r = http(
        server.addr,
        "GET",
        &format!("/api/v1/files/{id}/trickplay/125000"),
        Some(&token),
        None,
    )
    .await;
    assert_eq!(r.status, 200);
    assert_eq!(r.body, jpeg(12));
    assert_eq!(r.header("x-trickplay-position"), Some("120000"));
    assert_fast(&server.scrub(&token, id, 600_000).await);

    // The app's client of the server (pa-remote) gets the same.
    let addr = server.addr;
    let took = tokio::task::spawn_blocking(move || {
        use pa_remote::{Client, Config as ClientConfig, Trust};
        let client =
            Client::new(&ClientConfig::new(&format!("http://{addr}"), Trust::System).unwrap())
                .unwrap();
        client.login("Admin", ADMIN_PASSWORD).unwrap();
        let info = client.trickplay(id).unwrap();
        assert_eq!(info.state, "ready");
        assert_eq!(info.interval_ms, Some(10_000));
        let mut took = Vec::new();
        for at in (0..600_000u64).step_by(15_000) {
            let started = Instant::now();
            let frame = client.trickplay_frame(id, at).unwrap().expect("a frame");
            took.push(started.elapsed());
            assert_eq!(frame.position_ms, at / 10_000 * 10_000);
            assert_eq!(frame.jpeg, jpeg((at / 10_000) as u8));
            assert_eq!(frame.crop, None);
        }
        assert!(client.trickplay_frame(999_999, 0).unwrap().is_none());
        took
    })
    .await
    .unwrap();
    assert_fast(&took);

    // Only a signed-in user; unknown files are 404.
    let r = http(
        server.addr,
        "GET",
        &format!("/api/v1/files/{id}/trickplay/0"),
        None,
        None,
    )
    .await;
    assert_eq!(r.status, 401);
    let r = http(
        server.addr,
        "GET",
        "/api/v1/files/999999/trickplay",
        Some(&token),
        None,
    )
    .await;
    assert_eq!(r.status, 404);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_server_makes_previews_after_a_scan() {
    let (Some(_), Some(clip)) = (
        std::env::var_os(pa_probe::LIB_DIR_ENV),
        std::env::var_os("KINOLUNE_TEST_TRICKPLAY_CLIP").map(PathBuf::from),
    ) else {
        assert!(
            std::env::var_os("PA_TEST_REQUIRE_LIBS").is_none(),
            "required, but PA_FFMPEG_LIB_DIR or KINOLUNE_TEST_TRICKPLAY_CLIP is not set"
        );
        eprintln!("skipped: needs PA_FFMPEG_LIB_DIR and KINOLUNE_TEST_TRICKPLAY_CLIP");
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    std::fs::create_dir_all(root.join("Big Movie (2020)")).unwrap();
    std::fs::copy(&clip, root.join("Big Movie (2020)/Big Movie (2020).mkv")).unwrap();

    let (server, token) = start(
        &config(&root, TrickplayConfig::default()),
        &dir.path().join("data"),
    )
    .await;
    assert!(server.server.1.generates(), "FFmpeg was not loaded");
    let id = server.file_id(&token, "Big Movie (2020).mkv").await;

    // The job queued after the scan makes them, without any client asking.
    let deadline = Instant::now() + Duration::from_secs(300);
    loop {
        let jobs = server
            .server
            .0
            .queue()
            .list(&[pa_jobs::JobState::Done])
            .unwrap();
        if jobs.iter().any(|j| j.kind == pa_server::trickplay::KIND) {
            break;
        }
        let failed = server
            .server
            .0
            .queue()
            .list(&[pa_jobs::JobState::Failed])
            .unwrap();
        assert!(failed.is_empty(), "{failed:?}");
        assert!(Instant::now() < deadline, "no trickplay job finished");
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
    let info = http(
        server.addr,
        "GET",
        &format!("/api/v1/files/{id}/trickplay"),
        Some(&token),
        None,
    )
    .await;
    assert_eq!(info.status, 200);
    let info = info.json();
    assert_eq!(
        (info["state"].clone(), info["origin"].clone()),
        (json!("ready"), json!("cache")),
        "made by the job, served from the cache: {info}"
    );
    let duration_ms = 110_000;
    let took = server.scrub(&token, id, duration_ms).await;
    assert_fast(&took);
    server.stop().await;
}
