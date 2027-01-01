// SPDX-License-Identifier: MPL-2.0
//! Files and signals made here: a sigma-delta modulator writes
//! the sine, a few lines write the two file formats.

use std::f64::consts::PI;
use std::sync::Arc;

use pa_dsd::{Decimator, DsdError, DsdFile, DsdHeader, DsdWav, Form, SILENCE, is_dsd_name};
use pa_vfs::ByteSource;

const DSD64: u32 = 2_822_400;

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

/// Channels of bytes, the oldest bit highest.
type Channels = Vec<Vec<u8>>;

/// A DSF file; `bits` per channel.
fn dsf(rate: u32, bits: u64, channels: &Channels, id3: &[u8]) -> Vec<u8> {
    const BLOCK: usize = 4096;
    let blocks = channels[0].len().div_ceil(BLOCK);
    let mut data = Vec::new();
    for b in 0..blocks {
        for c in channels {
            let mut block: Vec<u8> = c.iter().skip(b * BLOCK).take(BLOCK).copied().collect();
            block.resize(BLOCK, 0);
            data.extend(block.iter().map(|b| b.reverse_bits()));
        }
    }
    let total = 28 + 52 + 12 + data.len() as u64;
    let mut out = b"DSD ".to_vec();
    out.extend(28u64.to_le_bytes());
    out.extend((total + id3.len() as u64).to_le_bytes());
    out.extend(if id3.is_empty() { 0 } else { total }.to_le_bytes());
    out.extend(b"fmt ");
    out.extend(52u64.to_le_bytes());
    let kind = [0, 1, 2, 3, 4, 6, 7][channels.len()];
    for word in [1, 0, kind, channels.len() as u32, rate, 1] {
        out.extend(word.to_le_bytes());
    }
    out.extend(bits.to_le_bytes());
    out.extend((BLOCK as u32).to_le_bytes());
    out.extend([0; 4]);
    out.extend(b"data");
    out.extend((12 + data.len() as u64).to_le_bytes());
    out.extend(data);
    out.extend(id3);
    out
}

fn chunk(id: &[u8; 4], body: &[u8]) -> Vec<u8> {
    let mut out = id.to_vec();
    out.extend((body.len() as u64).to_be_bytes());
    out.extend(body);
    out.resize(out.len().next_multiple_of(2), 0);
    out
}

fn dff_of(rate: u32, channels: usize, compression: &[u8; 4], sound: &[u8]) -> Vec<u8> {
    let ids: [&[u8; 4]; 6] = [b"MLFT", b"MRGT", b"C   ", b"LFE ", b"LS  ", b"RS  "];
    let mut count = (channels as u16).to_be_bytes().to_vec();
    ids.iter().take(channels).for_each(|id| count.extend(*id));
    let mut name = compression.to_vec();
    name.extend(b"\x0enot compressed\0");
    let prop = [
        b"SND ".to_vec(),
        chunk(b"FS  ", &rate.to_be_bytes()),
        chunk(b"CHNL", &count),
        chunk(b"CMPR", &name),
    ]
    .concat();
    let body = [
        b"DSD ".to_vec(),
        chunk(b"FVER", &[1, 5, 0, 0]),
        chunk(b"PROP", &prop),
        sound.to_vec(),
    ]
    .concat();
    chunk(b"FRM8", &body)
}

/// A DSDIFF file.
fn dff(rate: u32, channels: &Channels) -> Vec<u8> {
    let mixed: Vec<u8> = (0..channels[0].len())
        .flat_map(|i| channels.iter().map(move |c| c[i]))
        .collect();
    dff_of(rate, channels.len(), b"DSD ", &chunk(b"DSD ", &mixed))
}

fn open(file: Vec<u8>) -> DsdFile {
    DsdFile::open(Arc::new(Bytes(file))).unwrap()
}

/// Bytes that are all different from their neighbours and their mirror.
fn noise(len: usize, mut seed: u32) -> Vec<u8> {
    (0..len)
        .map(|_| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 24) as u8
        })
        .collect()
}

/// One bit per sample of a sine, as an ADC for DSD makes them: the error of
/// each bit is fed back, so that the noise goes up with the third power of
/// the frequency (zeros at 0 Hz, poles for a gain of 1.5).
fn sine(rate: u32, hz: f64, loud: f64, bytes: usize) -> Vec<u8> {
    const N: [f64; 3] = [-3.0, 3.0, -1.0];
    let (p, q, r) = (0.6694, 1.531, 0.6639);
    let d = [-p - q, r + p * q, -p * r];
    let (mut e, mut w) = ([0.0f64; 3], [0.0f64; 3]);
    (0..bytes)
        .map(|byte| {
            (0..8).fold(0u8, |all, bit| {
                let t = (byte * 8 + bit) as f64 / f64::from(rate);
                let x = loud * (2.0 * PI * hz * t).sin();
                let back: f64 = (0..3).map(|k| (N[k] - d[k]) * e[k] - d[k] * w[k]).sum();
                let y = if x + back >= 0.0 { 1.0 } else { -1.0 };
                e = [y - x - back, e[0], e[1]];
                w = [back, w[0], w[1]];
                all << 1 | u8::from(y > 0.0)
            })
        })
        .collect()
}

fn pcm(file: &DsdFile) -> (Vec<f32>, u32) {
    let d = Decimator::new(file.header().rate).unwrap();
    let mut out = Vec::new();
    d.read(file, 0, d.frames(file) as usize, &mut out).unwrap();
    (out, d.rate())
}

/// Level of the tone at `hz`, and of all else below 20 kHz, in dB of full
/// scale. The Blackman-Harris window keeps the tone out of the rest.
fn levels(x: &[f32], rate: u32, hz: f64) -> (f64, f64) {
    let n = x.len();
    let step = f64::from(rate) / n as f64;
    let window = |i: usize| {
        let p = 2.0 * PI * i as f64 / n as f64;
        0.35875 - 0.48829 * p.cos() + 0.14128 * (2.0 * p).cos() - 0.01168 * (3.0 * p).cos()
    };
    let w: Vec<f64> = (0..n).map(|i| f64::from(x[i]) * window(i)).collect();
    let (gain, power) = (0..n).fold((0.0, 0.0), |(g, p), i| {
        (g + window(i), p + window(i) * window(i))
    });
    // Goertzel at every bin: slow, and enough for a test.
    let energy = |k: usize| {
        let c = 2.0 * (2.0 * PI * k as f64 / n as f64).cos();
        let (mut s1, mut s2) = (0.0, 0.0);
        for v in &w {
            (s1, s2) = (v + c * s1 - s2, s1);
        }
        s1 * s1 + s2 * s2 - c * s1 * s2
    };
    let tone = (hz / step).round() as usize;
    let amplitude = 2.0 * energy(tone).sqrt() / gain;
    let rest: f64 = (1..(20_000.0 / step) as usize)
        .filter(|k| k.abs_diff(tone) > 5)
        .map(energy)
        .sum();
    let rms = (2.0 * rest / (n as f64 * power)).sqrt();
    (20.0 * amplitude.log10(), 20.0 * rms.log10())
}

#[test]
fn both_formats_give_the_same_bits() {
    // Over a block and a half, so that the blocks have to be taken apart.
    let channels = vec![noise(6000, 1), noise(6000, 2)];
    let files = [
        open(dsf(DSD64, 48_000, &channels, b"")),
        open(dff(DSD64, &channels)),
    ];
    for file in &files {
        assert_eq!(file.header().channels, 2);
        assert_eq!(file.header().rate, DSD64);
        assert_eq!(file.header().bits, 48_000);
        assert_eq!(file.header().speakers, 3);
        for (first, len) in [(0, 6000), (0, 1), (4095, 2), (4096, 100), (17, 5900)] {
            let mut out = Vec::new();
            file.read(first, len, &mut out).unwrap();
            for c in 0..2 {
                let at = first as usize;
                assert_eq!(out[c], channels[c][at..at + len], "{first}+{len}");
            }
        }
        // Nothing behind the end.
        let mut out = Vec::new();
        file.read(5990, 100, &mut out).unwrap();
        assert_eq!(out[1], channels[1][5990..]);
        file.read(6000, 1, &mut out).unwrap();
        assert!(out[0].is_empty());
    }
}

#[test]
fn the_order_of_the_bits_in_a_byte() {
    // The first 1 of the music: the lowest bit in DSF, the highest in DFF.
    let music = vec![vec![0b1000_0000, 0b0000_0011]];
    let (one, two) = (dsf(DSD64, 16, &music, b""), dff(DSD64, &music));
    assert_eq!(one[92..94], [0b0000_0001, 0b1100_0000]);
    let at = two.windows(4).rposition(|w| w == b"DSD ").unwrap() + 12;
    assert_eq!(two[at..at + 2], [0b1000_0000, 0b0000_0011]);
    for file in [open(one), open(two)] {
        let mut out = Vec::new();
        file.read(0, 2, &mut out).unwrap();
        assert_eq!(out, music);
    }
}

#[test]
fn an_odd_length_ends_in_silence() {
    // 11 bits: the last five of the second byte are not music.
    let file = open(dsf(DSD64, 11, &vec![vec![0xFF, 0xFF]], b""));
    let mut out = Vec::new();
    file.read(0, 10, &mut out).unwrap();
    assert_eq!(out, [[0xFF, 0b1110_0000 | SILENCE & 0b0001_1111]]);
    // And the whole of it is one frame of PCM, two of DoP.
    let pcm = DsdWav::new(file.clone(), Form::Pcm).unwrap();
    assert_eq!(pcm.frames(), 1);
    let dop = DsdWav::new(file, Form::Dop).unwrap();
    assert_eq!(dop.frames(), 2);
}

#[test]
fn a_sine_keeps_its_level_and_stays_clean() {
    for (rate, out_rate, loud) in [
        (DSD64, 176_400, 0.5),
        (2 * DSD64, 176_400, 0.25),
        (3_072_000, 192_000, 0.5),
    ] {
        // A whole number of waves, ~1 kHz.
        let n = 8192;
        let hop = (rate / out_rate / 8) as usize;
        let hz = f64::from(out_rate) / n as f64 * 47.0;
        let music = vec![sine(rate, hz, loud, (n + 2048) * hop)];
        let file = open(dff(rate, &music));
        let (x, got) = pcm(&file);
        assert_eq!(got, out_rate);
        // Past the start of the modulator.
        let (tone, rest) = levels(&x[1024..1024 + n], out_rate, hz);
        let wanted = 20.0 * loud.log10();
        assert!((tone - wanted).abs() < 0.01, "{rate}: {tone} dB");
        // The bits themselves have -92.2 dB here: nothing was added.
        assert!(rest < -92.0, "{rate}: noise {rest} dB");
    }
}

#[test]
fn the_noise_above_hearing_is_gone() {
    let music = vec![sine(DSD64, 1_000.0, 0.5, 20_480)];
    let (x, _) = pcm(&open(dff(DSD64, &music)));
    let x = &x[1000..9192];
    // What is left above 60 kHz, next to the tone.
    let loud = |hz: f64| {
        let (re, im) = x.iter().enumerate().fold((0.0, 0.0), |(re, im), (i, v)| {
            let a = 2.0 * PI * hz / 176_400.0 * i as f64;
            let w = 0.5 - 0.5 * (2.0 * PI * i as f64 / x.len() as f64).cos();
            (
                re + f64::from(*v) * w * a.cos(),
                im + f64::from(*v) * w * a.sin(),
            )
        });
        20.0 * (f64::hypot(re, im) * 4.0 / x.len() as f64).log10()
    };
    for hz in [60_000.0, 70_000.0, 80_000.0, 88_000.0] {
        assert!(loud(hz) < -120.0, "{} dB at {hz}", loud(hz));
    }
}

#[test]
fn silence_is_silent_and_full_modulation_is_full_scale() {
    let (x, _) = pcm(&open(dff(DSD64, &vec![vec![SILENCE; 4000]])));
    // The mirror at the ends breaks the pattern for a tenth of a millisecond.
    assert!(x.iter().all(|v| v.abs() < 2e-4));
    assert!(x[30..x.len() - 30].iter().all(|v| v.abs() < 1e-6));
    let (x, _) = pcm(&open(dff(DSD64, &vec![vec![0xFF; 4000]])));
    assert!(x.iter().all(|v| (v - 1.0).abs() < 1e-5));
}

#[test]
fn any_part_is_the_part_of_the_whole() {
    let channels = vec![noise(9001, 3), noise(9001, 4)];
    for form in [Form::Pcm, Form::Dop] {
        let wav = DsdWav::new(open(dsf(DSD64, 9001 * 8, &channels, b"")), form).unwrap();
        let mut all = vec![0; wav.size() as usize];
        wav.read_exact_at(0, &mut all).unwrap();
        // A seek lands anywhere, also in the middle of a sample.
        for (at, len) in [
            (0, 10),
            (40, 9),
            (44, 6),
            (45, 1),
            (5003, 777),
            (20_001, 64),
        ] {
            let mut part = vec![0; len];
            wav.read_exact_at(at as u64, &mut part).unwrap();
            assert_eq!(part, all[at..at + len], "{form:?} {at}+{len}");
        }
        let end = wav.size();
        assert_eq!(wav.read_at(end, &mut [0; 4]).unwrap(), 0);
        assert_eq!(wav.read_at(end - 3, &mut [0; 9]).unwrap(), 3);
    }
}

#[test]
fn dop_frames_are_exact() {
    let left = vec![0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC];
    let right = vec![0xFE, 0xDC, 0xBA, 0x98, 0x76, 0x54];
    for file in [
        dsf(DSD64, 48, &vec![left.clone(), right.clone()], b""),
        dff(DSD64, &vec![left, right]),
    ] {
        let wav = DsdWav::new(open(file), Form::Dop).unwrap();
        assert_eq!((wav.rate(), wav.channels()), (176_400, 2));
        let mut all = vec![0; wav.size() as usize];
        wav.read_exact_at(0, &mut all).unwrap();
        assert_eq!(all[..4], *b"RIFF");
        assert_eq!(all[20..24], [1, 0, 2, 0]); // whole numbers, stereo
        assert_eq!(all[24..28], 176_400u32.to_le_bytes());
        assert_eq!(all[34..36], [24, 0]);
        // Little-endian: the newest byte first, the marker last. Three
        // frames of music, and one of silence for an even number.
        assert_eq!(
            all[44..],
            [
                0x34, 0x12, 0x05, 0xDC, 0xFE, 0x05, //
                0x78, 0x56, 0xFA, 0x98, 0xBA, 0xFA, //
                0xBC, 0x9A, 0x05, 0x54, 0x76, 0x05, //
                0x69, 0x69, 0xFA, 0x69, 0x69, 0xFA,
            ]
        );
    }
}

#[test]
fn dop_of_dsd128_and_of_one_channel() {
    let wav = DsdWav::new(open(dff(2 * DSD64, &vec![vec![0xAB, 0xCD]])), Form::Dop).unwrap();
    assert_eq!((wav.rate(), wav.channels()), (352_800, 2));
    let mut sound = [0; 6];
    wav.read_exact_at(wav.data_offset(), &mut sound).unwrap();
    assert_eq!(sound, [0xCD, 0xAB, 0x05, 0xCD, 0xAB, 0x05]);
}

#[test]
fn surround_is_pcm_with_its_speakers() {
    let music: Channels = (0..6).map(|c| noise(64, c)).collect();
    for file in [dsf(DSD64, 512, &music, b""), dff(DSD64, &music)] {
        let file = open(file);
        assert!(DsdWav::new(file.clone(), Form::Dop).is_err());
        let wav = DsdWav::new(file, Form::Pcm).unwrap();
        let mut head = [0; 68];
        wav.read_exact_at(0, &mut head).unwrap();
        assert_eq!(head[20..24], [0xFE, 0xFF, 6, 0]);
        assert_eq!(head[40..44], 0x3Fu32.to_le_bytes());
        assert_eq!(wav.data_offset(), 68);
    }
}

#[test]
fn the_tag_goes_along_with_pcm_only() {
    // 21 bytes: an odd chunk is padded.
    let id3 = b"ID3\x04\0\0\0\0\0\x0Bhello world";
    let file = open(dsf(DSD64, 64, &vec![vec![SILENCE; 8]], id3));
    assert_eq!(file.header().id3.unwrap().1, 21);
    let wav = DsdWav::new(file.clone(), Form::Pcm).unwrap();
    let mut all = vec![0; wav.size() as usize];
    wav.read_exact_at(0, &mut all).unwrap();
    assert_eq!(&all[36..44], b"id3 \x15\0\0\0");
    assert_eq!(&all[44..65], id3);
    assert_eq!(&all[65..74], b"\0data\x0C\0\0\0");
    assert_eq!(all.len(), 74 + 12);
    let riff = u32::from_le_bytes(all[4..8].try_into().unwrap());
    assert_eq!(riff as usize, all.len() - 8);
    let dop = DsdWav::new(file, Form::Dop).unwrap();
    assert_eq!(dop.data_offset(), 44);
}

#[test]
fn packed_and_foreign_files_are_named() {
    let frte = [200u32.to_be_bytes().to_vec(), vec![0, 75]].concat();
    let sound = chunk(b"DST ", &chunk(b"FRTE", &frte));
    let packed = Bytes(dff_of(DSD64, 2, b"DST ", &sound));
    let header = DsdHeader::read(&packed).unwrap();
    assert!(header.packed);
    assert_eq!(header.duration_ms(), 2666);
    let refused = DsdFile::open(Arc::new(packed));
    assert!(matches!(refused, Err(DsdError::Packed)));
    for not in [&b"fLaC"[..], b"", b"RIFF\0\0\0\0WAVEfmt \x10\0\0\0"] {
        let read = DsdHeader::read(&Bytes(not.to_vec()));
        assert!(matches!(read, Err(DsdError::NotDsd)), "{read:?}");
    }
}

#[test]
fn a_damaged_file_never_panics() {
    let id3 = b"ID3\x04\0\0\0\0\0\x0Bhello world";
    let music = vec![noise(5000, 7), noise(5000, 8)];
    for whole in [dsf(DSD64, 40_000, &music, id3), dff(DSD64, &music)] {
        let try_it = |file: Vec<u8>| {
            let Ok(file) = DsdFile::open(Arc::new(Bytes(file))) else {
                return;
            };
            for form in [Form::Pcm, Form::Dop] {
                if let Ok(wav) = DsdWav::new(file.clone(), form) {
                    let mut buf = [0; 4096];
                    for at in [0, wav.size() / 2, wav.size().saturating_sub(5)] {
                        let _ = wav.read_at(at, &mut buf);
                    }
                }
            }
        };
        for cut in (0..200).chain([4000, 4200, 9000, 9999]) {
            try_it(whole[..cut.min(whole.len())].to_vec());
        }
        for at in 0..140 {
            for value in [0, 1, 0x7F, 0xFF] {
                let mut bad = whole.clone();
                bad[at] = value;
                try_it(bad);
            }
        }
    }
    // A file cut short plays what it has.
    let mut cut = dff(DSD64, &music);
    cut.truncate(cut.len() - 4000);
    assert_eq!(open(cut).bytes(), 3000);
}

/// A rate no DSD has would ask for a filter of hundreds of megabytes, and the
/// zeros of a half-written file for a read each.
#[test]
fn a_damaged_header_costs_nothing() {
    #[derive(Debug)]
    struct Counted(Vec<u8>, std::sync::atomic::AtomicUsize);
    impl ByteSource for Counted {
        fn size(&self) -> u64 {
            self.0.len() as u64
        }
        fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
            self.1.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let from = &self.0[(offset as usize).min(self.0.len())..];
            let n = buf.len().min(from.len());
            buf[..n].copy_from_slice(&from[..n]);
            Ok(n)
        }
    }
    let quiet = vec![vec![0x69; 64]];
    for rate in [1_411_200 * 3_000, u32::MAX] {
        for file in [dsf(rate, 512, &quiet, &[]), dff(rate, &quiet)] {
            assert!(matches!(
                DsdFile::open(Arc::new(Counted(file, 0.into()))),
                Err(DsdError::Broken("sample rate"))
            ));
        }
    }
    let mut cut = dff(2_822_400, &quiet);
    cut.resize(cut.len() + 200_000, 0);
    let cut = Arc::new(Counted(cut, 0.into()));
    assert_eq!(DsdFile::open(cut.clone()).unwrap().bytes(), 64);
    assert!(cut.1.load(std::sync::atomic::Ordering::Relaxed) < 20);
}

#[test]
fn names() {
    for yes in ["a.dsf", "/m/Album.1/b.DFF"] {
        assert!(is_dsd_name(yes));
    }
    for no in ["dsf", "a.dsf.flac", "a.flac"] {
        assert!(!is_dsd_name(no));
    }
}
