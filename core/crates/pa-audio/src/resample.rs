// SPDX-License-Identifier: MPL-2.0
//! Sample-rate conversion with rubato (FFT, fixed input chunks).
//!
//! [`RateConverter`] is fed interleaved frames of any length and hands out
//! interleaved frames at the output rate, with rubato's own delay already
//! dropped. Over a whole stream (until [`RateConverter::finish`]) it
//! hands out exactly `round(in × out_rate / in_rate)` frames, so a gapless
//! join through it neither loses nor adds a frame: consecutive tracks of
//! one rate go through the same converter without a flush.

use rubato::{FftFixedIn, Resampler};

use crate::error::AudioError;

/// Input chunk of the FFT resampler, frames.
const CHUNK: usize = 1024;

/// See the module docs.
pub struct RateConverter {
    inner: FftFixedIn<f32>,
    from: u32,
    to: u32,
    channels: usize,
    /// Input waiting for a full chunk, planar.
    pending: Vec<Vec<f32>>,
    out_planar: Vec<Vec<f32>>,
    /// Output frames still to drop (rubato's delay).
    skip: usize,
    in_frames: u64,
    out_frames: u64,
}

impl std::fmt::Debug for RateConverter {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RateConverter")
            .field("from", &self.from)
            .field("to", &self.to)
            .field("channels", &self.channels)
            .finish_non_exhaustive()
    }
}

impl RateConverter {
    /// A converter from `from` Hz to `to` Hz for `channels` channels.
    ///
    /// # Errors
    ///
    /// [`AudioError::Resample`] for a zero rate or channel count.
    pub fn new(from: u32, to: u32, channels: usize) -> Result<Self, AudioError> {
        if from == 0 || to == 0 || channels == 0 {
            return Err(AudioError::Resample(format!(
                "invalid conversion {from} Hz → {to} Hz, {channels} channels"
            )));
        }
        let inner = FftFixedIn::<f32>::new(from as usize, to as usize, CHUNK, 2, channels)
            .map_err(|e| AudioError::Resample(e.to_string()))?;
        let skip = inner.output_delay();
        let out_planar = vec![vec![0.0; inner.output_frames_max()]; channels];
        Ok(Self {
            inner,
            from,
            to,
            channels,
            pending: vec![Vec::with_capacity(CHUNK); channels],
            out_planar,
            skip,
            in_frames: 0,
            out_frames: 0,
        })
    }

    /// Input rate.
    #[must_use]
    pub fn from_rate(&self) -> u32 {
        self.from
    }

    /// Channels.
    #[must_use]
    pub fn channels(&self) -> usize {
        self.channels
    }

    /// Feeds interleaved `input`; appends what is ready to `out`.
    ///
    /// # Errors
    ///
    /// [`AudioError::Resample`] if rubato fails.
    pub fn push(&mut self, input: &[f32], out: &mut Vec<f32>) -> Result<(), AudioError> {
        let ch = self.channels;
        for frame in input.chunks_exact(ch) {
            for (c, s) in frame.iter().enumerate() {
                self.pending[c].push(*s);
            }
            self.in_frames += 1;
            if self.pending[0].len() == self.inner.input_frames_next() {
                self.process(out, None)?;
            }
        }
        Ok(())
    }

    /// Ends the stream: pushes the rest through and appends exactly the
    /// frames still owed for the input so far, then starts afresh.
    ///
    /// # Errors
    ///
    /// [`AudioError::Resample`] if rubato fails.
    pub fn finish(&mut self, out: &mut Vec<f32>) -> Result<(), AudioError> {
        let expected = self.expected_frames();
        let mut guard = 0;
        while self.out_frames < expected && guard < 64 {
            let need = self.inner.input_frames_next();
            for p in &mut self.pending {
                p.resize(need, 0.0);
            }
            self.process(out, Some(expected))?;
            guard += 1;
        }
        self.inner.reset();
        for p in &mut self.pending {
            p.clear();
        }
        self.skip = self.inner.output_delay();
        self.in_frames = 0;
        self.out_frames = 0;
        Ok(())
    }

    /// Output frames owed for the input so far, rounded to nearest.
    fn expected_frames(&self) -> u64 {
        let num = u128::from(self.in_frames) * u128::from(self.to);
        let den = u128::from(self.from);
        u64::try_from((num + den / 2) / den).unwrap_or(u64::MAX)
    }

    /// Runs one chunk of `pending` and appends the output (minus the
    /// delay still to drop, and capped at `limit` frames overall).
    fn process(&mut self, out: &mut Vec<f32>, limit: Option<u64>) -> Result<(), AudioError> {
        let (_, produced) = self
            .inner
            .process_into_buffer(&self.pending, &mut self.out_planar, None)
            .map_err(|e| AudioError::Resample(e.to_string()))?;
        for p in &mut self.pending {
            p.clear();
        }
        let skip = self.skip.min(produced);
        self.skip -= skip;
        let mut take = produced - skip;
        if let Some(limit) = limit {
            let left = usize::try_from(limit.saturating_sub(self.out_frames)).unwrap_or(usize::MAX);
            take = take.min(left);
        }
        out.reserve(take * self.channels);
        for i in skip..skip + take {
            for c in 0..self.channels {
                out.push(self.out_planar[c][i]);
            }
        }
        self.out_frames += take as u64;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(rate: u32, frames: usize, hz: f32) -> Vec<f32> {
        (0..frames)
            .flat_map(|i| {
                let v = (2.0 * std::f32::consts::PI * hz * i as f32 / rate as f32).sin() * 0.5;
                [v, -v]
            })
            .collect()
    }

    #[test]
    fn exact_length_and_continuity() {
        let input = sine(44_100, 44_100 + 777, 440.0);
        let mut rc = RateConverter::new(44_100, 48_000, 2).unwrap();
        let mut out = Vec::new();
        // Odd block sizes on purpose.
        for block in input.chunks(2 * 333) {
            rc.push(block, &mut out).unwrap();
        }
        rc.finish(&mut out).unwrap();
        let frames = out.len() / 2;
        assert_eq!(
            frames as u64,
            ((44_100u64 + 777) * 48_000 + 22_050) / 44_100
        );
        // The output is the same sine at 48 kHz: compare in the middle.
        let expected = sine(48_000, frames, 440.0);
        for i in 1000..frames - 1000 {
            assert!(
                (out[2 * i] - expected[2 * i]).abs() < 2e-3,
                "frame {i}: {} vs {}",
                out[2 * i],
                expected[2 * i]
            );
        }
    }

    #[test]
    fn reusable_after_finish() {
        let mut rc = RateConverter::new(48_000, 44_100, 1).unwrap();
        let mut out = Vec::new();
        rc.push(&vec![0.25; 4800], &mut out).unwrap();
        rc.finish(&mut out).unwrap();
        assert_eq!(out.len(), 4410);
        out.clear();
        rc.push(&vec![0.25; 480], &mut out).unwrap();
        rc.finish(&mut out).unwrap();
        assert_eq!(out.len(), 441);
    }
}
