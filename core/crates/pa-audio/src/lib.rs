// SPDX-License-Identifier: MPL-2.0
//! Own music engine `pa-audio` (MUS-008, `docs/research/02` §5.1–5.2,
//! variant B; ADR-NNNN).
//!
//! ```text
//! queue ─► decoder (LGPL FFmpeg via pa-probe) ─► ReplayGain ─► channels
//!       ─► rubato ─► crossfade / gapless joint ─► ring buffer ─► output
//! ```
//!
//! - **Gapless, sample-exact.** The next track's first frame follows the
//!   previous one's last frame with nothing in between. Encoder delay and
//!   padding are honoured: libavcodec trims what the LAME/Xing header,
//!   MP4 edit lists, the priming of `iTunSMPB` and the Opus pre-skip and
//!   Ogg end trimming describe; the engine also cuts the padding
//!   `iTunSMPB` declares at the end of AAC tracks. Tracks of one rate
//!   share one resampler, so even converted joints are continuous.
//! - **Crossfade** of 0–12 s with equal-power curves, never between
//!   tracks of one album.
//! - **ReplayGain** track/album/auto with pre-amp, gain for untagged
//!   tracks and clipping protection by the tagged peak; **R128** gains of
//!   Opus (`R128_TRACK_GAIN`, `R128_ALBUM_GAIN`, −23 LUFS) are converted
//!   to the ReplayGain reference.
//! - **Seek, repeat and queue edits** ([`Engine::seek`], [`Repeat`],
//!   [`QueueEdit`]); an edit never interrupts the track that plays.
//! - **Outputs** implement [`AudioOutput`], which pulls frames through
//!   the engine's render callback. [`CaptureOutput`] and [`NullOutput`]
//!   need no device; [`HostOutput`] is pulled by the app's own audio graph
//!   (`AVAudioSourceNode` on iOS and macOS, MUS-011). With the feature `cpal`, [`CpalOutput`] plays on
//!   the system's default device in shared mode at the device's own rate
//!   (the engine resamples to it), and [`system_output`] falls back to a
//!   [`NullOutput`] where there is no device (ADR-0224). On Linux the
//!   feature needs the ALSA headers (`libasound2-dev`) to build.
//!   Bit-perfect and exclusive modes are MUS-009.
//!
//! ```no_run
//! use std::sync::Arc;
//! use pa_audio::{AudioSettings, Engine, FfmpegDecoders, NullOutput, OutputFormat, Track};
//! use pa_vfs::{LocalFs, Vfs, VfsPath};
//!
//! let fs = LocalFs::new("/music")?;
//! let track = |p: &str| -> Result<Track, pa_vfs::VfsError> {
//!     Ok(Track::new(p, Arc::from(fs.open(&VfsPath::parse(p)?)?)))
//! };
//! let output = NullOutput::new(OutputFormat { sample_rate: 48_000, channels: 2 });
//! let engine = Engine::new(
//!     Arc::new(FfmpegDecoders::shared()?),
//!     AudioSettings::default(),
//!     Box::new(output),
//! )?;
//! engine.set_queue(vec![track("/Album/01.flac")?, track("/Album/02.flac")?], 0)?;
//! # Ok::<(), Box<dyn std::error::Error>>(())
//! ```

mod convert;
#[cfg(feature = "cpal")]
mod cpal_output;
mod decoder;
mod engine;
mod error;
mod gain;
mod output;
mod pipeline;
mod resample;
mod settings;
mod tags;

pub use convert::map_channels;
#[cfg(feature = "cpal")]
pub use cpal_output::{CpalOutput, FALLBACK_FORMAT, system_output};
pub use decoder::{
    DecoderFactory, FfmpegDecoders, MemoryDecoders, MemoryTrack, SourceFormat, Track, TrackDecoder,
};
pub use engine::{Engine, EngineEvent, EngineStatus};
pub use error::AudioError;
pub use gain::{db_to_linear, track_gain};
pub use output::{
    AudioOutput, CaptureOutput, HostOutput, HostPull, NullOutput, OutputFormat, RenderFn,
};
pub use pipeline::{Pipeline, PipelineEvent, QueueEdit, render_all};
pub use resample::RateConverter;
pub use settings::{AudioSettings, GAIN_RANGE_DB, MAX_CROSSFADE, Repeat, ReplayGainMode};
pub use tags::{Gain, ITunSmpb, TrackTags};
