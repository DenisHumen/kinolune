// SPDX-License-Identifier: MPL-2.0
//! Auto on Apple over FFI (PLAY-APL-011): [`pa_playback::apple`] for the
//! tvOS app and the Flutter plugin of iPhone, iPad and Mac.

use pa_playback::{
    AppleDevice, AppleEngineChoice, AppleEngineReason, AppleMediaFacts, EngineKind, SourceKind,
};

#[uniffi::remote(Record)]
pub struct AppleMediaFacts {
    #[uniffi(default = None)]
    pub container: Option<String>,
    #[uniffi(default = None)]
    pub video_codec: Option<String>,
    #[uniffi(default = None)]
    pub video_profile: Option<String>,
    #[uniffi(default = None)]
    pub bit_depth: Option<u8>,
    #[uniffi(default = [])]
    pub hdr: Vec<String>,
    #[uniffi(default = None)]
    pub dv_profile: Option<u8>,
    #[uniffi(default = [])]
    pub audio_formats: Vec<String>,
    #[uniffi(default = [])]
    pub subtitles: Vec<String>,
    #[uniffi(default = None)]
    pub file_name: Option<String>,
    #[uniffi(default = None)]
    pub source: Option<SourceKind>,
    #[uniffi(default = false)]
    pub split: bool,
    #[uniffi(default = false)]
    pub server_hls: bool,
}

#[uniffi::remote(Record)]
pub struct AppleDevice {
    pub engines: Vec<EngineKind>,
    pub hardware_av1: bool,
}

#[uniffi::remote(Enum)]
pub enum AppleEngineReason {
    SystemHdr,
    OwnEngine,
    SplitFilm,
    LiveStream,
    NotProbed,
    PlaysEverything,
}

#[uniffi::remote(Record)]
pub struct AppleEngineChoice {
    pub engines: Vec<EngineKind>,
    pub reason: AppleEngineReason,
    pub details: String,
}

/// The engines an Apple player tries for a file, best first, and why
/// (`pa_playback::select_apple_engines`). An engine that cannot open the file
/// hands it to the next one. `own_engine` is the user's setting «Kinolune
/// engine (beta)».
#[uniffi::export]
pub fn select_apple_engines(
    media: AppleMediaFacts,
    device: AppleDevice,
    own_engine: bool,
) -> AppleEngineChoice {
    pa_playback::select_apple_engines(&media, &device, own_engine)
}

/// The facts from JSON, as the Flutter app sends them: field names of
/// `pa_playback::AppleMediaFacts`, all optional. Anything else counts as
/// «nothing is known».
#[uniffi::export]
pub fn apple_media_facts_from_json(json: String) -> AppleMediaFacts {
    serde_json::from_str(&json).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn facts_come_from_json_or_are_unknown() {
        let facts = apple_media_facts_from_json(
            r#"{"container":"matroska,webm","hdr":["hdr10"],"source":"network"}"#.into(),
        );
        assert_eq!(facts.container.as_deref(), Some("matroska,webm"));
        assert_eq!(facts.hdr, ["hdr10"]);
        assert_eq!(facts.source, Some(SourceKind::Network));
        for bad in ["", "[]x", r#"{"hdr":7}"#] {
            assert_eq!(
                apple_media_facts_from_json(bad.into()),
                AppleMediaFacts::default()
            );
        }
    }
}
