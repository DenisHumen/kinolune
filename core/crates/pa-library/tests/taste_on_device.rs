// SPDX-License-Identifier: MPL-2.0
//! DSN-018, LIB-032: the file of the recommendations stays on this device,
//! is per profile, and forgets for good.

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

use pa_library::taste::{Feedback, Play, TasteStore};

const DAY: i64 = 86_400_000;
const NOW: i64 = 1_798_000_000_000;

fn play(profile: &str, work: &str, at: i64) -> Play {
    Play {
        id: 0,
        profile: profile.into(),
        media_key: format!("{work}:e1"),
        work_key: work.into(),
        series: true,
        started_at_ms: at,
        utc_offset_min: 120,
        reported_at_ms: at,
        start_position_ms: 0,
        position_ms: 0,
        furthest_ms: 0,
        watched_ms: 0,
        duration_ms: None,
        features: vec!["genre:comedy".into()],
    }
}

fn dislike(work: &str) -> Feedback {
    Feedback {
        work_key: work.into(),
        similar: true,
        at_ms: NOW,
        features: vec!["genre:horror".into()],
    }
}

/// The file of a library in `dir`, with something of two profiles.
fn filled(dir: &Path) -> (PathBuf, TasteStore) {
    let path = TasteStore::path_of(&dir.join("library.db"));
    let mut store = TasteStore::open(&path).unwrap();
    for profile in ["me", "kid"] {
        for i in 0..50 {
            let work = format!("tmdb:tv:{profile}{i}");
            store.begin(&play(profile, &work, NOW - i * DAY)).unwrap();
        }
        store.dislike(profile, &dislike("tmdb:movie:bad")).unwrap();
        store
            .note_shown(profile, &["tmdb:movie:shown".into()], 5)
            .unwrap();
    }
    (path, store)
}

#[test]
fn the_journal_is_not_in_the_library_database() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let conn = pa_library::open(&db).unwrap();
    let (path, _store) = filled(dir.path());
    assert_eq!(path, dir.path().join("taste").join("taste.db"));
    let mut outboxes = 0;
    for table in [
        "watch_journal",
        "taste_weights",
        "sync_outbox",
        "sync_folder_outbox",
    ] {
        let n: i64 = conn
            .query_row(&format!("SELECT count(*) FROM {table}"), [], |r| r.get(0))
            .unwrap();
        assert_eq!(n, 0, "{table}");
        outboxes += 1;
    }
    assert_eq!(outboxes, 4);
    // The daily copy has no trace of it either.
    let copy =
        pa_library::backups::make_copy(&conn, &db, pa_library::backups::CopyKind::Daily).unwrap();
    let bytes = fs::read(copy).unwrap();
    assert!(!bytes.windows(10).any(|w| w == b"tmdb:tv:me"));
}

#[test]
fn clearing_leaves_nothing_in_the_bytes() {
    let dir = tempfile::tempdir().unwrap();
    let (path, mut store) = filled(dir.path());
    let has = |what: &str| {
        let files = fs::read_dir(path.parent().unwrap()).unwrap();
        files.flatten().any(|f| {
            let bytes = fs::read(f.path()).unwrap();
            bytes.windows(what.len()).any(|w| w == what.as_bytes())
        })
    };
    assert!(has("tmdb:tv:me7") && has("tmdb:tv:kid7"));
    store.clear("me", NOW).unwrap();
    assert!(!has("tmdb:tv:me"), "secure_delete overwrites");
    assert!(has("tmdb:tv:kid7"), "the other profile keeps its own");
    assert!(store.plays("me").unwrap().is_empty());
    assert!(store.feedback("me").unwrap().is_empty());
    assert!(store.shown("me").unwrap().is_empty());
    assert_eq!(store.cleared_at("me").unwrap(), Some(NOW));
    assert_eq!(store.plays("kid").unwrap().len(), 50);

    // A profile that is gone, and everything too old, goes on opening.
    drop(store);
    let mut store = TasteStore::open(&path).unwrap();
    let known = HashSet::from(["me".to_owned()]);
    store
        .begin(&play("me", "tmdb:tv:old", NOW - 401 * DAY))
        .unwrap();
    store.begin(&play("me", "tmdb:tv:new", NOW)).unwrap();
    store.tidy(&known, NOW).unwrap();
    assert!(!has("tmdb:tv:kid") && !has("tmdb:movie:bad"));
    assert!(!has("tmdb:tv:old") && has("tmdb:tv:new"));
}

#[test]
fn a_broken_file_starts_anew() {
    let dir = tempfile::tempdir().unwrap();
    let (path, store) = filled(dir.path());
    drop(store);
    for broken in [&b"not a database at all, just some text"[..], b""] {
        fs::write(&path, broken).unwrap();
        let store = TasteStore::open(&path).unwrap();
        assert!(store.plays("me").unwrap().is_empty());
        store.begin(&play("me", "tmdb:tv:1", NOW)).unwrap();
    }
    // Of a newer version of the app.
    let conn = pa_library::rusqlite::Connection::open(&path).unwrap();
    conn.pragma_update(None, "user_version", 99).unwrap();
    drop(conn);
    assert!(
        TasteStore::open(&path)
            .unwrap()
            .plays("me")
            .unwrap()
            .is_empty()
    );
}

#[test]
fn undo_brings_back_exactly_what_was() {
    let store = TasteStore::open_in_memory().unwrap();
    store.dislike("me", &dislike("a")).unwrap();
    store.dislike("me", &dislike("b")).unwrap();
    store.dislike("kid", &dislike("a")).unwrap();
    assert_eq!(store.undislike("me", Some(&["a".into()])).unwrap(), 1);
    assert_eq!(store.undislike("me", Some(&["a".into()])).unwrap(), 0);
    assert_eq!(store.feedback("me").unwrap(), [dislike("b")]);
    assert_eq!(store.undislike("me", None).unwrap(), 1);
    assert_eq!(store.feedback("kid").unwrap().len(), 1);
}

#[test]
fn days_on_the_screen_are_counted_once_a_day() {
    let mut store = TasteStore::open_in_memory().unwrap();
    let key = ["a".to_owned()];
    for day in [10, 10, 11, 13] {
        store.note_shown("me", &key, day).unwrap();
    }
    assert_eq!(store.shown("me").unwrap()["a"].days, 3);
    // Two weeks of rest, and it is new again.
    store.note_shown("me", &key, 27).unwrap();
    assert_eq!(store.shown("me").unwrap()["a"].days, 1);
}

#[test]
fn personal_media_is_forgotten_for_everybody() {
    let mut store = TasteStore::open_in_memory().unwrap();
    for p in ["me", "kid"] {
        store.begin(&play(p, "home", NOW)).unwrap();
        store.begin(&play(p, "film", NOW)).unwrap();
        store.dislike(p, &dislike("home")).unwrap();
    }
    let home: Vec<_> = store
        .keys()
        .unwrap()
        .into_iter()
        .filter(|(work, _)| work == "home")
        .collect();
    assert_eq!(home.len(), 2);
    store.forget(&home).unwrap();
    for p in ["me", "kid"] {
        let left = store.plays(p).unwrap();
        assert_eq!(left.len(), 1);
        assert_eq!(left[0].work_key, "film");
        assert!(store.feedback(p).unwrap().is_empty());
    }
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

/// Only pa-library knows the tables and the file; code that talks to other devices,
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
            for table in ["watch_journal", "taste_weights", "taste.db"] {
                assert!(!text.contains(table), "{} names {table}", file.display());
            }
            if off_device.contains(&name.as_str()) {
                assert!(
                    !text.contains("taste::") && !text.contains("for_you"),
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
            !text.contains("watch_journal")
                && !text.contains("taste::")
                && !text.contains("set_recommendations")
                && !text.contains("watch_begin"),
            "{} reads the journal",
            file.display()
        );
        checked += 1;
    }
    assert!(checked > 100, "scanned only {checked} files");
}

/// Android copies the files of an app to Google and to a new phone; the
/// folder of the recommendations is taken out of every such copy.
#[test]
fn system_backups_of_android_leave_the_folder_out() {
    let res = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../clients/flutter/app/android/app/src/main/res/xml");
    let folder = TasteStore::path_of(Path::new("/files/library.db"));
    let folder = folder.parent().unwrap().file_name().unwrap();
    let rule = format!(
        "<exclude domain=\"file\" path=\"{}\" />",
        folder.to_str().unwrap()
    );
    for (file, copies) in [("backup_rules.xml", 1), ("data_extraction_rules.xml", 2)] {
        let text = fs::read_to_string(res.join(file)).unwrap();
        assert_eq!(text.matches(&rule).count(), copies, "{file}");
    }
}
