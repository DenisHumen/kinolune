// SPDX-License-Identifier: MPL-2.0
//! The threads that run the calls of Dart (BUG-433).
//!
//! flutter_rust_bridge takes as many threads as there are processors, for
//! good. Many calls of the core wait for a network or a disk for minutes: a
//! scan, a download, the search for posters. On a TV box with four
//! processors four of them stopped every other call, and the app with them.
//!
//! Here a call that runs longer than [`LONG`] holds no place: the next one gets
//! a thread of its own. Short calls still run as many at a time as there
//! are processors, so a burst of them does not start a crowd of threads.

use std::collections::VecDeque;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use flutter_rust_bridge::for_generated::BaseThreadPool;

/// A call that runs longer than this waits for something.
const LONG: Duration = Duration::from_millis(100);
/// How long a thread without work stays.
const IDLE: Duration = Duration::from_secs(30);
/// The most threads at a time.
const MOST: usize = 64;

type Job = Box<dyn FnOnce() + Send>;

/// The pool; a clone is the same pool.
#[derive(Clone)]
pub struct Threads(Arc<Pool>);

struct Pool {
    /// How many short calls run at a time.
    short: usize,
    most: usize,
    idle: Duration,
    state: Mutex<State>,
    wake: Condvar,
}

#[derive(Default)]
struct State {
    queue: VecDeque<Job>,
    /// When each running call began.
    running: Vec<Instant>,
    /// Threads that wait for a call or for their turn. While a call is in the
    /// queue there is at least one, unless all [`MOST`] are busy.
    waiting: usize,
    threads: usize,
}

impl Default for Threads {
    fn default() -> Self {
        let short = std::thread::available_parallelism().map_or(4, usize::from);
        Self::new(short, MOST.max(short + 1), IDLE)
    }
}

impl BaseThreadPool for Threads {
    fn execute<F: FnOnce() + Send + 'static>(&self, job: F) {
        let mut state = self.0.lock();
        state.queue.push_back(Box::new(job));
        self.watch(state);
    }
}

impl Threads {
    fn new(short: usize, most: usize, idle: Duration) -> Self {
        Self(Arc::new(Pool {
            short,
            most,
            idle,
            state: Mutex::default(),
            wake: Condvar::new(),
        }))
    }

    /// Sees to it that a thread looks after the queue.
    fn watch(&self, mut state: MutexGuard<'_, State>) {
        if state.queue.is_empty() {
            return;
        }
        if state.waiting > 0 {
            drop(state);
            self.0.wake.notify_one();
            return;
        }
        if state.threads >= self.0.most {
            return; // the first one that is done takes it
        }
        state.threads += 1;
        // Counted from now on: until it runs, no second one is started for the same call.
        state.waiting += 1;
        drop(state);
        let pool = self.clone();
        let started = std::thread::Builder::new()
            .name("core-call".to_owned())
            .spawn(move || pool.work());
        if started.is_err() {
            // No more threads from the system. Those that are there go on.
            let mut state = self.0.lock();
            state.threads -= 1;
            state.waiting -= 1;
        }
    }

    /// One thread. It is counted as waiting when it comes here.
    fn work(&self) {
        let mut state = self.0.lock();
        let mut since = Instant::now();
        loop {
            let left = if state.queue.is_empty() {
                let left = self.0.idle.saturating_sub(since.elapsed());
                if left.is_zero() {
                    state.waiting -= 1;
                    state.threads -= 1;
                    return;
                }
                left
            } else {
                match self.0.turn(&state) {
                    None => {
                        state = self.call(state);
                        since = Instant::now();
                        continue;
                    }
                    Some(left) => left,
                }
            };
            state = self
                .0
                .wake
                .wait_timeout(state, left)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
    }

    /// Runs the first call of the queue.
    fn call<'a>(&'a self, mut state: MutexGuard<'a, State>) -> MutexGuard<'a, State> {
        let Some(job) = state.queue.pop_front() else {
            return state;
        };
        let start = Instant::now();
        state.waiting -= 1;
        state.running.push(start);
        self.watch(state);
        // The bridge reports a panic to Dart by itself; the thread lives on.
        let _ = catch_unwind(AssertUnwindSafe(job));
        let mut state = self.0.lock();
        if let Some(i) = state.running.iter().position(|s| *s == start) {
            state.running.swap_remove(i);
        }
        state.waiting += 1;
        state
    }
}

impl Pool {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// `None`: a call may begin now. Otherwise when to look again: then one of the short
    /// calls has become a long one.
    fn turn(&self, state: &State) -> Option<Duration> {
        let mut fresh = 0;
        let mut next = LONG;
        for left in state
            .running
            .iter()
            .map(|s| LONG.saturating_sub(s.elapsed()))
        {
            if !left.is_zero() {
                fresh += 1;
                next = next.min(left);
            }
        }
        (fresh >= self.short).then_some(next)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::mpsc;

    const SOON: Duration = Duration::from_secs(5);

    /// `n` calls that wait until the returned sender is dropped.
    fn stuck(pool: &Threads, n: usize) -> Vec<mpsc::Sender<()>> {
        (0..n)
            .map(|_| {
                let (tx, rx) = mpsc::channel::<()>();
                pool.execute(move || {
                    let _ = rx.recv();
                });
                tx
            })
            .collect()
    }

    fn answers(pool: &Threads) -> bool {
        let (tx, rx) = mpsc::channel();
        pool.execute(move || {
            let _ = tx.send(());
        });
        rx.recv_timeout(SOON).is_ok()
    }

    #[test]
    fn long_calls_do_not_stop_the_others() {
        let pool = Threads::new(4, 64, IDLE);
        let _held = stuck(&pool, 20);
        for _ in 0..10 {
            assert!(answers(&pool));
        }
    }

    #[test]
    fn short_calls_run_as_many_at_a_time_as_processors() {
        let pool = Threads::new(3, 64, IDLE);
        let (now, top) = (Arc::new(AtomicUsize::new(0)), Arc::new(AtomicUsize::new(0)));
        let (tx, rx) = mpsc::channel();
        for _ in 0..300 {
            let (now, top, tx) = (Arc::clone(&now), Arc::clone(&top), tx.clone());
            pool.execute(move || {
                top.fetch_max(now.fetch_add(1, Ordering::SeqCst) + 1, Ordering::SeqCst);
                std::thread::sleep(Duration::from_millis(1));
                now.fetch_sub(1, Ordering::SeqCst);
                let _ = tx.send(());
            });
        }
        for _ in 0..300 {
            rx.recv_timeout(SOON).unwrap();
        }
        // A machine that stands still for 100 ms makes a short call a long one.
        assert!(top.load(Ordering::SeqCst) <= 6, "{top:?} at a time");
    }

    #[test]
    fn a_full_pool_goes_on_when_a_call_ends() {
        let pool = Threads::new(1, 4, IDLE);
        let mut held = stuck(&pool, 4);
        let (tx, rx) = mpsc::channel();
        pool.execute(move || {
            let _ = tx.send(());
        });
        assert!(rx.recv_timeout(LONG * 6).is_err());
        assert_eq!(pool.0.lock().threads, 4);
        held.pop();
        assert!(rx.recv_timeout(SOON).is_ok());
    }

    #[test]
    fn a_panic_costs_no_thread() {
        let pool = Threads::new(1, 2, IDLE);
        for _ in 0..5 {
            pool.execute(|| panic!("on purpose"));
        }
        assert!(answers(&pool));
        let end = Instant::now() + SOON;
        while !pool.0.lock().running.is_empty() {
            assert!(
                Instant::now() < end,
                "a call that is over still holds a place"
            );
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    #[test]
    fn threads_without_work_go() {
        let pool = Threads::new(2, 8, Duration::from_millis(50));
        drop(stuck(&pool, 6));
        for _ in 0..200 {
            if pool.0.lock().threads == 0 {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        let state = pool.0.lock();
        assert_eq!((state.threads, state.waiting), (0, 0));
        drop(state);
        assert!(answers(&pool));
    }
}
