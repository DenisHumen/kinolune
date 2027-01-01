// SPDX-License-Identifier: MPL-2.0
//! UI-087: people of the library by name, their titles, and nobody of a title
//! the active profile may not see.

use std::path::Path;
use std::time::{Duration, Instant};

use pa_catalog::{
    Catalog, FolderAccess, ItemKind, LibraryFilter, LibraryQuery, Person, ProfileSettings,
};
use pa_library::rusqlite::{Connection, params};
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..120_000u32)
        .map(|i| (i as u8).wrapping_mul(29).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

fn credit(cat: &Catalog, title: &str, provider: &str, role: &str, at: i64, name: &str) {
    let conn = Connection::open(cat.path()).unwrap();
    let photo = (provider == "tmdb").then(|| format!("https://img.example/{at}.jpg"));
    conn.execute(
        "INSERT INTO work_credits (work_id, provider, role, position, name, job, profile_url)
         SELECT id, ?2, ?3, ?4, ?5, CASE ?3 WHEN 'crew' THEN 'Director' END, ?6
         FROM works WHERE title = ?1",
        params![title, provider, role, at, name, photo],
    )
    .unwrap();
}

fn names(people: &[Person]) -> Vec<(&str, usize, usize)> {
    people
        .iter()
        .map(|p| (p.name.as_str(), p.titles, p.acts))
        .collect()
}

fn titles(cat: &Catalog, kind: ItemKind, who: &str) -> Vec<String> {
    let query = LibraryQuery {
        filter: LibraryFilter {
            people: vec![who.to_owned()],
            ..LibraryFilter::default()
        },
        ..LibraryQuery::new(kind)
    };
    let page = cat.query(&query, 0, 50).unwrap();
    assert_eq!(page.total.min(50), page.items.len());
    let letters: usize = cat
        .alphabet_index(&query)
        .unwrap()
        .iter()
        .map(|l| l.count)
        .sum();
    assert_eq!(letters, page.total);
    page.items.into_iter().map(|i| i.title).collect()
}

#[test]
fn people_are_found_with_the_titles_of_the_profile() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(
        &root,
        "Kids/Garden Friends (2012)/Garden Friends (2012).mkv",
        1,
    );
    media(&root, "Movies/Night Chase (2013)/Night Chase (2013).mkv", 2);
    media(&root, "Shows/Old Reel/Season 1/Old Reel S01E01.mkv", 3);
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();

    credit(&cat, "Garden Friends", "tmdb", "cast", 0, "Марія Мёрфи");
    credit(&cat, "Night Chase", "tmdb", "cast", 0, "Марія Мёрфи");
    // The same one from two providers, and as a director.
    credit(&cat, "Night Chase", "wikidata", "cast", 0, "Марія Мёрфи");
    credit(&cat, "Old Reel", "tmdb", "crew", 0, "Марія Мёрфи");
    credit(&cat, "Night Chase", "tmdb", "cast", 1, "Murphy Brown");
    credit(&cat, "Night Chase", "tmdb", "cast", 2, "Penélope Stone");

    let found = cat.people("мерфи", 10).unwrap();
    assert_eq!(names(&found), [("Марія Мёрфи", 3, 2)]);
    assert!(found[0].profile_url.is_some());
    assert_eq!(
        names(&cat.people("stone pen", 10).unwrap()),
        [("Penélope Stone", 1, 1)]
    );
    assert!(cat.people("м", 10).unwrap().is_empty());
    assert!(cat.people("  ", 10).unwrap().is_empty());
    assert!(cat.people("nobody", 10).unwrap().is_empty());

    assert_eq!(
        titles(&cat, ItemKind::Movie, "Марія Мёрфи"),
        ["Garden Friends", "Night Chase"]
    );
    assert_eq!(titles(&cat, ItemKind::Show, "Марія Мёрфи"), ["Old Reel"]);
    assert!(titles(&cat, ItemKind::Movie, "Somebody Else").is_empty());

    // A profile of one folder.
    let source = cat.sources().unwrap()[0].id;
    let one = cat
        .create_profile(
            &ProfileSettings {
                name: "One folder".into(),
                restrict_folders: true,
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    cat.set_profile_folders(
        one.id,
        &[FolderAccess {
            source_id: source,
            path: "Kids".into(),
        }],
        None,
    )
    .unwrap();
    cat.switch_profile(one.id, None, None).unwrap();
    assert_eq!(
        names(&cat.people("мерфи", 10).unwrap()),
        [("Марія Мёрфи", 1, 1)]
    );
    assert!(cat.people("stone", 10).unwrap().is_empty());
    assert_eq!(
        titles(&cat, ItemKind::Movie, "Марія Мёрфи"),
        ["Garden Friends"]
    );
    assert!(titles(&cat, ItemKind::Movie, "Penélope Stone").is_empty());
}

const WORKS: i64 = 25_000;
const CAST: i64 = 20;
const NAMES: i64 = 40_000;

/// Half a million credits: the search of people is asked with every letter.
#[test]
fn people_of_25_000_films_are_found_fast() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("library.db");
    let cat = Catalog::open(&path).unwrap();
    let mut conn = pa_library::open(&path).unwrap();
    let tx = conn.transaction().unwrap();
    tx.execute_batch(&format!(
        "INSERT INTO sources (id, kind, name, uri, created_at_ms)
             VALUES (1, 'local', 'Media', 'file:///srv/media', 0);
         WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < {WORKS})
         INSERT INTO works (id, kind, title, year, created_at_ms, updated_at_ms)
             SELECT i, 'movie', 'Film ' || i, 1950 + i % 75, 0, 0 FROM n;
         INSERT INTO files (id, source_id, path, size_bytes, added_at_ms)
             SELECT id, 1, 'Movies/' || id || '.mkv', 1000, id FROM works;
         INSERT INTO matches (id, file_id, work_id, confidence, state, decided_by,
                              created_at_ms, updated_at_ms)
             SELECT id, id, id, 0.9, 'auto', 'rule', 0, 0 FROM works;
         WITH RECURSIVE c(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM c WHERE i < {CAST} - 1)
         INSERT INTO work_credits (work_id, provider, role, position, name)
             SELECT w.id, 'tmdb', 'cast', c.i,
                    'Anna Maria Person' || ((w.id * 7919 + c.i * 104729) % {NAMES})
             FROM works w, c;"
    ))
    .unwrap();
    tx.commit().unwrap();
    drop(conn);
    cat.movies().unwrap();

    // The first question reads the credits, the others are asked of memory.
    let (first, bound) = if cfg!(debug_assertions) {
        (Duration::from_secs(20), Duration::from_secs(1))
    } else {
        (Duration::from_secs(1), Duration::from_millis(50))
    };
    let t = Instant::now();
    assert!(cat.people("zz", 20).unwrap().is_empty());
    println!("the credits are read in {:?}", t.elapsed());
    assert!(t.elapsed() < first, "{:?}", t.elapsed());
    let mut worst = Duration::ZERO;
    for q in ["an", "ann", "anna mar", "person12345", "nobody at all"] {
        let t = Instant::now();
        let found = cat.people(q, 20).unwrap();
        let took = t.elapsed();
        println!("{q:>14}: {:>2} people, {took:?}", found.len());
        worst = worst.max(took);
    }
    let one = &cat.people("person12345", 1).unwrap()[0];
    let t = Instant::now();
    let films = titles(&cat, ItemKind::Movie, &one.name);
    println!(
        "{:>14}: {} films, {:?}",
        "their films",
        films.len(),
        t.elapsed()
    );
    worst = worst.max(t.elapsed());
    assert_eq!(films.len().min(50), one.titles.min(50));
    assert!(worst < bound, "slowest took {worst:?}");
}
