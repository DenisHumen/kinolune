// SPDX-License-Identifier: MPL-2.0
//! The headers of DSF (Sony, little-endian) and DSDIFF 1.5 (Philips,
//! big-endian IFF).

use pa_vfs::ByteSource;

use crate::DsdError;

/// Which bit of a byte is the oldest.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BitOrder {
    /// The lowest: DSF.
    Lsb,
    /// The highest: DSDIFF and DoP.
    Msb,
}

/// How the channels share the data.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Layout {
    /// Whole blocks of that many bytes, one channel after another: DSF.
    Blocks(u32),
    /// One byte of each channel in turn: DSDIFF.
    Bytes,
}

/// What a DSD file says about itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DsdHeader {
    /// Bits per second and channel: 2 822 400 is DSD64.
    pub rate: u32,
    /// Channels.
    pub channels: usize,
    /// Speakers as the bits of a WAV channel mask; 0 if the file does not
    /// say, or has them in an order WAV cannot express.
    pub speakers: u32,
    /// Bits per channel.
    pub bits: u64,
    /// DSDIFF with DST compression: `bits` is known, the data is not read.
    pub packed: bool,
    /// Order of the bits.
    pub order: BitOrder,
    /// Order of the channels.
    pub layout: Layout,
    /// Where the data is.
    pub data: u64,
    /// Bytes of data, of all channels.
    pub data_len: u64,
    /// Offset and length of the ID3v2 tag.
    pub id3: Option<(u64, u64)>,
}

/// More is not music.
const MAX_CHANNELS: usize = 8;
/// DSD1024 of the 48 kHz family. A filter for more would be a damaged header
/// asking for hundreds of megabytes.
const MAX_RATE: u32 = 49_152_000;
/// Chunks of one DSDIFF level; a file of more is damaged.
const MAX_CHUNKS: usize = 4096;

impl DsdHeader {
    /// Reads the header; a few short reads.
    ///
    /// # Errors
    ///
    /// [`DsdError`], but never `Packed`: see [`packed`](Self::packed).
    pub fn read(src: &dyn ByteSource) -> Result<Self, DsdError> {
        let mut magic = [0u8; 16];
        if src.size() < 16 {
            return Err(DsdError::NotDsd);
        }
        src.read_exact_at(0, &mut magic)?;
        let header = match (&magic[..4], &magic[12..16]) {
            (b"DSD ", _) => dsf(src)?,
            (b"FRM8", b"DSD ") => dff(src)?,
            _ => return Err(DsdError::NotDsd),
        };
        if header.channels == 0 || header.channels > MAX_CHANNELS {
            return Err(DsdError::Broken("channels"));
        }
        if header.rate == 0 || header.rate > MAX_RATE {
            return Err(DsdError::Broken("sample rate"));
        }
        Ok(header)
    }

    /// Length in milliseconds.
    #[must_use]
    pub fn duration_ms(&self) -> u64 {
        u64::try_from(u128::from(self.bits) * 1000 / u128::from(self.rate)).unwrap_or(u64::MAX)
    }
}

/// `N` bytes at `at`; the callers ask only for what they have read.
fn bytes<const N: usize>(from: &[u8], at: usize) -> [u8; N] {
    let mut out = [0; N];
    out.copy_from_slice(&from[at..at + N]);
    out
}

fn dsf(src: &dyn ByteSource) -> Result<DsdHeader, DsdError> {
    let mut head = [0u8; 28];
    src.read_exact_at(0, &mut head)?;
    let fmt_at = u64::from_le_bytes(bytes(&head, 4)).max(28);
    let meta = u64::from_le_bytes(bytes(&head, 20));
    let mut fmt = [0u8; 52];
    if fmt_at.saturating_add(64) > src.size() {
        return Err(DsdError::Broken("no format"));
    }
    src.read_exact_at(fmt_at, &mut fmt)?;
    if &fmt[..4] != b"fmt " {
        return Err(DsdError::Broken("no format"));
    }
    let word = |at: usize| u32::from_le_bytes(bytes(&fmt, at));
    // 0 is raw DSD, the only id there is.
    if word(16) != 0 {
        return Err(DsdError::Broken("unknown format"));
    }
    let channels = word(24) as usize;
    let block = word(44);
    let order = match word(32) {
        1 => BitOrder::Lsb,
        8 => BitOrder::Msb,
        _ => return Err(DsdError::Broken("bits per sample")),
    };
    if block == 0 || block > 1 << 20 {
        return Err(DsdError::Broken("block size"));
    }
    let data_at = fmt_at.saturating_add(u64::from_le_bytes(bytes(&fmt, 4)).max(52));
    let mut data = [0u8; 12];
    if data_at.saturating_add(12) > src.size() {
        return Err(DsdError::Broken("no data"));
    }
    src.read_exact_at(data_at, &mut data)?;
    if &data[..4] != b"data" {
        return Err(DsdError::Broken("no data"));
    }
    // A file cut short plays as far as it goes.
    let data_len = u64::from_le_bytes(bytes(&data, 4))
        .saturating_sub(12)
        .min(src.size() - data_at - 12);
    let speakers = match word(20) {
        1 => 0x4,
        2 => 0x3,
        3 => 0x7,
        4 => 0x33,
        5 => 0xF,
        6 => 0x37,
        7 => 0x3F,
        _ => 0,
    };
    let whole = u64::from(block) * channels.max(1) as u64;
    let rest = data_len % whole;
    // The last block of every channel, as much as all of them have.
    let last = rest.saturating_sub(whole - u64::from(block));
    let stored = (data_len / whole * u64::from(block) + last) * 8;
    Ok(DsdHeader {
        rate: word(28),
        channels,
        speakers: if speakers_count(speakers) == channels {
            speakers
        } else {
            0
        },
        bits: u64::from_le_bytes(bytes(&fmt, 36)).min(stored),
        packed: false,
        order,
        layout: Layout::Blocks(block),
        data: data_at + 12,
        data_len,
        id3: id3_at(src, meta)?,
    })
}

fn speakers_count(mask: u32) -> usize {
    mask.count_ones() as usize
}

/// Length of the ID3v2 tag at `at`.
fn id3_at(src: &dyn ByteSource, at: u64) -> Result<Option<(u64, u64)>, DsdError> {
    if at == 0 || at.saturating_add(10) > src.size() {
        return Ok(None);
    }
    let mut head = [0u8; 10];
    src.read_exact_at(at, &mut head)?;
    if &head[..3] != b"ID3" {
        return Ok(None);
    }
    let body = head[6..10]
        .iter()
        .fold(0u64, |all, b| all << 7 | u64::from(b & 0x7F));
    let footer = if head[5] & 0x10 != 0 { 10 } else { 0 };
    Ok(Some((at, (10 + body + footer).min(src.size() - at))))
}

/// A DSDIFF chunk: its id, where its content starts and how long it is.
type Chunk = ([u8; 4], u64, u64);

fn chunk_at(src: &dyn ByteSource, at: u64, end: u64) -> Result<Option<Chunk>, DsdError> {
    if at.saturating_add(12) > end {
        return Ok(None);
    }
    let mut head = [0u8; 12];
    src.read_exact_at(at, &mut head)?;
    // Zeros of a file that was not written to its end: every step through
    // them would be a read over the network.
    if !head[..4].iter().all(|b| matches!(b, b' '..=b'~')) {
        return Ok(None);
    }
    let len = u64::from_be_bytes(bytes(&head, 4)).min(end - at - 12);
    Ok(Some((bytes(&head, 0), at + 12, len)))
}

/// Content is padded to an even length.
fn after((_, at, len): Chunk) -> u64 {
    at + len + len % 2
}

fn dff(src: &dyn ByteSource) -> Result<DsdHeader, DsdError> {
    let (mut rate, mut channels, mut speakers) = (0, 0, 0);
    let mut compression = None;
    let mut sound = None;
    let mut id3 = None;
    let end = src.size();
    let mut at = 16;
    for _ in 0..MAX_CHUNKS {
        let Some(chunk) = chunk_at(src, at, end)? else {
            break;
        };
        let (id, start, len) = chunk;
        match &id {
            b"PROP" if len >= 4 => {
                let mut kind = [0u8; 4];
                src.read_exact_at(start, &mut kind)?;
                let mut inner = start + 4;
                for _ in 0..MAX_CHUNKS {
                    let Some(p) = chunk_at(src, inner, start + len)? else {
                        break;
                    };
                    let mut value = vec![0u8; usize::try_from(p.2.min(64)).unwrap_or(0)];
                    src.read_exact_at(p.1, &mut value)?;
                    match &p.0 {
                        b"FS  " if value.len() >= 4 => rate = u32::from_be_bytes(bytes(&value, 0)),
                        b"CHNL" if value.len() >= 2 => {
                            channels = usize::from(u16::from_be_bytes(bytes(&value, 0)));
                            speakers = dff_speakers(&value[2..], channels);
                        }
                        b"CMPR" if value.len() >= 4 => compression = Some(bytes::<4>(&value, 0)),
                        _ => {}
                    }
                    inner = after(p);
                }
            }
            b"DSD " | b"DST " => sound = Some(chunk),
            b"ID3 " => id3 = id3_at(src, start)?,
            _ => {}
        }
        at = after(chunk);
    }
    let Some((id, data, data_len)) = sound else {
        return Err(DsdError::Broken("no data"));
    };
    let packed = &id == b"DST " || compression.is_some_and(|c| &c != b"DSD ");
    let bits = if packed {
        dst_bits(src, data, data_len, rate)?
    } else {
        data_len / channels.max(1) as u64 * 8
    };
    Ok(DsdHeader {
        rate,
        channels,
        speakers,
        bits,
        packed,
        order: BitOrder::Msb,
        layout: Layout::Bytes,
        data,
        data_len,
        id3,
    })
}

/// The WAV mask of DSDIFF's channel ids, if they come in the order of WAV.
fn dff_speakers(ids: &[u8], channels: usize) -> u32 {
    let (mut mask, mut last) = (0, 0);
    for id in ids.as_chunks::<4>().0.iter().take(channels) {
        let speaker = match id {
            b"SLFT" | b"MLFT" => 0x1,
            b"SRGT" | b"MRGT" => 0x2,
            b"C   " => 0x4,
            b"LFE " => 0x8,
            b"LS  " => 0x10,
            b"RS  " => 0x20,
            _ => return 0,
        };
        if speaker <= last {
            return 0;
        }
        last = speaker;
        mask |= speaker;
    }
    if speakers_count(mask) == channels {
        mask
    } else {
        0
    }
}

/// Length of packed sound: `FRTE` has the number of frames and how many of
/// them make a second.
fn dst_bits(src: &dyn ByteSource, at: u64, len: u64, rate: u32) -> Result<u64, DsdError> {
    let Some((id, start, size)) = chunk_at(src, at, at + len)? else {
        return Ok(0);
    };
    if &id != b"FRTE" || size < 6 {
        return Ok(0);
    }
    let mut frte = [0u8; 6];
    src.read_exact_at(start, &mut frte)?;
    let frames = u64::from(u32::from_be_bytes(bytes(&frte, 0)));
    let per_second = u64::from(u16::from_be_bytes(bytes(&frte, 4)));
    Ok((frames * u64::from(rate))
        .checked_div(per_second)
        .unwrap_or(0))
}
