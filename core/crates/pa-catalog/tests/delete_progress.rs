// SPDX-License-Identifier: MPL-2.0
//! LIB-029: deleted media take their progress with them, here and on the
//! other devices of the profile. A film and an episode that leave the
//! library are no longer started nor watched on a second replica after the
//! ops pass; what stays keeps its progress.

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
fn deleted_media_lose_their_progress_on_every_device() {
    let (da, db) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let a = device(da.path(), "phone");
    let b = device(db.path(), "tv");

    // On the phone: the Matrix half way, Arrival started, E1 watched, E2
    // started.
    let (matrix_a, arrival_a) = (movie(&a, "Matrix"), movie(&a, "Arrival"));
    let eps_a = episodes(&a);
    assert_eq!(eps_a.len(), 2);
    a.save_progress(matrix_a, 3_000_000, 6_000_000, 1_000, false)
        .unwrap();
    a.save_progress(arrival_a, 1_000_000, 6_000_000, 1_000, false)
        .unwrap();
    a.save_progress(eps_a[0], 0, 3_000_000, 1_000, true)
        .unwrap();
    a.save_progress(eps_a[1], 900_000, 3_000_000, 1_000, false)
        .unwrap();
    pass(&a, &b);

    let (matrix_b, arrival_b) = (movie(&b, "Matrix"), movie(&b, "Arrival"));
    let eps_b = episodes(&b);
    assert_eq!(state(&b, matrix_b), (3_000_000, false));
    assert!(state(&b, eps_b[0]).1);
    assert!(in_continue(&b, matrix_b));

    // The phone deletes the Matrix and the first episode.
    let r = a.delete_items(&[matrix_a, eps_a[0]], false).unwrap();
    assert_eq!(r.removed, 2, "{r:?}");
    assert_eq!(r.progress_cleared, 2, "{r:?}");
    assert!(a.movies().unwrap().iter().all(|m| m.id != matrix_a));

    // The clear went out as "Mark unwatched" ops.
    let ops = pass(&a, &b);
    assert!(
        ops.iter().any(|o| matches!(o, OpBody::Unwatch { .. })),
        "{ops:?}"
    );
    assert!(
        ops.iter()
            .any(|o| matches!(o, OpBody::ProgressUpsert { position_ms: 0, .. })),
        "{ops:?}"
    );

    // On the TV (which still has the files) the progress is gone...
    assert_eq!(state(&b, matrix_b), (0, false));
    assert!(!in_continue(&b, matrix_b));
    assert_eq!(state(&b, eps_b[0]), (0, false));
    // ...and what was not deleted keeps it, there and here.
    assert_eq!(state(&b, arrival_b), (1_000_000, false));
    assert_eq!(state(&b, eps_b[1]), (900_000, false));
    assert_eq!(state(&a, arrival_a), (1_000_000, false));
    assert_eq!(state(&a, eps_a[1]), (900_000, false));
}

#[test]
fn a_whole_show_clears_the_progress_of_its_episodes() {
    let (da, db) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let a = device(da.path(), "phone");
    let b = device(db.path(), "tv");
    let eps_a = episodes(&a);
    a.save_progress(eps_a[0], 0, 3_000_000, 1_000, true)
        .unwrap();
    a.save_progress(eps_a[1], 900_000, 3_000_000, 1_000, false)
        .unwrap();
    pass(&a, &b);

    let show = a.shows().unwrap()[0].id;
    let r = a.delete_items(&[show], true).unwrap();
    assert_eq!(r.progress_cleared, 2, "{r:?}");
    pass(&a, &b);
    for e in episodes(&b) {
        assert_eq!(state(&b, e), (0, false), "{e}");
        assert!(!in_continue(&b, e), "{e}");
    }
}

#[test]
fn without_sync_the_progress_is_cleared_here() {
    let d = tempfile::tempdir().unwrap();
    let a = device(d.path(), "phone");
    a.disable_sync().unwrap();
    let matrix = movie(&a, "Matrix");
    a.save_progress(matrix, 3_000_000, 6_000_000, 1_000, false)
        .unwrap();
    let r = a.delete_items(&[matrix], true).unwrap();
    assert_eq!(r.progress_cleared, 1);
    // The film is gone; no row keeps a position or a "watched" mark.
    let conn = Connection::open(a.path()).unwrap();
    let left: i64 = conn
        .query_row(
            "SELECT count(*) FROM progress WHERE position_ms > 0 OR watched = 1",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(left, 0);
    assert!(a.continue_watching(10).unwrap().is_empty());
}
