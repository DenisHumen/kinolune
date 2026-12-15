// SPDX-License-Identifier: MPL-2.0
//! TV-019: the ratings and the age rating of an item, as the Detail page of
//! the Apple TV app reads them from `CoreLibraryBrowser`.

use pa_catalog::{Catalog, ItemRef};
use pa_ffi::{CoreLibraryBrowser, LibraryBrowseError};
use pa_library::profiles::set_certifications;
use pa_scanner::CancelToken;

#[test]
fn ratings_and_age_rating_of_a_show_and_its_episode() {
    let dir = tempfile::tempdir().unwrap();
    let season = dir.path().join("media/Shows/Glass Harbor/Season 1");
    std::fs::create_dir_all(&season).unwrap();
    std::fs::write(
        season.join("Glass.Harbor.S01E01.1080p.mkv"),
        vec![7; 150_000],
    )
    .unwrap();
    let path = dir.path().join("kinolune-core.db");
    let cat = Catalog::open(&path).unwrap();
    let root = dir.path().join("media");
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let show = cat.shows().unwrap()[0].id;
    let ItemRef::Show(work) = show else {
        unreachable!()
    };
    let lib = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
    let id = show.to_string();
    assert!(lib.ratings(id.clone()).unwrap().is_empty());
    assert_eq!(lib.age_rating(id.clone(), "US".into()).unwrap(), None);

    // As a metadata run writes them.
    let conn = pa_library::open(&path).unwrap();
    conn.execute(
        "INSERT INTO work_ratings (work_id, provider, value, votes)
         VALUES (?1, 'tmdb', 7.84, 1200), (?1, 'anilist', 8.1, NULL)",
        [work],
    )
    .unwrap();
    let all = [("US".into(), "TV-14".into()), ("DE".into(), "16".into())];
    set_certifications(&conn, work, "tmdb", &all).unwrap();

    let ratings = lib.ratings(id.clone()).unwrap();
    assert_eq!(ratings.len(), 2);
    assert_eq!(ratings[0].provider, "anilist");
    assert_eq!(ratings[0].votes, None);
    assert_eq!(ratings[1].provider, "tmdb");
    assert!((ratings[1].value - 7.84).abs() < 1e-9);
    assert_eq!(ratings[1].votes, Some(1200));

    let age = lib.age_rating(id.clone(), "DE".into()).unwrap().unwrap();
    assert_eq!((age.label.as_str(), age.min_age), ("16", 16));
    let episode = lib.episodes(id).unwrap()[0].id.clone();
    let age = lib.age_rating(episode.clone(), String::new()).unwrap();
    assert_eq!(age.unwrap().label, "TV-14");
    assert!(lib.ratings(episode).unwrap().is_empty());
    assert!(matches!(
        lib.ratings("nope".into()),
        Err(LibraryBrowseError::Invalid { .. })
    ));
}
