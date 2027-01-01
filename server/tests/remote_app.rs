// SPDX-License-Identifier: MPL-2.0
//! SRV-013 in the app's source manager: a Kinolune source with remote
//! access on learns the server's node id and relay at home, then, when
//! the home address stops answering, reads the server's libraries by node
//! id through the server's built-in relay (direct paths off, as behind
//! CGNAT), with the 4 Mbit/s cap of a relayed route.

use std::sync::Arc;
use std::time::Duration;

use pa_iroh::{IrohTunnel, Options, Relays};
use pa_remote::access::{Transport, Tunnel};
use pa_remote::{Client, Trust};
use pa_runtime::availability::ProbeOutcome;
use pa_secrets::SecretString;
use pa_server::config::{MetadataConfig, RelayServerConfig, RemoteConfig};
use pa_server::{Config, Server};
use pa_sources::availability::SourceProber;
use pa_sources::remote::{self, RelayChoice, RemoteHooks, RemoteProblem, RemoteSettings};
use pa_sources::{SourceManager, SourceUpdate};
use pa_vfs::{Vfs, VfsPath};
use tokio::sync::oneshot;

const PASSWORD: &str = "correct horse battery";

/// The route a source uses is remembered per process, and the sources of two
/// tests have the same id.
static ONE_AT_A_TIME: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_source_reaches_its_server_through_the_relay_away_from_home() {
    let _alone = ONE_AT_A_TIME.lock().await;
    let tmp = tempfile::tempdir().unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        metadata: MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        remote: RemoteConfig {
            enabled: Some(true),
            relay: Some("builtin".into()),
            direct: false,
            relay_server: Some(RelayServerConfig {
                listen: "127.0.0.1:0".parse().unwrap(),
                url: None,
            }),
            ..RemoteConfig::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, tmp.path()).await.unwrap();
    let pin = server.fingerprint().unwrap();
    let node = server.remote().expect("remote access is on").node_id;
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    let app = tempfile::tempdir().unwrap();
    let db = app.path().join("library.db");
    let home = format!("https://{addr}");
    blocking(move || {
        // The app's tunnel, without direct paths (as behind CGNAT).
        let tunnel: Arc<dyn Tunnel> = Arc::new(
            IrohTunnel::new(Options {
                relays: Relays::Disabled,
                direct: false,
                bind: None,
            })
            .unwrap(),
        );
        remote::set_remote_hooks(RemoteHooks {
            tunnel: Some(tunnel),
            our_relay: None,
        });

        // The owner sets the server up and adds it at home.
        Client::new(&pa_remote::Config::new(&home, Trust::Pinned(pin)).unwrap())
            .unwrap()
            .setup("Admin", PASSWORD, None)
            .unwrap();
        let manager = SourceManager::open(&db, Arc::new(pa_secrets::MemoryStore::new())).unwrap();
        let manager = Arc::new(manager);
        let account = pa_sources::kinolune_sign_in(
            &home,
            Some(&pin.to_string()),
            "Admin",
            &SecretString::new(PASSWORD),
        )
        .unwrap();
        let id = manager.create_kinolune(account, Some("Home")).unwrap().id;

        // On by default (SRV-029); switched off, only the home network.
        let first = manager.kinolune_remote(id).unwrap();
        assert!(first.options.effective().enabled);
        assert_eq!(first.problem, Some(RemoteProblem::NotLearned));
        let off = manager
            .set_kinolune_remote(id, RemoteSettings::default())
            .unwrap();
        assert_eq!(off.problem, Some(RemoteProblem::Off));

        // On with the server's relay: the node id is not known yet…
        let on = manager
            .set_kinolune_remote(
                id,
                RemoteSettings {
                    enabled: true,
                    relay: RelayChoice::Builtin,
                    ..RemoteSettings::default()
                },
            )
            .unwrap();
        assert_eq!(on.problem, Some(RemoteProblem::NotLearned));
        // …until the app sees the server at home.
        let seen = manager.check_kinolune_remote(id).unwrap();
        assert_eq!(seen.problem, None, "{seen:?}");
        let learned = seen.options.server.clone().expect("learned at home");
        assert_eq!(learned.node_id, node);
        assert_eq!(learned.relay_mode, "builtin");
        assert!(learned.relay_url.is_some());
        let route = seen.route.expect("reached at home");
        assert_eq!(route.transport, Transport::Lan);
        assert_eq!(route.max_bitrate_kbps, None);

        // Away: the home address does not answer any more.
        manager
            .update(
                id,
                SourceUpdate {
                    address: Some("https://127.0.0.1:9".into()),
                    ..SourceUpdate::default()
                },
            )
            .unwrap();
        // BUG-716: a server that answers the other way is not down, also
        // when nobody said that the device left the home.
        let prober = SourceProber::new(Arc::clone(&manager));
        let outcome = prober.probe_source(id);
        assert!(matches!(outcome, ProbeOutcome::Ok { .. }), "{outcome:?}");
        remote::network_changed();
        let fs = manager.kinolune(id).unwrap();
        let root = fs.list(&VfsPath::root()).unwrap();
        assert!(root.is_empty(), "no libraries yet: {root:?}");
        let route = remote::current_route(id).expect("a route");
        assert_eq!(route.transport, Transport::Relay);
        assert!(route.relayed);
        assert_eq!(route.max_bitrate_kbps, Some(4000));
        // BUG-716: a server whose films come this way is there.
        let outcome = prober.probe_source(id);
        assert!(matches!(outcome, ProbeOutcome::Ok { .. }), "{outcome:?}");
        // What the server said at home is still known.
        let status = manager.kinolune_remote(id).unwrap();
        assert_eq!(status.options.server.unwrap().node_id, node);
        drop(fs);
    })
    .await;

    let _ = stop.send(());
    tokio::time::timeout(Duration::from_secs(30), task)
        .await
        .expect("the server stops")
        .unwrap()
        .unwrap();
}

/// BUG-197: the parts of the app have their own source managers over one
/// library and one secret store, and they reach for a new source at the same
/// moment. The single-use refresh token must not be sent twice: the server
/// takes that for a stolen token and ends the session.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn managers_of_one_app_share_the_session() {
    let _alone = ONE_AT_A_TIME.lock().await;
    let tmp = tempfile::tempdir().unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        metadata: MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, tmp.path()).await.unwrap();
    let pin = server.fingerprint().unwrap();
    let home = format!("https://{}", server.local_addr().unwrap());
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    let app = tempfile::tempdir().unwrap();
    let db = app.path().join("library.db");
    blocking(move || {
        Client::new(&pa_remote::Config::new(&home, Trust::Pinned(pin)).unwrap())
            .unwrap()
            .setup("Admin", PASSWORD, None)
            .unwrap();
        let secrets: Arc<dyn pa_secrets::SecretStore> = Arc::new(pa_secrets::MemoryStore::new());
        let managers: Vec<SourceManager> = (0..4)
            .map(|_| SourceManager::open(&db, Arc::clone(&secrets)).unwrap())
            .collect();
        for round in 0..5 {
            let account = pa_sources::kinolune_sign_in(
                &home,
                Some(&pin.to_string()),
                "Admin",
                &SecretString::new(PASSWORD),
            )
            .unwrap();
            let id = managers[0].create_kinolune(account, None).unwrap().id;
            let start = std::sync::Barrier::new(managers.len());
            std::thread::scope(|s| {
                for m in &managers {
                    s.spawn(|| {
                        start.wait();
                        for _ in 0..3 {
                            let fs = m.kinolune(id).unwrap();
                            fs.list(&VfsPath::root())
                                .unwrap_or_else(|e| panic!("round {round}: {e}"));
                        }
                    });
                }
            });
            managers[1].delete(id).unwrap();
        }
    })
    .await;
    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}
