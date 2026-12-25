// SPDX-License-Identifier: MPL-2.0
//! Seek, repeat, queue edits, failures and the status of the engine
//! (MUS-011), on PCM in memory. The engine plays into a [`HostOutput`] the
//! test pulls itself, so nothing depends on real time.

use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_audio::{
    AudioSettings, Engine, EngineStatus, HostOutput, HostPull, MemoryDecoders, MemoryTrack,
    OutputFormat, Pipeline, PipelineEvent, QueueEdit, Repeat, ReplayGainMode, SourceFormat, Track,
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

/// One second of audio in the tests.
const RATE: u32 = 8_000;
const MONO: OutputFormat = OutputFormat {
    sample_rate: RATE,
    channels: 1,
};

fn track(id: &str) -> Track {
    Track::new(id, Arc::new(NoBytes))
}

fn tracks(ids: &[&str]) -> Vec<Track> {
    ids.iter().map(|id| track(id)).collect()
}

/// Sample `i` of the track with `base`: it tells the track and the place.
fn sample(base: f32, i: usize) -> f32 {
    base + i as f32 / 1_000_000.0
}

/// Tracks `a` (0.1), `b` (0.3) and `c` (0.5) of `frames` frames.
fn decoders(frames: usize) -> MemoryDecoders {
    let mut d = MemoryDecoders::new();
    d.block_frames = 333;
    for (id, base) in [("a", 0.1), ("b", 0.3), ("c", 0.5)] {
        d.insert(
            id,
            MemoryTrack {
                format: SourceFormat {
                    sample_rate: RATE,
                    channels: 1,
                },
                samples: Arc::new((0..frames).map(|i| sample(base, i)).collect()),
                tags: TrackTags::default(),
            },
        );
    }
    d
}

fn plain() -> AudioSettings {
    AudioSettings {
        replay_gain: ReplayGainMode::Off,
        ..AudioSettings::default()
    }
}

fn pipeline(frames: usize, settings: AudioSettings) -> Pipeline {
    Pipeline::new(Arc::new(decoders(frames)), settings, MONO)
}

fn started(p: &mut Pipeline) -> Vec<(usize, u64)> {
    p.drain_events()
        .filter_map(|e| match e {
            PipelineEvent::TrackStarted {
                index, at_frame, ..
            } => Some((index, at_frame)),
            PipelineEvent::TrackFailed { .. } => None,
        })
        .collect()
}

#[test]
fn a_seek_plays_the_rest_of_the_track() {
    let mut p = pipeline(8_000, plain());
    p.set_queue(tracks(&["a", "b"]), 0);
    let mut buf = vec![0.0; 1_000];
    assert_eq!(p.render(&mut buf), 1_000);
    // Forwards within the open track, then a start inside a track.
    p.seek(0, Duration::from_millis(500));
    let events: Vec<_> = p.drain_events().collect();
    assert_eq!(
        events,
        [PipelineEvent::TrackStarted {
            index: 0,
            id: "a".to_owned(),
            at_frame: 0,
            position: Duration::from_millis(500),
            duration: Some(Duration::from_secs(1)),
        }]
    );
    let out = render_all(&mut p);
    assert_eq!(out.len(), 4_000 + 8_000);
    assert_eq!(out[0], sample(0.1, 4_000));
    assert_eq!(out[4_000], sample(0.3, 0));
    assert_eq!(started(&mut p), [(1, 4_000)]);

    p.set_queue_at(tracks(&["a", "b"]), 1, Duration::from_millis(250));
    let out = render_all(&mut p);
    assert_eq!(out.len(), 6_000);
    assert_eq!(out[0], sample(0.3, 2_000));
}

#[test]
fn a_seek_past_the_end_goes_on_with_the_next_track() {
    let mut p = pipeline(8_000, plain());
    p.set_queue_at(tracks(&["a", "b"]), 0, Duration::from_secs(99));
    let out = render_all(&mut p);
    assert_eq!(out.len(), 8_000);
    assert_eq!(out[0], sample(0.3, 0));
}

#[test]
fn repeat_one_and_all() {
    let mut p = pipeline(1_000, plain());
    p.set_repeat(Repeat::One);
    p.set_queue(tracks(&["a", "b"]), 0);
    let mut buf = vec![0.0; 2_500];
    assert_eq!(p.render(&mut buf), 2_500);
    assert_eq!(buf[1_000], sample(0.1, 0));
    assert_eq!(buf[2_000], sample(0.1, 0));

    p.set_repeat(Repeat::All);
    p.jump(1);
    assert_eq!(p.render(&mut buf), 2_500);
    assert_eq!(buf[0], sample(0.3, 0));
    assert_eq!(buf[1_000], sample(0.1, 0));
    assert_eq!(buf[2_000], sample(0.3, 0));

    // Switched off, the queue ends.
    p.set_repeat(Repeat::Off);
    p.jump(1);
    assert_eq!(render_all(&mut p).len(), 1_000);
}

#[test]
fn a_repeated_queue_of_broken_tracks_ends() {
    let mut p = pipeline(1_000, plain());
    p.set_repeat(Repeat::All);
    p.set_queue(tracks(&["missing", "gone"]), 0);
    assert!(render_all(&mut p).is_empty());
    assert!(p.is_finished());
}

#[test]
fn a_failure_can_end_the_queue() {
    let settings = AudioSettings {
        stop_on_failure: true,
        ..plain()
    };
    let mut p = pipeline(1_000, settings);
    p.set_queue(tracks(&["a", "missing", "c"]), 0);
    assert_eq!(render_all(&mut p).len(), 1_000);
    assert!(p.drain_events().any(|e| matches!(
        e,
        PipelineEvent::TrackFailed {
            index: 1,
            at_frame: 1_000,
            ..
        }
    )));
}

#[test]
fn edits_leave_the_current_track_alone() {
    let mut p = pipeline(1_000, plain());
    p.set_queue(tracks(&["a", "b"]), 0);
    let mut buf = vec![0.0; 100];
    assert_eq!(p.render(&mut buf), 100);
    // c, a, b → a goes on as entry 1, then c moves behind it.
    p.edit(QueueEdit::Insert {
        index: 0,
        tracks: tracks(&["c"]),
    });
    assert_eq!(p.cursor(), 1);
    p.edit(QueueEdit::Move { from: 0, to: 1 });
    p.edit(QueueEdit::Remove { index: 2 });
    let ids: Vec<_> = p.queue().iter().map(|t| t.id.as_str()).collect();
    assert_eq!(ids, ["a", "c"]);
    let out = render_all(&mut p);
    assert_eq!(out.len(), 900 + 1_000);
    assert_eq!(out[0], sample(0.1, 100));
    assert_eq!(out[900], sample(0.5, 0));

    // The current track is removed: the one in its place starts.
    p.set_queue(tracks(&["a", "b"]), 0);
    assert_eq!(p.render(&mut buf), 100);
    p.edit(QueueEdit::Remove { index: 0 });
    let out = render_all(&mut p);
    assert_eq!(out.len(), 1_000);
    assert_eq!(out[0], sample(0.3, 0));
}

#[test]
fn index_mapping_follows_the_queue() {
    // Every edit against a model: a list of numbers.
    let len = 5;
    let mut edits = Vec::new();
    for a in 0..=len {
        edits.push(QueueEdit::Insert {
            index: a,
            tracks: tracks(&["a", "b"]),
        });
        edits.push(QueueEdit::Remove { index: a });
        edits.extend((0..len).map(|to| QueueEdit::Move { from: a, to }));
    }
    for edit in edits {
        let mut model: Vec<Option<usize>> = (0..len).map(Some).collect();
        match &edit {
            QueueEdit::Insert { index, tracks } => {
                for _ in tracks {
                    model.insert(*index, None);
                }
            }
            QueueEdit::Remove { index } if *index < len => {
                model.remove(*index);
            }
            QueueEdit::Move { from, to } if *from < len => {
                let t = model.remove(*from);
                model.insert(*to, t);
            }
            _ => {}
        }
        for i in 0..len {
            let want = model.iter().position(|m| *m == Some(i));
            assert_eq!(edit.map_index(i, len), want, "{edit:?}, track {i}");
        }
    }
}

#[test]
fn a_new_gain_applies_to_the_current_track() {
    let mut p = pipeline(1_000, AudioSettings::default());
    p.set_queue(tracks(&["a"]), 0);
    let mut buf = vec![0.0; 333];
    assert_eq!(p.render(&mut buf), 333);
    assert_eq!(buf[0], sample(0.1, 0));
    p.set_settings(AudioSettings {
        fallback_db: -6.0,
        ..AudioSettings::default()
    });
    let out = render_all(&mut p);
    let want = sample(0.1, 666) * 10f32.powf(-6.0 / 20.0);
    assert!((out[333] - want).abs() < 1e-6);
}

fn engine(frames: usize, settings: AudioSettings) -> (Engine, HostPull) {
    let output = HostOutput::new(MONO);
    let pull = output.pull_handle();
    let engine = Engine::new(Arc::new(decoders(frames)), settings, Box::new(output)).unwrap();
    (engine, pull)
}

/// Waits until the status is as `ok` wants it, every command done.
fn wait(engine: &Engine, ok: impl Fn(&EngineStatus) -> bool) -> EngineStatus {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        let s = engine.status();
        if s.serial >= engine.commands_sent() && ok(&s) {
            return s;
        }
        assert!(Instant::now() < deadline, "no such status, last: {s:?}");
        std::thread::sleep(Duration::from_millis(2));
    }
}

/// Pulls exactly `n` samples, waiting for the decoding thread.
fn pull(from: &HostPull, n: usize) -> Vec<f32> {
    let deadline = Instant::now() + Duration::from_secs(20);
    let mut all = Vec::new();
    while all.len() < n {
        let mut buf = vec![0.0; (n - all.len()).min(512)];
        let got = from.pull(&mut buf);
        all.extend_from_slice(&buf[..got]);
        if got == 0 {
            assert!(Instant::now() < deadline, "only {} of {n}", all.len());
            std::thread::sleep(Duration::from_millis(1));
        }
    }
    all
}

#[test]
fn the_status_is_what_is_heard() {
    let (engine, host) = engine(8_000, plain());
    engine.set_queue(tracks(&["a", "b"]), 0).unwrap();
    // Both tracks are decoded ahead; the first is heard.
    let s = wait(&engine, |s| s.index == Some(0) && !s.buffering);
    assert_eq!(s.position, Duration::ZERO);
    assert_eq!(s.duration, Some(Duration::from_secs(1)));
    pull(&host, 4_000);
    wait(&engine, |s| s.position == Duration::from_millis(500));
    pull(&host, 6_000);
    wait(&engine, |s| {
        s.index == Some(1) && s.position == Duration::from_millis(250)
    });
    pull(&host, 6_000);
    let s = wait(&engine, |s| s.ended);
    assert_eq!(s.index, Some(1));
}

#[test]
fn a_seek_works_while_nothing_is_pulled() {
    let (engine, host) = engine(8_000, plain());
    engine.set_queue(tracks(&["a", "b"]), 0).unwrap();
    pull(&host, 100);
    // As on a stopped output: the ring is full of old audio.
    engine.set_paused(true);
    engine.seek(Duration::from_millis(500)).unwrap();
    let s = wait(&engine, |s| s.position == Duration::from_millis(500));
    assert_eq!(s.index, Some(0));
    assert_eq!(host.pull(&mut [1.0; 16]), 0, "paused");
    engine.set_paused(false);
    assert_eq!(pull(&host, 1)[0], sample(0.1, 4_000));
}

#[test]
fn an_edit_after_decode_ahead_keeps_the_place() {
    let (engine, host) = engine(8_000, plain());
    engine.set_queue(tracks(&["a", "b"]), 0).unwrap();
    pull(&host, 2_000);
    // The ring holds the start of "b" by now; "c" has to come before it.
    wait(&engine, |s| s.position == Duration::from_millis(250));
    engine
        .edit(QueueEdit::Insert {
            index: 1,
            tracks: tracks(&["c"]),
        })
        .unwrap();
    wait(&engine, |s| s.index == Some(0));
    let out = pull(&host, 6_001);
    assert_eq!(out[0], sample(0.1, 2_000));
    assert_eq!(out[6_000], sample(0.5, 0));
}

#[test]
fn removing_what_is_heard_starts_the_next() {
    let (engine, host) = engine(8_000, plain());
    engine.set_queue(tracks(&["a", "b"]), 0).unwrap();
    pull(&host, 2_000);
    engine.edit(QueueEdit::Remove { index: 0 }).unwrap();
    let s = wait(&engine, |s| s.index == Some(0));
    assert_eq!(s.position, Duration::ZERO);
    assert_eq!(pull(&host, 1)[0], sample(0.3, 0));
}

#[test]
fn a_failure_is_reported_when_it_is_reached() {
    let settings = AudioSettings {
        stop_on_failure: true,
        ..plain()
    };
    let (engine, host) = engine(8_000, settings);
    engine.set_queue(tracks(&["a", "missing", "c"]), 0).unwrap();
    let s = wait(&engine, |s| s.index == Some(0) && !s.buffering);
    assert_eq!(s.failed, None);
    pull(&host, 8_000);
    let s = wait(&engine, |s| s.ended);
    assert_eq!(s.failed.map(|(index, _)| index), Some(1));
}

#[test]
fn the_pull_end_outlives_the_engine() {
    let (engine, host) = engine(8_000, plain());
    engine.set_queue(tracks(&["a"]), 0).unwrap();
    pull(&host, 100);
    engine.shutdown();
    let mut buf = [1.0; 64];
    assert_eq!(host.pull(&mut buf), 0);
    assert!(buf.iter().all(|s| *s == 0.0));
}
