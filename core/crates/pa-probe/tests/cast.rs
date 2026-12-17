// SPDX-License-Identifier: MPL-2.0
//! Repacking for AirPlay (BUG-081) over real files.
//!
//! Needs FFmpeg (`PA_FFMPEG_LIB_DIR`) and a directory of films
//! (`PA_CAST_MEDIA_DIR`: any MKV, MP4 or TS with H.264 or HEVC); skipped
//! without them. With `PA_CAST_OUT_DIR` every stream is also written there,
//! to open in a real player.

use std::path::PathBuf;
use std::sync::Arc;

use pa_probe::{Ffmpeg, HlsRemux, ProbeOptions};
use pa_vfs::{ByteSource, LocalFs, Vfs, VfsPath};

/// Samples and first decoding time of every track of a fragment.
fn tracks(segment: &[u8]) -> Vec<(u32, u64, u32)> {
    fn boxes(data: &[u8]) -> Vec<(&[u8], &[u8])> {
        let (mut out, mut at) = (Vec::new(), 0);
        while at + 8 <= data.len() {
            let size = u32::from_be_bytes(data[at..at + 4].try_into().unwrap()) as usize;
            if size < 8 || at + size > data.len() {
                break;
            }
            out.push((&data[at + 4..at + 8], &data[at + 8..at + size]));
            at += size;
        }
        out
    }
    let int = |b: &[u8]| u32::from_be_bytes(b[..4].try_into().unwrap());
    let mut out: Vec<(u32, u64, u32)> = Vec::new();
    for (_, moof) in boxes(segment).into_iter().filter(|b| b.0 == b"moof") {
        for (_, traf) in boxes(moof).into_iter().filter(|b| b.0 == b"traf") {
            let (mut id, mut start, mut samples) = (0, 0, 0);
            for (name, body) in boxes(traf) {
                match name {
                    b"tfhd" => id = int(&body[4..]),
                    b"tfdt" => {
                        start = if body[0] == 1 {
                            u64::from_be_bytes(body[4..12].try_into().unwrap())
                        } else {
                            u64::from(int(&body[4..]))
                        }
                    }
                    b"trun" => samples += int(&body[4..]),
                    _ => {}
                }
            }
            out.push((id, start, samples));
        }
    }
    out
}

#[test]
fn every_segment_is_the_same_however_it_is_reached() {
    let (Some(_), Some(dir)) = (
        std::env::var_os(pa_probe::LIB_DIR_ENV),
        std::env::var_os("PA_CAST_MEDIA_DIR"),
    ) else {
        eprintln!("skipped: no FFmpeg or PA_CAST_MEDIA_DIR");
        return;
    };
    let dir = PathBuf::from(dir);
    let ff = Ffmpeg::shared().expect("FFmpeg");
    let vfs = LocalFs::new(&dir).unwrap();
    let mut seen = 0;
    let mut names: Vec<String> = std::fs::read_dir(&dir)
        .unwrap()
        .filter_map(|e| e.unwrap().file_name().into_string().ok())
        .collect();
    names.sort();
    for name in names {
        let open = || -> Arc<dyn ByteSource> {
            Arc::from(
                vfs.open(&VfsPath::parse(&format!("/{name}")).unwrap())
                    .unwrap(),
            )
        };
        let remux = match HlsRemux::open(ff, open()) {
            Ok(Ok(r)) => r,
            Ok(Err(why)) => {
                eprintln!("{name}: refused, {why:?}");
                assert!(name.starts_with("no-"), "{name}: {why:?}");
                continue;
            }
            Err(e) => panic!("{name}: {e}"),
        };
        assert!(!name.starts_with("no-"), "{name} was taken");
        seen += 1;
        let info = pa_probe::probe(open(), &ProbeOptions::default()).unwrap();
        let n = remux.segments();
        eprintln!("{name}: {n} segments\n{}", remux.master());
        let listed: f64 = remux
            .playlist()
            .lines()
            .filter_map(|l| {
                l.strip_prefix("#EXTINF:")?
                    .strip_suffix(',')?
                    .parse::<f64>()
                    .ok()
            })
            .sum();
        let whole = info.duration_ms.unwrap() as f64 / 1000.0;
        assert!((listed - whole).abs() < 0.1, "{listed} of {whole} s");

        let init = remux.init().unwrap();
        let in_order: Vec<_> = (0..n).map(|i| remux.segment(i).unwrap()).collect();
        assert!(remux.segment(n).is_err());
        // Decoding times go on from segment to segment in every track.
        let mut ends: Vec<(u32, u64)> = Vec::new();
        for s in &in_order {
            for (id, start, samples) in tracks(s) {
                assert!(samples > 0, "{name}: an empty track");
                match ends.iter_mut().find(|e| e.0 == id) {
                    Some(e) => {
                        assert!(start > e.1, "{name}: track {id} goes back");
                        e.1 = start;
                    }
                    None => ends.push((id, start)),
                }
            }
        }
        if name.contains("hdr") {
            assert!(remux.master().contains("VIDEO-RANGE=PQ"), "{name}");
        }
        // Backwards: every one by a seek of its own.
        let fresh = HlsRemux::open(ff, open()).unwrap().unwrap();
        for i in (0..n).rev() {
            let one = fresh.segment(i).unwrap();
            let count =
                |s: &[u8]| -> Vec<(u32, u32)> { tracks(s).iter().map(|t| (t.0, t.2)).collect() };
            assert_eq!(
                count(&one),
                count(&in_order[i]),
                "{name}: segment {i} by a seek has other samples"
            );
        }
        if let Some(out) = std::env::var_os("PA_CAST_OUT_DIR") {
            let out = PathBuf::from(out).join(&name);
            std::fs::create_dir_all(&out).unwrap();
            std::fs::write(out.join("master.m3u8"), remux.master()).unwrap();
            std::fs::write(out.join("index.m3u8"), remux.playlist()).unwrap();
            std::fs::write(out.join("init.mp4"), &init).unwrap();
            for (i, s) in in_order.iter().enumerate() {
                std::fs::write(out.join(format!("{i}.m4s")), s).unwrap();
            }
        }
    }
    assert!(seen > 0, "no film in {}", dir.display());
}
