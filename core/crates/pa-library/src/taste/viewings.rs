// SPDX-License-Identifier: MPL-2.0
//! Rows of the journal as viewings (docs/design/recommendations.md §3).
//!
//! A pause for the night, a switch from the player to the TV and a second
//! start are one viewing; a minute by accident is none.

use std::collections::HashMap;

use super::store::Play;
use super::{Region, WatchContext, viewer_day};

const DAY_MS: i64 = 24 * 60 * 60 * 1000;
/// Starts of one title closer than this are one viewing.
const SAME_VIEWING_MS: i64 = 14 * DAY_MS;
/// Whoever does not come back for so long has dropped it.
const DROPPED_AFTER_MS: i64 = 7 * DAY_MS;
const ACCIDENT_MS: i64 = 2 * 60_000;
const SHORT_VIDEO_MS: i64 = 10 * 60_000;

/// How a viewing ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    /// To the end, and at least half of it really watched.
    Finished,
    /// More than a fifth.
    Partial,
    /// Less, and never again.
    Dropped,
}

/// One viewing of a movie or an episode.
#[derive(Debug, Clone, PartialEq)]
pub struct Viewing {
    pub media_key: String,
    pub work_key: String,
    pub series: bool,
    pub started_at_ms: i64,
    pub last_at_ms: i64,
    /// [`viewer_day`] of the start.
    pub day: i64,
    pub context: WatchContext,
    pub verdict: Verdict,
    pub features: Vec<String>,
}

impl Viewing {
    /// What it says for the taste; nothing for a dropped one.
    pub fn signal(&self) -> f64 {
        match self.verdict {
            Verdict::Finished => 1.0,
            Verdict::Partial => 0.4,
            Verdict::Dropped => 0.0,
        }
    }
}

/// So little that it was not meant: under two minutes, or under a fifth of
/// a video shorter than ten.
pub fn is_accident(watched_ms: i64, duration_ms: Option<i64>) -> bool {
    match duration_ms {
        Some(d) if d < SHORT_VIDEO_MS => watched_ms * 5 < d,
        _ => watched_ms < ACCIDENT_MS,
    }
}

fn judge(
    watched: i64,
    furthest: i64,
    duration: Option<i64>,
    context: &WatchContext,
    last_at_ms: i64,
    now_ms: i64,
) -> Option<Verdict> {
    if is_accident(watched, duration) {
        return None;
    }
    let Some(duration) = duration.filter(|d| *d > 0) else {
        return Some(Verdict::Partial);
    };
    let at_the_end = furthest * 10 >= duration * 9;
    if at_the_end && watched * 2 >= duration {
        return Some(Verdict::Finished);
    }
    if watched * 5 > duration {
        return Some(Verdict::Partial);
    }
    // To the end by seeking: that says nothing. Nor does falling asleep.
    let asleep = context.hour >= 22 || context.hour < 5;
    (!at_the_end && !asleep && now_ms - last_at_ms >= DROPPED_AFTER_MS).then_some(Verdict::Dropped)
}

/// The viewings in `plays` (of one profile, any order), oldest first.
pub fn viewings(plays: &[Play], now_ms: i64) -> Vec<Viewing> {
    let mut by_item: HashMap<&str, Vec<&Play>> = HashMap::new();
    for p in plays {
        by_item.entry(&p.media_key).or_default().push(p);
    }
    let mut out = Vec::new();
    for mut plays in by_item.into_values() {
        plays.sort_by_key(|p| (p.started_at_ms, p.id));
        let mut rest = plays.as_slice();
        while let [first, ..] = rest {
            let mut n = 1;
            while n < rest.len()
                && rest[n].started_at_ms - rest[n - 1].reported_at_ms < SAME_VIEWING_MS
            {
                n += 1;
            }
            let (same, later) = rest.split_at(n);
            rest = later;
            let last = same[n - 1];
            // The calendar of the region matters for today only.
            let context = WatchContext::at(first.started_at_ms, first.utc_offset_min, Region::En);
            let verdict = judge(
                same.iter().map(|p| p.watched_ms).sum(),
                same.iter().map(|p| p.furthest_ms).max().unwrap_or(0),
                same.iter().rev().find_map(|p| p.duration_ms),
                &context,
                last.reported_at_ms,
                now_ms,
            );
            let Some(verdict) = verdict else { continue };
            out.push(Viewing {
                media_key: last.media_key.clone(),
                work_key: last.work_key.clone(),
                series: last.series,
                started_at_ms: first.started_at_ms,
                last_at_ms: last.reported_at_ms,
                day: viewer_day(first.started_at_ms, first.utc_offset_min),
                context,
                verdict,
                features: last.features.clone(),
            });
        }
    }
    out.sort_by(|a, b| (a.started_at_ms, &a.media_key).cmp(&(b.started_at_ms, &b.media_key)));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR: i64 = 60 * 60_000;
    /// 2026-09-01 20:00 UTC, a Tuesday.
    const EVENING: i64 = 1_788_220_800_000 + 20 * HOUR;
    const LATER: i64 = EVENING + 30 * DAY_MS;

    /// Watched from `from` to `to` minutes of a film of 100.
    fn play(at: i64, from: i64, to: i64) -> Play {
        let mut p = Play {
            id: 0,
            profile: "p".into(),
            media_key: "tmdb:movie:1".into(),
            work_key: "tmdb:movie:1".into(),
            series: false,
            started_at_ms: at,
            utc_offset_min: 0,
            reported_at_ms: at,
            start_position_ms: from * 60_000,
            position_ms: from * 60_000,
            furthest_ms: from * 60_000,
            watched_ms: 0,
            duration_ms: None,
            features: vec![],
        };
        p.report(to * 60_000, Some(100 * 60_000), at + (to - from) * 60_000);
        p
    }

    fn verdicts(plays: &[Play]) -> Vec<Verdict> {
        viewings(plays, LATER).iter().map(|v| v.verdict).collect()
    }

    #[test]
    fn how_a_viewing_ends() {
        assert_eq!(verdicts(&[play(EVENING, 0, 95)]), [Verdict::Finished]);
        assert_eq!(verdicts(&[play(EVENING, 0, 60)]), [Verdict::Partial]);
        assert_eq!(verdicts(&[play(EVENING, 0, 15)]), [Verdict::Dropped]);
        assert_eq!(verdicts(&[play(EVENING, 0, 1)]), []);
        // Asleep at 23:00.
        assert_eq!(verdicts(&[play(EVENING + 3 * HOUR, 0, 15)]), []);
        // Two days later they may still come back.
        let fresh = [play(EVENING, 0, 15)];
        assert!(viewings(&fresh, EVENING + 2 * DAY_MS).is_empty());
    }

    #[test]
    fn seeking_is_not_watching() {
        let mut p = play(EVENING, 0, 5);
        p.report(97 * 60_000, None, p.reported_at_ms + 1000);
        assert_eq!(p.watched_ms, 5 * 60_000 + 3000);
        assert_eq!(p.furthest_ms, 97 * 60_000);
        assert_eq!(verdicts(&[p.clone()]), []);
        // Back and watched again: nothing is taken away.
        let before = p.watched_ms;
        p.report(0, None, p.reported_at_ms + 1000);
        assert_eq!(p.watched_ms, before);
        // The clock was set back: no time passed.
        p.report(60_000, None, 0);
        assert_eq!(p.watched_ms, before + 1000);
        // Double speed counts in full, a rare report too.
        let mut fast = play(EVENING, 0, 0);
        fast.report(96 * 60_000, None, EVENING + 48 * 60_000);
        assert_eq!(verdicts(&[fast]), [Verdict::Finished]);
    }

    #[test]
    fn parts_of_one_evening_are_one_viewing() {
        let day = [play(EVENING, 0, 50), play(EVENING + DAY_MS, 50, 95)];
        let v = viewings(&day, LATER);
        assert_eq!(v.len(), 1);
        assert_eq!(v[0].verdict, Verdict::Finished);
        assert_eq!(v[0].started_at_ms, EVENING);
        // A month later it is another one.
        let again = [play(EVENING, 0, 95), play(EVENING + 20 * DAY_MS, 0, 95)];
        assert_eq!(viewings(&again, LATER).len(), 2);
    }

    #[test]
    fn a_short_video_has_its_own_measure() {
        assert!(!is_accident(60_000, Some(4 * 60_000)));
        assert!(is_accident(40_000, Some(4 * 60_000)));
        assert!(is_accident(60_000, None));
    }
}
