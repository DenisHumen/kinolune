// SPDX-License-Identifier: MPL-2.0
//! BUG-491: the responder of the system finds what it announces itself. On
//! the interface of this machine only, so nothing goes to the network.
#![cfg(target_vendor = "apple")]

use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_discovery::{
    Advertiser, Announcement, DiscoveredService, Discovery, PlatformBackend, ServiceKind,
    SystemBonjour,
};

fn announcement(name: &str, port: u16, state: &str) -> Announcement {
    Announcement {
        kind: ServiceKind::SyncPeer,
        instance: name.to_owned(),
        host: "pa-test.local.".to_owned(),
        port,
        txt: vec![
            ("v".into(), "1".into()),
            ("id".into(), format!("id-{name}")),
            ("state".into(), state.into()),
        ],
    }
}

fn until(d: &Discovery, what: &str, ok: impl Fn(&[DiscoveredService]) -> bool) {
    let end = Instant::now() + Duration::from_secs(15);
    loop {
        let now = d.services();
        if ok(&now) {
            return;
        }
        assert!(Instant::now() < end, "{what}: {now:?}");
        std::thread::sleep(Duration::from_millis(50));
    }
}

#[test]
fn finds_follows_and_loses_an_instance() {
    let name = format!("Kinolune test {}", std::process::id());
    let phone = Arc::new(SystemBonjour::local_only().unwrap());
    let other = Arc::new(SystemBonjour::local_only().unwrap());
    let discovery = Discovery::new(PlatformBackend::new(phone), Vec::<String>::new());
    discovery.browse([ServiceKind::SyncPeer]).unwrap();

    let ours = |all: &[DiscoveredService]| all.iter().find(|s| s.instance == name).cloned();
    let state = |s: &DiscoveredService| s.txt.get("state").map(str::to_owned);
    let advertiser = Advertiser::platform(other);
    let first = advertiser
        .announce(&announcement(&name, 4711, "home"))
        .unwrap();
    until(&discovery, "found", |all| {
        ours(all).is_some_and(|s| s.port == 4711 && state(&s).as_deref() == Some("home"))
    });

    // Announced anew, as after a restart of the node: another port and record.
    // A change of the record alone is not passed on by the interface of this
    // machine; docs/checks/ios/BUG-491.md has it between two apps.
    drop(first);
    until(&discovery, "lost", |all| ours(all).is_none());
    let second = advertiser
        .announce(&announcement(&name, 4712, "asks"))
        .unwrap();
    until(&discovery, "announced anew", |all| {
        ours(all).is_some_and(|s| s.port == 4712 && state(&s).as_deref() == Some("asks"))
    });

    drop(second);
    until(&discovery, "lost again", |all| ours(all).is_none());
}
