// SPDX-License-Identifier: MPL-2.0
//! PLAY-020: a disc put into a (virtual) drive plays like a disc folder,
//! its files come through the stream proxy's opener, the position is there
//! when it is put in again, and taken out it is gone. Generated navigation
//! files and a few bytes per clip, no real disc data.

use std::path::Path;
use std::sync::{Arc, mpsc};
use std::time::Duration;

use pa_catalog::drive::{DRIVE_SOURCE, DiscShelf, DriveDiscKind};
use pa_catalog::pa_disc_drive::VirtualDrive;
use pa_catalog::{Catalog, SourceOpener};
use pa_scanner::disc::Protection;
use pa_scanner::disc::fixture::ifo_bytes;
use pa_scanner::mpls::{Mark, PlayItem, Playlist, Stream, StreamKind};
use pa_vfs::{ErrorKind, VfsPath};

const T0: u32 = 27_000_000;

fn item(clip: &str, secs: u32) -> PlayItem {
    PlayItem {
        clip_id: clip.into(),
        in_time: T0,
        out_time: T0 + secs * 45_000,
        angles: Vec::new(),
    }
}

/// A film of two clips, the second with two angles, with three languages, a
/// subtitle and two chapters; an extra of five minutes.
fn blu_ray() -> Vec<(String, Vec<u8>)> {
    let mut angled = item("00011", 1800);
    angled.angles = vec!["00012".into()];
    let stream = |kind, pid, coding, lang: &str| Stream {
        kind,
        pid,
        coding,
        lang: lang.into(),
    };
    let film = Playlist {
        items: vec![item("00010", 3600), angled],
        streams: vec![
            stream(StreamKind::Video, 0x1011, 0x1B, ""),
            stream(StreamKind::Audio, 0x1100, 0x81, "eng"),
            stream(StreamKind::Audio, 0x1101, 0x81, "rus"),
            stream(StreamKind::Audio, 0x1102, 0x81, "ukr"),
            stream(StreamKind::Subtitle, 0x1200, 0x90, "eng"),
        ],
        marks: vec![Mark { item: 0, time: T0 }, Mark { item: 1, time: T0 }],
        ..Playlist::default()
    };
    let extra = Playlist {
        items: vec![item("00020", 300)],
        ..Playlist::default()
    };
    let mut files = vec![
        ("BDMV/index.bdmv".to_owned(), b"INDX0200".to_vec()),
        ("BDMV/PLAYLIST/00001.mpls".into(), film.to_bytes()),
        ("BDMV/PLAYLIST/00002.mpls".into(), extra.to_bytes()),
        ("private.txt".into(), b"not a part of the film".to_vec()),
    ];
    for clip in ["00010", "00011", "00012", "00020"] {
        files.push((format!("BDMV/STREAM/{clip}.m2ts"), clip.repeat(100).into()));
    }
    files
}

fn dvd(vob: Vec<u8>) -> Vec<(String, Vec<u8>)> {
    vec![
        ("VIDEO_TS/VIDEO_TS.IFO".into(), b"DVDVIDEO-VMG".to_vec()),
        (
            "VIDEO_TS/VTS_01_0.IFO".into(),
            ifo_bytes(&["en", "ru"], &["en"], &[1_200_000, 1_800_000]),
        ),
        ("VIDEO_TS/VTS_01_1.VOB".into(), vob),
    ]
}

/// A pack whose first audio or video packet has the scrambling bits set.
fn scrambled_pack() -> Vec<u8> {
    let mut pack = vec![0u8; 2048];
    pack[..5].copy_from_slice(&[0, 0, 1, 0xBA, 0x44]);
    pack[14..18].copy_from_slice(&[0, 0, 1, 0xE0]);
    pack[20] = 0x80 | 0x30;
    pack
}

fn write(dir: &Path, files: &[(String, Vec<u8>)]) {
    for (name, bytes) in files {
        let path = dir.join(name);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, bytes).unwrap();
    }
}

struct Room {
    dir: tempfile::TempDir,
    drive: Arc<VirtualDrive>,
    shelf: Arc<DiscShelf>,
}

fn room(files: &[(String, Vec<u8>)]) -> Room {
    let dir = tempfile::tempdir().unwrap();
    write(dir.path(), files);
    let drive = Arc::new(VirtualDrive::new());
    Room {
        shelf: Arc::new(DiscShelf::new(Arc::clone(&drive) as _)),
        drive,
        dir,
    }
}

#[test]
fn a_disc_plays_while_it_is_in_the_drive() {
    let r = room(&blu_ray());
    let db = tempfile::tempdir().unwrap();
    let catalog = Arc::new(Catalog::open(db.path().join("library.db")).unwrap());
    let opener = SourceOpener::new(Arc::clone(&catalog));
    opener.set_discs(Arc::clone(&r.shelf));

    r.shelf.refresh();
    assert!(r.shelf.discs().is_empty(), "an empty drive");

    r.drive.insert("MY_MOVIE", r.dir.path());
    r.shelf.refresh();
    let disc = r.shelf.discs().remove(0);
    assert_eq!(disc.kind, DriveDiscKind::BluRay);
    assert_eq!((disc.name.as_str(), disc.protection), ("MY_MOVIE", None));
    assert!(disc.playable());
    let play = disc.playback.clone().unwrap();
    let film = play.main.unwrap();
    assert_eq!(film.duration_ms, 5_400_000);
    assert_eq!(film.chapters_ms, [0, 3_600_000]);
    assert_eq!(film.angles.len(), 2);
    let languages: Vec<_> = film.streams.iter().map(|s| s.lang.as_str()).collect();
    assert_eq!(languages, ["", "eng", "rus", "ukr", "eng"]);
    assert_eq!(play.extras.len(), 1);

    // Every file of the film comes through the opener of the proxy.
    for f in film.angles.iter().flatten() {
        let path = VfsPath::parse(&f.rel_path).unwrap();
        let file = opener.open_file(DRIVE_SOURCE, &path).unwrap();
        assert_eq!(file.size(), f.size);
        let mut head = [0; 5];
        file.read_exact_at(0, &mut head).unwrap();
        assert!(f.rel_path.contains(std::str::from_utf8(&head).unwrap()));
    }
    // And nothing else of the disc.
    for other in ["private.txt", "BDMV/index.bdmv", "BDMV/STREAM/99999.m2ts"] {
        let path = VfsPath::parse(&format!("{}/{other}", disc.id)).unwrap();
        let e = opener.open_file(DRIVE_SOURCE, &path).unwrap_err();
        assert_eq!(e.kind(), ErrorKind::NotFound, "{other}");
    }

    // Watched for a while, taken out: gone.
    catalog
        .save_disc_progress(&disc.id, 1_234_000, 5_400_000, 1_000)
        .unwrap();
    r.drive.eject();
    r.shelf.refresh();
    assert!(r.shelf.discs().is_empty());
    let first = VfsPath::parse(&film.angles[0][0].rel_path).unwrap();
    assert!(opener.open_file(DRIVE_SOURCE, &first).is_err());

    // Put in again, maybe shown by another system: the same disc, the same
    // place.
    r.drive.insert("My Movie", r.dir.path());
    r.shelf.refresh();
    let again = r.shelf.discs().remove(0);
    assert_eq!(again.id, disc.id);
    let at = catalog.disc_progress(&again.id).unwrap().unwrap();
    assert_eq!(
        (at.position_ms, at.duration_ms),
        (1_234_000, Some(5_400_000))
    );
    // It is not a title of the library.
    assert!(catalog.continue_watching(10).unwrap().is_empty());
}

#[test]
fn another_disc_has_another_id() {
    let r = room(&blu_ray());
    r.drive.insert("ONE", r.dir.path());
    r.shelf.refresh();
    let one = r.shelf.discs().remove(0).id;
    std::fs::write(
        r.dir.path().join("BDMV/STREAM/00010.m2ts"),
        b"longer, or shorter",
    )
    .unwrap();
    r.drive.insert("ONE", r.dir.path());
    r.shelf.refresh();
    assert_ne!(r.shelf.discs().remove(0).id, one);
}

#[test]
fn a_clip_ends_with_its_disc() {
    let r = room(&blu_ray());
    r.drive.insert("ONE", r.dir.path());
    r.shelf.refresh();
    let one = r.shelf.discs().remove(0).id;
    let file = r.shelf.open_clip(&one, "00010.m2ts").unwrap();
    let mut head = [0; 5];
    file.read_exact_at(0, &mut head).unwrap();

    // Another disc with a clip of the same name lies in the drive now. The
    // file is still readable, as a device would be.
    r.drive.insert("TWO", r.dir.path());
    r.shelf.refresh();
    let e = file.read_at(0, &mut head).unwrap_err();
    assert_eq!(e.kind(), ErrorKind::NotFound);
    let two = r.shelf.discs().remove(0).id;
    assert_ne!(one, two);
    assert!(r.shelf.open_clip(&one, "00010.m2ts").is_err());
    let file = r.shelf.open_clip(&two, "00010.m2ts").unwrap();
    file.read_exact_at(0, &mut head).unwrap();
}

#[test]
fn a_protected_disc_is_only_named() {
    for (folder, protection) in [("AACS", Protection::Aacs), ("BDSVM", Protection::BdPlus)] {
        let mut files = blu_ray();
        files.push((format!("{folder}/x.inf"), b"x".to_vec()));
        let r = room(&files);
        r.drive.insert("LOCKED", r.dir.path());
        r.shelf.refresh();
        let disc = r.shelf.discs().remove(0);
        assert_eq!(disc.protection, Some(protection));
        assert!(!disc.playable() && disc.playback.is_none());
        let clip = VfsPath::parse("/BDMV/STREAM/00010.m2ts").unwrap();
        assert!(r.shelf.open(&disc.id, &clip).is_err());
    }
    let r = room(&dvd(scrambled_pack()));
    r.drive.insert("LOCKED", r.dir.path());
    r.shelf.refresh();
    let disc = r.shelf.discs().remove(0);
    assert_eq!(disc.kind, DriveDiscKind::Dvd);
    assert_eq!(disc.protection, Some(Protection::Css));
}

#[test]
fn a_dvd_plays_its_longest_title() {
    let r = room(&dvd(vec![7; 40_960]));
    r.drive.insert("HOLIDAY", r.dir.path());
    r.shelf.refresh();
    let film = r.shelf.discs().remove(0).playback.unwrap().main.unwrap();
    assert_eq!(film.duration_ms, 3_000_000);
    assert_eq!(film.chapters_ms, [0, 1_200_000]);
}

#[test]
fn music_and_other_discs() {
    let r = room(&[("holiday.jpg".into(), vec![1])]);
    r.drive.insert("PHOTOS", r.dir.path());
    r.shelf.refresh();
    assert!(r.shelf.discs().is_empty(), "nothing to watch on it");
    r.drive.insert_audio();
    r.shelf.refresh();
    let disc = r.shelf.discs().remove(0);
    assert_eq!(disc.kind, DriveDiscKind::AudioCd);
    assert!(!disc.playable());
}

#[test]
fn a_disc_with_ordinary_files_plays_each_of_them() {
    let r = room(&[
        ("Season 1/Show 10.mkv".into(), b"ten".to_vec()),
        ("Season 1/Show 2.mkv".into(), b"two!".to_vec()),
        ("Season 2/Show 2.mkv".into(), b"second".to_vec()),
        ("$RECYCLE.BIN/old.mkv".into(), b"gone".to_vec()),
        ("readme.txt".into(), b"text".to_vec()),
    ]);
    r.drive.insert("SHOWS", r.dir.path());
    r.shelf.refresh();
    let disc = r.shelf.discs().remove(0);
    assert_eq!(disc.kind, DriveDiscKind::Files);
    assert!(disc.playable());
    let play = disc.playback.clone().unwrap();
    let titles: Vec<_> = play.main.iter().chain(&play.extras).collect();
    let ids: Vec<&str> = titles.iter().map(|t| t.id.as_str()).collect();
    assert_eq!(
        ids,
        [
            "Season 1/Show 2.mkv",
            "Season 1/Show 10.mkv",
            "Season 2/Show 2.mkv"
        ]
    );
    // One name in two folders: two clips.
    for (t, want) in titles.iter().zip([&b"two!"[..], b"ten", b"second"]) {
        let file = &t.angles[0][0];
        let clip = r.shelf.open_clip(&disc.id, &disc.clip_name(file)).unwrap();
        let mut got = vec![0; want.len()];
        clip.read_exact_at(0, &mut got).unwrap();
        assert_eq!(got, want);
    }
    let other = VfsPath::parse("/readme.txt").unwrap();
    assert!(r.shelf.open(&disc.id, &other).is_err(), "only the videos");

    // Every file has its own place.
    let db = tempfile::tempdir().unwrap();
    let cat = Catalog::open(&db.path().join("library.db")).unwrap();
    let place = |t: &str| format!("{}/{t}", disc.id);
    cat.save_disc_progress(&place(ids[1]), 60_000, 600_000, 1)
        .unwrap();
    let at = |t: &str| cat.disc_progress(&place(t)).unwrap().map(|p| p.position_ms);
    assert_eq!((at(ids[0]), at(ids[1])), (None, Some(60_000)));

    // The same disc again, and another one of the same name.
    r.drive.eject();
    r.shelf.refresh();
    r.drive.insert("SHOWS", r.dir.path());
    r.shelf.refresh();
    assert_eq!(r.shelf.discs()[0].id, disc.id);
    let second = room(&[("Film.mp4".into(), b"film".to_vec())]);
    second.drive.insert("SHOWS", second.dir.path());
    second.shelf.refresh();
    assert_ne!(second.shelf.discs()[0].id, disc.id);
}

#[test]
fn the_shelf_follows_the_drive() {
    let r = room(&blu_ray());
    let (tx, rx) = mpsc::channel();
    r.shelf
        .start(Duration::from_millis(5), move |discs| {
            let _ = tx.send(discs.len());
        })
        .unwrap();
    let next = || rx.recv_timeout(Duration::from_secs(10)).unwrap();
    assert_eq!(next(), 0);
    r.drive.insert("MY_MOVIE", r.dir.path());
    assert_eq!(next(), 1);
    r.drive.eject();
    assert_eq!(next(), 0);
}
