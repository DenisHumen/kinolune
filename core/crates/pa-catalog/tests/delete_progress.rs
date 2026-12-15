// SPDX-License-Identifier: MPL-2.0
//! LIB-033: deleting media (LIB-029) keeps the watch history: here and on
//! the other devices of the profile the position and "watched" stay, the
//! deleted item leaves "Continue watching" here (it is gone), and the same
//! file found again later has its progress back.

use std::path::Path;

use pa_catalog::pa_sync::OpBody;
use pa_catalog::{Catalog, ItemRef};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

/// A catalog over the same files on every "device": same fingerprints,
/// same `file:` keys.
fn device(dir: &Path, device_id: &str) -> Catalog {
    let root = dir.join("media");
    media(&root, "Movies/The Matrix (1999)/The Matrix (1999).mkv", 2);
    media(&root, "Movies/Arrival 2016.mkv", 5);
    media(
        &root,
        "Shows/Dark/Season 1/Dark.S01E01.Secrets.1080p.mkv",
        3,
    );
    media(&root, "Shows/Dark/Season 1/Dark.S01E02.Lies.1080p.mkv", 4);
    let cat = Catalog::open(dir.join("db/library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    cat.enable_sync(device_id).unwrap();
    cat
}

/// Moves the queued ops of `from` to `to`; returns them.
fn pass(from: &Catalog, to: &Catalog) -> Vec<OpBody> {
    let mut bodies = Vec::new();
    for op in from.pending_ops(512).unwrap() {
        to.apply_remote(&op).unwrap();
        from.ack_op(op.op_id).unwrap();
        bodies.push(op.body);
    }
    bodies
}

fn movie(cat: &Catalog, title: &str) -> ItemRef {
    cat.movies()
        .unwrap()
        .into_iter()
        .find(|m| m.title.contains(title))
        .unwrap_or_else(|| panic!("no {title}"))
        .id
}

fn episodes(cat: &Catalog) -> Vec<ItemRef> {
    let show = cat.shows().unwrap()[0].id;
    let mut eps = cat.episodes(show).unwrap();
    eps.sort_by_key(|e| e.episode);
    eps.iter().map(|e| e.id).collect()
}

/// (position, watched) of an item; (0, false) without progress.
fn state(cat: &Catalog, item: ItemRef) -> (i64, bool) {
    cat.progress(item)
        .unwrap()
        .map_or((0, false), |p| (p.position_ms, p.watched))
}

fn in_continue(cat: &Catalog, item: ItemRef) -> bool {
    cat.continue_watching(50)
        .unwrap()
        .iter()
        .any(|c| c.item.id == item)
}

#[test]
fn deleted_media_keep_their_history_on_every_device() {
    let (da, db) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let a = device(da.path(), "phone");
    let b = device(db.path(), "tv");
    let (matrix_a, arrival_a) = (movie(&a, "Matrix"), movie(&a, "Arrival"));
    let eps_a = episodes(&a);
    a.save_progress(matrix_a, 3_000_000, 6_000_000, 1_000, false)
        .unwrap();
    a.save_progress(arrival_a, 1_000_000, 6_000_000, 1_000, false)
        .unwrap();
    a.save_progress(eps_a[0], 0, 3_000_000, 1_000, true)
        .unwrap();
    pass(&a, &b);
    let (matrix_b, eps_b) = (movie(&b, "Matrix"), episodes(&b));

    let r = a.delete_items(&[matrix_a, eps_a[0]], false).unwrap();
    assert_eq!(r.removed, 2, "{r:?}");
    assert!(a.movies().unwrap().iter().all(|m| m.id != matrix_a));
    assert!(!in_continue(&a, matrix_a));

    // No "Mark unwatched" goes out: the TV keeps everything.
    let ops = pass(&a, &b);
    assert!(
        !ops.iter().any(|o| matches!(o, OpBody::Unwatch { .. })),
        "{ops:?}"
    );
    assert_eq!(state(&b, matrix_b), (3_000_000, false));
    assert!(in_continue(&b, matrix_b));
    assert!(state(&b, eps_b[0]).1);
    assert_eq!(state(&a, arrival_a), (1_000_000, false));
}

#[test]
fn the_same_file_found_again_has_its_progress_back() {
    let d = tempfile::tempdir().unwrap();
    let a = device(d.path(), "phone");
    a.disable_sync().unwrap();
    let matrix = movie(&a, "Matrix");
    a.save_progress(matrix, 3_000_000, 6_000_000, 1_000, false)
        .unwrap();
    let ep = episodes(&a)[0];
    a.save_progress(ep, 0, 3_000_000, 1_000, true).unwrap();
    a.delete_items(&[matrix, ep], true).unwrap();
    // The deleted film leaves "Continue watching" (episode 2 may be next).
    assert!(!in_continue(&a, matrix));

    // Years later: the same files again, another folder.
    let root = d.path().join("media");
    media(&root, "New/The Matrix (1999).mkv", 2);
    media(&root, "New/Dark.S01E01.Secrets.1080p.mkv", 3);
    a.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let again = movie(&a, "Matrix");
    assert_eq!(state(&a, again), (3_000_000, false));
    assert!(in_continue(&a, again));
    let ep_again = episodes(&a)[0];
    assert!(state(&a, ep_again).1);
}

#[test]
fn mark_unwatched_still_forgets() {
    let d = tempfile::tempdir().unwrap();
    let a = device(d.path(), "phone");
    a.disable_sync().unwrap();
    let matrix = movie(&a, "Matrix");
    a.save_progress(matrix, 3_000_000, 6_000_000, 1_000, false)
        .unwrap();
    assert!(a.mark_unwatched(matrix, 2_000).unwrap());
    let conn = Connection::open(a.path()).unwrap();
    let left: i64 = conn
        .query_row(
            "SELECT count(*) FROM progress WHERE position_ms > 0 OR watched = 1",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(left, 0);
}
