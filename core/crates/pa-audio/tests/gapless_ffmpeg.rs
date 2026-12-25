// SPDX-License-Identifier: MPL-2.0
//! MUS-008 "done when": the joints of real encoded tracks match the
//! reference sample for sample, through our LGPL FFmpeg and the engine
//! with a capture output (no audio device).
//!
//! The test generates its fixtures: one continuous signal is cut at odd
//! frame counts into tracks and each is encoded with the `ffmpeg` command
//! line (WAV, FLAC, MP3 with a LAME header, AAC in MP4, Opus). Vorbis is
//! left out: FFmpeg's Ogg granule trimming of FFmpeg-encoded Vorbis is off
//! by up to a block in either direction (a follow-up of MUS-008).
//! Then:
//!
//! - lossless: the engine's output equals the original signal exactly;
//! - lossy: every track decodes to exactly its original length (encoder
//!   delay and padding are dropped), the engine's output equals the
//!   per-track decodes laid end to end exactly (the joint adds and drops
//!   nothing), and it lines up with the original (high SNR, so no shift).
//!
//! ```text
//! PA_FFMPEG_LIB_DIR=tools/ffmpeg/out/linux-x86_64/lib cargo test -p pa-audio --test gapless_ffmpeg
//! ```
//!
//! Needs `PA_FFMPEG_LIB_DIR` (the libraries the engine decodes with) and
//! an `ffmpeg` command with the encoders (`PA_AUDIO_TEST_FFMPEG`, else
//! `ffmpeg` on `PATH`; it only makes fixtures). Skipped without them,
//! unless `PA_AUDIO_TEST_REQUIRE` is set (CI: `rust.yml`).

use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::{Arc, PoisonError};
use std::time::{Duration, Instant};

use pa_audio::{
    AudioSettings, CaptureOutput, DecoderFactory, Engine, EngineEvent, FfmpegDecoders,
    OutputFormat, RateConverter, ReplayGainMode, Track,
};
use pa_vfs::{LocalFs, Vfs, VfsPath};

/// Frames of each track: odd counts, none a multiple of a codec frame.
const SIZES: [usize; 3] = [30_011, 52_957, 41_003];

struct Env {
    ffmpeg_cli: PathBuf,
    decoders: FfmpegDecoders,
    dir: tempfile::TempDir,
}

/// Skips (or, with `PA_AUDIO_TEST_REQUIRE` set, as in CI, fails).
fn skip(why: &str) -> Option<Env> {
    assert!(
        std::env::var_os("PA_AUDIO_TEST_REQUIRE").is_none(),
        "required but {why}"
    );
    eprintln!("skipped: {why}");
    None
}

fn setup() -> Option<Env> {
    if std::env::var_os(pa_probe::LIB_DIR_ENV).is_none() {
        return skip(&format!("{} not set", pa_probe::LIB_DIR_ENV));
    }
    let cli =
        std::env::var_os("PA_AUDIO_TEST_FFMPEG").map_or_else(|| "ffmpeg".into(), PathBuf::from);
    let ok = Command::new(&cli)
        .arg("-version")
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|s| s.success());
    if !ok {
        return skip(&format!("no ffmpeg command ({})", cli.display()));
    }
    Some(Env {
        ffmpeg_cli: cli,
        decoders: FfmpegDecoders::shared().expect("FFmpeg from PA_FFMPEG_LIB_DIR"),
        dir: tempfile::tempdir().unwrap(),
    })
}

/// The continuous stereo signal, quantised to 16 bits.
fn signal(frames: usize, rate: u32) -> Vec<i16> {
    (0..frames)
        .flat_map(|i| {
            let t = i as f64 / f64::from(rate);
            let l = 0.4 * (2.0 * std::f64::consts::PI * 440.0 * t).sin()
                + 0.1 * (2.0 * std::f64::consts::PI * 3001.0 * t).sin();
            let r = 0.3 * (2.0 * std::f64::consts::PI * 661.0 * t + 0.3).sin()
                + 0.05 * (2.0 * std::f64::consts::PI * 5003.0 * t).sin();
            [(l * 32_767.0).round() as i16, (r * 32_767.0).round() as i16]
        })
        .collect()
}

fn to_f32(s: &[i16]) -> Vec<f32> {
    s.iter().map(|v| f32::from(*v) / 32_768.0).collect()
}

impl Env {
    /// Encodes `pcm` (stereo s16) to `name` with extra ffmpeg arguments;
    /// `false` if this ffmpeg lacks the encoder.
    fn encode(&self, pcm: &[i16], rate: u32, name: &str, args: &[&str]) -> bool {
        let out = self.dir.path().join(name);
        let mut child = Command::new(&self.ffmpeg_cli)
            .args(["-hide_banner", "-loglevel", "error", "-y"])
            .args([
                "-f",
                "s16le",
                "-ar",
                &rate.to_string(),
                "-ac",
                "2",
                "-i",
                "-",
            ])
            .args(args)
            .arg(&out)
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .expect("run ffmpeg");
        let bytes: Vec<u8> = pcm.iter().flat_map(|s| s.to_le_bytes()).collect();
        child.stdin.take().unwrap().write_all(&bytes).unwrap();
        let output = child.wait_with_output().unwrap();
        if !output.status.success() {
            eprintln!(
                "{name}: ffmpeg failed: {}",
                String::from_utf8_lossy(&output.stderr)
            );
            return false;
        }
        true
    }

    fn track(&self, name: &str) -> Track {
        let fs = LocalFs::new(self.dir.path()).unwrap();
        let file = fs
            .open(&VfsPath::parse(&format!("/{name}")).unwrap())
            .unwrap();
        Track::new(name, Arc::from(file))
    }

    /// Encodes the tracks of one format; their names, or `None` if the
    /// encoder is missing.
    fn album(&self, pcm: &[i16], rate: u32, ext: &str, args: &[&str]) -> Option<Vec<String>> {
        let mut names = Vec::new();
        let mut at = 0;
        for (i, n) in SIZES.iter().enumerate() {
            let name = format!("{ext}-{i}.{}", ext.split('-').next().unwrap_or(ext));
            if !self.encode(&pcm[2 * at..2 * (at + n)], rate, &name, args) {
                return None;
            }
            at += n;
            names.push(name);
        }
        Some(names)
    }

    /// Decodes one file completely, as the engine's decoder does.
    fn decode(&self, name: &str) -> (u32, Vec<f32>) {
        let mut d = self.decoders.open(&self.track(name)).unwrap();
        let mut all = Vec::new();
        let mut rate = 0;
        while let Some(f) = d.read(&mut all).unwrap() {
            assert_eq!(f.channels, 2, "{name}: channels");
            rate = f.sample_rate;
        }
        (rate, all)
    }

    /// Plays `names` through the engine into a capture output.
    fn play(&self, names: &[String], format: OutputFormat, settings: AudioSettings) -> Vec<f32> {
        let output = CaptureOutput::new(format);
        let captured = output.samples();
        let engine = Engine::new(Arc::new(self.decoders), settings, Box::new(output)).unwrap();
        let tracks = names.iter().map(|n| self.track(n)).collect();
        engine.set_queue(tracks, 0).unwrap();
        let deadline = Instant::now() + Duration::from_secs(120);
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            match engine.events().recv_timeout(left) {
                Ok(EngineEvent::QueueEnded) => break,
                Ok(EngineEvent::TrackFailed { id, message, .. }) => panic!("{id}: {message}"),
                Ok(EngineEvent::TrackStarted { .. }) => {}
                Err(e) => panic!("no end of queue: {e}"),
            }
        }
        engine.shutdown();
        captured
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }
}

fn snr_db(signal: &[f32], test: &[f32]) -> f64 {
    let (mut s, mut n) = (0.0f64, 0.0f64);
    for (a, b) in signal.iter().zip(test) {
        s += f64::from(*a).powi(2);
        n += f64::from(a - b).powi(2);
    }
    10.0 * (s / n.max(1e-30)).log10()
}

fn stereo(rate: u32) -> OutputFormat {
    OutputFormat {
        sample_rate: rate,
        channels: 2,
    }
}

fn plain() -> AudioSettings {
    AudioSettings {
        replay_gain: ReplayGainMode::Off,
        ..AudioSettings::default()
    }
}

#[test]
fn lossless_joints_equal_the_original() {
    let Some(env) = setup() else { return };
    let total: usize = SIZES.iter().sum();
    let pcm = signal(total, 44_100);
    let original = to_f32(&pcm);
    // One album tag on every track: the 5 s crossfade must not apply.
    let tag = ["-metadata", "album=Joints", "-metadata", "album_artist=QA"];
    for (ext, args) in [
        ("wav", &["-c:a", "pcm_s16le"][..]),
        ("flac", &["-c:a", "flac", "-compression_level", "8"][..]),
    ] {
        let args: Vec<&str> = args.iter().chain(&tag).copied().collect();
        let names = env
            .album(&pcm, 44_100, ext, &args)
            .expect("lossless encoders");
        let settings = AudioSettings {
            crossfade: Duration::from_secs(5),
            ..plain()
        };
        let out = env.play(&names, stereo(44_100), settings);
        assert_eq!(out.len(), original.len(), "{ext}: length");
        let first_diff = out.iter().zip(&original).position(|(a, b)| a != b);
        assert_eq!(first_diff, None, "{ext}: first differing sample");
    }
}

#[test]
fn seeking_lands_within_a_millisecond() {
    let Some(env) = setup() else { return };
    let frames = 3 * 44_100;
    let pcm = signal(frames, 44_100);
    let original = to_f32(&pcm);
    for (name, args) in [
        ("seek.wav", &["-c:a", "pcm_s16le"][..]),
        ("seek.flac", &["-c:a", "flac"][..]),
    ] {
        assert!(env.encode(&pcm, 44_100, name, args), "{name}: encoder");
        let mut d = env.decoders.open(&env.track(name)).unwrap();
        // Forwards, back to the start and forwards again.
        for ms in [1234u64, 0, 2500] {
            d.seek(Duration::from_millis(ms)).unwrap();
            let mut got = Vec::new();
            while d.read(&mut got).unwrap().is_some() {}
            let want = usize::try_from(ms * 441 / 10).unwrap();
            let from = frames - got.len() / 2;
            assert!(from.abs_diff(want) <= 45, "{name}: {ms} ms: frame {from}");
            assert!(got == original[2 * from..], "{name}: {ms} ms: samples");
        }
    }
}

#[test]
fn lossless_joints_through_the_resampler() {
    let Some(env) = setup() else { return };
    let total: usize = SIZES.iter().sum();
    let pcm = signal(total, 44_100);
    let names = env
        .album(&pcm, 44_100, "flac-rs", &["-c:a", "flac"])
        .expect("flac encoder");
    let out = env.play(&names, stereo(48_000), plain());
    // The reference: the unsplit signal through the same converter.
    let mut reference = Vec::new();
    let mut rc = RateConverter::new(44_100, 48_000, 2).unwrap();
    rc.push(&to_f32(&pcm), &mut reference).unwrap();
    rc.finish(&mut reference).unwrap();
    assert_eq!(out.len(), reference.len());
    assert!(
        out == reference,
        "resampled joints differ from the unsplit signal"
    );
}

#[test]
fn lossy_joints_honour_delay_and_padding() {
    let Some(env) = setup() else { return };
    let mut ran = Vec::new();
    // `short`: frames the file itself declares fewer than were encoded.
    // FFmpeg's native AAC encoder writes an MP4 edit list that ends a few
    // frames early (7.1: 23 of 30 011, `ffprobe` `duration_ts`); the
    // decoder honours the edit list as written, so only the priming at
    // the start is checked exactly there (by the SNR) and the end within
    // one AAC frame.
    for (ext, rate, args, short) in [
        (
            "mp3",
            44_100,
            &["-c:a", "libmp3lame", "-b:a", "256k"][..],
            0,
        ),
        ("m4a", 44_100, &["-c:a", "aac", "-b:a", "256k"][..], 1024),
        ("opus", 48_000, &["-c:a", "libopus", "-b:a", "192k"][..], 0),
    ] {
        let total: usize = SIZES.iter().sum();
        let pcm = signal(total, rate);
        let original = to_f32(&pcm);
        let Some(names) = env.album(&pcm, rate, ext, args) else {
            eprintln!("{ext}: encoder missing, not checked");
            continue;
        };
        // Each track decodes to exactly its own length.
        let mut joined = Vec::new();
        let mut aligned = Vec::new();
        for ((name, n), start) in names
            .iter()
            .zip(SIZES)
            .zip([0, SIZES[0], SIZES[0] + SIZES[1]])
        {
            let (got_rate, samples) = env.decode(name);
            assert_eq!(got_rate, rate, "{name}: rate");
            let got = samples.len() / 2;
            assert!(
                got <= n && n - got <= short,
                "{name}: {got} frames for {n}: delay/padding not dropped"
            );
            aligned.extend_from_slice(&original[2 * start..2 * (start + got)]);
            joined.extend(samples);
        }
        let out = env.play(&names, stereo(rate), plain());
        assert_eq!(out.len(), joined.len(), "{ext}: length");
        let first_diff = out.iter().zip(&joined).position(|(a, b)| a != b);
        assert_eq!(first_diff, None, "{ext}: the joint changed samples");
        // And it lines up with the original (a shift of even one frame
        // at 5 kHz drops the SNR far below this).
        let snr = snr_db(&aligned, &out);
        assert!(snr > 20.0, "{ext}: SNR {snr:.1} dB, misaligned?");
        eprintln!("{ext}: SNR {snr:.1} dB");
        ran.push(ext);
    }
    assert!(!ran.is_empty(), "no lossy encoder available");
    eprintln!("checked: {ran:?}");
}

#[test]
fn replaygain_and_r128_tags_from_files() {
    let Some(env) = setup() else { return };
    let pcm = signal(20_000, 48_000);
    // ReplayGain −6.02 dB (× 0.5) in FLAC; R128 −1541/256 − 23 LUFS =
    // −1.02 dB ReplayGain in Opus.
    let cases: [(&str, &[&str], f32); 2] = [
        (
            "rg.flac",
            &[
                "-c:a",
                "flac",
                "-metadata",
                "REPLAYGAIN_TRACK_GAIN=-6.0206 dB",
            ],
            10f32.powf(-6.0206 / 20.0),
        ),
        (
            "r128.opus",
            &["-c:a", "libopus", "-metadata", "R128_TRACK_GAIN=-1541"],
            10f32.powf((-1541.0 / 256.0 + 5.0) / 20.0),
        ),
    ];
    for (name, args, gain) in cases {
        if !env.encode(&pcm, 48_000, name, args) {
            eprintln!("{name}: encoder missing, not checked");
            continue;
        }
        let (_, plain_decode) = env.decode(name);
        let out = env.play(&[name.to_owned()], stereo(48_000), AudioSettings::default());
        assert_eq!(out.len(), plain_decode.len(), "{name}");
        for (o, p) in out.iter().zip(&plain_decode) {
            assert!((o - p * gain).abs() < 1e-5, "{name}: {o} vs {}", p * gain);
        }
    }
}
