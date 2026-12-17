// SPDX-License-Identifier: MPL-2.0
//! Progress towards a condition.

use std::collections::{BTreeSet, HashMap, HashSet};

use crate::history::{History, Kind, Play, Season, Work};
use crate::model::{Filter, What, When};

const HOUR_MS: i64 = 3_600_000;
const DAY_MS: i64 = 24 * HOUR_MS;
/// Fewer episodes than this are not a season watched to the end: a pilot, a
/// couple of files.
const SEASON_MIN: usize = 4;

/// A movie or an episode: its work, season and number.
type Item = (usize, Option<(u32, u32)>);

/// How far a profile got.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Progress {
    /// Never more than `need`.
    pub have: u32,
    pub need: u32,
}

impl Progress {
    fn new(have: usize, need: u32) -> Self {
        let need = need.max(1);
        Self {
            have: u32::try_from(have).unwrap_or(u32::MAX).min(need),
            need,
        }
    }

    pub fn is_done(self) -> bool {
        self.have >= self.need
    }
}

/// Progress of `history` towards `when`.
pub fn evaluate(when: &When, history: &History) -> Progress {
    let h = Facts::of(history);
    h.progress(when)
}

struct Facts<'a> {
    history: &'a History,
    /// Episodes watched, by work and season.
    episodes: HashMap<(usize, u32), BTreeSet<u32>>,
    movies: HashSet<usize>,
}

impl<'a> Facts<'a> {
    fn of(history: &'a History) -> Self {
        let mut episodes: HashMap<(usize, u32), BTreeSet<u32>> = HashMap::new();
        let mut movies = HashSet::new();
        for s in &history.seen {
            match s.episode {
                Some((season, n)) => {
                    episodes.entry((s.work, season)).or_default().insert(n);
                }
                None => {
                    movies.insert(s.work);
                }
            }
        }
        Self {
            history,
            episodes,
            movies,
        }
    }

    fn progress(&self, when: &When) -> Progress {
        match when {
            When::Watched {
                what,
                at_least,
                filter,
            } => Progress::new(self.count(*what, filter), *at_least),
            When::Titles {
                ids,
                seasons,
                at_least,
            } => self.titles(ids, seasons, *at_least),
            When::Marathon {
                what,
                at_least,
                hours,
            } => {
                let plays = self.plays(|p| match what {
                    What::Movies => p.episode.is_none(),
                    What::Episodes => p.episode.is_some(),
                    _ => true,
                });
                Progress::new(best_window(&plays, i64::from(*hours) * HOUR_MS), *at_least)
            }
            When::SeasonWithin { days, episodes } => self.season_within(*days, *episodes),
            When::Hours { from, to, at_least } => {
                let within = |p: &&Play| {
                    let hour = p.local_ms.rem_euclid(DAY_MS) / HOUR_MS;
                    let (from, to) = (i64::from(*from), i64::from(*to));
                    if from < to {
                        (from..to).contains(&hour)
                    } else {
                        hour >= from || hour < to
                    }
                };
                Progress::new(self.history.plays.iter().filter(within).count(), *at_least)
            }
            When::Streak { days } => Progress::new(self.streak(), *days),
            When::Comeback { days } => self.comeback(*days),
            When::Again { at_least } => {
                let mut times: HashMap<_, u32> = HashMap::new();
                for p in &self.history.plays {
                    *times.entry((p.work, p.episode)).or_default() += 1;
                }
                Progress::new(times.values().filter(|n| **n > 1).count(), *at_least)
            }
            When::All { of } => {
                // Steps done; a single long one keeps its own count.
                if let [one] = of.as_slice() {
                    return self.progress(one);
                }
                let done = of.iter().filter(|w| self.progress(w).is_done()).count();
                Progress::new(done, u32::try_from(of.len()).unwrap_or(u32::MAX))
            }
            When::Any { of } => of
                .iter()
                .map(|w| self.progress(w))
                .max_by(|a, b| {
                    // have/need without rounding.
                    let left = u64::from(a.have) * u64::from(b.need);
                    let right = u64::from(b.have) * u64::from(a.need);
                    left.cmp(&right)
                })
                .unwrap_or(Progress { have: 0, need: 1 }),
            When::Unknown => Progress { have: 0, need: 1 },
        }
    }

    fn count(&self, what: What, filter: &Filter) -> usize {
        let episodes = |i: usize| -> usize {
            self.episodes
                .iter()
                .filter(|((w, _), _)| *w == i)
                .map(|(_, e)| e.len())
                .sum()
        };
        let works = self
            .history
            .works
            .iter()
            .enumerate()
            .filter(|(_, w)| fits(w, filter));
        match what {
            What::Movies => works.filter(|(i, _)| self.movies.contains(i)).count(),
            What::Episodes => works.map(|(i, _)| episodes(i)).sum(),
            What::Titles => works
                .map(|(i, _)| episodes(i) + usize::from(self.movies.contains(&i)))
                .sum(),
            What::Seasons => works
                .map(|(i, w)| {
                    w.seasons
                        .iter()
                        .filter(|s| self.season_done(i, s, SEASON_MIN))
                        .count()
                })
                .sum(),
            What::Shows => works.filter(|(i, w)| self.show_done(*i, w)).count(),
            What::Minutes => works
                .map(|(i, w)| {
                    let each = w.minutes.unwrap_or(0) as usize;
                    each * (episodes(i) + usize::from(self.movies.contains(&i)))
                })
                .sum(),
        }
    }

    /// Every episode from the first to the last one here is watched, no
    /// number is missing, and no more come out.
    fn season_done(&self, work: usize, season: &Season, min: usize) -> bool {
        let Some(seen) = self.episodes.get(&(work, season.number)) else {
            return false;
        };
        season.number > 0
            && !season.running
            && season.episodes.len() >= min
            && season
                .episodes
                .iter()
                .zip(1..)
                .all(|(have, want)| *have == want && seen.contains(have))
    }

    /// Specials do not count; a show whose seasons are not all here from the
    /// first one is not finished.
    fn show_done(&self, work: usize, w: &Work) -> bool {
        let regular: Vec<&Season> = w.seasons.iter().filter(|s| s.number > 0).collect();
        w.kind == Kind::Show
            && !regular.is_empty()
            && regular
                .iter()
                .zip(1..)
                .all(|(s, want)| s.number == want && self.season_done(work, s, SEASON_MIN))
    }

    fn titles(&self, ids: &[String], seasons: &[u32], at_least: Option<u32>) -> Progress {
        let need = at_least.unwrap_or_else(|| u32::try_from(ids.len()).unwrap_or(u32::MAX));
        let find = |id: &String| {
            self.history
                .works
                .iter()
                .enumerate()
                .find(|(_, w)| w.ids.contains(id))
        };
        // One show: count its seasons, so the page says «2 of 3».
        if let ([id], [_, _, ..]) = (ids, seasons) {
            let have = find(id).map_or(0, |(i, w)| {
                w.seasons
                    .iter()
                    .filter(|s| seasons.contains(&s.number) && self.season_done(i, s, 1))
                    .count()
            });
            return Progress::new(have, u32::try_from(seasons.len()).unwrap_or(u32::MAX));
        }
        let done = ids
            .iter()
            .filter_map(find)
            .filter(|(i, w)| match w.kind {
                Kind::Movie => self.movies.contains(i),
                Kind::Show if seasons.is_empty() => {
                    let regular: Vec<_> = w.seasons.iter().filter(|s| s.number > 0).collect();
                    !regular.is_empty() && regular.iter().all(|s| self.season_done(*i, s, 1))
                }
                Kind::Show => seasons.iter().all(|n| {
                    w.seasons
                        .iter()
                        .any(|s| s.number == *n && self.season_done(*i, s, 1))
                }),
            })
            .count();
        Progress::new(done, need)
    }

    /// Plays that pass `keep`, one per item: again is not another one.
    fn plays(&self, keep: impl Fn(&Play) -> bool) -> Vec<(i64, Item)> {
        self.history
            .plays
            .iter()
            .filter(|p| keep(p))
            .map(|p| (p.local_ms, (p.work, p.episode)))
            .collect()
    }

    fn season_within(&self, days: u32, min: u32) -> Progress {
        let span = i64::from(days) * DAY_MS;
        let mut best = Progress::new(0, min);
        for (i, w) in self.history.works.iter().enumerate() {
            for s in &w.seasons {
                let size = s.episodes.len();
                if s.number == 0 || size < min as usize {
                    continue;
                }
                let plays = self.plays(|p| {
                    p.work == i && p.episode.is_some_and(|(season, _)| season == s.number)
                });
                let p = Progress::new(
                    best_window(&plays, span),
                    u32::try_from(size).unwrap_or(u32::MAX),
                );
                if p.is_done() && self.season_done(i, s, 1) {
                    return p;
                }
                // All played in time, but the season is not over.
                let p = Progress {
                    have: p.have.min(p.need - 1),
                    ..p
                };
                if u64::from(p.have) * u64::from(best.need)
                    > u64::from(best.have) * u64::from(p.need)
                {
                    best = p;
                }
            }
        }
        best
    }

    /// The longest run of days with a play. A day ends at five in the
    /// morning: a film after midnight belongs to the evening before.
    fn streak(&self) -> usize {
        let days: BTreeSet<i64> = self
            .history
            .plays
            .iter()
            .map(|p| (p.local_ms - 5 * HOUR_MS).div_euclid(DAY_MS))
            .collect();
        let (mut best, mut run, mut last) = (0, 0, None);
        for d in days {
            run = if last == Some(d - 1) { run + 1 } else { 1 };
            best = best.max(run);
            last = Some(d);
        }
        best
    }

    /// Another episode of a show after the break; the same one again is not
    /// going on.
    fn comeback(&self, days: u32) -> Progress {
        let gap = i64::from(days) * DAY_MS;
        let mut last: HashMap<usize, i64> = HashMap::new();
        let mut played = HashSet::new();
        let mut found = 0;
        for p in &self.history.plays {
            let Some(episode) = p.episode else { continue };
            let new = played.insert((p.work, episode));
            if let Some(before) = last.insert(p.work, p.local_ms)
                && new
                && p.local_ms - before >= gap
            {
                found = 1;
            }
        }
        Progress::new(found, 1)
    }
}

fn fits(w: &Work, f: &Filter) -> bool {
    (f.genres.is_empty() || f.genres.iter().any(|g| w.genres.contains(g)))
        && f.year_from.is_none_or(|y| w.year.is_some_and(|w| w >= y))
        && f.year_to.is_none_or(|y| w.year.is_some_and(|w| w <= y))
        && f.minutes_from
            .is_none_or(|m| w.minutes.is_some_and(|w| w >= m))
        && f.anime.is_none_or(|a| w.anime == a)
}

/// The most different items with their plays inside one window of `span`.
fn best_window<T: Copy + Eq + std::hash::Hash>(plays: &[(i64, T)], span: i64) -> usize {
    let mut inside: HashMap<T, u32> = HashMap::new();
    let (mut start, mut best) = (0, 0);
    for (at, item) in plays {
        *inside.entry(*item).or_default() += 1;
        while at - plays[start].0 > span {
            let old = plays[start].1;
            if let Some(n) = inside.get_mut(&old) {
                *n -= 1;
                if *n == 0 {
                    inside.remove(&old);
                }
            }
            start += 1;
        }
        best = best.max(inside.len());
    }
    best
}
