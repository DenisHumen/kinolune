// SPDX-License-Identifier: MPL-2.0
//! A DSD file as a WAV file that exists only while it is read.

use pa_vfs::ByteSource;

use crate::{Decimator, DsdError, DsdFile, SILENCE};

/// What the WAV file carries.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Form {
    /// Music any device plays.
    Pcm,
    /// DSD over PCM (the open standard, v1.1): each 24-bit sample is a
    /// marker, 0x05 and 0xFA in turn, and 16 bits of DSD, the oldest highest.
    /// Only for a DAC that knows it, and only bit for bit.
    Dop,
}

#[derive(Debug)]
enum Maker {
    Pcm(Decimator),
    Dop,
}

/// A 24-bit WAV file (RF64 above 4 GiB) made of a [`DsdFile`].
#[derive(Debug)]
pub struct DsdWav {
    file: DsdFile,
    maker: Maker,
    rate: u32,
    channels: usize,
    frames: u64,
    /// Up to the ID3 tag, and between it and the samples.
    head: [Vec<u8>; 2],
    /// Where the tag is in the DSD file.
    id3: (u64, u64),
}

/// Bytes of a sample.
const DEPTH: usize = 3;
/// Frames made at once: what is asked for may be a few bytes, or megabytes.
const AT_ONCE: u64 = 32 * 1024;
/// A RIFF file counts its bytes in 32 bits.
const RIFF_MAX: u64 = u32::MAX as u64;

impl DsdWav {
    /// The file as `form`.
    ///
    /// # Errors
    ///
    /// [`DsdError::Broken`] for a rate nothing plays, or DoP of more than two
    /// channels.
    pub fn new(file: DsdFile, form: Form) -> Result<Self, DsdError> {
        Self::with_riff_limit(file, form, RIFF_MAX)
    }

    fn with_riff_limit(file: DsdFile, form: Form, limit: u64) -> Result<Self, DsdError> {
        let h = file.header();
        let (maker, rate, channels, frames, speakers) = match form {
            Form::Pcm => {
                let decimator = Decimator::new(h.rate)?;
                let (rate, frames) = (decimator.rate(), decimator.frames(&file));
                (Maker::Pcm(decimator), rate, h.channels, frames, h.speakers)
            }
            Form::Dop => {
                let rate = Self::dop_rate(h.rate).ok_or(DsdError::Broken("sample rate"))?;
                if h.channels > 2 {
                    return Err(DsdError::Broken("channels"));
                }
                // An even number: the markers go on in step in the next
                // track. Both channels, or a player would mix one into two.
                let frames = h.bits.div_ceil(32) * 2;
                (Maker::Dop, rate, 2, frames, 0x3)
            }
        };
        // Tags bring the loudness of the track (ReplayGain), and DoP must not
        // be made louder or quieter.
        let id3 = match form {
            Form::Pcm => h.id3.filter(|(_, len)| *len < 1 << 28),
            Form::Dop => None,
        }
        .unwrap_or((0, 0));
        let bytes = frames * (channels * DEPTH) as u64;
        let head = header(rate, channels, speakers, bytes, frames, id3.1, limit);
        Ok(Self {
            file,
            maker,
            rate,
            channels,
            frames,
            head,
            id3,
        })
    }

    /// Rate of the PCM that carries DSD of `dsd_rate`: 176.4 kHz for DSD64,
    /// 352.8 kHz for DSD128. `None` below DSD64.
    #[must_use]
    pub fn dop_rate(dsd_rate: u32) -> Option<u32> {
        let rate = dsd_rate / 16;
        let known = dsd_rate.is_multiple_of(16)
            && rate >= 176_400
            && (rate.is_multiple_of(176_400) || rate.is_multiple_of(192_000));
        known.then_some(rate)
    }

    /// The DSD file.
    #[must_use]
    pub fn file(&self) -> &DsdFile {
        &self.file
    }

    /// Samples per second and channel.
    #[must_use]
    pub fn rate(&self) -> u32 {
        self.rate
    }

    /// Channels.
    #[must_use]
    pub fn channels(&self) -> usize {
        self.channels
    }

    /// Frames.
    #[must_use]
    pub fn frames(&self) -> u64 {
        self.frames
    }

    /// Where the samples begin.
    #[must_use]
    pub fn data_offset(&self) -> u64 {
        self.head[0].len() as u64 + padded(self.id3.1) + self.head[1].len() as u64
    }

    /// Frames `first..first + count` as they stand in the file.
    fn samples(&self, first: u64, count: usize) -> pa_vfs::Result<Vec<u8>> {
        let mut out = Vec::with_capacity(count * self.channels * DEPTH);
        match &self.maker {
            Maker::Pcm(decimator) => {
                let mut pcm = Vec::with_capacity(count * self.channels);
                decimator.read(&self.file, first, count, &mut pcm)?;
                for v in pcm {
                    let whole = (f64::from(v) * 8_388_608.0).round();
                    let whole = whole.clamp(-8_388_608.0, 8_388_607.0) as i32;
                    out.extend_from_slice(&whole.to_le_bytes()[..DEPTH]);
                }
            }
            Maker::Dop => {
                let mut bits = Vec::new();
                self.file.read(first * 2, count * 2, &mut bits)?;
                let bit = |channel: &Vec<u8>, at| channel.get(at).copied().unwrap_or(SILENCE);
                for f in 0..count {
                    let marker = if (first + f as u64).is_multiple_of(2) {
                        0x05
                    } else {
                        0xFA
                    };
                    for c in 0..self.channels {
                        let channel = &bits[c.min(bits.len() - 1)];
                        out.extend([bit(channel, f * 2 + 1), bit(channel, f * 2), marker]);
                    }
                }
            }
        }
        Ok(out)
    }
}

fn padded(len: u64) -> u64 {
    len + len % 2
}

/// Everything but the ID3 tag and the samples: what comes before the tag,
/// and after it.
fn header(
    rate: u32,
    channels: usize,
    speakers: u32,
    bytes: u64,
    frames: u64,
    id3: u64,
    limit: u64,
) -> [Vec<u8>; 2] {
    let frame = (channels * DEPTH) as u32;
    let mut fmt = Vec::new();
    // Two channels need no mask; more without one are «as they come».
    let extensible = channels > 2;
    fmt.extend(if extensible { 0xFFFEu16 } else { 1 }.to_le_bytes());
    fmt.extend((channels as u16).to_le_bytes());
    fmt.extend(rate.to_le_bytes());
    fmt.extend((rate * frame).to_le_bytes());
    fmt.extend((frame as u16).to_le_bytes());
    fmt.extend(24u16.to_le_bytes());
    if extensible {
        fmt.extend(22u16.to_le_bytes());
        fmt.extend(24u16.to_le_bytes());
        fmt.extend(speakers.to_le_bytes());
        // KSDATAFORMAT_SUBTYPE_PCM
        fmt.extend([
            1, 0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71,
        ]);
    }
    let tag = if id3 > 0 { 8 + padded(id3) } else { 0 };
    let small = 4 + 8 + fmt.len() as u64 + tag + 8 + padded(bytes);
    let big = small > limit;
    let riff = if big { small + 36 } else { small };
    // In RF64 the true sizes are in `ds64`.
    let size = |n: u64| if big { u32::MAX } else { n as u32 }.to_le_bytes();

    let mut first = Vec::new();
    first.extend(if big { b"RF64" } else { b"RIFF" });
    first.extend(size(riff));
    first.extend(b"WAVE");
    if big {
        first.extend(b"ds64");
        first.extend(28u32.to_le_bytes());
        first.extend(riff.to_le_bytes());
        first.extend(bytes.to_le_bytes());
        first.extend(frames.to_le_bytes());
        first.extend(0u32.to_le_bytes());
    }
    first.extend(b"fmt ");
    first.extend((fmt.len() as u32).to_le_bytes());
    first.extend(fmt);
    if id3 > 0 {
        first.extend(b"id3 ");
        first.extend((id3 as u32).to_le_bytes());
    }
    let mut second = b"data".to_vec();
    second.extend(size(bytes));
    [first, second]
}

/// Copies what `part`, which begins at `start`, has for `offset`.
fn copy(part: &[u8], start: u64, offset: u64, buf: &mut [u8]) -> usize {
    let at = (offset - start) as usize;
    let n = buf.len().min(part.len() - at);
    buf[..n].copy_from_slice(&part[at..at + n]);
    n
}

impl ByteSource for DsdWav {
    fn size(&self) -> u64 {
        self.data_offset() + padded(self.frames * (self.channels * DEPTH) as u64)
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        if buf.is_empty() || offset >= self.size() {
            return Ok(0);
        }
        let tag = self.head[0].len() as u64;
        let second = tag + padded(self.id3.1);
        let data = self.data_offset();
        if offset < tag {
            return Ok(copy(&self.head[0], 0, offset, buf));
        }
        if offset < tag + self.id3.1 {
            let inside = offset - tag;
            let n = buf
                .len()
                .min(usize::try_from(self.id3.1 - inside).unwrap_or(usize::MAX));
            return self
                .file
                .source()
                .read_at(self.id3.0 + inside, &mut buf[..n]);
        }
        if offset < second {
            buf[0] = 0;
            return Ok(1);
        }
        if offset < data {
            return Ok(copy(&self.head[1], second, offset, buf));
        }
        let frame = (self.channels * DEPTH) as u64;
        let (first, inside) = ((offset - data) / frame, (offset - data) % frame);
        if first >= self.frames {
            buf[0] = 0;
            return Ok(1);
        }
        let count = (inside + buf.len() as u64)
            .div_ceil(frame)
            .min(AT_ONCE)
            .min(self.frames - first);
        let made = self.samples(first, count as usize)?;
        Ok(copy(&made, 0, inside, buf))
    }

    fn hint_random_access(&self) {
        self.file.source().hint_random_access();
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use super::*;

    #[derive(Debug)]
    struct Bytes(Vec<u8>);

    impl ByteSource for Bytes {
        fn size(&self) -> u64 {
            self.0.len() as u64
        }
        fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
            let at = (offset as usize).min(self.0.len());
            let n = buf.len().min(self.0.len() - at);
            buf[..n].copy_from_slice(&self.0[at..at + n]);
            Ok(n)
        }
    }

    /// An hour and more in one file does not fit the sizes of RIFF.
    #[test]
    fn a_long_file_becomes_rf64() {
        let mut dff = b"FRM8\0\0\0\0\0\0\0\x80DSD ".to_vec();
        let mut prop = b"SND FS  \0\0\0\0\0\0\0\x04".to_vec();
        prop.extend(2_822_400u32.to_be_bytes());
        prop.extend(b"CHNL\0\0\0\0\0\0\0\x0a\0\x02SLFTSRGT");
        dff.extend(b"PROP");
        dff.extend((prop.len() as u64).to_be_bytes());
        dff.extend(prop);
        dff.extend(b"DSD \0\0\0\0\0\0\0\x40");
        dff.extend([SILENCE; 64]);
        let file = DsdFile::open(Arc::new(Bytes(dff))).unwrap();
        let wav = DsdWav::with_riff_limit(file, Form::Dop, 10).unwrap();
        let mut all = vec![0; wav.size() as usize];
        wav.read_exact_at(0, &mut all).unwrap();
        assert_eq!(&all[..8], b"RF64\xFF\xFF\xFF\xFF");
        assert_eq!(&all[8..16], b"WAVEds64");
        let long = |at: usize| u64::from_le_bytes(all[at..at + 8].try_into().unwrap());
        assert_eq!(long(20), all.len() as u64 - 8);
        assert_eq!(long(28), 16 * 6);
        assert_eq!(long(36), 16);
        let data = wav.data_offset() as usize;
        assert_eq!(&all[data - 8..data], b"data\xFF\xFF\xFF\xFF");
        assert_eq!(all.len() - data, 16 * 6);
    }

    #[test]
    fn rates_that_carry_dsd() {
        assert_eq!(DsdWav::dop_rate(2_822_400), Some(176_400));
        assert_eq!(DsdWav::dop_rate(5_644_800), Some(352_800));
        assert_eq!(DsdWav::dop_rate(11_289_600), Some(705_600));
        assert_eq!(DsdWav::dop_rate(3_072_000), Some(192_000));
        assert_eq!(DsdWav::dop_rate(1_411_200), None);
        assert_eq!(DsdWav::dop_rate(2_822_416), None);
    }
}
