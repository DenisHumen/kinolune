// SPDX-License-Identifier: MPL-2.0
//! Direct play, remux or transcode: what a client gets for a file, from its
//! capability profile (research 04 §1.5).

use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use super::probe::{AudioInfo, MediaInfo};

/// Largest picture the software encoder makes: 4K H.264 in software is
/// slower than real time on the machines a home server runs on.
pub const MAX_TRANSCODE_HEIGHT: u32 = 1080;
/// AAC bit rate of a stereo transcode, kbit/s.
pub const AAC_STEREO_KBPS: u32 = 192;
/// AAC bit rate of a 5.1 transcode, kbit/s.
pub const AAC_SURROUND_KBPS: u32 = 384;
/// E-AC-3 bit rate of a 5.1 transcode, kbit/s (streaming services use
/// 640–768).
pub const EAC3_SURROUND_KBPS: u32 = 640;

/// Audio codecs an fMP4 HLS segment can carry as they are.
const FMP4_AUDIO: &[&str] = &["aac", "ac3", "eac3", "mp3", "flac", "opus", "alac"];
/// Video codecs an fMP4 HLS segment can carry as they are (SRV-010).
const FMP4_VIDEO: &[&str] = &["h264", "hevc", "av1"];

/// What a player can open directly. Codec and container names are FFmpeg's
/// (`h264`, `hevc`, `av1`, `vp9`; `aac`, `ac3`, `eac3`, `dts`, `truehd`,
/// `flac`, `opus`; `mkv`, `mp4`, `webm`, `ts`, `avi`, `mov`), compared
/// without case. An empty list means "nothing": a profile that lists
/// nothing gets everything transcoded.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(default)]
pub struct ClientProfile {
    /// Containers the player opens.
    pub containers: Vec<String>,
    /// Video codecs the player decodes.
    pub video_codecs: Vec<String>,
    /// Audio codecs the player decodes (or passes through).
    pub audio_codecs: Vec<String>,
    /// Tallest picture the device shows, pixels.
    pub max_height: Option<u32>,
    /// Highest bit rate the connection carries, kbit/s.
    pub max_bitrate_kbps: Option<u32>,
}

/// How a file is played.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum Method {
    /// The file as it is, by a stream link (SRV-007).
    DirectPlay,
    /// The same video and audio in HLS fMP4 (`-c copy`): the container
    /// is the problem (SRV-010).
    Remux,
    /// HLS fMP4 with re-encoded video or audio (the video may be copied
    /// while only the audio is re-encoded).
    Transcode,
}

/// Why a file is not played directly.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum Reason {
    /// The player does not open the container.
    Container,
    /// The player does not decode the video codec.
    VideoCodec,
    /// The player does not decode the audio codec.
    AudioCodec,
    /// The picture is taller than `max_height`.
    Resolution,
    /// The file needs more than `max_bitrate_kbps`.
    Bitrate,
}

/// What happens to the video.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum VideoPlan {
    /// Kept as it is.
    Copy,
    /// Re-encoded to H.264.
    H264 {
        /// Picture height, pixels (width keeps the aspect ratio).
        height: u32,
        /// Video bit rate, kbit/s.
        bitrate_kbps: u32,
    },
}

/// What happens to the audio.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum AudioPlan {
    /// Kept as it is.
    Copy {
        /// Position among the audio streams of the file.
        stream: u32,
    },
    /// Re-encoded to AAC.
    Aac {
        /// Position among the audio streams of the file.
        stream: u32,
        /// 2 or 6.
        channels: u32,
        /// kbit/s.
        bitrate_kbps: u32,
    },
    /// Re-encoded to E-AC-3 (Dolby Digital Plus): surround for players
    /// that take it but not TrueHD or DTS, such as AVPlayer (SRV-010).
    Eac3 {
        /// Position among the audio streams of the file.
        stream: u32,
        /// 6 (5.1; 7.1 is mixed down).
        channels: u32,
        /// kbit/s.
        bitrate_kbps: u32,
    },
}

impl AudioPlan {
    /// The audio stream the plan plays.
    #[must_use]
    pub fn stream(self) -> u32 {
        match self {
            Self::Copy { stream } | Self::Aac { stream, .. } | Self::Eac3 { stream, .. } => stream,
        }
    }

    /// Bit rate of a re-encoded stream, kbit/s.
    #[must_use]
    pub fn bitrate_kbps(self) -> Option<u32> {
        match self {
            Self::Copy { .. } => None,
            Self::Aac { bitrate_kbps, .. } | Self::Eac3 { bitrate_kbps, .. } => Some(bitrate_kbps),
        }
    }
}

/// The decision for one file and one client.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Decision {
    pub method: Method,
    /// Empty for direct play.
    pub reasons: Vec<Reason>,
    /// `None`: no video (music) or direct play.
    pub video: Option<VideoPlan>,
    /// `None`: no audio or direct play.
    pub audio: Option<AudioPlan>,
}

fn has(list: &[String], name: &str) -> bool {
    list.iter().any(|c| c.eq_ignore_ascii_case(name))
}

/// The audio stream to play: the asked one, else the default, else the
/// first.
#[must_use]
pub fn pick_audio(info: &MediaInfo, asked: Option<u32>) -> Option<&AudioInfo> {
    asked
        .and_then(|i| info.audio.iter().find(|a| a.index == i))
        .or_else(|| info.audio.iter().find(|a| a.default))
        .or_else(|| info.audio.first())
}

/// Video bit rate of an H.264 transcode of `height` lines, kbit/s.
#[must_use]
pub fn default_bitrate(height: u32) -> u32 {
    match height {
        h if h >= 1000 => 8_000,
        h if h >= 700 => 4_000,
        h if h >= 470 => 2_000,
        _ => 1_200,
    }
}

/// Decides how `profile` plays `info`; `audio` picks the audio stream.
#[must_use]
pub fn decide(info: &MediaInfo, profile: &ClientProfile, audio: Option<u32>) -> Decision {
    let mut reasons = Vec::new();
    let audio = pick_audio(info, audio);
    if !has(&profile.containers, &info.container) {
        reasons.push(Reason::Container);
    }
    let video_codec_ok = info
        .video
        .as_ref()
        .is_none_or(|v| has(&profile.video_codecs, &v.codec));
    if !video_codec_ok {
        reasons.push(Reason::VideoCodec);
    }
    let audio_ok = audio.is_none_or(|a| has(&profile.audio_codecs, &a.codec));
    if !audio_ok {
        reasons.push(Reason::AudioCodec);
    }
    let too_tall = match (&info.video, profile.max_height) {
        (Some(v), Some(max)) => v.height > max,
        _ => false,
    };
    if too_tall {
        reasons.push(Reason::Resolution);
    }
    let too_fast = matches!(
        (info.bitrate_kbps, profile.max_bitrate_kbps),
        (Some(rate), Some(max)) if rate > max
    );
    if too_fast {
        reasons.push(Reason::Bitrate);
    }
    if reasons.is_empty() {
        return Decision {
            method: Method::DirectPlay,
            reasons,
            video: None,
            audio: None,
        };
    }
    let audio_plan = audio.map(|a| {
        if audio_ok && FMP4_AUDIO.contains(&a.codec.as_str()) {
            AudioPlan::Copy { stream: a.index }
        } else if a.channels > 2 && has(&profile.audio_codecs, "eac3") {
            AudioPlan::Eac3 {
                stream: a.index,
                channels: 6,
                bitrate_kbps: EAC3_SURROUND_KBPS,
            }
        } else if a.channels > 2 && has(&profile.audio_codecs, "aac") {
            AudioPlan::Aac {
                stream: a.index,
                channels: 6,
                bitrate_kbps: AAC_SURROUND_KBPS,
            }
        } else {
            AudioPlan::Aac {
                stream: a.index,
                channels: 2,
                bitrate_kbps: AAC_STEREO_KBPS,
            }
        }
    });
    let keep_video = video_codec_ok && !too_tall && !too_fast;
    let video = info.video.as_ref().map(|v| {
        if keep_video {
            return VideoPlan::Copy;
        }
        let mut height = v.height.clamp(2, MAX_TRANSCODE_HEIGHT);
        if let Some(max) = profile.max_height {
            height = height.min(max.max(144));
        }
        height &= !1;
        let mut bitrate_kbps = default_bitrate(height);
        if let Some(max) = profile.max_bitrate_kbps {
            let audio_kbps = audio_plan
                .and_then(AudioPlan::bitrate_kbps)
                .unwrap_or(AAC_STEREO_KBPS);
            bitrate_kbps = bitrate_kbps.min(max.saturating_sub(audio_kbps).max(300));
        }
        VideoPlan::H264 {
            height,
            bitrate_kbps,
        }
    });
    let method = if matches!(video, None | Some(VideoPlan::Copy))
        && matches!(audio_plan, None | Some(AudioPlan::Copy { .. }))
    {
        Method::Remux
    } else {
        Method::Transcode
    };
    Decision {
        method,
        reasons,
        video,
        audio: audio_plan,
    }
}

/// The decision as the server runs it. Copied video needs the file's
/// keyframes for the playlist (`keyframes`: the index is known) and a
/// codec fMP4 carries; otherwise the video is re-encoded. The method is
/// `remux` only when nothing is re-encoded.
#[must_use]
pub fn executable(mut decision: Decision, info: &MediaInfo, keyframes: bool) -> Decision {
    if decision.method == Method::DirectPlay {
        return decision;
    }
    if let (Some(VideoPlan::Copy), Some(v)) = (decision.video, &info.video)
        && !(keyframes && FMP4_VIDEO.contains(&v.codec.as_str()))
    {
        let height = (v.height.clamp(2, MAX_TRANSCODE_HEIGHT)) & !1;
        decision.video = Some(VideoPlan::H264 {
            height,
            bitrate_kbps: default_bitrate(height),
        });
    }
    let copy_video = matches!(decision.video, None | Some(VideoPlan::Copy));
    let copy_audio = matches!(decision.audio, None | Some(AudioPlan::Copy { .. }));
    // Audio alone is cut on the 4-second grid, which the remux path does
    // not do: music always runs as a transcode.
    decision.method = if copy_video && copy_audio && decision.video.is_some() {
        Method::Remux
    } else {
        Method::Transcode
    };
    decision
}

/// `decision` with the video re-encoded, so that something can be drawn into
/// it, within the bit rate of `profile`.
#[must_use]
pub fn drawable(mut decision: Decision, info: &MediaInfo, profile: &ClientProfile) -> Decision {
    if decision.video != Some(VideoPlan::Copy) {
        return decision;
    }
    decision = executable(decision, info, false);
    if let (Some(VideoPlan::H264 { bitrate_kbps, .. }), Some(max)) =
        (&mut decision.video, profile.max_bitrate_kbps)
    {
        let audio = decision.audio.and_then(AudioPlan::bitrate_kbps);
        let audio = audio.unwrap_or(AAC_STEREO_KBPS);
        *bitrate_kbps = (*bitrate_kbps).min(max.saturating_sub(audio).max(300));
    }
    decision
}

/// Whether `decision` copies the video (a remux timeline).
#[must_use]
pub fn copies_video(decision: &Decision) -> bool {
    decision.video == Some(VideoPlan::Copy)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transcode::probe::VideoInfo;

    fn names(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| (*s).to_owned()).collect()
    }

    /// libmpv / FFmpeg in the app: everything.
    fn everything() -> ClientProfile {
        ClientProfile {
            containers: names(&["mkv", "mp4", "webm", "ts", "avi", "mov"]),
            video_codecs: names(&["h264", "hevc", "av1", "vp9", "mpeg2video", "mpeg4"]),
            audio_codecs: names(&["aac", "ac3", "eac3", "dts", "truehd", "flac", "opus", "mp3"]),
            max_height: None,
            max_bitrate_kbps: None,
        }
    }

    /// A browser or a Chromecast: MP4, H.264, AAC.
    fn browser() -> ClientProfile {
        ClientProfile {
            containers: names(&["mp4"]),
            video_codecs: names(&["h264"]),
            audio_codecs: names(&["aac", "mp3"]),
            max_height: Some(1080),
            max_bitrate_kbps: None,
        }
    }

    fn remux_4k() -> MediaInfo {
        MediaInfo {
            container: "mkv".into(),
            duration_s: 7200.0,
            start_s: 0.0,
            bitrate_kbps: Some(60_000),
            video: Some(VideoInfo {
                codec: "hevc".into(),
                width: 3840,
                height: 2160,
                hdr: true,
                dovi_profile: Some(8),
            }),
            subtitles: Vec::new(),
            audio: vec![
                AudioInfo {
                    index: 0,
                    codec: "truehd".into(),
                    channels: 8,
                    default: true,
                    language: Some("eng".into()),
                },
                AudioInfo {
                    index: 1,
                    codec: "aac".into(),
                    channels: 2,
                    default: false,
                    language: Some("rus".into()),
                },
            ],
        }
    }

    #[test]
    fn a_capable_player_plays_directly() {
        let d = decide(&remux_4k(), &everything(), None);
        assert_eq!(d.method, Method::DirectPlay);
        assert!(d.reasons.is_empty() && d.video.is_none() && d.audio.is_none());
    }

    #[test]
    fn a_browser_gets_1080p_h264_and_stereo_aac() {
        let d = decide(&remux_4k(), &browser(), None);
        assert_eq!(d.method, Method::Transcode);
        assert_eq!(
            d.reasons,
            vec![
                Reason::Container,
                Reason::VideoCodec,
                Reason::AudioCodec,
                Reason::Resolution
            ]
        );
        assert_eq!(
            d.video,
            Some(VideoPlan::H264 {
                height: 1080,
                bitrate_kbps: 8_000
            })
        );
        // 7.1 TrueHD → 5.1 AAC (the profile has AAC).
        assert_eq!(
            d.audio,
            Some(AudioPlan::Aac {
                stream: 0,
                channels: 6,
                bitrate_kbps: AAC_SURROUND_KBPS
            })
        );
        // The Russian AAC track is copied.
        let d = decide(&remux_4k(), &browser(), Some(1));
        assert_eq!(d.audio, Some(AudioPlan::Copy { stream: 1 }));
    }

    #[test]
    fn only_the_container_is_a_remux() {
        let avplayer = ClientProfile {
            containers: names(&["mp4", "mov"]),
            video_codecs: names(&["h264", "hevc"]),
            audio_codecs: names(&["aac", "ac3", "eac3"]),
            ..ClientProfile::default()
        };
        let d = decide(&remux_4k(), &avplayer, Some(1));
        assert_eq!(d.method, Method::Remux);
        assert_eq!(d.reasons, vec![Reason::Container]);
        assert_eq!(d.video, Some(VideoPlan::Copy));
        assert_eq!(d.audio, Some(AudioPlan::Copy { stream: 1 }));
        // With the keyframe index the server copies both.
        let run = executable(d.clone(), &remux_4k(), true);
        assert_eq!(run.method, Method::Remux);
        assert_eq!(run.video, Some(VideoPlan::Copy));
        assert!(copies_video(&run));
        // Without one the video is re-encoded, the audio kept.
        let run = executable(d, &remux_4k(), false);
        assert_eq!(run.method, Method::Transcode);
        assert_eq!(
            run.video,
            Some(VideoPlan::H264 {
                height: 1080,
                bitrate_kbps: 8_000
            })
        );
        assert_eq!(run.audio, Some(AudioPlan::Copy { stream: 1 }));
        // Video kept, audio transcoded: the TrueHD track for AVPlayer
        // becomes 5.1 E-AC-3.
        let d = decide(&remux_4k(), &avplayer, Some(0));
        assert_eq!(d.method, Method::Transcode);
        assert_eq!(d.video, Some(VideoPlan::Copy));
        assert_eq!(
            d.audio,
            Some(AudioPlan::Eac3 {
                stream: 0,
                channels: 6,
                bitrate_kbps: EAC3_SURROUND_KBPS
            })
        );
        let run = executable(d, &remux_4k(), true);
        assert_eq!(run.method, Method::Transcode);
        assert_eq!(run.video, Some(VideoPlan::Copy));
        // A codec fMP4 does not carry is re-encoded even with an index.
        let mut vc1 = remux_4k();
        vc1.video.as_mut().unwrap().codec = "vc1".into();
        let mut p = avplayer.clone();
        p.video_codecs.push("vc1".into());
        let d = decide(&vc1, &p, Some(1));
        assert_eq!(d.video, Some(VideoPlan::Copy));
        assert!(matches!(
            executable(d, &vc1, true).video,
            Some(VideoPlan::H264 { .. })
        ));
        // A DTS track for a phone without E-AC-3: stereo AAC.
        let mut dts = remux_4k();
        dts.audio[0].codec = "dts".into();
        dts.audio[0].channels = 6;
        let phone = ClientProfile {
            audio_codecs: names(&["aac"]),
            max_height: None,
            ..browser()
        };
        let d = decide(&dts, &phone, Some(0));
        assert!(matches!(d.audio, Some(AudioPlan::Aac { channels: 6, .. })));
    }

    #[test]
    fn a_slow_connection_caps_the_bitrate() {
        let mut slow = everything();
        slow.max_bitrate_kbps = Some(3_000);
        let d = decide(&remux_4k(), &slow, None);
        assert_eq!(d.method, Method::Transcode);
        assert_eq!(d.reasons, vec![Reason::Bitrate]);
        assert_eq!(
            d.video,
            Some(VideoPlan::H264 {
                height: 1080,
                bitrate_kbps: 3_000 - EAC3_SURROUND_KBPS
            })
        );
        // A tiny cap still gets a picture.
        slow.max_bitrate_kbps = Some(100);
        slow.max_height = Some(10);
        let d = decide(&remux_4k(), &slow, None);
        assert_eq!(
            d.video,
            Some(VideoPlan::H264 {
                height: 144,
                bitrate_kbps: 300
            })
        );
    }

    #[test]
    fn an_empty_profile_transcodes_everything() {
        let d = decide(&remux_4k(), &ClientProfile::default(), None);
        assert_eq!(d.method, Method::Transcode);
        // Without AAC in the profile, stereo AAC is the safe choice.
        assert!(matches!(d.audio, Some(AudioPlan::Aac { channels: 2, .. })));
        // Music: no video at all.
        let mut song = remux_4k();
        song.container = "flac".into();
        song.video = None;
        song.audio.truncate(1);
        song.audio[0].codec = "flac".into();
        let d = decide(&song, &browser(), None);
        assert_eq!(d.video, None);
        assert!(matches!(d.audio, Some(AudioPlan::Aac { .. })));
        assert_eq!(executable(d.clone(), &song, true).method, Method::Transcode);
        // Even a copied audio track alone is a transcode.
        let d = Decision {
            audio: Some(AudioPlan::Copy { stream: 0 }),
            ..d
        };
        assert_eq!(executable(d, &song, true).method, Method::Transcode);
    }

    #[test]
    fn names_compare_without_case_and_odd_heights_round_down() {
        let mut p = browser();
        p.containers = names(&["MKV"]);
        p.video_codecs = names(&["HEVC"]);
        p.audio_codecs = names(&["TrueHD"]);
        p.max_height = None;
        assert_eq!(decide(&remux_4k(), &p, None).method, Method::DirectPlay);
        let mut odd = remux_4k();
        odd.video.as_mut().unwrap().height = 719;
        let d = decide(&odd, &ClientProfile::default(), None);
        assert!(matches!(
            d.video,
            Some(VideoPlan::H264 {
                height: 718,
                bitrate_kbps: 4_000
            })
        ));
    }

    #[test]
    fn copied_video_is_re_encoded_to_draw_into_it() {
        let mut info = remux_4k();
        info.container = "ts".into();
        info.bitrate_kbps = Some(3_000);
        let profile = ClientProfile {
            containers: names(&["mp4"]),
            max_bitrate_kbps: Some(4_000),
            ..everything()
        };
        let copied = decide(&info, &profile, None);
        assert_eq!(copied.video, Some(VideoPlan::Copy));
        let drawn = drawable(copied, &info, &profile);
        assert_eq!(drawn.method, Method::Transcode);
        let Some(VideoPlan::H264 {
            height,
            bitrate_kbps,
        }) = drawn.video
        else {
            panic!("{drawn:?}");
        };
        assert_eq!(height, 1080);
        assert!(bitrate_kbps < 4_000, "{bitrate_kbps}");
        // Re-encoded anyway: as it was.
        assert_eq!(drawable(drawn.clone(), &info, &profile), drawn);
    }
}
