// SPDX-License-Identifier: MPL-2.0
//! What the engine reads from a track's tags: ReplayGain, R128 (Opus),
//! `iTunSMPB` gapless info and the album the track belongs to.

use std::collections::BTreeMap;

/// The gapless info iTunes writes into `iTunSMPB`: encoder delay
/// (priming), padding and the number of real samples.
///
/// libavformat's MP4 demuxer already drops the priming it names (and MP4
/// edit lists do the same), but it keeps the padding at the end; the
/// engine cuts the track after [`samples`](Self::samples) frames.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ITunSmpb {
    /// Encoder delay in frames.
    pub priming: u32,
    /// Encoder padding at the end in frames.
    pub padding: u32,
    /// Real frames of the track.
    pub samples: u64,
}

impl ITunSmpb {
    /// Parses ` 00000000 00000840 000001CA 00000000003F31F6 …` (hex
    /// fields: reserved, priming, padding, sample count).
    #[must_use]
    pub fn parse(value: &str) -> Option<Self> {
        let mut fields = value.split_ascii_whitespace();
        let _reserved = fields.next()?;
        let priming = u32::from_str_radix(fields.next()?, 16).ok()?;
        let padding = u32::from_str_radix(fields.next()?, 16).ok()?;
        let samples = u64::from_str_radix(fields.next()?, 16).ok()?;
        (samples > 0).then_some(Self {
            priming,
            padding,
            samples,
        })
    }
}

/// A gain and the peak it was measured with.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Gain {
    /// Gain in dB relative to the ReplayGain reference (−18 LUFS).
    pub db: f32,
    /// Sample peak (1.0 = full scale), if known.
    pub peak: Option<f32>,
}

/// Tags of one track as the engine needs them.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct TrackTags {
    /// Album, as tagged.
    pub album: Option<String>,
    /// Album artist, as tagged.
    pub album_artist: Option<String>,
    /// Track gain: `REPLAYGAIN_TRACK_*`, else `R128_TRACK_GAIN`.
    pub track_gain: Option<Gain>,
    /// Album gain: `REPLAYGAIN_ALBUM_*`, else `R128_ALBUM_GAIN`.
    pub album_gain: Option<Gain>,
    /// `iTunSMPB`, if the file has it.
    pub itunsmpb: Option<ITunSmpb>,
}

/// R128 gains (Opus, RFC 7845 §5.2.1) are relative to −23 LUFS,
/// ReplayGain 2 to −18 LUFS.
const R128_TO_REPLAYGAIN_DB: f32 = 5.0;

impl TrackTags {
    /// Reads the tags from a map with lower-case keys (as
    /// `pa_probe::AudioReader::tags` gives them).
    #[must_use]
    pub fn from_map(tags: &BTreeMap<String, String>) -> Self {
        let get = |k: &str| {
            tags.get(k)
                .map(|v| v.trim())
                .filter(|v| !v.is_empty())
                .map(str::to_owned)
        };
        let rg = |gain: &str, peak: &str| {
            get(gain).and_then(|g| parse_db(&g)).map(|db| Gain {
                db,
                peak: get(peak)
                    .and_then(|p| p.parse::<f32>().ok())
                    .filter(|p| p.is_finite() && *p > 0.0),
            })
        };
        let r128 = |key: &str| {
            get(key)
                .and_then(|v| v.parse::<i32>().ok())
                .map(|q78| Gain {
                    db: q78 as f32 / 256.0 + R128_TO_REPLAYGAIN_DB,
                    peak: None,
                })
        };
        Self {
            album: get("album"),
            album_artist: get("album_artist").or_else(|| get("albumartist")),
            track_gain: rg("replaygain_track_gain", "replaygain_track_peak")
                .or_else(|| r128("r128_track_gain")),
            album_gain: rg("replaygain_album_gain", "replaygain_album_peak")
                .or_else(|| r128("r128_album_gain")),
            itunsmpb: get("itunsmpb").and_then(|v| ITunSmpb::parse(&v)),
        }
    }

    /// Key of the album for "same album" decisions: album and album
    /// artist, case-folded; `None` without an album tag.
    #[must_use]
    pub fn album_key(&self) -> Option<String> {
        let album = self.album.as_deref()?.trim().to_lowercase();
        if album.is_empty() {
            return None;
        }
        let artist = self
            .album_artist
            .as_deref()
            .unwrap_or("")
            .trim()
            .to_lowercase();
        Some(format!("{album}\u{1f}{artist}"))
    }
}

/// `-6.54 dB`, `+1.2 dB`, `-6.54` → dB.
fn parse_db(v: &str) -> Option<f32> {
    let v = v.trim();
    let v = v
        .strip_suffix("dB")
        .or_else(|| v.strip_suffix("db"))
        .or_else(|| v.strip_suffix("DB"))
        .unwrap_or(v)
        .trim();
    let v = v.strip_prefix('+').unwrap_or(v);
    v.parse::<f32>().ok().filter(|g| g.is_finite())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn map(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
        pairs
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect()
    }

    #[test]
    fn replaygain_tags() {
        let t = TrackTags::from_map(&map(&[
            ("replaygain_track_gain", "-6.54 dB"),
            ("replaygain_track_peak", "0.988"),
            ("replaygain_album_gain", "+1.25 dB"),
            ("album", "Kind of Blue"),
            ("album_artist", "Miles Davis"),
        ]));
        assert_eq!(
            t.track_gain,
            Some(Gain {
                db: -6.54,
                peak: Some(0.988)
            })
        );
        assert_eq!(
            t.album_gain,
            Some(Gain {
                db: 1.25,
                peak: None
            })
        );
        assert_eq!(
            t.album_key().as_deref(),
            Some("kind of blue\u{1f}miles davis")
        );
    }

    #[test]
    fn r128_of_opus() {
        // −1.5 dB relative to −23 LUFS (Q7.8) = +3.5 dB ReplayGain.
        let t = TrackTags::from_map(&map(&[
            ("r128_track_gain", "-384"),
            ("r128_album_gain", "256"),
        ]));
        assert_eq!(t.track_gain.map(|g| g.db), Some(3.5));
        assert_eq!(t.album_gain.map(|g| g.db), Some(6.0));
        assert_eq!(t.track_gain.and_then(|g| g.peak), None);
        // ReplayGain tags win over R128.
        let t = TrackTags::from_map(&map(&[
            ("r128_track_gain", "-384"),
            ("replaygain_track_gain", "-2 dB"),
        ]));
        assert_eq!(t.track_gain.map(|g| g.db), Some(-2.0));
    }

    #[test]
    fn itunsmpb() {
        let v = " 00000000 00000840 000001CA 00000000003F31F6 00000000 00000000";
        assert_eq!(
            ITunSmpb::parse(v),
            Some(ITunSmpb {
                priming: 0x840,
                padding: 0x1CA,
                samples: 0x003F_31F6
            })
        );
        assert_eq!(ITunSmpb::parse("garbage"), None);
        assert_eq!(ITunSmpb::parse(" 0 840 1CA 0"), None);
        let t = TrackTags::from_map(&map(&[("itunsmpb", v)]));
        assert_eq!(t.itunsmpb.map(|s| s.samples), Some(0x003F_31F6));
    }

    #[test]
    fn junk_is_ignored() {
        let t = TrackTags::from_map(&map(&[
            ("replaygain_track_gain", "loud"),
            ("replaygain_album_gain", "nan dB"),
            ("album", "  "),
        ]));
        assert_eq!(t, TrackTags::default());
        assert_eq!(t.album_key(), None);
    }
}
