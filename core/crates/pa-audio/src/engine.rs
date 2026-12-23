// SPDX-License-Identifier: MPL-2.0
//! The real-time engine: a decoding thread runs the [`Pipeline`] and keeps
//! a lock-free ring buffer full; the output's callback empties it.
//!
//! The callback never blocks or allocates: it pops what is there, applies
//! the volume, clamps to full scale (the clipping guard for gains without
//! a known peak) and fills the rest with silence. The consumer end sits
//! behind a mutex the callback only ever *tries*: the decoding thread takes
//! it for the moment it drops what is buffered (a jump, a seek, a new
//! queue), and the callback gives silence then. So no stale audio plays
//! after a jump, also when the output is stopped meanwhile.
//!
//! [`Engine::status`] is what a user interface shows: the track that is
//! heard and the place in it, not what is decoded ahead.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::Duration;

use ringbuf::HeapRb;
use ringbuf::traits::{Consumer, Observer, Producer, Split};

use crate::decoder::{DecoderFactory, Track};
use crate::error::AudioError;
use crate::output::{AudioOutput, OutputFormat};
use crate::pipeline::{Pipeline, PipelineEvent, QueueEdit};
use crate::settings::{AudioSettings, Repeat};

/// Ring buffer length: what bridges a slow network read.
const RING: Duration = Duration::from_secs(2);
/// Frames the decoding thread renders at a time at most.
const RENDER_FRAMES: usize = 2048;
/// Fewest frames worth decoding.
const MIN_FRAMES: usize = 256;
/// How long the decoding thread waits for a command while the buffer is
/// full and playing.
const IDLE: Duration = Duration::from_millis(10);
/// The same while paused.
const IDLE_PAUSED: Duration = Duration::from_millis(100);

/// What the engine reports, in playback order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EngineEvent {
    /// The track at `index` started playing (its first frame reached the
    /// output callback); also after a jump or a seek.
    TrackStarted {
        /// Queue index.
        index: usize,
        /// [`Track::id`].
        id: String,
    },
    /// The track at `index` failed; playback goes on with the next one, or
    /// ends ([`AudioSettings::stop_on_failure`]). Reported when playback
    /// gets there, not when it is decoded.
    TrackFailed {
        /// Queue index.
        index: usize,
        /// [`Track::id`].
        id: String,
        /// What went wrong.
        message: String,
    },
    /// The last sample of the queue was handed to the output.
    QueueEnded,
}

/// What plays now, see [`Engine::status`].
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct EngineStatus {
    /// How many commands were carried out: a status older than the last
    /// command still describes what was before it
    /// ([`Engine::commands_sent`]).
    pub serial: u64,
    /// Queue index of the track that is heard.
    pub index: Option<usize>,
    /// Place in that track.
    pub position: Duration,
    /// Length of that track, if it is known.
    pub duration: Option<Duration>,
    /// Nothing decoded is left to play while the queue goes on.
    pub buffering: bool,
    /// The queue was played to its end.
    pub ended: bool,
    /// The last track that failed since the queue was set or moved:
    /// its index and what went wrong.
    pub failed: Option<(usize, String)>,
}

enum Command {
    SetQueue(Vec<Track>, usize, Duration),
    Append(Vec<Track>),
    Jump(usize),
    Seek(Duration),
    Edit(QueueEdit),
    Repeat(Repeat),
    Settings(AudioSettings),
    Shutdown,
}

/// State shared with the output callback.
struct Shared {
    paused: AtomicBool,
    /// `f32` bits.
    volume: AtomicU32,
    /// Frames handed to the output since the last flush.
    played: AtomicU64,
    underruns: AtomicU64,
    /// Commands sent.
    sent: AtomicU64,
    status: Mutex<EngineStatus>,
}

/// See the module docs.
pub struct Engine {
    commands: Sender<Command>,
    events: Receiver<EngineEvent>,
    shared: Arc<Shared>,
    thread: Option<JoinHandle<()>>,
    output: Box<dyn AudioOutput>,
    format: OutputFormat,
}

impl std::fmt::Debug for Engine {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Engine")
            .field("format", &self.format)
            .finish_non_exhaustive()
    }
}

impl Engine {
    /// Starts the engine on `output`, decoding with `factory`. Nothing
    /// plays until a queue is set.
    ///
    /// # Errors
    ///
    /// [`AudioError::Output`] if the output or the thread cannot start.
    pub fn new(
        factory: Arc<dyn DecoderFactory>,
        settings: AudioSettings,
        mut output: Box<dyn AudioOutput>,
    ) -> Result<Self, AudioError> {
        let format = output.format();
        if format.sample_rate == 0 || format.channels == 0 {
            return Err(AudioError::Output(format!("invalid format {format:?}")));
        }
        let ch = format.channels;
        let frames = (RING.as_secs_f64() * f64::from(format.sample_rate)) as usize;
        let (producer, consumer) = HeapRb::<f32>::new(frames.max(RENDER_FRAMES) * ch).split();
        let consumer = Arc::new(Mutex::new(consumer));
        let shared = Arc::new(Shared {
            paused: AtomicBool::new(false),
            volume: AtomicU32::new(1.0f32.to_bits()),
            played: AtomicU64::new(0),
            underruns: AtomicU64::new(0),
            sent: AtomicU64::new(0),
            status: Mutex::new(EngineStatus::default()),
        });
        let cb = Arc::clone(&shared);
        let cb_consumer = Arc::clone(&consumer);
        output.start(Box::new(move |buf: &mut [f32]| {
            if cb.paused.load(Ordering::Relaxed) {
                buf.fill(0.0);
                return 0;
            }
            let Ok(mut consumer) = cb_consumer.try_lock() else {
                // The decoding thread drops the buffer right now.
                buf.fill(0.0);
                return 0;
            };
            let want = buf.len() / ch * ch;
            let n = consumer.pop_slice(&mut buf[..want]);
            let volume = f32::from_bits(cb.volume.load(Ordering::Relaxed));
            for s in &mut buf[..n] {
                *s = (*s * volume).clamp(-1.0, 1.0);
            }
            buf[n..].fill(0.0);
            if n > 0 {
                cb.played.fetch_add((n / ch) as u64, Ordering::Release);
            }
            if n < want && n > 0 {
                cb.underruns.fetch_add(1, Ordering::Relaxed);
            }
            n
        }))?;
        let (commands, rx) = mpsc::channel();
        let (events_tx, events) = mpsc::channel();
        let worker = Worker {
            factory,
            settings,
            format,
            shared: Arc::clone(&shared),
            producer,
            consumer,
            pending: VecDeque::new(),
            heard: None,
            seat: 0,
            serial: 0,
            active: false,
            ended: false,
            failed: None,
            commands: rx,
            events: events_tx,
        };
        let thread = std::thread::Builder::new()
            .name("pa-audio-decode".to_owned())
            .spawn(move || worker.run())
            .map_err(|e| AudioError::Output(format!("cannot start the decoding thread: {e}")));
        let thread = match thread {
            Ok(t) => t,
            Err(e) => {
                output.stop();
                return Err(e);
            }
        };
        Ok(Self {
            commands,
            events,
            shared,
            thread: Some(thread),
            output,
            format,
        })
    }

    /// Output format.
    #[must_use]
    pub fn format(&self) -> OutputFormat {
        self.format
    }

    /// Events, in playback order.
    #[must_use]
    pub fn events(&self) -> &Receiver<EngineEvent> {
        &self.events
    }

    /// Replaces the queue and plays from `start`.
    ///
    /// # Errors
    ///
    /// [`AudioError::Stopped`] if the engine thread is gone.
    pub fn set_queue(&self, tracks: Vec<Track>, start: usize) -> Result<(), AudioError> {
        self.set_queue_at(tracks, start, Duration::ZERO)
    }

    /// Replaces the queue and plays from `position` of the track at `start`.
    ///
    /// # Errors
    ///
    /// [`AudioError::Stopped`] if the engine thread is gone.
    pub fn set_queue_at(
        &self,
        tracks: Vec<Track>,
        start: usize,
        position: Duration,
    ) -> Result<(), AudioError> {
        self.send(Command::SetQueue(tracks, start, position))
    }

    /// Appends to the queue (gapless after its last track).
    ///
    /// # Errors
    ///
    /// [`AudioError::Stopped`] if the engine thread is gone.
    pub fn append(&self, tracks: Vec<Track>) -> Result<(), AudioError> {
        self.send(Command::Append(tracks))
    }

    /// Jumps to `index` of the queue.
    ///
    /// # Errors
    ///
    /// [`AudioError::Stopped`] if the engine thread is gone.
    pub fn jump(&self, index: usize) -> Result<(), AudioError> {
        self.send(Command::Jump(index))
    }

    /// Goes to `position` of the track that is heard.
    ///
    /// # Errors
    ///
    /// [`AudioError::Stopped`] if the engine thread is gone.
    pub fn seek(&self, position: Duration) -> Result<(), AudioError> {
        self.send(Command::Seek(position))
    }

    /// Changes the queue; the track that is heard goes on (if it is
    /// removed, the one that takes its place starts).
    ///
    /// # Errors
    ///
    /// [`AudioError::Stopped`] if the engine thread is gone.
    pub fn edit(&self, edit: QueueEdit) -> Result<(), AudioError> {
        self.send(Command::Edit(edit))
    }

    /// What follows the last track.
    ///
    /// # Errors
    ///
    /// [`AudioError::Stopped`] if the engine thread is gone.
    pub fn set_repeat(&self, repeat: Repeat) -> Result<(), AudioError> {
        self.send(Command::Repeat(repeat))
    }

    /// What plays now. Never waits for the decoding thread.
    #[must_use]
    pub fn status(&self) -> EngineStatus {
        self.shared
            .status
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// Whether the decoding thread runs; without it the status stands still.
    #[must_use]
    pub fn is_running(&self) -> bool {
        self.thread.as_ref().is_some_and(|t| !t.is_finished())
    }

    /// Commands sent so far: the status of a lower
    /// [`serial`](EngineStatus::serial) is older than the last of them.
    #[must_use]
    pub fn commands_sent(&self) -> u64 {
        self.shared.sent.load(Ordering::Acquire)
    }

    /// New settings: the gain changes at once (heard after what is
    /// buffered), the crossfade from the next joint on.
    ///
    /// # Errors
    ///
    /// [`AudioError::Stopped`] if the engine thread is gone.
    pub fn set_settings(&self, settings: AudioSettings) -> Result<(), AudioError> {
        self.send(Command::Settings(settings))
    }

    /// Pauses or resumes (the output keeps running, silent).
    pub fn set_paused(&self, paused: bool) {
        self.shared.paused.store(paused, Ordering::Relaxed);
    }

    /// Whether paused.
    #[must_use]
    pub fn is_paused(&self) -> bool {
        self.shared.paused.load(Ordering::Relaxed)
    }

    /// Output volume, `0.0..=1.0` (applied after ReplayGain).
    pub fn set_volume(&self, volume: f32) {
        let v = if volume.is_finite() {
            volume.clamp(0.0, 1.0)
        } else {
            1.0
        };
        self.shared.volume.store(v.to_bits(), Ordering::Relaxed);
    }

    /// Times the output asked for more than was buffered while playing.
    #[must_use]
    pub fn underruns(&self) -> u64 {
        self.shared.underruns.load(Ordering::Relaxed)
    }

    fn send(&self, c: Command) -> Result<(), AudioError> {
        self.commands.send(c).map_err(|_| AudioError::Stopped)?;
        self.shared.sent.fetch_add(1, Ordering::AcqRel);
        Ok(())
    }

    /// Stops the output and the decoding thread.
    pub fn shutdown(mut self) {
        self.stop_all();
    }

    fn stop_all(&mut self) {
        self.output.stop();
        let _ = self.commands.send(Command::Shutdown);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        self.stop_all();
    }
}

type RingProducer = <HeapRb<f32> as Split>::Prod;
type RingConsumer = <HeapRb<f32> as Split>::Cons;

/// The track that is heard.
struct Heard {
    index: usize,
    /// Output frame it started at.
    at_frame: u64,
    /// Place in the track at that frame.
    from: Duration,
    duration: Option<Duration>,
}

/// The decoding thread.
struct Worker {
    factory: Arc<dyn DecoderFactory>,
    settings: AudioSettings,
    format: OutputFormat,
    shared: Arc<Shared>,
    producer: RingProducer,
    consumer: Arc<Mutex<RingConsumer>>,
    commands: Receiver<Command>,
    events: Sender<EngineEvent>,
    /// Events waiting for their frame to be played.
    pending: VecDeque<PipelineEvent>,
    heard: Option<Heard>,
    /// Where playback was put last; what a seek means before anything is
    /// heard.
    seat: usize,
    serial: u64,
    active: bool,
    ended: bool,
    failed: Option<(usize, String)>,
}

impl Worker {
    fn run(mut self) {
        let ch = self.format.channels;
        let mut pipeline = Pipeline::new(
            Arc::clone(&self.factory),
            self.settings.clone(),
            self.format,
        );
        let mut block = vec![0.0f32; RENDER_FRAMES * ch];
        // Refill once a quarter is free, then to the brim: the thread
        // sleeps in between.
        let quarter = self.producer.capacity().get() / 4;
        let mut filling = true;
        loop {
            let vacant = self.producer.vacant_len();
            filling = if filling {
                vacant >= ch * MIN_FRAMES
            } else {
                vacant >= quarter
            };
            let command = if !self.active {
                match self.commands.recv() {
                    Ok(c) => Some(c),
                    Err(_) => return,
                }
            } else if filling && !pipeline.is_finished() {
                match self.commands.try_recv() {
                    Ok(c) => Some(c),
                    Err(mpsc::TryRecvError::Empty) => None,
                    Err(mpsc::TryRecvError::Disconnected) => return,
                }
            } else {
                let wait = if self.shared.paused.load(Ordering::Relaxed) {
                    IDLE_PAUSED
                } else {
                    IDLE
                };
                match self.commands.recv_timeout(wait) {
                    Ok(c) => Some(c),
                    Err(RecvTimeoutError::Timeout) => None,
                    Err(RecvTimeoutError::Disconnected) => return,
                }
            };
            if let Some(command) = command {
                if matches!(command, Command::Shutdown) {
                    return;
                }
                self.carry_out(command, &mut pipeline);
                self.serial += 1;
            }
            if self.active && !pipeline.is_finished() {
                let vacant = self.producer.vacant_len() / ch * ch;
                if vacant >= ch * MIN_FRAMES {
                    let len = vacant.min(block.len());
                    let n = pipeline.render(&mut block[..len]);
                    let pushed = self.producer.push_slice(&block[..n]);
                    debug_assert_eq!(pushed, n);
                }
            }
            self.pending.extend(pipeline.drain_events());
            let played = self.shared.played.load(Ordering::Acquire);
            while self.pending.front().is_some_and(|e| at_frame(e) <= played) {
                self.report_next();
            }
            if self.active && pipeline.is_finished() && self.producer.is_empty() {
                while !self.pending.is_empty() {
                    self.report_next();
                }
                let _ = self.events.send(EngineEvent::QueueEnded);
                self.active = false;
                self.ended = true;
            }
            self.publish(pipeline.is_finished());
        }
    }

    fn carry_out(&mut self, command: Command, pipeline: &mut Pipeline) {
        match command {
            Command::Shutdown => {}
            Command::SetQueue(tracks, start, position) => {
                self.heard = None;
                self.move_to(start);
                pipeline.set_queue_at(tracks, start, position);
            }
            Command::Jump(index) => {
                self.heard = None;
                self.move_to(index);
                pipeline.jump(index);
            }
            Command::Seek(position) => {
                let index = self.index();
                self.move_to(index);
                pipeline.seek(index, position);
            }
            Command::Append(tracks) => {
                pipeline.append(tracks);
                if !pipeline.is_finished() {
                    self.active = true;
                    self.ended = false;
                }
            }
            Command::Edit(edit) => self.edit(edit, pipeline),
            Command::Repeat(repeat) => {
                pipeline.set_repeat(repeat);
                // Already decoding past the joint the listener has yet to
                // reach: decode it again under the new rule.
                if self.is_ahead(pipeline) {
                    self.reseat(pipeline);
                }
            }
            Command::Settings(settings) => pipeline.set_settings(settings),
        }
    }

    /// The queue index of the track that is heard.
    fn index(&self) -> usize {
        self.heard.as_ref().map_or(self.seat, |h| h.index)
    }

    /// Playback starts anew at `index`.
    fn move_to(&mut self, index: usize) {
        self.flush();
        self.seat = index;
        self.active = true;
        self.ended = false;
        self.failed = None;
    }

    /// Whether the pipeline has left the track that is heard.
    fn is_ahead(&self, pipeline: &Pipeline) -> bool {
        self.active
            && self.heard.is_some()
            && (!self.pending.is_empty()
                || pipeline.is_finished()
                || pipeline.cursor() != self.index())
    }

    /// Goes back to what is heard: the pipeline drops what it decoded of
    /// the tracks after it.
    fn reseat(&mut self, pipeline: &mut Pipeline) {
        let (index, position) = (self.index(), self.position());
        self.move_to(index);
        pipeline.seek(index, position);
    }

    fn edit(&mut self, edit: QueueEdit, pipeline: &mut Pipeline) {
        let ahead = self.is_ahead(pipeline);
        let old = self.index();
        let new = edit.map_index(old, pipeline.queue().len());
        pipeline.edit(edit);
        if let Some(h) = self.heard.as_mut() {
            h.index = new.unwrap_or(old);
        }
        self.seat = new.unwrap_or(old);
        match new {
            // What was heard is gone; the track in its place starts.
            None if self.active => {
                self.heard = None;
                self.move_to(old);
                pipeline.seek(old, Duration::ZERO);
            }
            Some(_) if ahead => self.reseat(pipeline),
            _ => {}
        }
    }

    /// Hands out the first pending event; its frame is played now.
    fn report_next(&mut self) {
        let Some(event) = self.pending.pop_front() else {
            return;
        };
        let event = match event {
            PipelineEvent::TrackStarted {
                index,
                id,
                at_frame,
                position,
                duration,
            } => {
                self.heard = Some(Heard {
                    index,
                    at_frame,
                    from: position,
                    duration,
                });
                EngineEvent::TrackStarted { index, id }
            }
            PipelineEvent::TrackFailed {
                index, id, message, ..
            } => {
                self.failed = Some((index, message.clone()));
                EngineEvent::TrackFailed { index, id, message }
            }
        };
        let _ = self.events.send(event);
    }

    /// Place in the track that is heard.
    fn position(&self) -> Duration {
        let Some(h) = self.heard.as_ref() else {
            return Duration::ZERO;
        };
        let played = self.shared.played.load(Ordering::Acquire);
        let frames = played.saturating_sub(h.at_frame);
        let rate = f64::from(self.format.sample_rate);
        let at = h.from + Duration::from_secs_f64(frames as f64 / rate);
        h.duration.map_or(at, |d| at.min(d))
    }

    fn publish(&self, finished: bool) {
        let status = EngineStatus {
            serial: self.serial,
            index: self.heard.as_ref().map(|h| h.index),
            position: self.position(),
            duration: self.heard.as_ref().and_then(|h| h.duration),
            buffering: self.active && !finished && self.producer.is_empty(),
            ended: self.ended,
            failed: self.failed.clone(),
        };
        *self
            .shared
            .status
            .lock()
            .unwrap_or_else(PoisonError::into_inner) = status;
    }

    /// Drops what the ring holds and counts output frames from zero.
    fn flush(&mut self) {
        self.pending.clear();
        let mut consumer = self.consumer.lock().unwrap_or_else(PoisonError::into_inner);
        consumer.clear();
        self.shared.played.store(0, Ordering::Release);
    }
}

/// The output frame an event is heard at.
fn at_frame(event: &PipelineEvent) -> u64 {
    match event {
        PipelineEvent::TrackStarted { at_frame, .. }
        | PipelineEvent::TrackFailed { at_frame, .. } => *at_frame,
    }
}
