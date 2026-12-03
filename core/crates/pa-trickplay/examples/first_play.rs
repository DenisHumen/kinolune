// SPDX-License-Identifier: MPL-2.0
//! BUG-002 bench: the first view of a film while its previews are made.
//!
//! A player model opens the film on its own handle (with the backend's
//! read-ahead, as the stream proxy does), reads the first seconds (time
//! to the first frame), then plays in real time and keeps up to
//! `PA_AHEAD_S` seconds buffered; it counts stalls (buffer empty until a
//! second is buffered again). At the same moment the previews of the
//! same file are prepared with the chosen options:
//!
//! ```text
//! PA_FFMPEG_LIB_DIR=… PA_SMB2_LIB=… PA_SMB_USER=… PA_SMB_PASS=… \
//!   cargo run --release -p pa-trickplay --example first_play -- \
//!   <none|before|client> smb 127.0.0.1:4450 media "/Movies/Film.mkv"
//! ```
//!
//! `before`: generation at once and unpaced (as before BUG-002);
//! `client`: [`TrickplayOptions::client`]; `none`: no previews.
//! `PA_BITRATE` (bytes per second of the film, default size / 600 s),
//! `PA_FIRST_S` (content read before the first frame, default 1),
//! `PA_PLAY_S` (default 30) and `PA_AHEAD_S` (default 10) tune the model.

use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_trickplay::{Media, Trickplay, TrickplayOptions};
use pa_vfs::{ByteSource, Vfs, VfsPath};

fn env_f64(name: &str) -> Option<f64> {
    std::env::var(name).ok().and_then(|v| v.parse().ok())
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let usage = "usage: first_play <none|before|client> local <root> <path> | \
                 <none|before|client> smb <host[:port]> <share> <path>";
    let Some(mode) = args.first().cloned() else {
        eprintln!("{usage}");
        std::process::exit(2);
    };
    let (vfs, path): (Arc<dyn Vfs>, VfsPath) = match args.get(1).map(String::as_str) {
        Some("local") if args.len() == 4 => (
            Arc::new(pa_vfs::LocalFs::new(&args[2])?),
            VfsPath::parse(&args[3])?,
        ),
        Some("smb") if args.len() == 5 => {
            let mut config = pa_vfs_smb::SmbConfig::new(args[2].clone(), args[3].clone());
            if let (Ok(user), Ok(pass)) =
                (std::env::var("PA_SMB_USER"), std::env::var("PA_SMB_PASS"))
            {
                config = config.with_credentials(pa_vfs_smb::Credentials::new(user, pass));
            }
            (
                Arc::new(pa_vfs_smb::SmbFs::new(config)?),
                VfsPath::parse(&args[4])?,
            )
        }
        _ => {
            eprintln!("{usage}");
            std::process::exit(2);
        }
    };
    let options = match mode.as_str() {
        "none" => None,
        "before" => Some(TrickplayOptions::default()),
        "client" => Some(TrickplayOptions::client()),
        _ => {
            eprintln!("{usage}");
            std::process::exit(2);
        }
    };

    let cache = std::env::temp_dir().join(format!("pa-first-play-{}", std::process::id()));
    let began = Instant::now();
    // The player's handle first, as the app opens it.
    let player: Arc<dyn ByteSource> = Arc::from(vfs.open(&path)?);
    let session = match options {
        Some(o) => {
            let service = Trickplay::open(&cache, o)?;
            let source: Arc<dyn ByteSource> = Arc::from(vfs.open(&path)?);
            let key = format!("{}\n{}", path.as_str(), source.size());
            let s = service.prepare(Media {
                key,
                source,
                sidecar: Some((Arc::clone(&vfs), path.clone())),
                duration_ms: None,
            });
            Some((service, s))
        }
        None => None,
    };

    let size = player.size();
    let rate = env_f64("PA_BITRATE")
        .unwrap_or(size as f64 / 600.0)
        .max(1.0);
    let play = Duration::from_secs_f64(env_f64("PA_PLAY_S").unwrap_or(30.0));
    let ahead = env_f64("PA_AHEAD_S").unwrap_or(10.0);
    // mpv starts showing frames with little buffered (`cache-pause-initial`
    // off): the first `PA_FIRST_S` seconds of content.
    let first = (rate * env_f64("PA_FIRST_S").unwrap_or(1.0)).max(256.0 * 1024.0) as u64;

    let mut buf = vec![0u8; 256 * 1024];
    let mut at = 0u64;
    let read = |at: &mut u64, buf: &mut [u8]| -> Result<(), pa_vfs::VfsError> {
        let n = player.read_at(*at, buf)?;
        *at += n as u64;
        Ok(())
    };
    while at < first.min(size) {
        read(&mut at, &mut buf)?;
    }
    let ttff = began.elapsed();

    // Real-time playback: content time advances unless stalled.
    let mut played = 0.0f64; // seconds of content shown
    let mut last = Instant::now();
    let mut stalled: Option<Instant> = None;
    let mut stalls: Vec<(f64, Duration)> = Vec::new();
    let start = Instant::now();
    while start.elapsed() < play && at < size {
        let now = Instant::now();
        if stalled.is_none() {
            played += now.duration_since(last).as_secs_f64();
        }
        last = now;
        let buffered = at as f64 / rate - played;
        match stalled {
            None if buffered <= 0.0 => {
                played = at as f64 / rate;
                stalled = Some(now);
            }
            Some(t) if buffered >= 1.0 => {
                stalls.push((played, now.duration_since(t)));
                stalled = None;
                last = Instant::now();
            }
            _ => {}
        }
        if buffered < ahead || stalled.is_some() {
            read(&mut at, &mut buf)?;
        } else {
            std::thread::sleep(Duration::from_millis(20));
        }
    }
    let long: Vec<_> = stalls
        .iter()
        .filter(|(_, d)| *d >= Duration::from_secs(1))
        .collect();
    let long_first10 = long.iter().filter(|(t, _)| *t < 10.0).count();
    let status = session.as_ref().map(|(_, s)| s.status());
    println!(
        "mode={mode} ttff_ms={} stalls={} stalls_ge_1s={} stalls_ge_1s_first10s={} \
         worst_stall_ms={} preview_status={status:?}",
        ttff.as_millis(),
        stalls.len(),
        long.len(),
        long_first10,
        stalls.iter().map(|(_, d)| d.as_millis()).max().unwrap_or(0),
    );
    if let Some((_service, s)) = session {
        s.release();
        let _ = s.wait(Duration::from_secs(10));
    }
    let _ = std::fs::remove_dir_all(&cache);
    Ok(())
}
