// SPDX-License-Identifier: MPL-2.0
//! The system audio device through `cpal` (feature `cpal`), shared mode.
//!
//! [`CpalOutput`] plays on the default output device in its own default
//! format: the engine reads [`AudioOutput::format`] and resamples every
//! track to the device rate through its `rubato` path and maps channels to
//! the device's channel count, so no mixer in between converts again.
//! Bit-perfect and exclusive modes are MUS-009.
//!
//! A `cpal::Stream` is not `Send` on every platform, so the stream lives
//! on a thread of its own that holds it until [`AudioOutput::stop`].
//!
//! [`system_output`] is what a player opens: the device if there is one,
//! otherwise a [`NullOutput`] that keeps the queue moving at real-time
//! pace (a headless box, a container, CI).

use std::sync::mpsc;
use std::thread::JoinHandle;

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, SampleFormat, SizedSample, StreamConfig};

use crate::error::AudioError;
use crate::output::{AudioOutput, NullOutput, OutputFormat, RenderFn};

/// Format of the [`NullOutput`] that [`system_output`] falls back to.
pub const FALLBACK_FORMAT: OutputFormat = OutputFormat {
    sample_rate: 48_000,
    channels: 2,
};

/// The default output device of the system, shared mode.
pub struct CpalOutput {
    device_name: String,
    format: OutputFormat,
    sample_format: SampleFormat,
    stream: Option<StreamThread>,
}

impl std::fmt::Debug for CpalOutput {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CpalOutput")
            .field("device", &self.device_name)
            .field("format", &self.format)
            .field("sample_format", &self.sample_format)
            .finish_non_exhaustive()
    }
}

impl CpalOutput {
    /// Opens the default output device of the default host in the
    /// device's own default rate and channel count.
    ///
    /// # Errors
    ///
    /// [`AudioError::Output`] if there is no output device, it reports no
    /// usable default format, or its sample format is not supported.
    pub fn open_default() -> Result<Self, AudioError> {
        let host = cpal::default_host();
        let device = host
            .default_output_device()
            .ok_or_else(|| AudioError::Output("no default output device".to_owned()))?;
        let device_name = device.name().unwrap_or_else(|_| "default".to_owned());
        let supported = device
            .default_output_config()
            .map_err(|e| AudioError::Output(format!("{device_name}: {e}")))?;
        let format = format_of(supported.sample_rate().0, supported.channels())?;
        let sample_format = supported.sample_format();
        check_sample_format(sample_format)?;
        tracing::debug!(
            device = %device_name,
            rate = format.sample_rate,
            channels = format.channels,
            ?sample_format,
            "pa-audio: cpal output"
        );
        Ok(Self {
            device_name,
            format,
            sample_format,
            stream: None,
        })
    }

    /// The device's name as the host reports it.
    #[must_use]
    pub fn device_name(&self) -> &str {
        &self.device_name
    }
}

impl AudioOutput for CpalOutput {
    fn format(&self) -> OutputFormat {
        self.format
    }

    fn start(&mut self, render: RenderFn) -> Result<(), AudioError> {
        self.stop();
        self.stream = Some(StreamThread::spawn(
            self.format,
            self.sample_format,
            render,
        )?);
        Ok(())
    }

    fn stop(&mut self) {
        if let Some(mut s) = self.stream.take() {
            s.stop();
        }
    }
}

impl Drop for CpalOutput {
    fn drop(&mut self) {
        self.stop();
    }
}

/// The device if it opens, otherwise a [`NullOutput`] of
/// [`FALLBACK_FORMAT`]. Never fails: a player without a sound card still
/// advances its queue.
#[must_use]
pub fn system_output() -> Box<dyn AudioOutput> {
    or_null(CpalOutput::open_default())
}

/// The fallback rule of [`system_output`], apart from the device.
fn or_null(opened: Result<CpalOutput, AudioError>) -> Box<dyn AudioOutput> {
    match opened {
        Ok(out) => Box::new(out),
        Err(e) => {
            tracing::warn!(error = %e, "pa-audio: no audio device, playing to the null output");
            Box::new(NullOutput::new(FALLBACK_FORMAT))
        }
    }
}

/// Engine format of a device rate and channel count.
fn format_of(sample_rate: u32, channels: u16) -> Result<OutputFormat, AudioError> {
    if sample_rate == 0 || channels == 0 {
        return Err(AudioError::Output(format!(
            "device reports {sample_rate} Hz, {channels} channels"
        )));
    }
    Ok(OutputFormat {
        sample_rate,
        channels: usize::from(channels),
    })
}

/// Sample formats the output converts to.
fn check_sample_format(f: SampleFormat) -> Result<(), AudioError> {
    match f {
        SampleFormat::F32
        | SampleFormat::F64
        | SampleFormat::I16
        | SampleFormat::I32
        | SampleFormat::U16
        | SampleFormat::U8
        | SampleFormat::I8 => Ok(()),
        other => Err(AudioError::Output(format!(
            "unsupported device sample format {other:?}"
        ))),
    }
}

/// Fills `out` from `render` through the `f32` `scratch` (whole frames of
/// `channels`; silence after the real samples). Grows `scratch` only when
/// the device asks for a larger buffer than ever before.
fn fill<T>(render: &mut RenderFn, scratch: &mut Vec<f32>, out: &mut [T], channels: usize)
where
    T: SizedSample + FromSample<f32>,
{
    let whole = out.len() / channels.max(1) * channels.max(1);
    if scratch.len() < whole {
        scratch.resize(whole, 0.0);
    }
    let buf = &mut scratch[..whole];
    let n = render(buf).min(whole);
    buf[n..].fill(0.0);
    for (o, s) in out.iter_mut().zip(buf.iter()) {
        *o = T::from_sample(s.clamp(-1.0, 1.0));
    }
    for o in &mut out[whole..] {
        *o = T::EQUILIBRIUM;
    }
}

/// The thread holding the `cpal::Stream`.
struct StreamThread {
    stop: Option<mpsc::Sender<()>>,
    thread: Option<JoinHandle<()>>,
}

impl StreamThread {
    fn spawn(
        format: OutputFormat,
        sample_format: SampleFormat,
        render: RenderFn,
    ) -> Result<Self, AudioError> {
        let (ready_tx, ready_rx) = mpsc::sync_channel::<Result<(), AudioError>>(1);
        let (stop_tx, stop_rx) = mpsc::channel::<()>();
        let thread = std::thread::Builder::new()
            .name("pa-audio-cpal".to_owned())
            .spawn(move || match open_stream(format, sample_format, render) {
                Ok(stream) => {
                    let _ = ready_tx.send(Ok(()));
                    // Held until stop() sends or drops the sender.
                    let _ = stop_rx.recv();
                    drop(stream);
                }
                Err(e) => {
                    let _ = ready_tx.send(Err(e));
                }
            })
            .map_err(|e| AudioError::Output(e.to_string()))?;
        let mut this = Self {
            stop: Some(stop_tx),
            thread: Some(thread),
        };
        match ready_rx.recv() {
            Ok(Ok(())) => Ok(this),
            Ok(Err(e)) => {
                this.stop();
                Err(e)
            }
            Err(_) => {
                this.stop();
                Err(AudioError::Output("the audio thread ended".to_owned()))
            }
        }
    }

    fn stop(&mut self) {
        drop(self.stop.take());
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

/// Opens the default device again on this thread and starts the stream.
fn open_stream(
    format: OutputFormat,
    sample_format: SampleFormat,
    render: RenderFn,
) -> Result<cpal::Stream, AudioError> {
    let device = cpal::default_host()
        .default_output_device()
        .ok_or_else(|| AudioError::Output("no default output device".to_owned()))?;
    let channels = u16::try_from(format.channels)
        .map_err(|_| AudioError::Output(format!("{} channels", format.channels)))?;
    let config = StreamConfig {
        channels,
        sample_rate: cpal::SampleRate(format.sample_rate),
        buffer_size: cpal::BufferSize::Default,
    };
    let stream = match sample_format {
        SampleFormat::F32 => build::<f32>(&device, &config, render),
        SampleFormat::F64 => build::<f64>(&device, &config, render),
        SampleFormat::I16 => build::<i16>(&device, &config, render),
        SampleFormat::I32 => build::<i32>(&device, &config, render),
        SampleFormat::U16 => build::<u16>(&device, &config, render),
        SampleFormat::U8 => build::<u8>(&device, &config, render),
        SampleFormat::I8 => build::<i8>(&device, &config, render),
        other => Err(AudioError::Output(format!(
            "unsupported device sample format {other:?}"
        ))),
    }?;
    stream
        .play()
        .map_err(|e| AudioError::Output(e.to_string()))?;
    Ok(stream)
}

fn build<T>(
    device: &cpal::Device,
    config: &StreamConfig,
    mut render: RenderFn,
) -> Result<cpal::Stream, AudioError>
where
    T: SizedSample + FromSample<f32>,
{
    let channels = usize::from(config.channels);
    let mut scratch: Vec<f32> = Vec::with_capacity(8192 * channels);
    device
        .build_output_stream::<T, _, _>(
            config,
            move |out: &mut [T], _| fill(&mut render, &mut scratch, out, channels),
            |e| tracing::warn!(error = %e, "pa-audio: cpal stream error"),
            None,
        )
        .map_err(|e| AudioError::Output(e.to_string()))
}

#[cfg(test)]
mod tests {
    use cpal::Sample;

    use super::*;

    fn ramp(len: usize) -> RenderFn {
        Box::new(move |buf: &mut [f32]| {
            let n = len.min(buf.len());
            for (i, s) in buf[..n].iter_mut().enumerate() {
                *s = if i % 2 == 0 { 0.5 } else { -0.5 };
            }
            n
        })
    }

    #[test]
    fn fill_f32_passes_samples_and_pads_with_silence() {
        let mut render = ramp(4);
        let mut scratch = Vec::new();
        let mut out = [9.0f32; 8];
        fill(&mut render, &mut scratch, &mut out, 2);
        assert_eq!(out, [0.5, -0.5, 0.5, -0.5, 0.0, 0.0, 0.0, 0.0]);
    }

    #[test]
    fn fill_converts_to_integer_formats() {
        let mut render = ramp(2);
        let mut scratch = Vec::new();
        let mut out = [7i16; 4];
        fill(&mut render, &mut scratch, &mut out, 2);
        assert_eq!(out[0], i16::from_sample(0.5f32));
        assert_eq!(out[1], i16::from_sample(-0.5f32));
        assert_eq!(&out[2..], &[0, 0]);

        let mut render = ramp(2);
        let mut out = [0u16; 2];
        fill(&mut render, &mut scratch, &mut out, 2);
        assert!(out[0] > u16::EQUILIBRIUM && out[1] < u16::EQUILIBRIUM);
    }

    #[test]
    fn fill_clamps_overs() {
        let mut render: RenderFn = Box::new(|buf: &mut [f32]| {
            buf[0] = 1.7;
            buf[1] = -3.0;
            2
        });
        let mut scratch = Vec::new();
        let mut out = [0i16; 2];
        fill(&mut render, &mut scratch, &mut out, 2);
        assert_eq!(out, [i16::MAX, i16::MIN]);
    }

    #[test]
    fn fill_hands_whole_frames_and_silences_a_partial_tail() {
        let mut render: RenderFn = Box::new(|buf: &mut [f32]| {
            assert_eq!(buf.len() % 3, 0, "render gets whole frames");
            buf.fill(0.25);
            buf.len()
        });
        let mut scratch = Vec::new();
        let mut out = [1.0f32; 7];
        fill(&mut render, &mut scratch, &mut out, 3);
        assert_eq!(&out[..6], &[0.25; 6]);
        assert_eq!(out[6], 0.0);
    }

    #[test]
    fn fill_ignores_a_render_that_overreports() {
        let mut render: RenderFn = Box::new(|buf: &mut [f32]| {
            buf.fill(0.1);
            buf.len() + 100
        });
        let mut scratch = Vec::new();
        let mut out = [0.0f32; 4];
        fill(&mut render, &mut scratch, &mut out, 2);
        assert_eq!(out, [0.1; 4]);
    }

    #[test]
    fn device_format_follows_the_device() {
        assert_eq!(
            format_of(44_100, 6).unwrap(),
            OutputFormat {
                sample_rate: 44_100,
                channels: 6
            }
        );
        assert!(format_of(0, 2).is_err());
        assert!(format_of(48_000, 0).is_err());
    }

    #[test]
    fn supported_sample_formats() {
        for f in [
            SampleFormat::F32,
            SampleFormat::F64,
            SampleFormat::I16,
            SampleFormat::I32,
            SampleFormat::U16,
            SampleFormat::U8,
            SampleFormat::I8,
        ] {
            assert!(check_sample_format(f).is_ok(), "{f:?}");
        }
        assert!(check_sample_format(SampleFormat::I64).is_err());
    }

    #[test]
    fn no_device_falls_back_to_the_null_output() {
        let out = or_null(Err(AudioError::Output("no default output device".into())));
        assert_eq!(out.format(), FALLBACK_FORMAT);
    }

    #[test]
    fn the_fallback_plays_at_real_time_pace() {
        use std::sync::Arc;
        use std::sync::atomic::{AtomicUsize, Ordering};
        use std::time::Duration;

        let mut out = or_null(Err(AudioError::Output("none".into())));
        let pulled = Arc::new(AtomicUsize::new(0));
        let p = Arc::clone(&pulled);
        out.start(Box::new(move |buf: &mut [f32]| {
            p.fetch_add(buf.len(), Ordering::Relaxed);
            buf.len()
        }))
        .unwrap();
        std::thread::sleep(Duration::from_millis(50));
        out.stop();
        let n = pulled.load(Ordering::Relaxed);
        assert!(n > 0, "the null output pulls");
        // At most a couple of seconds' worth in 50 ms: it is paced, not free-running.
        assert!(n < 2 * 48_000 * 2, "pulled {n} samples");
    }

    #[test]
    fn system_output_always_yields_a_usable_format() {
        // With or without a sound card here: either the device or the
        // fallback, never an error. Not started, so nothing plays.
        let out = system_output();
        let f = out.format();
        assert!(f.sample_rate > 0 && f.channels > 0, "{f:?}");
    }
}
