// SPDX-License-Identifier: MPL-2.0
//! The pipeline and the engine on PCM in memory (no FFmpeg, no device):
//! sample-exact gapless joints, `iTunSMPB` padding, crossfade outside
//! albums only, ReplayGain, resampled joints, failing tracks.

use std::sync::{Arc, PoisonError};
use std::time::{Duration, Instant};

use pa_audio::{
    AudioSettings, CaptureOutput, Engine, EngineEvent, Gain, ITunSmpb, MemoryDecoders, MemoryTrack,
    OutputFormat, Pipeline, PipelineEvent, RateConverter, ReplayGainMode, SourceFormat, Track,
    TrackTags, render_all,
};
use pa_vfs::ByteSource;

#[derive(Debug)]
struct NoBytes;

impl ByteSource for NoBytes {
    fn size(&self) -> u64 {
        0
    }
    fn read_at(&self, _: u64, _: &mut [u8]) -> pa_vfs::Result<usize> {
        Ok(0)
    }
}

fn track(id: &str) -> Track {
    Track::new(id, Arc::new(NoBytes))
}

/// A stereo signal with no repeating pattern near the joints.
fn signal(frames: usize, rate: u32) -> Vec<f32> {
    (0..frames)
        .flat_map(|i| {
            let t = i as f32 / rate as f32;
            let l = 0.4 * (2.0 * std::f32::consts::PI * 440.0 * t).sin()
                + 0.1 * (2.0 * std::f32::consts::PI * 3001.0 * t).sin();
            let r = 0.3 * (2.0 * std::f32::consts::PI * 661.0 * t + 0.3).sin();
            [l, r]
        })
        .collect()
}

fn album(name: &str) -> TrackTags {
    TrackTags {
        album: Some(name.to_owned()),
        ..TrackTags::default()
    }
}

/// Splits `all` (stereo) into tracks of `sizes` frames.
fn split(
    decoders: &mut MemoryDecoders,
    all: &[f32],
    sizes: &[usize],
    rate: u32,
    tags: &TrackTags,
) -> Vec<Track> {
    let mut at = 0;
    sizes
        .iter()
        .enumerate()
        .map(|(i, n)| {
            let id = format!("t{i}");
            decoders.insert(
                &id,
                MemoryTrack {
                    format: SourceFormat {
                        sample_rate: rate,
                        channels: 2,
                    },
                    samples: Arc::new(all[2 * at..2 * (at + n)].to_vec()),
                    tags: tags.clone(),
                },
            );
            at += n;
            track(&id)
        })
        .collect()
}

const STEREO_48K: OutputFormat = OutputFormat {
    sample_rate: 48_000,
    channels: 2,
};

#[test]
fn gapless_join_is_sample_exact() {
    let sizes = [30_011, 7, 52_957, 41_003];
    let all = signal(sizes.iter().sum(), 48_000);
    let mut decoders = MemoryDecoders::new();
    decoders.block_frames = 577;
    let tracks = split(&mut decoders, &all, &sizes, 48_000, &TrackTags::default());
    let mut p = Pipeline::new(Arc::new(decoders), AudioSettings::default(), STEREO_48K);
    p.set_queue(tracks, 0);
    let out = render_all(&mut p);
    assert_eq!(out.len(), all.len());
    assert!(out == all, "the joints changed samples");
    let started: Vec<_> = p
        .drain_events()
        .filter_map(|e| match e {
            PipelineEvent::TrackStarted {
                index, at_frame, ..
            } => Some((index, at_frame)),
            PipelineEvent::TrackFailed { .. } => None,
        })
        .collect();
    assert_eq!(
        started,
        [(0, 0), (1, 30_011), (2, 30_018), (3, 82_975)],
        "track starts are at their first frame"
    );
}

#[test]
fn itunsmpb_cuts_the_padding() {
    // Each track carries 300 frames of encoder padding that iTunSMPB
    // excludes; the join must skip it.
    let all = signal(20_000, 48_000);
    let mut decoders = MemoryDecoders::new();
    let mut tracks = Vec::new();
    for (i, range) in [(0usize, 12_345usize), (12_345, 20_000)].iter().enumerate() {
        let mut samples = all[2 * range.0..2 * range.1].to_vec();
        samples.extend(std::iter::repeat_n(0.9, 600));
        let id = format!("t{i}");
        decoders.insert(
            &id,
            MemoryTrack {
                format: SourceFormat {
                    sample_rate: 48_000,
                    channels: 2,
                },
                samples: Arc::new(samples),
                tags: TrackTags {
                    itunsmpb: Some(ITunSmpb {
                        priming: 0,
                        padding: 300,
                        samples: (range.1 - range.0) as u64,
                    }),
                    ..TrackTags::default()
                },
            },
        );
        tracks.push(track(&id));
    }
    let mut p = Pipeline::new(Arc::new(decoders), AudioSettings::default(), STEREO_48K);
    p.set_queue(tracks, 0);
    assert!(render_all(&mut p) == all);
}

fn constant(decoders: &mut MemoryDecoders, id: &str, value: f32, frames: usize, tags: TrackTags) {
    decoders.insert(
        id,
        MemoryTrack {
            format: SourceFormat {
                sample_rate: 48_000,
                channels: 1,
            },
            samples: Arc::new(vec![value; frames]),
            tags,
        },
    );
}

#[test]
fn crossfade_between_albums_only() {
    let settings = AudioSettings {
        crossfade: Duration::from_millis(250),
        replay_gain: ReplayGainMode::Off,
        ..AudioSettings::default()
    };
    let fade = 12_000;
    // Different albums: overlap with equal-power curves.
    let mut decoders = MemoryDecoders::new();
    constant(&mut decoders, "a", 0.5, 48_000, album("A"));
    constant(&mut decoders, "b", 0.25, 48_000, album("B"));
    let mono = OutputFormat {
        sample_rate: 48_000,
        channels: 1,
    };
    let mut p = Pipeline::new(Arc::new(decoders.clone()), settings.clone(), mono);
    p.set_queue(vec![track("a"), track("b")], 0);
    let out = render_all(&mut p);
    assert_eq!(out.len(), 96_000 - fade);
    assert!(out[..48_000 - fade].iter().all(|s| *s == 0.5));
    for k in 0..fade {
        let t = (k as f32 + 0.5) / fade as f32 * std::f32::consts::FRAC_PI_2;
        let want = 0.5 * t.cos() + 0.25 * t.sin();
        assert!(
            (out[48_000 - fade + k] - want).abs() < 1e-6,
            "fade frame {k}"
        );
    }
    assert!(out[48_000..].iter().all(|s| *s == 0.25));

    // One album: plain gapless, whatever the crossfade setting.
    constant(&mut decoders, "a2", 0.5, 48_000, album("A"));
    let mut p = Pipeline::new(Arc::new(decoders), settings, mono);
    p.set_queue(vec![track("a"), track("a2")], 0);
    let out = render_all(&mut p);
    assert_eq!(out.len(), 96_000);
    assert!(out.iter().all(|s| *s == 0.5));
}

#[test]
fn album_override_and_short_tracks() {
    let settings = AudioSettings {
        crossfade: Duration::from_secs(1),
        replay_gain: ReplayGainMode::Off,
        ..AudioSettings::default()
    };
    let mut decoders = MemoryDecoders::new();
    // A short middle track (shorter than the fade) between two others.
    constant(&mut decoders, "a", 0.5, 96_000, TrackTags::default());
    constant(&mut decoders, "b", 0.25, 10_000, TrackTags::default());
    constant(&mut decoders, "c", 0.125, 96_000, TrackTags::default());
    let mono = OutputFormat {
        sample_rate: 48_000,
        channels: 1,
    };
    let mut p = Pipeline::new(Arc::new(decoders.clone()), settings.clone(), mono);
    p.set_queue(vec![track("a"), track("b"), track("c")], 0);
    let out = render_all(&mut p);
    // Nothing is lost beyond the overlaps; equal-power curves lift
    // correlated material by at most √2.
    assert!(out.len() >= 96_000 + 96_000 - 48_000 - 10_000);
    assert!(
        out.iter()
            .all(|s| s.abs() <= 0.5 * std::f32::consts::SQRT_2 + 1e-6)
    );
    assert!(out[out.len() - 1000..].iter().all(|s| *s == 0.125));
    // The caller's album key wins over the (missing) tags: no crossfade.
    let mut a = track("a");
    let mut c = track("c");
    a.album = Some("lib:42".to_owned());
    c.album = Some("lib:42".to_owned());
    let mut p = Pipeline::new(Arc::new(decoders), settings, mono);
    p.set_queue(vec![a, c], 0);
    assert_eq!(render_all(&mut p).len(), 192_000);
}

#[test]
fn replaygain_and_preamp() {
    let mut decoders = MemoryDecoders::new();
    let tags = TrackTags {
        track_gain: Some(Gain {
            db: -6.0,
            peak: Some(0.5),
        }),
        ..TrackTags::default()
    };
    constant(&mut decoders, "a", 0.5, 1000, tags);
    let mono = OutputFormat {
        sample_rate: 48_000,
        channels: 1,
    };
    let settings = AudioSettings {
        preamp_db: 3.0,
        ..AudioSettings::default()
    };
    let mut p = Pipeline::new(Arc::new(decoders.clone()), settings, mono);
    p.set_queue(vec![track("a")], 0);
    let want = 0.5 * 10f32.powf(-3.0 / 20.0);
    assert!(render_all(&mut p).iter().all(|s| (s - want).abs() < 1e-6));
    // A pre-amp that would clip the tagged peak is held at 1/peak.
    let settings = AudioSettings {
        preamp_db: 15.0,
        ..AudioSettings::default()
    };
    let mut p = Pipeline::new(Arc::new(decoders), settings, mono);
    p.set_queue(vec![track("a")], 0);
    assert!(render_all(&mut p).iter().all(|s| (s - 1.0).abs() < 1e-6));
}

#[test]
fn resampled_joints_are_continuous() {
    // 44.1 kHz tracks into a 48 kHz output: the split queue renders
    // exactly what the unsplit signal does.
    let sizes = [20_001, 33_333, 15_555];
    let total: usize = sizes.iter().sum();
    let all = signal(total, 44_100);
    let mut decoders = MemoryDecoders::new();
    decoders.block_frames = 1000;
    let tracks = split(&mut decoders, &all, &sizes, 44_100, &TrackTags::default());
    let mut p = Pipeline::new(Arc::new(decoders), AudioSettings::default(), STEREO_48K);
    p.set_queue(tracks, 0);
    let out = render_all(&mut p);

    let mut reference = Vec::new();
    let mut rc = RateConverter::new(44_100, 48_000, 2).unwrap();
    rc.push(&all, &mut reference).unwrap();
    rc.finish(&mut reference).unwrap();
    assert_eq!(out.len() / 2, (total * 48_000 + 22_050) / 44_100);
    assert_eq!(out.len(), reference.len());
    assert!(out == reference);
}

#[test]
fn a_failing_track_is_skipped() {
    let mut decoders = MemoryDecoders::new();
    constant(&mut decoders, "a", 0.5, 100, TrackTags::default());
    constant(&mut decoders, "c", 0.25, 100, TrackTags::default());
    let mono = OutputFormat {
        sample_rate: 48_000,
        channels: 1,
    };
    let mut p = Pipeline::new(Arc::new(decoders), AudioSettings::default(), mono);
    p.set_queue(vec![track("a"), track("missing"), track("c")], 0);
    let out = render_all(&mut p);
    assert_eq!(out.len(), 200);
    assert!(
        p.drain_events()
            .any(|e| matches!(e, PipelineEvent::TrackFailed { index: 1, .. }))
    );
}

#[test]
fn engine_capture_is_sample_exact() {
    let sizes = [24_000, 12_345, 48_001];
    let all = signal(sizes.iter().sum(), 48_000);
    let mut decoders = MemoryDecoders::new();
    decoders.block_frames = 999;
    let tracks = split(&mut decoders, &all, &sizes, 48_000, &album("Album"));
    let output = CaptureOutput::new(STEREO_48K);
    let captured = output.samples();
    let engine = Engine::new(
        Arc::new(decoders),
        AudioSettings {
            crossfade: Duration::from_secs(5),
            ..AudioSettings::default()
        },
        Box::new(output),
    )
    .unwrap();
    engine.set_queue(tracks, 0).unwrap();
    let mut started = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match engine.events().recv_timeout(left) {
            Ok(EngineEvent::TrackStarted { index, .. }) => started.push(index),
            Ok(EngineEvent::QueueEnded) => break,
            Ok(other) => panic!("unexpected {other:?}"),
            Err(e) => panic!("no end of queue: {e}"),
        }
    }
    engine.shutdown();
    assert_eq!(started, [0, 1, 2]);
    let got = captured
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .clone();
    assert_eq!(got.len(), all.len());
    assert!(got == all, "the engine changed samples at a joint");
}
