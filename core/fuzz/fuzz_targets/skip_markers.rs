// SPDX-License-Identifier: MPL-2.0
//! Intro/credits markers of other programs next to a video (PLAY-015):
//! EDL lists, Plex XML/JSON and Jellyfin JSON.
#![no_main]

use libfuzzer_sys::fuzz_target;
use pa_skip::import::{edl_ranges, parse_edl, parse_jellyfin, parse_plex};

fuzz_target!(|data: &[u8]| {
    let Ok(text) = std::str::from_utf8(data) else {
        return;
    };
    let _ = edl_ranges(text);
    let _ = parse_edl(text, None);
    let _ = parse_edl(text, Some(1_440_000));
    let _ = parse_plex(text);
    let _ = parse_jellyfin(text);
});
