// SPDX-License-Identifier: MPL-2.0
//! SUB-044: a server whose administrator signs in to the account of their
//! devices is in their family by itself. A real server, a real app's sync
//! service, a fake of the backend.

// Shared with the tests of the rounds, which use all of it.
#[allow(dead_code)]
#[path = "../../core/crates/pa-catalog/tests/support/sync_api.rs"]
mod sync_api;

use std::io::{Read as _, Write as _};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpStream};
use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_catalog::Catalog;
use pa_catalog::cloud_rounds::{AccountStep, AccountWish, CloudAccess, CloudRounds};
use pa_catalog::pa_sync::lan::service::{ServiceConfig, SyncLibrary, SyncService};
use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::pa_sync::{Op, OpId};
use pa_discovery::DeviceClass;
use pa_secrets::{MemoryStore, SecretStore};
use pa_server::{Config, Server};
use pa_sources::device_key;
use serde_json::{Value, json};
use sync_api::FakeApi;
use tokio::sync::oneshot;

const ACCOUNT: &str = "made-up-account";
const OTHER: &str = "another-account";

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
        self.0.apply_remote(op).map_err(|e| e.to_string())
    }
    fn set_seal_key(&self, key: Option<SealKey>) {
        self.0.set_seal_key(key).unwrap();
    }
}

/// The app on a phone that is signed in.
struct Phone {
    catalog: Arc<Catalog>,
    service: Arc<SyncService>,
    rounds: CloudRounds,
    store: Arc<dyn SecretStore>,
    account: &'static str,
    _dir: tempfile::TempDir,
}

impl Phone {
    fn new(account: &'static str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let store: Arc<dyn SecretStore> = Arc::new(MemoryStore::new());
        device_key::ensure(store.as_ref(), account).unwrap();
        let catalog = Arc::new(Catalog::open(dir.path().join("library.db")).unwrap());
        let config = ServiceConfig {
            bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
            mdns: None,
            ..ServiceConfig::new(dir.path().join("sync"), "Phone", DeviceClass::Mobile)
        };
        let lib = Arc::new(Lib(Arc::clone(&catalog)));
        let service = Arc::new(SyncService::open(config, Arc::clone(&store), lib).unwrap());
        Self {
            rounds: CloudRounds::start(&catalog, &service),
            catalog,
            service,
            store,
            account,
            _dir: dir,
        }
    }

    fn id(&self) -> String {
        self.service.device_id().to_owned()
    }

    fn access(&self, api: &FakeApi) -> CloudAccess {
        CloudAccess {
            base_url: api.base.clone(),
            account_id: self.account.into(),
            service_token: self.id(),
            store: Arc::clone(&self.store),
            heard: None,
            changed: None,
        }
    }

    fn sign_in(&self, api: &FakeApi) -> AccountStep {
        let step = self
            .rounds
            .account(
                &self.catalog,
                &*self.service,
                self.access(api),
                AccountWish::default(),
            )
            .unwrap();
        self.catalog.set_cloud_sync(true, &self.id()).unwrap();
        step
    }

    fn round(&self, api: &FakeApi) {
        self.rounds
            .round(&self.catalog, &*self.service, self.access(api))
            .unwrap();
    }

    fn family(&self) -> Vec<String> {
        let all = self.service.devices().into_iter();
        all.map(|d| d.device_id).collect()
    }
}

struct Running {
    addr: SocketAddr,
    id: String,
    stop: Option<oneshot::Sender<()>>,
    task: Option<tokio::task::JoinHandle<()>>,
    dir: tempfile::TempDir,
}

impl Running {
    async fn start(api: &FakeApi, dir: tempfile::TempDir) -> Self {
        let mut config = Config {
            listen: "127.0.0.1:0".parse().unwrap(),
            tls: pa_server::config::TlsConfig {
                enabled: false,
                ..Default::default()
            },
            ..Config::default()
        };
        config.account.url.clone_from(&api.base);
        let server = Server::bind(&config, &dir.path().join("data"))
            .await
            .unwrap();
        let addr = server.local_addr().unwrap();
        let id = server.hub().hub_id().to_owned();
        let follow = server.account().start().unwrap();
        let (stop, stopped) = oneshot::channel::<()>();
        let task = tokio::spawn(async move {
            server
                .run(async {
                    let _ = stopped.await;
                })
                .await
                .unwrap();
            follow.abort();
        });
        Self {
            addr,
            id,
            stop: Some(stop),
            task: Some(task),
            dir,
        }
    }

    /// Before the setup this machine is trusted.
    async fn ask(&self, method: &str, path: &str, body: Option<Value>) -> (u16, Value) {
        let (addr, method, path) = (self.addr, method.to_owned(), path.to_owned());
        tokio::task::spawn_blocking(move || {
            let body = body.map(|b| b.to_string()).unwrap_or_default();
            let mut stream = TcpStream::connect(addr).unwrap();
            write!(
                stream,
                "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\
                 Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
                body.len()
            )
            .unwrap();
            let mut text = String::new();
            stream.read_to_string(&mut text).unwrap();
            let (head, body) = text.split_once("\r\n\r\n").unwrap();
            let status = head.split(' ').nth(1).unwrap().parse().unwrap();
            (status, serde_json::from_str(body).unwrap_or(Value::Null))
        })
        .await
        .unwrap()
    }

    async fn status(&self) -> Value {
        self.ask("GET", "/api/v1/system/account", None).await.1
    }

    async fn until(&self, state: &str) -> Value {
        let end = Instant::now() + Duration::from_secs(20);
        loop {
            let now = self.status().await;
            if now["state"] == state {
                return now;
            }
            assert!(Instant::now() < end, "not {state}: {now}");
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }

    async fn sign_in(&self, api: &FakeApi, account: &str) {
        let body = json!({"provider": "google"});
        let (code, page) = self
            .ask("POST", "/api/v1/system/account/sign-in", Some(body))
            .await;
        assert_eq!((code, &page["state"]), (200, &json!("signing_in")));
        api.person_done(account);
    }

    /// The devices that are let in.
    async fn devices(&self) -> Vec<String> {
        let (_, all) = self.ask("GET", "/api/v1/devices", None).await;
        let all = all
            .as_array()
            .or_else(|| all["devices"].as_array())
            .unwrap();
        all.iter()
            .filter(|d| d["revoked_ms"].is_null())
            .map(|d| d["device_id"].as_str().unwrap().to_owned())
            .collect()
    }

    async fn stop(mut self) -> tempfile::TempDir {
        let _ = self.stop.take().unwrap().send(());
        self.task.take().unwrap().await.unwrap();
        self.dir
    }
}

fn api() -> FakeApi {
    let api = FakeApi::start();
    api.knows_keys();
    api
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_that_signs_in_is_in_the_family_of_the_devices() {
    let api = Arc::new(api());
    let a = Arc::clone(&api);
    let phone = blocking(move || {
        let phone = Phone::new(ACCOUNT);
        assert_eq!(phone.sign_in(&a), AccountStep::Created);
        phone
    })
    .await;
    let server = Running::start(&api, tempfile::tempdir().unwrap()).await;
    let now = server.status().await;
    assert_eq!(now["available"], true);
    assert_eq!(now["state"], "signed_out");
    assert_eq!(now["providers"], json!(["apple", "google"]));

    let body = json!({"provider": "google"});
    let (_, page) = server
        .ask("POST", "/api/v1/system/account/sign-in", Some(body))
        .await;
    assert_eq!(page["page"]["url"], "https://example.org/signin/1");
    assert_eq!(page["page"]["user_code"], "BCDF-GHJK");
    assert!(!page.to_string().contains("made-up-request"));
    api.person_done(ACCOUNT);
    let now = server.until("ready").await;
    assert_eq!(now["provider"], "google");
    assert!(!now.to_string().contains("made-up"), "{now}");

    // A second sign-in would leave the session of this one behind.
    let body = Some(json!({ "provider": "apple" }));
    let path = "/api/v1/system/account/sign-in";
    assert_eq!(server.ask("POST", path, body).await.0, 409);

    // Each knows the other, and the two never met. The account is none.
    assert_eq!(server.devices().await.len(), 2);
    assert!(server.devices().await.contains(&phone.id()));
    let (a, id) = (Arc::clone(&api), server.id.clone());
    let phone = blocking(move || {
        phone.round(&a);
        assert!(phone.family().contains(&id));
        phone
    })
    .await;

    // The next one that signs in, while the server is off, too.
    let dir = server.stop().await;
    let a = Arc::clone(&api);
    let tablet = blocking(move || {
        let tablet = Phone::new(ACCOUNT);
        assert_eq!(tablet.sign_in(&a), AccountStep::Joined);
        tablet
    })
    .await;
    let server = Running::start(&api, dir).await;
    server.until("ready").await;
    let devices = server.devices().await;
    assert!(devices.contains(&tablet.id()), "{devices:?}");
    assert!(devices.contains(&phone.id()));

    // Out of the account the server goes on with its devices.
    let (code, now) = server.ask("DELETE", "/api/v1/system/account", None).await;
    assert_eq!((code, &now["state"]), (200, &json!("signed_out")));
    assert!(server.devices().await.contains(&phone.id()));
    server.stop().await;
    blocking(move || drop((phone, tablet))).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_with_devices_moves_only_when_told() {
    let api = Arc::new(api());
    let server = Running::start(&api, tempfile::tempdir().unwrap()).await;
    server.sign_in(&api, ACCOUNT).await;
    server.until("ready").await;
    let a = Arc::clone(&api);
    let mine = blocking(move || {
        let phone = Phone::new(ACCOUNT);
        // The server left the keys: the phone needs nobody's word.
        assert_eq!(phone.sign_in(&a), AccountStep::Joined);
        phone
    })
    .await;
    server
        .ask("PUT", "/api/v1/system/account", Some(json!({})))
        .await;
    assert!(server.devices().await.contains(&mine.id()));
    server.ask("DELETE", "/api/v1/system/account", None).await;

    api.empty();
    let a = Arc::clone(&api);
    let theirs = blocking(move || {
        let phone = Phone::new(OTHER);
        assert_eq!(phone.sign_in(&a), AccountStep::Created);
        phone
    })
    .await;
    server.sign_in(&api, OTHER).await;
    server.until("separate").await;
    let devices = server.devices().await;
    assert!(devices.contains(&mine.id()) && !devices.contains(&theirs.id()));

    let moves = Some(json!({"moves": true}));
    let (_, now) = server.ask("PUT", "/api/v1/system/account", moves).await;
    assert_eq!(now["state"], "ready");
    let devices = server.devices().await;
    assert!(!devices.contains(&mine.id()) && devices.contains(&theirs.id()));
    server.stop().await;
    blocking(move || drop((mine, theirs))).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn without_plus_and_without_a_session_nothing_moves() {
    let api = api();
    api.plus(false);
    let server = Running::start(&api, tempfile::tempdir().unwrap()).await;
    let before = server.devices().await;
    server.sign_in(&api, ACCOUNT).await;
    server.until("plus_required").await;
    assert_eq!(server.devices().await, before);
    api.plus(true);
    let (_, now) = server
        .ask("PUT", "/api/v1/system/account", Some(json!({})))
        .await;
    assert_eq!(now["state"], "ready");
    api.end_session();
    let (_, now) = server
        .ask("PUT", "/api/v1/system/account", Some(json!({})))
        .await;
    assert_eq!(now["state"], "signed_out");
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_cancelled_sign_in_signs_nobody_in() {
    let api = api();
    let server = Running::start(&api, tempfile::tempdir().unwrap()).await;
    let path = "/api/v1/system/account/sign-in";
    let (code, _) = server
        .ask("POST", path, Some(json!({"provider": "other"})))
        .await;
    assert_eq!(code, 400);
    server
        .ask("POST", path, Some(json!({"provider": "google"})))
        .await;
    let (_, now) = server.ask("DELETE", path, None).await;
    assert_eq!(now["state"], "signed_out");
    api.person_done(ACCOUNT);
    tokio::time::sleep(Duration::from_secs(3)).await;
    assert_eq!(server.status().await["state"], "signed_out");
    server.stop().await;
}

/// Whoever had a device may have kept the keys of the account.
#[tokio::test(flavor = "multi_thread")]
async fn a_removed_device_leaves_no_way_in() {
    let api = Arc::new(api());
    let a = Arc::clone(&api);
    let phone = blocking(move || {
        let phone = Phone::new(ACCOUNT);
        assert_eq!(phone.sign_in(&a), AccountStep::Created);
        phone
    })
    .await;
    let server = Running::start(&api, tempfile::tempdir().unwrap()).await;
    server.sign_in(&api, ACCOUNT).await;
    server.until("ready").await;
    let (before, _) = api.account_key().unwrap();

    let path = format!("/api/v1/devices/{}", phone.id());
    assert_eq!(server.ask("DELETE", &path, None).await.0, 204);
    // At once, not with the next letters.
    let end = Instant::now() + Duration::from_secs(20);
    while api.account_key().unwrap().0 == before {
        assert!(Instant::now() < end, "the old keys still open the family");
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    assert_eq!(server.until("ready").await["lets_in"], true);
    assert_eq!(server.devices().await, std::slice::from_ref(&server.id));

    // With the new ones a device gets in as before.
    let a = Arc::clone(&api);
    let tablet = blocking(move || {
        let tablet = Phone::new(ACCOUNT);
        assert_eq!(tablet.sign_in(&a), AccountStep::Joined);
        tablet
    })
    .await;
    server
        .ask("PUT", "/api/v1/system/account", Some(json!({})))
        .await;
    assert!(server.devices().await.contains(&tablet.id()));
    server.stop().await;
    blocking(move || drop((phone, tablet))).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_account_lets_in_until_it_is_told_not_to() {
    let api = Arc::new(api());
    let server = Running::start(&api, tempfile::tempdir().unwrap()).await;
    assert_eq!(server.status().await["lets_in"], false);
    server.sign_in(&api, ACCOUNT).await;
    server.until("ready").await;
    let a = Arc::clone(&api);
    let phone = blocking(move || {
        let phone = Phone::new(ACCOUNT);
        assert_eq!(phone.sign_in(&a), AccountStep::Joined);
        phone
    })
    .await;
    server
        .ask("PUT", "/api/v1/system/account", Some(json!({})))
        .await;

    let path = "/api/v1/system/account";
    let (_, now) = server.ask("DELETE", path, None).await;
    assert_eq!(
        (&now["state"], &now["lets_in"]),
        (&json!("signed_out"), &json!(true))
    );
    let close = format!("{path}?close=true");
    let (_, now) = server.ask("DELETE", &close, None).await;
    assert_eq!(now["lets_in"], false);
    assert!(server.devices().await.contains(&phone.id()));
    server.stop().await;
    blocking(move || drop(phone)).await;
}

/// The backend was away when the administrator signed out.
#[tokio::test(flavor = "multi_thread")]
async fn a_session_that_could_not_be_ended_ends_later() {
    let api = api();
    let server = Running::start(&api, tempfile::tempdir().unwrap()).await;
    server.sign_in(&api, ACCOUNT).await;
    server.until("ready").await;
    api.logout(false);
    let (_, now) = server.ask("DELETE", "/api/v1/system/account", None).await;
    assert_eq!(now["state"], "signed_out");
    let dir = server.stop().await;

    api.logout(true);
    api.take_log();
    let server = Running::start(&api, dir).await;
    let end = Instant::now() + Duration::from_secs(20);
    let ended = |log: &[String]| log.iter().any(|l| l.contains("/v1/auth/logout"));
    while !ended(&api.take_log()) {
        assert!(Instant::now() < end, "the session lives on");
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    server.stop().await;
}
