// SPDX-License-Identifier: MPL-2.0
//! Load test of a running server (SRV-017): the Media API, direct play
//! streams, the event socket and HLS transcodes at once, through the app's
//! own client (`pa-remote`, pinned TLS). The report (`docs/dev/server-load.md`)
//! is made with it; how to run it there.
//!
//! ```text
//! cargo run --release -p pa-server --example load -- \
//!   --server https://127.0.0.1:8487 --fp sha256:… --user admin \
//!   --duration 60 --api 8 --direct 5 --bitrate-mbps 80 \
//!   --transcode 2 --events 20 --rss-pid 12345 --json load.json
//! ```
//!
//! The password comes from `LOAD_PASSWORD` (never from the command line).
//! Direct play streams read the largest file like a player: paced at
//! `--bitrate-mbps` with a 10 s buffer; an underrun is a moment the buffer
//! ran dry. Transcodes play the file given by `--transcode-file` (a part of
//! its path) with the browser profile (H.264 + AAC in MP4 only, at most
//! `--max-height`, 1080 by default), so a 4K HEVC Matroska file is
//! transcoded to 1080p H.264; the speed is media seconds made per
//! wall-clock second (1.0 = real time).

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use pa_remote::model::{ClientProfile, ItemQuery, PlaybackMethod};
use pa_remote::{Client, Config, Fingerprint, Trust};

struct Args {
    server: String,
    fp: Option<Fingerprint>,
    user: String,
    duration: Duration,
    api: usize,
    direct: usize,
    bitrate_mbps: f64,
    transcode: usize,
    transcode_file: Option<String>,
    max_height: u32,
    events: usize,
    rss_pid: Option<u32>,
    json: Option<String>,
}

fn usage() -> ! {
    eprintln!(
        "usage: load --server URL [--fp sha256:HEX] [--user NAME] [--duration S] [--api N] \
         [--direct N] [--bitrate-mbps F] [--transcode N] [--transcode-file PART] [--max-height PX] [--events N] \
         [--rss-pid PID] [--json FILE]   (password in LOAD_PASSWORD)"
    );
    std::process::exit(2)
}

fn args() -> Args {
    let mut a = Args {
        server: String::new(),
        fp: None,
        user: "admin".into(),
        duration: Duration::from_secs(60),
        api: 8,
        direct: 5,
        bitrate_mbps: 80.0,
        transcode: 0,
        transcode_file: None,
        max_height: 1080,
        events: 10,
        rss_pid: None,
        json: None,
    };
    let mut it = std::env::args().skip(1);
    while let Some(flag) = it.next() {
        let mut value = || it.next().unwrap_or_else(|| usage());
        match flag.as_str() {
            "--server" => a.server = value(),
            "--fp" => a.fp = Some(value().parse().unwrap_or_else(|_| usage())),
            "--user" => a.user = value(),
            "--duration" => {
                a.duration = Duration::from_secs(value().parse().unwrap_or_else(|_| usage()));
            }
            "--api" => a.api = value().parse().unwrap_or_else(|_| usage()),
            "--direct" => a.direct = value().parse().unwrap_or_else(|_| usage()),
            "--bitrate-mbps" => a.bitrate_mbps = value().parse().unwrap_or_else(|_| usage()),
            "--transcode" => a.transcode = value().parse().unwrap_or_else(|_| usage()),
            "--transcode-file" => a.transcode_file = Some(value()),
            "--max-height" => a.max_height = value().parse().unwrap_or_else(|_| usage()),
            "--events" => a.events = value().parse().unwrap_or_else(|_| usage()),
            "--rss-pid" => a.rss_pid = Some(value().parse().unwrap_or_else(|_| usage())),
            "--json" => a.json = Some(value()),
            _ => usage(),
        }
    }
    if a.server.is_empty() {
        usage();
    }
    a
}

/// Latencies of one kind of request, in ms.
#[derive(Default)]
struct Latencies {
    ms: Vec<f64>,
    errors: u64,
    first_error: Option<String>,
}

impl Latencies {
    fn record<T, E: std::fmt::Display>(&mut self, started: Instant, result: &Result<T, E>) {
        match result {
            Ok(_) => self.ms.push(started.elapsed().as_secs_f64() * 1000.0),
            Err(e) => {
                self.errors += 1;
                self.first_error.get_or_insert_with(|| e.to_string());
            }
        }
    }

    fn summary(&mut self, seconds: f64) -> serde_json::Value {
        self.ms.sort_by(f64::total_cmp);
        let pct = |p: f64| {
            if self.ms.is_empty() {
                return 0.0;
            }
            let i = ((self.ms.len() as f64 - 1.0) * p).round() as usize;
            (self.ms[i] * 10.0).round() / 10.0
        };
        serde_json::json!({
            "requests": self.ms.len(),
            "per_second": (self.ms.len() as f64 / seconds * 10.0).round() / 10.0,
            "p50_ms": pct(0.5),
            "p95_ms": pct(0.95),
            "p99_ms": pct(0.99),
            "max_ms": pct(1.0),
            "errors": self.errors,
            "first_error": self.first_error,
        })
    }
}

/// RSS (kB) and CPU ticks of a process, from `/proc`.
fn proc_sample(pid: u32) -> Option<(u64, u64)> {
    let status = std::fs::read_to_string(format!("/proc/{pid}/status")).ok()?;
    let rss = status
        .lines()
        .find_map(|l| l.strip_prefix("VmRSS:"))?
        .split_whitespace()
        .next()?
        .parse()
        .ok()?;
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    // Fields after the command name `(…)`: utime and stime are 14 and 15.
    let rest = stat.rsplit_once(')')?.1;
    let f: Vec<&str> = rest.split_whitespace().collect();
    let ticks = f.get(11)?.parse::<u64>().ok()? + f.get(12)?.parse::<u64>().ok()?;
    Some((rss, ticks))
}

/// FFmpeg children of the server (their CPU is the transcode).
fn children_ticks(pid: u32) -> u64 {
    let Ok(dir) = std::fs::read_dir("/proc") else {
        return 0;
    };
    dir.flatten()
        .filter_map(|e| e.file_name().to_str()?.parse::<u32>().ok())
        .filter(|p| {
            std::fs::read_to_string(format!("/proc/{p}/stat"))
                .ok()
                .and_then(|s| {
                    let rest = s.rsplit_once(')')?.1.to_owned();
                    rest.split_whitespace().nth(1)?.parse::<u32>().ok()
                })
                == Some(pid)
        })
        .filter_map(|p| proc_sample(p).map(|(_, t)| t))
        .sum()
}

fn main() {
    let args = args();
    let password = std::env::var("LOAD_PASSWORD").unwrap_or_else(|_| {
        eprintln!("set LOAD_PASSWORD");
        std::process::exit(2)
    });
    let trust = args.fp.map_or(Trust::System, Trust::Pinned);
    let mut config = Config::new(&args.server, trust).expect("server address");
    config.timeout = Duration::from_secs(120);
    let client = Arc::new(Client::new(&config).expect("client"));
    client.login(&args.user, &password).expect("sign in");

    let libraries = client.libraries().expect("libraries");
    let mut files = Vec::new();
    for l in &libraries {
        files.extend(client.all_files(l.id).expect("files"));
    }
    files.sort_by_key(|f| std::cmp::Reverse(f.size));
    let biggest = files.first().expect("a library with files").clone();
    let items = client
        .items(ItemQuery::default())
        .map(|p| p.items)
        .unwrap_or_default();
    eprintln!(
        "server {}: {} libraries, {} files, {} items; direct play file {} ({} MB)",
        client.address(),
        libraries.len(),
        files.len(),
        items.len(),
        biggest.path,
        biggest.size >> 20
    );

    let idle = args.rss_pid.and_then(proc_sample);
    let stop = Arc::new(AtomicBool::new(false));
    let started = Instant::now();
    let mut threads = Vec::new();

    // --- Media API ----------------------------------------------------------
    let api: Arc<Mutex<BTreeMap<&'static str, Latencies>>> = Arc::default();
    for worker in 0..args.api {
        let (client, stop, api, items) = (
            Arc::clone(&client),
            Arc::clone(&stop),
            Arc::clone(&api),
            items.clone(),
        );
        let library = libraries.first().map(|l| l.id);
        threads.push(std::thread::spawn(move || {
            let mut n = worker;
            while !stop.load(Ordering::Relaxed) {
                n += 1;
                let t = Instant::now();
                let (kind, ok): (&'static str, Result<(), String>) = match n % 5 {
                    0 => (
                        "health",
                        client.health().map(drop).map_err(|e| e.to_string()),
                    ),
                    1 => (
                        "libraries",
                        client.libraries().map(drop).map_err(|e| e.to_string()),
                    ),
                    2 => (
                        "items",
                        client
                            .items(ItemQuery {
                                library,
                                ..ItemQuery::default()
                            })
                            .map(drop)
                            .map_err(|e| e.to_string()),
                    ),
                    3 => (
                        "search",
                        client.search("a", 20).map(drop).map_err(|e| e.to_string()),
                    ),
                    _ => match items.get(n % items.len().max(1)) {
                        Some(item) => (
                            "item",
                            client.item(&item.id).map(drop).map_err(|e| e.to_string()),
                        ),
                        None => continue,
                    },
                };
                let mut api = api.lock().unwrap();
                api.entry(kind).or_default().record(t, &ok);
            }
        }));
    }

    // --- Direct play ----------------------------------------------------------
    let direct: Arc<Mutex<Vec<serde_json::Value>>> = Arc::default();
    let bytes_per_s = args.bitrate_mbps * 1e6 / 8.0;
    for stream in 0..args.direct {
        let (client, stop, direct, file) = (
            Arc::clone(&client),
            Arc::clone(&stop),
            Arc::clone(&direct),
            biggest.clone(),
        );
        threads.push(std::thread::spawn(move || {
            const CHUNK: u64 = 4 << 20;
            const BUFFER_S: f64 = 10.0;
            let link = match client.stream_link(file.id) {
                Ok(l) => l,
                Err(e) => {
                    direct
                        .lock()
                        .unwrap()
                        .push(serde_json::json!({"stream": stream, "error": e.to_string()}));
                    return;
                }
            };
            // Streams start at different places of the file, like viewers.
            let mut offset = (file.size / (stream as u64 + 2)) & !(CHUNK - 1);
            let begun = Instant::now();
            let (mut got, mut underruns, mut errors, mut first) = (0u64, 0u64, 0u64, None);
            let mut playing = false;
            let mut play_started = begun;
            let mut fastest = f64::MAX;
            let mut slowest: f64 = 0.0;
            while !stop.load(Ordering::Relaxed) {
                let t = Instant::now();
                match client.read_stream(&link, offset, CHUNK) {
                    Ok(chunk) if chunk.is_empty() => offset = 0,
                    Ok(chunk) => {
                        let ms = t.elapsed().as_secs_f64() * 1000.0;
                        first.get_or_insert(ms);
                        fastest = fastest.min(ms);
                        slowest = slowest.max(ms);
                        got += chunk.len() as u64;
                        offset += chunk.len() as u64;
                    }
                    Err(_) => errors += 1,
                }
                // The player starts after 2 s of media and drains the buffer
                // at the bit rate; it stalls when the downloaded media runs out.
                let media_s = got as f64 / bytes_per_s;
                if !playing && media_s >= 2.0 {
                    playing = true;
                    play_started = Instant::now();
                }
                if playing {
                    let played = play_started.elapsed().as_secs_f64();
                    if media_s < played {
                        underruns += 1;
                        // Rebuffer: playback resumes from what is there.
                        play_started = Instant::now() - Duration::from_secs_f64(media_s - 2.0);
                    }
                    let ahead = media_s - play_started.elapsed().as_secs_f64();
                    if ahead > BUFFER_S {
                        std::thread::sleep(Duration::from_secs_f64(ahead - BUFFER_S));
                    }
                }
            }
            let secs = begun.elapsed().as_secs_f64();
            direct.lock().unwrap().push(serde_json::json!({
                "stream": stream,
                "mbit_s": (got as f64 * 8.0 / secs / 1e6 * 10.0).round() / 10.0,
                "first_chunk_ms": first.map(|m: f64| m.round()),
                "chunk_ms_min": fastest.round(),
                "chunk_ms_max": slowest.round(),
                "underruns": underruns,
                "errors": errors,
            }));
        }));
    }

    // --- Transcodes ------------------------------------------------------------
    let transcodes: Arc<Mutex<Vec<serde_json::Value>>> = Arc::default();
    let transcode_file = match &args.transcode_file {
        Some(part) => files
            .iter()
            .find(|f| f.path.contains(part.as_str()))
            .cloned(),
        None => Some(biggest.clone()),
    };
    if args.transcode > 0 && transcode_file.is_none() {
        eprintln!("no file matches --transcode-file");
    }
    for session in 0..args.transcode {
        let Some(file) = transcode_file.clone() else {
            break;
        };
        let (client, stop, transcodes) = (
            Arc::clone(&client),
            Arc::clone(&stop),
            Arc::clone(&transcodes),
        );
        let max_height = args.max_height;
        threads.push(std::thread::spawn(move || {
            let report = transcode(&client, &stop, file.id, session, max_height);
            transcodes.lock().unwrap().push(report);
        }));
    }

    // --- Events ----------------------------------------------------------------
    let events_open = Arc::new(AtomicU64::new(0));
    let events_got = Arc::new(AtomicU64::new(0));
    let events_err: Arc<Mutex<Latencies>> = Arc::default();
    for _ in 0..args.events {
        let (client, stop, open, got, err) = (
            Arc::clone(&client),
            Arc::clone(&stop),
            Arc::clone(&events_open),
            Arc::clone(&events_got),
            Arc::clone(&events_err),
        );
        threads.push(std::thread::spawn(move || {
            let t = Instant::now();
            let stream = client.events();
            err.lock().unwrap().record(t, &stream);
            let Ok(mut stream) = stream else {
                return;
            };
            open.fetch_add(1, Ordering::Relaxed);
            let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));
            while !stop.load(Ordering::Relaxed) {
                match stream.next_event() {
                    Ok(Some(_)) => {
                        got.fetch_add(1, Ordering::Relaxed);
                    }
                    Ok(None) => break,
                    Err(_) => {}
                }
            }
        }));
    }
    // Something for the event sockets to carry: a scan of every library.
    if args.events > 0 {
        std::thread::sleep(Duration::from_secs(2));
        if let Err(e) = client.scan_library(None) {
            eprintln!("scan job: {e}");
        }
    }

    // --- Server process ---------------------------------------------------------
    let mut peak_rss = idle.map_or(0, |(rss, _)| rss);
    let ticks_before = args
        .rss_pid
        .map(|p| proc_sample(p).map_or(0, |(_, t)| t) + children_ticks(p));
    let mut peak_children_cpu: f64 = 0.0;
    let hz = 100.0; // USER_HZ on Linux
    let mut last = (Instant::now(), args.rss_pid.map_or(0, children_ticks));
    while started.elapsed() < args.duration {
        std::thread::sleep(Duration::from_secs(1));
        if let Some(pid) = args.rss_pid {
            if let Some((rss, _)) = proc_sample(pid) {
                peak_rss = peak_rss.max(rss);
            }
            let now = (Instant::now(), children_ticks(pid));
            let cpu = now.1.saturating_sub(last.1) as f64
                / hz
                / now.0.duration_since(last.0).as_secs_f64();
            peak_children_cpu = peak_children_cpu.max(cpu);
            last = now;
        }
    }
    let seconds = started.elapsed().as_secs_f64();
    let ticks_after = args
        .rss_pid
        .map(|p| proc_sample(p).map_or(0, |(_, t)| t) + children_ticks(p));
    stop.store(true, Ordering::Relaxed);
    for t in threads {
        let _ = t.join();
    }

    let mut api = api.lock().unwrap();
    let api: serde_json::Map<String, serde_json::Value> = api
        .iter_mut()
        .map(|(k, v)| ((*k).to_owned(), v.summary(seconds)))
        .collect();
    let report = serde_json::json!({
        "duration_s": seconds.round(),
        "workers": {"api": args.api, "direct": args.direct, "transcode": args.transcode, "events": args.events},
        "bitrate_mbps": args.bitrate_mbps,
        "api": api,
        "direct_play": *direct.lock().unwrap(),
        "transcode": *transcodes.lock().unwrap(),
        "events": {
            "open": events_open.load(Ordering::Relaxed),
            "received": events_got.load(Ordering::Relaxed),
            "connect": events_err.lock().unwrap().summary(seconds),
        },
        "server": args.rss_pid.map(|_| serde_json::json!({
            "rss_idle_mb": idle.map(|(r, _)| r / 1024),
            "rss_peak_mb": peak_rss / 1024,
            "cpu_cores_avg": ticks_before.zip(ticks_after)
                .map(|(b, a)| ((a.saturating_sub(b)) as f64 / hz / seconds * 100.0).round() / 100.0),
            "ffmpeg_cpu_cores_peak": (peak_children_cpu * 100.0).round() / 100.0,
        })),
    });
    let text = serde_json::to_string_pretty(&report).unwrap();
    println!("{text}");
    if let Some(path) = args.json {
        std::fs::write(path, text).expect("write the report");
    }
}

/// One HLS transcode played from the start for the test's duration.
fn transcode(
    client: &Client,
    stop: &AtomicBool,
    file: i64,
    session: usize,
    max_height: u32,
) -> serde_json::Value {
    let t = Instant::now();
    let profile = ClientProfile {
        max_height: Some(max_height),
        ..ClientProfile::browser()
    };
    let playback = match client.playback(file, &profile, None, None, None) {
        Ok(p) => p,
        Err(e) => return serde_json::json!({"session": session, "error": e.to_string()}),
    };
    if playback.method != PlaybackMethod::Transcode && playback.method != PlaybackMethod::Remux {
        return serde_json::json!({"session": session, "error": "not transcoded", "method": format!("{:?}", playback.method)});
    }
    let base = playback
        .url
        .strip_suffix("index.m3u8")
        .unwrap_or(&playback.url)
        .to_owned();
    let playlist = client
        .read_stream_url(&playback.url, 0, 1 << 30)
        .map(|b| String::from_utf8_lossy(&b).into_owned())
        .unwrap_or_default();
    // `#EXTINF:<seconds>,` then the part name.
    let mut parts = Vec::new();
    let mut lines = playlist.lines();
    while let Some(line) = lines.next() {
        if let Some(d) = line.strip_prefix("#EXTINF:") {
            let secs: f64 = d.trim_end_matches(',').parse().unwrap_or(0.0);
            if let Some(name) = lines.next() {
                parts.push((secs, name.to_owned()));
            }
        }
    }
    let _ = client.read_stream_url(&format!("{base}init.mp4"), 0, 1 << 30);
    let begun = Instant::now();
    let (mut media_s, mut first_ms, mut errors, mut bytes) = (0.0, None, 0u64, 0u64);
    for (secs, name) in &parts {
        if stop.load(Ordering::Relaxed) {
            break;
        }
        match client.read_stream_url(&format!("{base}{name}"), 0, 1 << 30) {
            Ok(b) => {
                first_ms.get_or_insert_with(|| t.elapsed().as_millis());
                media_s += secs;
                bytes += b.len() as u64;
            }
            Err(_) => errors += 1,
        }
    }
    let wall = begun.elapsed().as_secs_f64();
    let _ = client.close_playback(&playback);
    serde_json::json!({
        "session": session,
        "method": format!("{:?}", playback.method),
        "reasons": playback.reasons,
        "first_segment_ms": first_ms,
        "media_s": (media_s * 10.0_f64).round() / 10.0,
        "speed": ((media_s / wall.max(0.001)) * 100.0).round() / 100.0,
        "mbit_s": ((bytes as f64) * 8.0 / wall.max(0.001) / 1e6 * 10.0).round() / 10.0,
        "errors": errors,
    })
}
