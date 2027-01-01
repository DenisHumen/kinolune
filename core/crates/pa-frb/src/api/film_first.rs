// SPDX-License-Identifier: MPL-2.0
//! The film comes first (BUG-750): the app tells what the background work of
//! the core has to give way to.

use flutter_rust_bridge::frb;

/// `watching`: a film is open in the player, also paused; `metered`: the
/// network is mobile data. Told at the start and on every change
/// (`pa_sources::film_first`).
#[frb(sync)]
pub fn film_first(watching: bool, metered: bool) {
    pa_sources::film_first::tell(watching, metered);
}
