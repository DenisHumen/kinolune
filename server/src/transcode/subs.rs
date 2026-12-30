// SPDX-License-Identifier: MPL-2.0
//! Subtitles inside a film stay in its lower quality (SRV-031): the text
//! track the person reads travels in the HLS segments themselves, as 3GPP
//! timed text (`tx3g`). Players built on FFmpeg read it there; they read no
//! subtitle playlist, and a whole subtitle file could only be had by reading
//! the whole film first.
//!
//! FFmpeg writes the cues next to its segments (`subs-<run>.vtt`). When a
//! segment is served, its cues go in front of its pictures: a track of its
//! own in the init segment, a `moof` and `mdat` of its own in each segment,
//! as long as the segment, so a line ends when it should and a player that
//! seeks into it still shows it. The files on disk stay as FFmpeg made them.
//! Pictures of text (PGS, DVD) are no text: they are drawn into the video
//! ([`super::hwaccel::VideoSetup::filter_with_pictures`]).

use std::collections::BTreeSet;

/// Ticks per second of the text track.
const TIMESCALE: u32 = 1000;
/// Text of one sample at most (its length is a `u16`), and more than a
/// screen holds.
const MAX_TEXT: usize = 4096;

/// Whether subtitles of `codec` are text.
#[must_use]
pub fn is_text(codec: &str) -> bool {
    matches!(
        codec,
        "subrip" | "srt" | "ass" | "ssa" | "webvtt" | "mov_text" | "text"
    )
}

/// Whether subtitles of `codec` are pictures FFmpeg can draw into the video.
#[must_use]
pub fn is_picture(codec: &str) -> bool {
    matches!(
        codec,
        "hdmv_pgs_subtitle" | "dvd_subtitle" | "dvb_subtitle" | "xsub"
    )
}

/// One line of the subtitles, ms on the file's timeline.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Cue {
    pub start_ms: u64,
    pub end_ms: u64,
    pub text: String,
}

/// `[hh:]mm:ss.mmm`.
fn time(text: &str) -> Option<u64> {
    let (rest, ms) = text.trim().split_once('.')?;
    let mut s = 0u64;
    for part in rest.split(':') {
        s = s.checked_mul(60)?.checked_add(part.parse().ok()?)?;
    }
    s.checked_mul(1000)?.checked_add(ms.parse().ok()?)
}

/// Text without WebVTT tags and escapes.
fn plain(line: &str) -> String {
    let mut out = String::with_capacity(line.len());
    let mut rest = line;
    while let Some(at) = rest.find('<') {
        out.push_str(&rest[..at]);
        match rest[at..].find('>') {
            Some(end) => rest = &rest[at + end + 1..],
            None => {
                out.push_str(&rest[at..]);
                rest = "";
            }
        }
    }
    out.push_str(rest);
    out.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&nbsp;", " ")
        .replace("&lrm;", "")
        .replace("&rlm;", "")
        .replace("&amp;", "&")
}

/// The cues of a WebVTT file FFmpeg may still be writing: the last one
/// counts only when it is whole.
#[must_use]
pub fn cues(vtt: &str) -> BTreeSet<Cue> {
    let mut out = BTreeSet::new();
    let text = vtt.replace("\r\n", "\n");
    // A cue ends with an empty line.
    let whole = text.rfind("\n\n").map_or("", |end| &text[..end]);
    let whole = if text.ends_with('\n') { &text } else { whole };
    for block in whole.split("\n\n") {
        let mut lines = block.lines().skip_while(|l| !l.contains(" --> "));
        let Some((from, to)) = lines.next().and_then(|l| l.split_once(" --> ")) else {
            continue;
        };
        let to = to.split_whitespace().next().unwrap_or_default();
        let (Some(start_ms), Some(end_ms)) = (time(from), time(to)) else {
            continue;
        };
        let text = lines.map(plain).collect::<Vec<_>>().join("\n");
        if end_ms > start_ms && !text.trim().is_empty() {
            out.insert(Cue {
                start_ms,
                end_ms,
                text: text.trim().to_owned(),
            });
        }
    }
    out
}

/// What is on the screen from `start_ms` to `end_ms`: `(length ms, text)`
/// one after another without a gap, an empty text where nothing is said.
fn samples(cues: &BTreeSet<Cue>, start_ms: u64, end_ms: u64) -> Vec<(u32, String)> {
    let here: Vec<&Cue> = cues
        .iter()
        .filter(|c| c.start_ms < end_ms && c.end_ms > start_ms)
        .collect();
    let mut marks: BTreeSet<u64> = [start_ms, end_ms].into();
    for c in &here {
        marks.insert(c.start_ms.max(start_ms));
        marks.insert(c.end_ms.min(end_ms));
    }
    let marks: Vec<u64> = marks.into_iter().collect();
    let mut out: Vec<(u32, String)> = Vec::new();
    for w in marks.windows(2) {
        let mut lines: Vec<&str> = Vec::new();
        for c in &here {
            if c.start_ms <= w[0] && c.end_ms >= w[1] && !lines.contains(&c.text.as_str()) {
                lines.push(&c.text);
            }
        }
        let mut text = lines.join("\n");
        if text.len() > MAX_TEXT {
            let mut end = MAX_TEXT;
            while !text.is_char_boundary(end) {
                end -= 1;
            }
            text.truncate(end);
        }
        let len = u32::try_from(w[1] - w[0]).unwrap_or(u32::MAX);
        match out.last_mut() {
            Some((l, t)) if *t == text => *l = l.saturating_add(len),
            _ => out.push((len, text)),
        }
    }
    out
}

fn boxed(kind: &[u8; 4], parts: &[&[u8]]) -> Vec<u8> {
    let len = 8 + parts.iter().map(|p| p.len()).sum::<usize>();
    let mut out = Vec::with_capacity(len);
    out.extend(u32::try_from(len).unwrap_or(u32::MAX).to_be_bytes());
    out.extend(kind);
    for p in parts {
        out.extend(*p);
    }
    out
}

fn words(words: &[u32]) -> Vec<u8> {
    words.iter().flat_map(|w| w.to_be_bytes()).collect()
}

/// The top boxes of `data` as `(type, start, end)`; `None` if one is cut.
fn spans(data: &[u8]) -> Option<Vec<([u8; 4], usize, usize)>> {
    let mut out = Vec::new();
    let mut at = 0;
    while at < data.len() {
        let size = u32::from_be_bytes(data.get(at..at + 4)?.try_into().ok()?);
        let kind: [u8; 4] = data.get(at + 4..at + 8)?.try_into().ok()?;
        let len = match size {
            0 => data.len() - at,
            1 => {
                let large = u64::from_be_bytes(data.get(at + 8..at + 16)?.try_into().ok()?);
                usize::try_from(large).ok()?
            }
            n => usize::try_from(n).ok()?,
        };
        let end = at
            .checked_add(len)
            .filter(|e| len >= 8 && *e <= data.len())?;
        out.push((kind, at, end));
        at = end;
    }
    Some(out)
}

/// The language as `mdhd` packs it: three letters of ISO 639-2.
fn language(tag: Option<&str>) -> u16 {
    let tag = tag.unwrap_or_default().trim().to_ascii_lowercase();
    let three = match tag.split(['-', '_']).next().unwrap_or_default() {
        "ru" => "rus",
        "uk" => "ukr",
        "en" => "eng",
        "de" => "deu",
        "fr" => "fra",
        "es" => "spa",
        "it" => "ita",
        "pt" => "por",
        "pl" => "pol",
        "ja" => "jpn",
        "zh" => "zho",
        "ko" => "kor",
        t if t.len() == 3 && t.bytes().all(|b| b.is_ascii_lowercase()) => t,
        _ => "und",
    };
    three
        .bytes()
        .fold(0, |sum, b| (sum << 5) | u16::from(b - 0x60))
}

/// The id of the text track: one after the tracks of `init`.
#[must_use]
pub fn track_id(init: &[u8]) -> Option<u32> {
    let (_, from, to) = *spans(init)?.iter().find(|(k, ..)| k == b"moov")?;
    let moov = &init[from + 8..to];
    let tracks = spans(moov)?.iter().filter(|(k, ..)| k == b"trak").count();
    // FFmpeg numbers them from 1.
    u32::try_from(tracks + 1).ok()
}

/// `init` with a text track; `None` when it is not an init segment.
#[must_use]
pub fn with_track(init: &[u8], tag: Option<&str>) -> Option<Vec<u8>> {
    let id = track_id(init)?;
    let (_, from, to) = *spans(init)?.iter().find(|(k, ..)| k == b"moov")?;
    let moov = &init[from + 8..to];
    let inner = spans(moov)?;
    let (_, _, tracks_end) = *inner.iter().rfind(|(k, ..)| k == b"trak")?;
    let (_, mvex_at, mvex_end) = *inner.iter().find(|(k, ..)| k == b"mvex")?;
    if mvex_at < tracks_end {
        return None;
    }

    let mut tkhd = words(&[3, 0, 0, id, 0, 0, 0, 0, 0, 0]);
    tkhd.extend(words(&[
        0x1_0000,
        0,
        0,
        0,
        0x1_0000,
        0,
        0,
        0,
        0x4000_0000,
        0,
        0,
    ]));
    let mut mdhd = words(&[0, 0, 0, TIMESCALE, 0]);
    mdhd.extend(language(tag).to_be_bytes());
    mdhd.extend([0, 0]);
    let mut hdlr = words(&[0, 0]);
    hdlr.extend(b"sbtl");
    hdlr.extend(words(&[0, 0, 0]));
    hdlr.extend(b"SubtitleHandler\0");
    let url = boxed(b"url ", &[&words(&[1])]);
    let dref = boxed(b"dref", &[&words(&[0, 1]), &url]);
    // Reserved, data reference 1; bottom centre, white on nothing, the
    // whole frame, font 1.
    let mut entry = vec![0, 0, 0, 0, 0, 0, 0, 1];
    entry.extend(words(&[0]));
    entry.extend([1, 0xff]);
    entry.extend(words(&[0, 0, 0]));
    entry.extend([0, 0, 0, 0, 0, 1, 0, 16, 0xff, 0xff, 0xff, 0xff]);
    let fonts = boxed(b"ftab", &[&[0, 1, 0, 1, 5], b"Arial"]);
    let tx3g = boxed(b"tx3g", &[&entry, &fonts]);
    let none = words(&[0, 0]);
    let stbl = boxed(
        b"stbl",
        &[
            &boxed(b"stsd", &[&words(&[0, 1]), &tx3g]),
            &boxed(b"stts", &[&none]),
            &boxed(b"stsc", &[&none]),
            &boxed(b"stsz", &[&words(&[0, 0, 0])]),
            &boxed(b"stco", &[&none]),
        ],
    );
    let minf = boxed(
        b"minf",
        &[
            &boxed(b"nmhd", &[&words(&[0])]),
            &boxed(b"dinf", &[&dref]),
            &stbl,
        ],
    );
    let mdia = boxed(
        b"mdia",
        &[&boxed(b"mdhd", &[&mdhd]), &boxed(b"hdlr", &[&hdlr]), &minf],
    );
    let trak = boxed(b"trak", &[&boxed(b"tkhd", &[&tkhd]), &mdia]);
    let trex = boxed(b"trex", &[&words(&[0, id, 1, 0, 0, 0])]);
    let mvex = boxed(b"mvex", &[&moov[mvex_at + 8..mvex_end], &trex]);
    let moov = boxed(
        b"moov",
        &[
            &moov[..tracks_end],
            &trak,
            &moov[tracks_end..mvex_at],
            &mvex,
            &moov[mvex_end..],
        ],
    );
    Some([&init[..from], &moov, &init[to..]].concat())
}

/// `segment`, which plays from `start_ms` to `end_ms`, with its cues in
/// track `id`; `None` when it is not a segment.
#[must_use]
pub fn with_cues(
    segment: &[u8],
    id: u32,
    cues: &BTreeSet<Cue>,
    (start_ms, end_ms): (u64, u64),
) -> Option<Vec<u8>> {
    let first = *spans(segment)?.first()?;
    // In front of the pictures, after the type of the file.
    let at = if &first.0 == b"styp" { first.2 } else { 0 };
    let samples = samples(cues, start_ms, end_ms);
    let count = u32::try_from(samples.len()).ok()?;
    let mut data = Vec::new();
    let mut sizes = Vec::new();
    for (len, text) in &samples {
        data.extend(u16::try_from(text.len()).ok()?.to_be_bytes());
        data.extend(text.as_bytes());
        sizes.push([*len, u32::try_from(text.len() + 2).ok()?]);
    }
    // The offset of the text from the start of the `moof` is known once the
    // `moof` is made: its length does not depend on it.
    let moof = |offset: u32| {
        let mut trun = words(&[0x0301, count, offset]);
        trun.extend(sizes.iter().flat_map(|s| words(s)));
        let mut tfdt = words(&[0x0100_0000]);
        tfdt.extend(start_ms.to_be_bytes());
        let traf = boxed(
            b"traf",
            &[
                &boxed(b"tfhd", &[&words(&[0x0002_0000, id])]),
                &boxed(b"tfdt", &[&tfdt]),
                &boxed(b"trun", &[&trun]),
            ],
        );
        boxed(b"moof", &[&boxed(b"mfhd", &[&words(&[0, 1])]), &traf])
    };
    let len = u32::try_from(moof(0).len()).ok()?;
    Some(
        [
            &segment[..at],
            &moof(len + 8),
            &boxed(b"mdat", &[&data]),
            &segment[at..],
        ]
        .concat(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    const VTT: &str = "WEBVTT\n\n00:01.000 --> 00:03.000\nFirst line\n\n\
                       59:59.500 --> 01:00:04.000 line:0\n<i>Tom</i> &amp; Jerry\nTwo\n\n\
                       01:00:09.000 --> 01:00:10.000\nhalf writ";

    fn cue(start_ms: u64, end_ms: u64, text: &str) -> Cue {
        Cue {
            start_ms,
            end_ms,
            text: text.into(),
        }
    }

    #[test]
    fn cues_are_read_while_they_are_written() {
        let got: Vec<Cue> = cues(VTT).into_iter().collect();
        assert_eq!(
            got,
            [
                cue(1_000, 3_000, "First line"),
                cue(3_599_500, 3_604_000, "Tom & Jerry\nTwo"),
            ]
        );
        assert_eq!(cues(&format!("{VTT}ten\n")).len(), 3);
        assert!(cues("").is_empty());
        assert!(cues("WEBVTT\n\nnonsense --> 5\nx\n\n").is_empty());
    }

    #[test]
    fn a_segment_is_covered_without_a_gap() {
        let all: BTreeSet<Cue> = [cue(1_000, 5_000, "a"), cue(3_000, 3_500, "b")].into();
        let text = |s: &[(u32, &str)]| -> Vec<(u32, String)> {
            s.iter().map(|(l, t)| (*l, (*t).to_owned())).collect()
        };
        assert_eq!(
            samples(&all, 0, 4_000),
            text(&[(1_000, ""), (2_000, "a"), (500, "a\nb"), (500, "a")])
        );
        // A line that began before goes on.
        assert_eq!(
            samples(&all, 4_000, 8_000),
            text(&[(1_000, "a"), (3_000, "")])
        );
        assert_eq!(samples(&all, 8_000, 12_000), text(&[(4_000, "")]));
    }

    #[test]
    fn other_bytes_are_left_alone() {
        assert_eq!(with_track(b"not a film", None), None);
        assert_eq!(with_cues(b"short", 3, &BTreeSet::new(), (0, 1)), None);
        assert_eq!(language(Some("rus")), language(Some("ru-RU")));
        assert_eq!(language(None), 0x55c4);
    }
}
