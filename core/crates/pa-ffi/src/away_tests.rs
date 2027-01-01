// SPDX-License-Identifier: MPL-2.0
//! SUB-053: what the Apple TV app asks about the own server away from home.
//! Nothing leaves this machine.

use std::collections::HashMap;
use std::io::ErrorKind;
use std::net::TcpListener;
use std::sync::Mutex;

use pa_secrets::MemoryStore;
use pa_sources::remote::{RelayChoice, RemoteOptions, ServerRemoteInfo};
use pa_sources::{NewSource, SourceKind, SourceOptions};

use super::*;
use crate::cloud_fake::{FakeCloud, RELAY_UNTIL_MS, RELAY_URL, TOKEN};
use crate::{PlatformSecretStore, SecretStoreError, cloud_device_key, secrets_open};

/// The Keychain of the TV, in memory.
#[derive(Default)]
struct Keychain(Mutex<HashMap<String, String>>);

impl PlatformSecretStore for Keychain {
    fn load(&self, key: String) -> Result<Option<String>, SecretStoreError> {
        Ok(self.0.lock().unwrap().get(&key).cloned())
    }
    fn save(&self, key: String, value: String) -> Result<(), SecretStoreError> {
        self.0.lock().unwrap().insert(key, value);
        Ok(())
    }
    fn remove(&self, key: String) -> Result<bool, SecretStoreError> {
        Ok(self.0.lock().unwrap().remove(&key).is_some())
    }
}

fn browser(dir: &tempfile::TempDir) -> Arc<CoreLibraryBrowser> {
    let path = dir.path().join("kinolune-core.db");
    let lib = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
    lib.connect_with(Arc::new(MemoryStore::new())).unwrap();
    lib
}

fn reason(got: Result<RelayGrant, RelayGrantError>) -> String {
    match got {
        Err(RelayGrantError::Failed { reason, .. }) => reason,
        Ok(_) => "granted".into(),
    }
}

/// One test: the permission and the secret store are global to the process.
#[test]
fn our_relay_is_asked_only_with_the_subscription_and_an_own_server() {
    const ACCOUNT: &str = "acc-tv";
    let dir = tempfile::tempdir().unwrap();
    let lib = browser(&dir);
    secrets_open(Some(Arc::new(Keychain::default()))).unwrap();
    let key = cloud_device_key(ACCOUNT.into()).unwrap();

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let nobody_came = || {
        let came = listener.accept().map(drop);
        came.is_err_and(|e| e.kind() == ErrorKind::WouldBlock)
    };
    let ask = |base: &str| lib.relay_grant(base.to_owned(), ACCOUNT.into(), TOKEN.into());

    assert_eq!(reason(ask(&base)), "plus_required");
    lib.set_relay_allowed(true, Some(1));
    assert_eq!(reason(ask(&base)), "plus_required", "it has ended");
    assert!(!RelayEntitlements.allows(Feature::RemoteRelay));

    lib.set_relay_allowed(true, None);
    assert!(RelayEntitlements.allows(Feature::RemoteRelay));
    assert!(!RelayEntitlements.allows(Feature::CloudSync));
    let none = ask(&base).unwrap();
    assert_eq!((none.servers, none.url), (0, None));
    assert!(nobody_came());
    assert!(lib.relay_servers().is_empty());

    // A server at our relay. Its way is switched off here, so that nobody
    // looks for the server itself.
    let server = ServerRemoteInfo {
        node_id: "made-up-node".into(),
        relay_mode: "kinolune-plus".into(),
        ..ServerRemoteInfo::default()
    };
    let options = SourceOptions {
        remote: Some(RemoteOptions {
            chosen: Some(true),
            enabled: false,
            relay: RelayChoice::None,
            server: Some(server),
            ..RemoteOptions::default()
        }),
        ..SourceOptions::default()
    };
    let new = NewSource::new(SourceKind::Kinolune, "Home", "https://127.0.0.1:1");
    let manager = lib.manager().unwrap();
    manager.create(new.with_options(options)).unwrap();
    assert_eq!(lib.relay_servers(), ["made-up-node"]);
    let cloud = FakeCloud::start();
    assert_eq!(reason(ask(&cloud.base)), "unauthorized", "unknown device");
    cloud.register(key.thumbprint);
    let granted = ask(&cloud.base).unwrap();
    assert_eq!(granted.servers, 1);
    assert_eq!(granted.url.as_deref(), Some(RELAY_URL));
    assert_eq!(granted.expires_ms, Some(RELAY_UNTIL_MS));
    assert_eq!((granted.told, granted.waiting), (0, 0));
    assert_eq!(granted.refused, None);

    // The subscription ended.
    lib.set_relay_allowed(false, None);
    assert_eq!(reason(ask(&base)), "plus_required");
    assert!(nobody_came());
}

#[test]
fn a_local_source_is_never_away() {
    let dir = tempfile::tempdir().unwrap();
    let media = dir.path().join("media");
    std::fs::create_dir_all(&media).unwrap();
    std::fs::write(media.join("Film.mkv"), b"not empty").unwrap();
    let lib = browser(&dir);
    let source = lib
        .catalog
        .add_source(None, "local", "Media", media.to_str().unwrap(), None)
        .unwrap()
        .id;
    let film = || "Film.mkv".to_owned();
    assert_eq!(lib.away_link(source), AwayLink::default());
    assert_eq!(lib.server_file_size(source, film()), None);
    assert_eq!(lib.live_uri(source, film(), 4000, None, None), None);
    // Nor one that does not exist.
    assert_eq!(lib.server_file_size(source + 1, film()), None);
    lib.network_changed();
    assert_eq!(lib.away_link(source), AwayLink::default());
}
