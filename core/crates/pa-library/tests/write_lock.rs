// SPDX-License-Identifier: MPL-2.0
//! BUG-412: a transaction of a writing connection takes the write lock at
//! its start. A deferred one that reads first is refused at once when
//! another connection wrote in between, whatever the busy timeout says.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::sync::Barrier;
use std::time::{Duration, Instant};

use pa_library::progress::{
    LocalOnly, PositionReport, ProgressChange, ProgressSink, SinkError, Thresholds, report_position,
};
use pa_library::rusqlite::{Connection, ErrorCode, OpenFlags};
use pa_model::{MediaKey, MediaKind};

fn database() -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    drop(pa_library::open(&db).unwrap());
    (dir, db)
}

fn read_only(db: &PathBuf) -> Connection {
    let mut conn = Connection::open_with_flags(
        db,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .unwrap();
    pa_library::configure(&mut conn).unwrap();
    conn
}

fn name(conn: &Connection) -> String {
    conn.query_row("SELECT name FROM profiles WHERE id = 1", [], |r| r.get(0))
        .unwrap()
}

fn rename(conn: &Connection, name: &str) -> pa_library::rusqlite::Result<usize> {
    conn.execute("UPDATE profiles SET name = ?1 WHERE id = 1", [name])
}

fn is_busy(r: pa_library::rusqlite::Result<usize>) -> bool {
    r.is_err_and(|e| e.sqlite_error_code() == Some(ErrorCode::DatabaseBusy))
}

#[test]
fn a_transaction_that_reads_first_can_write_later() {
    let (_dir, db) = database();
    let mut a = pa_library::open(&db).unwrap();
    let b = pa_library::open(&db).unwrap();
    b.busy_timeout(Duration::ZERO).unwrap();

    let tx = a.transaction().unwrap();
    name(&tx);
    assert!(is_busy(rename(&b, "b")), "the other one waits for its turn");
    rename(&tx, "a").unwrap();
    tx.commit().unwrap();
    assert_eq!(name(&b), "a");

    // The same for a transaction on a shared reference.
    let tx = a.unchecked_transaction().unwrap();
    name(&tx);
    assert!(is_busy(rename(&b, "b")));
    rename(&tx, "c").unwrap();
    tx.commit().unwrap();
    rename(&b, "b").unwrap();
}

#[test]
fn a_connection_from_the_chat_history_does_the_same() {
    let (_dir, db) = database();
    let mut a = pa_library::twitch_chat::connect(&db).unwrap();
    let b = pa_library::open(&db).unwrap();
    b.busy_timeout(Duration::ZERO).unwrap();
    let tx = a.transaction().unwrap();
    assert!(is_busy(rename(&b, "b")));
    drop(tx);
    rename(&b, "b").unwrap();
}

/// Reading never waits for a writer and never holds one up, inside a
/// transaction or not.
#[test]
fn readers_and_a_writer_do_not_wait_for_each_other() {
    let (_dir, db) = database();
    let mut writer = pa_library::open(&db).unwrap();
    writer.busy_timeout(Duration::ZERO).unwrap();
    let plain = pa_library::open(&db).unwrap();
    plain.busy_timeout(Duration::ZERO).unwrap();
    let (mut r1, mut r2) = (read_only(&db), read_only(&db));
    for r in [&r1, &r2] {
        r.busy_timeout(Duration::ZERO).unwrap();
    }
    let before = name(&plain);

    // A writer is at work: two long read transactions begin and read.
    let tx = writer.transaction().unwrap();
    rename(&tx, "new").unwrap();
    let t1 = r1.transaction().unwrap();
    let t2 = r2.transaction().unwrap();
    assert_eq!(name(&t1), before);
    assert_eq!(name(&t2), before);
    assert_eq!(name(&plain), before);
    tx.commit().unwrap();

    // They go on; the writer writes again, and they keep what they saw.
    let tx = writer.transaction().unwrap();
    rename(&tx, "newer").unwrap();
    tx.commit().unwrap();
    assert_eq!(name(&t1), before);
    assert_eq!(name(&t2), before);
    assert_eq!(name(&plain), "newer");
    drop((t1, t2));
    assert_eq!(name(&r1), "newer");
}

#[test]
fn savepoints_nest_in_a_transaction() {
    let (_dir, db) = database();
    let mut conn = pa_library::open(&db).unwrap();
    let mut tx = conn.transaction().unwrap();
    rename(&tx, "outer").unwrap();
    {
        let mut kept = tx.savepoint().unwrap();
        rename(&kept, "kept").unwrap();
        {
            let undone = kept.savepoint().unwrap();
            rename(&undone, "undone").unwrap();
        }
        assert_eq!(name(&kept), "kept");
        kept.commit().unwrap();
    }
    assert_eq!(name(&tx), "kept");
    tx.commit().unwrap();
    assert_eq!(name(&conn), "kept");
}

/// Opening the library (every scan does) has nothing to write when the
/// schema is up to date: it does not wait for a writer.
#[test]
fn opening_does_not_wait_for_a_writer() {
    let (_dir, db) = database();
    let mut writer = pa_library::open(&db).unwrap();
    let tx = writer.transaction().unwrap();
    rename(&tx, "writing").unwrap();
    let start = Instant::now();
    let conn = pa_library::open(&db).unwrap();
    assert!(start.elapsed() < Duration::from_secs(2));
    assert_ne!(name(&conn), "writing");
    tx.commit().unwrap();
}

/// A sink with a bug: it panics inside the transaction of the writer.
struct Panicking;

impl ProgressSink for Panicking {
    fn device_id(&self) -> &str {
        "tv"
    }

    fn record_change(
        &mut self,
        _conn: &Connection,
        _change: ProgressChange,
        _now_ms: i64,
    ) -> Result<(), SinkError> {
        panic!("a bug in the sink")
    }
}

fn report(movie: u64) -> PositionReport {
    PositionReport {
        profile_id: 1,
        key: MediaKey::TmdbMovie { id: movie },
        kind: MediaKind::Movie,
        position_ms: 60_000,
        duration_ms: Some(7_200_000),
    }
}

fn save(conn: &mut Connection, sink: &mut dyn ProgressSink, movie: u64) {
    report_position(conn, sink, &Thresholds::default(), &report(movie), 1).unwrap();
}

fn save_and_panic(conn: &mut Connection, movie: u64) {
    let saved = catch_unwind(AssertUnwindSafe(|| save(conn, &mut Panicking, movie)));
    assert!(saved.is_err());
}

fn rows(conn: &Connection) -> i64 {
    conn.query_row("SELECT count(*) FROM progress", [], |r| r.get(0))
        .unwrap()
}

/// `Catalog` goes on with its connection after a panic: a transaction left
/// open would swallow all later progress and lock every other writer out.
#[test]
fn a_panic_leaves_no_transaction_open() {
    let (_dir, db) = database();
    let mut conn = pa_library::open(&db).unwrap();
    let other = pa_library::open(&db).unwrap();
    other.busy_timeout(Duration::ZERO).unwrap();

    save_and_panic(&mut conn, 1);
    assert!(conn.is_autocommit());
    assert_eq!(rows(&conn), 0, "nothing of the failed write is kept");
    save(&mut conn, &mut LocalOnly::new("tv"), 2);
    assert_eq!(rows(&other), 1, "later progress is committed");
    rename(&other, "other").unwrap();
}

/// Inside a caller's transaction only the failed write is undone.
#[test]
fn a_panic_in_a_savepoint_keeps_the_rest_of_the_transaction() {
    let (_dir, db) = database();
    let mut conn = pa_library::open(&db).unwrap();
    conn.execute_batch("BEGIN IMMEDIATE").unwrap();
    save(&mut conn, &mut LocalOnly::new("tv"), 1);
    save_and_panic(&mut conn, 2);
    assert!(!conn.is_autocommit());
    save(&mut conn, &mut LocalOnly::new("tv"), 3);
    conn.execute_batch("COMMIT").unwrap();
    assert_eq!(rows(&pa_library::open(&db).unwrap()), 2);
}

/// Opens `db` on four connections at the same moment.
fn open_together(db: &PathBuf) -> Vec<String> {
    let start = Barrier::new(4);
    std::thread::scope(|s| {
        let all: Vec<_> = (0..4)
            .map(|_| {
                s.spawn(|| {
                    start.wait();
                    pa_library::open(db).err().map(|e| e.to_string())
                })
            })
            .collect();
        all.into_iter().filter_map(|t| t.join().unwrap()).collect()
    })
}

/// The app opens a library on several connections. The first of them to get
/// the write lock creates or updates the schema, the others find it done.
#[test]
fn connections_that_open_together_migrate_once() {
    let mut failed = Vec::new();
    for _ in 0..15 {
        let dir = tempfile::tempdir().unwrap();
        // A new library, then one from the build before the last migration.
        failed.extend(open_together(&dir.path().join("new.db")));

        let db = dir.path().join("old.db");
        let mut old = Connection::open(&db).unwrap();
        pa_library::configure(&mut old).unwrap();
        old.pragma_update(None, "journal_mode", "WAL").unwrap();
        let versions: Vec<i64> = pa_library::MIGRATIONS.iter().map(|m| m.version).collect();
        let before = versions[versions.len() - 2];
        pa_library::migrate_until(&mut old, Some(before)).unwrap();
        drop(old);
        failed.extend(open_together(&db).into_iter().map(|e| format!("old: {e}")));
    }
    assert!(failed.is_empty(), "{} failed: {failed:#?}", failed.len());
}
