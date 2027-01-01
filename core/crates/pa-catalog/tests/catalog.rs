// SPDX-License-Identifier: MPL-2.0
//! End-to-end tests of the catalog on real folders: scan, recognition,
//! views, progress, Up Next, search, fixes and the v0 import.

use std::path::Path;

use pa_catalog::{Catalog, ItemKind, ItemRef, ScanPhase, ScanUpdate};
use pa_scanner::CancelToken;
use pa_vfs::host::join_relative;

/// Writes a fake media file with content unique to `seed`.
fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

fn library_folder(root: &Path) {
    media(root, "Movies/Dune (2021)/Dune.2021.2160p.WEB-DL.mkv", 1);
    media(root, "Movies/The Matrix 1999.mkv", 2);
    media(root, "Shows/Dark/Season 1/Dark.S01E01.Secrets.1080p.mkv", 3);
    media(root, "Shows/Dark/Season 1/Dark.S01E02.Lies.1080p.mkv", 4);
    media(
        root,
        "Shows/Dark/Season 2/Dark.S02E01.Beginnings.1080p.mkv",
        5,
    );
    media(root, "Music/Artist/Album/01 - Song.mp3", 6);
}

fn scan_all(cat: &Catalog) -> Vec<ScanUpdate> {
    let mut updates = Vec::new();
    cat.scan(None, &CancelToken::new(), &mut |u| updates.push(u))
        .unwrap();
    updates
}

fn setup() -> (tempfile::TempDir, Catalog) {
    let dir = tempfile::tempdir().unwrap();
    let media_root = dir.path().join("media");
    library_folder(&media_root);
    let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
    let src = cat
        .add_source(None, "local", "Media", media_root.to_str().unwrap(), None)
        .unwrap();
    assert!(src.uri.starts_with("file:///"));
    assert_eq!(src.local_root.as_deref(), Some(media_root.as_path()));
    (dir, cat)
}

#[test]
fn scan_builds_movies_shows_episodes_and_tracks() {
    let (_dir, cat) = setup();
    let updates = scan_all(&cat);
    let last = updates.last().unwrap();
    assert_eq!(last.phase, ScanPhase::Done);
    assert_eq!(last.files_found, 6);
    assert!(updates.iter().all(|u| u.error.is_none()), "{updates:?}");

    let movies = cat.movies().unwrap();
    let titles: Vec<_> = movies.iter().map(|m| (m.title.as_str(), m.year)).collect();
    assert_eq!(
        titles,
        vec![("Dune", Some(2021)), ("The Matrix", Some(1999))]
    );
    let root = cat.sources().unwrap()[0].local_root.clone().unwrap();
    assert_eq!(
        movies[0].local_path.as_deref(),
        Some(
            join_relative(&root, "Movies/Dune (2021)/Dune.2021.2160p.WEB-DL.mkv")
                .to_str()
                .unwrap()
        )
    );
    assert_eq!(
        movies[0].rel_path,
        "Movies/Dune (2021)/Dune.2021.2160p.WEB-DL.mkv"
    );

    let shows = cat.shows().unwrap();
    assert_eq!(shows.len(), 1);
    assert_eq!(shows[0].title, "Dark");
    assert_eq!(shows[0].rel_path, "Shows/Dark");
    let eps = cat.episodes(shows[0].id).unwrap();
    let numbers: Vec<_> = eps.iter().map(|e| (e.season, e.episode)).collect();
    assert_eq!(
        numbers,
        vec![(Some(1), Some(1)), (Some(1), Some(2)), (Some(2), Some(1))]
    );
    assert_eq!(eps[0].show_id, Some(shows[0].id));
    assert_eq!(eps[1].title, "Lies");

    let tracks = cat.tracks().unwrap();
    assert_eq!(tracks.len(), 1);
    assert_eq!(tracks[0].kind, ItemKind::Track);

    // A rescan without changes adds nothing.
    scan_all(&cat);
    assert_eq!(cat.movies().unwrap().len(), 2);
    assert_eq!(cat.episodes(shows[0].id).unwrap().len(), 3);

    let recent = cat.recently_added(ItemKind::Show, 10).unwrap();
    assert_eq!(recent.len(), 1);
    assert_eq!(cat.item(movies[1].id).unwrap().unwrap().title, "The Matrix");
}

#[test]
fn progress_continue_watching_and_up_next() {
    let (_dir, cat) = setup();
    scan_all(&cat);
    let dune = cat.movies().unwrap()[0].id;
    let show = cat.shows().unwrap()[0].id;
    let eps = cat.episodes(show).unwrap();

    assert!(
        cat.save_progress(dune, 600_000, 9_000_000, 1_000, false)
            .unwrap()
    );
    let p = cat.progress(dune).unwrap().unwrap();
    assert_eq!(
        (p.position_ms, p.duration_ms, p.watched),
        (600_000, 9_000_000, false)
    );

    // Finish S01E01: Up Next offers S01E02.
    assert!(
        cat.save_progress(eps[0].id, 2_990_000, 3_000_000, 2_000, false)
            .unwrap()
    );
    assert!(cat.progress(eps[0].id).unwrap().unwrap().watched);

    let row = cat.continue_watching(50).unwrap();
    let ids: Vec<_> = row.iter().map(|c| (c.item.id, c.up_next)).collect();
    assert_eq!(ids, vec![(eps[1].id, true), (dune, false)]);
    // The duration seen by the player fills the item.
    assert_eq!(
        cat.item(dune).unwrap().unwrap().duration_ms,
        Some(9_000_000)
    );
    // Shows have no progress of their own.
    assert!(!cat.save_progress(show, 1, 2, 3, false).unwrap());
}

#[test]
fn mark_unwatched_clears_watched_and_position() {
    let (_dir, cat) = setup();
    scan_all(&cat);
    let dune = cat.movies().unwrap()[0].id;
    let show = cat.shows().unwrap()[0].id;
    let eps = cat.episodes(show).unwrap();

    // Nothing stored yet: nothing to clear.
    assert!(!cat.mark_unwatched(dune, 500).unwrap());

    assert!(cat.save_progress(dune, 0, 9_000_000, 1_000, true).unwrap());
    assert!(cat.progress(dune).unwrap().unwrap().watched);
    assert!(cat.mark_unwatched(dune, 2_000).unwrap());
    let p = cat.progress(dune).unwrap().unwrap();
    assert_eq!((p.position_ms, p.watched), (0, false));
    // Already clear.
    assert!(!cat.mark_unwatched(dune, 3_000).unwrap());

    // A finished episode leaves Up Next once it is unwatched.
    cat.save_progress(eps[0].id, 2_990_000, 3_000_000, 4_000, false)
        .unwrap();
    assert!(cat.progress(eps[0].id).unwrap().unwrap().watched);
    assert!(cat.mark_unwatched(eps[0].id, 5_000).unwrap());
    assert!(!cat.progress(eps[0].id).unwrap().unwrap().watched);
    assert!(
        cat.continue_watching(50)
            .unwrap()
            .iter()
            .all(|c| c.item.id != eps[1].id)
    );
    // Shows have no progress of their own.
    assert!(!cat.mark_unwatched(show, 6_000).unwrap());
}

#[test]
fn search_and_fix_match() {
    let (_dir, cat) = setup();
    scan_all(&cat);
    let hits = cat.search("matrix", 10).unwrap();
    assert_eq!(hits[0].title, "The Matrix");
    let show = cat.shows().unwrap()[0].id;
    let ep = cat.episodes(show).unwrap()[0].id;

    cat.fix_match(ep, Some("Тьма"), Some(2017), Some(70523))
        .unwrap();
    let fixed = cat.item(show).unwrap().unwrap();
    assert_eq!(
        (fixed.title.as_str(), fixed.year, fixed.tmdb_id),
        ("Тьма", Some(2017), Some(70523))
    );
    assert_eq!(cat.search("Тьма", 10).unwrap()[0].id, show);

    // New files named the old way join the renamed show.
    let root = cat.sources().unwrap()[0].local_root.clone().unwrap();
    media(
        &root,
        "Shows/Dark/Season 2/Dark.S02E02.Lost.and.Found.mkv",
        9,
    );
    scan_all(&cat);
    assert_eq!(cat.shows().unwrap().len(), 1);
    assert_eq!(cat.episodes(show).unwrap().len(), 4);
}

#[test]
fn remove_source_drops_its_catalog() {
    let (_dir, cat) = setup();
    scan_all(&cat);
    let src = cat.sources().unwrap()[0].id;
    cat.remove_source(src).unwrap();
    assert!(cat.sources().unwrap().is_empty());
    assert!(cat.movies().unwrap().is_empty());
    assert!(cat.shows().unwrap().is_empty());
    assert!(cat.tracks().unwrap().is_empty());
    assert!(cat.search("dune", 10).unwrap().is_empty());
}

/// BUG-411: a scan, a sync or the server write to the library at the same
/// time: removing a source waits for its turn instead of failing at once.
#[test]
fn remove_source_waits_for_other_writers() {
    use std::sync::atomic::{AtomicBool, Ordering};
    let (dir, cat) = setup();
    let db = dir.path().join("db/library.db");
    let stop = AtomicBool::new(false);
    let failed = std::thread::scope(|s| {
        for _ in 0..3 {
            s.spawn(|| {
                let c = pa_library::open(&db).unwrap();
                while !stop.load(Ordering::Relaxed) {
                    let _ = c.execute("UPDATE profiles SET name = name", []);
                }
            });
        }
        let mut failed = Vec::new();
        for i in 0..100 {
            let root = dir.path().join(format!("extra{i}"));
            std::fs::create_dir_all(&root).unwrap();
            let r = cat
                .add_source(None, "local", "Extra", &root.to_string_lossy(), None)
                .and_then(|src| cat.remove_source(src.id));
            if let Err(e) = r {
                failed.push(format!("{i}: {e}"));
            }
        }
        stop.store(true, Ordering::Relaxed);
        failed
    });
    assert!(failed.is_empty(), "{failed:?}");
    assert_eq!(cat.sources().unwrap().len(), 1);
}

#[test]
fn offline_source_keeps_items() {
    let (dir, cat) = setup();
    scan_all(&cat);
    std::fs::rename(dir.path().join("media"), dir.path().join("away")).unwrap();
    let updates = scan_all(&cat);
    assert!(updates.iter().any(|u| u.error.is_some()));
    assert_eq!(cat.movies().unwrap().len(), 2);
}

/// `(started, finished, last_error)` of the only source (NET-011 status).
fn scan_status(dir: &Path) -> (Option<i64>, Option<i64>, Option<String>) {
    let conn = pa_library::open(dir.join("db/library.db")).unwrap();
    conn.query_row(
        "SELECT last_scan_started_at_ms, last_scan_finished_at_ms, last_error FROM sources",
        [],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )
    .unwrap()
}

#[test]
fn scan_records_its_times_and_fatal_error_in_the_source_status() {
    let (dir, cat) = setup();
    assert_eq!(scan_status(dir.path()), (None, None, None));
    scan_all(&cat);
    let (started, finished, error) = scan_status(dir.path());
    assert!(started.is_some());
    assert!(finished >= started, "{started:?} {finished:?}");
    assert_eq!(error, None);

    std::fs::rename(dir.path().join("media"), dir.path().join("away")).unwrap();
    scan_all(&cat);
    let (_, finished, error) = scan_status(dir.path());
    assert!(finished.is_some());
    assert!(
        error.as_deref().unwrap().starts_with("folder not found: "),
        "{error:?}"
    );
}

#[test]
fn item_ids_are_strings_of_their_rows() {
    let (_dir, cat) = setup();
    scan_all(&cat);
    let id = cat.movies().unwrap()[0].id;
    assert!(matches!(id, ItemRef::Movie(_)));
    assert_eq!(id.to_string().parse::<ItemRef>().unwrap(), id);
}

// --- v0 import ---------------------------------------------------------------

const V0_SCHEMA: &str = "
CREATE TABLE sources (id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, path TEXT NOT NULL,
  username TEXT, position INTEGER NOT NULL DEFAULT 0);
CREATE TABLE items (id TEXT PRIMARY KEY, kind TEXT NOT NULL, source_id TEXT, title TEXT NOT NULL,
  original_title TEXT, year INTEGER, overview TEXT, poster_url TEXT, backdrop_url TEXT, show_id TEXT,
  season INTEGER, episode INTEGER, episode_end INTEGER, artist TEXT, album TEXT, track_number INTEGER,
  file_path TEXT NOT NULL, file_size INTEGER, file_mtime INTEGER, duration_ms INTEGER,
  match_confidence REAL, parsed_title TEXT, parsed_alt_title TEXT, parsed_year INTEGER,
  local_poster TEXT, tmdb_id INTEGER, meta_fetched_at INTEGER, locked INTEGER NOT NULL DEFAULT 0,
  added_at INTEGER NOT NULL, seen_scan INTEGER);
CREATE TABLE progress (item_id TEXT PRIMARY KEY, position_ms INTEGER NOT NULL,
  duration_ms INTEGER NOT NULL, updated_at INTEGER NOT NULL, watched INTEGER NOT NULL DEFAULT 0);
CREATE TABLE tmdb_cache (key TEXT PRIMARY KEY, body TEXT NOT NULL, fetched_at INTEGER NOT NULL);
CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT);
PRAGMA user_version = 1;
";

fn v0_fixture(dir: &Path, media_root: &Path) -> std::path::PathBuf {
    let path = dir.join("kinolune.db");
    let db = pa_library::rusqlite::Connection::open(&path).unwrap();
    db.execute_batch(V0_SCHEMA).unwrap();
    let root = media_root.to_str().unwrap();
    db.execute(
        "INSERT INTO sources VALUES ('src_1', 'localFolder', 'Media', ?1, NULL, 1),
                                    ('src_2', 'smb', 'NAS', 'smb://nas/video', 'me', 2)",
        [root],
    )
    .unwrap();
    let f = |rel: &str| format!("{root}/{rel}");
    let dune = f("Movies/Dune (2021)/Dune.2021.2160p.WEB-DL.mkv");
    let matrix = f("Movies/The Matrix 1999.mkv");
    let e1 = f("Shows/Dark/Season 1/Dark.S01E01.Secrets.1080p.mkv");
    let e2 = f("Shows/Dark/Season 1/Dark.S01E02.Lies.1080p.mkv");
    db.execute_batch(&format!(
        "INSERT INTO items (id, kind, source_id, title, year, file_path, file_size, tmdb_id, locked, added_at)
         VALUES ('vdune', 'movie', 'src_1', 'Dune', 2021, '{dune}', 150000, 438631, 0, 10),
                ('vmatrix', 'movie', 'src_1', 'Матрица', 1999, '{matrix}', 150000, NULL, 1, 11),
                ('show:dark', 'show', 'src_1', 'Dark', 2017, '{root}/Shows/Dark', NULL, 70523, 0, 12),
                ('ve1', 'episode', 'src_1', 'Secrets', NULL, '{e1}', 150000, NULL, 0, 13),
                ('ve2', 'episode', 'src_1', 'Lies', NULL, '{e2}', 150000, NULL, 0, 14),
                ('vsmb', 'movie', 'src_2', 'Far Away', NULL, '/run/user/1/gvfs/x.mkv', 1, NULL, 0, 15);
         UPDATE items SET show_id = 'show:dark', season = 1, episode = 1 WHERE id = 've1';
         UPDATE items SET show_id = 'show:dark', season = 1, episode = 2 WHERE id = 've2';
         INSERT INTO progress VALUES ('vdune', 1000000, 9000000, 100, 0),
                                     ('vmatrix', 3000000, 8000000, 200, 0),
                                     ('ve1', 2900000, 3000000, 300, 1),
                                     ('vsmb', 10, 100, 400, 0);"
    ))
    .unwrap();
    path
}

#[test]
fn v0_import_moves_items_and_progress_once() {
    let dir = tempfile::tempdir().unwrap();
    let media_root = dir.path().join("media");
    library_folder(&media_root);
    let v0 = v0_fixture(dir.path(), &media_root);
    assert!(pa_catalog::is_legacy_v0(&v0).unwrap());
    assert!(
        Catalog::open(&v0).is_err(),
        "v0 file must not be migrated in place"
    );

    let cat = Catalog::open(dir.path().join("kinolune-core.db")).unwrap();
    let report = cat.import_v0(&v0).unwrap();
    assert_eq!(report.sources, 2);
    assert_eq!(report.files, 4);
    assert_eq!(report.matched, 4);
    assert_eq!(report.progress, 3);
    assert_eq!(report.progress_skipped, 1);
    assert_eq!(report.items_skipped, 1);

    let movies = cat.movies().unwrap();
    let titles: Vec<_> = movies
        .iter()
        .map(|m| (m.title.as_str(), m.tmdb_id))
        .collect();
    assert_eq!(titles, vec![("Dune", Some(438631)), ("Матрица", None)]);
    let show = cat.shows().unwrap();
    assert_eq!(
        (show[0].title.as_str(), show[0].tmdb_id),
        ("Dark", Some(70523))
    );
    let eps = cat.episodes(show[0].id).unwrap();
    assert_eq!(eps.len(), 2);

    // Progress of recognized items is under TMDB keys, others under file keys.
    let dune = cat.progress(movies[0].id).unwrap().unwrap();
    assert_eq!(dune.position_ms, 1_000_000);
    let matrix = cat.progress(movies[1].id).unwrap().unwrap();
    assert_eq!(matrix.position_ms, 3_000_000);
    assert!(cat.progress(eps[0].id).unwrap().unwrap().watched);
    let row = cat.continue_watching(50).unwrap();
    let ids: Vec<_> = row.iter().map(|c| c.item.id).collect();
    assert_eq!(ids, vec![eps[1].id, movies[1].id, movies[0].id]);

    // A second import changes nothing; the v0 file is untouched.
    let again = cat.import_v0(&v0).unwrap();
    assert_eq!((again.matched, again.progress), (0, 0));
    assert_eq!(cat.movies().unwrap().len(), 2);
    assert_eq!(cat.episodes(show[0].id).unwrap().len(), 2);
    assert!(pa_catalog::is_legacy_v0(&v0).unwrap());

    // The next scan keeps the imported matches (a locked one too).
    scan_all(&cat);
    let titles: Vec<_> = cat.movies().unwrap().into_iter().map(|m| m.title).collect();
    assert_eq!(titles, vec!["Dune", "Матрица"]);
    assert_eq!(cat.episodes(show[0].id).unwrap().len(), 3);
}

#[cfg(unix)]
fn count(db: &Path, sql: &str) -> i64 {
    pa_library::rusqlite::Connection::open(db)
        .unwrap()
        .query_row(sql, [], |r| r.get(0))
        .unwrap()
}

// GVfs exists on Linux only, and its folder names have a `:`.
#[cfg(unix)]
#[test]
fn v0_import_places_smb_items_and_keeps_waiting_progress() {
    let dir = tempfile::tempdir().unwrap();
    let media_root = dir.path().join("media");
    library_folder(&media_root);
    // The GVfs mount of smb://nas/video through which v0 read the share.
    let mount = dir
        .path()
        .join("gvfs/smb-share:server=nas,share=video,user=me");
    media(&mount, "Films/Heat (1995)/Heat.1995.mkv", 7);
    media(&mount, "Films/Home Video.mkv", 8);
    let v0 = v0_fixture(dir.path(), &media_root);
    {
        let db = pa_library::rusqlite::Connection::open(&v0).unwrap();
        let root = media_root.to_str().unwrap();
        let m = mount.to_str().unwrap();
        db.execute_batch(&format!(
            "INSERT INTO sources VALUES ('src_3', 'smb', 'Films', 'smb://me@NAS/video/Films', NULL, 3);
             INSERT INTO items (id, kind, source_id, title, year, file_path, file_size, tmdb_id,
                                locked, added_at)
             VALUES ('vheat', 'movie', 'src_3', 'Heat', 1995, '{m}/Films/Heat (1995)/Heat.1995.mkv',
                     150000, 949, 0, 20),
                    ('vhome', 'movie', 'src_3', 'Home Video', NULL, '{m}/Films/Home Video.mkv',
                     150000, NULL, 0, 21),
                    ('vlate', 'movie', 'src_1', 'Late Show', NULL, '{root}/Movies/Late Show.mkv',
                     150000, NULL, 0, 22),
                    ('vgone', 'movie', 'src_3', 'Gone', NULL, '/mnt/elsewhere/Gone.mkv', 1, 603, 0, 23);
             INSERT INTO progress VALUES ('vheat', 500000, 6000000, 500, 0),
                                         ('vhome', 600000, 7000000, 600, 0),
                                         ('vlate', 700000, 8000000, 700, 0),
                                         ('vgone', 800000, 9000000, 800, 1);"
        ))
        .unwrap();
    }

    let core = dir.path().join("kinolune-core.db");
    let cat = Catalog::open(&core).unwrap();
    let report = cat.import_v0(&v0).unwrap();
    assert_eq!(report.sources, 3);
    assert_eq!(report.files, 7);
    assert_eq!(report.matched, 7);
    // Dune, Матрица, Dark 1, Heat (TMDB), Home Video (hashed through the
    // mount), Gone (TMDB, no file).
    assert_eq!(report.progress, 6);
    assert_eq!(report.progress_pending, 1, "Late Show is not on disk yet");
    assert_eq!(report.progress_skipped, 1);
    assert_eq!(report.items_skipped, 2);

    // The share address loses the user name; files are relative to it.
    let smb = cat
        .sources()
        .unwrap()
        .into_iter()
        .find(|s| s.name == "Films")
        .unwrap();
    assert_eq!(
        (smb.kind.as_str(), smb.uri.as_str(), smb.username.as_deref()),
        ("smb", "smb://NAS/video/Films", Some("me"))
    );
    // The app moves passwords it kept under v0 source ids with this.
    assert_eq!(report.v0_sources.len(), 3);
    assert!(report.v0_sources.contains(&("src_3".to_owned(), smb.id)));
    let paths_sql = format!(
        "SELECT group_concat(path, '|') FROM (SELECT path FROM files WHERE source_id = {} ORDER BY path)",
        smb.id
    );
    let paths: String = pa_library::rusqlite::Connection::open(&core)
        .unwrap()
        .query_row(&paths_sql, [], |r| r.get(0))
        .unwrap();
    assert_eq!(paths, "/Heat (1995)/Heat.1995.mkv|/Home Video.mkv");

    let movie = |title: &str| {
        cat.movies()
            .unwrap()
            .into_iter()
            .find(|m| m.title == title)
            .unwrap_or_else(|| panic!("{title} not in the library"))
    };
    let heat = movie("Heat");
    assert_eq!(heat.tmdb_id, Some(949));
    assert_eq!(cat.progress(heat.id).unwrap().unwrap().position_ms, 500_000);
    let home = movie("Home Video");
    assert_eq!(cat.progress(home.id).unwrap().unwrap().position_ms, 600_000);
    let late = movie("Late Show");
    assert!(cat.progress(late.id).unwrap().is_none());
    assert_eq!(
        count(
            &core,
            "SELECT watched FROM progress WHERE media_key = 'tmdb:movie:603'"
        ),
        1
    );

    // A second run duplicates nothing, the waiting row included.
    let totals = |db: &Path| {
        [
            "SELECT count(*) FROM sources",
            "SELECT count(*) FROM files",
            "SELECT count(*) FROM works",
            "SELECT count(*) FROM episodes",
            "SELECT count(*) FROM matches",
            "SELECT count(*) FROM progress",
            "SELECT count(*) FROM import_v0_progress",
        ]
        .map(|sql| count(db, sql))
    };
    let before = totals(&core);
    let again = cat.import_v0(&v0).unwrap();
    assert_eq!(
        (again.matched, again.progress, again.progress_pending),
        (0, 0, 0)
    );
    assert_eq!(totals(&core), before);

    // The scan that fingerprints the file moves the waiting progress.
    media(&media_root, "Movies/Late Show.mkv", 9);
    scan_all(&cat);
    let late = movie("Late Show");
    let p = cat.progress(late.id).unwrap().unwrap();
    assert_eq!((p.position_ms, p.updated_at_ms), (700_000, 700));
    assert_eq!(count(&core, "SELECT count(*) FROM import_v0_progress"), 0);
}

#[test]
fn folder_groups_shape_recognition() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, "Movies/Heat (1995)/Heat (1995).mkv", 1);
    std::fs::write(
        root.join("Movies/Heat (1995)/movie.nfo"),
        r#"<movie><title>Heat</title><uniqueid type="tmdb">949</uniqueid></movie>"#,
    )
    .unwrap();
    media(&root, "Movies/Alien (1979)/Alien.1979.DVDRip.CD1.avi", 2);
    media(&root, "Movies/Alien (1979)/Alien.1979.DVDRip.CD2.avi", 3);
    media(&root, "Anime/Frieren/[Grp] Sousou no Frieren - 01.mkv", 4);
    media(&root, "Anime/Frieren/[Grp] Sousou no Frieren - 02.mkv", 5);
    media(&root, "Anime/Frieren/[Grp] Sousou no Frieren - NCOP.mkv", 6);
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    scan_all(&cat);

    let movies = cat.movies().unwrap();
    let mut titles: Vec<_> = movies.iter().map(|m| m.title.as_str()).collect();
    titles.sort_unstable();
    assert_eq!(titles, ["Alien", "Heat"], "parts are one item");
    let heat = movies.iter().find(|m| m.title == "Heat").unwrap();
    assert_eq!(heat.tmdb_id, Some(949), "the NFO id is attached");
    let alien = movies.iter().find(|m| m.title == "Alien").unwrap();
    assert!(alien.rel_path.ends_with("CD1.avi"), "{}", alien.rel_path);

    let shows = cat.shows().unwrap();
    assert_eq!(shows.len(), 1, "the NCOP is not a show of its own");
    let episodes = cat.episodes(shows[0].id).unwrap();
    assert_eq!(episodes.len(), 2, "the NCOP is not an episode");
    assert!(
        episodes.iter().all(|e| !e.rel_path.contains("NCOP")),
        "{episodes:?}"
    );

    let conn = pa_library::rusqlite::Connection::open(dir.path().join("library.db")).unwrap();
    let decided: Vec<(String, String)> = conn
        .prepare(
            "SELECT f.path, m.decided_by FROM matches m JOIN files f ON f.id = m.file_id
             ORDER BY f.path",
        )
        .unwrap()
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    let by = |suffix: &str| {
        decided
            .iter()
            .find(|(p, _)| p.ends_with(suffix))
            .map(|(_, d)| d.as_str())
    };
    assert_eq!(by("Heat (1995).mkv"), Some("nfo"));
    assert_eq!(by("CD2.avi"), Some("rule"));
    // The NCOP is matched to the show's work, without episodes.
    assert_eq!(by("NCOP.mkv"), Some("rule"));
    let works: i64 = conn
        .query_row("SELECT count(*) FROM works", [], |r| r.get(0))
        .unwrap();
    assert_eq!(works, 3);
}

#[test]
fn items_carry_local_posters_from_folder_groups() {
    // LIB-019: posters next to the files come from the LIB-007 groups, as
    // paths relative to the source root, so the app can serve them for
    // network sources through the stream proxy.
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    library_folder(&root);
    let image = |rel: &str| {
        let path = root.join(rel);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, b"\x89PNG\r\n\x1a\n").unwrap();
    };
    image("Movies/Dune (2021)/poster.jpg");
    image("Movies/Dune (2021)/fanart.jpg");
    // Loose movies at one level: only art named after the file counts.
    image("Movies/The Matrix 1999-poster.jpg");
    media(&root, "Movies/Heat 1995.mkv", 7);
    image("Movies/folder.jpg");
    image("Shows/Dark/poster.jpg");
    image("Shows/Dark/season01-poster.jpg");
    image("Music/Artist/Album/cover.jpg");

    let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    scan_all(&cat);

    let movies = cat.movies().unwrap();
    let poster = |title: &str| {
        movies
            .iter()
            .find(|m| m.title == title)
            .unwrap_or_else(|| panic!("{title} in {movies:?}"))
            .local_poster
            .clone()
    };
    assert_eq!(
        poster("Dune").as_deref(),
        Some("Movies/Dune (2021)/poster.jpg")
    );
    assert_eq!(
        poster("The Matrix").as_deref(),
        Some("Movies/The Matrix 1999-poster.jpg")
    );
    assert_eq!(poster("Heat"), None, "a generic image of a loose folder");

    let shows = cat.shows().unwrap();
    assert_eq!(
        shows[0].local_poster.as_deref(),
        Some("Shows/Dark/poster.jpg"),
        "{shows:?}"
    );
    let eps = cat.episodes(shows[0].id).unwrap();
    assert!(
        eps.iter()
            .all(|e| e.local_poster.as_deref() == Some("Shows/Dark/poster.jpg")),
        "{eps:?}"
    );
    // The same for every query path (item, works_by_ids).
    assert_eq!(
        cat.item(shows[0].id).unwrap().unwrap().local_poster,
        shows[0].local_poster
    );

    let tracks = cat.tracks().unwrap();
    assert_eq!(
        tracks[0].local_poster.as_deref(),
        Some("Music/Artist/Album/cover.jpg")
    );
}

/// A FLAC of one second of nothing with `picture` inside.
fn song_with_cover(path: &Path, picture: &[u8]) {
    let block = |kind: u8, last: bool, body: &[u8]| {
        let mut b = vec![kind | if last { 0x80 } else { 0 }];
        b.extend_from_slice(&u32::try_from(body.len()).unwrap().to_be_bytes()[1..]);
        b.extend_from_slice(body);
        b
    };
    let mut info = vec![0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0];
    // 44.1 kHz, stereo, 16 bit, 44100 samples.
    info.extend_from_slice(&((44_100u64 << 44 | 1 << 41 | 15 << 36 | 44_100).to_be_bytes()));
    info.extend_from_slice(&[0; 16]);
    let mut art = Vec::new();
    art.extend_from_slice(&3u32.to_be_bytes());
    art.extend_from_slice(&9u32.to_be_bytes());
    art.extend_from_slice(b"image/png");
    art.extend_from_slice(&[0; 20]);
    art.extend_from_slice(&u32::try_from(picture.len()).unwrap().to_be_bytes());
    art.extend_from_slice(picture);
    let mut file = b"fLaC".to_vec();
    file.extend(block(0, false, &info));
    file.extend(block(6, true, &art));
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, file).unwrap();
}

#[test]
fn a_cover_inside_a_song_is_the_cover() {
    // BUG-766: nobody asked for the pictures inside the songs.
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    let picture = [b"\x89PNG\r\n\x1a\n".as_slice(), &[7; 5000]].concat();
    song_with_cover(&root.join("Music/Artist/Inside/01 - One.flac"), &picture);
    song_with_cover(&root.join("Music/Artist/Beside/01 - Two.flac"), &picture);
    std::fs::write(root.join("Music/Artist/Beside/cover.jpg"), b"beside").unwrap();
    media(&root, "Music/Artist/Bare/01 - Three.mp3", 6);
    let cat = std::sync::Arc::new(Catalog::open(dir.path().join("db/library.db")).unwrap());
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    scan_all(&cat);

    let tracks = cat.tracks().unwrap();
    let cover = |album: &str| {
        tracks
            .iter()
            .find(|t| t.rel_path.contains(album))
            .unwrap_or_else(|| panic!("{album} in {tracks:?}"))
            .local_poster
            .clone()
    };
    let inside = cover("Inside").unwrap();
    assert_eq!(inside, "Music/Artist/Inside/01 - One.flac/!cover");
    assert_eq!(
        pa_catalog::embedded_cover_of(&inside),
        Some("Music/Artist/Inside/01 - One.flac")
    );
    assert_eq!(
        cover("Beside").as_deref(),
        Some("Music/Artist/Beside/cover.jpg"),
        "the file beside the songs first"
    );
    assert_eq!(cover("Bare"), None);

    // A cover put there later changes no song, and is found all the same.
    std::fs::write(root.join("Music/Artist/Bare/folder.jpg"), b"later").unwrap();
    scan_all(&cat);
    let bare = cat.tracks().unwrap();
    let bare = bare.iter().find(|t| t.rel_path.contains("Bare")).unwrap();
    assert_eq!(
        bare.local_poster.as_deref(),
        Some("Music/Artist/Bare/folder.jpg")
    );

    let opener = pa_catalog::SourceOpener::new(std::sync::Arc::clone(&cat));
    let source = cat.sources().unwrap()[0].id;
    let path = |rel: &str| pa_vfs::VfsPath::parse(rel).unwrap();
    let file = opener.open_file(source, &path(&inside)).unwrap();
    let mut read = vec![0; usize::try_from(file.size()).unwrap()];
    file.read_exact_at(0, &mut read).unwrap();
    assert_eq!(read, picture);
    assert_eq!(file.read_at(file.size(), &mut [0; 4]).unwrap(), 0);
    let none = opener.open_file(source, &path("Music/Artist/Bare/01 - Three.mp3/!cover"));
    assert_eq!(none.unwrap_err().kind(), pa_vfs::ErrorKind::NotFound);
}

/// SRV-034: an NFO that comes later, or changes, corrects what the name was
/// taken for; what the user said stays, and an NFO that did not change says
/// nothing new.
#[test]
fn a_later_nfo_corrects_the_guess() {
    let (dir, cat) = setup();
    let root = dir.path().join("media");
    let nfo = |rel: &str, tag: &str, id: i64| {
        std::fs::write(
            root.join(rel),
            format!("<{tag}><uniqueid type=\"tmdb\" default=\"true\">{id}</uniqueid></{tag}>"),
        )
        .unwrap();
    };
    let film = "Movies/Dune (2021)/movie.nfo";
    let dune = || {
        let movies = cat.movies().unwrap();
        assert_eq!(movies.len(), 2, "{movies:?}");
        movies
            .into_iter()
            .find(|m| m.rel_path.contains("Dune"))
            .unwrap()
    };
    scan_all(&cat);
    assert_eq!(dune().tmdb_id, None);

    nfo(film, "movie", 438_631);
    nfo("Shows/Dark/tvshow.nfo", "tvshow", 70_523);
    scan_all(&cat);
    assert_eq!(dune().tmdb_id, Some(438_631));
    let shows = cat.shows().unwrap();
    assert_eq!(shows.len(), 1, "{shows:?}");
    assert_eq!(shows[0].tmdb_id, Some(70_523));

    nfo(film, "movie", 841);
    let source = cat.sources().unwrap()[0].id;
    let folder = pa_vfs::VfsPath::parse("/Movies/Dune (2021)").unwrap();
    cat.rescan_folders(source, &[folder], &CancelToken::new())
        .unwrap();
    assert_eq!(
        dune().tmdb_id,
        Some(841),
        "a rescan of the folder is enough"
    );

    cat.fix_match(dune().id, Some("Dune"), Some(2021), Some(7))
        .unwrap();
    nfo(film, "movie", 8);
    scan_all(&cat);
    assert_eq!(dune().tmdb_id, Some(7), "the user decides");
}
