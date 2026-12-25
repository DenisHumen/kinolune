// SPDX-License-Identifier: MPL-2.0
//! On-device recommendations (LIB-032, DSN-018; ADR-0241 and
//! docs/design/recommendations.md, which has every number used here).
//!
//! - **When** ([`WatchContext`]): the local moment a play started — part of
//!   the day, weekday, holiday of the app's [`Region`]. The day of a viewer
//!   begins at 05:00 ([`viewer_day`]): one in the night of a Saturday is
//!   still Friday night.
//! - **What was watched** ([`store::TasteStore`]): a journal in a file of
//!   its own, `taste/taste.db`, per profile. Its rows become
//!   [`viewings::Viewing`]s: finished, watched in part, dropped.
//! - **What to offer** ([`Recommender`], [`score::TasteRecommender`]): how
//!   much more often a person watches something than their library has it,
//!   in general and at this time of the day. The taste is computed from the
//!   journal every time and stored nowhere, so nothing counts twice, and
//!   undo and clearing need no second bookkeeping.
//! - **Why** ([`reasons::Reason`]): only what the journal of this device
//!   proves.
//!
//! This module knows titles by keys and features only; `pa_catalog::for_you`
//! reads them from the library, with the limits of the profile.
//!
//! Nothing here queues sync operations, logs or talks to the network, and
//! the file is not part of the library database, its copies or system
//! backups (tests/taste_on_device.rs). `watch_journal` and `taste_weights`
//! of LIB-032 stay empty in the library database until a migration drops
//! them.

#[cfg(target_vendor = "apple")]
mod apple;
pub mod genres;
pub mod reasons;
pub mod score;
pub mod store;
pub mod viewings;

pub use reasons::{Days, Facts, Reason, Role};
pub use score::{Evidence, Now, Seed, TasteRecommender};
pub use store::{Feedback, Play, Shown, TasteStore};
pub use viewings::{Verdict, Viewing, viewings};

use crate::Error;

// ---------------------------------------------------------------------------
// Context
// ---------------------------------------------------------------------------

/// Holiday calendar: follows the app's language (ru, uk, en).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Region {
    Ru,
    Uk,
    En,
}

impl Region {
    /// Region of a language tag (`ru`, `uk-UA`, `en_US`…); anything else
    /// falls back to [`Region::En`].
    pub fn from_language(tag: &str) -> Self {
        let lang = tag
            .split(['-', '_'])
            .next()
            .unwrap_or_default()
            .to_ascii_lowercase();
        match lang.as_str() {
            "ru" => Self::Ru,
            "uk" => Self::Uk,
            _ => Self::En,
        }
    }
}

/// A local date and time, as the device sees it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LocalMoment {
    pub year: i32,
    /// 1–12.
    pub month: u8,
    /// 1–31.
    pub day: u8,
    /// 0–23.
    pub hour: u8,
    /// ISO weekday: 1 = Monday … 7 = Sunday.
    pub weekday: u8,
}

const HOUR_MS: i64 = 60 * 60 * 1000;
const DAY_MS: i64 = 24 * HOUR_MS;
/// The day of a viewer begins at this hour.
const DAY_BEGINS_HOUR: i64 = 5;

/// Year, month and day of a number of days since 1970-01-01.
fn civil(days: i64) -> (i32, u8, u8) {
    // Years that begin in March, so that a leap day is the last one.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let of_era = z.rem_euclid(146_097);
    let year = (of_era - of_era / 1460 + of_era / 36_524 - of_era / 146_096) / 365;
    let of_year = of_era - (365 * year + year / 4 - year / 100);
    let m = (5 * of_year + 2) / 153;
    let day = of_year - (153 * m + 2) / 5 + 1;
    let month = if m < 10 { m + 3 } else { m - 9 };
    let year = year + era * 400 + i64::from(month <= 2);
    let small = |v: i64| u8::try_from(v).unwrap_or(1);
    (
        i32::try_from(year).unwrap_or(1970),
        small(month),
        small(day),
    )
}

/// The day a viewer would call it, in days since 1970-01-01: it begins at
/// 05:00 on the wall. `utc_offset_min` is how far that clock is ahead of
/// UTC at that moment.
pub fn viewer_day(at_ms: i64, utc_offset_min: i32) -> i64 {
    (at_ms + i64::from(utc_offset_min) * 60_000 - DAY_BEGINS_HOUR * HOUR_MS).div_euclid(DAY_MS)
}

/// Meteorological season of the northern hemisphere (all three regions).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Season {
    Winter,
    Spring,
    Summer,
    Autumn,
}

impl Season {
    pub fn of_month(month: u8) -> Self {
        match month {
            3..=5 => Self::Spring,
            6..=8 => Self::Summer,
            9..=11 => Self::Autumn,
            _ => Self::Winter,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Winter => "winter",
            Self::Spring => "spring",
            Self::Summer => "summer",
            Self::Autumn => "autumn",
        }
    }
}

/// Part of the day a play starts in.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum DayPart {
    /// 05:00–11:59.
    Morning,
    /// 12:00–17:59.
    Day,
    /// 18:00–21:59.
    Evening,
    /// 22:00–04:59.
    Night,
}

impl DayPart {
    pub fn of_hour(hour: u8) -> Self {
        match hour {
            5..=11 => Self::Morning,
            12..=17 => Self::Day,
            18..=21 => Self::Evening,
            _ => Self::Night,
        }
    }

    /// Hours (0–23) of this part.
    pub fn hours(self) -> &'static [u8] {
        match self {
            Self::Morning => &[5, 6, 7, 8, 9, 10, 11],
            Self::Day => &[12, 13, 14, 15, 16, 17],
            Self::Evening => &[18, 19, 20, 21],
            Self::Night => &[22, 23, 0, 1, 2, 3, 4],
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Morning => "morning",
            Self::Day => "day",
            Self::Evening => "evening",
            Self::Night => "night",
        }
    }
}

/// A holiday that themed picks can follow.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Holiday {
    NewYear,
    Christmas,
    Valentine,
    Halloween,
    /// Ukraine, 24 August.
    IndependenceDayUa,
    /// United States, the fourth Thursday of November.
    Thanksgiving,
}

impl Holiday {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::NewYear => "new_year",
            Self::Christmas => "christmas",
            Self::Valentine => "valentine",
            Self::Halloween => "halloween",
            Self::IndependenceDayUa => "independence_day_ua",
            Self::Thanksgiving => "thanksgiving",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        Some(match s {
            "new_year" => Self::NewYear,
            "christmas" => Self::Christmas,
            "valentine" => Self::Valentine,
            "halloween" => Self::Halloween,
            "independence_day_ua" => Self::IndependenceDayUa,
            "thanksgiving" => Self::Thanksgiving,
            _ => return None,
        })
    }

    /// Features (see [`feature`]) of titles that fit this holiday: TMDB
    /// keywords in English and the moods the app may tag.
    pub fn features(self) -> &'static [&'static str] {
        match self {
            Self::NewYear | Self::Christmas => &[
                "keyword:christmas",
                "keyword:new year's eve",
                "keyword:new year",
                "keyword:santa claus",
                "keyword:holiday",
                "mood:festive",
            ],
            Self::Valentine => &[
                "keyword:valentine's day",
                "keyword:romance",
                "genre:romance",
            ],
            Self::Halloween => &["keyword:halloween", "genre:horror", "mood:spooky"],
            Self::IndependenceDayUa => &["keyword:ukraine", "mood:patriotic"],
            Self::Thanksgiving => &["keyword:thanksgiving", "mood:family"],
        }
    }

    /// The holiday of a local date in a region, if any.
    pub fn of(region: Region, month: u8, day: u8, weekday: u8) -> Option<Self> {
        match (region, month, day) {
            // Winter holidays: ru has the long New Year break (1–8 January)
            // with Orthodox Christmas on 7 January; Ukraine has celebrated
            // Christmas on 25 December since 2023.
            (Region::Ru, 1, 6 | 7) => Some(Self::Christmas),
            (Region::Ru, 1, 1..=8) | (Region::Ru, 12, 30 | 31) => Some(Self::NewYear),
            (Region::Uk | Region::En, 12, 24..=26) => Some(Self::Christmas),
            (_, 12, 31) | (_, 1, 1) => Some(Self::NewYear),
            (_, 2, 14) => Some(Self::Valentine),
            (_, 10, 31) => Some(Self::Halloween),
            (Region::Uk, 8, 24) => Some(Self::IndependenceDayUa),
            (Region::En, 11, 22..=28) if weekday == 4 => Some(Self::Thanksgiving),
            _ => None,
        }
    }
}

/// When a play starts: what the recommender reads.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WatchContext {
    /// Local hour, 0–23.
    pub hour: u8,
    /// ISO weekday, 1 = Monday.
    pub weekday: u8,
    pub weekend: bool,
    pub season: Season,
    pub holiday: Option<Holiday>,
}

impl WatchContext {
    /// Context of a local moment in a region. Rejects impossible values.
    pub fn of(moment: LocalMoment, region: Region) -> Result<Self, Error> {
        let LocalMoment {
            month,
            day,
            hour,
            weekday,
            ..
        } = moment;
        if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
            return Err(Error::Invalid("date"));
        }
        if hour > 23 {
            return Err(Error::Invalid("hour"));
        }
        if !(1..=7).contains(&weekday) {
            return Err(Error::Invalid("weekday"));
        }
        Ok(Self {
            hour,
            weekday,
            weekend: weekday >= 6,
            season: Season::of_month(month),
            holiday: Holiday::of(region, month, day, weekday),
        })
    }

    /// Context of a moment on the clock of the viewer: the hour on the wall
    /// and the day of [`viewer_day`].
    pub fn at(at_ms: i64, utc_offset_min: i32, region: Region) -> Self {
        let local = at_ms + i64::from(utc_offset_min) * 60_000;
        let hour = u8::try_from(local.rem_euclid(DAY_MS) / HOUR_MS).unwrap_or(0);
        let days = viewer_day(at_ms, utc_offset_min);
        let (_, month, day) = civil(days);
        // 1970-01-01 was a Thursday.
        let weekday = u8::try_from((days + 3).rem_euclid(7) + 1).unwrap_or(1);
        Self {
            hour,
            weekday,
            weekend: weekday >= 6,
            season: Season::of_month(month),
            holiday: Holiday::of(region, month, day, weekday),
        }
    }

    pub fn day_part(&self) -> DayPart {
        DayPart::of_hour(self.hour)
    }
}

// ---------------------------------------------------------------------------
// Titles and the recommender seam
// ---------------------------------------------------------------------------

/// A feature name: `kind:value`, value trimmed and in lower case, inner
/// whitespace collapsed. Kinds in use: `genre`
/// ([`genres::in_english`]), `kind`, `length`, `decade`, `director`,
/// `actor` (people by an external id, e.g. `actor:tmdb:31`); `keyword` and
/// `mood` wait for metadata that has them.
pub fn feature(kind: &str, value: &str) -> String {
    let value = value.split_whitespace().collect::<Vec<_>>().join(" ");
    format!("{}:{}", kind.trim().to_lowercase(), value.to_lowercase())
}

/// A title of the library.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Candidate {
    pub work_key: String,
    /// Its features (see [`feature`]).
    pub features: Vec<String>,
    /// Number of votes: how known it is.
    pub votes: Option<u32>,
    /// 0–10.
    pub rating: Option<f64>,
    /// Titles of one franchise share it.
    pub franchise: Option<i64>,
    /// Begun long ago and left.
    pub started: bool,
}

/// A ranked candidate.
#[derive(Debug, Clone, PartialEq)]
pub struct Pick {
    /// Its place among the candidates.
    pub index: usize,
    pub work_key: String,
    pub score: f64,
}

/// The one seam of recommendations: orders candidates for a moment.
/// Implementations must be stable: candidates with equal scores keep their
/// given order.
pub trait Recommender {
    fn rank(&self, candidates: &[Candidate], now: &Now) -> Vec<Pick>;
}

/// Picks one of `picks` at random with weight `exp(score)`, so liked titles
/// come up a bit more often but anything can («Мне повезёт»). `u` is a
/// uniform random number in `[0, 1)`.
pub fn weighted_choice(picks: &[Pick], u: f64) -> Option<&Pick> {
    let max = picks
        .iter()
        .map(|p| p.score)
        .fold(f64::NEG_INFINITY, f64::max);
    let weights: Vec<f64> = picks.iter().map(|p| (p.score - max).exp()).collect();
    let total: f64 = weights.iter().sum();
    if picks.is_empty() || !total.is_finite() || total <= 0.0 {
        return picks.first();
    }
    let mut target = u.clamp(0.0, 1.0) * total;
    for (pick, w) in picks.iter().zip(&weights) {
        if target < *w {
            return Some(pick);
        }
        target -= w;
    }
    picks.last()
}

#[cfg(test)]
mod tests {
    use super::*;

    const MON: u8 = 1;
    const THU: u8 = 4;
    const SAT: u8 = 6;

    fn moment(month: u8, day: u8, hour: u8, weekday: u8) -> LocalMoment {
        LocalMoment {
            year: 2026,
            month,
            day,
            hour,
            weekday,
        }
    }

    fn ctx(month: u8, day: u8, hour: u8, weekday: u8, region: Region) -> WatchContext {
        WatchContext::of(moment(month, day, hour, weekday), region).unwrap()
    }

    #[test]
    fn context_of_a_moment() {
        let c = ctx(12, 11, 23, SAT, Region::Uk);
        assert_eq!(c.day_part(), DayPart::Night);
        assert!(c.weekend);
        assert_eq!(c.season, Season::Winter);
        assert_eq!(c.holiday, None);
        assert_eq!(ctx(7, 1, 9, MON, Region::En).day_part(), DayPart::Morning);
        assert!(!ctx(7, 1, 9, MON, Region::En).weekend);
        assert_eq!(ctx(4, 1, 13, MON, Region::En).season, Season::Spring);
        assert_eq!(ctx(10, 1, 19, MON, Region::En).season, Season::Autumn);
        assert!(WatchContext::of(moment(13, 1, 0, 1), Region::En).is_err());
        assert!(WatchContext::of(moment(1, 1, 24, 1), Region::En).is_err());
        assert!(WatchContext::of(moment(1, 1, 0, 0), Region::En).is_err());
    }

    #[test]
    fn holidays_follow_the_region() {
        // Christmas: 25 December in Ukraine and in English, 7 January in ru.
        assert_eq!(
            ctx(12, 25, 20, 5, Region::Uk).holiday,
            Some(Holiday::Christmas)
        );
        assert_eq!(
            ctx(12, 25, 20, 5, Region::En).holiday,
            Some(Holiday::Christmas)
        );
        assert_eq!(ctx(12, 25, 20, 5, Region::Ru).holiday, None);
        assert_eq!(
            ctx(1, 7, 20, 3, Region::Ru).holiday,
            Some(Holiday::Christmas)
        );
        // The long New Year break is ru only.
        assert_eq!(ctx(1, 4, 20, 7, Region::Ru).holiday, Some(Holiday::NewYear));
        assert_eq!(ctx(1, 4, 20, 7, Region::Uk).holiday, None);
        assert_eq!(
            ctx(12, 31, 22, 4, Region::Uk).holiday,
            Some(Holiday::NewYear)
        );
        assert_eq!(
            ctx(2, 14, 20, 6, Region::Ru).holiday,
            Some(Holiday::Valentine)
        );
        assert_eq!(
            ctx(10, 31, 20, 6, Region::En).holiday,
            Some(Holiday::Halloween)
        );
        assert_eq!(
            ctx(8, 24, 12, 1, Region::Uk).holiday,
            Some(Holiday::IndependenceDayUa)
        );
        assert_eq!(ctx(8, 24, 12, 1, Region::En).holiday, None);
        // Thanksgiving 2026: Thursday 26 November.
        assert_eq!(
            ctx(11, 26, 18, THU, Region::En).holiday,
            Some(Holiday::Thanksgiving)
        );
        assert_eq!(ctx(11, 25, 18, 3, Region::En).holiday, None);
        assert_eq!(Region::from_language("uk-UA"), Region::Uk);
        assert_eq!(Region::from_language("ru"), Region::Ru);
        assert_eq!(Region::from_language("de_DE"), Region::En);
    }

    #[test]
    fn features_are_normalized() {
        assert_eq!(
            feature("Genre", "  Science   Fiction "),
            "genre:science fiction"
        );
        assert_eq!(
            feature("keyword", "New Year's Eve"),
            "keyword:new year's eve"
        );
    }

    #[test]
    fn the_day_of_a_viewer_ends_at_five() {
        // 2026-12-26 01:30 in Kyiv (UTC+2), a Saturday on the wall.
        let late = 1_798_241_400_000;
        let c = WatchContext::at(late, 120, Region::Uk);
        assert_eq!((c.hour, c.weekday, c.weekend), (1, 5, false));
        assert_eq!(c.day_part(), DayPart::Night);
        assert_eq!(c.holiday, Some(Holiday::Christmas));
        let four_hours = 4 * HOUR_MS;
        let c = WatchContext::at(late + four_hours, 120, Region::Uk);
        assert_eq!((c.hour, c.weekday, c.weekend), (5, 6, true));
        assert_eq!(
            viewer_day(late, 120) + 1,
            viewer_day(late + four_hours, 120)
        );
        // The same instant in New York is the evening before.
        let c = WatchContext::at(late, -300, Region::En);
        assert_eq!((c.hour, c.weekday), (18, 5));
    }

    #[test]
    fn days_become_dates() {
        assert_eq!(civil(0), (1970, 1, 1));
        assert_eq!(civil(-1), (1969, 12, 31));
        assert_eq!(civil(11_016), (2000, 2, 29));
        assert_eq!(civil(20_811), (2026, 12, 24));
        assert_eq!(civil(21_243), (2028, 2, 29));
    }

    #[test]
    fn weighted_choice_favors_but_does_not_force() {
        let picks = vec![
            Pick {
                index: 0,
                work_key: "liked".into(),
                score: 2.0,
            },
            Pick {
                index: 1,
                work_key: "other".into(),
                score: 0.0,
            },
        ];
        let mut liked = 0;
        for i in 0..1000 {
            let u = f64::from(i) / 1000.0;
            if weighted_choice(&picks, u).unwrap().work_key == "liked" {
                liked += 1;
            }
        }
        // exp(2) / (exp(2) + 1) ≈ 0.88.
        assert!((860..=900).contains(&liked), "{liked}");
        assert!(weighted_choice(&[], 0.5).is_none());
    }
}
