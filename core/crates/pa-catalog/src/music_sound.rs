// SPDX-License-Identifier: MPL-2.0
//! Music recognised by sound (MUS-017, ADR-0208): tracks without tags, or
//! with junk tags («Track 01», «Unknown Artist»), get their title, artists,
//! album and track number from an audio fingerprint.
//!
//! **Only with the user's consent** ([`SoundOptions::consent`], off by
//! default; the app's «Распознавать музыку по звуку» switch): fingerprints
//! of the user's files go to AcoustID, an outside service. Without it
//! [`Catalog::recognize_music_by_sound`] returns at once: no file is read,
//! nothing is sent. Without an AcoustID key (the build's project key or
//! the user's own) nothing is read either.
//!
//! Per run:
//! 1. **Which tracks** ([`needs_sound`]): present audio files (not
//!    audiobooks) without a MusicBrainz recording id whose tags could not
//!    be read, or that have no artist, or whose title or album is a
//!    placeholder or just the file name. A file already decided keeps its
//!    decision until it changes (size or mtime).
//! 2. **Fingerprint** ([`SoundPrinter`]): the first two minutes are decoded
//!    to mono by the LGPL FFmpeg that `pa-probe` loads at run time and fed
//!    to Chromaprint — the pure-Rust port `rusty-chromaprint` (MIT), the
//!    same algorithm and compressed format as `fpcalc`. No GPL and no
//!    linked LGPL code. The fingerprint is kept, so a retry needs no
//!    decoding.
//! 3. **Lookup**: `/v2/lookup` of AcoustID ([`pa_metadata::acoustid`],
//!    three requests per second) gives recordings, their releases and the
//!    track positions on every medium.
//! 4. **Folder decision** ([`decide_folder`]): the files of one album
//!    folder (`CD1`, `Disc 2` subfolders included) are decided together.
//!    Every release any file was found on is scored: each file's best
//!    position on it (two files never share one), the sum of their
//!    AcoustID scores over the number of files. The release that places
//!    the most files wins (ties: higher sum, the track count closest to the
//!    folder's, then the earliest date) — so the album, not a compilation
//!    that also has two of its songs. With a confidence of at least
//!    [`SoundOptions::accept`] its files become that album with disc and
//!    track numbers from the release.
//! 5. A file left out of the album (or every file when no album wins) still
//!    gets its title and artists when its own best score is at least
//!    [`SoundOptions::track_accept`]; the album then stays as it was.
//!    Anything weaker goes **to review** ([`Catalog::music_sound_review`]):
//!    the suggestion is kept and nothing is written until the user accepts
//!    it ([`Catalog::accept_music_sound`]) or dismisses it.
//!
//! A match is written to the library rows (`music_tracks` and its album),
//! never to the file. The release MBID it carries lets the next
//! [`Catalog::fetch_music_metadata`] (META-021) fetch the album's
//! metadata and cover by MBID.

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;

use pa_library::music::{self, TrackFile, TrackTags, VARIOUS_ARTISTS, album_folder, fold};
use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_metadata::acoustid::{self, AcoustIdClient, AcoustIdError, LookupResult, Recording};
use pa_metadata::fetch::FetchError;
use pa_metadata::musicbrainz::mbid;
use pa_scanner::CancelToken;
use pa_vfs::Vfs;
use serde::{Deserialize, Serialize};

use crate::{Catalog, Error, now_ms};

/// Seconds of audio fingerprinted, as `fpcalc` does by default.
pub const FINGERPRINT_SECONDS: u64 = 120;

/// Lookups that fail in a row before a run stops (offline).
const MAX_FAILURES_IN_A_ROW: usize = 5;

/// How a run goes.
#[derive(Debug, Clone)]
pub struct SoundOptions {
    /// The user turned «Распознавать музыку по звуку» on. `false` (the
    /// default): nothing is read and nothing is sent.
    pub consent: bool,
    /// Lowest folder confidence that makes the files an album.
    pub accept: f64,
    /// Lowest own score that gives a file its title and artists without
    /// an album.
    pub track_accept: f64,
    /// AcoustID results below this score are ignored.
    pub min_score: f64,
    /// Files fingerprinted per run at most.
    pub max_files: usize,
    /// Failed files are tried again after this long.
    pub retry_failed_after_ms: i64,
}

impl Default for SoundOptions {
    fn default() -> Self {
        Self {
            consent: false,
            accept: 0.8,
            track_accept: 0.9,
            min_score: 0.5,
            max_files: 2000,
            retry_failed_after_ms: 24 * 3600 * 1000,
        }
    }
}

/// Result of [`Catalog::recognize_music_by_sound`].
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SoundReport {
    /// Files that needed recognition.
    pub files: usize,
    /// Album folders they are in.
    pub folders: usize,
    /// Files decoded and fingerprinted this run.
    pub fingerprinted: usize,
    /// AcoustID lookups sent (cached answers included).
    pub lookups: usize,
    /// Files that became tracks of a recognised album.
    pub album_tracks: usize,
    /// Files that got only their title and artists.
    pub track_only: usize,
    /// Files waiting for the user.
    pub review: usize,
    /// Files AcoustID does not know.
    pub not_found: usize,
    /// Files that could not be decoded or looked up.
    pub failed: usize,
    /// The run was cancelled or stopped early.
    pub stopped: bool,
    /// Why nothing ran or the run stopped (no consent is not an error).
    pub error: Option<String>,
}

/// A fingerprint ready for AcoustID.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SoundPrint {
    /// Compressed Chromaprint fingerprint, URL-safe base64.
    pub fingerprint: String,
    /// Duration of the whole file.
    pub duration_ms: u64,
}

/// Fingerprints audio files (the live one is [`ChromaprintPrinter`]; tests
/// give their own).
pub trait SoundPrinter: Send + Sync {
    /// Fingerprints `path` (relative to the source root) of a source.
    ///
    /// # Errors
    ///
    /// A message when the file cannot be opened or decoded.
    fn fingerprint(&self, vfs: Arc<dyn Vfs>, path: &str) -> Result<SoundPrint, String>;
}

/// Chromaprint (`rusty-chromaprint`, the default algorithm of `fpcalc`)
/// over audio decoded by the LGPL FFmpeg of `pa-probe`.
#[derive(Debug, Clone, Copy, Default)]
pub struct ChromaprintPrinter;

impl SoundPrinter for ChromaprintPrinter {
    fn fingerprint(&self, vfs: Arc<dyn Vfs>, path: &str) -> Result<SoundPrint, String> {
        use base64::Engine as _;
        use rusty_chromaprint::{Configuration, FingerprintCompressor, Fingerprinter};

        let ffmpeg = pa_probe::Ffmpeg::shared().map_err(|e| e.to_string())?;
        let path = pa_vfs::VfsPath::parse(path).map_err(|e| e.to_string())?;
        let file = crate::connect::open_media(vfs.as_ref(), &path).map_err(|e| e.to_string())?;
        let mut reader = ffmpeg
            .audio_reader(Arc::from(file), pa_probe::AudioOptions::default())
            .map_err(|e| e.to_string())?;
        let duration_ms = reader
            .duration_ms()
            .filter(|d| *d > 0)
            .ok_or_else(|| "unknown duration".to_owned())?;
        let config = Configuration::preset_test2();
        let mut printer = Fingerprinter::new(&config);
        let mut started: Option<u32> = None;
        let mut failed: Option<String> = None;
        let mut pcm: Vec<i16> = Vec::new();
        reader
            .decode_mono(0, FINGERPRINT_SECONDS * 1000, &mut |rate, _at, samples| {
                match started {
                    None => match printer.start(rate, 1) {
                        Ok(()) => started = Some(rate),
                        Err(e) => {
                            failed.get_or_insert_with(|| format!("{e:?}"));
                            return;
                        }
                    },
                    // The stream changed its rate: what came so far is enough.
                    Some(r) if r != rate => return,
                    Some(_) => {}
                }
                pcm.clear();
                pcm.extend(samples.iter().map(|s| {
                    // Saturating float → i16 conversion.
                    (s.clamp(-1.0, 1.0) * f32::from(i16::MAX)) as i16
                }));
                printer.consume(&pcm);
            })
            .map_err(|e| e.to_string())?;
        if let Some(e) = failed {
            return Err(e);
        }
        if started.is_none() {
            return Err("no audio decoded".to_owned());
        }
        printer.finish();
        let raw = printer.fingerprint();
        if raw.is_empty() {
            return Err("audio too short to fingerprint".to_owned());
        }
        let packed = FingerprintCompressor::from(&config).compress(raw);
        Ok(SoundPrint {
            fingerprint: base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(packed),
            duration_ms,
        })
    }
}

/// What a decision writes to a track.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SoundSuggestion {
    pub title: String,
    pub artists: Vec<String>,
    pub recording_mbid: String,
    /// The recording's single artist, if it has one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub artist_mbid: Option<String>,
    /// Album fields: all `None` for a title-and-artist-only match.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub album: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub album_artists: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub release_mbid: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub disc: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub discs: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub track: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tracks: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub year: Option<u16>,
}

/// What became of one file of a folder.
#[derive(Debug, Clone, PartialEq)]
pub enum FileDecision {
    /// A track of the folder's album.
    Album(SoundSuggestion),
    /// Title and artists only.
    TrackOnly(SoundSuggestion),
    /// Waits for the user.
    Review(SoundSuggestion),
    /// AcoustID knows nothing (or nothing above the minimum score).
    NotFound,
}

/// The decision over one folder.
#[derive(Debug, Clone, PartialEq)]
pub struct FolderDecision {
    /// Per file, in the order given.
    pub files: Vec<FileDecision>,
    /// Confidence of the album (0 without one).
    pub confidence: f64,
    /// The release that won, if its confidence was high enough.
    pub release_mbid: Option<String>,
}

/// One position of a file on a release.
#[derive(Debug, Clone, Copy)]
struct Placement<'a> {
    score: f64,
    recording: &'a Recording,
    release: &'a acoustid::Release,
    disc: u32,
    track: &'a acoustid::Track,
    tracks_on_disc: u32,
}

fn placements<'a>(results: &'a [LookupResult], min_score: f64) -> Vec<Placement<'a>> {
    let mut out = Vec::new();
    for r in results.iter().filter(|r| r.score >= min_score) {
        for recording in &r.recordings {
            if mbid(&recording.id).is_none() {
                continue;
            }
            for release in &recording.releases {
                if mbid(&release.id).is_none() {
                    continue;
                }
                for medium in &release.mediums {
                    for track in medium.tracks.iter().filter(|t| t.position > 0) {
                        out.push(Placement {
                            score: r.score.clamp(0.0, 1.0),
                            recording,
                            release,
                            disc: medium.position.max(1),
                            track,
                            tracks_on_disc: medium.track_count,
                        });
                    }
                }
            }
        }
    }
    out
}

/// The best recording of a file by its own score.
fn best_recording(results: &[LookupResult], min_score: f64) -> Option<(f64, &Recording)> {
    results
        .iter()
        .filter(|r| r.score >= min_score)
        .flat_map(|r| {
            r.recordings
                .iter()
                .filter(|rec| mbid(&rec.id).is_some() && !rec.title.trim().is_empty())
                .map(move |rec| (r.score.clamp(0.0, 1.0), rec))
        })
        // Highest score; among equals the recording on more releases.
        .max_by(|a, b| {
            a.0.total_cmp(&b.0)
                .then(a.1.releases.len().cmp(&b.1.releases.len()))
                .then(b.1.id.cmp(&a.1.id))
        })
}

fn track_suggestion(recording: &Recording) -> SoundSuggestion {
    let artists = acoustid::artist_names(&recording.artists);
    SoundSuggestion {
        title: recording.title.trim().to_owned(),
        artist_mbid: match recording.artists.as_slice() {
            [one] => mbid(&one.id),
            _ => None,
        },
        artists,
        recording_mbid: mbid(&recording.id).unwrap_or_default(),
        ..SoundSuggestion::default()
    }
}

fn album_suggestion(p: &Placement<'_>) -> SoundSuggestion {
    let mut s = track_suggestion(p.recording);
    let title = p.track.title.trim();
    if !title.is_empty() {
        s.title = title.to_owned();
    }
    let track_artists = acoustid::artist_names(&p.track.artists);
    if !track_artists.is_empty() {
        s.artists = track_artists;
    }
    let album_artists = acoustid::artist_names(&p.release.artists);
    s.album_artists = if album_artists.is_empty() {
        s.artists.clone()
    } else {
        album_artists
    };
    s.album = Some(p.release.title.trim().to_owned()).filter(|t| !t.is_empty());
    s.release_mbid = mbid(&p.release.id);
    s.disc = Some(p.disc);
    s.discs = p.release.medium_count.filter(|n| *n > 0);
    s.track = Some(p.track.position);
    s.tracks = Some(p.tracks_on_disc).filter(|n| *n > 0);
    s.year = p.release.date.and_then(|d| d.year);
    s
}

/// A release scored for a folder.
struct Ranked<'a> {
    /// Files it places.
    covered: usize,
    /// Sum of their scores.
    support: f64,
    /// Its track count's distance from the folder's file count.
    distance: u32,
    /// Release year (`u32::MAX` without one).
    year: u32,
    id: &'a str,
    /// Each file's position on it.
    slots: Vec<Option<Placement<'a>>>,
}

impl Ranked<'_> {
    /// More files, then a higher sum, the closer track count, the earlier
    /// year and the smaller id.
    fn beats(&self, other: &Self) -> bool {
        use std::cmp::Ordering;
        self.covered
            .cmp(&other.covered)
            .then(self.support.total_cmp(&other.support))
            .then(other.distance.cmp(&self.distance))
            .then(other.year.cmp(&self.year))
            .then(other.id.cmp(self.id))
            == Ordering::Greater
    }
}

/// Decides the files of one album folder together (see the
/// [module docs](self)): `lookups[i]` is what AcoustID answered for file
/// `i` (empty: nothing).
pub fn decide_folder(lookups: &[Vec<LookupResult>], options: &SoundOptions) -> FolderDecision {
    let n = lookups.len();
    let per_file: Vec<Vec<Placement<'_>>> = lookups
        .iter()
        .map(|r| placements(r, options.min_score))
        .collect();

    // Release id → its best placement for every file, position conflicts
    // resolved for the higher score.
    let mut releases: BTreeMap<&str, Vec<Option<Placement<'_>>>> = BTreeMap::new();
    for (i, ps) in per_file.iter().enumerate() {
        for p in ps {
            let slots = releases
                .entry(p.release.id.as_str())
                .or_insert_with(|| vec![None; n]);
            if slots[i].is_none_or(|q| p.score > q.score) {
                slots[i] = Some(*p);
            }
        }
    }
    let mut best: Option<Ranked<'_>> = None;
    for (id, mut slots) in releases {
        let mut taken: HashMap<(u32, u32), usize> = HashMap::new();
        for i in 0..n {
            let Some(p) = slots[i] else { continue };
            let pos = (p.disc, p.track.position);
            match taken.get(&pos).copied() {
                Some(j) if slots[j].is_some_and(|q| q.score >= p.score) => slots[i] = None,
                Some(j) => {
                    slots[j] = None;
                    taken.insert(pos, i);
                }
                None => {
                    taken.insert(pos, i);
                }
            }
        }
        let release = slots.iter().flatten().next().map(|p| p.release);
        let total = release.and_then(|r| r.track_count).unwrap_or(u32::MAX / 2);
        let ranked = Ranked {
            covered: slots.iter().flatten().count(),
            support: slots.iter().flatten().map(|p| p.score).sum(),
            distance: total.abs_diff(u32::try_from(n).unwrap_or(u32::MAX)),
            year: release
                .and_then(|r| r.date)
                .and_then(|d| d.year)
                .map_or(u32::MAX, u32::from),
            id,
            slots,
        };
        if best.as_ref().is_none_or(|b| ranked.beats(b)) {
            best = Some(ranked);
        }
    }

    let confidence = match &best {
        Some(b) if n > 0 => (b.support / n as f64).clamp(0.0, 1.0),
        _ => 0.0,
    };
    let album = best.as_ref().filter(|_| confidence >= options.accept);

    let files = (0..n)
        .map(|i| {
            if let Some(b) = album
                && let Some(p) = &b.slots[i]
            {
                return FileDecision::Album(album_suggestion(p));
            }
            let Some((score, recording)) = best_recording(&lookups[i], options.min_score) else {
                return FileDecision::NotFound;
            };
            if score >= options.track_accept {
                return FileDecision::TrackOnly(track_suggestion(recording));
            }
            // Review: the position on the leading release if the file has
            // one there, else its own best position, else its recording.
            let own = per_file[i].iter().copied().max_by(|a, b| {
                a.score
                    .total_cmp(&b.score)
                    .then(b.release.id.cmp(&a.release.id))
            });
            let on_best = best.as_ref().and_then(|b| b.slots[i]).or(own);
            FileDecision::Review(
                on_best.map_or_else(|| track_suggestion(recording), |p| album_suggestion(&p)),
            )
        })
        .collect();
    FolderDecision {
        files,
        confidence,
        release_mbid: album.and_then(|b| mbid(b.id)),
    }
}

// --- Which tracks ----------------------------------------------------------

/// Placeholder titles, artists and albums that taggers and rippers leave
/// (compared folded, without digits and punctuation).
const PLACEHOLDERS: &[&str] = &[
    "",
    "track",
    "audiotrack",
    "audio track",
    "untitled",
    "unknown",
    "unknown title",
    "unknown artist",
    "unknown album",
    "no title",
    "no artist",
    "various",
    "трек",
    "дорожка",
    "без названия",
    "неизвестен",
    "неизвестно",
    "неизвестный исполнитель",
    "неизвестный альбом",
    "невідомий виконавець",
    "невідомий альбом",
];

/// `true` for a placeholder such as «Track 01», «Unknown Artist» or «03».
pub fn is_placeholder(name: &str) -> bool {
    let words: String = fold(name)
        .chars()
        .map(|c| {
            if c.is_alphabetic() || c == ' ' {
                c
            } else {
                ' '
            }
        })
        .collect();
    let words = words.split_whitespace().collect::<Vec<_>>().join(" ");
    PLACEHOLDERS.contains(&words.as_str())
}

/// The track facts [`needs_sound`] looks at.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct TrackFacts {
    /// Path relative to the source root.
    pub path: String,
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub tags_failed: bool,
}

/// `true` when a track's tags are missing or junk (see the module docs).
pub fn needs_sound(t: &TrackFacts) -> bool {
    let name = t.path.rsplit('/').next().unwrap_or(&t.path);
    let stem = name.rsplit_once('.').map_or(name, |(s, _)| s);
    t.tags_failed
        || t.artists.iter().all(|a| is_placeholder(a))
        || is_placeholder(&t.title)
        || t.title.trim() == stem.trim()
        || t.album.as_deref().is_some_and(is_placeholder)
}

// --- Library ---------------------------------------------------------------

/// The earlier attempt on a file (`music_sound_matches`).
struct Earlier {
    outcome: String,
    size_bytes: i64,
    mtime_ms: Option<i64>,
    checked_at_ms: i64,
    fingerprint: Option<String>,
    duration_ms: Option<i64>,
}

#[derive(Debug, Clone)]
struct Candidate {
    file: TrackFile,
    /// Fingerprint kept from an earlier failed attempt on the same file.
    print: Option<SoundPrint>,
}

fn candidates(
    conn: &Connection,
    options: &SoundOptions,
    now: i64,
) -> Result<Vec<Candidate>, Error> {
    let mut stmt = conn.prepare(
        "SELECT f.id, f.source_id, f.path, f.size_bytes, f.mtime_ms, t.title, t.tags_failed,
                (SELECT a.title FROM music_albums a WHERE a.id = t.album_id),
                (SELECT group_concat(ar.name, char(31)) FROM music_track_artists x
                   JOIN music_artists ar ON ar.id = x.artist_id
                  WHERE x.track_id = t.id AND x.role = 'artist'),
                s.outcome, s.size_bytes, s.mtime_ms, s.checked_at_ms, s.fingerprint, s.duration_ms
         FROM music_tracks t JOIN files f ON f.id = t.file_id
         LEFT JOIN music_sound_matches s ON s.file_id = t.file_id
         WHERE f.missing_since_ms IS NULL AND t.recording_mbid IS NULL
           AND NOT EXISTS (SELECT 1 FROM file_content_kinds k
                           WHERE k.file_id = t.file_id AND k.kind = 'audiobook')
         ORDER BY f.source_id, f.path",
    )?;
    let rows = stmt.query_map([], |r| {
        let file = TrackFile {
            file_id: r.get(0)?,
            source_id: r.get(1)?,
            path: r.get(2)?,
            size_bytes: r.get(3)?,
            mtime_ms: r.get(4)?,
        };
        let facts = TrackFacts {
            path: file.path.clone(),
            title: r.get(5)?,
            tags_failed: r.get(6)?,
            album: r.get(7)?,
            artists: r
                .get::<_, Option<String>>(8)?
                .map(|s| s.split('\u{1f}').map(str::to_owned).collect())
                .unwrap_or_default(),
        };
        let earlier = match r.get::<_, Option<String>>(9)? {
            Some(outcome) => Some(Earlier {
                outcome,
                size_bytes: r.get(10)?,
                mtime_ms: r.get(11)?,
                checked_at_ms: r.get(12)?,
                fingerprint: r.get(13)?,
                duration_ms: r.get(14)?,
            }),
            None => None,
        };
        Ok((file, facts, earlier))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (file, facts, earlier) = row?;
        if !needs_sound(&facts) {
            continue;
        }
        let mut print = None;
        if let Some(e) = earlier
            && e.size_bytes == file.size_bytes
            && e.mtime_ms == file.mtime_ms
        {
            if e.outcome != "failed" || now - e.checked_at_ms < options.retry_failed_after_ms {
                continue;
            }
            print = e
                .fingerprint
                .zip(e.duration_ms)
                .map(|(fingerprint, d)| SoundPrint {
                    fingerprint,
                    duration_ms: u64::try_from(d).unwrap_or(0),
                });
        }
        out.push(Candidate { file, print });
    }
    Ok(out)
}

/// The tags a track has now in the library, to be rewritten with what the
/// sound gave.
fn current_tags(conn: &Connection, file_id: i64) -> Result<TrackTags, Error> {
    let (track_id, tags) = conn.query_row(
        "SELECT id, title, disc_number, disc_total, track_number, track_total, year,
                compilation_tag, duration_ms, codec, lossless, sample_rate_hz, bit_depth, channels,
                bitrate_kbps, rg_track_gain_db, rg_track_peak, rg_album_gain_db, rg_album_peak,
                has_embedded_art
         FROM music_tracks WHERE file_id = ?1",
        [file_id],
        |r| {
            let u32_of = |i: usize| -> pa_library::rusqlite::Result<Option<u32>> {
                Ok(r.get::<_, Option<i64>>(i)?
                    .and_then(|v| u32::try_from(v).ok()))
            };
            Ok((
                r.get::<_, i64>(0)?,
                TrackTags {
                    title: r.get(1)?,
                    disc_number: u32_of(2)?,
                    disc_total: u32_of(3)?,
                    track_number: u32_of(4)?,
                    track_total: u32_of(5)?,
                    year: r
                        .get::<_, Option<i64>>(6)?
                        .and_then(|v| u16::try_from(v).ok()),
                    compilation: r.get(7)?,
                    audio: music::AudioInfo {
                        duration_ms: r
                            .get::<_, Option<i64>>(8)?
                            .and_then(|v| u64::try_from(v).ok()),
                        codec: r.get(9)?,
                        lossless: r.get(10)?,
                        sample_rate_hz: u32_of(11)?,
                        bit_depth: r
                            .get::<_, Option<i64>>(12)?
                            .and_then(|v| u8::try_from(v).ok()),
                        channels: r
                            .get::<_, Option<i64>>(13)?
                            .and_then(|v| u8::try_from(v).ok()),
                        bitrate_kbps: u32_of(14)?,
                    },
                    replay_gain: music::ReplayGain {
                        track_gain_db: r.get(15)?,
                        track_peak: r.get(16)?,
                        album_gain_db: r.get(17)?,
                        album_peak: r.get(18)?,
                    },
                    has_embedded_art: r.get(19)?,
                    ..TrackTags::default()
                },
            ))
        },
    )?;
    let mut tags = tags;
    let names = |role: &str| -> Result<Vec<String>, Error> {
        let mut stmt = conn.prepare(
            "SELECT ar.name FROM music_track_artists x JOIN music_artists ar ON ar.id = x.artist_id
             WHERE x.track_id = ?1 AND x.role = ?2 ORDER BY x.position",
        )?;
        let v = stmt
            .query_map(params![track_id, role], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        Ok(v)
    };
    tags.composers = names("composer")?;
    let mut stmt = conn.prepare(
        "SELECT g.name FROM music_track_genres x JOIN music_genres g ON g.id = x.genre_id
         WHERE x.track_id = ?1 ORDER BY x.position",
    )?;
    tags.genres = stmt
        .query_map([track_id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    Ok(tags)
}

/// Writes `s` to the track of `file`; returns the albums to refresh.
fn apply(
    conn: &Connection,
    file_id: i64,
    s: &SoundSuggestion,
    now: i64,
) -> Result<Vec<i64>, Error> {
    let file: TrackFile = conn.query_row(
        "SELECT f.id, f.source_id, f.path, t.tagged_size_bytes, t.tagged_mtime_ms
         FROM files f JOIN music_tracks t ON t.file_id = f.id WHERE f.id = ?1",
        [file_id],
        |r| {
            Ok(TrackFile {
                file_id: r.get(0)?,
                source_id: r.get(1)?,
                path: r.get(2)?,
                size_bytes: r.get(3)?,
                mtime_ms: r.get(4)?,
            })
        },
    )?;
    let mut tags = current_tags(conn, file_id)?;
    tags.title = Some(s.title.clone()).filter(|t| !t.trim().is_empty());
    tags.artists.clone_from(&s.artists);
    tags.artist_mbid.clone_from(&s.artist_mbid);
    tags.recording_mbid = Some(s.recording_mbid.clone());
    tags.tags_failed = false;
    if let Some(album) = &s.album {
        let various = s
            .album_artists
            .iter()
            .any(|a| fold(a) == fold(VARIOUS_ARTISTS));
        tags.album = Some(album.clone());
        tags.compilation = various;
        tags.album_artists = if various {
            Vec::new()
        } else {
            s.album_artists.clone()
        };
        tags.release_mbid.clone_from(&s.release_mbid);
        tags.release_group_mbid = None;
        tags.disc_number = s.disc;
        tags.disc_total = s.discs;
        tags.track_number = s.track;
        tags.track_total = s.tracks;
        if s.year.is_some() {
            tags.year = s.year;
        }
    }
    let put = music::put_track(conn, &file, &tags, now)?;
    Ok(put
        .album_id
        .into_iter()
        .chain(put.previous_album_id)
        .collect())
}

/// One file of a folder after fingerprinting and lookup.
struct Looked {
    file: TrackFile,
    print: Option<SoundPrint>,
    results: Vec<LookupResult>,
    error: Option<String>,
}

fn write_row(
    conn: &Connection,
    l: &Looked,
    outcome: &str,
    suggestion: Option<&SoundSuggestion>,
    confidence: Option<f64>,
    now: i64,
) -> Result<(), Error> {
    let best = l.results.first();
    conn.execute(
        "INSERT OR REPLACE INTO music_sound_matches
             (file_id, outcome, size_bytes, mtime_ms, duration_ms, fingerprint, acoustid, score,
              recording_mbid, release_mbid, suggestion, confidence, error, checked_at_ms)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)",
        params![
            l.file.file_id,
            outcome,
            l.file.size_bytes,
            l.file.mtime_ms,
            l.print
                .as_ref()
                .map(|p| i64::try_from(p.duration_ms).unwrap_or(i64::MAX)),
            l.print.as_ref().map(|p| p.fingerprint.as_str()),
            best.map(|b| b.id.as_str()),
            best.map(|b| b.score.clamp(0.0, 1.0)),
            suggestion.map(|s| s.recording_mbid.as_str()),
            suggestion.and_then(|s| s.release_mbid.as_deref()),
            suggestion.and_then(|s| serde_json::to_string(s).ok()),
            confidence.map(|c| c.clamp(0.0, 1.0)),
            l.error.as_deref(),
            now
        ],
    )?;
    Ok(())
}

/// A file waiting for the user's decision.
#[derive(Debug, Clone, PartialEq)]
pub struct SoundReviewItem {
    pub file_id: i64,
    pub source_id: i64,
    pub path: String,
    /// AcoustID score of the file.
    pub score: Option<f64>,
    /// Confidence of the folder's album.
    pub confidence: Option<f64>,
    pub suggestion: SoundSuggestion,
}

impl Catalog {
    /// Recognises music by sound (see the [module docs](self)). Without
    /// [`SoundOptions::consent`] nothing is read or sent; without a key
    /// neither. Runs are serialized with scans; decoding and the network
    /// run without holding the database. `on_progress` gets `(files done,
    /// files)`.
    pub fn recognize_music_by_sound(
        &self,
        client: &AcoustIdClient,
        printer: &dyn SoundPrinter,
        options: &SoundOptions,
        cancel: &CancelToken,
        on_progress: &mut dyn FnMut(usize, usize),
    ) -> Result<SoundReport, Error> {
        let mut report = SoundReport::default();
        if !options.consent {
            return Ok(report);
        }
        if client.key_source().is_none() {
            report.error = Some(AcoustIdError::NoKey.to_string());
            return Ok(report);
        }
        let _scan = self.scan_lock.lock().unwrap_or_else(|e| e.into_inner());
        let mut todo = candidates(&self.lock(), options, now_ms())?;
        todo.truncate(options.max_files);
        report.files = todo.len();
        // Album folders, in path order.
        let mut folders: Vec<((i64, String), Vec<Candidate>)> = Vec::new();
        for c in todo {
            let key = (c.file.source_id, album_folder(&c.file.path).to_owned());
            match folders.last_mut() {
                Some((k, files)) if *k == key => files.push(c),
                _ => folders.push((key, vec![c])),
            }
        }
        report.folders = folders.len();
        let total = report.files;
        let mut done = 0;
        let mut failures = 0;
        on_progress(done, total);
        let mut vfs: HashMap<i64, Arc<dyn Vfs>> = HashMap::new();

        'folders: for ((source_id, folder), files) in folders {
            let mut looked: Vec<Looked> = Vec::with_capacity(files.len());
            for c in files {
                if cancel.is_cancelled() {
                    report.stopped = true;
                    break 'folders;
                }
                let mut l = Looked {
                    file: c.file,
                    print: c.print,
                    results: Vec::new(),
                    error: None,
                };
                if l.print.is_none() {
                    let source = match vfs.get(&source_id) {
                        Some(v) => Ok(v.clone()),
                        None => self.connect(source_id).inspect(|v| {
                            vfs.insert(source_id, v.clone());
                        }),
                    };
                    match source
                        .map_err(|e| e.to_string())
                        .and_then(|v| printer.fingerprint(v, &l.file.path))
                    {
                        Ok(p) => {
                            report.fingerprinted += 1;
                            l.print = Some(p);
                        }
                        Err(e) => l.error = Some(e),
                    }
                }
                if let Some(p) = &l.print {
                    let secs = u32::try_from(p.duration_ms.div_ceil(1000)).unwrap_or(u32::MAX);
                    report.lookups += 1;
                    match client.lookup(&p.fingerprint, secs) {
                        Ok(r) => {
                            failures = 0;
                            l.results = r;
                        }
                        Err(e) => {
                            if matches!(
                                e,
                                AcoustIdError::Fetch(
                                    FetchError::Transport(_) | FetchError::RateLimited { .. }
                                )
                            ) {
                                failures += 1;
                            }
                            l.error = Some(e.to_string());
                        }
                    }
                }
                looked.push(l);
                if failures >= MAX_FAILURES_IN_A_ROW {
                    report.stopped = true;
                    report.error = Some("AcoustID unreachable (offline?)".into());
                    // What was looked up so far in this folder is not
                    // decided: the folder is decided as a whole next time.
                    break 'folders;
                }
            }
            done += looked.len();
            self.decide_and_write(&folder, &looked, options, &mut report)?;
            on_progress(done, total);
        }
        if cancel.is_cancelled() {
            report.stopped = true;
        }
        Ok(report)
    }

    fn decide_and_write(
        &self,
        folder: &str,
        looked: &[Looked],
        options: &SoundOptions,
        report: &mut SoundReport,
    ) -> Result<(), Error> {
        // Failed files sit the decision out; the others decide together.
        let ok: Vec<&Looked> = looked.iter().filter(|l| l.error.is_none()).collect();
        let lookups: Vec<Vec<LookupResult>> = ok.iter().map(|l| l.results.clone()).collect();
        let decision = decide_folder(&lookups, options);
        let now = now_ms();
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let mut albums: Vec<i64> = Vec::new();
        for l in looked.iter().filter(|l| l.error.is_some()) {
            write_row(&tx, l, "failed", None, None, now)?;
            report.failed += 1;
        }
        let confidence = Some(decision.confidence);
        for (l, d) in ok.iter().zip(&decision.files) {
            match d {
                FileDecision::Album(s) => {
                    write_row(&tx, l, "matched", Some(s), confidence, now)?;
                    albums.extend(apply(&tx, l.file.file_id, s, now)?);
                    report.album_tracks += 1;
                }
                FileDecision::TrackOnly(s) => {
                    write_row(&tx, l, "matched", Some(s), confidence, now)?;
                    albums.extend(apply(&tx, l.file.file_id, s, now)?);
                    report.track_only += 1;
                }
                FileDecision::Review(s) => {
                    write_row(&tx, l, "review", Some(s), confidence, now)?;
                    report.review += 1;
                }
                FileDecision::NotFound => {
                    write_row(&tx, l, "not_found", None, confidence, now)?;
                    report.not_found += 1;
                }
            }
        }
        albums.sort_unstable();
        albums.dedup();
        for a in albums {
            music::refresh_album(&tx, a, now)?;
        }
        music::remove_orphans(&tx)?;
        tx.commit()?;
        tracing::info!(
            target: "pa_catalog::music_sound",
            folder,
            files = looked.len(),
            confidence = decision.confidence,
            release = ?decision.release_mbid,
            "sound: folder decided"
        );
        Ok(())
    }

    /// Files whose sound suggestion waits for the user, by path.
    pub fn music_sound_review(&self) -> Result<Vec<SoundReviewItem>, Error> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT s.file_id, f.source_id, f.path, s.score, s.confidence, s.suggestion
             FROM music_sound_matches s JOIN files f ON f.id = s.file_id
             WHERE s.outcome = 'review' AND f.missing_since_ms IS NULL
               AND s.size_bytes = f.size_bytes AND s.mtime_ms IS f.mtime_ms
             ORDER BY f.source_id, f.path",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, i64>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, Option<f64>>(3)?,
                r.get::<_, Option<f64>>(4)?,
                r.get::<_, Option<String>>(5)?,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (file_id, source_id, path, score, confidence, json) = row?;
            let Some(suggestion) = json.and_then(|j| serde_json::from_str(&j).ok()) else {
                continue;
            };
            out.push(SoundReviewItem {
                file_id,
                source_id,
                path,
                score,
                confidence,
                suggestion,
            });
        }
        Ok(out)
    }

    /// The user accepts the suggestion of a file under review: it is
    /// written to the track. `false` if the file has none.
    pub fn accept_music_sound(&self, file_id: i64) -> Result<bool, Error> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let json: Option<String> = tx
            .query_row(
                "SELECT suggestion FROM music_sound_matches WHERE file_id = ?1 AND outcome = 'review'",
                [file_id],
                |r| r.get(0),
            )
            .optional()?
            .flatten();
        let Some(s) = json.and_then(|j| serde_json::from_str::<SoundSuggestion>(&j).ok()) else {
            return Ok(false);
        };
        let now = now_ms();
        let mut albums = apply(&tx, file_id, &s, now)?;
        tx.execute(
            "UPDATE music_sound_matches SET outcome = 'matched', checked_at_ms = ?2 WHERE file_id = ?1",
            params![file_id, now],
        )?;
        albums.sort_unstable();
        albums.dedup();
        for a in albums {
            music::refresh_album(&tx, a, now)?;
        }
        music::remove_orphans(&tx)?;
        tx.commit()?;
        Ok(true)
    }

    /// The user rejects the suggestion of a file under review: the file is
    /// not asked about again until it changes. `false` if there was none.
    pub fn dismiss_music_sound(&self, file_id: i64) -> Result<bool, Error> {
        let n = self.lock().execute(
            "UPDATE music_sound_matches SET outcome = 'not_found', recording_mbid = NULL,
                    release_mbid = NULL, suggestion = NULL, checked_at_ms = ?2
             WHERE file_id = ?1 AND outcome = 'review'",
            params![file_id, now_ms()],
        )?;
        Ok(n > 0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rid(n: u32) -> String {
        format!("00000000-0000-4000-8000-{n:012x}")
    }

    /// A lookup answer: `(score, recording n, [(release n, title, tracks, disc, position)])`.
    fn answer(score: f64, rec: u32, on: &[(u32, &str, u32, u32, u32)]) -> Vec<LookupResult> {
        let releases: Vec<serde_json::Value> = on
            .iter()
            .map(|(rel, title, tracks, disc, pos)| {
                serde_json::json!({
                    "id": rid(1000 + rel), "title": title, "track_count": tracks, "medium_count": 1,
                    "artists": [{"id": rid(9), "name": "Band"}],
                    "mediums": [{"position": disc, "track_count": tracks, "format": "CD",
                                 "tracks": [{"id": rid(5000 + rec), "position": pos, "title": format!("Song {rec}")}]}]
                })
            })
            .collect();
        serde_json::from_value(serde_json::json!([{
            "id": format!("acoustid-{rec}"), "score": score,
            "recordings": [{"id": rid(rec), "title": format!("Song {rec}"),
                            "artists": [{"id": rid(9), "name": "Band"}], "releases": releases}]
        }]))
        .unwrap()
    }

    #[test]
    fn the_album_wins_over_a_compilation_and_numbers_come_from_it() {
        let lookups = vec![
            answer(0.95, 1, &[(1, "Album", 3, 1, 1), (2, "Best Of", 20, 1, 7)]),
            answer(0.93, 2, &[(1, "Album", 3, 1, 2)]),
            answer(0.97, 3, &[(1, "Album", 3, 1, 3), (2, "Best Of", 20, 1, 1)]),
        ];
        let d = decide_folder(&lookups, &SoundOptions::default());
        assert_eq!(d.release_mbid, Some(rid(1001)));
        let numbers: Vec<_> = d
            .files
            .iter()
            .map(|f| match f {
                FileDecision::Album(s) => (s.track, s.album.clone()),
                other => panic!("{other:?}"),
            })
            .collect();
        assert_eq!(
            numbers,
            vec![
                (Some(1), Some("Album".into())),
                (Some(2), Some("Album".into())),
                (Some(3), Some("Album".into()))
            ]
        );
    }

    #[test]
    fn an_edition_with_the_folders_track_count_wins() {
        let lookups = vec![
            answer(
                0.9,
                1,
                &[(1, "Album (Deluxe)", 12, 1, 1), (2, "Album", 2, 1, 1)],
            ),
            answer(
                0.9,
                2,
                &[(1, "Album (Deluxe)", 12, 1, 2), (2, "Album", 2, 1, 2)],
            ),
        ];
        let d = decide_folder(&lookups, &SoundOptions::default());
        assert_eq!(d.release_mbid, Some(rid(1002)));
    }

    #[test]
    fn weak_answers_go_to_review_and_strong_singles_get_titles() {
        // Two files claim the same position: only one keeps it.
        let lookups = vec![
            answer(0.6, 1, &[(1, "Album", 10, 1, 4)]),
            answer(0.95, 2, &[(3, "Other", 10, 1, 4)]),
            Vec::new(),
        ];
        let d = decide_folder(&lookups, &SoundOptions::default());
        assert_eq!(d.release_mbid, None);
        assert!(matches!(&d.files[0], FileDecision::Review(s) if s.recording_mbid == rid(1)));
        assert!(
            matches!(&d.files[1], FileDecision::TrackOnly(s) if s.title == "Song 2" && s.album.is_none())
        );
        assert_eq!(d.files[2], FileDecision::NotFound);
    }

    #[test]
    fn placeholders_and_junk_tags() {
        for junk in [
            "Track 01",
            "track03",
            "Unknown Artist",
            "03",
            "Неизвестный исполнитель",
            "Дорожка 5",
        ] {
            assert!(is_placeholder(junk), "{junk}");
        }
        for real in ["Trackside", "Unknown Pleasures", "Song 2"] {
            assert!(!is_placeholder(real), "{real}");
        }
        let good = TrackFacts {
            path: "/A/B/01 - Song.flac".into(),
            title: "Song".into(),
            artists: vec!["Band".into()],
            album: Some("Album".into()),
            tags_failed: false,
        };
        assert!(!needs_sound(&good));
        assert!(needs_sound(&TrackFacts {
            artists: vec![],
            ..good.clone()
        }));
        assert!(needs_sound(&TrackFacts {
            title: "01 - Song".into(),
            ..good.clone()
        }));
        assert!(needs_sound(&TrackFacts {
            album: Some("Unknown Album".into()),
            ..good
        }));
    }
}
