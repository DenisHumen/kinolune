// SPDX-License-Identifier: MPL-2.0
//! Groundwork of on-device recommendations (LIB-032, ADR-NNNN).
//!
//! Three parts, all computed and stored **on this device only**:
//!
//! - **Watch context** ([`WatchContext::of`]): the local moment a play
//!   started — hour, part of the day, ISO weekday, weekend, season and the
//!   holiday of the app's [`Region`] (ru/uk/en calendars). The caller gives
//!   the local time ([`LocalMoment`]): the device knows its time zone, the
//!   core does not.
//! - **Watch journal** ([`record`], [`recent`], [`usual_at`]): what was
//!   played, when, how much and whether it was finished or abandoned —
//!   per profile, so a kid profile has its own.
//! - **Taste** ([`learn`], [`taste`]): one weight per feature (`genre:…`,
//!   `keyword:…`, `mood:…`, `director:…`, `actor:…`, see [`feature`]),
//!   raised by finished plays and lowered by abandoned ones and by «Не
//!   интересно» ([`NOT_INTERESTED`]).
//!
//! On top sits one seam, [`Recommender`]: it orders candidates for a
//! context and says why ([`Pick::because`]). The first implementation,
//! [`TasteRecommender`], is deliberately simple — «a bit more often what you
//! like» — plus two context hints (the holiday of the day and the shows
//! usually started at this part of the day). [`NeutralRecommender`] keeps
//! the given order: it is what the app uses while «Персональные подборки»
//! is off. The smart picks after the release (moment-aware shelves,
//! learning from skips, public data) are new implementations of the same
//! trait.
//!
//! Nothing here queues sync operations or talks to the network:
//! `watch_journal` and `taste_weights` never leave the device
//! (tests/taste_on_device.rs). Cloud features may only ever come with
//! Kinolune+ and the user's explicit consent (ADR-0228).

use std::collections::HashMap;

use rusqlite::{Connection, params};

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

    fn parse(s: &str) -> Result<Self, Error> {
        Ok(match s {
            "winter" => Self::Winter,
            "spring" => Self::Spring,
            "summer" => Self::Summer,
            "autumn" => Self::Autumn,
            _ => return Err(Error::Invalid("season")),
        })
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

/// When a play starts: what the journal stores and the recommender reads.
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

    pub fn day_part(&self) -> DayPart {
        DayPart::of_hour(self.hour)
    }
}

// ---------------------------------------------------------------------------
// Journal
// ---------------------------------------------------------------------------

/// How a play ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    /// Watched to the end (≥ 90 %).
    Finished,
    /// Dropped early (< 20 %).
    Abandoned,
    /// Left in the middle, or the length is unknown.
    Partial,
}

impl Outcome {
    /// Outcome of `watched_ms` out of `duration_ms`.
    pub fn of(watched_ms: u64, duration_ms: Option<u64>) -> Self {
        let Some(total) = duration_ms.filter(|d| *d > 0) else {
            return Self::Partial;
        };
        let share = watched_ms as f64 / total as f64;
        if share >= 0.9 {
            Self::Finished
        } else if share < 0.2 {
            Self::Abandoned
        } else {
            Self::Partial
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Finished => "finished",
            Self::Abandoned => "abandoned",
            Self::Partial => "partial",
        }
    }

    fn parse(s: &str) -> Result<Self, Error> {
        Ok(match s {
            "finished" => Self::Finished,
            "abandoned" => Self::Abandoned,
            "partial" => Self::Partial,
            _ => return Err(Error::Invalid("outcome")),
        })
    }

    /// How much this outcome moves the taste for the title's features.
    pub fn signal(self) -> f64 {
        match self {
            Self::Finished => 1.0,
            Self::Partial => 0.3,
            Self::Abandoned => -0.5,
        }
    }
}

/// Taste signal of «Не интересно».
pub const NOT_INTERESTED: f64 = -1.0;

/// Taste weights are clamped to ±this, so one long binge does not drown
/// everything else.
pub const MAX_WEIGHT: f64 = 20.0;

/// One play of a profile.
#[derive(Debug, Clone, PartialEq)]
pub struct Play {
    pub profile_id: i64,
    /// The item played (episode or movie key).
    pub media_key: String,
    /// The show or movie it belongs to; groups episodes of one show.
    pub work_key: String,
    /// Unix ms.
    pub started_at_ms: i64,
    pub context: WatchContext,
    pub watched_ms: u64,
    pub duration_ms: Option<u64>,
}

/// A stored play.
#[derive(Debug, Clone, PartialEq)]
pub struct JournalEntry {
    pub id: i64,
    pub play: Play,
    pub outcome: Outcome,
}

/// Writes a play to the journal; returns its id. The outcome is derived
/// from the watched share ([`Outcome::of`]).
pub fn record(conn: &Connection, play: &Play) -> Result<i64, Error> {
    if play.media_key.is_empty() || play.work_key.is_empty() {
        return Err(Error::Invalid("media key"));
    }
    let to_i64 = |v: u64| i64::try_from(v).map_err(|_| Error::Invalid("duration"));
    let duration = play
        .duration_ms
        .filter(|d| *d > 0)
        .map(to_i64)
        .transpose()?;
    let ctx = play.context;
    conn.execute(
        "INSERT INTO watch_journal (profile_id, media_key, work_key, started_at_ms, \
         local_hour, weekday, weekend, season, holiday, watched_ms, duration_ms, outcome) \
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
        params![
            play.profile_id,
            play.media_key,
            play.work_key,
            play.started_at_ms,
            ctx.hour,
            ctx.weekday,
            ctx.weekend,
            ctx.season.as_str(),
            ctx.holiday.map(Holiday::as_str),
            to_i64(play.watched_ms)?,
            duration,
            Outcome::of(play.watched_ms, play.duration_ms).as_str(),
        ],
    )?;
    Ok(conn.last_insert_rowid())
}

/// Records a play and learns from it in one transaction: the title's
/// `features` move by the play's [`Outcome::signal`].
pub fn record_and_learn(
    conn: &mut Connection,
    play: &Play,
    features: &[String],
) -> Result<i64, Error> {
    let tx = conn.transaction()?;
    let id = record(&tx, play)?;
    let signal = Outcome::of(play.watched_ms, play.duration_ms).signal();
    learn(&tx, play.profile_id, features, signal, play.started_at_ms)?;
    tx.commit()?;
    Ok(id)
}

/// The newest plays of a profile, newest first.
pub fn recent(conn: &Connection, profile_id: i64, limit: u32) -> Result<Vec<JournalEntry>, Error> {
    let mut stmt = conn.prepare(
        "SELECT id, profile_id, media_key, work_key, started_at_ms, local_hour, weekday, \
         weekend, season, holiday, watched_ms, duration_ms, outcome FROM watch_journal \
         WHERE profile_id = ?1 ORDER BY started_at_ms DESC, id DESC LIMIT ?2",
    )?;
    let rows = stmt.query_map(params![profile_id, limit], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, String>(3)?,
            r.get::<_, i64>(4)?,
            r.get::<_, u8>(5)?,
            r.get::<_, u8>(6)?,
            r.get::<_, bool>(7)?,
            r.get::<_, String>(8)?,
            r.get::<_, Option<String>>(9)?,
            r.get::<_, i64>(10)?,
            r.get::<_, Option<i64>>(11)?,
            r.get::<_, String>(12)?,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (id, profile, media, work, started, hour, weekday, weekend, season, holiday, w, d, o) =
            row?;
        out.push(JournalEntry {
            id,
            play: Play {
                profile_id: profile,
                media_key: media,
                work_key: work,
                started_at_ms: started,
                context: WatchContext {
                    hour,
                    weekday,
                    weekend,
                    season: Season::parse(&season)?,
                    holiday: holiday.as_deref().and_then(Holiday::parse),
                },
                watched_ms: u64::try_from(w).unwrap_or(0),
                duration_ms: d.and_then(|d| u64::try_from(d).ok()),
            },
            outcome: Outcome::parse(&o)?,
        });
    }
    Ok(out)
}

/// The shows and movies a profile usually starts in this part of the day
/// on this kind of day (weekday or weekend): work key and number of
/// plays, most played first. Abandoned plays do not count.
pub fn usual_at(
    conn: &Connection,
    profile_id: i64,
    part: DayPart,
    weekend: bool,
    limit: u32,
) -> Result<Vec<(String, u32)>, Error> {
    let hours = part
        .hours()
        .iter()
        .map(u8::to_string)
        .collect::<Vec<_>>()
        .join(",");
    let mut stmt = conn.prepare(&format!(
        "SELECT work_key, count(*) AS n FROM watch_journal \
         WHERE profile_id = ?1 AND weekend = ?2 AND local_hour IN ({hours}) \
         AND outcome <> 'abandoned' \
         GROUP BY work_key ORDER BY n DESC, max(started_at_ms) DESC LIMIT ?3"
    ))?;
    let rows = stmt.query_map(params![profile_id, weekend, limit], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, u32>(1)?))
    })?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Deletes plays older than `before_ms` (all profiles); returns how many.
pub fn prune_before(conn: &Connection, before_ms: i64) -> Result<usize, Error> {
    Ok(conn.execute(
        "DELETE FROM watch_journal WHERE started_at_ms < ?1",
        [before_ms],
    )?)
}

/// Forgets everything a profile's recommendations know: its journal and
/// taste. Used by «Очистить историю подборок».
pub fn forget(conn: &Connection, profile_id: i64) -> Result<(), Error> {
    conn.execute(
        "DELETE FROM watch_journal WHERE profile_id = ?1",
        [profile_id],
    )?;
    conn.execute(
        "DELETE FROM taste_weights WHERE profile_id = ?1",
        [profile_id],
    )?;
    Ok(())
}

// ---------------------------------------------------------------------------
// Taste
// ---------------------------------------------------------------------------

/// A feature name: `kind:value`, value trimmed and in lower case, inner
/// whitespace collapsed. Kinds in use: `genre`, `keyword`, `mood`,
/// `director`, `actor` (people by an external id, e.g. `actor:tmdb:31`).
pub fn feature(kind: &str, value: &str) -> String {
    let value = value.split_whitespace().collect::<Vec<_>>().join(" ");
    format!("{}:{}", kind.trim().to_lowercase(), value.to_lowercase())
}

/// Moves the weights of `features` by `signal`, clamped to ±[`MAX_WEIGHT`].
pub fn learn(
    conn: &Connection,
    profile_id: i64,
    features: &[String],
    signal: f64,
    now_ms: i64,
) -> Result<(), Error> {
    if !signal.is_finite() {
        return Err(Error::Invalid("signal"));
    }
    let mut stmt = conn.prepare(
        "INSERT INTO taste_weights (profile_id, feature, weight, updated_at_ms) \
         VALUES (?1, ?2, max(-?4, min(?4, ?3)), ?5) \
         ON CONFLICT (profile_id, feature) DO UPDATE SET \
         weight = max(-?4, min(?4, weight + ?3)), updated_at_ms = ?5",
    )?;
    for f in features.iter().filter(|f| !f.is_empty()) {
        stmt.execute(params![profile_id, f, signal, MAX_WEIGHT, now_ms])?;
    }
    Ok(())
}

/// The taste of a profile: feature → weight.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Taste {
    pub weights: HashMap<String, f64>,
}

/// Loads the taste of a profile.
pub fn taste(conn: &Connection, profile_id: i64) -> Result<Taste, Error> {
    let mut stmt =
        conn.prepare("SELECT feature, weight FROM taste_weights WHERE profile_id = ?1")?;
    let weights = stmt
        .query_map([profile_id], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, f64>(1)?))
        })?
        .collect::<Result<_, _>>()?;
    Ok(Taste { weights })
}

// ---------------------------------------------------------------------------
// Recommender seam
// ---------------------------------------------------------------------------

/// A title the recommender may pick.
#[derive(Debug, Clone, PartialEq)]
pub struct Candidate {
    pub work_key: String,
    /// Its features (see [`feature`]).
    pub features: Vec<String>,
}

/// Why a title was picked; the UI words it («потому что вы смотрите …»).
#[derive(Debug, Clone, PartialEq)]
pub enum Reason {
    /// The strongest liked feature of the title.
    Taste(String),
    /// It fits today's holiday.
    Holiday(Holiday),
    /// The profile usually starts it at this part of the day.
    Usual(DayPart),
}

/// A ranked candidate.
#[derive(Debug, Clone, PartialEq)]
pub struct Pick {
    pub work_key: String,
    pub score: f64,
    pub because: Option<Reason>,
}

/// The one seam of recommendations: orders candidates for a moment.
/// Implementations must be stable: candidates with equal scores keep their
/// given order.
pub trait Recommender {
    fn rank(&self, candidates: &[Candidate], ctx: &WatchContext) -> Vec<Pick>;
}

/// Keeps the given order: recommendations are off.
#[derive(Debug, Clone, Copy, Default)]
pub struct NeutralRecommender;

impl Recommender for NeutralRecommender {
    fn rank(&self, candidates: &[Candidate], _ctx: &WatchContext) -> Vec<Pick> {
        candidates
            .iter()
            .map(|c| Pick {
                work_key: c.work_key.clone(),
                score: 0.0,
                because: None,
            })
            .collect()
    }
}

/// Bonus of a title that fits today's holiday.
pub const HOLIDAY_BONUS: f64 = 1.5;
/// Bonus per usual play at this part of the day, up to [`USUAL_MAX_PLAYS`].
pub const USUAL_BONUS: f64 = 0.4;
pub const USUAL_MAX_PLAYS: u32 = 5;

/// «A bit more often what you like»: the sum of the title's taste weights,
/// each softened by `tanh` so no single feature dominates, plus the holiday
/// and the usual-time hints.
#[derive(Debug, Clone, Default)]
pub struct TasteRecommender {
    pub taste: Taste,
    /// Work key → plays usually started at the context's part of the day.
    pub usual: HashMap<String, u32>,
    /// The part of the day `usual` was loaded for.
    pub usual_part: Option<DayPart>,
}

impl TasteRecommender {
    /// Loads the taste of a profile and its usual titles for `ctx`.
    pub fn load(conn: &Connection, profile_id: i64, ctx: &WatchContext) -> Result<Self, Error> {
        let part = ctx.day_part();
        Ok(Self {
            taste: taste(conn, profile_id)?,
            usual: usual_at(conn, profile_id, part, ctx.weekend, 50)?
                .into_iter()
                .collect(),
            usual_part: Some(part),
        })
    }

    fn score(&self, c: &Candidate, ctx: &WatchContext) -> (f64, Option<Reason>) {
        let mut score = 0.0;
        let mut best: Option<(f64, Reason)> = None;
        let mut consider = |gain: f64, reason: Reason| {
            if gain > 0.0 && best.as_ref().is_none_or(|(g, _)| gain > *g) {
                best = Some((gain, reason));
            }
        };
        for f in &c.features {
            if let Some(w) = self.taste.weights.get(f) {
                let gain = (w / 5.0).tanh();
                score += gain;
                consider(gain, Reason::Taste(f.clone()));
            }
        }
        if let Some(h) = ctx.holiday
            && c.features
                .iter()
                .any(|f| h.features().contains(&f.as_str()))
        {
            score += HOLIDAY_BONUS;
            consider(HOLIDAY_BONUS, Reason::Holiday(h));
        }
        if self.usual_part == Some(ctx.day_part())
            && let Some(n) = self.usual.get(&c.work_key)
        {
            let gain = USUAL_BONUS * f64::from((*n).min(USUAL_MAX_PLAYS));
            score += gain;
            consider(gain, Reason::Usual(ctx.day_part()));
        }
        (score, best.map(|(_, r)| r))
    }
}

impl Recommender for TasteRecommender {
    fn rank(&self, candidates: &[Candidate], ctx: &WatchContext) -> Vec<Pick> {
        let mut picks: Vec<Pick> = candidates
            .iter()
            .map(|c| {
                let (score, because) = self.score(c, ctx);
                Pick {
                    work_key: c.work_key.clone(),
                    score,
                    because,
                }
            })
            .collect();
        // Stable: equal scores keep the given order.
        picks.sort_by(|a, b| b.score.total_cmp(&a.score));
        picks
    }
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

    fn cand(key: &str, features: &[&str]) -> Candidate {
        Candidate {
            work_key: key.into(),
            features: features.iter().map(|s| (*s).to_owned()).collect(),
        }
    }

    fn keys(picks: &[Pick]) -> Vec<&str> {
        picks.iter().map(|p| p.work_key.as_str()).collect()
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
    fn outcome_of_the_watched_share() {
        assert_eq!(Outcome::of(95, Some(100)), Outcome::Finished);
        assert_eq!(Outcome::of(10, Some(100)), Outcome::Abandoned);
        assert_eq!(Outcome::of(50, Some(100)), Outcome::Partial);
        assert_eq!(Outcome::of(50, None), Outcome::Partial);
        assert_eq!(Outcome::of(50, Some(0)), Outcome::Partial);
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
    fn taste_weighting_ranks_liked_titles_first() {
        let mut taste = Taste::default();
        taste.weights.insert("genre:comedy".into(), 6.0);
        taste.weights.insert("genre:horror".into(), -4.0);
        taste.weights.insert("actor:tmdb:31".into(), 2.0);
        let r = TasteRecommender {
            taste,
            ..TasteRecommender::default()
        };
        let c = ctx(6, 10, 14, 3, Region::En);
        let picks = r.rank(
            &[
                cand("tmdb:movie:1", &["genre:horror"]),
                cand("tmdb:movie:2", &["genre:drama"]),
                cand("tmdb:movie:3", &["genre:comedy", "actor:tmdb:31"]),
                cand("tmdb:movie:4", &["genre:comedy"]),
            ],
            &c,
        );
        assert_eq!(
            keys(&picks),
            [
                "tmdb:movie:3",
                "tmdb:movie:4",
                "tmdb:movie:2",
                "tmdb:movie:1"
            ]
        );
        assert_eq!(picks[1].because, Some(Reason::Taste("genre:comedy".into())));
        assert_eq!(picks[2].because, None);
        // tanh keeps a single feature bounded.
        assert!(picks[0].score < 2.0);
    }

    #[test]
    fn holiday_context_lifts_themed_titles() {
        let r = TasteRecommender::default();
        let list = [
            cand("tmdb:movie:1", &["genre:drama"]),
            cand("tmdb:movie:2", &["keyword:christmas", "genre:comedy"]),
        ];
        let ordinary = r.rank(&list, &ctx(6, 10, 20, 3, Region::Uk));
        assert_eq!(keys(&ordinary), ["tmdb:movie:1", "tmdb:movie:2"]);
        let christmas = r.rank(&list, &ctx(12, 25, 20, 5, Region::Uk));
        assert_eq!(keys(&christmas), ["tmdb:movie:2", "tmdb:movie:1"]);
        assert_eq!(
            christmas[0].because,
            Some(Reason::Holiday(Holiday::Christmas))
        );
        // Orthodox Christmas in ru uses the same theme.
        let ru = r.rank(&list, &ctx(1, 7, 20, 3, Region::Ru));
        assert_eq!(keys(&ru), ["tmdb:movie:2", "tmdb:movie:1"]);
    }

    #[test]
    fn neutral_recommender_keeps_order() {
        let list = [cand("a", &["keyword:christmas"]), cand("b", &[])];
        let picks = NeutralRecommender.rank(&list, &ctx(12, 25, 20, 5, Region::En));
        assert_eq!(keys(&picks), ["a", "b"]);
        assert!(picks.iter().all(|p| p.score == 0.0 && p.because.is_none()));
    }

    #[test]
    fn weighted_choice_favors_but_does_not_force() {
        let picks = vec![
            Pick {
                work_key: "liked".into(),
                score: 2.0,
                because: None,
            },
            Pick {
                work_key: "other".into(),
                score: 0.0,
                because: None,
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
