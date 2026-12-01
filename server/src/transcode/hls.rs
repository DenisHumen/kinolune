// SPDX-License-Identifier: MPL-2.0
//! The HLS playlist of a transcode, written before any segment exists
//! (research 04 §1.5): every segment is [`SEGMENT_SECS`] long on the file's
//! timeline, so a player can seek anywhere at once and the server starts
//! FFmpeg at that segment.

use std::fmt::Write as _;

use super::args::SEGMENT_SECS;

/// Number of segments of a file of `duration_s` seconds.
#[must_use]
pub fn segment_count(duration_s: f64) -> u32 {
    if !duration_s.is_finite() || duration_s <= 0.0 {
        return 0;
    }
    let n = (duration_s / f64::from(SEGMENT_SECS)).ceil();
    // Lossless for any real duration; capped at u32 for absurd ones.
    if n >= f64::from(u32::MAX) {
        u32::MAX
    } else {
        n as u32
    }
}

/// A VOD playlist of fMP4 segments `0.m4s` … with the init segment
/// `init.mp4`; URIs are relative to the playlist.
#[must_use]
pub fn playlist(duration_s: f64) -> String {
    let count = segment_count(duration_s);
    let mut out = String::with_capacity(64 + count as usize * 24);
    out.push_str("#EXTM3U\n#EXT-X-VERSION:7\n");
    let _ = writeln!(out, "#EXT-X-TARGETDURATION:{SEGMENT_SECS}");
    out.push_str("#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n");
    out.push_str("#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"init.mp4\"\n");
    let full = f64::from(SEGMENT_SECS);
    for i in 0..count {
        let left = duration_s - f64::from(i) * full;
        let len = left.min(full);
        let _ = writeln!(out, "#EXTINF:{len:.3},\n{i}.m4s");
    }
    out.push_str("#EXT-X-ENDLIST\n");
    out
}

/// What a request under a transcode asks for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Part {
    Playlist,
    Init,
    Segment(u32),
}

/// Parses the last path segment: `index.m3u8`, `init.mp4` or `<n>.m4s`
/// (digits only, no leading zeros).
#[must_use]
pub fn part(name: &str) -> Option<Part> {
    match name {
        "index.m3u8" => Some(Part::Playlist),
        "init.mp4" => Some(Part::Init),
        _ => {
            let n = name.strip_suffix(".m4s")?;
            let canonical = !n.is_empty()
                && n.len() <= 9
                && n.bytes().all(|b| b.is_ascii_digit())
                && (n == "0" || !n.starts_with('0'));
            canonical
                .then(|| n.parse().ok())
                .flatten()
                .map(Part::Segment)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn playlist_covers_the_whole_file() {
        let p = playlist(10.5);
        assert!(p.starts_with("#EXTM3U\n"));
        assert!(p.contains("#EXT-X-TARGETDURATION:4\n"));
        assert!(p.contains("#EXT-X-MAP:URI=\"init.mp4\"\n"));
        assert!(
            p.contains("#EXTINF:4.000,\n0.m4s\n#EXTINF:4.000,\n1.m4s\n#EXTINF:2.500,\n2.m4s\n")
        );
        assert!(p.ends_with("#EXT-X-ENDLIST\n"));
        assert_eq!(segment_count(10.5), 3);
        assert_eq!(segment_count(8.0), 2);
        assert_eq!(segment_count(0.0), 0);
        assert_eq!(segment_count(f64::NAN), 0);
        // A two-hour film: 1800 segments, sum of EXTINF = duration.
        let p = playlist(7200.0);
        let total: f64 = p
            .lines()
            .filter_map(|l| l.strip_prefix("#EXTINF:"))
            .map(|l| l.trim_end_matches(',').parse::<f64>().unwrap())
            .sum();
        assert!((total - 7200.0).abs() < 1e-6);
        assert!(p.contains("\n1799.m4s\n"));
    }

    #[test]
    fn only_known_names_are_parts() {
        assert_eq!(part("index.m3u8"), Some(Part::Playlist));
        assert_eq!(part("init.mp4"), Some(Part::Init));
        assert_eq!(part("0.m4s"), Some(Part::Segment(0)));
        assert_eq!(part("1799.m4s"), Some(Part::Segment(1799)));
        for bad in [
            "",
            ".m4s",
            "01.m4s",
            "-1.m4s",
            "1.m4s.tmp",
            "../1.m4s",
            "init-0.mp4",
            "ffmpeg-0.m3u8",
            "1e3.m4s",
            "9999999999.m4s",
            "+1.m4s",
            " 1.m4s",
        ] {
            assert_eq!(part(bad), None, "{bad}");
        }
    }
}
