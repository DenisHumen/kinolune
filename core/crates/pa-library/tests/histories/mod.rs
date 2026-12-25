// SPDX-License-Identifier: MPL-2.0
//! Synthetic people and what they watched (DSN-018), for the offline
//! evaluation of recommendations. Nobody real is in here: a seeded generator
//! invents a library and personas with hidden tastes, lets each persona
//! watch for [`DAYS`] days, and keeps the hidden taste as the answer.
//!
//! What a persona wants ([`Persona::wants`]) is never shown to a
//! recommender: it gets only the plays and the features of the titles.

pub mod reference;

use std::collections::{BTreeMap, HashSet};

use pa_library::taste::{DayPart, LocalMoment, Region, WatchContext, feature};

/// Days of history before the evaluation.
pub const DAYS: u32 = 90;
/// Titles of the synthetic library.
pub const LIBRARY: usize = 420;
/// How many of the unwatched titles count as «wanted now».
pub const WANTED: usize = 45;
/// 2026-09-01 00:00 local time, a Tuesday.
const START_MS: i64 = 1_788_220_800_000;
const DAY_MS: i64 = 24 * 60 * 60 * 1000;

/// SplitMix64: the same numbers on every machine.
pub struct Rng(u64);

impl Rng {
    pub fn new(seed: u64) -> Self {
        Self(seed)
    }

    pub fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    /// Uniform in `[0, 1)`.
    pub fn unit(&mut self) -> f64 {
        (self.next() >> 11) as f64 / (1u64 << 53) as f64
    }

    pub fn below(&mut self, n: usize) -> usize {
        ((self.unit() * n as f64) as usize).min(n - 1)
    }

    /// An index with a chance in proportion to its weight.
    fn weighted(&mut self, weights: &[f64]) -> usize {
        let mut at = self.unit() * weights.iter().sum::<f64>();
        for (i, w) in weights.iter().enumerate() {
            if at < *w {
                return i;
            }
            at -= w;
        }
        weights.len() - 1
    }
}

/// Genres and how common they are: drama is everywhere, as in real
/// libraries, so «the most watched genre» says little by itself.
const GENRES: [(&str, f64); 12] = [
    ("drama", 30.0),
    ("comedy", 18.0),
    ("thriller", 14.0),
    ("action", 13.0),
    ("crime", 9.0),
    ("science fiction", 8.0),
    ("romance", 8.0),
    ("horror", 7.0),
    ("animation", 7.0),
    ("family", 6.0),
    ("documentary", 5.0),
    ("fantasy", 5.0),
];

#[derive(Debug, Clone)]
pub struct Title {
    pub key: String,
    pub genres: Vec<&'static str>,
    pub director: u32,
    pub actors: Vec<u32>,
    /// Share of the public that knows it, `0..1`; few titles are famous.
    pub popularity: f64,
}

impl Title {
    pub fn features(&self) -> Vec<String> {
        let genres = self.genres.iter().map(|g| feature("genre", g));
        let director = feature("director", &format!("test:{}", self.director));
        let actors = self
            .actors
            .iter()
            .map(|a| feature("actor", &format!("test:{a}")));
        genres.chain([director]).chain(actors).collect()
    }
}

/// The library everybody chooses from.
pub fn library(seed: u64) -> Vec<Title> {
    let mut rng = Rng::new(seed);
    let weights: Vec<f64> = GENRES.iter().map(|g| g.1).collect();
    (0..LIBRARY)
        .map(|i| {
            let mut genres = Vec::new();
            for _ in 0..=rng.below(3) {
                let g = GENRES[rng.weighted(&weights)].0;
                if !genres.contains(&g) {
                    genres.push(g);
                }
            }
            // Some directors and actors make more films than others.
            let director = (rng.unit().powi(2) * 90.0) as u32;
            let actors = (0..3)
                .map(|_| (rng.unit().powi(2) * 160.0) as u32)
                .collect();
            Title {
                key: format!("test:movie:{i}"),
                genres,
                director,
                actors,
                popularity: rng.unit().powi(3),
            }
        })
        .collect()
}

/// Part of the day and whether it is a weekend.
pub type Slot = (DayPart, bool);

const EVENING: Slot = (DayPart::Evening, false);
const NIGHT: Slot = (DayPart::Night, false);
const FREE_MORNING: Slot = (DayPart::Morning, true);
const FREE_EVENING: Slot = (DayPart::Evening, true);

#[derive(Debug, Clone)]
pub struct Persona {
    pub name: &'static str,
    /// The slots they watch in and the chance of it on such a day.
    pub habits: Vec<(Slot, f64)>,
    /// Hidden: what they like whenever.
    likes: Vec<(&'static str, f64)>,
    /// Hidden: what they like in one slot only.
    moments: Vec<(Slot, &'static str, f64)>,
    /// Hidden: from this day on they like this instead of `likes`.
    later: Option<(u32, Vec<(&'static str, f64)>)>,
    /// Hidden: directors they follow.
    directors: Vec<u32>,
    /// Hidden: how much they go for what everybody knows.
    fame: f64,
}

impl Persona {
    /// How much they want `title` in `slot` on `day`. The answer the
    /// recommender has to guess.
    pub fn wants(&self, title: &Title, slot: Slot, day: u32) -> f64 {
        let likes = match &self.later {
            Some((from, likes)) if day >= *from => likes,
            _ => &self.likes,
        };
        let mean = |sum: f64| sum / (title.genres.len() as f64).sqrt();
        let always = likes
            .iter()
            .filter(|(g, _)| title.genres.contains(g))
            .map(|(_, w)| w)
            .sum();
        let now = self
            .moments
            .iter()
            .filter(|(s, g, _)| *s == slot && title.genres.contains(g))
            .map(|(_, _, w)| w)
            .sum();
        let person = if self.directors.contains(&title.director) {
            2.0
        } else {
            0.0
        };
        mean(always) + mean(now) + person + self.fame * title.popularity
    }
}

/// The baseline is the hidden rule of this one: it cannot be beaten here.
pub const FOLLOWS_THE_CROWD: &str = "watches what is popular";

/// The people of the evaluation. Two of them are there to be hard: one has
/// no taste to learn, one simply watches what is popular.
pub fn personas() -> Vec<Persona> {
    let base = Persona {
        name: "",
        habits: vec![(EVENING, 0.7), (FREE_EVENING, 0.8)],
        likes: vec![],
        moments: vec![],
        later: None,
        directors: vec![],
        fame: 0.4,
    };
    vec![
        Persona {
            name: "comedies in the evening, science fiction at night",
            habits: vec![(EVENING, 0.7), (NIGHT, 0.5)],
            moments: vec![(EVENING, "comedy", 2.5), (NIGHT, "science fiction", 2.5)],
            ..base.clone()
        },
        Persona {
            name: "one television: cartoons by day, crime in the evening",
            habits: vec![(FREE_MORNING, 0.9), (EVENING, 0.6), (FREE_EVENING, 0.6)],
            moments: vec![
                (FREE_MORNING, "animation", 2.5),
                (FREE_MORNING, "family", 2.0),
                (EVENING, "crime", 2.0),
                (EVENING, "thriller", 1.5),
                (FREE_EVENING, "crime", 2.0),
                (FREE_EVENING, "thriller", 1.5),
            ],
            ..base.clone()
        },
        Persona {
            name: "horror, never romance",
            likes: vec![("horror", 2.5), ("thriller", 1.0), ("romance", -2.0)],
            ..base.clone()
        },
        Persona {
            name: "follows directors",
            likes: vec![("drama", 0.6)],
            directors: vec![0, 1, 2, 3, 5, 8],
            ..base.clone()
        },
        Persona {
            name: "the taste changed: drama and documentaries, then fantasy",
            likes: vec![("drama", 1.8), ("documentary", 1.5)],
            later: Some((45, vec![("fantasy", 2.2), ("science fiction", 1.6)])),
            ..base.clone()
        },
        Persona {
            name: FOLLOWS_THE_CROWD,
            fame: 3.0,
            ..base.clone()
        },
        Persona {
            name: "no taste to learn",
            fame: 0.0,
            ..base
        },
    ]
}

/// One play the recommender may learn from.
#[derive(Debug, Clone)]
pub struct Watched {
    /// Index in the library.
    pub title: usize,
    pub started_at_ms: i64,
    pub context: WatchContext,
    /// Share of the title that was watched.
    pub share: f64,
}

/// A moment after the history: what is wanted then.
pub struct Moment {
    pub slot: Slot,
    pub at_ms: i64,
    pub context: WatchContext,
    /// Unwatched titles they want most now; at most [`WANTED`].
    pub wanted: HashSet<usize>,
}

pub struct Person {
    pub persona: Persona,
    pub history: Vec<Watched>,
    pub moments: Vec<Moment>,
}

impl Person {
    pub fn seen(&self) -> HashSet<usize> {
        self.history.iter().map(|w| w.title).collect()
    }
}

/// ISO weekday of a day of the history.
fn weekday(day: u32) -> u8 {
    u8::try_from((day + 1) % 7 + 1).unwrap()
}

fn moment_of(day: u32, part: DayPart) -> (i64, WatchContext) {
    let hour = match part {
        DayPart::Morning => 10,
        DayPart::Day => 15,
        DayPart::Evening => 20,
        DayPart::Night => 23,
    };
    // September (30), October (31), November (30): no holidays of `Region::Uk`
    // but Halloween, and nobody's hidden taste knows about it.
    let (month, date) = match day {
        0..30 => (9, day + 1),
        30..61 => (10, day - 29),
        61..91 => (11, day - 60),
        _ => (12, day - 90),
    };
    let context = WatchContext::of(
        LocalMoment {
            year: 2026,
            month,
            day: u8::try_from(date).unwrap(),
            hour,
            weekday: weekday(day),
        },
        Region::Uk,
    )
    .unwrap();
    let at = START_MS + i64::from(day) * DAY_MS + i64::from(hour) * 3_600_000;
    (at, context)
}

/// Lets `persona` watch for [`DAYS`] days. They see a shelf of 24 random
/// unwatched titles and mostly, not always, take what they want most; what
/// turns out not to be for them is dropped.
pub fn watch(persona: Persona, library: &[Title], seed: u64) -> Person {
    let mut rng = Rng::new(seed);
    let mut seen = HashSet::new();
    let mut history = Vec::new();
    for day in 0..DAYS {
        let weekend = weekday(day) >= 6;
        for &((part, free), chance) in &persona.habits {
            if free != weekend || rng.unit() >= chance {
                continue;
            }
            let mut shelf = Vec::new();
            while shelf.len() < 24 {
                let i = rng.below(library.len());
                if !seen.contains(&i) && !shelf.contains(&i) {
                    shelf.push(i);
                }
            }
            let slot = (part, free);
            let wants: Vec<f64> = shelf
                .iter()
                .map(|i| persona.wants(&library[*i], slot, day))
                .collect();
            let pull: Vec<f64> = wants.iter().map(|w| (w * 1.3).exp()).collect();
            let picked = rng.weighted(&pull);
            let (started_at_ms, context) = moment_of(day, part);
            let share = match wants[picked] + (rng.unit() - 0.5) * 1.6 {
                w if w > 0.5 => 0.95,
                w if w > 0.0 => 0.5,
                _ => 0.1,
            };
            seen.insert(shelf[picked]);
            history.push(Watched {
                title: shelf[picked],
                started_at_ms,
                context,
                share,
            });
        }
    }
    let moments = persona
        .habits
        .iter()
        .map(|&(slot, _)| {
            // The first such day after the history.
            let day = (DAYS..).find(|d| (weekday(*d) >= 6) == slot.1).unwrap();
            let mut left: Vec<(usize, f64, u64)> = (0..library.len())
                .filter(|i| !seen.contains(i))
                // Equal ones in a random order, not in that of the library.
                .map(|i| (i, persona.wants(&library[i], slot, day), rng.next()))
                .collect();
            left.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.2.cmp(&b.2)));
            let (at_ms, context) = moment_of(day, slot.0);
            Moment {
                slot,
                at_ms,
                context,
                wanted: left.iter().take(WANTED).map(|(i, _, _)| *i).collect(),
            }
        })
        .collect();
    Person {
        persona,
        history,
        moments,
    }
}

/// The baseline of DSN-018, «popular by genre»: the unwatched titles of the
/// three genres they finished most, the most popular first.
pub fn popular_by_genre(person: &Person, library: &[Title]) -> Vec<usize> {
    let mut finished: BTreeMap<&str, u32> = BTreeMap::new();
    for w in person.history.iter().filter(|w| w.share >= 0.9) {
        for g in &library[w.title].genres {
            *finished.entry(g).or_default() += 1;
        }
    }
    let mut genres: Vec<_> = finished.into_iter().collect();
    genres.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    genres.truncate(3);
    let seen = person.seen();
    let mut out: Vec<usize> = (0..library.len())
        .filter(|i| !seen.contains(i))
        .filter(|i| genres.iter().any(|(g, _)| library[*i].genres.contains(g)))
        .collect();
    out.sort_by(|a, b| {
        library[*b]
            .popularity
            .total_cmp(&library[*a].popularity)
            .then(a.cmp(b))
    });
    out
}

/// Share of the first ten of `ranked` that is wanted now.
pub fn precision_at_10(ranked: &[usize], wanted: &HashSet<usize>) -> f64 {
    ranked
        .iter()
        .take(10)
        .filter(|i| wanted.contains(i))
        .count() as f64
        / 10.0
}
