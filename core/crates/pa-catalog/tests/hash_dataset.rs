// SPDX-License-Identifier: MPL-2.0
//! META-022 done-when: the export has no path and no name in it, votes only
//! while few people know a pair; a loaded dataset recognises known releases
//! by their hash, without the network and whatever their names say.

use std::path::Path;

use pa_catalog::hash_dataset::HEADER;
use pa_catalog::{Catalog, ItemRef, Lock};
use pa_library::rusqlite::{OptionalExtension, params};
use pa_scanner::CancelToken;

const MOVIE: &str = "Movies/The Matrix (1999)/The.Matrix.1999.1080p.mkv";
const EPISODE: &str = "Shows/Dark/Season 1/Dark.S01E02.1080p.mkv";
const DOUBLE: &str = "Shows/Dark/Season 1/Dark.S01E03E04.1080p.mkv";
const UNSURE: &str = "Movies/Arrival (2016)/Arrival.2016.1080p.mkv";
const OWN: &str = "Family/Wedding of Ann/tape one.mkv";

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..200_000u32)
        .map(|i| (i as u8).wrapping_mul(37).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

struct Lib {
    dir: tempfile::TempDir,
    cat: Catalog,
}

impl Lib {
    fn new(files: &[(&str, u8)]) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("media");
        for (rel, seed) in files {
            media(&root, rel, *seed);
        }
        let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
        cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
            .unwrap();
        let lib = Self { dir, cat };
        lib.scan();
        lib
    }

    fn scan(&self) {
        self.cat
            .scan(None, &CancelToken::new(), &mut |u| {
                assert!(u.error.is_none(), "{:?}", u.error);
            })
            .unwrap();
    }

    fn db(&self) -> pa_library::rusqlite::Connection {
        pa_library::open(self.cat.path()).unwrap()
    }

    fn work_of(&self, rel: &str) -> i64 {
        self.db()
            .query_row(
                "SELECT m.work_id FROM matches m JOIN files f ON f.id = m.file_id
                 WHERE f.path = ?1 AND m.state <> 'rejected'",
                [format!("/{rel}")],
                |r| r.get(0),
            )
            .unwrap()
    }

    /// What a file is: who decided, the ids of the work, its episodes.
    fn state(&self, rel: &str) -> Option<(String, String, String)> {
        self.db()
            .query_row(
                "SELECT m.decided_by,
                        ifnull((SELECT group_concat(provider || ':' || ext_kind || ':' || ext_id, ' ')
                                  FROM external_ids WHERE work_id = m.work_id), ''),
                        ifnull((SELECT group_concat(n, ' ') FROM
                                 (SELECT ifnull(e.season_number, '-') || 'x' ||
                                         ifnull(e.episode_number, e.absolute_number) AS n
                                    FROM match_episodes me JOIN episodes e ON e.id = me.episode_id
                                   WHERE me.match_id = m.id ORDER BY me.position)), '')
                 FROM matches m JOIN files f ON f.id = m.file_id
                 WHERE f.path = ?1 AND m.state <> 'rejected'",
                [format!("/{rel}")],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()
            .unwrap()
    }

    fn hash(&self, rel: &str) -> String {
        self.db()
            .query_row(
                "SELECT 'oshash:' || oshash || ':' || size_bytes FROM files WHERE path = ?1",
                params![format!("/{rel}")],
                |r| r.get(0),
            )
            .unwrap()
    }

    fn load(&self, lines: &[String]) -> pa_catalog::hash_dataset::HashImport {
        let text = format!("{HEADER}\n{}\n", lines.join("\n"));
        self.cat.import_hash_dataset(&mut text.as_bytes()).unwrap()
    }
}

/// A library whose user confirmed a film and a show.
fn confirmed() -> Lib {
    let lib = Lib::new(&[(MOVIE, 1), (EPISODE, 2), (DOUBLE, 3), (UNSURE, 4), (OWN, 5)]);
    lib.cat
        .fix_match(ItemRef::Movie(lib.work_of(MOVIE)), None, None, Some(603))
        .unwrap();
    lib.cat
        .fix_match(ItemRef::Show(lib.work_of(EPISODE)), None, None, Some(70523))
        .unwrap();
    lib
}

fn pairs(lib: &Lib) -> [String; 3] {
    [
        format!("{} tmdb:movie:603", lib.hash(MOVIE)),
        format!("{} tmdb:episode:70523:1:2", lib.hash(EPISODE)),
        format!(
            "{} tmdb:episode:70523:1:3,tmdb:episode:70523:1:4",
            lib.hash(DOUBLE)
        ),
    ]
}

#[test]
fn an_export_has_votes_only_and_nothing_of_the_library() {
    let lib = confirmed();
    let out = lib.cat.export_hash_votes().unwrap();
    assert_eq!((out.files, out.votes, out.open), (3, 3, 0));
    let lines: Vec<&str> = out.text.lines().collect();
    assert_eq!(lines[0], HEADER);
    assert_eq!(lines.len(), 4);
    for l in &lines[1..] {
        let vote = l.strip_prefix("v ").unwrap();
        assert_eq!(vote.len(), 32);
        assert!(vote.bytes().all(|c| c.is_ascii_hexdigit()));
    }
    assert!(lines[1..].is_sorted());
    // Neither a hash nor an id can be read from it.
    for rel in [MOVIE, EPISODE, DOUBLE, UNSURE, OWN] {
        let hash = lib.hash(rel);
        assert!(!out.text.contains(hash.split(':').nth(1).unwrap()), "{rel}");
    }
}

#[test]
fn a_pair_goes_out_in_the_open_only_when_the_dataset_asks_for_it() {
    let lib = confirmed();
    let [movie, episode, double] = pairs(&lib);
    let votes = lib.cat.export_hash_votes().unwrap().text;
    // The vote for the film alone: enough people cast it.
    let only_movie = Lib::new(&[(MOVIE, 1)]);
    only_movie
        .cat
        .fix_match(
            ItemRef::Movie(only_movie.work_of(MOVIE)),
            None,
            None,
            Some(603),
        )
        .unwrap();
    let vote = only_movie.cat.export_hash_votes().unwrap().text;
    let vote = vote.lines().nth(1).unwrap().strip_prefix("v ").unwrap();
    assert!(votes.contains(vote));

    lib.load(&[format!("w {vote}")]);
    let out = lib.cat.export_hash_votes().unwrap();
    assert_eq!((out.votes, out.open), (2, 1));
    assert!(out.text.contains(&format!("\nr {movie}\n")));
    assert!(!out.text.contains(&episode));
    // Published pairs stay in the open; another id for the hash does not
    // tell this one.
    lib.load(&[
        format!("r {double} 4"),
        format!("r {} tmdb:movie:604 5", lib.hash(MOVIE)),
    ]);
    let out = lib.cat.export_hash_votes().unwrap();
    assert_eq!((out.votes, out.open), (2, 1));
    assert!(out.text.contains(&format!("\nr {double}\n")));
    for word in ["Matrix", "Dark", "mkv", "Movies", "Wedding", "/", "\\"] {
        assert!(!out.text.contains(word), "{word}");
    }
}

#[test]
fn own_footage_and_personal_libraries_are_never_exported() {
    let lib = confirmed();
    let before = lib.cat.export_hash_votes().unwrap();
    let mine = lib
        .cat
        .create_personal_library("Mine", &Lock::None)
        .unwrap()
        .id;
    lib.cat
        .move_to_personal(ItemRef::Movie(lib.work_of(MOVIE)), mine)
        .unwrap();
    let after = lib.cat.export_hash_votes().unwrap();
    assert_eq!((before.files, after.files), (3, 2));
}

#[test]
fn a_dataset_recognises_files_whose_names_say_nothing() {
    let known = confirmed();
    let [movie, episode, double] = pairs(&known);
    // The same files under names of no use, one named as another film.
    let names = [
        ("in/a1b2c3.mkv", 1),
        ("in/zzz.mkv", 2),
        ("in/qwerty.mkv", 3),
        ("Movies/Inception (2010)/Inception.2010.mkv", 4),
        ("Movies/Tenet (2020)/Tenet.2020.mkv", 7),
    ];
    let lib = Lib::new(&names);
    let inception = known.hash(UNSURE);
    let report = lib.load(&[
        format!("r {movie} 3"),
        format!("r {episode} 3"),
        format!("r {double} 3"),
        format!("r {inception} tmdb:movie:329865 3"),
    ]);
    assert_eq!((report.records, report.matched), (4, 4));
    let hash =
        |ids: &str, eps: &str| Some(("hash_crowd".to_owned(), ids.to_owned(), eps.to_owned()));
    assert_eq!(lib.state(names[0].0), hash("tmdb:movie:603", ""));
    assert_eq!(lib.state(names[1].0), hash("tmdb:tv:70523", "1x2"));
    assert_eq!(lib.state(names[2].0), hash("tmdb:tv:70523", "1x3 1x4"));
    assert_eq!(lib.state(names[3].0), hash("tmdb:movie:329865", ""));
    assert_eq!(lib.state(names[4].0).unwrap().0, "rule");
    assert_eq!(lib.work_of(names[1].0), lib.work_of(names[2].0));

    // A later scan keeps it, and a new file is known at once.
    media(&lib.dir.path().join("media"), "in/again.mkv", 1);
    lib.scan();
    assert_eq!(lib.state(names[0].0), hash("tmdb:movie:603", ""));
    assert_eq!(lib.state("in/again.mkv"), hash("tmdb:movie:603", ""));
    assert_eq!(lib.work_of("in/again.mkv"), lib.work_of(names[0].0));
    // No work is left without files, and the items are there.
    let empty: i64 = lib
        .db()
        .query_row(
            "SELECT count(*) FROM works w
             WHERE NOT EXISTS (SELECT 1 FROM matches m WHERE m.work_id = w.id)",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(empty, 0);
    // What the dataset said is not a confirmation by this user.
    assert_eq!(lib.cat.export_hash_votes().unwrap().files, 0);
}

#[test]
fn the_user_wins_over_the_dataset() {
    let lib = confirmed();
    let hash = lib.hash(MOVIE);
    let before = lib.state(MOVIE);
    let report = lib.load(&[format!("r {hash} tmdb:movie:604 50")]);
    assert_eq!(report.matched, 0);
    lib.scan();
    assert_eq!(lib.state(MOVIE), before);
}

#[test]
fn a_work_with_files_of_two_ids_is_split() {
    let files = [
        ("Movies/Dune/Dune.mkv", 1),
        ("Movies/Dune/Dune.1984.mkv", 2),
        ("Shows/Avatar/Season 1/Avatar.S01E01.mkv", 3),
        ("Shows/Avatar/Season 1/Avatar.S01E02.mkv", 4),
        ("Shows/Avatar/Season 1/Avatar.S01E03.mkv", 5),
    ];
    let lib = Lib::new(&files);
    let hash = |i: usize| lib.hash(files[i].0);
    lib.load(&[
        format!("r {} tmdb:episode:246:1:1 3", hash(2)),
        format!("r {} tmdb:episode:82452:1:2 3", hash(3)),
    ]);
    let ids = |i: usize| lib.state(files[i].0).unwrap().1;
    assert_eq!(ids(2), "tmdb:tv:246");
    assert_eq!(ids(3), "tmdb:tv:82452");
    // The one nobody knows stays where its name put it, without an id.
    assert_eq!(ids(4), "");
}

#[test]
fn anime_is_known_by_anidb_numbers() {
    let files = [
        ("Anime/[Grp] Frieren - 07 [11223344].mkv", 1),
        ("in/x.mkv", 2),
    ];
    let lib = Lib::new(&files);
    lib.load(&[
        format!("r {} anidb:episode:17617:3 3", lib.hash(files[0].0)),
        format!("r {} anidb:episode:17617:4 3", lib.hash(files[1].0)),
    ]);
    for (f, n) in [(files[0].0, "3"), (files[1].0, "4")] {
        let (by, ids, eps) = lib.state(f).unwrap();
        assert_eq!((by.as_str(), ids.as_str()), ("hash_crowd", "anidb::17617"));
        assert_eq!(eps.split('x').nth(1), Some(n), "{eps}");
    }
}

#[test]
fn a_broken_dataset_changes_nothing() {
    let lib = confirmed();
    lib.load(&[format!("r {} tmdb:movie:603 3", lib.hash(MOVIE))]);
    assert_eq!(lib.cat.hash_dataset_len().unwrap(), 1);
    for text in [
        String::new(),
        "something else\n".to_owned(),
        format!("{HEADER}\nr oshash:zz:1 tmdb:movie:1 3\n"),
        format!("{HEADER}\nr oshash:8e245d9679d31e12:5 tmdb:movie:1\n"),
        format!("{HEADER}\nr oshash:8e245d9679d31e12:5 tmdb:movie:1 0\n"),
        format!("{HEADER}\nw short\n"),
        format!("{HEADER}\n{}\n", "r".repeat(10_000)),
    ] {
        assert!(
            lib.cat.import_hash_dataset(&mut text.as_bytes()).is_err(),
            "{:.60}",
            text
        );
        assert_eq!(lib.cat.hash_dataset_len().unwrap(), 1);
    }
    lib.cat.clear_hash_dataset().unwrap();
    assert_eq!(lib.cat.hash_dataset_len().unwrap(), 0);
}
