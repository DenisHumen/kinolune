// SPDX-License-Identifier: MPL-2.0
//! The real-time engine: a decoding thread runs the [`Pipeline`] and keeps
//! a lock-free ring buffer full; the output's callback empties it.
//!
//! The callback never blocks or allocates: it pops what is there, applies
//! the volume, clamps to full scale (the clipping guard for gains without
//! a known peak) and fills the rest with silence. Jumps and new queues
//! drop what is buffered through a request/acknowledge pair of counters
//! the callback serves, so no stale audio plays after a jump.

use std::collections::VecDeque;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use ringbuf::HeapRb;
use ringbuf::traits::{Consumer, Observer, Producer, Split};

use crate::decoder::{DecoderFactory, Track};
use crate::error::AudioError;
use crate::output::{AudioOutput, OutputFormat};
use crate::pipeline::{Pipeline, PipelineEvent};
use crate::settings::AudioSettings;

/// Ring buffer length.
const RING: Duration = Duration::from_millis(500);
/// Frames the decoding thread renders at a time at most.
const RENDER_FRAMES: usize = 2048;
/// How long the decoding thread waits for a command when it has nothing
/// to do.
const IDLE: Duration = Duration::from_millis(5);

/// What the engine reports, in playback order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EngineEvent {
    /// The track at `index` started playing (its first frame reached the
    /// output callback).
    TrackStarted {
        /// Queue index.
        index: usize,
        /// [`Track::id`].
        id: String,
    },
    /// The track at `index` failed; playback goes on with the next one.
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

enum Command {
    SetQueue(Vec<Track>, usize),
    Append(Vec<Track>),
    Jump(usize),
    Settings(AudioSettings),
    Shutdown,
}

/// State shared with the output callback.
struct Shared {
    paused: AtomicBool,
    /// `f32` bits.
    volume: AtomicU32,
    flush_request: AtomicU64,
    flush_ack: AtomicU64,
    /// Frames handed to the output since the last flush.
    played: AtomicU64,
    underruns: AtomicU64,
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
        let (producer, mut consumer) = HeapRb::<f32>::new(frames.max(RENDER_FRAMES) * ch).split();
        let shared = Arc::new(Shared {
            paused: AtomicBool::new(false),
            volume: AtomicU32::new(1.0f32.to_bits()),
            flush_request: AtomicU64::new(0),
            flush_ack: AtomicU64::new(0),
            played: AtomicU64::new(0),
            underruns: AtomicU64::new(0),
        });
        let cb = Arc::clone(&shared);
        output.start(Box::new(move |buf: &mut [f32]| {
            let request = cb.flush_request.load(Ordering::Acquire);
            if request != cb.flush_ack.load(Ordering::Relaxed) {
                consumer.clear();
                cb.flush_ack.store(request, Ordering::Release);
            }
            if cb.paused.load(Ordering::Relaxed) {
                buf.fill(0.0);
                return 0;
            }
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
        self.send(Command::SetQueue(tracks, start))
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

    /// New settings, from the next track on.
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
        self.commands.send(c).map_err(|_| AudioError::Stopped)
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

/// The decoding thread.
struct Worker {
    factory: Arc<dyn DecoderFactory>,
    settings: AudioSettings,
    format: OutputFormat,
    shared: Arc<Shared>,
    producer: RingProducer,
    commands: Receiver<Command>,
    events: Sender<EngineEvent>,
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
        // Track events waiting for their first frame to be played.
        let mut pending: VecDeque<(u64, EngineEvent)> = VecDeque::new();
        let mut active = false;
        loop {
            let busy = active && !pipeline.is_finished() && self.producer.vacant_len() >= ch * 256;
            let command = if busy {
                match self.commands.try_recv() {
                    Ok(c) => Some(c),
                    Err(mpsc::TryRecvError::Empty) => None,
                    Err(mpsc::TryRecvError::Disconnected) => return,
                }
            } else {
                match self.commands.recv_timeout(IDLE) {
                    Ok(c) => Some(c),
                    Err(RecvTimeoutError::Timeout) => None,
                    Err(RecvTimeoutError::Disconnected) => return,
                }
            };
            match command {
                Some(Command::Shutdown) => return,
                Some(Command::SetQueue(tracks, start)) => {
                    self.flush();
                    pending.clear();
                    pipeline.set_queue(tracks, start);
                    active = true;
                }
                Some(Command::Jump(index)) => {
                    self.flush();
                    pending.clear();
                    pipeline.jump(index);
                    active = true;
                }
                Some(Command::Append(tracks)) => {
                    pipeline.append(tracks);
                    active = true;
                }
                Some(Command::Settings(s)) => pipeline.set_settings(s),
                None => {}
            }
            if active && !pipeline.is_finished() {
                let vacant = self.producer.vacant_len() / ch * ch;
                if vacant >= ch * 256 {
                    let len = vacant.min(block.len());
                    let n = pipeline.render(&mut block[..len]);
                    let pushed = self.producer.push_slice(&block[..n]);
                    debug_assert_eq!(pushed, n);
                }
            }
            for e in pipeline.drain_events() {
                match e {
                    PipelineEvent::TrackStarted {
                        index,
                        id,
                        at_frame,
                    } => pending.push_back((at_frame, EngineEvent::TrackStarted { index, id })),
                    PipelineEvent::TrackFailed { index, id, message } => {
                        let _ = self
                            .events
                            .send(EngineEvent::TrackFailed { index, id, message });
                    }
                }
            }
            let played = self.shared.played.load(Ordering::Acquire);
            while pending.front().is_some_and(|(at, _)| *at <= played) {
                if let Some((_, e)) = pending.pop_front() {
                    let _ = self.events.send(e);
                }
            }
            if active && pipeline.is_finished() && self.producer.occupied_len() == 0 {
                for (_, e) in pending.drain(..) {
                    let _ = self.events.send(e);
                }
                let _ = self.events.send(EngineEvent::QueueEnded);
                active = false;
            }
        }
    }

    /// Drops what the ring holds: asks the callback and waits for it
    /// (bounded, in case the output stalls).
    fn flush(&mut self) {
        let request = self.shared.flush_request.fetch_add(1, Ordering::AcqRel) + 1;
        let deadline = Instant::now() + Duration::from_millis(500);
        while self.shared.flush_ack.load(Ordering::Acquire) != request && Instant::now() < deadline
        {
            std::thread::sleep(Duration::from_millis(1));
        }
        self.shared.played.store(0, Ordering::Release);
    }
}
