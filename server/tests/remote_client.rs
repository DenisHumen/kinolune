// SPDX-License-Identifier: MPL-2.0
//! SRV-006 end to end: the app's client (`pa-remote`) against a real server
//! over HTTPS with the pinned certificate — sign-in, token rotation, the
//! Media API and the server's libraries as a `pa-vfs` tree.

use std::path::Path;
use std::sync::{Arc, Mutex};

use pa_catalog::Catalog;
use pa_remote::model::{ImageKind, ItemQuery, ListKind, ProgressUpdate};
use pa_remote::{Client, Config as ClientConfig, Error, ServerFs, Trust};
use pa_scanner::CancelToken;
use pa_server::{Config, Server};
use pa_vfs::{ErrorKind, Vfs, VfsPath};
use tokio::sync::oneshot;

const JPEG: &[u8] = &[0xFF, 0xD8, 0xFF, 0xE0, 0, 16, b'J', b'F', b'I', b'F', 0];

fn media(root: &Path, rel: &str, seed: u8) -> Vec<u8> {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..3_000_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, &data).unwrap();
    data
}

/// The app's connections: the server by its client, the share as a folder.
#[derive(Debug)]
struct TwoWays {
    server: Arc<ServerFs>,
    share: std::path::PathBuf,
}

impl pa_catalog::Connector for TwoWays {
    fn connect(&self, source: &pa_catalog::Source) -> Result<Arc<dyn Vfs>, pa_catalog::Error> {
        Ok(match source.kind.as_str() {
            "kinolune" => Arc::clone(&self.server) as Arc<dyn Vfs>,
            _ => Arc::new(pa_vfs::LocalFs::new(&self.share)?),
        })
    }
}

/// An app library with the folder `share` and the server that has it too.
fn one_folder_two_ways(share: &Path, server: Arc<ServerFs>, film: &str) {
    let app = tempfile::tempdir().unwrap();
    let db = app.path().join("library.db");
    let cat = Arc::new(pa_catalog::Catalog::open(&db).unwrap());
    cat.set_connector(Arc::new(TwoWays {
        server,
        share: share.to_owned(),
    }));
    let add = |name: &str| {
        cat.add_source(None, "smb", name, &format!("smb://{name}/media"), None)
            .unwrap()
            .id
    };
    let (smb, own) = (add("nas"), add("own"));
    pa_library::rusqlite::Connection::open(&db)
        .unwrap()
        .execute(
            "UPDATE sources SET kind = 'kinolune', uri = 'https://own:8487' WHERE id = ?1",
            [own],
        )
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let movies = cat.movies().unwrap();
    assert_eq!(movies.len(), 1, "{movies:?}");
    assert_eq!((movies[0].source_id, movies[0].version_count), (own, 1));
    let show = cat.shows().unwrap();
    assert_eq!(show.len(), 1, "{show:?}");
    let episodes = cat.episodes(show[0].id).unwrap();
    assert_eq!(
        episodes
            .iter()
            .map(|e| (e.source_id, e.version_count))
            .collect::<Vec<_>>(),
        [(own, 1)]
    );
    // Asked for by the server's path and by the share's: the same bytes.
    let opener = pa_catalog::SourceOpener::new(Arc::clone(&cat));
    for (source, path) in [(own, format!("/Films/{film}")), (smb, format!("/{film}"))] {
        let file = opener
            .open_file(source, &VfsPath::parse(&path).unwrap())
            .unwrap();
        let mut got = [0; 64];
        file.read_exact_at(2_000_000, &mut got).unwrap();
        let bytes = std::fs::read(share.join(film)).unwrap();
        assert_eq!(got[..], bytes[2_000_000..2_000_064]);
    }
}

/// Runs blocking client code off the async workers.
async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_app_client_reads_the_server_library() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    let dune = media(&root, "Movies/Dune (2021)/Dune.2021.2160p.mkv", 1);
    std::fs::write(root.join("Movies/Dune (2021)/poster.jpg"), JPEG).unwrap();
    media(&root, "Shows/Dark/Season 1/Dark.S01E01.Secrets.mkv", 3);
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();

    // HTTPS with the server's own certificate (the default).
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        metadata: pa_server::config::MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, &data).await.unwrap();
    let pin = server.fingerprint().expect("TLS is on by default");
    let server_id = server.server_id().to_owned();
    let catalog = server.media().catalog().clone();
    let media_root = root.clone();
    let share = root.clone();
    blocking(move || {
        catalog
            .add_source(None, "local", "Films", media_root.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
    })
    .await;
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let address = format!("https://{addr}");

    // First contact: the probe shows the fingerprint to trust.
    let a = address.clone();
    let probe = blocking(move || pa_remote::probe(&a, std::time::Duration::from_secs(5)))
        .await
        .unwrap();
    assert_eq!(probe.fingerprint, Some(pin));
    assert_eq!(probe.health.api.major, pa_remote::API_MAJOR);

    // The administrator and a member (from the machine itself).
    let a = address.clone();
    blocking(move || {
        let admin = Client::new(&ClientConfig::new(&a, Trust::Pinned(pin)).unwrap()).unwrap();
        // Before setup nobody can sign in.
        assert!(matches!(
            admin.login("Admin", "correct horse battery"),
            Err(Error::Unauthorized(_))
        ));
    })
    .await;
    setup_accounts(addr, pin).await;

    // A different pin is refused before anything is sent.
    let a = address.clone();
    blocking(move || {
        let other = pa_remote::Fingerprint::of_der(b"another certificate");
        let c = Client::new(&ClientConfig::new(&a, Trust::Pinned(other)).unwrap()).unwrap();
        assert!(matches!(
            c.login("Kira", "kira's own password"),
            Err(Error::Untrusted(_))
        ));
    })
    .await;

    // Sign in, browse, rotate tokens.
    let a = address.clone();
    let dune_bytes = dune.clone();
    let expected_server_id = server_id.clone();
    blocking(move || {
        let config = ClientConfig::new(&a, Trust::Pinned(pin)).unwrap();
        let client = Client::new(&config).unwrap();
        let first_refresh = client.login("Kira", "kira's own password").unwrap();

        let libraries = client.libraries().unwrap();
        assert_eq!(libraries.len(), 1);
        assert_eq!(libraries[0].name, "Films");
        assert_eq!((libraries[0].movies, libraries[0].shows), (1, 1));
        let movies = client.items(ItemQuery::default()).unwrap();
        assert_eq!(movies.items[0].title, "Dune");
        // Item ids live in the namespace of the server (SRV-022).
        let server_id = client.server_id().unwrap();
        assert_eq!(server_id, expected_server_id);
        assert_eq!(
            movies.items[0].global_id("unused"),
            format!("{server_id}:{}", movies.items[0].id)
        );
        assert_eq!(movies.items[0].sources[0].server_id, server_id);
        let shows = client
            .items(ItemQuery {
                kind: ListKind::Shows,
                ..ItemQuery::default()
            })
            .unwrap();
        let dark = client.item(&shows.items[0].id).unwrap();
        assert_eq!(dark.episodes.len(), 1);
        assert_eq!(
            client
                .image(&movies.items[0].id, ImageKind::Poster, Some(200))
                .unwrap(),
            JPEG
        );
        assert!(matches!(
            client.image(&movies.items[0].id, ImageKind::Backdrop, None),
            Err(Error::NotFound(_))
        ));
        assert_eq!(client.search("dark", 10).unwrap()[0].title, "Dark");
        assert_eq!(client.profile().unwrap().name, "Kira");
        let key = "tmdb:movie:438631";
        assert_eq!(client.progress(key).unwrap(), None);
        let p = client
            .set_progress(
                key,
                ProgressUpdate {
                    position_ms: Some(5_000),
                    duration_ms: Some(100_000),
                    watched: None,
                },
            )
            .unwrap();
        assert_eq!(p.position_ms, 5_000);
        assert_eq!(client.history(None, 10).unwrap().len(), 1);

        // The library as a tree.
        let fs = Arc::new(ServerFs::new(Arc::new(client)).with_read_ahead(1 << 20));
        let names: Vec<_> = fs
            .list(&VfsPath::root())
            .unwrap()
            .into_iter()
            .map(|e| e.name)
            .collect();
        assert_eq!(names, ["Films"]);
        let path = VfsPath::parse("/Films/Movies/Dune (2021)/Dune.2021.2160p.mkv").unwrap();
        let meta = fs.stat(&path).unwrap();
        assert_eq!(meta.size, dune_bytes.len() as u64);
        let file = fs.open(&path).unwrap();
        let mut all = vec![0; dune_bytes.len()];
        file.read_exact_at(0, &mut all).unwrap();
        assert_eq!(all, dune_bytes, "whole file over several range blocks");
        let mut tail = [0; 100];
        file.read_exact_at(dune_bytes.len() as u64 - 100, &mut tail)
            .unwrap();
        assert_eq!(&tail[..], &dune_bytes[dune_bytes.len() - 100..]);
        let poster = fs
            .open(&VfsPath::parse("/Films/Movies/Dune (2021)/poster.jpg").unwrap())
            .unwrap();
        let mut buf = vec![0; JPEG.len()];
        poster.read_exact_at(0, &mut buf).unwrap();
        assert_eq!(buf, JPEG);
        assert_eq!(
            fs.stat(&VfsPath::parse("/Films/nothing").unwrap())
                .unwrap_err()
                .kind(),
            ErrorKind::NotFound
        );

        // LIB-034: the server hands over the hash its scan has computed, and
        // the app that has the same folder as a share shows every film once,
        // by the server.
        let film = "Movies/Dune (2021)/Dune.2021.2160p.mkv";
        assert_eq!(
            fs.known_oshash(&path),
            Some((
                dune_bytes.len() as u64,
                pa_catalog::fingerprint::oshash_file(&share.join(film)).unwrap()
            ))
        );
        one_folder_two_ways(&share, Arc::clone(&fs), film);

        // A new client resumes with the refresh token; each exchange
        // rotates it and hands the new one to the sink.
        let stored = Arc::new(Mutex::new(first_refresh.clone()));
        let sink_store = Arc::clone(&stored);
        let resumed = Client::new(&config).unwrap().with_refresh_token(
            &first_refresh,
            Some(Arc::new(move |t: &str| {
                *sink_store.lock().unwrap() = t.to_owned();
            })),
        );
        assert_eq!(resumed.libraries().unwrap().len(), 1);
        let rotated = stored.lock().unwrap().clone();
        assert_ne!(rotated, first_refresh, "the refresh token rotated");

        // Reusing the old one ends the session (SRV-003 reuse detection):
        // even the rotated token stops working.
        let replay = Client::new(&config)
            .unwrap()
            .with_refresh_token(&first_refresh, None);
        assert!(matches!(replay.libraries(), Err(Error::Unauthorized(_))));
        let after = Client::new(&config)
            .unwrap()
            .with_refresh_token(&rotated, None);
        let err = after.libraries().unwrap_err();
        assert!(matches!(err, Error::Unauthorized(_)), "{err}");
        assert_eq!(
            pa_remote::vfs_error(&err).kind(),
            ErrorKind::AuthenticationFailed
        );
    })
    .await;

    // The app: the server as a source of its own library, scanned like any
    // other source and shown with the same views (mode A).
    let a = address.clone();
    let app = tmp.path().join("app");
    let dune_played = dune.clone();
    blocking(move || {
        use pa_catalog::{Catalog, SourcesConnector};
        use pa_secrets::{MemoryStore, SecretString};
        use pa_sources::{SourceKind, SourceManager};

        std::fs::create_dir_all(&app).unwrap();
        let db = app.join("library.db");
        let cat = Arc::new(Catalog::open(&db).unwrap());
        let secrets = Arc::new(MemoryStore::new());
        let manager = Arc::new(SourceManager::open(&db, secrets).unwrap());
        cat.set_connector(Arc::new(SourcesConnector::new(Arc::clone(&manager))));

        let probe = pa_sources::kinolune_probe(&a).unwrap();
        let fp = probe.fingerprint.unwrap().to_string();
        let password = SecretString::new("kira's own password");
        assert!(
            pa_sources::kinolune_sign_in(&a, Some(&fp), "Kira", &SecretString::new("wrong one"))
                .is_err()
        );
        let account = pa_sources::kinolune_sign_in(&a, Some(&fp), "Kira", &password).unwrap();
        let first = account.refresh_token.expose().to_owned();
        let source = manager
            .create_kinolune(account, Some("Home server"))
            .unwrap();
        assert_eq!(source.kind, SourceKind::Kinolune);
        assert_eq!(source.options.tls_pin.as_deref(), Some(fp.as_str()));
        let raw = std::fs::read(&db).unwrap();
        for secret in [password.expose(), first.as_str()] {
            assert!(!raw.windows(secret.len()).any(|w| w == secret.as_bytes()));
        }
        assert_eq!(manager.check(source.id).unwrap().online, Some(true));

        let mut errors = Vec::new();
        cat.scan(Some(source.id), &CancelToken::new(), &mut |u| {
            errors.extend(u.error)
        })
        .unwrap();
        assert!(errors.is_empty(), "{errors:?}");
        let movies: Vec<_> = cat.movies().unwrap().into_iter().map(|m| m.title).collect();
        assert_eq!(movies, ["Dune"]);
        let shows = cat.shows().unwrap();
        assert_eq!(shows[0].title, "Dark");
        assert_eq!(cat.episodes(shows[0].id).unwrap().len(), 1);

        // The stored token rotated with the scan's refresh.
        let tree = manager.kinolune(source.id).unwrap();
        let now = tree.client().profile().unwrap();
        assert_eq!(now.name, "Kira");

        // Settings changed (as after a change of networks) while the client
        // before is still at work: both go on with one session (BUG-642).
        let with_timeout = |secs: u32| {
            manager
                .update(
                    source.id,
                    pa_sources::SourceUpdate {
                        options: Some(pa_sources::SourceOptions {
                            timeout_secs: Some(secs),
                            ..manager.get(source.id).unwrap().options
                        }),
                        ..Default::default()
                    },
                )
                .unwrap();
            manager.kinolune(source.id).unwrap()
        };
        let (one, two) = (with_timeout(21), with_timeout(22));
        assert!(!Arc::ptr_eq(&one, &two));
        assert_eq!(one.client().profile().unwrap().name, "Kira");
        assert_eq!(two.client().profile().unwrap().name, "Kira");
        assert_eq!(two.client().profile().unwrap().name, "Kira");
        assert_eq!(one.client().profile().unwrap().name, "Kira");

        // Direct play (SRV-007): the player opens the app's loopback proxy,
        // which reads the server file through a stream link, seeking with
        // ranges like libmpv, Media3 and AVPlayer do.
        let path = VfsPath::parse("/Films/Movies/Dune (2021)/Dune.2021.2160p.mkv").unwrap();
        let opener = Arc::new(pa_catalog::SourceOpener::new(Arc::clone(&cat)));
        let proxy = pa_proxy::Proxy::start(opener, pa_proxy::ProxyOptions::default()).unwrap();
        let url = proxy.url(&pa_catalog::SourceOpener::resource(source.id, &path));
        let size = dune_played.len() as u64;
        for (start, end) in [
            (0, 999),
            (size / 2, size / 2 + 65_535),
            (size - 10, size - 1),
        ] {
            let (status, body) = loopback_get(&url, &format!("bytes={start}-{end}"));
            assert_eq!(status, 206, "{start}-{end}");
            assert_eq!(
                body,
                &dune_played[usize::try_from(start).unwrap()..=usize::try_from(end).unwrap()]
            );
        }
        // The link itself, for a player that pins the certificate.
        let link = tree.stream_link(&path).unwrap();
        assert_eq!(link.size, size);
        assert_eq!(link.content_type, "video/x-matroska");
        let full = tree.client().stream_url(&link);
        assert!(full.starts_with(&format!("{a}/api/v1/stream/")), "{full}");
        let bytes = tree.client().read_stream(&link, 1_000, 24).unwrap();
        assert_eq!(bytes, &dune_played[1_000..1_024]);
    })
    .await;

    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}

/// `GET url` with a `Range` from the loopback proxy, as a player does.
fn loopback_get(url: &str, range: &str) -> (u16, Vec<u8>) {
    use std::io::{Read, Write};
    let rest = url.trim_start_matches("http://");
    let (host, path) = rest.split_at(rest.find('/').unwrap());
    let mut s = std::net::TcpStream::connect(host).unwrap();
    write!(
        s,
        "GET {path} HTTP/1.1\r\nHost: {host}\r\nRange: {range}\r\nConnection: close\r\n\r\n"
    )
    .unwrap();
    let mut raw = Vec::new();
    s.read_to_end(&mut raw).unwrap();
    let end = raw.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    let head = String::from_utf8_lossy(&raw[..end]).into_owned();
    let status = head.split(' ').nth(1).unwrap().parse().unwrap();
    (status, raw[end + 4..].to_vec())
}

/// The administrator from loopback, then a member.
async fn setup_accounts(addr: std::net::SocketAddr, pin: pa_remote::Fingerprint) {
    let address = format!("https://{addr}");
    blocking(move || {
        // Raw calls through a pinned reqwest client of our own would
        // duplicate pa-remote; use its public pieces instead: a plain
        // pinned client for setup.
        let http = reqwest_like(&address, pin);
        let tokens = http(
            "POST",
            "/api/v1/auth/setup",
            None,
            r#"{"name":"Admin","password":"correct horse battery"}"#,
        );
        let admin = tokens["tokens"]["access_token"]
            .as_str()
            .unwrap()
            .to_owned();
        http(
            "POST",
            "/api/v1/users",
            Some(&admin),
            r#"{"name":"Kira","password":"kira's own password"}"#,
        );
    })
    .await;
}

/// A tiny pinned HTTPS JSON caller for the setup calls.
fn reqwest_like(
    address: &str,
    pin: pa_remote::Fingerprint,
) -> impl Fn(&str, &str, Option<&str>, &str) -> serde_json::Value {
    use std::io::{Read, Write};
    let address = address.to_owned();
    move |method, path, token, body| {
        let host = address.trim_start_matches("https://").to_owned();
        let config = pa_discovery::PinnedVerifier::client_config(pin).unwrap();
        let name = rustls::pki_types::ServerName::try_from("localhost").unwrap();
        let mut conn = rustls::ClientConnection::new(Arc::new(config), name).unwrap();
        let mut tcp = std::net::TcpStream::connect(&host).unwrap();
        let mut tls = rustls::Stream::new(&mut conn, &mut tcp);
        let auth = token
            .map(|t| format!("Authorization: Bearer {t}\r\n"))
            .unwrap_or_default();
        write!(
            tls,
            "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n{auth}\
             Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        )
        .unwrap();
        let mut raw = Vec::new();
        let _ = tls.read_to_end(&mut raw);
        let text = String::from_utf8_lossy(&raw);
        let status: u16 = text.split(' ').nth(1).unwrap().parse().unwrap();
        assert!((200..300).contains(&status), "{text}");
        let json = text.split_once("\r\n\r\n").unwrap().1;
        serde_json::from_str(json).unwrap_or(serde_json::Value::Null)
    }
}

/// SRV-030: «Удалить» in the app on films of the server. Nobody but the
/// owner; a device without the password goes through the owner's session.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_app_deletes_films_at_the_server() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    media(&root, "Dune (2021)/Dune.2021.mkv", 1);
    std::fs::write(root.join("Dune (2021)/Dune.2021.ru.srt"), "1").unwrap();
    media(&root, "Heat (1995)/Heat.1995.mkv", 2);
    media(&root, "Ronin (1998)/Ronin.1998.mkv", 3);
    std::fs::write(root.join("diary.txt"), "mine").unwrap();
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        metadata: pa_server::config::MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, &data).await.unwrap();
    let pin = server.fingerprint().unwrap();
    let catalog = server.media().catalog().clone();
    let films = root.clone();
    blocking(move || {
        catalog
            .add_source(None, "local", "Films", films.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
    })
    .await;
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    setup_accounts(addr, pin).await;

    let apps = tmp.path().join("apps");
    blocking(move || {
        let address = format!("https://{addr}");
        let config = ClientConfig::new(&address, Trust::Pinned(pin)).unwrap();
        let sign_in = |name: &str, password: &str| {
            let c = Client::new(&config).unwrap();
            c.login(name, password).unwrap();
            Arc::new(c)
        };
        // An app of its own, with the server added as a person adds it.
        let app = |name: &str, password: &str, dir: &str| {
            let db = apps.join(dir).join("library.db");
            std::fs::create_dir_all(db.parent().unwrap()).unwrap();
            let app = Catalog::open(&db).unwrap();
            let secrets = Arc::new(pa_secrets::MemoryStore::new());
            let manager = Arc::new(pa_sources::SourceManager::open(&db, secrets).unwrap());
            app.set_connector(Arc::new(pa_catalog::SourcesConnector::new(Arc::clone(
                &manager,
            ))));
            let password = pa_secrets::SecretString::new(password);
            let account =
                pa_sources::kinolune_sign_in(&address, Some(&pin.to_string()), name, &password)
                    .unwrap();
            manager.create_kinolune(account, Some("Home")).unwrap();
            app.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
            app
        };
        let film = |app: &Catalog, title: &str| {
            let all = app.movies().unwrap();
            all.into_iter().find(|m| m.title == title).map(|m| m.id)
        };

        // A member: refused, and nothing is touched.
        let kira = app("Kira", "kira's own password", "kira");
        let dune = film(&kira, "Dune").unwrap();
        assert!(kira.delete_sources(dune).unwrap().is_empty());
        for e in [
            kira.plan_delete(&[dune]).map(|_| ()).unwrap_err(),
            kira.delete_items(&[dune], true).map(|_| ()).unwrap_err(),
        ] {
            assert!(matches!(e, pa_catalog::Error::Denied(_)), "{e}");
        }
        assert!(root.join("Dune (2021)/Dune.2021.mkv").exists());

        // The owner typed the password on this device: to the trash.
        let owner = sign_in("Admin", "correct horse battery");
        pa_remote::keep_owner(&owner);
        let plan = kira.plan_delete(&[dune]).unwrap();
        assert_eq!(plan[0].plan.entries[0].path.as_str(), "/Films/Dune (2021)");
        assert!(plan[0].plan.size() > 0);
        assert!(root.join("Dune (2021)/Dune.2021.mkv").exists());
        let done = kira.delete_items(&[dune], false).unwrap();
        assert_eq!(done.removed, 1);
        assert!(!root.join("Dune (2021)").exists());
        assert!(root.join(".kinolune-trash").exists());
        assert_eq!(film(&kira, "Dune"), None);
        assert!(film(&kira, "Heat").is_some());

        // Its trash: one line for the film, and back it comes.
        let trash = owner.trash().unwrap().unwrap();
        assert_eq!(trash.len(), 1, "{trash:?}");
        let item = &trash[0].film;
        assert_eq!((item.path.as_str(), item.folder), ("Dune (2021)", true));
        owner.restore_trashed(item.library_id, &item.id).unwrap();
        assert!(root.join("Dune (2021)/Dune.2021.ru.srt").exists());
        assert!(owner.trash().unwrap().unwrap().is_empty());
        assert!(matches!(
            owner.purge_trashed(item.library_id, &item.id),
            Err(Error::NotFound(_))
        ));
        kira.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
        let dune = film(&kira, "Dune").expect("back in the app");
        kira.delete_items(&[dune], false).unwrap();

        // The session is over: refused again.
        drop(owner);
        let heat = film(&kira, "Heat").unwrap();
        assert!(kira.delete_items(&[heat], true).is_err());

        // The source itself is signed in as the owner: at once and for good.
        let own = app("Admin", "correct horse battery", "own");
        let heat = film(&own, "Heat").unwrap();
        own.delete_items(&[heat], true).unwrap();
        assert!(!root.join("Heat (1995)").exists());
        let trash = std::fs::read_dir(root.join(".kinolune-trash")).unwrap();
        assert_eq!(trash.count(), 1, "only Dune");
        assert!(root.join("Ronin (1998)/Ronin.1998.mkv").exists());
        assert_eq!(std::fs::read(root.join("diary.txt")).unwrap(), b"mine");
    })
    .await;
    let _ = stop.send(());
    task.await.unwrap().unwrap();
}

/// SRV-037: a film sent from the app is in the library of the server, also
/// when the connection broke in the middle.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_app_sends_films_to_the_server() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        metadata: pa_server::config::MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, &data).await.unwrap();
    let pin = server.fingerprint().unwrap();
    let catalog = server.media().catalog().clone();
    let films = root.clone();
    blocking(move || {
        catalog
            .add_source(None, "local", "Films", films.to_str().unwrap(), None)
            .unwrap();
    })
    .await;
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    setup_accounts(addr, pin).await;

    blocking(move || {
        let address = format!("https://{addr}");
        let config = ClientConfig::new(&address, Trust::Pinned(pin)).unwrap();
        let sign_in = |name: &str, password: &str| {
            let c = Client::new(&config).unwrap();
            c.login(name, password).unwrap();
            Arc::new(c)
        };
        let p = |path: &str| VfsPath::parse(path).unwrap();
        // Bytes that differ from place to place: a piece put twice shows.
        let film: Vec<u8> = (0..1_500_000u32).flat_map(u32::to_le_bytes).collect();
        let send = |fs: &ServerFs, dir: &str, name: &str, bytes: &[u8], stop_at: u64| {
            let mut seen = Vec::new();
            let r = fs.as_media_receiver().unwrap().receive(
                &p(dir),
                name,
                &mut std::io::Cursor::new(bytes),
                &mut |done, _| {
                    seen.push(done);
                    done < stop_at
                },
            );
            (r, seen)
        };

        // A member may watch, not fill the disk.
        let kira = ServerFs::new(sign_in("Kira", "kira's own password"));
        assert!(!kira.as_media_receiver().unwrap().receives().unwrap());
        let (refused, _) = send(&kira, "/Films", "Dune.mkv", &film, u64::MAX);
        assert_eq!(refused.unwrap_err().kind(), ErrorKind::PermissionDenied);

        let owner = sign_in("Admin", "correct horse battery");
        let fs = ServerFs::new(Arc::clone(&owner));
        assert!(fs.as_media_receiver().unwrap().receives().unwrap());

        // The app was closed in the middle (the data ends with an error), and
        // another start goes on from what the server has.
        struct Broken<'a>(std::io::Cursor<&'a [u8]>, bool);
        impl std::io::Read for Broken<'_> {
            fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                if self.1 && self.0.position() == 1 << 20 {
                    return Err(std::io::ErrorKind::ConnectionReset.into());
                }
                self.0.read(buf)
            }
        }
        impl std::io::Seek for Broken<'_> {
            fn seek(&mut self, to: std::io::SeekFrom) -> std::io::Result<u64> {
                // The key reads the start first; the second piece breaks.
                self.1 = to == std::io::SeekFrom::Start(1 << 20);
                self.0.seek(to)
            }
        }
        let mut broken = Broken(std::io::Cursor::new(&film), false);
        fs.as_media_receiver()
            .unwrap()
            .receive(
                &p("/Films/Dune (2021)"),
                "Dune.mkv",
                &mut broken,
                &mut |_, _| true,
            )
            .unwrap_err();
        assert!(!root.join("Dune (2021)").exists(), "no half of a film");
        let (at, seen) = send(&fs, "/Films/Dune (2021)", "Dune.mkv", &film, u64::MAX);
        assert_eq!(at.unwrap().as_str(), "/Films/Dune (2021)/Dune.mkv");
        assert_eq!(seen[0], 1 << 20, "goes on: {seen:?}");
        assert_eq!(seen.last(), Some(&(film.len() as u64)));
        let there = root.join("Dune (2021)/Dune.mkv");
        assert!(std::fs::read(&there).unwrap() == film);
        let uploads = || {
            std::fs::read_dir(root.join(".kinolune-uploads"))
                .unwrap()
                .count()
        };
        assert_eq!(uploads(), 0);

        // The answer was lost: once more sends nothing and makes no copy.
        let (at, seen) = send(&fs, "/Films/Dune (2021)", "Dune.mkv", &film, u64::MAX);
        assert_eq!(at.unwrap().as_str(), "/Films/Dune (2021)/Dune.mkv");
        assert_eq!(seen, [film.len() as u64]);
        // Another film of that name keeps both.
        let (at, _) = send(&fs, "/Films/Dune (2021)", "Dune.mkv", b"other", u64::MAX);
        assert_eq!(at.unwrap().as_str(), "/Films/Dune (2021)/Dune (2).mkv");
        assert!(std::fs::read(&there).unwrap() == film);

        // Cancelled: nothing stays.
        let (gone, _) = send(&fs, "/Films", "Heat.mkv", &film, 1);
        assert_eq!(gone.unwrap_err().kind(), ErrorKind::Cancelled);
        assert_eq!(uploads(), 0);
        for (dir, name) in [
            ("/Films", "run.sh"),
            ("/Films/.ssh", "a.mkv"),
            ("/Nowhere", "a.mkv"),
        ] {
            send(&fs, dir, name, b"x", u64::MAX).0.expect_err(name);
        }

        // In the library by itself, nobody asked for a scan.
        let until = std::time::Instant::now() + std::time::Duration::from_secs(20);
        loop {
            let list = owner
                .items(ItemQuery {
                    kind: ListKind::Movies,
                    ..ItemQuery::default()
                })
                .unwrap();
            if list.items.iter().any(|i| i.title == "Dune") {
                break;
            }
            assert!(std::time::Instant::now() < until, "{list:?}");
            std::thread::sleep(std::time::Duration::from_millis(100));
        }

        // The owner typed the password on this device: it sends too.
        pa_remote::keep_owner(&owner);
        assert!(kira.as_media_receiver().unwrap().receives().unwrap());
        let (at, _) = send(&kira, "/Films", "Heat.1995.mkv", b"heat", u64::MAX);
        at.unwrap();
        assert!(root.join("Heat.1995.mkv").exists());
    })
    .await;
    let _ = stop.send(());
    task.await.unwrap().unwrap();
}

/// Answers like TMDB for one film and counts what it is asked.
#[derive(Default)]
struct OneFilm {
    asked: Mutex<Vec<String>>,
    silent: bool,
}

struct Asked(Arc<OneFilm>);

impl pa_catalog::pa_metadata::http::HttpTransport for Asked {
    fn get(
        &self,
        r: &pa_catalog::pa_metadata::http::HttpRequest,
    ) -> Result<
        pa_catalog::pa_metadata::http::HttpResponse,
        pa_catalog::pa_metadata::http::TransportError,
    > {
        self.0.asked.lock().unwrap().push(r.path.clone());
        if self.0.silent {
            return Err(pa_catalog::pa_metadata::http::TransportError(
                "not to be asked".into(),
            ));
        }
        let asks = |title: &str| r.query.iter().any(|(_, v)| v == title);
        let (status, body) = match r.path.as_str() {
            "/search/movie" if asks("Dune") => (
                200,
                r#"{"page":1,"results":[{"id":438631,"title":"Дюна","original_title":"Dune",
                    "release_date":"2021-09-15","popularity":90}]}"#,
            ),
            "/search/tv" if asks("Dark") => (
                200,
                r#"{"page":1,"results":[{"id":70523,"name":"Тьма","original_name":"Dark",
                    "first_air_date":"2017-12-01","popularity":90}]}"#,
            ),
            "/tv/70523" => (
                200,
                r#"{"id":70523,"name":"Тьма","original_name":"Dark","original_language":"de",
                    "overview":"Пропал мальчик.","first_air_date":"2017-12-01",
                    "status":"Ended","poster_path":"/dark-ru.jpg","number_of_seasons":1,
                    "genres":[{"id":18,"name":"драма"}]}"#,
            ),
            "/tv/70523/season/1" => (
                200,
                r#"{"id":1,"season_number":1,"name":"Сезон 1","episodes":[
                    {"id":11,"episode_number":1,"season_number":1,"name":"Тайны"}]}"#,
            ),
            "/tv/70523/credits" => (200, r#"{"id":70523,"cast":[],"crew":[]}"#),
            "/tv/70523/content_ratings" => (200, r#"{"id":70523,"results":[]}"#),
            "/tv/70523/translations" => (200, r#"{"id":70523,"translations":[]}"#),
            "/search/movie" | "/search/tv" => (
                200,
                r#"{"page":1,"results":[],"total_pages":0,"total_results":0}"#,
            ),
            "/movie/438631" => (
                200,
                r#"{"id":438631,"title":"Дюна","original_title":"Dune","original_language":"en",
                    "overview":"Пустынная планета.","release_date":"2021-09-15",
                    "status":"Released","runtime":155,"poster_path":"/dune-ru.jpg",
                    "genres":[{"id":878,"name":"фантастика"}]}"#,
            ),
            "/movie/438631/credits" => (200, r#"{"id":438631,"cast":[],"crew":[]}"#),
            "/movie/438631/release_dates" => (200, r#"{"id":438631,"results":[]}"#),
            "/movie/438631/translations" => (200, r#"{"id":438631,"translations":[]}"#),
            _ => (404, r#"{"status_message":"no such thing"}"#),
        };
        Ok(pa_catalog::pa_metadata::http::HttpResponse {
            status,
            headers: vec![],
            body: body.to_owned(),
        })
    }
}

const PICTURE: &[u8] = &[0xFF, 0xD8, 0xFF, 0xE0, 0, 0];

struct OnePicture;

impl pa_imagecache::ImageFetcher for OnePicture {
    fn fetch(&self, _: &str) -> Result<pa_imagecache::Fetched, pa_imagecache::FetchError> {
        Ok(pa_imagecache::Fetched {
            status: 200,
            body: PICTURE.to_vec(),
        })
    }
}

/// SRV-032: the second device of the household. The server has recognized the
/// library; the app shows the same and asks no provider anything.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_new_device_gets_the_ready_library() {
    use pa_catalog::pa_metadata::cache::{MemoryCache, ProviderCache, SqliteCache};
    use pa_catalog::pa_metadata::clock::ManualClock;
    use pa_catalog::pa_metadata::key::Keys;
    use pa_catalog::pa_metadata::tmdb::{TmdbClient, TmdbConfig};
    use pa_catalog::{Catalog, MetadataOptions, MetadataProviders};

    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    media(&root, "Dune (2021)/Dune.2021.mkv", 1);
    media(&root, "Zzyzx Qwerty 2003.mkv", 2);
    media(&root, "Dark/Season 1/Dark.S01E01.mkv", 3);
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        metadata: pa_server::config::MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let with_key = move |key: Option<&str>, fake: &Arc<OneFilm>, cache: Arc<dyn ProviderCache>| {
        let mut config = TmdbConfig::default();
        config.retry.max_retries = 0;
        MetadataProviders {
            tmdb: Some(Arc::new(TmdbClient::new(
                config,
                Keys::none().with_user_key(key),
                Arc::new(Asked(Arc::clone(fake))),
                cache,
                Arc::new(ManualClock::at_unix(now)),
            ))),
            anilist: None,
            shikimori: None,
            anime_mappings: None,
            anime_titles: None,
            extra: Default::default(),
            ai: None,
            translator: None,
        }
    };
    let providers = move |fake: &Arc<OneFilm>, cache: Arc<dyn ProviderCache>| {
        with_key(Some("test-key"), fake, cache)
    };
    let look = |cat: &Catalog, p: &MetadataProviders| {
        cat.fetch_metadata(
            p,
            &MetadataOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap()
    };

    // SRV-036: a picture the server keeps; nothing here may ask TMDB.
    let poster = "https://image.tmdb.org/t/p/w342/dune.jpg";
    let images = data.join(pa_server::media::IMAGE_CACHE_DIR);
    pa_imagecache::ImageCache::open(&images, Default::default(), Arc::new(OnePicture))
        .unwrap()
        .get(poster, None)
        .unwrap();
    let server = Server::bind(&config, &data).await.unwrap();
    let pin = server.fingerprint().unwrap();
    let catalog = server.media().catalog().clone();
    let (films, kept) = (root.clone(), data.join("cache/metadata"));
    let asked = blocking(move || {
        catalog
            .add_source(None, "local", "Films", films.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
        std::fs::create_dir_all(&kept).unwrap();
        let cache = SqliteCache::open(&kept.join("provider-cache.sqlite")).unwrap();
        // A question about something private stays at home.
        let entry = pa_catalog::pa_metadata::cache::CacheEntry {
            body: "{}".into(),
            fetched_at: now,
            expires_at: now + 1_000,
        };
        cache.put("acoustid", "acoustid:/lookup", &entry).unwrap();
        let fake = Arc::new(OneFilm::default());
        look(&catalog, &providers(&fake, Arc::new(cache)));
        fake.asked.lock().unwrap().len()
    })
    .await;
    assert!(asked >= 3, "the server itself asks: {asked}");
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    setup_accounts(addr, pin).await;

    // BUG-784: an app without a TMDB key. Its server knows the film and the
    // series; its own films nobody knows, and that is not a failure.
    let db = tmp.path().join("keyless/library.db");
    let mine = tmp.path().join("mine");
    for (i, name) in [
        "Heat", "Ronin", "Alien", "Brazil", "Tenet", "Fargo", "Seven",
    ]
    .iter()
    .enumerate()
    {
        media(
            &mine,
            &format!("{name} (1999)/{name}.1999.mkv"),
            10 + i as u8,
        );
    }
    blocking(move || {
        std::fs::create_dir_all(db.parent().unwrap()).unwrap();
        let app = Catalog::open(&db).unwrap();
        let secrets = Arc::new(pa_secrets::MemoryStore::new());
        let manager = Arc::new(pa_sources::SourceManager::open(&db, secrets).unwrap());
        app.set_connector(Arc::new(pa_catalog::SourcesConnector::new(Arc::clone(
            &manager,
        ))));
        app.add_source(None, "local", "Mine", mine.to_str().unwrap(), None)
            .unwrap();
        let password = pa_secrets::SecretString::new("kira's own password");
        let address = format!("https://{addr}");
        let account =
            pa_sources::kinolune_sign_in(&address, Some(&pin.to_string()), "Kira", &password)
                .unwrap();
        manager.create_kinolune(account, Some("Home")).unwrap();
        app.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
        let fake = Arc::new(OneFilm::default());
        let shared = app.shared_answers(Arc::new(MemoryCache::default()));
        let report = look(&app, &with_key(None, &fake, shared));
        assert_eq!(*fake.asked.lock().unwrap(), Vec::<String>::new());
        assert!(!report.stopped && report.failed == 0, "{report:?}");
        assert_eq!(report.matched, 2, "{report:?}");
        let movies = app.movies().unwrap();
        let dune = movies.iter().find(|m| m.title == "Дюна").expect("Dune");
        assert!(dune.poster_url.is_some());
        let shows = app.shows().unwrap();
        let dark = shows.iter().find(|s| s.title == "Тьма").expect("Dark");
        assert!(dark.poster_url.is_some());

        // A key comes: now they are looked up at once.
        look(&app, &providers(&fake, Arc::new(MemoryCache::default())));
        let asked = fake.asked.lock().unwrap().len();
        assert!(asked >= 7, "{asked}");
    })
    .await;

    let db = tmp.path().join("app/library.db");
    blocking(move || {
        std::fs::create_dir_all(db.parent().unwrap()).unwrap();
        let app = Catalog::open(&db).unwrap();
        let secrets = Arc::new(pa_secrets::MemoryStore::new());
        let manager = Arc::new(pa_sources::SourceManager::open(&db, secrets).unwrap());
        app.set_connector(Arc::new(pa_catalog::SourcesConnector::new(Arc::clone(
            &manager,
        ))));
        let password = pa_secrets::SecretString::new("kira's own password");
        let address = format!("https://{addr}");
        let account =
            pa_sources::kinolune_sign_in(&address, Some(&pin.to_string()), "Kira", &password)
                .unwrap();
        let source = manager.create_kinolune(account, Some("Home")).unwrap();
        app.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();

        let fake = Arc::new(OneFilm {
            silent: true,
            ..OneFilm::default()
        });
        let own = Arc::new(MemoryCache::default());
        let shared = app.shared_answers(own.clone());
        look(&app, &providers(&fake, shared));
        assert_eq!(*fake.asked.lock().unwrap(), Vec::<String>::new());
        let dune = app
            .movies()
            .unwrap()
            .into_iter()
            .find(|m| m.tmdb_id == Some(438_631))
            .expect("Dune is known");
        assert_eq!(dune.title, "Дюна");
        assert_eq!(dune.overview.as_deref(), Some("Пустынная планета."));
        assert!(dune.poster_url.is_some());
        let shows = app.shows().unwrap();
        assert!(
            shows
                .iter()
                .any(|s| s.title == "Тьма" && s.poster_url.is_some())
        );
        assert!(!own.is_empty(), "kept for when the server is off");

        // So does the picture, and no other address is asked for anybody.
        let app = Arc::new(app);
        let pictures = pa_catalog::ServerPictures::new(&app);
        assert_eq!(pictures.get(poster).as_deref(), Some(PICTURE));
        let picture = |url: &str| manager.kinolune(source.id).unwrap().client().picture(url);
        assert_eq!(picture("https://127.0.0.1/a.jpg").unwrap(), None);

        // Only what is about films leaves the server.
        let client = manager.kinolune(source.id).unwrap();
        let ask = |k: &str| client.client().answers(&[k.to_owned()]).unwrap().len();
        assert_eq!(ask("acoustid:/lookup"), 0);
        assert_eq!(ask("tmdb:/nothing"), 0);
        let many: Vec<String> = (0..101).map(|i| format!("tmdb:/{i}")).collect();
        assert!(client.client().answers(&many).is_err());
    })
    .await;
    let _ = stop.send(());
    task.await.unwrap().unwrap();
}

/// SRV-028: a folder one device adds is on the others at once, and so are
/// the films that come later: the app listens to its server all the time.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_folder_added_on_one_device_is_on_the_other() {
    use pa_catalog::watch::{LibraryWatcher, WatchOptions, WatchReason};
    use pa_remote::admin::{Content, NewLibrary};
    use std::time::{Duration, Instant};

    let tmp = tempfile::tempdir().unwrap();
    let root = std::fs::canonicalize(tmp.path()).unwrap().join("media");
    media(&root, "Films/Dune (2021)/Dune.2021.mkv", 1);
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let mut config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Config::default()
    };
    config.metadata.enabled = false;
    config.folders.roots = vec![root.clone()];
    let server = Server::bind(&config, &data).await.unwrap();
    let pin = server.fingerprint().unwrap();
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    setup_accounts(addr, pin).await;

    let db = tmp.path().join("app/library.db");
    blocking(move || {
        std::fs::create_dir_all(db.parent().unwrap()).unwrap();
        let address = format!("https://{addr}");
        let app = Arc::new(Catalog::open(&db).unwrap());
        let secrets = Arc::new(pa_secrets::MemoryStore::new());
        let manager = Arc::new(pa_sources::SourceManager::open(&db, secrets).unwrap());
        app.set_connector(Arc::new(pa_catalog::SourcesConnector::new(Arc::clone(
            &manager,
        ))));
        let password = pa_secrets::SecretString::new("correct horse battery");
        let account =
            pa_sources::kinolune_sign_in(&address, Some(&pin.to_string()), "Admin", &password)
                .unwrap();
        manager.create_kinolune(account, Some("Home")).unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let watcher = LibraryWatcher::start(
            Arc::clone(&app),
            WatchOptions {
                // Nothing but the news brings the films.
                network_interval: None,
                ..WatchOptions::default()
            },
            Box::new(move |e| {
                // PLAY-020: every line that opens asks for the discs.
                if e.reason != WatchReason::Discs {
                    let _ = tx.send(e);
                }
            }),
        )
        .unwrap();
        let until = |title: &str| {
            let begun = Instant::now();
            while !app.movies().unwrap().iter().any(|m| m.title == title) {
                let left = Duration::from_secs(30).saturating_sub(begun.elapsed());
                let e = rx.recv_timeout(left).expect(title);
                println!("{:?} after {:?}", e.reason, begun.elapsed());
                assert!(e.error.is_none(), "{e:?}");
                assert!(matches!(e.reason, WatchReason::Start | WatchReason::News));
            }
        };
        let first = rx.recv_timeout(Duration::from_secs(30)).unwrap();
        assert_eq!(first.reason, WatchReason::Start);
        assert!(app.movies().unwrap().is_empty());

        // The other device.
        let trust = Trust::Pinned(pin);
        let owner = Client::new(&ClientConfig::new(&address, trust).unwrap()).unwrap();
        owner.login("Admin", "correct horse battery").unwrap();
        let films = root.join("Films");
        owner
            .create_library(&NewLibrary {
                name: "Films".into(),
                path: films.to_str().unwrap().into(),
                content: Content::Video,
            })
            .unwrap();
        until("Dune");
        // The server itself notices a new film in it.
        media(&films, "Heat (1995)/Heat.1995.mkv", 2);
        until("Heat");
        watcher.stop();
    })
    .await;
    let _ = stop.send(());
    task.await.unwrap().unwrap();
}

/// Passes connections on to `to` and counts the bytes of its answers.
fn counted(to: std::net::SocketAddr) -> (std::net::SocketAddr, Arc<std::sync::atomic::AtomicU64>) {
    use std::io::{Read as _, Write as _};
    use std::net::{Shutdown, TcpListener, TcpStream};
    use std::sync::atomic::{AtomicU64, Ordering};

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let sum = Arc::new(AtomicU64::new(0));
    let count = Arc::clone(&sum);
    std::thread::spawn(move || {
        for app in listener.incoming().flatten() {
            let Ok(server) = TcpStream::connect(to) else {
                continue;
            };
            let pass = |mut from: TcpStream, mut to: TcpStream, count: Option<Arc<AtomicU64>>| {
                std::thread::spawn(move || {
                    let mut buf = vec![0; 64 * 1024];
                    while let Ok(n) = from.read(&mut buf) {
                        if n == 0 {
                            break;
                        }
                        // Before the client can have it: what it read is counted.
                        if let Some(c) = &count {
                            c.fetch_add(n as u64, Ordering::SeqCst);
                        }
                        if to.write_all(&buf[..n]).is_err() {
                            break;
                        }
                    }
                    let _ = to.shutdown(Shutdown::Write);
                })
            };
            pass(app.try_clone().unwrap(), server.try_clone().unwrap(), None);
            pass(server, app, Some(Arc::clone(&count)));
        }
    });
    (addr, sum)
}

/// SRV-032: the list of a big library is sent whole once; after that only
/// the pages with a change, and what the app has is what a new device gets,
/// whatever came, went or came back in between.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn only_what_changed_is_sent_again() {
    use std::sync::atomic::Ordering;

    let tmp = tempfile::tempdir().unwrap();
    let data = tmp.path().join("data");
    let root = tmp.path().join("media");
    std::fs::create_dir_all(&data).unwrap();
    std::fs::create_dir_all(&root).unwrap();
    let mut config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Config::default()
    };
    config.metadata.enabled = false;
    config.tls.enabled = false;
    let server = Server::bind(&config, &data).await.unwrap();
    let catalog = server.media().catalog().clone();
    let films = root.clone();
    let library = blocking(move || {
        catalog
            .add_source(None, "local", "Films", films.to_str().unwrap(), None)
            .unwrap()
            .id
    })
    .await;
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    blocking(move || {
        let post = |path: &str, body: &str| {
            let http = plain_post(addr, path, body);
            assert!(http.contains(" 200 ") || http.contains(" 201 "), "{http}");
        };
        post(
            "/api/v1/auth/setup",
            r#"{"name":"Admin","password":"correct horse battery"}"#,
        );
        let db = pa_library::rusqlite::Connection::open(data.join("library.sqlite3")).unwrap();
        db.busy_timeout(std::time::Duration::from_secs(5)).unwrap();
        // The server scans what it starts with. None of these films is on the
        // disk: a scan in the middle of the test would take them away.
        let begun = std::time::Instant::now();
        while db
            .query_row(
                "SELECT last_scan_finished_at_ms FROM sources WHERE id = ?1",
                [library],
                |r| r.get::<_, Option<i64>>(0),
            )
            .unwrap()
            .is_none()
        {
            assert!(begun.elapsed().as_secs() < 60, "the first scan never ended");
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        let add = |n: i64| {
            db.execute(
                "INSERT INTO files (source_id, path, size_bytes, mtime_ms, added_at_ms)
                 VALUES (?1, ?2, ?3, 1, 1)",
                pa_library::rusqlite::params![library, format!("/Film {n} (2001)/Film {n}.mkv"), n],
            )
            .unwrap();
        };
        db.execute_batch("BEGIN").unwrap();
        (1..=2_300).for_each(add);
        db.execute_batch("COMMIT").unwrap();

        let (near, sum) = counted(addr);
        let config = ClientConfig::new(&format!("http://{near}"), Trust::System).unwrap();
        let app = Client::new(&config).unwrap();
        app.login("Admin", "correct horse battery").unwrap();
        // Page by page, nothing kept: what a new device gets.
        let whole_list = || {
            let (mut all, mut after) = (Vec::new(), Some(0));
            while let Some(from) = after {
                let page = app.files(library, from, 500).unwrap();
                all.extend(page.files);
                after = page.next;
            }
            all
        };
        let look = |client: &Client| {
            let before = sum.load(Ordering::SeqCst);
            let files = client.all_files(library).unwrap();
            // The proxy counts before it passes on what the client has read.
            (files, sum.load(Ordering::SeqCst) - before)
        };
        let (files, whole) = look(&app);
        assert_eq!(files.len(), 2_300);
        let (same, nothing) = look(&app);
        assert_eq!(same, files);
        assert!(nothing < 3_000, "nothing changed, yet {nothing} bytes came");
        assert!(whole > nothing * 5, "{whole} and {nothing}");

        // One film in the middle goes: its page alone, not those after it.
        db.execute(
            "UPDATE files SET missing_since_ms = 1 WHERE size_bytes = 700",
            [],
        )
        .unwrap();
        let (files, one) = look(&app);
        assert_eq!(files.len(), 2_299);
        assert!(one < whole / 3, "{one} of {whole}");
        println!("whole {whole}, nothing changed {nothing}, one page {one}");

        // Anything, in any order.
        let mut dice = 0x2026_1229_u64;
        let mut roll = |n: u64| {
            dice = dice.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
            (dice >> 33) % n
        };
        let mut last = 2_300;
        for round in 0..40 {
            for _ in 0..=roll(6) {
                let at = i64::try_from(1 + roll(2_300)).unwrap();
                match roll(5) {
                    0 => {
                        last += 1;
                        add(last);
                    }
                    // A whole page and more, away and back.
                    1 => drop(
                        db.execute(
                            "UPDATE files SET missing_since_ms = ?3 WHERE size_bytes BETWEEN ?1 AND ?2",
                            pa_library::rusqlite::params![at, at + 700, (roll(2) == 0).then_some(1)],
                        )
                        .unwrap(),
                    ),
                    2 => drop(
                        db.execute("DELETE FROM files WHERE size_bytes = ?1", [at])
                            .unwrap(),
                    ),
                    3 => drop(
                        db.execute(
                            "UPDATE files SET missing_since_ms = NULL WHERE size_bytes = ?1",
                            [at],
                        )
                        .unwrap(),
                    ),
                    _ => drop(
                        db.execute(
                            "UPDATE files SET mtime_ms = mtime_ms + 1 WHERE size_bytes = ?1",
                            [at],
                        )
                        .unwrap(),
                    ),
                }
            }
            let (mine, _) = look(&app);
            let new = whole_list();
            assert!(mine == new, "round {round}: {} and {}", mine.len(), new.len());
        }
        // Everything goes.
        db.execute("DELETE FROM files", []).unwrap();
        assert!(look(&app).0.is_empty());
        add(1);
        assert_eq!(look(&app).0.len(), 1);
    })
    .await;
    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}

/// One plain request; the whole answer.
fn plain_post(addr: std::net::SocketAddr, path: &str, body: &str) -> String {
    use std::io::{Read as _, Write as _};
    let mut tcp = std::net::TcpStream::connect(addr).unwrap();
    write!(
        tcp,
        "POST {path} HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\n\
         Content-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    )
    .unwrap();
    let mut answer = String::new();
    tcp.read_to_string(&mut answer).unwrap();
    answer
}
