// SPDX-License-Identifier: MPL-2.0
//! What the listener sets: crossfade, ReplayGain, pre-amp and clipping
//! protection (the same knobs as `AudioProfile` of `pa_player`, MUS-002).

use std::time::Duration;

/// Longest crossfade.
pub const MAX_CROSSFADE: Duration = Duration::from_secs(12);
/// Range of the pre-amp and of the gain for untagged tracks, in dB.
pub const GAIN_RANGE_DB: (f32, f32) = (-15.0, 15.0);

/// Which ReplayGain value a track plays with.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ReplayGainMode {
    /// No gain at all (and no pre-amp).
    Off,
    /// Track gain (album gain if the track has none).
    Track,
    /// Album gain (track gain if the track has none).
    Album,
    /// Album gain while the neighbouring track is of the same album, track
    /// gain otherwise (shuffle, playlists).
    #[default]
    Auto,
}

/// What follows the last track (or the current one).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Repeat {
    /// The queue ends.
    #[default]
    Off,
    /// The queue starts over.
    All,
    /// The current track starts over.
    One,
}

/// Settings of the engine. The gain changes at once, the crossfade from
/// the next joint on.
#[derive(Debug, Clone, PartialEq)]
pub struct AudioSettings {
    /// Crossfade between tracks of different albums, `0..=12 s`; zero is
    /// plain gapless. Between tracks of one album it never applies.
    pub crossfade: Duration,
    /// ReplayGain (and R128 of Opus) mode.
    pub replay_gain: ReplayGainMode,
    /// Added to the ReplayGain of tagged tracks, dB.
    pub preamp_db: f32,
    /// Gain of tracks without ReplayGain or R128 tags, dB.
    pub fallback_db: f32,
    /// Keeps `gain × peak ≤ 1` when the tags give a peak; tracks without a
    /// peak are clamped to full scale at the output instead.
    pub clip_protection: bool,
    /// The queue ends at a track that fails instead of going on with the
    /// next one: for a caller that continues in another player.
    pub stop_on_failure: bool,
}

impl Default for AudioSettings {
    fn default() -> Self {
        Self {
            crossfade: Duration::ZERO,
            replay_gain: ReplayGainMode::Auto,
            preamp_db: 0.0,
            fallback_db: 0.0,
            clip_protection: true,
            stop_on_failure: false,
        }
    }
}

impl AudioSettings {
    /// The settings with every value in its range (crossfade at most
    /// [`MAX_CROSSFADE`], gains within [`GAIN_RANGE_DB`]).
    #[must_use]
    pub fn clamped(mut self) -> Self {
        self.crossfade = self.crossfade.min(MAX_CROSSFADE);
        let (lo, hi) = GAIN_RANGE_DB;
        self.preamp_db = finite_or_zero(self.preamp_db).clamp(lo, hi);
        self.fallback_db = finite_or_zero(self.fallback_db).clamp(lo, hi);
        self
    }

    /// Crossfade length in frames at `rate`.
    #[must_use]
    pub fn crossfade_frames(&self, rate: u32) -> usize {
        let frames = self.crossfade.as_secs_f64() * f64::from(rate);
        frames.round() as usize
    }
}

fn finite_or_zero(v: f32) -> f32 {
    if v.is_finite() { v } else { 0.0 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clamping() {
        let s = AudioSettings {
            crossfade: Duration::from_secs(30),
            preamp_db: 40.0,
            fallback_db: f32::NAN,
            ..AudioSettings::default()
        }
        .clamped();
        assert_eq!(s.crossfade, MAX_CROSSFADE);
        assert_eq!(s.preamp_db, 15.0);
        assert_eq!(s.fallback_db, 0.0);
        assert_eq!(s.crossfade_frames(48_000), 12 * 48_000);
    }
}
