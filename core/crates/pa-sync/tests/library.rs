// SPDX-License-Identifier: MPL-2.0
//! LIB-011 integration: local progress changes queue sync ops, received ops
//! land in the library of the other device.

use std::sync::Arc;

use pa_library::progress::{self, PositionReport, Thresholds};
use pa_model::{MediaKey, MediaKind};
use pa_sync::skew::ClusterTime;
use pa_sync::{OpBody, Replica, outbox};

const T0: i64 = 1_763_000_000_000;

fn key() -> MediaKey {
    "tmdb:episode:1399:3:9".parse().unwrap()
}

fn report(position_ms: u64) -> PositionReport {
    PositionReport {
        profile_id: 1,
        key: key(),
        kind: MediaKind::Episode,
        position_ms,
        duration_ms: Some(3_000_000),
    }
}

fn queued_ops(conn: &pa_library::rusqlite::Connection) -> Vec<OpBody> {
    outbox::due(conn, i64::MAX, 100)
        .unwrap()
        .into_iter()
        .map(|p| p.op.body)
        .collect()
}

#[test]
fn local_changes_enqueue_ops() {
    let mut db = pa_library::open_in_memory().unwrap();
    let mut phone = Replica::new("phone").unwrap();
    let th = Thresholds::default();
    progress::report_position(&mut db, &mut phone, &th, &report(600_000), T0).unwrap();
    progress::report_position(&mut db, &mut phone, &th, &report(2_900_000), T0 + 10_000).unwrap();
    progress::mark_unwatched(&mut db, &mut phone, 1, &key(), T0 + 20_000).unwrap();
    let ops = queued_ops(&db);
    let names: Vec<_> = ops
        .iter()
        .map(|b| match b {
            OpBody::ProgressUpsert { position_ms, .. } => format!("upsert {position_ms}"),
            OpBody::Watched { .. } => "watched".to_owned(),
            OpBody::Unwatch { .. } => "unwatch".to_owned(),
            other => panic!("unexpected {other:?}"),
        })
        .collect();
    assert_eq!(
        names,
        [
            "upsert 600000",
            "upsert 2900000",
            "watched",
            "unwatch",
            "upsert 0"
        ]
    );
    assert!(matches!(&ops[0], OpBody::ProgressUpsert { profile, .. } if profile == "default"));
    // The replica state agrees with the table.
    assert!(!phone.state().is_watched("default", &key()));
    let item = progress::get(&db, 1, &key()).unwrap().unwrap();
    assert!(!item.watched);
    assert_eq!(item.device_id, "phone");
}

#[test]
fn received_ops_update_the_other_library_in_any_order() {
    let mut phone_db = pa_library::open_in_memory().unwrap();
    let mut phone = Replica::new("phone").unwrap();
    let th = Thresholds::default();
    progress::report_position(&mut phone_db, &mut phone, &th, &report(600_000), T0).unwrap();
    progress::report_position(
        &mut phone_db,
        &mut phone,
        &th,
        &report(2_900_000),
        T0 + 10_000,
    )
    .unwrap();
    let ops: Vec<_> = outbox::due(&phone_db, i64::MAX, 100)
        .unwrap()
        .into_iter()
        .map(|p| p.op)
        .collect();

    for order in [ops.clone(), ops.iter().rev().cloned().collect()] {
        let tv_db = pa_library::open_in_memory().unwrap();
        let mut tv = Replica::new("tv").unwrap();
        for op in &order {
            tv.receive_into(&tv_db, op, T0 + 20_000).unwrap();
            // Duplicates change nothing.
            assert!(!tv.receive_into(&tv_db, op, T0 + 20_000).unwrap());
        }
        let item = progress::get(&tv_db, 1, &key()).unwrap().unwrap();
        assert_eq!(item.position_ms, 2_900_000);
        assert!(item.watched);
        assert_eq!(item.device_id, "phone");
        // Received ops are not queued again.
        assert_eq!(outbox::len(&tv_db).unwrap(), 0);
    }
}

#[test]
fn a_late_unwatch_from_another_device_clears_watched() {
    let mut phone_db = pa_library::open_in_memory().unwrap();
    let mut tv_db = pa_library::open_in_memory().unwrap();
    let mut phone = Replica::new("phone").unwrap();
    let mut tv = Replica::new("tv").unwrap();
    let th = Thresholds::default();
    progress::report_position(&mut phone_db, &mut phone, &th, &report(2_900_000), T0).unwrap();
    for p in outbox::due(&phone_db, i64::MAX, 100).unwrap() {
        tv.receive_into(&tv_db, &p.op, T0 + 1).unwrap();
        outbox::ack(&phone_db, p.op.op_id).unwrap();
    }
    progress::mark_unwatched(&mut tv_db, &mut tv, 1, &key(), T0 + 5_000).unwrap();
    for p in outbox::due(&tv_db, i64::MAX, 100).unwrap() {
        phone.receive_into(&phone_db, &p.op, T0 + 6_000).unwrap();
    }
    let item = progress::get(&phone_db, 1, &key()).unwrap().unwrap();
    assert!(!item.watched);
    assert_eq!(item.position_ms, 0);
    assert_eq!(item.device_id, "tv");
}

#[test]
fn twitch_favorites_sync_as_follow_ops() {
    use pa_library::twitch::{self, FavoriteSource};

    const CHANNEL: &str = "141981764";
    let mut phone_db = pa_library::open_in_memory().unwrap();
    let tv_db = pa_library::open_in_memory().unwrap();
    let mut phone = Replica::new("phone").unwrap();
    let mut tv = Replica::new("tv").unwrap();
    let mut follow = |db: &mut pa_library::rusqlite::Connection, on: bool, at: i64| {
        twitch::set_favorite(db, &mut phone, 1, CHANNEL, FavoriteSource::Local, on, at).unwrap()
    };

    // A local favourite, no Twitch login: one `twitch_follow.set` op; the
    // same state again syncs nothing.
    assert!(follow(&mut phone_db, true, T0));
    assert!(!follow(&mut phone_db, true, T0 + 1));
    assert_eq!(
        queued_ops(&phone_db),
        [OpBody::TwitchFollow {
            profile: "default".into(),
            channel_id: CHANNEL.into(),
            followed: true,
        }]
    );
    for p in outbox::due(&phone_db, i64::MAX, 100).unwrap() {
        assert!(tv.receive_into(&tv_db, &p.op, T0 + 10).unwrap());
        outbox::ack(&phone_db, p.op.op_id).unwrap();
    }
    let favs = twitch::favorites(&tv_db, 1).unwrap();
    assert_eq!(favs.len(), 1);
    assert_eq!(favs[0].user_id, CHANNEL);
    assert_eq!(favs[0].source, FavoriteSource::Local);

    // Unfollow on the phone removes it on the TV.
    assert!(follow(&mut phone_db, false, T0 + 20));
    for p in outbox::due(&phone_db, i64::MAX, 100).unwrap() {
        assert!(tv.receive_into(&tv_db, &p.op, T0 + 30).unwrap());
    }
    assert!(twitch::favorites(&tv_db, 1).unwrap().is_empty());
    assert_eq!(outbox::len(&tv_db).unwrap(), 0);
}

/// BUG-232: any order of the same ops, with a restart after every op, gives
/// the same row.
#[test]
fn any_order_and_a_restart_give_the_same_library() {
    use pa_sync::{Hlc, Op, OpId};
    let op = |device: &str, wall_ms: u64, counter: u32, body: OpBody| Op {
        op_id: OpId::new_v7(),
        hlc: Hlc {
            wall_ms,
            counter,
            device: device.to_owned(),
        },
        aliases: Vec::new(),
        body,
    };
    let position = |position_ms: u64| OpBody::ProgressUpsert {
        profile: "default".to_owned(),
        key: key(),
        kind: MediaKind::Episode,
        position_ms,
        duration_ms: Some(3_000_000),
    };
    let watched = || OpBody::Watched {
        profile: "default".to_owned(),
        key: key(),
    };
    let unwatch = || OpBody::Unwatch {
        profile: "default".to_owned(),
        key: key(),
    };
    let t = u64::try_from(T0).unwrap();
    let sets = [
        // Unwatched at 20, a position at 30: the position must not hold it back.
        vec![
            op("phone", t + 10, 0, watched()),
            op("tv", t + 20, 0, unwatch()),
            op("phone", t + 30, 0, position(700_000)),
        ],
        // One millisecond: the counter, then the device decides.
        vec![
            op("phone", t, 1, position(100_000)),
            op("phone", t, 2, position(200_000)),
            op("tv", t, 1, position(300_000)),
            op("tv", t, 0, watched()),
        ],
        // The mark is gone before anything was played here.
        vec![op("tv", t, 0, watched()), op("phone", t + 5, 0, unwatch())],
        vec![
            op("tv", t + 40, 0, watched()),
            op("phone", t + 10, 0, unwatch()),
            op("phone", t + 10, 1, position(0)),
            op("tv", t + 40, 1, position(2_950_000)),
        ],
    ];
    for ops in sets {
        let mut rows = Vec::new();
        for order in permutations(ops.len()) {
            let db = pa_library::open_in_memory().unwrap();
            for &i in &order {
                // A new replica knows nothing of the ops before it.
                let mut tablet = Replica::new("tablet").unwrap();
                tablet.receive_into(&db, &ops[i], T0 + 1_000).unwrap();
                assert!(!tablet.receive_into(&db, &ops[i], T0 + 1_000).unwrap());
            }
            rows.push((order, progress::get(&db, 1, &key()).unwrap().unwrap()));
        }
        for (order, row) in &rows {
            assert_eq!(row, &rows[0].1, "order {order:?} of {ops:?}");
        }
    }
}

fn permutations(n: usize) -> Vec<Vec<usize>> {
    if n == 0 {
        return vec![Vec::new()];
    }
    let mut all = Vec::new();
    for p in permutations(n - 1) {
        for at in 0..=p.len() {
            let mut q = p.clone();
            q.insert(at, n - 1);
            all.push(q);
        }
    }
    all
}

/// BUG-232: the maker of a change shows the same row as the others, also
/// when its clock is wrong.
#[test]
fn the_device_that_made_the_change_agrees_with_the_others() {
    let mut phone_db = pa_library::open_in_memory().unwrap();
    // The clock of the phone is at T0, not a year later: nothing here is an import.
    let time = ClusterTime::with_clock(Arc::new(|| T0.cast_unsigned()));
    let mut phone = Replica::with_time("phone", time).unwrap();
    let th = Thresholds::default();
    progress::report_position(&mut phone_db, &mut phone, &th, &report(2_900_000), T0).unwrap();
    progress::hide_from_continue(&phone_db, 1, &key(), T0 + 5).unwrap();
    // The clock went back: the ops still order after the ones before.
    progress::mark_unwatched(&mut phone_db, &mut phone, 1, &key(), T0 - 60_000).unwrap();
    progress::report_position(
        &mut phone_db,
        &mut phone,
        &th,
        &report(600_000),
        T0 - 50_000,
    )
    .unwrap();
    let tv_db = pa_library::open_in_memory().unwrap();
    let mut tv = Replica::new("tv").unwrap();
    for p in outbox::due(&phone_db, i64::MAX, 100).unwrap().iter().rev() {
        tv.receive_into(&tv_db, &p.op, T0 + 10).unwrap();
    }
    let here = progress::get(&phone_db, 1, &key()).unwrap().unwrap();
    assert_eq!(here, progress::get(&tv_db, 1, &key()).unwrap().unwrap());
    assert!(!here.watched);
    assert_eq!(here.position_ms, 600_000);
    // Played again: back in the row, whatever the clock says.
    let row = progress::continue_watching(&phone_db, &th, 1, &Default::default()).unwrap();
    assert_eq!(row.len(), 1);
}

/// BUG-232: a row of the version before has one time for both parts; so has
/// a row changed while sync was off.
#[test]
fn a_row_without_parts_counts_with_its_own_time() {
    use pa_library::progress::LocalOnly;
    let th = Thresholds::default();
    let from_phone = |at: i64, play: bool| {
        let mut db = pa_library::open_in_memory().unwrap();
        let mut phone = Replica::new("phone").unwrap();
        if play {
            progress::report_position(&mut db, &mut phone, &th, &report(100_000), at).unwrap();
        } else {
            progress::report_position(&mut db, &mut phone, &th, &report(2_900_000), at).unwrap();
            progress::mark_unwatched(&mut db, &mut phone, 1, &key(), at + 1).unwrap();
        }
        outbox::due(&db, i64::MAX, 100).unwrap()
    };
    let mut db = pa_library::open_in_memory().unwrap();
    let mut tv = Replica::new("tv").unwrap();
    let mut off = LocalOnly::new("tv");
    progress::report_position(&mut db, &mut off, &th, &report(2_900_000), T0).unwrap();
    // Older changes of others lose to it.
    for p in from_phone(T0 - 100, false)
        .iter()
        .chain(&from_phone(T0 - 50, true))
    {
        tv.receive_into(&db, &p.op, T0 + 1).unwrap();
    }
    let item = progress::get(&db, 1, &key()).unwrap().unwrap();
    assert!(item.watched);
    assert_eq!((item.position_ms, item.updated_at_ms), (2_900_000, T0));
    // A newer position wins and leaves the mark.
    for p in from_phone(T0 + 50, true) {
        tv.receive_into(&db, &p.op, T0 + 100).unwrap();
    }
    let item = progress::get(&db, 1, &key()).unwrap().unwrap();
    assert!(item.watched);
    assert_eq!(item.position_ms, 100_000);
    // Changed with sync off after that: the change is not lost.
    progress::mark_unwatched(&mut db, &mut off, 1, &key(), T0 + 200).unwrap();
    for p in from_phone(T0 + 150, true) {
        tv.receive_into(&db, &p.op, T0 + 300).unwrap();
    }
    let item = progress::get(&db, 1, &key()).unwrap().unwrap();
    assert!(!item.watched);
    assert_eq!(item.position_ms, 0);
}

/// BUG-232: progress of a profile that is not here yet waits for it.
#[test]
fn progress_waits_for_its_profile() {
    use pa_library::progress_parts;
    let mut phone_db = pa_library::open_in_memory().unwrap();
    phone_db
        .execute("UPDATE profiles SET sync_id = 'kid' WHERE id = 1", [])
        .unwrap();
    let mut phone = Replica::new("phone").unwrap();
    let th = Thresholds::default();
    progress::report_position(&mut phone_db, &mut phone, &th, &report(2_900_000), T0).unwrap();
    let tv_db = pa_library::open_in_memory().unwrap();
    let mut tv = Replica::new("tv").unwrap();
    for p in outbox::due(&phone_db, i64::MAX, 100).unwrap() {
        tv.receive_into(&tv_db, &p.op, T0 + 1).unwrap();
    }
    assert_eq!(progress_parts::write_waiting(&tv_db).unwrap(), 0);
    tv_db
        .execute("UPDATE profiles SET sync_id = 'kid' WHERE id = 1", [])
        .unwrap();
    assert_eq!(progress_parts::write_waiting(&tv_db).unwrap(), 1);
    assert_eq!(
        progress::get(&tv_db, 1, &key()).unwrap(),
        progress::get(&phone_db, 1, &key()).unwrap()
    );
    assert_eq!(progress_parts::write_waiting(&tv_db).unwrap(), 0);
}

/// BUG-232: the library of the version before, opened by this one.
#[test]
fn rows_of_the_version_before_keep_their_time() {
    use pa_sync::{Hlc, Op, OpId};
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("library.db");
    let mut old = pa_library::rusqlite::Connection::open(&path).unwrap();
    pa_library::configure(&mut old).unwrap();
    // The last migration before `progress_parts`.
    let before = pa_library::MIGRATIONS
        .iter()
        .map(|m| m.version)
        .rfind(|v| *v < 202702051000)
        .unwrap();
    pa_library::migrate_until(&mut old, Some(before)).unwrap();
    let t = u64::try_from(T0).unwrap();
    // As it was before the migration: rows, no parts.
    old.execute_batch(&format!(
        "INSERT INTO progress (profile_id, media_key, source_type, position_ms, duration_ms,
                               watched, updated_at_ms, device_id) VALUES
             (1, 'tmdb:movie:1', 'movie', 7000000, 8000000, 1, {T0}, 'tv'),
             (1, 'tmdb:movie:2', 'movie', 0, 8000000, 0, {T0}, 'tv'),
             (1, 'tmdb:movie:3', 'movie', 500000, 8000000, 0, {T0}, 'tv');"
    ))
    .unwrap();
    drop(old);

    let mut db = pa_library::open(&path).unwrap();
    let movie = |id: u32| -> MediaKey { format!("tmdb:movie:{id}").parse().unwrap() };
    let get = |db: &pa_library::rusqlite::Connection, id| {
        let item = progress::get(db, 1, &movie(id)).unwrap().unwrap();
        (item.watched, item.position_ms)
    };
    let mark = |id: u32, wall_ms: u64, watched: bool| Op {
        op_id: OpId::new_v7(),
        hlc: Hlc {
            wall_ms,
            counter: 0,
            device: "phone".to_owned(),
        },
        aliases: Vec::new(),
        body: if watched {
            OpBody::Watched {
                profile: "default".to_owned(),
                key: movie(id),
            }
        } else {
            OpBody::Unwatch {
                profile: "default".to_owned(),
                key: movie(id),
            }
        },
    };
    assert_eq!(get(&db, 1), (true, 7_000_000));
    let mut tablet = Replica::new("tablet").unwrap();
    // Older marks do not undo what the rows say.
    tablet
        .receive_into(&db, &mark(1, t - 10, false), T0)
        .unwrap();
    tablet
        .receive_into(&db, &mark(2, t - 10, true), T0)
        .unwrap();
    assert_eq!(get(&db, 1), (true, 7_000_000));
    assert_eq!(get(&db, 2), (false, 0));
    // A row that was only played says nothing about the mark.
    tablet
        .receive_into(&db, &mark(3, t - 10, true), T0)
        .unwrap();
    assert_eq!(get(&db, 3), (true, 500_000));
    // Played here later: the mark keeps the time of the old row, so one
    // taken back in between still wins.
    let again = PositionReport {
        key: movie(1),
        kind: MediaKind::Movie,
        ..report(100_000)
    };
    progress::report_position(
        &mut db,
        &mut tablet,
        &Thresholds::default(),
        &again,
        T0 + 100,
    )
    .unwrap();
    tablet
        .receive_into(&db, &mark(1, t + 50, false), T0 + 200)
        .unwrap();
    assert_eq!(get(&db, 1), (false, 100_000));
}

/// BUG-725: an op the library could not take the first time is written when
/// it comes again, though the state in memory knows it already.
#[test]
fn a_follow_the_library_refused_is_written_the_second_time() {
    let db = pa_library::open_in_memory().unwrap();
    let (mut phone, mut tv) = (Replica::new("phone").unwrap(), Replica::new("tv").unwrap());
    let profile: String = db
        .query_row("SELECT sync_id FROM profiles WHERE id = 1", [], |r| {
            r.get(0)
        })
        .unwrap();
    let body = OpBody::TwitchFollow {
        profile,
        channel_id: "12345".into(),
        followed: true,
    };
    let other = pa_library::open_in_memory().unwrap();
    let op = phone.record(&other, body, 1_763_000_000_000).unwrap();
    db.execute_batch(
        "CREATE TEMP TRIGGER held BEFORE INSERT ON twitch_favorites
         BEGIN SELECT RAISE(ABORT, 'held'); END;",
    )
    .unwrap();
    assert!(tv.receive_into(&db, &op, 1_763_000_000_100).is_err());
    db.execute_batch("DROP TRIGGER held").unwrap();
    assert!(tv.receive_into(&db, &op, 1_763_000_000_200).unwrap());
    let n: i64 = db
        .query_row("SELECT count(*) FROM twitch_favorites", [], |r| r.get(0))
        .unwrap();
    assert_eq!(n, 1);
    assert!(!tv.receive_into(&db, &op, 1_763_000_000_300).unwrap());
}
