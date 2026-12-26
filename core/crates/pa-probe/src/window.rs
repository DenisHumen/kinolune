// SPDX-License-Identifier: MPL-2.0
//! A [`ByteSource`] that only serves the head and the tail of a file.
//!
//! libavformat reads as much as it likes; this wrapper keeps a probe within
//! a fixed budget on slow network sources. Reads inside the first
//! `head` bytes or the last `tail` bytes go to the inner source; reads
//! elsewhere return end of file, which libavformat treats as a short file
//! and stops analysing. The tail serves the indexes some containers keep
//! at the end (MP4 `moov` after `mdat`) and the last timestamps that give
//! MPEG-TS its duration.
//!
//! libavformat also goes back: it analyses the head of an MPEG-TS file,
//! reads the tail for the duration and then parses the head again. What was
//! read once is kept until the probe ends and served from memory, so the
//! inner source never delivers more than `head + tail` bytes.

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use pa_vfs::{ByteSource, ErrorKind, Result, VfsError};

/// Message of the error returned after cancellation.
pub(crate) const CANCELLED: &str = "probe cancelled";

/// See the module docs.
#[derive(Debug)]
pub(crate) struct WindowedSource {
    inner: Arc<dyn ByteSource>,
    size: u64,
    head_end: u64,
    tail_start: u64,
    cancel: Option<Arc<AtomicBool>>,
    /// Bytes delivered by the inner source.
    pub(crate) bytes_read: AtomicU64,
    /// Set when a read was cut by the window.
    pub(crate) truncated: AtomicBool,
    /// What was read, by offset; the pieces do not overlap.
    kept: Mutex<BTreeMap<u64, Vec<u8>>>,
}

impl WindowedSource {
    pub(crate) fn new(
        inner: Arc<dyn ByteSource>,
        head: u64,
        tail: u64,
        cancel: Option<Arc<AtomicBool>>,
    ) -> Self {
        let size = inner.size();
        let head_end = head.min(size);
        let tail_start = size.saturating_sub(tail).max(head_end);
        Self {
            inner,
            size,
            head_end,
            tail_start,
            cancel,
            bytes_read: AtomicU64::new(0),
            truncated: AtomicBool::new(false),
            kept: Mutex::new(BTreeMap::new()),
        }
    }

    /// The readable range that contains `offset` ends here; `None` if
    /// `offset` is in the gap between head and tail.
    fn range_end(&self, offset: u64) -> Option<u64> {
        if offset < self.head_end {
            Some(self.head_end)
        } else if offset >= self.tail_start {
            Some(self.size)
        } else {
            None
        }
    }
}

impl ByteSource for WindowedSource {
    fn size(&self) -> u64 {
        self.size
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> Result<usize> {
        if self
            .cancel
            .as_ref()
            .is_some_and(|c| c.load(Ordering::Relaxed))
        {
            return Err(VfsError::new(ErrorKind::Other, CANCELLED));
        }
        if offset >= self.size || buf.is_empty() {
            return Ok(0);
        }
        let Some(end) = self.range_end(offset) else {
            self.truncated.store(true, Ordering::Relaxed);
            return Ok(0);
        };
        let want = usize::try_from(end - offset).map_or(buf.len(), |n| n.min(buf.len()));
        // Cut at the end of the head while a gap follows it.
        if want < buf.len() && end < self.tail_start {
            self.truncated.store(true, Ordering::Relaxed);
        }
        // Held over the read: a probe reads from one thread, and two reads of
        // the same bytes must not both reach the source.
        let mut kept = self.kept.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some((start, piece)) = kept.range(..=offset).next_back()
            && let Ok(skip) = usize::try_from(offset - start)
            && skip < piece.len()
        {
            let n = want.min(piece.len() - skip);
            buf[..n].copy_from_slice(&piece[skip..skip + n]);
            return Ok(n);
        }
        // Up to the next piece; the caller asks again for the rest.
        let want = kept
            .range(offset..)
            .next()
            .and_then(|(next, _)| usize::try_from(next - offset).ok())
            .map_or(want, |gap| gap.min(want));
        let n = self.inner.read_at(offset, &mut buf[..want])?;
        self.bytes_read.fetch_add(n as u64, Ordering::Relaxed);
        if n > 0 {
            kept.insert(offset, buf[..n].to_vec());
        }
        Ok(n)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Debug)]
    struct Mem(Vec<u8>);

    impl ByteSource for Mem {
        fn size(&self) -> u64 {
            self.0.len() as u64
        }
        fn read_at(&self, offset: u64, buf: &mut [u8]) -> Result<usize> {
            let data = self.0.get(offset as usize..).unwrap_or(&[]);
            let n = data.len().min(buf.len());
            buf[..n].copy_from_slice(&data[..n]);
            Ok(n)
        }
    }

    fn src(len: usize, head: u64, tail: u64) -> WindowedSource {
        WindowedSource::new(
            Arc::new(Mem((0..len).map(|i| i as u8).collect())),
            head,
            tail,
            None,
        )
    }

    #[test]
    fn serves_head_and_tail_only() {
        let w = src(100, 10, 20);
        let mut buf = [0u8; 30];
        assert_eq!(w.read_at(0, &mut buf).unwrap(), 10);
        assert_eq!(buf[9], 9);
        assert!(w.truncated.load(Ordering::Relaxed));
        assert_eq!(w.read_at(50, &mut buf).unwrap(), 0);
        assert_eq!(w.read_at(80, &mut buf).unwrap(), 20);
        assert_eq!(buf[0], 80);
        assert_eq!(w.read_at(100, &mut buf).unwrap(), 0);
        assert_eq!(w.bytes_read.load(Ordering::Relaxed), 30);
    }

    #[test]
    fn a_second_read_does_not_reach_the_source() {
        let w = src(100, 40, 20);
        let mut buf = [0u8; 16];
        assert_eq!(w.read_at(8, &mut buf).unwrap(), 16);
        // Before the piece: only up to it, then the piece itself.
        assert_eq!(w.read_at(0, &mut buf).unwrap(), 8);
        assert_eq!(buf[..8], [0, 1, 2, 3, 4, 5, 6, 7]);
        assert_eq!(w.bytes_read.load(Ordering::Relaxed), 24);
        assert_eq!(w.read_at(12, &mut buf).unwrap(), 12);
        assert_eq!(buf[..12], [12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23]);
        assert_eq!(w.bytes_read.load(Ordering::Relaxed), 24);
        // Everything, several times over: the window once.
        for _ in 0..3 {
            for (from, to) in [(0, 40), (80, 100)] {
                let mut at = from;
                while at < to {
                    let n = w.read_at(at, &mut buf).unwrap();
                    assert!(n > 0);
                    assert!((0..n).all(|i| u64::from(buf[i]) == at + i as u64));
                    at += n as u64;
                }
            }
        }
        assert_eq!(w.bytes_read.load(Ordering::Relaxed), 60);
    }

    #[test]
    fn small_files_are_read_whole() {
        let w = src(50, 40, 20);
        let mut buf = [0u8; 64];
        assert_eq!(w.read_at(0, &mut buf).unwrap(), 40);
        assert_eq!(w.read_at(40, &mut buf).unwrap(), 10);
        assert!(!w.truncated.load(Ordering::Relaxed));
    }

    #[test]
    fn cancel_fails_reads() {
        let flag = Arc::new(AtomicBool::new(false));
        let w = WindowedSource::new(Arc::new(Mem(vec![0; 10])), 8, 0, Some(flag.clone()));
        let mut buf = [0u8; 4];
        assert_eq!(w.read_at(0, &mut buf).unwrap(), 4);
        flag.store(true, Ordering::Relaxed);
        assert_eq!(w.read_at(0, &mut buf).unwrap_err().kind(), ErrorKind::Other);
    }
}
