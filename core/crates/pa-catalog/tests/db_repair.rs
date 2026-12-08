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
        pa_library::configure(&conn).unwrap();
        pa_library::migrate_until(&mut conn, Some(previous)).unwrap();
    }
    drop(Catalog::open(&db).unwrap());
    let backup = dir.path().join("library.db.pre-migration");
    assert!(backup.exists(), "a copy before the pending migration");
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
