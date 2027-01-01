// SPDX-License-Identifier: MPL-2.0
//! DSD (MUS-010) through the real FFmpeg: what `pa-dsd` makes of a file has
//! to be a WAV file FFmpeg, and so libmpv, understands, tags and all.
//! Skipped without `PA_FFMPEG_LIB_DIR`, unless `PA_AUDIO_TEST_REQUIRE` is set.

use std::sync::Arc;
use std::time::Duration;

use pa_audio::{DecoderFactory, FfmpegDecoders, SourceFormat, Track, TrackDecoder};
use pa_vfs::ByteSource;

const DSD64: u32 = 2_822_400;

/// Six ones of eight: half of full scale, a constant.
const HALF: u8 = 0b1101_1110;

/// A header, a long run of [`HALF`] that is never in memory, and a tail.
#[derive(Debug)]
struct Made {
    head: Vec<u8>,
    music: u64,
    tail: Vec<u8>,
}

impl ByteSource for Made {
    fn size(&self) -> u64 {
        (self.head.len() + self.tail.len()) as u64 + self.music
    }
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let n = buf
            .len()
            .min((self.size() - offset.min(self.size())) as usize);
        for (i, b) in buf[..n].iter_mut().enumerate() {
            let at = offset + i as u64;
            let head = self.head.len() as u64;
            *b = if at < head {
                self.head[at as usize]
            } else if at < head + self.music {
                HALF
            } else {
                self.tail[(at - head - self.music) as usize]
            };
        }
        Ok(n)
    }
}

fn chunk(id: &[u8; 4], len: u64, body: &[u8]) -> Vec<u8> {
    let mut out = id.to_vec();
    out.extend(len.to_be_bytes());
    out.extend(body);
    out
}

/// Stereo DSDIFF of `seconds` with an ID3v2 tag.
fn dff(seconds: u64, id3: &[u8]) -> Arc<dyn ByteSource> {
    let music = seconds * u64::from(DSD64) / 4;
    let prop = [
        b"SND ".to_vec(),
        chunk(b"FS  ", 4, &DSD64.to_be_bytes()),
        chunk(b"CHNL", 10, b"\0\x02SLFTSRGT"),
    ]
    .concat();
    let tail = chunk(b"ID3 ", id3.len() as u64, id3);
    let inner = [
        b"DSD ".to_vec(),
        chunk(b"PROP", prop.len() as u64, &prop),
        chunk(b"DSD ", music, b""),
    ]
    .concat();
    let all = (inner.len() + tail.len()) as u64 + music;
    Arc::new(Made {
        head: chunk(b"FRM8", all, &inner),
        music,
        tail,
    })
}

/// An ID3v2.3 tag with the loudness of the track.
fn replaygain(db: &str) -> Vec<u8> {
    let text = [b"\0replaygain_track_gain\0", db.as_bytes()].concat();
    let mut frame = b"TXXX".to_vec();
    frame.extend((text.len() as u32).to_be_bytes());
    frame.extend([0, 0]);
    frame.extend(text);
    let mut out = b"ID3\x03\0\0\0\0\0".to_vec();
    out.push(frame.len() as u8);
    out.extend(frame);
    out
}

fn open(source: Arc<dyn ByteSource>) -> Option<Box<dyn TrackDecoder>> {
    if std::env::var_os(pa_probe::LIB_DIR_ENV).is_none() {
        assert!(std::env::var_os("PA_AUDIO_TEST_REQUIRE").is_none());
        eprintln!("skipped: no FFmpeg");
        return None;
    }
    let decoders = FfmpegDecoders::shared().unwrap();
    Some(decoders.open(&Track::new("dsd", source)).unwrap())
}

fn rest(decoder: &mut dyn TrackDecoder) -> Vec<f32> {
    let mut out = Vec::new();
    while let Some(format) = decoder.read(&mut out).unwrap() {
        assert_eq!(
            format,
            SourceFormat {
                sample_rate: 176_400,
                channels: 2
            }
        );
    }
    out
}

#[test]
fn a_track_has_its_level_its_length_and_its_tags() {
    let Some(mut track) = open(dff(1, &replaygain("-6.50 dB"))) else {
        return;
    };
    assert_eq!(track.tags().track_gain.unwrap().db, -6.5);
    assert_eq!(track.duration(), Some(Duration::from_secs(1)));
    let all = rest(&mut *track);
    assert_eq!(all.len(), 176_400 * 2);
    // Not at the ends: there the filter sees the pattern mirrored.
    let middle = &all[100..all.len() - 100];
    assert!(middle.iter().all(|v| (v - 0.5).abs() < 1e-6));
    track.seek(Duration::from_millis(750)).unwrap();
    assert_eq!(rest(&mut *track).len(), 44_100 * 2);
}

/// Two hours in one file: over the 4 GiB of a plain WAV.
#[test]
fn a_whole_concert_plays_to_its_end() {
    let Some(mut track) = open(dff(7200, &replaygain("1.00 dB"))) else {
        return;
    };
    assert_eq!(track.duration(), Some(Duration::from_secs(7200)));
    assert_eq!(track.tags().track_gain.unwrap().db, 1.0);
    track.seek(Duration::from_millis(7_199_900)).unwrap();
    assert_eq!(rest(&mut *track).len(), 17_640 * 2);
}
