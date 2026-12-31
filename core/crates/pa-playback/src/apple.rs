// SPDX-License-Identifier: MPL-2.0
//! Auto on Apple (PLAY-APL-011): in which order iPhone, iPad, Mac and Apple
//! TV try the engines for a file, and why.
//!
//! One pure function, [`select_apple_engines`], for every Apple player: the
//! tvOS app and the Flutter plugin call it through `pa-ffi`. It reads the
//! capability matrix ([`crate::default_capabilities`]) refined by the file
//! (bit depth, profile, Dolby Vision profile) and by the device (a hardware
//! AV1 decoder, the engines this player can show).
//!
//! The rules:
//!
//! 1. AVPlayer takes a film only if it shows more of its picture than libmpv
//!    does and loses no sound and no subtitles: HDR10, HDR10+, HLG and Dolby
//!    Vision in MP4, MOV and HLS, and in any container when the own server
//!    repacks it into HLS. SDR gains nothing there (ADR-0211).
//! 2. The own engine takes part only if the user turned it on. It plays every
//!    container and codec, so then it comes before libmpv.
//! 3. Of these two the one that shows the picture better goes first; equal
//!    ones keep the order of [`crate::auto_chain`].
//! 4. libmpv is always the last: it opens what the others refuse. It is the
//!    only one that joins the parts of a split film.
//!
//! The order is also the order of the fallback: an engine that cannot open
//! the file hands it to the next one.

use serde::{Deserialize, Serialize};

use crate::caps::{
    Container, DynamicRange, EngineCapabilities, EngineKind, MediaProfile, Platform,
    SubtitleFormat, VideoCodec, auto_chain, default_capabilities,
};
use crate::probe::{ProbeFacts, profile_from_probe};
use crate::select::{Evaluation, Limitation, evaluate};
use crate::stats::SourceKind;

/// What is known about a file before an engine opens it. Everything is
/// optional: an unknown field never makes an engine look worse, but a file
/// that was not probed is not given to AVPlayer.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct AppleMediaFacts {
    /// libavformat demuxer (`mov,mp4,m4a,3gp,3g2,mj2`, `matroska,webm`);
    /// `None` if the file was not probed.
    pub container: Option<String>,
    /// FFmpeg codec name of the main video stream.
    pub video_codec: Option<String>,
    /// FFmpeg name of its profile (`Main 10`, `High 10`, `Rext`).
    pub video_profile: Option<String>,
    /// Bits per component.
    pub bit_depth: Option<u8>,
    /// HDR formats, strongest first: `dolby_vision`, `hdr10_plus`, `hdr10`,
    /// `hlg`.
    pub hdr: Vec<String>,
    /// Dolby Vision profile (5, 7, 8…) of a film that has it.
    pub dv_profile: Option<u8>,
    /// Audio format slugs in stream order; `atmos` and `dts_x` follow the
    /// codec that carries the objects.
    pub audio_formats: Vec<String>,
    /// Subtitles: FFmpeg codec names of embedded tracks (`mov_text`,
    /// `hdmv_pgs_subtitle`) and extensions of the files next to the video
    /// (`srt`, `ass`).
    pub subtitles: Vec<String>,
    /// File name or path: its extension names the container of a file that
    /// was not probed.
    pub file_name: Option<String>,
    /// Where the bytes come from.
    pub source: Option<SourceKind>,
    /// Several files that play as one film (LIB-020).
    pub split: bool,
    /// The own server can hand the film to AVPlayer as HLS, its streams
    /// copied (SRV-010).
    pub server_hls: bool,
}

/// The device and the player that asks.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct AppleDevice {
    /// Engines this player has a video surface for.
    pub engines: Vec<EngineKind>,
    /// The chip decodes AV1; AVPlayer has no other decoder for it.
    pub hardware_av1: bool,
}

/// Why the first engine of the order is the first.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AppleEngineReason {
    /// AVPlayer: it shows the HDR picture of this film as it is.
    SystemHdr,
    /// The own engine: the user turned it on.
    OwnEngine,
    /// libmpv: only it joins the parts of a split film.
    SplitFilm,
    /// libmpv: a live stream, for which the own engine is not made.
    LiveStream,
    /// libmpv: nothing is known about the file yet.
    NotProbed,
    /// libmpv: no allowed engine shows this file better.
    PlaysEverything,
}

/// The answer of [`select_apple_engines`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AppleEngineChoice {
    /// Engines to try, best first. Empty only when the player has none that
    /// could play the file.
    pub engines: Vec<EngineKind>,
    pub reason: AppleEngineReason,
    /// What each engine of the platform would lose with this film, for logs:
    /// `av_foundation: full; mpv: tone_mapped`. No names, no paths.
    pub details: String,
}

/// The engines for a file, best first. `own_engine` is the user's setting
/// «Kinolune engine (beta)».
pub fn select_apple_engines(
    media: &AppleMediaFacts,
    device: &AppleDevice,
    own_engine: bool,
) -> AppleEngineChoice {
    let live = media.source == Some(SourceKind::Live);
    let profile = apple_profile(media).filter(|p| p.video_codec.is_some());
    let evaluations: Vec<Evaluation> = match &profile {
        Some(profile) => auto_chain(APPLE)
            .iter()
            .filter_map(|&engine| capabilities(engine, media, device))
            .map(|caps| {
                // The container of the file does not matter then.
                if media.server_hls && caps.engine == EngineKind::AvFoundation {
                    let mut as_hls = profile.clone();
                    as_hls.container = Container::Hls;
                    return evaluate(&caps, &as_hls);
                }
                evaluate(&caps, profile)
            })
            .collect(),
        None => Vec::new(),
    };
    let of = |engine: EngineKind| evaluations.iter().find(|e| e.engine == engine);

    let mut order: Vec<(u8, EngineKind)> = Vec::new();
    if !media.split {
        if let (Some(system), Some(mpv), Some(profile)) = (
            of(EngineKind::AvFoundation),
            of(EngineKind::Mpv),
            profile.as_ref(),
        ) && profile.dynamic_range != DynamicRange::Sdr
            && loses_only_a_layer(system)
            && picture_loss(system) < picture_loss(mpv)
        {
            order.push((picture_loss(system), EngineKind::AvFoundation));
        }
        if own_engine && !live {
            let loss = of(EngineKind::VideoToolbox).map_or(0, picture_loss);
            order.push((loss, EngineKind::VideoToolbox));
        }
        // Stable: equal pictures keep the order of the chain.
        order.sort_by_key(|(loss, _)| *loss);
    }
    let engines: Vec<EngineKind> = order
        .into_iter()
        .map(|(_, engine)| engine)
        .chain([EngineKind::Mpv])
        .filter(|engine| device.engines.contains(engine))
        .collect();

    let reason = match engines.first() {
        Some(EngineKind::AvFoundation) => AppleEngineReason::SystemHdr,
        Some(EngineKind::VideoToolbox) => AppleEngineReason::OwnEngine,
        _ if media.split => AppleEngineReason::SplitFilm,
        _ if live => AppleEngineReason::LiveStream,
        _ if profile.is_none() => AppleEngineReason::NotProbed,
        _ => AppleEngineReason::PlaysEverything,
    };
    AppleEngineChoice {
        engines,
        reason,
        details: details(media, &evaluations),
    }
}

/// The matrix is the same on all Apple platforms.
const APPLE: Platform = Platform::TvOs;

/// The matrix row of `engine` for this file on this device.
///
/// Dolby Vision profile 7 is the entry `DolbyVision7` of these rows in
/// [`default_capabilities`]: AVPlayer has none and shows its HDR10 layer,
/// the own engine plays it as 8.1 (PLAY-APL-007).
fn capabilities(
    engine: EngineKind,
    media: &AppleMediaFacts,
    device: &AppleDevice,
) -> Option<EngineCapabilities> {
    let mut caps = default_capabilities(engine, APPLE)?;
    if engine == EngineKind::AvFoundation {
        // Our label over the picture shows SubRip files (ADR-0211).
        caps.subtitle_formats.push(SubtitleFormat::Srt);
        caps.video_codecs.retain(|&codec| match codec {
            VideoCodec::Av1 => device.hardware_av1 && chip_format(codec, media),
            codec => chip_format(codec, media),
        });
    }
    Some(caps)
}

/// Whether the chip may decode the pixel format of the film: 4:2:0 with 8
/// bits in H.264, up to 10 bits in HEVC and AV1. For the rest AVPlayer has no
/// decoder; the own engine and libmpv do. HEVC 4:2:2 depends on the chip:
/// AVPlayer tries it, and the next engine follows if it cannot. Unknown is
/// usual.
fn chip_format(codec: VideoCodec, media: &AppleMediaFacts) -> bool {
    let depth = media.bit_depth.unwrap_or(8);
    let profile = media
        .video_profile
        .as_deref()
        .unwrap_or_default()
        .to_ascii_lowercase();
    match codec {
        VideoCodec::H264 => {
            depth <= 8
                && !["high 10", "4:2:2", "4:4:4"]
                    .iter()
                    .any(|p| profile.contains(p))
        }
        VideoCodec::Hevc => depth <= 10,
        // High is 4:4:4, Professional 4:2:2 or 12 bits.
        VideoCodec::Av1 => depth <= 10 && !["high", "professional"].contains(&&*profile),
        _ => true,
    }
}

/// The profile of the film with the Dolby Vision profile the probe read.
fn apple_profile(media: &AppleMediaFacts) -> Option<MediaProfile> {
    let mut profile = profile_from_probe(&ProbeFacts {
        container: media.container.clone(),
        video_codec: media.video_codec.clone(),
        hdr: media.hdr.clone(),
        audio_formats: media.audio_formats.clone(),
        file_name: media.file_name.clone(),
    })?;
    profile.subtitle_formats = media
        .subtitles
        .iter()
        .map(|name| subtitle_format(name))
        .collect();
    if profile.dynamic_range.is_dolby_vision()
        && let Some(dv) = media.dv_profile
    {
        let base = profile.dv_base_layer;
        (profile.dynamic_range, profile.dv_base_layer) = match dv {
            5 => (DynamicRange::DolbyVision5, None),
            // Blu-ray: the base layer is HDR10 by definition.
            7 => (DynamicRange::DolbyVision7, Some(DynamicRange::Hdr10)),
            8 => (DynamicRange::DolbyVision8, base),
            // AV1: 10.0 has no other layer, 10.1 and 10.4 do.
            10 if base.is_none() => (DynamicRange::DolbyVision5, None),
            10 => (DynamicRange::DolbyVision8, base),
            // 4 and 9 and unknown ones: only the ordinary layer counts.
            _ => (base.unwrap_or(DynamicRange::Sdr), None),
        };
    }
    Some(profile)
}

/// Subtitle format of an FFmpeg codec name or of a file extension.
pub fn subtitle_format(name: &str) -> SubtitleFormat {
    match name.trim().to_ascii_lowercase().as_str() {
        "srt" | "subrip" => SubtitleFormat::Srt,
        "vtt" | "webvtt" => SubtitleFormat::WebVtt,
        "ass" | "ssa" => SubtitleFormat::Ass,
        "sup" | "pgs" | "hdmv_pgs_subtitle" => SubtitleFormat::Pgs,
        "sub" | "idx" | "dvd_subtitle" => SubtitleFormat::VobSub,
        "dvb_subtitle" => SubtitleFormat::DvbSub,
        "eia_608" => SubtitleFormat::Cea608,
        "mov_text" | "tx3g" => SubtitleFormat::MovText,
        _ => SubtitleFormat::Other,
    }
}

/// Nothing is missing but the Dolby Vision or HDR10+ layer over a picture
/// that is HDR without it.
fn loses_only_a_layer(evaluation: &Evaluation) -> bool {
    evaluation.limitations.iter().all(|l| {
        matches!(l, Limitation::BaseLayerOnly { shown_as, .. } if *shown_as != DynamicRange::Sdr)
    })
}

/// How much of the picture an engine loses: 0 nothing, `u8::MAX` all of it.
fn picture_loss(evaluation: &Evaluation) -> u8 {
    evaluation
        .limitations
        .iter()
        .filter(|l| {
            l.is_blocking()
                || matches!(
                    l,
                    Limitation::BaseLayerOnly { .. } | Limitation::ToneMapped { .. }
                )
        })
        .map(|l| l.severity().unwrap_or(u8::MAX))
        .max()
        .unwrap_or(0)
}

fn details(media: &AppleMediaFacts, evaluations: &[Evaluation]) -> String {
    evaluations
        .iter()
        .map(|e| {
            let mut losses: Vec<&str> = e.limitations.iter().map(loss_name).collect();
            if objects_lost(e.engine, &media.audio_formats) {
                losses.push("sound_objects");
            }
            if losses.is_empty() {
                losses.push("full");
            }
            format!("{}: {}", engine_name(e.engine), losses.join(", "))
        })
        .collect::<Vec<_>>()
        .join("; ")
}

/// Whether Dolby Atmos or DTS:X of the film does not reach the receiver.
/// AVPlayer and the own engine hand E-AC-3 to the system with its objects
/// (PLAY-APL-008); a decoded track keeps only its channels. It never moves an
/// engine in the order: the picture and the user's choice do.
fn objects_lost(engine: EngineKind, audio_formats: &[String]) -> bool {
    let is = |slug: &String, name: &str| slug.trim().eq_ignore_ascii_case(name);
    let mut objects = false;
    let mut kept = false;
    for (i, slug) in audio_formats.iter().enumerate() {
        if is(slug, "atmos") || is(slug, "dts_x") {
            objects = true;
            kept |= engine != EngineKind::Mpv && i > 0 && is(&audio_formats[i - 1], "eac3");
        }
    }
    objects && !kept
}

fn engine_name(engine: EngineKind) -> &'static str {
    match engine {
        EngineKind::Media3 => "media3",
        EngineKind::Mpv => "mpv",
        EngineKind::AvFoundation => "av_foundation",
        EngineKind::VideoToolbox => "video_toolbox",
        EngineKind::Mock => "mock",
    }
}

fn loss_name(limitation: &Limitation) -> &'static str {
    match limitation {
        Limitation::ContainerUnsupported { .. } => "container",
        Limitation::VideoCodecUnsupported { .. } => "video_codec",
        Limitation::DynamicRangeUnsupported { .. } => "dynamic_range",
        Limitation::NoPlayableAudio => "no_audio",
        Limitation::AudioCodecUnsupported { .. } => "audio_codec",
        Limitation::BaseLayerOnly { .. } => "base_layer",
        Limitation::ToneMapped { .. } => "tone_mapped",
        Limitation::SubtitleFormatUnsupported { .. } => "subtitles",
    }
}
