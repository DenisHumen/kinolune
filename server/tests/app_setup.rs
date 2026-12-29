// SPDX-License-Identifier: MPL-2.0
//! SRV-021 "done when", end to end on a real server: the app's client finds
//! a server that is not set up yet on mDNS (TXT `setup=1`), creates its
//! owner, picks two folders through the folder API (which never leaves the
//! allowed roots: `..` and links out are refused), the server scans them
//! with live progress on the event stream, and the library shows what was
//! found. The announcement then says "set up".
//!
//! mDNS runs on the IPv4 loopback and a private UDP port, as in
//! `tls_mdns.rs`, so nothing leaves the host.

use std::path::Path;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_discovery::{
    DiscoveredService, Discovery, DiscoveryEvent, Interfaces, MdnsBackend, MdnsConfig, ServiceKind,
};
use pa_remote::admin::{Content, NewLibrary};
use pa_remote::model::{ItemQuery, ListKind};
use pa_remote::{Client, Config as ClientConfig, Error, Event, Fingerprint, Trust};
use pa_server::config::{DiscoveryConfig, FoldersConfig, MetadataConfig};
use pa_server::{Config, Server};
use tokio::sync::oneshot;

const OWNER: &str = "Denys";
const PASSWORD: &str = "a long home password";

fn private_port() -> u16 {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .subsec_nanos();
    let n = nanos.wrapping_add(NEXT.fetch_add(7919, Ordering::Relaxed)) ^ std::process::id();
    30_000 + u16::try_from(n % 20_000).unwrap()
}

fn loopback_mdns(port: u16) -> MdnsConfig {
    MdnsConfig {
        port: Some(port),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    }
}

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..200_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

/// The first server event of `rx` that `pred` accepts, within 15 s.
fn wait_server(
    rx: &std::sync::mpsc::Receiver<DiscoveryEvent>,
    pred: impl Fn(&DiscoveredService) -> bool,
) -> DiscoveredService {
    let deadline = Instant::now() + Duration::from_secs(15);
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match rx.recv_timeout(left).expect("server announcement in time") {
            DiscoveryEvent::Found(s) | DiscoveryEvent::Updated(s)
                if s.kind == ServiceKind::Server && pred(&s) =>
            {
                return s;
            }
            _ => {}
        }
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_app_finds_a_new_server_and_sets_it_up() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    media(&root, "Movies/Arrival (2016)/Arrival.2016.mkv", 1);
    media(&root, "Movies/The Matrix 1999.mkv", 2);
    media(&root, "Shows/Dark/Season 1/Dark.S01E01.Secrets.mkv", 3);
    std::fs::create_dir_all(root.join("Empty")).unwrap();
    // Something private next to the root, and a link to it inside.
    let secret = tmp.path().join("secret");
    std::fs::create_dir_all(&secret).unwrap();
    #[cfg(unix)]
    std::os::unix::fs::symlink(&secret, root.join("escape")).unwrap();
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();

    let mdns_port = private_port();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        discovery: DiscoveryConfig {
            enabled: true,
            name: Some("Living room".to_owned()),
            ..DiscoveryConfig::default()
        },
        folders: FoldersConfig {
            roots: vec![root.clone()],
            ..Default::default()
        },
        // No provider requests from a test.
        metadata: MetadataConfig {
            enabled: false,
            ..MetadataConfig::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, &data)
        .await
        .unwrap()
        .with_mdns(loopback_mdns(mdns_port));
    let server_id = server.server_id().to_owned();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let setup_code = std::fs::read_to_string(data.join("setup-code.txt"))
        .unwrap()
        .trim()
        .to_owned();
    let canonical_root = std::fs::canonicalize(&root).unwrap();

    tokio::task::spawn_blocking(move || {
        // 1. The app finds the server on the LAN: not set up yet.
        let backend = MdnsBackend::with_config(loopback_mdns(mdns_port)).unwrap();
        let discovery = Discovery::new(backend, Vec::<String>::new());
        let rx = discovery.subscribe();
        discovery.browse([ServiceKind::Server]).unwrap();
        let found = wait_server(&rx, |s| s.id() == Some(server_id.as_str()));
        let txt = found.server_txt().unwrap();
        assert!(txt.needs_setup, "TXT setup=1 before the owner exists");
        let pin: Fingerprint = txt.fingerprint.as_deref().unwrap().parse().unwrap();
        let address = format!("https://127.0.0.1:{}", found.port);

        // `/health` agrees, and the certificate is the announced one.
        let probe = pa_remote::probe(&address, Duration::from_secs(5)).unwrap();
        assert!(probe.health.setup_required);
        assert_eq!(probe.fingerprint, Some(pin));

        // 2. Owner and sign-in in one step.
        let owner = Client::new(&ClientConfig::new(&address, Trust::Pinned(pin)).unwrap()).unwrap();
        owner.setup(OWNER, PASSWORD, Some(&setup_code)).unwrap();
        let again = Client::new(&ClientConfig::new(&address, Trust::Pinned(pin)).unwrap()).unwrap();
        assert!(matches!(
            again.setup("Mallory", PASSWORD, Some(&setup_code)),
            Err(Error::Status(409, _) | Error::Forbidden(_))
        ));
        assert!(
            !pa_remote::probe(&address, Duration::from_secs(5))
                .unwrap()
                .health
                .setup_required
        );
        // The announcement follows: the same server, now set up.
        wait_server(&rx, |s| {
            s.id() == Some(server_id.as_str()) && s.server_txt().is_ok_and(|t| !t.needs_setup)
        });

        // 3. Folders, only inside the roots.
        let roots = owner.folder_roots().unwrap().roots;
        assert_eq!(roots.len(), 1);
        assert_eq!(Path::new(&roots[0].path), canonical_root);
        let listing = owner.folders(&roots[0].path).unwrap();
        let names: Vec<&str> = listing.folders.iter().map(|f| f.name.as_str()).collect();
        assert_eq!(
            names,
            ["Empty", "Movies", "Shows"],
            "the link out is not shown"
        );
        assert_eq!(listing.parent, None, "nothing above a root");
        for outside in [
            canonical_root.join(".."),
            canonical_root.join("Movies/../../secret"),
            canonical_root.join("escape"),
            secret.clone(),
        ] {
            assert!(
                matches!(
                    owner.folders(outside.to_str().unwrap()),
                    Err(Error::Forbidden(_) | Error::NotFound(_))
                ),
                "{} must stay hidden",
                outside.display()
            );
        }
        let movies = listing.folders.iter().find(|f| f.name == "Movies").unwrap();
        let shows = listing.folders.iter().find(|f| f.name == "Shows").unwrap();
        assert!(matches!(
            owner.create_library(&NewLibrary {
                name: "Out".into(),
                path: canonical_root.join("escape").to_string_lossy().into_owned(),
                content: Content::Video,
            }),
            Err(Error::Forbidden(_) | Error::NotFound(_))
        ));

        // 4. Two libraries; the scans show live on the event stream.
        let mut events = owner.events().unwrap();
        events
            .set_read_timeout(Some(Duration::from_secs(30)))
            .unwrap();
        assert!(matches!(
            events.next_event().unwrap(),
            Some(Event::Hello { admin: true, .. })
        ));
        let films = owner
            .create_library(&NewLibrary {
                name: "Фильмы".into(),
                path: movies.path.clone(),
                content: Content::Video,
            })
            .unwrap();
        let series = owner
            .create_library(&NewLibrary {
                name: "Сериалы".into(),
                path: shows.path.clone(),
                content: Content::Video,
            })
            .unwrap();
        let mut progress = 0;
        let mut updated = std::collections::BTreeSet::new();
        let deadline = Instant::now() + Duration::from_secs(60);
        while !(updated.contains(&films.id) && updated.contains(&series.id)) {
            assert!(Instant::now() < deadline, "both scans end in time");
            match events.next_event().unwrap().expect("stream open") {
                Event::ScanProgress { .. } => progress += 1,
                Event::LibraryUpdated { library_ids, .. } => updated.extend(library_ids),
                _ => {}
            }
        }
        assert!(progress > 0, "scan progress was live");

        // 5. The library shows what was found.
        let status = owner.libraries_status().unwrap();
        let files = |id| {
            status
                .libraries
                .iter()
                .find(|l| l.id == id)
                .map_or(0, |l| l.files)
        };
        assert_eq!(files(films.id), 2);
        assert_eq!(files(series.id), 1);
        let page = owner
            .items(ItemQuery {
                kind: ListKind::Movies,
                ..ItemQuery::default()
            })
            .unwrap();
        let titles: Vec<&str> = page.items.iter().map(|i| i.title.as_str()).collect();
        assert!(
            titles.iter().any(|t| t.contains("Arrival")),
            "movies: {titles:?}"
        );
        let shows = owner
            .items(ItemQuery {
                kind: ListKind::Shows,
                ..ItemQuery::default()
            })
            .unwrap();
        assert!(
            shows.items.iter().any(|i| i.title.contains("Dark")),
            "shows: {:?}",
            shows.items
        );

        // Settings → Server: remove a folder, rescan the other.
        owner.delete_library(series.id).unwrap();
        owner.rescan(Some(films.id)).unwrap();
        let left = owner.libraries_status().unwrap();
        assert!(left.libraries.iter().all(|l| l.id != series.id));
        events.close();
        discovery.stop(ServiceKind::Server);
    })
    .await
    .unwrap();

    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}
