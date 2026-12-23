// SPDX-License-Identifier: MPL-2.0
//! BUG-232 done-when: two devices that got the same ops, each in its own
//! order and with the app started anew halfway, show the same progress; also
//! when the progress of a profile came before the profile.

use pa_catalog::{Catalog, ProfileSettings};
use pa_library::progress;
use pa_model::{MediaKey, MediaKind, PlaybackItem};
use pa_sync::{Hlc, Op, OpBody, OpId};

const T0: u64 = 1_763_000_000_000;

fn key(id: u32) -> MediaKey {
    format!("tmdb:movie:{id}").parse().unwrap()
}

fn op(device: &str, at: u64, body: OpBody) -> Op {
    Op {
        op_id: OpId::new_v7(),
        hlc: Hlc {
            wall_ms: T0 + at,
            counter: 0,
            device: device.to_owned(),
        },
        aliases: Vec::new(),
        body,
    }
}

fn ops_of(profile: &str) -> Vec<Op> {
    let watched = |id| OpBody::Watched {
        profile: profile.to_owned(),
        key: key(id),
    };
    let unwatch = |id| OpBody::Unwatch {
        profile: profile.to_owned(),
        key: key(id),
    };
    let position = |id, position_ms| OpBody::ProgressUpsert {
        profile: profile.to_owned(),
        key: key(id),
        kind: MediaKind::Movie,
        position_ms,
        duration_ms: Some(8_000_000),
    };
    vec![
        op("phone", 10, watched(603)),
        op("tv", 20, unwatch(603)),
        op("phone", 30, position(603, 700_000)),
        op("tv", 40, watched(604)),
        op("phone", 15, position(604, 300_000)),
        op("phone", 50, unwatch(604)),
        op("tv", 45, position(604, 900_000)),
        op("tv", 5, watched(605)),
    ]
}

/// Applies `ops` with the app started anew after every third one.
fn library(name: &str, ops: &[&Op], profile: &str) -> Vec<PlaybackItem> {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    for run in ops.chunks(3) {
        let cat = Catalog::open(&db).unwrap();
        cat.enable_sync(name).unwrap();
        for op in run {
            cat.apply_remote(op).unwrap();
        }
    }
    let conn = pa_library::open(&db).unwrap();
    let id: i64 = conn
        .query_row(
            "SELECT id FROM profiles WHERE sync_id = ?1",
            [profile],
            |r| r.get(0),
        )
        .unwrap();
    [603, 604, 605]
        .map(|k| progress::get(&conn, id, &key(k)).unwrap().unwrap())
        .to_vec()
}

fn check(rows: &[PlaybackItem]) {
    let state: Vec<_> = rows.iter().map(|r| (r.watched, r.position_ms)).collect();
    assert_eq!(state, [(false, 700_000), (false, 900_000), (true, 0)]);
}

#[test]
fn two_devices_with_the_same_ops_show_the_same() {
    let ops = ops_of("default");
    let there: Vec<&Op> = ops.iter().collect();
    let back: Vec<&Op> = ops.iter().rev().collect();
    let mixed: Vec<&Op> = [6, 2, 5, 0, 7, 3, 1, 4].iter().map(|&i| &ops[i]).collect();
    let first = library("laptop", &there, "default");
    check(&first);
    assert_eq!(first, library("tablet", &back, "default"));
    assert_eq!(first, library("tablet", &mixed, "default"));
}

#[test]
fn progress_that_came_before_its_profile_is_kept() {
    // The phone makes the profile.
    let dir = tempfile::tempdir().unwrap();
    let phone = Catalog::open(dir.path().join("library.db")).unwrap();
    phone.enable_sync("phone").unwrap();
    phone
        .create_profile(
            &ProfileSettings {
                name: "Kid".to_owned(),
                ..Default::default()
            },
            None,
        )
        .unwrap();
    let (made, profile) = phone
        .pending_ops(100)
        .unwrap()
        .into_iter()
        .find_map(|o| match &o.body {
            OpBody::ProfileUpsert {
                profile, config, ..
            } if config.contains("Kid") => {
                let profile = profile.clone();
                Some((o, profile))
            }
            _ => None,
        })
        .unwrap();
    let ops = ops_of(&profile);
    let mut first: Vec<&Op> = vec![&made];
    first.extend(&ops);
    let mut last: Vec<&Op> = ops.iter().rev().collect();
    last.push(&made);
    let rows = library("laptop", &first, &profile);
    check(&rows);
    assert_eq!(rows, library("tablet", &last, &profile));
}
