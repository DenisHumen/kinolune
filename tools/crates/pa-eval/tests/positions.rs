// SPDX-License-Identifier: MPL-2.0
//! META-025: `pa-eval positions` on a synthetic tape (no keys, no network):
//! series seasons against TMDB, AniDB entries against TMDB seasons and
//! TheTVDB's absolute order, verdicts and the record/replay layer.

use pa_eval::positions::{self, Layered, Plan, Verdict};
use pa_eval::provider::ProviderError;
use pa_eval::{Provider, ProviderRequest, Tape};
use serde_json::{Value, json};

fn season(id: u32, season: u32) -> ProviderRequest {
    ProviderRequest::new("tmdb", "season")
        .param("id", id.to_string())
        .param("season", season.to_string())
}

fn episodes(range: std::ops::RangeInclusive<u32>, year: u32) -> Value {
    json!({ "episodes": range.map(|n| json!({
        "episode_number": n,
        "air_date": format!("{year}-01-{:02}", n.min(28)),
    })).collect::<Vec<_>>() })
}

fn tape() -> Tape {
    let mut t = Tape::default();
    // Series tv:100: season 1 agrees (one date a day off), season 2 lacks
    // E03 and dates E02 a week later, season 3 does not exist, season 4 is
    // not on the tape.
    t.insert(
        season(100, 1),
        json!({ "episodes": [
            { "episode_number": 1, "air_date": "2008-01-20" },
            { "episode_number": 2, "air_date": "2008-01-28" },
        ] }),
    );
    t.insert(
        season(100, 2),
        json!({ "episodes": [
            { "episode_number": 1, "air_date": "2009-03-08" },
            { "episode_number": 2, "air_date": "2009-03-22" },
        ] }),
    );
    t.insert(
        season(100, 3),
        json!({ (positions::NOT_FOUND): "season 3" }),
    );
    // Anime series tv:200: season 1 has 24 episodes from 2014, season 2
    // has 12 from 2016.
    t.insert(season(200, 1), episodes(1..=24, 2014));
    t.insert(season(200, 2), episodes(1..=12, 2016));
    // tv:200 is TheTVDB 77 with 30 absolute episodes; tv:201 has no
    // TheTVDB id.
    t.insert(
        ProviderRequest::new("tmdb", "external_ids")
            .param("kind", "tv")
            .param("id", "200"),
        json!({ "tvdb_id": 77 }),
    );
    t.insert(
        ProviderRequest::new("tmdb", "external_ids")
            .param("kind", "tv")
            .param("id", "201"),
        json!({ "tvdb_id": null }),
    );
    t.insert(
        ProviderRequest::new("tvdb", "absolute").param("id", "77"),
        json!({ "episodes": (1..=30).map(|n| json!({
            "number": n, "aired": if n <= 24 { "2014-04-01" } else { "2016-01-01" },
        })).collect::<Vec<_>>() }),
    );
    t
}

fn plan() -> Plan {
    serde_json::from_value(json!({
        "shows": [{
            "tmdb": "tv:100",
            "title": "Synthetic Show",
            "episodes": [
                [1, 1, "2008-01-20"], [1, 2, "2008-01-27"],
                [2, 1, "2009-03-08"], [2, 2, "2009-03-15"], [2, 3, "2009-03-22"],
                [3, 1, null],
                [4, 1, null]
            ]
        }],
        "anime": [
            // Cour 1 and 2 of TMDB season 1.
            { "aid": 1, "title": "Cour 1", "year": 2014, "episodes": 12,
              "tmdb": { "series": "tv:200", "season": 1, "first": 1 },
              "tvdb_absolute": { "series": "tv:200", "first": 1 } },
            { "aid": 2, "title": "Cour 2", "year": 2014, "episodes": 12,
              "tmdb": { "series": "tv:200", "season": 1, "first": 13, "last_in_season": true },
              "tvdb_absolute": { "series": "tv:200", "first": 13 } },
            // The rule says 13 episodes in season 2 and absolute 25..37.
            { "aid": 3, "title": "Season 2", "year": 2016, "episodes": 13,
              "tmdb": { "series": "tv:200", "season": 2, "first": 1, "last_in_season": true },
              "tvdb_absolute": { "series": "tv:200", "first": 25 } },
            // An entry placed in season 1 from the wrong year, and one whose
            // season is shorter than TMDB's (ends at 10 of 24).
            { "aid": 4, "title": "Wrong year", "year": 2020, "episodes": 2,
              "tmdb": { "series": "tv:200", "season": 1, "first": 1 } },
            { "aid": 5, "title": "Short", "year": 2014, "episodes": 10,
              "tmdb": { "series": "tv:200", "season": 1, "first": 1, "last_in_season": true } },
            // A long ongoing work may run past its pinned count.
            { "aid": 6, "title": "Ongoing", "year": 2014, "episodes": 10, "long": true,
              "tmdb": { "series": "tv:200", "season": 1, "first": 1, "last_in_season": true } },
            { "aid": 7, "title": "No TheTVDB", "year": 2014, "episodes": 1,
              "tvdb_absolute": { "series": "tv:201", "first": 1 } }
        ]
    }))
    .unwrap()
}

#[test]
fn series_seasons_are_checked_by_number_and_air_date() {
    let mut p = Layered {
        tape: tape(),
        live: None,
        recorded: 0,
    };
    let out = positions::check(&plan(), &mut p);
    let s = &out.shows["tv:100"];
    assert_eq!(s[&1].verdict, Verdict::Verified);
    assert_eq!(s[&2].verdict, Verdict::Disputed);
    assert_eq!(
        s[&2].note().as_deref(),
        Some("S02E02 aired 2009-03-15 (TVmaze), 2009-03-22 (TMDB); S02E03 is missing in TMDB")
    );
    assert_eq!(s[&3].verdict, Verdict::Disputed);
    assert_eq!(s[&3].note().as_deref(), Some("TMDB has no season 3"));
    assert_eq!(s[&4].verdict, Verdict::Unchecked);
}

#[test]
fn anime_entries_are_checked_in_tmdb_seasons_and_the_absolute_order() {
    let mut p = Layered {
        tape: tape(),
        live: None,
        recorded: 0,
    };
    let out = positions::check(&plan(), &mut p);
    let v = |aid: u64| {
        let (t, a) = &out.anime[&aid];
        (t.as_ref().map(|c| c.verdict), a.as_ref().map(|c| c.verdict))
    };
    use Verdict::{Disputed, Unchecked, Verified};
    assert_eq!(v(1), (Some(Verified), Some(Verified)));
    assert_eq!(v(2), (Some(Verified), Some(Verified)));
    assert_eq!(v(3), (Some(Disputed), Some(Disputed)));
    assert_eq!(v(4), (Some(Disputed), None));
    assert_eq!(v(5), (Some(Disputed), None));
    assert_eq!(v(6), (Some(Verified), None));
    assert_eq!(v(7), (None, Some(Unchecked)));

    let (t, a) = &out.anime[&3];
    assert_eq!(
        t.as_ref().unwrap().note().as_deref(),
        Some("TMDB S02E13 missing (1 of 13)")
    );
    assert_eq!(
        a.as_ref().unwrap().note().as_deref(),
        Some("TheTVDB absolute 31-37 missing (7 of 13)")
    );
    assert_eq!(
        out.anime[&4].0.as_ref().unwrap().note().as_deref(),
        Some("TMDB S01E01 aired 2014, the AniDB entry is from 2020")
    );
    assert_eq!(
        out.anime[&5].0.as_ref().unwrap().note().as_deref(),
        Some("TMDB season 1 runs to E24, the entry ends at E10")
    );
}

#[test]
fn the_verdict_file_holds_verdicts_and_notes_only() {
    let mut p = Layered {
        tape: tape(),
        live: None,
        recorded: 0,
    };
    let out = positions::check(&plan(), &mut p);
    let v = positions::verdicts(&out, "2026-12-03");
    assert_eq!(v["checked"], "2026-12-03");
    assert_eq!(
        v["shows"]["tv:100"]["seasons"],
        json!({ "1": "verified", "2": "disputed", "3": "disputed", "4": "unchecked" })
    );
    // Only the episodes that differ are named; a season TMDB lacks has none.
    assert_eq!(v["shows"]["tv:100"]["episodes"], json!({ "2": [2, 3] }));
    assert_eq!(
        v["anime"]["1"],
        json!({ "tmdb": "verified", "tvdb_absolute": "verified" })
    );
    assert_eq!(v["anime"]["7"], json!({ "tvdb_absolute": "unchecked" }));
    assert_eq!(
        v["summary"]["show_seasons"],
        json!({ "verified": 1, "disputed": 2, "unchecked": 1 })
    );
    // Deterministic: the same outcome gives the same text.
    let again = positions::verdicts(&out, "2026-12-03");
    assert_eq!(v.to_string(), again.to_string());
    assert_eq!(positions::errors(&out).len(), 2);
}

/// A live provider that knows season 4 of tv:100 and nothing else.
struct FakeLive {
    calls: usize,
}

impl Provider for FakeLive {
    fn call(&mut self, request: &ProviderRequest) -> Result<Value, ProviderError> {
        self.calls += 1;
        if request == &season(100, 4) {
            Ok(json!({ "episodes": [{ "episode_number": 1, "air_date": null }] }))
        } else {
            Err(ProviderError::NotFound(request.key()))
        }
    }
}

#[test]
fn live_answers_fill_the_tape_and_replay_the_same() {
    let mut live = FakeLive { calls: 0 };
    let mut p = Layered {
        tape: tape(),
        live: Some(&mut live),
        recorded: 0,
    };
    let first = positions::check(&plan(), &mut p);
    // Season 4 (found) and TheTVDB of tv:201 are not asked: tv:201 has no
    // TheTVDB id on the tape. Only season 4 goes live.
    assert_eq!(p.recorded, 1);
    assert_eq!(first.shows["tv:100"][&4].verdict, Verdict::Verified);
    let recorded = p.tape.to_jsonl();
    assert_eq!(live.calls, 1);

    // Replay from the filled tape alone gives the same verdicts.
    let mut replay = Layered {
        tape: Tape::parse(&recorded).unwrap(),
        live: None,
        recorded: 0,
    };
    let second = positions::check(&plan(), &mut replay);
    assert_eq!(
        positions::verdicts(&first, "d").to_string(),
        positions::verdicts(&second, "d").to_string()
    );

    // A live "not found" is recorded as a marker and replays as one.
    let mut live = FakeLive { calls: 0 };
    let mut p = Layered {
        tape: Tape::default(),
        live: Some(&mut live),
        recorded: 0,
    };
    let only_season_3: Plan = serde_json::from_value(json!({
        "shows": [{ "tmdb": "tv:100", "episodes": [[3, 1, null]] }]
    }))
    .unwrap();
    let out = positions::check(&only_season_3, &mut p);
    assert_eq!(out.shows["tv:100"][&3].verdict, Verdict::Disputed);
    let mut replay = Layered {
        tape: Tape::parse(&p.tape.to_jsonl()).unwrap(),
        live: None,
        recorded: 0,
    };
    let again = positions::check(&only_season_3, &mut replay);
    assert_eq!(again.shows["tv:100"][&3].verdict, Verdict::Disputed);
}
