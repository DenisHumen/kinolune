// SPDX-License-Identifier: MPL-2.0
//! LIB-030 (1), SYNC-014: a durable write runs on `synchronous = FULL` and
//! the connection goes back to `NORMAL` after it, also after a failure.

fn synchronous(conn: &pa_library::rusqlite::Connection) -> i64 {
    conn.pragma_query_value(None, "synchronous", |r| r.get(0))
        .unwrap()
}

fn fullfsync(conn: &pa_library::rusqlite::Connection, name: &str) -> i64 {
    conn.pragma_query_value(None, name, |r| r.get(0)).unwrap()
}

#[test]
fn checkpoints_always_and_durable_writes_use_fullfsync() {
    let dir = tempfile::tempdir().unwrap();
    let mut conn = pa_library::open(dir.path().join("library.db")).unwrap();
    assert_eq!(fullfsync(&conn, "checkpoint_fullfsync"), 1);
    assert_eq!(fullfsync(&conn, "fullfsync"), 0, "bulk writes stay fast");
    let inside = pa_library::durably(&mut conn, |c| {
        Ok::<_, pa_library::Error>(fullfsync(c, "fullfsync"))
    })
    .unwrap();
    assert_eq!(inside, 1);
    assert_eq!(fullfsync(&conn, "fullfsync"), 0);
}

#[test]
fn a_durable_write_syncs_fully_and_then_goes_back_to_normal() {
    let dir = tempfile::tempdir().unwrap();
    let mut conn = pa_library::open(dir.path().join("library.db")).unwrap();
    assert_eq!(synchronous(&conn), 1);
    let inside =
        pa_library::durably(&mut conn, |c| Ok::<_, pa_library::Error>(synchronous(c))).unwrap();
    assert_eq!(inside, 2);
    assert_eq!(synchronous(&conn), 1);

    let failed: Result<(), pa_library::Error> = pa_library::durably(&mut conn, |c| {
        assert_eq!(synchronous(c), 2);
        c.execute("INSERT INTO no_such_table VALUES (1)", [])?;
        Ok(())
    });
    assert!(failed.is_err());
    assert_eq!(synchronous(&conn), 1);
}
