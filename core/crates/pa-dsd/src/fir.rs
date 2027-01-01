// SPDX-License-Identifier: MPL-2.0
//! DSD to PCM: a low-pass over the bits, worked out only where a PCM sample
//! is due.

use std::f64::consts::PI;

use crate::{DsdError, DsdFile};

/// Untouched up to here, Hz.
const PASS: f64 = 24_000.0;
/// Gone from here on, Hz. DSD moves its noise above hearing, where it grows
/// as loud as the music: nothing an amplifier or a tweeter should get.
const STOP: f64 = 56_000.0;
/// How far down «gone» is, dB: below the last of the 24 bits.
const DEPTH: f64 = 146.0;

/// Makes PCM of a [`DsdFile`]. It keeps no state between calls: any frame can
/// be asked for, and comes out the same.
#[derive(Debug, Clone)]
pub struct Decimator {
    rate: u32,
    /// Bytes of a channel per PCM frame.
    hop: usize,
    /// For each byte of the window, what each of its 256 values adds.
    tables: Vec<[f32; 256]>,
}

impl Decimator {
    /// For bits at `dsd_rate`.
    ///
    /// # Errors
    ///
    /// [`DsdError::Broken`] for a rate that is no DSD rate.
    pub fn new(dsd_rate: u32) -> Result<Self, DsdError> {
        let rate = pcm_rate(dsd_rate).ok_or(DsdError::Broken("sample rate"))?;
        let taps = taps(f64::from(dsd_rate));
        let tables = taps
            .as_chunks::<8>()
            .0
            .iter()
            .map(|h| {
                std::array::from_fn(|byte| {
                    let one = |k: usize| {
                        if byte >> (7 - k) & 1 == 1 {
                            h[k]
                        } else {
                            -h[k]
                        }
                    };
                    (0..8).map(one).sum::<f64>() as f32
                })
            })
            .collect();
        Ok(Self {
            rate,
            hop: (dsd_rate / rate / 8) as usize,
            tables,
        })
    }

    /// Rate of the PCM: 176.4 kHz, or 192 kHz for DSD of the 48 kHz family.
    #[must_use]
    pub fn rate(&self) -> u32 {
        self.rate
    }

    /// PCM frames of `file`.
    #[must_use]
    pub fn frames(&self, file: &DsdFile) -> u64 {
        file.header().bits.div_ceil(self.hop as u64 * 8)
    }

    /// Appends `frames` interleaved frames from `first` on. The caller stays
    /// within [`frames`](Self::frames).
    ///
    /// # Errors
    ///
    /// The source cannot be read.
    pub fn read(
        &self,
        file: &DsdFile,
        first: u64,
        frames: usize,
        out: &mut Vec<f32>,
    ) -> pa_vfs::Result<()> {
        if frames == 0 {
            return Ok(());
        }
        let window = self.tables.len();
        let start = (first * self.hop as u64) as i64 - (window / 2) as i64;
        let mut bits = Vec::new();
        file.read_mirrored(start, (frames - 1) * self.hop + window, &mut bits)?;
        let (channels, base) = (bits.len(), out.len());
        out.resize(base + frames * channels, 0.0);
        for (c, channel) in bits.iter().enumerate() {
            for (f, w) in channel
                .windows(window)
                .step_by(self.hop)
                .take(frames)
                .enumerate()
            {
                let sum: f64 = self
                    .tables
                    .iter()
                    .zip(w)
                    .map(|(t, b)| f64::from(t[usize::from(*b)]))
                    .sum();
                out[base + f * channels + c] = sum as f32;
            }
        }
        Ok(())
    }
}

/// 176.4 kHz or 192 kHz: whole bytes of DSD make one frame, so nothing has to
/// be resampled.
fn pcm_rate(dsd_rate: u32) -> Option<u32> {
    [176_400, 192_000]
        .into_iter()
        .find(|pcm| dsd_rate > 0 && dsd_rate.is_multiple_of(pcm * 8))
}

/// A windowed sinc (Kaiser), a whole even number of bytes long, that leaves
/// a constant as loud as it was.
fn taps(dsd_rate: f64) -> Vec<f64> {
    let width = 2.0 * PI * (STOP - PASS) / dsd_rate;
    let wanted = (DEPTH - 8.0) / (2.285 * width);
    let n = (wanted / 16.0).ceil() as usize * 16;
    let beta = 0.1102 * (DEPTH - 8.7);
    let cut = (PASS + STOP) / dsd_rate; // both edges: twice the middle
    let middle = (n as f64 - 1.0) / 2.0;
    let mut h: Vec<f64> = (0..n)
        .map(|i| {
            let x = i as f64 - middle;
            let sinc = (PI * cut * x).sin() / (PI * x);
            let edge = x / (middle + 0.5);
            sinc * bessel_i0(beta * (1.0 - edge * edge).sqrt())
        })
        .collect();
    let sum: f64 = h.iter().sum();
    h.iter_mut().for_each(|v| *v /= sum);
    h
}

/// The modified Bessel function of order zero.
fn bessel_i0(x: f64) -> f64 {
    let (mut sum, mut term, mut k) = (1.0, 1.0, 1.0);
    while term > sum * 1e-17 {
        term *= (x / (2.0 * k)).powi(2);
        sum += term;
        k += 1.0;
    }
    sum
}

#[cfg(test)]
mod tests {
    use super::*;

    fn gain_db(h: &[f64], rate: f64, hz: f64) -> f64 {
        let (mut re, mut im) = (0.0, 0.0);
        for (i, v) in h.iter().enumerate() {
            let a = 2.0 * PI * hz / rate * i as f64;
            re += v * a.cos();
            im -= v * a.sin();
        }
        20.0 * f64::hypot(re, im).log10()
    }

    #[test]
    fn the_low_pass_keeps_the_music_and_drops_the_noise() {
        for rate in [2_822_400.0, 5_644_800.0, 11_289_600.0, 3_072_000.0] {
            let h = taps(rate);
            assert!(h.len().is_multiple_of(16));
            for hz in [0.0, 20.0, 1_000.0, 20_000.0, 24_000.0] {
                let db = gain_db(&h, rate, hz);
                assert!(db.abs() < 0.001, "{rate}: {db} dB at {hz} Hz");
            }
            let mut hz = 56_000.0;
            while hz < rate / 2.0 {
                let db = gain_db(&h, rate, hz);
                assert!(db < -140.0, "{rate}: {db} dB at {hz} Hz");
                hz += 1_777.0;
            }
        }
    }

    #[test]
    fn the_rate_follows_the_family() {
        for (dsd, pcm) in [
            (2_822_400, Some(176_400)),
            (5_644_800, Some(176_400)),
            (22_579_200, Some(176_400)),
            (3_072_000, Some(192_000)),
            (6_144_000, Some(192_000)),
            (1_411_200, Some(176_400)),
            (44_100, None),
            (2_822_401, None),
            (0, None),
        ] {
            assert_eq!(pcm_rate(dsd), pcm, "{dsd}");
        }
    }
}
