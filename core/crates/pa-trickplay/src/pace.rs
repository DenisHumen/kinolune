// SPDX-License-Identifier: MPL-2.0
//! Background reads that leave the link to playback (BUG-002).
//!
//! Generation seeks around the whole file with several workers. On a
//! network share it shares the link, and on SMB the connection pool, with
//! the player of the same file; unpaced, it took the bandwidth the player
//! needed to fill its first buffer and playback stalled in the first
//! seconds of a first view (QA-016). [`PacedSource`] caps the throughput of
//! all readers of one handle together, so generation stays a background
//! job.

use std::fmt;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use pa_vfs::{ByteSource, Result};

/// Reads ahead of the pace that may happen without waiting: one typical
/// demuxer read, so short bursts are not chopped into sleeps.
const BURST: Duration = Duration::from_millis(250);

/// A [`ByteSource`] whose reads, from all threads together, average at most
/// `bytes_per_sec`. A read is never split; the reader sleeps after it
/// until the pace allows the next one.
pub struct PacedSource {
    inner: Arc<dyn ByteSource>,
    bytes_per_sec: u64,
    /// When the bytes read so far will have been "paid for".
    free_at: Mutex<Option<Instant>>,
}

impl fmt::Debug for PacedSource {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PacedSource")
            .field("inner", &self.inner)
            .field("bytes_per_sec", &self.bytes_per_sec)
            .finish()
    }
}

impl PacedSource {
    /// Paces `inner` to `bytes_per_sec` (at least 1).
    #[must_use]
    pub fn new(inner: Arc<dyn ByteSource>, bytes_per_sec: u64) -> Self {
        Self {
            inner,
            bytes_per_sec: bytes_per_sec.max(1),
            free_at: Mutex::new(None),
        }
    }

    /// How long a read of `bytes` delays the next one at this pace.
    fn cost(&self, bytes: usize) -> Duration {
        Duration::from_secs_f64(bytes as f64 / self.bytes_per_sec as f64)
    }

    /// Books `bytes` and returns how long the caller must wait now.
    fn book(&self, bytes: usize, now: Instant) -> Duration {
        let mut free_at = self.free_at.lock().unwrap_or_else(PoisonError::into_inner);
        let start = free_at.map_or(now, |t| t.max(now));
        let next = start + self.cost(bytes);
        *free_at = Some(next);
        next.saturating_duration_since(now + BURST)
    }
}

impl ByteSource for PacedSource {
    fn size(&self) -> u64 {
        self.inner.size()
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> Result<usize> {
        let n = self.inner.read_at(offset, buf)?;
        let wait = self.book(n, Instant::now());
        if !wait.is_zero() {
            std::thread::sleep(wait);
        }
        Ok(n)
    }

    fn hint_random_access(&self) {
        self.inner.hint_random_access();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Debug)]
    struct Zeros(u64);

    impl ByteSource for Zeros {
        fn size(&self) -> u64 {
            self.0
        }
        fn read_at(&self, offset: u64, buf: &mut [u8]) -> Result<usize> {
            let n = buf
                .len()
                .min(usize::try_from(self.0.saturating_sub(offset)).unwrap_or(0));
            buf[..n].fill(0);
            Ok(n)
        }
    }

    #[test]
    fn bursts_pass_then_the_pace_holds() {
        let p = PacedSource::new(Arc::new(Zeros(1 << 30)), 1_000_000);
        let now = Instant::now();
        // 200 ms worth: inside the burst allowance.
        assert_eq!(p.book(200_000, now), Duration::ZERO);
        // Another 300 ms worth: 500 ms booked, 250 ms over the burst.
        let wait = p.book(300_000, now);
        assert!(
            wait >= Duration::from_millis(249) && wait <= Duration::from_millis(251),
            "{wait:?}"
        );
    }

    #[test]
    fn idle_time_is_not_saved_up() {
        let p = PacedSource::new(Arc::new(Zeros(1 << 30)), 1_000_000);
        let then = Instant::now();
        let _ = p.book(100_000, then);
        // A long pause later, the pace starts from now, not from the past.
        let later = then + Duration::from_secs(60);
        assert_eq!(p.book(200_000, later), Duration::ZERO);
        assert!(p.book(200_000, later) > Duration::ZERO);
    }

    #[test]
    fn reads_average_the_pace() {
        // 4 MB/s, 1.2 MB in 64 KiB reads: at least ~0.05 s beyond the burst.
        let p = PacedSource::new(Arc::new(Zeros(1 << 30)), 4_000_000);
        let began = Instant::now();
        let mut buf = vec![0u8; 64 * 1024];
        let mut read = 0usize;
        while read < 1_200_000 {
            read += p.read_at(read as u64, &mut buf).unwrap();
        }
        let took = began.elapsed();
        // 1.2 MB at 4 MB/s = 300 ms, minus the 250 ms burst.
        assert!(took >= Duration::from_millis(40), "{took:?}");
        assert!(took < Duration::from_secs(2), "{took:?}");
    }
}
