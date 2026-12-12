// SPDX-License-Identifier: MPL-2.0
//! LIB-032: the watch journal and the taste stay on this device, are per
//! profile, and feed the `Recommender` seam (hour context from the journal).

use std::fs;
use std::path::{Path, PathBuf};

use pa_library::open_in_memory;
use pa_library::rusqlite::Connection;
use pa_library::taste::{
    Candidate, DayPart, LocalMoment, NOT_INTERESTED, Outcome, Play, Reason, Recommender, Region,
    TasteRecommender, WatchContext, feature, forget, learn, recent, record_and_learn, taste,
    usual_at,
};

fn count(conn: &Connection, table: &str) -> i64 {
    conn.query_row(&format!("SELECT count(*) FROM {table}"), [], |r| r.get(0))
        .unwrap()
}

fn default_profile(conn: &Connection) -> i64 {
    conn.query_row("SELECT min(id) FROM profiles", [], |r| r.get(0))
        .unwrap()
}

fn kid_profile(conn: &Connection) -> i64 {
    conn.execute(
        "INSERT INTO profiles (sync_id, name, is_kid, created_at_ms, updated_at_ms) \
         VALUES ('kid', 'Kid', 1, 0, 0)",
        [],
    )
    .unwrap();
    conn.last_insert_rowid()
}

fn ctx(hour: u8, weekday: u8) -> WatchContext {
    WatchContext::of(
        LocalMoment {
            year: 2026,
            month: 6,
            day: 10,
            hour,
            weekday,
        },
        Region::Uk,
    )
    .unwrap()
}

fn play(profile: i64, work: &str, n: i64, hour: u8, watched: u64) -> Play {
    Play {
        profile_id: profile,
        media_key: format!("{work}:e{n}"),
        work_key: work.into(),
        started_at_ms: 1_000 * n,
        context: ctx(hour, 2),
        watched_ms: watched,
        duration_ms: Some(100),
    }
}

/// Every syncable table: what leaves the device goes through one of them.
const OUTBOXES: [&str; 2] = ["sync_outbox", "sync_folder_outbox"];

#[test]
fn journal_and_taste_never_reach_the_sync_outbox() {
    let mut conn = open_in_memory().unwrap();
    let p = default_profile(&conn);
    let before: Vec<i64> = OUTBOXES.iter().map(|t| count(&conn, t)).collect();
    let comedy = vec![feature("genre", "Comedy")];
    for n in 0..5 {
        record_and_learn(&mut conn, &play(p, "tmdb:tv:1", n, 20, 95), &comedy).unwrap();
    }
    learn(&conn, p, &[feature("genre", "Horror")], NOT_INTERESTED, 9).unwrap();
    forget(&conn, kid_profile(&conn)).unwrap();
    assert_eq!(count(&conn, "watch_journal"), 5);
    assert_eq!(count(&conn, "taste_weights"), 2);
    let after: Vec<i64> = OUTBOXES.iter().map(|t| count(&conn, t)).collect();
    assert_eq!(before, after, "the journal must not queue sync operations");
}

fn rust_files(dir: &Path, out: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for e in entries.flatten() {
        let path = e.path();
        if path.is_dir() {
            if path.file_name().is_some_and(|n| n == "target") {
                continue;
            }
            rust_files(&path, out);
        } else if path.extension().is_some_and(|x| x == "rs") {
            out.push(path);
        }
    }
}

/// Only pa-library touches the tables; code that talks to other devices,
/// the cloud or the server never touches the taste module at all.
#[test]
fn no_code_that_leaves_the_device_reads_the_journal() {
    let manifest = Path::new(env!("CARGO_MANIFEST_DIR"));
    let crates = manifest.parent().unwrap();
    let repo = crates.parent().unwrap().parent().unwrap();
    let off_device = [
        "pa-sync",
        "pa-cloud",
        "pa-remote",
        "pa-iroh",
        "pa-proxy",
        "pa-pairing",
        "pa-server-notice",
        "pa-plus-token",
        "pa-trakt",
        "pa-scrobble",
        "pa-log",
    ];
    let mut checked = 0;
    for entry in fs::read_dir(crates).unwrap().flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name == "pa-library" {
            continue;
        }
        let mut files = Vec::new();
        rust_files(&entry.path(), &mut files);
        for file in files {
            let text = fs::read_to_string(&file).unwrap_or_default();
            for table in ["watch_journal", "taste_weights"] {
                assert!(!text.contains(table), "{} names {table}", file.display());
            }
            if off_device.contains(&name.as_str()) {
                assert!(
                    !text.contains("taste::"),
                    "{} uses the on-device taste",
                    file.display()
                );
            }
            checked += 1;
        }
    }
    // The media server (server/) shares the library schema; it never reads
    // the journal either.
    let mut files = Vec::new();
    rust_files(&repo.join("server"), &mut files);
    for file in files {
        let text = fs::read_to_string(&file).unwrap_or_default();
        assert!(
            !text.contains("watch_journal") && !text.contains("taste::"),
            "{} reads the journal",
            file.display()
        );
        checked += 1;
    }
    assert!(checked > 100, "scanned only {checked} files");
}

#[test]
fn journal_keeps_the_context_and_outcome() {
    let conn = open_in_memory().unwrap();
    let p = default_profile(&conn);
    let mut first = play(p, "tmdb:movie:7", 1, 23, 10);
    first.context = WatchContext::of(
        LocalMoment {
            year: 2026,
            month: 12,
            day: 25,
            hour: 23,
            weekday: 5,
        },
        Region::Uk,
    )
    .unwrap();
    pa_library::taste::record(&conn, &first).unwrap();
    pa_library::taste::record(&conn, &play(p, "tmdb:movie:8", 2, 21, 99)).unwrap();
    let rows = recent(&conn, p, 10).unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].play.work_key, "tmdb:movie:8");
    assert_eq!(rows[0].outcome, Outcome::Finished);
    assert_eq!(rows[1].play, first);
    assert_eq!(rows[1].outcome, Outcome::Abandoned);
    assert_eq!(
        rows[1].play.context.holiday,
        Some(pa_library::taste::Holiday::Christmas)
    );
}

#[test]
fn hour_context_prefers_the_show_usually_started_now() {
    let mut conn = open_in_memory().unwrap();
    let p = default_profile(&conn);
    // Evenings: the sitcom; mornings: the news show. An abandoned evening
    // try of a drama does not make it «usual».
    for n in 0..4 {
        record_and_learn(&mut conn, &play(p, "tmdb:tv:sitcom", n, 20, 95), &[]).unwrap();
    }
    for n in 10..13 {
        record_and_learn(&mut conn, &play(p, "tmdb:tv:news", n, 8, 95), &[]).unwrap();
    }
    record_and_learn(&mut conn, &play(p, "tmdb:tv:drama", 20, 21, 5), &[]).unwrap();
    assert_eq!(
        usual_at(&conn, p, DayPart::Evening, false, 10).unwrap(),
        vec![("tmdb:tv:sitcom".to_owned(), 4)]
    );
    // Weekend evenings have no history yet.
    assert!(
        usual_at(&conn, p, DayPart::Evening, true, 10)
            .unwrap()
            .is_empty()
    );

    let list = [
        Candidate {
            work_key: "tmdb:tv:news".into(),
            features: vec![],
        },
        Candidate {
            work_key: "tmdb:tv:drama".into(),
            features: vec![],
        },
        Candidate {
            work_key: "tmdb:tv:sitcom".into(),
            features: vec![],
        },
    ];
    let evening = ctx(20, 3);
    let picks = TasteRecommender::load(&conn, p, &evening)
        .unwrap()
        .rank(&list, &evening);
    assert_eq!(picks[0].work_key, "tmdb:tv:sitcom");
    assert_eq!(picks[0].because, Some(Reason::Usual(DayPart::Evening)));
    let morning = ctx(8, 3);
    let picks = TasteRecommender::load(&conn, p, &morning)
        .unwrap()
        .rank(&list, &morning);
    assert_eq!(picks[0].work_key, "tmdb:tv:news");
}

#[test]
fn taste_is_learned_per_profile_and_forgotten() {
    let mut conn = open_in_memory().unwrap();
    let p = default_profile(&conn);
    let kid = kid_profile(&conn);
    let comedy = vec![feature("genre", "comedy")];
    let horror = vec![feature("genre", "horror")];
    for n in 0..3 {
        record_and_learn(&mut conn, &play(p, "tmdb:movie:1", n, 20, 95), &comedy).unwrap();
    }
    record_and_learn(&mut conn, &play(p, "tmdb:movie:2", 5, 20, 5), &horror).unwrap();
    record_and_learn(&mut conn, &play(kid, "tmdb:movie:3", 6, 10, 95), &horror).unwrap();

    let adult = taste(&conn, p).unwrap();
    assert_eq!(adult.weights["genre:comedy"], 3.0);
    assert_eq!(adult.weights["genre:horror"], -0.5);
    assert_eq!(taste(&conn, kid).unwrap().weights["genre:horror"], 1.0);

    // Weights are clamped.
    learn(&conn, p, &comedy, 1000.0, 0).unwrap();
    assert_eq!(
        taste(&conn, p).unwrap().weights["genre:comedy"],
        pa_library::taste::MAX_WEIGHT
    );

    forget(&conn, p).unwrap();
    assert!(taste(&conn, p).unwrap().weights.is_empty());
    assert!(recent(&conn, p, 10).unwrap().is_empty());
    assert_eq!(recent(&conn, kid, 10).unwrap().len(), 1);

    // Deleting a profile deletes its journal and taste.
    conn.execute("DELETE FROM profiles WHERE id = ?1", [kid])
        .unwrap();
    assert_eq!(count(&conn, "watch_journal"), 0);
    assert_eq!(count(&conn, "taste_weights"), 0);
}
