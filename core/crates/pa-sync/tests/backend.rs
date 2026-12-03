// SPDX-License-Identifier: MPL-2.0
//! SUB-004 done-when: one scenario, three devices, run over every
//! [`SyncBackend`] — the shared folder (SYNC-007), the LAN (SYNC-006,
//! feature `lan`) and the in-memory reference — ends in the same state on
//! every device and the same state for every backend. Also: the Kinolune+
//! cloud slot moves nothing without `Entitlements` and stops when the
//! entitlement goes; offline memory devices catch up.

#[path = "support/family.rs"]
mod family;

use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_library::rusqlite::Connection;
use pa_model::{MediaKey, MediaKind};
use pa_pairing::opsig::OpSigner;
use pa_pairing::{DeviceIdentity, DeviceKind, Family};
use pa_runtime::{EntitlementService, Entitlements, Feature, LocalFree};
use pa_sync::backend::{
    BackendError, BackendKind, CloudBackend, Cursors, FolderBackend, Health, MemoryHub,
    SyncBackend, codes,
};
use pa_sync::folder::Folder;
use pa_sync::skew::ClusterTime;
use pa_sync::{Op, OpBody, Replica, SyncState};
use pa_vfs::LocalFs;

const T: u64 = 1_763_000_000_000;
const IDS: [&str; 3] = ["a", "b", "c"];

fn key(n: u64) -> MediaKey {
    format!("tmdb:movie:{}", 600 + n).parse().unwrap()
}

fn outbox_db() -> Connection {
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch(include_str!(
        "../../pa-library/migrations/202611141200_SYNC-001_sync_outbox.sql"
    ))
    .unwrap();
    conn
}

/// The ops of one phase: `(device, body, physical ms)`. Devices write the
/// same titles, so the merge has conflicts to settle.
fn script(phase: u64) -> Vec<(usize, OpBody, u64)> {
    let base = T + phase * 60_000;
    let mut out = Vec::new();
    for step in 0..12u64 {
        let device = usize::try_from(step % 3).unwrap();
        let body = match step % 4 {
            0 | 1 => OpBody::ProgressUpsert {
                profile: "default".into(),
                key: key(step % 5),
                kind: MediaKind::Movie,
                position_ms: (phase + 1) * 1000 + step,
                duration_ms: Some(10_000),
            },
            2 => OpBody::Watched {
                profile: "default".into(),
                key: key(step % 3),
            },
            _ => OpBody::Favorite {
                profile: "default".into(),
                target: format!("tmdb:tv:{}", step % 2),
                favorite: step % 8 == 3,
            },
        };
        out.push((device, body, base + step * 7));
    }
    out
}

/// One device: its replica on its own clock (so the stamps depend only on
/// the script), its outbox, what it has not sent yet and its path.
struct Node<'a> {
    id: &'static str,
    replica: Replica,
    conn: Connection,
    unsent: Vec<Op>,
    cursors: Cursors,
    backend: Box<dyn SyncBackend + 'a>,
}

impl<'a> Node<'a> {
    fn new(id: &'static str, backend: Box<dyn SyncBackend + 'a>) -> Self {
        let time = ClusterTime::with_clock(Arc::new(|| T));
        Self {
            id,
            replica: Replica::with_time(id, time).unwrap(),
            conn: outbox_db(),
            unsent: Vec::new(),
            cursors: Cursors::new(),
            backend,
        }
    }

    fn record(&mut self, body: OpBody, now: u64) {
        let op = self
            .replica
            .record(&self.conn, body, i64::try_from(now).unwrap())
            .unwrap();
        self.unsent.push(op);
    }

    /// One round over the common interface only.
    fn round(&mut self, now: u64) {
        let sent = self.backend.send(self.id, &self.unsent, now).unwrap();
        assert_eq!(sent.ops, self.unsent.len());
        if !sent.held {
            self.unsent.clear();
        }
        let replica = &mut self.replica;
        let received = self
            .backend
            .receive(self.id, &mut self.cursors, now, &mut |op| {
                replica
                    .receive(op, i64::try_from(now).unwrap())
                    .map_err(|e| e.to_string())
            })
            .unwrap();
        assert_eq!(received.skipped, 0, "{} skipped ops", self.id);
    }
}

/// Titles with a position in the script.
fn titles() -> usize {
    let keys: std::collections::BTreeSet<String> = (0..2)
        .flat_map(script)
        .filter_map(|(_, body, _)| match body {
            OpBody::ProgressUpsert { key, .. } => Some(key.to_string()),
            _ => None,
        })
        .collect();
    keys.len()
}

fn converged(nodes: &[Node<'_>], titles: usize) -> bool {
    let first = nodes[0].replica.state();
    first.progress.len() == titles
        && nodes
            .iter()
            .all(|n| n.replica.state() == first && n.unsent.is_empty())
}

/// Runs the two phases (all offline, then sync; once more after that) and
/// returns the state every device ended with.
async fn run(mut nodes: Vec<Node<'_>>) -> SyncState {
    let kind = nodes[0].backend.kind();
    for phase in 0..2 {
        for (device, body, now) in script(phase) {
            nodes[device].record(body, now);
        }
        let now = T + phase * 60_000 + 30_000;
        let deadline = Instant::now() + Duration::from_secs(20);
        loop {
            for node in &mut nodes {
                node.round(now);
            }
            if converged(&nodes, titles()) {
                break;
            }
            assert!(
                Instant::now() < deadline,
                "{} did not converge in phase {phase}",
                kind.as_str()
            );
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }
    for node in &nodes {
        let status = node.backend.status();
        assert_eq!(status.kind, Some(kind));
        assert!(
            matches!(status.health, Health::Online | Health::Idle),
            "{status:?}"
        );
        assert_eq!(status.error, None);
    }
    nodes[0].replica.state().clone()
}

/// What a state holds, without the op ids (random UUIDv7, so they differ
/// between runs): every register's value and its HLC.
fn values(s: &SyncState) -> Vec<String> {
    let mut out = Vec::new();
    for (k, r) in &s.progress {
        out.push(format!("progress {k:?} {:?} {:?}", r.value, r.stamp.0));
    }
    for (k, r) in &s.watched {
        out.push(format!("watched {k:?} {:?} {:?}", r.value, r.stamp.0));
    }
    for (k, r) in &s.favorites {
        out.push(format!("favorite {k:?} {:?} {:?}", r.value, r.stamp.0));
    }
    out
}

/// A family of the three devices, one [`Family`] per device.
fn families() -> Vec<Family> {
    let mut identities: Vec<DeviceIdentity> = IDS
        .iter()
        .map(|id| DeviceIdentity::generate(*id).unwrap())
        .collect();
    let founder = identities.remove(0);
    let mut first = Family::found(founder, IDS[0], DeviceKind::Desktop, 1).unwrap();
    for (n, identity) in identities.iter().enumerate() {
        let id = identity.device_id().to_owned();
        first
            .admit(&id, &id, DeviceKind::Tv, identity.public(), 2 + n as u64)
            .unwrap();
    }
    let (roster, key) = (first.roster().clone(), first.key().clone());
    let mut out = vec![first];
    for identity in identities {
        out.push(Family::new(identity, roster.clone(), key.clone()).unwrap());
    }
    out
}

async fn over_memory() -> SyncState {
    let hub = MemoryHub::new();
    run(IDS
        .iter()
        .map(|id| Node::new(id, Box::new(hub.backend())))
        .collect())
    .await
}

async fn over_folder() -> SyncState {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let keys: Vec<family::Keys> = families()
        .iter()
        .map(|f| family::Keys(OpSigner::new(f)))
        .collect();
    let nodes = IDS
        .iter()
        .zip(&keys)
        .map(|(id, k)| {
            let backend = FolderBackend::new(Folder::with_trust(&vfs, k), 0);
            Node::new(id, Box::new(backend))
        })
        .collect();
    run(nodes).await
}

#[cfg(feature = "lan")]
async fn over_lan() -> SyncState {
    use pa_discovery::DeviceClass;
    use pa_sync::lan::LanConfig;
    use pa_sync::lan::backend::LanBackend;

    let classes = [DeviceClass::Desktop, DeviceClass::Tv, DeviceClass::Mobile];
    let mut lans = Vec::new();
    for (family, class) in families().into_iter().zip(classes) {
        let config = LanConfig {
            bind: std::net::SocketAddr::from(([127, 0, 0, 1], 0)),
            ..LanConfig::new(class)
        };
        lans.push(LanBackend::start(config, family).await.unwrap());
    }
    for (i, a) in lans.iter().enumerate() {
        for (j, b) in lans.iter().enumerate() {
            if i != j {
                a.node().peer_up(IDS[j], classes[j], b.node().local_addr());
            }
        }
    }
    run(IDS
        .iter()
        .zip(lans)
        .map(|(id, lan)| Node::new(id, Box::new(lan)))
        .collect())
    .await
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn memory_converges_with_the_folder_and_the_lan() {
    let memory = over_memory().await;
    let folder = over_folder().await;
    assert!(!memory.progress.is_empty());
    assert_eq!(
        values(&memory),
        values(&folder),
        "memory and folder ended differently"
    );
    #[cfg(feature = "lan")]
    {
        let lan = over_lan().await;
        assert_eq!(
            values(&memory),
            values(&lan),
            "memory and LAN ended differently"
        );
    }
}

#[test]
fn an_offline_memory_device_catches_up() {
    let hub = MemoryHub::new();
    let mut nodes: Vec<Node<'_>> = IDS
        .iter()
        .map(|id| Node::new(id, Box::new(hub.backend())))
        .collect();
    for (device, body, now) in script(0) {
        nodes[device].record(body, now);
    }
    nodes[0].round(T + 1);
    nodes[1].round(T + 1);
    // `c` is away: its round fails and keeps its ops.
    let mut away = hub.backend();
    away.set_online(false);
    let err = away.send("c", &nodes[2].unsent, T + 1).unwrap_err();
    assert_eq!(err.code(), codes::UNAVAILABLE);
    assert_eq!(away.status().health, Health::Failed);
    assert_eq!(hub.len("c"), 0);
    for _ in 0..2 {
        for node in &mut nodes {
            node.round(T + 2);
        }
    }
    assert!(converged(&nodes, titles()));
}

/// Entitlements that allow only the cloud.
struct CloudOnly;

impl Entitlements for CloudOnly {
    fn allows(&self, feature: Feature) -> bool {
        feature == Feature::CloudSync
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_cloud_slot_follows_entitlements() {
    let service = Arc::new(EntitlementService::local_free());
    let hub = MemoryHub::new();
    let cloud = |id: &'static str| {
        Node::new(
            id,
            Box::new(CloudBackend::new(hub.backend(), service.clone())),
        )
    };

    // Without Kinolune+ (LocalFree): nothing reaches the transport.
    let mut a = cloud("a");
    assert_eq!(a.backend.kind(), BackendKind::Cloud);
    a.record(script(0).remove(0).1, T);
    let err = a.backend.send("a", &a.unsent, T).unwrap_err();
    assert!(matches!(err, BackendError::NotEntitled));
    assert_eq!(err.code(), codes::NOT_ENTITLED);
    assert!(
        a.backend
            .receive("a", &mut Cursors::new(), T, &mut |_| Ok(true))
            .is_err()
    );
    assert_eq!(a.backend.status().health, Health::NotEntitled);
    assert!(hub.is_empty());

    // With it: the same scenario converges like the free paths.
    service.replace(Arc::new(CloudOnly));
    let state = run(IDS.iter().map(|id| cloud(id)).collect()).await;
    assert_eq!(values(&state), values(&over_memory().await));

    // The subscription ends: the cloud stops at once.
    service.replace(Arc::new(LocalFree));
    let mut b = cloud("b");
    b.record(script(1).remove(0).1, T + 90_000);
    let before = hub.len("b");
    assert!(b.backend.send("b", &b.unsent, T + 90_000).is_err());
    assert_eq!(hub.len("b"), before);
}

#[test]
fn a_folder_without_the_family_holds_the_ops() {
    let dir = tempfile::tempdir().unwrap();
    let vfs = LocalFs::new(dir.path()).unwrap();
    let mut node = Node::new("a", Box::new(FolderBackend::new(Folder::new(&vfs), 0)));
    for (device, body, now) in script(0) {
        if device == 0 {
            node.record(body, now);
        }
    }
    let sent = node.backend.send("a", &node.unsent, T).unwrap();
    assert!(sent.held);
    let status = node.backend.status();
    assert_eq!(status.health, Health::Unpaired);
    assert_eq!(status.error, Some(codes::UNPAIRED));
}
