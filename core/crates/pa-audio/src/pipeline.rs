// SPDX-License-Identifier: MPL-2.0
//! The pull side of the engine: queue → decoder → gain → channel map →
//! rate conversion → crossfade → interleaved output frames.
//!
//! [`Pipeline::render`] fills a buffer synchronously, so it serves both
//! the engine's decoding thread (which keeps the ring buffer full) and
//! offline rendering in tests.
//!
//! # Gapless
//!
//! Tracks are joined by appending the next track's first decoded frame
//! right after the previous track's last one: nothing is inserted or
//! dropped at the joint. What the decoder hands out is already trimmed of
//! the encoder delay and padding (see `pa_probe::AudioReader::read_pcm`);
//! `iTunSMPB`'s sample count additionally cuts the AAC padding that MP4
//! demuxing keeps. Consecutive tracks of one rate share one sample-rate
//! converter without a flush, so a converted join is continuous too.
//!
//! # Crossfade
//!
//! With a crossfade of `n` frames the pipeline keeps the last `n` frames
//! of a track back. At its end they fade out (equal power) under the next
//! track's first frames. Between tracks of one album it never applies,
//! nor when the crossfade is zero: then the join is plain gapless.
//!
//! # Seek and queue edits
//!
//! A seek inside the current track keeps its decoder and drops what was
//! rendered. [`Pipeline::edit`] changes the queue around the current track,
//! which goes on undisturbed.

use std::collections::VecDeque;
use std::sync::Arc;
use std::time::Duration;

use crate::convert::map_channels;
use crate::decoder::{DecoderFactory, SourceFormat, Track, TrackDecoder, frames_at};
use crate::gain::track_gain;
use crate::output::OutputFormat;
use crate::resample::RateConverter;
use crate::settings::{AudioSettings, Repeat};

/// What happened while rendering.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PipelineEvent {
    /// The track at `index` of the queue starts at output frame
    /// `at_frame` (counted from the last [`Pipeline::set_queue`]).
    TrackStarted {
        /// Queue index.
        index: usize,
        /// [`Track::id`].
        id: String,
        /// Output frame the track starts at.
        at_frame: u64,
        /// Where in the track it starts (after a seek).
        position: Duration,
        /// Length of the track, if it is known.
        duration: Option<Duration>,
    },
    /// The track at `index` could not be opened or stopped decoding early;
    /// playback goes on with the next one, or ends
    /// ([`AudioSettings::stop_on_failure`]).
    TrackFailed {
        /// Queue index.
        index: usize,
        /// [`Track::id`].
        id: String,
        /// What went wrong.
        message: String,
        /// Output frame the failure is heard at.
        at_frame: u64,
    },
}

/// A change of the queue around the track that plays.
#[derive(Debug, Clone)]
pub enum QueueEdit {
    /// Puts `tracks` before the track at `index` (at most the length).
    Insert {
        /// Index of the first new track.
        index: usize,
        /// The new tracks.
        tracks: Vec<Track>,
    },
    /// Removes the track at `index`.
    Remove {
        /// Queue index.
        index: usize,
    },
    /// Moves the track at `from` so that it ends up at `to`.
    Move {
        /// Old index.
        from: usize,
        /// New index.
        to: usize,
    },
}

impl QueueEdit {
    /// Where the track at `i` of a queue of `len` is after the edit;
    /// `None` if it is removed.
    #[must_use]
    pub fn map_index(&self, i: usize, len: usize) -> Option<usize> {
        match self {
            Self::Insert { index, tracks } => Some(if i >= (*index).min(len) {
                i + tracks.len()
            } else {
                i
            }),
            Self::Remove { index } if *index >= len => Some(i),
            Self::Remove { index } => match i.cmp(index) {
                std::cmp::Ordering::Less => Some(i),
                std::cmp::Ordering::Equal => None,
                std::cmp::Ordering::Greater => Some(i - 1),
            },
            Self::Move { from, to } => {
                if *from >= len || i >= len {
                    return Some(i);
                }
                let to = (*to).min(len - 1);
                if i == *from {
                    return Some(to);
                }
                let without = if i > *from { i - 1 } else { i };
                Some(if without >= to { without + 1 } else { without })
            }
        }
    }
}

struct Opened {
    index: usize,
    decoder: Box<dyn TrackDecoder>,
    album: Option<String>,
}

struct Active {
    index: usize,
    decoder: Box<dyn TrackDecoder>,
    album: Option<String>,
    gain: f32,
    album_context: bool,
    /// Where a seek went; counted into `frames` once the rate is known.
    from: Option<Duration>,
    /// Whether the track gave any sound since it started.
    heard: bool,
    /// Frames the track may hand out (`iTunSMPB`), if limited.
    cap: Option<u64>,
    /// Source frames handed out so far.
    frames: u64,
}

/// See the module docs.
pub struct Pipeline {
    factory: Arc<dyn DecoderFactory>,
    settings: AudioSettings,
    out: OutputFormat,
    queue: Vec<Track>,
    /// Index of the track that plays now or starts next.
    cursor: usize,
    /// Where in the track at `cursor` to start.
    start_at: Duration,
    repeat: Repeat,
    /// Tracks in a row that gave no sound: a repeated queue of broken
    /// files ends instead of spinning.
    barren: usize,
    /// A track failed and [`AudioSettings::stop_on_failure`] is set.
    halted: bool,
    current: Option<Active>,
    next: Option<Opened>,
    prev_album: Option<String>,
    converter: Option<RateConverter>,
    /// Frames kept back for the coming crossfade (interleaved).
    held: VecDeque<f32>,
    /// How many frames to keep back.
    hold: usize,
    /// The previous track's last frames, fading out (interleaved).
    tail: VecDeque<f32>,
    fade_len: usize,
    fade_pos: usize,
    /// Output samples ready to hand out.
    ready: VecDeque<f32>,
    /// Frames that entered `ready` since the queue was set.
    released: u64,
    events: VecDeque<PipelineEvent>,
    finished: bool,
    decoded: Vec<f32>,
    mapped: Vec<f32>,
    converted: Vec<f32>,
}

impl std::fmt::Debug for Pipeline {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Pipeline")
            .field("out", &self.out)
            .field("cursor", &self.cursor)
            .field("queue", &self.queue.len())
            .field("finished", &self.finished)
            .finish_non_exhaustive()
    }
}

impl Pipeline {
    /// An empty pipeline rendering `out`.
    #[must_use]
    pub fn new(
        factory: Arc<dyn DecoderFactory>,
        settings: AudioSettings,
        out: OutputFormat,
    ) -> Self {
        Self {
            factory,
            settings: settings.clamped(),
            out: OutputFormat {
                sample_rate: out.sample_rate.max(1),
                channels: out.channels.max(1),
            },
            queue: Vec::new(),
            cursor: 0,
            start_at: Duration::ZERO,
            repeat: Repeat::Off,
            barren: 0,
            halted: false,
            current: None,
            next: None,
            prev_album: None,
            converter: None,
            held: VecDeque::new(),
            hold: 0,
            tail: VecDeque::new(),
            fade_len: 0,
            fade_pos: 0,
            ready: VecDeque::new(),
            released: 0,
            events: VecDeque::new(),
            finished: true,
            decoded: Vec::new(),
            mapped: Vec::new(),
            converted: Vec::new(),
        }
    }

    /// Output format.
    #[must_use]
    pub fn format(&self) -> OutputFormat {
        self.out
    }

    /// Replaces the queue and starts at `start`, dropping whatever was
    /// buffered.
    pub fn set_queue(&mut self, tracks: Vec<Track>, start: usize) {
        self.set_queue_at(tracks, start, Duration::ZERO);
    }

    /// As [`set_queue`](Self::set_queue), from `position` of the first track.
    pub fn set_queue_at(&mut self, tracks: Vec<Track>, start: usize, position: Duration) {
        self.queue = tracks;
        self.cursor = start;
        self.start_at = position;
        self.barren = 0;
        self.halted = false;
        self.current = None;
        self.next = None;
        self.prev_album = None;
        self.hold = 0;
        self.drop_rendered();
        self.finished = self.cursor >= self.queue.len();
    }

    /// Drops everything decoded but not handed out; output frames count
    /// from zero again.
    fn drop_rendered(&mut self) {
        self.converter = None;
        self.held.clear();
        self.tail.clear();
        self.fade_len = 0;
        self.fade_pos = 0;
        self.ready.clear();
        self.released = 0;
        self.events.clear();
    }

    /// Jumps to `index` of the current queue (as [`set_queue`](Self::set_queue)).
    pub fn jump(&mut self, index: usize) {
        self.seek(index, Duration::ZERO);
    }

    /// Goes to `position` of the track at `index`, dropping whatever was
    /// buffered. The open decoder of the track is kept if there is one.
    pub fn seek(&mut self, index: usize, position: Duration) {
        if let Some(cur) = self.current.as_mut()
            && cur.index == index
        {
            let position = cur
                .decoder
                .duration()
                .map_or(position, |d| position.min(d));
            if cur.decoder.seek(position).is_ok() {
                cur.frames = 0;
                cur.from = Some(position);
                let duration = cur.decoder.duration();
                self.drop_rendered();
                self.barren = 0;
                self.halted = false;
                self.finished = false;
                self.events.push_back(PipelineEvent::TrackStarted {
                    index,
                    id: self.queue[index].id.clone(),
                    at_frame: 0,
                    position,
                    duration,
                });
                return;
            }
        }
        let queue = std::mem::take(&mut self.queue);
        self.set_queue_at(queue, index, position);
    }

    /// Changes the queue around the current track, which goes on; if it is
    /// removed, the track that takes its place starts.
    pub fn edit(&mut self, edit: QueueEdit) {
        let len = self.queue.len();
        let at = edit.map_index(self.cursor, len);
        let removed = self.cursor;
        match edit {
            QueueEdit::Insert { index, tracks } => {
                let index = index.min(len);
                drop(self.queue.splice(index..index, tracks));
            }
            QueueEdit::Remove { index } => {
                if index < len {
                    self.queue.remove(index);
                }
            }
            QueueEdit::Move { from, to } => {
                if from < len {
                    let track = self.queue.remove(from);
                    self.queue.insert(to.min(len - 1), track);
                }
            }
        }
        let Some(at) = at else {
            self.current = None;
            self.jump(removed);
            return;
        };
        self.cursor = at;
        // Which album the prefetched track had is of no use any more.
        self.next = None;
        if let Some(cur) = self.current.as_mut() {
            cur.index = at;
        }
        self.replan();
    }

    /// What follows the last track; the joint after the current one is
    /// planned anew.
    pub fn set_repeat(&mut self, repeat: Repeat) {
        if self.repeat != repeat {
            self.repeat = repeat;
            self.replan();
        }
    }

    /// Index of the track that plays now or starts next.
    #[must_use]
    pub fn cursor(&self) -> usize {
        self.cursor
    }

    /// The track after `index`; the queue's length at the end.
    fn after(&self, index: usize) -> usize {
        let len = self.queue.len();
        if self.halted {
            return len;
        }
        match self.repeat {
            Repeat::Off => index + 1,
            Repeat::One => index,
            Repeat::All if index + 1 >= len => 0,
            Repeat::All => index + 1,
        }
    }

    /// Opens the track that follows the current one now.
    fn replan(&mut self) {
        if let Some(index) = self.current.as_ref().map(|c| c.index) {
            self.prefetch(self.after(index));
            self.plan_joint();
        }
    }

    /// Decides how many frames to keep back for a crossfade.
    fn plan_joint(&mut self) {
        let fades = match (self.current.as_ref(), self.next.as_ref()) {
            (Some(c), Some(n)) => {
                c.index != n.index && self.crossfades(c.album.as_ref(), n.album.as_ref())
            }
            _ => false,
        };
        self.hold = if fades {
            self.settings.crossfade_frames(self.out.sample_rate)
        } else {
            0
        };
    }

    /// Appends tracks to the queue; a finished queue goes on with them.
    pub fn append(&mut self, tracks: Vec<Track>) {
        self.queue.extend(tracks);
        self.replan();
        if self.finished && self.cursor < self.queue.len() {
            self.finished = false;
        }
    }

    /// The queue.
    #[must_use]
    pub fn queue(&self) -> &[Track] {
        &self.queue
    }

    /// New settings: the gain of the current track changes at once, the
    /// crossfade from its joint on.
    pub fn set_settings(&mut self, settings: AudioSettings) {
        self.settings = settings.clamped();
        if let Some(cur) = self.current.as_mut() {
            cur.gain = track_gain(&self.settings, cur.decoder.tags(), cur.album_context);
        }
        self.plan_joint();
    }

    /// Whether everything was handed out.
    #[must_use]
    pub fn is_finished(&self) -> bool {
        self.finished && self.ready.is_empty()
    }

    /// Events since the last call.
    pub fn drain_events(&mut self) -> impl Iterator<Item = PipelineEvent> + '_ {
        self.events.drain(..)
    }

    /// Fills `out` (interleaved, whole frames) as far as the queue goes;
    /// returns the number of samples written. Less than `out.len()` only
    /// at the end of the queue.
    pub fn render(&mut self, out: &mut [f32]) -> usize {
        let ch = self.out.channels;
        let want = out.len() / ch * ch;
        while self.ready.len() < want && !self.finished {
            self.step();
        }
        let n = want.min(self.ready.len());
        for (o, s) in out[..n].iter_mut().zip(self.ready.drain(..n)) {
            *o = s;
        }
        n
    }

    /// Decodes one block (or moves on to the next track).
    fn step(&mut self) {
        if self.current.is_none() && !self.start_next() {
            self.finish_queue();
            return;
        }
        let Some(cur) = self.current.as_mut() else {
            return;
        };
        if cur.cap.is_some_and(|cap| cur.frames >= cap) {
            self.end_track();
            return;
        }
        let mut decoded = std::mem::take(&mut self.decoded);
        decoded.clear();
        match cur.decoder.read(&mut decoded) {
            Ok(Some(format)) => self.consume(format, &mut decoded),
            Ok(None) => self.end_track(),
            Err(e) => {
                let (index, message) = (cur.index, e.to_string());
                self.fail(index, message);
                self.end_track();
            }
        }
        self.decoded = decoded;
    }

    /// Gain, channels and rate of one decoded block, then into the mix.
    fn consume(&mut self, format: SourceFormat, decoded: &mut Vec<f32>) {
        let Some(cur) = self.current.as_mut() else {
            return;
        };
        let ch = format.channels.max(1);
        if let Some(from) = cur.from.take() {
            cur.frames = frames_at(from, format.sample_rate);
        }
        let mut frames = (decoded.len() / ch) as u64;
        cur.heard |= frames > 0;
        if let Some(cap) = cur.cap {
            let left = cap.saturating_sub(cur.frames);
            if frames > left {
                frames = left;
                decoded.truncate(usize::try_from(left).unwrap_or(0) * ch);
            }
        }
        cur.frames += frames;
        let gain = cur.gain;
        if gain != 1.0 {
            for s in decoded.iter_mut() {
                *s *= gain;
            }
        }
        let mut mapped = std::mem::take(&mut self.mapped);
        mapped.clear();
        map_channels(decoded, ch, self.out.channels, &mut mapped);
        if format.sample_rate == self.out.sample_rate {
            self.flush_converter();
            self.push_mixed(&mapped);
        } else {
            if self
                .converter
                .as_ref()
                .is_some_and(|c| c.from_rate() != format.sample_rate)
            {
                self.flush_converter();
            }
            if self.converter.is_none() {
                match RateConverter::new(
                    format.sample_rate,
                    self.out.sample_rate,
                    self.out.channels,
                ) {
                    Ok(c) => self.converter = Some(c),
                    Err(e) => {
                        let index = self.current.as_ref().map_or(self.cursor, |c| c.index);
                        self.fail(index, e.to_string());
                        self.end_track();
                        self.mapped = mapped;
                        return;
                    }
                }
            }
            let mut converted = std::mem::take(&mut self.converted);
            converted.clear();
            let result = self
                .converter
                .as_mut()
                .map_or(Ok(()), |c| c.push(&mapped, &mut converted));
            self.push_mixed(&converted);
            self.converted = converted;
            if let Err(e) = result {
                self.converter = None;
                let index = self.current.as_ref().map_or(self.cursor, |c| c.index);
                self.fail(index, e.to_string());
                self.end_track();
            }
        }
        self.mapped = mapped;
    }

    /// Pushes what the converter still owes into the mix and drops it.
    fn flush_converter(&mut self) {
        let Some(mut c) = self.converter.take() else {
            return;
        };
        let mut rest = Vec::new();
        if c.finish(&mut rest).is_ok() {
            self.push_mixed(&rest);
        }
    }

    /// Mixes output frames with the fading tail, keeps the last `hold`
    /// frames back and releases the rest.
    fn push_mixed(&mut self, frames: &[f32]) {
        let ch = self.out.channels;
        let mut rest = frames;
        while !self.tail.is_empty() && rest.len() >= ch {
            let (fade_in, fade_out) = self.fade_gains();
            for &s in &rest[..ch] {
                let t = self.tail.pop_front().unwrap_or(0.0);
                self.held.push_back(s * fade_in + t * fade_out);
            }
            self.fade_pos += 1;
            rest = &rest[ch..];
        }
        self.held.extend(rest.iter().copied());
        self.release(self.hold);
    }

    /// Equal-power gains (in, out) at the current fade position.
    fn fade_gains(&self) -> (f32, f32) {
        let t = (self.fade_pos as f32 + 0.5) / self.fade_len.max(1) as f32;
        let a = t.clamp(0.0, 1.0) * std::f32::consts::FRAC_PI_2;
        (a.sin(), a.cos())
    }

    /// Moves held frames beyond `keep` into `ready`.
    fn release(&mut self, keep: usize) {
        let ch = self.out.channels;
        let keep = keep * ch;
        if self.held.len() > keep {
            let n = self.held.len() - keep;
            self.ready.extend(self.held.drain(..n));
            self.released += (n / ch) as u64;
        }
    }

    /// The rest of a fade whose incoming track ended first fades out alone.
    fn drain_tail(&mut self) {
        let ch = self.out.channels;
        while self.tail.len() >= ch {
            let (_, fade_out) = self.fade_gains();
            for _ in 0..ch {
                let t = self.tail.pop_front().unwrap_or(0.0);
                self.held.push_back(t * fade_out);
            }
            self.fade_pos += 1;
        }
        self.tail.clear();
    }

    fn crossfades(&self, a: Option<&String>, b: Option<&String>) -> bool {
        let same_album = a.is_some() && a == b;
        !self.settings.crossfade.is_zero() && !same_album
    }

    /// The current track ended: decide the joint with the next one.
    fn end_track(&mut self) {
        let Some(cur) = self.current.take() else {
            return;
        };
        self.barren = if cur.heard { 0 } else { self.barren + 1 };
        let after = self.after(cur.index);
        self.prefetch(after);
        let crossfade = self.next.as_ref().is_some_and(|n| {
            n.index != cur.index && self.crossfades(cur.album.as_ref(), n.album.as_ref())
        });
        if crossfade {
            self.flush_converter();
        }
        self.drain_tail();
        if crossfade {
            let ch = self.out.channels;
            self.tail = std::mem::take(&mut self.held);
            self.fade_len = self.tail.len() / ch;
            self.fade_pos = 0;
        } else {
            self.release(0);
        }
        self.prev_album = cur.album;
        self.cursor = after;
    }

    /// Opens `index` into `next` unless it is there already.
    fn prefetch(&mut self, index: usize) {
        if self.next.as_ref().is_some_and(|n| n.index == index) {
            return;
        }
        self.next = None;
        if let Some(track) = self.queue.get(index)
            && let Ok(decoder) = self.factory.open(track)
        {
            let album = track.album.clone().or_else(|| decoder.tags().album_key());
            self.next = Some(Opened {
                index,
                decoder,
                album,
            });
        }
    }

    /// Starts the track at `cursor` (skipping those that fail to open);
    /// `false` at the end of the queue.
    fn start_next(&mut self) -> bool {
        while self.cursor < self.queue.len() {
            if self.repeat != Repeat::Off && self.barren > self.queue.len() {
                self.cursor = self.queue.len();
                break;
            }
            let index = self.cursor;
            let start_at = std::mem::take(&mut self.start_at);
            let opened = match self.next.take() {
                Some(n) if n.index == index => Ok(n),
                _ => {
                    let track = &self.queue[index];
                    self.factory.open(track).map(|decoder| Opened {
                        index,
                        album: track.album.clone().or_else(|| decoder.tags().album_key()),
                        decoder,
                    })
                }
            };
            let opened = opened.and_then(|mut o| {
                let duration = o.decoder.duration();
                let from = duration.map_or(start_at, |d| start_at.min(d));
                if !from.is_zero() {
                    o.decoder.seek(from)?;
                }
                Ok((o, from, duration))
            });
            let (opened, position, duration) = match opened {
                Ok(o) => o,
                Err(e) => {
                    self.fail(index, e.to_string());
                    self.barren += 1;
                    self.cursor = self.after(index);
                    continue;
                }
            };
            self.prefetch(self.after(index));
            let next_album = self.next.as_ref().and_then(|n| n.album.as_ref());
            let album = opened.album.as_ref();
            let album_context =
                album.is_some() && (album == self.prev_album.as_ref() || album == next_album);
            let gain = track_gain(&self.settings, opened.decoder.tags(), album_context);
            let cap = opened.decoder.tags().itunsmpb.map(|s| s.samples);
            let at_frame = self.mixed_frames();
            self.events.push_back(PipelineEvent::TrackStarted {
                index,
                id: self.queue[index].id.clone(),
                at_frame,
                position,
                duration,
            });
            self.current = Some(Active {
                index,
                decoder: opened.decoder,
                album: opened.album,
                gain,
                album_context,
                from: (!position.is_zero()).then_some(position),
                heard: false,
                cap,
                frames: 0,
            });
            self.plan_joint();
            return true;
        }
        false
    }

    /// End of the queue: everything still held goes out.
    fn finish_queue(&mut self) {
        self.flush_converter();
        self.drain_tail();
        self.release(0);
        self.finished = true;
    }

    /// Output frames so far, those kept back included.
    fn mixed_frames(&self) -> u64 {
        self.released + (self.held.len() / self.out.channels) as u64
    }

    fn fail(&mut self, index: usize, message: String) {
        self.halted |= self.settings.stop_on_failure;
        let id = self
            .queue
            .get(index)
            .map(|t| t.id.clone())
            .unwrap_or_default();
        tracing::warn!(index, id, message, "pa-audio: track failed");
        let at_frame = self.mixed_frames();
        self.events.push_back(PipelineEvent::TrackFailed {
            index,
            id,
            message,
            at_frame,
        });
    }
}

/// Renders the whole queue offline (tests, export): every sample until the
/// queue ends.
#[must_use]
pub fn render_all(pipeline: &mut Pipeline) -> Vec<f32> {
    let mut all = Vec::new();
    let mut buf = vec![0.0; 4096 * pipeline.format().channels];
    loop {
        let n = pipeline.render(&mut buf);
        all.extend_from_slice(&buf[..n]);
        if n < buf.len() {
            return all;
        }
    }
}
