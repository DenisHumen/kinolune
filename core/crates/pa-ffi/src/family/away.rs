// SPDX-License-Identifier: MPL-2.0
//! The remote away from home (SUB-039) for the Apple TV app. The app holds
//! the event stream of the account; the core decides what goes that way and
//! checks what comes. The remote at home does not need any of this.

use std::sync::Arc;

use pa_runtime::{Feature, Granted, LocalFree};
use pa_sync::lan::service::ServiceEvent;

use super::FamilySync;

/// Posts the frames of the remote for devices away from home.
#[uniffi::export(with_foreign)]
pub trait FamilyAwayListener: Send + Sync {
    /// The ready JSON body of `POST /v1/sync/remote`, sealed: send it at
    /// once and as it is; one that failed is not sent again.
    fn on_remote_away(&self, body: String);
}

#[uniffi::export]
impl FamilySync {
    /// This device's id in the family: `peer` of the event stream.
    pub fn device_id(&self) -> String {
        self.service.device_id().to_owned()
    }

    /// Whether the subscription covers the remote away from home, and until
    /// when (Unix ms; `None`: until the next call). Not before this call.
    pub fn set_away_allowed(&self, allowed: bool, until_ms: Option<i64>) {
        self.service.set_entitlements(if allowed {
            Arc::new(Granted::new([Feature::RemoteControl], until_ms))
        } else {
            Arc::new(LocalFree)
        });
    }

    /// The devices of `event: here`; empty when the stream ended.
    pub fn away_here(&self, devices: Vec<String>) {
        self.service.away_here(devices);
    }

    /// The frame of `event: remote`. A command for this TV then comes to
    /// [`FamilyListener::on_remote`](super::FamilyListener::on_remote), as
    /// one from home. `false`: not taken.
    pub fn away_frame(&self, json: String) -> bool {
        self.service.away_frame(&json)
    }

    /// Gives `listener` what to post until this object goes.
    pub fn listen_away(&self, listener: Arc<dyn FamilyAwayListener>) {
        let events = self.service.subscribe();
        std::thread::spawn(move || {
            while let Ok(event) = events.recv() {
                if let ServiceEvent::RemoteAway(body) = event {
                    listener.on_remote_away(body);
                }
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use std::net::{IpAddr, Ipv4Addr};
    use std::path::Path;
    use std::sync::Mutex;
    use std::time::{Duration, Instant};

    use pa_discovery::DeviceClass;
    use pa_secrets::{EncryptedFileStore, MemoryStore, SecretStore};
    use pa_sync::lan::service::{ServiceConfig, SyncService};
    use pa_sync::remote::RemoteAction;

    use super::super::{
        FamilyChange, FamilyListener, FamilyPlayback, FamilyRemoteCommand, Library,
    };
    use super::*;
    use crate::CoreLibraryBrowser;

    fn offline(dir: &Path, name: &str, class: DeviceClass) -> ServiceConfig {
        ServiceConfig {
            bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
            mdns: None,
            ..ServiceConfig::new(dir.join("sync"), name, class)
        }
    }

    #[derive(Default)]
    struct Heard {
        posts: Mutex<Vec<serde_json::Value>>,
        commands: Mutex<Vec<FamilyRemoteCommand>>,
    }

    impl FamilyAwayListener for Heard {
        fn on_remote_away(&self, body: String) {
            let post = serde_json::from_str(&body).unwrap();
            self.posts.lock().unwrap().push(post);
        }
    }

    impl FamilyListener for Heard {
        fn on_change(&self, _change: FamilyChange) {}
        fn on_playing_elsewhere(&self, _device: String, _item_id: String) {}
        fn on_remote(&self, command: FamilyRemoteCommand) {
            self.commands.lock().unwrap().push(command);
        }
        fn on_playback(&self, _playback: FamilyPlayback) {}
    }

    fn wait(what: &str, mut ok: impl FnMut() -> bool) {
        let start = Instant::now();
        while !ok() {
            assert!(start.elapsed() < Duration::from_secs(10), "{what}");
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    #[test]
    fn a_phone_away_from_home_pauses_the_tv() {
        let (tv_dir, phone_dir) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        let path = tv_dir.path().join("kinolune-core.db");
        let library = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
        let secrets: Arc<dyn SecretStore> =
            Arc::new(EncryptedFileStore::open(tv_dir.path().join("secrets")).unwrap());
        library.connect_with(Arc::clone(&secrets)).unwrap();
        let config = offline(tv_dir.path(), "Living room", DeviceClass::Tv);
        let tv = FamilySync::with_config(library, config, secrets).unwrap();

        let catalog = pa_catalog::Catalog::open(phone_dir.path().join("library.db")).unwrap();
        let phone = SyncService::open(
            offline(phone_dir.path(), "Phone", DeviceClass::Mobile),
            Arc::new(MemoryStore::new()),
            Arc::new(Library(Arc::new(catalog))),
        )
        .unwrap();
        tv.service.join(&phone.invite().unwrap().qr).unwrap();
        wait("the phone has a family", || phone.is_paired());
        tv.stop();
        phone.stop();

        let heard = Arc::new(Heard::default());
        tv.listen(Arc::clone(&heard) as Arc<dyn FamilyListener>);
        tv.listen_away(Arc::clone(&heard) as Arc<dyn FamilyAwayListener>);
        let phone_events = phone.subscribe();
        let there = |tv: &FamilySync| tv.devices().iter().any(|d| d.away && d.name == "Phone");
        tv.away_here(vec![phone.device_id().to_owned()]);
        assert!(!there(&tv), "not without Kinolune+");
        tv.set_away_allowed(true, Some(1));
        assert!(!there(&tv), "it has ended");
        tv.set_away_allowed(true, None);
        assert!(there(&tv));

        // The phone hears from the player.
        tv.tell_playing(None).unwrap();
        wait("a frame to post", || {
            !heard.posts.lock().unwrap().is_empty()
        });
        let post = heard.posts.lock().unwrap().remove(0);
        assert_eq!(post["to"], serde_json::json!([phone.device_id()]));
        assert_eq!(post["frame"]["action"], "ended");
        assert!(phone.away_frame(&post["frame"].to_string()));

        // And pauses it.
        phone.set_entitlements(Arc::new(Granted::new([Feature::RemoteControl], None)));
        phone.away_here(vec![tv.device_id()]);
        let profile = tv.library.catalog.sync_profile().unwrap();
        let body = serde_json::json!({"v": 1, "id": "1", "do": "pause", "profile": profile});
        phone
            .remote_send(
                RemoteAction::Command,
                Some(&tv.device_id()),
                &body.to_string(),
            )
            .unwrap();
        let post = phone_events.try_iter().find_map(|e| match e {
            ServiceEvent::RemoteAway(body) => Some(body),
            _ => None,
        });
        let post: serde_json::Value = serde_json::from_str(&post.expect("a post")).unwrap();
        assert!(tv.away_frame(post["frame"].to_string()));
        assert!(!tv.away_frame("{}".into()));
        wait("the command", || !heard.commands.lock().unwrap().is_empty());
        assert_eq!(
            heard.commands.lock().unwrap().as_slice(),
            [FamilyRemoteCommand::Pause]
        );
    }
}
