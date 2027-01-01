// SPDX-License-Identifier: MPL-2.0
//! The bits of a DSD file in the order they sound, whatever their order in
//! the file.

use std::sync::Arc;

use pa_vfs::ByteSource;

use crate::{BitOrder, DsdError, DsdHeader, Layout, SILENCE};

/// An open DSD file.
#[derive(Debug, Clone)]
pub struct DsdFile {
    source: Arc<dyn ByteSource>,
    header: DsdHeader,
}

impl DsdFile {
    /// Opens a DSF or DSDIFF file.
    ///
    /// # Errors
    ///
    /// [`DsdError`]; `NotDsd` and `Packed` are for another reader.
    pub fn open(source: Arc<dyn ByteSource>) -> Result<Self, DsdError> {
        let header = DsdHeader::read(&*source)?;
        if header.packed {
            return Err(DsdError::Packed);
        }
        Ok(Self { source, header })
    }

    /// What the file says about itself.
    #[must_use]
    pub fn header(&self) -> &DsdHeader {
        &self.header
    }

    /// The file itself.
    pub(crate) fn source(&self) -> &Arc<dyn ByteSource> {
        &self.source
    }

    /// Bytes per channel; the last one may be filled up with silence.
    #[must_use]
    pub fn bytes(&self) -> u64 {
        self.header.bits.div_ceil(8)
    }

    /// Reads `len` bytes of every channel from byte `first` on into
    /// `out[channel]`, the oldest bit highest. Behind the end there is
    /// nothing: the vectors are shorter then.
    ///
    /// # Errors
    ///
    /// The source cannot be read.
    pub fn read(&self, first: u64, len: usize, out: &mut Vec<Vec<u8>>) -> pa_vfs::Result<()> {
        let channels = self.header.channels;
        out.resize_with(channels, Vec::new);
        out.iter_mut().for_each(Vec::clear);
        let end = first.saturating_add(len as u64).min(self.bytes());
        if first >= end {
            return Ok(());
        }
        match self.header.layout {
            Layout::Bytes => {
                let mut raw = vec![0; (end - first) as usize * channels];
                let at = self.header.data + first * channels as u64;
                self.source.read_exact_at(at, &mut raw)?;
                for (c, channel) in out.iter_mut().enumerate() {
                    channel.extend(raw.iter().skip(c).step_by(channels));
                }
            }
            Layout::Blocks(block) => {
                let block = u64::from(block);
                let whole = block * channels as u64;
                let from = first / block * whole;
                let to = (end.div_ceil(block) * whole).min(self.header.data_len);
                let mut raw = vec![0; (to - from) as usize];
                self.source
                    .read_exact_at(self.header.data + from, &mut raw)?;
                let mut at = first;
                while at < end {
                    let (group, inside) = (at / block, at % block);
                    let n = (block - inside).min(end - at) as usize;
                    for (c, channel) in out.iter_mut().enumerate() {
                        let start = (group * whole - from + c as u64 * block + inside) as usize;
                        channel.extend_from_slice(&raw[start..start + n]);
                    }
                    at += n as u64;
                }
            }
        }
        if self.header.order == BitOrder::Lsb {
            for b in out.iter_mut().flatten() {
                *b = b.reverse_bits();
            }
        }
        let odd = self.header.bits % 8;
        if odd != 0 && end == self.bytes() {
            let music = 0xFFu8 << (8 - odd);
            for b in out.iter_mut().filter_map(|c| c.last_mut()) {
                *b = *b & music | SILENCE & !music;
            }
        }
        Ok(())
    }

    /// The same for a window that may begin before the music and end behind
    /// it: there the music is mirrored. A filter then finds no step at the
    /// joint of two tracks that run into each other.
    pub(crate) fn read_mirrored(
        &self,
        first: i64,
        len: usize,
        out: &mut Vec<Vec<u8>>,
    ) -> pa_vfs::Result<()> {
        let total = self.bytes() as i64;
        let end = first + len as i64;
        if first >= 0 && end <= total || total == 0 {
            return self.read(first as u64, len, out);
        }
        // Where a byte of the window really is, and whether it is turned.
        let place = |mut i: i64| {
            let period = 2 * total;
            i = i.rem_euclid(period);
            if i < total {
                (i, false)
            } else {
                (period - 1 - i, true)
            }
        };
        let (mut low, mut high) = (i64::MAX, 0);
        for i in first..end {
            let (at, _) = place(i);
            low = low.min(at);
            high = high.max(at + 1);
        }
        let mut real = Vec::new();
        self.read(low as u64, (high - low) as usize, &mut real)?;
        out.resize_with(self.header.channels, Vec::new);
        for (channel, real) in out.iter_mut().zip(&real) {
            channel.clear();
            channel.extend((first..end).map(|i| {
                let (at, turned) = place(i);
                let b = real[(at - low) as usize];
                if turned { b.reverse_bits() } else { b }
            }));
        }
        Ok(())
    }
}
