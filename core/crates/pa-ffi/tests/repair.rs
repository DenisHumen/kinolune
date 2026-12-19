// SPDX-License-Identifier: MPL-2.0
//! LIB-030 (1, 6) on Apple TV: the screens learn of a repair of the library
//! database once, and the write-ahead log is moved into the file before the
//! app goes to the background.

use std::path::{Path, PathBuf};

use pa_catalog::{Catalog, ProfileSettings};
use pa_ffi::CoreLibraryBrowser;
use pa_library::backups::{self, CopyKind};
use pa_library::rusqlite::Connection;

fn open(db: &Path) -> std::sync::Arc<CoreLibraryBrowser> {
    CoreLibraryBrowser::open(db.to_string_lossy().into_owned()).unwrap()
}

/// A library created by the browser, with a profile written into it, and
/// its daily copy; everything closed.
fn library_with_copy(dir: &Path) -> PathBuf {
    let db = dir.join("kinolune-core.db");
    drop(open(&db));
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
    let conn = Connection::open(&db).unwrap();
    backups::make_copy(&conn, &db, CopyKind::Daily).unwrap();
    db
}

fn remove_logs(db: &Path) {
    for suffix in ["-wal", "-shm"] {
        let mut p = db.as_os_str().to_owned();
        p.push(suffix);
        let _ = std::fs::remove_file(PathBuf::from(p));
    }
}

#[test]
fn a_repair_on_open_is_told_once() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with_copy(dir.path());
    // The header is gone: nothing to rebuild, the copy comes back.
    let mut bytes = std::fs::read(&db).unwrap();
    bytes[..100].fill(0);
    std::fs::write(&db, bytes).unwrap();
    remove_logs(&db);

    let lib = open(&db);
    let repair = lib.take_repair().expect("the screens are told");
    assert!(repair.restored_from_ms.is_some(), "{repair:?}");
    assert!(!repair.user_data_lost, "{repair:?}");
    assert_eq!(lib.take_repair(), None, "told once");
}

#[test]
fn a_healthy_library_has_no_repair_and_a_checkpoint_empties_the_log() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("kinolune-core.db");
    let lib = open(&db);
    assert_eq!(lib.take_repair(), None);
    // Something written through another connection leaves the log full.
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
    assert!(lib.checkpoint().unwrap(), "the whole log is moved");
    let mut wal = db.as_os_str().to_owned();
    wal.push("-wal");
    let wal = PathBuf::from(wal);
    assert!(
        !wal.exists() || std::fs::metadata(&wal).unwrap().len() == 0,
        "the log is moved into the file"
    );
}

#[test]
fn the_library_connection_writes_durably() {
    let dir = tempfile::tempdir().unwrap();
    let lib = open(&dir.path().join("kinolune-core.db"));
    let s = lib.db_settings().unwrap();
    assert_eq!(s.journal_mode, "wal");
    assert_eq!(s.synchronous, 1, "NORMAL");
    assert!(s.wal_autocheckpoint > 0);
    assert!(!s.sqlite_version.is_empty());
}

/// Breaks the root page of `table` while other connections have the file
/// open (its journal stays WAL).
fn break_table(db: &Path, table: &str) {
    use std::io::{Seek, SeekFrom, Write};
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

fn twitch(db: &Path) -> std::sync::Arc<pa_ffi::TwitchService> {
    let dir = db.parent().unwrap().to_string_lossy().into_owned();
    pa_ffi::TwitchService::open(db.to_string_lossy().into_owned(), dir, None, "9.9.9".into())
        .unwrap()
}

fn favorite(twitch: &pa_ffi::TwitchService, user_id: &str) {
    twitch
        .set_favorite(
            pa_ffi::TwitchChannel {
                user_id: user_id.into(),
                login: format!("channel{user_id}"),
                name: format!("Channel {user_id}"),
                avatar_url: None,
                about: None,
                favorite: false,
                stream: None,
            },
            true,
        )
        .unwrap();
}

/// Whether the file now at `db` (not one kept aside) has the favourite.
fn live_file_has_favorite(db: &Path, user_id: &str) -> bool {
    Connection::open(db)
        .unwrap()
        .query_row(
            "SELECT count(*) FROM twitch_favorites WHERE user_id = ?1",
            [user_id],
            |r| r.get::<_, i64>(0),
        )
        .unwrap()
        == 1
}

/// LIB-030: the Twitch screen was open before the library found its file
/// damaged on open and put the copy in its place; the next write of the
/// Twitch screen goes to the copy now at the path, not to the damaged file
/// kept aside.
#[test]
fn a_twitch_write_after_a_rollback_on_open_lands_in_the_library() {
    let dir = tempfile::tempdir().unwrap();
    let db = library_with_copy(dir.path());
    let tw = twitch(&db);
    favorite(&tw, "11");

    break_table(&db, "profiles");
    let lib = open(&db);
    let repair = lib.take_repair().expect("the library was repaired");
    assert!(repair.restored_from_ms.is_some(), "{repair:?}");

    favorite(&tw, "22");
    assert!(live_file_has_favorite(&db, "22"));
}
