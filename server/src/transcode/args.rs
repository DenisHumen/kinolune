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
use std::path::Path;

use super::decide::{AudioPlan, Decision, VideoPlan};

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
    args.push(file_url(input));
    args
}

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
    pub encoder: Encoder,
    /// First segment of this run.
    pub start_segment: u32,
    /// Session directory: segments, init segment, FFmpeg's own playlist.
    pub dir: &'a Path,
    /// Run number within the session (names the init segment).
    pub generation: u64,
}

/// Forced keyframes: one every [`SEGMENT_SECS`] from the first frame.
const KEYFRAMES: &str = "expr:gte(t,n_forced*4)";
const _: () = assert!(SEGMENT_SECS == 4, "KEYFRAMES repeats SEGMENT_SECS");

/// A whole number of milliseconds as FFmpeg seconds (`12.345`).
fn seconds(ms: u64) -> String {
    format!("{}.{:03}", ms / 1000, ms % 1000)
}

fn lit(args: &mut Vec<OsString>, list: &[&'static str]) {
    args.extend(list.iter().map(OsString::from));
}

/// The FFmpeg command line of `run` (without the program).
#[must_use]
pub fn transcode(run: &Run<'_>) -> Vec<OsString> {
    let start_ms = u64::from(run.start_segment) * u64::from(SEGMENT_SECS) * 1000;
    let mut a = Vec::with_capacity(64);
    lit(
        &mut a,
        &["-hide_banner", "-nostdin", "-nostats", "-loglevel", "error"],
    );
    // Seek before the input (fast, then exact), keep the file's timeline
    // so every run writes the same timestamps for the same segment.
    if start_ms > 0 {
        a.push("-ss".into());
        a.push(seconds(start_ms).into());
    }
    lit(&mut a, &["-copyts", "-start_at_zero", "-i"]);
    a.push(file_url(run.input));
    if run.decision.video.is_some() {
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
        Some(VideoPlan::Copy) => lit(&mut a, &["-c:v", "copy"]),
        Some(VideoPlan::H264 {
            height,
            bitrate_kbps,
        }) => {
            a.push("-vf".into());
            a.push(format!("scale=-2:{height}:flags=bicubic,format=yuv420p").into());
            match run.encoder {
                Encoder::OpenH264 => {
                    lit(&mut a, &["-c:v", "libopenh264", "-allow_skip_frames", "0"])
                }
                Encoder::X264 => lit(
                    &mut a,
                    &[
                        "-c:v",
                        "libx264",
                        "-preset",
                        "veryfast",
                        "-sc_threshold",
                        "0",
                    ],
                ),
            }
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
        None => {}
    }
    // Bit-exact headers: every run writes the same init segment.
    lit(&mut a, &["-fflags", "+bitexact", "-f", "hls", "-hls_time"]);
    a.push(SEGMENT_SECS.to_string().into());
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
    a.push(run.start_segment.to_string().into());
    a.push("-hls_segment_filename".into());
    a.push(run.dir.join("%d.m4s").into_os_string());
    a.push(
        run.dir
            .join(format!("ffmpeg-{}.m3u8", run.generation))
            .into_os_string(),
    );
    a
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

    /// Every literal an FFmpeg command line may contain.
    const ALLOWED: &[&str] = &[
        "-hide_banner",
        "-nostdin",
        "-nostats",
        "-loglevel",
        "error",
        "-ss",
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
        // Optimized copies (SRV-012).
        "-progress",
        "pipe:1",
        "-movflags",
        "+faststart",
        "mp4",
        "-y",
    ];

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
        let shapes: [(&str, &str); 5] = [
            ("0:a:", ""),
            ("scale=-2:", ":flags=bicubic,format=yuv420p"),
            ("init-", ".mp4"),
            (&format!("{dir}/ffmpeg-"), ".m3u8"),
            ("", "k"),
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
            start_segment: 150,
            dir: Path::new("/data/cache/transcode/7"),
            generation: 3,
        }));
        let line = args.join(" ");
        assert!(line.contains(
            "-ss 600.000 -copyts -start_at_zero -i file:/media/Movies/-rf; rm -rf ~ $(x).mkv"
        ));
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
            start_segment: 0,
            dir: Path::new("/d"),
            generation: 0,
        }));
        assert!(!args.contains(&"-ss".to_owned()));
        assert!(args.join(" ").contains("-c:v libx264 -preset veryfast"));
    }

    #[test]
    fn probe_reads_only_a_local_file() {
        let args = strings(&probe(Path::new("/m/concat:a|b.mkv")));
        assert_eq!(args.last().unwrap(), "file:/m/concat:a|b.mkv");
        assert_eq!(args.len(), 8);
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
        ]
    }

    proptest! {
        #[test]
        fn every_argument_is_whitelisted(
            v in video(),
            au in audio(),
            start in 0u32..100_000,
            generation in 0u64..1000,
            x264 in any::<bool>(),
            name in "[^\0/]{1,40}",
        ) {
            let input = format!("/media/{name}");
            let d = decision(v, au);
            let args = transcode(&Run {
                input: Path::new(&input),
                decision: &d,
                encoder: if x264 { Encoder::X264 } else { Encoder::OpenH264 },
                start_segment: start,
                dir: Path::new("/srv/t/1"),
                generation,
            });
            for a in strings(&args) {
                prop_assert!(allowed(&a, &input, "/srv/t/1"), "{}", a);
            }
            // The file name is always exactly one argument.
            let file = format!("file:{input}");
            prop_assert_eq!(args.iter().filter(|a| a.to_string_lossy() == file).count(), 1);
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
        assert!(line.contains("-progress pipe:1 -i file:/media/Movies/a $(b).mkv"));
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
