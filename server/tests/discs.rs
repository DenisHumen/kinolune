// SPDX-License-Identifier: MPL-2.0
//! PLAY-020 end to end: a disc put into the (virtual) drive of a server over
//! HTTPS is told to a member of the family, plays on his device through the
//! files of the server's source, and is gone once it is taken out.

use std::path::Path;
use std::sync::{Arc, mpsc};
use std::time::{Duration, Instant};

use pa_catalog::drive::{DriveDisc, DriveDiscKind};
use pa_catalog::pa_disc_drive::VirtualDrive;
use pa_catalog::watch::{LibraryWatcher, WatchOptions, WatchReason};
use pa_catalog::{Catalog, SourceOpener};
use pa_remote::{Client, Config as ClientConfig, Error, Trust};
use pa_scanner::mpls::{Mark, PlayItem, Playlist, Stream, StreamKind};
use pa_server::activity::ActivityKind;
use pa_server::{Config, Server};
use pa_vfs::VfsPath;
use tokio::sync::oneshot;

const PASSWORD: &str = "correct horse battery";
const T0: u32 = 27_000_000;
const CLIP: u32 = 3_000_000;

fn clip(seed: u8) -> Vec<u8> {
    (0..CLIP)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect()
}

fn blu_ray(dir: &Path, protected: bool) {
    let item = |clip: &str| PlayItem {
        clip_id: clip.into(),
        in_time: T0,
        out_time: T0 + 1800 * 45_000,
        angles: Vec::new(),
    };
    let stream = |kind, pid, lang: &str| Stream {
        kind,
        pid,
        coding: if kind == StreamKind::Audio {
            0x81
        } else {
            0x90
        },
        lang: lang.into(),
    };
    let film = Playlist {
        items: vec![item("00010"), item("00011")],
        streams: vec![
            stream(StreamKind::Audio, 0x1100, "eng"),
            stream(StreamKind::Audio, 0x1101, "ukr"),
            stream(StreamKind::Subtitle, 0x1200, "eng"),
        ],
        marks: vec![Mark { item: 0, time: T0 }, Mark { item: 1, time: T0 }],
        ..Playlist::default()
    };
    for (name, bytes) in [
        ("BDMV/index.bdmv", b"INDX0200".to_vec()),
        ("BDMV/PLAYLIST/00001.mpls", film.to_bytes()),
        ("BDMV/STREAM/00010.m2ts", clip(1)),
        ("BDMV/STREAM/00011.m2ts", clip(2)),
        ("BDMV/STREAM/00099.m2ts", clip(3)),
    ] {
        let path = dir.join(name);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, bytes).unwrap();
    }
    if protected {
        std::fs::create_dir_all(dir.join("AACS")).unwrap();
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_disc_in_the_server_plays_on_a_device() {
    let tmp = tempfile::tempdir().unwrap();
    let (open, locked) = (tmp.path().join("open"), tmp.path().join("locked"));
    blu_ray(&open, false);
    blu_ray(&locked, true);
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let mut config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Config::default()
    };
    config.metadata.enabled = false;
    let drive = Arc::new(VirtualDrive::new());
    let server = Server::bind(&config, &data)
        .await
        .unwrap()
        .with_drives(Arc::clone(&drive) as _);
    let activity = server.activity().clone();
    let pin = server.fingerprint().unwrap();
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    let db = tmp.path().join("app/library.db");
    let tmp_files = tmp.path().join("files");
    tokio::task::spawn_blocking(move || {
        let address = format!("https://{addr}");
        let trust = Trust::Pinned(pin);
        let new_client = || Client::new(&ClientConfig::new(&address, trust).unwrap()).unwrap();
        new_client().setup("Admin", PASSWORD, None).unwrap();

        // The app on a device of the family.
        std::fs::create_dir_all(db.parent().unwrap()).unwrap();
        let app = Arc::new(Catalog::open(&db).unwrap());
        let secrets = Arc::new(pa_secrets::MemoryStore::new());
        let manager = Arc::new(pa_sources::SourceManager::open(&db, secrets).unwrap());
        app.set_connector(Arc::new(pa_catalog::SourcesConnector::new(Arc::clone(
            &manager,
        ))));
        let password = pa_secrets::SecretString::new(PASSWORD);
        let account =
            pa_sources::kinolune_sign_in(&address, Some(&pin.to_string()), "Admin", &password)
                .unwrap();
        let source = manager.create_kinolune(account, Some("Home")).unwrap().id;
        let (tx, rx) = mpsc::channel();
        let watcher = LibraryWatcher::start(
            Arc::clone(&app),
            WatchOptions {
                network_interval: None,
                scan_on_start: false,
                ..WatchOptions::default()
            },
            Box::new(move |e| {
                if e.reason == WatchReason::Discs {
                    let _ = tx.send(e.source_id);
                }
            }),
        )
        .unwrap();
        // Asks when it is told to, as the app does, until `wanted`.
        let discs = |wanted: &dyn Fn(&[DriveDisc]) -> bool| {
            let begun = Instant::now();
            loop {
                let left = Duration::from_secs(30).saturating_sub(begun.elapsed());
                assert_eq!(rx.recv_timeout(left).expect("told about the disc"), source);
                let discs = app.server_discs(source).unwrap();
                if wanted(&discs) {
                    return discs;
                }
            }
        };
        discs(&|d| d.is_empty());

        drive.insert("MY_MOVIE", &open);
        let disc = discs(&|d| !d.is_empty()).remove(0);
        assert_eq!(
            (disc.kind, disc.name.as_str()),
            (DriveDiscKind::BluRay, "MY_MOVIE")
        );
        let film = disc.playback.clone().unwrap().main.unwrap();
        assert_eq!(film.duration_ms, 3_600_000);
        assert_eq!(film.chapters_ms, [0, 1_800_000]);
        let languages: Vec<_> = film.streams.iter().map(|s| s.lang.as_str()).collect();
        assert_eq!(languages, ["eng", "ukr", "eng"]);

        // Its clips come through the opener the stream proxy uses.
        let opener = SourceOpener::new(Arc::clone(&app));
        let files: Vec<_> = film.angles[0]
            .iter()
            .map(|f| {
                let path = VfsPath::parse(&f.rel_path).unwrap();
                opener.open_file(source, &path).unwrap()
            })
            .collect();
        for (seed, file) in (1..).zip(&files) {
            assert_eq!(file.size(), u64::from(CLIP));
            let want = clip(seed);
            for (at, len) in [(0, 1000), (2_500_000, 400_000), (CLIP as usize - 7, 7)] {
                let mut got = vec![0; len];
                file.read_exact_at(at as u64, &mut got).unwrap();
                assert!(got == want[at..at + len], "clip {seed} at {at}");
            }
        }
        let begun = Instant::now();
        while activity.count(ActivityKind::Playback) > 0 {
            assert!(begun.elapsed() < Duration::from_secs(10), "reading ended");
            std::thread::sleep(Duration::from_millis(20));
        }

        // What no title plays is not handed out, and nothing to strangers.
        let client = new_client();
        client.login("Admin", PASSWORD).unwrap();
        for other in ["00099.m2ts", "index.bdmv", "../BDMV/index.bdmv"] {
            let e = client.read_disc_clip(&disc.id, other, 0, 10).unwrap_err();
            assert!(matches!(e, Error::NotFound(_)), "{other}: {e}");
        }
        assert!(matches!(new_client().discs(), Err(Error::Unauthorized(_))));

        // Taken out in the middle of the film.
        drive.eject();
        discs(&|d| d.is_empty());
        opener.reset();
        let first = VfsPath::parse(&film.angles[0][0].rel_path).unwrap();
        assert!(opener.open_file(source, &first).is_err());

        drive.insert("LOCKED", &locked);
        let disc = discs(&|d| !d.is_empty()).remove(0);
        assert!(disc.protection.is_some() && disc.playback.is_none());
        let e = client.read_disc_clip(&disc.id, "00010.m2ts", 0, 10);
        assert!(matches!(e, Err(Error::NotFound(_))));
        // Ordinary files: one name in two folders, both play.
        let files = tmp_files.clone();
        for (dir, text) in [("a", "first"), ("b", "second")] {
            std::fs::create_dir_all(files.join(dir)).unwrap();
            std::fs::write(files.join(dir).join("Film.mkv"), text).unwrap();
        }
        drive.insert("FILMS", &files);
        let disc = discs(&|d| d.iter().any(|d| d.kind == DriveDiscKind::Files)).remove(0);
        let play = disc.playback.clone().unwrap();
        let titles: Vec<_> = play.main.iter().chain(&play.extras).collect();
        assert_eq!(titles.len(), 2);
        opener.reset();
        for (t, (id, text)) in titles
            .iter()
            .zip([("a/Film.mkv", "first"), ("b/Film.mkv", "second")])
        {
            assert_eq!(t.id, id);
            let path = VfsPath::parse(&t.angles[0][0].rel_path).unwrap();
            let file = opener.open_file(source, &path).unwrap();
            let mut got = vec![0; text.len()];
            file.read_exact_at(0, &mut got).unwrap();
            assert_eq!(got, text.as_bytes());
        }
        drive.insert_audio();
        let disc = discs(&|d| d.iter().any(|d| d.kind == DriveDiscKind::AudioCd)).remove(0);
        assert!(!disc.playable());
        watcher.stop();
    })
    .await
    .unwrap();
    let _ = stop.send(());
    task.await.unwrap().unwrap();
}
