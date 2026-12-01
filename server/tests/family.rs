// SPDX-License-Identifier: MPL-2.0
//! SRV-022 end to end: three equal servers of one family as one library.
//!
//! Three real servers over HTTPS with the same family key and each other as
//! `[family] peers`. The app's client (`pa_remote::family`) sees one
//! catalog: a film on two servers is one entry with two sources. Stopping a
//! server removes only its own entries, without an error; starting it again
//! brings them back. An account made on one server signs in on the others;
//! progress set through one server is seen through the others, also while
//! any one server is off (no leader). A server with another key stays out.

use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_remote::model::{ListKind, ProgressUpdate};
use pa_remote::{Client, Config as ClientConfig, Family, Fingerprint, Trust};
use pa_scanner::CancelToken;
use pa_server::auth::NewUser;
use pa_server::config::{FamilyConfig, MetadataConfig};
use pa_server::{Config, Server};
use tokio::sync::oneshot;
use tokio::task::JoinHandle;

const KEY: &str = "our home family key, shared by every server";
const DUNE: i64 = 438_631;
const ARRIVAL: i64 = 329_865;
const PASSWORD: &str = "kira's own password";

/// Runs blocking client code off the async workers.
async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

fn free_port() -> u16 {
    std::net::TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port()
}

/// A film with an NFO that names its TMDB id (as a recognized file does).
fn film(root: &Path, folder: &str, file: &str, title: &str, tmdb: Option<i64>) {
    let dir = root.join(folder);
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join(file), vec![7u8; 4096]).unwrap();
    if let Some(id) = tmdb {
        let stem = file.rsplit_once('.').unwrap().0;
        std::fs::write(
            dir.join(format!("{stem}.nfo")),
            format!(
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<movie>\n  <title>{title}</title>\n  \
                 <uniqueid type=\"tmdb\" default=\"true\">{id}</uniqueid>\n</movie>\n"
            ),
        )
        .unwrap();
    }
}

/// A running server: how to stop it and its task.
type Running = (
    oneshot::Sender<()>,
    JoinHandle<Result<(), pa_server::Error>>,
);

/// One member: its folders and its address, running or not.
struct Member {
    data: PathBuf,
    media: PathBuf,
    port: u16,
    peers: Vec<String>,
    key: String,
    pin: Option<Fingerprint>,
    id: String,
    running: Option<Running>,
    auth: Option<pa_server::auth::Auth>,
}

impl Member {
    fn new(dir: &Path, name: &str, port: u16) -> Self {
        let data = dir.join(name).join("data");
        let media = dir.join(name).join("media");
        std::fs::create_dir_all(&data).unwrap();
        std::fs::create_dir_all(&media).unwrap();
        Self {
            data,
            media,
            port,
            peers: Vec::new(),
            key: KEY.to_owned(),
            pin: None,
            id: String::new(),
            running: None,
            auth: None,
        }
    }

    fn addr(&self) -> SocketAddr {
        SocketAddr::from(([127, 0, 0, 1], self.port))
    }

    fn address(&self) -> String {
        format!("https://{}", self.addr())
    }

    async fn start(&mut self) {
        let config = Config {
            listen: self.addr(),
            metadata: MetadataConfig {
                enabled: false,
                ..Default::default()
            },
            family: FamilyConfig {
                key: Some(self.key.clone()),
                peers: self.peers.clone(),
                discover: false,
            },
            ..Config::default()
        };
        let server = Server::bind(&config, &self.data).await.unwrap();
        self.pin = server.fingerprint();
        self.id = server.server_id().to_owned();
        self.auth = Some(server.auth().clone());
        let catalog = server.media().catalog().clone();
        let root = self.media.clone();
        blocking(move || {
            if catalog.sources().unwrap().is_empty() {
                catalog
                    .add_source(None, "local", "Films", root.to_str().unwrap(), None)
                    .unwrap();
            }
            catalog
                .scan(None, &CancelToken::new(), &mut |_| {})
                .unwrap();
        })
        .await;
        let (stop, stopped) = oneshot::channel::<()>();
        let task = tokio::spawn(server.run(async {
            let _ = stopped.await;
        }));
        self.running = Some((stop, task));
    }

    async fn stop(&mut self) {
        let (stop, task) = self.running.take().expect("running");
        let _ = stop.send(());
        tokio::time::timeout(Duration::from_secs(30), task)
            .await
            .expect("stops in time")
            .unwrap()
            .unwrap();
    }

    fn auth(&self) -> pa_server::auth::Auth {
        self.auth.clone().unwrap()
    }

    /// A client of this server signed in as Kira, once the account is here.
    async fn kira(&self) -> Arc<Client> {
        let address = self.address();
        let pin = self.pin.unwrap();
        let client = eventually("Kira signs in", move || {
            let c = Client::new(&ClientConfig::new(&address, Trust::Pinned(pin)).unwrap()).unwrap();
            c.login("Kira", PASSWORD).ok().map(|_| c)
        })
        .await;
        Arc::new(client)
    }
}

/// Polls `f` (blocking) until it gives a value, for up to 30 s.
async fn eventually<T: Send + 'static>(
    what: &'static str,
    f: impl Fn() -> Option<T> + Send + Sync + 'static,
) -> T {
    let f = Arc::new(f);
    let started = Instant::now();
    loop {
        let g = Arc::clone(&f);
        if let Some(v) = blocking(move || g()).await {
            return v;
        }
        assert!(
            started.elapsed() < Duration::from_secs(30),
            "timed out: {what}"
        );
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
}

fn position_on(client: &Arc<Client>, key: &'static str) -> impl Fn() -> Option<u64> + use<> {
    let client = Arc::clone(client);
    move || client.progress(key).ok().flatten().map(|p| p.position_ms)
}

/// Sorted titles of the united catalog with the number of sources.
fn titles(family: &Family) -> (Vec<(String, usize)>, usize) {
    let catalog = family.catalog(ListKind::Movies);
    let mut out: Vec<_> = catalog
        .items
        .iter()
        .map(|u| (u.item.title.clone(), u.sources.len()))
        .collect();
    out.sort();
    assert!(catalog.needs_sign_in.is_empty(), "no sign-in errors");
    (out, catalog.offline.len())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn three_equal_servers_are_one_library() {
    let tmp = tempfile::tempdir().unwrap();
    let ports = [free_port(), free_port(), free_port()];
    let mut a = Member::new(tmp.path(), "a", ports[0]);
    let mut b = Member::new(tmp.path(), "b", ports[1]);
    let mut c = Member::new(tmp.path(), "c", ports[2]);
    let address = |p: u16| format!("https://127.0.0.1:{p}");
    a.peers = vec![address(ports[1]), address(ports[2])];
    b.peers = vec![address(ports[0]), address(ports[2])];
    c.peers = vec![address(ports[0]), address(ports[1])];

    // Dune is on A and on B (another file); each server has one of its own.
    film(&a.media, "Dune (2021)", "Dune.2021.mkv", "Dune", Some(DUNE));
    film(&a.media, "Home", "Birthday.mkv", "Birthday", None);
    film(
        &b.media,
        "Dune 4K",
        "Dune.2021.2160p.mkv",
        "Dune",
        Some(DUNE),
    );
    film(
        &c.media,
        "Arrival (2016)",
        "Arrival.2016.mkv",
        "Arrival",
        Some(ARRIVAL),
    );
    a.start().await;
    b.start().await;
    c.start().await;

    // The owner sets up A only; the accounts reach B and C by themselves.
    let loopback = "127.0.0.1".parse().unwrap();
    a.auth()
        .setup(
            "Owner".into(),
            "the owner's password".into(),
            None,
            loopback,
        )
        .await
        .unwrap();
    a.auth()
        .create_user(NewUser {
            name: "Kira".into(),
            role: None,
            password: Some(PASSWORD.into()),
            pin: None,
        })
        .await
        .unwrap();
    let (ka, kb, kc) = (a.kira().await, b.kira().await, c.kira().await);
    assert!(b.auth().has_admin(), "the owner came with the family");

    // One library: Dune once with two sources.
    let family = Family::new(vec![Arc::clone(&ka), Arc::clone(&kb), Arc::clone(&kc)]);
    let f = family.clone();
    let (all, offline) = blocking(move || titles(&f)).await;
    assert_eq!(offline, 0);
    assert_eq!(
        all,
        [
            ("Arrival".to_owned(), 1),
            ("Birthday".to_owned(), 1),
            ("Dune".to_owned(), 2)
        ]
    );
    let f = family.clone();
    let (a_id, b_id) = (a.id.clone(), b.id.clone());
    blocking(move || {
        let catalog = f.catalog(ListKind::Movies);
        let dune = catalog
            .items
            .iter()
            .find(|u| u.key == format!("tmdb:movie:{DUNE}"))
            .unwrap();
        let servers: Vec<_> = dune.sources.iter().map(|s| s.server_id.clone()).collect();
        assert_eq!(servers, [a_id, b_id]);
    })
    .await;

    // Progress through A is seen through B and C.
    const KEY_DUNE: &str = "tmdb:movie:438631";
    let k = Arc::clone(&ka);
    blocking(move || {
        k.set_progress(
            KEY_DUNE,
            ProgressUpdate {
                position_ms: Some(5_000),
                duration_ms: Some(9_000_000),
                watched: None,
            },
        )
        .unwrap()
    })
    .await;
    let on_b = position_on(&kb, KEY_DUNE);
    eventually("progress of A on B", move || on_b().filter(|p| *p == 5_000)).await;
    let on_c = position_on(&kc, KEY_DUNE);
    eventually("progress of A on C", move || on_c().filter(|p| *p == 5_000)).await;

    // A goes off: only its own film leaves, Dune keeps B's copy, no error.
    a.stop().await;
    let f = family.clone();
    let (all, offline) = blocking(move || titles(&f)).await;
    assert_eq!(offline, 1);
    assert_eq!(all, [("Arrival".to_owned(), 1), ("Dune".to_owned(), 1)]);
    // No leader: B and C go on without A.
    let k = Arc::clone(&kb);
    blocking(move || {
        k.set_progress(
            KEY_DUNE,
            ProgressUpdate {
                position_ms: Some(7_000),
                duration_ms: None,
                watched: None,
            },
        )
        .unwrap()
    })
    .await;
    let on_c = position_on(&kc, KEY_DUNE);
    eventually("progress of B on C while A is off", move || {
        on_c().filter(|p| *p == 7_000)
    })
    .await;

    // A comes back: its film returns and it catches up.
    a.start().await;
    let on_a = position_on(&ka, KEY_DUNE);
    eventually("A catches up", move || on_a().filter(|p| *p == 7_000)).await;
    let f = family.clone();
    let (all, offline) = blocking(move || titles(&f)).await;
    assert_eq!(offline, 0);
    assert_eq!(
        all,
        [
            ("Arrival".to_owned(), 1),
            ("Birthday".to_owned(), 1),
            ("Dune".to_owned(), 2)
        ]
    );

    // Any server can go: with B off, A and C still sync directly.
    b.stop().await;
    let k = Arc::clone(&kc);
    blocking(move || {
        k.set_progress(
            KEY_DUNE,
            ProgressUpdate {
                position_ms: None,
                duration_ms: None,
                watched: Some(true),
            },
        )
        .unwrap()
    })
    .await;
    let k = Arc::clone(&ka);
    eventually("watched through C is seen on A while B is off", move || {
        k.progress(KEY_DUNE).ok().flatten().filter(|p| p.watched)
    })
    .await;

    // A server with another key stays out of the family.
    let mut stranger = Member::new(tmp.path(), "stranger", free_port());
    stranger.key = "somebody else's family key".into();
    stranger.peers = vec![a.address()];
    stranger.start().await;
    tokio::time::sleep(Duration::from_secs(3)).await;
    assert!(
        !stranger.auth().has_admin(),
        "no accounts come from another family"
    );
    let address = stranger.address();
    let pin = stranger.pin.unwrap();
    blocking(move || {
        let c = Client::new(&ClientConfig::new(&address, Trust::Pinned(pin)).unwrap()).unwrap();
        assert!(c.login("Kira", PASSWORD).is_err());
    })
    .await;

    stranger.stop().await;
    a.stop().await;
    c.stop().await;
}
