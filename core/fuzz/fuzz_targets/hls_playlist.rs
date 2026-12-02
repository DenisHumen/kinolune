// SPDX-License-Identifier: MPL-2.0
//! HLS master and media playlists from the network (Twitch usher, TWI-004).
#![no_main]

use libfuzzer_sys::fuzz_target;
use pa_twitch::playback::live::{LiveMode, MediaPlaylist};
use pa_twitch::playback::{MasterPlaylist, QualityPreference};

fuzz_target!(|data: &[u8]| {
    let Ok(text) = std::str::from_utf8(data) else {
        return;
    };
    if let Ok(master) = MasterPlaylist::parse(text) {
        let _ = master.source();
        let _ = master.audio_only();
        for pref in [
            QualityPreference::Source,
            QualityPreference::AtMost(720),
            QualityPreference::AudioOnly,
        ] {
            let _ = master.select(pref);
        }
        for v in &master.variants {
            let _ = v.height();
        }
    }
    if let Ok(media) = MediaPlaylist::parse(text) {
        let _ = media.ad_breaks();
        let _ = media.complete().count();
        let _ = media.prefetch().count();
        let _ = media.edge();
        for mode in [LiveMode::LowLatency, LiveMode::Stable] {
            let _ = media.rewrite(text, mode, |s| s.uri.clone(), str::to_owned);
        }
    }
});
