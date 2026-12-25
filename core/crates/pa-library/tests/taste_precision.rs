// SPDX-License-Identifier: MPL-2.0
//! DSN-018: precision@10 on synthetic histories (tests/histories) against
//! «popular by genre», the «done when» of the task. `--nocapture` prints
//! the table that docs/design/recommendations.md quotes.

mod histories;

use std::collections::HashSet;

use histories::{Person, Title, library, personas, popular_by_genre, precision_at_10, watch};
use pa_library::taste::{
    Candidate, Evidence, Now, Play, Region, TasteRecommender, TasteStore, feature, viewings,
};

/// Libraries and people are invented anew for each: no result hangs on one
/// lucky library.
const SEEDS: std::ops::Range<u64> = 0..12;

/// How much better than the baseline is worth a row on Home, on average.
const MARGIN: f64 = 0.15;
/// How much worse it may be for one person.
const WORST: f64 = 0.05;
/// The floor for the persona whose hidden rule is the baseline itself.
const CROWD: f64 = 0.6;

/// A length of 100 minutes.
const DURATION_MS: i64 = 6_000_000;

/// The titles as the library of the app gives them: with what nobody of
/// these people cares about (kind, length, decade, rating), which must not
/// lead the scoring astray.
fn candidates(library: &[Title]) -> Vec<Candidate> {
    let mut rng = histories::Rng::new(77);
    let mut one_of = |kind: &str, of: &[&str]| feature(kind, of[rng.below(of.len())]);
    let mut out = Vec::new();
    for t in library {
        let mut features = t.features();
        features.push(one_of("kind", &["movie", "movie", "series", "anime"]));
        features.push(one_of("length", &["short", "medium", "long"]));
        features.push(one_of("decade", &["1980", "1990", "2000", "2010", "2020"]));
        out.push(Candidate {
            work_key: t.key.clone(),
            features,
            // The square root of the share is how known it is.
            votes: Some((t.popularity.powi(2) * 30_000.0) as u32),
            rating: Some(5.0 + 0.1 * (out.len() % 40) as f64),
            ..Candidate::default()
        });
    }
    out
}

/// What the app has in its row at every moment of `person`: the plays go
/// through the journal, the row through all its rules.
fn in_the_app(person: &Person, library: &[Title]) -> Vec<Vec<usize>> {
    let store = TasteStore::open_in_memory().unwrap();
    let all = candidates(library);
    for w in &person.history {
        let title = &all[w.title];
        let mut play = Play {
            id: 0,
            profile: "somebody".into(),
            media_key: title.work_key.clone(),
            work_key: title.work_key.clone(),
            series: false,
            started_at_ms: w.started_at_ms,
            utc_offset_min: 0,
            reported_at_ms: w.started_at_ms,
            start_position_ms: 0,
            position_ms: 0,
            furthest_ms: 0,
            watched_ms: 0,
            duration_ms: Some(DURATION_MS),
            features: title.features.clone(),
        };
        play.id = store.begin(&play).unwrap();
        let end = (w.share * DURATION_MS as f64) as i64;
        play.report(end, None, w.started_at_ms + end);
        store.save(&play).unwrap();
    }
    let plays = store.plays("somebody").unwrap();
    let seen = person.seen();
    let (places, offered): (Vec<usize>, Vec<Candidate>) = all
        .iter()
        .enumerate()
        .filter(|(i, _)| !seen.contains(i))
        .map(|(i, t)| (i, t.clone()))
        .unzip();
    let row = |m: &histories::Moment| {
        let now = Now::new(m.at_ms, 0, Region::Uk, "somebody");
        assert_eq!(now.context, m.context);
        let evidence = Evidence {
            viewings: viewings(&plays, now.at_ms),
            ..Evidence::default()
        };
        TasteRecommender::new(&all, &evidence, &now)
            .choose(&offered, &now, 12)
            .iter()
            .map(|p| places[p.index])
            .collect()
    };
    person.moments.iter().map(row).collect()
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
fn the_row_of_the_app_beats_popular_by_genre() {
    must_beat_popular(&evaluate(in_the_app));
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
