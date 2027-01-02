// SPDX-License-Identifier: MPL-2.0
//! TV-024: favourites, the watched mark and «Delete» of the Apple TV app,
//! over a library of a folder.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use pa_catalog::Catalog;
use pa_ffi::{CoreLibraryBrowser, LibraryItemKind, MediaDeleteError};
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

const AMBER: &str = "Movies/Amber Road (2001)/Amber.Road.2001.mkv";

fn library(dir: &Path) -> (PathBuf, Arc<CoreLibraryBrowser>) {
    let root = dir.join("media");
    for (i, rel) in [
        AMBER,
        "Movies/Birch Lane (2002)/Birch.Lane.2002.mkv",
        "Shows/Glass Harbor/Season 1/Glass.Harbor.S01E01.mkv",
        "Shows/Glass Harbor/Season 1/Glass.Harbor.S01E02.mkv",
    ]
    .iter()
    .enumerate()
    {
        media(&root, rel, u8::try_from(i).unwrap() + 1);
    }
    std::fs::write(root.join(AMBER).with_extension("srt"), "1").unwrap();
    let path = dir.join("kinolune-core.db");
    let cat = Catalog::open(&path).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    drop(cat);
    let lib = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
    (root, lib)
}

fn first(lib: &CoreLibraryBrowser, kind: LibraryItemKind) -> String {
    lib.titles(kind, false).unwrap()[0].id.clone()
}

#[test]
fn favourites_come_and_go() {
    let dir = tempfile::tempdir().unwrap();
    let (_, lib) = library(dir.path());
    let movie = first(&lib, LibraryItemKind::Movie);
    let show = first(&lib, LibraryItemKind::Show);
    assert!(lib.favorites().unwrap().is_empty());
    assert!(lib.set_favorite(movie.clone(), true).unwrap());
    assert!(!lib.set_favorite(movie.clone(), true).unwrap());
    assert!(lib.set_favorite(show.clone(), true).unwrap());
    let ids: Vec<String> = lib.favorites().unwrap().into_iter().map(|i| i.id).collect();
    assert_eq!(ids.len(), 2);
    assert!(ids.contains(&movie) && ids.contains(&show));
    assert!(lib.set_favorite(movie, false).unwrap());
    assert_eq!(lib.favorites().unwrap().len(), 1);
}

#[test]
fn a_show_is_marked_with_all_its_episodes() {
    let dir = tempfile::tempdir().unwrap();
    let (_, lib) = library(dir.path());
    let show = first(&lib, LibraryItemKind::Show);
    let episodes = lib.episodes(show.clone()).unwrap();
    assert!(lib.set_watched(vec![episodes[0].id.clone()], true).unwrap());
    assert!(
        lib.watched_titles(LibraryItemKind::Show)
            .unwrap()
            .is_empty()
    );
    assert!(lib.set_watched(vec![show.clone()], true).unwrap());
    assert_eq!(
        lib.watched_titles(LibraryItemKind::Show).unwrap(),
        std::slice::from_ref(&show)
    );
    assert!(!lib.set_watched(vec![show.clone()], true).unwrap());
    assert!(lib.set_watched(vec![show], false).unwrap());
    let seen = |id: &str| lib.progress(id.into()).unwrap().is_some_and(|p| p.watched);
    assert!(!seen(&episodes[0].id) && !seen(&episodes[1].id));
}

#[test]
fn a_film_goes_to_the_trash_with_its_subtitles() {
    let dir = tempfile::tempdir().unwrap();
    let (root, lib) = library(dir.path());
    let movie = first(&lib, LibraryItemKind::Movie);
    let plan = lib.delete_plan(movie.clone()).unwrap();
    assert_eq!(plan.files, 1);
    assert!(plan.size_bytes >= 150_000);
    assert!(root.join(AMBER).exists(), "a plan changes nothing");

    lib.delete_media(movie.clone(), false).unwrap();
    assert!(!root.join(AMBER).exists());
    assert!(lib.item(movie.clone()).unwrap().is_none());
    assert_eq!(lib.titles(LibraryItemKind::Movie, false).unwrap().len(), 1);
    assert!(matches!(
        lib.delete_plan("nothing".into()),
        Err(MediaDeleteError::Failed { .. })
    ));
}

#[cfg(unix)]
#[test]
fn a_folder_without_the_right_to_write_says_so() {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let (root, lib) = library(dir.path());
    let movie = first(&lib, LibraryItemKind::Movie);
    let mode = |m| std::fs::set_permissions(&root, std::fs::Permissions::from_mode(m)).unwrap();
    mode(0o555);
    if std::fs::write(root.join("probe"), "").is_ok() {
        // Root writes anywhere: nothing to see here.
        mode(0o755);
        return;
    }
    let plan = lib.delete_plan(movie);
    mode(0o755);
    assert!(
        matches!(plan, Err(MediaDeleteError::ReadOnly { .. })),
        "{plan:?}"
    );
    assert!(root.join(AMBER).exists());
}

#[test]
fn a_look_at_a_source_finds_what_came_and_went() {
    let dir = tempfile::tempdir().unwrap();
    let (root, lib) = library(dir.path());
    let id = 1;
    let quiet = lib.refresh_source(id).unwrap();
    assert!(!quiet.found && !quiet.gone);

    std::fs::remove_file(root.join(AMBER)).unwrap();
    let gone = lib.refresh_source(id).unwrap();
    assert!(gone.gone && !gone.found);
    assert_eq!(lib.titles(LibraryItemKind::Movie, false).unwrap().len(), 1);

    media(&root, "Movies/Cedar Hill (2003)/Cedar.Hill.2003.mkv", 9);
    assert!(lib.refresh_source(id).unwrap().found);
}
