// SPDX-License-Identifier: MPL-2.0
//! Build flavor cfgs (`cfg(pa_twitch_native)`) from `pa-flavor` (CORE-013):
//! native Twitch playback (TV-012) has a body only in full builds.

fn main() {
    pa_flavor::build::emit_cfgs();
}
