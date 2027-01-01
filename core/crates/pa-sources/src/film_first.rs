// SPDX-License-Identifier: MPL-2.0
//! The film comes first (BUG-750): what reads files in the background gives
//! way to what a person watches.
//!
//! Outside the home a film has one thin link: mobile data, or the tunnel to
//! the user's own server. The analysis of the library, previews and
//! downloads took their share of it, and the film did not start at all. The
//! app tells two things ([`tell`]), whether a film is open and whether the
//! network is metered; the route to a server is known here
//! ([`crate::remote::current_route`]).
//!
//! | | at home | at home, a film is open | outside |
//! |---|---|---|---|
//! | [`heavy`]: containers, intros | free | one at a time | not now |
//! | [`light`]: two small reads per file | free | one at a time | free; with a film not now |
//! | [`link_is_taken`]: downloads | no | no | while a film is open |
//!
//! Previews of the seek bar read the film itself and wait in `pa-remote`
//! (BUG-722). Files on the device itself are never held back. «Not now»
//! leaves a file pending: the next look at the library takes it up again.

use std::sync::atomic::{AtomicBool, Ordering};

use crate::remote::current_route;

static WATCHING: AtomicBool = AtomicBool::new(false);
static METERED: AtomicBool = AtomicBool::new(false);

/// How a background reader goes on.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Pace {
    /// As fast as it can.
    Free,
    /// One file after another.
    OneByOne,
    /// Nothing is read; what is left stays pending.
    NotNow,
}

/// What the app knows: a film is open in the player (also paused), and the
/// network is mobile data.
pub fn tell(watching: bool, metered: bool) {
    WATCHING.store(watching, Ordering::Release);
    METERED.store(metered, Ordering::Release);
}

/// Source `id` is reached over mobile data or from outside the home.
fn away(id: i64) -> bool {
    METERED.load(Ordering::Acquire)
        || current_route(id).is_some_and(|r| r.transport != pa_remote::Transport::Lan)
}

fn decide(local: bool, away: bool, watching: bool, light: bool) -> Pace {
    match (local, away, watching) {
        (true, ..) | (false, false, false) => Pace::Free,
        (false, false, true) => Pace::OneByOne,
        (false, true, false) if light => Pace::Free,
        (false, true, _) => Pace::NotNow,
    }
}

/// The pace of work that reads much of every file of source `id`; `local`:
/// the files are on this device.
#[must_use]
pub fn heavy(id: i64, local: bool) -> Pace {
    decide(local, away(id), WATCHING.load(Ordering::Acquire), false)
}

/// The pace of work that reads a little of every file of source `id`, and
/// without which the library would not show it.
#[must_use]
pub fn light(id: i64, local: bool) -> Pace {
    decide(local, away(id), WATCHING.load(Ordering::Acquire), true)
}

/// A film needs the link to source `id` for itself: a download waits.
#[must_use]
pub fn link_is_taken(id: i64) -> bool {
    WATCHING.load(Ordering::Acquire) && away(id)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn outside_the_film_has_the_link_for_itself() {
        use Pace::{Free, NotNow, OneByOne};
        // (local, away, watching): heavy, light.
        for (local, away, watching, heavy, light) in [
            (false, false, false, Free, Free),
            (false, false, true, OneByOne, OneByOne),
            (false, true, false, NotNow, Free),
            (false, true, true, NotNow, NotNow),
            (true, false, true, Free, Free),
            (true, true, true, Free, Free),
        ] {
            assert_eq!(decide(local, away, watching, false), heavy);
            assert_eq!(decide(local, away, watching, true), light);
        }
    }

    #[test]
    fn the_app_tells() {
        tell(true, true);
        assert!(link_is_taken(-1));
        assert_eq!(heavy(-1, false), Pace::NotNow);
        assert_eq!(heavy(-1, true), Pace::Free);
        tell(true, false);
        assert!(!link_is_taken(-1), "at home there is room for both");
        assert_eq!(heavy(-1, false), Pace::OneByOne);
        tell(false, false);
        assert_eq!(heavy(-1, false), Pace::Free);
    }
}
