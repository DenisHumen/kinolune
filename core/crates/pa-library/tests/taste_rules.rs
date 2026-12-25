// SPDX-License-Identifier: MPL-2.0
//! DSN-018: the rules of the row and of its reasons, at their edges
//! (docs/design/recommendations.md §6 and §7).

use std::collections::{HashMap, HashSet};

use pa_library::taste::{
    Candidate, Days, Evidence, Facts, Holiday, Now, Pick, Reason, Recommender, Region, Role, Seed,
    Shown, TasteRecommender, Verdict, Viewing, WatchContext, viewer_day,
};

const HOUR: i64 = 3_600_000;
const DAY: i64 = 24 * HOUR;
/// 2026-09-01 00:00 UTC, a Tuesday.
const START: i64 = 1_788_220_800_000;

fn title(key: &str, features: &[&str]) -> Candidate {
    Candidate {
        work_key: key.into(),
        features: features.iter().map(|f| (*f).to_owned()).collect(),
        ..Candidate::default()
    }
}

/// Watched to the end `day` days after [`START`], at `hour`.
fn seen(t: &Candidate, day: i64, hour: i64) -> Viewing {
    let at = START + day * DAY + hour * HOUR;
    Viewing {
        media_key: t.work_key.clone(),
        work_key: t.work_key.clone(),
        series: false,
        started_at_ms: at,
        last_at_ms: at + 2 * HOUR,
        day: viewer_day(at, 0),
        context: WatchContext::at(at, 0, Region::En),
        verdict: Verdict::Finished,
        features: t.features.clone(),
    }
}

fn now(day: i64, hour: i64) -> Now {
    Now::new(START + day * DAY + hour * HOUR, 0, Region::Uk, "me")
}

/// Ten titles of each genre.
fn library() -> Vec<Candidate> {
    let mut out = Vec::new();
    for g in ["comedy", "drama", "horror", "crime", "western"] {
        for i in 0..10 {
            out.push(title(&format!("{g}{i}"), &[&format!("genre:{g}")]));
        }
    }
    out
}

fn of(viewings: Vec<Viewing>) -> Evidence {
    Evidence {
        viewings,
        ..Evidence::default()
    }
}

fn row(library: &[Candidate], e: &Evidence, now: &Now) -> Vec<Pick> {
    let watched: HashSet<&str> = e.viewings.iter().map(|v| v.work_key.as_str()).collect();
    let left: Vec<usize> = (0..library.len())
        .filter(|i| !watched.contains(library[*i].work_key.as_str()))
        .collect();
    TasteRecommender::new(library, e, now).choose(library, &left, now, 12)
}

fn count(row: &[Pick], genre: &str) -> usize {
    row.iter().filter(|p| p.work_key.starts_with(genre)).count()
}

fn why(t: &Candidate, v: &[Viewing], now: &Now) -> Option<Reason> {
    let mut all = library();
    all.push(t.clone());
    let taste = TasteRecommender::new(&all, &of(v.to_vec()), now);
    Facts::new(v, &HashSet::new(), &HashMap::new(), now).why(t, &taste)
}

#[test]
fn the_evening_has_its_own_taste() {
    let lib = library();
    let mut v = Vec::new();
    for i in 0..6 {
        v.push(seen(&lib[i], i as i64, 20)); // comedies in the evening
        v.push(seen(&lib[20 + i], i as i64, 9)); // horror in the morning
    }
    let e = of(v);
    let (evening, morning) = (row(&lib, &e, &now(7, 20)), row(&lib, &e, &now(7, 9)));
    assert!(evening[0].work_key.starts_with("comedy"));
    assert!(morning[0].work_key.starts_with("horror"));
}

#[test]
fn one_night_of_episodes_does_not_drown_the_rest() {
    let lib = library();
    let mut v: Vec<Viewing> = (0..5).map(|i| seen(&lib[i], i as i64, 20)).collect();
    for ep in 0..12 {
        let mut e = seen(&lib[45], 6, 20);
        e.media_key = format!("ep{ep}");
        e.series = true;
        v.push(e);
    }
    let taste = TasteRecommender::new(&lib, &of(v), &now(7, 20));
    assert!(taste.gain("genre:comedy") > taste.gain("genre:western"));
    assert!(taste.gain("genre:western") > 0.0);
}

#[test]
fn the_row_is_not_all_alike() {
    let mut lib = library();
    for i in 0..30 {
        lib.push(title(&format!("comedy-more{i}"), &["genre:comedy"]));
        lib.last_mut().unwrap().franchise = (i < 5).then_some(1);
    }
    let v = (0..9).map(|i| seen(&lib[i], i as i64, 20)).collect();
    let e = of(v);
    let row = row(&lib, &e, &now(10, 20));
    assert_eq!(row.len(), 12);
    assert!(count(&row, "comedy") <= 7, "{row:?}");
    assert!(count(&row, "comedy") >= 5, "{row:?}");
    let places: HashMap<&str, &Candidate> = lib.iter().map(|t| (t.work_key.as_str(), t)).collect();
    let same = row
        .iter()
        .filter(|p| places[p.work_key.as_str()].franchise == Some(1));
    assert!(same.count() <= 2);
    // The fourth and the ninth are something new.
    for i in [3, 8] {
        assert!(!row[i].work_key.starts_with("comedy"));
    }
    let keys: HashSet<&str> = row.iter().map(|p| p.work_key.as_str()).collect();
    assert_eq!(keys.len(), 12, "nothing twice");
}

#[test]
fn what_was_put_away_is_not_tried_again_as_new() {
    let lib = library();
    let v: Vec<Viewing> = (0..6).map(|i| seen(&lib[i], i as i64, 20)).collect();
    let mut e = of(v);
    let new = |e: &Evidence, day| {
        let r = row(&lib, e, &now(day, 20));
        [r[3].work_key.clone(), r[8].work_key.clone()]
    };
    let tried: HashSet<char> = (7..40)
        .flat_map(|d| new(&e, d))
        .filter_map(|k| k.chars().next())
        .collect();
    assert!(tried.contains(&'h'), "horror gets its try: {tried:?}");
    e.disliked = vec![(START, vec!["genre:horror".into()])];
    for d in 7..40 {
        assert!(new(&e, d).iter().all(|k| !k.starts_with("horror")));
    }
}

#[test]
fn a_title_nothing_is_known_about_is_not_put_first() {
    let mut lib = library();
    for i in 0..5 {
        lib.push(title(&format!("unknown{i}"), &["kind:movie"]));
    }
    let v = (0..6).map(|i| seen(&lib[i], i as i64, 20)).collect();
    let e = of(v);
    for day in 7..30 {
        for (i, p) in row(&lib, &e, &now(day, 20)).iter().enumerate() {
            assert!(!p.work_key.starts_with("unknown") || i == 3 || i == 8);
        }
    }
}

#[test]
fn the_row_stays_through_an_evening_and_changes_by_day() {
    let lib = library();
    let e = of((0..6).map(|i| seen(&lib[i], i as i64, 20)).collect());
    let keys =
        |n: &Now| -> Vec<String> { row(&lib, &e, n).into_iter().map(|p| p.work_key).collect() };
    assert_eq!(keys(&now(7, 19)), keys(&now(7, 19)));
    assert_ne!(keys(&now(7, 19)), keys(&now(8, 19)));
    let other = Now::new(now(7, 19).at_ms, 0, Region::Uk, "somebody else");
    assert_ne!(keys(&now(7, 19)), keys(&other));
}

#[test]
fn what_is_shown_and_not_picked_steps_back() {
    let lib = library();
    let mut e = Evidence::default();
    let n = now(20, 20);
    let score = |e: &Evidence| {
        let picks = TasteRecommender::new(&lib, e, &n).rank(&lib, &n);
        picks.iter().find(|p| p.index == 0).unwrap().score
    };
    let before = score(&e);
    let mut after = |days, ago| {
        e.shown = HashMap::from([(
            "comedy0".to_owned(),
            Shown {
                days,
                last_day: n.day - ago,
            },
        )]);
        before - score(&e)
    };
    assert_eq!(after(2, 1), 0.0);
    assert!((after(3, 1) - 0.15).abs() < 1e-9);
    // Today is not counted before it is over.
    assert_eq!(after(3, 0), 0.0);
    assert!((after(4, 0) - 0.15).abs() < 1e-9);
    assert!((after(30, 0) - 0.9).abs() < 1e-9);
    assert_eq!(after(30, 14), 0.0);
}

#[test]
fn a_library_marked_as_watched_is_not_a_taste() {
    let lib = library();
    let mut e = of((0..8).map(|i| seen(&lib[i], i as i64, 20)).collect());
    let seed = |t: &Candidate| Seed {
        at_ms: START,
        features: t.features.clone(),
    };
    // Four hundred westerns marked at once, eight comedies really watched.
    e.seeds = (0..400).map(|_| seed(&lib[40])).collect();
    let taste = TasteRecommender::new(&lib, &e, &now(9, 20));
    assert!(taste.gain("genre:comedy") > taste.gain("genre:western"));
    // And no reason comes from it.
    let v = [];
    let facts_of = &lib[45];
    let taste = TasteRecommender::new(
        &lib,
        &Evidence {
            seeds: e.seeds,
            ..Evidence::default()
        },
        &now(9, 20),
    );
    assert!(taste.gain("genre:western") > 0.0);
    let n = now(9, 20);
    let franchises = HashMap::new();
    let facts = Facts::new(&v, &HashSet::new(), &franchises, &n);
    assert_eq!(facts.why(facts_of, &taste), None);
}

#[test]
fn a_holiday_lifts_what_suits_it() {
    let lib = library();
    let halloween = Now::new(START + 60 * DAY + 20 * HOUR, 0, Region::Uk, "me");
    assert_eq!(halloween.context.holiday, Some(Holiday::Halloween));
    let taste = TasteRecommender::new(&lib, &Evidence::default(), &halloween);
    let all: Vec<usize> = (0..lib.len()).collect();
    let r = taste.choose(&lib, &all, &halloween, 12);
    assert!(count(&r, "horror") >= 5, "{r:?}");
    let franchises = HashMap::new();
    let facts = Facts::new(&[], &HashSet::new(), &franchises, &halloween);
    assert_eq!(
        facts.why(&lib[20], &taste),
        Some(Reason::Holiday {
            holiday: Holiday::Halloween,
            genre: "horror".into(),
        })
    );
    assert_eq!(facts.why(&lib[0], &taste), None);
}

#[test]
fn time_is_a_reason_after_five_evenings_on_four_days() {
    let lib = library();
    let target = &lib[9];
    let evenings = |days: &[i64]| -> Vec<Viewing> {
        days.iter()
            .enumerate()
            .map(|(i, d)| seen(&lib[i], *d, 20))
            .collect()
    };
    // 1 is a Wednesday; 4 and 5 are the weekend.
    let n = now(9, 20);
    assert_eq!(why(target, &evenings(&[0, 1, 2, 3]), &n), None);
    // Five, but on three days: only the genre may be said.
    assert_eq!(
        why(target, &evenings(&[0, 0, 0, 1, 2]), &n),
        Some(Reason::Genre {
            genre: "comedy".into()
        })
    );
    let time = |days| {
        Some(Reason::Time {
            genre: "comedy".into(),
            part: n.context.day_part(),
            days,
        })
    };
    assert_eq!(
        why(target, &evenings(&[0, 1, 2, 3, 6]), &n),
        time(Some(Days::Weekdays))
    );
    // As often on weekends: simply «in the evening».
    assert_eq!(
        why(target, &evenings(&[0, 1, 2, 3, 6, 4, 5]), &n),
        time(None)
    );
    // Older than ninety days: nobody says «often» any more.
    let later = now(9 + 95, 20);
    assert_eq!(why(target, &evenings(&[0, 1, 2, 3, 6]), &later), None);
}

#[test]
fn a_genre_among_many_is_no_habit() {
    let lib = library();
    let mut v: Vec<Viewing> = (0..5).map(|i| seen(&lib[i], i as i64, 20)).collect();
    // Five of thirteen: under 40 %, over 25 %.
    for i in 0..8 {
        let mut other = seen(&lib[10 + i], i as i64, 20);
        other.verdict = Verdict::Partial;
        v.push(other);
    }
    let r = why(&lib[9], &v, &now(9, 20));
    assert_eq!(
        r,
        Some(Reason::Genre {
            genre: "comedy".into()
        })
    );
}

#[test]
fn a_genre_for_adults_is_never_named() {
    let odd = title("x", &["genre:erotica"]);
    let v: Vec<Viewing> = (0..8).map(|i| seen(&odd, i, 20)).collect();
    let v: Vec<Viewing> = v
        .into_iter()
        .enumerate()
        .map(|(i, mut v)| {
            v.work_key = format!("x{i}");
            v.media_key = v.work_key.clone();
            v
        })
        .collect();
    assert_eq!(why(&odd, &v, &now(9, 20)), None);
}

#[test]
fn people_and_titles_are_named_when_finished_here() {
    let by = |key: &str| title(key, &["genre:drama", "director:tmdb:31", "actor:tmdb:7"]);
    let target = by("target");
    let one = [seen(&by("a"), 0, 20)];
    let because = |key: &str| {
        Some(Reason::BecauseOf {
            work_key: key.into(),
        })
    };
    let n = now(3, 20);
    assert_eq!(why(&target, &one, &n), because("a"));
    // Two months later it is no news.
    assert_eq!(why(&target, &one, &now(62, 20)), None);
    let two = [seen(&by("a"), 0, 20), seen(&by("b"), 1, 20)];
    assert_eq!(
        why(&target, &two, &n),
        Some(Reason::Person {
            role: Role::Director,
            person: "tmdb:31".into(),
            titles: 2,
            series: false,
        })
    );
    // Half of a film is not «finished».
    let mut half = two.to_vec();
    half.iter_mut().for_each(|v| v.verdict = Verdict::Partial);
    assert_eq!(why(&target, &half, &n), None);
    // Nor is one episode of a show, unless there are no more.
    let mut show = seen(&by("show"), 0, 20);
    show.series = true;
    assert_eq!(why(&target, std::slice::from_ref(&show), &n), None);
    let all = library();
    let v = [show];
    let taste = TasteRecommender::new(&all, &of(v.to_vec()), &n);
    let whole = HashSet::from(["show".to_owned()]);
    let franchises = HashMap::new();
    let facts = Facts::new(&v, &whole, &franchises, &n);
    assert_eq!(facts.why(&target, &taste), because("show"));
}

#[test]
fn long_ago_is_said_only_of_what_began_here() {
    let mut target = title("left", &["genre:drama"]);
    target.started = true;
    let mut v = seen(&target, 0, 20);
    v.verdict = Verdict::Partial;
    assert_eq!(
        why(&target, std::slice::from_ref(&v), &now(30, 20)),
        Some(Reason::LongAgo)
    );
    assert_eq!(why(&target, &[v], &now(10, 20)), None);
    assert_eq!(why(&target, &[], &now(30, 20)), None);
}

#[test]
fn the_line_of_the_row_holds_for_half_of_it() {
    let lib = library();
    let v: Vec<Viewing> = (0..7).map(|i| seen(&lib[i], i as i64, 20)).collect();
    let n = now(9, 20);
    let taste = TasteRecommender::new(&lib, &of(v.clone()), &n);
    let franchises = HashMap::new();
    let facts = Facts::new(&v, &HashSet::new(), &franchises, &n);
    let half = [&lib[8], &lib[9], &lib[15], &lib[25]];
    assert!(matches!(
        facts.common(&half, &taste),
        Some(Reason::Time { genre, .. }) if genre == "comedy"
    ));
    let less = [&lib[8], &lib[15], &lib[25]];
    assert_eq!(facts.common(&less, &taste), None);
    // Half of the row are dramas, but nobody watches them here.
    let dramas = [&lib[15], &lib[16]];
    assert_eq!(facts.common(&dramas, &taste), None);
}

#[test]
fn one_rare_film_does_not_take_over_the_row() {
    // Two thousand titles, eight westerns among them.
    let mut lib: Vec<Candidate> = (0..8)
        .map(|i| title(&format!("western{i}"), &["genre:western"]))
        .collect();
    for i in 0..1992 {
        let g = ["comedy", "drama", "horror", "crime", "action"][i % 5];
        lib.push(title(&format!("{g}{i}"), &[&format!("genre:{g}")]));
    }
    let comedies: Vec<&Candidate> = lib
        .iter()
        .filter(|t| t.work_key.starts_with("comedy"))
        .collect();
    for n in [10, 20, 40] {
        let mut v: Vec<Viewing> = (0..n).map(|i| seen(comedies[i], i as i64, 20)).collect();
        v.push(seen(&lib[0], n as i64, 20));
        let e = of(v);
        let r = row(&lib, &e, &now(n as i64 + 1, 20));
        assert!(count(&r, "western") <= 3, "after {n}: {r:?}");
        assert!(count(&r, "comedy") >= 6, "after {n}: {r:?}");
    }
    // Whoever does watch them gets them.
    let v = (0..5).map(|i| seen(&lib[i], i as i64, 20)).collect();
    let r = row(&lib, &of(v), &now(6, 20));
    assert_eq!(count(&r, "western"), 3, "all that are left: {r:?}");
}

#[test]
fn one_series_is_no_habit_of_a_genre() {
    let show = title("show", &["genre:crime", "genre:drama", "genre:horror"]);
    let mut v: Vec<Viewing> = (0..8)
        .map(|i| {
            let mut e = seen(&show, i, 20);
            e.media_key = format!("ep{i}");
            e.series = true;
            e
        })
        .collect();
    let target = title("other", &["genre:crime"]);
    let n = now(9, 20);
    assert_eq!(why(&target, &v, &n), None);
    let crime = title("second", &["genre:crime"]);
    v.push(seen(&crime, 8, 20));
    assert_eq!(why(&target, &v, &n), None, "nor two titles");
    v.push(seen(&title("third", &["genre:crime"]), 8, 21));
    assert!(matches!(
        why(&target, &v, &n),
        Some(Reason::Time { genre, .. }) if genre == "crime"
    ));
}

#[test]
fn a_favourite_seen_again_and_again_stays_one() {
    let lib = library();
    let cartoon = title("cartoon", &["genre:animation"]);
    let mut all = lib.clone();
    all.push(cartoon.clone());
    all.push(title("cartoon2", &["genre:animation"]));
    let gain = |v: Vec<Viewing>| {
        TasteRecommender::new(&all, &of(v), &now(140, 20)).gain("genre:animation")
    };
    let weekly = gain((0..20).map(|w| seen(&cartoon, w * 7, 20)).collect());
    let last = gain(vec![seen(&cartoon, 19 * 7, 20)]);
    assert!(weekly > last, "{weekly} against {last}");
    // A viewing that took weeks is as old as its last evening.
    let mut long = seen(&cartoon, 0, 20);
    long.last_at_ms = START + 139 * DAY;
    assert!((gain(vec![long]) - last).abs() < 0.1);
}

#[test]
fn looking_at_the_row_does_not_change_it() {
    let lib = library();
    let mut e = of((0..6).map(|i| seen(&lib[i], i as i64, 20)).collect());
    for day in 7..28 {
        let n = now(day, 20);
        let first = row(&lib, &e, &n);
        for p in &first {
            let s = e.shown.entry(p.work_key.clone()).or_insert(Shown {
                days: 0,
                last_day: n.day,
            });
            s.days += 1;
            s.last_day = n.day;
        }
        let keys = |r: &[Pick]| -> Vec<String> { r.iter().map(|p| p.work_key.clone()).collect() };
        assert_eq!(keys(&row(&lib, &e, &n)), keys(&first), "day {day}");
    }
}

#[test]
fn a_film_seen_to_the_end_is_not_called_unfinished() {
    let mut target = title("left", &["genre:drama"]);
    target.started = true;
    assert_eq!(why(&target, &[seen(&target, 0, 20)], &now(40, 20)), None);
}

#[test]
fn a_reason_tells_which_titles_it_speaks_of() {
    let by = |key: &str| title(key, &["genre:drama", "director:tmdb:31"]);
    let v = [seen(&by("a"), 0, 20), seen(&by("b"), 1, 20)];
    let franchises = HashMap::new();
    let facts = Facts::new(&v, &HashSet::new(), &franchises, &now(3, 20));
    let person = Reason::Person {
        role: Role::Director,
        person: "tmdb:31".into(),
        titles: 2,
        series: false,
    };
    assert_eq!(facts.behind(&person), ["b", "a"]);
    let because = Reason::BecauseOf {
        work_key: "a".into(),
    };
    assert_eq!(facts.behind(&because), ["a"]);
    assert!(facts.behind(&Reason::LongAgo).is_empty());
}
