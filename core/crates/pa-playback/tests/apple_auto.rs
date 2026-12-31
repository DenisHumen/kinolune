// SPDX-License-Identifier: MPL-2.0
//! Regression matrix of Auto on Apple (PLAY-APL-011): the engines each kind
//! of file is given to, with our own engine off (the default) and on.

use pa_playback::AppleEngineReason::{
    LiveStream, NotProbed, OwnEngine, PlaysEverything, SplitFilm, SystemHdr,
};
use pa_playback::EngineKind::{self, AvFoundation, Mpv, VideoToolbox};
use pa_playback::{
    AppleDevice, AppleEngineReason, AppleMediaFacts, SourceKind, select_apple_engines,
};

const MP4: &str = "mov,mp4,m4a,3gp,3g2,mj2";
const MKV: &str = "matroska,webm";

const HDR10: &[&str] = &["hdr10"];
const DV: &[&str] = &["dolby_vision"];
const DV_HDR10: &[&str] = &["dolby_vision", "hdr10"];

fn strings(items: &[&str]) -> Vec<String> {
    items.iter().map(|s| (*s).to_owned()).collect()
}

/// A probed 8-bit film.
fn film(container: &str, codec: &str, hdr: &[&str], audio: &[&str]) -> AppleMediaFacts {
    AppleMediaFacts {
        container: Some(container.into()),
        video_codec: Some(codec.into()),
        video_profile: Some(if hdr.is_empty() { "Main" } else { "Main 10" }.into()),
        bit_depth: Some(if hdr.is_empty() { 8 } else { 10 }),
        hdr: strings(hdr),
        audio_formats: strings(audio),
        source: Some(SourceKind::Network),
        ..AppleMediaFacts::default()
    }
}

fn dolby(container: &str, profile: u8, hdr: &[&str], audio: &[&str]) -> AppleMediaFacts {
    AppleMediaFacts {
        dv_profile: Some(profile),
        ..film(container, "hevc", hdr, audio)
    }
}

/// Apple TV without an AV1 decoder; the player shows all three engines.
fn device() -> AppleDevice {
    AppleDevice {
        engines: vec![AvFoundation, VideoToolbox, Mpv],
        hardware_av1: false,
    }
}

struct Row {
    name: &'static str,
    media: AppleMediaFacts,
    /// The setting is off: the default.
    off: (&'static [EngineKind], AppleEngineReason),
    on: (&'static [EngineKind], AppleEngineReason),
}

const LIBMPV: &[EngineKind] = &[Mpv];
const SYSTEM: &[EngineKind] = &[AvFoundation, Mpv];
const OWN: &[EngineKind] = &[VideoToolbox, Mpv];
const ALL: &[EngineKind] = &[AvFoundation, VideoToolbox, Mpv];

/// libmpv by default, the own engine once it is on.
fn everyday(name: &'static str, media: AppleMediaFacts) -> Row {
    Row {
        name,
        media,
        off: (LIBMPV, PlaysEverything),
        on: (OWN, OwnEngine),
    }
}

/// HDR that AVPlayer shows as it is.
fn system(name: &'static str, media: AppleMediaFacts) -> Row {
    Row {
        name,
        media,
        off: (SYSTEM, SystemHdr),
        on: (ALL, SystemHdr),
    }
}

fn matrix() -> Vec<Row> {
    vec![
        // SDR.
        everyday("H.264 AAC in MP4", film(MP4, "h264", &[], &["aac"])),
        everyday(
            "H.264 E-AC-3 Atmos in MP4",
            film(MP4, "h264", &[], &["eac3", "atmos"]),
        ),
        everyday("H.264 DTS in MKV", film(MKV, "h264", &[], &["dts"])),
        everyday(
            "H.264 10 bit in MKV",
            AppleMediaFacts {
                video_profile: Some("High 10".into()),
                bit_depth: Some(10),
                ..film(MKV, "h264", &[], &["flac"])
            },
        ),
        everyday("HEVC TrueHD in MKV", film(MKV, "hevc", &[], &["truehd"])),
        everyday("AV1 Opus in MKV", film(MKV, "av1", &[], &["opus"])),
        everyday("VP9 in WebM", film("webm", "vp9", &[], &["opus"])),
        everyday("MPEG-2 in TS", film("mpegts", "mpeg2video", &[], &["ac3"])),
        everyday("MPEG-4 in AVI", film("avi", "mpeg4", &[], &["mp3"])),
        everyday("WMV", film("asf", "wmv2", &[], &["wmav2"])),
        everyday("ProRes in MOV", film("mov", "prores", &[], &["pcm"])),
        // HDR in the containers of AVPlayer.
        system("HDR10 in MP4", film(MP4, "hevc", HDR10, &["aac"])),
        system(
            "HDR10+ in MP4",
            film(MP4, "hevc", &["hdr10_plus", "hdr10"], &["eac3"]),
        ),
        system("HLG in MOV", film("mov", "hevc", &["hlg"], &["pcm"])),
        system("HDR10 in HLS", film("hls", "hevc", HDR10, &["eac3"])),
        system("DV 5 in MP4", dolby(MP4, 5, DV, &["eac3", "atmos"])),
        system("DV 8.1 in MP4", dolby(MP4, 8, DV_HDR10, &["eac3"])),
        system(
            "DV 8.4 in MOV",
            dolby("mov", 8, &["dolby_vision", "hlg"], &["aac"]),
        ),
        system(
            "DV of an unknown profile in MP4",
            film(MP4, "hevc", DV_HDR10, &["aac"]),
        ),
        // Some chips decode 4:2:2: AVPlayer tries it, then the next engine.
        system(
            "HLG 4:2:2 from a camera",
            AppleMediaFacts {
                video_profile: Some("Rext".into()),
                ..film("mov", "hevc", &["hlg"], &["pcm"])
            },
        ),
        // The one row of Dolby Vision profile 7 in MP4: AVPlayer shows its
        // HDR10 layer, the own engine plays it as 8.1 (PLAY-APL-007).
        Row {
            name: "DV 7 in MP4",
            media: dolby(MP4, 7, DV_HDR10, &["eac3"]),
            off: (SYSTEM, SystemHdr),
            on: (&[VideoToolbox, AvFoundation, Mpv], OwnEngine),
        },
        everyday(
            "DV 9: its ordinary layer is SDR",
            AppleMediaFacts {
                video_profile: Some("High".into()),
                bit_depth: Some(8),
                dv_profile: Some(9),
                ..film(MP4, "h264", DV, &["aac"])
            },
        ),
        // The same HDR in MKV.
        everyday("HDR10 in MKV", film(MKV, "hevc", HDR10, &["eac3"])),
        everyday(
            "HDR10+ in MKV",
            film(MKV, "hevc", &["hdr10_plus", "hdr10"], &["truehd", "atmos"]),
        ),
        everyday("HLG in TS", film("mpegts", "hevc", &["hlg"], &["ac3"])),
        everyday("DV 5 in MKV", dolby(MKV, 5, DV, &["eac3", "atmos"])),
        everyday("DV 7 in MKV", dolby(MKV, 7, DV_HDR10, &["truehd", "atmos"])),
        everyday("DV 8.1 in MKV", dolby(MKV, 8, DV_HDR10, &["eac3"])),
        // The own server repacks it into HLS: the container does not matter.
        system(
            "DV 5 in MKV of the own server",
            AppleMediaFacts {
                server_hls: true,
                ..dolby(MKV, 5, DV, &["eac3", "atmos"])
            },
        ),
        system(
            "HDR10 in MKV of the own server",
            AppleMediaFacts {
                server_hls: true,
                ..film(MKV, "hevc", HDR10, &["ac3"])
            },
        ),
        everyday(
            "SDR in MKV of the own server",
            AppleMediaFacts {
                server_hls: true,
                ..film(MKV, "hevc", &[], &["aac"])
            },
        ),
        everyday(
            "HDR10 with TrueHD of the own server",
            AppleMediaFacts {
                server_hls: true,
                ..film(MKV, "hevc", HDR10, &["truehd"])
            },
        ),
        everyday(
            "HDR10 of the own server with an ASS file",
            AppleMediaFacts {
                server_hls: true,
                subtitles: strings(&["ass"]),
                ..film(MKV, "hevc", HDR10, &["aac"])
            },
        ),
        // HDR in MP4 that AVPlayer would play worse or not at all.
        everyday("HDR10 TrueHD in MP4", film(MP4, "hevc", HDR10, &["truehd"])),
        everyday(
            "HDR10 with a DTS track in MP4",
            film(MP4, "hevc", HDR10, &["aac", "dts_hd_ma", "dts_x"]),
        ),
        everyday(
            "HDR 12 bit in MP4",
            AppleMediaFacts {
                video_profile: Some("Rext".into()),
                bit_depth: Some(12),
                ..film(MP4, "hevc", HDR10, &["aac"])
            },
        ),
        everyday(
            "HDR10 H.264 10 bit in MP4",
            AppleMediaFacts {
                video_profile: Some("High 10".into()),
                ..film(MP4, "h264", HDR10, &["aac"])
            },
        ),
        everyday(
            "HDR10 AV1 in MP4, no decoder",
            film(MP4, "av1", HDR10, &["opus"]),
        ),
        // Subtitles.
        system(
            "HDR10 in MP4 with SRT and tx3g",
            AppleMediaFacts {
                subtitles: strings(&["srt", "VTT", "mov_text"]),
                ..film(MP4, "hevc", HDR10, &["aac"])
            },
        ),
        everyday(
            "HDR10 in MP4 with an ASS file",
            AppleMediaFacts {
                subtitles: strings(&["srt", "ass"]),
                ..film(MP4, "hevc", HDR10, &["aac"])
            },
        ),
        everyday(
            "HDR10 in MP4 with VobSub",
            AppleMediaFacts {
                subtitles: strings(&["dvd_subtitle"]),
                ..film(MP4, "hevc", HDR10, &["aac"])
            },
        ),
        // Sources and files nothing is known about.
        Row {
            name: "a split film, HDR10 in MP4",
            media: AppleMediaFacts {
                split: true,
                ..film(MP4, "hevc", HDR10, &["aac"])
            },
            off: (LIBMPV, SplitFilm),
            on: (LIBMPV, SplitFilm),
        },
        Row {
            name: "a live stream",
            media: AppleMediaFacts {
                source: Some(SourceKind::Live),
                ..film("hls", "h264", &[], &["aac"])
            },
            off: (LIBMPV, LiveStream),
            on: (LIBMPV, LiveStream),
        },
        Row {
            name: "MP4, not probed",
            media: AppleMediaFacts {
                file_name: Some("Films/Example.mp4".into()),
                ..AppleMediaFacts::default()
            },
            off: (LIBMPV, NotProbed),
            on: (OWN, OwnEngine),
        },
        Row {
            name: "nothing known",
            media: AppleMediaFacts::default(),
            off: (LIBMPV, NotProbed),
            on: (OWN, OwnEngine),
        },
    ]
}

#[test]
fn every_file_goes_to_the_expected_engines() {
    let device = device();
    let mut wrong = Vec::new();
    for row in matrix() {
        for (own, want) in [(false, row.off), (true, row.on)] {
            let got = select_apple_engines(&row.media, &device, own);
            if (got.engines.as_slice(), got.reason) != want {
                wrong.push(format!(
                    "{} (own engine {own}): {got:?}, expected {want:?}",
                    row.name
                ));
            }
        }
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}

/// What must hold for any file: libmpv is last, no engine comes twice, and
/// our own engine is never used unasked.
#[test]
fn rules_that_hold_for_every_row() {
    for row in matrix() {
        for own in [false, true] {
            let got = select_apple_engines(&row.media, &device(), own).engines;
            assert_eq!(got.last(), Some(&Mpv), "{}", row.name);
            for (i, engine) in got.iter().enumerate() {
                assert!(!got[..i].contains(engine), "{}: {got:?}", row.name);
            }
            assert!(own || !got.contains(&VideoToolbox), "{}", row.name);
        }
    }
}

#[test]
fn the_device_decides_too() {
    let av1 = film(MP4, "av1", HDR10, &["opus"]);
    let with_av1 = AppleDevice {
        hardware_av1: true,
        ..device()
    };
    assert_eq!(select_apple_engines(&av1, &with_av1, false).engines, SYSTEM);
    let professional = AppleMediaFacts {
        video_profile: Some("Professional".into()),
        ..av1
    };
    assert_eq!(
        select_apple_engines(&professional, &with_av1, false).engines,
        LIBMPV
    );

    // A player without a surface for AVPlayer (pa_player_apple).
    let plugin = AppleDevice {
        engines: vec![VideoToolbox, Mpv],
        hardware_av1: true,
    };
    let hdr = film(MP4, "hevc", HDR10, &["aac"]);
    let off = select_apple_engines(&hdr, &plugin, false);
    assert_eq!(
        (off.engines.as_slice(), off.reason),
        (LIBMPV, PlaysEverything)
    );
    let on = select_apple_engines(&hdr, &plugin, true);
    assert_eq!((on.engines.as_slice(), on.reason), (OWN, OwnEngine));

    assert!(
        select_apple_engines(&hdr, &AppleDevice::default(), true)
            .engines
            .is_empty()
    );
}

#[test]
fn the_details_name_the_losses() {
    let details = |media: &AppleMediaFacts| select_apple_engines(media, &device(), false).details;
    assert_eq!(
        details(&dolby(MP4, 7, DV_HDR10, &["eac3", "atmos"])),
        "av_foundation: base_layer; video_toolbox: full; mpv: tone_mapped, sound_objects"
    );
    assert_eq!(
        details(&film(MKV, "h264", &[], &["truehd", "atmos"])),
        "av_foundation: container, no_audio, sound_objects; video_toolbox: sound_objects; \
         mpv: sound_objects"
    );
    assert_eq!(details(&AppleMediaFacts::default()), "");
}

/// Flutter sends the facts as JSON with the names of the probe.
#[test]
fn facts_come_as_json_with_any_field_missing() {
    let facts: AppleMediaFacts = serde_json::from_str(
        r#"{"container":"mov,mp4,m4a,3gp,3g2,mj2","video_codec":"hevc","hdr":["hdr10"],
            "audio_formats":["aac"],"file_name":"/films/a.mp4","source":"network"}"#,
    )
    .unwrap();
    assert_eq!(
        select_apple_engines(&facts, &device(), false).engines,
        SYSTEM
    );
}
