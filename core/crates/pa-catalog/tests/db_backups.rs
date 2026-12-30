// SPDX-License-Identifier: MPL-2.0
//! LIB-030 (4): rotating copies of the library database in `backups/` and
//! the rollback to the newest intact one when a repair would lose user
//! data. A damaged derived table is still only rebuilt (BUG-076).

use std::io::{Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

use pa_catalog::{Catalog, ProfileSettings};
use pa_library::backups::{self, CopyKind};
use pa_library::rusqlite::Connection;

fn count(db: &Path, sql: &str) -> i64 {
    Connection::open(db)
        .unwrap()
        .query_row(sql, [], |r| r.get(0))
        .unwrap()
}

fn has_profile(db: &Path, name: &str) -> bool {
    Connection::open(db)
        .unwrap()
        .query_row(
            "SELECT count(*) FROM profiles WHERE name = ?1",
            [name],
            |r| r.get::<_, i64>(0),
        )
        .unwrap()
        == 1
}

/// Breaks the root page of `table` (its page type byte becomes invalid).
/// `live`: a catalog has the file open, its journal stays WAL.
fn break_table(db: &Path, table: &str, live: bool) {
    let (page_size, root): (i64, i64) = {
        let conn = Connection::open(db).unwrap();
        conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
            .unwrap();
        if !live {
            conn.pragma_update(None, "journal_mode", "DELETE").unwrap();
        }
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

/// A library with the profile `name`, closed.
fn library_with(dir: &Path, name: &str) -> PathBuf {
    let db = dir.join("library.db");
    let cat = Catalog::open(&db).unwrap();
    cat.create_profile(
        &ProfileSettings {
            name: name.into(),
            ..ProfileSettings::default()
        },
        None,
    )
    .unwrap();
    db
}

fn copy(db: &Path, kind: CopyKind) -> PathBuf {
    let conn = Connection::open(db).unwrap();
    backups::make_copy(&conn, db, kind).unwrap()
}

#[test]
fn copies_rotate_and_each_is_a_valid_database() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with(dir.path(), "Sam");
    let made: Vec<PathBuf> = (0..5).map(|_| copy(&db, CopyKind::Daily)).collect();
    for _ in 0..4 {
        copy(&db, CopyKind::PreMigration);
    }
    let all = backups::list(&db);
    let daily: Vec<_> = all.iter().filter(|c| c.kind == CopyKind::Daily).collect();
    let pre = all
        .iter()
        .filter(|c| c.kind == CopyKind::PreMigration)
        .count();
    assert_eq!(daily.len(), backups::DAILY_KEEP);
    assert_eq!(pre, backups::PRE_MIGRATION_KEEP);
    assert_eq!(daily[0].path, made[4], "the newest copies stay");
    assert!(!made[0].exists(), "the oldest copy is dropped");
    for c in &all {
        assert!(c.path.starts_with(dir.path().join("backups")));
        assert!(backups::is_intact(&c.path), "{c:?}");
        assert!(has_profile(&c.path, "Sam"), "the copy has the user's data");
    }
    let leftovers = std::fs::read_dir(dir.path().join("backups"))
        .unwrap()
        .filter(|e| {
            e.as_ref()
                .unwrap()
                .file_name()
                .to_string_lossy()
                .contains(".tmp-")
        })
        .count();
    assert_eq!(leftovers, 0, "no temporary file stays");
    assert!(
        backups::daily_copy_if_due(&db).unwrap().is_none(),
        "a daily copy younger than a day is enough"
    );
}

#[test]
fn a_daily_copy_is_made_when_a_healthy_library_opens() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with(dir.path(), "Sam");
    assert!(backups::list(&db).is_empty(), "a new library is not copied");
    drop(Catalog::open(&db).unwrap());
    drop(Catalog::open(&db).unwrap());
    let copies = backups::list(&db);
    assert_eq!(copies.len(), 1, "{copies:?}");
    assert_eq!(copies[0].kind, CopyKind::Daily);
    assert!(has_profile(&copies[0].path, "Sam"));
}

#[test]
fn a_copy_is_made_before_migrations_in_backups() {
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
    let pre: Vec<_> = backups::list(&db)
        .into_iter()
        .filter(|c| c.kind == CopyKind::PreMigration)
        .collect();
    assert_eq!(pre.len(), 1);
    assert_eq!(
        count(&pre[0].path, "SELECT max(version) FROM pa_schema_history"),
        previous
    );
    assert_eq!(
        pa_library::pre_migration_copy(&db),
        Some(pre[0].path.clone())
    );
}

/// The user's table is damaged: the rebuild would lose the profiles, so the
/// newest intact copy goes in place; a newer damaged copy is never chosen.
#[test]
fn a_damaged_user_table_rolls_back_to_the_newest_intact_copy() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with(dir.path(), "Sam");
    let intact = copy(&db, CopyKind::Daily);
    let broken = copy(&db, CopyKind::Daily);
    break_table(&broken, "profiles", false);
    assert!(!backups::is_intact(&broken));
    break_table(&db, "profiles", false);

    let (conn, report) = pa_library::open_repairing(&db).unwrap();
    drop(conn);
    let report = report.expect("the damage was repaired");
    let restored = report.restored.expect("rolled back to a copy");
    assert_eq!(restored.copy, intact, "the damaged newer copy is skipped");
    assert!(report.kept.exists(), "the damaged file is kept");
    assert!(
        has_profile(&db, "Sam"),
        "the user's data came from the copy"
    );
    let conn = Connection::open(&db).unwrap();
    assert!(pa_library::quick_check(&conn).is_empty());
    drop(conn);
    // The catalog opens it and works.
    let cat = Catalog::open(&db).unwrap();
    assert!(cat.profiles().unwrap().iter().any(|p| p.name == "Sam"));
}

/// Every copy is damaged: the BUG-076 rebuild stands, nothing crashes.
/// (`sources`: a library without any profile left does not open at all.)
#[test]
fn without_an_intact_copy_the_rebuild_stands() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with(dir.path(), "Sam");
    let broken = copy(&db, CopyKind::Daily);
    break_table(&broken, "sources", false);
    break_table(&db, "sources", false);

    let (conn, report) = pa_library::open_repairing(&db).unwrap();
    assert!(pa_library::quick_check(&conn).is_empty());
    drop(conn);
    let report = report.expect("the damage was repaired");
    assert!(report.restored.is_none());
    assert!(
        report
            .tables
            .iter()
            .any(|t| t.name == "sources" && t.damaged),
        "{:?}",
        report.tables
    );
    assert!(broken.exists(), "the damaged copy is left as it was");
    assert!(
        has_profile(&db, "Sam"),
        "the readable user tables came over"
    );
    drop(Catalog::open(&db).unwrap());
}

/// A damaged derived table is only rebuilt: the copy, older than the
/// library, is not put back.
#[test]
fn a_damaged_derived_table_does_not_roll_back() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with(dir.path(), "Sam");
    copy(&db, CopyKind::Daily);
    {
        let cat = Catalog::open(&db).unwrap();
        cat.create_profile(
            &ProfileSettings {
                name: "Kim".into(),
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    }
    break_table(&db, "files", false);
    let (conn, report) = pa_library::open_repairing(&db).unwrap();
    drop(conn);
    let report = report.expect("the damage was repaired");
    assert!(report.restored.is_none());
    assert!(
        has_profile(&db, "Kim"),
        "data newer than the copy is not lost"
    );
}

/// While the app runs: the damage of a user table under an open catalog is
/// repaired in place from the newest intact copy.
#[test]
fn an_open_library_rolls_back_to_a_copy() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with(dir.path(), "Sam");
    copy(&db, CopyKind::Daily);
    let cat = Catalog::open(&db).unwrap();
    break_table(&db, "profiles", true);
    let report = cat
        .check_integrity(true)
        .unwrap()
        .expect("the damage was repaired");
    assert!(report.restored.is_some(), "{report:?}");
    assert!(cat.profiles().unwrap().iter().any(|p| p.name == "Sam"));
    let conn = Connection::open(&db).unwrap();
    assert!(pa_library::quick_check(&conn).is_empty());
}

/// LIB-030: a file without its header, or emptied, has nothing to rebuild
/// from; the copy next to it is the library, not a new empty one.
#[test]
fn a_file_without_its_header_rolls_back_to_the_copy() {
    for damage in ["header", "empty"] {
        let dir = tempfile::tempdir().unwrap();
        let db = library_with(dir.path(), "Sam");
        let intact = copy(&db, CopyKind::Daily);
        let mut bytes = std::fs::read(&db).unwrap();
        if damage == "header" {
            bytes[..100].fill(0);
        } else {
            bytes.clear();
        }
        std::fs::write(&db, bytes).unwrap();

        let cat = Catalog::open(&db).unwrap();
        assert!(
            cat.profiles().unwrap().iter().any(|p| p.name == "Sam"),
            "{damage}"
        );
        let report = cat.take_repair().expect("the user is told");
        assert_eq!(report.restored.unwrap().copy, intact, "{damage}");
        assert!(!report.user_data_lost);
        assert!(report.kept.exists(), "the damaged file is kept");
        assert!(cat.take_repair().is_none(), "told once");
    }
}

/// BUG-078 stands: without a copy a file that is no database is refused and
/// left as it is.
#[test]
fn a_file_without_its_header_and_without_a_copy_is_refused() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    std::fs::write(&db, vec![7u8; 8192]).unwrap();
    assert!(Catalog::open(&db).is_err());
    assert_eq!(std::fs::read(&db).unwrap(), vec![7u8; 8192]);
}

/// A damaged index costs nothing: it is built again.
#[test]
fn a_damaged_index_is_rebuilt_without_loss() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with(dir.path(), "Sam");
    copy(&db, CopyKind::Daily);
    let index: String = Connection::open(&db)
        .unwrap()
        .query_row(
            "SELECT name FROM sqlite_schema
             WHERE type = 'index' AND tbl_name = 'progress' AND rootpage > 0
             ORDER BY name LIMIT 1",
            [],
            |r| r.get(0),
        )
        .unwrap();
    break_table(&db, &index, false);

    let cat = Catalog::open(&db).unwrap();
    let report = cat.take_repair().expect("repaired");
    assert!(report.restored.is_none(), "{report:?}");
    assert!(!report.user_data_lost, "{report:?}");
    assert!(cat.profiles().unwrap().iter().any(|p| p.name == "Sam"));
    let conn = Connection::open(&db).unwrap();
    assert!(pa_library::quick_check(&conn).is_empty());
}

/// A file, a film and two matches: one set by the user, one automatic;
/// the content kind of the second file was changed by the user.
const HAND_MADE: &str = "
    INSERT INTO sources (id, kind, name, uri, created_at_ms) VALUES (91, 'local', 'Films', 'file:///films', 1);
    INSERT INTO files (id, source_id, path, size_bytes, added_at_ms)
        VALUES (91, 91, 'Film.mkv', 1, 1), (92, 91, 'Other.mkv', 1, 1);
    INSERT INTO works (id, kind, title, created_at_ms, updated_at_ms) VALUES (91, 'movie', 'A film', 1, 1);
    INSERT INTO matches (file_id, work_id, confidence, state, decided_by, created_at_ms, updated_at_ms)
        VALUES (91, 91, 1.0, 'user_set', 'user', 1, 1), (92, 91, 0.9, 'auto', 'scorer', 1, 1);
    INSERT INTO file_content_kinds (file_id, kind, detected, version, score, reasons_json, classified_at_ms)
        VALUES (92, 'music', 'video', 1, 0.5, '[]', 1);";

/// LIB-030 (4): a match the user set and a content kind the user changed
/// are not recomputed by a scan. A repair that loses them rolls back to the
/// copy that has them; a damaged `matches` table that keeps them does not.
#[test]
fn hand_made_matches_and_kinds_survive_a_repair() {
    for table in ["matches", "files", "file_content_kinds"] {
        let dir = tempfile::tempdir().unwrap();
        let db = library_with(dir.path(), "Sam");
        Connection::open(&db)
            .unwrap()
            .execute_batch(HAND_MADE)
            .unwrap();
        let intact = copy(&db, CopyKind::Daily);
        break_table(&db, table, false);

        let (conn, report) = pa_library::open_repairing(&db).unwrap();
        drop(conn);
        let report = report.expect("the damage was repaired");
        assert_eq!(
            report.restored.map(|r| r.copy),
            Some(intact),
            "{table}: rolled back to the copy"
        );
        assert_eq!(
            count(&db, "SELECT count(*) FROM matches WHERE state = 'user_set'"),
            1,
            "{table}: the user's match is back"
        );
        assert_eq!(
            count(
                &db,
                "SELECT count(*) FROM file_content_kinds WHERE kind <> detected"
            ),
            1,
            "{table}: the user's content kind is back"
        );
    }
}

/// Only automatic matches in the damaged table: the rebuild stands, data
/// newer than the copy stays.
#[test]
fn a_damaged_matches_table_without_hand_made_rows_does_not_roll_back() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with(dir.path(), "Sam");
    Connection::open(&db)
        .unwrap()
        .execute_batch(
            &HAND_MADE
                .replace("'user_set', 'user'", "'auto', 'scorer'")
                .replace("'music', 'video'", "'video', 'video'"),
        )
        .unwrap();
    copy(&db, CopyKind::Daily);
    {
        let cat = Catalog::open(&db).unwrap();
        cat.create_profile(
            &ProfileSettings {
                name: "Kim".into(),
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    }
    break_table(&db, "matches", false);
    let (conn, report) = pa_library::open_repairing(&db).unwrap();
    drop(conn);
    assert!(report.expect("repaired").restored.is_none());
    assert!(
        has_profile(&db, "Kim"),
        "data newer than the copy is not lost"
    );
}

/// LIB-030 (1): before the app quits or goes to the background the log is
/// written into the file and emptied.
#[test]
fn a_checkpoint_empties_the_log() {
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
    let wal = dir.path().join("library.db-wal");
    assert!(
        std::fs::metadata(&wal).unwrap().len() > 0,
        "writes went to the log"
    );
    assert!(cat.checkpoint().unwrap(), "the whole log was written");
    assert_eq!(std::fs::metadata(&wal).unwrap().len(), 0);
    // The file alone has the data.
    let copy = dir.path().join("alone.db");
    std::fs::copy(&db, &copy).unwrap();
    assert!(has_profile(&copy, "Sam"));
}

/// BUG-208: something else has the library open (the Twitch screen) when it
/// is found damaged on open. The copy is put back all the same, on Windows
/// too, where an open file cannot be moved aside; there the other
/// connection sees the repaired content.
#[test]
fn a_library_held_by_another_connection_is_repaired_on_open() {
    for damage in ["user table", "schema"] {
        let dir = tempfile::tempdir().unwrap();
        let db = library_with(dir.path(), "Sam");
        let intact = copy(&db, CopyKind::Daily);
        let holder = Connection::open(&db).unwrap();
        holder
            .query_row("SELECT count(*) FROM profiles", [], |_| Ok(()))
            .unwrap();
        if damage == "user table" {
            break_table(&db, "profiles", true);
        } else {
            // The list of tables, after the 100 bytes of the header: nothing
            // can be rebuilt from this file.
            holder
                .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
                .unwrap();
            let mut f = std::fs::OpenOptions::new().write(true).open(&db).unwrap();
            f.seek(SeekFrom::Start(100)).unwrap();
            f.write_all(&[0x42, 0xff, 0xff, 0xff]).unwrap();
            f.sync_all().unwrap();
        }

        let (conn, report) = pa_library::open_repairing(&db).unwrap();
        assert!(pa_library::quick_check(&conn).is_empty(), "{damage}");
        drop(conn);
        let report = report.expect("the damage was repaired");
        assert_eq!(report.restored.expect(damage).copy, intact, "{damage}");
        assert!(!report.user_data_lost, "{damage}");
        assert!(report.kept.exists(), "the damaged file is kept: {damage}");
        assert!(has_profile(&db, "Sam"), "{damage}");
        if cfg!(windows) {
            let seen: i64 = holder
                .query_row(
                    "SELECT count(*) FROM profiles WHERE name = 'Sam'",
                    [],
                    |r| r.get(0),
                )
                .unwrap();
            assert_eq!(seen, 1, "the other connection goes on: {damage}");
        }
        drop(holder);
        let left = std::fs::read_dir(dir.path())
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .filter(|n| n.contains(".recovering-") || n.contains(".restoring-"))
            .collect::<Vec<_>>();
        assert!(left.is_empty(), "{left:?}");
    }
}
