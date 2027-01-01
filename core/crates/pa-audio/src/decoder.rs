// SPDX-License-Identifier: MPL-2.0
//! Where samples come from: a [`TrackDecoder`] per track, opened by a
//! [`DecoderFactory`]. [`FfmpegDecoders`] decodes with our LGPL FFmpeg
//! through `pa-probe`; [`MemoryDecoders`] plays PCM held in memory (tests,
//! generated sounds).

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use pa_dsd::{DsdFile, DsdWav, Form};
use pa_probe::{AudioOptions, AudioReader, Ffmpeg};
use pa_vfs::ByteSource;

use crate::error::AudioError;
use crate::tags::TrackTags;

/// Rate and channel count of decoded samples.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SourceFormat {
    /// Samples per second.
    pub sample_rate: u32,
    /// Interleaved channels.
    pub channels: usize,
}

/// One entry of the play queue.
#[derive(Clone)]
pub struct Track {
    /// Caller's id, echoed in events.
    pub id: String,
    /// The file.
    pub source: Arc<dyn ByteSource>,
    /// Album key overriding the tags' album for crossfade and ReplayGain
    /// decisions (for example the library's album id); `None` uses the
    /// album and album artist tags.
    pub album: Option<String>,
}

impl std::fmt::Debug for Track {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Track")
            .field("id", &self.id)
            .field("album", &self.album)
            .finish_non_exhaustive()
    }
}

impl Track {
    /// A track with no album override.
    #[must_use]
    pub fn new(id: impl Into<String>, source: Arc<dyn ByteSource>) -> Self {
        Self {
            id: id.into(),
            source,
            album: None,
        }
    }
}

/// Frames of `at` at `rate`.
pub(crate) fn frames_at(at: Duration, rate: u32) -> u64 {
    u64::try_from(at.as_nanos() * u128::from(rate) / 1_000_000_000).unwrap_or(u64::MAX)
}

/// Decodes one track in order, from its start or from where
/// [`seek`](Self::seek) went.
pub trait TrackDecoder {
    /// Tags of the track.
    fn tags(&self) -> &TrackTags;

    /// Appends the next block of interleaved `f32` samples to `out` and
    /// returns their format, or `None` at the end of the track.
    ///
    /// # Errors
    ///
    /// [`AudioError::Decode`] if the track cannot be read any further.
    fn read(&mut self, out: &mut Vec<f32>) -> Result<Option<SourceFormat>, AudioError>;

    /// Moves to `to` from the start of the track; the next
    /// [`read`](Self::read) goes on from there.
    ///
    /// # Errors
    ///
    /// [`AudioError::Decode`] if the track cannot be sought.
    fn seek(&mut self, to: Duration) -> Result<(), AudioError>;

    /// Length of the track, if it is known.
    fn duration(&self) -> Option<Duration> {
        None
    }
}

/// Opens tracks. Called on the engine's decoding thread.
pub trait DecoderFactory: Send + Sync {
    /// Opens `track` for decoding from its start.
    ///
    /// # Errors
    ///
    /// [`AudioError::Decode`] if it cannot be opened.
    fn open(&self, track: &Track) -> Result<Box<dyn TrackDecoder>, AudioError>;
}

/// Decoding with our LGPL FFmpeg, loaded at run time by `pa-probe`.
#[derive(Debug, Clone, Copy)]
pub struct FfmpegDecoders {
    ffmpeg: &'static Ffmpeg,
}

impl FfmpegDecoders {
    /// With the process-wide FFmpeg (`PA_FFMPEG_LIB_DIR` or the platform
    /// loader).
    ///
    /// # Errors
    ///
    /// [`AudioError::Decode`] if FFmpeg cannot be loaded.
    pub fn shared() -> Result<Self, AudioError> {
        Ok(Self {
            ffmpeg: Ffmpeg::shared()?,
        })
    }

    /// With an FFmpeg the caller keeps alive for the whole process.
    #[must_use]
    pub fn new(ffmpeg: &'static Ffmpeg) -> Self {
        Self { ffmpeg }
    }
}

impl DecoderFactory for FfmpegDecoders {
    fn open(&self, track: &Track) -> Result<Box<dyn TrackDecoder>, AudioError> {
        let reader = self
            .ffmpeg
            .audio_reader(readable(&track.source), AudioOptions::default())?;
        let tags = TrackTags::from_map(&reader.tags());
        Ok(Box::new(FfmpegDecoder { reader, tags }))
    }
}

/// A DSD file (MUS-010) as the PCM FFmpeg gets: its own conversion leaves the
/// noise above hearing in, and seeks only roughly. All it knows better (DST)
/// stays as it is.
fn readable(source: &Arc<dyn ByteSource>) -> Arc<dyn ByteSource> {
    DsdFile::open(Arc::clone(source))
        .and_then(|file| DsdWav::new(file, Form::Pcm))
        .map_or_else(|_| Arc::clone(source), |wav| Arc::new(wav))
}

struct FfmpegDecoder {
    reader: AudioReader<'static>,
    tags: TrackTags,
}

impl TrackDecoder for FfmpegDecoder {
    fn tags(&self) -> &TrackTags {
        &self.tags
    }

    fn read(&mut self, out: &mut Vec<f32>) -> Result<Option<SourceFormat>, AudioError> {
        Ok(self.reader.read_pcm(out)?.map(|f| SourceFormat {
            sample_rate: f.sample_rate,
            channels: f.channels,
        }))
    }

    fn seek(&mut self, to: Duration) -> Result<(), AudioError> {
        let ms = u64::try_from(to.as_millis()).unwrap_or(u64::MAX);
        Ok(self.reader.seek_pcm(ms)?)
    }

    fn duration(&self) -> Option<Duration> {
        self.reader.duration_ms().map(Duration::from_millis)
    }
}

/// PCM held in memory, keyed by [`Track::id`].
#[derive(Debug, Default, Clone)]
pub struct MemoryDecoders {
    tracks: HashMap<String, MemoryTrack>,
    /// Frames per [`TrackDecoder::read`] block.
    pub block_frames: usize,
}

/// One track of [`MemoryDecoders`].
#[derive(Debug, Clone)]
pub struct MemoryTrack {
    /// Format of `samples`.
    pub format: SourceFormat,
    /// Interleaved samples.
    pub samples: Arc<Vec<f32>>,
    /// Tags.
    pub tags: TrackTags,
}

impl MemoryDecoders {
    /// No tracks; blocks of 1024 frames.
    #[must_use]
    pub fn new() -> Self {
        Self {
            tracks: HashMap::new(),
            block_frames: 1024,
        }
    }

    /// Adds (or replaces) the track `id`.
    pub fn insert(&mut self, id: impl Into<String>, track: MemoryTrack) {
        self.tracks.insert(id.into(), track);
    }
}

impl DecoderFactory for MemoryDecoders {
    fn open(&self, track: &Track) -> Result<Box<dyn TrackDecoder>, AudioError> {
        let t = self
            .tracks
            .get(&track.id)
            .ok_or_else(|| AudioError::Decode(format!("no track {}", track.id)))?;
        Ok(Box::new(MemoryDecoder {
            track: t.clone(),
            at: 0,
            block: self.block_frames.max(1),
        }))
    }
}

struct MemoryDecoder {
    track: MemoryTrack,
    at: usize,
    block: usize,
}

impl TrackDecoder for MemoryDecoder {
    fn tags(&self) -> &TrackTags {
        &self.track.tags
    }

    fn read(&mut self, out: &mut Vec<f32>) -> Result<Option<SourceFormat>, AudioError> {
        let ch = self.track.format.channels.max(1);
        let total = self.track.samples.len() / ch * ch;
        if self.at >= total {
            return Ok(None);
        }
        let end = (self.at + self.block * ch).min(total);
        out.extend_from_slice(&self.track.samples[self.at..end]);
        self.at = end;
        Ok(Some(self.track.format))
    }

    fn seek(&mut self, to: Duration) -> Result<(), AudioError> {
        let ch = self.track.format.channels.max(1);
        let frame = usize::try_from(frames_at(to, self.track.format.sample_rate));
        let frame = frame.unwrap_or(usize::MAX);
        self.at = frame.min(self.track.samples.len() / ch) * ch;
        Ok(())
    }

    fn duration(&self) -> Option<Duration> {
        let frames = self.track.samples.len() / self.track.format.channels.max(1);
        let rate = f64::from(self.track.format.sample_rate.max(1));
        Some(Duration::from_secs_f64(frames as f64 / rate))
    }
}
