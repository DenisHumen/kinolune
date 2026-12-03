// SPDX-License-Identifier: MPL-2.0
//! SYNC-019 (ADR-0157 §4–6): servers of one cluster in one process. A
//! fourth server joins from a snapshot; a removed member is left out; a
//! server off for two days catches up; tombstones stay while a member is
//! offline and go once everybody holds them; a member silent for 30 days
//! leaves the barrier and comes back through a snapshot; a cluster of
//! versions N and N-1 converges; the «Кластер» page rows.

use std::collections::BTreeSet;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use pa_library::rusqlite::Connection;
use pa_model::MediaKey;
use pa_sync::cluster::{
    self, Barrier, Compat, MemberInfo, MemberRole, Membership, SILENT_MS, compat,
};
use pa_sync::nodelog::{Entry, Inserted, NodeLog};
use pa_sync::proto::{PROTOCOL_VERSION, Payload, ProtoRange};
use pa_sync::skew::ClusterTime;
use pa_sync::{OpBody, Replica};

const START_MS: u64 = 1_763_000_000_000;
const DAY_MS: u64 = 24 * 60 * 60 * 1000;

struct Net {
    now: Arc<AtomicU64>,
}

impl Net {
    fn new() -> Self {
        Self {
            now: Arc::new(AtomicU64::new(START_MS)),
        }
    }

    fn now(&self) -> u64 {
        self.now.load(Ordering::SeqCst)
    }

    fn advance(&self, ms: u64) {
        self.now.fetch_add(ms, Ordering::SeqCst);
    }

    fn time(&self) -> ClusterTime {
        let now = self.now.clone();
        ClusterTime::with_clock(Arc::new(move || now.load(Ordering::SeqCst)))
    }
}

struct Node {
    id: String,
    proto: ProtoRange,
    time: ClusterTime,
    log: NodeLog,
    rep: Replica,
    conn: Connection,
    members: Membership,
    barrier: Barrier,
    /// Entries stored but not applied (a member too new for this build).
    unapplied: Vec<Entry>,
}

impl Node {
    fn new(net: &Net, id: &str) -> Self {
        let time = net.time();
        Self {
            id: id.into(),
            proto: ProtoRange::LOCAL,
            log: NodeLog::new(id).unwrap(),
            rep: Replica::with_time(id, time.clone()).unwrap(),
            time,
            conn: pa_library::open_in_memory().unwrap(),
            members: Membership::new(),
            barrier: Barrier::new(),
            unapplied: Vec::new(),
        }
    }

    fn now(&self) -> u64 {
        self.time.physical_ms()
    }

    fn write(&mut self, body: OpBody) {
        let now = i64::try_from(self.now()).unwrap();
        let op = self.rep.record(&self.conn, body, now).unwrap();
        self.log
            .append_local(op.op_id, Payload::plain(&op).unwrap());
    }

    /// An op of a kind a newer build writes: nobody here can read it.
    fn write_unknown(&mut self, n: u32) {
        let now = i64::try_from(self.now()).unwrap();
        // Not applied here either: this build cannot read it.
        let mut other = Replica::with_time(&self.id, self.time.clone()).unwrap();
        let conn = pa_library::open_in_memory().unwrap();
        let op = other
            .record(&conn, watched(&format!("tmdb:movie:{n}")), now)
            .unwrap();
        let mut payload = Payload::plain(&op).unwrap();
        payload.body = payload.body.replace("\"watched\"", "\"watched.v9\"");
        assert!(payload.open().is_err());
        self.log.append_local(op.op_id, payload);
    }

    fn applies(&self, origin: &str) -> bool {
        self.members
            .get(origin)
            .is_none_or(|m| compat(self.proto, m.proto) != Compat::UpdateThis)
    }

    fn apply(&mut self, entries: Vec<Entry>) {
        let now = i64::try_from(self.now()).unwrap();
        for e in entries {
            if !self.applies(&e.origin) {
                self.unapplied.push(e);
                continue;
            }
            if let Some(op) = e.open() {
                self.rep.receive(&op, now).unwrap();
            }
        }
    }

    /// Takes the snapshot of `from` (a new member or one back after the
    /// barrier left it out).
    fn reinit(&mut self, from: &Node) {
        let snap = from.log.snapshot();
        // On the wire and back.
        let snap = serde_json::from_str(&serde_json::to_string(&snap).unwrap()).unwrap();
        self.log = NodeLog::from_snapshot(&self.id, &snap).unwrap();
        self.rep = Replica::with_time(&self.id, self.time.clone()).unwrap();
        self.unapplied.clear();
        self.members.merge(&from.members);
        let all: Vec<Entry> = self.log.kept().chain(self.log.gapless()).cloned().collect();
        self.apply(all);
    }

    /// Sends `to` what it lacks.
    fn push(&self, to: &mut Node) {
        let now = to.now();
        let mut ready = Vec::new();
        for e in self.log.missing_for(&to.log.vector()) {
            let hash = e.hash();
            match to.log.insert(e, &hash) {
                Inserted::New { ready: r } => ready.extend(r),
                Inserted::Duplicate => {}
                other => panic!("{} -> {}: {other:?}", self.id, to.id),
            }
        }
        to.apply(ready);
        to.members.merge(&self.members);
        to.barrier.ack(&self.id, &self.log.vector(), now);
    }

    fn compact(&mut self) -> usize {
        let now = self.now();
        let st = self
            .barrier
            .stability(&self.members, &self.id, &self.log.vector(), now);
        let done = self.log.compact(&st.stable, &st.frontier, now);
        let ops: BTreeSet<_> = done.tombstones.iter().map(|(_, id)| *id).collect();
        self.rep.forget(&ops);
        done.tombstones.len()
    }

    /// After an update to a build that follows the member again.
    fn update_to(&mut self, proto: ProtoRange) {
        self.proto = proto;
        let pending = std::mem::take(&mut self.unapplied);
        self.apply(pending);
    }
}

fn info(name: &str) -> MemberInfo {
    MemberInfo {
        role: MemberRole::Server,
        name: name.into(),
        proto: PROTOCOL_VERSION,
        since_ms: START_MS,
    }
}

fn key(k: &str) -> MediaKey {
    k.parse().unwrap()
}

fn watched(k: &str) -> OpBody {
    OpBody::Watched {
        profile: "default".into(),
        key: key(k),
    }
}

fn playlist(id: &str, name: &str) -> OpBody {
    OpBody::PlaylistUpsert {
        profile: "default".into(),
        playlist: id.into(),
        name: name.into(),
        video: true,
    }
}

fn playlist_delete(id: &str) -> OpBody {
    OpBody::PlaylistDelete {
        profile: "default".into(),
        playlist: id.into(),
    }
}

fn pair(nodes: &mut [Node], i: usize, j: usize) -> (&mut Node, &mut Node) {
    assert_ne!(i, j);
    if i < j {
        let (l, r) = nodes.split_at_mut(j);
        (&mut l[i], &mut r[0])
    } else {
        let (l, r) = nodes.split_at_mut(i);
        (&mut r[0], &mut l[j])
    }
}

/// One connection between two members: a revoked or unknown node is
/// refused; a peer too far behind first hands over its own ops, then takes
/// a snapshot.
fn sync(nodes: &mut [Node], i: usize, j: usize) -> bool {
    let (a, b) = pair(nodes, i, j);
    if !a.members.is_member(&b.id) && !b.members.is_member(&a.id) {
        return false;
    }
    if a.members.is_revoked(&b.id) || b.members.is_revoked(&a.id) {
        return false;
    }
    if b.log.needs_snapshot(&a.log.vector()) {
        a.push(b);
        a.reinit(b);
    } else if a.log.needs_snapshot(&b.log.vector()) {
        b.push(a);
        b.reinit(a);
    }
    a.push(b);
    b.push(a);
    let (va, vb) = (a.log.vector(), b.log.vector());
    let now = a.now();
    a.barrier.ack(&b.id, &vb, now);
    b.barrier.ack(&a.id, &va, now);
    true
}

fn round(nodes: &mut [Node], online: &[usize]) {
    for _ in 0..2 {
        for &i in online {
            for &j in online {
                if i < j {
                    sync(nodes, i, j);
                }
            }
        }
    }
}

fn compact_all(nodes: &mut [Node], online: &[usize]) -> usize {
    online.iter().map(|&i| nodes[i].compact()).sum()
}

/// Rounds and compactions until tombstones had their two rounds.
fn settle(nodes: &mut [Node], online: &[usize]) {
    for _ in 0..3 {
        round(nodes, online);
        compact_all(nodes, online);
    }
    round(nodes, online);
}

fn assert_converged(nodes: &[Node], online: &[usize]) {
    let first = &nodes[online[0]];
    for &i in online {
        let n = &nodes[i];
        assert_eq!(n.log.vector(), first.log.vector(), "vector of {}", n.id);
        assert_eq!(n.rep.state(), first.rep.state(), "state of {}", n.id);
        assert_eq!(n.members, first.members, "members of {}", n.id);
        assert_eq!(
            n.log.digest(),
            n.rep.state().digest(),
            "log digest of {} is its state",
            n.id
        );
    }
}

fn cluster(net: &Net, names: &[&str]) -> Vec<Node> {
    let mut members = Membership::new();
    for n in names {
        members.add(n, info(n)).unwrap();
    }
    names
        .iter()
        .map(|n| {
            let mut node = Node::new(net, n);
            node.members = members.clone();
            node
        })
        .collect()
}

fn write_some(nodes: &mut [Node], online: &[usize], tag: u32) {
    for &i in online {
        let k = format!("tmdb:movie:{}", tag * 100 + u32::try_from(i).unwrap());
        nodes[i].write(watched(&k));
        nodes[i].write(OpBody::ProgressUpsert {
            profile: "default".into(),
            key: key(&k),
            kind: pa_model::MediaKind::Movie,
            position_ms: u64::from(tag) * 1000,
            duration_ms: None,
        });
    }
}

#[test]
fn fourth_server_joins_from_a_snapshot() {
    let net = Net::new();
    let mut nodes = cluster(&net, &["srv-a", "srv-b", "srv-c"]);
    let all = [0, 1, 2];
    for tag in 1..=5 {
        write_some(&mut nodes, &all, tag);
        net.advance(1_000);
        round(&mut nodes, &all);
    }
    nodes[0].write(playlist("p1", "Кино"));
    round(&mut nodes, &all);
    compact_all(&mut nodes, &all);
    assert!(
        nodes[0].log.base("srv-a") > 0,
        "a stable prefix was compacted"
    );
    let total = nodes[0].log.vector().0.values().sum::<u64>();

    // srv-a adds the fourth server; it has nothing yet.
    let d_info = MemberInfo {
        since_ms: net.now(),
        ..info("srv-d")
    };
    nodes[0].members.add("srv-d", d_info).unwrap();
    let mut d = Node::new(&net, "srv-d");
    d.members = nodes[0].members.clone();
    nodes.push(d);
    assert!(nodes[0].log.needs_snapshot(&nodes[3].log.vector()));
    assert!(sync(&mut nodes, 0, 3));
    assert!(
        (nodes[3].log.len() as u64) < total,
        "the new node took the snapshot, not the whole log"
    );
    let all = [0, 1, 2, 3];
    write_some(&mut nodes, &all, 9);
    settle(&mut nodes, &all);
    assert_converged(&nodes, &all);
    assert!(nodes[3].rep.state().playlist("default", "p1").is_some());
}

#[test]
fn removed_member_is_left_out_and_revoked_is_refused() {
    let net = Net::new();
    let mut nodes = cluster(&net, &["srv-a", "srv-b", "srv-c"]);
    let all = [0, 1, 2];
    write_some(&mut nodes, &all, 1);
    round(&mut nodes, &all);
    // srv-c is switched off and removed from the cluster on srv-a.
    let rm = nodes[0].members.remove("srv-c").unwrap();
    nodes[0].members.revoke("srv-c").unwrap();
    nodes[0].barrier.forget("srv-c");
    assert!(nodes[1].members.apply(&rm).unwrap());
    write_some(&mut nodes, &[0, 1], 2);
    round(&mut nodes, &[0, 1]);
    let st = nodes[0].barrier.stability(
        &nodes[0].members,
        "srv-a",
        &nodes[0].log.vector(),
        net.now(),
    );
    assert!(st.waiting_on.is_empty(), "{:?}", st.waiting_on);
    assert_eq!(st.stable, nodes[0].log.vector());
    // A revoked node is never accepted again, even if it adds itself back.
    nodes[2].members.add("srv-c", info("srv-c")).unwrap();
    assert!(!sync(&mut nodes, 0, 2));
    assert!(!nodes[0].members.is_member("srv-c"));
    assert_converged(&nodes, &[0, 1]);
}

#[test]
fn server_off_for_two_days_catches_up_and_holds_tombstones() {
    let net = Net::new();
    let mut nodes = cluster(&net, &["srv-a", "srv-b", "srv-c"]);
    let all = [0, 1, 2];
    nodes[0].write(playlist("p1", "Вечер"));
    write_some(&mut nodes, &all, 1);
    settle(&mut nodes, &all);

    // srv-c goes off for two days; the playlist is deleted meanwhile.
    let up = [0, 1];
    for day in 0..2 {
        net.advance(DAY_MS);
        write_some(&mut nodes, &up, 10 + day);
        round(&mut nodes, &up);
    }
    nodes[1].write(playlist_delete("p1"));
    nodes[2].write(watched("tmdb:movie:777"));
    settle(&mut nodes, &up);
    for n in &nodes[..2] {
        assert!(n.rep.state().playlist("default", "p1").is_none());
        assert!(
            n.rep
                .state()
                .playlists
                .contains_key(&("default".to_owned(), "p1".to_owned())),
            "{}: the tombstone stays while srv-c is off",
            n.id
        );
        let st = n
            .barrier
            .stability(&n.members, &n.id, &n.log.vector(), net.now());
        assert_eq!(st.waiting_on, ["srv-c"]);
    }

    // Back: it catches up from the logs, no snapshot needed.
    net.advance(60_000);
    assert!(!nodes[0].log.needs_snapshot(&nodes[2].log.vector()));
    settle(&mut nodes, &all);
    assert_converged(&nodes, &all);
    assert!(
        nodes[0]
            .rep
            .state()
            .is_watched("default", &key("tmdb:movie:777"))
    );
    for n in &nodes {
        assert!(
            !n.rep
                .state()
                .playlists
                .contains_key(&("default".to_owned(), "p1".to_owned())),
            "{}: the tombstone went once everybody held it",
            n.id
        );
    }
}

#[test]
fn member_silent_for_thirty_days_leaves_the_barrier_and_returns_by_snapshot() {
    let net = Net::new();
    let mut nodes = cluster(&net, &["srv-a", "srv-b", "srv-c"]);
    let all = [0, 1, 2];
    nodes[0].write(playlist("p1", "Отпуск"));
    write_some(&mut nodes, &all, 1);
    settle(&mut nodes, &all);

    let up = [0, 1];
    nodes[2].write(watched("tmdb:movie:31")); // written offline
    nodes[1].write(playlist_delete("p1"));
    net.advance(SILENT_MS + DAY_MS);
    write_some(&mut nodes, &up, 2);
    settle(&mut nodes, &up);
    let st = nodes[0].barrier.stability(
        &nodes[0].members,
        "srv-a",
        &nodes[0].log.vector(),
        net.now(),
    );
    assert!(st.waiting_on.is_empty());
    assert_eq!(st.silent.len(), 1);
    assert_eq!(st.silent[0].0, "srv-c");
    let rows = cluster::rows(
        &nodes[0].members,
        &nodes[0].barrier,
        "srv-a",
        &nodes[0].log.vector(),
        &nodes[0].time.status(),
        net.now(),
    );
    let c = rows.iter().find(|r| r.node == "srv-c").unwrap();
    assert!(c.silent_since_ms.is_some() && !c.reachable && c.lag_ops > 0);
    // Without srv-c the tombstone went.
    assert!(
        !nodes[0]
            .rep
            .state()
            .playlists
            .contains_key(&("default".to_owned(), "p1".to_owned()))
    );

    // srv-c is back: its offline op reaches the others, then it takes a
    // snapshot and is counted again.
    assert!(nodes[0].log.needs_snapshot(&nodes[2].log.vector()));
    settle(&mut nodes, &all);
    assert_converged(&nodes, &all);
    assert!(
        nodes[1]
            .rep
            .state()
            .is_watched("default", &key("tmdb:movie:31"))
    );
    assert!(nodes[2].rep.state().playlist("default", "p1").is_none());
    let st = nodes[0].barrier.stability(
        &nodes[0].members,
        "srv-a",
        &nodes[0].log.vector(),
        net.now(),
    );
    assert!(st.silent.is_empty());
}

#[test]
fn mixed_versions_converge_and_unknown_ops_pass_unchanged() {
    let net = Net::new();
    let mut nodes = cluster(&net, &["srv-a", "srv-b", "srv-c"]);
    // srv-a runs a newer build (N+1); its new kind of op is unreadable for
    // srv-b and srv-c (N), which still store and pass it on.
    let newer = PROTOCOL_VERSION + 1;
    for n in &mut nodes {
        let mut m = n.members.get("srv-a").unwrap().clone();
        m.proto = newer;
        n.members.add("srv-a", m).unwrap();
    }
    nodes[0].proto = ProtoRange::for_version(newer);
    assert_eq!(compat(ProtoRange::LOCAL, newer), Compat::Apply);
    nodes[0].write_unknown(42);
    nodes[0].write(watched("tmdb:movie:43"));
    write_some(&mut nodes, &[1, 2], 1);
    // srv-a and srv-c never meet: srv-b relays.
    for _ in 0..2 {
        sync(&mut nodes, 0, 1);
        sync(&mut nodes, 1, 2);
    }
    let a_entries: Vec<_> = nodes[0].log.range(&pa_sync::nodelog::Range {
        origin: "srv-a".into(),
        from: 1,
        to: 2,
    });
    let c_entries = nodes[2].log.range(&pa_sync::nodelog::Range {
        origin: "srv-a".into(),
        from: 1,
        to: 2,
    });
    assert_eq!(a_entries, c_entries, "passed on unchanged");
    assert!(c_entries[0].open().is_none());
    assert!(
        nodes[2]
            .rep
            .state()
            .is_watched("default", &key("tmdb:movie:43"))
    );
    assert_eq!(nodes[0].log.vector(), nodes[2].log.vector());
    assert_eq!(nodes[0].rep.state(), nodes[2].rep.state());
    // The unreadable op survives compaction and is in the snapshot.
    for n in &mut nodes {
        let st = n
            .barrier
            .stability(&n.members, &n.id, &n.log.vector(), net.now());
        let _ = n.log.compact(&st.stable, &st.frontier, net.now());
    }
    let snap = nodes[1].log.snapshot();
    let restored = NodeLog::from_snapshot("srv-x", &snap).unwrap();
    assert!(
        restored
            .kept()
            .chain(restored.gapless())
            .any(|e| e.open().is_none())
    );
}

#[test]
fn a_build_too_old_stores_without_applying_until_updated() {
    let net = Net::new();
    let mut nodes = cluster(&net, &["srv-a", "srv-b"]);
    // srv-a speaks two versions ahead of srv-b's build.
    let far = PROTOCOL_VERSION + 2;
    for n in &mut nodes {
        let mut m = n.members.get("srv-a").unwrap().clone();
        m.proto = far;
        n.members.add("srv-a", m).unwrap();
    }
    nodes[0].proto = ProtoRange::for_version(far);
    assert_eq!(compat(nodes[1].proto, far), Compat::UpdateThis);
    nodes[0].write(watched("tmdb:movie:1"));
    nodes[1].write(watched("tmdb:movie:2"));
    sync(&mut nodes, 0, 1);
    assert_eq!(nodes[0].log.vector(), nodes[1].log.vector());
    assert!(
        !nodes[1]
            .rep
            .state()
            .is_watched("default", &key("tmdb:movie:1"))
    );
    assert_eq!(nodes[1].unapplied.len(), 1);
    let rows = cluster::rows(
        &nodes[1].members,
        &nodes[1].barrier,
        "srv-b",
        &nodes[1].log.vector(),
        &nodes[1].time.status(),
        net.now(),
    );
    assert_eq!(rows[0].compat, Compat::UpdateThis);
    assert!(rows[0].reachable);
    assert_eq!(rows[0].lag_ops, 0);
    // «Обновите сервер» done: what was stored is applied.
    nodes[1].update_to(ProtoRange::for_version(far));
    assert!(
        nodes[1]
            .rep
            .state()
            .is_watched("default", &key("tmdb:movie:1"))
    );
    assert_eq!(nodes[0].rep.state(), nodes[1].rep.state());
}

#[test]
fn a_damaged_snapshot_is_refused() {
    let net = Net::new();
    let mut nodes = cluster(&net, &["srv-a", "srv-b"]);
    let all = [0, 1];
    nodes[0].write(playlist("p1", "Список"));
    write_some(&mut nodes, &all, 1);
    settle(&mut nodes, &all);
    let mut snap = nodes[0].log.snapshot();
    assert!(!snap.kept.is_empty());
    NodeLog::from_snapshot("srv-x", &snap).unwrap();
    snap.kept[0].payload.body = snap.kept[0].payload.body.replace("default", "defaulT");
    assert!(NodeLog::from_snapshot("srv-x", &snap).is_err());
}
