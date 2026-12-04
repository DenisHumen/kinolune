// SPDX-License-Identifier: MPL-2.0
//! The linear gain a track plays with.

use crate::settings::{AudioSettings, ReplayGainMode};
use crate::tags::{Gain, TrackTags};

/// Linear gain for `tags` under `settings`; `album_context` says whether a
/// neighbouring track is of the same album (for [`ReplayGainMode::Auto`]).
///
/// Tagged tracks get their gain plus the pre-amp; untagged ones the
/// fallback gain. With clipping protection and a known peak the gain is
/// lowered so that `gain × peak ≤ 1`.
#[must_use]
pub fn track_gain(settings: &AudioSettings, tags: &TrackTags, album_context: bool) -> f32 {
    let use_album = match settings.replay_gain {
        ReplayGainMode::Off => return 1.0,
        ReplayGainMode::Track => false,
        ReplayGainMode::Album => true,
        ReplayGainMode::Auto => album_context,
    };
    let chosen: Option<Gain> = if use_album {
        tags.album_gain.or(tags.track_gain)
    } else {
        tags.track_gain.or(tags.album_gain)
    };
    let Some(gain) = chosen else {
        return db_to_linear(settings.fallback_db);
    };
    let mut linear = db_to_linear(gain.db + settings.preamp_db);
    if settings.clip_protection
        && let Some(peak) = gain.peak
        && linear * peak > 1.0
    {
        linear = 1.0 / peak;
    }
    linear
}

/// dB → linear amplitude factor.
#[must_use]
pub fn db_to_linear(db: f32) -> f32 {
    10f32.powf(db / 20.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tags(track: Option<(f32, Option<f32>)>, album: Option<(f32, Option<f32>)>) -> TrackTags {
        TrackTags {
            track_gain: track.map(|(db, peak)| Gain { db, peak }),
            album_gain: album.map(|(db, peak)| Gain { db, peak }),
            ..TrackTags::default()
        }
    }

    fn close(a: f32, b: f32) -> bool {
        (a - b).abs() < 1e-4
    }

    #[test]
    fn modes() {
        let t = tags(Some((-6.0, None)), Some((-3.0, None)));
        let mut s = AudioSettings::default();
        assert!(close(track_gain(&s, &t, false), db_to_linear(-6.0)));
        assert!(close(track_gain(&s, &t, true), db_to_linear(-3.0)));
        s.replay_gain = ReplayGainMode::Track;
        assert!(close(track_gain(&s, &t, true), db_to_linear(-6.0)));
        s.replay_gain = ReplayGainMode::Album;
        assert!(close(track_gain(&s, &t, false), db_to_linear(-3.0)));
        s.replay_gain = ReplayGainMode::Off;
        s.preamp_db = 6.0;
        assert_eq!(track_gain(&s, &t, false), 1.0);
    }

    #[test]
    fn preamp_fallback_and_missing_values() {
        let s = AudioSettings {
            preamp_db: 3.0,
            fallback_db: -5.0,
            replay_gain: ReplayGainMode::Album,
            ..AudioSettings::default()
        };
        // Album mode falls back to the track gain, with the pre-amp.
        let t = tags(Some((-6.0, None)), None);
        assert!(close(track_gain(&s, &t, false), db_to_linear(-3.0)));
        // Untagged: fallback, no pre-amp.
        assert!(close(
            track_gain(&s, &TrackTags::default(), false),
            db_to_linear(-5.0)
        ));
    }

    #[test]
    fn clipping_protection() {
        // +6 dB on a track peaking at 0.9 would clip: 1/0.9 instead.
        let t = tags(Some((6.0, Some(0.9))), None);
        let mut s = AudioSettings::default();
        assert!(close(track_gain(&s, &t, false), 1.0 / 0.9));
        s.clip_protection = false;
        assert!(close(track_gain(&s, &t, false), db_to_linear(6.0)));
        // Below full scale nothing changes.
        let t = tags(Some((-6.0, Some(0.9))), None);
        s.clip_protection = true;
        assert!(close(track_gain(&s, &t, false), db_to_linear(-6.0)));
    }
}
