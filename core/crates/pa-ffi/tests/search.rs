// SPDX-License-Identifier: MPL-2.0
//! TV-021: the search of the Apple TV app: grouped, forgiving, and never
//! showing a title the active profile may not see.

use std::path::Path;

use pa_catalog::{Catalog, ProfileSettings};
use pa_ffi::{CoreLibraryBrowser, LibraryItem};
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

fn titles(items: &[LibraryItem]) -> Vec<&str> {
    items.iter().map(|i| i.title.as_str()).collect()
}

#[test]
fn search_is_grouped_and_follows_the_profile() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for (i, rel) in [
        "Movies/Glass Road (2001)/Glass.Road.2001.mkv",
        "Movies/Birch Lane (2002)/Birch.Lane.2002.mkv",
        "Shows/Glass Harbor/Season 1/Glass.Harbor.S01E01.mkv",
        "Shows/Glass Harbor/Season 1/Glass.Harbor.S01E02.mkv",
    ]
    .iter()
    .enumerate()
    {
        media(&root, rel, u8::try_from(i).unwrap() + 1);
    }
    let path = dir.path().join("kinolune-core.db");
    let cat = Catalog::open(&path).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();

    let lib = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
    let found = lib.search("glass".into(), 10).unwrap();
    assert_eq!(titles(&found.movies), ["Glass Road"]);
    assert_eq!(titles(&found.shows), ["Glass Harbor"]);
    let one = lib.search("birch".into(), 10).unwrap();
    assert_eq!(titles(&one.movies), ["Birch Lane"]);
    assert!(one.shows.is_empty() && one.episodes.is_empty());
    assert_eq!(lib.search("   ".into(), 10).unwrap(), Default::default());

    // A kid profile that hides unrated titles finds none of these.
    let kid = cat
        .create_profile(
            &ProfileSettings {
                name: "Kid".into(),
                is_kid: true,
                max_age: Some(12),
                hide_unrated: true,
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    cat.switch_profile(kid.id, None, None).unwrap();
    let lib = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
    assert_eq!(lib.search("glass".into(), 10).unwrap(), Default::default());
}
