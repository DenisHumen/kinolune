// SPDX-License-Identifier: MPL-2.0
//! Reading a file that is in several places (LIB-034): the way that was
//! asked for, and when it does not answer, the next one, from the same
//! offset and without a word to the reader. The bytes are the same
//! ([`crate::ways`]), so a player does not notice more than a short wait,
//! also in the middle of a film.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use pa_vfs::{ByteSource, ErrorKind, VfsError, VfsPath};

use crate::connect::{Lent, SourceOpener};

/// How long a way may take before the next one is tried.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Patience {
    /// To open the file: less than the connect timeout of a server that is
    /// switched off.
    pub open: Duration,
    /// To answer a read: a disk that has to spin up first gets the time, a
    /// server that vanished does not get its whole request timeout (60 s).
    pub read: Duration,
}

impl Default for Patience {
    fn default() -> Self {
        Self {
            open: Duration::from_secs(4),
            read: Duration::from_secs(10),
        }
    }
}

/// Sources that did not answer lately: their ways are tried last.
#[derive(Debug, Default)]
pub(crate) struct Silent(HashMap<i64, (Instant, Duration)>);

impl Silent {
    const FIRST: Duration = Duration::from_secs(60);
    const LONGEST: Duration = Duration::from_secs(600);

    /// It failed: left aside for a minute, then for twice as long each time.
    pub fn failed(&mut self, source: i64) {
        let wait = self
            .0
            .get(&source)
            .map_or(Self::FIRST, |(_, w)| (*w * 2).min(Self::LONGEST));
        self.0.insert(source, (Instant::now(), wait));
    }

    pub fn answered(&mut self, source: i64) {
        self.0.remove(&source);
    }

    pub fn is(&self, source: i64) -> bool {
        self.0
            .get(&source)
            .is_some_and(|(at, wait)| at.elapsed() < *wait)
    }
}

type Job = Box<dyn FnOnce() + Send>;

/// Threads that wait for a slow source instead of the reader. One is kept
/// between the reads; one that hangs is left behind and ends by itself.
#[derive(Debug, Default)]
struct Waiters(Mutex<Vec<mpsc::Sender<Job>>>);

impl Waiters {
    /// The result of `f`, or `None` when it takes longer than `patience`.
    fn within<T: Send + 'static>(
        &self,
        patience: Duration,
        f: impl FnOnce() -> T + Send + 'static,
    ) -> Option<T> {
        let kept = lock(&self.0).pop();
        let thread = match kept {
            Some(t) => t,
            None => {
                let (tx, rx) = mpsc::channel::<Job>();
                std::thread::Builder::new()
                    .name("pa-way".into())
                    .spawn(move || rx.into_iter().for_each(|job| job()))
                    .ok()?;
                tx
            }
        };
        let (tx, rx) = mpsc::channel();
        thread
            .send(Box::new(move || {
                let _ = tx.send(f());
            }))
            .ok()?;
        match rx.recv_timeout(patience) {
            Ok(v) => {
                lock(&self.0).push(thread);
                Some(v)
            }
            Err(RecvTimeoutError::Timeout | RecvTimeoutError::Disconnected) => None,
        }
    }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// An open file with other ways to it.
#[derive(Debug)]
pub(crate) struct AnyWay {
    opener: SourceOpener,
    ways: Vec<(i64, VfsPath)>,
    patience: Patience,
    size: u64,
    /// The way that is read now.
    now: Mutex<(usize, Arc<Lent>)>,
    random: AtomicBool,
    waiters: Waiters,
}

/// Why a way was left.
fn silent() -> VfsError {
    VfsError::new(ErrorKind::TimedOut, "the source does not answer")
}

impl AnyWay {
    /// Opens the first of `ways` that answers; the ones of sources that were
    /// silent lately come last.
    pub fn open(
        opener: SourceOpener,
        mut ways: Vec<(i64, VfsPath)>,
        patience: Patience,
    ) -> pa_vfs::Result<Self> {
        ways.sort_by_key(|(source, _)| opener.is_silent(*source));
        let waiters = Waiters::default();
        let (mut found, mut slow, mut first_error) = (None, None, None);
        for i in 0..ways.len() {
            let last = i + 1 == ways.len();
            match open_way(&opener, &waiters, patience, &ways, i, last) {
                Ok(file) => {
                    found = Some((i, file));
                    break;
                }
                Err(e) => {
                    if !last && e.kind() == ErrorKind::TimedOut {
                        slow = slow.or(Some(i));
                    }
                    first_error = first_error.or(Some(e));
                }
            }
        }
        // The first way that was only slow gets all the time it needs, as in
        // `read_at`: over mobile data a server may take longer, and the share
        // at home cannot be reached (BUG-726).
        if found.is_none()
            && let Some(i) = slow
        {
            found = open_way(&opener, &waiters, patience, &ways, i, true)
                .ok()
                .map(|file| (i, file));
        }
        let Some((i, file)) = found else {
            return Err(first_error.unwrap_or_else(silent));
        };
        Ok(Self {
            size: file.size(),
            now: Mutex::new((i, file)),
            opener,
            ways,
            patience,
            random: AtomicBool::new(false),
            waiters,
        })
    }

    fn current(&self) -> (usize, Arc<Lent>) {
        let now = lock(&self.now);
        (now.0, Arc::clone(&now.1))
    }

    /// Reads from `file`; without `wait` at most for [`Patience::read`].
    fn read(
        &self,
        file: &Arc<Lent>,
        offset: u64,
        buf: &mut [u8],
        wait: bool,
    ) -> pa_vfs::Result<usize> {
        let n = if wait {
            file.read_at(offset, buf)?
        } else {
            let (file, len) = (Arc::clone(file), buf.len());
            let bytes = self
                .waiters
                .within(self.patience.read, move || {
                    let mut own = vec![0; len];
                    file.read_at(offset, &mut own).map(|n| {
                        own.truncate(n);
                        own
                    })
                })
                .unwrap_or_else(|| Err(silent()))?;
            buf[..bytes.len()].copy_from_slice(&bytes);
            bytes.len()
        };
        if n == 0 {
            // Inside the file: it was cut short there.
            return Err(VfsError::new(ErrorKind::Other, "the file ends too early"));
        }
        Ok(n)
    }

    /// The next way after the ones in `tried`, opened.
    fn next(&self, tried: &mut Vec<usize>) -> Option<Arc<Lent>> {
        for i in 0..self.ways.len() {
            if tried.contains(&i) {
                continue;
            }
            tried.push(i);
            let last = tried.len() == self.ways.len();
            let opened = open_way(
                &self.opener,
                &self.waiters,
                self.patience,
                &self.ways,
                i,
                last,
            );
            // Another size: that file was changed and is not this one now.
            if let Ok(file) = opened
                && file.size() == self.size
            {
                if self.random.load(Ordering::Relaxed) {
                    file.hint_random_access();
                }
                *lock(&self.now) = (i, Arc::clone(&file));
                return Some(file);
            }
        }
        None
    }
}

fn open_way(
    opener: &SourceOpener,
    waiters: &Waiters,
    patience: Patience,
    ways: &[(i64, VfsPath)],
    i: usize,
    wait: bool,
) -> pa_vfs::Result<Arc<Lent>> {
    let (source, path) = ways[i].clone();
    let opened = if wait {
        opener.open_way(source, &path)
    } else {
        let opener = opener.clone();
        waiters
            .within(patience.open, move || opener.open_way(source, &path))
            .unwrap_or_else(|| Err(silent()))
    };
    match &opened {
        Ok(_) => opener.answered(source),
        // The source answered: this file is not there.
        Err(e) if e.kind() == ErrorKind::NotFound => {}
        Err(_) => opener.went_silent(source),
    }
    opened
}

impl ByteSource for AnyWay {
    fn size(&self) -> u64 {
        self.size
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        if offset >= self.size || buf.is_empty() {
            return Ok(0);
        }
        let (at, mut file) = self.current();
        let mut tried = vec![at];
        // The first way that was only slow: when no other one answers, it
        // gets all the time it needs.
        let mut slow: Option<Arc<Lent>> = None;
        loop {
            // A preview or a hash has time: it may wait for a film that plays
            // from there, and the source is not silent for that.
            let last = self.random.load(Ordering::Relaxed)
                || (tried.len() == self.ways.len() && slow.is_none());
            let error = match self.read(&file, offset, buf, last) {
                Ok(n) => return Ok(n),
                // Taken back to be deleted: that is meant for the reader.
                Err(e) if file.is_taken_back() => return Err(e),
                Err(e) => e,
            };
            let (source, _) = &self.ways[tried[tried.len() - 1]];
            self.opener.went_silent(*source);
            if error.kind() == ErrorKind::TimedOut && slow.is_none() {
                slow = Some(Arc::clone(&file));
            }
            tracing::info!(
                target: "pa_catalog::ways",
                source,
                "the file goes on from another source: {error}"
            );
            match self.next(&mut tried) {
                Some(next) => file = next,
                None => {
                    return match slow {
                        Some(file) => self.read(&file, offset, buf, true),
                        None => Err(error),
                    };
                }
            }
        }
    }

    fn hint_random_access(&self) {
        self.random.store(true, Ordering::Relaxed);
        self.current().1.hint_random_access();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_silent_source_rests_longer_each_time() {
        let mut s = Silent::default();
        assert!(!s.is(1));
        s.failed(1);
        assert!(s.is(1) && !s.is(2));
        s.failed(1);
        assert_eq!(s.0[&1].1, Duration::from_secs(120));
        for _ in 0..9 {
            s.failed(1);
        }
        assert_eq!(s.0[&1].1, Silent::LONGEST);
        s.answered(1);
        assert!(!s.is(1));
    }

    #[test]
    fn waiting_ends() {
        let w = Waiters::default();
        assert_eq!(w.within(Duration::from_secs(5), || 7), Some(7));
        assert_eq!(lock(&w.0).len(), 1, "the thread is kept");
        let slow = || std::thread::sleep(Duration::from_millis(500));
        assert_eq!(w.within(Duration::from_millis(20), slow), None);
        assert_eq!(lock(&w.0).len(), 0, "a hanging one is not");
    }
}
