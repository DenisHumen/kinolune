// SPDX-License-Identifier: MPL-2.0
//! TV-013: the Music section of the Apple TV app on a real folder — albums
//! with covers, plays, playlists, files for the player and lyrics.

use std::path::Path;

use pa_catalog::{Catalog, ItemRef};
use pa_ffi::{CoreLibraryBrowser, LibraryBrowseError, PlayCheck};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;

const COVER: &[u8] = b"\xff\xd8\xff made-up jpeg \xff\xd9";

fn write(root: &Path, rel: &str, data: &[u8]) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, data).unwrap();
}

fn audio(root: &Path, rel: &str, seed: u8) {
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    write(root, rel, &data);
}

struct Fixture {
    _dir: tempfile::TempDir,
    root: std::path::PathBuf,
    cat: Catalog,
    lib: std::sync::Arc<CoreLibraryBrowser>,
}

fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    audio(
        &root,
        "Music/Sample Artist/Quiet Rooms/01 - First Light.flac",
        1,
    );
    audio(
        &root,
        "Music/Sample Artist/Quiet Rooms/02 - Long Way.flac",
        2,
    );
    audio(&root, "Music/Sample Band/Paper Boats/01 - Harbor.flac", 3);
    write(&root, "Music/Sample Artist/Quiet Rooms/cover.jpg", COVER);
    write(
        &root,
        "Music/Sample Artist/Quiet Rooms/02 - Long Way.lrc",
        b"[ar:Sample Artist]\n[00:02.00]Second line\n[00:01.00]First line\n",
    );
    let path = dir.path().join("kinolune-core.db");
    let cat = Catalog::open(&path).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    // The made-up files have no tags: the fields a tag reader would fill.
    Connection::open(&path)
        .unwrap()
        .execute_batch(
            "UPDATE music_tracks SET duration_ms = 180000, codec = 'flac', lossless = 1;",
        )
        .unwrap();
    let lib = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
    Fixture {
        _dir: dir,
        root,
        cat,
        lib,
    }
}

fn track_named(lib: &CoreLibraryBrowser, part: &str) -> String {
    let music = lib.music_library().unwrap();
    let found = music.tracks.iter().find(|t| t.title.contains(part));
    found
        .unwrap_or_else(|| panic!("{:?}", music.tracks))
        .id
        .clone()
}

#[test]
fn albums_have_covers_and_rows_follow_plays() {
    let f = fixture();
    let music = f.lib.music_library().unwrap();
    assert_eq!(music.tracks.len(), 3);
    assert_eq!(music.albums.len(), 2, "{:?}", music.albums);
    assert!(music.recently_played.is_empty());
    assert_eq!(music.recently_added.len(), 2);
    let album = music
        .albums
        .iter()
        .find(|a| a.track_ids.len() == 2)
        .unwrap();
    assert_eq!(album.duration_ms, 360_000);
    let cover = album.artwork.clone().expect("the folder cover");
    assert!(cover.starts_with("pa-art://"), "{cover}");
    assert_eq!(f.lib.artwork(cover).unwrap(), COVER);
    let other = music.albums.iter().find(|a| a.key != album.key).unwrap();
    assert_eq!(other.artwork, None);

    let played = other.track_ids[0].clone();
    assert_eq!(f.lib.record_track_play(played.clone()).unwrap(), 1);
    let music = f.lib.music_library().unwrap();
    assert_eq!(music.recently_played, std::slice::from_ref(&other.key));
    assert_eq!(music.frequently_played, [played]);
}

#[test]
fn tracks_open_and_missing_ones_are_left_out() {
    let f = fixture();
    let one = track_named(&f.lib, "First Light");
    let two = track_named(&f.lib, "Long Way");
    let ids = vec![two.clone(), "t9999".into(), one.clone()];
    let streams = f.lib.music_streams(ids).unwrap();
    let order: Vec<_> = streams.iter().map(|s| s.track_id.clone()).collect();
    assert_eq!(order, [two.clone(), one.clone()]);
    assert!(streams[0].uri.starts_with("file://"));
    assert!(streams[0].uri.ends_with("02%20-%20Long%20Way.flac"));

    assert_eq!(f.lib.check_track(one), PlayCheck::Ready);
    std::fs::remove_file(
        f.root
            .join("Music/Sample Artist/Quiet Rooms/02 - Long Way.flac"),
    )
    .unwrap();
    assert!(matches!(f.lib.check_track(two), PlayCheck::NotFound { .. }));
    assert!(matches!(
        f.lib.check_track("m1".into()),
        PlayCheck::NotFound { .. }
    ));
}

#[test]
fn playlists_list_their_tracks() {
    let f = fixture();
    let id = track_named(&f.lib, "Harbor");
    let p = f.cat.create_music_playlist("Evening").unwrap();
    let item: ItemRef = id.parse().unwrap();
    f.cat.add_to_music_playlist(p.id, item).unwrap();
    let lists = f.lib.music_playlists().unwrap();
    assert_eq!(lists.len(), 1);
    assert_eq!(
        (lists[0].name.as_str(), lists[0].track_count),
        ("Evening", 1)
    );
    assert_eq!(f.lib.music_playlist_tracks(lists[0].id).unwrap(), [id]);
    assert!(matches!(
        f.lib.music_playlist_tracks(777),
        Err(LibraryBrowseError::Invalid { .. })
    ));
}

#[test]
fn lyrics_come_from_the_lrc_next_to_the_track() {
    let f = fixture();
    let with = track_named(&f.lib, "Long Way");
    let lyrics = f.lib.track_lyrics(with, false).unwrap().unwrap();
    let lines: Vec<_> = lyrics
        .lines
        .iter()
        .map(|l| (l.time_ms, l.text.as_str()))
        .collect();
    assert_eq!(lines, [(1000, "First line"), (2000, "Second line")]);
    assert_eq!(lyrics.plain, None);
    let without = track_named(&f.lib, "Harbor");
    assert_eq!(f.lib.track_lyrics(without, false).unwrap(), None);
}
