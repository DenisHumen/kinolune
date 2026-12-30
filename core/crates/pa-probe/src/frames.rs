// SPDX-License-Identifier: MPL-2.0
//! Keyframe extraction for trickplay previews (PLAY-009).
//!
//! [`FrameGrabber`] opens a file through any [`ByteSource`] (local, SMB,
//! WebDAV), seeks to a time and decodes the keyframe at or before it,
//! scaled down to an RGB thumbnail by libswscale. Only the keyframe is
//! decoded. With an index in the file only its packet is read, so one grab
//! costs one seek and one intra frame, which keeps network sources fast;
//! MPEG-TS has no index: there the stretch from the keyframe to the time is
//! read as well, on average a little more than half the distance between
//! keyframes, but only once by one grabber (`FrameGrabber::find_key`).
//!
//! One grabber is single-threaded; parallel extraction opens one grabber per
//! worker over the same (`Sync`) source.

use std::ffi::c_int;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};

use pa_player_io::ffmpeg::AvioContext;
use pa_vfs::{ByteSource, ErrorKind, Result as VfsResult, VfsError};

use crate::decode::{self, AVFrame, CodecContext, DecodeFunctions, SwsContext};
use crate::error::{ProbeError, ProbeErrorKind};
use crate::library::Ffmpeg;
use crate::probe::{NO_PROTOCOL, dict_set};
use crate::sys::{self, AVDictionary, AVFormatContext, AVPacket, AVRational, Functions};

/// Message of the source error after cancellation.
pub(crate) const CANCELLED: &str = "frame extraction cancelled";

/// AVIO buffer size.
const AVIO_BUFFER: usize = 64 * 1024;

/// How a [`FrameGrabber`] opens and decodes.
#[derive(Debug, Clone)]
pub struct GrabOptions {
    /// Width of the thumbnails in pixels; the height follows the display
    /// aspect ratio. Never more than the video's own width.
    pub width: u32,
    /// Decoder threads (`0` lets FFmpeg choose). Parallel grabbers each
    /// want one.
    pub threads: u32,
    /// Packets read per grab before giving up on finding a keyframe.
    pub max_packets: usize,
    /// libavformat `probesize` when opening.
    pub probe_bytes: u64,
    /// Set to `true` from another thread to abort.
    pub cancel: Option<Arc<AtomicBool>>,
}

impl Default for GrabOptions {
    fn default() -> Self {
        Self {
            width: 320,
            threads: 1,
            max_packets: 4096,
            probe_bytes: 4 << 20,
            cancel: None,
        }
    }
}

impl GrabOptions {
    fn is_cancelled(&self) -> bool {
        self.cancel
            .as_ref()
            .is_some_and(|c| c.load(Ordering::Relaxed))
    }
}

/// A decoded, scaled frame: packed RGB, 3 bytes per pixel, rows of
/// `width * 3` bytes.
#[derive(Clone, PartialEq, Eq)]
pub struct VideoFrame {
    /// Presentation time of the keyframe, from the start of the file.
    pub position_ms: u64,
    pub width: u32,
    pub height: u32,
    pub rgb: Vec<u8>,
}

impl std::fmt::Debug for VideoFrame {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("VideoFrame")
            .field("position_ms", &self.position_ms)
            .field("width", &self.width)
            .field("height", &self.height)
            .finish_non_exhaustive()
    }
}

/// Result of [`FrameGrabber::grab`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Grab {
    /// The keyframe at or before the requested time.
    Frame(VideoFrame),
    /// The keyframe there is at this position, which the caller said it
    /// already has (long GOPs give several times the same keyframe).
    Same(u64),
    /// No keyframe there (past the end, or none within the packet budget).
    End,
}

/// What [`FrameGrabber::next_key_packet`] read up to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum NextKey {
    /// A keyframe at this position, its packet left in `pkt`.
    At(u64),
    /// The stream is past the limit: no keyframe before it from here on.
    /// The `dts` of the packet it stopped at.
    Late(Option<i64>),
    /// The end of the file or of the packet budget.
    End,
}

/// Where a seek goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Place {
    /// The keyframe at or before this time in milliseconds. In a file
    /// without an index, some packet at or before it.
    Time(u64),
    /// The first packet from this byte on.
    Byte(i64),
}

/// The keyframe [`FrameGrabber::find_key`] left in `pkt`.
#[derive(Debug, Clone, Copy)]
struct FoundKey {
    ms: u64,
    dts: Option<i64>,
    /// Its first byte in a file without an index.
    pos: Option<i64>,
    /// The seek after which reading comes to it.
    target: Place,
    /// The file is read past it already.
    read_on: bool,
}

/// A keyframe found in a file without an index, and how far the file after
/// it is known.
#[derive(Debug, Clone, Copy)]
struct KnownKey {
    key: FoundKey,
    /// No packet after it up to this `dts` is a keyframe.
    until: i64,
}

/// What a search knows about the stretch before the wanted time.
#[derive(Debug, Clone, Copy)]
struct Searched {
    /// Packets from this `dts` on were looked at (`None`: none yet).
    from: Option<i64>,
    /// Those up to this `dts` are no keyframes; `None` if reading ended
    /// before that was certain.
    until: Option<i64>,
}

impl Searched {
    fn new() -> Self {
        Self {
            from: None,
            until: Some(i64::MAX),
        }
    }

    /// Reading stopped at a packet with this `dts`.
    fn stopped(&mut self, dts: Option<i64>) {
        self.until = match (self.until, dts) {
            // Where an earlier stretch begins.
            (until, Some(dts)) if self.from.is_some_and(|from| dts >= from) => until,
            (Some(until), Some(dts)) => Some(until.min(dts.saturating_sub(1))),
            _ => None,
        };
    }
}

/// The shortest step back of [`FrameGrabber::find_key`], in milliseconds.
const MIN_STEP: u64 = 1000;
/// It gives up stepping back this far from the wanted time.
const MAX_BACK: u64 = 340_000;

/// A source whose reads fail once a flag is set.
#[derive(Debug)]
pub(crate) struct Cancellable {
    pub(crate) inner: Arc<dyn ByteSource>,
    pub(crate) cancel: Arc<AtomicBool>,
}

impl ByteSource for Cancellable {
    fn size(&self) -> u64 {
        self.inner.size()
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> VfsResult<usize> {
        if self.cancel.load(Ordering::Relaxed) {
            return Err(VfsError::new(ErrorKind::Other, CANCELLED));
        }
        self.inner.read_at(offset, buf)
    }
}

/// See the module docs.
pub struct FrameGrabber<'a> {
    f: &'a Functions,
    d: &'a DecodeFunctions,
    fmt: *mut AVFormatContext,
    dec: *mut CodecContext,
    frame: *mut AVFrame,
    pkt: *mut AVPacket,
    /// Holds the best keyframe so far while [`Self::last_key`] reads on.
    key_pkt: *mut AVPacket,
    sws: *mut SwsContext,
    sws_input: (c_int, c_int, c_int),
    stream: c_int,
    /// The container has no index and can be sought by bytes.
    no_index: bool,
    size: u64,
    /// Average number of bytes in a millisecond of the file.
    bytes_per_ms: i64,
    /// `dts` and first byte of the first packet of the stream read after
    /// the last seek that has a time.
    landed: Option<(i64, i64)>,
    /// The last seek went to the first byte.
    from_start: bool,
    /// `dts` of the packet that follows the last one, as far as is known.
    next_dts: Option<i64>,
    /// The keyframes [`Self::find_key`] had to look for, by time.
    known: Vec<KnownKey>,
    /// How far before the wanted time they were, on average.
    distance: Option<u64>,
    time_base: AVRational,
    start: i64,
    source_size: (u32, u32),
    out_size: (u32, u32),
    colorspace: c_int,
    full_range: bool,
    pq: bool,
    duration_ms: Option<u64>,
    /// How long one frame is shown, in microseconds.
    frame_us: u64,
    avutil_major: u32,
    opts: GrabOptions,
    // Dropped after `Drop::drop` closed `fmt`, which reads through it.
    io: AvioContext,
}

impl std::fmt::Debug for FrameGrabber<'_> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("FrameGrabber")
            .field("stream", &self.stream)
            .field("source_size", &self.source_size)
            .field("out_size", &self.out_size)
            .field("duration_ms", &self.duration_ms)
            .finish_non_exhaustive()
    }
}

impl Drop for FrameGrabber<'_> {
    fn drop(&mut self) {
        // SAFETY: each pointer is null or owned by this grabber and freed
        // once; the free functions accept null.
        unsafe {
            if !self.sws.is_null() {
                (self.d.sws_freeContext)(self.sws);
            }
            (self.d.av_frame_free)(&raw mut self.frame);
            (self.f.av_packet_free)(&raw mut self.pkt);
            (self.f.av_packet_free)(&raw mut self.key_pkt);
            (self.d.avcodec_free_context)(&raw mut self.dec);
            if !self.fmt.is_null() {
                (self.f.avformat_close_input)(&raw mut self.fmt);
            }
        }
    }
}

impl Ffmpeg {
    /// Opens `source` for keyframe extraction: picks the main video stream
    /// (the largest that is not cover art) and opens its decoder.
    ///
    /// # Errors
    ///
    /// [`ProbeErrorKind::LibraryUnavailable`] without libswscale or the
    /// decoder functions; [`ProbeErrorKind::InvalidData`] if the file has no
    /// decodable video; [`ProbeErrorKind::Source`] if reading fails;
    /// [`ProbeErrorKind::Cancelled`].
    pub fn frame_grabber(
        &self,
        source: Arc<dyn ByteSource>,
        opts: GrabOptions,
    ) -> Result<FrameGrabber<'_>, ProbeError> {
        FrameGrabber::open(self, source, opts)
    }
}

impl<'a> FrameGrabber<'a> {
    fn open(
        ffmpeg: &'a Ffmpeg,
        source: Arc<dyn ByteSource>,
        opts: GrabOptions,
    ) -> Result<Self, ProbeError> {
        let d = &ffmpeg.decode_api()?.functions;
        let f = &ffmpeg.functions;
        let size = source.size();
        if size == 0 {
            return Err(ProbeError::new(ProbeErrorKind::InvalidData, "empty file"));
        }
        let source: Arc<dyn ByteSource> = match &opts.cancel {
            Some(cancel) => Arc::new(Cancellable {
                inner: source,
                cancel: Arc::clone(cancel),
            }),
            None => source,
        };
        // SAFETY: the AVIO functions come from the same loaded FFmpeg.
        let io = unsafe { AvioContext::new(f.avio_api(), source, AVIO_BUFFER) }
            .map_err(|e| ProbeError::new(ProbeErrorKind::LibraryUnavailable, e.to_string()))?;
        // SAFETY: plain allocations; checked below.
        let (fmt, frame, pkt, key_pkt) = unsafe {
            (
                (f.avformat_alloc_context)(),
                (d.av_frame_alloc)(),
                (f.av_packet_alloc)(),
                (f.av_packet_alloc)(),
            )
        };
        let mut this = Self {
            f,
            d,
            fmt,
            dec: null_mut(),
            frame,
            pkt,
            key_pkt,
            sws: null_mut(),
            sws_input: (0, 0, -1),
            stream: -1,
            no_index: false,
            size,
            bytes_per_ms: 0,
            landed: None,
            from_start: true,
            next_dts: None,
            known: Vec::new(),
            distance: None,
            time_base: AVRational::default(),
            start: 0,
            source_size: (0, 0),
            out_size: (0, 0),
            colorspace: 0,
            full_range: false,
            pq: false,
            duration_ms: None,
            frame_us: 40_000,
            // SAFETY: a plain version query of the loaded libavutil.
            avutil_major: unsafe { (f.avutil_version)() } >> 16,
            opts,
            io,
        };
        if this.fmt.is_null()
            || this.frame.is_null()
            || this.pkt.is_null()
            || this.key_pkt.is_null()
        {
            return Err(ProbeError::new(
                ProbeErrorKind::LibraryUnavailable,
                "FFmpeg allocation failed",
            ));
        }
        this.open_input()?;
        this.open_decoder()?;
        Ok(this)
    }

    fn open_input(&mut self) -> Result<(), ProbeError> {
        let f = self.f;
        let ret = {
            let mut dict: *mut AVDictionary = null_mut();
            // SAFETY: `fmt` is a fresh context; `pb` is our live AVIOContext
            // (custom IO: FFmpeg does not free it). On failure FFmpeg frees
            // `fmt` and nulls it.
            unsafe {
                (*self.fmt).pb = self.io.as_ptr();
                dict_set(
                    f,
                    &mut dict,
                    c"probesize",
                    &self.opts.probe_bytes.max(32 * 1024).to_string(),
                );
                dict_set(f, &mut dict, c"analyzeduration", "1000000");
                dict_set(f, &mut dict, c"protocol_whitelist", NO_PROTOCOL);
                let ret = (f.avformat_open_input)(&raw mut self.fmt, null(), null(), &raw mut dict);
                (f.av_dict_free)(&raw mut dict);
                ret
            }
        };
        if ret < 0 {
            return Err(self.error(ret, "libavformat cannot open the file"));
        }
        // SAFETY: `fmt` is open; a negative result still leaves what was found.
        let _ = unsafe { (f.avformat_find_stream_info)(self.fmt, null_mut()) };
        if self.opts.is_cancelled() {
            return Err(cancelled());
        }
        // SAFETY: `fmt` is open; FFmpeg keeps `streams` valid until close.
        unsafe {
            let ctx = &*self.fmt;
            let mut best: Option<(usize, i64)> = None;
            for i in 0..ctx.nb_streams as usize {
                let Some(st) = (*ctx.streams.add(i)).as_ref() else {
                    continue;
                };
                let Some(par) = st.codecpar.as_ref() else {
                    continue;
                };
                if par.codec_type != sys::AVMEDIA_TYPE_VIDEO
                    || st.disposition & sys::AV_DISPOSITION_ATTACHED_PIC != 0
                    || par.width <= 0
                    || par.height <= 0
                {
                    continue;
                }
                let area = i64::from(par.width) * i64::from(par.height);
                if best.is_none_or(|(_, a)| area > a) {
                    best = Some((i, area));
                }
            }
            let Some((index, _)) = best else {
                return Err(ProbeError::new(
                    ProbeErrorKind::InvalidData,
                    "no video stream",
                ));
            };
            for i in 0..ctx.nb_streams as usize {
                if i != index
                    && let Some(st) = (*ctx.streams.add(i)).as_mut()
                {
                    st.discard = decode::AVDISCARD_ALL;
                }
            }
            let st = &**ctx.streams.add(index);
            self.stream = c_int::try_from(index).unwrap_or(0);
            self.no_index = ctx
                .iformat
                .as_ref()
                .filter(|format| !format.name.is_null())
                .is_some_and(|format| {
                    let name = std::ffi::CStr::from_ptr(format.name);
                    name == c"mpegts" || name == c"mpeg"
                });
            self.time_base = st.time_base;
            self.start = if st.start_time == sys::AV_NOPTS_VALUE {
                0
            } else {
                st.start_time
            };
            self.duration_ms = if ctx.duration != sys::AV_NOPTS_VALUE && ctx.duration > 0 {
                u64::try_from(ctx.duration / 1000).ok()
            } else {
                ts_ms(st.duration, 0, st.time_base)
            };
            if let Some(fps) = st
                .avg_frame_rate
                .to_f64()
                .filter(|r| (1.0..=1000.0).contains(r))
            {
                #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
                {
                    self.frame_us = (1_000_000.0 / fps) as u64;
                }
            }
            self.bytes_per_ms = self
                .duration_ms
                .and_then(|ms| self.size.checked_div(ms))
                .and_then(|bytes| i64::try_from(bytes).ok())
                .unwrap_or(0);
        }
        Ok(())
    }

    fn open_decoder(&mut self) -> Result<(), ProbeError> {
        let (f, d) = (self.f, self.d);
        // SAFETY: `fmt` is open and `stream` is a valid index.
        let par = unsafe { &*(**(*self.fmt).streams.add(self.stream as usize)).codecpar };
        // SAFETY: plain lookups and allocation.
        let codec = unsafe { (d.avcodec_find_decoder)(par.codec_id) };
        if codec.is_null() {
            // SAFETY: returns a static string.
            let name = unsafe { std::ffi::CStr::from_ptr((f.avcodec_get_name)(par.codec_id)) };
            return Err(ProbeError::new(
                ProbeErrorKind::InvalidData,
                format!("no decoder for {}", name.to_string_lossy()),
            ));
        }
        // SAFETY: `codec` is a decoder of this FFmpeg; `par` is live.
        let ret = unsafe {
            self.dec = (d.avcodec_alloc_context3)(codec);
            if self.dec.is_null() {
                return Err(ProbeError::new(
                    ProbeErrorKind::LibraryUnavailable,
                    "avcodec_alloc_context3 failed",
                ));
            }
            let ret = (d.avcodec_parameters_to_context)(self.dec, par);
            if ret < 0 {
                ret
            } else {
                let mut dict: *mut AVDictionary = null_mut();
                dict_set(f, &mut dict, c"threads", &self.opts.threads.to_string());
                let ret = (d.avcodec_open2)(self.dec, codec, &raw mut dict);
                (f.av_dict_free)(&raw mut dict);
                ret
            }
        };
        if ret < 0 {
            return Err(self.error(ret, "cannot open the video decoder"));
        }
        let (w, h) = (par.width, par.height);
        self.source_size = (u32::try_from(w).unwrap_or(0), u32::try_from(h).unwrap_or(0));
        let sar = par.sample_aspect_ratio.to_f64().unwrap_or(1.0);
        self.out_size = out_size(self.source_size, sar, self.opts.width);
        self.colorspace = par.color_space;
        self.full_range = par.color_range == decode::AVCOL_RANGE_JPEG;
        self.pq = par.color_trc == decode::AVCOL_TRC_SMPTE2084;
        Ok(())
    }

    /// Duration of the file, if the container or the stream declares one.
    #[must_use]
    pub fn duration_ms(&self) -> Option<u64> {
        self.duration_ms
    }

    /// Coded size of the video stream.
    #[must_use]
    pub fn source_size(&self) -> (u32, u32) {
        self.source_size
    }

    /// Size of the thumbnails [`grab`](Self::grab) returns.
    #[must_use]
    pub fn thumbnail_size(&self) -> (u32, u32) {
        self.out_size
    }

    /// Decodes the keyframe at or before `at_ms`. If `seen` returns `true`
    /// for that keyframe's position, it is not decoded ([`Grab::Same`]).
    ///
    /// # Errors
    ///
    /// [`ProbeErrorKind::Source`] if reading fails,
    /// [`ProbeErrorKind::InvalidData`] if the file cannot be sought or
    /// decoded there, [`ProbeErrorKind::Cancelled`].
    pub fn grab(&mut self, at_ms: u64, seen: impl Fn(u64) -> bool) -> Result<Grab, ProbeError> {
        if self.opts.is_cancelled() {
            return Err(cancelled());
        }
        if let Some(i) = self.known_at(at_ms) {
            let key_ms = self.known[i].key.ms;
            if seen(key_ms) {
                return Ok(Grab::Same(key_ms));
            }
        }
        let Some(key) = self.find_key(at_ms)? else {
            return Ok(Grab::End);
        };
        let key_ms = key.ms;
        // Fast path: the keyframe alone, then drain the decoder.
        if seen(key_ms) {
            // SAFETY: `pkt` holds the packet read above.
            unsafe { (self.f.av_packet_unref)(self.pkt) };
            return Ok(Grab::Same(key_ms));
        }
        // SAFETY: `dec` is open; `pkt` holds a packet of its stream; a null
        // packet enters draining mode.
        unsafe {
            let ret = (self.d.avcodec_send_packet)(self.dec, self.pkt);
            (self.f.av_packet_unref)(self.pkt);
            if ret >= 0 {
                (self.d.avcodec_send_packet)(self.dec, null());
                if let Some(frame) = self.receive(key_ms)? {
                    return Ok(Grab::Frame(frame));
                }
            }
        }
        // Some decoders want the following packets before they output the
        // keyframe (H.264 recovery points without IDR): decode on from it.
        self.decode_from_key(key)
    }

    /// Decodes the frame shown at `at_ms` exactly (PLAY-011: where credits
    /// start between two keyframes): seeks to the keyframe before it and
    /// decodes on to the first frame whose time is at or after `at_ms`.
    /// Costs up to a GOP of decoding. Frame times come from `AVFrame.pts`
    /// (see [`decode::frame_pts_offset`]); if they look wrong — far from the
    /// keyframe the decoder started from — this returns [`Grab::End`] and the
    /// caller keeps to keyframes. A frame without a time (MPEG-PS gives one
    /// only to the first frame of a packet, BUG-418) is one frame after the
    /// one before it: the decoder gives them in the order they are shown.
    /// Past the last frame it is the last one.
    ///
    /// # Errors
    ///
    /// As [`grab`](Self::grab).
    pub fn grab_exact(&mut self, at_ms: u64) -> Result<Grab, ProbeError> {
        if self.opts.is_cancelled() {
            return Err(cancelled());
        }
        let Some(key) = self.find_key(at_ms)? else {
            return Ok(Grab::End);
        };
        let key_ms = key.ms;
        if key.read_on {
            // SAFETY: `pkt` holds the keyframe; it is read again below.
            unsafe { (self.f.av_packet_unref)(self.pkt) };
            if !self.return_to(key)? {
                return Ok(Grab::End);
            }
        }
        // The time of the last frame, and how many came after it without one.
        let mut timed = (key_ms, 0);
        let mut have_packet = true;
        let mut first = true;
        for _ in 0..self.opts.max_packets {
            if have_packet {
                // SAFETY: `dec` is open; `pkt` holds a packet of its stream.
                let ret = unsafe {
                    let ret = (self.d.avcodec_send_packet)(self.dec, self.pkt);
                    (self.f.av_packet_unref)(self.pkt);
                    ret
                };
                if ret < 0 && ret != decode::AVERROR_EAGAIN {
                    return Err(self.error(ret, "cannot decode"));
                }
            }
            while let Some(ms) = self.next_frame(&mut timed, first) {
                // The first frame out is the keyframe (or a frame next to
                // it): anything else means the layout is not what we think.
                if first && ms.abs_diff(key_ms) > 60_000 {
                    self.drop_frame(true);
                    return Ok(Grab::End);
                }
                first = false;
                if ms >= at_ms {
                    let out = self.convert(ms);
                    self.drop_frame(true);
                    return out.map(Grab::Frame);
                }
                self.drop_frame(false);
            }
            match self.read_packet()? {
                Some(ours) => have_packet = ours,
                None => {
                    // SAFETY: drain at the end of the file.
                    unsafe { (self.d.avcodec_send_packet)(self.dec, null()) };
                    // The decoder still holds several frames.
                    let mut last = Ok(Grab::End);
                    while let Some(ms) = self.next_frame(&mut timed, first) {
                        first = false;
                        last = self.convert(ms).map(Grab::Frame);
                        self.drop_frame(false);
                        if ms >= at_ms || last.is_err() {
                            break;
                        }
                    }
                    self.drop_frame(true);
                    return last;
                }
            }
        }
        Ok(Grab::End)
    }

    /// The next frame the decoder has, left in `frame`, and when it is shown
    /// ([`Self::grab_exact`]). `timed` is the last known time and how many
    /// frames followed it without one.
    fn next_frame(&mut self, timed: &mut (u64, u64), first: bool) -> Option<u64> {
        // SAFETY: `dec` is open and `frame` is ours.
        if unsafe { (self.d.avcodec_receive_frame)(self.dec, self.frame) } < 0 {
            return None;
        }
        // SAFETY: `frame` holds a decoded frame; the offset is the one of its
        // `int64_t pts` for this libavutil.
        let pts = unsafe {
            self.frame
                .cast::<u8>()
                .add(decode::frame_pts_offset(self.avutil_major))
                .cast::<i64>()
                .read_unaligned()
        };
        if let Some(ms) = ts_ms(pts, self.start, self.time_base) {
            *timed = (ms, 0);
        } else if !first {
            timed.1 += 1;
        }
        Some(timed.0 + timed.1 * self.frame_us / 1000)
    }

    /// Releases the frame; `reset` also forgets what the decoder holds.
    fn drop_frame(&mut self, reset: bool) {
        // SAFETY: `frame` is ours, `dec` is open.
        unsafe {
            (self.d.av_frame_unref)(self.frame);
            if reset {
                (self.d.avcodec_flush_buffers)(self.dec);
            }
        }
    }

    /// Finds the keyframe at or before `at_ms` and leaves its packet in
    /// `pkt`; the first keyframe of the file if all of them are later;
    /// `None` if there is none.
    ///
    /// With an index (MP4, Matroska) the first seek lands on it. MPEG-TS has
    /// none: the seek bisects by time and lands on any packet at or before
    /// `at_ms`, usually past the keyframe, and the next one is up to a GOP
    /// late. Then the search steps back until it meets a keyframe: by bytes,
    /// because each bisection reads the file in several places. A step is
    /// read only up to where the one before it began, and what was found is
    /// kept in `known`, so no stretch is searched twice.
    fn find_key(&mut self, at_ms: u64) -> Result<Option<FoundKey>, ProbeError> {
        if let Some(i) = self.known_at(at_ms) {
            let key = self.known[i].key;
            if self.return_to(key)? {
                return Ok(Some(key));
            }
            self.known.remove(i);
        }
        let mut searched = Searched::new();
        let mut target = Place::Time(at_ms);
        // Half the usual distance: few seeks, and little is read before the
        // keyframe. Longer steps when it is farther than usual.
        let (mut step, usual) = self.distance.map_or((MIN_STEP, 0), |distance| {
            let step = (distance / 2).max(MIN_STEP);
            (step, step * 4)
        });
        // How far before `at_ms` the search is, in milliseconds.
        let mut back = 0;
        let mut late = false;
        loop {
            self.seek(target)?;
            match self.next_key_packet(Some(at_ms), searched.from)? {
                NextKey::At(ms) => {
                    let key = self.found(ms, target);
                    return if back == 0 {
                        Ok(Some(key))
                    } else {
                        self.last_key(key, at_ms, searched).map(Some)
                    };
                }
                NextKey::Late(dts) => {
                    late = true;
                    searched.stopped(dts);
                }
                NextKey::End => searched.until = None,
            }
            if let Some((dts, _)) = self.landed {
                searched.from = Some(searched.from.map_or(dts, |from| from.min(dts)));
            }
            if let Some(key) = self.join_known(at_ms, searched) {
                if self.return_to(key)? {
                    return Ok(Some(key));
                }
                self.known.retain(|known| known.key.ms != key.ms);
            }
            if matches!(target, Place::Time(0) | Place::Byte(0)) || back >= MAX_BACK {
                break;
            }
            if back > usual {
                step *= 2;
            }
            // Not far into a stretch that is known already.
            let this_step = self.to_known(searched).map_or(step, |gap| gap.min(step));
            back += this_step;
            target = self.step_back(target, this_step, at_ms.saturating_sub(back));
        }
        // All keyframes are later than `at_ms`, or a seek to 0 by bisection
        // passed the first one: from the first byte. Not when keyframes are
        // only very far apart (or the times jump): the next one is closer
        // than the start of the file. Matroska takes a seek by bytes and
        // then misses its first keyframe: with an index by time first.
        let from_start = matches!(target, Place::Time(0) | Place::Byte(0)) || !late;
        if from_start && self.no_index {
            let key = self.first_key(at_ms, searched)?;
            if key.is_some() {
                return Ok(key);
            }
        }
        self.seek(Place::Time(at_ms))?;
        if let NextKey::At(ms) = self.next_key_packet(None, None)? {
            return Ok(Some(self.found(ms, Place::Time(at_ms))));
        }
        if from_start && !self.no_index {
            return self.first_key(at_ms, searched);
        }
        Ok(None)
    }

    /// The place `step` milliseconds before `target`, where the last seek
    /// went; `ms` is its time.
    fn step_back(&self, target: Place, step: u64, ms: u64) -> Place {
        let landed = self.landed.map(|(_, pos)| pos).filter(|pos| *pos >= 0);
        let from = match (target, landed) {
            (Place::Byte(byte), Some(pos)) => byte.min(pos),
            (Place::Byte(byte), None) => byte,
            (Place::Time(_), Some(pos)) if self.no_index && self.bytes_per_ms > 0 => pos,
            (Place::Time(_), _) => return Place::Time(ms),
        };
        let bytes = i64::try_from(step)
            .unwrap_or(i64::MAX)
            .saturating_mul(self.bytes_per_ms);
        Place::Byte(from.saturating_sub(bytes).max(0))
    }

    /// Milliseconds from the part `searched` back into the stretch after a
    /// known keyframe before it.
    fn to_known(&self, searched: Searched) -> Option<u64> {
        let from = searched.from?;
        let known = self.known.iter().rev().find(|known| known.until < from)?;
        // Half a second more: the bytes of a millisecond vary.
        ts_ms(from, known.until, self.time_base).map(|gap| gap + 500)
    }

    /// Reads from the first byte to the last keyframe at or before `at_ms`,
    /// or to the first one of the file; `None` if there is none or the
    /// container cannot be sought by bytes.
    fn first_key(
        &mut self,
        at_ms: u64,
        searched: Searched,
    ) -> Result<Option<FoundKey>, ProbeError> {
        if self.seek(Place::Byte(0)).is_err() {
            return Ok(None);
        }
        let NextKey::At(ms) = self.next_key_packet(None, None)? else {
            return Ok(None);
        };
        let key = self.found(ms, Place::Byte(0));
        if ms > at_ms {
            return Ok(Some(key));
        }
        self.last_key(key, at_ms, searched).map(Some)
    }

    /// The keyframe at `ms` in `pkt`, read after a seek to `target`.
    fn found(&self, ms: u64, target: Place) -> FoundKey {
        // SAFETY: `pkt` is ours; its fields are plain numbers.
        let (dts, pos) = unsafe { ((*self.pkt).dts, (*self.pkt).pos) };
        FoundKey {
            ms,
            dts: (dts != sys::AV_NOPTS_VALUE).then_some(dts),
            pos: (self.no_index && pos >= 0).then_some(pos),
            target,
            read_on: false,
        }
    }

    /// Reads on from `key` in `pkt` to the last keyframe at or before
    /// `at_ms`, up to the part already `searched`; leaves that one in `pkt`.
    fn last_key(
        &mut self,
        mut key: FoundKey,
        at_ms: u64,
        mut searched: Searched,
    ) -> Result<FoundKey, ProbeError> {
        loop {
            // `key_pkt` is empty between the calls.
            std::mem::swap(&mut self.pkt, &mut self.key_pkt);
            let next = self.next_key_packet(Some(at_ms), searched.from);
            if let Ok(NextKey::At(ms)) = next {
                // SAFETY: `key_pkt` holds the earlier keyframe.
                unsafe { (self.f.av_packet_unref)(self.key_pkt) };
                let later = self.found(ms, key.target);
                if let Some(dts) = later.dts {
                    self.remember(key, dts.saturating_sub(1));
                }
                key = later;
                continue;
            }
            // Nothing was kept in `pkt`: the best one goes back.
            std::mem::swap(&mut self.pkt, &mut self.key_pkt);
            match next {
                Ok(NextKey::Late(dts)) => searched.stopped(dts),
                Ok(_) => searched.until = None,
                Err(e) => {
                    // SAFETY: `pkt` holds the best keyframe, not used now.
                    unsafe { (self.f.av_packet_unref)(self.pkt) };
                    return Err(e);
                }
            }
            if let Some(until) = searched.until {
                self.remember(key, until);
            }
            self.learn(at_ms.saturating_sub(key.ms));
            key.read_on = true;
            return Ok(key);
        }
    }

    /// Index in `known` of the keyframe shown at `at_ms`, if it is certain
    /// that no other one lies between them.
    fn known_at(&self, at_ms: u64) -> Option<usize> {
        let i = self
            .known
            .partition_point(|known| known.key.ms <= at_ms)
            .checked_sub(1)?;
        // A packet is never shown before its `dts`.
        ts_ms(
            self.known[i].until.saturating_add(1),
            self.start,
            self.time_base,
        )
        .is_some_and(|ms| ms > at_ms)
        .then_some(i)
    }

    /// The known keyframe whose stretch meets the one just `searched`.
    fn join_known(&mut self, at_ms: u64, searched: Searched) -> Option<FoundKey> {
        let (from, until) = (searched.from?, searched.until?);
        let known = self
            .known
            .iter_mut()
            .rev()
            .find(|known| known.key.dts.is_some_and(|dts| dts < from))?;
        if known.key.ms > at_ms || known.until.saturating_add(1) < from {
            return None;
        }
        known.until = known.until.max(until);
        let key = known.key;
        self.learn(at_ms - key.ms);
        Some(key)
    }

    fn remember(&mut self, key: FoundKey, until: i64) {
        // Its time is a guess.
        if key.dts.is_none() {
            return;
        }
        let i = self.known.partition_point(|known| known.key.ms < key.ms);
        match self.known.get_mut(i) {
            Some(known) if known.key.ms == key.ms => known.until = known.until.max(until),
            _ => self.known.insert(i, KnownKey { key, until }),
        }
    }

    fn learn(&mut self, distance: u64) {
        self.distance = Some(
            self.distance
                .map_or(distance, |usual| (usual * 3 + distance) / 4),
        );
    }

    /// Seeks again and reads up to `key`; `false` if it is not there.
    fn return_to(&mut self, key: FoundKey) -> Result<bool, ProbeError> {
        // To the packet itself, or where it was found the first time.
        if let Some(pos) = key.pos {
            self.seek(Place::Byte(pos))?;
            if self.read_up_to(key.ms)? {
                return Ok(true);
            }
        }
        self.seek(key.target)?;
        self.read_up_to(key.ms)
    }

    /// Reads up to the keyframe at `key_ms`; `false` if it is not there.
    fn read_up_to(&mut self, key_ms: u64) -> Result<bool, ProbeError> {
        loop {
            match self.next_key_packet(Some(key_ms), None)? {
                NextKey::At(ms) if ms == key_ms => return Ok(true),
                NextKey::At(_) => {
                    // SAFETY: `pkt` holds an earlier keyframe.
                    unsafe { (self.f.av_packet_unref)(self.pkt) };
                }
                NextKey::Late(_) | NextKey::End => return Ok(false),
            }
        }
    }

    fn seek(&mut self, place: Place) -> Result<(), ProbeError> {
        self.landed = None;
        self.from_start = place == Place::Byte(0);
        self.next_dts = None;
        let at_ms = match place {
            Place::Time(at_ms) => at_ms,
            Place::Byte(pos) => {
                // SAFETY: `fmt` and `dec` are open.
                let ret = unsafe {
                    let ret = (self.d.av_seek_frame)(self.fmt, -1, pos, decode::AVSEEK_FLAG_BYTE);
                    (self.d.avcodec_flush_buffers)(self.dec);
                    ret
                };
                if ret < 0 {
                    return Err(self.error(ret, "cannot seek"));
                }
                return Ok(());
            }
        };
        let tb = self.time_base;
        let ts = if tb.num > 0 && tb.den > 0 {
            let t = i128::from(at_ms) * i128::from(tb.den) / (i128::from(tb.num) * 1000);
            i64::try_from(t)
                .unwrap_or(i64::MAX)
                .saturating_add(self.start)
        } else {
            0
        };
        // SAFETY: `fmt` and `dec` are open.
        let ret = unsafe {
            let mut ret =
                (self.d.av_seek_frame)(self.fmt, self.stream, ts, decode::AVSEEK_FLAG_BACKWARD);
            if ret < 0 {
                ret = (self.d.av_seek_frame)(self.fmt, self.stream, ts, 0);
            }
            (self.d.avcodec_flush_buffers)(self.dec);
            ret
        };
        if ret < 0 {
            return Err(self.error(ret, "cannot seek"));
        }
        Ok(())
    }

    /// Reads up to the next keyframe packet of the stream (left in `pkt`).
    /// Stops at the first packet decoded after `until_ms`, or with a `dts`
    /// of `end` or later.
    fn next_key_packet(
        &mut self,
        until_ms: Option<u64>,
        end: Option<i64>,
    ) -> Result<NextKey, ProbeError> {
        for _ in 0..self.opts.max_packets {
            match self.read_packet()? {
                None => return Ok(NextKey::End),
                Some(true) => {
                    // SAFETY: `pkt` holds the packet just read.
                    let p = unsafe { &mut *self.pkt };
                    // MPEG-PS gives a time only to the first frame that
                    // starts in a packet of its own; the others follow.
                    if p.dts == sys::AV_NOPTS_VALUE
                        && let Some(next) = self.next_dts
                    {
                        p.dts = next;
                    }
                    self.next_dts = (p.dts != sys::AV_NOPTS_VALUE)
                        .then(|| p.dts.saturating_add(p.duration.max(0)));
                    let dts = (p.dts != sys::AV_NOPTS_VALUE).then_some(p.dts);
                    self.landed = self.landed.or(dts.map(|dts| (dts, p.pos)));
                    let key = p.flags & decode::AV_PKT_FLAG_KEY != 0;
                    // A keyframe is shown at `pts`. The others are only
                    // compared with the limit: `dts` never goes back.
                    let ts = if key && p.pts != sys::AV_NOPTS_VALUE {
                        p.pts
                    } else {
                        p.dts
                    };
                    let ms = ts_ms(ts, self.start, self.time_base);
                    let late = ms.zip(until_ms).is_some_and(|(ms, until)| ms > until)
                        || dts.zip(end).is_some_and(|(dts, end)| dts >= end);
                    // After a seek into a frame the next one can come glued
                    // to its rest and without a time. A keyframe then has to
                    // be read from farther back.
                    let unknown = ms.is_none() && self.no_index && !self.from_start;
                    if key && !late && !unknown {
                        return Ok(NextKey::At(ms.unwrap_or(0)));
                    }
                    // SAFETY: as above.
                    unsafe { (self.f.av_packet_unref)(self.pkt) };
                    if late {
                        return Ok(NextKey::Late(dts));
                    }
                }
                Some(false) => {}
            }
        }
        Ok(NextKey::End)
    }

    /// Reads one packet into `pkt`: `Some(true)` for our stream (kept),
    /// `Some(false)` for another one (already released), `None` at the end.
    fn read_packet(&mut self) -> Result<Option<bool>, ProbeError> {
        if self.opts.is_cancelled() {
            return Err(cancelled());
        }
        // SAFETY: `fmt` is open and `pkt` is an empty packet.
        let ret = unsafe { (self.f.av_read_frame)(self.fmt, self.pkt) };
        if ret == decode::AVERROR_EOF {
            return Ok(None);
        }
        if ret < 0 {
            if let Some(e) = self.io.source().take_error() {
                return Err(source_error(&e));
            }
            // A damaged packet in the middle of a file reads as the end.
            return Ok(None);
        }
        // SAFETY: `pkt` holds the packet just read.
        if unsafe { (*self.pkt).stream_index } == self.stream {
            Ok(Some(true))
        } else {
            // SAFETY: as above.
            unsafe { (self.f.av_packet_unref)(self.pkt) };
            Ok(Some(false))
        }
    }

    fn decode_from_key(&mut self, key: FoundKey) -> Result<Grab, ProbeError> {
        let key_ms = key.ms;
        if !self.return_to(key)? {
            return Ok(Grab::End);
        }
        let mut have_packet = true;
        for _ in 0..self.opts.max_packets {
            if have_packet {
                // SAFETY: `dec` is open; `pkt` holds a packet of its stream.
                let ret = unsafe {
                    let ret = (self.d.avcodec_send_packet)(self.dec, self.pkt);
                    (self.f.av_packet_unref)(self.pkt);
                    ret
                };
                if ret < 0 && ret != decode::AVERROR_EAGAIN {
                    return Err(self.error(ret, "cannot decode"));
                }
            }
            if let Some(frame) = self.receive(key_ms)? {
                return Ok(Grab::Frame(frame));
            }
            match self.read_packet()? {
                Some(ours) => have_packet = ours,
                None => {
                    // SAFETY: drain at the end of the file.
                    unsafe { (self.d.avcodec_send_packet)(self.dec, null()) };
                    return Ok(self.receive(key_ms)?.map_or(Grab::End, Grab::Frame));
                }
            }
        }
        Ok(Grab::End)
    }

    /// One frame from the decoder, converted; `None` if it has none yet.
    fn receive(&mut self, key_ms: u64) -> Result<Option<VideoFrame>, ProbeError> {
        // SAFETY: `dec` is open and `frame` is ours.
        let ret = unsafe { (self.d.avcodec_receive_frame)(self.dec, self.frame) };
        if ret < 0 {
            return Ok(None);
        }
        let out = self.convert(key_ms);
        // SAFETY: release the frame's buffers; reset the decoder after a drain.
        unsafe {
            (self.d.av_frame_unref)(self.frame);
            (self.d.avcodec_flush_buffers)(self.dec);
        }
        out.map(Some)
    }

    fn convert(&mut self, position_ms: u64) -> Result<VideoFrame, ProbeError> {
        let d = self.d;
        // SAFETY: `frame` holds a decoded video frame.
        let fr = unsafe { &*self.frame };
        if fr.width <= 0 || fr.height <= 0 {
            return Err(ProbeError::new(ProbeErrorKind::InvalidData, "empty frame"));
        }
        let input = (fr.width, fr.height, fr.format);
        let (ow, oh) = self.out_size;
        let (ow_c, oh_c) = (
            c_int::try_from(ow).unwrap_or(2),
            c_int::try_from(oh).unwrap_or(2),
        );
        if self.sws.is_null() || self.sws_input != input {
            // SAFETY: plain context management with valid sizes and formats.
            unsafe {
                if !self.sws.is_null() {
                    (d.sws_freeContext)(self.sws);
                }
                self.sws = (d.sws_getContext)(
                    fr.width,
                    fr.height,
                    fr.format,
                    ow_c,
                    oh_c,
                    decode::AV_PIX_FMT_RGB24,
                    decode::SWS_AREA,
                    null_mut(),
                    null_mut(),
                    null(),
                );
                if self.sws.is_null() {
                    return Err(ProbeError::new(
                        ProbeErrorKind::InvalidData,
                        format!("cannot convert pixel format {}", fr.format),
                    ));
                }
                let matrix = match self.colorspace {
                    decode::AVCOL_SPC_BT709 => decode::SWS_CS_ITU709,
                    decode::AVCOL_SPC_BT2020_NCL | decode::AVCOL_SPC_BT2020_CL => {
                        decode::SWS_CS_BT2020
                    }
                    // Unspecified: HD and larger is BT.709 in practice.
                    _ if fr.height >= 720 => decode::SWS_CS_ITU709,
                    _ => decode::SWS_CS_DEFAULT,
                };
                // Fails (harmlessly) for RGB input.
                (d.sws_setColorspaceDetails)(
                    self.sws,
                    (d.sws_getCoefficients)(matrix),
                    c_int::from(self.full_range),
                    (d.sws_getCoefficients)(decode::SWS_CS_DEFAULT),
                    1,
                    0,
                    1 << 16,
                    1 << 16,
                );
            }
            self.sws_input = input;
        }
        let row = ow as usize * 3;
        let stride = (row + 63) & !63;
        let mut buf = vec![0u8; stride * oh as usize + 64];
        let dst = [buf.as_mut_ptr(), null_mut(), null_mut(), null_mut()];
        let dst_stride = [c_int::try_from(stride).unwrap_or(c_int::MAX), 0, 0, 0];
        // SAFETY: the source planes belong to `frame`; `buf` holds `oh`
        // rows of `stride` bytes plus slack.
        let ret = unsafe {
            (d.sws_scale)(
                self.sws,
                fr.data.as_ptr().cast(),
                fr.linesize.as_ptr(),
                0,
                fr.height,
                dst.as_ptr(),
                dst_stride.as_ptr(),
            )
        };
        if ret <= 0 {
            return Err(ProbeError::new(
                ProbeErrorKind::InvalidData,
                "sws_scale failed",
            ));
        }
        let mut rgb = Vec::with_capacity(row * oh as usize);
        for y in 0..oh as usize {
            rgb.extend_from_slice(&buf[y * stride..y * stride + row]);
        }
        if self.pq {
            let lut = pq_lut();
            for v in &mut rgb {
                *v = lut[usize::from(*v)];
            }
        }
        Ok(VideoFrame {
            position_ms,
            width: ow,
            height: oh,
            rgb,
        })
    }

    fn error(&self, ret: c_int, what: &str) -> ProbeError {
        if self.opts.is_cancelled() {
            return cancelled();
        }
        if let Some(e) = self.io.source().take_error() {
            return source_error(&e);
        }
        let mut buf = [0 as std::ffi::c_char; 128];
        // SAFETY: `buf` holds 128 bytes; av_strerror NUL-terminates.
        let text = unsafe {
            (self.f.av_strerror)(ret, buf.as_mut_ptr(), buf.len());
            std::ffi::CStr::from_ptr(buf.as_ptr())
                .to_string_lossy()
                .into_owned()
        };
        ProbeError::new(ProbeErrorKind::InvalidData, format!("{what}: {text}"))
    }
}

pub(crate) fn cancelled() -> ProbeError {
    ProbeError::new(ProbeErrorKind::Cancelled, CANCELLED)
}

pub(crate) fn source_error(e: &VfsError) -> ProbeError {
    if e.to_string().contains(CANCELLED) {
        cancelled()
    } else {
        ProbeError::from_vfs(e)
    }
}

/// `ts - start` in `tb` units as milliseconds.
pub(crate) fn ts_ms(ts: i64, start: i64, tb: AVRational) -> Option<u64> {
    if ts == sys::AV_NOPTS_VALUE || tb.num <= 0 || tb.den <= 0 {
        return None;
    }
    let rel = i128::from(ts) - i128::from(start);
    let ms = rel.max(0) * i128::from(tb.num) * 1000 / i128::from(tb.den);
    u64::try_from(ms).ok()
}

/// Thumbnail size for a `source` of sample aspect ratio `sar` at `width`:
/// even sides, at least 2, no upscaling.
fn out_size(source: (u32, u32), sar: f64, width: u32) -> (u32, u32) {
    let (sw, sh) = source;
    if sw == 0 || sh == 0 {
        return (2, 2);
    }
    let display = f64::from(sw) * if sar > 0.0 { sar } else { 1.0 } / f64::from(sh);
    let w = width.min(sw).max(2) & !1;
    let h = ((f64::from(w) / display).round() as u32).max(2);
    (w, (h + 1) & !1)
}

/// 8-bit PQ (SMPTE ST 2084) to SDR gamma 2.2, Reinhard-extended with
/// reference white at 203 cd/m² and 1000 cd/m² mapped to white. The
/// primaries stay BT.2020 (slightly muted colours): enough for previews.
fn pq_lut() -> &'static [u8; 256] {
    static LUT: OnceLock<[u8; 256]> = OnceLock::new();
    LUT.get_or_init(|| {
        const M1: f64 = 2610.0 / 16384.0;
        const M2: f64 = 2523.0 / 4096.0 * 128.0;
        const C1: f64 = 3424.0 / 4096.0;
        const C2: f64 = 2413.0 / 4096.0 * 32.0;
        const C3: f64 = 2392.0 / 4096.0 * 32.0;
        let white = 1000.0 / 203.0;
        let mut lut = [0u8; 256];
        for (i, out) in lut.iter_mut().enumerate() {
            let e = i as f64 / 255.0;
            let p = e.powf(1.0 / M2);
            let nits = ((p - C1).max(0.0) / (C2 - C3 * p)).powf(1.0 / M1) * 10_000.0;
            let x = nits / 203.0;
            let y = (x * (1.0 + x / (white * white)) / (1.0 + x)).clamp(0.0, 1.0);
            *out = (y.powf(1.0 / 2.2) * 255.0).round() as u8;
        }
        lut
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn thumbnail_sizes() {
        assert_eq!(out_size((1920, 1080), 1.0, 320), (320, 180));
        assert_eq!(out_size((3840, 1600), 1.0, 320), (320, 134));
        // Anamorphic DVD: 720x576 at 16:9.
        assert_eq!(out_size((720, 576), 64.0 / 45.0, 320), (320, 180));
        // No upscaling.
        assert_eq!(out_size((160, 120), 1.0, 320), (160, 120));
        assert_eq!(out_size((0, 0), 1.0, 320), (2, 2));
    }

    #[test]
    fn timestamps() {
        let tb = AVRational { num: 1, den: 1000 };
        assert_eq!(ts_ms(5000, 1000, tb), Some(4000));
        assert_eq!(ts_ms(500, 1000, tb), Some(0));
        assert_eq!(ts_ms(sys::AV_NOPTS_VALUE, 0, tb), None);
        let tb = AVRational {
            num: 1,
            den: 90_000,
        };
        assert_eq!(ts_ms(90_000 * 3, 0, tb), Some(3000));
    }

    #[test]
    fn pq_tone_map_is_monotonic() {
        let lut = pq_lut();
        assert_eq!(lut[0], 0);
        assert!(lut.windows(2).all(|w| w[0] <= w[1]));
        // 203 cd/m² (PQ ≈ 0.58) lands in the upper midtones, 1000 cd/m²
        // (PQ ≈ 0.75) at or near white.
        assert!((150..=230).contains(&lut[148]));
        assert!(lut[192] >= 250);
    }
}
