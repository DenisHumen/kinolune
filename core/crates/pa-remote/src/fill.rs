// SPDX-License-Identifier: MPL-2.0
//! A piece of a file that is read while it still arrives (BUG-722).
//!
//! A player gives up on a source that sends nothing for some seconds. On
//! mobile data a block of 2 MiB or a segment of a film takes longer than
//! that, so its bytes go to the reader as they come. What has arrived stays:
//! a reader that comes back, or a connection that broke, goes on from there.
//! A piece nobody reads any more stops, and leaves the connection to the one
//! that plays.

use std::fmt;
use std::io::Read;
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use pa_vfs::{ByteSource, ErrorKind, VfsError};

use crate::live::Meter;

/// The bytes of a piece from some place on.
pub(crate) type Body = Box<dyn Read + Send>;
/// Asks the server for the piece from the given byte on.
pub(crate) type Open = Box<dyn Fn(u64) -> pa_vfs::Result<Body> + Send + Sync>;

/// Nothing came for this long: another connection is tried. Three times
/// this is less than a player waits.
const STALL: Duration = Duration::from_secs(8);
const TRIES: u32 = 3;
/// A piece nobody reads goes on this long: a player often comes back.
const GRACE: Duration = Duration::from_secs(1);
/// Bytes counted at once for the speed.
const COUNT: u64 = 64 * 1024;

struct State {
    bytes: Vec<u8>,
    /// An answer that is there already, not read yet.
    ready: Option<Body>,
    /// No more bytes will come.
    end: bool,
    failed: Option<VfsError>,
    /// Which worker fills it; an older one stops.
    turn: u64,
    running: bool,
    /// Its place among the films that arrive ([`crate::line`]). It belongs to
    /// the turn, not to the thread: that may hang in a dead connection for
    /// a minute (BUG-726).
    film: Option<u64>,
    /// When bytes came last, or a worker started.
    moved: Instant,
    waiting: usize,
    /// When it was read last.
    read: Instant,
    left: bool,
}

struct Inner {
    len: u64,
    open: Open,
    meter: Arc<Meter>,
    /// Not a film: it lets one read first.
    aside: bool,
    /// Read only when all of it is there (BUG-802).
    whole: bool,
    stall: Duration,
    state: Mutex<State>,
    more: Condvar,
}

/// See the module.
pub(crate) struct Filling(Arc<Inner>);

impl fmt::Debug for Filling {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Filling")
            .field("len", &self.0.len)
            .finish_non_exhaustive()
    }
}

impl Inner {
    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The worker of this turn is done.
    fn done(&self, s: &mut State) {
        s.running = false;
        if let Some(id) = s.film.take() {
            self.meter.line.end(id);
        }
    }
}

impl Filling {
    /// A piece of `len` bytes; `ready` is the answer to its first request,
    /// if that was sent. Asks for nothing before the first read.
    pub(crate) fn new(len: u64, open: Open, ready: Option<Body>, meter: Arc<Meter>) -> Self {
        let now = Instant::now();
        Self(Arc::new(Inner {
            len,
            open,
            meter,
            aside: false,
            whole: false,
            stall: STALL,
            state: Mutex::new(State {
                bytes: Vec::new(),
                ready,
                end: len == 0,
                failed: None,
                turn: 0,
                running: false,
                film: None,
                moved: now,
                waiting: 0,
                read: now,
                left: false,
            }),
            more: Condvar::new(),
        }))
    }

    /// Of a read that is not a film ([`crate::line`]).
    pub(crate) fn aside(mut self) -> Self {
        if let Some(inner) = Arc::get_mut(&mut self.0) {
            inner.aside = true;
        }
        self
    }

    /// Of a segment of a film: the player joins what it gets of one to the
    /// next, so half a segment spoils all that follow. It is read when all of
    /// it has arrived; what came before a failure stays (BUG-802).
    pub(crate) fn whole(mut self) -> Self {
        if let Some(inner) = Arc::get_mut(&mut self.0) {
            inner.whole = true;
        }
        self
    }

    #[cfg(test)]
    fn with_stall(mut self, stall: Duration) -> Self {
        Arc::get_mut(&mut self.0).expect("new").stall = stall;
        self
    }

    /// Whether the byte at `offset` is there.
    pub(crate) fn has(&self, offset: u64) -> bool {
        (self.0.state().bytes.len() as u64) > offset
    }

    /// The reader went to another piece.
    pub(crate) fn leave(&self) {
        self.0.state().left = true;
    }

    fn start(&self, s: &mut State) {
        s.turn += 1;
        s.moved = Instant::now();
        s.film = (!self.0.aside).then(|| self.0.meter.line.begin());
        let (inner, turn) = (Arc::clone(&self.0), s.turn);
        s.running = std::thread::Builder::new()
            .name("pa-remote-fill".into())
            .spawn(move || fill(&inner, turn))
            .is_ok();
        if !s.running {
            self.0.done(s);
            s.failed = Some(VfsError::new(ErrorKind::Other, "no thread to read with"));
        }
    }
}

impl Drop for Filling {
    fn drop(&mut self) {
        // The worker sees it with the next bytes.
        let mut s = self.0.state();
        s.turn += 1;
        self.0.done(&mut s);
    }
}

impl ByteSource for Filling {
    fn size(&self) -> u64 {
        self.0.len
    }

    /// The bytes that are there, waiting only while there are none.
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        if offset >= self.0.len || buf.is_empty() {
            return Ok(0);
        }
        let at = usize::try_from(offset).unwrap_or(usize::MAX);
        let mut s = self.0.state();
        s.left = false;
        let mut tries = 0;
        loop {
            s.read = Instant::now();
            if at < s.bytes.len() && (s.end || !self.0.whole) {
                let n = buf.len().min(s.bytes.len() - at);
                buf[..n].copy_from_slice(&s.bytes[at..at + n]);
                return Ok(n);
            }
            if s.end {
                return Ok(0);
            }
            if let Some(e) = s.failed.take() {
                return Err(e);
            }
            if !s.running {
                self.start(&mut s);
                continue;
            }
            let had = s.bytes.len();
            s.waiting += 1;
            let left = self.0.stall.saturating_sub(s.moved.elapsed());
            s = self
                .0
                .more
                .wait_timeout(s, left.max(Duration::from_millis(1)))
                .unwrap_or_else(PoisonError::into_inner)
                .0;
            s.waiting -= 1;
            if s.bytes.len() > had {
                tries = 0;
            } else if s.running && s.moved.elapsed() >= self.0.stall {
                // The worker is stuck in a dead connection: leave it there.
                s.turn += 1;
                s.running = false;
                if let Some(id) = s.film.take() {
                    self.0.meter.line.lost(id);
                }
                tries += 1;
                if tries >= TRIES {
                    return Err(VfsError::new(
                        ErrorKind::TimedOut,
                        "the server did not answer in time",
                    ));
                }
            }
        }
    }
}

fn fill(inner: &Inner, turn: u64) {
    let fail = |e: VfsError| {
        let mut s = inner.state();
        if s.turn == turn {
            s.failed = Some(e);
            inner.done(&mut s);
            inner.more.notify_all();
        }
    };
    let mut part = vec![0u8; 32 * 1024];
    loop {
        let (from, ready) = {
            let mut s = inner.state();
            if s.turn != turn {
                return;
            }
            (s.bytes.len() as u64, s.ready.take())
        };
        let mut since = Instant::now();
        let mut count = 0u64;
        let mut body = match ready.map_or_else(|| (inner.open)(from), Ok) {
            Ok(b) => b,
            Err(e) => return fail(e),
        };
        let mut came = false;
        loop {
            let n = match body.read(&mut part) {
                Ok(n) => n,
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                // Cut off on the way: the rest with a new request.
                Err(_) if came => break,
                Err(e) => {
                    return fail(VfsError::new(ErrorKind::Unavailable, e.to_string()));
                }
            };
            came = true;
            count += n as u64;
            let mut s = inner.state();
            if s.turn != turn {
                return;
            }
            if inner.whole && n == 0 && (s.bytes.len() as u64) < inner.len {
                drop(s);
                return fail(VfsError::new(
                    ErrorKind::Unavailable,
                    "the segment ended early",
                ));
            }
            let room = usize::try_from(inner.len)
                .unwrap_or(usize::MAX)
                .saturating_sub(s.bytes.len());
            s.bytes.extend_from_slice(&part[..n.min(room)]);
            s.moved = Instant::now();
            s.end = n == 0 || s.bytes.len() as u64 >= inner.len;
            let (end, idle) = (s.end, s.left && s.waiting == 0 && s.read.elapsed() > GRACE);
            if end || idle {
                inner.done(&mut s);
            }
            inner.more.notify_all();
            drop(s);
            if end || count >= COUNT {
                inner.meter.add(since, count, since.elapsed());
                since = Instant::now();
                count = 0;
            }
            if end {
                // To the end of the answer: the connection is used again.
                let _ = body.read(&mut part);
            }
            if end || idle {
                return;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::mpsc::{Receiver, channel};

    /// Gives what is sent to it; an empty part breaks the connection.
    struct Line(Receiver<Vec<u8>>);
    impl Read for Line {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            match self.0.recv() {
                Ok(part) if part.is_empty() => Err(std::io::ErrorKind::ConnectionReset.into()),
                Ok(part) => {
                    buf[..part.len()].copy_from_slice(&part);
                    Ok(part.len())
                }
                Err(_) => Ok(0),
            }
        }
    }

    fn rest(all: &'static [u8], asked: &Arc<AtomicUsize>) -> Open {
        let asked = Arc::clone(asked);
        Box::new(move |from| {
            asked.fetch_add(1, Ordering::SeqCst);
            Ok(Box::new(&all[usize::try_from(from).unwrap()..]))
        })
    }

    #[test]
    fn what_arrived_is_read_before_the_rest() {
        let (tx, rx) = channel();
        let asked = Arc::new(AtomicUsize::new(0));
        let f = Filling::new(
            6,
            rest(b"abcdef", &asked),
            Some(Box::new(Line(rx))),
            Arc::default(),
        );
        tx.send(b"abc".to_vec()).unwrap();
        let mut buf = [0; 6];
        assert_eq!(f.read_at(0, &mut buf).unwrap(), 3);
        assert_eq!(&buf[..3], b"abc");
        // It breaks: the rest comes with a new request from that place.
        tx.send(Vec::new()).unwrap();
        assert_eq!(f.read_at(3, &mut buf).unwrap(), 3);
        assert_eq!(&buf[..3], b"def");
        assert_eq!(f.read_at(6, &mut buf).unwrap(), 0);
        assert_eq!(asked.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn a_segment_is_read_only_when_all_of_it_is_there() {
        let (tx, rx) = channel();
        let asked = Arc::new(AtomicUsize::new(0));
        let n = Arc::clone(&asked);
        // The network is gone for the first question after the break.
        let open: Open = Box::new(move |from| match n.fetch_add(1, Ordering::SeqCst) {
            0 => Err(VfsError::new(ErrorKind::Unavailable, "away")),
            _ => Ok(Box::new(&b"abcdef"[usize::try_from(from).unwrap()..])),
        });
        let f = Filling::new(6, open, Some(Box::new(Line(rx))), Arc::default()).whole();
        tx.send(b"abc".to_vec()).unwrap();
        tx.send(Vec::new()).unwrap();
        let mut buf = [0; 6];
        // Not the half that came.
        let e = f.read_at(0, &mut buf).unwrap_err();
        assert_eq!(e.kind(), ErrorKind::Unavailable);
        assert_eq!(f.read_at(0, &mut buf).unwrap(), 6);
        assert_eq!(&buf, b"abcdef");
        assert_eq!(asked.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn a_segment_that_ended_early_is_asked_for_again() {
        let (tx, rx) = channel();
        let asked = Arc::new(AtomicUsize::new(0));
        let f = Filling::new(
            6,
            rest(b"abcdef", &asked),
            Some(Box::new(Line(rx))),
            Arc::default(),
        )
        .whole();
        tx.send(b"abc".to_vec()).unwrap();
        drop(tx);
        let mut buf = [0; 6];
        assert!(f.read_at(0, &mut buf).is_err());
        assert_eq!(f.read_at(0, &mut buf).unwrap(), 6);
        assert_eq!(&buf, b"abcdef");
    }

    #[test]
    fn a_dead_connection_is_replaced() {
        let (_tx, rx) = channel();
        let asked = Arc::new(AtomicUsize::new(0));
        let f = Filling::new(
            3,
            rest(b"abc", &asked),
            Some(Box::new(Line(rx))),
            Arc::default(),
        )
        .with_stall(Duration::from_millis(50));
        let mut buf = [0; 3];
        f.read_exact_at(0, &mut buf).unwrap();
        assert_eq!(&buf, b"abc");
        assert_eq!(asked.load(Ordering::SeqCst), 1);
    }

    /// Whether a seek preview may read now, or soon.
    fn preview_goes(meter: &Meter) -> bool {
        // A worker that is still there counts as slow by now.
        std::thread::sleep(Duration::from_millis(600));
        let since = Instant::now();
        let _turn = meter.line.turn_within(Duration::from_secs(3));
        since.elapsed() < Duration::from_secs(3)
    }

    #[test]
    fn a_dead_connection_does_not_hold_the_previews() {
        let (_tx, rx) = channel();
        let meter = Arc::<Meter>::default();
        let f = Filling::new(
            3,
            rest(b"abc", &Arc::default()),
            Some(Box::new(Line(rx))),
            Arc::clone(&meter),
        )
        .with_stall(Duration::from_millis(50));
        f.read_exact_at(0, &mut [0; 3]).unwrap();
        assert!(preview_goes(&meter));
    }

    #[test]
    fn a_closed_player_does_not_hold_the_previews() {
        let (tx, rx) = channel();
        let meter = Arc::<Meter>::default();
        let f = Filling::new(
            3,
            rest(b"abc", &Arc::default()),
            Some(Box::new(Line(rx))),
            Arc::clone(&meter),
        );
        tx.send(b"a".to_vec()).unwrap();
        assert_eq!(f.read_at(0, &mut [0; 3]).unwrap(), 1);
        drop(f);
        assert!(preview_goes(&meter));
    }

    #[test]
    fn a_server_that_says_nothing_is_an_error_in_the_end() {
        let open: Open = Box::new(|_| {
            std::thread::sleep(Duration::from_secs(5));
            Ok(Box::new(std::io::empty()))
        });
        let f = Filling::new(3, open, None, Arc::default()).with_stall(Duration::from_millis(30));
        let e = f.read_at(0, &mut [0; 3]).unwrap_err();
        assert_eq!(e.kind(), ErrorKind::TimedOut);
    }

    #[test]
    fn a_refusal_is_told_and_the_next_read_asks_again() {
        let asked = Arc::new(AtomicUsize::new(0));
        let n = Arc::clone(&asked);
        let open: Open = Box::new(move |_| match n.fetch_add(1, Ordering::SeqCst) {
            0 => Err(VfsError::new(ErrorKind::Unavailable, "away")),
            _ => Ok(Box::new(&b"abc"[..])),
        });
        let f = Filling::new(3, open, None, Arc::default());
        let mut buf = [0; 3];
        assert!(f.read_at(0, &mut buf).is_err());
        f.read_exact_at(0, &mut buf).unwrap();
        assert_eq!(&buf, b"abc");
    }

    #[test]
    fn a_piece_nobody_reads_stops_and_goes_on_later() {
        let (tx, rx) = channel();
        let asked = Arc::new(AtomicUsize::new(0));
        let f = Filling::new(
            4,
            rest(b"abcd", &asked),
            Some(Box::new(Line(rx))),
            Arc::default(),
        );
        tx.send(b"a".to_vec()).unwrap();
        let mut buf = [0; 4];
        assert_eq!(f.read_at(0, &mut buf).unwrap(), 1);
        f.leave();
        std::thread::sleep(GRACE + Duration::from_millis(100));
        tx.send(b"b".to_vec()).unwrap();
        while f.0.state().running {
            std::thread::sleep(Duration::from_millis(5));
        }
        // The line is given back: nobody takes from it. The worker lets go of
        // it a moment after it says that it stopped.
        while tx.send(b"c".to_vec()).is_ok() {
            std::thread::sleep(Duration::from_millis(5));
        }
        f.read_exact_at(0, &mut buf).unwrap();
        assert_eq!(&buf, b"abcd");
        assert_eq!(asked.load(Ordering::SeqCst), 1);
    }
}
