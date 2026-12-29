// SPDX-License-Identifier: MPL-2.0
//! SRV-032: a person corrects a film of their server on one device. The
//! right film is then on every device: on one that hears of the fix, on the
//! server itself, and on a new one that never heard of it.

use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_catalog::{Catalog, Item, SourcesConnector};
use pa_scanner::CancelToken;
use pa_server::{Config, Server};
use pa_sources::SourceManager;
use pa_sync::OpBody;
use tokio::sync::oneshot;

/// The name says another title and another year than the film has: nothing
/// but the person can tell.
const FILM: &str = "Odd Title (1999)/Odd.Title.1999.mkv";
const RIGHT: i64 = 841;

fn video(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..200_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

struct Device {
    cat: Catalog,
    _sources: Arc<SourceManager>,
}

impl Device {
    fn new(dir: &Path, name: &str, address: &str, pin: &str) -> Self {
        let db = dir.join(name).join("library.db");
        std::fs::create_dir_all(db.parent().unwrap()).unwrap();
        let cat = Catalog::open(&db).unwrap();
        let secrets = Arc::new(pa_secrets::MemoryStore::new());
        let sources = Arc::new(SourceManager::open(&db, secrets).unwrap());
        cat.set_connector(Arc::new(SourcesConnector::new(Arc::clone(&sources))));
        let password = pa_secrets::SecretString::new("correct horse battery");
        let account = pa_sources::kinolune_sign_in(address, Some(pin), "Admin", &password).unwrap();
        sources.create_kinolune(account, Some("Home")).unwrap();
        cat.enable_sync(name).unwrap();
        let device = Self {
            cat,
            _sources: sources,
        };
        device.scan();
        device
    }

    fn scan(&self) {
        self.cat
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
    }

    fn movies(&self) -> Vec<Item> {
        self.cat.movies().unwrap()
    }

    fn odd(&self) -> Option<Item> {
        let all = self.movies();
        assert_eq!(all.len(), 2, "{all:?}");
        all.into_iter().find(|m| m.tmdb_id == Some(RIGHT))
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_film_corrected_on_one_device_is_right_on_every_device() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    video(&root, FILM, 1);
    video(&root, "Dune (2021)/Dune.2021.mkv", 2);
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let mut config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Config::default()
    };
    config.metadata.enabled = false;
    let server = Server::bind(&config, &data).await.unwrap();
    let pin = server.fingerprint().unwrap().to_string();
    let address = format!("https://{}", server.local_addr().unwrap());
    let catalog = server.media().catalog().clone();
    let (hub, on_server) = (server.hub().clone(), catalog.clone());
    blocking(move || {
        catalog
            .add_source(None, "local", "Films", root.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
    })
    .await;
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    let dir = tmp.path().to_owned();
    let (a, p) = (address.clone(), pin.clone());
    let ops = blocking(move || {
        let trust = pa_remote::Trust::Pinned(p.parse().unwrap());
        pa_remote::Client::new(&pa_remote::Config::new(&a, trust).unwrap())
            .unwrap()
            .setup("Admin", "correct horse battery", None)
            .unwrap();
        let phone = Device::new(&dir, "phone", &a, &p);
        let tv = Device::new(&dir, "tv", &a, &p);
        assert!(phone.odd().is_none() && tv.odd().is_none());
        let wrong = phone
            .movies()
            .into_iter()
            .find(|m| m.title.contains("Odd"))
            .unwrap();
        phone
            .cat
            .fix_match(wrong.id, Some("The Right One"), Some(1984), Some(RIGHT))
            .unwrap();
        assert!(phone.odd().is_some());
        phone.cat.sync_folder_rules().unwrap();
        let ops = phone.cat.pending_ops(100).unwrap();
        let fix = ops
            .iter()
            .find(|op| matches!(op.body, OpBody::FolderRule { .. }))
            .expect("the fix goes to the family");
        let OpBody::FolderRule {
            rule: Some(rule), ..
        } = &fix.body
        else {
            unreachable!()
        };
        assert!(!rule.contains("Odd.Title"), "no file name leaves: {rule}");

        // The TV hears of it and does not wait for the server.
        assert!(tv.cat.apply_remote(fix).unwrap());
        assert_eq!(tv.odd().unwrap().title, "The Right One");
        tv.scan();
        phone.scan();
        assert!(
            tv.odd().is_some() && phone.odd().is_some(),
            "a scan keeps it"
        );
        ops
    })
    .await;

    hub.originate(ops).await;
    let start = Instant::now();
    loop {
        let cat = on_server.clone();
        let movies = blocking(move || cat.movies().unwrap()).await;
        if movies.iter().any(|m| m.tmdb_id == Some(RIGHT)) {
            assert_eq!(movies.len(), 2, "{movies:?}");
            break;
        }
        assert!(start.elapsed() < Duration::from_secs(10), "{movies:?}");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }

    let dir = tmp.path().to_owned();
    blocking(move || {
        let new = Device::new(&dir, "tablet", &address, &pin);
        assert!(new.odd().is_some(), "{:?}", new.movies());
    })
    .await;
    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}
