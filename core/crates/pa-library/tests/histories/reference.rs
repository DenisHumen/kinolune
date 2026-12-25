// SPDX-License-Identifier: MPL-2.0
//! The scoring that docs/design/recommendations.md prescribes, in its
//! shortest form: what the real recommender is measured against until it is
//! written, and the proof that the numbers of the document can be reached.

use std::collections::HashMap;

use pa_library::taste::{DayPart, WatchContext};

use super::{Person, Title};

/// Plays lose half of their weight in this many days.
pub const HALF_LIFE_DAYS: f64 = 45.0;
/// Imaginary plays that follow the library: few real ones say little.
pub const PRIOR_PLAYS: f64 = 4.0;
pub const WEIGHT_ALWAYS: f64 = 0.6;
pub const WEIGHT_NOW: f64 = 1.0;
pub const WEIGHT_DISLIKED: f64 = 0.5;
pub const WEIGHT_DIRECTOR: f64 = 0.9;
pub const WEIGHT_ACTOR: f64 = 0.15;
/// Of what everybody knows, before the person's own habit is known.
pub const WEIGHT_FAMOUS: f64 = 0.35;
pub const WEIGHT_FAMOUS_OWN: f64 = 1.5;

/// How much a play in `then` says about `now`.
pub fn nearness(then: &WatchContext, now: &WatchContext) -> f64 {
    let place = |p: DayPart| match p {
        DayPart::Morning => 0_i32,
        DayPart::Day => 1,
        DayPart::Evening => 2,
        DayPart::Night => 3,
    };
    let apart = (place(then.day_part()) - place(now.day_part())).abs();
    let part = match apart {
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

/// Weighted plays by feature.
#[derive(Default)]
struct Plays {
    of: HashMap<String, f64>,
    all: f64,
}

impl Plays {
    fn add(&mut self, features: &[String], weight: f64) {
        self.all += weight;
        for f in features {
            *self.of.entry(f.clone()).or_default() += weight;
        }
    }

    /// How many times more often than the library has it (`ln`): 0 is no
    /// preference.
    fn lift(&self, feature: &str, in_library: f64) -> f64 {
        let own = self.of.get(feature).copied().unwrap_or(0.0);
        let share = (own + PRIOR_PLAYS * in_library) / (self.all + PRIOR_PLAYS);
        (share / in_library).ln()
    }
}

pub fn rank(person: &Person, library: &[Title], now: &WatchContext) -> Vec<usize> {
    let mut in_library: HashMap<String, f64> = HashMap::new();
    for t in library {
        for f in t.features() {
            *in_library.entry(f).or_default() += 1.0 / library.len() as f64;
        }
    }
    let (mut always, mut here, mut dropped) =
        (Plays::default(), Plays::default(), Plays::default());
    let last = person.history.iter().map(|w| w.started_at_ms).max();
    let mut famous = (0.0, 0.0);
    for w in &person.history {
        let age = (last.unwrap_or(0) - w.started_at_ms) as f64 / 86_400_000.0;
        let fresh = 0.5_f64.powf(age / HALF_LIFE_DAYS);
        let title = &library[w.title];
        let features = title.features();
        if w.share < 0.2 {
            dropped.add(&features, fresh);
            continue;
        }
        let signal = fresh * if w.share >= 0.9 { 1.0 } else { 0.4 };
        always.add(&features, signal);
        here.add(&features, signal * nearness(&w.context, now));
        famous.0 += signal * title.popularity;
        famous.1 += signal;
    }
    let usual = library.iter().map(|t| t.popularity).sum::<f64>() / library.len() as f64;
    let own = (famous.0 + PRIOR_PLAYS * usual) / (famous.1 + PRIOR_PLAYS) - usual;
    let fame = (WEIGHT_FAMOUS + WEIGHT_FAMOUS_OWN * own / usual).max(0.0);

    let score = |t: &Title| {
        let mut genres = 0.0;
        let mut people = 0.0;
        for f in t.features() {
            let share = in_library[&f];
            let (a, h, d) = (
                always.lift(&f, share),
                here.lift(&f, share),
                dropped.lift(&f, share),
            );
            if f.starts_with("genre:") {
                genres += WEIGHT_ALWAYS * a + WEIGHT_NOW * h - WEIGHT_DISLIKED * d.max(0.0);
            } else if f.starts_with("director:") {
                people += WEIGHT_DIRECTOR * a;
            } else {
                people += WEIGHT_ACTOR * a;
            }
        }
        genres / (t.genres.len() as f64).sqrt() + people + fame * t.popularity
    };
    let seen = person.seen();
    let mut out: Vec<(usize, f64)> = (0..library.len())
        .filter(|i| !seen.contains(i))
        .map(|i| (i, score(&library[i])))
        .collect();
    out.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
    out.into_iter().map(|(i, _)| i).collect()
}
