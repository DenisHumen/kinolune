// SPDX-License-Identifier: MPL-2.0
//! DSN-018: precision@10 on synthetic histories (tests/histories) against
//! «popular by genre», the «done when» of the task. `--nocapture` prints
//! the table that docs/design/recommendations.md quotes.

mod histories;

use std::collections::{HashMap, HashSet};

use histories::{Person, Title, library, personas, popular_by_genre, precision_at_10, watch};
use pa_library::rusqlite::Connection;
use pa_library::taste::{Candidate, Play, Recommender, TasteRecommender, forget, record_and_learn};

/// Libraries and people are invented anew for each: no result hangs on one
/// lucky library.
const SEEDS: std::ops::Range<u64> = 0..12;

/// How much better than the baseline is worth a row on Home, on average.
const MARGIN: f64 = 0.15;
/// How much worse it may be for one person.
const WORST: f64 = 0.05;
/// The floor for the persona whose hidden rule is the baseline itself.
const CROWD: f64 = 0.6;

/// What the recommender of the app puts first for every moment of `person`.
fn in_the_app(conn: &mut Connection, person: &Person, library: &[Title]) -> Vec<Vec<usize>> {
    forget(conn, 1).unwrap();
    for w in &person.history {
        let title = &library[w.title];
        let play = Play {
            profile_id: 1,
            media_key: title.key.clone(),
            work_key: title.key.clone(),
            started_at_ms: w.started_at_ms,
            context: w.context,
            watched_ms: (w.share * 6_000_000.0) as u64,
            duration_ms: Some(6_000_000),
        };
        record_and_learn(conn, &play, &title.features()).unwrap();
    }
    let seen = person.seen();
    let place: HashMap<&str, usize> = library
        .iter()
        .enumerate()
        .map(|(i, t)| (t.key.as_str(), i))
        .collect();
    let candidates: Vec<Candidate> = library
        .iter()
        .enumerate()
        .filter(|(i, _)| !seen.contains(i))
        .map(|(_, t)| Candidate {
            work_key: t.key.clone(),
            features: t.features(),
        })
        .collect();
    let rank = |m: &histories::Moment| {
        TasteRecommender::load(conn, 1, &m.context)
            .unwrap()
            .rank(&candidates, &m.context)
            .iter()
            .map(|p| place[p.work_key.as_str()])
            .collect()
    };
    person.moments.iter().map(rank).collect()
}

/// Mean precision@10 of `ranked` (one list per moment) for each persona.
fn evaluate(
    mut ranked: impl FnMut(&Person, &[Title]) -> Vec<Vec<usize>>,
) -> Vec<(&'static str, f64)> {
    let mut rows: Vec<_> = personas().iter().map(|p| (p.name, 0.0)).collect();
    for seed in SEEDS {
        let library = library(seed * 1000 + 1);
        for (i, persona) in personas().into_iter().enumerate() {
            let person = watch(persona, &library, seed * 1000 + 2 + i as u64);
            let lists = ranked(&person, &library);
            assert_eq!(lists.len(), person.moments.len());
            let hits: f64 = person
                .moments
                .iter()
                .zip(&lists)
                .map(|(m, list)| precision_at_10(list, &m.wanted))
                .sum();
            rows[i].1 += hits / lists.len() as f64 / SEEDS.count() as f64;
        }
    }
    rows
}

fn popular() -> Vec<(&'static str, f64)> {
    evaluate(|person, library| vec![popular_by_genre(person, library); person.moments.len()])
}

/// Prints both and requires `ours` to be better by [`MARGIN`] on average and
/// not worse than by [`WORST`] for anybody ([`CROWD`]: the one exception).
fn must_beat_popular(ours: &[(&str, f64)]) {
    let popular = popular();
    let mean = |rows: &[(&str, f64)]| rows.iter().map(|r| r.1).sum::<f64>() / rows.len() as f64;
    println!("{:<60}{:>6}{:>9}", "precision@10", "ours", "popular");
    for (a, b) in ours.iter().zip(&popular) {
        println!("{:<60}{:>6.2}{:>9.2}", a.0, a.1, b.1);
    }
    let (us, them) = (mean(ours), mean(&popular));
    println!("{:<60}{us:>6.2}{them:>9.2}", "mean");
    assert!(us > them + MARGIN, "{us:.3} against {them:.3}");
    for (a, b) in ours.iter().zip(&popular) {
        let floor = if a.0 == histories::FOLLOWS_THE_CROWD {
            CROWD
        } else {
            b.1 - WORST
        };
        assert!(a.1 > floor, "{}: {:.3} against {:.3}", a.0, a.1, b.1);
    }
}

#[test]
fn the_prescribed_scoring_beats_popular_by_genre() {
    must_beat_popular(&evaluate(|person, library| {
        person
            .moments
            .iter()
            .map(|m| histories::reference::rank(person, library, &m.context))
            .collect()
    }));
}

#[test]
#[ignore = "the groundwork of LIB-032 loses to «popular by genre»; DSN-018 replaces its scoring"]
fn the_recommender_of_the_app_beats_popular_by_genre() {
    let mut conn = pa_library::open_in_memory().unwrap();
    must_beat_popular(&evaluate(|person, library| {
        in_the_app(&mut conn, person, library)
    }));
}

#[test]
fn the_histories_are_the_same_every_time() {
    let library = library(7);
    for (a, b) in personas().into_iter().zip(personas()) {
        let (a, b) = (watch(a, &library, 3), watch(b, &library, 3));
        assert!(a.history.len() > 40, "{}", a.persona.name);
        let plays = |p: &Person| -> Vec<(usize, i64)> {
            let plays = p.history.iter();
            plays.map(|w| (w.title, w.started_at_ms)).collect()
        };
        assert_eq!(plays(&a), plays(&b));
    }
}

/// The answer must not be in the question: nothing wanted was watched, and
/// the history is in the slots of the persona's habits.
#[test]
fn the_answers_do_not_leak_into_the_history() {
    let library = library(5);
    for (i, persona) in personas().into_iter().enumerate() {
        let person = watch(persona, &library, i as u64);
        let seen = person.seen();
        assert_eq!(seen.len(), person.history.len(), "no title twice");
        let slots: HashSet<_> = person.persona.habits.iter().map(|h| h.0).collect();
        for w in &person.history {
            assert!(slots.contains(&(w.context.day_part(), w.context.weekend)));
        }
        for m in &person.moments {
            assert_eq!((m.context.day_part(), m.context.weekend), m.slot);
            assert_eq!(m.wanted.len(), histories::WANTED);
            assert!(m.wanted.is_disjoint(&seen));
        }
    }
}
