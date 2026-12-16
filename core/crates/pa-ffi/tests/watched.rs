// SPDX-License-Identifier: MPL-2.0
//! TV-020: watched titles for the Apple TV grids — which cards are muted,
//! the core's "watched last" sort, the progress of a show's episodes — and
//! the two interface settings through the family's registers (SYNC-021).

use std::path::Path;

use pa_catalog::{Catalog, ItemRef};
use pa_ffi::{CoreLibraryBrowser, LibraryBrowseError, LibraryItemKind};
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

fn library(dir: &Path) -> (Catalog, String) {
    let root = dir.join("media");
    for (i, rel) in [
        "Movies/Amber Road (2001)/Amber.Road.2001.mkv",
        "Movies/Birch Lane (2002)/Birch.Lane.2002.mkv",
        "Movies/Cedar Hill (2003)/Cedar.Hill.2003.mkv",
        "Shows/Glass Harbor/Season 1/Glass.Harbor.S01E01.mkv",
        "Shows/Glass Harbor/Season 1/Glass.Harbor.S01E02.mkv",
        "Shows/Quiet Pier/Season 1/Quiet.Pier.S01E01.mkv",
    ]
    .iter()
    .enumerate()
    {
        media(&root, rel, u8::try_from(i).unwrap() + 1);
    }
    let path = dir.join("kinolune-core.db");
    let cat = Catalog::open(&path).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    (cat, path.to_string_lossy().into_owned())
}

fn watch(cat: &Catalog, item: ItemRef) {
    assert!(cat.save_progress(item, 6_000, 6_000, 1_000, true).unwrap());
}

#[test]
fn watched_titles_go_last_and_are_listed_for_the_cards() {
    let dir = tempfile::tempdir().unwrap();
    let (cat, path) = library(dir.path());
    let movies = cat.movies().unwrap();
    let shows = cat.shows().unwrap();
    watch(&cat, movies[0].id);
    let harbor = cat.episodes(shows[0].id).unwrap();
    watch(&cat, harbor[0].id);

    let lib = CoreLibraryBrowser::open(path).unwrap();
    let names = |kind, last| -> Vec<String> {
        lib.titles(kind, last)
            .unwrap()
            .into_iter()
            .map(|i| i.title)
            .collect()
    };
    let movie = LibraryItemKind::Movie;
    let show = LibraryItemKind::Show;
    assert_eq!(
        names(movie, false),
        ["Amber Road", "Birch Lane", "Cedar Hill"]
    );
    assert_eq!(
        names(movie, true),
        ["Birch Lane", "Cedar Hill", "Amber Road"]
    );
    assert_eq!(
        lib.watched_titles(movie).unwrap(),
        [movies[0].id.to_string()]
    );
    // One of two episodes: the show is not watched yet.
    assert!(lib.watched_titles(show).unwrap().is_empty());
    assert_eq!(names(show, true), ["Glass Harbor", "Quiet Pier"]);
    let show_id = shows[0].id.to_string();
    let progress = lib.episode_progress(show_id.clone()).unwrap();
    assert_eq!(progress.len(), 1);
    assert!(progress[&harbor[0].id.to_string()].watched);

    watch(&cat, harbor[1].id);
    assert_eq!(lib.watched_titles(show).unwrap(), [show_id]);
    assert_eq!(names(show, true), ["Quiet Pier", "Glass Harbor"]);
    assert!(matches!(
        lib.titles(LibraryItemKind::Episode, false),
        Err(LibraryBrowseError::Invalid { .. })
    ));
}

#[test]
fn interface_settings_use_the_keys_of_the_other_apps() {
    let dir = tempfile::tempdir().unwrap();
    let (cat, path) = library(dir.path());
    cat.enable_sync("phone").unwrap();
    let me = cat.active_profile().unwrap().sync_id;
    cat.record_ui_setting(&me, "library_dim_watched", Some("false"))
        .unwrap();
    cat.record_ui_setting(&me, "library_watched_last", None)
        .unwrap();

    let lib = CoreLibraryBrowser::open(path).unwrap();
    let values = lib.ui_settings().unwrap();
    assert_eq!(values["library_dim_watched"].as_deref(), Some("false"));
    assert_eq!(values["library_watched_last"], None);
    // A TV without a family keeps the setting to itself.
    let dim = "library_dim_watched".to_owned();
    assert!(!lib.record_ui_setting(dim, None).unwrap());
    assert!(matches!(
        lib.record_ui_setting("window_size".into(), None),
        Err(LibraryBrowseError::Invalid { .. })
    ));
}
