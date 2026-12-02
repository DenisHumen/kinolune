// SPDX-License-Identifier: MPL-2.0
//! SRV-023: a set-up server notices a new, not yet set up Kinolune server
//! on the LAN and tells its administrator's app with `server.discovered`
//! (the schema of SRV-011), once. mDNS runs on the IPv4 loopback and a
//! private UDP port, as in `tls_mdns.rs`.

use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_discovery::{Advertiser, Announcement, Interfaces, MdnsConfig, ServerTxt};
use pa_remote::{Client, Config as ClientConfig, Event, Trust};
use pa_server::config::DiscoveryConfig;
use pa_server::{Config, Server};
use tokio::sync::oneshot;

const NEW_ID: &str = "9c4f2a71-3e5b-4d6a-8f10-2b3c4d5e6f70";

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

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_set_up_server_tells_its_admin_about_a_new_server() {
    let tmp = tempfile::tempdir().unwrap();
    let mdns_port = private_port();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        discovery: DiscoveryConfig {
            enabled: true,
            name: Some("Home".to_owned()),
            ..DiscoveryConfig::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, tmp.path())
        .await
        .unwrap()
        .with_mdns(loopback_mdns(mdns_port));
    let addr = server.local_addr().unwrap();
    let pin = server.fingerprint().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let setup_code = std::fs::read_to_string(tmp.path().join("setup-code.txt"))
        .unwrap()
        .trim()
        .to_owned();

    tokio::task::spawn_blocking(move || {
        let address = format!("https://127.0.0.1:{}", addr.port());
        let owner = Client::new(&ClientConfig::new(&address, Trust::Pinned(pin)).unwrap()).unwrap();
        owner
            .setup("Owner", "a long home password", Some(&setup_code))
            .unwrap();
        let mut events = owner.events().unwrap();
        events
            .set_read_timeout(Some(Duration::from_secs(20)))
            .unwrap();
        assert!(matches!(
            events.next_event().unwrap(),
            Some(Event::Hello { admin: true, .. })
        ));

        // A fresh server appears on the LAN.
        let advertiser = Advertiser::with_config(&loopback_mdns(mdns_port)).unwrap();
        let fresh = ServerTxt {
            id: NEW_ID.into(),
            api_version: 1,
            name: Some("Дача".into()),
            fingerprint: Some("sha256:ab".into()),
            needs_setup: true,
            family: None,
        };
        let registration = advertiser
            .announce(&Announcement::server("Дача", 18500, &fresh))
            .unwrap();

        let deadline = Instant::now() + Duration::from_secs(20);
        let (id, name, address, fingerprint) = loop {
            assert!(Instant::now() < deadline, "server.discovered in time");
            if let Event::ServerDiscovered {
                server_id,
                name,
                address,
                fingerprint,
                ..
            } = events.next_event().unwrap().expect("stream open")
            {
                break (server_id, name, address, fingerprint);
            }
        };
        assert_eq!(id, NEW_ID);
        assert_eq!(name, "Дача");
        assert_eq!(address, "https://127.0.0.1:18500");
        assert_eq!(fingerprint.as_deref(), Some("sha256:ab"));

        drop(registration);
        advertiser.shutdown();
    })
    .await
    .unwrap();

    let _ = stop.send(());
    task.await.unwrap().unwrap();
}
