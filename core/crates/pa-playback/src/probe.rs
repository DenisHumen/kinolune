// SPDX-License-Identifier: MPL-2.0
//! From what the library knows about a file to a [`MediaProfile`]
//! (PLAY-AND-007).
//!
//! The library keeps the probe's names (`pa-probe`, `pa-catalog` `TechInfo`):
//! the libavformat demuxer (`matroska,webm`, `avi`, `asf`), the FFmpeg codec
//! name of the main video stream, HDR slugs (`dolby_vision`, `hdr10`…) and
//! audio format slugs (`eac3`, `dts_hd_ma`…). [`profile_from_probe`] turns
//! them into the profile [`crate::select_engine`] decides on. A file that was
//! not probed yet is judged by its extension; a file of an unknown type gives
//! `None`, and the caller keeps its default engine (on Android: Media3, which
//! falls back to libmpv when it cannot open the file).

use serde::{Deserialize, Serialize};

use crate::caps::{
    AudioCodec, Container, DynamicRange, EngineKind, MediaProfile, Platform, VideoCodec,
    default_candidates, default_capabilities,
};
use crate::select::{EnginePreference, Selection, evaluate, select_engine};

/// What the library knows about a file, as the probe names it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct ProbeFacts {
    /// libavformat demuxer (`matroska,webm`, `mov,mp4,m4a,3gp,3g2,mj2`,
    /// `avi`, `asf`); `None` if the file was not probed.
    pub container: Option<String>,
    /// FFmpeg codec name of the main video stream (`h264`, `mpeg4`, `wmv2`).
    pub video_codec: Option<String>,
    /// HDR formats, strongest first: `dolby_vision`, `hdr10_plus`, `hdr10`,
    /// `hlg`.
    pub hdr: Vec<String>,
    /// Audio format slugs in stream order (`aac`, `eac3`, `atmos`,
    /// `dts_hd_ma`, or FFmpeg's codec name such as `wmav2`).
    pub audio_formats: Vec<String>,
    /// File name or path: its extension decides when the file was not
    /// probed.
    pub file_name: Option<String>,
}

/// The profile of the file, or `None` when its container is unknown (not
/// probed and an extension that says nothing).
pub fn profile_from_probe(facts: &ProbeFacts) -> Option<MediaProfile> {
    let container = match facts.container.as_deref() {
        Some(demuxer) if !demuxer.trim().is_empty() => container_of_demuxer(demuxer),
        _ => container_of_name(facts.file_name.as_deref()?)?,
    };
    let (dynamic_range, dv_base_layer) = dynamic_range(&facts.hdr);
    Some(MediaProfile {
        container,
        video_codec: facts.video_codec.as_deref().map(video_codec),
        dynamic_range,
        dv_base_layer,
        audio_codecs: facts
            .audio_formats
            .iter()
            .filter_map(|slug| audio_codec(slug))
            .collect(),
        subtitle_formats: Vec::new(),
    })
}

/// Auto for a file of the library on `platform` (PLAY-AND-007): the default
/// chain (Android: Media3 → libmpv) with Media3 refined by the device —
/// `missing_video_decoders` are the codecs it has no `MediaCodec` decoder
/// for. `None` when the file's type is unknown or no engine plays it; the
/// caller keeps its default engine then.
pub fn select_for_file(
    facts: &ProbeFacts,
    platform: Platform,
    missing_video_decoders: &[VideoCodec],
) -> Option<Selection> {
    let profile = profile_from_probe(facts)?;
    let mut candidates = default_candidates(platform);
    for caps in &mut candidates {
        if caps.engine == EngineKind::Media3 {
            caps.video_codecs
                .retain(|c| !missing_video_decoders.contains(c));
        }
    }
    select_engine(&candidates, &profile, EnginePreference::Auto).ok()
}

/// Whether the system player (AVPlayer, PLAY-APL-002) shows a file of the
/// library better than libmpv on an Apple `platform`: it plays the file with
/// nothing missing, and libmpv does not — HDR10, HLG and Dolby Vision, which
/// libmpv tone-maps there. `subtitle_files` are the names of the subtitle
/// files next to the video: our overlay for AVPlayer draws SRT and WebVTT.
///
/// SDR stays with libmpv, which shows it just as well and takes every
/// subtitle and audio track.
pub fn system_player_is_better<'a>(
    facts: &ProbeFacts,
    platform: Platform,
    subtitle_files: impl IntoIterator<Item = &'a str>,
) -> bool {
    let Some(profile) = profile_from_probe(facts) else {
        return false;
    };
    // Not probed: nothing is known about its picture and sound.
    if profile.video_codec.is_none() {
        return false;
    }
    let drawn = |name: &str| {
        name.rsplit_once('.').is_some_and(|(_, ext)| {
            matches!(ext.to_ascii_lowercase().as_str(), "srt" | "vtt" | "webvtt")
        })
    };
    if !subtitle_files.into_iter().all(drawn) {
        return false;
    }
    let full = |engine| {
        default_capabilities(engine, platform).is_some_and(|c| evaluate(&c, &profile).is_full())
    };
    full(EngineKind::AvFoundation) && !full(EngineKind::Mpv)
}

/// Container of a libavformat demuxer name.
pub fn container_of_demuxer(demuxer: &str) -> Container {
    let d = demuxer.trim().to_ascii_lowercase();
    match d.as_str() {
        "matroska,webm" | "matroska" => Container::Mkv,
        "webm" => Container::WebM,
        "mpegts" => Container::MpegTs,
        "avi" => Container::Avi,
        "hls" | "applehttp" => Container::Hls,
        "mov" => Container::Mov,
        _ if d.split(',').any(|n| n == "mp4") => Container::Mp4,
        // asf (WMV), flv, mpeg (program stream), ogg, rm, …
        _ => Container::Other,
    }
}

/// Container told by the extension of `name`; `None` for an unknown one.
pub fn container_of_name(name: &str) -> Option<Container> {
    let file = name.rsplit(['/', '\\']).next().unwrap_or(name);
    let (_, ext) = file.rsplit_once('.')?;
    Some(match ext.to_ascii_lowercase().as_str() {
        "mkv" | "mk3d" => Container::Mkv,
        "webm" => Container::WebM,
        "mp4" | "m4v" => Container::Mp4,
        "mov" => Container::Mov,
        "ts" | "mts" | "trp" => Container::MpegTs,
        "m2ts" => Container::M2ts,
        "avi" | "divx" => Container::Avi,
        "m3u8" => Container::Hls,
        "wmv" | "asf" | "flv" | "f4v" | "rm" | "rmvb" | "ogm" | "ogv" | "mpg" | "mpeg" | "vob"
        | "3gp" | "dv" | "nut" => Container::Other,
        _ => return None,
    })
}

/// Video codec of an FFmpeg codec name.
pub fn video_codec(name: &str) -> VideoCodec {
    match name.trim().to_ascii_lowercase().as_str() {
        "h264" => VideoCodec::H264,
        "hevc" | "h265" => VideoCodec::Hevc,
        "av1" => VideoCodec::Av1,
        "vp9" => VideoCodec::Vp9,
        "vp8" => VideoCodec::Vp8,
        "mpeg2video" => VideoCodec::Mpeg2,
        // MPEG-4 Part 2 (DivX, Xvid); msmpeg4v1…3 are Microsoft's own.
        "mpeg4" => VideoCodec::Mpeg4,
        // WMV9 is VC-1 Simple/Main; wmv1, wmv2 stay Other.
        "vc1" | "wmv3" => VideoCodec::Vc1,
        "prores" => VideoCodec::ProRes,
        _ => VideoCodec::Other,
    }
}

/// Audio codec of a slug of `TechInfo::audio_formats`; `None` for the
/// object-audio markers (`atmos`, `dts_x`) that follow their codec.
pub fn audio_codec(slug: &str) -> Option<AudioCodec> {
    Some(match slug.trim().to_ascii_lowercase().as_str() {
        "atmos" | "dts_x" | "" => return None,
        "aac" => AudioCodec::Aac,
        "mp3" => AudioCodec::Mp3,
        "opus" => AudioCodec::Opus,
        "vorbis" => AudioCodec::Vorbis,
        "flac" => AudioCodec::Flac,
        "alac" => AudioCodec::Alac,
        "ac3" => AudioCodec::Ac3,
        "eac3" => AudioCodec::Eac3,
        "truehd" | "mlp" => AudioCodec::TrueHd,
        "dts" => AudioCodec::Dts,
        "dts_hd_ma" | "dts_hd_hra" => AudioCodec::DtsHd,
        "pcm" => AudioCodec::Pcm,
        _ => AudioCodec::Other,
    })
}

/// The range of the strongest HDR slug and, for Dolby Vision, the base layer
/// the next slug names. The library does not keep the DV profile: DV with an
/// HDR10 or HLG layer is taken as profile 8, DV alone as profile 5.
fn dynamic_range(hdr: &[String]) -> (DynamicRange, Option<DynamicRange>) {
    let range = |slug: &str| match slug {
        "hdr10_plus" => Some(DynamicRange::Hdr10Plus),
        "hdr10" => Some(DynamicRange::Hdr10),
        "hlg" => Some(DynamicRange::Hlg),
        _ => None,
    };
    match hdr.first().map(String::as_str) {
        Some("dolby_vision") => {
            // HDR10+ metadata rides on an HDR10 base layer.
            let base = hdr[1..].iter().find_map(|s| range(s)).map(|r| match r {
                DynamicRange::Hdr10Plus => DynamicRange::Hdr10,
                r => r,
            });
            match base {
                Some(base) => (DynamicRange::DolbyVision8, Some(base)),
                None => (DynamicRange::DolbyVision5, None),
            }
        }
        Some(slug) => (range(slug).unwrap_or(DynamicRange::Sdr), None),
        None => (DynamicRange::Sdr, None),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn facts(container: Option<&str>, video: Option<&str>, audio: &[&str]) -> ProbeFacts {
        ProbeFacts {
            container: container.map(str::to_owned),
            video_codec: video.map(str::to_owned),
            audio_formats: audio.iter().map(|s| (*s).to_owned()).collect(),
            ..ProbeFacts::default()
        }
    }

    #[test]
    fn qa002_fallback_samples() {
        // v-mpeg4asp-avi and v-wmv of tools/qa/media/manifest.toml.
        let avi = profile_from_probe(&facts(Some("avi"), Some("mpeg4"), &["mp3"])).unwrap();
        assert_eq!(avi.container, Container::Avi);
        assert_eq!(avi.video_codec, Some(VideoCodec::Mpeg4));
        assert_eq!(avi.audio_codecs, [AudioCodec::Mp3]);
        let wmv = profile_from_probe(&facts(Some("asf"), Some("wmv2"), &["wmav2"])).unwrap();
        assert_eq!(wmv.container, Container::Other);
        assert_eq!(wmv.video_codec, Some(VideoCodec::Other));
        assert_eq!(wmv.audio_codecs, [AudioCodec::Other]);
    }

    #[test]
    fn the_system_player_takes_hdr_in_mp4() {
        let file = |container, hdr: &[&str], audio: &[&str]| ProbeFacts {
            hdr: hdr.iter().map(|s| (*s).to_owned()).collect(),
            ..facts(Some(container), Some("hevc"), audio)
        };
        let mp4 = "mov,mp4,m4a,3gp,3g2,mj2";
        let better = |f: &ProbeFacts, subs: &[&str]| {
            system_player_is_better(f, Platform::TvOs, subs.iter().copied())
        };
        let dv = file(mp4, &["dolby_vision", "hdr10"], &["eac3", "atmos"]);
        assert!(better(&dv, &[]));
        assert!(better(&dv, &["/Film.en.srt", "/Film.ru.VTT"]));
        assert!(better(&file(mp4, &["hdr10"], &["aac"]), &[]));
        // A subtitle file only libmpv draws.
        assert!(!better(&dv, &["/Film.en.srt", "/Film.ru.ass"]));
        // SDR gains nothing; MKV and TrueHD are not for AVPlayer.
        assert!(!better(&file(mp4, &[], &["aac"]), &[]));
        assert!(!better(&file("matroska,webm", &["hdr10"], &["eac3"]), &[]));
        assert!(!better(&file(mp4, &["hdr10"], &["truehd", "ac3"]), &[]));
        // Not probed yet, and a platform without AVPlayer.
        let unread = ProbeFacts {
            file_name: Some("Film.mp4".into()),
            ..ProbeFacts::default()
        };
        assert!(!better(&unread, &[]));
        assert!(!system_player_is_better(&dv, Platform::Linux, []));
    }

    #[test]
    fn demuxer_names() {
        for (name, c) in [
            ("matroska,webm", Container::Mkv),
            ("mov,mp4,m4a,3gp,3g2,mj2", Container::Mp4),
            ("mpegts", Container::MpegTs),
            ("avi", Container::Avi),
            ("asf", Container::Other),
            ("flv", Container::Other),
            ("hls", Container::Hls),
        ] {
            assert_eq!(container_of_demuxer(name), c, "{name}");
        }
    }

    #[test]
    fn the_probe_wins_over_the_extension() {
        // e-wrong-extension: Matroska named .avi.
        let mut f = facts(Some("matroska,webm"), Some("h264"), &["aac"]);
        f.file_name = Some("synthetic/edge/wrong-extension.avi".into());
        assert_eq!(profile_from_probe(&f).unwrap().container, Container::Mkv);
    }

    #[test]
    fn not_probed_files_go_by_extension() {
        let named = |n: &str| ProbeFacts {
            file_name: Some(n.into()),
            ..ProbeFacts::default()
        };
        assert_eq!(
            profile_from_probe(&named("/films/Old Movie (1999).AVI")).map(|p| p.container),
            Some(Container::Avi)
        );
        assert_eq!(
            profile_from_probe(&named("smb://nas/clip.wmv")).map(|p| p.container),
            Some(Container::Other)
        );
        assert_eq!(
            profile_from_probe(&named("C:\\video\\a.mkv")).map(|p| p.container),
            Some(Container::Mkv)
        );
        // Unknown: the caller keeps its default engine.
        assert_eq!(profile_from_probe(&named("stream")), None);
        assert_eq!(profile_from_probe(&named("x.unknownext")), None);
        assert_eq!(profile_from_probe(&ProbeFacts::default()), None);
    }

    #[test]
    fn audio_slugs() {
        let p = profile_from_probe(&facts(
            Some("matroska,webm"),
            Some("hevc"),
            &["truehd", "atmos", "dts_hd_ma", "dts_x", "eac3", "pcm"],
        ))
        .unwrap();
        assert_eq!(
            p.audio_codecs,
            [
                AudioCodec::TrueHd,
                AudioCodec::DtsHd,
                AudioCodec::Eac3,
                AudioCodec::Pcm
            ]
        );
    }

    #[test]
    fn hdr_slugs() {
        let with = |hdr: &[&str]| {
            let mut f = facts(Some("matroska,webm"), Some("hevc"), &[]);
            f.hdr = hdr.iter().map(|s| (*s).to_owned()).collect();
            let p = profile_from_probe(&f).unwrap();
            (p.dynamic_range, p.dv_base_layer)
        };
        assert_eq!(with(&[]), (DynamicRange::Sdr, None));
        assert_eq!(with(&["hdr10"]), (DynamicRange::Hdr10, None));
        assert_eq!(
            with(&["hdr10_plus", "hdr10"]),
            (DynamicRange::Hdr10Plus, None)
        );
        assert_eq!(with(&["hlg"]), (DynamicRange::Hlg, None));
        assert_eq!(
            with(&["dolby_vision", "hdr10"]),
            (DynamicRange::DolbyVision8, Some(DynamicRange::Hdr10))
        );
        assert_eq!(
            with(&["dolby_vision", "hdr10_plus", "hdr10"]),
            (DynamicRange::DolbyVision8, Some(DynamicRange::Hdr10))
        );
        assert_eq!(
            with(&["dolby_vision", "hlg"]),
            (DynamicRange::DolbyVision8, Some(DynamicRange::Hlg))
        );
        assert_eq!(with(&["dolby_vision"]), (DynamicRange::DolbyVision5, None));
    }

    #[test]
    fn android_auto_sends_avi_and_wmv_to_libmpv() {
        let pick = |f: &ProbeFacts, missing: &[VideoCodec]| {
            select_for_file(f, Platform::Android, missing).map(|s| s.engine)
        };
        let avi = facts(Some("avi"), Some("mpeg4"), &["mp3"]);
        assert_eq!(pick(&avi, &[]), Some(EngineKind::Mpv));
        let wmv = facts(Some("asf"), Some("wmv2"), &["wmav2"]);
        assert_eq!(pick(&wmv, &[]), Some(EngineKind::Mpv));
        // Not probed yet: the extension.
        let named = ProbeFacts {
            file_name: Some("/sdcard/Movies/clip.wmv".into()),
            ..ProbeFacts::default()
        };
        assert_eq!(pick(&named, &[]), Some(EngineKind::Mpv));
        // What Media3 takes stays on Media3.
        let mkv = facts(Some("matroska,webm"), Some("h264"), &["aac", "ac3"]);
        assert_eq!(pick(&mkv, &[]), Some(EngineKind::Media3));
        let mut wrong = mkv.clone();
        wrong.file_name = Some("wrong-extension.avi".into());
        assert_eq!(pick(&wrong, &[]), Some(EngineKind::Media3));
        // Xvid in Matroska: Media3 while the device decodes MPEG-4 Part 2.
        let xvid_mkv = facts(Some("matroska,webm"), Some("mpeg4"), &["mp3"]);
        assert_eq!(pick(&xvid_mkv, &[]), Some(EngineKind::Media3));
        // A DVD rip on a phone without an MPEG-2 decoder.
        let dvd = facts(Some("mpegts"), Some("mpeg2video"), &["ac3"]);
        assert_eq!(pick(&dvd, &[]), Some(EngineKind::Media3));
        assert_eq!(pick(&dvd, &[VideoCodec::Mpeg2]), Some(EngineKind::Mpv));
        // WMA only: Media3 has no playable audio.
        let wma = facts(Some("matroska,webm"), Some("h264"), &["wmapro"]);
        assert_eq!(pick(&wma, &[]), Some(EngineKind::Mpv));
        // Unknown type: no decision.
        assert_eq!(pick(&ProbeFacts::default(), &[]), None);
    }

    #[test]
    fn video_codecs() {
        for (name, v) in [
            ("h264", VideoCodec::H264),
            ("hevc", VideoCodec::Hevc),
            ("mpeg2video", VideoCodec::Mpeg2),
            ("mpeg4", VideoCodec::Mpeg4),
            ("msmpeg4v3", VideoCodec::Other),
            ("wmv2", VideoCodec::Other),
            ("wmv3", VideoCodec::Vc1),
            ("vc1", VideoCodec::Vc1),
        ] {
            assert_eq!(video_codec(name), v, "{name}");
        }
    }
}
