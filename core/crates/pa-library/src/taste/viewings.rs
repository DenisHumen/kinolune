// SPDX-License-Identifier: MPL-2.0
//! Rows of the journal as viewings (docs/design/recommendations.md §3).
//!
//! A pause for the night, a switch from the player to the TV and a second
//! start are one viewing; a minute by accident is none. Watched to the end
//! and begun anew is another viewing, however soon.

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

/// To the end, and at least half of it really watched.
fn is_finished(watched: i64, furthest: i64, duration: i64) -> bool {
    furthest * 10 >= duration * 9 && watched * 2 >= duration
}

/// How many of `plays` (of one item, by time) are its first viewing.
fn first_viewing(plays: &[&Play]) -> usize {
    let (mut watched, mut furthest) = (0, 0);
    let mut duration = None;
    for (n, p) in plays.iter().enumerate() {
        if n > 0 {
            let pause = p.started_at_ms - plays[n - 1].reported_at_ms;
            // The credits another day are still the same viewing.
            let anew = duration
                .is_some_and(|d| is_finished(watched, furthest, d) && p.start_position_ms * 2 < d);
            if pause >= SAME_VIEWING_MS || anew {
                return n;
            }
        }
        watched += p.watched_ms;
        furthest = furthest.max(p.furthest_ms);
        duration = p.duration_ms.filter(|d| *d > 0).or(duration);
    }
    plays.len()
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
    if is_finished(watched, furthest, duration) {
        return Some(Verdict::Finished);
    }
    let at_the_end = furthest * 10 >= duration * 9;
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
        let mut liked = false;
        while let [first, ..] = rest {
            let n = first_viewing(rest);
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
            // Seen to the end once and switched on again for a while: that is
            // not giving it up.
            if verdict == Verdict::Dropped && liked {
                continue;
            }
            liked |= verdict == Verdict::Finished;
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
        // Double speed counts in full.
        let mut fast = play(EVENING, 0, 0);
        for m in 1..=48 {
            fast.report(2 * m * 60_000, None, EVENING + m * 60_000);
        }
        assert_eq!(verdicts(&[fast]), [Verdict::Finished]);
    }

    /// Media3 answers once, at its end.
    #[test]
    fn a_single_report_proves_only_its_time() {
        let once = |from: i64, to: i64, minutes: i64| {
            let mut p = play(EVENING, from, from);
            p.report(to * 60_000, None, EVENING + minutes * 60_000);
            p
        };
        // The whole of it, with a pause too.
        assert_eq!(verdicts(&[once(0, 97, 97)]), [Verdict::Finished]);
        assert_eq!(verdicts(&[once(0, 97, 150)]), [Verdict::Finished]);
        // A quarter, then to the end by seeking: it was not seen to the end.
        let p = once(0, 100, 26);
        assert_eq!(p.watched_ms, 26 * 60_000);
        assert_eq!(verdicts(&[p]), [Verdict::Partial]);
        // Most of the time, but not all of it.
        assert_eq!(verdicts(&[once(0, 100, 60)]), [Verdict::Partial]);
        // Resumed at 40, went back to the beginning and watched 39.
        let p = once(40, 39, 39);
        assert_eq!(p.watched_ms, 39 * 60_000);
        // A slow start a few seconds before the place is not a way back.
        let mut p = play(EVENING, 40, 40);
        p.report(40 * 60_000 - 5000, None, EVENING + 3 * 60_000);
        assert_eq!(p.watched_ms, 0);
    }

    #[test]
    fn a_favourite_is_seen_anew_each_time() {
        // Every Saturday for twenty weeks, the last time yesterday.
        let weekly: Vec<Play> = (0..20)
            .map(|w| play(EVENING + w * 7 * DAY_MS, 0, 95))
            .collect();
        let v = viewings(&weekly, EVENING + (19 * 7 + 1) * DAY_MS);
        assert_eq!(v.len(), 20);
        assert_eq!(v[19].started_at_ms, EVENING + 19 * 7 * DAY_MS);
        // Every evening.
        let nightly: Vec<Play> = (0..30).map(|d| play(EVENING + d * DAY_MS, 0, 95)).collect();
        assert_eq!(viewings(&nightly, LATER).len(), 30);
        // The credits the next day, and a glance a week later: one viewing.
        let one = [
            play(EVENING, 0, 92),
            play(EVENING + DAY_MS, 92, 99),
            play(EVENING + 7 * DAY_MS, 0, 10),
        ];
        assert_eq!(verdicts(&one), [Verdict::Finished]);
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
