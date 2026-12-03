// SPDX-License-Identifier: MPL-2.0
//! SRV-009: hardware transcoding and HDR → SDR tone mapping with a real
//! FFmpeg.
//!
//! - a method whose test run fails (here VA-API on a render node that does
//!   not exist) leaves the server on the software encoder: the
//!   administrator sees the failed run, playback still transcodes;
//! - `KINOLUNE_TEST_HWACCEL=1` with an FFmpeg that has a hardware HEVC
//!   encoder (NVENC or VA-API) and a GPU: a 4K HDR10 HEVC film becomes
//!   1080p SDR H.264 on the GPU, tone-mapped (BT.709 in the output), two
//!   viewers at once, each faster than real time.
//!
//! FFmpeg: `KINOLUNE_TEST_FFMPEG=/path/to/ffmpeg` (ffprobe next to it), or
//! on `PATH`; without one with an H.264 encoder the tests say so and pass.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use pa_scanner::CancelToken;
use pa_server::config::TranscodeConfig;
use pa_server::transcode::hwaccel::{HwKind, HwMode};
use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

const ADMIN_PASSWORD: &str = "correct horse battery";

struct Reply {
    status: u16,
    body: Vec<u8>,
}

impl Reply {
    fn json(&self) -> Value {
        serde_json::from_slice(&self.body)
            .unwrap_or_else(|e| panic!("{e}: {}", String::from_utf8_lossy(&self.body)))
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
    let mut r = format!(
        "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\
         Content-Type: application/json\r\nContent-Length: {}\r\n",
        body.len()
    );
    if let Some(token) = token {
        r.push_str(&format!("Authorization: Bearer {token}\r\n"));
    }
    r.push_str("\r\n");
    r.push_str(&body);
    let mut stream = TcpStream::connect(addr).await.unwrap();
    stream.write_all(r.as_bytes()).await.unwrap();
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
    Reply { status, body }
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

/// `ffmpeg` with an H.264 encoder, and its `lib/` (our build).
struct Ffmpeg {
    ffmpeg: PathBuf,
    ffprobe: PathBuf,
    lib: Option<PathBuf>,
    encoders: String,
}

impl Ffmpeg {
    fn find() -> Option<Self> {
        let ffmpeg = std::env::var_os("KINOLUNE_TEST_FFMPEG")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("ffmpeg"));
        let ffprobe = if ffmpeg.components().count() > 1 {
            ffmpeg.with_file_name("ffprobe")
        } else {
            PathBuf::from("ffprobe")
        };
        let lib = ffmpeg
            .parent()
            .map(|p| p.join("lib"))
            .filter(|p| p.is_dir());
        let mut this = Self {
            ffmpeg,
            ffprobe,
            lib,
            encoders: String::new(),
        };
        let out = this
            .cmd(true)
            .args(["-hide_banner", "-encoders"])
            .output()
            .ok()?;
        this.encoders = String::from_utf8_lossy(&out.stdout).into_owned();
        (this.has("libopenh264") || this.has("libx264")).then_some(this)
    }

    fn has(&self, encoder: &str) -> bool {
        self.encoders
            .lines()
            .any(|l| l.split_whitespace().nth(1) == Some(encoder))
    }

    fn cmd(&self, ffmpeg: bool) -> std::process::Command {
        let mut c = std::process::Command::new(if ffmpeg { &self.ffmpeg } else { &self.ffprobe });
        if let Some(lib) = &self.lib {
            c.env("LD_LIBRARY_PATH", lib);
        }
        c
    }

    fn make(&self, args: &[&str], out: &Path) {
        let r = self
            .cmd(true)
            .args(["-hide_banner", "-loglevel", "error", "-nostdin", "-y"])
            .args(args)
            .arg(out)
            .output()
            .unwrap();
        assert!(r.status.success(), "{}", String::from_utf8_lossy(&r.stderr));
    }

    /// `key=value` lines of the first video stream of `file`.
    fn video(&self, file: &Path) -> HashMap<String, String> {
        let out = self
            .cmd(false)
            .args(["-v", "error", "-select_streams", "v:0", "-show_entries"])
            .args(["stream=codec_name,width,height,color_transfer,color_primaries,pix_fmt"])
            .args(["-of", "default=nw=1"])
            .arg(file)
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout)
            .lines()
            .filter_map(|l| l.split_once('='))
            .map(|(k, v)| (k.to_owned(), v.to_owned()))
            .collect()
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
        http(self.addr, method, path, token, body).await
    }

    async fn stop(self) {
        self.stop.send(()).unwrap();
        self.task.await.unwrap().unwrap();
    }
}

async fn start(data: &Path, media_root: &Path, transcode: TranscodeConfig) -> Running {
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: pa_server::config::TlsConfig {
            enabled: false,
            ..Default::default()
        },
        transcode,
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
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    Running { addr, stop, task }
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
    assert_eq!(r.status, 201);
    r.json()["tokens"]["access_token"]
        .as_str()
        .unwrap()
        .to_owned()
}

async fn login(server: &Running) -> String {
    let r = server
        .call(
            "POST",
            "/api/v1/auth/login",
            None,
            Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
        )
        .await;
    assert_eq!(r.status, 200);
    r.json()["access_token"].as_str().unwrap().to_owned()
}

async fn file_id(server: &Running, token: &str) -> i64 {
    let r = server
        .call("GET", "/api/v1/libraries", Some(token), None)
        .await;
    let library = r.json()["libraries"][0]["id"].as_i64().unwrap();
    let r = server
        .call(
            "GET",
            &format!("/api/v1/libraries/{library}/files"),
            Some(token),
            None,
        )
        .await;
    r.json()["files"][0]["id"].as_i64().unwrap()
}

/// A browser: MP4, H.264, at most `max_height` lines.
fn browser(max_height: u32) -> Value {
    json!({"containers": ["mp4"], "video_codecs": ["h264"], "audio_codecs": ["aac"], "max_height": max_height})
}

/// Asks for playback and returns the HLS base URL.
async fn playback(server: &Running, token: &str, id: i64, max_height: u32) -> (String, Value) {
    let r = server
        .call(
            "POST",
            &format!("/api/v1/files/{id}/playback"),
            Some(token),
            Some(json!({"profile": browser(max_height)})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    let p = r.json();
    assert_eq!(p["method"], "transcode", "{p}");
    let url = p["url"].as_str().unwrap();
    (url.trim_end_matches("index.m3u8").to_owned(), p)
}

async fn part(server: &Running, base: &str, name: &str) -> Vec<u8> {
    let r = server
        .call("GET", &format!("{base}{name}"), None, None)
        .await;
    assert_eq!(
        r.status,
        200,
        "{name}: {}",
        String::from_utf8_lossy(&r.body)
    );
    r.body
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_method_that_fails_its_test_leaves_software() {
    let Some(ff) = Ffmpeg::find() else {
        eprintln!("SKIPPED: no FFmpeg with an H.264 encoder (set KINOLUNE_TEST_FFMPEG)");
        return;
    };
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    let software = if ff.has("libopenh264") {
        "libopenh264"
    } else {
        "libx264"
    };
    ff.make(
        &[
            "-filter_complex",
            "testsrc2=s=320x180:r=24:d=9,format=yuv420p",
            "-c:v",
            software,
            "-b:v",
            "500k",
            "-g",
            "48",
        ],
        &root.join("Clip (2020).mkv"),
    );
    let config = TranscodeConfig {
        ffmpeg: Some(ff.ffmpeg.clone()),
        ffprobe: Some(ff.ffprobe.clone()),
        hwaccel: HwMode::Only(HwKind::Vaapi),
        hwaccel_device: Some(tmp.path().join("no-such-renderD128")),
        ..TranscodeConfig::default()
    };
    let server = start(&tmp.path().join("data"), &root, config).await;
    let token = admin(&server).await;

    let r = server
        .call("GET", "/api/v1/transcode/hwaccel", Some(&token), None)
        .await;
    assert_eq!(r.status, 200);
    let s = r.json();
    assert_eq!(s["mode"], "vaapi");
    assert_eq!(s["available"], true);
    assert_eq!(s["active"], Value::Null, "{s}");
    assert_eq!(s["encoder"], software);
    let first = &s["tests"][0];
    assert_eq!(first["method"], "vaapi", "{s}");
    assert_eq!(first["ok"], false);
    assert!(
        first["error"].as_str().is_some_and(|e| !e.is_empty()),
        "{s}"
    );
    assert!(s["ffmpeg"].as_str().unwrap().starts_with("ffmpeg version"));

    // Only administrators.
    let r = server
        .call("POST", "/api/v1/transcode/hwaccel/test", None, None)
        .await;
    assert_eq!(r.status, 401);
    let r = server
        .call("POST", "/api/v1/transcode/hwaccel/test", Some(&token), None)
        .await;
    assert_eq!(r.status, 200);
    let again = r.json();
    assert_eq!(again["active"], Value::Null);
    assert!(again["tested_ms"].as_i64() >= s["tested_ms"].as_i64());

    // Playback still transcodes, in software.
    let id = file_id(&server, &token).await;
    let (base, p) = playback(&server, &token, id, 144).await;
    assert_eq!(p["video"]["height"], 144, "{p}");
    let init = part(&server, &base, "init.mp4").await;
    let seg = part(&server, &base, "1.m4s").await;
    let probe = tmp.path().join("out.mp4");
    std::fs::write(&probe, [init, seg].concat()).unwrap();
    let v = ff.video(&probe);
    assert_eq!(v["codec_name"], "h264");
    assert_eq!(v["height"], "144");
    assert_eq!(v["width"], "256");
    server.stop().await;
}

/// The done-when of SRV-009 on whatever GPU the machine has: 4K HDR10
/// HEVC → 1080p SDR H.264, two viewers at once.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn hdr_4k_to_sdr_1080p_on_the_gpu() {
    if std::env::var_os("KINOLUNE_TEST_HWACCEL").is_none() {
        eprintln!("SKIPPED: set KINOLUNE_TEST_HWACCEL=1 on a machine with a GPU");
        return;
    }
    let ff = Ffmpeg::find().expect("KINOLUNE_TEST_FFMPEG with an H.264 encoder");
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    // The film: 4K HEVC Main 10, PQ / BT.2020 — made on the GPU.
    let secs: u32 = 24;
    let source = format!(
        "testsrc2=s=3840x2160:r=24:d={secs},format=p010le,\
         setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc"
    );
    let tags = [
        "-color_primaries",
        "bt2020",
        "-color_trc",
        "smpte2084",
        "-colorspace",
        "bt2020nc",
        "-b:v",
        "20M",
        "-g",
        "48",
    ];
    let film = root.join("HDR Film (2024).mkv");
    if ff.has("hevc_nvenc") {
        let mut args = vec!["-filter_complex", source.as_str()];
        args.extend(["-c:v", "hevc_nvenc", "-profile:v", "main10"]);
        args.extend(tags);
        ff.make(&args, &film);
    } else if ff.has("hevc_vaapi") {
        let device = std::env::var("KINOLUNE_TEST_HWACCEL_DEVICE")
            .unwrap_or_else(|_| "/dev/dri/renderD128".into());
        let init = format!("vaapi=hw:{device}");
        let chain = format!("{source},hwupload");
        let mut args = vec![
            "-init_hw_device",
            init.as_str(),
            "-filter_hw_device",
            "hw",
            "-filter_complex",
            chain.as_str(),
        ];
        args.extend(["-c:v", "hevc_vaapi", "-profile:v", "main10"]);
        args.extend(tags);
        ff.make(&args, &film);
    } else {
        panic!("the test FFmpeg has no hardware HEVC encoder");
    }
    let src = ff.video(&film);
    assert_eq!(src["codec_name"], "hevc");
    assert_eq!(src["color_transfer"], "smpte2084", "{src:?}");

    let config = TranscodeConfig {
        ffmpeg: Some(ff.ffmpeg.clone()),
        ffprobe: Some(ff.ffprobe.clone()),
        max_transcodes: 4,
        hwaccel_device: std::env::var_os("KINOLUNE_TEST_HWACCEL_DEVICE").map(PathBuf::from),
        ..TranscodeConfig::default()
    };
    let server = start(&tmp.path().join("data"), &root, config).await;
    let token = admin(&server).await;
    let status = server
        .call("GET", "/api/v1/transcode/hwaccel", Some(&token), None)
        .await
        .json();
    eprintln!("hwaccel: {status:#}");
    assert!(status["active"].is_string(), "no hardware: {status}");
    assert!(status["tonemap"].is_string(), "no tone mapping: {status}");

    // Two viewers (two sign-ins: two sessions) at once.
    let id = file_id(&server, &token).await;
    let second = login(&server).await;
    let (a, pa) = playback(&server, &token, id, 1080).await;
    let (b, _) = playback(&server, &second, id, 1080).await;
    assert_ne!(a, b);
    assert_eq!(pa["video"]["height"], 1080, "{pa}");
    let segments = secs / 4;
    let started = Instant::now();
    let fetch = |base: String| {
        let addr = server.addr;
        tokio::spawn(async move {
            let get = async |name: String| {
                let r = http(addr, "GET", &format!("{base}{name}"), None, None).await;
                assert_eq!(
                    r.status,
                    200,
                    "{name}: {}",
                    String::from_utf8_lossy(&r.body)
                );
                r.body
            };
            let init = get("init.mp4".into()).await;
            let mut last = Vec::new();
            for n in 0..segments {
                last = get(format!("{n}.m4s")).await;
            }
            (init, last, Instant::now())
        })
    };
    let (ja, jb) = (fetch(a), fetch(b));
    let (init, last, done_a) = ja.await.unwrap();
    let (_, _, done_b) = jb.await.unwrap();
    let took = done_a.max(done_b) - started;
    let speed = f64::from(secs) / took.as_secs_f64();
    eprintln!(
        "two viewers, 4K HDR HEVC → 1080p SDR H.264 with {}: {secs} s of film in {took:?} ({speed:.1}× real time each)",
        status["encoder"]
    );
    assert!(
        took < Duration::from_secs(u64::from(secs)),
        "slower than real time: {took:?}"
    );

    let probe = tmp.path().join("out.mp4");
    std::fs::write(&probe, [init, last].concat()).unwrap();
    let v = ff.video(&probe);
    assert_eq!(v["codec_name"], "h264", "{v:?}");
    assert_eq!(v["height"], "1080");
    assert_eq!(v["width"], "1920");
    assert_eq!(v["color_transfer"], "bt709", "not tone-mapped: {v:?}");
    assert_eq!(v["color_primaries"], "bt709", "{v:?}");
    server.stop().await;
}
