// SPDX-License-Identifier: MPL-2.0
//! FFmpeg command lines from a whitelist (research 04 §5.3).
//!
//! Nothing a client sends reaches the command line as text: a client
//! profile only selects among [`Decision`] values, and the arguments are
//! made here from string literals, integers and the paths the server chose
//! (the input file inside a library root, prefixed `file:` so no other
//! protocol is reachable, and the session directory). The tests check
//! every argument against that rule.

use std::ffi::OsString;
use std::path::{Path, PathBuf};

use super::decide::{AudioPlan, Decision, VideoPlan};
use super::hwaccel::{self, VideoSetup};

/// HLS segment length, seconds (research 04 §1.5: 4–6 s).
pub const SEGMENT_SECS: u32 = 4;

/// Software H.264 encoders the server knows, best first.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Encoder {
    /// Cisco OpenH264 (BSD-2-Clause): in our LGPL FFmpeg build.
    OpenH264,
    /// x264 (GPL): only when the administrator points the server at an
    /// FFmpeg of their own that has it; never in our builds.
    X264,
}

impl Encoder {
    /// The best encoder in `ffmpeg -encoders` output.
    #[must_use]
    pub fn detect(encoders: &str) -> Option<Self> {
        let names: Vec<&str> = encoders
            .lines()
            .filter_map(|l| l.split_whitespace().nth(1))
            .collect();
        if names.contains(&"libopenh264") {
            Some(Self::OpenH264)
        } else if names.contains(&"libx264") {
            Some(Self::X264)
        } else {
            None
        }
    }

    /// Name for logs and the API.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Self::OpenH264 => "libopenh264",
            Self::X264 => "libx264",
        }
    }
}

/// `ffprobe` arguments for `input`.
#[must_use]
pub fn probe(input: &Path) -> Vec<OsString> {
    let mut args: Vec<OsString> = [
        "-v",
        "error",
        "-hide_banner",
        "-print_format",
        "json",
        "-show_format",
        "-show_streams",
    ]
    .iter()
    .map(OsString::from)
    .collect();
    lit(&mut args, &["-format_whitelist", FORMATS]);
    args.push(file_url(input));
    args
}

/// `ffprobe` arguments listing the packets of the first video stream of
/// `input` (time and flags; keyframes are `K`), for the keyframe index
/// of a remux when the file has no Matroska cues.
#[must_use]
pub fn keyframes(input: &Path) -> Vec<OsString> {
    let mut args: Vec<OsString> = [
        "-v",
        "error",
        "-hide_banner",
        "-select_streams",
        "v:0",
        "-show_entries",
        "packet=pts_time,flags",
        "-of",
        "csv=p=0",
    ]
    .iter()
    .map(OsString::from)
    .collect();
    lit(&mut args, &["-format_whitelist", FORMATS]);
    args.push(file_url(input));
    args
}

/// The formats FFmpeg may take a media file for (SRV-028): containers and
/// raw streams that hold the picture and the sound themselves. Playlists
/// (`hls`, `concat`, `dash`, `imf`) and patterns of pictures (`image2`) are
/// not here: a file named `film.avi` that is one of them would have FFmpeg
/// open any other file of the computer.
const FORMATS: &str = "matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,avi,mpegts,mpeg,mpegvideo,asf,flv,\
live_flv,rm,ogg,mxf,nut,ivf,dv,wtv,gxf,nsv,vob,h264,hevc,m4v,av1,obu,vvc,vc1,mjpeg,rawvideo,\
mp3,aac,ac3,eac3,ac4,truehd,mlp,dts,dtshd,flac,wav,w64,aiff,caf,ape,wv,tta,tak,dsf,iff,\
amr,au,xwma,loas,iamf,opus,spdif";

/// `file:<path>`: the input can only be a local file, whatever its name.
fn file_url(path: &Path) -> OsString {
    let mut url = OsString::from("file:");
    url.push(path.as_os_str());
    url
}

/// Arguments of one FFmpeg run of a session.
pub struct Run<'a> {
    /// The media file (canonical, inside its library root).
    pub input: &'a Path,
    /// What to make (never direct play).
    pub decision: &'a Decision,
    /// Software encoder (used when `video` has no hardware).
    pub encoder: Encoder,
    /// Hardware, tone mapping (SRV-009, [`super::hwaccel`]).
    pub video: &'a VideoSetup,
    /// Size of the source picture (0 when unknown).
    pub source_size: (u32, u32),
    /// First segment of this run.
    pub start_segment: u32,
    /// Where that segment starts on the file's timeline, ms.
    pub start_ms: u64,
    /// Sample entry of copied video (`hvc1`, `dvh1`); `None`: FFmpeg's.
    pub video_tag: Option<VideoTag>,
    /// Keep the Dolby Vision configuration of copied video (`dvcC`/`dvvC`
    /// in the init segment: FFmpeg writes it only with `-strict
    /// unofficial`).
    pub dolby_vision: bool,
    /// Session directory: segments, init segment, FFmpeg's own playlist.
    pub dir: &'a Path,
    /// Run number within the session (names the init segment).
    pub generation: u64,
    /// Subtitle stream whose text goes to [`cues_name`] (SRV-031).
    pub subtitle: Option<u32>,
    /// Subtitle stream whose pictures are drawn into re-encoded video.
    pub picture: Option<u32>,
}

/// Sample entry of copied HEVC video. Apple players open HEVC in HLS only
/// as `hvc1` (parameter sets in the sample entry); Dolby Vision profile 5
/// has no HDR10 base and must be `dvh1`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VideoTag {
    Hvc1,
    Dvh1,
}

impl VideoTag {
    /// The tag for copied video of `codec` with Dolby Vision `profile`.
    #[must_use]
    pub fn of(codec: &str, dovi_profile: Option<u8>) -> Option<Self> {
        match (codec, dovi_profile) {
            ("hevc", Some(5)) => Some(Self::Dvh1),
            ("hevc", _) => Some(Self::Hvc1),
            _ => None,
        }
    }

    fn name(self) -> &'static str {
        match self {
            Self::Hvc1 => "hvc1",
            Self::Dvh1 => "dvh1",
        }
    }
}

/// HLS segment length FFmpeg is given when it copies the video: shorter
/// than any GOP, so it cuts a fragment on every keyframe and the server
/// joins them into the playlist's segments ([`super::hls::Timeline`]).
const FRAGMENT_SECS: &str = "0.1";

/// Forced keyframes: one every [`SEGMENT_SECS`] from the first frame.
const KEYFRAMES: &str = "expr:gte(t,n_forced*4)";
const _: () = assert!(SEGMENT_SECS == 4, "KEYFRAMES repeats SEGMENT_SECS");

/// A whole number of milliseconds as FFmpeg seconds (`12.345`).
pub(super) fn seconds(ms: u64) -> String {
    format!("{}.{:03}", ms / 1000, ms % 1000)
}

fn lit(args: &mut Vec<OsString>, list: &[&'static str]) {
    args.extend(list.iter().map(OsString::from));
}

/// The FFmpeg command line of `run` (without the program).
#[must_use]
pub fn transcode(run: &Run<'_>) -> Vec<OsString> {
    let start_ms = run.start_ms;
    let copy = run.decision.video == Some(VideoPlan::Copy);
    let mut a = Vec::with_capacity(64);
    lit(
        &mut a,
        &["-hide_banner", "-nostdin", "-nostats", "-loglevel", "error"],
    );
    // Copied video starts on a keyframe at or before the seek point;
    // re-encoded audio starts there too (not exactly at `-ss`), so the
    // first fragment has audio and every stream of it lines up.
    if copy {
        lit(&mut a, &["-noaccurate_seek"]);
    } else if run.decision.video.is_some() {
        a.extend(run.video.input_args());
    }
    // Seek before the input (fast, then exact), keep the file's timeline
    // so every run writes the same timestamps for the same segment.
    if start_ms > 0 {
        a.push("-ss".into());
        a.push(seconds(start_ms).into());
    }
    lit(
        &mut a,
        &[
            "-format_whitelist",
            FORMATS,
            "-copyts",
            "-start_at_zero",
            "-i",
        ],
    );
    a.push(file_url(run.input));
    let picture = run
        .picture
        .filter(|_| matches!(run.decision.video, Some(VideoPlan::H264 { .. })));
    // The pictures around the start, read once more on their own.
    let pictures_until_ms = picture.filter(|_| start_ms > 0).map(|_| {
        let from_ms = start_ms.saturating_sub(CUES_BEFORE_MS);
        let until_ms = start_ms + PICTURES_AFTER_MS;
        if from_ms > 0 {
            a.push("-ss".into());
            a.push(seconds(from_ms).into());
        }
        a.push("-t".into());
        a.push(seconds(until_ms - from_ms).into());
        lit(
            &mut a,
            &[
                "-vn",
                "-an",
                "-format_whitelist",
                FORMATS,
                "-copyts",
                "-start_at_zero",
                "-i",
            ],
        );
        a.push(file_url(run.input));
        until_ms
    });
    if picture.is_some() {
        lit(&mut a, &["-map", "[v]"]);
    } else if run.decision.video.is_some() {
        lit(&mut a, &["-map", "0:v:0"]);
    }
    if let Some(audio) = run.decision.audio {
        a.push("-map".into());
        a.push(format!("0:a:{}", audio.stream()).into());
    }
    lit(
        &mut a,
        &[
            "-map_metadata",
            "-1",
            "-map_chapters",
            "-1",
            "-sn",
            "-dn",
            "-avoid_negative_ts",
            "disabled",
            "-max_muxing_queue_size",
            "2048",
        ],
    );
    match run.decision.video {
        Some(VideoPlan::Copy) => {
            lit(&mut a, &["-c:v", "copy"]);
            if let Some(tag) = run.video_tag {
                lit(&mut a, &["-tag:v", tag.name()]);
            }
            if run.dolby_vision {
                lit(&mut a, &["-strict", "unofficial"]);
            }
        }
        Some(VideoPlan::H264 {
            height,
            bitrate_kbps,
        }) => {
            let (w, h) = run.source_size;
            let w = hwaccel::scaled_width(w, h, height);
            if let Some(n) = picture {
                a.push("-filter_complex".into());
                a.push(
                    run.video
                        .filter_with_pictures(w, height, n, pictures_until_ms)
                        .into(),
                );
            } else {
                a.push("-vf".into());
                a.push(run.video.filter(w, height).into());
            }
            a.extend(run.video.encoder_args(run.encoder));
            a.push("-b:v".into());
            a.push(format!("{bitrate_kbps}k").into());
            a.push("-maxrate".into());
            a.push(format!("{bitrate_kbps}k").into());
            a.push("-bufsize".into());
            a.push(format!("{}k", bitrate_kbps.saturating_mul(2)).into());
            // A keyframe on every segment boundary. `t` counts from the
            // first frame of the run, which is the start of its first
            // segment, so the boundaries are those of the file's timeline
            // and segments of different runs line up.
            lit(&mut a, &["-force_key_frames:v", KEYFRAMES]);
        }
        None => {}
    }
    match run.decision.audio {
        Some(AudioPlan::Copy { .. }) => lit(&mut a, &["-c:a", "copy"]),
        Some(AudioPlan::Aac {
            channels,
            bitrate_kbps,
            ..
        }) => {
            lit(&mut a, &["-c:a", "aac", "-ac"]);
            a.push(channels.to_string().into());
            a.push("-b:a".into());
            a.push(format!("{bitrate_kbps}k").into());
        }
        Some(AudioPlan::Eac3 {
            channels,
            bitrate_kbps,
            ..
        }) => {
            lit(&mut a, &["-c:a", "eac3", "-ac"]);
            a.push(channels.to_string().into());
            a.push("-b:a".into());
            a.push(format!("{bitrate_kbps}k").into());
        }
        None => {}
    }
    // Bit-exact headers: every run writes the same init segment.
    lit(&mut a, &["-fflags", "+bitexact", "-f", "hls", "-hls_time"]);
    if copy {
        a.push(FRAGMENT_SECS.into());
    } else {
        a.push(SEGMENT_SECS.to_string().into());
    }
    lit(
        &mut a,
        &[
            "-hls_list_size",
            "0",
            "-hls_segment_type",
            "fmp4",
            "-hls_flags",
            "temp_file",
            // Fragments keep the file's timestamps (`tfdt`) instead of
            // starting each run at zero.
            "-hls_segment_options",
            "movflags=+frag_discont",
            "-hls_fmp4_init_filename",
        ],
    );
    a.push(format!("init-{}.mp4", run.generation).into());
    a.push("-start_number".into());
    if copy {
        // Fragments of this run, numbered from 0; joined into `<n>.m4s`.
        a.push("0".into());
        a.push("-hls_segment_filename".into());
        a.push(
            run.dir
                .join(fragment_pattern(run.generation))
                .into_os_string(),
        );
    } else {
        a.push(run.start_segment.to_string().into());
        a.push("-hls_segment_filename".into());
        a.push(run.dir.join("%d.m4s").into_os_string());
    }
    a.push(
        run.dir
            .join(format!("ffmpeg-{}.m3u8", run.generation))
            .into_os_string(),
    );
    if let Some(n) = run.subtitle {
        // A second file of the same run.
        cues_output(&mut a, n, run.dir.join(cues_name(run.generation)));
    }
    a
}

/// How far before a run its subtitles are read, ms: hardly a line stays on
/// the screen longer.
const CUES_BEFORE_MS: u64 = 15_000;
/// How far into a run a line that began before it can last, ms.
const PICTURES_AFTER_MS: u64 = 10_000;

/// The FFmpeg command line that reads the subtitles just before `run`: a
/// line that began there is still on the screen where the run starts, and
/// the run itself never sees it. `None`: nothing to read.
#[must_use]
pub fn cues_before(run: &Run<'_>) -> Option<Vec<OsString>> {
    let n = run.subtitle?;
    let start_ms = run.start_ms.checked_sub(1)?;
    let from_ms = start_ms.saturating_sub(CUES_BEFORE_MS);
    let mut a = Vec::with_capacity(32);
    lit(
        &mut a,
        &["-hide_banner", "-nostdin", "-nostats", "-loglevel", "error"],
    );
    if from_ms > 0 {
        a.push("-ss".into());
        a.push(seconds(from_ms).into());
    }
    a.push("-t".into());
    a.push(seconds(start_ms - from_ms).into());
    lit(
        &mut a,
        &[
            "-format_whitelist",
            FORMATS,
            "-copyts",
            "-start_at_zero",
            "-i",
        ],
    );
    a.push(file_url(run.input));
    cues_output(&mut a, n, run.dir.join(cues_before_name(run.generation)));
    Some(a)
}

/// Writes the text of subtitle stream `n` to `file` as it is read, not when
/// a buffer is full.
fn cues_output(a: &mut Vec<OsString>, n: u32, file: PathBuf) {
    a.push("-map".into());
    a.push(format!("0:s:{n}").into());
    lit(
        a,
        &[
            "-map_metadata",
            "-1",
            "-map_chapters",
            "-1",
            "-c:s",
            "webvtt",
            "-flush_packets",
            "1",
            "-f",
            "webvtt",
        ],
    );
    a.push(file.into_os_string());
}

fn cues_before_name(generation: u64) -> String {
    format!("subs-before-{generation}.vtt")
}

/// File name of the subtitles run `generation` writes.
#[must_use]
pub fn cues_name(generation: u64) -> String {
    format!("subs-{generation}.vtt")
}

/// File name pattern of the fragments of copy run `generation`.
fn fragment_pattern(generation: u64) -> String {
    format!("f{generation}-%d.m4s")
}

/// File name of fragment `n` of copy run `generation`.
#[must_use]
pub fn fragment_name(generation: u64, n: u32) -> String {
    format!("f{generation}-{n}.m4s")
}

/// Arguments of an optimized copy for download (SRV-012): one MP4 file
/// with H.264 video and AAC audio, written from the start to the end.
pub struct Optimize<'a> {
    /// The media file (canonical, inside its library root).
    pub input: &'a Path,
    /// `None`: no video (music).
    pub video: Option<VideoPlan>,
    /// `None`: no audio.
    pub audio: Option<AudioPlan>,
    pub encoder: Encoder,
    /// The file to write (in the server's data directory).
    pub output: &'a Path,
}

/// The FFmpeg command line of an optimized copy (without the program).
/// Progress goes to stdout as `key=value` lines (`-progress pipe:1`).
#[must_use]
pub fn optimize(run: &Optimize<'_>) -> Vec<OsString> {
    let mut a = Vec::with_capacity(48);
    lit(
        &mut a,
        &[
            "-hide_banner",
            "-nostdin",
            "-nostats",
            "-loglevel",
            "error",
            "-progress",
            "pipe:1",
            "-format_whitelist",
            FORMATS,
            "-i",
        ],
    );
    a.push(file_url(run.input));
    if run.video.is_some() {
        lit(&mut a, &["-map", "0:v:0"]);
    }
    if let Some(audio) = run.audio {
        a.push("-map".into());
        a.push(format!("0:a:{}", audio.stream()).into());
    }
    lit(
        &mut a,
        &[
            "-map_metadata",
            "-1",
            "-map_chapters",
            "-1",
            "-sn",
            "-dn",
            "-max_muxing_queue_size",
            "2048",
        ],
    );
    match run.video {
        Some(VideoPlan::Copy) => lit(&mut a, &["-c:v", "copy"]),
        Some(VideoPlan::H264 {
            height,
            bitrate_kbps,
        }) => {
            a.push("-vf".into());
            a.push(format!("scale=-2:{height}:flags=bicubic,format=yuv420p").into());
            match run.encoder {
                Encoder::OpenH264 => {
                    lit(&mut a, &["-c:v", "libopenh264", "-allow_skip_frames", "0"]);
                }
                Encoder::X264 => lit(&mut a, &["-c:v", "libx264", "-preset", "veryfast"]),
            }
            a.push("-b:v".into());
            a.push(format!("{bitrate_kbps}k").into());
            a.push("-maxrate".into());
            a.push(format!("{bitrate_kbps}k").into());
            a.push("-bufsize".into());
            a.push(format!("{}k", bitrate_kbps.saturating_mul(2)).into());
        }
        None => {}
    }
    match run.audio {
        Some(AudioPlan::Copy { .. }) => lit(&mut a, &["-c:a", "copy"]),
        Some(AudioPlan::Aac {
            channels,
            bitrate_kbps,
            ..
        }) => {
            lit(&mut a, &["-c:a", "aac", "-ac"]);
            a.push(channels.to_string().into());
            a.push("-b:a".into());
            a.push(format!("{bitrate_kbps}k").into());
        }
        Some(AudioPlan::Eac3 {
            channels,
            bitrate_kbps,
            ..
        }) => {
            lit(&mut a, &["-c:a", "eac3", "-ac"]);
            a.push(channels.to_string().into());
            a.push("-b:a".into());
            a.push(format!("{bitrate_kbps}k").into());
        }
        None => {}
    }
    // The index in front: a player opens the file before it has all of it.
    lit(&mut a, &["-movflags", "+faststart", "-f", "mp4", "-y"]);
    a.push(file_url(run.output));
    a
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transcode::decide::Method;
    use proptest::prelude::*;
    use std::path::PathBuf;

    /// Every literal an FFmpeg command line may contain.
    const ALLOWED: &[&str] = &[
        "-filter_complex",
        "[v]",
        "-vn",
        "-an",
        "-hide_banner",
        "-nostdin",
        "-nostats",
        "-loglevel",
        "error",
        "-ss",
        "-format_whitelist",
        super::FORMATS,
        "-copyts",
        "-start_at_zero",
        "-i",
        "-map",
        "0:v:0",
        "-map_metadata",
        "-1",
        "-map_chapters",
        "-sn",
        "-dn",
        "-avoid_negative_ts",
        "disabled",
        "-max_muxing_queue_size",
        "2048",
        "-c:v",
        "copy",
        "-vf",
        "libopenh264",
        "-allow_skip_frames",
        "0",
        "libx264",
        "-preset",
        "veryfast",
        "-sc_threshold",
        "-b:v",
        "-maxrate",
        "-bufsize",
        "-force_key_frames:v",
        "expr:gte(t,n_forced*4)",
        "-fflags",
        "+bitexact",
        "-hls_segment_options",
        "movflags=+frag_discont",
        "-c:a",
        "aac",
        "-ac",
        "-b:a",
        "-f",
        "hls",
        "-hls_time",
        "-hls_list_size",
        "-hls_segment_type",
        "fmp4",
        "-hls_flags",
        "temp_file",
        "-hls_fmp4_init_filename",
        "-start_number",
        "-hls_segment_filename",
        // SRV-010: remux and E-AC-3.
        "-noaccurate_seek",
        "-tag:v",
        "hvc1",
        "dvh1",
        "-strict",
        "unofficial",
        "eac3",
        "-select_streams",
        "v:0",
        "-show_entries",
        "packet=pts_time,flags",
        "-of",
        "csv=p=0",
        "-v",
        // Optimized copies (SRV-012).
        "-progress",
        "pipe:1",
        "-movflags",
        "+faststart",
        "mp4",
        "-y",
        // Hardware and tone mapping (SRV-009).
        "-hwaccel",
        "-hwaccel_device",
        "-hwaccel_output_format",
        "-init_hw_device",
        "-filter_hw_device",
        "vaapi",
        "qsv",
        "cuda",
        "videotoolbox",
        "d3d11va",
        "hw",
        "qsv=hw@va",
        "opencl=ocl",
        "ocl",
        "h264_nvenc",
        "h264_qsv",
        "h264_vaapi",
        "h264_videotoolbox",
        "h264_amf",
        "h264_rkmpp",
        "h264_v4l2m2m",
        "p4",
        "-forced-idr",
        "-forced_idr",
        "-color_primaries",
        "-color_trc",
        "-colorspace",
        "bt709",
        "-c:s",
        "webvtt",
        "-flush_packets",
        "-t",
    ];

    /// Filters a chain may hold, with the options each may set and their
    /// literal values (numbers are always allowed as values).
    const FILTERS: &[(&str, &[&str], &[&str])] = &[
        ("scale", &["flags"], &["-2", "bicubic"]),
        ("format", &[], &["yuv420p", "nv12", "p010le", "gbrpf32le"]),
        ("hwupload", &["extra_hw_frames"], &[]),
        ("hwdownload", &[], &[]),
        ("scale_vaapi", &["w", "h", "format"], &["nv12"]),
        (
            "tonemap_vaapi",
            &["format", "t", "m", "p"],
            &["nv12", "bt709"],
        ),
        ("vpp_qsv", &["w", "h", "format", "tonemap"], &["nv12"]),
        (
            "tonemap_opencl",
            &["tonemap", "t", "m", "p", "format"],
            &["hable", "bt709", "nv12"],
        ),
        (
            "zscale",
            &["w", "h", "filter", "t", "npl", "p", "m", "r"],
            &["bicubic", "linear", "bt709", "tv"],
        ),
        ("tonemap", &["tonemap", "desat"], &["hable"]),
    ];

    /// A filter chain made only of [`FILTERS`] and numbers.
    fn filter_chain(arg: &str) -> bool {
        let num = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit() || b == b'.');
        arg.split(',').all(|f| {
            let (name, opts) = f.split_once('=').unwrap_or((f, ""));
            let Some((_, keys, values)) = FILTERS.iter().find(|(n, _, _)| *n == name) else {
                return false;
            };
            opts.is_empty()
                || opts.split(':').enumerate().all(|(i, o)| {
                    let (k, v) = match o.split_once('=') {
                        Some((k, v)) => (Some(k), v),
                        // Positional (`scale=-2:720`, `format=nv12`).
                        None if i < 2 => (None, o),
                        None => return false,
                    };
                    k.is_none_or(|k| keys.contains(&k)) && (num(v) || values.contains(&v))
                })
        })
    }

    /// The graph that draws subtitles: the filter chain of the film between
    /// its labels, then only these shapes, `#` for a number.
    fn drawing(arg: &str) -> bool {
        const OVER: &str = "overlay=(W-w)/#:(H-h)/#:format=yuv#";
        const FIT: &str = "scale=#:#:force_original_aspect_ratio=decrease:flags=bilinear";
        let Some((film, rest)) = arg
            .strip_prefix("[0:v:0]")
            .and_then(|a| a.split_once("[film];"))
        else {
            return false;
        };
        let mut shape = String::new();
        for c in rest.chars() {
            let number = c.is_ascii_digit() || (c == '.' && shape.ends_with('#'));
            if !number {
                shape.push(c);
            } else if !shape.ends_with('#') {
                shape.push('#');
            }
        }
        let subs =
            format!("[#:s:#]select='isnan(prev_selected_t)+gte(t-prev_selected_t,#)',{FIT}[subs];");
        let Some(rest) = shape.strip_prefix(&subs) else {
            return false;
        };
        let ends = [
            ",format=yuv#p[v]",
            ",format=nv#,hwupload[v]",
            ",format=nv#,hwupload=extra_hw_frames=#[v]",
        ];
        let over = [
            format!("[film][subs]{OVER}:shortest=#"),
            format!(
                "[#:s:#]{FIT}[first];\
                 [film][first]{OVER}:eof_action=pass:enable='lt(t,#)'[begun];\
                 [begun][subs]{OVER}:shortest=#:enable='gte(t,#)'"
            ),
        ];
        filter_chain(film)
            && over
                .iter()
                .any(|o| rest.strip_prefix(o).is_some_and(|e| ends.contains(&e)))
    }

    /// The rule of the module: a literal, a number, a value made of
    /// numbers in a fixed shape, or one of the server's paths.
    fn allowed(arg: &str, input: &str, dir: &str) -> bool {
        let num = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit() || b == b'.');
        if ALLOWED.contains(&arg) || num(arg) {
            return true;
        }
        if arg == format!("file:{input}") || arg == format!("{dir}/%d.m4s") {
            return true;
        }
        // The render node is the server's own path.
        if [
            DEVICE,
            &format!("vaapi=hw:{DEVICE}"),
            &format!("vaapi=va:{DEVICE}"),
        ]
        .contains(&arg)
            || filter_chain(arg)
            || drawing(arg)
        {
            return true;
        }
        let shapes: [(&str, &str); 8] = [
            ("0:a:", ""),
            ("0:s:", ""),
            (&format!("{dir}/subs-"), ".vtt"),
            (&format!("{dir}/subs-before-"), ".vtt"),
            ("init-", ".mp4"),
            (&format!("{dir}/ffmpeg-"), ".m3u8"),
            ("", "k"),
            (&format!("{dir}/f"), "-%d.m4s"),
        ];
        shapes.iter().any(|(pre, post)| {
            arg.strip_prefix(pre)
                .and_then(|r| r.strip_suffix(post))
                .is_some_and(num)
        })
    }

    fn decision(video: Option<VideoPlan>, audio: Option<AudioPlan>) -> Decision {
        Decision {
            method: Method::Transcode,
            reasons: Vec::new(),
            video,
            audio,
        }
    }

    fn strings(args: &[OsString]) -> Vec<String> {
        args.iter()
            .map(|a| a.to_string_lossy().into_owned())
            .collect()
    }

    #[test]
    fn a_transcode_from_the_middle() {
        let d = decision(
            Some(VideoPlan::H264 {
                height: 1080,
                bitrate_kbps: 8000,
            }),
            Some(AudioPlan::Aac {
                stream: 1,
                channels: 6,
                bitrate_kbps: 384,
            }),
        );
        let args = strings(&transcode(&Run {
            input: Path::new("/media/Movies/-rf; rm -rf ~ $(x).mkv"),
            decision: &d,
            encoder: Encoder::OpenH264,
            video: &VideoSetup::default(),
            source_size: (1920, 1080),
            start_segment: 150,
            start_ms: 600_000,
            video_tag: None,
            dolby_vision: false,
            dir: Path::new("/data/cache/transcode/7"),
            generation: 3,
            subtitle: None,
            picture: None,
        }));
        let line = args.join(" ");
        assert!(line.contains(&format!(
            "-ss 600.000 -format_whitelist {FORMATS} -copyts -start_at_zero \
             -i file:/media/Movies/-rf; rm -rf ~ $(x).mkv"
        )));
        assert!(line.contains("-map 0:v:0 -map 0:a:1"));
        assert!(line.contains("-vf scale=-2:1080:flags=bicubic,format=yuv420p -c:v libopenh264"));
        assert!(line.contains("-force_key_frames:v expr:gte(t,n_forced*4)"));
        assert!(line.contains("-hls_segment_options movflags=+frag_discont"));
        assert!(line.contains("-c:a aac -ac 6 -b:a 384k"));
        assert!(line.contains("-hls_fmp4_init_filename init-3.mp4 -start_number 150"));
        assert!(
            line.ends_with("/data/cache/transcode/7/%d.m4s /data/cache/transcode/7/ffmpeg-3.m3u8")
        );
        // The input path is one argument, after `-i`, behind `file:`.
        let i = args.iter().position(|a| a == "-i").unwrap();
        assert!(args[i + 1].starts_with("file:/"));
        for a in &args {
            assert!(
                allowed(
                    a,
                    "/media/Movies/-rf; rm -rf ~ $(x).mkv",
                    "/data/cache/transcode/7"
                ),
                "{a}"
            );
        }
        // From the start: no seek.
        let args = strings(&transcode(&Run {
            input: Path::new("/m/a.mkv"),
            decision: &d,
            encoder: Encoder::X264,
            video: &VideoSetup::default(),
            source_size: (0, 0),
            start_segment: 0,
            start_ms: 0,
            video_tag: None,
            dolby_vision: false,
            dir: Path::new("/d"),
            generation: 0,
            subtitle: None,
            picture: None,
        }));
        assert!(!args.contains(&"-ss".to_owned()));
        assert!(args.join(" ").contains("-c:v libx264 -preset veryfast"));
        assert!(!args.contains(&"-noaccurate_seek".to_owned()));
    }

    #[test]
    fn a_remux_copies_the_video_and_cuts_on_every_keyframe() {
        let d = decision(
            Some(VideoPlan::Copy),
            Some(AudioPlan::Eac3 {
                stream: 0,
                channels: 6,
                bitrate_kbps: 640,
            }),
        );
        let args = strings(&transcode(&Run {
            input: Path::new("/m/film.mkv"),
            decision: &d,
            encoder: Encoder::OpenH264,
            video: &VideoSetup::default(),
            source_size: (3840, 2160),
            start_segment: 12,
            start_ms: 56_667,
            video_tag: VideoTag::of("hevc", Some(8)),
            dolby_vision: true,
            dir: Path::new("/t/2"),
            generation: 4,
            subtitle: None,
            picture: None,
        }));
        let line = args.join(" ");
        assert!(
            line.contains("-noaccurate_seek -ss 56.667 -format_whitelist")
                && line.contains("-copyts -start_at_zero -i file:/m/film.mkv")
        );
        assert!(
            line.contains("-c:v copy -tag:v hvc1 -strict unofficial -c:a eac3 -ac 6 -b:a 640k")
        );
        assert!(line.contains("-hls_time 0.1 "));
        assert!(
            line.contains(
                "-start_number 0 -hls_segment_filename /t/2/f4-%d.m4s /t/2/ffmpeg-4.m3u8"
            )
        );
        assert!(!line.contains("-force_key_frames"));
        for a in &args {
            assert!(allowed(a, "/m/film.mkv", "/t/2"), "{a}");
        }
        assert_eq!(fragment_name(4, 17), "f4-17.m4s");
        assert_eq!(VideoTag::of("hevc", Some(5)), Some(VideoTag::Dvh1));
        assert_eq!(VideoTag::of("hevc", None), Some(VideoTag::Hvc1));
        assert_eq!(VideoTag::of("h264", Some(9)), None);
        let kf = strings(&keyframes(Path::new("/m/a|b.mkv")));
        assert_eq!(kf.last().unwrap(), "file:/m/a|b.mkv");
        for a in &kf[..kf.len() - 1] {
            assert!(allowed(a, "", ""), "{a}");
        }
    }

    #[test]
    fn probe_reads_only_a_local_file() {
        let args = strings(&probe(Path::new("/m/concat:a|b.mkv")));
        assert_eq!(args.last().unwrap(), "file:/m/concat:a|b.mkv");
        assert_eq!(args.len(), 10);
        // SRV-028: no format that names other files.
        for args in [args, strings(&keyframes(Path::new("/m/a.mkv")))] {
            let i = args.iter().position(|a| a == "-format_whitelist").unwrap();
            let formats: Vec<&str> = args[i + 1].split(',').collect();
            for bad in [
                "hls", "concat", "concatf", "dash", "imf", "image2", "lavfi", "",
            ] {
                assert!(!formats.contains(&bad), "{bad}");
            }
        }
    }

    #[test]
    fn pictures_are_drawn_into_the_video() {
        let d = decision(
            Some(VideoPlan::H264 {
                height: 720,
                bitrate_kbps: 4000,
            }),
            None,
        );
        let setup = VideoSetup::default();
        let line = |start_ms: u64, picture: Option<u32>| {
            strings(&transcode(&Run {
                input: Path::new("/m/a.mkv"),
                decision: &d,
                encoder: Encoder::OpenH264,
                video: &setup,
                source_size: (1920, 800),
                start_segment: 0,
                start_ms,
                video_tag: None,
                dolby_vision: false,
                dir: Path::new("/srv/t/1"),
                generation: 0,
                subtitle: None,
                picture,
            }))
            .join(" ")
        };
        let start = line(0, Some(2));
        assert_eq!(start.matches("-i file:/m/a.mkv").count(), 1, "{start}");
        assert!(start.contains("-map [v] "), "{start}");
        assert!(start.contains("[0:s:2]select="), "{start}");
        assert!(!start.contains("-vf "), "{start}");
        // From the middle: the line on the screen there began earlier.
        let middle = line(60_000, Some(2));
        assert!(
            middle.contains(&format!(
                "-ss 45.000 -t 25.000 -vn -an -format_whitelist {FORMATS} -copyts \
                 -start_at_zero -i file:/m/a.mkv"
            )),
            "{middle}"
        );
        assert!(middle.contains("enable='lt(t,70.000)'"), "{middle}");
        assert!(middle.contains("enable='gte(t,70.000)'"), "{middle}");
        assert!(line(60_000, None).contains("-map 0:v:0 "));
    }

    #[test]
    fn encoders_are_found_in_the_list() {
        let list = " V....D libopenh264          OpenH264 H.264\n V....D h264_vaapi  H.264\n";
        assert_eq!(Encoder::detect(list), Some(Encoder::OpenH264));
        assert_eq!(
            Encoder::detect(" V..... libx264  x264\n"),
            Some(Encoder::X264)
        );
        assert_eq!(Encoder::detect(" A....D aac  AAC\n"), None);
    }

    /// Render node in the tests.
    const DEVICE: &str = "/dev/dri/renderD128";

    fn setup() -> impl Strategy<Value = VideoSetup> {
        use crate::transcode::hwaccel::{Hw, HwKind, Tonemap};
        let kind = prop_oneof![
            Just(None),
            proptest::sample::select(HwKind::ALL.to_vec()).prop_map(Some),
        ];
        let tonemap = prop_oneof![
            Just(None),
            Just(Some(Tonemap::Vaapi)),
            Just(Some(Tonemap::Qsv)),
            Just(Some(Tonemap::Opencl)),
            Just(Some(Tonemap::Zscale)),
        ];
        (kind, any::<bool>(), tonemap).prop_map(|(kind, hw_decode, tonemap)| VideoSetup {
            hw: kind.map(|kind| Hw {
                kind,
                device: kind.needs_device().then(|| PathBuf::from(DEVICE)),
            }),
            hw_decode,
            tonemap,
        })
    }

    fn video() -> impl Strategy<Value = Option<VideoPlan>> {
        prop_oneof![
            Just(None),
            Just(Some(VideoPlan::Copy)),
            (2u32..5000, 1u32..200_000).prop_map(|(height, bitrate_kbps)| Some(VideoPlan::H264 {
                height,
                bitrate_kbps
            })),
        ]
    }

    fn audio() -> impl Strategy<Value = Option<AudioPlan>> {
        prop_oneof![
            Just(None),
            (0u32..64).prop_map(|stream| Some(AudioPlan::Copy { stream })),
            (0u32..64, 1u32..9, 1u32..2000).prop_map(|(stream, channels, bitrate_kbps)| Some(
                AudioPlan::Aac {
                    stream,
                    channels,
                    bitrate_kbps
                }
            )),
            (0u32..64, 1u32..9, 1u32..2000).prop_map(|(stream, channels, bitrate_kbps)| Some(
                AudioPlan::Eac3 {
                    stream,
                    channels,
                    bitrate_kbps
                }
            )),
        ]
    }

    proptest! {
        #[test]
        fn every_argument_is_whitelisted(
            v in video(),
            au in audio(),
            start in 0u32..100_000,
            start_ms in 0u64..100_000_000,
            generation in 0u64..1000,
            x264 in any::<bool>(),
            tag in prop_oneof![Just(None), Just(Some(VideoTag::Hvc1)), Just(Some(VideoTag::Dvh1))],
            dolby_vision in any::<bool>(),
            name in "[^\0/]{1,40}",
            setup in setup(),
            size in (0u32..10_000, 0u32..10_000),
            subtitle in proptest::option::of(0u32..64),
            picture in proptest::option::of(0u32..64),
        ) {
            let input = format!("/media/{name}");
            let d = decision(v, au);
            let run = Run {
                input: Path::new(&input),
                decision: &d,
                encoder: if x264 { Encoder::X264 } else { Encoder::OpenH264 },
                video: &setup,
                source_size: size,
                start_segment: start,
                start_ms,
                video_tag: tag,
                dolby_vision,
                dir: Path::new("/srv/t/1"),
                generation,
                subtitle,
                picture,
            };
            for a in strings(&cues_before(&run).unwrap_or_default()) {
                prop_assert!(allowed(&a, &input, "/srv/t/1"), "{}", a);
            }
            let args = transcode(&run);
            for a in strings(&args) {
                prop_assert!(allowed(&a, &input, "/srv/t/1"), "{}", a);
            }
            // The file name is always one argument: once more for the
            // pictures around the start.
            let file = format!("file:{input}");
            let drawn = picture.is_some() && matches!(v, Some(VideoPlan::H264 { .. }));
            let times = if drawn && start_ms > 0 { 2 } else { 1 };
            prop_assert_eq!(args.iter().filter(|a| a.to_string_lossy() == file).count(), times);
        }
    }

    #[test]
    fn an_optimized_copy() {
        let args = strings(&optimize(&Optimize {
            input: Path::new("/media/Movies/a $(b).mkv"),
            video: Some(VideoPlan::H264 {
                height: 720,
                bitrate_kbps: 3800,
            }),
            audio: Some(AudioPlan::Aac {
                stream: 1,
                channels: 2,
                bitrate_kbps: 192,
            }),
            encoder: Encoder::OpenH264,
            output: Path::new("/data/optimized/7-4000.mp4.part"),
        }));
        let line = args.join(" ");
        assert!(line.contains(&format!(
            "-progress pipe:1 -format_whitelist {FORMATS} -i file:/media/Movies/a $(b).mkv"
        )));
        assert!(line.contains("-map 0:v:0 -map 0:a:1"));
        assert!(line.contains("-vf scale=-2:720:flags=bicubic,format=yuv420p -c:v libopenh264"));
        assert!(line.contains("-b:v 3800k -maxrate 3800k -bufsize 7600k"));
        assert!(line.contains("-c:a aac -ac 2 -b:a 192k"));
        assert!(
            line.ends_with("-movflags +faststart -f mp4 -y file:/data/optimized/7-4000.mp4.part")
        );
        for a in &args {
            assert!(
                allowed(a, "/media/Movies/a $(b).mkv", "/data/optimized")
                    || a == "file:/data/optimized/7-4000.mp4.part",
                "{a}"
            );
        }
    }

    proptest! {
        #[test]
        fn every_optimize_argument_is_whitelisted(
            v in video(),
            au in audio(),
            x264 in any::<bool>(),
            name in "[^\0/]{1,40}",
        ) {
            let input = format!("/media/{name}");
            let args = optimize(&Optimize {
                input: Path::new(&input),
                video: v,
                audio: au,
                encoder: if x264 { Encoder::X264 } else { Encoder::OpenH264 },
                output: Path::new("/srv/o/1-4000.mp4.part"),
            });
            for a in strings(&args) {
                prop_assert!(
                    allowed(&a, &input, "/srv/o") || a == "file:/srv/o/1-4000.mp4.part",
                    "{}",
                    a
                );
            }
            let file = format!("file:{input}");
            prop_assert_eq!(args.iter().filter(|a| a.to_string_lossy() == file).count(), 1);
        }
    }
}
