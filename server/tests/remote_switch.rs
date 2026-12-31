// SPDX-License-Identifier: MPL-2.0
//! SRV-029 (ADR-0262): access from outside the home is on by default and
//! costs nobody without Kinolune+ anything.
//!
//! - The owner's app switches the server on without a restart; the server
//!   then waits and makes no connection to our relay (a relay that counts
//!   connections stands in for it) until a subscriber's app says so.
//! - The home network disappears in the middle of a file: the rest comes
//!   through the relay.
//! - What the owner switched off stays off after a restart, what the config
//!   file says cannot be changed.
//! - The source reaches the person's TV without a secret, the TV signs in
//!   with its own key and manages nothing; a tablet with another account
//!   keeps its own.

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use pa_catalog::Catalog;
use pa_discovery::DeviceClass;
use pa_iroh::{IrohTunnel, Options, Relays};
use pa_remote::access::{OurRelay, Transport, Tunnel};
use pa_remote::away::{DeviceProof, SetBy};
use pa_remote::{Client, Fingerprint, Trust};
use pa_runtime::{Entitlements, Feature};
use pa_secrets::{MemoryStore, SecretStore, SecretString};
use pa_server::config::{MetadataConfig, RemoteConfig};
use pa_server::{Config, Server};
use pa_sources::remote::{self, RemoteHooks, RemoteProblem};
use pa_sources::{Error, SourceManager};
use pa_sync::lan::server::ServerAddress;
use pa_sync::lan::service::{ServiceConfig, SyncLibrary, SyncService};
use pa_sync::seal::SealKey;
use pa_sync::{Op, OpBody, OpId};
use pa_vfs::{ErrorKind, Vfs, VfsPath};
use tokio::runtime::Runtime;
use tokio::sync::oneshot;

/// The route a source uses is remembered per process, and the sources of two
/// tests have the same id.
static ONE_AT_A_TIME: Mutex<()> = Mutex::new(());

fn alone() -> std::sync::MutexGuard<'static, ()> {
    ONE_AT_A_TIME
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

const PASSWORD: &str = "correct horse battery";

/// A TCP forwarder that counts connections and can be cut: the way to our
/// relay, or the home network.
struct Wire {
    addr: SocketAddr,
    seen: Arc<AtomicUsize>,
    cut: Arc<AtomicBool>,
    open: Arc<Mutex<Vec<tokio::task::AbortHandle>>>,
}

impl Wire {
    fn to(rt: &Runtime, target: SocketAddr) -> Self {
        let listener = rt
            .block_on(tokio::net::TcpListener::bind("127.0.0.1:0"))
            .unwrap();
        let wire = Self {
            addr: listener.local_addr().unwrap(),
            seen: Arc::default(),
            cut: Arc::default(),
            open: Arc::default(),
        };
        let (seen, cut, open) = (
            Arc::clone(&wire.seen),
            Arc::clone(&wire.cut),
            Arc::clone(&wire.open),
        );
        rt.spawn(async move {
            while let Ok((mut a, _)) = listener.accept().await {
                if cut.load(Ordering::SeqCst) {
                    continue;
                }
                seen.fetch_add(1, Ordering::SeqCst);
                let task = tokio::spawn(async move {
                    if let Ok(mut b) = tokio::net::TcpStream::connect(target).await {
                        let _ = tokio::io::copy_bidirectional(&mut a, &mut b).await;
                    }
                });
                open.lock().unwrap().push(task.abort_handle());
            }
        });
        wire
    }

    fn seen(&self) -> usize {
        self.seen.load(Ordering::SeqCst)
    }

    /// The network is gone: open connections break, new ones do not work.
    fn cut(&self) {
        self.cut.store(true, Ordering::SeqCst);
        for task in self.open.lock().unwrap().drain(..) {
            task.abort();
        }
    }
}

struct Home {
    rt: Arc<Runtime>,
    id: String,
    addr: SocketAddr,
    pin: Fingerprint,
    pairing: pa_server::pairing::Pairing,
    auth: pa_server::auth::Auth,
    stop: Option<oneshot::Sender<()>>,
    task: Option<tokio::task::JoinHandle<Result<(), pa_server::Error>>>,
}

impl Home {
    fn start(rt: &Arc<Runtime>, data: &Path, remote: RemoteConfig) -> Self {
        let config = Config {
            listen: "127.0.0.1:0".parse().unwrap(),
            metadata: MetadataConfig {
                enabled: false,
                ..Default::default()
            },
            folders: pa_server::config::FoldersConfig {
                roots: vec![data.parent().unwrap().to_owned()],
                ..Default::default()
            },
            remote,
            ..Config::default()
        };
        let server = rt.block_on(Server::bind(&config, data)).unwrap();
        let (stop, stopped) = oneshot::channel::<()>();
        Self {
            rt: Arc::clone(rt),
            id: server.hub().hub_id().to_owned(),
            addr: server.local_addr().unwrap(),
            pin: server.fingerprint().unwrap(),
            pairing: server.hub().pairing().clone(),
            auth: server.auth().clone(),
            stop: Some(stop),
            task: Some(rt.spawn(server.run(async {
                let _ = stopped.await;
            }))),
        }
    }

    fn client(&self) -> Client {
        let address = format!("https://{}", self.addr);
        Client::new(&pa_remote::Config::new(&address, Trust::Pinned(self.pin)).unwrap()).unwrap()
    }

    fn health(&self) -> Option<pa_remote::model::ServerRemote> {
        self.client().health().unwrap().remote
    }

    fn stop(mut self) {
        let _ = self.stop.take().unwrap().send(());
        let task = self.task.take().unwrap();
        let ended = self
            .rt
            .block_on(async { tokio::time::timeout(Duration::from_secs(30), task).await });
        ended.expect("the server stops").unwrap().unwrap();
    }
}

fn runtime() -> Arc<Runtime> {
    Arc::new(
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(4)
            .enable_all()
            .build()
            .unwrap(),
    )
}

fn wait(what: &str, mut ok: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ok() {
        assert!(
            start.elapsed() < Duration::from_secs(30),
            "timed out: {what}"
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// Our relay on this machine behind a wire that counts.
fn our_relay(rt: &Runtime) -> (Wire, String, pa_iroh::relay::BuiltinRelay) {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let wire = Wire::to(rt, listener.local_addr().unwrap());
    let url = format!("http://{}", wire.addr);
    let relay = rt
        .block_on(pa_iroh::relay::BuiltinRelay::from_listener(listener, &url))
        .unwrap();
    (wire, url, relay)
}

fn add(
    manager: &SourceManager,
    address: &str,
    pin: Fingerprint,
    user: &str,
    password: &str,
) -> i64 {
    let account = pa_sources::kinolune_sign_in(
        address,
        Some(&pin.to_string()),
        user,
        &SecretString::new(password),
    )
    .unwrap();
    manager.create_kinolune(account, Some("Home")).unwrap().id
}

struct Subscriber(Arc<AtomicBool>);

impl Entitlements for Subscriber {
    fn allows(&self, feature: Feature) -> bool {
        feature == Feature::RemoteRelay && self.0.load(Ordering::SeqCst)
    }
}

/// The app's hooks with only relayed paths, as behind CGNAT. The hooks are
/// one per process: only one test sets them.
fn hooks(subscribed: &Arc<AtomicBool>) {
    let tunnel: Arc<dyn Tunnel> = Arc::new(
        IrohTunnel::new(Options {
            relays: Relays::Disabled,
            direct: false,
            bind: None,
        })
        .unwrap(),
    );
    let (ours, subscribed) = (Arc::clone(&tunnel), Arc::clone(subscribed));
    remote::set_remote_hooks(RemoteHooks {
        tunnel: Some(tunnel),
        our_relay: Some(Arc::new(move |url| {
            Arc::new(OurRelay {
                entitlements: Arc::new(Subscriber(Arc::clone(&subscribed))),
                tunnel: Some(Arc::clone(&ours)),
                url: Some(url),
            })
        })),
    });
}

#[test]
fn a_server_contacts_our_relay_only_for_a_subscriber() {
    let _alone = alone();
    let rt = runtime();
    let tmp = tempfile::tempdir().unwrap();
    let films = tmp.path().join("films");
    std::fs::create_dir_all(&films).unwrap();
    let film: Vec<u8> = (0..400_000u32).map(|i| (i % 251) as u8).collect();
    std::fs::write(films.join("Film.2020.mkv"), &film).unwrap();
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let (wire, url, relay) = our_relay(&rt);
    let config = || RemoteConfig {
        plus_relay_url: url.clone(),
        direct: false,
        ..RemoteConfig::default()
    };
    let home = Home::start(&rt, &data, config());
    assert_eq!(home.health(), None, "off until an app speaks to it");

    let owner = home.client();
    owner.setup("Admin", PASSWORD, None).unwrap();
    owner
        .create_library(&pa_remote::admin::NewLibrary {
            name: "Films".into(),
            path: films.to_str().unwrap().into(),
            content: pa_remote::admin::Content::Video,
        })
        .unwrap();

    // The app of somebody without Kinolune+ at home.
    let subscribed = Arc::new(AtomicBool::new(false));
    hooks(&subscribed);
    let lan = Wire::to(&rt, home.addr);
    let db = tmp.path().join("app.db");
    let manager = SourceManager::open(&db, Arc::new(MemoryStore::new())).unwrap();
    let id = add(
        &manager,
        &format!("https://{}", lan.addr),
        home.pin,
        "Admin",
        PASSWORD,
    );
    assert!(manager.kinolune_remote_follow(id).unwrap());
    assert!(!manager.kinolune_remote_follow(id).unwrap(), "only once");
    let server = manager.kinolune_server_remote(id).unwrap().unwrap();
    assert!(server.enabled);
    assert_eq!(server.state, "waiting");
    assert_eq!(
        (server.enabled_from, server.relay_from),
        (SetBy::Owner, SetBy::Default)
    );
    let seen = manager.check_kinolune_remote(id).unwrap();
    assert!(seen.options.server_waits());
    assert_eq!(seen.problem, Some(RemoteProblem::PlusInactive));
    assert_eq!(seen.route.unwrap().transport, Transport::Lan);
    let node = home.health().unwrap().node_id;
    assert_eq!(
        manager.plus_relay_nodes().unwrap(),
        std::slice::from_ref(&node)
    );
    std::thread::sleep(Duration::from_secs(4));
    assert_eq!(wire.seen(), 0, "a waiting server and its app call nobody");

    // Also after a restart.
    home.stop();
    let home = Home::start(&rt, &data, config());
    assert_eq!(home.health().unwrap().node_id, node);
    std::thread::sleep(Duration::from_secs(4));
    assert_eq!(wire.seen(), 0, "still nobody after a restart");
    let lan = Wire::to(&rt, home.addr);
    manager
        .update(
            id,
            pa_sources::SourceUpdate {
                address: Some(format!("https://{}", lan.addr)),
                ..Default::default()
            },
        )
        .unwrap();

    // Kinolune+: the backend granted the relay, the app says so at home.
    subscribed.store(true, Ordering::SeqCst);
    assert_eq!(
        manager.kinolune_remote(id).unwrap().problem,
        Some(RemoteProblem::Waiting)
    );
    let done = manager.confirm_plus_relay().unwrap();
    assert_eq!((done.told, done.missed), (1, 0));
    wait("the server at our relay", || wire.seen() > 0);
    let status = manager.kinolune_remote(id).unwrap();
    assert_eq!(status.problem, None, "{status:?}");
    assert_eq!(
        manager.kinolune_server_remote(id).unwrap().unwrap().state,
        "running"
    );

    // A film plays at home, directly; then the home network is gone.
    let library = VfsPath::root().join("Films").unwrap();
    let path = library.join("Film.2020.mkv").unwrap();
    wait("the scan", || {
        manager
            .kinolune(id)
            .unwrap()
            .list(&library)
            .is_ok_and(|l| !l.is_empty())
    });
    let read = |from: u64, len: usize| -> pa_vfs::Result<Vec<u8>> {
        let fs = manager.kinolune(id).unwrap();
        let file = fs.open(&path)?;
        let mut out = vec![0; len];
        let mut have = 0;
        while have < len {
            let n = file.read_at(from + have as u64, &mut out[have..])?;
            assert_ne!(n, 0, "the end came early");
            have += n;
        }
        Ok(out)
    };
    assert_eq!(read(0, 200_000).unwrap(), film[..200_000]);
    assert_eq!(
        remote::current_route(id).unwrap().transport,
        Transport::Lan,
        "at home nothing goes through our relay"
    );
    lan.cut();
    remote::network_changed();
    assert_eq!(read(200_000, 200_000).unwrap(), film[200_000..]);
    let route = remote::current_route(id).unwrap();
    assert_eq!(route.transport, Transport::OurRelay);
    assert_eq!(route.max_bitrate_kbps, Some(4000));

    // The subscription ended: told through the tunnel itself, the server
    // leaves the relay.
    let done = manager.end_plus_relay().unwrap();
    assert_eq!((done.told, done.missed), (1, 0));
    wait("the server waits again", || {
        home.health()
            .is_some_and(|r| r.relay_unavailable.as_deref() == Some("kinolune_plus_waiting"))
    });
    home.stop();
    rt.block_on(relay.shutdown());
}

#[test]
fn what_the_owner_or_the_file_said_stays() {
    let _alone = alone();
    let rt = runtime();
    let tmp = tempfile::tempdir().unwrap();
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let config = || RemoteConfig {
        plus_relay_url: String::new(),
        ..RemoteConfig::default()
    };
    let home = Home::start(&rt, &data, config());
    let owner = home.client();
    owner.setup("Admin", PASSWORD, None).unwrap();
    owner.set_remote_settings(Some(true), None).unwrap();
    assert!(home.health().is_some());
    // Switched off by the owner: no app switches it on by itself again.
    let off = owner.set_remote_settings(Some(false), None).unwrap();
    assert_eq!(off.unwrap().state, "off");
    assert_eq!(home.health(), None);
    // Bad choices change nothing.
    for relay in ["builtin", "ftp://nope", "default"] {
        assert!(matches!(
            owner.set_remote_settings(Some(true), Some(relay)),
            Err(pa_remote::Error::Status(400, _))
        ));
    }
    assert!(!owner.plus_relay_granted().unwrap(), "409 while it is off");
    // Nobody without the password of the owner.
    assert!(matches!(
        home.client().remote_settings(),
        Err(pa_remote::Error::Unauthorized(_))
    ));
    home.stop();

    let home = Home::start(&rt, &data, config());
    assert_eq!(home.health(), None);
    let db = tmp.path().join("app.db");
    let manager = SourceManager::open(&db, Arc::new(MemoryStore::new())).unwrap();
    let address = format!("https://{}", home.addr);
    let id = add(&manager, &address, home.pin, "Admin", PASSWORD);
    assert!(!manager.kinolune_remote_follow(id).unwrap());
    let now = manager.kinolune_server_remote(id).unwrap().unwrap();
    assert_eq!(
        (now.enabled, now.enabled_from, now.state.as_str()),
        (false, SetBy::Owner, "off")
    );
    assert_eq!(home.health(), None);
    home.stop();

    // The config file wins over what the owner chose before.
    let written = RemoteConfig {
        enabled: Some(true),
        relay: Some("none".into()),
        ..config()
    };
    let home = Home::start(&rt, &data, written);
    let owner = home.client();
    owner.login("Admin", PASSWORD).unwrap();
    let now = owner.remote_settings().unwrap().unwrap();
    assert_eq!(
        (now.enabled, now.enabled_from, now.relay_from),
        (true, SetBy::Config, SetBy::Config)
    );
    assert_eq!(now.state, "running");
    for (on, relay) in [(Some(false), None), (None, Some("kinolune-plus"))] {
        assert!(matches!(
            owner.set_remote_settings(on, relay),
            Err(pa_remote::Error::Status(409, _))
        ));
    }
    // Saying what the file says is no conflict.
    assert!(
        owner
            .set_remote_settings(Some(true), Some("none"))
            .unwrap()
            .is_some()
    );
    home.stop();
}

struct Lib(Arc<Catalog>);

impl SyncLibrary for Lib {
    fn enable(&self, device_id: &str) -> Result<(), String> {
        self.0.enable_sync(device_id).map_err(|e| e.to_string())
    }
    fn disable(&self) -> Result<(), String> {
        self.0.disable_sync().map_err(|e| e.to_string())
    }
    fn pending(&self) -> Result<Vec<Op>, String> {
        self.0.pending_ops(512).map_err(|e| e.to_string())
    }
    fn ack(&self, op_id: OpId) -> Result<(), String> {
        self.0.ack_op(op_id).map(drop).map_err(|e| e.to_string())
    }
    fn apply(&self, op: &Op) -> Result<bool, String> {
        // The session of the server never travels, not even sealed.
        if let OpBody::SourceUpsert { secret, .. } = &op.body {
            assert_eq!(*secret, None);
        }
        self.0.apply_remote(op).map_err(|e| e.to_string())
    }
    fn set_seal_key(&self, key: Option<SealKey>) {
        self.0.set_seal_key(key).unwrap();
    }
}

/// An app of the family: catalog, sources and sync, as the facade puts them
/// together.
struct App {
    catalog: Arc<Catalog>,
    sources: SourceManager,
    service: Arc<SyncService>,
}

fn app(dir: &Path, name: &str, class: DeviceClass) -> App {
    let db = dir.join(name).join("library.db");
    let store: Arc<dyn SecretStore> = Arc::new(MemoryStore::new());
    let catalog = Arc::new(Catalog::open(&db).unwrap());
    catalog.set_source_secrets(Arc::clone(&store));
    let sources = SourceManager::open(&db, Arc::clone(&store)).unwrap();
    let config = ServiceConfig {
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        mdns: None,
        flush_interval: Duration::from_millis(200),
        ..ServiceConfig::new(dir.join(name).join("sync"), name, class)
    };
    let service =
        Arc::new(SyncService::open(config, store, Arc::new(Lib(Arc::clone(&catalog)))).unwrap());
    let signer = Arc::downgrade(&service);
    pa_sources::set_device_prover(
        &db,
        Some(Arc::new(move |ask| {
            let p = signer.upgrade()?.server_proof(
                ask.server_id,
                ask.challenge,
                ask.server_sig,
                ask.fingerprint,
                ask.user,
            )?;
            Some(DeviceProof {
                device_id: p.device_id,
                nonce: p.nonce,
                sig: p.sig,
                family: p.family,
            })
        })),
    );
    App {
        catalog,
        sources,
        service,
    }
}

impl App {
    fn changed(&self) {
        self.catalog.sync_sources().unwrap();
        self.service.flush();
    }

    fn join(&self, home: &Home) {
        let url = format!("https://{}", home.addr);
        let address = ServerAddress::parse(&url, Some(&home.pin.to_string())).unwrap();
        let code = home.pairing.invite(false).unwrap().code;
        self.service
            .connect_server(&home.id, address, &code)
            .unwrap();
    }

    fn only(&self) -> pa_sources::Source {
        let mut all = self.sources.list().unwrap();
        assert_eq!(all.len(), 1, "{all:?}");
        all.remove(0)
    }

    fn read(&self) -> Result<(), ErrorKind> {
        let id = self.only().id;
        let fs = self.sources.kinolune(id).map_err(|e| match e {
            Error::Source { kind, .. } => kind,
            e => panic!("{e}"),
        })?;
        // Not `list`: the tree remembers a listing for a while.
        fs.client()
            .libraries()
            .map(drop)
            .map_err(|e| pa_remote::vfs_error(&e).kind())
    }
}

#[test]
fn the_server_is_on_the_other_devices_without_a_password() {
    let _alone = alone();
    let rt = runtime();
    let tmp = tempfile::tempdir().unwrap();
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let home = Home::start(&rt, &data, RemoteConfig::default());
    home.client().setup("Admin", PASSWORD, None).unwrap();
    let address = format!("https://{}", home.addr);

    // The phone sets the server up: adds it, then connects it to the family.
    let phone = app(tmp.path(), "phone", DeviceClass::Mobile);
    let id = add(&phone.sources, &address, home.pin, "Admin", PASSWORD);
    assert!(!phone.sources.let_family_in(id).unwrap(), "no family yet");
    phone.join(&home);
    phone.changed();

    // The TV of the same family gets it, without a session.
    let tv = app(tmp.path(), "tv", DeviceClass::Tv);
    tv.join(&home);
    wait("the source on the TV", || {
        tv.sources.list().unwrap().len() == 1
    });
    let source = tv.only();
    assert_eq!(
        (source.uri.as_str(), source.username.as_deref()),
        (address.as_str(), Some("Admin"))
    );
    assert!(!source.has_password);
    // Not before the owner let the family in: then the password is asked.
    assert_eq!(tv.read(), Err(ErrorKind::AuthenticationFailed));
    assert!(phone.sources.let_family_in(id).unwrap());
    // A device waits a minute after a refusal; the app is opened again.
    tv.sources
        .update(
            source.id,
            pa_sources::SourceUpdate {
                name: Some("Our server".into()),
                ..Default::default()
            },
        )
        .unwrap();
    let mut options = tv.only().options;
    options.timeout_secs = Some(20);
    tv.sources
        .update(
            source.id,
            pa_sources::SourceUpdate {
                options: Some(options),
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(tv.read(), Ok(()));
    assert!(tv.only().has_password, "it has its own session now");
    // Another manager of the same app uses that session.
    let again = SourceManager::open(
        tmp.path().join("tv").join("library.db"),
        tv.catalog.source_secrets().unwrap(),
    )
    .unwrap();
    again
        .kinolune(source.id)
        .unwrap()
        .list(&VfsPath::root())
        .unwrap();
    assert_eq!(phone.read(), Ok(()), "the phone keeps its session");

    // The server of a friend passes the challenge of the home server on:
    // the TV sees another certificate there and signs nothing.
    let asked = rt.block_on(async { home.auth.challenge() }).unwrap();
    let sig = asked.sig.as_deref().unwrap();
    let proof = |fingerprint: &str| {
        let ask = (&asked.server_id, &asked.challenge);
        tv.service
            .server_proof(ask.0, ask.1, sig, fingerprint, "Admin")
    };
    assert!(proof(&home.pin.to_string()).is_some());
    let friend = format!("sha256:{}", "ab".repeat(32));
    assert_eq!(proof(&friend), None);

    // It watches, but manages nothing.
    assert!(matches!(
        tv.sources.kinolune_server_remote(source.id),
        Err(Error::Server {
            kind: ErrorKind::PermissionDenied,
            ..
        })
    ));
    assert!(!tv.sources.kinolune_remote_follow(source.id).unwrap());
    assert!(tv.sources.keep_family_out(source.id).is_err());

    // The rename came back; the session of nobody did.
    tv.changed();
    wait("the new name on the phone", || {
        phone.only().name == "Our server"
    });
    assert_eq!(phone.read(), Ok(()));

    // A tablet with another account of the server keeps its own.
    let kid = pa_server::auth::NewUser {
        name: "Kid".into(),
        role: None,
        password: Some("kid's own password".into()),
        pin: None,
    };
    rt.block_on(home.auth.create_user(kid)).unwrap();
    let tablet = app(tmp.path(), "tablet", DeviceClass::Mobile);
    add(
        &tablet.sources,
        &address,
        home.pin,
        "Kid",
        "kid's own password",
    );
    tablet.join(&home);
    std::thread::sleep(Duration::from_secs(3));
    assert_eq!(tablet.only().username.as_deref(), Some("Kid"));
    assert_eq!(tablet.read(), Ok(()));

    // The TV leaves the family: its session ends.
    home.pairing.revoke(tv.service.device_id()).unwrap();
    assert_eq!(tv.read(), Err(ErrorKind::AuthenticationFailed));

    // BUG-638: so do those that came from a password typed before the
    // device was in the family. The phone was bound when it let the family
    // in, the tablet when its app was opened again.
    let kid = tablet.only();
    let mut options = kid.options;
    options.timeout_secs = Some(20);
    tablet
        .sources
        .update(
            kid.id,
            pa_sources::SourceUpdate {
                options: Some(options),
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(tablet.read(), Ok(()));
    for lost in [&phone, &tablet] {
        assert_eq!(lost.read(), Ok(()));
        home.pairing.revoke(lost.service.device_id()).unwrap();
        assert_eq!(lost.read(), Err(ErrorKind::AuthenticationFailed));
    }
    home.stop();
}
