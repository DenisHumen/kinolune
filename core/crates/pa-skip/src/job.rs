// SPDX-License-Identifier: MPL-2.0
//! The background job over a library: analyse the files of a season that
//! have no current analysis, match them, store the segments.

use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use pa_library::rusqlite::Connection;
use pa_library::skip::{self, SeasonFile, SkipAnalysis, SkipOrigin, SkipSegment};
use pa_probe::{Ffmpeg, ProbeErrorKind};
use pa_vfs::ByteSource;

use crate::Error;
use crate::analyze::{AnalyzeOptions, FileAnalysis, analyze_file, season_segments};
use crate::chapters::ChapterMark;
use crate::fingerprint::Fingerprint;

/// `pa-jobs` kind of a season analysis (payload: the file id), for the
/// media server's queue.
pub const JOB_KIND: &str = "skip_segments";

/// Version of the analysis stored in `skip_analysis`; raising it makes
/// every file be analysed again. 2 (BUG-084): anime chapter names
/// (NCOP/NCED, Opening/Ending Song, Japanese and Ukrainian titles) — the
/// chapter segments are stored only when a file is read, so files read
/// before would never get them.
pub const ANALYSIS_VERSION: i64 = 2;

/// A failed analysis is retried after this long (a network source that
/// was away).
const RETRY_AFTER_MS: i64 = 60 * 60 * 1000;

/// Most files of a season handled at once (around the requested one).
const MAX_FILES: usize = 40;

/// Opens files of the library's sources.
pub trait Opener: Send + Sync {
    /// The file at `path` (relative to the source root) of `source_id`.
    ///
    /// # Errors
    ///
    /// Any reason the file cannot be read, as text.
    fn open(&self, source_id: i64, path: &str) -> Result<Arc<dyn ByteSource>, String>;

    /// Names of the entries of the folder `dir` (relative to the source
    /// root, `""` for the root) of `source_id`: the sidecars with markers
    /// to import (PLAY-015) are looked up there. Default: listing is not
    /// supported, nothing is imported.
    ///
    /// # Errors
    ///
    /// Any reason the folder cannot be listed, as text.
    fn list(&self, source_id: i64, dir: &str) -> Result<Vec<String>, String> {
        let _ = (source_id, dir);
        Err("listing not supported".into())
    }

    /// Whether files of `source_id` may be read now. False ends the run with
    /// [`Error::Cancelled`] before the next file: a film needs the link for
    /// itself (BUG-750). Default: always.
    fn may_read(&self, source_id: i64) -> bool {
        let _ = source_id;
        true
    }
}

/// What [`analyze_season`] did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SeasonReport {
    /// Files of the season.
    pub files: usize,
    /// Files read now (the others had a current analysis).
    pub analysed: usize,
    /// Files that could not be read.
    pub failed: usize,
    /// Files with an intro / credits segment now.
    pub intros: usize,
    pub credits: usize,
}

pub(crate) fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

/// The files of the season (or folder) of `file_id`, at most
/// [`MAX_FILES`] around it.
pub(crate) fn season_window(conn: &Connection, file_id: i64) -> Result<Vec<SeasonFile>, Error> {
    let mut files = skip::season_files(conn, file_id)?;
    if files.len() > MAX_FILES {
        let at = files.iter().position(|f| f.file_id == file_id).unwrap_or(0);
        let lo = at
            .saturating_sub(MAX_FILES / 2)
            .min(files.len() - MAX_FILES);
        files = files[lo..lo + MAX_FILES].to_vec();
    }
    Ok(files)
}

/// Whether a stored analysis still describes `file`.
fn is_current(a: &SkipAnalysis, file: &SeasonFile, now: i64) -> bool {
    a.version == ANALYSIS_VERSION
        && a.size_bytes == file.size_bytes
        && a.mtime_ms == file.mtime_ms
        && (a.error.is_none() || now - a.analyzed_at_ms < RETRY_AFTER_MS)
}

/// The analysis as stored (chapters are stored as segments right away).
fn stored(file: &SeasonFile, f: &FileAnalysis, now: i64) -> SkipAnalysis {
    SkipAnalysis {
        file_id: file.file_id,
        version: ANALYSIS_VERSION,
        size_bytes: file.size_bytes,
        mtime_ms: file.mtime_ms,
        duration_ms: f.duration_ms,
        intro_fp: f.intro.as_ref().map(Fingerprint::to_bytes),
        intro_fp_start_ms: f.intro.as_ref().map(|p| p.start_ms),
        outro_fp: f.outro.as_ref().map(Fingerprint::to_bytes),
        outro_fp_start_ms: f.outro.as_ref().map(|p| p.start_ms),
        video_credits: f.video_credits,
        error: None,
        analyzed_at_ms: now,
    }
}

/// The analysis back from storage. Chapters are not stored there: the
/// chapter segments already are.
fn restored(a: &SkipAnalysis) -> FileAnalysis {
    let fp = |bytes: &Option<Vec<u8>>, start: Option<u64>| {
        bytes
            .as_deref()
            .and_then(|b| Fingerprint::from_bytes(start.unwrap_or(0), b))
    };
    FileAnalysis {
        duration_ms: a.duration_ms,
        chapters: Vec::new(),
        intro: fp(&a.intro_fp, a.intro_fp_start_ms),
        outro: fp(&a.outro_fp, a.outro_fp_start_ms),
        video_credits: a.video_credits,
    }
}

/// Files read before the first segments are stored: the requested file
/// and its nearest neighbours. The episode being watched gets its intro
/// after these few files (two are enough to match), not after the whole
/// season was read over the network (BUG-084); the rest refine it.
pub const FIRST_BATCH: usize = 4;

/// Order in which the files of a season are read: the file at `at`
/// first, then by distance from it, the following episode before the
/// preceding one (it is the one played next).
#[must_use]
pub fn read_order(len: usize, at: usize) -> Vec<usize> {
    let mut order: Vec<usize> = (0..len).collect();
    order.sort_by_key(|&i| (i.abs_diff(at), i < at));
    order
}

/// Analyses the season (or folder) of `file_id`: reads the files without
/// a current analysis — `file_id` and its neighbours first, storing the
/// segments once [`FIRST_BATCH`] files were read and again at the end —
/// matches all of them and replaces their `audio` and `video` segments
/// (and the `chapter` segments of the files read).
///
/// # Errors
///
/// Database errors and [`Error::Cancelled`]; a file that cannot be read is
/// counted in [`SeasonReport::failed`] and remembered for an hour.
pub fn analyze_season(
    conn: &Connection,
    ffmpeg: &Ffmpeg,
    opener: &dyn Opener,
    file_id: i64,
    opts: &AnalyzeOptions,
) -> Result<SeasonReport, Error> {
    let files = season_window(conn, file_id)?;
    let mut report = SeasonReport {
        files: files.len(),
        ..SeasonReport::default()
    };
    let mut analyses: Vec<Option<FileAnalysis>> = vec![None; files.len()];
    let mut to_read: Vec<usize> = Vec::new();
    // What is stored already, without reading any file.
    for (i, file) in files.iter().enumerate() {
        let now = now_ms();
        match skip::analysis(conn, file.file_id)? {
            Some(a) if is_current(&a, file, now) => {
                if a.error.is_some() {
                    report.failed += 1;
                }
                analyses[i] = Some(restored(&a));
            }
            _ => to_read.push(i),
        }
    }
    let at = files.iter().position(|f| f.file_id == file_id).unwrap_or(0);
    let order: Vec<usize> = read_order(files.len(), at)
        .into_iter()
        .filter(|i| to_read.contains(i))
        .collect();
    for (n, &i) in order.iter().enumerate() {
        let file = &files[i];
        if !opener.may_read(file.source_id) {
            return Err(Error::Cancelled);
        }
        let now = now_ms();
        let result = opener
            .open(file.source_id, &file.path)
            .map_err(|e| (ProbeErrorKind::Source, e))
            .and_then(|source| {
                analyze_file(ffmpeg, &source, opts).map_err(|e| (e.kind(), e.to_string()))
            });
        match result {
            Ok(f) => {
                report.analysed += 1;
                skip::save_analysis(conn, &stored(file, &f, now))?;
                let chapter_segments: Vec<SkipSegment> = crate::chapters::segments(&f.chapters)
                    .into_iter()
                    .map(|(kind, start_ms, end_ms)| {
                        SkipSegment::new(kind, SkipOrigin::Chapter, start_ms, end_ms, 1.0)
                    })
                    .collect();
                skip::replace_segments(
                    conn,
                    file.file_id,
                    &[SkipOrigin::Chapter],
                    &chapter_segments,
                    now,
                )?;
                analyses[i] = Some(FileAnalysis {
                    chapters: Vec::<ChapterMark>::new(),
                    ..f
                });
            }
            Err((ProbeErrorKind::Cancelled, _)) => return Err(Error::Cancelled),
            Err((_, message)) => {
                report.failed += 1;
                skip::save_analysis(
                    conn,
                    &SkipAnalysis {
                        file_id: file.file_id,
                        version: ANALYSIS_VERSION,
                        size_bytes: file.size_bytes,
                        mtime_ms: file.mtime_ms,
                        error: Some(message),
                        analyzed_at_ms: now,
                        ..SkipAnalysis::default()
                    },
                )?;
                analyses[i] = Some(FileAnalysis::default());
            }
        }
        if n + 1 == FIRST_BATCH && n + 1 < order.len() {
            // The nearest episodes are in: store what they give now.
            store(conn, &files, &analyses)?;
        }
    }
    let (intros, credits) = store(conn, &files, &analyses)?;
    report.intros = intros;
    report.credits = credits;
    Ok(report)
}

/// Matches the files with an analysis (in season order) and replaces
/// their `audio` and `video` segments; how many have an intro and how
/// many credits.
fn store(
    conn: &Connection,
    files: &[SeasonFile],
    analyses: &[Option<FileAnalysis>],
) -> Result<(usize, usize), Error> {
    let (files, refs): (Vec<&SeasonFile>, Vec<&FileAnalysis>) = files
        .iter()
        .zip(analyses)
        .filter_map(|(f, a)| a.as_ref().map(|a| (f, a)))
        .unzip();
    let found = season_segments(&refs);
    let now = now_ms();
    let (mut intros, mut credits) = (0, 0);
    for (file, segs) in files.into_iter().zip(found) {
        // Chapters are stored when read; here only what the season gives.
        let segs: Vec<SkipSegment> = segs
            .into_iter()
            .filter(|s| s.origin != SkipOrigin::Chapter)
            .map(|s| SkipSegment::new(s.kind, s.origin, s.start_ms, s.end_ms, s.confidence))
            .collect();
        intros += usize::from(segs.iter().any(|s| s.kind == skip::SkipKind::Intro));
        credits += usize::from(segs.iter().any(|s| s.kind == skip::SkipKind::Credits));
        skip::replace_segments(
            conn,
            file.file_id,
            &[SkipOrigin::Audio, SkipOrigin::Video],
            &segs,
            now,
        )?;
    }
    Ok((intros, credits))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requested_episode_and_neighbours_first() {
        assert_eq!(read_order(6, 2), [2, 3, 1, 4, 0, 5]);
        assert_eq!(read_order(4, 0), [0, 1, 2, 3]);
        assert_eq!(read_order(4, 3), [3, 2, 1, 0]);
        assert_eq!(read_order(0, 0), Vec::<usize>::new());
    }

    #[test]
    fn stored_analysis_round_trips() {
        let file = SeasonFile {
            file_id: 3,
            source_id: 1,
            path: "a.mkv".into(),
            size_bytes: 10,
            mtime_ms: Some(4),
            duration_ms: None,
        };
        let f = FileAnalysis {
            duration_ms: Some(1_000_000),
            chapters: Vec::new(),
            intro: Some(Fingerprint {
                start_ms: 0,
                hashes: vec![1, 2, 3],
            }),
            outro: Some(Fingerprint {
                start_ms: 700_000,
                hashes: vec![4, 5],
            }),
            video_credits: Some((900_000, 1_000_000)),
        };
        let a = stored(&file, &f, 50);
        assert!(is_current(&a, &file, 60));
        assert_eq!(restored(&a), f);
        let changed = SeasonFile {
            size_bytes: 11,
            ..file.clone()
        };
        assert!(!is_current(&a, &changed, 60));
        let failed = SkipAnalysis {
            error: Some("offline".into()),
            ..a
        };
        assert!(is_current(&failed, &file, 60));
        assert!(!is_current(&failed, &file, 50 + RETRY_AFTER_MS));
    }
}
