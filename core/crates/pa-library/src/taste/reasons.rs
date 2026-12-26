// SPDX-License-Identifier: MPL-2.0
//! Why a title is in the row (docs/design/recommendations.md §7): only what
//! the journal of this device proves, else nothing.

use std::collections::{HashMap, HashSet};

use super::genres::is_known;
use super::score::{Now, TasteRecommender, genres};
use super::viewings::{Verdict, Viewing};
use super::{Candidate, DayPart, Holiday};

const DAY_MS: i64 = 24 * 60 * 60 * 1000;
/// Older viewings prove nothing about «often».
const WINDOW_MS: i64 = 90 * DAY_MS;
const BECAUSE_OF_MS: i64 = 60 * DAY_MS;
const LONG_AGO_MS: i64 = 21 * DAY_MS;
/// One series is not «crime»: a habit has so many different titles.
const HABIT_TITLES: usize = 3;

/// Weekdays or weekends.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Days {
    Weekdays,
    Weekends,
}

/// What a person does in a title.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Role {
    Director,
    Actor,
}

impl Role {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Director => "director",
            Self::Actor => "actor",
        }
    }
}

/// A proven reason; the app words it.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum Reason {
    /// Often watches the genre in this part of the day; on such days, if
    /// said, clearly more than on the others.
    Time {
        genre: String,
        part: DayPart,
        days: Option<Days>,
    },
    /// Often watches the genre.
    Genre { genre: String },
    /// Finished `titles` titles with this person (`tmdb:31`).
    Person {
        role: Role,
        person: String,
        titles: u32,
        /// There is a show among them.
        series: bool,
    },
    /// Finished this title, of the same franchise or director.
    BecauseOf { work_key: String },
    /// The genre suits the holiday.
    Holiday { holiday: Holiday, genre: String },
    /// Begun long ago and not finished.
    LongAgo,
}

/// An evening with a title: its habit counts by days, not by episodes.
struct Evening<'a> {
    work_key: &'a str,
    day: i64,
    weekend: bool,
    genres: HashSet<&'a str>,
}

/// A title watched to the end here.
struct Finished<'a> {
    work_key: &'a str,
    series: bool,
    /// The whole of it: every episode there is.
    whole: bool,
    last_at_ms: i64,
    features: &'a [String],
}

/// What the journal proves at a moment.
pub struct Facts<'a> {
    now: Now,
    evenings: Vec<Evening<'a>>,
    finished: Vec<Finished<'a>>,
    franchises: &'a HashMap<String, i64>,
    begun: HashMap<&'a str, i64>,
    /// Films seen to the end, however long ago.
    seen: HashSet<&'a str>,
}

impl<'a> Facts<'a> {
    /// `watched_shows`: shows of which every episode in the library is
    /// watched; `franchises` by work key.
    pub fn new(
        viewings: &'a [Viewing],
        watched_shows: &HashSet<String>,
        franchises: &'a HashMap<String, i64>,
        now: &Now,
    ) -> Self {
        let part = now.context.day_part();
        let mut evenings: HashMap<(&str, i64), Evening<'a>> = HashMap::new();
        let mut finished: HashMap<&str, Finished<'a>> = HashMap::new();
        let mut begun: HashMap<&str, i64> = HashMap::new();
        let mut seen: HashSet<&str> = HashSet::new();
        for v in viewings {
            let last = begun.entry(&v.work_key).or_insert(v.last_at_ms);
            *last = (*last).max(v.last_at_ms);
            if v.verdict == Verdict::Finished && !v.series {
                seen.insert(&v.work_key);
            }
            if v.verdict == Verdict::Dropped || now.at_ms - v.last_at_ms > WINDOW_MS {
                continue;
            }
            if v.context.day_part() == part {
                evenings
                    .entry((&v.work_key, v.day))
                    .or_insert_with(|| Evening {
                        work_key: &v.work_key,
                        day: v.day,
                        weekend: v.context.weekend,
                        genres: genres(&v.features).collect(),
                    });
            }
            if v.verdict == Verdict::Finished {
                let f = finished.entry(&v.work_key).or_insert(Finished {
                    work_key: &v.work_key,
                    series: v.series,
                    whole: !v.series || watched_shows.contains(&v.work_key),
                    last_at_ms: v.last_at_ms,
                    features: &v.features,
                });
                f.last_at_ms = f.last_at_ms.max(v.last_at_ms);
            }
        }
        let mut finished: Vec<_> = finished.into_values().collect();
        finished.sort_by_key(|f| (std::cmp::Reverse(f.last_at_ms), f.work_key));
        Self {
            now: *now,
            evenings: evenings.into_values().collect(),
            finished,
            franchises,
            begun,
            seen,
        }
    }

    /// Share of `genre` in this part of the day, on weekends, weekdays or
    /// all days; `None` when it is not enough to speak of a habit.
    fn habit(&self, genre: &str, weekend: Option<bool>) -> Option<f64> {
        let (mut all, mut with) = (0_usize, 0_usize);
        let (mut days, mut titles) = (HashSet::new(), HashSet::new());
        for e in &self.evenings {
            if weekend.is_some_and(|w| w != e.weekend) {
                continue;
            }
            all += 1;
            if e.genres.contains(genre) {
                with += 1;
                days.insert(e.day);
                titles.insert(e.work_key);
            }
        }
        (with >= 5 && days.len() >= 4 && titles.len() >= HABIT_TITLES && with * 5 >= all * 2)
            .then(|| with as f64 / all as f64)
    }

    fn time(&self, genre: &str) -> Option<Reason> {
        let weekend = self.now.context.weekend;
        let days = self.habit(genre, Some(weekend)).filter(|share| {
            let others: Vec<bool> = self
                .evenings
                .iter()
                .filter(|e| e.weekend != weekend)
                .map(|e| e.genres.contains(genre))
                .collect();
            let with = others.iter().filter(|g| **g).count() as f64;
            with * 1.5 <= share * others.len() as f64
        });
        if days.is_none() {
            self.habit(genre, None)?;
        }
        Some(Reason::Time {
            genre: genre.to_owned(),
            part: self.now.context.day_part(),
            days: days.map(|_| {
                if weekend {
                    Days::Weekends
                } else {
                    Days::Weekdays
                }
            }),
        })
    }

    fn genre(&self, genre: &str) -> Option<Reason> {
        let with = self
            .finished
            .iter()
            .filter(|f| genres(f.features).any(|g| g == genre))
            .count();
        (with >= 5 && with * 4 >= self.finished.len()).then(|| Reason::Genre {
            genre: genre.to_owned(),
        })
    }

    /// The best thing to say about `genre` at this hour.
    fn of_genre(&self, genre: &str) -> Option<Reason> {
        if !is_known(genre) {
            return None;
        }
        self.time(genre).or_else(|| self.genre(genre))
    }

    /// Titles with the person seen to the end here.
    fn with_person(&self, feature: &str) -> Vec<&Finished<'a>> {
        self.finished
            .iter()
            .filter(|f| f.whole && f.features.iter().any(|x| x == feature))
            .collect()
    }

    /// The titles `reason` speaks of (work keys): when one of them may no
    /// longer be seen, nor may the reason.
    pub fn behind(&self, reason: &Reason) -> Vec<&str> {
        match reason {
            Reason::Person { role, person, .. } => self
                .with_person(&format!("{}:{person}", role.as_str()))
                .iter()
                .map(|f| f.work_key)
                .collect(),
            Reason::BecauseOf { work_key } => self
                .finished
                .iter()
                .filter(|f| f.work_key == work_key)
                .map(|f| f.work_key)
                .collect(),
            _ => Vec::new(),
        }
    }

    fn person(&self, feature: &str) -> Option<Reason> {
        let (role, person) = feature
            .strip_prefix("director:")
            .map(|p| (Role::Director, p))
            .or_else(|| Some((Role::Actor, feature.strip_prefix("actor:")?)))?;
        let with = self.with_person(feature);
        (with.len() >= 2).then(|| Reason::Person {
            role,
            person: person.to_owned(),
            titles: u32::try_from(with.len()).unwrap_or(u32::MAX),
            series: with.iter().any(|f| f.series),
        })
    }

    fn because_of(&self, t: &Candidate) -> Option<Reason> {
        let directors: Vec<&String> = t
            .features
            .iter()
            .filter(|f| f.starts_with("director:"))
            .collect();
        self.finished
            .iter()
            .filter(|f| f.whole && self.now.at_ms - f.last_at_ms <= BECAUSE_OF_MS)
            .find(|f| {
                (t.franchise.is_some() && self.franchises.get(f.work_key).copied() == t.franchise)
                    || f.features.iter().any(|x| directors.contains(&x))
            })
            .map(|f| Reason::BecauseOf {
                work_key: f.work_key.to_owned(),
            })
    }

    fn holiday(&self, genre: &str) -> Option<Reason> {
        let holiday = self.now.context.holiday?;
        let feature = super::feature("genre", genre);
        (is_known(genre) && holiday.features().contains(&feature.as_str())).then(|| {
            Reason::Holiday {
                holiday,
                genre: genre.to_owned(),
            }
        })
    }

    /// Why `t` is offered: among what is proven, what pulled it most.
    pub fn why(&self, t: &Candidate, taste: &TasteRecommender) -> Option<Reason> {
        if t.started {
            if self.seen.contains(t.work_key.as_str()) {
                return None;
            }
            return self
                .begun
                .get(t.work_key.as_str())
                .is_some_and(|at| self.now.at_ms - at > LONG_AGO_MS)
                .then_some(Reason::LongAgo);
        }
        if let Some(r) = genres(&t.features).find_map(|g| self.holiday(g)) {
            return Some(r);
        }
        let mut best: Option<(f64, Reason)> = None;
        for f in &t.features {
            let gain = taste.gain(f);
            if gain <= 0.0 || best.as_ref().is_some_and(|(g, _)| gain <= *g) {
                continue;
            }
            let reason = match f.strip_prefix("genre:") {
                Some(g) => self.of_genre(g),
                None => self.person(f).or_else(|| {
                    f.starts_with("director:")
                        .then(|| self.because_of(t))
                        .flatten()
                }),
            };
            if let Some(r) = reason {
                best = Some((gain, r));
            }
        }
        // A sequel needs no other reason.
        best.map(|(_, r)| r).or_else(|| self.because_of(t))
    }

    /// What holds for at least half of `row`: the line under the heading.
    pub fn common(&self, row: &[&Candidate], taste: &TasteRecommender) -> Option<Reason> {
        let mut with: HashMap<&str, usize> = HashMap::new();
        for t in row {
            for g in genres(&t.features) {
                *with.entry(g).or_default() += 1;
            }
        }
        let mut half: Vec<(&str, usize)> = with
            .into_iter()
            .filter(|(_, n)| n * 2 >= row.len())
            .collect();
        half.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
        half.iter().find_map(|(g, _)| self.holiday(g)).or_else(|| {
            half.iter()
                .filter(|(g, _)| taste.gain(&super::feature("genre", g)) > 0.0)
                .find_map(|(g, _)| self.of_genre(g))
        })
    }
}
