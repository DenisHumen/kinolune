// SPDX-License-Identifier: MPL-2.0
//! Reconciliation of corpus v0 episode positions with TMDB and TheTVDB
//! (META-025): `pa-eval positions`.
//!
//! The corpus generator (`tools/recognition-eval/corpus/gen/generate.py
//! --plan`) writes a *plan*: every claim its draft records rest on.
//!
//! - **Series** (`shows`): the TMDB position of an episode is its TVmaze
//!   aired position (season, number). A season is confirmed when every
//!   TVmaze episode of it exists in the TMDB season with the same number
//!   and, where both sides have one, an air date at most a day apart.
//! - **Anime** (`anime`, one AniDB entry each): by the rules of
//!   `titles.yaml` the entry's episodes 1..N sit in TMDB season `season`
//!   from `first`, and in TheTVDB's absolute order from `first`. Each range
//!   must exist, its first episode must air within a year of the entry's
//!   year, and an entry that ends its TMDB season must end it exactly
//!   (unless the work is a long ongoing one, whose TMDB season may already
//!   be longer than the pinned anime-offline-database release).
//!
//! The provider is the core's [`Provider`] (`tmdb/season`,
//! `tmdb/external_ids` of the META-009 client, and `tvdb/absolute`, see
//! [`tvdb_answer`]), so a check runs against a tape. Tapes hold provider
//! data and stay local (TMDB and TheTVDB terms); only the verdicts are
//! committed (`corpus/gen/positions.json`): per series season and per
//! AniDB entry `verified`, `disputed` with a short note, or `unchecked`
//! when the provider could not answer.

use std::collections::{BTreeMap, HashMap};

use serde::Deserialize;
use serde_json::{Map, Value, json};

use crate::provider::{Provider, ProviderError, ProviderRequest, Tape};

/// Air dates may differ by time zone: at most this many days apart.
const DATE_SLACK_DAYS: i64 = 1;
/// The first episode of an AniDB entry airs within this many years of the
/// entry's year (anime-offline-database gives the season year).
const YEAR_SLACK: i64 = 1;
/// Tape marker of a recorded "not found" answer.
pub const NOT_FOUND: &str = "pa_eval_not_found";
/// Mismatches listed in a note; the rest are counted.
const NOTE_ITEMS: usize = 3;

/// Claims of the draft records (`generate.py --plan`).
#[derive(Debug, Clone, Default, Deserialize)]
pub struct Plan {
    /// Series with TMDB positions taken from TVmaze.
    #[serde(default)]
    pub shows: Vec<ShowClaim>,
    /// AniDB entries with TMDB or TheTVDB absolute positions.
    #[serde(default)]
    pub anime: Vec<AnimeClaim>,
}

/// A series: its TMDB id and the TVmaze episodes the corpus may use.
#[derive(Debug, Clone, Deserialize)]
pub struct ShowClaim {
    /// TMDB id, `tv:<n>`.
    pub tmdb: String,
    /// Title, for messages.
    #[serde(default)]
    pub title: String,
    /// `(season, number, air date)` in TVmaze aired order.
    pub episodes: Vec<(u32, u32, Option<String>)>,
}

/// An AniDB entry and where `titles.yaml` places its episodes.
#[derive(Debug, Clone, Deserialize)]
pub struct AnimeClaim {
    /// AniDB id.
    pub aid: u64,
    /// Title, for messages.
    #[serde(default)]
    pub title: String,
    /// Year of the entry (anime-offline-database).
    #[serde(default)]
    pub year: Option<u32>,
    /// Regular episodes (anime-offline-database).
    pub episodes: u32,
    /// A long ongoing work: its TMDB season may run past the pinned count.
    #[serde(default)]
    pub long: bool,
    /// TMDB position of episode 1.
    #[serde(default)]
    pub tmdb: Option<TmdbStart>,
    /// TheTVDB absolute position of episode 1.
    #[serde(default)]
    pub tvdb_absolute: Option<AbsoluteStart>,
}

/// Episode 1 of an entry in a TMDB series.
#[derive(Debug, Clone, Deserialize)]
pub struct TmdbStart {
    /// TMDB id, `tv:<n>`.
    pub series: String,
    pub season: u32,
    /// Episode number of episode 1 in the season.
    pub first: u32,
    /// No later entry continues this season.
    #[serde(default)]
    pub last_in_season: bool,
}

/// Episode 1 of an entry in TheTVDB's absolute order of a series; the
/// TheTVDB id comes from TMDB's external ids of `series`.
#[derive(Debug, Clone, Deserialize)]
pub struct AbsoluteStart {
    /// TMDB id of the franchise series, `tv:<n>`.
    pub series: String,
    pub first: u32,
}

/// Outcome of one check.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Verified,
    Disputed,
    /// The provider could not answer (tape miss, no key, network).
    Unchecked,
}

impl Verdict {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Verified => "verified",
            Self::Disputed => "disputed",
            Self::Unchecked => "unchecked",
        }
    }
}

/// A verdict with its mismatches.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Check {
    pub verdict: Verdict,
    pub problems: Vec<String>,
    /// A series season: the episodes that differ, when TMDB has the season.
    pub episodes: Vec<u32>,
    /// Why it stayed unchecked (not written to the verdict file).
    pub error: Option<String>,
}

impl Check {
    fn of(problems: Vec<String>) -> Self {
        let verdict = if problems.is_empty() {
            Verdict::Verified
        } else {
            Verdict::Disputed
        };
        Self {
            verdict,
            problems,
            episodes: Vec::new(),
            error: None,
        }
    }

    fn unchecked(error: String) -> Self {
        Self {
            verdict: Verdict::Unchecked,
            problems: Vec::new(),
            episodes: Vec::new(),
            error: Some(error),
        }
    }

    /// The note of a disputed check.
    pub fn note(&self) -> Option<String> {
        if self.problems.is_empty() {
            return None;
        }
        let mut items: Vec<&str> = self
            .problems
            .iter()
            .take(NOTE_ITEMS)
            .map(String::as_str)
            .collect();
        let more = self.problems.len().saturating_sub(NOTE_ITEMS);
        let tail = format!("and {more} more");
        if more > 0 {
            items.push(&tail);
        }
        Some(items.join("; "))
    }
}

/// Result of a whole plan.
#[derive(Debug, Clone, Default)]
pub struct Outcome {
    /// TMDB id → season → check.
    pub shows: BTreeMap<String, BTreeMap<u32, Check>>,
    /// AniDB id → (TMDB check, TheTVDB absolute check).
    pub anime: BTreeMap<u64, (Option<Check>, Option<Check>)>,
}

/// Season episodes: number → air date.
type Episodes = HashMap<u32, Option<String>>;

/// Checks every claim of `plan` against `provider`.
pub fn check(plan: &Plan, provider: &mut dyn Provider) -> Outcome {
    let mut out = Outcome::default();
    for show in &plan.shows {
        let mut seasons: BTreeMap<u32, Vec<(u32, Option<&str>)>> = BTreeMap::new();
        for (s, e, date) in &show.episodes {
            seasons.entry(*s).or_default().push((*e, date.as_deref()));
        }
        let checks = out.shows.entry(show.tmdb.clone()).or_default();
        for (season, claimed) in seasons {
            let check = match tmdb_season(provider, &show.tmdb, season) {
                Ok(Some(tmdb)) => {
                    let (episodes, problems) =
                        show_problems(season, &claimed, &tmdb).into_iter().unzip();
                    Check {
                        episodes,
                        ..Check::of(problems)
                    }
                }
                Ok(None) => Check::of(vec![format!("TMDB has no season {season}")]),
                Err(e) => Check::unchecked(e),
            };
            checks.insert(season, check);
        }
    }
    for entry in &plan.anime {
        let tmdb = entry.tmdb.as_ref().map(|t| check_tmdb(provider, entry, t));
        let absolute = entry
            .tvdb_absolute
            .as_ref()
            .map(|a| check_absolute(provider, entry, a));
        out.anime.insert(entry.aid, (tmdb, absolute));
    }
    out
}

/// The claimed episodes TMDB does not confirm: number and what differs.
fn show_problems(
    season: u32,
    claimed: &[(u32, Option<&str>)],
    tmdb: &Episodes,
) -> Vec<(u32, String)> {
    let mut problems = Vec::new();
    for (number, date) in claimed {
        let code = format!("S{season:02}E{number:02}");
        match tmdb.get(number) {
            None => problems.push((*number, format!("{code} is missing in TMDB"))),
            Some(tmdb_date) => {
                if let (Some(a), Some(b)) = (*date, tmdb_date.as_deref())
                    && !dates_close(a, b)
                {
                    problems.push((*number, format!("{code} aired {a} (TVmaze), {b} (TMDB)")));
                }
            }
        }
    }
    problems
}

fn check_tmdb(provider: &mut dyn Provider, entry: &AnimeClaim, start: &TmdbStart) -> Check {
    let season = start.season;
    let episodes = match tmdb_season(provider, &start.series, season) {
        Ok(Some(e)) => e,
        Ok(None) => return Check::of(vec![format!("TMDB has no season {season}")]),
        Err(e) => return Check::unchecked(e),
    };
    let last = start.first + entry.episodes.saturating_sub(1);
    let mut problems = range_problems(
        &format!("TMDB S{season:02}E"),
        start.first,
        last,
        &episodes,
        entry.year,
    );
    if start.last_in_season && !entry.long {
        let max = episodes.keys().copied().max().unwrap_or(0);
        if max > last {
            problems.push(format!(
                "TMDB season {season} runs to E{max:02}, the entry ends at E{last:02}"
            ));
        }
    }
    Check::of(problems)
}

fn check_absolute(provider: &mut dyn Provider, entry: &AnimeClaim, start: &AbsoluteStart) -> Check {
    let tvdb = match tvdb_id(provider, &start.series) {
        Ok(Some(id)) => id,
        Ok(None) => return Check::unchecked(format!("TMDB {} has no TheTVDB id", start.series)),
        Err(e) => return Check::unchecked(e),
    };
    let request = ProviderRequest::new("tvdb", "absolute").param("id", tvdb.to_string());
    let episodes: Episodes = match provider.call(&request) {
        Ok(v) => v
            .get("episodes")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|e| {
                let n = u32::try_from(e.get("number")?.as_u64()?).ok()?;
                Some((n, text(e, "aired")))
            })
            .collect(),
        Err(ProviderError::NotFound(_)) => HashMap::new(),
        Err(e) => return Check::unchecked(e.to_string()),
    };
    if episodes.is_empty() {
        return Check::of(vec![format!("TheTVDB {tvdb} has no absolute order")]);
    }
    let last = start.first + entry.episodes.saturating_sub(1);
    Check::of(range_problems(
        "TheTVDB absolute ",
        start.first,
        last,
        &episodes,
        entry.year,
    ))
}

/// Episodes `first..=last` exist; `first` airs near `year`.
fn range_problems(
    label: &str,
    first: u32,
    last: u32,
    episodes: &Episodes,
    year: Option<u32>,
) -> Vec<String> {
    let mut problems = Vec::new();
    let missing: Vec<u32> = (first..=last)
        .filter(|n| !episodes.contains_key(n))
        .collect();
    if let (Some(a), Some(b)) = (missing.first(), missing.last()) {
        let span = if a == b {
            format!("{a:02}")
        } else {
            format!("{a:02}-{b:02}")
        };
        problems.push(format!(
            "{label}{span} missing ({} of {})",
            missing.len(),
            last + 1 - first
        ));
    }
    let aired = episodes
        .get(&first)
        .and_then(|d| d.as_deref())
        .and_then(|d| d.get(..4)?.parse::<i64>().ok());
    if let (Some(aired), Some(year)) = (aired, year)
        && (aired - i64::from(year)).abs() > YEAR_SLACK
    {
        problems.push(format!(
            "{label}{first:02} aired {aired}, the AniDB entry is from {year}"
        ));
    }
    problems
}

/// Episodes of a TMDB season; `None` if TMDB has no such season.
fn tmdb_season(
    provider: &mut dyn Provider,
    series: &str,
    season: u32,
) -> Result<Option<Episodes>, String> {
    let id = tv_id(series)?;
    let request = ProviderRequest::new("tmdb", "season")
        .param("id", id)
        .param("season", season.to_string());
    match provider.call(&request) {
        Ok(v) => Ok(Some(
            v.get("episodes")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(|e| {
                    let n = u32::try_from(e.get("episode_number")?.as_u64()?).ok()?;
                    Some((n, text(e, "air_date")))
                })
                .collect(),
        )),
        Err(ProviderError::NotFound(_)) => Ok(None),
        Err(e) => Err(e.to_string()),
    }
}

/// TheTVDB id of a TMDB series (TMDB external ids).
fn tvdb_id(provider: &mut dyn Provider, series: &str) -> Result<Option<u64>, String> {
    let request = ProviderRequest::new("tmdb", "external_ids")
        .param("kind", "tv")
        .param("id", tv_id(series)?);
    match provider.call(&request) {
        Ok(v) => Ok(v
            .get("tvdb_id")
            .and_then(Value::as_u64)
            .filter(|id| *id > 0)),
        Err(ProviderError::NotFound(_)) => Ok(None),
        Err(e) => Err(e.to_string()),
    }
}

fn tv_id(series: &str) -> Result<&str, String> {
    series
        .strip_prefix("tv:")
        .filter(|id| !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit()))
        .ok_or_else(|| format!("not a TMDB series id: {series:?}"))
}

fn text(v: &Value, key: &str) -> Option<String> {
    v.get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
}

fn dates_close(a: &str, b: &str) -> bool {
    match (day_number(a), day_number(b)) {
        (Some(a), Some(b)) => (a - b).abs() <= DATE_SLACK_DAYS,
        _ => true,
    }
}

/// Days since 1970-01-01 of a `YYYY-MM-DD` date.
fn day_number(date: &str) -> Option<i64> {
    let mut parts = date.get(..10)?.split('-');
    let y: i64 = parts.next()?.parse().ok()?;
    let m: i64 = parts.next()?.parse().ok()?;
    let d: i64 = parts.next()?.parse().ok()?;
    if !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    // Howard Hinnant's days_from_civil.
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * ((m + 9) % 12) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some(era * 146_097 + doe - 719_468)
}

/// The verdict file: deterministic JSON (sorted keys), verdicts and short
/// notes only, no provider data beyond the facts in a note.
pub fn verdicts(outcome: &Outcome, checked: &str) -> Value {
    let mut shows = Map::new();
    for (tmdb, seasons) in &outcome.shows {
        let mut verdicts = Map::new();
        let mut episodes = Map::new();
        let mut notes = Vec::new();
        for (season, check) in seasons {
            if !check.episodes.is_empty() {
                episodes.insert(season.to_string(), json!(check.episodes));
            }
            verdicts.insert(season.to_string(), check.verdict.as_str().into());
            if let Some(n) = check.note() {
                notes.push(n);
            }
        }
        let mut row = Map::new();
        row.insert("seasons".into(), Value::Object(verdicts));
        if !episodes.is_empty() {
            row.insert("episodes".into(), Value::Object(episodes));
        }
        if !notes.is_empty() {
            row.insert("notes".into(), notes.join("; ").into());
        }
        shows.insert(tmdb.clone(), Value::Object(row));
    }
    let mut anime = Map::new();
    for (aid, (tmdb, absolute)) in &outcome.anime {
        let mut row = Map::new();
        let mut notes = Vec::new();
        for (scheme, check) in [("tmdb", tmdb), ("tvdb_absolute", absolute)] {
            if let Some(c) = check {
                row.insert(scheme.into(), c.verdict.as_str().into());
                if let Some(n) = c.note() {
                    notes.push(n);
                }
            }
        }
        if !notes.is_empty() {
            row.insert("notes".into(), notes.join("; ").into());
        }
        anime.insert(aid.to_string(), Value::Object(row));
    }
    let s = summary(outcome);
    json!({
        "schema": 1,
        "checked": checked,
        "sources": "TMDB (season lists, external ids) and TheTVDB (absolute order) via pa-eval positions; see corpus/README.md",
        "summary": s,
        "shows": shows,
        "anime": anime,
    })
}

/// Counts of verdicts: `{"shows": {"verified": n, ...}, "anime_tmdb": ..., "anime_tvdb_absolute": ...}`.
pub fn summary(outcome: &Outcome) -> Value {
    fn count<'a>(checks: impl Iterator<Item = &'a Check>) -> Value {
        let mut m = BTreeMap::new();
        for v in [Verdict::Verified, Verdict::Disputed, Verdict::Unchecked] {
            m.insert(v.as_str(), 0u64);
        }
        for c in checks {
            *m.entry(c.verdict.as_str()).or_default() += 1;
        }
        json!(m)
    }
    json!({
        "show_seasons": count(outcome.shows.values().flat_map(BTreeMap::values)),
        "anime_tmdb": count(outcome.anime.values().filter_map(|(t, _)| t.as_ref())),
        "anime_tvdb_absolute": count(outcome.anime.values().filter_map(|(_, a)| a.as_ref())),
    })
}

/// The reasons checks stayed unchecked, deduplicated.
pub fn errors(outcome: &Outcome) -> Vec<String> {
    let mut all: Vec<String> = outcome
        .shows
        .values()
        .flat_map(BTreeMap::values)
        .chain(
            outcome
                .anime
                .values()
                .flat_map(|(t, a)| t.iter().chain(a.iter())),
        )
        .filter_map(|c| c.error.clone())
        .collect();
    all.sort();
    all.dedup();
    all
}

/// The neutral `tvdb/absolute` request (`id`) answered by a live TheTVDB
/// client: `{"episodes": [{"number": <absolute>, "aired": "YYYY-MM-DD"}]}`,
/// only what the check needs.
pub fn tvdb_answer(
    client: &pa_catalog::pa_metadata::tvdb::TvdbClient,
    request: &ProviderRequest,
) -> Result<Value, ProviderError> {
    use pa_catalog::pa_metadata::fetch::FetchError;
    use pa_catalog::pa_metadata::tvdb::TvdbError;
    if request.provider != "tvdb" || request.endpoint != "absolute" {
        return Err(ProviderError::BadRequest(format!(
            "unknown request {}/{}",
            request.provider, request.endpoint
        )));
    }
    let id: u64 = request
        .params
        .get("id")
        .and_then(|v| v.parse().ok())
        .ok_or_else(|| ProviderError::BadRequest("tvdb/absolute needs id".into()))?;
    let episodes = client.episodes_absolute(id).map_err(|e| match e {
        TvdbError::NoKey | TvdbError::KeyRejected(_) => ProviderError::Unavailable(e.to_string()),
        TvdbError::Fetch(FetchError::NotFound { .. }) => ProviderError::NotFound(e.to_string()),
        e => ProviderError::Failed(e.to_string()),
    })?;
    let mut list: Vec<Value> = episodes
        .iter()
        .filter_map(|e| {
            let n = e.absolute_number.or(e.number)?;
            Some(json!({ "number": n, "aired": e.aired }))
        })
        .collect();
    list.sort_by_key(|v| v["number"].as_u64());
    Ok(json!({ "episodes": list }))
}

/// Answers from a tape first and asks `live` (if any) for the rest,
/// recording its answers into the tape: a long check resumes where it
/// stopped.
pub struct Layered<'a> {
    pub tape: Tape,
    pub live: Option<&'a mut dyn Provider>,
    /// Requests answered live.
    pub recorded: usize,
}

impl Provider for Layered<'_> {
    fn call(&mut self, request: &ProviderRequest) -> Result<Value, ProviderError> {
        if let Some(v) = self.tape.get(request) {
            return match v.get(NOT_FOUND).and_then(Value::as_str) {
                Some(what) => Err(ProviderError::NotFound(what.to_owned())),
                None => Ok(v.clone()),
            };
        }
        let Some(live) = self.live.as_mut() else {
            return Err(ProviderError::TapeMiss(request.key()));
        };
        let result = live.call(request);
        match &result {
            Ok(v) => {
                self.tape.insert(request.clone(), v.clone());
                self.recorded += 1;
            }
            // "Not found" is an answer too: recorded as a marker, so a replay
            // gives the same verdict.
            Err(ProviderError::NotFound(what)) => {
                let mut marker = Map::new();
                marker.insert(NOT_FOUND.into(), what.clone().into());
                self.tape.insert(request.clone(), Value::Object(marker));
                self.recorded += 1;
            }
            Err(_) => {}
        }
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn day_numbers() {
        assert_eq!(day_number("1970-01-01"), Some(0));
        assert_eq!(day_number("2000-03-01"), Some(11_017));
        assert!(dates_close("2008-02-29", "2008-03-01"));
        assert!(!dates_close("2008-02-24", "2008-03-02"));
        assert!(dates_close("2008-02-24", "bad"));
    }

    #[test]
    fn notes_are_short() {
        let c = Check::of((1..=5).map(|i| format!("p{i}")).collect());
        assert_eq!(c.note().as_deref(), Some("p1; p2; p3; and 2 more"));
        assert_eq!(Check::of(Vec::new()).note(), None);
    }
}
