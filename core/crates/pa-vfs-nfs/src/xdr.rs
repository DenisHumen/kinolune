// SPDX-License-Identifier: MPL-2.0
//! XDR (RFC 4506): big-endian words, opaque data padded to four bytes.

use crate::error::{Fail, bad_reply};

/// Builds a message.
#[derive(Default)]
pub(crate) struct Writer(pub(crate) Vec<u8>);

impl Writer {
    pub(crate) fn u32(&mut self, v: u32) -> &mut Self {
        self.0.extend_from_slice(&v.to_be_bytes());
        self
    }

    pub(crate) fn u64(&mut self, v: u64) -> &mut Self {
        self.0.extend_from_slice(&v.to_be_bytes());
        self
    }

    /// Fixed-length opaque data; `b` is a multiple of four long.
    pub(crate) fn fixed(&mut self, b: &[u8]) -> &mut Self {
        debug_assert_eq!(b.len() % 4, 0);
        self.0.extend_from_slice(b);
        self
    }

    /// Variable-length opaque data or a string.
    pub(crate) fn opaque(&mut self, b: &[u8]) -> &mut Self {
        self.u32(u32::try_from(b.len()).unwrap_or(u32::MAX));
        self.0.extend_from_slice(b);
        self.0.resize(self.0.len().next_multiple_of(4), 0);
        self
    }
}

/// Reads a message; every read is bounds-checked, the server is not trusted.
pub(crate) struct Reader<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> Reader<'a> {
    pub(crate) fn new(data: &'a [u8]) -> Self {
        Self { data, pos: 0 }
    }

    fn take(&mut self, n: usize) -> Result<&'a [u8], Fail> {
        let end = self.pos.checked_add(n).ok_or_else(bad_reply)?;
        let b = self.data.get(self.pos..end).ok_or_else(bad_reply)?;
        self.pos = end;
        Ok(b)
    }

    pub(crate) fn skip(&mut self, n: usize) -> Result<(), Fail> {
        self.take(n).map(|_| ())
    }

    pub(crate) fn u32(&mut self) -> Result<u32, Fail> {
        let b = self.take(4)?;
        Ok(u32::from_be_bytes([b[0], b[1], b[2], b[3]]))
    }

    pub(crate) fn u64(&mut self) -> Result<u64, Fail> {
        Ok(u64::from(self.u32()?) << 32 | u64::from(self.u32()?))
    }

    pub(crate) fn bool(&mut self) -> Result<bool, Fail> {
        Ok(self.u32()? != 0)
    }

    pub(crate) fn opaque(&mut self) -> Result<&'a [u8], Fail> {
        let n = self.u32()? as usize;
        let b = self.take(n)?;
        // Some servers leave out the padding at the very end.
        self.pos = self.pos.next_multiple_of(4).min(self.data.len());
        Ok(b)
    }

    /// Bytes read so far.
    pub(crate) fn pos(&self) -> usize {
        self.pos
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words_and_padded_data_round_trip() {
        let mut w = Writer::default();
        w.u32(7).u64(1 << 40).opaque(b"abcde").opaque(b"").u32(1);
        assert_eq!(w.0.len(), 4 + 8 + 4 + 8 + 4 + 4);
        let mut r = Reader::new(&w.0);
        assert_eq!(r.u32().unwrap(), 7);
        assert_eq!(r.u64().unwrap(), 1 << 40);
        assert_eq!(r.opaque().unwrap(), b"abcde");
        assert_eq!(r.opaque().unwrap(), b"");
        assert!(r.bool().unwrap());
        assert!(r.u32().is_err(), "past the end");
    }

    #[test]
    fn a_length_past_the_end_is_an_error() {
        let mut w = Writer::default();
        w.u32(u32::MAX).u32(0);
        assert!(Reader::new(&w.0).opaque().is_err());
    }
}
