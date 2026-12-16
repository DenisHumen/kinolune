// SPDX-License-Identifier: MPL-2.0
//! TV-008: announcing through the system's Bonjour: the same announcements
//! as with our own mDNS, withdrawn when the registration goes.
#![cfg(feature = "mdns")]

use std::sync::{Arc, Mutex};

use pa_discovery::{Advertiser, Announcement, DiscoveryError, PlatformAdvertiser, ServiceKind};

#[derive(Default)]
struct System {
    log: Mutex<Vec<String>>,
    refuse: bool,
}

impl PlatformAdvertiser for System {
    fn announce(
        &self,
        service_type: String,
        instance: String,
        port: u16,
        txt: Vec<(String, String)>,
    ) -> Result<(), String> {
        if self.refuse {
            return Err("no access to the local network".into());
        }
        let line = format!("+ {service_type} {instance} {port} {txt:?}");
        self.log.lock().unwrap().push(line);
        Ok(())
    }
    fn withdraw(&self, service_type: String, instance: String) {
        let line = format!("- {service_type} {instance}");
        self.log.lock().unwrap().push(line);
    }
}

fn offer(instance: &str, value: &str) -> Announcement {
    Announcement {
        kind: ServiceKind::Pairing,
        instance: instance.into(),
        host: "pa-tv.local.".into(),
        port: 4000,
        txt: vec![("v".into(), value.into())],
    }
}

#[test]
fn a_registration_updates_and_withdraws() {
    let system = Arc::new(System::default());
    let advertiser = Advertiser::platform(system.clone());
    let registration = advertiser.announce(&offer("TV", "1")).unwrap();
    assert_eq!(registration.fullname(), "TV._alpha-pair._tcp.local.");
    registration.update(&offer("TV", "2")).unwrap();
    assert!(matches!(
        registration.update(&offer("Another", "2")),
        Err(DiscoveryError::InvalidAnnouncement(_))
    ));
    drop(registration);
    assert_eq!(
        *system.log.lock().unwrap(),
        [
            r#"+ _alpha-pair._tcp TV 4000 [("v", "1")]"#,
            r#"+ _alpha-pair._tcp TV 4000 [("v", "2")]"#,
            "- _alpha-pair._tcp TV",
        ]
    );
}

#[test]
fn a_refusal_of_the_system_is_an_error() {
    let system = System {
        refuse: true,
        ..System::default()
    };
    let error = Advertiser::platform(Arc::new(system))
        .announce(&offer("TV", "1"))
        .err();
    assert!(matches!(error, Some(DiscoveryError::Platform(e)) if e.contains("no access")));
}
