// SPDX-License-Identifier: MPL-2.0
//! Who reads first on a slow connection (BUG-722): a film. Seek previews,
//! hashes and probes of the same server wait while it waits for bytes, and
//! take its pauses, one at a time. A connection that is fast enough for
//! everything is shared as before.

use std::sync::{Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

/// A piece of a film that takes longer shows a slow connection.
const SLOW: Duration = Duration::from_millis(500);
/// The player asks for its next piece within this time.
const PAUSE: Duration = Duration::from_secs(1);
/// Nobody waits for ever, also not behind a connection that hangs.
const LONGEST: Duration = Duration::from_secs(120);

#[derive(Debug, Default)]
struct State {
    /// When each piece of a film that arrives now was started.
    films: Vec<(u64, Instant)>,
    next: u64,
    /// When the last one ended.
    ended: Option<Instant>,
    slow: bool,
    /// Another read has the pause.
    taken: bool,
}

impl State {
    fn free(&mut self, now: Instant) -> bool {
        let long = |at: &Instant| now.saturating_duration_since(*at) >= SLOW;
        self.slow |= self.films.iter().any(|(_, at)| long(at));
        if !self.slow {
            return true;
        }
        let quiet = |at: Instant| now.saturating_duration_since(at) >= PAUSE;
        self.films.is_empty() && self.ended.is_none_or(quiet) && !self.taken
    }
}

/// The connection to one server. See the module.
#[derive(Debug, Default)]
pub(crate) struct Line {
    state: Mutex<State>,
    change: Condvar,
}

/// Another read has its turn.
pub(crate) struct Turn<'a>(&'a Line, bool);

impl Line {
    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// A piece of a film arrives from now on, until [`end`](Self::end) or
    /// [`lost`](Self::lost) with the returned id.
    pub(crate) fn begin(&self) -> u64 {
        let mut s = self.state();
        s.next += 1;
        let id = s.next;
        s.films.push((id, Instant::now()));
        id
    }

    /// The piece is there, or nobody wants it any more. Once is enough:
    /// again does nothing.
    pub(crate) fn end(&self, id: u64) {
        let now = Instant::now();
        let mut s = self.state();
        if let Some(i) = s.films.iter().position(|(film, _)| *film == id) {
            let (_, at) = s.films.swap_remove(i);
            s.slow = now.saturating_duration_since(at) >= SLOW;
            s.ended = Some(now);
        }
    }

    /// Its connection is dead (BUG-726): nothing arrived, so this is no
    /// pause between two pieces and says nothing about the speed.
    pub(crate) fn lost(&self, id: u64) {
        self.state().films.retain(|(film, _)| *film != id);
    }

    /// Waits until a read that is not a film may go.
    pub(crate) fn turn(&self) -> Turn<'_> {
        self.turn_within(LONGEST)
    }

    pub(crate) fn turn_within(&self, longest: Duration) -> Turn<'_> {
        let since = Instant::now();
        let mut s = self.state();
        while !s.free(Instant::now()) {
            if since.elapsed() >= longest {
                return Turn(self, false);
            }
            s = self
                .change
                .wait_timeout(s, Duration::from_millis(250).min(longest))
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
        let one = s.slow;
        s.taken |= one;
        Turn(self, one)
    }
}

impl Drop for Turn<'_> {
    fn drop(&mut self) {
        if self.1 {
            self.0.state().taken = false;
            self.0.change.notify_one();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn soon(line: &Line) -> bool {
        line.turn_within(Duration::from_millis(1)).1
    }

    #[test]
    fn a_fast_connection_is_shared() {
        let line = Line::default();
        line.begin();
        let started = Instant::now();
        let (_a, _b) = (line.turn(), line.turn());
        assert!(started.elapsed() < SLOW);
    }

    #[test]
    fn a_slow_one_is_left_to_the_film_and_its_pauses_to_one_read() {
        let line = Line::default();
        let film = line.begin();
        std::thread::sleep(SLOW);
        assert!(!soon(&line), "the film waits for bytes");
        line.end(film);
        assert!(!soon(&line), "its next piece comes at once");
        std::thread::sleep(PAUSE);
        let one = line.turn();
        assert!(one.1);
        assert!(!soon(&line), "one at a time");
        drop(one);
        assert!(soon(&line));
    }

    #[test]
    fn a_dead_connection_holds_nobody() {
        let line = Line::default();
        let (dead, film) = (line.begin(), line.begin());
        std::thread::sleep(SLOW);
        assert!(!soon(&line));
        line.lost(dead);
        assert!(!soon(&line), "the other one still waits for bytes");
        line.lost(film);
        assert!(soon(&line), "and there is no pause to wait for");
        // Too late: it says nothing any more.
        line.end(dead);
        assert!(soon(&line));
    }
}
