// SPDX-License-Identifier: MPL-2.0
//! What to offer now (docs/design/recommendations.md §6).
//!
//! «Watches dramas most of all» says little: dramas are in every library.
//! What counts is how much more often a person watches something than
//! **their library** has it, whenever and at this time of the day.

use std::collections::{HashMap, HashSet};

use super::store::{FRESH_AGAIN_DAYS, Shown};
use super::viewings::{Verdict, Viewing};
use super::{Candidate, DayPart, Pick, Recommender, Region, WatchContext, viewer_day};

const DAY_MS: f64 = 24.0 * 60.0 * 60.0 * 1000.0;

/// A viewing loses half of its weight in this many days.
pub const HALF_LIFE_DAYS: f64 = 45.0;
/// Imaginary viewings that follow the library: two evenings are no taste.
pub const PRIOR: f64 = 4.0;
pub const WEIGHT_ALWAYS: f64 = 0.6;
pub const WEIGHT_NOW: f64 = 1.0;
pub const WEIGHT_DROPPED: f64 = 0.5;
pub const WEIGHT_DIRECTOR: f64 = 0.9;
pub const WEIGHT_ACTOR: f64 = 0.15;
/// Of what everybody knows, before the person's own habit is known…
pub const WEIGHT_FAMOUS: f64 = 0.35;
/// …and per share the person picks more famous titles than usual.
pub const WEIGHT_FAMOUS_OWN: f64 = 1.5;
pub const WEIGHT_RATING: f64 = 0.15;
pub const HOLIDAY_BONUS: f64 = 0.8;
/// Per day on the screen without being picked, after the second.
pub const FATIGUE: f64 = 0.15;
pub const FATIGUE_MAX: f64 = 0.9;
const FATIGUE_AFTER_DAYS: u32 = 2;
/// So that the row is not the same every evening.
pub const JITTER: f64 = 0.25;
/// Off for being just like what is in the row already.
pub const SAME_AGAIN: f64 = 0.35;
/// What was watched before the journal, against a viewing…
pub const SEED_WEIGHT: f64 = 0.5;
/// …and all of it together: «mark all as watched» is not a taste.
pub const SEED_MAX: f64 = 15.0;
/// A series counts `1 + ln(episodes)`, a title seen again and again
/// `1 + ln(times)`, up to this.
pub const SERIES_MAX: f64 = 2.5;
/// A person of one title in a huge library is no rarer than this.
const PERSON_SHARE_MIN: f64 = 0.01;
/// Nor is a genre, a kind, a length or a decade rarer than this: one western
/// among two thousand titles would be «hundreds of times more often».
const SHARE_MIN: f64 = 0.03;
/// Cards of one main genre in a row of twelve: most of the row may be what
/// the evening is for, not all of it. With 5 whoever wants comedies got
/// fewer of them than «popular by genre» gives.
const PER_GENRE: usize = 7;
/// Cards of one franchise.
const PER_FRANCHISE: usize = 1;
/// Places (from 0) for something new.
const EXPLORE_AT: [usize; 2] = [3, 8];
/// So many of the best are compared with the row.
const DIVERSITY_POOL: usize = 200;

/// The moment the row is made for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Now {
    pub at_ms: i64,
    /// [`viewer_day`].
    pub day: i64,
    pub context: WatchContext,
    /// Of the profile: two people do not get the same small changes.
    pub seed: u64,
}

impl Now {
    /// The moment `at_ms` on a clock `utc_offset_min` ahead of UTC, for
    /// `profile` (`profiles.sync_id`).
    pub fn new(at_ms: i64, utc_offset_min: i32, region: Region, profile: &str) -> Self {
        Self {
            at_ms,
            day: viewer_day(at_ms, utc_offset_min),
            context: WatchContext::at(at_ms, utc_offset_min, region),
            seed: hash(0, profile),
        }
    }
}

/// FNV-1a, mixed. The same on every device and in every version.
fn hash(seed: u64, text: &str) -> u64 {
    let mut h = seed ^ 0xcbf2_9ce4_8422_2325;
    for b in text.bytes() {
        h = (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3);
    }
    h = (h ^ (h >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    h = (h ^ (h >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    h ^ (h >> 31)
}

/// Watched before the journal began: only for the order, never a reason.
#[derive(Debug, Clone, PartialEq)]
pub struct Seed {
    pub at_ms: i64,
    pub features: Vec<String>,
}

/// Everything the taste is computed from.
#[derive(Debug, Clone, Default)]
pub struct Evidence {
    pub viewings: Vec<Viewing>,
    pub seeds: Vec<Seed>,
    /// Time and features of «Меньше похожего».
    pub disliked: Vec<(i64, Vec<String>)>,
    pub shown: HashMap<String, Shown>,
}

fn place(part: DayPart) -> i32 {
    match part {
        DayPart::Morning => 0,
        DayPart::Day => 1,
        DayPart::Evening => 2,
        DayPart::Night => 3,
    }
}

/// How much a viewing in `then` says about `now`.
fn nearness(then: &WatchContext, now: &WatchContext) -> f64 {
    let part = match (place(then.day_part()) - place(now.day_part())).abs() {
        0 => 1.0,
        1 | 3 => 0.15,
        _ => 0.0,
    };
    part * if then.weekend == now.weekend {
        1.0
    } else {
        0.5
    }
}

/// Weighted viewings by feature.
#[derive(Debug, Default)]
struct Plays<'a> {
    of: HashMap<&'a str, f64>,
    all: f64,
}

impl<'a> Plays<'a> {
    fn add(&mut self, features: &'a [String], weight: f64) {
        self.all += weight;
        for f in features {
            *self.of.entry(f).or_default() += weight;
        }
    }

    fn own(&self, feature: &str) -> f64 {
        self.of.get(feature).copied().unwrap_or(0.0)
    }

    /// `ln` of how many times more often than the library has it.
    fn lift(&self, feature: &str, in_library: f64) -> f64 {
        let share = in_library.max(SHARE_MIN);
        ((self.own(feature) + PRIOR * share) / (self.all + PRIOR) / share).ln()
    }

    /// [`lift`](Self::lift), less sure of a gain that one viewing makes than
    /// of one that many do.
    fn liked(&self, feature: &str, in_library: f64) -> f64 {
        let (own, lift) = (self.own(feature), self.lift(feature, in_library));
        if lift > 0.0 {
            lift * own / (own + 1.0)
        } else {
            lift
        }
    }

    /// The gain of a person against one never seen, less sure for one
    /// viewing than for many. Nobody loses for being unknown.
    fn person(&self, feature: &str, in_library: f64) -> f64 {
        let own = self.own(feature);
        let more = (own / (PRIOR * in_library.max(PERSON_SHARE_MIN))).ln_1p();
        more * own / (own + 1.0)
    }
}

fn is_person(feature: &str) -> bool {
    feature.starts_with("director:") || feature.starts_with("actor:")
}

/// The genres among `features`.
pub(super) fn genres(features: &[String]) -> impl Iterator<Item = &str> {
    features.iter().filter_map(|f| f.strip_prefix("genre:"))
}

/// The scoring of the app.
#[derive(Debug, Clone, Default)]
pub struct TasteRecommender {
    /// Gain by feature; people of nobody's interest are not in it.
    gains: HashMap<String, f64>,
    /// Genres hardly ever watched, and never put away.
    new_genres: HashSet<String>,
    famous: f64,
    /// Votes of a title everybody knows.
    many_votes: f64,
    /// Popularity and rating of a title about which nothing is known.
    usual_popularity: f64,
    usual_rating: f64,
    shown: HashMap<String, Shown>,
}

impl TasteRecommender {
    /// The taste behind `evidence`, against what `library` (every title the
    /// profile may see, watched or not) has to offer.
    pub fn new(library: &[Candidate], evidence: &Evidence, now: &Now) -> Self {
        let mut out = Self {
            shown: evidence.shown.clone(),
            ..Self::default()
        };
        if library.is_empty() {
            return out;
        }
        out.know(library);
        let size = library.len() as f64;
        let mut titles: HashMap<&str, u32> = HashMap::new();
        for t in library {
            for f in &t.features {
                *titles.entry(f).or_default() += 1;
            }
        }
        let share = |f: &str| f64::from(titles.get(f).copied().unwrap_or(1)) / size;
        let fresh = |at_ms: i64| {
            let days = (now.at_ms - at_ms).max(0) as f64 / DAY_MS;
            0.5_f64.powf(days / HALF_LIFE_DAYS)
        };

        let (mut always, mut here, mut dropped) =
            (Plays::default(), Plays::default(), Plays::default());
        let popular: HashMap<&str, f64> = library
            .iter()
            .map(|t| (t.work_key.as_str(), out.popularity(t)))
            .collect();
        // Choices of the person: how famous they are, all and weighted.
        let (mut fame, mut choices) = (0.0, 0.0);
        let mut times: HashMap<&str, u32> = HashMap::new();
        for v in &evidence.viewings {
            if v.verdict != Verdict::Dropped {
                *times.entry(&v.work_key).or_default() += 1;
            }
        }
        // An evening of six episodes is one habit, not six.
        let mut evenings: HashMap<(&str, i64, DayPart), (f64, &Viewing)> = HashMap::new();
        for v in &evidence.viewings {
            let age = fresh(v.last_at_ms);
            if v.verdict == Verdict::Dropped {
                dropped.add(&v.features, age);
                continue;
            }
            let n = f64::from(times.get(v.work_key.as_str()).copied().unwrap_or(1));
            let weight = age * v.signal() * (1.0 + n.ln()).min(SERIES_MAX) / n;
            always.add(&v.features, weight);
            fame += weight
                * popular
                    .get(v.work_key.as_str())
                    .copied()
                    .unwrap_or(out.usual_popularity);
            choices += weight;
            let evening = evenings
                .entry((&v.work_key, v.day, v.context.day_part()))
                .or_insert((0.0, v));
            evening.0 = evening.0.max(age * v.signal());
        }
        for (weight, v) in evenings.into_values() {
            here.add(&v.features, weight * nearness(&v.context, &now.context));
        }
        let old: f64 = evidence
            .seeds
            .iter()
            .map(|s| fresh(s.at_ms) * SEED_WEIGHT)
            .sum();
        for s in &evidence.seeds {
            let weight = fresh(s.at_ms) * SEED_WEIGHT * (SEED_MAX / old).min(1.0);
            always.add(&s.features, weight);
        }
        for (at_ms, features) in &evidence.disliked {
            dropped.add(features, fresh(*at_ms));
        }

        let own = (fame + PRIOR * out.usual_popularity) / (choices + PRIOR) - out.usual_popularity;
        out.famous = (WEIGHT_FAMOUS
            + WEIGHT_FAMOUS_OWN * own / out.usual_popularity.max(f64::MIN_POSITIVE))
        .max(0.0);
        let holiday = now.context.holiday.map_or(&[][..], |h| h.features());
        for f in titles.keys().copied() {
            let share = share(f);
            let gain = if is_person(f) {
                if always.own(f) == 0.0 && dropped.own(f) == 0.0 {
                    continue;
                }
                let weight = if f.starts_with("director:") {
                    WEIGHT_DIRECTOR
                } else {
                    WEIGHT_ACTOR
                };
                weight * always.person(f, share)
                    - weight * WEIGHT_DROPPED * dropped.person(f, share)
            } else {
                let away = dropped.lift(f, share).max(0.0);
                if let Some(g) = f.strip_prefix("genre:")
                    && always.own(f) <= always.all * share / 2.0
                    && dropped.own(f) == 0.0
                {
                    out.new_genres.insert(g.to_owned());
                }
                let holiday = if holiday.contains(&f) {
                    HOLIDAY_BONUS
                } else {
                    0.0
                };
                WEIGHT_ALWAYS * always.liked(f, share) + WEIGHT_NOW * here.liked(f, share)
                    - WEIGHT_DROPPED * away
                    + holiday
            };
            out.gains.insert(f.to_owned(), gain);
        }
        out
    }

    /// Learns what is famous and good among `library`.
    fn know(&mut self, library: &[Candidate]) {
        let mut votes: Vec<u32> = library.iter().filter_map(|t| t.votes).collect();
        votes.sort_unstable();
        // Not the most famous one: it alone may be ten times ahead.
        let top = votes.get(votes.len().saturating_sub(1) * 99 / 100);
        self.many_votes = f64::from(top.copied().unwrap_or(0)).max(1.0);
        let mean = |values: &mut dyn Iterator<Item = f64>, or: f64| {
            let (n, sum) = values.fold((0.0, 0.0), |(n, sum), v| (n + 1.0, sum + v));
            if n > 0.0 { sum / n } else { or }
        };
        let scale = self.many_votes;
        self.usual_popularity = mean(&mut votes.iter().map(|v| popularity(*v, scale)), 0.1);
        self.usual_rating = mean(&mut library.iter().filter_map(|t| t.rating), 6.5);
    }

    /// `0..1`: few titles are famous.
    fn popularity(&self, t: &Candidate) -> f64 {
        t.votes
            .map_or(self.usual_popularity, |v| popularity(v, self.many_votes))
    }

    /// `0..1`, a half for the usual one of this library.
    fn rating(&self, t: &Candidate) -> f64 {
        t.rating.map_or(0.5, |r| {
            (0.5 + (r - self.usual_rating) / 4.0).clamp(0.0, 1.0)
        })
    }

    /// How much `feature` pulls; 0 for one that says nothing.
    pub fn gain(&self, feature: &str) -> f64 {
        self.gains.get(feature).copied().unwrap_or(0.0)
    }

    fn fatigue(&self, work_key: &str, day: i64) -> f64 {
        let Some(s) = self.shown.get(work_key) else {
            return 0.0;
        };
        // Today does not count: looking at the row must not change it.
        let days = s.days - u32::from(s.last_day == day && s.days > 0);
        if day - s.last_day < FRESH_AGAIN_DAYS && days > FATIGUE_AFTER_DAYS {
            (FATIGUE * f64::from(days - FATIGUE_AFTER_DAYS)).min(FATIGUE_MAX)
        } else {
            0.0
        }
    }

    /// `-1..1`, the same for one title through one part of one day.
    fn jitter(work_key: &str, now: &Now) -> f64 {
        let part = u64::try_from(place(now.context.day_part())).unwrap_or(0);
        let day = now.day.unsigned_abs().wrapping_mul(4).wrapping_add(part);
        let h = hash(now.seed ^ day.wrapping_mul(0x9e37_79b9_7f4a_7c15), work_key);
        (h >> 11) as f64 / (1_u64 << 52) as f64 - 1.0
    }

    fn score(&self, t: &Candidate, now: &Now) -> f64 {
        let (mut genres, mut n, mut rest) = (0.0, 0.0, 0.0);
        let mut director = None::<f64>;
        for f in &t.features {
            let gain = self.gain(f);
            if f.starts_with("genre:") {
                genres += gain;
                n += 1.0;
            } else if f.starts_with("director:") {
                // Two directors do not make a film twice as good.
                director = Some(director.map_or(gain, |d| d.max(gain)));
            } else {
                rest += gain;
            }
        }
        genres / f64::max(n, 1.0).sqrt()
            + rest
            + director.unwrap_or(0.0)
            + self.famous * self.popularity(t)
            + WEIGHT_RATING * self.rating(t)
            - self.fatigue(&t.work_key, now.day)
            + JITTER * Self::jitter(&t.work_key, now)
    }

    /// The genre `t` is in the row for.
    fn main_genre<'t>(&self, t: &'t Candidate) -> Option<&'t str> {
        t.features
            .iter()
            .filter(|f| f.starts_with("genre:"))
            .max_by(|a, b| self.gain(a).total_cmp(&self.gain(b)).then(b.cmp(a)))
            .and_then(|f| f.strip_prefix("genre:"))
    }

    /// How good `t` is for a place of something new; `None` if it is not.
    fn novelty(&self, t: &Candidate, now: &Now) -> Option<f64> {
        if t.started || !genres(&t.features).all(|g| self.new_genres.contains(g)) {
            return None;
        }
        Some(
            self.popularity(t) + self.rating(t) - self.fatigue(&t.work_key, now.day)
                + JITTER * Self::jitter(&t.work_key, now),
        )
    }

    /// The row: up to `limit` of `candidates`, of those at `offered` only,
    /// not all alike, with places for something new.
    pub fn choose(
        &self,
        candidates: &[Candidate],
        offered: &[usize],
        now: &Now,
        limit: usize,
    ) -> Vec<Pick> {
        let ranked = self.rank_of(candidates, offered.iter().copied(), now);
        let mut row: Vec<Pick> = Vec::with_capacity(limit);
        let mut taken: HashSet<usize> = HashSet::new();
        let mut by_genre: HashMap<&str, usize> = HashMap::new();
        let mut by_franchise: HashMap<i64, usize> = HashMap::new();
        let mut started = false;
        let mut novel: Vec<(f64, usize)> = offered
            .iter()
            .filter_map(|&i| Some((self.novelty(&candidates[i], now)?, i)))
            .collect();
        novel.sort_by(|a, b| b.0.total_cmp(&a.0).then(a.1.cmp(&b.1)));
        while row.len() < limit {
            let mut best: Option<(f64, usize)> = None;
            if EXPLORE_AT.contains(&row.len()) {
                best = novel.iter().find(|(_, i)| !taken.contains(i)).copied();
            }
            if best.is_none() {
                let mut looked = 0;
                for p in &ranked {
                    let t = &candidates[p.index];
                    // Without genres nothing speaks for it.
                    if taken.contains(&p.index)
                        || genres(&t.features).next().is_none()
                        || (t.started && started)
                        || t.franchise.is_some_and(|f| {
                            by_franchise.get(&f).is_some_and(|n| *n >= PER_FRANCHISE)
                        })
                        || self
                            .main_genre(t)
                            .is_some_and(|g| by_genre.get(g).is_some_and(|n| *n >= PER_GENRE))
                    {
                        continue;
                    }
                    if best.is_some_and(|(s, _)| p.score <= s) || looked == DIVERSITY_POOL {
                        break;
                    }
                    looked += 1;
                    let alike = row
                        .iter()
                        .map(|r| alike(&candidates[r.index], t))
                        .fold(0.0, f64::max);
                    let score = p.score - SAME_AGAIN * alike;
                    if best.is_none_or(|(s, _)| score > s) {
                        best = Some((score, p.index));
                    }
                }
            }
            let Some((score, index)) = best else { break };
            let t = &candidates[index];
            taken.insert(index);
            started |= t.started;
            if let Some(g) = self.main_genre(t) {
                *by_genre.entry(g).or_default() += 1;
            }
            if let Some(f) = t.franchise {
                *by_franchise.entry(f).or_default() += 1;
            }
            row.push(Pick {
                index,
                work_key: t.work_key.clone(),
                score,
            });
        }
        row
    }
}

fn popularity(votes: u32, many: f64) -> f64 {
    (f64::from(votes) / many).min(1.0).sqrt()
}

/// `0..1`: common genres and people of two titles.
fn alike(a: &Candidate, b: &Candidate) -> f64 {
    // A dozen features each: walking them is faster than a set.
    let counts = |f: &&String| f.starts_with("genre:") || is_person(f);
    let of = |t: &Candidate| t.features.iter().filter(counts).count();
    let common = a
        .features
        .iter()
        .filter(counts)
        .filter(|f| b.features.contains(f))
        .count();
    let all = of(a) + of(b) - common;
    if all == 0 {
        return 0.0;
    }
    common as f64 / all as f64
}

impl TasteRecommender {
    fn rank_of(
        &self,
        candidates: &[Candidate],
        offered: impl Iterator<Item = usize>,
        now: &Now,
    ) -> Vec<Pick> {
        let mut scores: Vec<(f64, usize)> = offered
            .map(|i| (self.score(&candidates[i], now), i))
            .collect();
        scores.sort_by(|a, b| b.0.total_cmp(&a.0));
        scores
            .into_iter()
            .map(|(score, index)| Pick {
                index,
                work_key: candidates[index].work_key.clone(),
                score,
            })
            .collect()
    }
}

impl Recommender for TasteRecommender {
    fn rank(&self, candidates: &[Candidate], now: &Now) -> Vec<Pick> {
        self.rank_of(candidates, 0..candidates.len(), now)
    }
}
