// SPDX-License-Identifier: MPL-2.0
//! TWI-053: conversations between two paired devices over the real LAN
//! service on loopback: what each had before they met, what is said while
//! they are linked, and a deletion. Every nick and message is invented.

use std::net::{IpAddr, Ipv4Addr};
use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_catalog::Catalog;
use pa_catalog::pa_sync::lan::service::{ServiceConfig, SyncLibrary, SyncService};
use pa_catalog::pa_sync::{Op, OpId};
use pa_discovery::DeviceClass;
use pa_library::twitch_chat::{Forget, Line, Me, WordFilter};
use pa_secrets::MemoryStore;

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
    fn chat_hello(&self) -> Vec<String> {
        self.0.chat_hello().unwrap()
    }
    fn chat_news(&self) -> Vec<String> {
        self.0.chat_news().unwrap()
    }
    fn chat_receive(&self, body: &str) -> Result<Vec<String>, String> {
        self.0.chat_receive(body).map_err(|e| e.to_string())
    }
}

struct Device {
    catalog: Arc<Catalog>,
    service: SyncService,
    _dir: tempfile::TempDir,
}

fn device(name: &str, class: DeviceClass) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let catalog = Arc::new(Catalog::open(dir.path().join("library.db")).unwrap());
    catalog.set_chat_sync(true).unwrap();
    let config = ServiceConfig {
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        mdns: None,
        flush_interval: Duration::from_millis(200),
        ..ServiceConfig::new(dir.path().join("sync"), name, class)
    };
    let service = SyncService::open(
        config,
        Arc::new(MemoryStore::new()),
        Arc::new(Lib(Arc::clone(&catalog))),
    )
    .unwrap();
    Device {
        catalog,
        service,
        _dir: dir,
    }
}

impl Device {
    fn hears(&self, id: &str, ts_ms: i64) {
        let me = Me {
            id: "1001".into(),
            login: "test_me".into(),
        };
        self.catalog.record_chat(me, true).unwrap().line(Line {
            message_id: id.into(),
            channel_id: "2001".into(),
            channel: "test_channel".into(),
            author_id: "3001".into(),
            author: "viewer_one".into(),
            author_name: "Viewer_One".into(),
            ts_ms,
            text: format!("@test_me words {id}"),
            ..Line::default()
        });
    }

    fn ids(&self) -> Vec<String> {
        self.catalog
            .chat_search("words", &WordFilter::default(), 100)
            .unwrap()
            .into_iter()
            .map(|f| f.line.message_id)
            .collect()
    }
}

fn wait(what: &str, mut ok: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ok() {
        assert!(
            start.elapsed() < Duration::from_secs(20),
            "timed out: {what}"
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}

#[test]
fn conversations_meet_over_the_home_network() {
    let pc = device("Desktop", DeviceClass::Desktop);
    let phone = device("Phone", DeviceClass::Mobile);
    let now = i64::try_from(pa_catalog::pa_sync::hlc::system_ms()).unwrap();
    pc.hears("a", now - 400 * 86_400_000);
    phone.hears("b", now - 86_400_000);

    phone
        .service
        .join(&pc.service.invite().unwrap().qr)
        .unwrap();
    wait("desktop running", || pc.service.is_running());
    let (a, b) = (
        pc.service.sync_addr().unwrap(),
        phone.service.sync_addr().unwrap(),
    );
    pc.service
        .peer_up(phone.service.device_id(), DeviceClass::Mobile, b);
    phone
        .service
        .peer_up(pc.service.device_id(), DeviceClass::Desktop, a);
    wait("both have both", || {
        pc.ids() == ["b", "a"] && phone.ids() == ["b", "a"]
    });

    pc.hears("c", now);
    wait("a new line", || phone.ids() == ["c", "b", "a"]);
    phone.catalog.chat_forget(Forget::all(now - 1)).unwrap();
    wait("deleted on both", || {
        pc.ids() == ["c"] && phone.ids() == ["c"]
    });
}
