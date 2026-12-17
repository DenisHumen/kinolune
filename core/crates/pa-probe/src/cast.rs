// SPDX-License-Identifier: MPL-2.0
//! A file as an HLS stream, repacked on the fly (BUG-081): AirPlay takes
//! MP4 and HLS, but not the MKV most films come in, though the picture and
//! the sound inside are the same ones it plays. The picture is never encoded:
//! packets are copied into fragmented MP4, one segment at a time, when the receiver
//! asks for it, so nothing is written to disk and a seek anywhere is at once.
//!
//! - The segments are cut on the file's own keyframes, taken from its index
//!   (Matroska `Cues`, the AVI index). An MPEG-TS file has none: its
//!   segments start at the first keyframe after every [`SEGMENT_US`].
//! - Segments asked in order are read in one go: what was read past the end
//!   of one (sound lies ahead of the picture in a file) opens the next one,
//!   so there is no gap between them. Any other segment starts with a seek.
//! - A packet of sound belongs to the segment its time falls in, however the
//!   segment was reached.
//!
//! Sound the receiver does not play (DTS, `TrueHD`, FLAC…) is encoded again
//! ([`crate::recode`]), unless the film has another track in the same
//! language that it does.
//!
//! Dolby Vision 5 and 8 keep their configuration record; HEVC is marked
//! `hvc1`, the only mark Apple's players take.

use std::collections::VecDeque;
use std::ffi::{CStr, c_char, c_int, c_void};
use std::fmt::Write as _;
use std::ptr::{null, null_mut};
use std::sync::{Arc, Mutex, PoisonError};

use pa_player_io::ffmpeg::AvioContext;
use pa_vfs::ByteSource;

use crate::error::{ProbeError, ProbeErrorKind};
use crate::library::Ffmpeg;
use crate::recode::Recoder;
use crate::remux::dict_set;
use crate::sys::{
    AV_DISPOSITION_ATTACHED_PIC, AV_DISPOSITION_DEFAULT, AV_NOPTS_VALUE, AV_PKT_DATA_DOVI_CONF,
    AVCodecParameters, AVDOVIDecoderConfigurationRecord, AVDictionary, AVFormatContext,
    AVMEDIA_TYPE_AUDIO, AVMEDIA_TYPE_VIDEO, AVPacket, AVRational, AVStream,
};

/// A segment is at least this long, µs.
pub const SEGMENT_US: i64 = 6_000_000;
/// Added to every time: the first pictures of a film may be decoded before
/// its zero, and a fragment cannot start below zero.
const SHIFT_US: i64 = 10_000_000;
/// A last segment shorter than this joins the one before it, µs.
const MIN_TAIL_US: i64 = 1_000_000;
/// Reading past the end of a segment for the rest of its sound stops here.
const MAX_HELD: usize = 4096;

const MICROS: AVRational = AVRational {
    num: 1,
    den: 1_000_000,
};
const AVERROR_EOF: c_int = -0x2046_4F45;
const AV_PKT_FLAG_KEY: c_int = 1;
const AVINDEX_KEYFRAME: c_int = 1;
const AVSEEK_FLAG_BACKWARD: c_int = 1;

/// Sound Apple's players take in these segments (FFmpeg codec names). MP3
/// is not: AVPlayer opens it in MP4 files only.
const AUDIO: [&str; 4] = ["aac", "ac3", "eac3", "alac"];
const VIDEO: [&str; 2] = ["h264", "hevc"];

type Dict = *mut AVDictionary;

/// `AVIndexEntry`; `flags` and `size` share one bit field.
#[repr(C)]
struct AVIndexEntry {
    pos: i64,
    timestamp: i64,
    flags_size: c_int,
    min_distance: c_int,
}

/// Functions of the repacking, resolved on first use.
#[derive(Clone, Copy)]
pub(crate) struct CastApi {
    av_mallocz: unsafe extern "C" fn(usize) -> *mut c_void,
    av_rescale_q: unsafe extern "C" fn(i64, AVRational, AVRational) -> i64,
    av_packet_rescale_ts: unsafe extern "C" fn(*mut AVPacket, AVRational, AVRational),
    avcodec_parameters_copy:
        unsafe extern "C" fn(*mut AVCodecParameters, *const AVCodecParameters) -> c_int,
    av_seek_frame: unsafe extern "C" fn(*mut AVFormatContext, c_int, i64, c_int) -> c_int,
    avformat_index_get_entries_count: unsafe extern "C" fn(*const AVStream) -> c_int,
    avformat_index_get_entry: unsafe extern "C" fn(*mut AVStream, c_int) -> *const AVIndexEntry,
    avformat_alloc_output_context2: unsafe extern "C" fn(
        *mut *mut AVFormatContext,
        *const c_void,
        *const c_char,
        *const c_char,
    ) -> c_int,
    avformat_new_stream: unsafe extern "C" fn(*mut AVFormatContext, *const c_void) -> *mut AVStream,
    avformat_free_context: unsafe extern "C" fn(*mut AVFormatContext),
    avformat_write_header: unsafe extern "C" fn(*mut AVFormatContext, *mut Dict) -> c_int,
    av_interleaved_write_frame: unsafe extern "C" fn(*mut AVFormatContext, *mut AVPacket) -> c_int,
    av_write_trailer: unsafe extern "C" fn(*mut AVFormatContext) -> c_int,
    avio_open_dyn_buf: unsafe extern "C" fn(*mut *mut c_void) -> c_int,
    avio_close_dyn_buf: unsafe extern "C" fn(*mut c_void, *mut *mut u8) -> c_int,
}

impl CastApi {
    /// Resolves every function.
    ///
    /// # Safety
    ///
    /// The libraries are FFmpeg's libavutil, libavcodec and libavformat of
    /// one release line.
    pub(crate) unsafe fn load(
        avutil: &libloading::Library,
        avcodec: &libloading::Library,
        avformat: &libloading::Library,
    ) -> Result<Self, String> {
        macro_rules! sym {
            // SAFETY: the caller guarantees the library is the FFmpeg one,
            // whose function has the C type of the field it is assigned to.
            ($lib:expr, $name:literal) => {
                unsafe { crate::remux::get($lib, concat!($name, "\0")) }?
            };
        }
        Ok(Self {
            av_mallocz: sym!(avutil, "av_mallocz"),
            av_rescale_q: sym!(avutil, "av_rescale_q"),
            av_packet_rescale_ts: sym!(avcodec, "av_packet_rescale_ts"),
            avcodec_parameters_copy: sym!(avcodec, "avcodec_parameters_copy"),
            av_seek_frame: sym!(avformat, "av_seek_frame"),
            avformat_index_get_entries_count: sym!(avformat, "avformat_index_get_entries_count"),
            avformat_index_get_entry: sym!(avformat, "avformat_index_get_entry"),
            avformat_alloc_output_context2: sym!(avformat, "avformat_alloc_output_context2"),
            avformat_new_stream: sym!(avformat, "avformat_new_stream"),
            avformat_free_context: sym!(avformat, "avformat_free_context"),
            avformat_write_header: sym!(avformat, "avformat_write_header"),
            av_interleaved_write_frame: sym!(avformat, "av_interleaved_write_frame"),
            av_write_trailer: sym!(avformat, "av_write_trailer"),
            avio_open_dyn_buf: sym!(avformat, "avio_open_dyn_buf"),
            avio_close_dyn_buf: sym!(avformat, "avio_close_dyn_buf"),
        })
    }
}

/// Why a file cannot be repacked for the receiver.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CastRefusal {
    /// The picture is in a codec the receiver does not play (its name).
    Video(String),
    /// None of the sound tracks is one the receiver plays (the first one's
    /// codec).
    Audio(String),
    /// There is no way to know where the film can be cut.
    NoIndex,
}

/// A copied stream.
#[derive(Debug, Clone, Copy)]
struct Track {
    input: c_int,
    tb: AVRational,
    /// Time of one frame, µs; for a packet without a decoding time.
    frame_us: i64,
}

impl Track {
    /// # Safety
    ///
    /// `st` is a stream of an open input.
    unsafe fn of(st: *mut AVStream) -> Self {
        unsafe {
            Self {
                input: (*st).index,
                tb: (*st).time_base,
                frame_us: (*st)
                    .avg_frame_rate
                    .to_f64()
                    .map_or(40_000, |fps| (1e6 / fps) as i64),
            }
        }
    }
}

struct State {
    input: *mut AVFormatContext,
    /// The input's AVIO, closed after `input`.
    io: Option<AvioContext>,
    /// The segment `held` opens.
    next: Option<usize>,
    /// Packets read past the end of the last segment, in file order.
    held: VecDeque<*mut AVPacket>,
    eof: bool,
    /// Makes the sound the receiver plays out of one it does not.
    recoder: Option<Recoder>,
    /// What it has made and nobody has taken yet.
    made: VecDeque<*mut AVPacket>,
    init: Option<Arc<[u8]>>,
    /// The last segment made: a receiver may ask twice.
    last: Option<(usize, Arc<[u8]>)>,
}

// SAFETY: the context and the packets are used under the mutex of
// `HlsRemux` only; FFmpeg ties neither to a thread.
unsafe impl Send for State {}

/// A file repacked into HLS segments on demand.
pub struct HlsRemux {
    ff: &'static Ffmpeg,
    api: CastApi,
    state: Mutex<State>,
    video: Track,
    audio: Option<Track>,
    /// A seek may land this much after the place asked for, µs.
    slack_us: i64,
    /// AAC of an MPEG-TS file carries its description in every packet
    /// (ADTS); MP4 wants it once, in the header.
    adts: Option<[u8; 2]>,
    start_us: i64,
    /// Start of every segment, µs from the start of the film.
    starts: Vec<i64>,
    end_us: i64,
    master: String,
}

impl Drop for HlsRemux {
    fn drop(&mut self) {
        let f = &self.ff.functions;
        let state = self.state.get_mut().unwrap_or_else(PoisonError::into_inner);
        for mut p in state.held.drain(..).chain(state.made.drain(..)) {
            // SAFETY: allocated by `av_packet_alloc`, freed once here.
            unsafe { (f.av_packet_free)(&raw mut p) };
        }
        if !state.input.is_null() {
            // SAFETY: opened by `avformat_open_input`, closed once here.
            unsafe { (f.avformat_close_input)(&raw mut state.input) };
        }
        state.recoder = None;
        state.io = None;
    }
}

fn data(message: impl Into<String>) -> ProbeError {
    ProbeError::new(ProbeErrorKind::InvalidData, message)
}

/// Starts of the segments: 0 and then each keyframe at least
/// [`SEGMENT_US`] after the previous start.
fn cut(keyframes: &[i64], end_us: i64) -> Vec<i64> {
    let mut starts = vec![0];
    let mut last = 0;
    for &k in keyframes {
        if k >= end_us {
            break;
        }
        if k >= last + SEGMENT_US {
            starts.push(k);
            last = k;
        }
    }
    if starts.len() > 1 && end_us - last < MIN_TAIL_US {
        starts.pop();
    }
    starts
}

/// Length of the ADTS header of an AAC packet and the `AudioSpecificConfig`
/// it stands for.
fn adts(packet: &[u8]) -> Option<(usize, [u8; 2])> {
    let h: &[u8; 7] = packet.first_chunk()?;
    if h[0] != 0xFF || h[1] & 0xF6 != 0xF0 {
        return None;
    }
    let object = (h[2] >> 6) + 1;
    let rate = (h[2] >> 2) & 0x0F;
    let channels = ((h[2] & 1) << 2) | (h[3] >> 6);
    let header = if h[1] & 1 == 1 { 7 } else { 9 };
    Some((
        header,
        [(object << 3) | (rate >> 1), (rate << 7) | (channels << 3)],
    ))
}

/// # Safety
///
/// `pkt` is a packet FFmpeg filled in.
unsafe fn packet_bytes<'a>(pkt: *const AVPacket) -> &'a [u8] {
    unsafe {
        if (*pkt).data.is_null() || (*pkt).size <= 0 {
            &[]
        } else {
            std::slice::from_raw_parts((*pkt).data, (*pkt).size as usize)
        }
    }
}

/// Splits what the muxer wrote into the header (`ftyp`, `moov`) and the
/// fragments. `None` when it is not a whole number of boxes.
fn split(mp4: &[u8]) -> Option<(Vec<u8>, Vec<u8>)> {
    let (mut head, mut rest) = (Vec::new(), Vec::new());
    let mut at = 0usize;
    while at < mp4.len() {
        let b = mp4.get(at..at + 8)?;
        let mut size = u64::from(u32::from_be_bytes(b[..4].try_into().ok()?));
        if size == 1 {
            size = u64::from_be_bytes(mp4.get(at + 8..at + 16)?.try_into().ok()?);
        }
        let end = at.checked_add(usize::try_from(size).ok()?)?;
        let whole = mp4.get(at..end)?;
        if whole.len() < 8 {
            return None;
        }
        match &b[4..8] {
            b"ftyp" | b"moov" => head.extend_from_slice(whole),
            b"moof" | b"mdat" => rest.extend_from_slice(whole),
            _ => {}
        }
        at = end;
    }
    (!head.is_empty() && !rest.is_empty()).then_some((head, rest))
}

/// `CODECS` of H.264 from its `avcC` record.
fn avc_codec(extra: &[u8]) -> Option<String> {
    let [1, profile, compat, level, ..] = *extra else {
        return None;
    };
    Some(format!("avc1.{profile:02X}{compat:02X}{level:02X}"))
}

/// `CODECS` of HEVC from its `hvcC` record (ISO/IEC 14496-15, annex E).
fn hevc_codec(extra: &[u8]) -> Option<String> {
    let head: &[u8; 13] = extra.first_chunk()?;
    if head[0] != 1 {
        return None;
    }
    let space = ["", "A", "B", "C"][usize::from(head[1] >> 6)];
    let tier = if head[1] & 0x20 == 0 { 'L' } else { 'H' };
    let compat = u32::from_be_bytes([head[2], head[3], head[4], head[5]]).reverse_bits();
    let mut out = format!(
        "hvc1.{space}{}.{compat:X}.{tier}{}",
        head[1] & 0x1F,
        head[12]
    );
    let constraints = &head[6..12];
    let used = constraints
        .iter()
        .rposition(|&b| b != 0)
        .map_or(0, |i| i + 1);
    for b in &constraints[..used] {
        let _ = write!(out, ".{b:X}");
    }
    Some(out)
}

fn audio_codec(name: &str) -> Option<&'static str> {
    Some(match name {
        "aac" => "mp4a.40.2",
        "ac3" => "ac-3",
        "eac3" => "ec-3",
        "alac" => "alac",
        _ => return None,
    })
}

impl HlsRemux {
    /// Opens `source` and finds where it can be cut.
    ///
    /// # Errors
    ///
    /// `Ok(Err(_))` when the file is fine but the receiver does not play
    /// what is in it; [`ProbeErrorKind::LibraryUnavailable`] without FFmpeg
    /// or a needed function; [`ProbeErrorKind::InvalidData`] and
    /// [`ProbeErrorKind::Source`] for the file itself.
    pub fn open(
        ff: &'static Ffmpeg,
        source: Arc<dyn ByteSource>,
    ) -> Result<Result<Self, CastRefusal>, ProbeError> {
        let api = *ff.cast_api()?;
        let size = source.size();
        // SAFETY: the AVIO functions come from this loaded FFmpeg.
        let io = unsafe { AvioContext::new(ff.functions.avio_api(), source, 256 * 1024) }
            .map_err(|e| ProbeError::new(ProbeErrorKind::LibraryUnavailable, e.to_string()))?;
        let mut this = Self {
            ff,
            api,
            state: Mutex::new(State {
                input: null_mut(),
                io: Some(io),
                next: None,
                held: VecDeque::new(),
                eof: false,
                recoder: None,
                made: VecDeque::new(),
                init: None,
                last: None,
            }),
            video: Track {
                input: -1,
                tb: MICROS,
                frame_us: 0,
            },
            audio: None,
            slack_us: 0,
            adts: None,
            start_us: 0,
            starts: Vec::new(),
            end_us: 0,
            master: String::new(),
        };
        // SAFETY: the calls follow the libavformat contract; struct fields
        // are read through the prefixes mirrored in `sys`.
        let refusal = unsafe { this.prepare(size) }?;
        Ok(match refusal {
            Some(r) => Err(r),
            None => Ok(this),
        })
    }

    unsafe fn prepare(&mut self, size: u64) -> Result<Option<CastRefusal>, ProbeError> {
        let f = self.ff.functions;
        let api = self.api;
        let state = self.state.get_mut().unwrap_or_else(PoisonError::into_inner);
        unsafe {
            state.input = (f.avformat_alloc_context)();
            if state.input.is_null() {
                return Err(data("cast: out of memory"));
            }
            (*state.input).pb = state.io.as_ref().map_or(null_mut(), AvioContext::as_ptr);
            let ret = (f.avformat_open_input)(&raw mut state.input, null(), null(), null_mut());
            if ret < 0 {
                return Err(error(self.ff, "open", ret));
            }
            let ret = (f.avformat_find_stream_info)(state.input, null_mut());
            if ret < 0 {
                return Err(error(self.ff, "read stream info", ret));
            }
        }
        let input = state.input;
        let streams: Vec<*mut AVStream> = unsafe {
            (0..(*input).nb_streams as usize)
                .map(|i| *(*input).streams.add(i))
                .collect()
        };
        let name = |st: *mut AVStream| unsafe {
            let p = (f.avcodec_get_name)((*(*st).codecpar).codec_id);
            if p.is_null() {
                String::new()
            } else {
                CStr::from_ptr(p).to_string_lossy().into_owned()
            }
        };
        let kind = |st: *mut AVStream| unsafe { (*(*st).codecpar).codec_type };

        let Some(video) = streams.iter().copied().find(|&st| {
            kind(st) == AVMEDIA_TYPE_VIDEO
                && unsafe { (*st).disposition } & AV_DISPOSITION_ATTACHED_PIC == 0
        }) else {
            return Err(data("cast: no video"));
        };
        let video_name = name(video);
        if !VIDEO.contains(&video_name.as_str()) {
            return Ok(Some(CastRefusal::Video(video_name)));
        }
        let sounds: Vec<_> = streams
            .iter()
            .copied()
            .filter(|&st| kind(st) == AVMEDIA_TYPE_AUDIO)
            .collect();
        let plays = |st: &&*mut AVStream| AUDIO.contains(&name(**st).as_str());
        // The track a player would start with. When the receiver does not
        // play it, another one in the same language (a disc often has an
        // AC-3 copy); never one in a language nobody chose.
        let main = sounds
            .iter()
            .find(|&&st| unsafe { (*st).disposition } & AV_DISPOSITION_DEFAULT != 0)
            .or(sounds.first())
            .copied();
        let language = |st: *mut AVStream| unsafe {
            crate::probe::dict_map(&f, (*st).metadata).remove("language")
        };
        let mut audio = main;
        if let Some(main) = main
            && !plays(&&main)
        {
            let same = sounds
                .iter()
                .filter(plays)
                .find(|&&st| language(st) == language(main));
            if let Some(&same) = same {
                audio = Some(same);
            } else {
                let start_us = unsafe { (*input).start_time };
                let start_us = if start_us == AV_NOPTS_VALUE {
                    0
                } else {
                    start_us
                };
                state.recoder = unsafe { Recoder::open(self.ff, main, start_us) }?;
                if state.recoder.is_none() {
                    let Some(&other) = sounds.iter().find(plays) else {
                        return Ok(Some(CastRefusal::Audio(name(main))));
                    };
                    audio = Some(other);
                }
            }
        }
        let audio_name = match &state.recoder {
            Some(r) => Some(r.codec().to_owned()),
            None => audio.map(name),
        };

        // SAFETY: streams of the open input.
        unsafe {
            self.video = Track::of(video);
            self.audio = audio.map(|st| Track::of(st));
        }
        if let (Some(track), Some(r)) = (&mut self.audio, &state.recoder) {
            track.tb = r.time_base();
        }
        unsafe {
            self.start_us = match (*input).start_time {
                AV_NOPTS_VALUE => 0,
                t => t,
            };
            self.end_us = (*input).duration.max(0);
        }
        if self.end_us == 0 {
            return Ok(Some(CastRefusal::NoIndex));
        }

        // A Matroska file reads its index on the first seek.
        let keyframes: Vec<i64> = unsafe {
            (api.av_seek_frame)(input, self.video.input, 0, AVSEEK_FLAG_BACKWARD);
            let n = (api.avformat_index_get_entries_count)(video);
            (0..n)
                .filter_map(|i| (api.avformat_index_get_entry)(video, i).as_ref())
                .filter(|e| e.flags_size & AVINDEX_KEYFRAME != 0 && e.timestamp != AV_NOPTS_VALUE)
                .map(|e| (api.av_rescale_q)(e.timestamp, self.video.tb, MICROS) - self.start_us)
                .collect()
        };
        let container = unsafe {
            let p = (*(*input).iformat).name;
            CStr::from_ptr(p).to_string_lossy().into_owned()
        };
        self.starts = if container == "mpegts" {
            // Found by bisection over decoding times, not by an index.
            self.slack_us = 3_000_000;
            let steps: Vec<i64> = (1..=self.end_us / SEGMENT_US)
                .map(|i| i * SEGMENT_US)
                .collect();
            cut(&steps, self.end_us)
        } else {
            // One entry for a whole film is an index nobody wrote: the first
            // keyframe, met while opening.
            let covered = keyframes.last().is_some_and(|&k| k > self.end_us / 2);
            if !covered && self.end_us > 2 * SEGMENT_US {
                return Ok(Some(CastRefusal::NoIndex));
            }
            cut(&keyframes, self.end_us)
        };
        if let Some(audio) = self.audio {
            let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            let adts = unsafe { self.first_adts(state.input, audio) }?;
            drop(state);
            self.adts = adts;
        }
        self.master = unsafe { self.describe(size, video, &video_name, audio_name) };
        Ok(None)
    }

    /// The description of ADTS sound, from its first packet; `None` for
    /// sound that is not ADTS.
    unsafe fn first_adts(
        &self,
        input: *mut AVFormatContext,
        audio: Track,
    ) -> Result<Option<[u8; 2]>, ProbeError> {
        let f = self.ff.functions;
        unsafe {
            let par = (*(*(*input).streams.add(audio.input as usize))).codecpar;
            let name = CStr::from_ptr((f.avcodec_get_name)((*par).codec_id));
            if name != c"aac" || (*par).extradata_size > 0 {
                return Ok(None);
            }
            let mut pkt = (f.av_packet_alloc)();
            if pkt.is_null() {
                return Err(data("cast: out of memory"));
            }
            let mut found = None;
            // Sound starts within the first seconds of any film.
            for _ in 0..MAX_HELD {
                if (f.av_read_frame)(input, pkt) < 0 {
                    break;
                }
                let mine = (*pkt).stream_index == audio.input;
                if mine && let Some((_, config)) = adts(packet_bytes(pkt)) {
                    found = Some(config);
                }
                (f.av_packet_unref)(pkt);
                if mine {
                    break;
                }
            }
            (f.av_packet_free)(&raw mut pkt);
            Ok(found)
        }
    }

    /// The master playlist: an Apple TV shows HDR only when it is told.
    unsafe fn describe(
        &self,
        size: u64,
        video: *mut AVStream,
        video_name: &str,
        audio_name: Option<String>,
    ) -> String {
        let par = unsafe { (*video).codecpar };
        let extra = unsafe {
            if (*par).extradata.is_null() || (*par).extradata_size <= 0 {
                &[][..]
            } else {
                std::slice::from_raw_parts((*par).extradata, (*par).extradata_size as usize)
            }
        };
        let dovi = unsafe { dolby_vision(par) };
        let mut codec = if video_name == "hevc" {
            hevc_codec(extra)
        } else {
            avc_codec(extra)
        };
        let mut extra_codec = None;
        match dovi {
            Some((5, level, _)) => codec = Some(format!("dvh1.05.{level:02}")),
            Some((8, level, 1)) => extra_codec = Some(format!("dvh1.08.{level:02}/db1p")),
            Some((8, level, 4)) => extra_codec = Some(format!("dvh1.08.{level:02}/db4h")),
            _ => {}
        }
        let range = match unsafe { (*par).color_trc } {
            _ if dovi.is_some_and(|d| d.0 == 5) => "PQ",
            16 => "PQ",
            18 => "HLG",
            _ => "SDR",
        };
        let seconds = (self.end_us / 1_000_000).max(1) as u64;
        let mut out = String::from("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n");
        // A receiver complains about a segment above the peak; nobody knows
        // it without reading the film, so it is told a generous one.
        let average = (size.saturating_mul(8) / seconds).max(1);
        let _ = write!(
            out,
            "#EXT-X-STREAM-INF:BANDWIDTH={},AVERAGE-BANDWIDTH={average}",
            average * 3 + 1_000_000
        );
        if let Some(codec) = codec {
            let sound = audio_name.as_deref().and_then(audio_codec);
            let _ = write!(out, ",CODECS=\"{codec}");
            if let Some(sound) = sound {
                let _ = write!(out, ",{sound}");
            }
            out.push('"');
        }
        if let Some(x) = extra_codec {
            let _ = write!(out, ",SUPPLEMENTAL-CODECS=\"{x}\"");
        }
        let (w, h) = unsafe { ((*par).width, (*par).height) };
        if w > 0 && h > 0 {
            let _ = write!(out, ",RESOLUTION={w}x{h}");
        }
        if let Some(fps) = unsafe { (*video).avg_frame_rate }.to_f64() {
            let _ = write!(out, ",FRAME-RATE={fps:.3}");
        }
        let _ = writeln!(out, ",VIDEO-RANGE={range}\nindex.m3u8");
        out
    }

    /// The playlist a receiver opens; it names `index.m3u8`.
    #[must_use]
    pub fn master(&self) -> &str {
        &self.master
    }

    /// Number of segments.
    #[must_use]
    pub fn segments(&self) -> usize {
        self.starts.len()
    }

    fn end_of(&self, n: usize) -> i64 {
        self.starts.get(n + 1).copied().unwrap_or(self.end_us)
    }

    /// `index.m3u8`: `init.mp4` and `0.m4s` … with their lengths.
    #[must_use]
    pub fn playlist(&self) -> String {
        let length = |n: usize| self.end_of(n) - self.starts[n];
        let longest = (0..self.starts.len()).map(length).max().unwrap_or(0);
        let mut out = String::from("#EXTM3U\n#EXT-X-VERSION:7\n");
        let _ = writeln!(
            out,
            "#EXT-X-TARGETDURATION:{}",
            longest.max(SEGMENT_US).unsigned_abs().div_ceil(1_000_000)
        );
        out.push_str("#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n");
        out.push_str("#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"init.mp4\"\n");
        for n in 0..self.starts.len() {
            let us = length(n);
            let _ = writeln!(
                out,
                "#EXTINF:{}.{:06},\n{n}.m4s",
                us / 1_000_000,
                us % 1_000_000
            );
        }
        out.push_str("#EXT-X-ENDLIST\n");
        out
    }

    /// `init.mp4`. Made with the first segment asked for, or with the first
    /// one of the film.
    ///
    /// # Errors
    ///
    /// As [`segment`](Self::segment).
    pub fn init(&self) -> Result<Arc<[u8]>, ProbeError> {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if state.init.is_none() {
            self.make(&mut state, 0)?;
        }
        state.init.clone().ok_or_else(|| data("cast: no header"))
    }

    /// `n.m4s`.
    ///
    /// # Errors
    ///
    /// [`ProbeErrorKind::Source`] when the file cannot be read now,
    /// [`ProbeErrorKind::InvalidData`] for a segment that does not exist or
    /// a broken file.
    pub fn segment(&self, n: usize) -> Result<Arc<[u8]>, ProbeError> {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some((last, bytes)) = &state.last
            && *last == n
        {
            return Ok(Arc::clone(bytes));
        }
        self.make(&mut state, n)
    }

    fn make(&self, state: &mut State, n: usize) -> Result<Arc<[u8]>, ProbeError> {
        if n >= self.starts.len() {
            return Err(data("cast: no such segment"));
        }
        // SAFETY: the state is ours alone under the lock; the calls follow
        // the libavformat contract.
        let made = unsafe { self.write(state, n) };
        if made.is_err() {
            // Whatever was read is not where the next segment starts.
            state.next = None;
        }
        let (head, body) = made?;
        if state.init.is_none() {
            state.init = Some(head.into());
        }
        let body: Arc<[u8]> = body.into();
        state.last = Some((n, Arc::clone(&body)));
        Ok(body)
    }

    unsafe fn write(&self, state: &mut State, n: usize) -> Result<(Vec<u8>, Vec<u8>), ProbeError> {
        let f = self.ff.functions;
        let api = self.api;
        let (from, to) = (self.starts[n], self.end_of(n));
        let is_last = n + 1 == self.starts.len();
        if state.next != Some(n) {
            for mut p in state.held.drain(..) {
                unsafe { (f.av_packet_free)(&raw mut p) };
            }
            let ts = unsafe {
                (api.av_rescale_q)(
                    (from - self.slack_us).max(0) + self.start_us,
                    MICROS,
                    self.video.tb,
                )
            };
            let ret = unsafe {
                (api.av_seek_frame)(state.input, self.video.input, ts, AVSEEK_FLAG_BACKWARD)
            };
            if ret < 0 {
                return Err(error(self.ff, "seek", ret));
            }
            state.eof = false;
            for mut p in state.made.drain(..) {
                unsafe { (f.av_packet_free)(&raw mut p) };
            }
            if let Some(r) = &mut state.recoder {
                r.seek(from)?;
            }
        }
        state.next = None;

        let mut out = unsafe { Muxer::new(self, state) }?;
        let mut pending: VecDeque<*mut AVPacket> = std::mem::take(&mut state.held);
        let (mut started, mut closed) = (n == 0, false);
        let mut sound_done = self.audio.is_none();
        let mut failed = None;
        while !(closed && sound_done) && state.held.len() < MAX_HELD {
            let mut pkt = match pending.pop_front() {
                Some(p) => p,
                None if state.eof && state.made.is_empty() => break,
                None => match unsafe { self.read(state) } {
                    Ok(Some(p)) => p,
                    Ok(None) => break,
                    Err(e) => {
                        failed = Some(e);
                        break;
                    }
                },
            };
            let (stream, key) =
                unsafe { ((*pkt).stream_index, (*pkt).flags & AV_PKT_FLAG_KEY != 0) };
            let is_video = stream == self.video.input;
            let track = if is_video {
                self.video
            } else {
                self.audio.unwrap_or(self.video)
            };
            let us = unsafe { self.time(pkt, track) };
            // Times in an index are rounded to the container's clock.
            let reached = |at: i64| us.is_some_and(|us| us >= at - 2_000);
            let (mine, hold) = if is_video {
                if !started {
                    started = key && reached(from);
                }
                closed = closed || (started && !is_last && key && reached(to));
                (started && !closed, closed)
            } else {
                let late = !is_last && us.is_some_and(|us| us >= to);
                sound_done = sound_done || late;
                (!late && us.is_some_and(|us| us >= from || n == 0), late)
            };
            if hold {
                state.held.push_back(pkt);
            } else if mine {
                if let Err(e) = unsafe { out.put(pkt, is_video, track) } {
                    failed = Some(e);
                    unsafe { (f.av_packet_free)(&raw mut pkt) };
                    break;
                }
                unsafe { (f.av_packet_free)(&raw mut pkt) };
            } else {
                unsafe { (f.av_packet_free)(&raw mut pkt) };
            }
        }
        // What was held before and not looked at comes first in the file.
        while let Some(p) = pending.pop_front() {
            state.held.push_back(p);
        }
        if let Some(e) = failed {
            return Err(e);
        }
        let bytes = unsafe { out.finish() }?;
        state.next = Some(n + 1);
        split(&bytes).ok_or_else(|| data("cast: an empty segment"))
    }

    /// The next packet of a copied stream; `None` at the end of the file.
    unsafe fn read(&self, state: &mut State) -> Result<Option<*mut AVPacket>, ProbeError> {
        let f = self.ff.functions;
        let mut pkt = null_mut();
        loop {
            if let Some(made) = state.made.pop_front() {
                unsafe {
                    (f.av_packet_free)(&raw mut pkt);
                    (*made).stream_index = self.audio.map_or(0, |a| a.input);
                }
                return Ok(Some(made));
            }
            if state.eof {
                return Ok(None);
            }
            if pkt.is_null() {
                pkt = unsafe { (f.av_packet_alloc)() };
                if pkt.is_null() {
                    return Err(data("cast: out of memory"));
                }
            }
            let ret = unsafe { (f.av_read_frame)(state.input, pkt) };
            if ret < 0 {
                unsafe { (f.av_packet_free)(&raw mut pkt) };
                if ret != AVERROR_EOF {
                    return Err(error(self.ff, "read", ret));
                }
                state.eof = true;
                if let Some(r) = &mut state.recoder {
                    unsafe { r.push(None, &mut state.made) }?;
                }
                continue;
            }
            let i = unsafe { (*pkt).stream_index };
            let sound = self.audio.is_some_and(|a| a.input == i);
            if let (true, Some(r)) = (sound, &mut state.recoder) {
                let pushed = unsafe { r.push(Some(pkt), &mut state.made) };
                unsafe { (f.av_packet_unref)(pkt) };
                if let Err(e) = pushed {
                    unsafe { (f.av_packet_free)(&raw mut pkt) };
                    return Err(e);
                }
                continue;
            }
            if i == self.video.input || sound {
                return Ok(Some(pkt));
            }
            unsafe { (f.av_packet_unref)(pkt) };
        }
    }

    /// When the packet is shown, µs from the start of the film.
    unsafe fn time(&self, pkt: *mut AVPacket, track: Track) -> Option<i64> {
        let ts = unsafe {
            match (*pkt).pts {
                AV_NOPTS_VALUE => (*pkt).dts,
                t => t,
            }
        };
        (ts != AV_NOPTS_VALUE)
            .then(|| unsafe { (self.api.av_rescale_q)(ts, track.tb, MICROS) } - self.start_us)
    }
}

/// `(profile, level, compatibility)` of a Dolby Vision record.
unsafe fn dolby_vision(par: *const AVCodecParameters) -> Option<(u8, u8, u8)> {
    unsafe {
        for i in 0..usize::try_from((*par).nb_coded_side_data).unwrap_or(0) {
            let sd = &*(*par).coded_side_data.add(i);
            if sd.type_ == AV_PKT_DATA_DOVI_CONF
                && sd.size >= std::mem::size_of::<AVDOVIDecoderConfigurationRecord>()
            {
                let r = &*sd.data.cast::<AVDOVIDecoderConfigurationRecord>();
                return Some((r.dv_profile, r.dv_level, r.dv_bl_signal_compatibility_id));
            }
        }
    }
    None
}

fn error(ff: &Ffmpeg, what: &str, ret: c_int) -> ProbeError {
    let mut buf = [0 as c_char; 128];
    // SAFETY: `buf` holds 128 bytes; av_strerror NUL-terminates.
    let text = unsafe {
        (ff.functions.av_strerror)(ret, buf.as_mut_ptr(), buf.len());
        CStr::from_ptr(buf.as_ptr()).to_string_lossy().into_owned()
    };
    ProbeError::new(ProbeErrorKind::Source, format!("cast: {what}: {text}"))
}

/// One segment being written into memory.
struct Muxer<'a> {
    remux: &'a HlsRemux,
    ctx: *mut AVFormatContext,
    /// Last decoding time of the picture and the sound, in their output
    /// clocks.
    dts: [Option<i64>; 2],
}

impl Drop for Muxer<'_> {
    fn drop(&mut self) {
        // SAFETY: the buffer is closed and freed once, then the context.
        unsafe {
            if !(*self.ctx).pb.is_null() {
                let mut buf = null_mut();
                (self.remux.api.avio_close_dyn_buf)((*self.ctx).pb, &raw mut buf);
                (self.remux.ff.functions.av_free)(buf.cast());
                (*self.ctx).pb = null_mut();
            }
            (self.remux.api.avformat_free_context)(self.ctx);
        }
    }
}

impl<'a> Muxer<'a> {
    unsafe fn new(remux: &'a HlsRemux, state: &State) -> Result<Self, ProbeError> {
        let input = state.input;
        let api = remux.api;
        let f = remux.ff.functions;
        let mut ctx = null_mut();
        let ret = unsafe {
            (api.avformat_alloc_output_context2)(&raw mut ctx, null(), c"mp4".as_ptr(), null())
        };
        if ret < 0 || ctx.is_null() {
            return Err(error(remux.ff, "create a segment", ret.min(-1)));
        }
        let this = Self {
            remux,
            ctx,
            dts: [None; 2],
        };
        let mut unofficial = false;
        for track in [Some(remux.video), remux.audio].into_iter().flatten() {
            unsafe {
                let st = (api.avformat_new_stream)(ctx, null());
                if st.is_null() {
                    return Err(data("cast: out of memory"));
                }
                let from = *(*input).streams.add(track.input as usize);
                let ret = (api.avcodec_parameters_copy)((*st).codecpar, (*from).codecpar);
                if ret < 0 {
                    return Err(error(remux.ff, "copy codec parameters", ret));
                }
                let par = (*st).codecpar;
                if track.input != remux.video.input
                    && let Some(r) = &state.recoder
                    && !r.describe(par)
                {
                    return Err(data("cast: the new sound has no description"));
                }
                (*par).codec_tag = 0;
                (*st).time_base = track.tb;
                (*st).avg_frame_rate = (*from).avg_frame_rate;
                let name = CStr::from_ptr((f.avcodec_get_name)((*par).codec_id));
                if name == c"aac"
                    && let Some(config) = remux.adts
                {
                    // 64 bytes of padding, as FFmpeg asks.
                    let p = (api.av_mallocz)(config.len() + 64).cast::<u8>();
                    if p.is_null() {
                        return Err(data("cast: out of memory"));
                    }
                    p.copy_from_nonoverlapping(config.as_ptr(), config.len());
                    (*par).extradata = p;
                    (*par).extradata_size = config.len() as c_int;
                }
                if name == c"hevc" {
                    let dv = dolby_vision(par);
                    unofficial = dv.is_some_and(|d| matches!(d.0, 5 | 8));
                    let tag = if dv.is_some_and(|d| d.0 == 5) {
                        b"dvh1"
                    } else {
                        b"hvc1"
                    };
                    (*par).codec_tag = u32::from_le_bytes(*tag);
                }
            }
        }
        let mut opts: Dict = null_mut();
        let ret = unsafe {
            dict_set(
                &f,
                &raw mut opts,
                "movflags",
                "+frag_custom+delay_moov+default_base_moof+frag_discont+skip_trailer",
            )?;
            dict_set(&f, &raw mut opts, "use_editlist", "0")?;
            dict_set(&f, &raw mut opts, "avoid_negative_ts", "disabled")?;
            if unofficial {
                // Writes the Dolby Vision record.
                dict_set(&f, &raw mut opts, "strict", "unofficial")?;
            }
            let ret = (api.avio_open_dyn_buf)(&raw mut (*ctx).pb);
            if ret < 0 {
                ret
            } else {
                (api.avformat_write_header)(ctx, &raw mut opts)
            }
        };
        unsafe { (f.av_dict_free)(&raw mut opts) };
        if ret < 0 {
            return Err(error(remux.ff, "write header", ret));
        }
        Ok(this)
    }

    /// Writes `pkt`; its contents are gone afterwards.
    unsafe fn put(
        &mut self,
        pkt: *mut AVPacket,
        is_video: bool,
        track: Track,
    ) -> Result<(), ProbeError> {
        let api = self.remux.api;
        let slot = usize::from(!is_video);
        unsafe {
            if !is_video
                && self.remux.adts.is_some()
                && let Some((header, _)) = adts(packet_bytes(pkt))
                && (*pkt).size as usize > header
            {
                (*pkt).data = (*pkt).data.add(header);
                (*pkt).size -= header as c_int;
            }
            let out = *(*self.ctx).streams.add(slot);
            let shift = (api.av_rescale_q)(SHIFT_US - self.remux.start_us, MICROS, track.tb);
            for ts in [&raw mut (*pkt).pts, &raw mut (*pkt).dts] {
                if *ts != AV_NOPTS_VALUE {
                    *ts += shift;
                }
            }
            (api.av_packet_rescale_ts)(pkt, track.tb, (*out).time_base);
            let frame = (api.av_rescale_q)(track.frame_us, MICROS, (*out).time_base).max(1);
            if (*pkt).dts == AV_NOPTS_VALUE {
                // Matroska has no decoding times; right after a seek FFmpeg
                // cannot tell them yet.
                (*pkt).dts = match self.dts[slot] {
                    Some(last) => last + if is_video { frame } else { 1 },
                    None if is_video => (*pkt).pts - 2 * frame,
                    None => (*pkt).pts,
                };
            }
            if let Some(last) = self.dts[slot]
                && (*pkt).dts <= last
            {
                (*pkt).dts = last + 1;
            }
            if (*pkt).pts == AV_NOPTS_VALUE || (*pkt).pts < (*pkt).dts {
                (*pkt).pts = (*pkt).dts;
            }
            self.dts[slot] = Some((*pkt).dts);
            (*pkt).stream_index = slot as c_int;
            let ret = (api.av_interleaved_write_frame)(self.ctx, pkt);
            if ret < 0 {
                return Err(error(self.remux.ff, "write a packet", ret));
            }
        }
        Ok(())
    }

    unsafe fn finish(self) -> Result<Vec<u8>, ProbeError> {
        let api = self.remux.api;
        if self.dts == [None; 2] {
            return Err(data("cast: nothing in the segment"));
        }
        unsafe {
            let ret = (api.av_write_trailer)(self.ctx);
            if ret < 0 {
                return Err(error(self.remux.ff, "finish a segment", ret));
            }
            let mut buf = null_mut();
            let len = (api.avio_close_dyn_buf)((*self.ctx).pb, &raw mut buf);
            (*self.ctx).pb = null_mut();
            let bytes = if buf.is_null() || len <= 0 {
                Vec::new()
            } else {
                std::slice::from_raw_parts(buf, len as usize).to_vec()
            };
            (self.remux.ff.functions.av_free)(buf.cast());
            Ok(bytes)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn segments_start_on_keyframes() {
        let s = 1_000_000;
        assert_eq!(
            cut(&[0, 2 * s, 5 * s, 7 * s, 9 * s, 14 * s], 20 * s),
            [0, 7 * s, 14 * s]
        );
        // A tail of half a second joins the segment before it.
        assert_eq!(cut(&[0, 6 * s, 12 * s], 12 * s + 500_000), [0, 6 * s]);
        assert_eq!(cut(&[], 3 * s), [0]);
    }

    #[test]
    fn codec_names() {
        assert_eq!(
            avc_codec(&[1, 0x64, 0, 0x28, 0xFF]).as_deref(),
            Some("avc1.640028")
        );
        // Main 10, high tier off, level 5.1, progressive.
        let hvcc = [1, 0x02, 0x20, 0, 0, 0, 0xB0, 0, 0, 0, 0, 0, 153, 0xF0, 0, 0];
        assert_eq!(hevc_codec(&hvcc).as_deref(), Some("hvc1.2.4.L153.B0"));
        assert_eq!(hevc_codec(&[0; 20]), None);
        assert_eq!(avc_codec(&[0, 0, 0, 1, 0x67]), None, "an MPEG-TS header");
    }

    #[test]
    fn adts_tells_the_config() {
        // AAC LC, 48 kHz, stereo, no checksum.
        let h = [0xFF, 0xF1, 0x4C, 0x80, 0x10, 0x1F, 0xFC, 0x21];
        assert_eq!(adts(&h), Some((7, [0x11, 0x90])));
        assert_eq!(adts(&[0xFF, 0xF0, 0x4C, 0x80, 0, 0, 0]).unwrap().0, 9);
        assert_eq!(adts(&[0x21, 0x10, 0x04, 0, 0, 0, 0]), None);
    }

    #[test]
    fn the_header_is_taken_off() {
        let b = |name: &[u8; 4], len: u32| {
            let mut v = (len + 8).to_be_bytes().to_vec();
            v.extend_from_slice(name);
            v.resize(len as usize + 8, 7);
            v
        };
        let mp4 = [b(b"ftyp", 4), b(b"moov", 9), b(b"moof", 5), b(b"mdat", 11)].concat();
        let (head, body) = split(&mp4).unwrap();
        assert_eq!(head.len(), 12 + 17);
        assert_eq!(body.len(), 13 + 19);
        assert!(split(&mp4[..20]).is_none());
        assert!(split(&b(b"ftyp", 4)).is_none());
    }
}
