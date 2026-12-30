// SPDX-License-Identifier: MPL-2.0
//! Hardware video encoding and HDR → SDR tone mapping (SRV-009, ADR-0214
//! «Аппаратный транскод и тон-маппинг на сервере»).
//!
//! - **Detection**: `ffmpeg -encoders`, `-filters` and `-hwaccels` say
//!   what the FFmpeg offers ([`Caps`]); a short **test run** of each method
//!   (a synthetic picture, ten frames, `-f null`) says what works on this
//!   machine. The first method that passes is used; none: the software
//!   encoder (libopenh264 in our LGPL build). The administrator sees every
//!   test run and can repeat it (`/api/v1/transcode/hwaccel`).
//! - **Methods** ([`HwKind`]), in the order `auto` tries them: NVENC
//!   (NVIDIA), QSV and VA-API (Intel, AMD on Linux), VideoToolbox (macOS),
//!   AMF (AMD on Windows), RKMPP and V4L2 (ARM boards). VA-API and QSV keep
//!   the frames on the GPU from the decoder to the encoder; the others
//!   decode on the GPU when FFmpeg can (frames come back to memory) and
//!   scale on the CPU.
//! - **Tone mapping** ([`Tonemap`]) of HDR (PQ, HLG) to SDR BT.709 when a
//!   transcode makes H.264 from it: on the GPU with VA-API
//!   (`tonemap_vaapi`) or QSV (`vpp_qsv`), else OpenCL (`tonemap_opencl`),
//!   else the CPU (`zscale` + `tonemap`, libzimg). Each is test-run with
//!   an HDR-tagged picture before it is used.
//! - **Fallback at run time**: a session that fails before its first
//!   segment drops the hardware decoder, then the hardware encoder
//!   ([`Level`]): a codec the GPU cannot decode still plays.
//!
//! Every argument is a literal, a number or a path the server chose (the
//! render node), like the rest of [`super::args`].

use std::ffi::OsString;
use std::fmt::Write as _;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::str::FromStr;

use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

/// A hardware encoding method.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum HwKind {
    /// NVIDIA NVENC (`h264_nvenc`), decoding with CUDA.
    Nvenc,
    /// Intel Quick Sync (`h264_qsv`, oneVPL).
    Qsv,
    /// VA-API (`h264_vaapi`): Intel, AMD on Linux.
    Vaapi,
    /// Apple VideoToolbox (`h264_videotoolbox`).
    Videotoolbox,
    /// AMD AMF on Windows (`h264_amf`).
    Amf,
    /// Rockchip MPP (`h264_rkmpp`, FFmpeg builds for Rockchip boards).
    Rkmpp,
    /// V4L2 memory-to-memory encoders (`h264_v4l2m2m`, Raspberry Pi and
    /// other ARM boards).
    V4l2m2m,
}

impl HwKind {
    /// Every method, in the order `auto` tries them.
    pub const ALL: [Self; 7] = [
        Self::Nvenc,
        Self::Qsv,
        Self::Vaapi,
        Self::Videotoolbox,
        Self::Amf,
        Self::Rkmpp,
        Self::V4l2m2m,
    ];

    /// Name in the configuration and the API.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Self::Nvenc => "nvenc",
            Self::Qsv => "qsv",
            Self::Vaapi => "vaapi",
            Self::Videotoolbox => "videotoolbox",
            Self::Amf => "amf",
            Self::Rkmpp => "rkmpp",
            Self::V4l2m2m => "v4l2m2m",
        }
    }

    /// The H.264 encoder of the method.
    #[must_use]
    pub fn encoder(self) -> &'static str {
        match self {
            Self::Nvenc => "h264_nvenc",
            Self::Qsv => "h264_qsv",
            Self::Vaapi => "h264_vaapi",
            Self::Videotoolbox => "h264_videotoolbox",
            Self::Amf => "h264_amf",
            Self::Rkmpp => "h264_rkmpp",
            Self::V4l2m2m => "h264_v4l2m2m",
        }
    }

    /// Needs a DRM render node (`/dev/dri/renderD*`).
    #[must_use]
    pub fn needs_device(self) -> bool {
        matches!(self, Self::Vaapi | Self::Qsv)
    }

    /// Frames stay on the GPU between the decoder, the filters and the
    /// encoder.
    #[must_use]
    pub fn on_gpu(self) -> bool {
        matches!(self, Self::Vaapi | Self::Qsv)
    }

    /// The `-hwaccel` of a method whose decoder hands frames back in
    /// memory (FFmpeg falls back to the software decoder by itself when
    /// the GPU cannot decode the stream).
    fn memory_hwaccel(self) -> Option<&'static str> {
        match self {
            Self::Nvenc => Some("cuda"),
            Self::Videotoolbox => Some("videotoolbox"),
            Self::Amf => Some("d3d11va"),
            _ => None,
        }
    }

    /// Filters the method's pipeline needs besides the encoder.
    fn filters(self) -> &'static [&'static str] {
        match self {
            Self::Vaapi => &["hwupload", "scale_vaapi"],
            Self::Qsv => &["hwupload", "vpp_qsv"],
            _ => &[],
        }
    }
}

impl FromStr for HwKind {
    type Err = String;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        let s = s.trim().to_ascii_lowercase();
        Self::ALL
            .into_iter()
            .find(|k| k.name() == s)
            .ok_or_else(|| format!("unknown hardware method {s:?}"))
    }
}

/// `[transcode] hwaccel`: which hardware method to use.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum HwMode {
    /// The first method whose test run passes; none: software.
    #[default]
    Auto,
    /// Software only.
    Off,
    /// Only this method (software when its test run fails).
    Only(HwKind),
}

impl HwMode {
    /// Name in the configuration and the API.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::Off => "none",
            Self::Only(k) => k.name(),
        }
    }
}

impl FromStr for HwMode {
    type Err = String;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s.trim().to_ascii_lowercase().as_str() {
            "auto" | "" => Ok(Self::Auto),
            "none" | "off" | "software" => Ok(Self::Off),
            other => other.parse().map(Self::Only).map_err(|_| {
                format!(
                    "hwaccel: expected auto, none or one of {}, got {other:?}",
                    HwKind::ALL.map(HwKind::name).join(", ")
                )
            }),
        }
    }
}

impl<'de> Deserialize<'de> for HwMode {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let s = String::deserialize(d)?;
        s.parse().map_err(serde::de::Error::custom)
    }
}

/// How HDR is tone-mapped to SDR.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum Tonemap {
    /// `tonemap_vaapi` on the GPU (Intel iHD driver).
    Vaapi,
    /// `vpp_qsv` with `tonemap=1` on the GPU.
    Qsv,
    /// `tonemap_opencl` (any GPU with OpenCL); frames go to the GPU and
    /// back.
    Opencl,
    /// `zscale` (libzimg) and `tonemap` on the CPU.
    Zscale,
}

impl Tonemap {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Self::Vaapi => "vaapi",
            Self::Qsv => "qsv",
            Self::Opencl => "opencl",
            Self::Zscale => "zscale",
        }
    }

    /// Runs on the frames of the GPU of `kind` (no trip to memory).
    fn native_to(self, kind: HwKind) -> bool {
        matches!(
            (self, kind),
            (Self::Vaapi, HwKind::Vaapi) | (Self::Qsv, HwKind::Qsv)
        )
    }
}

/// What an FFmpeg offers: names from `-encoders`, `-filters`, `-hwaccels`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Caps {
    encoders: Vec<String>,
    filters: Vec<String>,
    hwaccels: Vec<String>,
}

/// The second column of `ffmpeg -encoders` / `-filters` lines (the first
/// is the flags).
fn listed(text: &str) -> Vec<String> {
    text.lines()
        .filter_map(|l| {
            let mut words = l.split_whitespace();
            let flags = words.next()?;
            let name = words.next()?;
            (flags.len() <= 6
                && flags.bytes().all(|b| b == b'.' || b.is_ascii_uppercase())
                && name != "=")
                .then(|| name.to_owned())
        })
        .collect()
}

impl Caps {
    /// From the outputs of `ffmpeg -encoders`, `-filters`, `-hwaccels`.
    #[must_use]
    pub fn parse(encoders: &str, filters: &str, hwaccels: &str) -> Self {
        Self {
            encoders: listed(encoders),
            filters: listed(filters),
            hwaccels: hwaccels
                .lines()
                .map(str::trim)
                .filter(|l| !l.is_empty() && !l.ends_with(':'))
                .map(str::to_owned)
                .collect(),
        }
    }

    /// Whether the text of subtitles can be written next to the segments
    /// (SRV-031): an FFmpeg built without it would not start at all.
    #[must_use]
    pub fn writes_text(&self) -> bool {
        self.has_encoder("webvtt")
    }

    /// Whether subtitles that are pictures can be drawn into the video.
    #[must_use]
    pub fn draws_pictures(&self) -> bool {
        ["overlay", "select", "scale"]
            .iter()
            .all(|f| self.has_filter(f))
    }

    fn has_encoder(&self, name: &str) -> bool {
        self.encoders.iter().any(|e| e == name)
    }

    fn has_filter(&self, name: &str) -> bool {
        self.filters.iter().any(|f| f == name)
    }

    fn has_hwaccel(&self, name: &str) -> bool {
        self.hwaccels.iter().any(|h| h == name)
    }

    /// Methods this FFmpeg has the encoder and filters of, in `auto` order.
    #[must_use]
    pub fn kinds(&self) -> Vec<HwKind> {
        HwKind::ALL
            .into_iter()
            .filter(|k| {
                self.has_encoder(k.encoder()) && k.filters().iter().all(|f| self.has_filter(f))
            })
            .collect()
    }

    /// Tone mappings to try with `kind` (`None`: software), best first.
    #[must_use]
    pub fn tonemaps(&self, kind: Option<HwKind>) -> Vec<Tonemap> {
        let mut out = Vec::new();
        match kind {
            Some(HwKind::Vaapi) if self.has_filter("tonemap_vaapi") => out.push(Tonemap::Vaapi),
            Some(HwKind::Qsv) => out.push(Tonemap::Qsv),
            _ => {}
        }
        // OpenCL needs the filter device of its own; VA-API and QSV hold
        // it for `hwupload`.
        if !kind.is_some_and(HwKind::on_gpu)
            && self.has_hwaccel("opencl")
            && ["tonemap_opencl", "hwupload", "hwdownload"]
                .iter()
                .all(|f| self.has_filter(f))
        {
            out.push(Tonemap::Opencl);
        }
        if self.has_filter("zscale") && self.has_filter("tonemap") {
            out.push(Tonemap::Zscale);
        }
        out
    }
}

/// A hardware method on its device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hw {
    pub kind: HwKind,
    /// Render node (VA-API, QSV).
    pub device: Option<PathBuf>,
}

/// How one FFmpeg run makes H.264 video.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct VideoSetup {
    /// Hardware encoder; `None`: the software one.
    pub hw: Option<Hw>,
    /// The hardware decodes too.
    pub hw_decode: bool,
    /// The source is HDR and is tone-mapped this way (`None` for SDR
    /// sources, or when nothing can tone-map: colours then look pale).
    pub tonemap: Option<Tonemap>,
}

/// Width of a picture of `width`×`height` scaled to `to` lines: even,
/// at least 2; 16:9 when the size is unknown.
#[must_use]
pub fn scaled_width(width: u32, height: u32, to: u32) -> u32 {
    let w = if width == 0 || height == 0 {
        u64::from(to) * 16 / 9
    } else {
        (u64::from(width) * u64::from(to) + u64::from(height) / 2) / u64::from(height)
    };
    let w = u32::try_from(w).unwrap_or(u32::MAX - 1).max(2);
    w & !1
}

fn device_arg(prefix: &str, device: Option<&Path>) -> OsString {
    let mut a = OsString::from(prefix);
    a.push(device.map_or(
        Path::new("/dev/dri/renderD128").as_os_str(),
        Path::as_os_str,
    ));
    a
}

impl VideoSetup {
    /// The GPU of VA-API or QSV, when frames go through it.
    fn gpu(&self) -> Option<HwKind> {
        self.hw.as_ref().map(|h| h.kind).filter(|k| k.on_gpu())
    }

    /// The tone mapping this setup can apply: the GPU's own, OpenCL
    /// without a VA-API/QSV device, or zscale.
    #[must_use]
    pub fn applied_tonemap(&self) -> Option<Tonemap> {
        let t = self.tonemap?;
        let ok = match (t, self.gpu()) {
            (Tonemap::Zscale, _) | (Tonemap::Opencl, None) => true,
            (Tonemap::Vaapi | Tonemap::Qsv, Some(k)) => t.native_to(k),
            _ => false,
        };
        ok.then_some(t)
    }

    /// Tone mapping on the CPU side (frames in memory).
    fn cpu_tonemap(&self) -> bool {
        matches!(
            self.applied_tonemap(),
            Some(Tonemap::Zscale | Tonemap::Opencl)
        )
    }

    /// The GPU decodes (frames on the GPU for VA-API and QSV only when
    /// nothing has to run on the CPU before the upload).
    fn decodes(&self) -> bool {
        self.hw_decode && !(self.gpu().is_some() && self.cpu_tonemap())
    }

    /// Arguments before `-i`: decoder and filter devices.
    #[must_use]
    pub fn input_args(&self) -> Vec<OsString> {
        let mut a: Vec<OsString> = Vec::new();
        let lit =
            |a: &mut Vec<OsString>, l: &[&'static str]| a.extend(l.iter().map(OsString::from));
        match &self.hw {
            Some(Hw {
                kind: HwKind::Vaapi,
                device,
            }) => {
                if self.decodes() {
                    lit(&mut a, &["-hwaccel", "vaapi", "-hwaccel_device"]);
                    a.push(device_arg("", device.as_deref()));
                    lit(&mut a, &["-hwaccel_output_format", "vaapi"]);
                } else {
                    a.push("-init_hw_device".into());
                    a.push(device_arg("vaapi=hw:", device.as_deref()));
                    lit(&mut a, &["-filter_hw_device", "hw"]);
                }
            }
            Some(Hw {
                kind: HwKind::Qsv,
                device,
            }) => {
                a.push("-init_hw_device".into());
                a.push(device_arg("vaapi=va:", device.as_deref()));
                lit(
                    &mut a,
                    &["-init_hw_device", "qsv=hw@va", "-filter_hw_device", "hw"],
                );
                if self.decodes() {
                    lit(
                        &mut a,
                        &["-hwaccel", "qsv", "-hwaccel_output_format", "qsv"],
                    );
                }
            }
            Some(Hw { kind, .. }) => {
                if self.decodes()
                    && let Some(accel) = kind.memory_hwaccel()
                {
                    a.push("-hwaccel".into());
                    a.push(accel.into());
                }
            }
            None => {}
        }
        if self.applied_tonemap() == Some(Tonemap::Opencl) {
            lit(
                &mut a,
                &["-init_hw_device", "opencl=ocl", "-filter_hw_device", "ocl"],
            );
        }
        a
    }

    /// The video filter chain making `width`×`height` SDR H.264 input.
    #[must_use]
    pub fn filter(&self, width: u32, height: u32) -> String {
        let mut f = String::new();
        let gpu = self.gpu();
        let tonemap = self.applied_tonemap();
        let native = matches!(tonemap, Some(Tonemap::Vaapi | Tonemap::Qsv));
        // On the CPU first: tone mapping that is not the GPU's own.
        let cpu = match tonemap {
            Some(Tonemap::Zscale) => {
                let _ = write!(
                    f,
                    "zscale=w={width}:h={height}:filter=bicubic:t=linear:npl=100,format=gbrpf32le,\
                     zscale=p=bt709,tonemap=tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv,format=yuv420p"
                );
                true
            }
            Some(Tonemap::Opencl) => {
                let _ = write!(
                    f,
                    "scale={width}:{height}:flags=bicubic,format=p010le,hwupload,\
                     tonemap_opencl=tonemap=hable:t=bt709:m=bt709:p=bt709:format=nv12,hwdownload,format=nv12"
                );
                true
            }
            _ => false,
        };
        match gpu {
            Some(kind) => {
                if !self.decodes() {
                    if cpu {
                        f.push(',');
                        f.push_str("format=nv12,");
                    } else if native {
                        f.push_str("format=p010le,");
                    } else {
                        f.push_str("format=nv12,");
                    }
                    f.push_str(if kind == HwKind::Qsv {
                        "hwupload=extra_hw_frames=64,"
                    } else {
                        "hwupload,"
                    });
                }
                match kind {
                    HwKind::Qsv => {
                        let _ = write!(f, "vpp_qsv=w={width}:h={height}:format=nv12");
                        if native {
                            f.push_str(":tonemap=1");
                        }
                    }
                    _ => {
                        if native {
                            f.push_str("tonemap_vaapi=format=nv12:t=bt709:m=bt709:p=bt709,");
                        }
                        let _ = write!(f, "scale_vaapi=w={width}:h={height}:format=nv12");
                    }
                }
            }
            None if cpu => f.push_str(",format=yuv420p"),
            None => {
                let _ = write!(f, "scale=-2:{height}:flags=bicubic,format=yuv420p");
            }
        }
        f
    }

    /// The filter graph from the first video stream to `[v]`: [`filter`]
    /// and, over it, the pictures of subtitle stream `stream`, all of them
    /// inside the picture (a film cut to 21:9 keeps lines meant for the black
    /// bars). Drawn last, after the tone mapping, in memory.
    ///
    /// With `until_ms` the pictures up to there come from a second input:
    /// a line that began before the run is known only there.
    ///
    /// [`filter`]: Self::filter
    #[must_use]
    pub fn filter_with_pictures(
        &self,
        width: u32,
        height: u32,
        stream: u32,
        until_ms: Option<u64>,
    ) -> String {
        // FFmpeg repeats the picture on the screen with every packet of the
        // film: ten a second are enough, scaling them all is not cheap.
        const FEWER: &str = "select='isnan(prev_selected_t)+gte(t-prev_selected_t,0.1)'";
        const OVER: &str = "overlay=(W-w)/2:(H-h)/2:format=yuv420";
        let fit =
            format!("scale={width}:{height}:force_original_aspect_ratio=decrease:flags=bilinear");
        let mut f = format!("[0:v:0]{}", self.filter(width, height));
        if self.gpu().is_some() {
            f.push_str(",hwdownload,format=nv12");
        }
        let _ = write!(f, "[film];[0:s:{stream}]{FEWER},{fit}[subs];");
        // `shortest`: the pictures end after the film, at the end of time.
        if let Some(ms) = until_ms {
            let s = super::args::seconds(ms);
            let _ = write!(
                f,
                "[1:s:{stream}]{fit}[first];\
                 [film][first]{OVER}:eof_action=pass:enable='lt(t,{s})'[begun];\
                 [begun][subs]{OVER}:shortest=1:enable='gte(t,{s})'"
            );
        } else {
            let _ = write!(f, "[film][subs]{OVER}:shortest=1");
        }
        f.push_str(match self.gpu() {
            Some(HwKind::Qsv) => ",format=nv12,hwupload=extra_hw_frames=64",
            Some(_) => ",format=nv12,hwupload",
            None => ",format=yuv420p",
        });
        f.push_str("[v]");
        f
    }

    /// Encoder arguments (`-c:v …`); `software` when there is no hardware.
    #[must_use]
    pub fn encoder_args(&self, software: super::args::Encoder) -> Vec<OsString> {
        let list: &[&'static str] = match self.hw.as_ref().map(|h| h.kind) {
            Some(HwKind::Nvenc) => &["-c:v", "h264_nvenc", "-preset", "p4", "-forced-idr", "1"],
            Some(HwKind::Qsv) => &[
                "-c:v",
                "h264_qsv",
                "-preset",
                "veryfast",
                "-forced_idr",
                "1",
            ],
            Some(HwKind::Vaapi) => &["-c:v", "h264_vaapi"],
            Some(HwKind::Videotoolbox) => &["-c:v", "h264_videotoolbox"],
            Some(HwKind::Amf) => &["-c:v", "h264_amf"],
            Some(HwKind::Rkmpp) => &["-c:v", "h264_rkmpp"],
            Some(HwKind::V4l2m2m) => &["-c:v", "h264_v4l2m2m"],
            None => match software {
                super::args::Encoder::OpenH264 => {
                    &["-c:v", "libopenh264", "-allow_skip_frames", "0"]
                }
                super::args::Encoder::X264 => &[
                    "-c:v",
                    "libx264",
                    "-preset",
                    "veryfast",
                    "-sc_threshold",
                    "0",
                ],
            },
        };
        let mut a: Vec<OsString> = list.iter().map(OsString::from).collect();
        if self.applied_tonemap().is_some() {
            // Tone-mapped pictures are BT.709: say so in the stream.
            for (option, value) in [
                ("-color_primaries", "bt709"),
                ("-color_trc", "bt709"),
                ("-colorspace", "bt709"),
            ] {
                a.push(option.into());
                a.push(value.into());
            }
        }
        a
    }

    /// Name for logs and test runs: `nvenc`, `vaapi+tonemap_vaapi`, …
    #[must_use]
    pub fn label(&self) -> String {
        let mut s = self
            .hw
            .as_ref()
            .map_or("software", |h| h.kind.name())
            .to_owned();
        if let Some(t) = self.applied_tonemap() {
            s.push_str("+tonemap_");
            s.push_str(t.name());
        }
        s
    }
}

/// Codecs the GPUs of VA-API and QSV decode (a file outside this list is
/// decoded on the CPU and uploaded).
const GPU_DECODES: &[&str] = &["h264", "hevc", "av1", "vp9", "mpeg2video", "vc1"];

/// How much of the work a session gives the hardware; it steps down when
/// a run fails before its first segment.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Level {
    /// Decoder and encoder on the GPU.
    Full,
    /// Encoder on the GPU, decoder on the CPU.
    EncodeOnly,
    /// Software encoder.
    Software,
}

/// What detection chose (cheap to clone behind an `Arc`).
#[derive(Debug, Clone, Default)]
pub struct HwChoice {
    pub hw: Option<Hw>,
    /// Tone mapping with `hw`.
    pub tonemap: Option<Tonemap>,
    /// Tone mapping with the software encoder.
    pub software_tonemap: Option<Tonemap>,
    pub status: HwStatus,
}

impl HwChoice {
    /// The setup of a run at `level` for a source of `codec`, HDR or not.
    /// `None`: there is nothing at that level (no hardware for `Full` or
    /// `EncodeOnly`).
    #[must_use]
    pub fn setup(&self, level: Level, codec: &str, hdr: bool) -> Option<VideoSetup> {
        if level == Level::Software {
            return Some(VideoSetup {
                hw: None,
                hw_decode: false,
                tonemap: self.software_tonemap.filter(|_| hdr),
            });
        }
        let hw = self.hw.clone()?;
        let tonemap = self.tonemap.filter(|_| hdr);
        let decode = level == Level::Full
            && if hw.kind.on_gpu() {
                GPU_DECODES.contains(&codec) && tonemap.is_none_or(|t| t.native_to(hw.kind))
            } else {
                hw.kind.memory_hwaccel().is_some()
            };
        if level == Level::Full && !decode {
            // Same as `EncodeOnly`: the caller steps there.
            return None;
        }
        Some(VideoSetup {
            hw: Some(hw),
            hw_decode: decode,
            tonemap,
        })
    }

    /// The first level with a setup, from `from` down.
    #[must_use]
    pub fn first_level(&self, from: Level, codec: &str, hdr: bool) -> Level {
        [Level::Full, Level::EncodeOnly, Level::Software]
            .into_iter()
            .filter(|l| *l >= from)
            .find(|l| self.setup(*l, codec, hdr).is_some())
            .unwrap_or(Level::Software)
    }
}

/// What the administrator sees of detection.
#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema)]
pub struct HwStatus {
    /// `[transcode] hwaccel`: `auto`, `none` or a method.
    pub mode: String,
    /// FFmpeg found and transcoding on.
    pub available: bool,
    /// `ffmpeg -version`, first line.
    pub ffmpeg: Option<String>,
    /// Hardware method in use; `None`: software.
    pub active: Option<HwKind>,
    /// Video encoder in use (`h264_nvenc`, `libopenh264`, …); `None`: the
    /// server cannot make video.
    pub encoder: Option<String>,
    /// Render node of the method.
    pub device: Option<String>,
    /// HDR → SDR tone mapping with the method in use; `None`: HDR files
    /// are transcoded with pale colours.
    pub tonemap: Option<Tonemap>,
    /// Tone mapping when a session falls back to the software encoder.
    pub software_tonemap: Option<Tonemap>,
    /// Methods this FFmpeg has an encoder for.
    pub offered: Vec<HwKind>,
    /// Test runs, in order.
    pub tests: Vec<HwTest>,
    /// When detection ran, Unix ms.
    pub tested_ms: i64,
}

/// One test run.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct HwTest {
    /// `nvenc`, `vaapi+tonemap_vaapi`, `software+tonemap_zscale`, …
    pub method: String,
    /// Render node tried.
    pub device: Option<String>,
    pub ok: bool,
    /// What FFmpeg said (first lines), when it failed.
    pub error: Option<String>,
    /// How long it took, ms.
    pub ms: u64,
}

/// Size of the test picture.
const TEST_SIZE: (u32, u32) = (1280, 720);
/// Height the test scales to.
const TEST_HEIGHT: u32 = 360;

/// FFmpeg arguments of a test run of `setup` (without the program): ten
/// frames of a synthetic picture, HDR10-tagged when `hdr`, through the
/// same filters and encoder as a transcode, into nothing.
#[must_use]
pub fn test_args(setup: &VideoSetup, software: super::args::Encoder, hdr: bool) -> Vec<OsString> {
    let mut a: Vec<OsString> = ["-hide_banner", "-nostdin", "-loglevel", "error"]
        .iter()
        .map(OsString::from)
        .collect();
    // Never the GPU decoder: the picture is made in memory.
    let setup = VideoSetup {
        hw_decode: false,
        ..setup.clone()
    };
    a.extend(setup.input_args());
    let (w, h) = TEST_SIZE;
    let source = if hdr {
        "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc"
    } else {
        "format=yuv420p"
    };
    let width = scaled_width(w, h, TEST_HEIGHT);
    a.push("-filter_complex".into());
    a.push(
        format!(
            "color=c=gray:s={w}x{h}:r=25:d=1,{source},{}[v]",
            setup.filter(width, TEST_HEIGHT)
        )
        .into(),
    );
    a.extend(
        ["-map", "[v]", "-frames:v", "10"]
            .iter()
            .map(OsString::from),
    );
    a.extend(setup.encoder_args(software));
    a.extend(
        ["-b:v", "2000k", "-f", "null", "-"]
            .iter()
            .map(OsString::from),
    );
    a
}

/// Runs FFmpeg with the given arguments: `Ok` on success, else what it
/// printed.
pub type Runner<'a> = dyn Fn(Vec<OsString>) -> Pin<Box<dyn Future<Output = Result<(), String>> + Send>>
    + Send
    + Sync
    + 'a;

/// Render nodes of this machine, in order.
#[must_use]
pub fn render_nodes(dir: &Path) -> Vec<PathBuf> {
    let mut nodes: Vec<PathBuf> = std::fs::read_dir(dir)
        .map(|d| {
            d.filter_map(Result::ok)
                .map(|e| e.path())
                .filter(|p| {
                    p.file_name()
                        .and_then(|n| n.to_str())
                        .is_some_and(|n| n.starts_with("renderD"))
                })
                .collect()
        })
        .unwrap_or_default();
    nodes.sort();
    nodes
}

/// What [`select`] works with.
pub struct Detect<'a> {
    pub mode: HwMode,
    /// `[transcode] hwaccel_device`; `None`: every render node.
    pub device: Option<&'a Path>,
    /// Render nodes found (when `device` is `None`).
    pub nodes: Vec<PathBuf>,
    /// `[transcode] tonemap`.
    pub tonemap: bool,
    /// Software H.264 encoder, if any.
    pub software: Option<super::args::Encoder>,
    pub caps: &'a Caps,
}

/// First lines of FFmpeg's complaint, short.
#[must_use]
pub fn short_error(text: &str) -> String {
    let mut s: String = text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .take(3)
        .collect::<Vec<_>>()
        .join(" | ");
    if s.len() > 300 {
        let mut cut = 300;
        while !s.is_char_boundary(cut) {
            cut -= 1;
        }
        s.truncate(cut);
        s.push('…');
    }
    s
}

/// Test-runs the methods `d` allows and picks the first that works, then
/// the tone mappings that work with it and with the software encoder.
pub async fn select(d: &Detect<'_>, run: &Runner<'_>) -> HwChoice {
    let mut choice = HwChoice::default();
    let mut tests = Vec::new();
    let software = d.software.unwrap_or(super::args::Encoder::OpenH264);
    let attempt = async |setup: &VideoSetup, hdr: bool, tests: &mut Vec<HwTest>| {
        let started = std::time::Instant::now();
        let result = run(test_args(setup, software, hdr)).await;
        let ok = result.is_ok();
        tests.push(HwTest {
            method: setup.label(),
            device: setup
                .hw
                .as_ref()
                .and_then(|h| h.device.as_ref())
                .map(|p| p.display().to_string()),
            ok,
            error: result.err().map(|e| short_error(&e)),
            ms: u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX),
        });
        ok
    };
    let kinds: Vec<HwKind> = match d.mode {
        HwMode::Off => Vec::new(),
        HwMode::Auto => d.caps.kinds(),
        HwMode::Only(k) => vec![k],
    };
    'kinds: for kind in kinds {
        if !d.caps.has_encoder(kind.encoder()) {
            tests.push(HwTest {
                method: kind.name().to_owned(),
                device: None,
                ok: false,
                error: Some(format!("FFmpeg has no {} encoder", kind.encoder())),
                ms: 0,
            });
            continue;
        }
        let devices: Vec<Option<PathBuf>> = if !kind.needs_device() {
            vec![None]
        } else if let Some(dev) = d.device {
            vec![Some(dev.to_owned())]
        } else {
            d.nodes.iter().cloned().map(Some).collect()
        };
        if devices.is_empty() {
            tests.push(HwTest {
                method: kind.name().to_owned(),
                device: None,
                ok: false,
                error: Some("no render node (/dev/dri/renderD*)".into()),
                ms: 0,
            });
        }
        for device in devices {
            let hw = Hw { kind, device };
            let setup = VideoSetup {
                hw: Some(hw.clone()),
                hw_decode: false,
                tonemap: None,
            };
            if attempt(&setup, false, &mut tests).await {
                if d.tonemap {
                    for t in d.caps.tonemaps(Some(kind)) {
                        let setup = VideoSetup {
                            tonemap: Some(t),
                            ..setup.clone()
                        };
                        if attempt(&setup, true, &mut tests).await {
                            choice.tonemap = Some(t);
                            break;
                        }
                    }
                }
                choice.hw = Some(hw);
                break 'kinds;
            }
        }
    }
    if d.tonemap && d.software.is_some() {
        for t in d.caps.tonemaps(None) {
            let setup = VideoSetup {
                hw: None,
                hw_decode: false,
                tonemap: Some(t),
            };
            if attempt(&setup, true, &mut tests).await {
                choice.software_tonemap = Some(t);
                break;
            }
        }
    }
    choice.status = HwStatus {
        mode: d.mode.name().to_owned(),
        available: true,
        ffmpeg: None,
        active: choice.hw.as_ref().map(|h| h.kind),
        encoder: choice
            .hw
            .as_ref()
            .map(|h| h.kind.encoder().to_owned())
            .or_else(|| d.software.map(|e| e.name().to_owned())),
        device: choice
            .hw
            .as_ref()
            .and_then(|h| h.device.as_ref())
            .map(|p| p.display().to_string()),
        tonemap: if choice.hw.is_some() {
            choice.tonemap
        } else {
            choice.software_tonemap
        },
        software_tonemap: choice.software_tonemap,
        offered: HwKind::ALL
            .into_iter()
            .filter(|k| d.caps.has_encoder(k.encoder()))
            .collect(),
        tests,
        tested_ms: crate::stream::now_ms(),
    };
    choice
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transcode::args::Encoder;
    use std::sync::{Arc, Mutex};

    const ENCODERS: &str = "Encoders:\n V..... = Video\n ------\n V....D libopenh264  OpenH264\n V....D h264_nvenc  NVIDIA\n V....D h264_vaapi  VAAPI\n A....D aac  AAC\n";
    const FILTERS: &str = "Filters:\n  T.. = Timeline support\n ... hwupload  V->V  Upload\n ... hwdownload  V->V  Download\n ... scale_vaapi  V->V  Scale\n ... tonemap_vaapi  V->V  Tonemap\n ... tonemap_opencl V->V x\n T.. zscale  V->V  z\n ... tonemap  V->V  t\n";
    const HWACCELS: &str = "Hardware acceleration methods:\ncuda\nvaapi\nopencl\n\n";

    fn caps() -> Caps {
        Caps::parse(ENCODERS, FILTERS, HWACCELS)
    }

    #[test]
    fn caps_are_read_from_the_lists() {
        let c = caps();
        assert_eq!(c.kinds(), vec![HwKind::Nvenc, HwKind::Vaapi]);
        assert!(c.has_hwaccel("cuda") && !c.has_hwaccel("Hardware"));
        assert_eq!(
            c.tonemaps(Some(HwKind::Vaapi)),
            vec![Tonemap::Vaapi, Tonemap::Zscale]
        );
        assert_eq!(
            c.tonemaps(Some(HwKind::Nvenc)),
            vec![Tonemap::Opencl, Tonemap::Zscale]
        );
        assert_eq!(c.tonemaps(None), vec![Tonemap::Opencl, Tonemap::Zscale]);
        let bare = Caps::parse(" V....D libopenh264 x\n", "", "");
        assert!(bare.kinds().is_empty() && bare.tonemaps(None).is_empty());
        assert!(!bare.writes_text());
        assert!(Caps::parse(" S..... webvtt WebVTT\n", "", "").writes_text());
    }

    #[test]
    fn modes_parse() {
        assert_eq!("auto".parse(), Ok(HwMode::Auto));
        assert_eq!("None".parse(), Ok(HwMode::Off));
        assert_eq!("vaapi".parse(), Ok(HwMode::Only(HwKind::Vaapi)));
        assert_eq!("NVENC".parse(), Ok(HwMode::Only(HwKind::Nvenc)));
        assert!("cuda".parse::<HwMode>().is_err());
        assert_eq!(HwMode::Only(HwKind::V4l2m2m).name(), "v4l2m2m");
    }

    #[test]
    fn widths_are_even() {
        assert_eq!(scaled_width(3840, 2160, 1080), 1920);
        assert_eq!(scaled_width(1998, 1080, 720), 1332);
        assert_eq!(scaled_width(1440, 1080, 720), 960);
        assert_eq!(scaled_width(0, 0, 720), 1280);
        assert_eq!(scaled_width(1, 5000, 2), 2);
    }

    fn vaapi() -> Hw {
        Hw {
            kind: HwKind::Vaapi,
            device: Some(PathBuf::from("/dev/dri/renderD129")),
        }
    }

    fn join(a: &[OsString]) -> String {
        a.iter()
            .map(|s| s.to_string_lossy().into_owned())
            .collect::<Vec<_>>()
            .join(" ")
    }

    #[test]
    fn pictures_are_drawn_in_memory_and_go_back_to_the_gpu() {
        let s = VideoSetup {
            hw: Some(vaapi()),
            hw_decode: true,
            tonemap: Some(Tonemap::Vaapi),
        };
        let f = s.filter_with_pictures(1280, 720, 1, None);
        assert!(
            f.contains("scale_vaapi=w=1280:h=720:format=nv12,hwdownload,format=nv12[film];"),
            "{f}"
        );
        assert!(f.ends_with(":shortest=1,format=nv12,hwupload[v]"), "{f}");
        let f = VideoSetup::default().filter_with_pictures(1280, 720, 1, Some(9_500));
        assert!(!f.contains("hwdownload"), "{f}");
        assert!(f.contains("enable='lt(t,9.500)'"), "{f}");
        assert!(f.ends_with(",format=yuv420p[v]"), "{f}");
    }

    #[test]
    fn vaapi_keeps_frames_on_the_gpu() {
        let s = VideoSetup {
            hw: Some(vaapi()),
            hw_decode: true,
            tonemap: Some(Tonemap::Vaapi),
        };
        assert_eq!(
            join(&s.input_args()),
            "-hwaccel vaapi -hwaccel_device /dev/dri/renderD129 -hwaccel_output_format vaapi"
        );
        assert_eq!(
            s.filter(1920, 1080),
            "tonemap_vaapi=format=nv12:t=bt709:m=bt709:p=bt709,scale_vaapi=w=1920:h=1080:format=nv12"
        );
        assert_eq!(
            join(&s.encoder_args(Encoder::OpenH264)),
            "-c:v h264_vaapi -color_primaries bt709 -color_trc bt709 -colorspace bt709"
        );
        // Decoded on the CPU: uploaded first.
        let s = VideoSetup {
            hw_decode: false,
            tonemap: None,
            ..s
        };
        assert_eq!(
            join(&s.input_args()),
            "-init_hw_device vaapi=hw:/dev/dri/renderD129 -filter_hw_device hw"
        );
        assert_eq!(
            s.filter(1280, 720),
            "format=nv12,hwupload,scale_vaapi=w=1280:h=720:format=nv12"
        );
        // CPU tone mapping, then the GPU encoder.
        let s = VideoSetup {
            tonemap: Some(Tonemap::Zscale),
            ..s
        };
        assert!(s.filter(1280, 720).starts_with("zscale=w=1280:h=720:"));
        assert!(
            s.filter(1280, 720).ends_with(
                "format=yuv420p,format=nv12,hwupload,scale_vaapi=w=1280:h=720:format=nv12"
            )
        );
    }

    #[test]
    fn qsv_and_memory_methods() {
        let s = VideoSetup {
            hw: Some(Hw {
                kind: HwKind::Qsv,
                device: None,
            }),
            hw_decode: true,
            tonemap: Some(Tonemap::Qsv),
        };
        assert_eq!(
            join(&s.input_args()),
            "-init_hw_device vaapi=va:/dev/dri/renderD128 -init_hw_device qsv=hw@va -filter_hw_device hw -hwaccel qsv -hwaccel_output_format qsv"
        );
        assert_eq!(
            s.filter(1920, 1080),
            "vpp_qsv=w=1920:h=1080:format=nv12:tonemap=1"
        );
        let s = VideoSetup {
            hw: Some(Hw {
                kind: HwKind::Nvenc,
                device: None,
            }),
            hw_decode: true,
            tonemap: Some(Tonemap::Opencl),
        };
        assert_eq!(
            join(&s.input_args()),
            "-hwaccel cuda -init_hw_device opencl=ocl -filter_hw_device ocl"
        );
        assert_eq!(
            s.filter(1920, 1080),
            "scale=1920:1080:flags=bicubic,format=p010le,hwupload,tonemap_opencl=tonemap=hable:t=bt709:m=bt709:p=bt709:format=nv12,hwdownload,format=nv12,format=yuv420p"
        );
        assert!(join(&s.encoder_args(Encoder::OpenH264)).starts_with("-c:v h264_nvenc"));
        // OpenCL cannot share the filter device of VA-API: not applied.
        let s = VideoSetup {
            hw: Some(vaapi()),
            hw_decode: true,
            tonemap: Some(Tonemap::Opencl),
        };
        assert_eq!(s.applied_tonemap(), None);
        assert!(!join(&s.input_args()).contains("opencl"));
        assert_eq!(join(&s.encoder_args(Encoder::OpenH264)), "-c:v h264_vaapi");
        // Software, SDR: the chain of SRV-008.
        let s = VideoSetup::default();
        assert!(s.input_args().is_empty());
        assert_eq!(
            s.filter(1920, 1080),
            "scale=-2:1080:flags=bicubic,format=yuv420p"
        );
        assert_eq!(
            join(&s.encoder_args(Encoder::OpenH264)),
            "-c:v libopenh264 -allow_skip_frames 0"
        );
    }

    #[test]
    fn levels_step_down() {
        let choice = HwChoice {
            hw: Some(vaapi()),
            tonemap: Some(Tonemap::Vaapi),
            software_tonemap: Some(Tonemap::Zscale),
            status: HwStatus::default(),
        };
        let full = choice.setup(Level::Full, "hevc", true).unwrap();
        assert!(full.hw_decode && full.tonemap == Some(Tonemap::Vaapi));
        // A codec the GPU does not decode starts with the encoder only.
        assert_eq!(choice.setup(Level::Full, "mpeg4", false), None);
        assert_eq!(
            choice.first_level(Level::Full, "mpeg4", false),
            Level::EncodeOnly
        );
        let soft = choice.setup(Level::Software, "hevc", true).unwrap();
        assert_eq!(soft.hw, None);
        assert_eq!(soft.tonemap, Some(Tonemap::Zscale));
        assert_eq!(
            choice
                .setup(Level::Software, "hevc", false)
                .unwrap()
                .tonemap,
            None
        );
        // CPU tone mapping with VA-API: no GPU decoder.
        let cpu = HwChoice {
            tonemap: Some(Tonemap::Zscale),
            ..choice.clone()
        };
        assert_eq!(
            cpu.first_level(Level::Full, "hevc", true),
            Level::EncodeOnly
        );
        assert_eq!(cpu.first_level(Level::Full, "hevc", false), Level::Full);
        // No hardware: software at once.
        let none = HwChoice::default();
        assert_eq!(
            none.first_level(Level::Full, "h264", false),
            Level::Software
        );
    }

    #[test]
    fn test_runs_use_a_synthetic_picture() {
        let s = VideoSetup {
            hw: Some(vaapi()),
            hw_decode: true,
            tonemap: Some(Tonemap::Vaapi),
        };
        let line = join(&test_args(&s, Encoder::OpenH264, true));
        assert!(line.starts_with("-hide_banner -nostdin -loglevel error -init_hw_device vaapi=hw:/dev/dri/renderD129 -filter_hw_device hw -filter_complex color=c=gray:s=1280x720:r=25:d=1,format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc,format=p010le,hwupload,tonemap_vaapi="), "{line}");
        assert!(line.ends_with(
            "[v] -map [v] -frames:v 10 -c:v h264_vaapi -color_primaries bt709 -color_trc bt709 -colorspace bt709 -b:v 2000k -f null -"
        ));
    }

    fn fake(ok: &'static [&'static str]) -> (Arc<Mutex<Vec<String>>>, Box<Runner<'static>>) {
        let seen = Arc::new(Mutex::new(Vec::new()));
        let log = Arc::clone(&seen);
        let run: Box<Runner<'static>> = Box::new(move |args: Vec<OsString>| {
            let line = join(&args);
            log.lock().unwrap().push(line.clone());
            let pass = ok.iter().any(|needle| line.contains(needle));
            Box::pin(async move {
                if pass {
                    Ok(())
                } else {
                    Err("Device creation failed: -5.\nError parsing".to_owned())
                }
            })
        });
        (seen, run)
    }

    #[tokio::test]
    async fn select_takes_the_first_method_that_runs() {
        let c = caps();
        // NVENC fails, VA-API works on the second render node; VA-API
        // tone mapping fails, zscale works.
        let (seen, run) = fake(&[
            "renderD129 -filter_hw_device hw -filter_complex color=c=gray:s=1280x720:r=25:d=1,format=yuv420p,",
            "zscale",
        ]);
        let d = Detect {
            mode: HwMode::Auto,
            device: None,
            nodes: vec!["/dev/dri/renderD128".into(), "/dev/dri/renderD129".into()],
            tonemap: true,
            software: Some(Encoder::OpenH264),
            caps: &c,
        };
        let choice = select(&d, &*run).await;
        assert_eq!(choice.hw, Some(vaapi()));
        assert_eq!(choice.tonemap, Some(Tonemap::Zscale));
        assert_eq!(choice.software_tonemap, Some(Tonemap::Zscale));
        let st = &choice.status;
        assert_eq!(st.active, Some(HwKind::Vaapi));
        assert_eq!(st.encoder.as_deref(), Some("h264_vaapi"));
        assert_eq!(st.offered, vec![HwKind::Nvenc, HwKind::Vaapi]);
        let methods: Vec<(&str, bool)> =
            st.tests.iter().map(|t| (t.method.as_str(), t.ok)).collect();
        assert_eq!(
            methods,
            vec![
                ("nvenc", false),
                ("vaapi", false),
                ("vaapi", true),
                ("vaapi+tonemap_vaapi", false),
                ("vaapi+tonemap_zscale", true),
                ("software+tonemap_opencl", false),
                ("software+tonemap_zscale", true),
            ]
        );
        assert_eq!(
            st.tests[0].error.as_deref(),
            Some("Device creation failed: -5. | Error parsing")
        );
        assert_eq!(seen.lock().unwrap().len(), 7);
    }

    #[tokio::test]
    async fn off_and_missing_methods_fall_back_to_software() {
        let c = caps();
        let (seen, run) = fake(&[]);
        let d = Detect {
            mode: HwMode::Off,
            device: None,
            nodes: Vec::new(),
            tonemap: false,
            software: Some(Encoder::OpenH264),
            caps: &c,
        };
        let choice = select(&d, &*run).await;
        assert_eq!(choice.hw, None);
        assert_eq!(choice.status.encoder.as_deref(), Some("libopenh264"));
        assert!(seen.lock().unwrap().is_empty());
        // A method the FFmpeg lacks, or VA-API without a render node.
        let d = Detect {
            mode: HwMode::Only(HwKind::Qsv),
            ..d
        };
        let choice = select(&d, &*run).await;
        assert_eq!(
            choice.status.tests[0].error.as_deref(),
            Some("FFmpeg has no h264_qsv encoder")
        );
        let d = Detect {
            mode: HwMode::Only(HwKind::Vaapi),
            ..d
        };
        let choice = select(&d, &*run).await;
        assert_eq!(choice.hw, None);
        assert!(
            choice.status.tests[0]
                .error
                .as_deref()
                .unwrap()
                .contains("render node")
        );
        assert!(seen.lock().unwrap().is_empty());
    }
}
