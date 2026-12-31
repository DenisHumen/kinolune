// SPDX-License-Identifier: MPL-2.0
//! SRV-008: the transcode manager with a real FFmpeg.
//!
//! - a profile that fits gets direct play, one that does not gets an HLS
//!   transcode: playlist in advance, init segment, segments;
//! - a seek far ahead restarts FFmpeg there and the segment lands on the
//!   file's timeline (absolute `tfdt`), in under 3 s;
//! - idle FFmpeg stops; `DELETE` ends a session; the parallelism limit
//!   answers 503; the playback activity is held while a session is used;
//! - the app's client (`pa-remote`) asks for playback and falls back to a
//!   stream link;
//! - SRV-010: AVPlayer gets a remux — the file's own video and audio
//!   packets, segments on its keyframes, seek anywhere; a player without
//!   AC-3 gets the same video with only the audio re-encoded (E-AC-3).
//!
//! The FFmpeg tests need `ffmpeg` and `ffprobe` with an H.264 encoder:
//! `KINOLUNE_TEST_FFMPEG=/path/to/ffmpeg` (ffprobe next to it), or on
//! `PATH`. Without one they say so and pass; CI of the server image runs
//! them with our build (`tools/ffmpeg/server.sh`).

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use pa_scanner::CancelToken;
use pa_server::activity::{Activity, ActivityKind};
use pa_server::config::TranscodeConfig;
use pa_server::transcode::Transcoder;
use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

const ADMIN_PASSWORD: &str = "correct horse battery";
/// Length of the test film, seconds (6 segments).
const FILM_SECS: u32 = 22;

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

/// `ffmpeg` with an H.264 encoder, and its `lib/` (our build).
#[derive(Clone)]
struct Ffmpeg {
    ffmpeg: PathBuf,
    ffprobe: PathBuf,
    lib: Option<PathBuf>,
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
        let this = Self {
            ffmpeg,
            ffprobe,
            lib,
        };
        let out = this
            .cmd(&this.ffmpeg)
            .arg("-hide_banner")
            .arg("-encoders")
            .output()
            .ok()?;
        let list = String::from_utf8_lossy(&out.stdout);
        (list.contains("libopenh264") || list.contains("libx264")).then_some(this)
    }

    fn cmd(&self, program: &Path) -> std::process::Command {
        let mut c = std::process::Command::new(program);
        if let Some(lib) = &self.lib {
            c.env("LD_LIBRARY_PATH", lib);
        }
        c
    }

    fn encoder(&self) -> &'static str {
        let out = self
            .cmd(&self.ffmpeg)
            .args(["-hide_banner", "-encoders"])
            .output()
            .unwrap();
        if String::from_utf8_lossy(&out.stdout).contains("libopenh264") {
            "libopenh264"
        } else {
            "libx264"
        }
    }

    /// A 22-second MKV (H.264 + AC-3 5.1) made from raw frames, so any
    /// FFmpeg build can make it (ours has no `lavfi`).
    fn film(&self, path: &Path) {
        let tmp = path.with_extension("src");
        std::fs::create_dir_all(&tmp).unwrap();
        let (w, h, fps) = (160usize, 96usize, 24usize);
        let mut y4m = format!("YUV4MPEG2 W{w} H{h} F{fps}:1 Ip A1:1 C420jpeg\n").into_bytes();
        for f in 0..(FILM_SECS as usize * fps) {
            y4m.extend_from_slice(b"FRAME\n");
            for y in 0..h {
                for x in 0..w {
                    y4m.push(((x + y + f * 3) % 256) as u8);
                }
            }
            y4m.extend(std::iter::repeat_n(((f * 5) % 256) as u8, w * h / 2));
        }
        std::fs::write(tmp.join("v.y4m"), y4m).unwrap();
        let rate = 48_000usize;
        let samples = FILM_SECS as usize * rate;
        let mut wav = Vec::new();
        let data = (samples * 6 * 2) as u32;
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&(36 + data).to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&6u16.to_le_bytes());
        wav.extend_from_slice(&(rate as u32).to_le_bytes());
        wav.extend_from_slice(&(rate as u32 * 12).to_le_bytes());
        wav.extend_from_slice(&12u16.to_le_bytes());
        wav.extend_from_slice(&16u16.to_le_bytes());
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&data.to_le_bytes());
        for i in 0..samples {
            let v = (((i * 440 * 2 / rate) % 2) as i16 * 2 - 1) * 3000;
            for _ in 0..6 {
                wav.extend_from_slice(&v.to_le_bytes());
            }
        }
        std::fs::write(tmp.join("a.wav"), wav).unwrap();
        let out = self
            .cmd(&self.ffmpeg)
            .args(["-hide_banner", "-loglevel", "error", "-y", "-i"])
            .arg(tmp.join("v.y4m"))
            .arg("-i")
            .arg(tmp.join("a.wav"))
            .args([
                "-c:v",
                self.encoder(),
                "-b:v",
                "400k",
                "-g",
                "48",
                "-c:a",
                "ac3",
            ])
            // Keyframes only every 48 frames: libx264 (the encoder of FFmpeg
            // builds without OpenH264, Homebrew's) also puts them at scene
            // cuts, and the remux segments grew (BUG-089). OpenH264 knows no
            // such option.
            .args(if self.encoder() == "libx264" {
                &["-sc_threshold", "0"][..]
            } else {
                &[][..]
            })
            .arg(path)
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{}",
            String::from_utf8_lossy(&out.stderr)
        );
        std::fs::remove_dir_all(tmp).unwrap();
    }

    /// `(pts, size)` of the packets of `stream` (`v`, `a`) of `file`.
    fn packets(&self, file: &Path, stream: &str) -> Vec<(f64, u64)> {
        let out = self
            .cmd(&self.ffprobe)
            .args(["-v", "error", "-select_streams", stream])
            .args(["-show_entries", "packet=pts_time,size", "-of", "csv=p=0"])
            .arg(file)
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout)
            .lines()
            .filter_map(|l| {
                let mut f = l.trim().trim_end_matches(',').split(',');
                Some((f.next()?.parse().ok()?, f.next()?.parse().ok()?))
            })
            .collect()
    }

    /// `codec_name,channels` of the streams of `file`, one per line.
    fn codecs(&self, file: &Path) -> String {
        let out = self
            .cmd(&self.ffprobe)
            .args(["-v", "error", "-show_entries", "stream=codec_name,channels"])
            .args(["-of", "csv=p=0"])
            .arg(file)
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout)
            .lines()
            .map(|l| l.trim().trim_end_matches(','))
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// Timestamps of the first video and audio packets of init + segment.
    fn first_pts(&self, init: &[u8], segment: &[u8], dir: &Path) -> (f64, f64) {
        let file = dir.join("probe.mp4");
        std::fs::write(&file, [init, segment].concat()).unwrap();
        let first = |stream: &str| {
            let out = self
                .cmd(&self.ffprobe)
                .args(["-v", "error", "-select_streams", stream])
                .args(["-show_entries", "packet=pts_time", "-of", "csv=p=0"])
                .arg(&file)
                .output()
                .unwrap();
            let first = String::from_utf8_lossy(&out.stdout)
                .lines()
                .filter_map(|l| l.trim().trim_end_matches(',').parse::<f64>().ok())
                .fold(f64::INFINITY, f64::min);
            assert!(
                first.is_finite(),
                "ffprobe {stream}: {} {}",
                String::from_utf8_lossy(&out.stdout),
                String::from_utf8_lossy(&out.stderr)
            );
            first
        };
        (first("v"), first("a"))
    }
}

struct Running {
    addr: SocketAddr,
    activity: Activity,
    transcoder: Transcoder,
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
    let activity = server.activity().clone();
    let transcoder = server.transcoder().clone();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    Running {
        addr,
        activity,
        transcoder,
        stop,
        task,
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
    assert_eq!(r.status, 201);
    r.json()["tokens"]["access_token"]
        .as_str()
        .unwrap()
        .to_owned()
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

fn browser() -> Value {
    json!({"containers": ["mp4"], "video_codecs": ["h264"], "audio_codecs": ["aac"], "max_height": 1080})
}

/// A small screen: the video must be re-encoded (smaller than the film).
fn small_screen() -> Value {
    json!({"containers": ["mp4"], "video_codecs": ["h264"], "audio_codecs": ["aac"], "max_height": 72})
}

/// AVPlayer (`pa_remote::model::ClientProfile::avplayer`).
fn avplayer() -> Value {
    json!({
        "containers": ["mp4", "mov"],
        "video_codecs": ["h264", "hevc"],
        "audio_codecs": ["aac", "ac3", "eac3", "alac", "mp3"],
    })
}

fn everything() -> Value {
    json!({
        "containers": ["mkv", "mp4"],
        "video_codecs": ["h264", "hevc"],
        "audio_codecs": ["aac", "ac3", "eac3"],
    })
}

fn with_ffmpeg(ff: &Ffmpeg) -> TranscodeConfig {
    TranscodeConfig {
        ffmpeg: Some(ff.ffmpeg.clone()),
        ffprobe: Some(ff.ffprobe.clone()),
        ..TranscodeConfig::default()
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn without_ffmpeg_everyone_gets_direct_play() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    std::fs::write(root.join("Movies/Film (2020).mkv"), vec![7u8; 4096]).unwrap();
    let off = TranscodeConfig {
        enabled: false,
        ..TranscodeConfig::default()
    };
    let server = start(&tmp.path().join("data"), &root, off).await;
    let token = admin(&server).await;
    let id = file_id(&server, &token).await;
    let path = format!("/api/v1/files/{id}/playback");
    assert_eq!(
        server
            .call("POST", &path, None, Some(json!({})))
            .await
            .status,
        401
    );
    let r = server
        .call(
            "POST",
            "/api/v1/files/999999/playback",
            Some(&token),
            Some(json!({})),
        )
        .await;
    assert_eq!(r.status, 404);
    // An empty profile would need a transcode; without FFmpeg it is the file.
    let r = server
        .call("POST", &path, Some(&token), Some(json!({})))
        .await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    let p = r.json();
    assert_eq!(p["method"], "direct_play");
    let url = p["url"].as_str().unwrap();
    assert!(url.starts_with("/api/v1/stream/"), "{url}");
    assert_eq!(
        server.call("GET", url, None, None).await.body,
        vec![7u8; 4096]
    );
    // HLS links: garbage tokens and unknown parts.
    let r = server
        .call("GET", "/api/v1/hls/bm90LWEtdG9rZW4/index.m3u8", None, None)
        .await;
    assert_eq!(r.status, 401);
    let r = server
        .call("GET", "/api/v1/hls/x/../../etc/passwd", None, None)
        .await;
    assert!(matches!(r.status, 400 | 404), "{}", r.status);
    // A stream link is not a transcode link.
    let token_part = url
        .trim_start_matches("/api/v1/stream/")
        .split('/')
        .next()
        .unwrap();
    let r = server
        .call(
            "GET",
            &format!("/api/v1/hls/{token_part}/index.m3u8"),
            None,
            None,
        )
        .await;
    assert_eq!(r.status, 401);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn transcodes_seek_and_stop() {
    let Some(ff) = Ffmpeg::find() else {
        eprintln!("SKIPPED: no FFmpeg with an H.264 encoder (set KINOLUNE_TEST_FFMPEG)");
        return;
    };
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    ff.film(&root.join("Movies/Test Film (2020).mkv"));
    let server = start(&tmp.path().join("data"), &root, with_ffmpeg(&ff)).await;
    let token = admin(&server).await;
    let id = file_id(&server, &token).await;
    let path = format!("/api/v1/files/{id}/playback");

    // A player that opens MKV, H.264 and AC-3: the file itself.
    let r = server
        .call(
            "POST",
            &path,
            Some(&token),
            Some(json!({"profile": everything()})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    let p = r.json();
    assert_eq!(p["method"], "direct_play");
    assert!(p["url"].as_str().unwrap().starts_with("/api/v1/stream/"));
    let duration = p["duration_ms"].as_u64().unwrap();
    assert!(
        duration.abs_diff(u64::from(FILM_SECS) * 1000) < 200,
        "{duration}"
    );
    assert_eq!(server.transcoder.session_count(), 0);

    // A small screen: MP4 + AAC, 72 lines → transcode.
    let r = server
        .call(
            "POST",
            &path,
            Some(&token),
            Some(json!({"profile": small_screen()})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(r.headers["cache-control"], "private");
    let p = r.json();
    assert_eq!(p["method"], "transcode");
    assert_eq!(p["decided"], "transcode");
    assert_eq!(
        p["reasons"],
        json!(["container", "audio_codec", "resolution"])
    );
    assert_eq!(p["content_type"], "application/vnd.apple.mpegurl");
    assert_eq!(
        p["video"],
        // 144 lines at least: the film's 96.
        json!({"action": "h264", "height": 96, "bitrate_kbps": 1200})
    );
    assert_eq!(
        p["audio"],
        json!({"action": "aac", "stream": 0, "channels": 6, "bitrate_kbps": 384})
    );
    let url = p["url"].as_str().unwrap().to_owned();
    assert!(
        url.starts_with("/api/v1/hls/") && url.ends_with("/index.m3u8"),
        "{url}"
    );
    let base = url.trim_end_matches("index.m3u8").to_owned();

    // The playlist covers the whole film before any segment exists.
    let r = server.call("GET", &url, None, None).await;
    assert_eq!(r.status, 200);
    assert_eq!(r.headers["content-type"], "application/vnd.apple.mpegurl");
    let playlist = String::from_utf8(r.body).unwrap();
    assert!(playlist.contains("#EXT-X-PLAYLIST-TYPE:VOD"));
    assert!(playlist.contains("#EXT-X-MAP:URI=\"init.mp4\""));
    assert_eq!(playlist.matches("#EXTINF:").count(), 6);
    assert!(playlist.contains("\n5.m4s\n#EXT-X-ENDLIST"), "{playlist}");

    let r = server
        .call("GET", &format!("{base}init.mp4"), None, None)
        .await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(r.headers["content-type"], "video/mp4");
    let init = r.body;
    let r = server
        .call("GET", &format!("{base}0.m4s"), None, None)
        .await;
    assert_eq!(r.status, 200);
    let (v, a) = ff.first_pts(&init, &r.body, tmp.path());
    assert!(
        v.abs() < 0.05 && a.abs() < 0.1,
        "segment 0 starts at {v} / {a}"
    );
    assert!(server.activity.count(ActivityKind::Playback) >= 1);
    assert_eq!(server.transcoder.running(), 1);

    // Seek to the end: FFmpeg restarts there, the segment sits at 20 s.
    let started = Instant::now();
    let r = server
        .call("GET", &format!("{base}5.m4s"), None, None)
        .await;
    let seek = started.elapsed();
    assert_eq!(r.status, 200);
    let (v, a) = ff.first_pts(&init, &r.body, tmp.path());
    assert!((v - 20.0).abs() < 0.05, "segment 5 starts at {v}");
    assert!((a - 20.0).abs() < 0.1, "audio of segment 5 starts at {a}");
    assert!(seek < Duration::from_secs(3), "seek took {seek:?}");
    eprintln!("seek to segment 5: {seek:?}");
    // Back to the middle; the same session (asking again reuses it).
    let r = server
        .call("GET", &format!("{base}2.m4s"), None, None)
        .await;
    assert_eq!(r.status, 200);
    let (v, _) = ff.first_pts(&init, &r.body, tmp.path());
    assert!((v - 8.0).abs() < 0.05, "segment 2 starts at {v}");
    let again = server
        .call(
            "POST",
            &path,
            Some(&token),
            Some(json!({"profile": small_screen()})),
        )
        .await
        .json();
    assert_eq!(server.transcoder.session_count(), 1, "{again}");
    // Out of range and unknown parts.
    assert_eq!(
        server
            .call("GET", &format!("{base}6.m4s"), None, None)
            .await
            .status,
        404
    );
    assert_eq!(
        server
            .call("GET", &format!("{base}02.m4s"), None, None)
            .await
            .status,
        404
    );
    assert_eq!(
        server
            .call("GET", &format!("{base}init-1.mp4"), None, None)
            .await
            .status,
        404
    );

    // The player is done: FFmpeg stops, the files go, the guard drops.
    let r = server
        .call("DELETE", base.trim_end_matches('/'), None, None)
        .await;
    assert_eq!(r.status, 204);
    assert_eq!(server.call("GET", &url, None, None).await.status, 404);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn idle_transcodes_stop_and_resume() {
    let Some(ff) = Ffmpeg::find() else {
        eprintln!("SKIPPED: no FFmpeg with an H.264 encoder (set KINOLUNE_TEST_FFMPEG)");
        return;
    };
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    ff.film(&root.join("Movies/Idle (2020).mkv"));
    let config = TranscodeConfig {
        idle_secs: 1,
        ..with_ffmpeg(&ff)
    };
    let server = start(&tmp.path().join("data"), &root, config).await;
    let token = admin(&server).await;
    let id = file_id(&server, &token).await;
    let p = server
        .call(
            "POST",
            &format!("/api/v1/files/{id}/playback"),
            Some(&token),
            Some(json!({"profile": small_screen(), "start_ms": 8_000})),
        )
        .await
        .json();
    let base = p["url"]
        .as_str()
        .unwrap()
        .trim_end_matches("index.m3u8")
        .to_owned();
    // Started at the asked position at once.
    let r = server
        .call("GET", &format!("{base}2.m4s"), None, None)
        .await;
    assert_eq!(r.status, 200);
    assert_eq!(server.transcoder.running(), 1);
    assert!(server.activity.count(ActivityKind::Playback) >= 1);
    // Nobody asks: FFmpeg stops and the playback activity ends.
    let deadline = Instant::now() + Duration::from_secs(10);
    while server.transcoder.running() > 0 || server.activity.count(ActivityKind::Playback) > 0 {
        assert!(Instant::now() < deadline, "idle transcode still running");
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    assert_eq!(server.transcoder.session_count(), 1);
    // The player comes back: the next segment is made again.
    let r = server
        .call("GET", &format!("{base}4.m4s"), None, None)
        .await;
    assert_eq!(r.status, 200);
    let r = server
        .call("GET", &format!("{base}init.mp4"), None, None)
        .await;
    assert_eq!(r.status, 200);
    server.stop().await;
}

/// Stand-ins for `ffmpeg` and `ffprobe`: a 60-second MKV (H.264 + AC-3)
/// whose "transcode" runs until it is killed.
#[cfg(unix)]
fn stand_in(dir: &Path) -> TranscodeConfig {
    use std::os::unix::fs::PermissionsExt as _;
    std::fs::create_dir_all(dir).unwrap();
    let ffmpeg = dir.join("ffmpeg");
    std::fs::write(
        &ffmpeg,
        "#!/bin/sh\ncase \"$*\" in\n\
         *-version*) echo 'ffmpeg version stand-in'; exit 0 ;;\n\
         *-encoders*) echo ' V....D libopenh264  OpenH264'; exit 0 ;;\n\
         esac\nexec sleep 300\n",
    )
    .unwrap();
    let ffprobe = dir.join("ffprobe");
    std::fs::write(
        &ffprobe,
        "#!/bin/sh\ncat <<'EOF'\n{\"format\":{\"format_name\":\"matroska,webm\",\"duration\":\"60.0\",\
         \"bit_rate\":\"900000\"},\"streams\":[{\"codec_type\":\"video\",\"codec_name\":\"h264\",\
         \"width\":1920,\"height\":1080},{\"codec_type\":\"audio\",\"codec_name\":\"ac3\",\
         \"channels\":6,\"disposition\":{\"default\":1}}]}\nEOF\n",
    )
    .unwrap();
    for f in [&ffmpeg, &ffprobe] {
        std::fs::set_permissions(f, std::fs::Permissions::from_mode(0o755)).unwrap();
    }
    TranscodeConfig {
        ffmpeg: Some(ffmpeg),
        ffprobe: Some(ffprobe),
        max_transcodes: 1,
        idle_secs: 1,
        ..TranscodeConfig::default()
    }
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn one_slot_idle_stop_and_close() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    std::fs::write(root.join("Movies/Long (2020).mkv"), vec![3u8; 2048]).unwrap();
    let config = stand_in(&tmp.path().join("bin"));
    let server = start(&tmp.path().join("data"), &root, config).await;
    let token = admin(&server).await;
    let id = file_id(&server, &token).await;
    let path = format!("/api/v1/files/{id}/playback");
    let ask = |profile: Value| {
        let path = path.clone();
        let token = token.clone();
        let server = &server;
        async move {
            server
                .call(
                    "POST",
                    &path,
                    Some(&token),
                    Some(json!({"profile": profile})),
                )
                .await
        }
    };
    let r = ask(browser()).await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    let p = r.json();
    assert_eq!(p["method"], "transcode");
    assert_eq!(p["duration_ms"], 60_000);
    let playlist = server
        .call("GET", p["url"].as_str().unwrap(), None, None)
        .await;
    assert_eq!(
        String::from_utf8_lossy(&playlist.body)
            .matches("#EXTINF:4.000,")
            .count(),
        15
    );
    assert_eq!(server.transcoder.running(), 1);
    assert!(server.activity.count(ActivityKind::Playback) >= 1);
    // One slot, in use: another plan waits.
    let mut small = browser();
    small["max_height"] = json!(480);
    let r = ask(small.clone()).await;
    assert_eq!(r.status, 503, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(r.headers["retry-after"], "5");
    // Idle: FFmpeg stops, the activity ends, the session stays.
    let deadline = Instant::now() + Duration::from_secs(10);
    while server.transcoder.running() > 0 || server.activity.count(ActivityKind::Playback) > 0 {
        assert!(Instant::now() < deadline, "idle transcode still running");
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    assert_eq!(server.transcoder.session_count(), 1);
    // The slot is free again.
    let r = ask(small).await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(server.transcoder.running(), 1);
    assert_eq!(server.transcoder.session_count(), 2);
    // The player is done.
    let base = r.json()["url"]
        .as_str()
        .unwrap()
        .trim_end_matches("/index.m3u8")
        .to_owned();
    assert_eq!(server.call("DELETE", &base, None, None).await.status, 204);
    assert_eq!(server.transcoder.running(), 0);
    assert_eq!(server.transcoder.session_count(), 1);
    assert_eq!(server.call("DELETE", &base, None, None).await.status, 404);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_app_asks_for_playback() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    let ff = Ffmpeg::find();
    match &ff {
        Some(ff) => ff.film(&root.join("Movies/App (2020).mkv")),
        None => std::fs::write(root.join("Movies/App (2020).mkv"), vec![1u8; 1000]).unwrap(),
    }
    let config = ff.as_ref().map_or(
        TranscodeConfig {
            enabled: false,
            ..TranscodeConfig::default()
        },
        with_ffmpeg,
    );
    let server = start(&tmp.path().join("data"), &root, config).await;
    let token = admin(&server).await;
    let id = file_id(&server, &token).await;
    let address = format!("http://{}", server.addr);
    let result = tokio::task::spawn_blocking(move || {
        let config = pa_remote::Config::new(&address, pa_remote::Trust::System).unwrap();
        let client = pa_remote::Client::new(&config).unwrap();
        client.login("Admin", ADMIN_PASSWORD).unwrap();
        let mpv = client
            .playback(
                id,
                &pa_remote::model::ClientProfile::libmpv(),
                None,
                None,
                None,
            )
            .unwrap();
        let web = client
            .playback(
                id,
                &pa_remote::model::ClientProfile::browser(),
                None,
                None,
                Some(4_000),
            )
            .unwrap();
        let first = client.read_stream_url(&web.url, 0, 64).unwrap();
        client.close_playback(&web).unwrap();
        (mpv, web, first)
    })
    .await
    .unwrap();
    let (mpv, web, first) = result;
    assert_eq!(mpv.method, pa_remote::model::PlaybackMethod::DirectPlay);
    if ff.is_some() {
        assert_eq!(web.method, pa_remote::model::PlaybackMethod::Transcode);
        assert!(web.url.ends_with("/index.m3u8"));
        assert!(first.starts_with(b"#EXTM3U"));
        assert_eq!(server.transcoder.session_count(), 0);
    } else {
        assert_eq!(web.method, pa_remote::model::PlaybackMethod::DirectPlay);
    }
    server.stop().await;
}

/// SRV-031: away from home the app plays a film at a lower bit rate through
/// the same file tree; another bit rate takes the place of the first, and a
/// server that lost the film starts it again.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_app_plays_a_lower_quality_through_its_tree() {
    use pa_vfs::{ErrorKind, Vfs, VfsPath};
    let Some(ff) = Ffmpeg::find() else {
        eprintln!("SKIPPED: no FFmpeg with an H.264 encoder (set KINOLUNE_TEST_FFMPEG)");
        return;
    };
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    ff.film(&root.join("Movies/Test Film (2020).mkv"));
    let server = start(&tmp.path().join("data"), &root, with_ffmpeg(&ff)).await;
    let _ = admin(&server).await;
    let address = format!("http://{}", server.addr);
    let fs = tokio::task::spawn_blocking(move || {
        let config = pa_remote::Config::new(&address, pa_remote::Trust::System).unwrap();
        let client = pa_remote::Client::new(&config).unwrap();
        client.login("Admin", ADMIN_PASSWORD).unwrap();
        pa_remote::ServerFs::new(std::sync::Arc::new(client))
    })
    .await
    .unwrap();
    let fs = std::sync::Arc::new(fs);
    let film = VfsPath::parse("/Films/Movies/Test Film (2020).mkv").unwrap();
    let read = {
        let fs = std::sync::Arc::clone(&fs);
        move |path: VfsPath| {
            let fs = std::sync::Arc::clone(&fs);
            tokio::task::spawn_blocking(move || {
                let f = fs.open(&path)?;
                let mut bytes = vec![0; usize::try_from(f.size()).unwrap()];
                f.read_exact_at(0, &mut bytes)?;
                Ok::<_, pa_vfs::VfsError>(bytes)
            })
        }
    };
    let listed = {
        let (fs, film) = (std::sync::Arc::clone(&fs), film.clone());
        tokio::task::spawn_blocking(move || fs.stat(&film).is_ok())
    };
    assert!(listed.await.unwrap(), "the film is not at {film}");

    let playlist = |kbps| pa_remote::live::live_path(&film, kbps, None, None).unwrap();
    let piece = |kbps, name| playlist(kbps).parent().unwrap().join(name).unwrap();
    let text = read(playlist(60)).await.unwrap().unwrap();
    let text = String::from_utf8(text).unwrap();
    assert!(text.starts_with("#EXTM3U"), "{text}");
    assert!(
        text.contains("init.mp4") && text.contains("2.m4s"),
        "{text}"
    );
    let init = read(piece(60, "init.mp4")).await.unwrap().unwrap();
    assert_eq!(&init[4..8], b"ftyp");
    let third = read(piece(60, "2.m4s")).await.unwrap().unwrap();
    assert!(top_boxes(&third).contains(&"moof".to_owned()));
    assert_eq!(server.transcoder.session_count(), 1);

    // Another quality: the first one ends, the server makes one at a time.
    read(playlist(40)).await.unwrap().unwrap();
    assert_eq!(server.transcoder.session_count(), 1);
    read(piece(40, "1.m4s")).await.unwrap().unwrap();

    // PLAY-APL-002: the film as it is, for the system player of an Apple TV.
    let system = pa_remote::live::system_path(&film).unwrap();
    let text = String::from_utf8(read(system.clone()).await.unwrap().unwrap()).unwrap();
    assert!(text.contains("#EXT-X-MAP:URI=\"init.mp4\""), "{text}");
    let first = system.parent().unwrap().join("0.m4s").unwrap();
    let first = read(first).await.unwrap().unwrap();
    assert!(top_boxes(&first).contains(&"moof".to_owned()));
    assert_eq!(server.transcoder.session_count(), 1);

    // Enough for the file as it is: nothing is made.
    let e = read(playlist(900_000)).await.unwrap().unwrap_err();
    assert_eq!(e.kind(), ErrorKind::NotFound, "{e}");
    server.stop().await;
}

/// SRV-031: the subtitles inside the file that the person reads go along in
/// the segments, and FFmpeg, on which the players stand, reads them there.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_lower_quality_keeps_the_subtitles() {
    let Some(ff) = Ffmpeg::find() else {
        eprintln!("SKIPPED: no FFmpeg with an H.264 encoder (set KINOLUNE_TEST_FFMPEG)");
        return;
    };
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    let plain = tmp.path().join("plain.mkv");
    ff.film(&plain);
    let srt = |name: &str, word: &str| {
        let path = tmp.path().join(name);
        let text = format!(
            "1\n00:00:01,000 --> 00:00:03,000\n{word} one\n\n\
             2\n00:00:09,500 --> 00:00:14,000\n<i>{word}</i> two & more\n\n\
             3\n00:00:17,000 --> 00:00:18,000\n{word} three\n"
        );
        std::fs::write(&path, text).unwrap();
        path
    };
    let made = ff
        .cmd(&ff.ffmpeg)
        .args(["-hide_banner", "-loglevel", "error", "-y", "-i"])
        .arg(&plain)
        .arg("-i")
        .arg(srt("en.srt", "Line"))
        .arg("-i")
        .arg(srt("uk.srt", "Рядок"))
        .args(["-map", "0", "-map", "1", "-map", "2", "-c", "copy"])
        .args(["-metadata:s:s:0", "language=eng"])
        .args(["-metadata:s:s:1", "language=ukr"])
        .arg(root.join("Movies/Test Film (2020).mkv"))
        .output()
        .unwrap();
    assert!(
        made.status.success(),
        "{}",
        String::from_utf8_lossy(&made.stderr)
    );
    let server = start(&tmp.path().join("data"), &root, with_ffmpeg(&ff)).await;
    let token = admin(&server).await;
    let id = file_id(&server, &token).await;
    let ask = |subtitle: Value, start_ms: u64| {
        let mut profile = small_screen();
        profile["max_bitrate_kbps"] = 60.into();
        json!({
            "profile": profile, "subtitle_stream": subtitle, "start_ms": start_ms,
        })
    };
    let url = format!("/api/v1/files/{id}/playback");
    // From the middle, as when a film goes on in another quality.
    let r = server
        .call("POST", &url, Some(&token), Some(ask(1.into(), 12_000)))
        .await;
    assert_eq!(r.status, 200, "{}", r.json());
    let playback = r.json();
    assert_eq!(playback["subtitle_stream"], 1);
    // PLAY-APL-002: what a player without these tracks would lose.
    assert_eq!(playback["subtitle_streams"], 2);
    assert_eq!(playback["audio_streams"], 1);
    let base = playback["url"].as_str().unwrap();
    let base = base.strip_suffix("index.m3u8").unwrap();
    let dir = tmp.path().join("got");
    std::fs::create_dir_all(&dir).unwrap();
    // The segments as a player asks for them: from 12 s on, then the start.
    for name in [
        "index.m3u8",
        "init.mp4",
        "3.m4s",
        "4.m4s",
        "5.m4s",
        "0.m4s",
        "1.m4s",
        "2.m4s",
    ] {
        let r = server
            .call("GET", &format!("{base}{name}"), None, None)
            .await;
        assert_eq!(r.status, 200, "{name}");
        std::fs::write(dir.join(name), &r.body).unwrap();
    }
    let ffmpeg = |program: &Path, args: &[&str]| {
        let out = ff
            .cmd(program)
            .args(["-v", "error"])
            .args(args)
            .output()
            .unwrap();
        let err = String::from_utf8_lossy(&out.stderr).into_owned();
        assert!(out.status.success(), "{err}");
        String::from_utf8(out.stdout).unwrap().replace('\r', "")
    };
    let index = dir.join("index.m3u8");
    let index = index.to_str().unwrap();
    // When a line comes and when it goes: `(ms, is there a text)`. The one
    // from 9.5 to 14 s is whole though the first run began at 12.
    let packets = ffmpeg(
        &ff.ffprobe,
        &[
            "-select_streams",
            "s",
            "-show_entries",
            "packet=pts_time,size",
            "-of",
            "csv=p=0",
            index,
        ],
    );
    let mut shown: Vec<(u32, bool)> = Vec::new();
    for line in packets.lines().filter(|l| !l.trim().is_empty()) {
        let mut f = line.split(',');
        let at: f64 = f.next().unwrap().parse().unwrap();
        // An empty text is its length alone.
        let text = f.next().unwrap().trim() != "2";
        if shown.last().is_none_or(|(_, before)| *before != text) {
            shown.push(((at * 1000.0).round() as u32, text));
        }
    }
    assert_eq!(
        shown,
        [
            (0, false),
            (1_000, true),
            (3_000, false),
            (9_500, true),
            (14_000, false),
            (17_000, true),
            (18_000, false),
        ],
        "{packets}"
    );
    let all = ffmpeg(
        &ff.ffmpeg,
        &["-i", index, "-map", "0:s:0", "-f", "webvtt", "-"],
    );
    for line in ["Рядок one", "Рядок two & more", "Рядок three"] {
        assert!(all.contains(line), "{all}");
    }
    assert!(!all.contains("Line"), "only the chosen ones: {all}");
    // The picture and the sound are what they were.
    let codecs = ff.codecs(&dir.join("index.m3u8"));
    assert!(codecs.contains("h264"), "{codecs}");
    assert!(codecs.contains("mov_text"), "{codecs}");

    // Not there, or not asked for: the segments as FFmpeg made them.
    for (subtitle, kbps) in [(Value::from(7), 50), (Value::Null, 40)] {
        let mut body = ask(subtitle, 0);
        body["profile"]["max_bitrate_kbps"] = kbps.into();
        let r = server.call("POST", &url, Some(&token), Some(body)).await;
        let playback = r.json();
        assert!(playback["subtitle_stream"].is_null(), "{playback}");
        let init = playback["url"].as_str().unwrap();
        let init = init.replace("index.m3u8", "init.mp4");
        let r = server.call("GET", &init, None, None).await;
        assert!(!r.body.windows(4).any(|w| w == b"tx3g"));
    }
    server.stop().await;
}

/// Blu-ray subtitles (PGS): `lines` are `(from, to)` in ms, each a white bar
/// at the bottom of a 160×120 picture, taller than the film.
fn pgs(lines: &[(u32, u32)]) -> Vec<u8> {
    let (w, h, y) = (160u16, 20u16, 100u16);
    let mut out = Vec::new();
    let mut segment = |kind: u8, ms: u32, body: &[u8]| {
        out.extend_from_slice(b"PG");
        out.extend_from_slice(&(ms * 90).to_be_bytes());
        out.extend_from_slice(&[0; 4]);
        out.push(kind);
        out.extend_from_slice(&(body.len() as u16).to_be_bytes());
        out.extend_from_slice(body);
    };
    let screen = |number: u16, state: u8, objects: u8| {
        let mut b = [160u16.to_be_bytes(), 120u16.to_be_bytes()].concat();
        b.push(0x10);
        b.extend_from_slice(&number.to_be_bytes());
        b.extend_from_slice(&[state, 0, 0, objects]);
        b
    };
    segment(0x16, 0, &screen(0, 0x80, 0));
    segment(0x17, 0, &[0]);
    segment(0x80, 0, &[]);
    let mut window = vec![1, 0, 0, 0];
    for v in [y, w, h] {
        window.extend_from_slice(&v.to_be_bytes());
    }
    // Rows of one colour: 160 pixels of palette entry 1.
    let row = [0u8, 0xC0, 160, 1, 0, 0];
    let pixels = row.repeat(usize::from(h));
    for (k, (from, to)) in lines.iter().enumerate() {
        let number = k as u16 * 2 + 1;
        let mut b = screen(number, 0x80, 1);
        b.extend_from_slice(&[0, 0, 0, 0, 0, 0]);
        b.extend_from_slice(&y.to_be_bytes());
        segment(0x16, *from, &b);
        segment(0x17, *from, &window);
        segment(0x14, *from, &[0, 0, 1, 235, 128, 128, 255]);
        let mut object = vec![0, 0, 0, 0xC0];
        object.extend_from_slice(&(pixels.len() as u32 + 4).to_be_bytes()[1..]);
        object.extend_from_slice(&w.to_be_bytes());
        object.extend_from_slice(&h.to_be_bytes());
        object.extend_from_slice(&pixels);
        segment(0x15, *from, &object);
        segment(0x80, *from, &[]);
        segment(0x16, *to, &screen(number + 1, 0, 0));
        segment(0x17, *to, &window);
        segment(0x80, *to, &[]);
    }
    out
}

/// SRV-031: subtitles that are pictures are a part of the video, also the
/// line that was on the screen where the lower quality began.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_lower_quality_draws_subtitles_that_are_pictures() {
    let Some(ff) = Ffmpeg::find() else {
        eprintln!("SKIPPED: no FFmpeg with an H.264 encoder (set KINOLUNE_TEST_FFMPEG)");
        return;
    };
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    let (plain, sup) = (tmp.path().join("plain.mkv"), tmp.path().join("s.sup"));
    ff.film(&plain);
    std::fs::write(
        &sup,
        pgs(&[(1_000, 3_000), (9_500, 14_000), (17_000, 18_000)]),
    )
    .unwrap();
    let made = ff
        .cmd(&ff.ffmpeg)
        .args(["-hide_banner", "-loglevel", "error", "-y", "-i"])
        .arg(&plain)
        .arg("-i")
        .arg(&sup)
        .args(["-map", "0", "-map", "1", "-c", "copy"])
        .arg(root.join("Movies/Test Film (2020).mkv"))
        .output()
        .unwrap();
    let err = String::from_utf8_lossy(&made.stderr);
    assert!(made.status.success(), "{err}");
    let server = start(&tmp.path().join("data"), &root, with_ffmpeg(&ff)).await;
    let token = admin(&server).await;
    let id = file_id(&server, &token).await;
    let url = format!("/api/v1/files/{id}/playback");
    let ask = |draw: bool| {
        json!({
            "profile": small_screen(), "subtitle_stream": 0, "start_ms": 12_000,
            "draw_subtitles": draw,
        })
    };
    // Not allowed (an app that knows nothing of it): not promised.
    let r = server
        .call("POST", &url, Some(&token), Some(ask(false)))
        .await;
    assert!(r.json()["drawn_subtitle_stream"].is_null(), "{}", r.json());
    assert!(r.json()["subtitle_stream"].is_null(), "{}", r.json());

    let r = server
        .call("POST", &url, Some(&token), Some(ask(true)))
        .await;
    assert_eq!(r.status, 200, "{}", r.json());
    let playback = r.json();
    assert_eq!(playback["drawn_subtitle_stream"], 0);
    assert!(playback["subtitle_stream"].is_null(), "{playback}");
    let base = playback["url"].as_str().unwrap();
    let base = base.strip_suffix("index.m3u8").unwrap();
    let dir = tmp.path().join("got");
    std::fs::create_dir_all(&dir).unwrap();
    // From 12 s on, then the start: two runs of FFmpeg.
    for name in [
        "index.m3u8",
        "init.mp4",
        "3.m4s",
        "4.m4s",
        "5.m4s",
        "0.m4s",
        "1.m4s",
        "2.m4s",
    ] {
        let r = server
            .call("GET", &format!("{base}{name}"), None, None)
            .await;
        assert_eq!(r.status, 200, "{name}");
        std::fs::write(dir.join(name), &r.body).unwrap();
    }
    // The darkest point where the bar is: the film has dark ones there.
    let seen = dir.join("seen.txt");
    let out = ff
        .cmd(&ff.ffmpeg)
        .current_dir(&dir)
        .args(["-v", "error", "-i", "index.m3u8", "-an", "-vf"])
        .arg(
            "crop=iw*0.7:ih*0.08:iw*0.15:ih*0.86,signalstats,\
             metadata=print:key=lavfi.signalstats.YMIN:file=seen.txt",
        )
        .args(["-c:v", "mjpeg", "-pix_fmt", "yuvj420p", "-f", "null", "-"])
        .output()
        .unwrap();
    let err = String::from_utf8_lossy(&out.stderr);
    assert!(out.status.success(), "{err}");
    let mut changes: Vec<(f64, bool)> = Vec::new();
    let mut at = 0.0;
    let mut frames = 0;
    for line in std::fs::read_to_string(&seen).unwrap().lines() {
        if let Some((_, t)) = line.split_once("pts_time:") {
            at = t.trim().parse().unwrap();
        } else if let Some((_, v)) = line.split_once("YMIN=") {
            frames += 1;
            let bar = v.trim().parse::<f64>().unwrap() > 150.0;
            if changes.last().is_none_or(|(_, before)| *before != bar) {
                changes.push((at, bar));
            }
        }
    }
    assert_eq!(frames, FILM_SECS as usize * 24, "every frame, once");
    let expected = [
        (0.0, false),
        (1.0, true),
        (3.0, false),
        (9.5, true),
        (14.0, false),
        (17.0, true),
        (18.0, false),
    ];
    assert_eq!(changes.len(), expected.len(), "{changes:?}");
    for ((at, bar), (wanted, is)) in changes.iter().zip(expected) {
        assert_eq!(*bar, is, "{changes:?}");
        assert!((0.0..0.2).contains(&(at - wanted)), "{changes:?}");
    }

    // The app asks for them the same way.
    let address = format!("http://{}", server.addr);
    let drawn = tokio::task::spawn_blocking(move || {
        let config = pa_remote::Config::new(&address, pa_remote::Trust::System).unwrap();
        let client = pa_remote::Client::new(&config).unwrap();
        client.login("Admin", ADMIN_PASSWORD).unwrap();
        let mut profile = pa_remote::model::ClientProfile::libmpv();
        profile.max_bitrate_kbps = Some(60);
        client.playback(id, &profile, None, Some(0), None).unwrap()
    })
    .await
    .unwrap();
    assert_eq!(drawn.drawn_subtitle_stream, Some(0));
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn remuxes_for_avplayer_and_transcodes_only_the_audio() {
    let Some(ff) = Ffmpeg::find() else {
        eprintln!("SKIPPED: no FFmpeg with an H.264 encoder (set KINOLUNE_TEST_FFMPEG)");
        return;
    };
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(root.join("Movies")).unwrap();
    let film = root.join("Movies/Remux (2020).mkv");
    ff.film(&film);
    let server = start(&tmp.path().join("data"), &root, with_ffmpeg(&ff)).await;
    let token = admin(&server).await;
    let id = file_id(&server, &token).await;
    let path = format!("/api/v1/files/{id}/playback");

    // AVPlayer opens H.264 and AC-3, not MKV: the same packets in fMP4.
    let r = server
        .call(
            "POST",
            &path,
            Some(&token),
            Some(json!({"profile": avplayer()})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    let p = r.json();
    assert_eq!(p["method"], "remux");
    assert_eq!(p["decided"], "remux");
    assert_eq!(p["reasons"], json!(["container"]));
    assert_eq!(p["video"], json!({"action": "copy"}));
    assert_eq!(p["audio"], json!({"action": "copy", "stream": 0}));
    let url = p["url"].as_str().unwrap().to_owned();
    let base = url.trim_end_matches("index.m3u8").to_owned();
    // Segments on the film's keyframes (every 2 s): 4 s each, the last 2 s.
    let playlist = String::from_utf8(server.call("GET", &url, None, None).await.body).unwrap();
    assert!(playlist.contains("#EXT-X-TARGETDURATION:4\n"), "{playlist}");
    assert_eq!(playlist.matches("#EXTINF:4.000,").count(), 5, "{playlist}");
    // The audio runs a few ms longer than the video.
    assert!(playlist.contains("#EXTINF:2.0"), "{playlist}");
    assert!(
        playlist.ends_with("\n5.m4s\n#EXT-X-ENDLIST\n"),
        "{playlist}"
    );
    let init = server
        .call("GET", &format!("{base}init.mp4"), None, None)
        .await;
    assert_eq!(init.status, 200, "{}", String::from_utf8_lossy(&init.body));
    let init = init.body;
    let source = ff.packets(&film, "v");
    let check = |n: u32, body: &[u8]| {
        let file = tmp.path().join(format!("seg-{n}.mp4"));
        std::fs::write(&file, [init.as_slice(), body].concat()).unwrap();
        assert_eq!(ff.codecs(&file), "h264\nac3,6");
        // Exactly the film's video packets of [4n, 4n + 4) s: copied.
        let from = f64::from(n) * 4.0;
        let want: Vec<(f64, u64)> = source
            .iter()
            .copied()
            .filter(|(t, _)| *t >= from - 0.001 && *t < from + 3.999)
            .collect();
        let got = ff.packets(&file, "v");
        assert!(!got.is_empty());
        assert_eq!(got.len(), want.len(), "segment {n}");
        for ((t, size), (wt, wsize)) in got.iter().zip(&want) {
            assert!(
                (t - wt).abs() < 0.002 && size == wsize,
                "segment {n}: {t}/{size} vs {wt}/{wsize}"
            );
        }
        // Two fragments (keyframes every 2 s) joined: one `styp`, no
        // `sidx`, then `moof` + `mdat` pairs. The last segment is one
        // fragment, served as FFmpeg wrote it (its `sidx` are right).
        if n == 5 {
            assert_eq!(top_boxes(body), ["styp", "sidx", "sidx", "moof", "mdat"]);
        } else {
            assert_eq!(top_boxes(body), ["styp", "moof", "mdat", "moof", "mdat"]);
        }
        let (v, a) = ff.first_pts(&init, body, tmp.path());
        assert!((v - from).abs() < 0.01, "segment {n} starts at {v}");
        assert!((a - from).abs() < 0.1, "audio of segment {n} starts at {a}");
    };
    let r = server
        .call("GET", &format!("{base}0.m4s"), None, None)
        .await;
    assert_eq!(r.status, 200);
    check(0, &r.body);
    // Seek to the end and back: FFmpeg restarts on an earlier keyframe,
    // the segments still hold exactly their packets.
    let started = Instant::now();
    let r = server
        .call("GET", &format!("{base}5.m4s"), None, None)
        .await;
    let seek = started.elapsed();
    assert_eq!(r.status, 200);
    check(5, &r.body);
    assert!(seek < Duration::from_secs(1), "remux seek took {seek:?}");
    eprintln!("remux seek to segment 5: {seek:?}");
    for n in [2, 3] {
        let r = server
            .call("GET", &format!("{base}{n}.m4s"), None, None)
            .await;
        assert_eq!(r.status, 200);
        check(n, &r.body);
    }
    let r = server
        .call("DELETE", base.trim_end_matches('/'), None, None)
        .await;
    assert_eq!(r.status, 204);

    // A player with E-AC-3 but not AC-3: video copied, audio re-encoded.
    let mut profile = avplayer();
    profile["audio_codecs"] = json!(["aac", "eac3"]);
    let p = server
        .call(
            "POST",
            &path,
            Some(&token),
            Some(json!({"profile": profile, "start_ms": 9_000})),
        )
        .await
        .json();
    assert_eq!(p["method"], "transcode");
    assert_eq!(p["reasons"], json!(["container", "audio_codec"]));
    assert_eq!(p["video"], json!({"action": "copy"}));
    assert_eq!(
        p["audio"],
        json!({"action": "eac3", "stream": 0, "channels": 6, "bitrate_kbps": 640})
    );
    let base = p["url"]
        .as_str()
        .unwrap()
        .trim_end_matches("index.m3u8")
        .to_owned();
    // Started at the segment of 9 s (from 8 s).
    let r = server
        .call("GET", &format!("{base}2.m4s"), None, None)
        .await;
    assert_eq!(r.status, 200);
    let body = r.body;
    let init = server
        .call("GET", &format!("{base}init.mp4"), None, None)
        .await
        .body;
    let file = tmp.path().join("eac3.mp4");
    std::fs::write(&file, [init.as_slice(), body.as_slice()].concat()).unwrap();
    assert_eq!(ff.codecs(&file), "h264\neac3,6");
    let (v, a) = ff.first_pts(&init, &body, tmp.path());
    assert!((v - 8.0).abs() < 0.01, "segment 2 starts at {v}");
    assert!((a - 8.0).abs() < 0.1, "audio of segment 2 starts at {a}");
    server.stop().await;
}

/// Types of the top-level boxes of an MP4 segment.
fn top_boxes(mut data: &[u8]) -> Vec<String> {
    let mut out = Vec::new();
    while data.len() >= 8 {
        let size = u32::from_be_bytes(data[..4].try_into().unwrap()) as usize;
        out.push(String::from_utf8_lossy(&data[4..8]).into_owned());
        assert!(size >= 8 && size <= data.len(), "bad box size");
        data = &data[size..];
    }
    out
}

/// CPU time of this process and of its reaped children (FFmpeg), seconds.
#[cfg(unix)]
fn cpu_seconds() -> (f64, f64) {
    let usage = |who| {
        // SAFETY: `getrusage` fills the struct it is given.
        let mut u: libc::rusage = unsafe { std::mem::zeroed() };
        unsafe { libc::getrusage(who, &raw mut u) };
        let t = |v: libc::timeval| v.tv_sec as f64 + v.tv_usec as f64 / 1e6;
        t(u.ru_utime) + t(u.ru_stime)
    };
    (usage(libc::RUSAGE_SELF), usage(libc::RUSAGE_CHILDREN))
}

/// Measures a remux of a real file (SRV-010 report): plays it through like
/// a player, seeks, and saves the init and some segments for `ffprobe`.
///
/// `KINOLUNE_TEST_FFMPEG=… KINOLUNE_TEST_REMUX=/media/film.mkv
/// KINOLUNE_TEST_REMUX_OUT=/out cargo test --release -p pa-server --test
/// transcode measure_remux -- --ignored --nocapture`; the film's folder is
/// the library root. `KINOLUNE_TEST_REMUX_AUDIO=<n>` picks the audio
/// stream (a TrueHD or DTS one gets the audio-only transcode).
#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "needs a real film: KINOLUNE_TEST_REMUX"]
async fn measure_remux() {
    let ff = Ffmpeg::find().expect("KINOLUNE_TEST_FFMPEG");
    let film = PathBuf::from(std::env::var_os("KINOLUNE_TEST_REMUX").expect("KINOLUNE_TEST_REMUX"));
    let out = PathBuf::from(
        std::env::var_os("KINOLUNE_TEST_REMUX_OUT").expect("KINOLUNE_TEST_REMUX_OUT"),
    );
    let audio: Option<u32> = std::env::var("KINOLUNE_TEST_REMUX_AUDIO")
        .ok()
        .and_then(|a| a.parse().ok());
    std::fs::create_dir_all(&out).unwrap();
    let tmp = tempfile::tempdir().unwrap();
    let root = film.parent().unwrap();
    let server = start(&tmp.path().join("data"), root, with_ffmpeg(&ff)).await;
    let token = admin(&server).await;
    let r = server
        .call("GET", "/api/v1/libraries", Some(&token), None)
        .await;
    let library = r.json()["libraries"][0]["id"].as_i64().unwrap();
    let files = server
        .call(
            "GET",
            &format!("/api/v1/libraries/{library}/files"),
            Some(&token),
            None,
        )
        .await
        .json();
    let name = film.file_name().unwrap().to_str().unwrap();
    let id = files["files"]
        .as_array()
        .unwrap()
        .iter()
        .find(|f| f["path"].as_str().is_some_and(|p| p.ends_with(name)))
        .unwrap_or_else(|| panic!("{name} not in {files}"))["id"]
        .as_i64()
        .unwrap();
    let (self0, children0) = cpu_seconds();
    let asked = Instant::now();
    let r = server
        .call(
            "POST",
            &format!("/api/v1/files/{id}/playback"),
            Some(&token),
            Some(json!({"profile": avplayer(), "audio_stream": audio})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    let p = r.json();
    eprintln!("playback answered in {:?}: {p}", asked.elapsed());
    let url = p["url"].as_str().unwrap().to_owned();
    let base = url.trim_end_matches("index.m3u8").to_owned();
    let playlist = String::from_utf8(server.call("GET", &url, None, None).await.body).unwrap();
    std::fs::write(out.join("index.m3u8"), &playlist).unwrap();
    let count = playlist.matches("#EXTINF:").count() as u32;
    let lengths: Vec<f64> = playlist
        .lines()
        .filter_map(|l| l.strip_prefix("#EXTINF:"))
        .map(|l| l.trim_end_matches(',').parse().unwrap())
        .collect();
    let init = server
        .call("GET", &format!("{base}init.mp4"), None, None)
        .await;
    assert_eq!(init.status, 200);
    std::fs::write(out.join("init.mp4"), &init.body).unwrap();
    eprintln!(
        "{count} segments, {:.1}–{:.1} s; first segment after {:?}",
        lengths.iter().copied().fold(f64::INFINITY, f64::min),
        lengths.iter().copied().fold(0.0, f64::max),
        asked.elapsed()
    );
    // Seeks: cold segments far apart.
    let mut seeks = Vec::new();
    for k in [
        count / 2,
        count - 2,
        count / 5,
        (count * 4) / 5,
        3,
        count / 3,
        count - 1,
        count / 7,
    ] {
        let started = Instant::now();
        let r = server
            .call("GET", &format!("{base}{k}.m4s"), None, None)
            .await;
        let took = started.elapsed();
        assert_eq!(r.status, 200, "segment {k}");
        std::fs::write(out.join(format!("{k}.m4s")), &r.body).unwrap();
        seeks.push(took);
        eprintln!("seek to segment {k}: {took:?}, {} bytes", r.body.len());
    }
    seeks.sort();
    eprintln!(
        "seek median {:?}, max {:?}",
        seeks[seeks.len() / 2],
        seeks[seeks.len() - 1]
    );
    // Played through from the start, as fast as the server gives it.
    let started = Instant::now();
    let mut bytes = 0usize;
    for k in 0..count {
        let r = server
            .call("GET", &format!("{base}{k}.m4s"), None, None)
            .await;
        assert_eq!(r.status, 200, "segment {k}");
        bytes += r.body.len();
        if k < 3 {
            std::fs::write(out.join(format!("{k}.m4s")), &r.body).unwrap();
        }
    }
    let through = started.elapsed();
    let media: f64 = lengths.iter().sum();
    let r = server
        .call("DELETE", base.trim_end_matches('/'), None, None)
        .await;
    assert_eq!(r.status, 204);
    server.stop().await;
    let (self1, children1) = cpu_seconds();
    eprintln!(
        "played {media:.0} s of media ({:.1} GB) in {through:?}: {:.0}× real time",
        bytes as f64 / 1e9,
        media / through.as_secs_f64()
    );
    eprintln!(
        "CPU: FFmpeg {:.1} s, server {:.1} s → {:.2} % of one core per stream in real time",
        children1 - children0,
        self1 - self0,
        (children1 - children0 + self1 - self0) / media * 100.0
    );
}
