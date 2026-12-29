// SPDX-License-Identifier: MPL-2.0
//! Generation through our LGPL FFmpeg over the QA-002 test media.
//!
//! ```text
//! just tests::media
//! PA_FFMPEG_LIB_DIR=tools/ffmpeg/out/linux-x86_64/lib cargo test -p pa-trickplay --test generate
//! ```
//!
//! `PA_TEST_MEDIA_DIR` overrides the media root (default `tools/qa/media`).
//! Without FFmpeg or the media the tests are skipped, or fail with
//! `PA_TEST_REQUIRE_LIBS=1` (CI: real-libs.yml).

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::{Duration, Instant};

use pa_probe::{Ffmpeg, Grab, GrabOptions};
use pa_trickplay::{
    GenerateOptions, Media, Origin, Status, Trickplay, TrickplayOptions, generate, jpeg,
};
use pa_vfs::{ByteSource, LocalFs, Vfs, VfsPath};

/// The synthetic videos (2–3 s each) the decoders must handle.
const VIDEOS: &[&str] = &[
    "video/h264-aac.mp4",
    "video/h264-aac-moov-at-end.mp4",
    "video/h264-hi10p-flac.mkv",
    "video/hevc-main10-opus.mkv",
    "video/hevc-hvc1-aac.mp4",
    "video/av1-opus.mkv",
    "video/vp9-opus.webm",
    "video/mpeg2-interlaced-ac3.ts",
    "video/h264-ac3.m2ts",
    "video/mpeg4-asp-mp3.avi",
    "hdr/hdr10-hevc-1080p.mkv",
];

/// Skips the test; fails it with `PA_TEST_REQUIRE_LIBS` set, as in CI
/// (real-libs.yml), where the libraries and the media must be there.
fn skip(why: &str) {
    assert!(
        std::env::var_os("PA_TEST_REQUIRE_LIBS").is_none(),
        "required, but {why}"
    );
    eprintln!("skipped: {why}");
}

fn setup() -> Option<(&'static Ffmpeg, PathBuf)> {
    if std::env::var_os(pa_probe::LIB_DIR_ENV).is_none() {
        skip(&format!("{} is not set", pa_probe::LIB_DIR_ENV));
        return None;
    }
    let ffmpeg = Ffmpeg::shared().expect("FFmpeg from PA_FFMPEG_LIB_DIR");
    let root = std::env::var_os("PA_TEST_MEDIA_DIR").map_or_else(
        || Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../tools/qa/media"),
        PathBuf::from,
    );
    let synthetic = root.join("synthetic");
    if !synthetic.is_dir() {
        skip(&format!(
            "there is no {} (run `just tests::media`)",
            synthetic.display()
        ));
        return None;
    }
    Some((ffmpeg, synthetic))
}

fn open(root: &Path, rel: &str) -> Arc<dyn ByteSource> {
    let vfs = LocalFs::new(root).unwrap();
    Arc::from(
        vfs.open(&VfsPath::parse(&format!("/{rel}")).unwrap())
            .unwrap(),
    )
}

#[test]
fn grabs_keyframes_of_every_codec() {
    let Some((ffmpeg, root)) = setup() else {
        return;
    };
    for rel in VIDEOS {
        if !root.join(rel).is_file() {
            skip(&format!("there is no {rel}"));
            continue;
        }
        let mut grabber = ffmpeg
            .frame_grabber(open(&root, rel), GrabOptions::default())
            .unwrap_or_else(|e| panic!("{rel}: {e}"));
        let (w, h) = grabber.thumbnail_size();
        assert!(w > 0 && w <= 320 && h > 0, "{rel}: {w}x{h}");
        let duration = grabber.duration_ms().expect(rel);
        for at in [0, duration / 2, duration.saturating_sub(100)] {
            match grabber.grab(at, |_| false) {
                Ok(Grab::Frame(frame)) => {
                    assert_eq!(frame.rgb.len(), (frame.width * frame.height * 3) as usize);
                    assert!(frame.position_ms <= at, "{rel} at {at}: {frame:?}");
                    // Not a blank picture: testsrc has colour bars.
                    let distinct = frame.rgb.chunks(3).filter(|p| p[0] > 200).count();
                    assert!(distinct > 0, "{rel} at {at}: blank");
                    let encoded = jpeg::encode(&frame, 70).unwrap();
                    assert_eq!(
                        jpeg::dimensions(&encoded),
                        Some((frame.width, frame.height))
                    );
                }
                other => panic!("{rel} at {at}: {other:?}"),
            }
        }
    }
}

/// BUG-408: MPEG-TS has no index, and a seek by time lands past the
/// keyframe it was asked for. The picture is the last keyframe at or before
/// the time all the same, never the next one.
#[test]
fn mpeg_ts_gives_the_last_keyframe_before_the_time() {
    let Some((ffmpeg, root)) = setup() else {
        return;
    };
    // `(file, time between keyframes)`, the first keyframe is at 0.
    for (rel, gop) in [
        ("video/h264-ac3.m2ts", 2002),
        ("video/mpeg2-interlaced-ac3.ts", 480),
    ] {
        let mut grabber = ffmpeg
            .frame_grabber(open(&root, rel), GrabOptions::default())
            .unwrap_or_else(|e| panic!("{rel}: {e}"));
        for at in (0..2900).step_by(130) {
            let Ok(Grab::Frame(frame)) = grabber.grab(at, |_| false) else {
                panic!("{rel} at {at}: no frame");
            };
            // The time stamps are rounded to a millisecond.
            let want = at / gop * gop;
            assert!(
                frame.position_ms.abs_diff(want) <= 1,
                "{rel} at {at}: keyframe {}, want {want}",
                frame.position_ms
            );
            let Ok(Grab::Frame(frame)) = grabber.grab_exact(at) else {
                panic!("{rel} at {at}: no exact frame");
            };
            assert!(
                (at..at + 100).contains(&frame.position_ms),
                "{rel} at {at}: exact frame {}",
                frame.position_ms
            );
        }
    }
}

/// Counts the bytes read from a file.
#[derive(Debug)]
struct Counting {
    inner: Arc<dyn ByteSource>,
    bytes: AtomicU64,
}

impl Counting {
    fn new(inner: Arc<dyn ByteSource>) -> Arc<Self> {
        Arc::new(Self {
            inner,
            bytes: AtomicU64::new(0),
        })
    }

    /// The bytes read since the last call, in percent of the file.
    fn take_percent(&self) -> u64 {
        self.bytes.swap(0, Ordering::Relaxed) * 100 / self.inner.size()
    }
}

impl ByteSource for Counting {
    fn size(&self) -> u64 {
        self.inner.size()
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let n = self.inner.read_at(offset, buf)?;
        self.bytes.fetch_add(n as u64, Ordering::Relaxed);
        Ok(n)
    }
}

/// BUG-408: with 10 s between keyframes (what x264 does by default) and no
/// index, the previews of a whole MPEG-TS read less than the file once, and
/// no stretch of it again for each picture.
#[test]
fn previews_of_mpeg_ts_with_distant_keyframes_read_little() {
    let Some((ffmpeg, root)) = setup() else {
        return;
    };
    let rel = "video/h264-long-gop.ts";
    if !root.join(rel).is_file() {
        return skip(&format!("there is no {rel}"));
    }
    const GOP: u64 = 10_000;
    const END: u64 = 119_000;
    let source = Counting::new(open(&root, rel));
    let open = || {
        ffmpeg
            .frame_grabber(source.clone(), GrabOptions::default())
            .expect(rel)
    };
    let check = |what: &str, position_ms: u64, at: u64| {
        let want = at / GOP * GOP;
        assert!(
            position_ms.abs_diff(want) <= 1,
            "{what} at {at}: keyframe {position_ms}, want {want}"
        );
    };

    // One picture for about each keyframe, in order and coarse to fine as
    // the generator asks for them.
    let times: Vec<u64> = (0..END).step_by(9_300).collect();
    let coarse = generate::coarse_to_fine(times.len());
    let orders = [
        ("in order", times.clone()),
        ("coarse", coarse.iter().map(|&i| times[i]).collect()),
    ];
    for (what, order) in orders {
        let mut grabber = open();
        source.take_percent();
        for at in order {
            let Ok(Grab::Frame(frame)) = grabber.grab(at, |_| false) else {
                panic!("{what} at {at}: no frame");
            };
            check(what, frame.position_ms, at);
        }
        let percent = source.take_percent();
        eprintln!("{what}: {percent} % of the file");
        assert!(percent <= 100, "{what}: read {percent} % of the file");
    }

    // Four pictures for each keyframe: the later ones know it already.
    let mut grabber = open();
    let mut last = None;
    source.take_percent();
    for at in (0..END).step_by(2_470) {
        let position = match grabber.grab(at, |ms| last == Some(ms)) {
            Ok(Grab::Frame(frame)) => frame.position_ms,
            Ok(Grab::Same(ms)) => ms,
            other => panic!("dense at {at}: {other:?}"),
        };
        check("dense", position, at);
        last = Some(position);
    }
    let percent = source.take_percent();
    eprintln!("dense: {percent} % of the file");
    assert!(percent <= 220, "dense: read {percent} % of the file");

    // The exact frame has to be decoded from its keyframe on, about 5 s for
    // each 2.47 s: twice the file is the least there is.
    let mut grabber = open();
    source.take_percent();
    for at in (0..END).step_by(2_470) {
        let Ok(Grab::Frame(frame)) = grabber.grab_exact(at) else {
            panic!("exact at {at}: no frame");
        };
        assert!(
            (at..at + 41).contains(&frame.position_ms),
            "exact at {at}: {}",
            frame.position_ms
        );
    }
    let percent = source.take_percent();
    eprintln!("exact: {percent} % of the file");
    assert!(percent <= 450, "exact: read {percent} % of the file");
}

/// BUG-408: in MPEG-PS not every frame has a time, and after a seek by
/// bytes a keyframe can come without one. The search must not lose it.
#[test]
fn mpeg_ps_with_distant_keyframes_misses_none() {
    let Some((ffmpeg, root)) = setup() else {
        return;
    };
    for rel in ["video/h264-long-gop.vob", "video/h264-long-gop-low.vob"] {
        if !root.join(rel).is_file() {
            skip(&format!("there is no {rel}"));
            continue;
        }
        let open = || {
            ffmpeg
                .frame_grabber(open(&root, rel), GrabOptions::default())
                .expect(rel)
        };
        let check = |grabber: &mut pa_probe::FrameGrabber<'_>, at: u64| {
            let Ok(Grab::Frame(frame)) = grabber.grab(at, |_| false) else {
                panic!("{rel} at {at}: no frame");
            };
            // Without a time of its own a keyframe has the one it is
            // decoded at, a few frames earlier.
            let near = |at: u64| {
                let key = at / 10_000 * 10_000;
                (key.saturating_sub(120)..=key + 1).contains(&frame.position_ms)
            };
            assert!(
                near(at) || near(at + 120),
                "{rel} at {at}: keyframe {}",
                frame.position_ms
            );
        };
        // Alone, each search lands in other places.
        for at in (0..29_000).step_by(190) {
            check(&mut open(), at);
        }
        // Together, they join what the ones before them found.
        for step in [1_130, 3_310, 9_300] {
            let mut grabber = open();
            for at in (0..29_000).step_by(step) {
                check(&mut grabber, at);
            }
        }
    }
}

/// BUG-418: a frame of MPEG-PS without a time of its own is found too, and
/// it is the frame shown then.
#[test]
fn mpeg_ps_has_an_exact_frame_for_every_time() {
    let Some((ffmpeg, root)) = setup() else {
        return;
    };
    for rel in ["video/h264-long-gop.vob", "video/h264-long-gop-low.vob"] {
        if !root.join(rel).is_file() {
            skip(&format!("there is no {rel}"));
            continue;
        }
        let mut grabber = ffmpeg
            .frame_grabber(open(&root, rel), GrabOptions::default())
            .expect(rel);
        let mut before: Option<(u64, Vec<u8>)> = None;
        // To the very end: the last frames are still in the decoder when the
        // file is over.
        for at in (0..29_960).step_by(730).chain([29_900, 29_950, 30_500]) {
            let Ok(Grab::Frame(frame)) = grabber.grab_exact(at) else {
                panic!("{rel} at {at}: no exact frame");
            };
            // After a keyframe without a time they count from the one it is
            // decoded at, a few frames earlier.
            let late = frame.position_ms.saturating_sub(at.min(29_960));
            assert!(
                frame.position_ms + 1 >= at.min(29_960) && late <= 160,
                "{rel} at {at}: exact frame {}",
                frame.position_ms
            );
            // The test picture moves in every frame.
            if let Some((ms, rgb)) = before.replace((frame.position_ms, frame.rgb.clone())) {
                assert!(
                    ms == frame.position_ms || rgb != frame.rgb,
                    "{rel} at {at}: the picture of {ms} again"
                );
            }
        }
    }
}

/// BUG-408: the picture starts 1.5 s after the sound. Before it the first
/// keyframe is shown, not the second.
#[test]
fn a_late_picture_starts_with_its_first_keyframe() {
    let Some((ffmpeg, root)) = setup() else {
        return;
    };
    let rel = "video/h264-late-video.mkv";
    if !root.join(rel).is_file() {
        return skip(&format!("there is no {rel}"));
    }
    let mut grabber = ffmpeg
        .frame_grabber(open(&root, rel), GrabOptions::default())
        .expect(rel);
    let mut position = |at: u64| match grabber.grab(at, |_| false) {
        Ok(Grab::Frame(frame)) => frame.position_ms,
        other => panic!("{rel} at {at}: {other:?}"),
    };
    // From the end back: the keyframes are 2 s apart. Whether the times
    // count from the sound or from the picture is up to libavformat.
    let second = position(3_600);
    let first = second - 2_000;
    for at in [0, 500, 970, first, first + 1_900] {
        assert_eq!(position(at), first, "{rel} at {at}");
    }
    let Ok(Grab::Frame(frame)) = grabber.grab_exact(0) else {
        panic!("{rel}: no exact frame");
    };
    assert_eq!(frame.position_ms, first, "{rel}: exact frame at 0");
}

#[test]
fn generates_caches_and_reuses_previews() {
    let Some((_, root)) = setup() else { return };
    let rel = "video/h264-aac.mp4";
    let cache = tempfile::tempdir().unwrap();
    let options = TrickplayOptions {
        generation: GenerateOptions {
            interval_ms: 500,
            workers: 3,
            ..GenerateOptions::default()
        },
        ..TrickplayOptions::default()
    };
    let service = Trickplay::open(cache.path(), options.clone()).unwrap();
    let media = || Media {
        key: format!("test:{rel}"),
        source: open(&root, rel),
        sidecar: None,
        duration_ms: None,
    };
    let session = service.prepare(media());
    assert_eq!(
        session.wait(Duration::from_secs(60)),
        Status::Ready(Origin::Generated)
    );
    assert_eq!(session.interval_ms(), Some(500));
    let started = Instant::now();
    let frame = session.frame_at(1_600).unwrap();
    assert!(started.elapsed() < Duration::from_millis(100));
    assert!(frame.position_ms <= 1_600);
    assert!(jpeg::dimensions(&frame.image).is_some());
    session.release();
    assert_eq!(service.usage().files, 1);

    // A new service over the same directory serves the cache.
    let again = Trickplay::open(cache.path(), options).unwrap();
    let session = again.prepare(media());
    assert_eq!(
        session.wait(Duration::from_secs(10)),
        Status::Ready(Origin::Cache)
    );
    assert!(session.frame_at(2_900).is_some());
    session.release();
}

#[test]
fn cancellation_stops_generation() {
    let Some((ffmpeg, root)) = setup() else {
        return;
    };
    let source = open(&root, "video/hevc-main10-opus.mkv");
    let cancel = Arc::new(AtomicBool::new(true));
    let opts = GenerateOptions {
        interval_ms: 100,
        cancel: Some(Arc::clone(&cancel)),
        ..GenerateOptions::default()
    };
    // Cancelled before it starts: the first grabber refuses.
    assert!(matches!(
        generate::prepare(ffmpeg, &source, &opts),
        Err(pa_trickplay::Error::Cancelled)
    ));
    cancel.store(false, std::sync::atomic::Ordering::Relaxed);
    let live = generate::prepare(ffmpeg, &source, &opts).unwrap();
    cancel.store(true, std::sync::atomic::Ordering::Relaxed);
    assert!(matches!(
        generate::run(ffmpeg, &source, &opts, &live),
        Err(pa_trickplay::Error::Cancelled)
    ));
}
