// SPDX-License-Identifier: MPL-2.0
//! Where the keyframes of a file's video are (SRV-010).
//!
//! A remux copies the video, so its HLS segments can only start on the
//! file's own keyframes, and the playlist (written before FFmpeg runs)
//! needs to know them. Two sources:
//!
//! - **Matroska `Cues`** — the index a muxer writes for seeking; read with
//!   a few small reads (EBML header, `SeekHead`, `Info`, `Tracks`,
//!   `Cues`), however large the file is. `mkvmerge`, MakeMKV and FFmpeg
//!   write a cue for the keyframes of video tracks.
//! - **`ffprobe` packet flags** of the first video stream — reads the whole
//!   file, so it is the fallback (bounded by a timeout in the caller).
//!
//! Times are milliseconds on FFmpeg's timeline of the file with
//! `-start_at_zero` (the file's start time subtracted), sorted, unique.

use std::io::{Read, Seek, SeekFrom};

/// Cues further apart than this are too sparse for HLS segments: the
/// `ffprobe` fallback looks at every packet instead.
pub const MAX_GAP_MS: u64 = 20_000;

const EBML: u32 = 0x1A45_DFA3;
const SEGMENT: u32 = 0x1853_8067;
const SEEK_HEAD: u32 = 0x114D_9B74;
const SEEK: u32 = 0x4DBB;
const SEEK_ID: u32 = 0x53AB;
const SEEK_POSITION: u32 = 0x53AC;
const INFO: u32 = 0x1549_A966;
const TIMESTAMP_SCALE: u32 = 0x2A_D7B1;
const TRACKS: u32 = 0x1654_AE6B;
const TRACK_ENTRY: u32 = 0xAE;
const TRACK_NUMBER: u32 = 0xD7;
const TRACK_TYPE: u32 = 0x83;
const CUES: u32 = 0x1C53_BB6B;
const CUE_POINT: u32 = 0xBB;
const CUE_TIME: u32 = 0xB3;
const CUE_TRACK_POSITIONS: u32 = 0xB7;
const CUE_TRACK: u32 = 0xF7;
const CLUSTER: u32 = 0x1F43_B675;

/// Largest `Tracks`, `Info` or `SeekHead` read into memory.
const MAX_HEADER: u64 = 4 << 20;
/// Largest `Cues` read into memory (a 3-hour film with a cue every
/// keyframe is well under 1 MiB).
const MAX_CUES: u64 = 64 << 20;

/// An element header: id, data size (`None`: unknown), header length.
fn header(buf: &[u8]) -> Option<(u32, Option<u64>, usize)> {
    let (id, id_len) = vint(buf, true)?;
    let (size, size_len) = vint(buf.get(id_len..)?, false)?;
    let id = u32::try_from(id).ok()?;
    let unknown = size == (1u64 << (7 * size_len)) - 1;
    Some((id, (!unknown).then_some(size), id_len + size_len))
}

/// An EBML variable-length integer; `raw` keeps the length marker (ids).
fn vint(buf: &[u8], raw: bool) -> Option<(u64, usize)> {
    let first = *buf.first()?;
    let len = first.leading_zeros() as usize + 1;
    if len > 8 || (raw && len > 4) || buf.len() < len {
        return None;
    }
    let mut value = if raw {
        u64::from(first)
    } else {
        u64::from(first) & ((1u64 << (8 - len)) - 1)
    };
    for b in &buf[1..len] {
        value = (value << 8) | u64::from(*b);
    }
    Some((value, len))
}

fn uint(data: &[u8]) -> Option<u64> {
    (data.len() <= 8).then(|| data.iter().fold(0u64, |v, b| (v << 8) | u64::from(*b)))
}

/// The children of an element's data: `(id, data)`.
fn children(mut data: &[u8]) -> impl Iterator<Item = (u32, &[u8])> {
    std::iter::from_fn(move || {
        let (id, size, len) = header(data)?;
        let size = usize::try_from(size?).ok()?;
        let body = data.get(len..len.checked_add(size)?)?;
        data = &data[len + size..];
        Some((id, body))
    })
}

fn read_at<R: Read + Seek>(r: &mut R, pos: u64, len: u64) -> Option<Vec<u8>> {
    r.seek(SeekFrom::Start(pos)).ok()?;
    let mut buf = Vec::new();
    r.take(len).read_to_end(&mut buf).ok()?;
    Some(buf)
}

/// Header of the element at `pos`: id, size, data start.
fn element_at<R: Read + Seek>(r: &mut R, pos: u64) -> Option<(u32, Option<u64>, u64)> {
    let buf = read_at(r, pos, 12)?;
    let (id, size, len) = header(&buf)?;
    Some((id, size, pos.checked_add(len as u64)?))
}

/// Keyframe times of the first video track from the Matroska `Cues` of
/// `r`, ms on the file's timeline minus `start_ms`. `None` when the file
/// is not Matroska, has no cues, or they are too sparse.
pub fn matroska<R: Read + Seek>(r: &mut R, start_ms: u64) -> Option<Vec<u64>> {
    let (id, size, data) = element_at(r, 0)?;
    if id != EBML {
        return None;
    }
    let (id, segment_size, segment) = element_at(r, data.checked_add(size?)?)?;
    if id != SEGMENT {
        return None;
    }
    let segment_end = segment_size.and_then(|s| segment.checked_add(s));
    let mut scale: u64 = 1_000_000;
    let mut video_track: Option<u64> = None;
    let mut cues_pos: Option<u64> = None;
    let mut tracks_pos: Option<u64> = None;
    let mut info_pos: Option<u64> = None;
    // Top-level elements up to the first cluster; the `SeekHead` names
    // the ones after it (Cues are usually at the end).
    let mut pos = segment;
    for _ in 0..64 {
        if segment_end.is_some_and(|end| pos >= end) {
            break;
        }
        let Some((id, size, data)) = element_at(r, pos) else {
            break;
        };
        match id {
            CLUSTER => break,
            SEEK_HEAD if size.is_some_and(|s| s <= MAX_HEADER) => {
                let body = read_at(r, data, size?)?;
                for (id, seek) in children(&body) {
                    if id != SEEK {
                        continue;
                    }
                    let mut target = None;
                    let mut at = None;
                    for (id, v) in children(seek) {
                        match id {
                            SEEK_ID => target = uint(v),
                            SEEK_POSITION => at = uint(v),
                            _ => {}
                        }
                    }
                    let at = at.and_then(|a| segment.checked_add(a));
                    match target.and_then(|t| u32::try_from(t).ok()) {
                        Some(CUES) => cues_pos = cues_pos.or(at),
                        Some(TRACKS) => tracks_pos = tracks_pos.or(at),
                        Some(INFO) => info_pos = info_pos.or(at),
                        _ => {}
                    }
                }
            }
            INFO => info_pos = Some(pos),
            TRACKS => tracks_pos = Some(pos),
            CUES => cues_pos = Some(pos),
            _ => {}
        }
        let Some(next) = size.and_then(|s| data.checked_add(s)) else {
            break;
        };
        pos = next;
    }
    if let Some(at) = info_pos {
        let (id, size, data) = element_at(r, at)?;
        if id == INFO && size? <= MAX_HEADER {
            let body = read_at(r, data, size?)?;
            if let Some(s) = children(&body)
                .find(|(id, _)| *id == TIMESTAMP_SCALE)
                .and_then(|(_, v)| uint(v))
                .filter(|s| *s > 0)
            {
                scale = s;
            }
        }
    }
    let (id, size, data) = element_at(r, tracks_pos?)?;
    if id != TRACKS || size? > MAX_HEADER {
        return None;
    }
    let body = read_at(r, data, size?)?;
    for (id, entry) in children(&body) {
        if id != TRACK_ENTRY {
            continue;
        }
        let mut number = None;
        let mut kind = None;
        for (id, v) in children(entry) {
            match id {
                TRACK_NUMBER => number = uint(v),
                TRACK_TYPE => kind = uint(v),
                _ => {}
            }
        }
        if kind == Some(1) {
            video_track = number;
            break;
        }
    }
    let video_track = video_track?;
    let (id, size, data) = element_at(r, cues_pos?)?;
    if id != CUES || size? > MAX_CUES {
        return None;
    }
    let body = read_at(r, data, size?)?;
    let mut times = Vec::new();
    for (id, point) in children(&body) {
        if id != CUE_POINT {
            continue;
        }
        let mut time = None;
        let mut on_video = false;
        for (id, v) in children(point) {
            match id {
                CUE_TIME => time = uint(v),
                CUE_TRACK_POSITIONS => {
                    on_video |=
                        children(v).any(|(id, t)| id == CUE_TRACK && uint(t) == Some(video_track));
                }
                _ => {}
            }
        }
        if let (Some(t), true) = (time, on_video) {
            let ms = u128::from(t) * u128::from(scale) / 1_000_000;
            let ms = u64::try_from(ms).ok()?;
            times.push(ms.saturating_sub(start_ms));
        }
    }
    finish(times)
}

/// Keyframe times from `ffprobe -select_streams v:0 -show_entries
/// packet=pts_time,flags -of csv=p=0` output, minus `start_ms`.
#[must_use]
pub fn from_packets(csv: &str, start_ms: u64) -> Option<Vec<u64>> {
    let times = csv
        .lines()
        .filter_map(|line| {
            let mut fields = line.trim().split(',');
            let pts: f64 = fields.next()?.parse().ok()?;
            let key = fields.next()?.starts_with('K');
            (key && pts.is_finite() && pts >= 0.0).then(|| (pts * 1000.0).round() as u64)
        })
        .map(|ms| ms.saturating_sub(start_ms))
        .collect();
    finish(times)
}

/// Sorted and unique; `None` when empty or too sparse.
fn finish(mut times: Vec<u64>) -> Option<Vec<u64>> {
    times.sort_unstable();
    times.dedup();
    let dense = times.windows(2).all(|w| w[1] - w[0] <= MAX_GAP_MS);
    (!times.is_empty() && dense).then_some(times)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    /// An element: id bytes, 8-byte size, data.
    fn el(id: u32, data: &[u8]) -> Vec<u8> {
        let id_bytes = id.to_be_bytes();
        let skip = id_bytes.iter().take_while(|b| **b == 0).count();
        let mut out = id_bytes[skip..].to_vec();
        out.push(0x01);
        out.extend_from_slice(&(data.len() as u64).to_be_bytes()[1..]);
        out.extend_from_slice(data);
        out
    }

    fn u(id: u32, v: u64) -> Vec<u8> {
        el(id, &v.to_be_bytes())
    }

    fn cue(time: u64, track: u64) -> Vec<u8> {
        let mut pos = u(CUE_TRACK, track);
        pos.extend(u(0xF1, 1234));
        let mut point = u(CUE_TIME, time);
        point.extend(el(CUE_TRACK_POSITIONS, &pos));
        el(CUE_POINT, &point)
    }

    /// A Matroska file: header, segment with SeekHead → Cues after a
    /// cluster, Info with `scale`, an audio and a video track.
    fn mkv(scale: u64, cues: &[(u64, u64)]) -> Vec<u8> {
        let mut tracks = Vec::new();
        for (n, kind) in [(1u64, 2u64), (2, 1)] {
            let mut e = u(TRACK_NUMBER, n);
            e.extend(u(TRACK_TYPE, kind));
            tracks.extend(el(TRACK_ENTRY, &e));
        }
        let info = el(INFO, &u(TIMESTAMP_SCALE, scale));
        let tracks = el(TRACKS, &tracks);
        let cluster = el(CLUSTER, &[0u8; 300]);
        let cue_body: Vec<u8> = cues.iter().flat_map(|(t, k)| cue(*t, *k)).collect();
        let cues = el(CUES, &cue_body);
        // SeekHead with a fixed size: entries for Info, Tracks and Cues.
        let seek = |id: u32, pos: u64| {
            let mut s = el(SEEK_ID, &id.to_be_bytes());
            s.extend(u(SEEK_POSITION, pos));
            el(SEEK, &s)
        };
        let seek_len = el(
            SEEK_HEAD,
            &[seek(INFO, 0), seek(TRACKS, 0), seek(CUES, 0)].concat(),
        )
        .len() as u64;
        let info_at = seek_len;
        let tracks_at = info_at + info.len() as u64;
        let cues_at = tracks_at + tracks.len() as u64 + cluster.len() as u64;
        let head = el(
            SEEK_HEAD,
            &[
                seek(INFO, info_at),
                seek(TRACKS, tracks_at),
                seek(CUES, cues_at),
            ]
            .concat(),
        );
        let segment = [head, info, tracks, cluster, cues].concat();
        let mut file = el(EBML, &u(0x4282, 0x6D61));
        file.extend(el(SEGMENT, &segment));
        file
    }

    #[test]
    fn a_seek_position_near_u64_max_is_no_panic() {
        // BUG-117: fuzz input (server_matroska_cues) whose SeekPosition
        // overflowed `segment + position`.
        let file: &[u8] = &[
            0x1a, 0x45, 0xdf, 0xa3, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x18, 0x53,
            0x80, 0x67, 0x14, 0x4d, 0x80, 0x80, 0x11, 0x4d, 0x9b, 0x74, 0x6c, 0x1c, 0x4d, 0xbb,
            0xa8, 0x80, 0x80, 0x80, 0x80, 0x53, 0xab, 0x88, 0x80, 0x80, 0x80, 0x80, 0x82, 0x87,
            0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x53, 0xac, 0x88, 0xff, 0xff, 0xff, 0xff, 0xff,
            0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
            0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
            0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
            0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
            0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x80, 0x80, 0x80, 0x5b, 0x18, 0x5b,
            0x4d, 0xbb, 0xa8, 0x80, 0x75, 0x80, 0x80, 0x9b, 0x74, 0x87, 0x00, 0x74,
        ];
        let _ = matroska(&mut Cursor::new(file), 0);
    }

    #[test]
    fn reads_the_video_cues_behind_the_clusters() {
        let file = mkv(
            1_000_000,
            &[(0, 2), (0, 1), (2002, 2), (4004, 2), (5000, 1)],
        );
        assert_eq!(
            matroska(&mut Cursor::new(&file), 0),
            Some(vec![0, 2002, 4004])
        );
        // Another timestamp scale (µs ticks) and a start time.
        let file = mkv(1000, &[(1_500_000, 2), (3_500_000, 2)]);
        assert_eq!(matroska(&mut Cursor::new(&file), 1500), Some(vec![0, 2000]));
    }

    #[test]
    fn no_index_when_nothing_fits() {
        // Only audio cues.
        let file = mkv(1_000_000, &[(0, 1), (1000, 1)]);
        assert_eq!(matroska(&mut Cursor::new(&file), 0), None);
        // Too sparse.
        let file = mkv(1_000_000, &[(0, 2), (MAX_GAP_MS + 1, 2)]);
        assert_eq!(matroska(&mut Cursor::new(&file), 0), None);
        // Not Matroska, truncated, empty.
        assert_eq!(matroska(&mut Cursor::new(b"ftypisom"), 0), None);
        let file = mkv(1_000_000, &[(0, 2)]);
        assert_eq!(matroska(&mut Cursor::new(&file[..40]), 0), None);
        assert_eq!(matroska(&mut Cursor::new(&[] as &[u8]), 0), None);
    }

    #[test]
    fn packets_give_the_keyframes() {
        let csv = "0.000000,K__\n0.041708,___\n2.002000,K_\n\nN/A,K\n4.004000,K__\n1.0\n";
        assert_eq!(from_packets(csv, 0), Some(vec![0, 2002, 4004]));
        assert_eq!(from_packets("", 0), None);
    }

    #[test]
    fn garbage_never_panics() {
        for seed in 0u32..200 {
            let mut file = mkv(1_000_000, &[(0, 2), (2000, 2)]);
            let i = (seed as usize * 7919) % file.len();
            file[i] = file[i].wrapping_add((seed % 251) as u8 + 1);
            let _ = matroska(&mut Cursor::new(&file), 0);
        }
    }
}
