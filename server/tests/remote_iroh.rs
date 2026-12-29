// SPDX-License-Identifier: MPL-2.0
//! SRV-013 end to end: a real server with `[remote]` on and its built-in
//! relay; the app learns the node id at home (`/health`), then reaches the
//! server by node id through the relay only (direct paths off, as behind
//! CGNAT) with the usual pinned HTTPS client. A tunnelled peer counts as
//! the internet, never as the machine itself or the home network.

use std::sync::Arc;
use std::time::Duration;

use pa_iroh::{IrohTunnel, Options, Relays};
use pa_remote::access::{Lan, Reach, Relay, Relayed, Tunnel};
use pa_remote::{Access, Client, Error, Target, Transport, Trust};
use pa_server::config::{MetadataConfig, RelayServerConfig, RemoteConfig};
use pa_server::{Config, Server};
use tokio::sync::oneshot;

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

fn not_at_home() -> Reach {
    Arc::new(|_: &str, _: Trust| Err("not at home".into()))
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_app_reaches_its_server_through_the_relay() {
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
    let remote = server.remote().expect("remote access is on");
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    // At home: `/health` tells the node id and the relay to use.
    let home = format!("https://{addr}");
    let probe = blocking(move || pa_remote::probe(&home, Duration::from_secs(5)))
        .await
        .unwrap();
    let seen = probe.health.remote.expect("/health shows remote access");
    assert_eq!(seen.node_id, remote.node_id);
    assert_eq!(seen.relay_mode, "builtin");
    assert_eq!(seen.relay_unavailable, None);
    let relay_url = seen.relay_url.expect("the built-in relay");
    assert!(relay_url.starts_with("http://127.0.0.1:"), "{relay_url}");

    // Outside: the LAN address does not answer, the relay carries it.
    let target = Target {
        fingerprint: Some(pin),
        lan: Some(format!("https://{addr}")),
        direct: None,
        node: Some(seen.node_id.clone()),
    };
    let route = blocking(move || {
        let tunnel = IrohTunnel::new(Options {
            relays: Relays::Disabled,
            direct: false,
            bind: None,
        })
        .unwrap();
        let tunnel: Arc<dyn Tunnel> = Arc::new(tunnel);
        // The free transports only (our relay is Kinolune+, not here).
        Access::new(vec![
            Arc::new(Lan(not_at_home())),
            Arc::new(Relayed {
                tunnel: Some(tunnel),
                relay: Relay::Url(relay_url),
            }),
        ])
        .connect(&target)
        .unwrap()
    })
    .await;
    assert_eq!(route.transport, Transport::Relay);
    assert!(route.relayed());

    // The pinned certificate is checked end to end; before setup the
    // tunnel is not the machine itself: nothing but setup is open.
    let r = route.clone();
    blocking(move || {
        let client = Client::new(&r.config().unwrap()).unwrap();
        let health = client.health().unwrap();
        assert!(health.setup_required);
        assert!(matches!(
            client.login("Admin", "correct horse battery"),
            Err(Error::Forbidden(_))
        ));
        // Setup without the one-time code is for the machine itself only.
        assert!(
            client
                .setup("Mallory", "taking over the server", None)
                .is_err()
        );
    })
    .await;

    // The owner sets the server up at home…
    let home = format!("https://{addr}");
    blocking(move || {
        let client =
            Client::new(&pa_remote::Config::new(&home, Trust::Pinned(pin)).unwrap()).unwrap();
        client
            .setup("Admin", "correct horse battery", None)
            .unwrap();
    })
    .await;

    // …and signs in from outside: the Media API works over the tunnel.
    let r = route.clone();
    blocking(move || {
        let client = Client::new(&r.config().unwrap()).unwrap();
        client.login("Admin", "correct horse battery").unwrap();
        assert!(client.libraries().unwrap().is_empty());
        // A wrong pin is refused through the tunnel too.
        let other = pa_remote::Fingerprint::of_der(b"another certificate");
        let mut config = r.config().unwrap();
        config.trust = Trust::Pinned(other);
        let stranger = Client::new(&config).unwrap();
        assert!(matches!(stranger.health(), Err(Error::Untrusted(_))));
    })
    .await;

    drop(route);
    let _ = stop.send(());
    tokio::time::timeout(Duration::from_secs(30), task)
        .await
        .expect("the server stops")
        .unwrap()
        .unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn remote_access_is_off_by_default() {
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
    assert!(server.remote().is_none());
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let home = format!("https://{addr}");
    let probe = blocking(move || pa_remote::probe(&home, Duration::from_secs(5)))
        .await
        .unwrap();
    assert!(probe.health.remote.is_none());
    let _ = stop.send(());
    task.await.unwrap().unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kinolune_plus_without_our_relay_runs_direct_only() {
    let tmp = tempfile::tempdir().unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        metadata: MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        remote: RemoteConfig {
            enabled: Some(true),
            relay: Some("kinolune-plus".into()),
            // No address of our relay (the tests never reach the internet).
            plus_relay_url: String::new(),
            port: 0,
            ..RemoteConfig::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, tmp.path()).await.unwrap();
    let remote = server.remote().expect("remote access is on, direct only");
    assert_eq!(remote.relay_mode, "kinolune-plus");
    assert_eq!(remote.relay_url, None);
    assert_eq!(
        remote.relay_unavailable.as_deref(),
        Some("kinolune_plus_inactive")
    );
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let home = format!("https://{addr}");
    let probe = blocking(move || pa_remote::probe(&home, Duration::from_secs(5)))
        .await
        .unwrap();
    let seen = probe.health.remote.expect("/health shows remote access");
    assert_eq!(seen.relay_mode, "kinolune-plus");
    assert_eq!(seen.relay_url, None);
    assert_eq!(
        seen.relay_unavailable.as_deref(),
        Some("kinolune_plus_inactive")
    );
    let _ = stop.send(());
    task.await.unwrap().unwrap();
}
