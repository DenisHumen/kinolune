// SPDX-License-Identifier: MPL-2.0
//! BUG-084: an anime season without chapters — the opening and the ending
//! song are found by the audio the episodes share.
//!
//! Twelve 24-minute episodes, generated at test time (nothing on disk): a
//! cold open of a different length before the same 89-second opening, a
//! story of its own, the same 90-second ending and, in most episodes, a
//! preview of the next one after it. Every episode carries its own faint
//! noise over the songs, as two encodes of the same master would. Done
//! when the opening and the ending are found in at least 90 % of the
//! episodes within ±2 s.
//!
//! The episodes are WAV files served sample by sample from memory and
//! decoded by our LGPL FFmpeg. With an `ffmpeg` command on the machine,
//! [`anime_season_encoded`] also encodes a few of them to AAC in Matroska
//! with a moving test picture, so the real decoders and the picture
//! analysis take part (the command only makes the fixtures; nothing of it
//! ships).
//!
//! ```text
//! PA_FFMPEG_LIB_DIR=tools/ffmpeg/out/linux-x86_64/lib cargo nextest run -p pa-skip --test anime_season
//! ```
//!
//! Without FFmpeg the tests are skipped.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use pa_library::rusqlite::{Connection, params};
use pa_library::skip::{self, SkipKind, SkipOrigin};
use pa_probe::Ffmpeg;
use pa_skip::{AnalyzeOptions, Opener, analyze_season};
use pa_vfs::{ByteSource, LocalFs, Vfs, VfsPath};

const RATE: u32 = 8_000;
const OP_S: f64 = 89.0;
const ED_S: f64 = 90.0;
/// Allowed error of a found edge.
const TOLERANCE_MS: u64 = 2_000;

/// One episode: where its songs are, all in seconds.
#[derive(Debug, Clone, Copy)]
struct Episode {
    seed: u64,
    /// Length of the cold open before the opening.
    cold_open: f64,
    /// Length of the preview after the ending.
    preview: f64,
    duration: f64,
}

impl Episode {
    fn op(&self) -> (f64, f64) {
        (self.cold_open, self.cold_open + OP_S)
    }

    fn ed(&self) -> (f64, f64) {
        let end = self.duration - self.preview;
        (end - ED_S, end)
    }

    fn samples(&self) -> u64 {
        (self.duration * f64::from(RATE)) as u64
    }

    /// Sample `i` of the episode.
    fn sample(&self, i: u64) -> f32 {
        let t = i as f64 / f64::from(RATE);
        let (op0, op1) = self.op();
        let (ed0, ed1) = self.ed();
        // Faint noise of this encode over everything.
        let own = 0.01 * noise(self.seed ^ 0x5eed, i);
        let v = if t >= op0 && t < op1 {
            song(t - op0, 1, (i - (op0 * f64::from(RATE)) as u64) ^ 0x0b)
        } else if t >= ed0 && t < ed1 {
            song(t - ed0, 2, (i - (ed0 * f64::from(RATE)) as u64) ^ 0xed)
        } else {
            story(self.seed, t, i)
        };
        (v + own) as f32
    }
}

/// splitmix64 of `seed` and `i` as noise in [-0.5, 0.5).
fn noise(seed: u64, i: u64) -> f64 {
    let mut z = seed
        .wrapping_mul(0x9e37_79b9_7f4a_7c15)
        .wrapping_add(i.wrapping_mul(0xbf58_476d_1ce4_e5b9));
    z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    z ^= z >> 31;
    (z >> 11) as f64 / (1u64 << 53) as f64 - 0.5
}

/// A song: a melody of 0.2 s notes over a bass and a hi-hat; `which`
/// picks the opening or the ending. `k` is the sample inside the song,
/// so the hi-hat is the same in every episode.
fn song(t: f64, which: i64, k: u64) -> f64 {
    let note = (t * 5.0).floor() as i64;
    let semi = (note * note * (7 + which * 4) + note * (3 + which)).rem_euclid(19) as f64;
    let bass = ((t * 2.5).floor() as i64 * (5 + which)).rem_euclid(12) as f64;
    let tau = std::f64::consts::TAU;
    0.35 * (tau * 220.0 * 2f64.powf(semi / 12.0) * t).sin()
        + 0.2 * (tau * 110.0 * 2f64.powf(bass / 12.0) * t).sin()
        + if t.rem_euclid(0.25) < 0.04 {
            0.3 * noise(0xa11 + which as u64, k)
        } else {
            0.0
        }
}

/// The story of an episode: its own notes and noise (dialogue, effects).
fn story(seed: u64, t: f64, i: u64) -> f64 {
    let note = (t * 3.7).floor() as i64;
    let s = seed as i64;
    let semi = (note * (5 + 2 * s) + s * 3).rem_euclid(23) as f64;
    0.25 * (std::f64::consts::TAU * 140.0 * 2f64.powf(semi / 12.0) * t).sin() + 0.2 * noise(seed, i)
}

/// The season: cold opens from none to three minutes, previews of 0, 15
/// or 30 s, a few seconds of difference in length.
fn season() -> Vec<Episode> {
    const COLD: [f64; 12] = [
        0.0, 62.5, 95.0, 180.0, 12.0, 140.25, 33.0, 0.0, 75.5, 121.0, 8.75, 160.0,
    ];
    const PREVIEW: [f64; 12] = [
        30.0, 30.0, 15.0, 30.0, 0.0, 30.0, 30.0, 15.0, 30.0, 30.0, 30.0, 0.0,
    ];
    (0..12)
        .map(|i| Episode {
            seed: i as u64 + 1,
            cold_open: COLD[i],
            preview: PREVIEW[i],
            duration: 1_420.0 + (i % 4) as f64 * 3.5,
        })
        .collect()
}

const HEADER: usize = 44;

/// A mono 16-bit WAV file of an [`Episode`], made on the fly.
#[derive(Debug)]
struct WavEpisode {
    ep: Episode,
    header: [u8; HEADER],
}

impl WavEpisode {
    fn new(ep: Episode) -> Self {
        let data_len = (ep.samples() * 2) as u32;
        let mut h = Vec::with_capacity(HEADER);
        h.extend_from_slice(b"RIFF");
        h.extend_from_slice(&(36 + data_len).to_le_bytes());
        h.extend_from_slice(b"WAVEfmt ");
        h.extend_from_slice(&16u32.to_le_bytes());
        h.extend_from_slice(&1u16.to_le_bytes()); // PCM
        h.extend_from_slice(&1u16.to_le_bytes()); // mono
        h.extend_from_slice(&RATE.to_le_bytes());
        h.extend_from_slice(&(RATE * 2).to_le_bytes());
        h.extend_from_slice(&2u16.to_le_bytes());
        h.extend_from_slice(&16u16.to_le_bytes());
        h.extend_from_slice(b"data");
        h.extend_from_slice(&data_len.to_le_bytes());
        Self {
            ep,
            header: h.try_into().unwrap(),
        }
    }

    fn byte(&self, at: u64) -> u8 {
        if at < HEADER as u64 {
            return self.header[at as usize];
        }
        let k = at - HEADER as u64;
        let v = (self.ep.sample(k / 2).clamp(-1.0, 1.0) * 32_000.0) as i16;
        v.to_le_bytes()[(k % 2) as usize]
    }
}

impl ByteSource for WavEpisode {
    fn size(&self) -> u64 {
        HEADER as u64 + self.ep.samples() * 2
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let n = (self.size().saturating_sub(offset)).min(buf.len() as u64) as usize;
        let mut at = offset;
        let mut i = 0;
        while i < n {
            // Whole samples at once where aligned.
            if at >= HEADER as u64 && (at - HEADER as u64).is_multiple_of(2) && i + 1 < n {
                let v =
                    (self.ep.sample((at - HEADER as u64) / 2).clamp(-1.0, 1.0) * 32_000.0) as i16;
                buf[i..i + 2].copy_from_slice(&v.to_le_bytes());
                i += 2;
                at += 2;
            } else {
                buf[i] = self.byte(at);
                i += 1;
                at += 1;
            }
        }
        Ok(n)
    }
}

/// Serves the generated episodes by file name.
struct Memory(Vec<Episode>);

impl Opener for Memory {
    fn open(&self, _source_id: i64, path: &str) -> Result<Arc<dyn ByteSource>, String> {
        let n: usize = path
            .rsplit('E')
            .next()
            .and_then(|s| s.split('.').next())
            .and_then(|s| s.parse().ok())
            .ok_or_else(|| format!("not an episode: {path}"))?;
        let ep = *self.0.get(n - 1).ok_or("no such episode")?;
        Ok(Arc::new(WavEpisode::new(ep)))
    }
}

/// A library with one source and the season's files in one folder (no
/// match, no chapters: the folder is the season).
fn library(names: &[String], sizes: &[u64]) -> Connection {
    let conn = pa_library::open_in_memory().unwrap();
    fill(&conn, names, sizes);
    conn
}

/// Adds the source and the season's files to `conn`.
fn fill(conn: &Connection, names: &[String], sizes: &[u64]) {
    conn.execute(
        "INSERT INTO sources (id, kind, name, uri, created_at_ms) VALUES (1, 'local', 'L', 'file:///m', 0)",
        [],
    )
    .unwrap();
    for (i, (name, size)) in names.iter().zip(sizes).enumerate() {
        conn.execute(
            "INSERT INTO files (id, source_id, path, size_bytes, added_at_ms) VALUES (?1, 1, ?2, ?3, 0)",
            params![i as i64 + 1, format!("/Anime/Season 01/{name}"), *size as i64],
        )
        .unwrap();
    }
}

fn ffmpeg() -> Option<&'static Ffmpeg> {
    if std::env::var_os(pa_probe::LIB_DIR_ENV).is_none() {
        eprintln!("skipped: {} not set", pa_probe::LIB_DIR_ENV);
        return None;
    }
    Some(Ffmpeg::shared().expect("FFmpeg from PA_FFMPEG_LIB_DIR"))
}

/// Checks the stored segments of every episode; returns how many have the
/// opening and how many the ending within [`TOLERANCE_MS`].
fn check(conn: &Connection, eps: &[Episode]) -> (usize, usize) {
    let ms = |s: f64| (s * 1000.0).round() as u64;
    let (mut ops, mut eds) = (0, 0);
    for (i, ep) in eps.iter().enumerate() {
        let segs = skip::effective_segments(conn, i as i64 + 1).unwrap();
        let near = |kind: SkipKind, (a, b): (f64, f64)| {
            segs.iter().find(|s| s.kind == kind).is_some_and(|s| {
                s.start_ms.abs_diff(ms(a)) <= TOLERANCE_MS
                    && s.end_ms.abs_diff(ms(b)) <= TOLERANCE_MS
            })
        };
        let op = near(SkipKind::Intro, ep.op());
        let ed = near(SkipKind::Credits, ep.ed());
        if !op || !ed {
            eprintln!(
                "E{:02}: op {:?} ed {:?}, found {segs:?}",
                i + 1,
                ep.op(),
                ep.ed()
            );
        }
        ops += usize::from(op);
        eds += usize::from(ed);
        // Nothing else is taken for a song: no other intro or credits.
        assert!(
            segs.iter()
                .filter(|s| s.kind == SkipKind::Intro || s.kind == SkipKind::Credits)
                .all(|s| s.origin == SkipOrigin::Audio || s.origin == SkipOrigin::Video),
            "{segs:?}"
        );
    }
    (ops, eds)
}

/// At least 90 % of `n`.
fn ninety(n: usize) -> usize {
    (n * 9).div_ceil(10)
}

#[test]
fn anime_season_without_chapters() {
    let Some(ffmpeg) = ffmpeg() else { return };
    let eps = season();
    let names: Vec<String> = (1..=eps.len())
        .map(|n| format!("Show E{n:02}.mkv"))
        .collect();
    let sizes: Vec<u64> = eps.iter().map(|e| WavEpisode::new(*e).size()).collect();
    let conn = library(&names, &sizes);
    let opener = Memory(eps.clone());
    // The user starts episode 3.
    let report = analyze_season(&conn, ffmpeg, &opener, 3, &AnalyzeOptions::default()).unwrap();
    assert_eq!((report.files, report.analysed, report.failed), (12, 12, 0));
    let (ops, eds) = check(&conn, &eps);
    eprintln!("openings {ops}/12, endings {eds}/12, {report:?}");
    assert!(ops >= ninety(eps.len()), "openings found in {ops} of 12");
    assert!(eds >= ninety(eps.len()), "endings found in {eds} of 12");
    // Stored analyses: nothing is read again, the same is found.
    let again = analyze_season(&conn, ffmpeg, &opener, 1, &AnalyzeOptions::default()).unwrap();
    assert_eq!(again.analysed, 0);
    assert_eq!(check(&conn, &eps), (ops, eds));
}

#[test]
fn first_batch_gives_the_watched_episode_its_opening() {
    let Some(ffmpeg) = ffmpeg() else { return };
    // Only the first four files nearest to episode 6 can be read: the
    // others are away (a sleeping NAS). Episode 6 still gets its songs.
    struct Some4(Memory);
    impl Opener for Some4 {
        fn open(&self, source_id: i64, path: &str) -> Result<Arc<dyn ByteSource>, String> {
            let near = ["E05.", "E06.", "E07.", "E08."];
            if near.iter().any(|n| path.contains(n)) {
                self.0.open(source_id, path)
            } else {
                Err("away".into())
            }
        }
    }
    let eps = season();
    let names: Vec<String> = (1..=eps.len())
        .map(|n| format!("Show E{n:02}.mkv"))
        .collect();
    let sizes: Vec<u64> = eps.iter().map(|e| WavEpisode::new(*e).size()).collect();
    let conn = library(&names, &sizes);
    let report = analyze_season(
        &conn,
        ffmpeg,
        &Some4(Memory(eps.clone())),
        6,
        &AnalyzeOptions::default(),
    )
    .unwrap();
    assert_eq!((report.analysed, report.failed), (4, 8));
    let segs = skip::effective_segments(&conn, 6).unwrap();
    let op = segs.iter().find(|s| s.kind == SkipKind::Intro).unwrap();
    assert!(op.start_ms.abs_diff((eps[5].op().0 * 1000.0) as u64) <= TOLERANCE_MS);
    let ed = segs.iter().find(|s| s.kind == SkipKind::Credits).unwrap();
    assert!(ed.start_ms.abs_diff((eps[5].ed().0 * 1000.0) as u64) <= TOLERANCE_MS);
}

#[test]
fn segments_are_stored_before_the_rest_of_the_season_is_read() {
    let Some(ffmpeg) = ffmpeg() else { return };
    // The user starts episode 6. When the fifth file is opened, a second
    // connection to the same library (the player asking every 15 s) must
    // already see episode 6's opening and ending: they come from the first
    // four files, not after the whole season was read.
    struct Watching {
        eps: Memory,
        db: PathBuf,
        opened: std::sync::atomic::AtomicUsize,
        seen: std::sync::Mutex<Option<Vec<skip::SkipSegment>>>,
    }
    impl Opener for Watching {
        fn open(&self, source_id: i64, path: &str) -> Result<Arc<dyn ByteSource>, String> {
            let n = self
                .opened
                .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            if n == pa_skip::FIRST_BATCH {
                let player = pa_library::open(&self.db).unwrap();
                *self.seen.lock().unwrap() = Some(skip::effective_segments(&player, 6).unwrap());
            }
            self.eps.open(source_id, path)
        }
    }
    let eps = season();
    let names: Vec<String> = (1..=eps.len())
        .map(|n| format!("Show E{n:02}.mkv"))
        .collect();
    let sizes: Vec<u64> = eps.iter().map(|e| WavEpisode::new(*e).size()).collect();
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let conn = pa_library::open(&db).unwrap();
    fill(&conn, &names, &sizes);
    let opener = Watching {
        eps: Memory(eps.clone()),
        db,
        opened: std::sync::atomic::AtomicUsize::new(0),
        seen: std::sync::Mutex::new(None),
    };
    let report = analyze_season(&conn, ffmpeg, &opener, 6, &AnalyzeOptions::default()).unwrap();
    assert_eq!((report.analysed, report.failed), (12, 0));
    let seen = opener
        .seen
        .lock()
        .unwrap()
        .take()
        .expect("a fifth file was opened");
    let ms = |s: f64| (s * 1000.0) as u64;
    let op = seen
        .iter()
        .find(|s| s.kind == SkipKind::Intro)
        .expect("opening stored after the first batch");
    assert!(
        op.start_ms.abs_diff(ms(eps[5].op().0)) <= TOLERANCE_MS,
        "{seen:?}"
    );
    let ed = seen
        .iter()
        .find(|s| s.kind == SkipKind::Credits)
        .expect("ending stored after the first batch");
    assert!(
        ed.start_ms.abs_diff(ms(eps[5].ed().0)) <= TOLERANCE_MS,
        "{seen:?}"
    );
}

/// BUG-750: a season that has to give way to a film stops without marking
/// its files as unreadable, and is finished by the next run.
#[test]
fn a_season_gives_way_and_goes_on_later() {
    struct Away(Memory, AtomicUsize);
    impl Opener for Away {
        fn open(&self, source_id: i64, path: &str) -> Result<Arc<dyn ByteSource>, String> {
            self.1.fetch_add(1, Ordering::SeqCst);
            self.0.open(source_id, path)
        }
        fn may_read(&self, _source_id: i64) -> bool {
            self.1.load(Ordering::SeqCst) < 3
        }
    }
    let Some(ffmpeg) = ffmpeg() else { return };
    let eps = season();
    let names: Vec<String> = (1..=eps.len())
        .map(|n| format!("Show E{n:02}.mkv"))
        .collect();
    let sizes: Vec<u64> = eps.iter().map(|e| WavEpisode::new(*e).size()).collect();
    let conn = library(&names, &sizes);
    let away = Away(Memory(eps), AtomicUsize::new(0));
    let stopped = analyze_season(&conn, ffmpeg, &away, 6, &AnalyzeOptions::default());
    assert!(matches!(stopped, Err(pa_skip::Error::Cancelled)));
    let report = analyze_season(&conn, ffmpeg, &away.0, 6, &AnalyzeOptions::default()).unwrap();
    assert_eq!((report.analysed, report.failed), (names.len() - 3, 0));
}

/// Writes the episode as a WAV file.
fn write_wav(path: &Path, ep: Episode) {
    let src = WavEpisode::new(ep);
    let mut buf = vec![0u8; src.size() as usize];
    src.read_at(0, &mut buf).unwrap();
    std::fs::write(path, buf).unwrap();
}

struct Dir(PathBuf);

impl Opener for Dir {
    fn open(&self, _source_id: i64, path: &str) -> Result<Arc<dyn ByteSource>, String> {
        let vfs = LocalFs::new(&self.0).map_err(|e| e.to_string())?;
        let path = VfsPath::parse(path).map_err(|e| e.to_string())?;
        vfs.open(&path).map(Arc::from).map_err(|e| e.to_string())
    }
}

#[test]
fn anime_season_encoded() {
    let Some(ffmpeg) = ffmpeg() else { return };
    if Command::new("ffmpeg").arg("-version").output().is_err() {
        eprintln!("skipped: no ffmpeg command to encode the fixtures");
        return;
    }
    // Six episodes are enough here: the codec and the picture are tested,
    // the matching across a whole season above.
    let eps: Vec<Episode> = season().into_iter().take(6).collect();
    let dir = tempfile::tempdir().unwrap();
    let folder = dir.path().join("Anime").join("Season 01");
    std::fs::create_dir_all(&folder).unwrap();
    let mut names = Vec::new();
    let mut sizes = Vec::new();
    for (i, ep) in eps.iter().enumerate() {
        let wav = dir.path().join(format!("e{i}.wav"));
        write_wav(&wav, *ep);
        let name = format!("Show E{:02}.mkv", i + 1);
        let out = folder.join(&name);
        let status = Command::new("ffmpeg")
            .args(["-v", "error", "-y", "-f", "lavfi", "-i"])
            .arg(format!(
                "testsrc2=size=96x54:rate=2:duration={}",
                ep.duration
            ))
            .arg("-i")
            .arg(&wav)
            .args([
                "-map",
                "0:v",
                "-map",
                "1:a",
                "-c:v",
                "mpeg4",
                "-g",
                "4",
                "-q:v",
                "8",
                "-c:a",
                "aac",
                "-b:a",
                "48k",
                "-shortest",
            ])
            .arg(&out)
            .status()
            .unwrap();
        assert!(status.success(), "ffmpeg failed for {name}");
        std::fs::remove_file(&wav).unwrap();
        sizes.push(std::fs::metadata(&out).unwrap().len());
        names.push(name);
    }
    let conn = library(&names, &sizes);
    let report = analyze_season(
        &conn,
        ffmpeg,
        &Dir(dir.path().to_path_buf()),
        1,
        &AnalyzeOptions::default(),
    )
    .unwrap();
    assert_eq!((report.analysed, report.failed), (6, 0), "{report:?}");
    let (ops, eds) = check(&conn, &eps);
    eprintln!("encoded: openings {ops}/6, endings {eds}/6");
    assert!(ops >= ninety(eps.len()), "openings found in {ops} of 6");
    assert!(eds >= ninety(eps.len()), "endings found in {eds} of 6");
}
