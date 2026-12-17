// SPDX-License-Identifier: MPL-2.0
//! The conditions over made-up histories. Titles have numbers, not names.

use pa_achievements::{
    Definition, Document, Error, History, Kind, Play, Season, Seen, What, When, Work, builtin,
    evaluate,
};

const HOUR: i64 = 3_600_000;
const DAY: i64 = 24 * HOUR;

fn when(json: &str) -> When {
    serde_json::from_str(json).unwrap()
}

/// `(have, need)` of a condition.
fn at(json: &str, h: &History) -> (u32, u32) {
    let p = evaluate(&when(json), h);
    (p.have, p.need)
}

fn movie(id: u32) -> Work {
    Work {
        kind: Kind::Movie,
        ids: vec![format!("tmdb:movie:{id}")],
        ..Work::default()
    }
}

fn show(id: u32, seasons: &[(u32, u32)]) -> Work {
    Work {
        kind: Kind::Show,
        ids: vec![format!("tmdb:tv:{id}")],
        seasons: seasons
            .iter()
            .map(|(number, n)| Season {
                number: *number,
                episodes: (1..=*n).collect(),
                running: false,
            })
            .collect(),
        ..Work::default()
    }
}

fn season(work: usize, number: u32, episodes: std::ops::RangeInclusive<u32>) -> Vec<Seen> {
    episodes
        .map(|e| Seen {
            work,
            episode: Some((number, e)),
        })
        .collect()
}

fn film(work: usize) -> Seen {
    Seen {
        work,
        episode: None,
    }
}

fn play(work: usize, episode: Option<(u32, u32)>, local_ms: i64) -> Play {
    Play {
        work,
        episode,
        local_ms,
    }
}

#[test]
fn the_builtin_set_is_whole() {
    let doc = builtin();
    assert!(doc.achievements.len() >= 30);
    for a in &doc.achievements {
        for lang in ["en", "ru", "uk"] {
            assert!(a.title.contains_key(lang), "{}: title {lang}", a.id);
            assert!(a.text.contains_key(lang), "{}: text {lang}", a.id);
        }
        assert_ne!(a.when, When::Unknown, "{}", a.id);
        assert!(
            a.titles().is_empty(),
            "{}: the built-in set is for everybody",
            a.id
        );
        assert!(
            !evaluate(&a.when, &History::default()).is_done(),
            "{}: nothing watched unlocks nothing",
            a.id
        );
    }
}

#[test]
fn movies_by_year_genre_and_length() {
    let mut old = movie(1);
    old.year = Some(1954);
    old.genres = vec!["horror".into()];
    old.minutes = Some(190);
    let mut new = movie(2);
    new.year = Some(2019);
    new.minutes = Some(95);
    let h = History {
        works: vec![old, new, movie(3)],
        seen: vec![film(0), film(1), film(2)],
        plays: vec![],
    };
    let watched = |filter: &str| {
        at(
            &format!(r#"{{"type":"watched","what":"movies","at_least":5,"where":{filter}}}"#),
            &h,
        )
        .0
    };
    assert_eq!(watched("{}"), 3);
    assert_eq!(watched(r#"{"year_to":1959}"#), 1);
    assert_eq!(watched(r#"{"year_from":2000}"#), 1, "no year is no match");
    assert_eq!(watched(r#"{"genres":["horror","comedy"]}"#), 1);
    assert_eq!(watched(r#"{"minutes_from":180}"#), 1);
    assert_eq!(
        at(r#"{"type":"watched","what":"minutes","at_least":1000}"#, &h),
        (285, 1000)
    );
    // Never more than needed.
    assert_eq!(
        at(r#"{"type":"watched","what":"movies","at_least":2}"#, &h),
        (2, 2)
    );
}

#[test]
fn a_season_is_over_only_when_it_is() {
    let seasons = r#"{"type":"watched","what":"seasons","at_least":1}"#;
    let shows = r#"{"type":"watched","what":"shows","at_least":1}"#;
    let mut h = History {
        works: vec![show(1, &[(0, 2), (1, 8), (2, 6)])],
        seen: season(0, 1, 1..=7),
        plays: vec![],
    };
    assert_eq!(at(seasons, &h).0, 0, "one episode is left");
    h.seen.extend(season(0, 1, 8..=8));
    assert_eq!(at(seasons, &h).0, 1);
    assert_eq!(at(shows, &h).0, 0, "the second season is left");
    h.seen.extend(season(0, 2, 1..=6));
    assert_eq!(at(shows, &h).0, 1, "specials are not needed");

    // New episodes still come.
    h.works[0].seasons[2].running = true;
    assert_eq!(at(shows, &h).0, 0);
    h.works[0].seasons[2].running = false;
    // The file of an episode in the middle is missing.
    h.works[0].seasons[1].episodes.remove(3);
    assert_eq!(at(seasons, &h).0, 1, "only the second one");
    // The library starts at the second season.
    h.works[0].seasons.remove(1);
    assert_eq!(at(shows, &h).0, 0);
    // A pilot is not a season.
    let pilot = History {
        works: vec![show(2, &[(1, 1)])],
        seen: season(0, 1, 1..=1),
        plays: vec![],
    };
    assert_eq!(at(seasons, &pilot).0, 0);
}

#[test]
fn titles_franchises_and_steps_of_a_show() {
    let h = History {
        works: vec![movie(10), movie(11), show(20, &[(1, 3), (2, 3), (3, 3)])],
        seen: [
            vec![film(0)],
            season(2, 1, 1..=3),
            season(2, 2, 1..=3),
            season(2, 3, 1..=1),
        ]
        .concat(),
        plays: vec![],
    };
    let both = r#"{"type":"titles","ids":["tmdb:movie:10","tmdb:movie:11"]}"#;
    assert_eq!(at(both, &h), (1, 2));
    let any = r#"{"type":"titles","ids":["tmdb:movie:10","tmdb:movie:99"],"at_least":1}"#;
    assert_eq!(at(any, &h), (1, 1));
    assert_eq!(at(r#"{"type":"titles","ids":["tmdb:tv:20"]}"#, &h), (0, 1));
    assert_eq!(
        at(
            r#"{"type":"titles","ids":["tmdb:tv:20"],"seasons":[2]}"#,
            &h
        ),
        (1, 1)
    );
    assert_eq!(
        at(
            r#"{"type":"titles","ids":["tmdb:tv:20"],"seasons":[1,2,3]}"#,
            &h
        ),
        (2, 3),
        "a ladder says how far one is"
    );
    let def = Definition {
        when: when(&format!(r#"{{"type":"any","of":[{both},{any}]}}"#)),
        ..builtin().achievements[0].clone()
    };
    assert_eq!(
        def.titles(),
        ["tmdb:movie:10", "tmdb:movie:11", "tmdb:movie:99"]
    );
}

#[test]
fn a_marathon_is_different_episodes_in_one_window() {
    let eight = r#"{"type":"marathon","what":"episodes","at_least":8,"hours":24}"#;
    let mut h = History {
        works: vec![show(1, &[(1, 12)])],
        ..History::default()
    };
    // One every five hours: five fit into a day.
    h.plays = (0..8)
        .map(|n| play(0, Some((1, n + 1)), i64::from(n) * 5 * HOUR))
        .collect();
    assert_eq!(at(eight, &h), (5, 8));
    h.plays = (0..8)
        .map(|n| play(0, Some((1, n + 1)), i64::from(n) * 3 * HOUR))
        .collect();
    assert_eq!(at(eight, &h), (8, 8));
    // The same one eight times is no marathon.
    h.plays = (0..8).map(|n| play(0, Some((1, 1)), n * HOUR)).collect();
    assert_eq!(at(eight, &h), (1, 8));
    // Marked by hand: no plays.
    h.plays.clear();
    h.seen = season(0, 1, 1..=12);
    assert_eq!(at(eight, &h), (0, 8));
}

#[test]
fn a_season_in_a_weekend() {
    let weekend = r#"{"type":"season_within","days":2,"episodes":8}"#;
    let played = |hours: i64| History {
        works: vec![show(1, &[(1, 8)]), show(2, &[(1, 3)])],
        seen: season(0, 1, 1..=8),
        plays: (0..8)
            .map(|n| play(0, Some((1, n + 1)), i64::from(n) * hours * HOUR))
            .collect(),
    };
    assert_eq!(at(weekend, &played(6)), (8, 8));
    assert_eq!(at(weekend, &played(12)), (5, 8));
    // All in time, but the season goes on.
    let mut running = played(6);
    running.works[0].seasons[0].running = true;
    assert_eq!(at(weekend, &running), (7, 8));
}

#[test]
fn hours_of_the_local_clock() {
    let night = r#"{"type":"hours","from":23,"to":4,"at_least":9}"#;
    let h = History {
        works: vec![movie(1)],
        plays: [22, 23, 24, 27, 28, 36]
            .map(|hour| play(0, None, 40 * DAY + hour * HOUR))
            .to_vec(),
        ..History::default()
    };
    assert_eq!(at(night, &h).0, 3, "23, 0 and 3 o'clock");
    let morning = r#"{"type":"hours","from":4,"to":13,"at_least":9}"#;
    assert_eq!(at(morning, &h).0, 2);
}

#[test]
fn streaks_breaks_and_old_friends() {
    let evening = |day: i64, hour: i64| day * DAY + hour * HOUR;
    let mut h = History {
        works: vec![show(1, &[(1, 9)])],
        plays: vec![
            play(0, Some((1, 1)), evening(100, 21)),
            // After midnight: still the evening of day 101.
            play(0, Some((1, 2)), evening(102, 1)),
            play(0, Some((1, 3)), evening(102, 22)),
            play(0, Some((1, 4)), evening(104, 20)),
        ],
        ..History::default()
    };
    assert_eq!(at(r#"{"type":"streak","days":7}"#, &h), (3, 7));
    let back = r#"{"type":"comeback","days":90}"#;
    let again = r#"{"type":"again","at_least":1}"#;
    assert_eq!((at(back, &h).0, at(again, &h).0), (0, 0));
    // The same episode a year later is seeing it again, not going on.
    h.plays.push(play(0, Some((1, 4)), evening(470, 20)));
    assert_eq!((at(back, &h).0, at(again, &h).0), (0, 1));
    h.plays.push(play(0, Some((1, 5)), evening(600, 20)));
    assert_eq!(at(back, &h).0, 1);
}

#[test]
fn all_and_any() {
    let h = History {
        works: vec![movie(1), movie(2)],
        seen: vec![film(0), film(1)],
        plays: vec![],
    };
    let two = r#"{"type":"watched","what":"movies","at_least":2}"#;
    let ten = r#"{"type":"watched","what":"movies","at_least":10}"#;
    let hundred = r#"{"type":"watched","what":"movies","at_least":100}"#;
    assert_eq!(
        at(&format!(r#"{{"type":"all","of":[{two},{ten}]}}"#), &h),
        (1, 2)
    );
    assert_eq!(
        at(&format!(r#"{{"type":"any","of":[{hundred},{ten}]}}"#), &h),
        (2, 10),
        "the closest one"
    );
}

#[test]
fn a_document_of_a_newer_version_still_reads() {
    let doc = |when: &str| {
        Document::parse(
            format!(
                r#"{{"schema":1,"serial":7,"achievements":[{{"id":"later","title":{{"en":"A"}},
                "text":{{"en":"B"}},"icon":"x","level":"rare","when":{when}}}]}}"#
            )
            .as_bytes(),
        )
    };
    let later = doc(r#"{"type":"telepathy","power":9}"#).unwrap();
    assert_eq!(later.achievements[0].when, When::Unknown);
    assert!(!evaluate(&When::Unknown, &History::default()).is_done());
    // Mistakes of an author are refused.
    for bad in [
        r#"{"type":"streak","days":0}"#,
        r#"{"type":"titles","ids":[]}"#,
        r#"{"type":"any","of":[{"type":"hours","from":3,"to":3,"at_least":1}]}"#,
        r#"{"type":"marathon","what":"minutes","at_least":1,"hours":1}"#,
        r#"{"type":"watched","what":"movies","at_least":1,"where":{"gener":["x"]}}"#,
    ] {
        assert!(matches!(doc(bad), Err(Error::Invalid(_))), "{bad}");
    }
    assert!(Document::parse(br#"{"schema":2,"serial":1,"achievements":[]}"#).is_err());
}

#[test]
fn what_names_are_stable() {
    // Published sets depend on them.
    for (what, name) in [
        (What::Movies, "movies"),
        (What::Episodes, "episodes"),
        (What::Titles, "titles"),
        (What::Seasons, "seasons"),
        (What::Shows, "shows"),
        (What::Minutes, "minutes"),
    ] {
        assert_eq!(serde_json::to_value(what).unwrap(), name);
    }
}
