// SPDX-License-Identifier: MPL-2.0
//! Entry points for the cargo-fuzz targets (`core/fuzz`, SRV-017): what a
//! client sends (the `Range` header, stream links, HLS part names, file
//! paths) and what a media file holds (Matroska `Cues`, `ffprobe` JSON).
//! Each function checks the invariants of its parser and panics when one
//! breaks, so libFuzzer reports it. Only with the `fuzzing` feature.

use std::io::Cursor;
use std::path::{Path, PathBuf};

use crate::media::{Range, parse_range};
use crate::stream::{Streams, Target};

/// `Range: <value>` against a file of `size` bytes: a served range always
/// lies inside the file, an empty file is never served partially.
pub fn range(value: &str, size: u64) {
    match parse_range(value, size) {
        Range::Bytes(start, end) => {
            assert!(start <= end, "{value:?} / {size}: start after end");
            assert!(end < size, "{value:?} / {size}: past the end");
        }
        Range::Unsatisfiable | Range::Ignore => {}
    }
}

/// An HLS part name (`index.m3u8`, `init.mp4`, `<n>.m4s`): a parsed name
/// is canonical, so one part has exactly one URL.
pub fn hls_part(name: &str) {
    use crate::transcode::hls::{Part, part};
    if let Some(p) = part(name) {
        let canonical = match p {
            Part::Playlist => "index.m3u8".to_owned(),
            Part::Init => "init.mp4".to_owned(),
            Part::Segment(n) => format!("{n}.m4s"),
        };
        assert_eq!(canonical, name, "two names for one part");
    }
}

/// A stream or HLS link token from the URL: a forged token never passes
/// the check; one the server signed for the same claims always does.
pub fn stream_token(token: &str, session: &str) {
    static STREAMS: std::sync::OnceLock<Streams> = std::sync::OnceLock::new();
    let streams = STREAMS.get_or_init(Streams::new);
    assert!(
        streams.check(token, 0).is_err(),
        "a token not signed by the server passed: {token:?}"
    );
    for target in [Target::File(7), Target::Sidecar(-1), Target::Hls(i64::MAX)] {
        let signed = streams.sign(target, i64::MAX, session);
        if signed.len() > 512 {
            continue;
        }
        let claims = streams.check(&signed, 0).expect("own token");
        assert_eq!(claims.target, target);
        assert_eq!(claims.session_id, session);
    }
}

/// A relative path asked of a library root: a resolved file is always a
/// file inside the root, whatever the path says (`..`, absolute parts,
/// links that point out).
pub fn path_inside(root: &Path, rel: &str) -> Option<PathBuf> {
    let found = crate::media::inside(root, rel)?;
    let root = std::fs::canonicalize(root).expect("root exists");
    assert!(found.starts_with(&root), "{rel:?} escaped to {found:?}");
    assert!(found.is_file(), "{rel:?} is not a file");
    Some(found)
}

/// The `Cues` of a Matroska file (the keyframe index of remux, SRV-010):
/// any bytes give either nothing or sorted keyframe times.
pub fn matroska_cues(data: &[u8]) {
    if let Some(times) = crate::transcode::keyframes::matroska(&mut Cursor::new(data), 0) {
        assert!(times.is_sorted(), "unsorted keyframes");
    }
}

/// `ffprobe -print_format json` output (tags come from the file): any bytes
/// give an error or media info, never a panic.
pub fn probe_json(data: &[u8]) {
    let _ = crate::transcode::probe::parse(data, "mkv");
}
