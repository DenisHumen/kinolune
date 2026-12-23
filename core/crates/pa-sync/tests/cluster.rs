// SPDX-License-Identifier: MPL-2.0
//! SYNC-019 (ADR-0157 §4–6): servers of one cluster in one process. A
//! fourth server joins from the base; a removed member is left out; a
//! server off for two days catches up; tombstones stay while a member is
//! offline and go once everybody holds them; a member silent for 30 days
//! leaves the barrier and comes back through the base; a cluster of
//! versions N and N-1 converges; the «Кластер» page rows.

use std::collections::BTreeSet;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use pa_library::rusqlite::Connection;
use pa_model::MediaKey;
use pa_sync::cluster::{
    self, Ack, Barrier, ClusterFrame, Compat, MemberInfo, MemberRole, Membership, SILENT_MS, compat,
};
use pa_sync::nodelog::{Adoption, BasePacer, Entry, Inserted, NodeLog, VersionVector};
use pa_sync::proto::{Message, PROTOCOL_VERSION, Payload, ProtoRange, decode, encode};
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

    /// Sends `to` what it lacks, over the wire format: the log, and the
    /// base before it when `to` lacks compacted entries.
    fn push(&self, to: &mut Node) {
        let now = to.now();
        let mut adoption = Adoption::default();
        for msg in self
            .log
            .catch_up(&to.log.vector(), &mut BasePacer::default())
        {
            match decode(&encode(&msg).unwrap()).unwrap() {
                Message::Base(b) => {
                    if adoption.frame(&b) {
                        let gone = to.log.adopt(&std::mem::take(&mut adoption)).unwrap();
                        to.rep
                            .forget(&gone.cleared.iter().map(|op| op.op_id).collect());
                    }
                }
                Message::Op(f) if adoption.takes(&f) => {
                    to.apply(vec![Entry::from_frame(&f).unwrap().0]);
                }
                Message::Op(f) => match to.log.insert_frame(&f).unwrap() {
                    Inserted::New { ready } => to.apply(ready),
                    Inserted::Duplicate => {}
                    other => panic!("{} -> {}: {other:?}", self.id, to.id),
                },
                other => panic!("{other:?}"),
            }
        }
        to.members.merge(&self.members);
        to.barrier.ack(&self.id, &self.log.vector(), now);
    }

    fn compact(&mut self) -> usize {
        let now = self.now();
        let st = self
            .barrier
            .stability(&self.members, &self.id, &self.log.vector(), now);
        let done = self.log.compact(&st.stable, &st.frontier, now, u64::MAX);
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
/// refused; a peer too far behind takes the base of the other.
fn sync(nodes: &mut [Node], i: usize, j: usize) -> bool {
    let (a, b) = pair(nodes, i, j);
    if !a.members.is_member(&b.id) && !b.members.is_member(&a.id) {
        return false;
    }
    if a.members.is_revoked(&b.id) || b.members.is_revoked(&a.id) {
        return false;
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
fn fourth_server_joins_from_the_base() {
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
    assert!(nodes[0].log.needs_base(&nodes[3].log.vector()));
    assert!(sync(&mut nodes, 0, 3));
    assert!(
        (nodes[3].log.len() as u64) < total,
        "the new node took the base, not the whole log"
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

    // Back: it catches up from the logs, no base needed.
    net.advance(60_000);
    assert!(!nodes[0].log.needs_base(&nodes[2].log.vector()));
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
fn member_silent_for_thirty_days_leaves_the_barrier_and_returns_by_the_base() {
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

    // srv-c is back: its offline op reaches the others, then it takes
    // the base and is counted again.
    assert!(nodes[0].log.needs_base(&nodes[2].log.vector()));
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
    // The unreadable op survives compaction and is in the base.
    for n in &mut nodes {
        let st = n
            .barrier
            .stability(&n.members, &n.id, &n.log.vector(), net.now());
        let _ = n.log.compact(&st.stable, &st.frontier, net.now(), u64::MAX);
    }
    let (restored, _) = NodeLog::restore_compacted("srv-x", nodes[1].log.stored()).unwrap();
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

/// A phone starts every run with empty logs: the compacted hub sends it
/// what won, the ops go in by the usual path and nothing stays a hole. Its
/// own unsent ops survive.
#[test]
fn an_empty_node_with_its_own_ops_goes_on_from_the_base() {
    let net = Net::new();
    let mut nodes = cluster(&net, &["srv-a", "phone"]);
    for n in 0..5 {
        nodes[0].write(playlist("p1", &format!("Имя {n}")));
    }
    nodes[0].write(watched("tmdb:movie:1"));
    let mut a = nodes.remove(0);
    let mut phone = nodes.remove(0);
    let mine = a.log.vector();
    let done = a.log.compact(&mine, &mine, net.now(), u64::MAX);
    assert_eq!(done.folded, 6);
    assert_eq!(done.gone.len(), 4, "the older names of the playlist");
    a.write(watched("tmdb:movie:2"));
    phone.write(watched("tmdb:movie:3"));

    a.push(&mut phone);
    assert!(phone.log.gaps().is_empty());
    assert_eq!(phone.log.contiguous("srv-a"), 7);
    phone.push(&mut a);
    assert_eq!(a.log.vector(), phone.log.vector());
    assert_eq!(a.log.digest(), phone.log.digest());
    assert_eq!(a.rep.state(), phone.rep.state());
    // The phone can serve another one from where it stands.
    let mut tv = Node::new(&net, "tv");
    phone.push(&mut tv);
    assert_eq!(tv.rep.state(), a.rep.state());
    assert_eq!(tv.log.vector(), a.log.vector());
}

/// A damaged entry of the base: the base is not taken, nothing is marked
/// as held, the next exchange brings it.
#[test]
fn a_damaged_base_is_not_taken() {
    let net = Net::new();
    let mut a = Node::new(&net, "srv-a");
    a.write(watched("tmdb:movie:1"));
    a.write(watched("tmdb:movie:2"));
    let mine = a.log.vector();
    a.log.compact(&mine, &mine, net.now(), u64::MAX);
    let mut b = Node::new(&net, "srv-b");
    let mut adoption = Adoption::default();
    for (i, msg) in a
        .log
        .catch_up(&b.log.vector(), &mut BasePacer::default())
        .into_iter()
        .enumerate()
    {
        match msg {
            Message::Base(f) => {
                if adoption.frame(&f) {
                    assert!(b.log.adopt(&adoption).is_none());
                }
            }
            Message::Op(mut f) => {
                if i == 1 {
                    f.payload.body.push(' ');
                    assert!(!adoption.takes(&f));
                } else {
                    assert!(adoption.takes(&f));
                }
            }
            other => panic!("{other:?}"),
        }
    }
    assert_eq!(b.log.contiguous("srv-a"), 0);
    a.push(&mut b);
    assert_eq!(b.log.vector(), a.log.vector());
}

/// A phone that is off keeps a deletion in the logs, however long.
#[test]
fn tombstones_wait_for_every_device() {
    let net = Net::new();
    let mut a = Node::new(&net, "srv-a");
    a.write(playlist("p1", "Отпуск"));
    a.write(playlist_delete("p1"));
    let mine = a.log.vector();
    let phone_seen = net.now();
    for _ in 0..3 {
        net.advance(40 * DAY_MS);
        let done = a.log.compact(&mine, &mine, net.now(), phone_seen);
        assert!(done.tombstones.is_empty());
    }
    // Restarted, it still knows what the tombstone waits for.
    let (mut log, refused) = NodeLog::restore_compacted("srv-a", a.log.stored()).unwrap();
    assert_eq!(refused, 0);
    assert_eq!(log.vector(), mine);
    assert_eq!(log.digest(), a.log.digest());
    let done = log.compact(&mine, &mine, net.now(), net.now());
    assert_eq!(done.tombstones.len(), 1);
    assert_eq!(done.gone.len(), 1);
    assert_eq!(log.kept().count(), 0);
}

/// What one member heard from another counts; a stamp from the future does
/// not, and a member that never said when its devices synced holds every
/// tombstone.
#[test]
fn acknowledgements_are_passed_on() {
    let net = Net::new();
    let nodes = cluster(&net, &["srv-a", "srv-b", "srv-c"]);
    let members = &nodes[0].members;
    let mut vv = VersionVector::default();
    vv.raise("srv-a", 4);
    let now = net.now();
    let mut barrier = Barrier::new();
    let ack = Ack {
        vv: vv.clone(),
        seen_ms: Some(now + 999_999),
        devices_ms: Some(now - 5),
    };
    let frame = ClusterFrame::new("srv-c", ack, Some(members.clone()));
    let text = serde_json::to_string(&frame).unwrap();
    assert!(matches!(decode(&text), Ok(Message::Unknown)));
    let frame = ClusterFrame::parse(&text).unwrap();
    assert_eq!(frame.members.as_ref(), Some(members));
    barrier.merge(&frame.node, &frame.ack, now);
    assert_eq!(barrier.get("srv-c").unwrap().seen_ms, Some(now));
    assert_eq!(barrier.devices_ms(members, "srv-a", now, now), 0);
    barrier.merge(
        "srv-b",
        &Ack {
            vv,
            seen_ms: Some(now),
            devices_ms: Some(now - 9),
        },
        now,
    );
    assert_eq!(barrier.devices_ms(members, "srv-a", now, now), now - 9);
    let st = barrier.stability(members, "srv-a", &frame.ack.vv, now);
    assert_eq!(st.stable, frame.ack.vv);
    assert!(ClusterFrame::parse(r#"{"t":"family.accounts"}"#).is_none());
}
