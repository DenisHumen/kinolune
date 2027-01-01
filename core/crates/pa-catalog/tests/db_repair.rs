// SPDX-License-Identifier: MPL-2.0
//! BUG-076: a damaged library database is noticed on open and rebuilt from
//! what is readable. Here the B-tree of `file_content_kinds` is broken (as
//! on the owner's machine): every scan used to fail with "database disk
//! image is malformed", so files deleted from disk stayed in the library.
//! After the repair the damaged file is kept aside, the profiles and
//! sources are there, the scan works and marks the deleted file missing.

use std::io::{Seek, SeekFrom, Write};
use std::path::Path;

use pa_catalog::{Catalog, ProfileSettings};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..120_000u32)
        .map(|i| (i as u8).wrapping_mul(41).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

fn scan_errors(cat: &Catalog) -> Vec<String> {
    let mut errors = Vec::new();
    cat.scan(None, &CancelToken::new(), &mut |u| {
        if let Some(e) = u.error {
            errors.push(e);
        }
    })
    .unwrap();
    errors
}

fn count(db: &Path, sql: &str) -> i64 {
    Connection::open(db)
        .unwrap()
        .query_row(sql, [], |r| r.get(0))
        .unwrap()
}

/// Breaks the root page of `table`: its page type byte becomes invalid.
fn break_table(db: &Path, table: &str) {
    let (page_size, root): (i64, i64) = {
        let conn = Connection::open(db).unwrap();
        conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
            .unwrap();
        conn.pragma_update(None, "journal_mode", "DELETE").unwrap();
        (
            conn.query_row("PRAGMA page_size", [], |r| r.get(0))
                .unwrap(),
            conn.query_row(
                "SELECT rootpage FROM sqlite_schema WHERE name = ?1",
                [table],
                |r| r.get(0),
            )
            .unwrap(),
        )
    };
    let mut f = std::fs::OpenOptions::new().write(true).open(db).unwrap();
    f.seek(SeekFrom::Start(((root - 1) * page_size) as u64))
        .unwrap();
    f.write_all(&[0x42, 0xff, 0xff, 0xff]).unwrap();
    f.sync_all().unwrap();
}

#[test]
fn a_damaged_database_is_rebuilt_and_the_scan_works_again() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for (i, name) in ["Alpha (2001)", "Beta (2002)", "Gamma (2003)"]
        .iter()
        .enumerate()
    {
        media(&root, &format!("Movies/{name}/{name}.mkv"), i as u8);
    }
    let db = dir.path().join("library.db");
    {
        let cat = Catalog::open(&db).unwrap();
        cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
            .unwrap();
        cat.create_profile(
            &ProfileSettings {
                name: "Sam".into(),
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
        assert!(scan_errors(&cat).is_empty());
    }
    assert_eq!(count(&db, "SELECT count(*) FROM file_content_kinds"), 3);

    break_table(&db, "file_content_kinds");
    {
        let conn = Connection::open(&db).unwrap();
        assert!(
            !pa_library::quick_check(&conn).is_empty(),
            "the damage is visible to quick_check"
        );
    }
    std::fs::remove_file(root.join("Movies/Beta (2002)/Beta (2002).mkv")).unwrap();

    let cat = Catalog::open(&db).unwrap();
    let kept: Vec<_> = std::fs::read_dir(dir.path())
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .filter(|n| {
            n.starts_with("library.db.corrupt-") && !n.ends_with("-wal") && !n.ends_with("-shm")
        })
        .collect();
    assert_eq!(kept.len(), 1, "the damaged file is kept: {kept:?}");
    {
        let conn = Connection::open(&db).unwrap();
        assert!(
            pa_library::quick_check(&conn).is_empty(),
            "the new file is healthy"
        );
    }
    let names: Vec<String> = cat
        .profiles()
        .unwrap()
        .into_iter()
        .map(|p| p.name)
        .collect();
    assert!(
        names.iter().any(|n| n == "Sam"),
        "profiles came over: {names:?}"
    );
    assert_eq!(
        count(&db, "SELECT count(*) FROM sources"),
        1,
        "the source came over"
    );
    assert_eq!(
        count(&db, "SELECT count(*) FROM files"),
        3,
        "the files came over"
    );

    assert!(scan_errors(&cat).is_empty(), "the scan works again");
    assert_eq!(
        count(
            &db,
            "SELECT count(*) FROM files WHERE missing_since_ms IS NOT NULL"
        ),
        1,
        "the file deleted from disk is marked missing"
    );
    assert_eq!(
        count(
            &db,
            "SELECT count(*) FROM file_content_kinds k JOIN files f ON f.id = k.file_id
             WHERE f.missing_since_ms IS NULL"
        ),
        2,
        "the scan recomputed the lost content kinds of the files on disk"
    );
}

#[test]
fn a_healthy_database_is_opened_as_is() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    drop(Catalog::open(&db).unwrap());
    drop(Catalog::open(&db).unwrap());
    let names: Vec<String> = std::fs::read_dir(dir.path())
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert!(
        names
            .iter()
            .all(|n| !n.contains(".corrupt-") && !n.contains(".pre-migration")),
        "{names:?}"
    );
}

#[test]
fn a_copy_is_made_before_migrations() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let previous = pa_library::MIGRATIONS
        .iter()
        .map(|m| m.version)
        .filter(|v| *v < pa_library::latest_version())
        .max()
        .unwrap();
    {
        let mut conn = Connection::open(&db).unwrap();
        pa_library::configure(&mut conn).unwrap();
        pa_library::migrate_until(&mut conn, Some(previous)).unwrap();
    }
    drop(Catalog::open(&db).unwrap());
    let backup = pa_library::backups::list(&db)
        .into_iter()
        .find(|c| c.kind == pa_library::backups::CopyKind::PreMigration)
        .expect("a copy before the pending migration")
        .path;
    assert_eq!(
        count(&backup, "SELECT max(version) FROM pa_schema_history"),
        previous,
        "the copy has the old schema"
    );
}

/// BUG-078: a file that is not a database at all is not "repaired" into an
/// empty library: opening fails and the file stays as it was.
#[test]
fn a_file_that_is_not_a_database_is_left_alone() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    std::fs::write(&db, "not a db").unwrap();
    assert!(Catalog::open(&db).is_err());
    assert_eq!(std::fs::read_to_string(&db).unwrap(), "not a db");
    let copies = std::fs::read_dir(dir.path())
        .unwrap()
        .filter(|e| {
            let n = e
                .as_ref()
                .unwrap()
                .file_name()
                .to_string_lossy()
                .into_owned();
            n.contains(".corrupt-") || n.contains(".recovering-")
        })
        .count();
    assert_eq!(copies, 0);
}

/// Breaks the root page of `table` while a catalog has the file open (its
/// journal stays WAL): the WAL is checkpointed first, so the damage is in
/// the main file every new connection reads.
fn break_table_live(db: &Path, table: &str) {
    let (page_size, root): (i64, i64) = {
        let conn = Connection::open(db).unwrap();
        conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
            .unwrap();
        (
            conn.query_row("PRAGMA page_size", [], |r| r.get(0))
                .unwrap(),
            conn.query_row(
                "SELECT rootpage FROM sqlite_schema WHERE name = ?1",
                [table],
                |r| r.get(0),
            )
            .unwrap(),
        )
    };
    let mut f = std::fs::OpenOptions::new().write(true).open(db).unwrap();
    f.seek(SeekFrom::Start(((root - 1) * page_size) as u64))
        .unwrap();
    f.write_all(&[0x42, 0xff, 0xff, 0xff]).unwrap();
    f.sync_all().unwrap();
}

fn kept_copies(dir: &Path, marker: &str) -> Vec<String> {
    std::fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .filter(|n| n.contains(marker) && !n.ends_with("-wal") && !n.ends_with("-shm"))
        .collect()
}

/// What the user made, by table: none of it may be lost by a repair of a
/// damaged derived table.
const USER_TABLES: [&str; 6] = [
    "profiles",
    "sources",
    "progress",
    "favorites",
    "collections",
    "collection_items",
];

fn user_rows(db: &Path) -> Vec<(&'static str, i64)> {
    USER_TABLES
        .iter()
        .map(|t| (*t, count(db, &format!("SELECT count(*) FROM {t}"))))
        .collect()
}

/// BUG-076 while the app runs: the damage appears under an open catalog
/// (the owner's machine: every scan failed with "database disk image is
/// malformed" until the app was restarted, and then still). The scan that
/// meets it repairs the database in place and runs again: no error, the
/// deleted file is marked missing, the user's data is all there, the
/// damaged file is kept.
#[test]
fn a_scan_repairs_a_database_damaged_while_open() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for (i, name) in ["Alpha (2001)", "Beta (2002)", "Gamma (2003)"]
        .iter()
        .enumerate()
    {
        media(&root, &format!("Movies/{name}/{name}.mkv"), i as u8);
    }
    let db = dir.path().join("library.db");
    let cat = Catalog::open(&db).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.create_profile(
        &ProfileSettings {
            name: "Sam".into(),
            ..ProfileSettings::default()
        },
        None,
    )
    .unwrap();
    assert!(scan_errors(&cat).is_empty());
    let movies = cat.movies().unwrap();
    assert_eq!(movies.len(), 3, "three movies");
    // The user's own data: progress, a favorite, a collection.
    assert!(
        cat.save_progress(movies[0].id, 60_000, 6_000_000, 1_000, false)
            .unwrap(),
        "progress is stored"
    );
    assert!(cat.set_favorite(movies[1].id, true).unwrap());
    let shelf = cat.create_collection("Weekend").unwrap();
    assert!(cat.add_to_collection(shelf.id, movies[2].id).unwrap());
    let before = user_rows(&db);
    assert!(before.iter().all(|(_, n)| *n > 0), "{before:?}");

    break_table_live(&db, "file_content_kinds");
    std::fs::remove_file(root.join("Movies/Beta (2002)/Beta (2002).mkv")).unwrap();

    assert!(
        scan_errors(&cat).is_empty(),
        "the scan repairs the database and works"
    );
    assert_eq!(
        kept_copies(dir.path(), ".corrupt-").len(),
        1,
        "the damaged file is kept"
    );
    {
        let conn = Connection::open(&db).unwrap();
        assert!(
            pa_library::quick_check(&conn).is_empty(),
            "the open file is healthy again"
        );
    }
    assert_eq!(user_rows(&db), before, "the user's data came over");
    assert_eq!(
        count(
            &db,
            "SELECT count(*) FROM files WHERE missing_since_ms IS NOT NULL"
        ),
        1,
        "the file deleted from disk is marked missing"
    );
    assert_eq!(
        count(
            &db,
            "SELECT count(*) FROM file_content_kinds k JOIN files f ON f.id = k.file_id
             WHERE f.missing_since_ms IS NULL"
        ),
        2,
        "the scan recomputed the lost content kinds"
    );
    // The catalog's own connection reads the repaired file.
    assert_eq!(cat.movies().unwrap().len(), 2);
    assert!(
        cat.check_integrity(true).unwrap().is_none(),
        "nothing left to repair"
    );
}

/// The daily check (BUG-076) finds damage nobody has met yet and repairs
/// it; a healthy file is left as it is.
#[test]
fn check_integrity_repairs_an_open_damaged_database() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let cat = Catalog::open(&db).unwrap();
    cat.create_profile(
        &ProfileSettings {
            name: "Sam".into(),
            ..ProfileSettings::default()
        },
        None,
    )
    .unwrap();
    assert!(cat.check_integrity(false).unwrap().is_none(), "not due yet");
    assert!(cat.check_integrity(true).unwrap().is_none(), "healthy");
    assert!(kept_copies(dir.path(), ".corrupt-").is_empty());

    break_table_live(&db, "file_content_kinds");
    let report = cat.check_integrity(true).unwrap().expect("repaired");
    assert!(!report.problems.is_empty());
    assert!(report.kept.exists(), "the damaged copy is kept");
    let names: Vec<String> = cat
        .profiles()
        .unwrap()
        .into_iter()
        .map(|p| p.name)
        .collect();
    assert!(names.iter().any(|n| n == "Sam"), "{names:?}");
    // A second damage within minutes is not repaired in a loop.
    break_table_live(&db, "files");
    assert!(cat.check_integrity(true).unwrap().is_none());
}

/// BUG-078 «Восстановить»: a file the app could not open is rebuilt on the
/// user's request (also when the check sees no damage), the old one is
/// kept, and the library opens.
#[test]
fn the_user_can_rebuild_a_library_that_did_not_open() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    {
        let cat = Catalog::open(&db).unwrap();
        cat.create_profile(
            &ProfileSettings {
                name: "Sam".into(),
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    }
    assert!(
        pa_library::repair_file(&db, false).unwrap().is_none(),
        "healthy: nothing to do unless asked"
    );
    let forced = pa_library::repair_file(&db, true)
        .unwrap()
        .expect("rebuilt");
    assert!(forced.kept.exists());

    break_table(&db, "file_content_kinds");
    let report = pa_library::repair_file(&db, false)
        .unwrap()
        .expect("repaired");
    assert!(report.kept.exists());
    assert_eq!(kept_copies(dir.path(), ".corrupt-").len(), 2);
    let cat = Catalog::open(&db).unwrap();
    assert!(cat.profiles().unwrap().iter().any(|p| p.name == "Sam"));
    assert!(
        kept_copies(dir.path(), ".corrupt-").len() == 2,
        "opening found nothing more to repair"
    );

    let not_db = dir.path().join("other.db");
    std::fs::write(&not_db, "not a db").unwrap();
    assert!(pa_library::repair_file(&not_db, true).unwrap().is_none());
    assert_eq!(std::fs::read_to_string(&not_db).unwrap(), "not a db");
}

/// BUG-078 «Восстановить» after a migration broke the file: the copy from
/// before the migrations goes back in place, the current file is kept, and
/// the next open migrates the copy again.
#[test]
fn the_copy_from_before_migrations_can_be_put_back() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    assert!(pa_library::pre_migration_copy(&db).is_none());
    assert!(pa_library::restore_pre_migration(&db).is_err());
    let previous = pa_library::MIGRATIONS
        .iter()
        .map(|m| m.version)
        .filter(|v| *v < pa_library::latest_version())
        .max()
        .unwrap();
    {
        let mut conn = Connection::open(&db).unwrap();
        pa_library::configure(&mut conn).unwrap();
        pa_library::migrate_until(&mut conn, Some(previous)).unwrap();
    }
    drop(Catalog::open(&db).unwrap());
    assert!(pa_library::pre_migration_copy(&db).is_some());
    std::fs::write(&db, "broken by a migration").unwrap();

    let kept = pa_library::restore_pre_migration(&db).unwrap();
    assert_eq!(
        std::fs::read_to_string(&kept).unwrap(),
        "broken by a migration",
        "the replaced file is kept as it was"
    );
    assert_eq!(
        count(&db, "SELECT max(version) FROM pa_schema_history"),
        previous
    );
    drop(Catalog::open(&db).unwrap());
    assert_eq!(
        count(&db, "SELECT max(version) FROM pa_schema_history"),
        pa_library::latest_version()
    );
}

/// Breaks the root page of `table` the way a bad disk does: the size and the
/// time of the file stay.
fn break_unseen(db: &Path, table: &str) {
    let changed = std::fs::metadata(db).unwrap().modified().unwrap();
    let (page_size, root): (i64, i64) = {
        let conn =
            Connection::open_with_flags(db, pa_library::rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
                .unwrap();
        (
            conn.query_row("PRAGMA page_size", [], |r| r.get(0))
                .unwrap(),
            conn.query_row(
                "SELECT rootpage FROM sqlite_schema WHERE name = ?1",
                [table],
                |r| r.get(0),
            )
            .unwrap(),
        )
    };
    let mut f = std::fs::OpenOptions::new().write(true).open(db).unwrap();
    f.seek(SeekFrom::Start(((root - 1) * page_size) as u64))
        .unwrap();
    f.write_all(&[0x42, 0xff, 0xff, 0xff]).unwrap();
    f.sync_all().unwrap();
    f.set_modified(changed).unwrap();
}

/// A library with a profile, closed the way the app closes it or dropped.
fn closed_library(db: &Path, in_order: bool) {
    let cat = Catalog::open(db).unwrap();
    cat.create_profile(
        &ProfileSettings {
            name: "Sam".into(),
            ..ProfileSettings::default()
        },
        None,
    )
    .unwrap();
    if in_order {
        assert!(cat.checkpoint().unwrap());
    }
}

/// UI-076: a library closed in order opens without the check of the whole
/// file; the check comes after the first screen and repairs what it finds.
#[test]
fn a_library_closed_in_order_is_checked_after_it_is_open() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    closed_library(&db, true);
    break_unseen(&db, "file_content_kinds");

    let cat = Catalog::open(&db).unwrap();
    assert!(cat.take_repair().is_none(), "opened, not read whole");
    assert!(kept_copies(dir.path(), ".corrupt-").is_empty());
    assert!(cat.profiles().unwrap().iter().any(|p| p.name == "Sam"));

    let report = cat.check_integrity(false).unwrap().expect("due at once");
    assert!(report.kept.exists(), "the damaged copy is kept");
    assert!(cat.profiles().unwrap().iter().any(|p| p.name == "Sam"));
    assert!(cat.check_integrity(false).unwrap().is_none(), "once a day");
}

/// A healthy one gets its daily copy with the late check.
#[test]
fn the_late_check_makes_the_daily_copy() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    closed_library(&db, true);
    let copies = || pa_library::backups::list(&db).len();
    let cat = Catalog::open(&db).unwrap();
    assert_eq!(copies(), 0, "nothing before the first screen");
    assert!(cat.check_integrity(false).unwrap().is_none());
    assert_eq!(copies(), 1);
}

/// Whatever is not exactly the file that was closed in order is read whole
/// before it is opened.
#[test]
fn any_doubt_checks_the_library_first() {
    let mark = |db: &Path| db.with_file_name("library.db.closed");
    let checked_first = |db: &Path| {
        break_unseen(db, "file_content_kinds");
        Catalog::open(db).unwrap().take_repair().is_some()
    };

    // The app was ended: no mark.
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    closed_library(&db, false);
    assert!(!mark(&db).exists());
    assert!(checked_first(&db));

    // Ended after an opening that trusted the mark.
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    closed_library(&db, true);
    drop(Catalog::open(&db).unwrap());
    assert!(!mark(&db).exists(), "an opening takes the mark away");
    assert!(checked_first(&db));

    // Written to since.
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    closed_library(&db, true);
    let kept = std::fs::read(mark(&db)).unwrap();
    drop(Catalog::open(&db).unwrap());
    let f = std::fs::OpenOptions::new().write(true).open(&db).unwrap();
    f.set_modified(std::time::SystemTime::now() + std::time::Duration::from_secs(5))
        .unwrap();
    drop(f);
    std::fs::write(mark(&db), &kept).unwrap();
    assert!(checked_first(&db));

    // Not checked for too long.
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    closed_library(&db, true);
    let text = std::fs::read_to_string(mark(&db)).unwrap();
    let (state, _) = text.rsplit_once(' ').unwrap();
    let old = pa_library::closed::now_ms() - pa_library::closed::TRUSTED_MS;
    std::fs::write(mark(&db), format!("{state} {old}")).unwrap();
    assert!(checked_first(&db));
}

/// A mark of a file that cannot be opened any more does not keep the library
/// closed: it is repaired like any other.
#[test]
fn a_trusted_file_that_does_not_open_is_repaired() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    closed_library(&db, true);
    {
        // The day's copy, to go back to.
        let cat = Catalog::open(&db).unwrap();
        cat.check_integrity(false).unwrap();
        assert!(cat.checkpoint().unwrap());
    }
    break_unseen(&db, "profiles");
    let cat = Catalog::open(&db).unwrap();
    assert!(cat.take_repair().is_some());
    assert!(cat.profiles().unwrap().iter().any(|p| p.name == "Sam"));
}
