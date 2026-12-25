// SPDX-License-Identifier: MPL-2.0
//! DSN-018 «Для вас сейчас» on the catalog: what is recorded and what is
//! not, the row with its reasons, profiles, personal media, clearing and
//! undo; and a library of twenty thousand titles.

use std::collections::HashSet;
use std::path::PathBuf;

use pa_catalog::{Catalog, Error, ForYou, ItemRef, Moment, ProfileSettings, RecommendationsState};
use pa_library::personal::Lock;
use pa_library::rusqlite::{Connection, params};
use pa_library::taste::{DayPart, Days, Reason, Role, TasteStore};
use pa_scanner::CancelToken;

const MIN: i64 = 60_000;
const HOUR: i64 = 60 * MIN;
const DAY: i64 = 24 * HOUR;
const FILM: i64 = 100 * MIN;

/// 20:00 UTC of a Tuesday a few weeks ago. Not a fixed date: the journal
/// forgets by the real clock.
fn tuesday() -> i64 {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap();
    let today = i64::try_from(now.as_millis()).unwrap() / DAY;
    // 1970-01-01 was a Thursday; Tuesday is five days later.
    let days = today - 35;
    (days - (days - 5).rem_euclid(7)) * DAY + 20 * HOUR
}

fn at(at_ms: i64) -> Moment {
    Moment {
        at_ms,
        utc_offset_min: 0,
        // No holiday of a region in the way: English has the fewest.
        language: "de".into(),
    }
}

struct Lib {
    dir: tempfile::TempDir,
    cat: Catalog,
    db: Connection,
    next: i64,
}

impl Lib {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("db/library.db");
        let cat = Catalog::open(&path).unwrap();
        cat.add_source(None, "local", "Media", dir.path().to_str().unwrap(), None)
            .unwrap();
        let db = Connection::open(&path).unwrap();
        db.busy_timeout(std::time::Duration::from_secs(5)).unwrap();
        Self {
            dir,
            cat,
            db,
            next: 0,
        }
    }

    /// A library where each genre has `n` movies «genre-1»…, on.
    fn with_genres(n: usize) -> Self {
        let mut lib = Self::new();
        for g in ["Комедия", "драма", "Horror", "вестерн", "Кримінал"] {
            for i in 0..n {
                lib.movie(&format!("{g}-{i}"), g);
            }
        }
        lib.cat.set_recommendations(true).unwrap();
        lib
    }

    fn file(&mut self, name: &str, ms: i64) -> i64 {
        self.next += 1;
        let source: i64 = self
            .db
            .query_row("SELECT min(id) FROM sources", [], |r| r.get(0))
            .unwrap();
        self.db
            .execute(
                "INSERT INTO files (source_id, path, size_bytes, duration_ms, fingerprint, added_at_ms)
                 VALUES (?1, ?2, 1, ?3, ?4, 1)",
                params![source, format!("/{name}.mkv"), ms, format!("{:032x}", self.next)],
            )
            .unwrap();
        self.db.last_insert_rowid()
    }

    fn work(&self, kind: &str, title: &str, genre: &str) -> i64 {
        self.db
            .execute(
                "INSERT INTO works (kind, title, year, created_at_ms, updated_at_ms)
                 VALUES (?1, ?2, 2001, 1, 1)",
                [kind, title],
            )
            .unwrap();
        let work = self.db.last_insert_rowid();
        if !genre.is_empty() {
            self.db
                .execute(
                    "INSERT INTO work_genres (work_id, provider, name) VALUES (?1, 'tmdb', ?2)",
                    params![work, genre],
                )
                .unwrap();
        }
        work
    }

    fn matched(&self, file: i64, work: i64) -> i64 {
        self.db
            .execute(
                "INSERT INTO matches (file_id, work_id, confidence, state, decided_by,
                                      created_at_ms, updated_at_ms)
                 VALUES (?1, ?2, 1, 'auto', 'rule', 1, 1)",
                [file, work],
            )
            .unwrap();
        self.db.last_insert_rowid()
    }

    fn id(&self, work: i64, kind: &str, id: &str) {
        self.db
            .execute(
                "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id)
                 VALUES (?1, 'tmdb', ?2, ?3)",
                params![work, kind, id],
            )
            .unwrap();
    }

    fn movie(&mut self, title: &str, genre: &str) -> ItemRef {
        let file = self.file(title, FILM);
        let work = self.work("movie", title, genre);
        self.matched(file, work);
        self.id(work, "movie", &(1000 + work).to_string());
        ItemRef::Movie(work)
    }

    /// A show without a provider id; its episodes.
    fn show(&mut self, title: &str, genre: &str, episodes: i64) -> (ItemRef, Vec<ItemRef>) {
        let work = self.work("show", title, genre);
        let mut out = Vec::new();
        for n in 1..=episodes {
            let file = self.file(&format!("{title}/{n}"), 25 * MIN);
            let m = self.matched(file, work);
            self.db
                .execute(
                    "INSERT INTO episodes (work_id, season_number, episode_number, canonical_ref)
                     VALUES (?1, 1, ?2, ?3)",
                    params![work, n, format!("{work}-{n}")],
                )
                .unwrap();
            let e = self.db.last_insert_rowid();
            self.db
                .execute(
                    "INSERT INTO match_episodes (match_id, position, episode_id) VALUES (?1, 0, ?2)",
                    [m, e],
                )
                .unwrap();
            out.push(ItemRef::Episode(e));
        }
        (ItemRef::Show(work), out)
    }

    fn credit(&self, item: ItemRef, role: &str, person: &str, name: &str) {
        let ItemRef::Movie(work) = item else { panic!() };
        self.db
            .execute(
                "INSERT INTO work_credits (work_id, provider, role, position, person_ref, name, job)
                 VALUES (?1, 'tmdb', ?2, 0, ?3, ?4, ?5)",
                params![work, role, person, name, (role == "crew").then_some("Director")],
            )
            .unwrap();
    }

    fn named(&self, title: &str) -> ItemRef {
        let movies = self.cat.movies().unwrap();
        movies.iter().find(|m| m.title == title).unwrap().id
    }

    /// Plays all of `item` from `start` as the app does: a report a minute
    /// to the journal and to the progress.
    fn watch(&self, item: ItemRef, start: i64) {
        let length = self.cat.item(item).unwrap().unwrap().duration_ms.unwrap();
        let id = self.cat.watch_begin(item, 0, &at(start)).unwrap();
        for m in 1..length / MIN {
            if let Some(id) = id {
                let on = self.cat.watch_report(id, m * MIN, length, start + m * MIN);
                assert!(on.unwrap());
            }
        }
        if let Some(id) = id {
            self.cat
                .watch_end(id, length, length, start + length)
                .unwrap();
        }
        self.cat
            .save_progress(item, length, length, start + length, true)
            .unwrap();
    }

    /// Six comedies on six evenings from `t`.
    fn comedies(&self, t: i64) {
        for i in 0..6 {
            self.watch(self.named(&format!("Комедия-{i}")), t + i * DAY);
        }
    }

    fn row(&self, at_ms: i64) -> ForYou {
        self.cat.for_you(&at(at_ms), 12).unwrap()
    }

    fn state(&self) -> RecommendationsState {
        self.cat
            .recommendations_state(tuesday() + 20 * DAY)
            .unwrap()
    }

    fn taste_file(&self) -> PathBuf {
        TasteStore::path_of(self.cat.path())
    }

    /// `what` is somewhere in the folder of the recommendations.
    fn remembers(&self, what: &str) -> bool {
        let Ok(files) = std::fs::read_dir(self.taste_file().parent().unwrap()) else {
            return false;
        };
        files.flatten().any(|f| {
            let bytes = std::fs::read(f.path()).unwrap();
            bytes.windows(what.len()).any(|w| w == what.as_bytes())
        })
    }
}

fn titles(row: &ForYou) -> Vec<&str> {
    row.items.iter().map(|i| i.item.title.as_str()).collect()
}

#[test]
fn nothing_is_written_until_the_app_says_so() {
    let lib = Lib::with_genres(10);
    lib.cat.set_recommendations(false).unwrap();
    let t = tuesday();
    lib.comedies(t);
    let item = lib.named("драма-1");
    assert_eq!(lib.cat.watch_begin(item, 0, &at(t)).unwrap(), None);
    assert!(!lib.cat.watch_recover(item, FILM, FILM, t).unwrap());
    assert!(!lib.cat.not_interested(item, true, t).unwrap());
    lib.cat.for_you_shown(&[item], &at(t)).unwrap();
    assert!(lib.row(t).items.is_empty());
    assert_eq!(lib.state(), RecommendationsState::default());
    assert!(!lib.taste_file().parent().unwrap().exists());

    // A server opens the same library and never says anything.
    let server = Catalog::open(lib.cat.path()).unwrap();
    assert_eq!(server.watch_begin(item, 0, &at(t)).unwrap(), None);
    assert!(!lib.taste_file().exists());

    // Off in the middle of a film: the rest of it is not written.
    lib.cat.set_recommendations(true).unwrap();
    let id = lib.cat.watch_begin(item, 0, &at(t)).unwrap().unwrap();
    assert!(
        lib.cat
            .watch_report(id, 30 * MIN, FILM, t + 30 * MIN)
            .unwrap()
    );
    lib.cat.set_recommendations(false).unwrap();
    assert!(!lib.cat.watch_report(id, 60 * MIN, FILM, t + HOUR).unwrap());
    lib.cat.set_recommendations(true).unwrap();
    assert!(!lib.cat.watch_report(id, 60 * MIN, FILM, t + HOUR).unwrap());
    assert_eq!(lib.state().viewings, 1, "what was recorded stays");
}

#[test]
fn the_row_knows_the_evening_and_says_why() {
    let lib = Lib::with_genres(20);
    let t = tuesday();
    assert!(lib.row(t).items.is_empty(), "nothing to go by yet");
    lib.comedies(t);
    assert_eq!(lib.state().viewings, 6);
    assert_eq!(lib.state().since_ms, Some(t));

    let row = lib.row(t + 7 * DAY);
    assert_eq!(row.items.len(), 12);
    let comedies = titles(&row).iter().filter(|t| t.starts_with("К")).count();
    assert!(comedies >= 6, "{:?}", titles(&row));
    let time = Reason::Time {
        genre: "comedy".into(),
        part: DayPart::Evening,
        days: None,
    };
    let same = |r: &Reason| match r {
        Reason::Time { genre, part, .. } => {
            Reason::Time {
                genre: genre.clone(),
                part: *part,
                days: None,
            } == time
        }
        _ => false,
    };
    assert!(same(&row.why.as_ref().unwrap().reason));
    for card in &row.items {
        let why = card.why.as_ref().map(|w| &w.reason);
        if card.item.title.starts_with("Комедия") {
            assert!(why.is_some_and(same), "{why:?}");
        } else {
            assert_eq!(why, None, "{}", card.item.title);
        }
        assert!(!card.item.title[..].ends_with("Комедия-0"));
    }
    // What was watched is not offered.
    let seen: HashSet<String> = (0..6).map(|i| format!("Комедия-{i}")).collect();
    assert!(titles(&row).iter().all(|t| !seen.contains(*t)));
    // The same evening, the same row.
    assert_eq!(row, lib.row(t + 7 * DAY + HOUR));
    // In the morning nobody can say «in the morning».
    let morning = lib.row(t + 7 * DAY + 12 * HOUR);
    let reasons = morning.items.iter().filter_map(|i| i.why.as_ref());
    for w in reasons {
        assert_eq!(
            w.reason,
            Reason::Genre {
                genre: "comedy".into()
            }
        );
    }
}

#[test]
fn weekdays_are_named_when_only_they_are_meant() {
    let lib = Lib::with_genres(20);
    let t = tuesday();
    // Tuesday to Friday, and Monday and Tuesday.
    for (i, day) in [0, 1, 2, 3, 6, 7].into_iter().enumerate() {
        lib.watch(lib.named(&format!("Комедия-{i}")), t + day * DAY);
    }
    let row = lib.row(t + 8 * DAY);
    assert!(matches!(
        row.why.unwrap().reason,
        Reason::Time {
            days: Some(Days::Weekdays),
            ..
        }
    ));
}

#[test]
fn a_crash_loses_seconds_and_an_accident_nothing() {
    let lib = Lib::with_genres(3);
    let t = tuesday();
    let item = lib.named("драма-1");
    // A minute by accident.
    let id = lib.cat.watch_begin(item, 0, &at(t)).unwrap().unwrap();
    lib.cat.watch_end(id, MIN, FILM, t + MIN).unwrap();
    assert!(!lib.remembers("tmdb:movie"));

    let id = lib.cat.watch_begin(item, 0, &at(t)).unwrap().unwrap();
    for s in 1..=(50 * 60 + 7) {
        lib.cat
            .watch_report(id, s * 1000, FILM, t + s * 1000)
            .unwrap();
    }
    // The light goes out: another process finds what was written.
    let stored = TasteStore::open(&lib.taste_file()).unwrap();
    let p = &stored.plays(&profile(&lib)).unwrap()[0];
    assert!(p.position_ms >= 50 * MIN - 15_000, "{}", p.position_ms);
    assert_eq!(p.watched_ms, p.position_ms);
    drop(stored);
    // A pause is written at once.
    let paused = 50 * MIN + 7000;
    lib.cat
        .watch_report(id, paused, FILM, t + paused + 500)
        .unwrap();
    let stored = TasteStore::open(&lib.taste_file()).unwrap();
    assert_eq!(stored.plays(&profile(&lib)).unwrap()[0].position_ms, paused);
    drop(stored);

    // The app is back, and Media3 tells how far it came.
    let cat = Catalog::open(lib.cat.path()).unwrap();
    assert!(!cat.watch_recover(item, FILM, FILM, t + FILM).unwrap());
    cat.set_recommendations(true).unwrap();
    assert!(cat.watch_recover(item, FILM, FILM, t + FILM).unwrap());
    let stored = TasteStore::open(&lib.taste_file()).unwrap();
    let plays = stored.plays(&profile(&lib)).unwrap();
    // Half a second of it was the pause.
    assert_eq!((plays.len(), plays[0].watched_ms), (1, FILM - 500));
    // Days later it is another story.
    assert!(!cat.watch_recover(item, 0, FILM, t + 5 * DAY).unwrap());
    let other = lib.named("драма-2");
    assert!(!cat.watch_recover(other, FILM, FILM, t + FILM).unwrap());
}

fn profile(lib: &Lib) -> String {
    lib.cat.active_profile().unwrap().sync_id
}

#[test]
fn every_profile_has_its_own_and_a_child_sees_only_what_it_may() {
    let mut lib = Lib::with_genres(20);
    let t = tuesday();
    lib.comedies(t);
    let parent = lib.cat.active_profile().unwrap();
    // Half of the comedies are for children.
    for i in 0..20 {
        let ItemRef::Movie(w) = lib.named(&format!("Комедия-{i}")) else {
            panic!()
        };
        let age = if i % 2 == 0 { 6 } else { 18 };
        lib.db
            .execute(
                "INSERT INTO work_certifications (work_id, provider, country, certification, min_age)
                 VALUES (?1, 'user', '', 'x', ?2)",
                [w, age],
            )
            .unwrap();
    }
    let kid = lib
        .cat
        .create_profile(
            &ProfileSettings {
                name: "Kid".into(),
                is_kid: true,
                max_age: Some(7),
                hide_unrated: true,
                rating_country: "US".into(),
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    lib.cat.switch_profile(kid.id, None, None).unwrap();

    // The switch turned it off, and the child's own journal is empty.
    let film = lib.named("Комедия-0");
    assert_eq!(lib.cat.watch_begin(film, 0, &at(t)).unwrap(), None);
    lib.cat.set_recommendations(true).unwrap();
    assert_eq!(lib.state(), RecommendationsState::default());
    assert!(lib.row(t + 7 * DAY).items.is_empty());

    for i in 0..5 {
        lib.watch(lib.named(&format!("Комедия-{}", i * 2)), t + i * DAY);
    }
    let row = lib.row(t + 7 * DAY);
    let left: HashSet<String> = (5..10).map(|i| format!("Комедия-{}", i * 2)).collect();
    assert_eq!(row.items.len(), 5);
    assert!(titles(&row).iter().all(|t| left.contains(*t)));
    // It cannot record or put away what it does not see.
    let hidden = lib.db.query_row(
        "SELECT id FROM works WHERE title = 'Комедия-1'",
        [],
        |r| r.get(0),
    );
    let hidden = ItemRef::Movie(hidden.unwrap());
    assert_eq!(lib.cat.watch_begin(hidden, 0, &at(t)).unwrap(), None);
    assert!(lib.cat.not_interested(hidden, false, t).is_err());

    // A guarded child does not clear the history without the parent.
    lib.cat.switch_profile(parent.id, None, None).unwrap();
    lib.cat
        .set_profile_pin(parent.id, Some("2468"), None)
        .unwrap();
    lib.cat.switch_profile(kid.id, None, None).unwrap();
    let denied = lib.cat.clear_recommendations(t, None);
    assert!(matches!(denied, Err(Error::Denied(_))));
    let token = lib.cat.verify_parent_pin("2468").unwrap().token;
    lib.cat
        .clear_recommendations(t + 8 * DAY, token.as_deref())
        .unwrap();
    assert_eq!(lib.state().viewings, 0);

    // The parent's journal is untouched; the child's goes with its profile.
    lib.cat.set_recommendations(true).unwrap();
    lib.watch(film, t + 9 * DAY);
    assert!(lib.remembers(&kid.sync_id));
    lib.cat
        .switch_profile(parent.id, Some("2468"), None)
        .unwrap();
    assert_eq!(lib.state().viewings, 6);
    lib.cat.delete_profile(kid.id, None).unwrap();
    assert!(!lib.remembers(&kid.sync_id));
    assert_eq!(lib.state().viewings, 6);
    lib.next += 1;
}

#[test]
fn not_interested_and_undo() {
    let lib = Lib::with_genres(20);
    let t = tuesday();
    lib.comedies(t);
    let when = t + 7 * DAY;
    let before = lib.row(when);
    let first = before.items[0].item.id;
    assert!(lib.cat.not_interested(first, false, when).unwrap());
    let after = lib.row(when);
    assert!(after.items.iter().all(|i| i.item.id != first));
    assert_eq!(lib.state().hidden, 1);
    // Search and the sections still have it.
    assert!(lib.cat.movies().unwrap().iter().any(|m| m.id == first));
    assert!(lib.cat.interested_again(first).unwrap());
    assert!(!lib.cat.interested_again(first).unwrap());
    assert_eq!(lib.row(when), before, "exactly as it was");

    // «Меньше похожего» turns the evening away from comedies.
    let comedies = |r: &ForYou| titles(r).iter().filter(|t| t.starts_with("Ком")).count();
    for card in before.items.iter().take(3) {
        assert!(lib.cat.not_interested(card.item.id, true, when).unwrap());
    }
    assert!(comedies(&lib.row(when)) <= comedies(&before));
    assert_eq!(lib.cat.interested_again_all(None).unwrap(), 3);
    assert_eq!(lib.row(when), before);

    // Whoever plays it is interested again.
    lib.cat.not_interested(first, false, when).unwrap();
    lib.cat.watch_begin(first, 0, &at(when)).unwrap().unwrap();
    assert_eq!(lib.state().hidden, 0);
}

#[test]
fn personal_media_is_never_there() {
    let mut lib = Lib::with_genres(20);
    let t = tuesday();
    lib.comedies(t);
    let (show, episodes) = lib.show("Наше", "Комедия", 3);
    lib.watch(episodes[0], t);
    lib.watch(episodes[1], t + DAY);
    let film = lib.named("Комедия-3");
    let ItemRef::Movie(work) = film else { panic!() };
    let key = format!("tmdb:movie:{}", 1000 + work);
    lib.cat.not_interested(show, false, t).unwrap();
    assert!(lib.remembers(&key) && lib.remembers("title:show:2001:Наше"));
    assert_eq!(lib.state().viewings, 8);

    let home = lib
        .cat
        .create_personal_library("Дом", &Lock::None)
        .unwrap()
        .id;
    lib.cat.move_to_personal(film, home).unwrap();
    assert!(!lib.remembers(&key));
    assert_eq!(lib.state().viewings, 7);
    assert_eq!(lib.cat.watch_begin(film, 0, &at(t)).unwrap(), None);
    // One episode of a show, then the rest with its mark.
    lib.cat.move_to_personal(episodes[0], home).unwrap();
    assert_eq!(lib.state().viewings, 6);
    lib.cat.move_to_personal(show, home).unwrap();
    assert_eq!(
        lib.state(),
        RecommendationsState {
            viewings: 5,
            since_ms: Some(t),
            hidden: 0,
        }
    );
    assert!(!lib.remembers("Наше"));

    // A whole folder, whose recognition is dropped at once.
    lib.watch(lib.named("драма-1"), t + 6 * DAY);
    let source = lib.cat.sources().unwrap()[0].id;
    lib.cat
        .set_source_content(source, pa_catalog::ContentType::Personal, Some(home))
        .unwrap();
    assert_eq!(lib.state().viewings, 0);
    assert!(!lib.remembers("tmdb:movie"));
}

#[test]
fn a_film_moved_to_a_personal_folder_on_disk_is_forgotten() {
    let media = tempfile::tempdir().unwrap();
    let put = |path: &str, n: u8| {
        let path = media.path().join(path);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        let bytes: Vec<u8> = (0..150_000_u32).map(|b| (b * 31 % 251) as u8 ^ n).collect();
        std::fs::write(path, bytes).unwrap();
    };
    put("First Film (2001).mkv", 1);
    put("Second Film (2002).mkv", 2);
    std::fs::create_dir_all(media.path().join("Private")).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
    let uri = media.path().to_str().unwrap();
    let source = cat
        .add_source(None, "local", "Media", uri, None)
        .unwrap()
        .id;
    let scan = || {
        cat.scan(Some(source), &CancelToken::new(), &mut |_| {})
            .unwrap();
    };
    scan();
    let home = cat.create_personal_library("Дом", &Lock::None).unwrap().id;
    cat.add_personal_folder(home, source, "/Private").unwrap();
    cat.set_recommendations(true).unwrap();
    let t = tuesday();
    let movies = cat.movies().unwrap();
    assert_eq!(movies.len(), 2);
    for m in &movies {
        let id = cat.watch_begin(m.id, 0, &at(t)).unwrap().unwrap();
        cat.watch_end(id, FILM, FILM, t + FILM).unwrap();
    }
    let kept = || cat.recommendations_state(t + DAY).unwrap().viewings;
    assert_eq!(kept(), 2);
    // Moved within the main library it keeps its history.
    let from = media.path().join("Second Film (2002).mkv");
    let to = media.path().join("New/Second Film (2002).mkv");
    std::fs::create_dir_all(to.parent().unwrap()).unwrap();
    std::fs::rename(from, to).unwrap();
    scan();
    assert_eq!(kept(), 2);
    std::fs::rename(
        media.path().join("First Film (2001).mkv"),
        media.path().join("Private/First Film (2001).mkv"),
    )
    .unwrap();
    scan();
    assert_eq!(cat.movies().unwrap().len(), 1);
    assert_eq!(kept(), 1);
}

/// Private films say nothing, even before the journal has forgotten them.
#[test]
fn personal_files_prove_nothing_in_the_row() {
    let lib = Lib::with_genres(20);
    let t = tuesday();
    lib.comedies(t);
    for (i, title) in ["драма-0", "драма-1", "драма-2"].into_iter().enumerate() {
        let item = lib.named(title);
        lib.credit(item, "crew", "31", "Анна Кравец");
        if i < 2 {
            lib.watch(item, t + (6 + i as i64) * DAY);
        }
    }
    let home = lib
        .cat
        .create_personal_library("Дом", &Lock::None)
        .unwrap()
        .id;
    let source = lib.cat.sources().unwrap()[0].id;
    lib.cat
        .add_personal_folder(home, source, "/Private")
        .unwrap();
    let when = t + 9 * DAY;
    let of = |row: &ForYou| {
        let card = row.items.iter().find(|i| i.item.title == "драма-2");
        card.and_then(|c| c.why.clone())
    };
    let why = of(&lib.row(when)).unwrap();
    assert_eq!(why.name.as_deref(), Some("Анна Кравец"));
    assert_eq!(why.about, [lib.named("драма-1"), lib.named("драма-0")]);
    lib.db
        .execute(
            "UPDATE files SET path = '/Private' || path WHERE path IN ('/драма-0.mkv', '/драма-1.mkv')",
            [],
        )
        .unwrap();
    let row = lib.row(when);
    assert_eq!(of(&row), None, "{:?}", titles(&row));
}

/// A source taken away and added again as personal: its works are gone, and
/// nothing links the journal to its files any more.
#[test]
fn a_source_that_comes_back_as_personal_is_forgotten() {
    let lib = Lib::with_genres(10);
    let t = tuesday();
    lib.comedies(t);
    let source = lib.cat.sources().unwrap()[0].id;
    lib.cat.remove_source(source).unwrap();
    assert!(lib.remembers("tmdb:movie"), "the source may come back");
    let home = lib
        .cat
        .create_personal_library("Дом", &Lock::None)
        .unwrap()
        .id;
    let uri = lib.dir.path().to_str().unwrap();
    let source = lib.cat.add_source(None, "local", "Media", uri, None);
    let personal = pa_catalog::ContentType::Personal;
    lib.cat
        .set_source_content(source.unwrap().id, personal, Some(home))
        .unwrap();
    assert!(!lib.remembers("tmdb:movie"));
    assert_eq!(lib.state().viewings, 0);
}

#[test]
fn personal_media_is_hidden_even_if_the_journal_cannot_be_opened() {
    let lib = Lib::with_genres(10);
    let t = tuesday();
    lib.comedies(t);
    let cat = Catalog::open(lib.cat.path()).unwrap();
    let home = cat.create_personal_library("Дом", &Lock::None).unwrap().id;
    let (file, aside) = (lib.taste_file(), lib.dir.path().join("aside"));
    // `lib.cat` still has it open; a copy is as good.
    std::fs::copy(&file, &aside).unwrap();
    let cat = {
        let closed = cat;
        closed.set_recommendations(true).unwrap();
        closed
    };
    drop(lib.cat);
    std::fs::remove_file(&file).unwrap();
    std::fs::create_dir(&file).unwrap();
    let film = cat.movies().unwrap();
    let film = film.iter().find(|m| m.title == "Комедия-3").unwrap().id;
    cat.move_to_personal(film, home).unwrap();
    assert!(cat.movies().unwrap().iter().all(|m| m.id != film));
    let source = cat.sources().unwrap()[0].id;
    cat.set_source_content(source, pa_catalog::ContentType::Personal, Some(home))
        .unwrap();
    // It opens again: what it still knew goes first.
    std::fs::remove_dir(&file).unwrap();
    std::fs::rename(&aside, &file).unwrap();
    assert_eq!(cat.recommendations_state(t + 9 * DAY).unwrap().viewings, 0);
}

/// Moving one film asked for every episode of the journal, twice, and
/// walked over all matches each time: seconds in a large library.
#[test]
fn moving_one_film_does_not_walk_over_the_library() {
    let mut lib = Lib::new();
    lib.db.execute_batch("BEGIN").unwrap();
    let film = lib.movie("film", "драма");
    let mut episodes = Vec::new();
    for s in 0..100 {
        episodes.extend(lib.show(&format!("s{s}"), "драма", 40).1);
    }
    lib.db.execute_batch("COMMIT").unwrap();
    lib.cat.set_recommendations(true).unwrap();
    let t = tuesday();
    for e in episodes.iter().step_by(8) {
        let id = lib.cat.watch_begin(*e, 0, &at(t)).unwrap().unwrap();
        lib.cat
            .watch_end(id, 25 * MIN, 25 * MIN, t + 25 * MIN)
            .unwrap();
    }
    let home = lib
        .cat
        .create_personal_library("Дом", &Lock::None)
        .unwrap()
        .id;
    let source = lib.cat.sources().unwrap()[0].id;
    let start = std::time::Instant::now();
    lib.cat.move_to_personal(film, home).unwrap();
    let one = start.elapsed();
    let start = std::time::Instant::now();
    lib.cat.add_personal_folder(home, source, "/none").unwrap();
    println!("one film {one:?}, a folder {:?}", start.elapsed());
    // Generous for a loaded computer; walking took 500 × 4000 rows twice.
    let limit = std::time::Duration::from_secs(2);
    assert!(one < limit && start.elapsed() < limit);
    assert_eq!(
        lib.cat.recommendations_state(t + DAY).unwrap().viewings,
        500
    );
}

#[test]
fn a_film_closed_at_its_credits_is_not_offered_again() {
    let lib = Lib::with_genres(9);
    let t = tuesday();
    lib.comedies(t);
    let film = lib.named("Комедия-7");
    let end = t + 6 * DAY + 93 * MIN;
    let id = lib.cat.watch_begin(film, 0, &at(t + 6 * DAY)).unwrap();
    lib.cat.watch_end(id.unwrap(), 93 * MIN, FILM, end).unwrap();
    lib.cat
        .save_progress(film, 93 * MIN, FILM, end, false)
        .unwrap();
    // Taken out of «Продолжить», as people do with what they have seen.
    lib.db
        .execute(
            "UPDATE progress SET hidden_at_ms = updated_at_ms WHERE watched = 0",
            [],
        )
        .unwrap();
    for day in 36..50 {
        let row = lib.row(t + day * DAY);
        assert!(row.items.iter().all(|i| i.item.id != film), "day {day}");
    }
}

#[test]
fn of_a_franchise_comes_the_next_part() {
    let mut lib = Lib::with_genres(20);
    let t = tuesday();
    let parts: Vec<ItemRef> = (1..=8)
        .map(|n| {
            let item = lib.movie(&format!("Часть {n}"), "Комедия");
            let ItemRef::Movie(w) = item else { panic!() };
            lib.db
                .execute(
                    "INSERT INTO work_franchise (work_id, franchise, released) VALUES (?1, 7, ?2)",
                    params![w, 200_001 + n * 100],
                )
                .unwrap();
            item
        })
        .collect();
    lib.comedies(t);
    lib.watch(parts[0], t + 6 * DAY);
    let mut offered = HashSet::new();
    for day in 7..21 {
        let row = lib.row(t + day * DAY);
        offered.extend(
            row.items
                .iter()
                .map(|i| i.item.id)
                .filter(|i| parts.contains(i)),
        );
    }
    assert_eq!(offered, HashSet::from([parts[1]]));
    // Not wanted, seen elsewhere perhaps: the one after it.
    lib.cat
        .not_interested(parts[1], false, t + 8 * DAY)
        .unwrap();
    let row = lib.row(t + 9 * DAY);
    let left: Vec<_> = row.items.iter().map(|i| i.item.id).collect();
    assert!(parts[3..].iter().all(|p| !left.contains(p)));
}

/// A TV box with an empty battery starts in another year, once.
#[test]
fn a_wrong_clock_forgets_nothing() {
    let mut store = TasteStore::open_in_memory().unwrap();
    let mut play = pa_library::taste::Play {
        id: 0,
        profile: "me".into(),
        media_key: "tmdb:movie:1".into(),
        work_key: "tmdb:movie:1".into(),
        series: false,
        started_at_ms: 0,
        utc_offset_min: 0,
        reported_at_ms: 0,
        start_position_ms: 0,
        position_ms: 0,
        furthest_ms: 0,
        watched_ms: FILM,
        duration_ms: Some(FILM),
        features: vec![],
    };
    let t = tuesday();
    for at in [t - 390 * DAY, t - 30 * DAY, t] {
        play.started_at_ms = at;
        play.reported_at_ms = at;
        store.begin(&play).unwrap();
    }
    let me = HashSet::from(["me".to_owned()]);
    store.tidy(&me, t + 20 * 365 * DAY).unwrap();
    assert_eq!(store.plays("me").unwrap().len(), 2, "only the old one goes");
    store.tidy(&me, t + DAY).unwrap();
    assert_eq!(store.plays("me").unwrap().len(), 2);
}

#[test]
fn clearing_is_for_good() {
    let lib = Lib::with_genres(20);
    let t = tuesday();
    lib.comedies(t);
    for i in 0..10 {
        lib.watch(lib.named(&format!("вестерн-{i}")), t + 7 * DAY);
    }
    let item = lib.named("драма-1");
    let id = lib.cat.watch_begin(item, 0, &at(t + 8 * DAY)).unwrap();
    assert!(lib.remembers("tmdb:movie") && lib.remembers("genre:comedy"));
    let when = t + 9 * DAY;
    assert!(!lib.row(when).items.is_empty());
    lib.cat.clear_recommendations(when, None).unwrap();
    assert!(!lib.remembers("tmdb:movie") && !lib.remembers("genre:"));
    // The player that still runs does not bring it back.
    assert!(!lib.cat.watch_report(id.unwrap(), HOUR, FILM, when).unwrap());
    // Sixteen watched films do not make a taste again.
    assert!(lib.row(when + DAY).items.is_empty());
    let progress = lib.cat.progress(lib.named("Комедия-0")).unwrap().unwrap();
    assert!(progress.watched, "the marks stay");
}

#[test]
fn what_was_watched_before_orders_but_proves_nothing() {
    let lib = Lib::with_genres(20);
    let t = tuesday();
    let old: Vec<ItemRef> = (0..10)
        .map(|i| lib.named(&format!("вестерн-{i}")))
        .collect();
    lib.cat.set_watched_many(&old, true, t).unwrap();
    assert!(!lib.taste_file().exists(), "marking is not watching");
    let row = lib.row(t + DAY);
    let westerns = titles(&row).iter().filter(|t| t.starts_with('в')).count();
    assert!(westerns >= 5, "{:?}", titles(&row));
    assert_eq!(row.why, None);
    assert!(row.items.iter().all(|i| i.why.is_none()));
}

#[test]
fn people_and_titles_have_names() {
    let lib = Lib::with_genres(20);
    let t = tuesday();
    lib.comedies(t);
    let by = |title: &str, id: &str, name: &str| {
        let item = lib.named(title);
        lib.credit(item, "crew", id, name);
        item
    };
    for i in 0..3 {
        by(&format!("драма-{i}"), "31", "Анна Кравец");
    }
    by("Horror-0", "32", "Другой");
    by("Horror-1", "32", "Другой");
    lib.watch(lib.named("драма-0"), t + 6 * DAY);
    lib.watch(lib.named("драма-1"), t + 7 * DAY);
    lib.watch(lib.named("Horror-0"), t + 8 * DAY);
    let row = lib.row(t + 9 * DAY);
    let why = |title: &str| {
        let card = row.items.iter().find(|i| i.item.title == title);
        card.unwrap_or_else(|| panic!("{title} in {:?}", titles(&row)))
            .why
            .clone()
            .unwrap()
    };
    let w = why("драма-2");
    assert_eq!(w.name.as_deref(), Some("Анна Кравец"));
    assert_eq!(
        w.reason,
        Reason::Person {
            role: Role::Director,
            person: "tmdb:31".into(),
            titles: 2,
            series: false,
        }
    );
    let w = why("Horror-1");
    assert_eq!(w.name.as_deref(), Some("Horror-0"));
    assert!(matches!(w.reason, Reason::BecauseOf { .. }));
}

#[test]
fn what_is_in_continue_watching_is_not_offered_again() {
    let mut lib = Lib::with_genres(6);
    let t = tuesday();
    let (show, episodes) = lib.show("Сериал", "Комедия", 4);
    lib.comedies(t);
    lib.watch(episodes[0], t + 6 * DAY);
    let half = lib.named("драма-0");
    lib.cat
        .save_progress(half, HOUR, FILM, t + 6 * DAY, false)
        .unwrap();
    let row = lib.row(t + 7 * DAY);
    assert!(!row.items.is_empty());
    assert!(
        row.items
            .iter()
            .all(|i| i.item.id != show && i.item.id != half)
    );
}

#[test]
fn a_title_recognised_later_keeps_its_history() {
    let mut lib = Lib::with_genres(20);
    let t = tuesday();
    for i in 0..5 {
        let title = format!("Неизвестный-{i}");
        let file = lib.file(&title, FILM);
        let work = lib.work("movie", &title, "");
        lib.matched(file, work);
        lib.watch(ItemRef::Movie(work), t + i * DAY);
        // The metadata run comes a day later.
        lib.id(work, "movie", &format!("7{i}"));
        lib.db
            .execute(
                "INSERT INTO work_genres (work_id, provider, name) VALUES (?1, 'tmdb', 'комедия')",
                [work],
            )
            .unwrap();
    }
    let row = lib.row(t + 7 * DAY);
    assert!(matches!(
        row.why.unwrap().reason,
        Reason::Time { genre, .. } if genre == "comedy"
    ));
}

#[test]
fn a_broken_file_does_not_break_the_player() {
    let lib = Lib::with_genres(6);
    let t = tuesday();
    lib.comedies(t);
    let cat = Catalog::open(lib.cat.path()).unwrap();
    std::fs::write(lib.taste_file(), b"oh no, this is not a database at all").unwrap();
    cat.set_recommendations(true).unwrap();
    assert!(cat.for_you(&at(t), 12).unwrap().items.is_empty());
    let item = lib.named("драма-1");
    let id = cat.watch_begin(item, 0, &at(t)).unwrap().unwrap();
    cat.watch_end(id, FILM, FILM, t + FILM).unwrap();
    assert_eq!(cat.recommendations_state(t + DAY).unwrap().viewings, 1);
}

/// `cargo test --release -p pa-catalog --test for_you -- --ignored --nocapture`:
/// the time of a row in large libraries, and that other queries do not wait
/// for it. The numbers are in docs/design/recommendations.md.
#[test]
#[ignore = "a measurement"]
fn twenty_thousand_titles() {
    tracing_subscriber::fmt()
        .with_max_level(tracing::Level::DEBUG)
        .init();
    for size in [5_000_i64, 20_000] {
        let mut lib = Lib::new();
        lib.db.execute_batch("BEGIN").unwrap();
        let genres = [
            "драма",
            "комедия",
            "триллер",
            "боевик",
            "ужасы",
            "детектив",
            "фантастика",
        ];
        for i in 0..size {
            let g = genres[usize::try_from(i * 7 % 13).unwrap() % genres.len()];
            let item = lib.movie(&format!("t{i}"), g);
            let ItemRef::Movie(w) = item else { panic!() };
            lib.db
                .execute(
                    "INSERT INTO work_ratings (work_id, provider, value, votes)
                     VALUES (?1, 'tmdb', ?2, ?3)",
                    params![w, 5.0 + (i % 40) as f64 / 10.0, i * 31 % 9973],
                )
                .unwrap();
            for p in 0..20 {
                lib.db
                    .execute(
                        "INSERT INTO work_credits (work_id, provider, role, position, person_ref,
                                                   name, job)
                         VALUES (?1, 'tmdb', ?2, ?3, ?4, 'n', ?5)",
                        params![
                            w,
                            if p < 15 { "cast" } else { "crew" },
                            p,
                            (i * 17 + p * 101) % 30_000,
                            if p == 15 { Some("Director") } else { None },
                        ],
                    )
                    .unwrap();
            }
        }
        lib.db.execute_batch("COMMIT").unwrap();
        lib.cat.set_recommendations(true).unwrap();
        let t = tuesday();
        // The works are numbered from 1.
        for i in 0..300 {
            let (item, at_ms) = (ItemRef::Movie(i * 13 + 1), t - i * 7 * HOUR);
            let id = lib.cat.watch_begin(item, 0, &at(at_ms)).unwrap().unwrap();
            lib.cat.watch_end(id, FILM, FILM, at_ms + FILM).unwrap();
        }
        let mut times = Vec::new();
        let mut waits = Vec::new();
        let (cat, item) = (&lib.cat, ItemRef::Movie(2));
        let query = || {
            let start = std::time::Instant::now();
            cat.progress(item).unwrap();
            std::thread::sleep(std::time::Duration::from_millis(1));
            start.elapsed()
        };
        let mut alone: Vec<_> = (0..200).map(|_| query()).collect();
        alone.sort();
        for i in 0..5 {
            std::thread::scope(|s| {
                let row = s.spawn(move || {
                    let start = std::time::Instant::now();
                    let row = cat.for_you(&at(t + i * DAY), 12).unwrap();
                    assert_eq!(row.items.len(), 12);
                    start.elapsed()
                });
                while !row.is_finished() {
                    waits.push(query());
                }
                times.push(row.join().unwrap());
            });
        }
        times.sort();
        waits.sort();
        println!(
            "{size} titles: row {:?} at best, {:?} median; a query alone {:?} median, \
             {:?} at most; meanwhile {:?} and {:?}",
            times[0],
            times[2],
            alone[100],
            alone[199],
            waits[waits.len() / 2],
            waits[waits.len() - 1],
        );
        assert!(lib.dir.path().exists());
    }
}
