// SPDX-License-Identifier: MPL-2.0
//! Where the engine's samples go. An [`AudioOutput`] pulls interleaved
//! `f32` frames through the render callback the engine gives it, from its
//! own thread or the system's audio callback.
//!
//! - [`CaptureOutput`]: keeps every sample, as fast as they come (tests,
//!   sample-exact checks; no audio device needed).
//! - [`NullOutput`]: discards samples at real-time pace (a device-less
//!   player, CI).
//! - [`HostOutput`]: the app's own audio graph pulls (`AVAudioSourceNode`
//!   on Apple, MUS-011).
//! - The system device (cpal, shared mode) plugs in the same way; it
//!   lands with the app wiring (ADR-NNNN).

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use crate::error::AudioError;

/// Rate and channels of the output.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OutputFormat {
    /// Samples per second.
    pub sample_rate: u32,
    /// Interleaved channels.
    pub channels: usize,
}

/// The engine's render callback: fills the buffer (interleaved, whole
/// frames; silence where there is nothing) and returns how many samples
/// are real audio.
pub type RenderFn = Box<dyn FnMut(&mut [f32]) -> usize + Send>;

/// An audio output.
pub trait AudioOutput: Send {
    /// The format it plays.
    fn format(&self) -> OutputFormat;

    /// Starts pulling through `render`.
    ///
    /// # Errors
    ///
    /// [`AudioError::Output`] if the output cannot start.
    fn start(&mut self, render: RenderFn) -> Result<(), AudioError>;

    /// Stops pulling; `render` is dropped.
    fn stop(&mut self);
}

/// Frames per pull of the thread-driven outputs.
const PULL_FRAMES: usize = 1024;

/// A thread calling `render` until stopped.
struct PullThread {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl PullThread {
    fn spawn(
        name: &str,
        format: OutputFormat,
        mut render: RenderFn,
        real_time: bool,
        mut sink: impl FnMut(&[f32]) + Send + 'static,
    ) -> Result<Self, AudioError> {
        let stop = Arc::new(AtomicBool::new(false));
        let flag = Arc::clone(&stop);
        let thread = std::thread::Builder::new()
            .name(name.to_owned())
            .spawn(move || {
                let mut buf = vec![0.0f32; PULL_FRAMES * format.channels.max(1)];
                let started = Instant::now();
                let mut pulled: u64 = 0;
                while !flag.load(Ordering::Acquire) {
                    let n = render(&mut buf);
                    if real_time {
                        // Pace like a device: a buffer per buffer duration.
                        pulled += PULL_FRAMES as u64;
                        let due = Duration::from_secs_f64(
                            pulled as f64 / f64::from(format.sample_rate.max(1)),
                        );
                        if let Some(wait) = due.checked_sub(started.elapsed()) {
                            std::thread::sleep(wait);
                        }
                    } else if n == 0 {
                        std::thread::sleep(Duration::from_millis(1));
                    }
                    if n > 0 {
                        sink(&buf[..n]);
                    }
                }
            })
            .map_err(|e| AudioError::Output(e.to_string()))?;
        Ok(Self {
            stop,
            thread: Some(thread),
        })
    }

    fn stop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

/// Keeps every real sample the engine renders (no pacing, no silence).
pub struct CaptureOutput {
    format: OutputFormat,
    samples: Arc<Mutex<Vec<f32>>>,
    thread: Option<PullThread>,
}

impl std::fmt::Debug for CaptureOutput {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CaptureOutput")
            .field("format", &self.format)
            .finish_non_exhaustive()
    }
}

impl CaptureOutput {
    /// A capture of `format`.
    #[must_use]
    pub fn new(format: OutputFormat) -> Self {
        Self {
            format,
            samples: Arc::new(Mutex::new(Vec::new())),
            thread: None,
        }
    }

    /// The captured samples, shared: read them after the queue ended.
    #[must_use]
    pub fn samples(&self) -> Arc<Mutex<Vec<f32>>> {
        Arc::clone(&self.samples)
    }
}

impl AudioOutput for CaptureOutput {
    fn format(&self) -> OutputFormat {
        self.format
    }

    fn start(&mut self, render: RenderFn) -> Result<(), AudioError> {
        self.stop();
        let samples = Arc::clone(&self.samples);
        self.thread = Some(PullThread::spawn(
            "pa-audio-capture",
            self.format,
            render,
            false,
            move |s| {
                samples
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner)
                    .extend_from_slice(s);
            },
        )?);
        Ok(())
    }

    fn stop(&mut self) {
        if let Some(mut t) = self.thread.take() {
            t.stop();
        }
    }
}

impl Drop for CaptureOutput {
    fn drop(&mut self) {
        self.stop();
    }
}

/// What the [`HostOutput`] and its [`HostPull`]s share.
struct HostSlot {
    format: OutputFormat,
    render: Mutex<Option<RenderFn>>,
}

/// An output driven from outside: the app's audio graph calls
/// [`HostPull::pull`] from its real-time callback.
pub struct HostOutput {
    slot: Arc<HostSlot>,
}

/// The pulling end of a [`HostOutput`]. It may outlive the engine; then it
/// gives silence.
#[derive(Clone)]
pub struct HostPull {
    slot: Arc<HostSlot>,
}

impl std::fmt::Debug for HostOutput {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("HostOutput")
            .field("format", &self.slot.format)
            .finish_non_exhaustive()
    }
}

impl std::fmt::Debug for HostPull {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("HostPull")
            .field("format", &self.slot.format)
            .finish_non_exhaustive()
    }
}

impl HostOutput {
    /// An output of `format`.
    #[must_use]
    pub fn new(format: OutputFormat) -> Self {
        Self {
            slot: Arc::new(HostSlot {
                format,
                render: Mutex::new(None),
            }),
        }
    }

    /// The pulling end.
    #[must_use]
    pub fn pull_handle(&self) -> HostPull {
        HostPull {
            slot: Arc::clone(&self.slot),
        }
    }
}

impl HostPull {
    /// The format of the frames.
    #[must_use]
    pub fn format(&self) -> OutputFormat {
        self.slot.format
    }

    /// Fills `buf` (interleaved) and returns how many samples are real
    /// audio; the rest is silence. Never blocks.
    pub fn pull(&self, buf: &mut [f32]) -> usize {
        if let Ok(mut render) = self.slot.render.try_lock()
            && let Some(render) = render.as_mut()
        {
            return render(buf);
        }
        buf.fill(0.0);
        0
    }
}

impl AudioOutput for HostOutput {
    fn format(&self) -> OutputFormat {
        self.slot.format
    }

    fn start(&mut self, render: RenderFn) -> Result<(), AudioError> {
        *self
            .slot
            .render
            .lock()
            .unwrap_or_else(PoisonError::into_inner) = Some(render);
        Ok(())
    }

    fn stop(&mut self) {
        self.slot
            .render
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
    }
}

impl Drop for HostOutput {
    fn drop(&mut self) {
        self.stop();
    }
}

/// Discards samples at real-time pace.
pub struct NullOutput {
    format: OutputFormat,
    thread: Option<PullThread>,
}

impl std::fmt::Debug for NullOutput {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("NullOutput")
            .field("format", &self.format)
            .finish_non_exhaustive()
    }
}

impl NullOutput {
    /// A null output of `format`.
    #[must_use]
    pub fn new(format: OutputFormat) -> Self {
        Self {
            format,
            thread: None,
        }
    }
}

impl AudioOutput for NullOutput {
    fn format(&self) -> OutputFormat {
        self.format
    }

    fn start(&mut self, render: RenderFn) -> Result<(), AudioError> {
        self.stop();
        self.thread = Some(PullThread::spawn(
            "pa-audio-null",
            self.format,
            render,
            true,
            |_| {},
        )?);
        Ok(())
    }

    fn stop(&mut self) {
        if let Some(mut t) = self.thread.take() {
            t.stop();
        }
    }
}

impl Drop for NullOutput {
    fn drop(&mut self) {
        self.stop();
    }
}
