// SPDX-License-Identifier: MPL-2.0
//! The sound of a film in a format the receiver plays (BUG-081): DTS,
//! `TrueHD`, FLAC, MP3 and Opus become AC-3 (5.1) or AAC (stereo, mono), while
//! the picture is copied ([`crate::cast`]). Only sound is encoded: about a
//! hundredth of a core.
//!
//! The encoded frames lie on one grid that starts with the film, so the
//! frame at any time is the same frame whether the film was played up to
//! there or sought: the segments join without a gap.

use std::collections::VecDeque;
use std::ffi::{CStr, c_char, c_int, c_void};
use std::ptr::{null, null_mut};

use crate::audio::interleave;
use crate::decode::{self, AVFrame, DecodeFunctions};
use crate::error::{ProbeError, ProbeErrorKind};
use crate::library::Ffmpeg;
use crate::sys::{
    AV_NOPTS_VALUE, AVChannelLayout, AVChannelLayoutU, AVCodecParameters, AVMEDIA_TYPE_AUDIO,
    AVPacket, AVRational, AVStream, Functions,
};

/// `AVFrame.sample_rate` and `.ch_layout` of libavutil 61 (FFmpeg 9.0, what
/// the apps ship), 64-bit; taken from `offsetof` against its headers. The
/// encoder reads them, and there is no function that sets them.
const FRAME_AVUTIL: u32 = 61;
const FRAME_SAMPLE_RATE: usize = 180;
const FRAME_CH_LAYOUT: usize = 384;

const LAYOUT_MONO: u64 = 0x4;
const LAYOUT_STEREO: u64 = 0x3;
/// Front left, right, centre, LFE, side left, right.
const LAYOUT_5POINT1: u64 = 0x60F;

/// Decoded sound further than this from where it should be is put in place:
/// a hole in the file becomes silence. Less is the rounding of times.
const DRIFT_SECS: f64 = 0.06;

/// Functions of the encoder, resolved on first use.
#[derive(Clone, Copy)]
pub(crate) struct RecodeApi {
    avcodec_find_encoder_by_name: unsafe extern "C" fn(*const c_char) -> *const c_void,
    avcodec_parameters_alloc: unsafe extern "C" fn() -> *mut AVCodecParameters,
    avcodec_parameters_free: unsafe extern "C" fn(*mut *mut AVCodecParameters),
    avcodec_parameters_from_context:
        unsafe extern "C" fn(*mut AVCodecParameters, *const c_void) -> c_int,
    avcodec_send_frame: unsafe extern "C" fn(*mut c_void, *const AVFrame) -> c_int,
    avcodec_receive_packet: unsafe extern "C" fn(*mut c_void, *mut AVPacket) -> c_int,
    av_opt_set: unsafe extern "C" fn(*mut c_void, *const c_char, *const c_char, c_int) -> c_int,
    av_frame_get_buffer: unsafe extern "C" fn(*mut AVFrame, c_int) -> c_int,
    av_channel_layout_from_mask: unsafe extern "C" fn(*mut AVChannelLayout, u64) -> c_int,
}

impl RecodeApi {
    /// Resolves every function.
    ///
    /// # Safety
    ///
    /// The libraries are FFmpeg's libavutil and libavcodec of one release
    /// line.
    pub(crate) unsafe fn load(
        avutil: &libloading::Library,
        avcodec: &libloading::Library,
    ) -> Result<Self, String> {
        macro_rules! sym {
            // SAFETY: the caller guarantees the library is the FFmpeg one,
            // whose function has the C type of the field it is assigned to.
            ($lib:expr, $name:literal) => {
                unsafe { crate::remux::get($lib, concat!($name, "\0")) }?
            };
        }
        Ok(Self {
            avcodec_find_encoder_by_name: sym!(avcodec, "avcodec_find_encoder_by_name"),
            avcodec_parameters_alloc: sym!(avcodec, "avcodec_parameters_alloc"),
            avcodec_parameters_free: sym!(avcodec, "avcodec_parameters_free"),
            avcodec_parameters_from_context: sym!(avcodec, "avcodec_parameters_from_context"),
            avcodec_send_frame: sym!(avcodec, "avcodec_send_frame"),
            avcodec_receive_packet: sym!(avcodec, "avcodec_receive_packet"),
            av_opt_set: sym!(avutil, "av_opt_set"),
            av_frame_get_buffer: sym!(avutil, "av_frame_get_buffer"),
            av_channel_layout_from_mask: sym!(avutil, "av_channel_layout_from_mask"),
        })
    }
}

/// What the sound becomes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Target {
    encoder: &'static CStr,
    name: &'static str,
    mask: u64,
    channels: usize,
    /// Samples of one encoded frame.
    frame: i64,
    bit_rate: i64,
}

/// `None` for a rate no film has (the receiver's AC-3 and AAC end at
/// 48 kHz).
fn target(channels: usize, rate: u32) -> Option<Target> {
    if !matches!(rate, 32_000 | 44_100 | 48_000) {
        return None;
    }
    Some(match channels {
        0 => return None,
        1 => Target {
            encoder: c"aac",
            name: "aac",
            mask: LAYOUT_MONO,
            channels: 1,
            frame: 1024,
            bit_rate: 128_000,
        },
        6..=8 => Target {
            encoder: c"ac3",
            name: "ac3",
            mask: LAYOUT_5POINT1,
            channels: 6,
            frame: 1536,
            bit_rate: 640_000,
        },
        _ => Target {
            encoder: c"aac",
            name: "aac",
            mask: LAYOUT_STEREO,
            channels: 2,
            frame: 1024,
            bit_rate: 256_000,
        },
    })
}

/// Puts `from` channels (FFmpeg's order) into `to` of them: 7.1 and 6.1 into
/// 5.1, everything else with more than two into stereo.
fn mix(pcm: &[f32], from: usize, to: usize, out: &mut Vec<f32>) {
    const SIDE: f32 = std::f32::consts::FRAC_1_SQRT_2;
    if from == to {
        out.extend_from_slice(pcm);
        return;
    }
    for s in pcm.chunks_exact(from) {
        match (from, to) {
            // FL FR FC LFE BL BR SL SR
            (8, 6) => out.extend([
                s[0],
                s[1],
                s[2],
                s[3],
                (s[4] + s[6]) * SIDE,
                (s[5] + s[7]) * SIDE,
            ]),
            // FL FR FC LFE BC SL SR
            (7, 6) => out.extend([s[0], s[1], s[2], s[3], s[5] + s[4] * 0.5, s[6] + s[4] * 0.5]),
            (_, 2) => {
                let rest = s[2..].iter().sum::<f32>() * 0.5;
                out.extend([s[0] + rest, s[1] + rest]);
            }
            _ => out.extend((0..to).map(|c| s.get(c).copied().unwrap_or(0.0))),
        }
    }
}

/// Decodes the sound of one stream and encodes it again.
pub(crate) struct Recoder {
    f: Functions,
    d: DecodeFunctions,
    api: RecodeApi,
    dec: *mut c_void,
    enc: *mut c_void,
    frame: *mut AVFrame,
    target: Target,
    pub(crate) rate: u32,
    tb: AVRational,
    /// Start of the film in samples of the sound's own clock.
    origin: i64,
    /// Samples ready for the encoder, interleaved.
    pcm: Vec<f32>,
    /// Sample of the film `pcm` starts with.
    at: i64,
    /// Nothing was decoded since the last seek.
    fresh: bool,
    scratch: Vec<f32>,
}

impl Drop for Recoder {
    fn drop(&mut self) {
        // SAFETY: each is null or ours, freed once.
        unsafe {
            (self.d.av_frame_free)(&raw mut self.frame);
            (self.d.avcodec_free_context)(&raw mut self.dec);
            (self.d.avcodec_free_context)(&raw mut self.enc);
        }
    }
}

fn data(message: &str) -> ProbeError {
    ProbeError::new(ProbeErrorKind::InvalidData, format!("cast: {message}"))
}

impl Recoder {
    /// For the sound of `stream` in a film that starts at `start_us`;
    /// `None` when this FFmpeg or this sound is not one it can do.
    ///
    /// # Safety
    ///
    /// `stream` is an audio stream of an open input.
    pub(crate) unsafe fn open(
        ff: &Ffmpeg,
        stream: *mut AVStream,
        start_us: i64,
    ) -> Result<Option<Self>, ProbeError> {
        if ff.versions()[0] >> 16 != FRAME_AVUTIL || cfg!(not(target_pointer_width = "64")) {
            return Ok(None);
        }
        let (Ok(decode), Ok(api)) = (ff.decode_api(), ff.recode_api()) else {
            return Ok(None);
        };
        let d = decode.functions;
        let par = unsafe { (*stream).codecpar };
        let codec = unsafe { (d.avcodec_find_decoder)((*par).codec_id) };
        let rate = unsafe { u32::try_from((*par).sample_rate).unwrap_or(0) };
        let channels = unsafe { usize::try_from((*par).ch_layout.nb_channels).unwrap_or(0) };
        let Some(target) = target(channels, rate).filter(|_| !codec.is_null()) else {
            return Ok(None);
        };
        let mut this = Self {
            f: ff.functions,
            d,
            api: *api,
            dec: null_mut(),
            enc: null_mut(),
            frame: null_mut(),
            target,
            rate,
            tb: unsafe { (*stream).time_base },
            origin: start_us * i64::from(rate) / 1_000_000,
            pcm: Vec::new(),
            at: 0,
            fresh: true,
            scratch: Vec::new(),
        };
        unsafe {
            this.frame = (d.av_frame_alloc)();
            this.dec = (d.avcodec_alloc_context3)(codec);
            if this.frame.is_null() || this.dec.is_null() {
                return Err(data("out of memory"));
            }
            if (d.avcodec_parameters_to_context)(this.dec, par) < 0
                || (d.avcodec_open2)(this.dec, codec, null_mut()) < 0
            {
                return Ok(None);
            }
        }
        Ok(unsafe { this.open_encoder() }?.then_some(this))
    }

    /// A new encoder: one is made after every seek, an encoder that has
    /// been stopped cannot start again.
    unsafe fn open_encoder(&mut self) -> Result<bool, ProbeError> {
        let (d, api, t) = (self.d, self.api, self.target);
        unsafe {
            (d.avcodec_free_context)(&raw mut self.enc);
            let codec = (api.avcodec_find_encoder_by_name)(t.encoder.as_ptr());
            if codec.is_null() {
                return Ok(false);
            }
            self.enc = (d.avcodec_alloc_context3)(codec);
            let mut par = (api.avcodec_parameters_alloc)();
            if self.enc.is_null() || par.is_null() {
                return Err(data("out of memory"));
            }
            (*par).codec_type = AVMEDIA_TYPE_AUDIO;
            (*par).format = decode::AV_SAMPLE_FMT_FLTP;
            (*par).bit_rate = t.bit_rate;
            (*par).sample_rate = self.rate as c_int;
            (api.av_channel_layout_from_mask)(&raw mut (*par).ch_layout, t.mask);
            let copied = (d.avcodec_parameters_to_context)(self.enc, par);
            (api.avcodec_parameters_free)(&raw mut par);
            if copied < 0 {
                return Ok(false);
            }
            let tb = format!("1/{}\0", self.rate);
            (api.av_opt_set)(
                self.enc,
                c"time_base".as_ptr(),
                tb.as_ptr().cast::<c_char>(),
                0,
            );
            // The description goes to the header of the MP4.
            (api.av_opt_set)(self.enc, c"flags".as_ptr(), c"+global_header".as_ptr(), 0);
            Ok((d.avcodec_open2)(self.enc, codec, null_mut()) >= 0)
        }
    }

    /// FFmpeg's name of what comes out.
    pub(crate) fn codec(&self) -> &'static str {
        self.target.name
    }

    /// Clock of the packets that come out.
    pub(crate) fn time_base(&self) -> AVRational {
        AVRational {
            num: 1,
            den: self.rate as c_int,
        }
    }

    /// Describes what comes out in `par`.
    ///
    /// # Safety
    ///
    /// `par` belongs to a stream of an output.
    pub(crate) unsafe fn describe(&self, par: *mut AVCodecParameters) -> bool {
        unsafe { (self.api.avcodec_parameters_from_context)(par, self.enc) >= 0 }
    }

    /// Forgets the sound before a seek to `to_us`.
    pub(crate) fn seek(&mut self, to_us: i64) -> Result<(), ProbeError> {
        // SAFETY: both contexts are open.
        unsafe {
            (self.d.avcodec_flush_buffers)(self.dec);
            if !self.open_encoder()? {
                return Err(data("the sound encoder did not start"));
            }
        }
        self.pcm.clear();
        // Two frames early: an encoder's first frame leans on silence.
        let sample = to_us * i64::from(self.rate) / 1_000_000;
        self.at = ((sample / self.target.frame) - 2).max(0) * self.target.frame;
        self.fresh = true;
        Ok(())
    }

    /// Gives `pkt` to the decoder (`None` at the end of the film) and adds
    /// what the encoder has ready to `out`; their times are in
    /// [`time_base`](Self::time_base), in the film's own clock.
    ///
    /// # Safety
    ///
    /// `pkt` is a packet of the stream this was opened for.
    pub(crate) unsafe fn push(
        &mut self,
        pkt: Option<*const AVPacket>,
        out: &mut VecDeque<*mut AVPacket>,
    ) -> Result<(), ProbeError> {
        unsafe {
            // A damaged packet is skipped; the hole becomes silence.
            (self.d.avcodec_send_packet)(self.dec, pkt.unwrap_or(null()));
            let mut place = pkt.and_then(|p| self.place(p));
            while (self.d.avcodec_receive_frame)(self.dec, self.frame) >= 0 {
                self.scratch.clear();
                let channels = self.decoder_channels();
                let n = interleave(self.frame, channels, &mut self.scratch);
                (self.d.av_frame_unref)(self.frame);
                if n > 0 {
                    self.add(channels, place.take());
                }
            }
            let size = self.target.frame as usize * self.target.channels;
            let mut used = 0;
            while self.pcm.len() - used >= size {
                let at = self.at + (used / self.target.channels) as i64;
                self.encode(used, size, at)?;
                used += size;
                self.take(out)?;
            }
            self.pcm.drain(..used);
            self.at += (used / self.target.channels) as i64;
            if pkt.is_none() {
                // The last frame is filled up with silence.
                if !self.pcm.is_empty() {
                    self.pcm.resize(size, 0.0);
                    self.encode(0, size, self.at)?;
                    self.pcm.clear();
                }
                (self.api.avcodec_send_frame)(self.enc, null());
                self.take(out)?;
            }
        }
        Ok(())
    }

    /// Sample of the film `pkt` starts with.
    unsafe fn place(&self, pkt: *const AVPacket) -> Option<i64> {
        let ts = unsafe {
            match (*pkt).pts {
                AV_NOPTS_VALUE => (*pkt).dts,
                t => t,
            }
        };
        let seconds = self.tb.to_f64()? * ts as f64;
        (ts != AV_NOPTS_VALUE)
            .then(|| (seconds * f64::from(self.rate)).round() as i64 - self.origin)
    }

    /// Puts what `scratch` holds where it belongs.
    fn add(&mut self, channels: usize, place: Option<i64>) {
        let to = self.target.channels;
        let end = self.at + (self.pcm.len() / to) as i64;
        let start = place.unwrap_or(end);
        let drift = (start - end).abs() as f64 / f64::from(self.rate);
        let mut skip = 0;
        if self.fresh || drift > DRIFT_SECS {
            if start > end {
                // An hour of silence is a broken time, not a hole.
                let gap = (start - end).min(i64::from(self.rate) * 60) as usize;
                self.pcm.resize(self.pcm.len() + gap * to, 0.0);
            } else {
                skip = ((end - start) as usize).min(self.scratch.len() / channels);
            }
            // Until the place asked for is reached, everything is before it.
            self.fresh = skip * channels == self.scratch.len();
        }
        let rest = &self.scratch[skip * channels..];
        mix(rest, channels, to, &mut self.pcm);
    }

    unsafe fn encode(&mut self, from: usize, size: usize, at: i64) -> Result<(), ProbeError> {
        let t = self.target;
        let frame = self.frame;
        let offset = decode::frame_pts_offset(FRAME_AVUTIL);
        unsafe {
            (*frame).nb_samples = t.frame as c_int;
            (*frame).format = decode::AV_SAMPLE_FMT_FLTP;
            let base = frame.cast::<u8>();
            base.add(FRAME_SAMPLE_RATE)
                .cast::<c_int>()
                .write(self.rate as c_int);
            (self.api.av_channel_layout_from_mask)(
                base.add(FRAME_CH_LAYOUT).cast::<AVChannelLayout>(),
                t.mask,
            );
            if (self.api.av_frame_get_buffer)(frame, 0) < 0 {
                return Err(data("out of memory"));
            }
            for c in 0..t.channels {
                let plane = (*(*frame).extended_data.add(c)).cast::<f32>();
                let samples = self.pcm[from..from + size]
                    .iter()
                    .skip(c)
                    .step_by(t.channels);
                for (i, s) in samples.enumerate() {
                    plane.add(i).write(s.clamp(-1.0, 1.0));
                }
            }
            base.add(offset).cast::<i64>().write(at + self.origin);
            let ret = (self.api.avcodec_send_frame)(self.enc, frame);
            (self.d.av_frame_unref)(frame);
            if ret < 0 {
                return Err(data("the sound encoder refused a frame"));
            }
        }
        Ok(())
    }

    unsafe fn take(&mut self, out: &mut VecDeque<*mut AVPacket>) -> Result<(), ProbeError> {
        loop {
            unsafe {
                let mut pkt = (self.f.av_packet_alloc)();
                if pkt.is_null() {
                    return Err(data("out of memory"));
                }
                if (self.api.avcodec_receive_packet)(self.enc, pkt) < 0 {
                    (self.f.av_packet_free)(&raw mut pkt);
                    return Ok(());
                }
                out.push_back(pkt);
            }
        }
    }

    fn decoder_channels(&self) -> usize {
        let mut layout = AVChannelLayout {
            order: 0,
            nb_channels: 0,
            u: AVChannelLayoutU { mask: 0 },
            opaque: null_mut(),
        };
        // SAFETY: `dec` is an open AVCodecContext; "ch_layout" is its
        // channel-layout option; the copy is released with uninit.
        unsafe {
            (self.d.av_opt_get_chlayout)(self.dec, c"ch_layout".as_ptr(), 0, &raw mut layout);
            let n = layout.nb_channels;
            (self.d.av_channel_layout_uninit)(&raw mut layout);
            usize::try_from(n).unwrap_or(0)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_the_sound_becomes() {
        assert_eq!(target(6, 48_000).unwrap().name, "ac3");
        assert_eq!(target(8, 48_000).unwrap().channels, 6);
        assert_eq!(target(2, 44_100).unwrap().name, "aac");
        assert_eq!(target(4, 48_000).unwrap().channels, 2);
        assert_eq!(target(1, 48_000).unwrap().channels, 1);
        assert!(target(2, 96_000).is_none());
        assert!(target(0, 48_000).is_none());
    }

    #[test]
    fn more_channels_into_fewer() {
        let mut out = Vec::new();
        mix(&[0.1, 0.2, 0.3, 0.4, 0.5, 0.0, 0.5, 0.0], 8, 6, &mut out);
        assert_eq!(&out[..4], [0.1, 0.2, 0.3, 0.4]);
        assert!((out[4] - std::f32::consts::FRAC_1_SQRT_2).abs() < 1e-6);
        out.clear();
        mix(&[0.1, 0.2, 0.4], 3, 2, &mut out);
        assert!((out[0] - 0.3).abs() < 1e-6 && (out[1] - 0.4).abs() < 1e-6);
        out.clear();
        mix(&[0.5, -0.5], 2, 2, &mut out);
        assert_eq!(out, [0.5, -0.5]);
    }
}
