// SPDX-License-Identifier: MPL-2.0
//! SRV-006 end to end: the app's client (`pa-remote`) against a real server
//! over HTTPS with the pinned certificate — sign-in, token rotation, the
//! Media API and the server's libraries as a `pa-vfs` tree.

use std::path::Path;
use std::sync::{Arc, Mutex};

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
                        if n == 0 || to.write_all(&buf[..n]).is_err() {
                            break;
                        }
                        if let Some(c) = &count {
                            c.fetch_add(n as u64, Ordering::SeqCst);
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
