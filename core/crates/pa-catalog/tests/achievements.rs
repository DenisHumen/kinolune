// SPDX-License-Identifier: MPL-2.0
//! SUB-020: achievements of a real library file: quiet for the past, loud
//! for what is new, kept for good, the same on every device of the family.

#[path = "support/family.rs"]
mod family;

use std::path::Path;

use pa_achievements::Document;
use pa_catalog::{Catalog, ItemRef};
use pa_library::rusqlite::{Connection, params};
use pa_scanner::CancelToken;

const MIN: i64 = 60_000;
const HOUR: i64 = 60 * MIN;
const FILM: i64 = 100 * MIN;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

struct Device {
    catalog: Catalog,
    _dir: tempfile::TempDir,
}

/// Three made-up films and a show of one season with five episodes.
fn files(root: &Path) {
    for (n, name) in (1..).zip(["Amber Harbor", "Blue Lantern Road", "Copper Meadow"]) {
        let file = name.replace(' ', ".");
        media(
            root,
            &format!("Movies/{name} (200{n})/{file}.200{n}.1080p.mkv"),
            n,
        );
    }
    for e in 1..=5u8 {
        media(
            root,
            &format!("Shows/Windmill Street/Season 1/Windmill.Street.S01E0{e}.1080p.mkv"),
            10 + e,
        );
    }
}

fn device(root: &Path) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let catalog = Catalog::open(dir.path().join("library.db")).unwrap();
    catalog
        .add_source(None, "local", "NAS", root.to_str().unwrap(), None)
        .unwrap();
    catalog
        .scan(None, &CancelToken::new(), &mut |_| {})
        .unwrap();
    Device { catalog, _dir: dir }
}

fn films(c: &Catalog) -> Vec<ItemRef> {
    let mut all = c.movies().unwrap();
    all.sort_by(|a, b| a.title.cmp(&b.title));
    all.into_iter().map(|m| m.id).collect()
}

fn episodes(c: &Catalog) -> Vec<ItemRef> {
    let show = c.shows().unwrap()[0].id;
    c.episodes(show)
        .unwrap()
        .into_iter()
        .map(|e| e.id)
        .collect()
}

/// Plays `item` to the end at `at`.
fn play(c: &Catalog, item: ItemRef, at: i64) {
    for part in [0.5, 0.96, 0.99] {
        c.save_progress(item, (FILM as f64 * part) as i64, FILM, at, false)
            .unwrap();
    }
}

fn check(c: &Catalog) -> Vec<String> {
    c.check_achievements("en")
        .unwrap()
        .into_iter()
        .map(|a| a.id)
        .collect()
}

fn have(c: &Catalog, id: &str) -> (u32, u32, bool) {
    let all = c.achievements("en").unwrap();
    let a = all.iter().find(|a| a.id == id).unwrap();
    (a.have, a.need, a.unlocked_at_ms.is_some())
}

fn now() -> i64 {
    pa_catalog::pa_sync::hlc::system_ms() as i64
}

/// Noon UTC, `days` days ago: no «at night» whatever time the test runs at.
fn noon(days: i64) -> i64 {
    let day = 24 * HOUR;
    (now() / day - days) * day + 12 * HOUR
}

#[test]
fn the_past_is_quiet_and_the_new_is_not() {
    let nas = tempfile::tempdir().unwrap();
    files(nas.path());
    let d = device(nas.path());
    let c = &d.catalog;
    let films = films(c);
    assert_eq!(films.len(), 3);
    // Marked by hand, long before achievements.
    c.save_progress(films[0], FILM, FILM, now(), true).unwrap();
    Connection::open(c.path())
        .unwrap()
        .execute("DELETE FROM achievement_plays", [])
        .unwrap();
    assert_eq!(check(c), Vec::<String>::new(), "no banners for the past");
    assert!(have(c, "first-film").2, "but it is unlocked");
    assert_eq!(have(c, "films-10"), (1, 10, false));

    // A whole season: four episodes are not it yet.
    let eps = episodes(c);
    assert_eq!(eps.len(), 5);
    let t = noon(30);
    for (n, e) in eps[..4].iter().enumerate() {
        play(c, *e, t + n as i64 * 48 * HOUR);
    }
    assert_eq!(check(c), Vec::<String>::new());
    play(c, eps[4], t + 5 * 48 * HOUR);
    let fresh = check(c);
    assert_eq!(fresh, ["first-season", "first-show"]);
    assert_eq!(check(c), Vec::<String>::new(), "told once");
    // Texts in the language asked, English otherwise.
    let title = |l: &str| c.achievements(l).unwrap()[0].title.clone();
    assert_eq!(title("ru-RU"), "Гаснет свет");
    assert_eq!(title("de"), "Lights down");
}

#[test]
fn a_play_counts_once_and_again_later() {
    let nas = tempfile::tempdir().unwrap();
    files(nas.path());
    let d = device(nas.path());
    let c = &d.catalog;
    let f = films(c);
    check(c);
    let t = noon(10);
    play(c, f[0], t);
    // Reports go on through the credits.
    c.save_progress(f[0], FILM, FILM, t + 5 * MIN, true)
        .unwrap();
    let plays = || -> i64 {
        Connection::open(c.path())
            .unwrap()
            .query_row("SELECT count(*) FROM achievement_plays", [], |r| r.get(0))
            .unwrap()
    };
    assert_eq!(plays(), 1);
    // Half of it is no play; nor is a mark without one.
    c.save_progress(f[1], FILM / 2, FILM, t, false).unwrap();
    c.save_progress(f[1], 0, FILM, t, true).unwrap();
    assert_eq!(plays(), 1);
    // The second one the same evening, and the first one again next week.
    play(c, f[2], t + 2 * HOUR);
    assert_eq!(check(c), ["first-film", "double-feature"]);
    play(c, f[0], t + 7 * 24 * HOUR);
    assert_eq!(check(c), ["again"]);
}

#[test]
fn night_is_the_night_of_the_wall_clock() {
    let nas = tempfile::tempdir().unwrap();
    files(nas.path());
    let d = device(nas.path());
    let c = &d.catalog;
    check(c);
    // 22:30 UTC is half past two in the morning four hours to the east.
    let day = 24 * HOUR;
    let evening = (now() / day - 20) * day + 22 * HOUR + 30 * MIN;
    for (n, e) in episodes(c).into_iter().enumerate() {
        play(c, e, evening + n as i64 * 2 * day);
    }
    assert_eq!(have(c, "night-owl"), (0, 5, false));
    Connection::open(c.path())
        .unwrap()
        .execute("DELETE FROM achievement_plays", [])
        .unwrap();
    c.set_utc_offset(240);
    for (n, e) in episodes(c).into_iter().enumerate() {
        play(c, e, evening + n as i64 * 2 * day);
    }
    assert_eq!(have(c, "night-owl").0, 5);
    assert!(check(c).contains(&"night-owl".to_owned()));
}

#[test]
fn unlocked_stays_when_the_library_goes() {
    let nas = tempfile::tempdir().unwrap();
    files(nas.path());
    let d = device(nas.path());
    let c = &d.catalog;
    check(c);
    for e in episodes(c) {
        play(c, e, now());
    }
    assert!(check(c).contains(&"first-season".to_owned()));
    std::fs::remove_dir_all(nas.path().join("Shows")).unwrap();
    c.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    assert_eq!(have(c, "first-season"), (1, 1, true));
    assert_eq!(check(c), Vec::<String>::new());
}

#[test]
fn a_title_has_only_its_own() {
    let nas = tempfile::tempdir().unwrap();
    files(nas.path());
    let d = device(nas.path());
    let c = &d.catalog;
    let f = films(c);
    let ItemRef::Movie(work) = f[0] else { panic!() };
    Connection::open(c.path())
        .unwrap()
        .execute(
            "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id)
             VALUES (?1, 'tmdb', 'movie', '900001')",
            params![work],
        )
        .unwrap();
    assert!(c.item_achievements(f[0], "en").unwrap().is_empty());
    let set = |serial: u64| {
        Document::parse(
            format!(
                r#"{{"schema":1,"serial":{serial},"achievements":[{{"id":"of-a-title",
                "title":{{"en":"One"}},"text":{{"en":"Two"}},"icon":"star","level":"rare",
                "when":{{"type":"titles","ids":["tmdb:movie:900001"]}}}}]}}"#
            )
            .as_bytes(),
        )
        .unwrap()
    };
    assert!(!c.set_achievement_definitions(set(1)), "not newer");
    assert!(c.set_achievement_definitions(set(2)));
    let of = |i: usize| c.item_achievements(f[i], "en").unwrap();
    assert_eq!((of(0).len(), of(1).len()), (1, 0));
    check(c);
    play(c, f[0], now());
    assert_eq!(check(c), ["of-a-title"]);
    assert_eq!((of(0)[0].have, of(0)[0].need), (1, 1));
}

/// Unlocked without a family, then shared through a folder: the second
/// device has it without a banner, and one unlocked there comes back.
#[test]
fn devices_of_a_family_agree() {
    let nas = tempfile::tempdir().unwrap();
    files(nas.path());
    let a = device(nas.path());
    let b = device(nas.path());
    check(&a.catalog);
    check(&b.catalog);
    let films = films(&a.catalog);
    let t = noon(10);
    play(&a.catalog, films[0], t);
    play(&a.catalog, films[0], t + 5 * 24 * HOUR);
    assert!(check(&a.catalog).contains(&"again".to_owned()));
    assert!(!have(&b.catalog, "again").2);

    for (d, id) in [(&a, "phone"), (&b, "tv")] {
        let source = d.catalog.sources().unwrap()[0].id;
        d.catalog.set_folder_sync(Some(source), id).unwrap();
    }
    let round = |d: &Device, id: &str| {
        d.catalog.check_achievements("en").unwrap();
        d.catalog.run_folder_sync(id, family::trust(id)).unwrap();
    };
    round(&a, "phone");
    round(&b, "tv");
    // Only the phone knows it was played twice.
    assert!(have(&b.catalog, "again").2, "it came with the sync");
    assert!(
        !check(&b.catalog).contains(&"again".to_owned()),
        "the phone said it already"
    );
    let at = |d: &Device| {
        let all = d.catalog.achievements("en").unwrap();
        all.iter()
            .filter_map(|x| x.unlocked_at_ms.map(|at| (x.id.clone(), at)))
            .collect::<Vec<_>>()
    };
    round(&b, "tv");
    round(&a, "phone");
    assert_eq!(at(&a), at(&b), "the same ones at the same time");
    // The settings of the interface do not show them.
    assert!(b.catalog.ui_settings("default").unwrap().is_empty());
}

#[test]
fn profiles_have_their_own() {
    let nas = tempfile::tempdir().unwrap();
    files(nas.path());
    let d = device(nas.path());
    let c = &d.catalog;
    check(c);
    play(c, films(c)[0], now());
    assert_eq!(check(c), ["first-film"]);
    let id = c
        .create_profile(
            &pa_catalog::ProfileSettings {
                name: "Second".into(),
                ..pa_catalog::ProfileSettings::default()
            },
            None,
        )
        .unwrap()
        .id;
    c.switch_profile(id, None, None).unwrap();
    assert!(!have(c, "first-film").2);
}
