// SPDX-License-Identifier: MPL-2.0
//! Music recognised by sound (MUS-017) end to end on recorded AcoustID
//! answers (`fixtures/acoustid/folders.jsonl`, synthetic: made-up MBIDs,
//! generated in the shape of `/v2/lookup?meta=recordings+releases+tracks`).
//!
//! Done-when of MUS-017: a folder of untagged tracks becomes the right
//! album with track numbers; without consent nothing is sent.

use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use pa_catalog::Catalog;
use pa_catalog::music_sound::{SoundOptions, SoundPrint, SoundPrinter};
use pa_catalog::pa_metadata::acoustid::{AcoustIdClient, AcoustIdConfig};
use pa_catalog::pa_metadata::cache::MemoryCache;
use pa_catalog::pa_metadata::clock::ManualClock;
use pa_catalog::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_catalog::pa_metadata::key::Keys;
use pa_catalog::pa_metadata::rate::RateLimit;
use pa_catalog::pa_metadata::replay::ReplayTransport;
use pa_library::music::{self, AudioInfo, TrackTags};
use pa_library::rusqlite::{Connection, params};
use pa_scanner::CancelToken;
use pa_vfs::Vfs;

const KEY: &str = "test-app-key";

/// Made-up MBID of the cassette generator: entity `kind`, number `n`.
fn uid(kind: u32, n: u64) -> String {
    format!("{:08x}-0000-4000-8000-{n:012x}", 0x6000_0000 + kind)
}

/// The recorded answers. The cassette holds no key: this transport checks
/// that the key was sent and takes it out before looking the request up.
struct Recorded {
    replay: ReplayTransport,
    sent: AtomicUsize,
}

impl Recorded {
    fn new() -> Self {
        let text = std::fs::read_to_string(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/tests/fixtures/acoustid/folders.jsonl"
        ))
        .unwrap();
        Self {
            replay: ReplayTransport::from_jsonl(&text).unwrap(),
            sent: AtomicUsize::new(0),
        }
    }
}

impl HttpTransport for Recorded {
    fn get(&self, request: &HttpRequest) -> Result<HttpResponse, TransportError> {
        self.sent.fetch_add(1, Ordering::SeqCst);
        let mut request = request.clone();
        let before = request.query.len();
        request.query.retain(|(k, v)| !(k == "client" && v == KEY));
        assert_eq!(request.query.len() + 1, before, "the key goes as client=");
        self.replay.get(&request)
    }

    fn post_json(&self, _r: &HttpRequest, _b: &str) -> Result<HttpResponse, TransportError> {
        unreachable!("AcoustID lookups are GETs")
    }
}

/// Fingerprints from the file name: `/Inbox/Rips/c.mp3` → `AQADtFC`.
#[derive(Default)]
struct FakePrinter {
    calls: Mutex<Vec<String>>,
    durations: HashMap<String, u64>,
}

impl SoundPrinter for FakePrinter {
    fn fingerprint(&self, _vfs: Arc<dyn Vfs>, path: &str) -> Result<SoundPrint, String> {
        self.calls.lock().unwrap().push(path.to_owned());
        let stem = path
            .rsplit('/')
            .next()
            .and_then(|n| n.split('.').next())
            .unwrap();
        if stem == "broken" {
            return Err("cannot decode".into());
        }
        Ok(SoundPrint {
            fingerprint: format!("AQADtF{}", stem.to_uppercase()),
            duration_ms: self.durations[path],
        })
    }
}

struct World {
    _dir: tempfile::TempDir,
    cat: Catalog,
    db: Connection,
    printer: FakePrinter,
}

/// A library with the untagged rips, a mixed folder and one well-tagged
/// album that must not be touched.
fn world() -> World {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("music");
    std::fs::create_dir_all(&root).unwrap();
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    let source = cat
        .add_source(None, "local", "Music", root.to_str().unwrap(), None)
        .unwrap()
        .id;
    let db = Connection::open(dir.path().join("library.db")).unwrap();

    let mut printer = FakePrinter::default();
    // (path, duration, tags). Rips: no tags at all (title = file name);
    // their order by name is not the album order.
    let mut files: Vec<(String, u64, TrackTags)> = Vec::new();
    for (letter, pos) in [("a", 2), ("b", 4), ("c", 1), ("d", 5), ("e", 3)] {
        files.push((
            format!("/Inbox/Rips/{letter}.mp3"),
            (180 + pos) * 1000 - 300,
            TrackTags::default(),
        ));
    }
    // One rip has junk tags instead of none.
    files[1].2 = TrackTags {
        title: Some("Track 04".into()),
        artists: vec!["Unknown Artist".into()],
        album: Some("Unknown Album".into()),
        ..TrackTags::default()
    };
    files.push((
        "/Inbox/Mixed/single.flac".into(),
        200_400,
        TrackTags::default(),
    ));
    files.push((
        "/Inbox/Mixed/weak.flac".into(),
        239_100,
        TrackTags::default(),
    ));
    files.push((
        "/Inbox/Mixed/none.flac".into(),
        94_500,
        TrackTags::default(),
    ));
    files.push((
        "/Inbox/Mixed/broken.flac".into(),
        100_000,
        TrackTags::default(),
    ));
    for n in 1..=3 {
        files.push((
            format!("/Tagged/Album/{n:02}.flac"),
            200_000,
            TrackTags {
                title: Some(format!("Real song {n}")),
                artists: vec!["Real Band".into()],
                album_artists: vec!["Real Band".into()],
                album: Some("Real Album".into()),
                track_number: Some(n),
                ..TrackTags::default()
            },
        ));
    }
    let mut albums = Vec::new();
    for (i, (path, duration, mut tags)) in files.into_iter().enumerate() {
        let file_id = i64::try_from(i).unwrap() + 1;
        db.execute(
            "INSERT INTO files (id, source_id, path, size_bytes, mtime_ms, added_at_ms)
             VALUES (?1, ?2, ?3, 1000, 5, 0)",
            params![file_id, source, path],
        )
        .unwrap();
        tags.audio = AudioInfo {
            codec: Some("mp3".into()),
            duration_ms: Some(duration),
            ..AudioInfo::default()
        };
        printer.durations.insert(path.clone(), duration);
        let file = music::stale_files(&db, source)
            .unwrap()
            .into_iter()
            .find(|f| f.path == path)
            .unwrap();
        albums.extend(music::put_track(&db, &file, &tags, 1).unwrap().album_id);
    }
    albums.sort_unstable();
    albums.dedup();
    for a in albums {
        music::refresh_album(&db, a, 1).unwrap();
    }
    World {
        _dir: dir,
        cat,
        db,
        printer,
    }
}

fn client(keys: Keys, transport: Arc<dyn HttpTransport>) -> AcoustIdClient {
    AcoustIdClient::new(
        AcoustIdConfig {
            // The manual clock does not move: no waiting in tests.
            rate_limit: RateLimit {
                burst: 1000,
                per_second: 1000.0,
            },
            ..AcoustIdConfig::default()
        },
        keys,
        transport,
        Arc::new(MemoryCache::default()),
        Arc::new(ManualClock::at_unix(1_800_000_000)),
    )
}

fn consent() -> SoundOptions {
    SoundOptions {
        consent: true,
        ..SoundOptions::default()
    }
}

/// `path` → (title, track number, album title, album artist, recording,
/// album release MBID).
type Row = (
    String,
    Option<i64>,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<String>,
);

fn tracks(db: &Connection) -> HashMap<String, Row> {
    let mut stmt = db
        .prepare(
            "SELECT f.path, t.title, t.track_number, a.title,
                    (SELECT ar.name FROM music_album_artists x JOIN music_artists ar ON ar.id = x.artist_id
                     WHERE x.album_id = a.id ORDER BY x.position LIMIT 1),
                    t.recording_mbid, a.release_mbid
             FROM music_tracks t JOIN files f ON f.id = t.file_id
             LEFT JOIN music_albums a ON a.id = t.album_id",
        )
        .unwrap();
    stmt.query_map([], |r| {
        Ok((
            r.get(0)?,
            (
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
                r.get(6)?,
            ),
        ))
    })
    .unwrap()
    .collect::<Result<_, _>>()
    .unwrap()
}

#[test]
fn untagged_folder_becomes_the_album_with_track_numbers() {
    let w = world();
    let transport = Arc::new(Recorded::new());
    let client = client(Keys::none().with_project_key(Some(KEY)), transport.clone());
    let mut progress = Vec::new();
    let report = w
        .cat
        .recognize_music_by_sound(
            &client,
            &w.printer,
            &consent(),
            &CancelToken::new(),
            &mut |d, t| progress.push((d, t)),
        )
        .unwrap();
    assert!(!report.stopped, "{report:?}");
    assert_eq!((report.files, report.folders), (9, 2), "{report:?}");
    assert_eq!(report.fingerprinted, 8, "{report:?}");
    assert_eq!(
        (
            report.album_tracks,
            report.track_only,
            report.review,
            report.not_found,
            report.failed
        ),
        (5, 1, 1, 1, 1),
        "{report:?}"
    );
    assert_eq!(progress.last(), Some(&(9, 9)));
    // The well-tagged album was never read.
    assert!(
        w.printer
            .calls
            .lock()
            .unwrap()
            .iter()
            .all(|p| p.starts_with("/Inbox/"))
    );

    let got = tracks(&w.db);
    let album_release = Some(uid(2, 1));
    for (letter, pos, title) in [
        ("c", 1, "Ветер"),
        ("a", 2, "Glass Harbor"),
        ("e", 3, "Lumen"),
        ("b", 4, "Тихий дом"),
        ("d", 5, "Река"),
    ] {
        let row = &got[&format!("/Inbox/Rips/{letter}.mp3")];
        assert_eq!(
            row,
            &(
                title.to_owned(),
                Some(pos),
                Some("Северный ветер".to_owned()),
                Some("Синтетика".to_owned()),
                Some(uid(1, pos as u64)),
                album_release.clone()
            ),
            "{letter}"
        );
    }
    // One album, not the deluxe edition and not the compilation that also
    // has two of its songs.
    let albums: i64 =
        w.db.query_row(
            "SELECT count(DISTINCT t.album_id) FROM music_tracks t JOIN files f ON f.id = t.file_id
             WHERE f.path LIKE '/Inbox/Rips/%'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(albums, 1);
    let year: Option<i64> =
        w.db.query_row(
            "SELECT year FROM music_albums WHERE release_mbid = ?1",
            [uid(2, 1)],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(year, Some(2001));
    // The junk tags are gone.
    let unknown: i64 =
        w.db.query_row(
            "SELECT count(*) FROM music_artists WHERE name = 'Unknown Artist'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(unknown, 0);

    // Mixed folder: no album wins; the strong single gets its title and
    // artist, the weak guess waits for the user.
    let single = &got["/Inbox/Mixed/single.flac"];
    assert_eq!(
        (single.0.as_str(), single.1, single.4.clone()),
        ("Paper Moth", None, Some(uid(1, 20)))
    );
    assert_eq!(got["/Inbox/Mixed/weak.flac"].4, None);
    let review = w.cat.music_sound_review().unwrap();
    assert_eq!(review.len(), 1);
    assert_eq!(review[0].path, "/Inbox/Mixed/weak.flac");
    assert_eq!(review[0].suggestion.title, "Static");
    // The tagged album is as it was.
    assert_eq!(got["/Tagged/Album/02.flac"].0, "Real song 2");
    assert_eq!(got["/Tagged/Album/02.flac"].4, None);

    // A second run asks nothing again: every file is decided.
    let sent = transport.sent.load(Ordering::SeqCst);
    let again = w
        .cat
        .recognize_music_by_sound(
            &client,
            &w.printer,
            &consent(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    assert_eq!((again.files, again.fingerprinted), (0, 0), "{again:?}");
    assert_eq!(transport.sent.load(Ordering::SeqCst), sent);

    // The user accepts the suggestion under review.
    assert!(w.cat.accept_music_sound(review[0].file_id).unwrap());
    let weak = &tracks(&w.db)["/Inbox/Mixed/weak.flac"];
    assert_eq!(
        (weak.0.as_str(), weak.1, weak.2.as_deref()),
        ("Static", Some(6), Some("Static Ember"))
    );
    assert!(w.cat.music_sound_review().unwrap().is_empty());
}

#[test]
fn without_consent_or_key_nothing_is_read_or_sent() {
    let w = world();
    let transport = Arc::new(Recorded::new());
    let with_key = client(Keys::none().with_project_key(Some(KEY)), transport.clone());
    let report = w
        .cat
        .recognize_music_by_sound(
            &with_key,
            &w.printer,
            &SoundOptions::default(),
            &CancelToken::new(),
            &mut |_, _| panic!("no progress without consent"),
        )
        .unwrap();
    assert_eq!(report, Default::default());

    let no_key = client(Keys::none(), transport.clone());
    let report = w
        .cat
        .recognize_music_by_sound(
            &no_key,
            &w.printer,
            &consent(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    assert_eq!(report.files, 0);
    assert!(report.error.is_some());

    assert!(w.printer.calls.lock().unwrap().is_empty());
    assert_eq!(transport.sent.load(Ordering::SeqCst), 0);
    let rows: i64 =
        w.db.query_row("SELECT count(*) FROM music_sound_matches", [], |r| r.get(0))
            .unwrap();
    assert_eq!(rows, 0);
}

#[test]
fn dismissed_suggestions_stay_dismissed_until_the_file_changes() {
    let w = world();
    let transport = Arc::new(Recorded::new());
    let client = client(Keys::none().with_project_key(Some(KEY)), transport);
    let run = || {
        w.cat
            .recognize_music_by_sound(
                &client,
                &w.printer,
                &consent(),
                &CancelToken::new(),
                &mut |_, _| {},
            )
            .unwrap()
    };
    run();
    let review = w.cat.music_sound_review().unwrap();
    assert!(w.cat.dismiss_music_sound(review[0].file_id).unwrap());
    assert!(w.cat.music_sound_review().unwrap().is_empty());
    assert_eq!(run().files, 0);

    // The file changes: it is fingerprinted again.
    w.db.execute(
        "UPDATE files SET size_bytes = 2000 WHERE id = ?1",
        [review[0].file_id],
    )
    .unwrap();
    w.db.execute(
        "UPDATE music_tracks SET tagged_size_bytes = 2000 WHERE file_id = ?1",
        [review[0].file_id],
    )
    .unwrap();
    let again = run();
    assert_eq!((again.fingerprinted, again.review), (1, 1), "{again:?}");
}

/// The live printer on a generated WAV file, decoded by our LGPL FFmpeg:
/// a Chromaprint fingerprint in the compressed form AcoustID takes, as long
/// as the one computed straight from the samples.
///
/// ```text
/// PA_FFMPEG_LIB_DIR=tools/ffmpeg/out/linux-x86_64/lib cargo test -p pa-catalog --test music_sound
/// ```
///
/// Without FFmpeg the test is skipped, or fails with
/// `PA_TEST_REQUIRE_LIBS=1` (CI: real-libs.yml).
#[test]
fn chromaprint_of_a_wav_file() {
    use base64::Engine as _;
    use pa_catalog::music_sound::{ChromaprintPrinter, FINGERPRINT_SECONDS};
    use rusty_chromaprint::{Configuration, Fingerprinter};

    if std::env::var_os(pa_probe::LIB_DIR_ENV).is_none() {
        assert!(
            std::env::var_os("PA_TEST_REQUIRE_LIBS").is_none(),
            "required, but {} is not set",
            pa_probe::LIB_DIR_ENV
        );
        eprintln!("skipped: {} not set", pa_probe::LIB_DIR_ENV);
        return;
    }
    const RATE: u32 = 44_100;
    const SECONDS: u32 = 150;
    // A melody of 0.25 s notes over a bass line.
    let samples: Vec<i16> = (0..RATE * SECONDS)
        .map(|i| {
            let t = i as f32 / RATE as f32;
            let note = (t * 4.0).floor() as i64;
            let semi = (note * note * 5 + note * 3).rem_euclid(17) as f32;
            let tau = std::f32::consts::TAU;
            let v = 0.4 * (tau * 262.0 * 2f32.powf(semi / 12.0) * t).sin()
                + 0.2 * (tau * 65.0 * 2f32.powf(((note / 8) % 5) as f32 / 12.0) * t).sin();
            (v * 30_000.0) as i16
        })
        .collect();
    let dir = tempfile::tempdir().unwrap();
    let data_len = (samples.len() * 4) as u32;
    let mut wav = Vec::with_capacity(44 + data_len as usize);
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&(36 + data_len).to_le_bytes());
    wav.extend_from_slice(b"WAVEfmt ");
    wav.extend_from_slice(&16u32.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&2u16.to_le_bytes());
    wav.extend_from_slice(&RATE.to_le_bytes());
    wav.extend_from_slice(&(RATE * 4).to_le_bytes());
    wav.extend_from_slice(&4u16.to_le_bytes());
    wav.extend_from_slice(&16u16.to_le_bytes());
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&data_len.to_le_bytes());
    for s in &samples {
        wav.extend_from_slice(&s.to_le_bytes());
        wav.extend_from_slice(&s.to_le_bytes());
    }
    std::fs::write(dir.path().join("song.wav"), wav).unwrap();
    let vfs: Arc<dyn Vfs> = Arc::new(pa_vfs::LocalFs::new(dir.path()).unwrap());

    let print = ChromaprintPrinter
        .fingerprint(vfs.clone(), "/song.wav")
        .unwrap();
    assert!(
        (149_900..=150_100).contains(&print.duration_ms),
        "{print:?}"
    );
    let packed = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(&print.fingerprint)
        .unwrap();
    // Header: algorithm 1 (`TEST2`, fpcalc's default), then the item count.
    assert_eq!(packed[0], 1);
    let items =
        (usize::from(packed[1]) << 16) | (usize::from(packed[2]) << 8) | usize::from(packed[3]);

    let config = Configuration::preset_test2();
    let mut direct = Fingerprinter::new(&config);
    direct.start(RATE, 1).unwrap();
    direct.consume(&samples[..(RATE as u64 * FINGERPRINT_SECONDS) as usize]);
    direct.finish();
    let want = direct.fingerprint().len();
    assert!(want > 900, "{want}");
    assert!(
        items.abs_diff(want) <= 2,
        "{items} items, {want} straight from the samples"
    );
    // Deterministic.
    assert_eq!(
        ChromaprintPrinter.fingerprint(vfs, "/song.wav").unwrap(),
        print
    );
}
