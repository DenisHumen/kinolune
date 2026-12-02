// SPDX-License-Identifier: MPL-2.0
//! The HLS playlist of a session, written before any segment exists
//! (research 04 §1.5), so a player can seek anywhere at once and the
//! server starts FFmpeg at that segment.
//!
//! - A transcode places keyframes itself: every segment is
//!   [`SEGMENT_SECS`] long on the file's timeline ([`Timeline::uniform`]).
//! - A remux copies the video, so a segment can only start on one of the
//!   file's keyframes: each one starts on the first keyframe at least
//!   [`SEGMENT_SECS`] after the previous start ([`Timeline::keyframes`],
//!   SRV-010).

use std::fmt::Write as _;

use super::args::SEGMENT_SECS;

/// A last remux segment shorter than this joins the one before it, ms.
const MIN_TAIL_MS: u64 = 1_000;

/// Where the segments of a session start and end on the file's timeline.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Timeline {
    /// Start of every segment, ms, ascending; the first is 0.
    starts_ms: Vec<u64>,
    /// End of the last segment, ms.
    end_ms: u64,
}

fn duration_ms(duration_s: f64) -> u64 {
    if duration_s.is_finite() && duration_s > 0.0 {
        // Lossless for any real duration; saturates for absurd ones.
        (duration_s * 1000.0).round() as u64
    } else {
        0
    }
}

impl Timeline {
    /// Segments of [`SEGMENT_SECS`] from 0 (the last one shorter).
    #[must_use]
    pub fn uniform(duration_s: f64) -> Self {
        let end_ms = duration_ms(duration_s);
        let step = u64::from(SEGMENT_SECS) * 1000;
        let count = end_ms.div_ceil(step).min(u64::from(u32::MAX));
        Self {
            starts_ms: (0..count).map(|i| i * step).collect(),
            end_ms,
        }
    }

    /// Segments starting on `keyframes` (ms, sorted): each on the first
    /// keyframe at least [`SEGMENT_SECS`] after the previous start.
    #[must_use]
    pub fn keyframes(duration_s: f64, keyframes: &[u64]) -> Self {
        let end_ms = duration_ms(duration_s);
        if end_ms == 0 {
            return Self::uniform(0.0);
        }
        let step = u64::from(SEGMENT_SECS) * 1000;
        let mut starts_ms = vec![0];
        for &k in keyframes {
            if k >= end_ms {
                break;
            }
            if k >= starts_ms[starts_ms.len() - 1] + step {
                starts_ms.push(k);
            }
        }
        if starts_ms.len() > 1 && end_ms - starts_ms[starts_ms.len() - 1] < MIN_TAIL_MS {
            starts_ms.pop();
        }
        Self { starts_ms, end_ms }
    }

    /// Number of segments.
    #[must_use]
    pub fn len(&self) -> u32 {
        u32::try_from(self.starts_ms.len()).unwrap_or(u32::MAX)
    }

    /// No segments (a file without duration).
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.starts_ms.is_empty()
    }

    /// Start of segment `n`, ms.
    #[must_use]
    pub fn start_ms(&self, n: u32) -> u64 {
        self.starts_ms
            .get(n as usize)
            .copied()
            .unwrap_or(self.end_ms)
    }

    /// Length of segment `n`, ms.
    #[must_use]
    pub fn len_ms(&self, n: u32) -> u64 {
        let next = self
            .starts_ms
            .get(n as usize + 1)
            .copied()
            .unwrap_or(self.end_ms);
        next.saturating_sub(self.start_ms(n))
    }

    /// The segment that plays at `ms` (the last one past the end).
    #[must_use]
    pub fn at(&self, ms: u64) -> u32 {
        let n = self.starts_ms.partition_point(|&s| s <= ms);
        u32::try_from(n.saturating_sub(1)).unwrap_or(u32::MAX)
    }

    /// A VOD playlist of fMP4 segments `0.m4s` … with the init segment
    /// `init.mp4`; URIs are relative to the playlist.
    #[must_use]
    pub fn playlist(&self) -> String {
        let count = self.len();
        let longest = (0..count).map(|n| self.len_ms(n)).max().unwrap_or(0);
        // EXTINF rounded to the nearest second must not exceed it.
        let target = longest.div_ceil(1000).max(u64::from(SEGMENT_SECS));
        let mut out = String::with_capacity(64 + count as usize * 24);
        out.push_str("#EXTM3U\n#EXT-X-VERSION:7\n");
        let _ = writeln!(out, "#EXT-X-TARGETDURATION:{target}");
        out.push_str("#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n");
        out.push_str("#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"init.mp4\"\n");
        for i in 0..count {
            let len = self.len_ms(i);
            let _ = writeln!(out, "#EXTINF:{}.{:03},\n{i}.m4s", len / 1000, len % 1000);
        }
        out.push_str("#EXT-X-ENDLIST\n");
        out
    }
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
        let t = Timeline::uniform(10.5);
        let p = t.playlist();
        assert!(p.starts_with("#EXTM3U\n"));
        assert!(p.contains("#EXT-X-TARGETDURATION:4\n"));
        assert!(p.contains("#EXT-X-MAP:URI=\"init.mp4\"\n"));
        assert!(
            p.contains("#EXTINF:4.000,\n0.m4s\n#EXTINF:4.000,\n1.m4s\n#EXTINF:2.500,\n2.m4s\n")
        );
        assert!(p.ends_with("#EXT-X-ENDLIST\n"));
        assert_eq!(t.len(), 3);
        assert_eq!(Timeline::uniform(8.0).len(), 2);
        assert!(Timeline::uniform(0.0).is_empty());
        assert!(Timeline::uniform(f64::NAN).is_empty());
        assert_eq!(
            (t.at(0), t.at(3_999), t.at(4_000), t.at(99_000)),
            (0, 0, 1, 2)
        );
        // A two-hour film: 1800 segments, sum of EXTINF = duration.
        let p = Timeline::uniform(7200.0).playlist();
        let total: f64 = p
            .lines()
            .filter_map(|l| l.strip_prefix("#EXTINF:"))
            .map(|l| l.trim_end_matches(',').parse::<f64>().unwrap())
            .sum();
        assert!((total - 7200.0).abs() < 1e-6);
        assert!(p.contains("\n1799.m4s\n"));
    }

    #[test]
    fn remux_segments_start_on_keyframes() {
        // Keyframes of x265 with scene cuts: irregular, up to 10.4 s apart.
        let kf = [
            0, 2_000, 3_500, 4_100, 8_917, 13_458, 14_000, 25_000, 35_417, 35_900,
        ];
        let t = Timeline::keyframes(36.5, &kf);
        assert_eq!(t.starts_ms, vec![0, 4_100, 8_917, 13_458, 25_000, 35_417]);
        assert_eq!(t.len_ms(4), 10_417);
        assert_eq!(t.len_ms(5), 1_083);
        assert_eq!(t.at(13_457), 2);
        assert_eq!(t.at(13_458), 3);
        let p = t.playlist();
        // The longest segment (11.542 s) sets the target duration.
        assert!(p.contains("#EXT-X-TARGETDURATION:12\n"), "{p}");
        assert!(p.contains("#EXTINF:4.100,\n0.m4s\n#EXTINF:4.817,\n1.m4s\n"));
        let total: u64 = (0..t.len()).map(|n| t.len_ms(n)).sum();
        assert_eq!(total, 36_500);
        // A tail under a second joins the last segment.
        let t = Timeline::keyframes(35.9, &kf);
        assert_eq!(t.starts_ms, vec![0, 4_100, 8_917, 13_458, 25_000]);
        assert_eq!(t.len_ms(4), 10_900);
        // No keyframes past 0, no duration.
        assert_eq!(Timeline::keyframes(3.0, &[0]).len(), 1);
        assert!(Timeline::keyframes(0.0, &kf).is_empty());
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
