// SPDX-License-Identifier: MPL-2.0
//! What a media file holds, from `ffprobe -print_format json`.

use serde::Deserialize;

/// Container, duration and streams of a file.
#[derive(Debug, Clone, PartialEq)]
pub struct MediaInfo {
    /// Normalized container: `mkv`, `webm`, `mp4`, `mov`, `ts`, `avi`, …
    pub container: String,
    /// Duration, seconds (0 when unknown).
    pub duration_s: f64,
    /// Start time of the file's timeline, seconds (0 for most files;
    /// MPEG-TS often starts later). FFmpeg runs with `-start_at_zero`.
    pub start_s: f64,
    /// Overall bit rate, kbit/s.
    pub bitrate_kbps: Option<u32>,
    /// The first video stream (cover art is skipped).
    pub video: Option<VideoInfo>,
    /// Audio streams, in file order.
    pub audio: Vec<AudioInfo>,
    /// Subtitle streams, in file order.
    pub subtitles: Vec<SubtitleInfo>,
}

/// A subtitle stream.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SubtitleInfo {
    /// Codec name as FFmpeg says it: `subrip`, `ass`, `hdmv_pgs_subtitle`…
    pub codec: String,
    /// ISO 639 language tag, when the file has one.
    pub language: Option<String>,
}

/// A video stream.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VideoInfo {
    /// Codec name as FFmpeg says it: `h264`, `hevc`, `av1`, `vp9`, …
    pub codec: String,
    pub width: u32,
    pub height: u32,
    /// HDR transfer (PQ or HLG).
    pub hdr: bool,
    /// Dolby Vision profile of the stream (5, 7, 8, …), from its
    /// configuration record.
    pub dovi_profile: Option<u8>,
}

/// An audio stream.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioInfo {
    /// Position among the audio streams (`0:a:<index>`).
    pub index: u32,
    /// Codec name: `aac`, `ac3`, `eac3`, `dts`, `truehd`, `flac`, `opus`, …
    pub codec: String,
    pub channels: u32,
    /// The default stream of the file.
    pub default: bool,
    /// ISO 639 language tag, when the file has one.
    pub language: Option<String>,
}

#[derive(Deserialize)]
struct Probe {
    #[serde(default)]
    format: Format,
    #[serde(default)]
    streams: Vec<Stream>,
}

#[derive(Deserialize, Default)]
struct Format {
    #[serde(default)]
    format_name: String,
    duration: Option<String>,
    start_time: Option<String>,
    bit_rate: Option<String>,
}

#[derive(Deserialize)]
struct Stream {
    #[serde(default)]
    codec_type: String,
    #[serde(default)]
    codec_name: String,
    width: Option<u32>,
    height: Option<u32>,
    channels: Option<u32>,
    color_transfer: Option<String>,
    #[serde(default)]
    side_data_list: Vec<SideData>,
    #[serde(default)]
    disposition: Disposition,
    #[serde(default)]
    tags: Tags,
}

#[derive(Deserialize, Default)]
struct SideData {
    #[serde(default)]
    side_data_type: String,
    dv_profile: Option<u8>,
}

#[derive(Deserialize, Default)]
struct Disposition {
    #[serde(default)]
    default: u8,
    #[serde(default)]
    attached_pic: u8,
}

#[derive(Deserialize, Default)]
struct Tags {
    language: Option<String>,
}

/// Normalized container of an FFmpeg `format_name` and the file extension.
fn container(format_name: &str, ext: &str) -> String {
    let ext = ext.to_ascii_lowercase();
    let first = format_name.split(',').next().unwrap_or_default();
    let name = match first {
        "matroska" if ext == "webm" => "webm",
        "matroska" => "mkv",
        "mov" if ext == "mov" || ext == "qt" => "mov",
        "mov" => "mp4",
        "mpegts" => "ts",
        "mpeg" => "mpeg",
        other => other,
    };
    name.to_owned()
}

/// Parses `ffprobe -show_format -show_streams -print_format json` output of
/// a file with extension `ext`.
pub fn parse(json: &[u8], ext: &str) -> Result<MediaInfo, String> {
    let probe: Probe = serde_json::from_slice(json).map_err(|e| format!("ffprobe output: {e}"))?;
    let duration_s = probe
        .format
        .duration
        .as_deref()
        .and_then(|d| d.parse::<f64>().ok())
        .filter(|d| d.is_finite() && *d > 0.0)
        .unwrap_or(0.0);
    let start_s = probe
        .format
        .start_time
        .as_deref()
        .and_then(|d| d.parse::<f64>().ok())
        .filter(|d| d.is_finite() && *d > 0.0)
        .unwrap_or(0.0);
    let bitrate_kbps = probe
        .format
        .bit_rate
        .as_deref()
        .and_then(|b| b.parse::<u64>().ok())
        .map(|b| u32::try_from(b / 1000).unwrap_or(u32::MAX));
    let video = probe
        .streams
        .iter()
        .find(|s| s.codec_type == "video" && s.disposition.attached_pic == 0)
        .map(|s| VideoInfo {
            codec: s.codec_name.clone(),
            width: s.width.unwrap_or(0),
            height: s.height.unwrap_or(0),
            hdr: matches!(
                s.color_transfer.as_deref(),
                Some("smpte2084" | "arib-std-b67")
            ),
            dovi_profile: s
                .side_data_list
                .iter()
                .find(|d| d.side_data_type == "DOVI configuration record")
                .and_then(|d| d.dv_profile),
        });
    let audio = probe
        .streams
        .iter()
        .filter(|s| s.codec_type == "audio")
        .zip(0u32..)
        .map(|(s, index)| AudioInfo {
            index,
            codec: s.codec_name.clone(),
            channels: s.channels.unwrap_or(2),
            default: s.disposition.default != 0,
            language: s.tags.language.clone(),
        })
        .collect();
    let subtitles = probe
        .streams
        .iter()
        .filter(|s| s.codec_type == "subtitle")
        .map(|s| SubtitleInfo {
            codec: s.codec_name.clone(),
            language: s.tags.language.clone(),
        })
        .collect();
    Ok(MediaInfo {
        container: container(&probe.format.format_name, ext),
        duration_s,
        start_s,
        bitrate_kbps,
        video,
        audio,
        subtitles,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const MKV: &str = r#"{
      "streams": [
        {"index":0,"codec_name":"hevc","codec_type":"video","width":3840,"height":2160,
         "color_transfer":"smpte2084","disposition":{"default":1,"attached_pic":0},
         "side_data_list":[{"side_data_type":"DOVI configuration record","dv_version_major":1,
           "dv_profile":8,"dv_level":6,"dv_bl_signal_compatibility_id":1}]},
        {"index":1,"codec_name":"truehd","codec_type":"audio","channels":8,
         "disposition":{"default":1},"tags":{"language":"eng"}},
        {"index":2,"codec_name":"ac3","codec_type":"audio","channels":6,
         "disposition":{"default":0},"tags":{"language":"rus"}},
        {"index":3,"codec_name":"subrip","codec_type":"subtitle"},
        {"index":4,"codec_name":"mjpeg","codec_type":"video","width":600,"height":900,
         "disposition":{"attached_pic":1}}
      ],
      "format": {"format_name":"matroska,webm","duration":"7260.512000",
                 "start_time":"0.000000","bit_rate":"61234567"}
    }"#;

    #[test]
    fn reads_streams_of_a_remux() {
        let info = parse(MKV.as_bytes(), "mkv").unwrap();
        assert_eq!(info.container, "mkv");
        assert!((info.duration_s - 7260.512).abs() < 1e-6);
        assert_eq!(info.bitrate_kbps, Some(61_234));
        let video = info.video.unwrap();
        assert_eq!(
            (video.codec.as_str(), video.width, video.height, video.hdr),
            ("hevc", 3840, 2160, true)
        );
        assert_eq!(video.dovi_profile, Some(8));
        assert_eq!(info.start_s, 0.0);
        assert_eq!(info.audio.len(), 2);
        assert_eq!(info.audio[1].index, 1);
        assert_eq!(info.audio[1].codec, "ac3");
        assert_eq!(info.audio[1].language.as_deref(), Some("rus"));
        assert!(info.audio[0].default);
    }

    #[test]
    fn containers_follow_the_extension_where_ffmpeg_is_ambiguous() {
        assert_eq!(container("matroska,webm", "webm"), "webm");
        assert_eq!(container("mov,mp4,m4a,3gp,3g2,mj2", "MP4"), "mp4");
        assert_eq!(container("mov,mp4,m4a,3gp,3g2,mj2", "mov"), "mov");
        assert_eq!(container("mpegts", "m2ts"), "ts");
        assert_eq!(container("avi", "avi"), "avi");
    }

    #[test]
    fn tolerates_missing_fields_and_rejects_garbage() {
        let info = parse(br#"{"format":{},"streams":[]}"#, "mkv").unwrap();
        assert_eq!(info.duration_s, 0.0);
        assert!(info.video.is_none() && info.audio.is_empty());
        let ts = br#"{"format":{"format_name":"mpegts","start_time":"600.0"},
            "streams":[{"codec_type":"video","codec_name":"h264"}]}"#;
        let info = parse(ts, "m2ts").unwrap();
        assert_eq!(info.start_s, 600.0);
        assert_eq!(info.video.unwrap().dovi_profile, None);
        assert!(parse(b"not json", "mkv").is_err());
    }
}
