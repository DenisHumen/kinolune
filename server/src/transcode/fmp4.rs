// SPDX-License-Identifier: MPL-2.0
//! Just enough of ISO BMFF to place FFmpeg's fragments on the timeline
//! (SRV-010): the video track and its timescale from the init segment,
//! the presentation time of the first video sample of a fragment.

/// The video track of an init segment.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Track {
    pub id: u32,
    /// Ticks per second.
    pub timescale: u32,
}

/// The boxes in `data`: `(type, body)`.
fn boxes(mut data: &[u8]) -> impl Iterator<Item = ([u8; 4], &[u8])> {
    std::iter::from_fn(move || {
        let size = u32::from_be_bytes(data.get(..4)?.try_into().ok()?);
        let kind: [u8; 4] = data.get(4..8)?.try_into().ok()?;
        let (size, header) = match size {
            0 => (data.len(), 8),
            1 => {
                let large = u64::from_be_bytes(data.get(8..16)?.try_into().ok()?);
                (usize::try_from(large).ok()?, 16)
            }
            n => (usize::try_from(n).ok()?, 8),
        };
        if size < header {
            return None;
        }
        // A box cut off at the end of what was read: its start is enough.
        let body = data.get(header..size.min(data.len()).max(header))?;
        data = data.get(size..).unwrap_or_default();
        Some((kind, body))
    })
}

fn child<'a>(data: &'a [u8], kind: &[u8; 4]) -> Option<&'a [u8]> {
    boxes(data).find(|(k, _)| k == kind).map(|(_, b)| b)
}

fn be32(data: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_be_bytes(data.get(at..at + 4)?.try_into().ok()?))
}

fn be64(data: &[u8], at: usize) -> Option<u64> {
    Some(u64::from_be_bytes(data.get(at..at + 8)?.try_into().ok()?))
}

/// The first video track of an init segment (`moov`).
#[must_use]
pub fn video_track(init: &[u8]) -> Option<Track> {
    let moov = child(init, b"moov")?;
    boxes(moov)
        .filter(|(k, _)| k == b"trak")
        .find_map(|(_, trak)| {
            let mdia = child(trak, b"mdia")?;
            let hdlr = child(mdia, b"hdlr")?;
            if hdlr.get(8..12)? != b"vide" {
                return None;
            }
            let tkhd = child(trak, b"tkhd")?;
            let id = if tkhd.first()? == &1 {
                be32(tkhd, 20)?
            } else {
                be32(tkhd, 12)?
            };
            let mdhd = child(mdia, b"mdhd")?;
            let timescale = if mdhd.first()? == &1 {
                be32(mdhd, 20)?
            } else {
                be32(mdhd, 12)?
            };
            (timescale > 0).then_some(Track { id, timescale })
        })
}

/// Presentation time, ms, of the first sample of `track` in the first
/// `moof` of a fragment (`tfdt` plus the sample's composition offset);
/// `data` may be only the start of the file.
#[must_use]
pub fn fragment_start_ms(data: &[u8], track: Track) -> Option<i64> {
    let moof = child(data, b"moof")?;
    let traf = boxes(moof)
        .filter(|(k, _)| k == b"traf")
        .find_map(|(_, traf)| {
            let tfhd = child(traf, b"tfhd")?;
            (be32(tfhd, 4)? == track.id).then_some(traf)
        })?;
    let tfdt = child(traf, b"tfdt")?;
    let decode = if tfdt.first()? == &1 {
        be64(tfdt, 4)?
    } else {
        u64::from(be32(tfdt, 4)?)
    };
    let decode = i64::try_from(decode).ok()?;
    let offset = child(traf, b"trun").and_then(first_offset).unwrap_or(0);
    let ticks = i128::from(decode) + i128::from(offset);
    i64::try_from(ticks * 1000 / i128::from(track.timescale)).ok()
}

/// Composition offset of the first sample of a `trun`, when it has one.
fn first_offset(trun: &[u8]) -> Option<i64> {
    let version = *trun.first()?;
    let flags = be32(trun, 0)? & 0x00FF_FFFF;
    if flags & 0x800 == 0 || be32(trun, 4)? == 0 {
        return None;
    }
    let mut at = 8;
    if flags & 0x1 != 0 {
        at += 4;
    }
    if flags & 0x4 != 0 {
        at += 4;
    }
    for bit in [0x100, 0x200, 0x400] {
        if flags & bit != 0 {
            at += 4;
        }
    }
    let raw = be32(trun, at)?;
    Some(if version == 0 {
        i64::from(raw)
    } else {
        i64::from(raw.cast_signed())
    })
}

/// Joins fragment files into one segment on `out`: the `styp` of the
/// first, then the `moof` and `mdat` pairs of all of them in order. The
/// `sidx` boxes FFmpeg writes index one fragment each, wrong for the
/// joined segment, so they are left out (HLS does not need them).
pub fn join<R: std::io::Read, W: std::io::Write>(
    parts: impl IntoIterator<Item = R>,
    out: &mut W,
) -> std::io::Result<()> {
    use std::io::{Error, ErrorKind, Read as _};
    for (i, mut part) in parts.into_iter().enumerate() {
        loop {
            let mut header = [0u8; 8];
            match part.read_exact(&mut header) {
                Ok(()) => {}
                Err(e) if e.kind() == ErrorKind::UnexpectedEof => break,
                Err(e) => return Err(e),
            }
            let size32 = u32::from_be_bytes([header[0], header[1], header[2], header[3]]);
            let kind = [header[4], header[5], header[6], header[7]];
            let mut large = [0u8; 8];
            let (size, head_len) = match size32 {
                1 => {
                    part.read_exact(&mut large)?;
                    (u64::from_be_bytes(large), 16)
                }
                // To the end of the file: only the last box can be so.
                0 => (u64::MAX, 8),
                n => (u64::from(n), 8),
            };
            if size < head_len {
                return Err(Error::new(ErrorKind::InvalidData, "bad box size"));
            }
            let keep = match &kind {
                b"sidx" => false,
                b"styp" => i == 0,
                _ => true,
            };
            let want = size.saturating_sub(head_len);
            let mut body = (&mut part).take(want);
            let copied = if keep {
                out.write_all(&header)?;
                if head_len == 16 {
                    out.write_all(&large)?;
                }
                std::io::copy(&mut body, out)?
            } else {
                std::io::copy(&mut body, &mut std::io::sink())?
            };
            if size != u64::MAX && copied != want {
                return Err(Error::new(ErrorKind::UnexpectedEof, "truncated box"));
            }
        }
    }
    out.flush()
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn mp4box(kind: &[u8; 4], body: &[u8]) -> Vec<u8> {
        let mut out = ((body.len() + 8) as u32).to_be_bytes().to_vec();
        out.extend_from_slice(kind);
        out.extend_from_slice(body);
        out
    }

    fn full(version: u8, flags: u32, rest: &[u8]) -> Vec<u8> {
        let mut out = ((u32::from(version) << 24) | flags).to_be_bytes().to_vec();
        out.extend_from_slice(rest);
        out
    }

    fn trak(id: u32, handler: &[u8; 4], timescale: u32) -> Vec<u8> {
        let mut tkhd = vec![0u8; 8];
        tkhd.extend_from_slice(&id.to_be_bytes());
        tkhd.extend_from_slice(&[0u8; 68]);
        let mut mdhd = vec![0u8; 8];
        mdhd.extend_from_slice(&timescale.to_be_bytes());
        mdhd.extend_from_slice(&[0u8; 8]);
        let mut hdlr = vec![0u8; 4];
        hdlr.extend_from_slice(handler);
        hdlr.extend_from_slice(&[0u8; 13]);
        let mdia = [
            mp4box(b"mdhd", &full(0, 0, &mdhd)),
            mp4box(b"hdlr", &full(0, 0, &hdlr)),
        ]
        .concat();
        mp4box(
            b"trak",
            &[mp4box(b"tkhd", &full(0, 3, &tkhd)), mp4box(b"mdia", &mdia)].concat(),
        )
    }

    /// An init segment: audio track 1, video track 2 (`timescale`).
    pub(crate) fn init(timescale: u32) -> Vec<u8> {
        let moov = [
            mp4box(b"mvhd", &[0u8; 100]),
            trak(1, b"soun", 48_000),
            trak(2, b"vide", timescale),
        ]
        .concat();
        [
            mp4box(b"ftyp", b"iso5\0\0\0\x01iso6mp41"),
            mp4box(b"moov", &moov),
        ]
        .concat()
    }

    /// A fragment: audio traf, then video traf at `decode` ticks with a
    /// first composition offset `cto`.
    pub(crate) fn fragment(decode: u64, cto: u32) -> Vec<u8> {
        let traf = |id: u32, decode: u64, trun: Vec<u8>| {
            mp4box(
                b"traf",
                &[
                    mp4box(b"tfhd", &full(0, 0x2_0000, &id.to_be_bytes())),
                    mp4box(b"tfdt", &full(1, 0, &decode.to_be_bytes())),
                    mp4box(b"trun", &trun),
                ]
                .concat(),
            )
        };
        // data offset, first sample flags; per sample duration, size, cto.
        let mut video = 2u32.to_be_bytes().to_vec();
        video.extend_from_slice(&100i32.to_be_bytes());
        video.extend_from_slice(&0u32.to_be_bytes());
        for c in [cto, 0] {
            video.extend_from_slice(&512u32.to_be_bytes());
            video.extend_from_slice(&1000u32.to_be_bytes());
            video.extend_from_slice(&c.to_be_bytes());
        }
        let moof = [
            mp4box(b"mfhd", &full(0, 0, &1u32.to_be_bytes())),
            traf(1, 1, full(0, 0x1, &[0, 0, 0, 0, 0, 0, 0, 0])),
            traf(
                2,
                decode,
                full(1, 0x1 | 0x4 | 0x100 | 0x200 | 0x800, &video),
            ),
        ]
        .concat();
        [
            mp4box(b"styp", b"msdh\0\0\0\0msdhmsix"),
            mp4box(b"moof", &moof),
            mp4box(b"mdat", &[0u8; 64]),
        ]
        .concat()
    }

    #[test]
    fn finds_the_video_track_and_the_first_picture_time() {
        let track = video_track(&init(16_000)).unwrap();
        assert_eq!(
            track,
            Track {
                id: 2,
                timescale: 16_000
            }
        );
        // dts 56.583 s + 2 frames of reorder delay = pts 56.666 s.
        let frag = fragment(56_583 * 16, 83 * 16);
        assert_eq!(fragment_start_ms(&frag, track), Some(56_666));
        // Only the start of the file is read: the mdat is cut off.
        assert_eq!(
            fragment_start_ms(&frag[..frag.len() - 40], track),
            Some(56_666)
        );
        // No video in the fragment.
        let audio_only = Track { id: 7, ..track };
        assert_eq!(fragment_start_ms(&frag, audio_only), None);
    }

    #[test]
    fn joined_fragments_keep_one_styp_and_no_sidx() {
        let sidx = mp4box(b"sidx", &[0u8; 24]);
        let frag = |d: u64| {
            let f = fragment(d, 0);
            // styp, sidx, sidx, moof, mdat — as FFmpeg's HLS muxer writes.
            let styp_len = 8 + 16;
            [&f[..styp_len], &sidx, &sidx, &f[styp_len..]].concat()
        };
        let (a, b) = (frag(1000), frag(2000));
        let mut out = Vec::new();
        join([a.as_slice(), b.as_slice()], &mut out).unwrap();
        let kinds: Vec<[u8; 4]> = boxes(&out).map(|(k, _)| k).collect();
        assert_eq!(
            kinds,
            vec![*b"styp", *b"moof", *b"mdat", *b"moof", *b"mdat"]
        );
        let track = Track {
            id: 2,
            timescale: 1000,
        };
        assert_eq!(fragment_start_ms(&out, track), Some(1000));
        // Truncated input is an error, not a panic.
        let mut out = Vec::new();
        assert!(join([&a[..a.len() - 3]], &mut out).is_err());
        assert!(
            join(
                [&[0u8, 0, 0, 4, b'x', b'x', b'x', b'x'][..]],
                &mut Vec::new()
            )
            .is_err()
        );
    }

    #[test]
    fn garbage_never_panics() {
        assert_eq!(video_track(b""), None);
        assert_eq!(video_track(&[0, 0, 0, 1, b'm', b'o', b'o', b'v']), None);
        let frag = fragment(1000, 0);
        let track = Track {
            id: 2,
            timescale: 1000,
        };
        for cut in 0..frag.len() {
            let _ = fragment_start_ms(&frag[..cut], track);
        }
        for i in 0..frag.len() {
            let mut bad = frag.clone();
            bad[i] ^= 0xA5;
            let _ = fragment_start_ms(&bad, track);
        }
        let init = init(90_000);
        for i in 0..init.len() {
            let mut bad = init.clone();
            bad[i] ^= 0x5A;
            let _ = video_track(&bad);
        }
    }
}
