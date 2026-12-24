// SPDX-License-Identifier: MPL-2.0
//! META-044 done-when: «Дальше по франшизе» of «Индекс → Рейлган →
//! Акселератор» from the library, in the order they came out, on recorded
//! entries of anime-offline-database.

use std::path::Path;

use pa_catalog::pa_anime_mappings::offline_db::{OfflineEntry, parse_upstream_jsonl};
use pa_catalog::pa_anime_mappings::{MappingIndex, anime_lists};
use pa_catalog::{AnimeTitles, Catalog, ItemRef};
use pa_library::rusqlite::{Connection, params};
use pa_scanner::CancelToken;

const INDEX: &str = include_str!("../../pa-anime-mappings/tests/fixtures/franchise-index.jsonl");
const T0: i64 = 1_790_000_000_000;

fn entries() -> Vec<OfflineEntry> {
    parse_upstream_jsonl(INDEX.as_bytes()).unwrap().1
}

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

struct Library {
    _dir: tempfile::TempDir,
    cat: Catalog,
}

impl Library {
    /// Two episodes of each show; «Index» has a second season too.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("media");
        for (i, rel) in [
            "Accelerator/Accelerator.S01E01.mkv",
            "Accelerator/Accelerator.S01E02.mkv",
            "Index/Index.S01E01.mkv",
            "Index/Index.S01E02.mkv",
            "Index/Index.S02E01.mkv",
            "Railgun/Railgun.S01E01.mkv",
            "Railgun/Railgun.S01E02.mkv",
            "Railgun/Railgun.S00E01.mkv",
            "Heavy Object/Heavy Object.S01E01.mkv",
        ]
        .iter()
        .enumerate()
        {
            media(&root, rel, u8::try_from(i).unwrap());
        }
        let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
        cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
            .unwrap();
        cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
        assert_eq!(cat.shows().unwrap().len(), 4);
        Self { _dir: dir, cat }
    }

    fn db(&self) -> Connection {
        Connection::open(self.cat.path()).unwrap()
    }

    fn show(&self, title: &str) -> i64 {
        let shows = self.cat.shows().unwrap();
        match shows.iter().find(|s| s.title == title).unwrap().id {
            ItemRef::Show(id) => id,
            other => panic!("{other}"),
        }
    }

    fn set_id(&self, title: &str, provider: &str, kind: &str, id: &str) {
        self.db()
            .execute(
                "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id)
                 VALUES (?1, ?2, ?3, ?4)",
                params![self.show(title), provider, kind, id],
            )
            .unwrap();
    }

    fn episode(&self, title: &str, season: i64, episode: i64) -> ItemRef {
        self.cat
            .episodes(ItemRef::Show(self.show(title)))
            .unwrap()
            .iter()
            .find(|e| e.season == Some(season) && e.episode == Some(episode))
            .unwrap()
            .id
    }

    fn watch(&self, title: &str, episodes: &[(i64, i64)]) {
        let items: Vec<ItemRef> = episodes
            .iter()
            .map(|&(s, e)| self.episode(title, s, e))
            .collect();
        self.cat.set_watched_many(&items, true, T0).unwrap();
    }

    /// Title and number of what follows `item`.
    fn next(&self, item: ItemRef) -> Option<(String, Option<i64>, Option<i64>)> {
        let next = self.cat.franchise_next(item).unwrap()?;
        Some((next.title.title, next.play.season, next.play.episode))
    }
}

/// Ids of AniDB, MyAnimeList and TMDB (the last through Anime-Lists).
fn matched() -> Library {
    let lib = Library::new();
    lib.set_id("Index", "tmdb", "tv", "30980");
    lib.set_id("Railgun", "anidb", "", "6460");
    lib.set_id("Accelerator", "anilist", "", "104463");
    lib.set_id("Heavy Object", "anidb", "", "10864");
    let list = r#"<anime-list>
        <anime anidbid="5975" tvdbid="83322" defaulttvdbseason="1" tmdbtv="30980" tmdbseason="1"><name>Index</name></anime>
        <anime anidbid="7599" tvdbid="83322" defaulttvdbseason="2" tmdbtv="30980" tmdbseason="2"><name>Index II</name></anime>
    </anime-list>"#;
    let mut mappings = MappingIndex::new();
    mappings.add_anime_lists(anime_lists::parse(list).unwrap());
    let placed = lib
        .cat
        .apply_franchises(&AnimeTitles::new(entries()), Some(&mappings))
        .unwrap();
    assert_eq!(placed, 3, "Heavy Object is on its own");
    lib
}

fn at(title: &str, season: i64, episode: i64) -> Option<(String, Option<i64>, Option<i64>)> {
    Some((title.to_owned(), Some(season), Some(episode)))
}

#[test]
fn index_then_railgun_then_accelerator() {
    let lib = matched();
    // The show goes on: its own next episode comes first.
    assert_eq!(lib.next(lib.episode("Index", 1, 2)), None);
    assert_eq!(lib.next(lib.episode("Index", 2, 1)), at("Railgun", 1, 1));
    assert_eq!(
        lib.next(lib.episode("Railgun", 1, 2)),
        at("Accelerator", 1, 1)
    );
    assert_eq!(lib.next(lib.episode("Accelerator", 1, 2)), None);
    // A special leads nowhere, a title of its own neither.
    assert_eq!(lib.next(lib.episode("Railgun", 0, 1)), None);
    assert_eq!(lib.next(lib.episode("Heavy Object", 1, 1)), None);
}

#[test]
fn watched_titles_are_passed_over() {
    let lib = matched();
    let end = lib.episode("Index", 2, 1);
    lib.watch("Railgun", &[(1, 1)]);
    assert_eq!(lib.next(end), at("Railgun", 1, 2));
    lib.watch("Railgun", &[(1, 2)]);
    assert_eq!(lib.next(end), at("Accelerator", 1, 1));
    lib.watch("Accelerator", &[(1, 1), (1, 2)]);
    assert_eq!(lib.next(end), None);
}

#[test]
fn anime_without_ids_is_found_by_its_title() {
    let lib = Library::new();
    for (title, name, year) in [
        ("Index", "Toaru Majutsu no Index", 2008),
        ("Railgun", "Некий научный Рейлган", 2009),
        // Another year: another anime of that name.
        ("Accelerator", "A Certain Scientific Accelerator", 1999),
    ] {
        lib.db()
            .execute(
                "UPDATE works SET kind = 'anime', original_title = ?2, year = ?3 WHERE id = ?1",
                params![lib.show(title), name, year],
            )
            .unwrap();
    }
    let db = AnimeTitles::new(entries());
    assert_eq!(lib.cat.apply_franchises(&db, None).unwrap(), 2);
    assert_eq!(lib.next(lib.episode("Index", 2, 1)), at("Railgun", 1, 1));
    assert_eq!(lib.next(lib.episode("Railgun", 1, 2)), None);
}

#[test]
fn an_old_database_keeps_what_is_known() {
    let lib = matched();
    let old = entries()
        .into_iter()
        .map(|e| OfflineEntry {
            franchise: None,
            month: None,
            ..e
        })
        .collect();
    assert_eq!(
        lib.cat
            .apply_franchises(&AnimeTitles::new(old), None)
            .unwrap(),
        0
    );
    assert_eq!(lib.next(lib.episode("Index", 2, 1)), at("Railgun", 1, 1));
}
