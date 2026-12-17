// SPDX-License-Identifier: MPL-2.0
//! LIB-030: the process is killed while it writes, a hundred times over the
//! same library. The file stays healthy and nothing acknowledged is lost.
//!
//! The test starts itself as the writer: the child commits one row at a time
//! and prints its number after each commit, until it is killed.

use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::time::Duration;

use pa_library::rusqlite::{Connection, params};

const DB_ENV: &str = "PA_KILL_TEST_DB";
const ROUNDS: u32 = 100;

fn last(conn: &Connection) -> i64 {
    conn.query_row("SELECT coalesce(max(size_bytes), 0) FROM files", [], |r| {
        r.get(0)
    })
    .unwrap()
}

/// The child: writes until killed. Does nothing in a normal test run.
#[test]
fn writer() {
    let Some(db) = std::env::var_os(DB_ENV) else {
        return;
    };
    let mut conn = pa_library::open(db).unwrap();
    let mut out = std::io::stdout();
    let mut n = last(&conn);
    loop {
        n += 1;
        let tx = conn.transaction().unwrap();
        // Several pages and an index per transaction, as a scan writes.
        tx.execute(
            "INSERT INTO files (source_id, path, size_bytes, added_at_ms) VALUES (1, ?1, ?2, 0)",
            params![format!("/{n}/{}.mkv", "x".repeat(300)), n],
        )
        .unwrap();
        tx.execute(
            "UPDATE files SET mtime_ms = ?1 WHERE size_bytes % 7 = ?1 % 7",
            [n],
        )
        .unwrap();
        tx.commit().unwrap();
        writeln!(out, "committed {n}").unwrap();
        out.flush().unwrap();
    }
}

#[test]
fn a_hundred_kills_leave_the_library_whole() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    pa_library::open(&db)
        .unwrap()
        .execute(
            "INSERT INTO sources (id, kind, name, uri, created_at_ms)
             VALUES (1, 'local', 'M', 'file:///m', 0)",
            [],
        )
        .unwrap();
    let mut acknowledged = 0;
    for round in 0..ROUNDS {
        let mut child = Command::new(std::env::current_exe().unwrap())
            .args(["writer", "--exact", "--nocapture", "--test-threads=1"])
            .env(DB_ENV, &db)
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let mut lines = BufReader::new(child.stdout.take().unwrap()).lines();
        // Killed at another point of its work each time.
        let number = |line: &str| {
            line.rsplit_once("committed ")
                .and_then(|(_, n)| n.trim().parse::<i64>().ok())
        };
        for line in lines.by_ref() {
            if let Some(n) = number(&line.unwrap()) {
                acknowledged = n;
                break;
            }
        }
        std::thread::sleep(Duration::from_micros(u64::from(round) * 137 % 9_000));
        child.kill().unwrap();
        child.wait().unwrap();
        // What it said before it died counts as well; a cut line does not.
        for line in lines.map_while(Result::ok) {
            if let Some(n) = number(&line).filter(|n| *n == acknowledged + 1) {
                acknowledged = n;
            }
        }

        let conn = pa_library::open(&db).unwrap();
        assert_eq!(
            pa_library::quick_check(&conn),
            Vec::<String>::new(),
            "round {round}"
        );
        let stored = last(&conn);
        assert!(
            stored >= acknowledged,
            "round {round}: {stored} stored, {acknowledged} acknowledged"
        );
        let rows: i64 = conn
            .query_row("SELECT count(*) FROM files", [], |r| r.get(0))
            .unwrap();
        assert_eq!(rows, stored, "round {round}: no half of a transaction");
    }
    assert!(acknowledged >= i64::from(ROUNDS), "the writer wrote");
}
