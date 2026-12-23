// SPDX-License-Identifier: MPL-2.0
//! SRV-025 end to end: the owner merges two real servers from the app.
//!
//! Two servers over HTTPS without a family in their config. The app's
//! client (`pa_remote::admin`, the calls of "Settings → Servers → Merge
//! servers") makes a family key, gives it to both servers over their
//! pinned TLS sessions and names each as the other's peer. Then: both see
//! each other as connected members; the united catalog (`pa_remote::Family`,
//! what the library screens show) has one card with two sources for the
//! film on both; a server that is off hides only its own titles and brings
//! them back after a restart (the key was kept); a member is revoked by
//! giving the other a new key; leaving works; a key from the config file
//! cannot be changed from the app; the key never goes over plain HTTP.

use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_remote::admin::{FamilyManaged, FamilyStatus, new_family_key};
use pa_remote::model::ListKind;
use pa_remote::{Client, Config as ClientConfig, Error, Family, Fingerprint, Trust};
use pa_scanner::CancelToken;
use pa_server::config::{FamilyConfig, MetadataConfig, TlsConfig};
use pa_server::{Config, Server};
use tokio::sync::oneshot;
use tokio::task::JoinHandle;

const DUNE: i64 = 438_631;
const ARRIVAL: i64 = 329_865;
const OWNER: &str = "Owner";
const PASSWORD: &str = "the owner's password";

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

type Running = (
    oneshot::Sender<()>,
    JoinHandle<Result<(), pa_server::Error>>,
);

struct Node {
    data: PathBuf,
    media: PathBuf,
    port: u16,
    pin: Option<Fingerprint>,
    id: String,
    config_key: Option<String>,
    tls: bool,
    running: Option<Running>,
    auth: Option<pa_server::auth::Auth>,
}

impl Node {
    fn new(dir: &Path, name: &str) -> Self {
        let data = dir.join(name).join("data");
        let media = dir.join(name).join("media");
        std::fs::create_dir_all(&data).unwrap();
        std::fs::create_dir_all(&media).unwrap();
        Self {
            data,
            media,
            port: free_port(),
            pin: None,
            id: String::new(),
            config_key: None,
            tls: true,
            running: None,
            auth: None,
        }
    }

    fn addr(&self) -> SocketAddr {
        SocketAddr::from(([127, 0, 0, 1], self.port))
    }

    fn address(&self) -> String {
        let scheme = if self.tls { "https" } else { "http" };
        format!("{scheme}://{}", self.addr())
    }

    async fn start(&mut self) {
        let config = Config {
            listen: self.addr(),
            metadata: MetadataConfig {
                enabled: false,
                ..Default::default()
            },
            tls: TlsConfig {
                enabled: self.tls,
                ..Default::default()
            },
            family: FamilyConfig {
                key: self.config_key.clone(),
                peers: Vec::new(),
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

    /// The owner, created from this machine, signed in with the password
    /// (as the app's session of "Settings → Servers"). The blocking client
    /// is made off the async workers.
    async fn owner(&self) -> Arc<Client> {
        let trust = match self.pin {
            Some(pin) => Trust::Pinned(pin),
            None => Trust::System,
        };
        let address = self.address();
        blocking(move || {
            let client = Client::new(&ClientConfig::new(&address, trust).unwrap()).unwrap();
            client.setup(OWNER, PASSWORD, None).unwrap();
            Arc::new(client)
        })
        .await
    }
}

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

/// `owner`'s server sees `other` as a connected member.
fn linked(owner: &Arc<Client>, other: &str) -> impl Fn() -> Option<FamilyStatus> + use<> {
    let owner = Arc::clone(owner);
    let other = other.to_owned();
    move || {
        let status = owner.family_status().ok()?;
        status
            .members
            .iter()
            .any(|m| m.server_id.as_deref() == Some(other.as_str()) && m.connected)
            .then_some(status)
    }
}

/// Sorted titles of the united catalog with their number of sources, and
/// the number of servers that did not answer.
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

fn t(title: &str, sources: usize) -> (String, usize) {
    (title.to_owned(), sources)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_owner_merges_two_servers_from_the_app() {
    let tmp = tempfile::tempdir().unwrap();
    let mut a = Node::new(tmp.path(), "nas");
    let mut b = Node::new(tmp.path(), "pc");
    film(&a.media, "Dune (2021)", "Dune.2021.mkv", "Dune", Some(DUNE));
    film(
        &a.media,
        "Arrival (2016)",
        "Arrival.mkv",
        "Arrival",
        Some(ARRIVAL),
    );
    film(
        &b.media,
        "Dune 4K",
        "Dune.2021.2160p.mkv",
        "Dune",
        Some(DUNE),
    );
    film(&b.media, "Home", "Birthday.mkv", "Birthday", None);
    a.start().await;
    b.start().await;
    let owner_a = a.owner().await;
    let owner_b = b.owner().await;

    // Two separate servers: no family yet.
    let oa = Arc::clone(&owner_a);
    let before = blocking(move || oa.family_status().unwrap()).await;
    assert_eq!(before.managed, FamilyManaged::None);
    assert_eq!(before.family_id, None);
    assert_eq!(before.server_id, a.id);

    // "Merge servers": a new key for A, the key read back from A for B
    // (as the app adds a server to an existing family), each names the
    // other as its peer.
    let (oa, ob) = (Arc::clone(&owner_a), Arc::clone(&owner_b));
    let (peer_a, peer_b) = (a.addr().to_string(), b.addr().to_string());
    let (sa, sb) = blocking(move || {
        let sa = oa.join_family(&new_family_key(), &[peer_b]).unwrap();
        let key = oa.family_key().unwrap().expect("A is in a family");
        let sb = ob.join_family(&key, &[peer_a]).unwrap();
        (sa, sb)
    })
    .await;
    assert_eq!(sa.managed, FamilyManaged::Api);
    assert!(sa.family_id.is_some());
    assert_eq!(sa.family_id, sb.family_id, "one family");

    // Both see each other as connected members.
    eventually("A sees B", linked(&owner_a, &b.id)).await;
    eventually("B sees A", linked(&owner_b, &a.id)).await;
    // B's address is known once A's own link to it is up; B's link to A may
    // come first (it does on macOS), so wait for the address too.
    let (oa, bid, baddr) = (Arc::clone(&owner_a), b.id.clone(), b.addr().to_string());
    eventually("A sees B at its address", move || {
        let status = oa.family_status().ok()?;
        status
            .members
            .iter()
            .any(|m| {
                m.server_id.as_deref() == Some(bid.as_str())
                    && m.address.as_deref() == Some(baddr.as_str())
            })
            .then_some(())
    })
    .await;

    // The library screens: one card for Dune with two sources.
    let family = Family::new(vec![Arc::clone(&owner_a), Arc::clone(&owner_b)]);
    let f = family.clone();
    let (all, offline) = blocking(move || titles(&f)).await;
    assert_eq!(
        all,
        [t("Arrival", 1), t("Birthday", 1), t("Dune", 2)],
        "one library of both servers"
    );
    assert_eq!(offline, 0);
    let f = family.clone();
    let found = blocking(move || f.search("Dune", 20)).await;
    assert_eq!(found.items.len(), 1, "search: one card");
    assert_eq!(found.items[0].sources.len(), 2, "search: two sources");

    // SYNC-019: what the app shows about a member; one that is connected
    // cannot be taken off the list.
    let (oa, b_id) = (Arc::clone(&owner_a), b.id.clone());
    blocking(move || {
        // Its name and vector come right after the handshake.
        let until = std::time::Instant::now() + Duration::from_secs(10);
        let m = loop {
            let m = oa.family_status().unwrap().members.remove(0);
            if m.name.is_some() && m.lag_ops.is_some() && m.last_seen_ms.is_some() {
                break m;
            }
            assert!(std::time::Instant::now() < until, "{m:?}");
            std::thread::sleep(Duration::from_millis(50));
        };
        assert_eq!((m.silent_since_ms, m.needs_update), (None, None));
        let refused = oa.remove_family_member(&b_id);
        assert!(matches!(refused, Err(Error::Status(409, _))), "{refused:?}");
        let refused = oa.remove_family_member("nobody");
        assert!(matches!(refused, Err(Error::NotFound(_))), "{refused:?}");
    })
    .await;

    // B is switched off: only its own titles go, silently.
    b.stop().await;
    let (oa, b_id) = (Arc::clone(&owner_a), b.id.clone());
    eventually("B is off the list", move || {
        oa.remove_family_member(&b_id).ok()?;
        Some(oa.family_status().unwrap())
    })
    .await;
    let f = family.clone();
    let (all, offline) = blocking(move || titles(&f)).await;
    assert_eq!(all, [t("Arrival", 1), t("Dune", 1)]);
    assert_eq!(offline, 1);

    // B comes back: it kept the key, links again, its titles return.
    b.start().await;
    eventually("A sees B again", linked(&owner_a, &b.id)).await;
    let f = family.clone();
    eventually("B's titles are back", move || {
        let (all, _) = titles(&f);
        (all == [t("Arrival", 1), t("Birthday", 1), t("Dune", 2)]).then_some(())
    })
    .await;

    // B is revoked: A gets a new key, B keeps the old one and is out.
    let oa = Arc::clone(&owner_a);
    let rotated = blocking(move || oa.join_family(&new_family_key(), &[]).unwrap()).await;
    assert_ne!(rotated.family_id, sa.family_id, "a new family id");
    let oa = Arc::clone(&owner_a);
    let b_id = b.id.clone();
    eventually("B is no longer linked to A", move || {
        let status = oa.family_status().ok()?;
        (!status
            .members
            .iter()
            .any(|m| m.server_id.as_deref() == Some(b_id.as_str()) && m.connected))
        .then_some(())
    })
    .await;

    // B leaves its old family.
    let ob = Arc::clone(&owner_b);
    let left = blocking(move || {
        ob.leave_family().unwrap();
        (ob.family_status().unwrap(), ob.family_key().unwrap())
    })
    .await;
    assert_eq!(left.0.managed, FamilyManaged::None);
    assert_eq!(left.1, None);

    a.stop().await;
    b.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_family_from_the_config_file_is_read_only_here() {
    let tmp = tempfile::tempdir().unwrap();
    let mut a = Node::new(tmp.path(), "nas");
    a.config_key = Some("a family key from the config file".into());
    a.start().await;
    let owner = a.owner().await;
    let (status, join, leave) = blocking(move || {
        (
            owner.family_status().unwrap(),
            owner.join_family(&new_family_key(), &[]),
            owner.leave_family(),
        )
    })
    .await;
    assert_eq!(status.managed, FamilyManaged::Config);
    assert!(matches!(join, Err(Error::Status(409, _))), "{join:?}");
    assert!(matches!(leave, Err(Error::Status(409, _))), "{leave:?}");
    a.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_key_needs_tls_and_the_owner() {
    let tmp = tempfile::tempdir().unwrap();
    let mut a = Node::new(tmp.path(), "nas");
    a.start().await;
    // Another account is not the owner.
    let _owner = a.owner().await;
    a.auth
        .clone()
        .unwrap()
        .create_user(pa_server::auth::NewUser {
            name: "Kira".into(),
            role: None,
            password: Some("kira's own password".into()),
            pin: None,
        })
        .await
        .unwrap();
    let address = a.address();
    let pin = a.pin.unwrap();
    let refused = blocking(move || {
        let kira = Client::new(&ClientConfig::new(&address, Trust::Pinned(pin)).unwrap()).unwrap();
        kira.login("Kira", "kira's own password").unwrap();
        (
            kira.family_status(),
            kira.join_family(&new_family_key(), &[]),
        )
    })
    .await;
    assert!(
        matches!(refused.0, Err(Error::Forbidden(_))),
        "{:?}",
        refused.0
    );
    assert!(
        matches!(refused.1, Err(Error::Forbidden(_))),
        "{:?}",
        refused.1
    );
    a.stop().await;

    // Plain HTTP: the client does not send the key at all.
    let mut b = Node::new(tmp.path(), "plain");
    b.tls = false;
    b.start().await;
    let owner = b.owner().await;
    let sent = blocking(move || owner.join_family(&new_family_key(), &[])).await;
    assert!(matches!(sent, Err(Error::Forbidden(_))), "{sent:?}");
    b.stop().await;
}
