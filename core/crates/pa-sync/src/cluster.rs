// SPDX-License-Identifier: MPL-2.0
//! Servers in one cluster (SYNC-019, ADR-0157 §4–6).
//!
//! - [`Membership`]: the member list is ordinary cluster data, an add-wins
//!   OR-Set: two servers that add and remove members at the same time end
//!   with the same list, whatever order the changes arrive in. A revoked
//!   node stays out for good. The list is sent as [`MemberOp`]s or merged
//!   as a whole ([`Membership::merge`]); the transport signs it with the
//!   family keys (SYNC-005), as it does the roster.
//! - [`Membership::peers`]: up to [`MESH_LIMIT`] servers each links to
//!   every other one; a larger cluster keeps a ring plus [`FANOUT`] − 1
//!   links chosen by hash, and the version vectors keep delivery complete.
//! - [`Barrier`]: which prefix of each log every member holds (causal
//!   stability). Only that prefix may be compacted and only its tombstones
//!   dropped ([`crate::nodelog::NodeLog::compact`]). A member silent for
//!   longer than [`SILENT_MS`] leaves the barrier by itself; back again,
//!   it goes on from the base ([`crate::nodelog::NodeLog::needs_base`]).
//! - [`compat`]: a member whose protocol is too far from this build's
//!   keeps receiving and storing ops (the logs carry unknown payloads
//!   unchanged) but does not apply them: «обновите сервер».
//! - [`rows`]: what the admin's «Кластер» page shows per member
//!   (SRV-014): reachability, lag in ops, clock offset, «не отвечает с …».
//!
//! A new member takes the base ([`crate::nodelog::BaseFrame`]) and the membership
//! from any member, then catches up through the logs as usual. A client
//! keeps its own vector, so it can switch servers without losing ops.
//!
//! Sans-IO: the server and the LAN service feed it what they see.

use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};

use crate::Error;
use crate::hlc::is_valid_device_id;
use crate::nodelog::VersionVector;
use crate::op::OpId;
use crate::proto::{ProtoRange, negotiate};
use crate::skew::ClockStatus;

/// `t` of [`ClusterFrame`].
pub const FRAME_CLUSTER: &str = "family.cluster";

/// `family.cluster`: what a server says about one member, itself or
/// another it heard from. Only servers that proved the family key send and
/// get it; devices never do. Passing on what was heard keeps the barrier
/// right when two members have no link with each other.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ClusterFrame {
    /// [`FRAME_CLUSTER`].
    pub t: String,
    pub node: String,
    #[serde(flatten)]
    pub ack: Ack,
    /// The member list as the sender knows it (with its own entry only).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub members: Option<Membership>,
}

impl ClusterFrame {
    /// The frame about `node`.
    pub fn new(node: &str, ack: Ack, members: Option<Membership>) -> Self {
        Self {
            t: FRAME_CLUSTER.to_owned(),
            node: node.to_owned(),
            ack,
            members,
        }
    }

    /// Parses and checks `text` if it is a cluster frame.
    pub fn parse(text: &str) -> Option<Self> {
        let frame = serde_json::from_str::<Self>(text).ok()?;
        let ok = frame.t == FRAME_CLUSTER
            && is_valid_device_id(&frame.node)
            && frame.ack.vv.validate().is_ok()
            && frame.members.iter().all(|m| m.validate().is_ok());
        ok.then_some(frame)
    }
}

/// A member silent this long leaves the barrier by itself (ADR-0157 §6:
/// 30 days).
pub const SILENT_MS: u64 = 30 * 24 * 60 * 60 * 1000;
/// A member not heard from this long shows as unreachable: three missed
/// checks of 30 s (ADR-0157 §8).
pub const REACHABLE_MS: u64 = 90 * 1000;
/// Up to this many servers link each with each (ADR-0157 §5).
pub const MESH_LIMIT: usize = 10;
/// Links of each server in a larger cluster.
pub const FANOUT: usize = 3;
/// Most members in a list on the wire.
pub const MAX_MEMBERS: usize = 256;
/// Longest member name.
pub const MAX_NAME: usize = 128;

/// What a member is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MemberRole {
    /// A Kinolune server.
    Server,
    /// A desktop or TV that keeps a journal for the others.
    Hub,
    /// A role of a newer version.
    #[serde(other)]
    Other,
}

/// What the cluster knows of a member.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemberInfo {
    pub role: MemberRole,
    /// Name shown in the admin.
    pub name: String,
    /// Protocol version it speaks ([`crate::proto::PROTOCOL_VERSION`]).
    pub proto: u16,
    /// When it joined (cluster time, ms): the start of its silence until
    /// it is first heard from.
    pub since_ms: u64,
}

impl MemberInfo {
    fn validate(&self) -> Result<(), Error> {
        if self.name.chars().count() > MAX_NAME || self.proto == 0 {
            return Err(Error::Invalid("member"));
        }
        Ok(())
    }
}

/// A change of the member list.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "snake_case")]
pub enum MemberOp {
    /// Adds (or updates) `node`; `tag` is unique per add.
    Add {
        node: String,
        tag: String,
        info: MemberInfo,
    },
    /// Removes the adds of `node` its author had seen. An add it had not
    /// seen survives (add wins).
    Remove { node: String, tags: Vec<String> },
    /// `node` is out for good: no add brings it back (SYNC-005 revoke).
    Revoke { node: String },
}

impl MemberOp {
    fn validate(&self) -> Result<(), Error> {
        let node = match self {
            Self::Add { node, tag, info } => {
                info.validate()?;
                if tag.is_empty() || tag.len() > 64 {
                    return Err(Error::Invalid("member tag"));
                }
                node
            }
            Self::Remove { node, tags } => {
                if tags.len() > MAX_MEMBERS || tags.iter().any(|t| t.len() > 64) {
                    return Err(Error::Invalid("member tag"));
                }
                node
            }
            Self::Revoke { node } => node,
        };
        if is_valid_device_id(node) {
            Ok(())
        } else {
            Err(Error::Invalid("device id"))
        }
    }
}

/// The member list: an add-wins OR-Set of nodes with a grow-only set of
/// revoked ones. Applying the same ops in any order, any number of times,
/// gives the same list.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Membership {
    /// Adds by node and tag.
    adds: BTreeMap<String, BTreeMap<String, MemberInfo>>,
    /// Tags removed.
    removed: BTreeSet<String>,
    revoked: BTreeSet<String>,
}

impl Membership {
    /// An empty list.
    pub fn new() -> Self {
        Self::default()
    }

    /// Adds `node` (or updates its info); returns the op to send.
    pub fn add(&mut self, node: &str, info: MemberInfo) -> Result<MemberOp, Error> {
        let op = MemberOp::Add {
            node: node.to_owned(),
            tag: OpId::new_v7().to_string(),
            info,
        };
        self.apply(&op)?;
        Ok(op)
    }

    /// Removes `node` as seen here; `None` if it is not a member.
    pub fn remove(&mut self, node: &str) -> Option<MemberOp> {
        let tags: Vec<String> = self
            .adds
            .get(node)?
            .keys()
            .filter(|t| !self.removed.contains(*t))
            .cloned()
            .collect();
        if tags.is_empty() {
            return None;
        }
        let op = MemberOp::Remove {
            node: node.to_owned(),
            tags,
        };
        self.apply(&op).ok()?;
        Some(op)
    }

    /// Revokes `node` for good.
    pub fn revoke(&mut self, node: &str) -> Result<MemberOp, Error> {
        let op = MemberOp::Revoke {
            node: node.to_owned(),
        };
        self.apply(&op)?;
        Ok(op)
    }

    /// Applies a change. Returns true if the list changed.
    pub fn apply(&mut self, op: &MemberOp) -> Result<bool, Error> {
        op.validate()?;
        let before = self.members_owned();
        match op {
            MemberOp::Add { node, tag, info } => {
                if self.adds.len() >= MAX_MEMBERS && !self.adds.contains_key(node) {
                    return Err(Error::Invalid("member list size"));
                }
                self.adds
                    .entry(node.clone())
                    .or_default()
                    .insert(tag.clone(), info.clone());
            }
            MemberOp::Remove { tags, .. } => self.removed.extend(tags.iter().cloned()),
            MemberOp::Revoke { node } => {
                self.revoked.insert(node.clone());
            }
        }
        Ok(before != self.members_owned())
    }

    /// Merges another replica of the list (a new member takes the list of
    /// any member).
    pub fn merge(&mut self, other: &Self) {
        for (node, tags) in &other.adds {
            let mine = self.adds.entry(node.clone()).or_default();
            for (tag, info) in tags {
                mine.entry(tag.clone()).or_insert_with(|| info.clone());
            }
        }
        self.removed.extend(other.removed.iter().cloned());
        self.revoked.extend(other.revoked.iter().cloned());
    }

    fn members_owned(&self) -> BTreeMap<String, MemberInfo> {
        self.members()
            .into_iter()
            .map(|(n, i)| (n.to_owned(), i.clone()))
            .collect()
    }

    /// Current members with their info: that of the newest live add. An
    /// add without a name is a stand-in made by another member that has
    /// only met the node; what the node says of itself goes first.
    pub fn members(&self) -> BTreeMap<&str, &MemberInfo> {
        self.adds
            .iter()
            .filter(|(node, _)| !self.revoked.contains(*node))
            .filter_map(|(node, tags)| {
                let (_, info) = tags
                    .iter()
                    .filter(|(t, _)| !self.removed.contains(*t))
                    .max_by_key(|(tag, info)| (!info.name.is_empty(), *tag))?;
                Some((node.as_str(), info))
            })
            .collect()
    }

    /// Info of a current member.
    pub fn get(&self, node: &str) -> Option<&MemberInfo> {
        self.members().get(node).copied()
    }

    /// Whether `node` is a current member.
    pub fn is_member(&self, node: &str) -> bool {
        self.get(node).is_some()
    }

    /// Whether `node` was revoked (never accepted again).
    pub fn is_revoked(&self, node: &str) -> bool {
        self.revoked.contains(node)
    }

    /// Checks sizes and ids of a list received whole.
    pub fn validate(&self) -> Result<(), Error> {
        if self.adds.len() > MAX_MEMBERS || self.revoked.len() > MAX_MEMBERS * 4 {
            return Err(Error::Invalid("member list size"));
        }
        let ids_ok = self
            .adds
            .keys()
            .chain(self.revoked.iter())
            .all(|n| is_valid_device_id(n));
        if !ids_ok {
            return Err(Error::Invalid("device id"));
        }
        self.adds
            .values()
            .flat_map(BTreeMap::values)
            .try_for_each(MemberInfo::validate)
    }

    /// The members `me` keeps a link to (ADR-0157 §5): all others up to
    /// [`MESH_LIMIT`] members; in a larger cluster the next member in
    /// order (a ring, so the links always connect everybody) and
    /// [`FANOUT`] − 1 more chosen by a hash of `seed` (change the seed to
    /// reshuffle).
    pub fn peers(&self, me: &str, seed: u64) -> Vec<String> {
        let members: Vec<&str> = self.members().into_keys().collect();
        let others: Vec<&str> = members.iter().copied().filter(|n| *n != me).collect();
        if members.len() <= MESH_LIMIT {
            return others.iter().map(|n| (*n).to_owned()).collect();
        }
        let mut out = BTreeSet::new();
        if let Some(pos) = members.iter().position(|n| *n == me) {
            out.insert(members[(pos + 1) % members.len()].to_owned());
        }
        let mut ranked: Vec<(Vec<u8>, &str)> = others
            .iter()
            .map(|n| {
                let mut h = Sha256::new();
                h.update(seed.to_be_bytes());
                h.update(me.as_bytes());
                h.update([0]);
                h.update(n.as_bytes());
                (h.finalize().to_vec(), *n)
            })
            .collect();
        ranked.sort();
        for (_, n) in ranked {
            if out.len() >= FANOUT {
                break;
            }
            out.insert(n.to_owned());
        }
        out.into_iter().collect()
    }
}

/// What a member acknowledged and when it was last heard from.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Ack {
    pub vv: VersionVector,
    /// Last time it was heard from (cluster time, ms).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub seen_ms: Option<u64>,
    /// Every device paired with it had synced by this time (`None`: it did
    /// not say, a build before SYNC-019).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub devices_ms: Option<u64>,
}

/// The barrier of causal stability: what every member holds.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct Barrier {
    acks: BTreeMap<String, Ack>,
}

/// What the barrier allows now.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Stability {
    /// Held by this node and every counted member: may be compacted.
    pub stable: VersionVector,
    /// Held by at least one of them (the second round of tombstones).
    pub frontier: VersionVector,
    /// Members that hold the barrier back, with what they lack.
    pub waiting_on: Vec<String>,
    /// Members left out: silent longer than [`SILENT_MS`], since when.
    pub silent: Vec<(String, u64)>,
}

impl Barrier {
    /// An empty barrier.
    pub fn new() -> Self {
        Self::default()
    }

    /// `node` sent its vector at `now_ms` (a `hello`, a `vv` frame). Its
    /// acknowledgement only grows.
    pub fn ack(&mut self, node: &str, vv: &VersionVector, now_ms: u64) {
        let ack = self.acks.entry(node.to_owned()).or_default();
        for (origin, seq) in &vv.0 {
            ack.vv.raise(origin, *seq);
        }
        ack.seen_ms = Some(now_ms);
    }

    /// `node` was heard from at `now_ms` without a vector (a check).
    pub fn seen(&mut self, node: &str, now_ms: u64) {
        let ack = self.acks.entry(node.to_owned()).or_default();
        ack.seen_ms = Some(now_ms);
    }

    /// Takes what another member heard from `node`, or what `node` says
    /// itself. A stamp from the future counts as `now_ms`.
    pub fn merge(&mut self, node: &str, heard: &Ack, now_ms: u64) {
        let ack = self.acks.entry(node.to_owned()).or_default();
        for (origin, seq) in &heard.vv.0 {
            ack.vv.raise(origin, *seq);
        }
        // Neither is this node's own stamp from when its clock was ahead: it
        // would make the member look alive for months (SYNC-020).
        ack.seen_ms = ack.seen_ms.map(|s| s.min(now_ms));
        let newer = heard.seen_ms.map(|s| s.min(now_ms)) >= ack.seen_ms;
        if newer {
            ack.seen_ms = heard.seen_ms.map(|s| s.min(now_ms)).or(ack.seen_ms);
            // The newest word: a device paired today moves it back.
            ack.devices_ms = heard.devices_ms;
        }
    }

    /// The time by which every device of the cluster had synced: this
    /// node's own `mine_ms` and what the counted members say. 0 while one
    /// of them has not said.
    pub fn devices_ms(&self, members: &Membership, me: &str, mine_ms: u64, now_ms: u64) -> u64 {
        members
            .members()
            .into_iter()
            .filter(|(node, info)| {
                *node != me && now_ms.saturating_sub(self.last_heard(node, info)) <= SILENT_MS
            })
            .map(|(node, _)| self.get(node).and_then(|a| a.devices_ms).unwrap_or(0))
            .fold(mine_ms, u64::min)
    }

    /// Forgets a node that left the cluster.
    pub fn forget(&mut self, node: &str) {
        self.acks.remove(node);
    }

    /// What `node` acknowledged.
    pub fn get(&self, node: &str) -> Option<&Ack> {
        self.acks.get(node)
    }

    /// When `node` was last heard from, or when it joined if never.
    pub fn last_heard(&self, node: &str, info: &MemberInfo) -> u64 {
        self.acks
            .get(node)
            .and_then(|a| a.seen_ms)
            .unwrap_or(info.since_ms)
    }

    /// The stable prefix for node `me` holding `mine`, over the current
    /// `members` at cluster time `now_ms`.
    pub fn stability(
        &self,
        members: &Membership,
        me: &str,
        mine: &VersionVector,
        now_ms: u64,
    ) -> Stability {
        let mut stable = mine.clone();
        let mut frontier = mine.clone();
        let mut waiting_on = Vec::new();
        let mut silent = Vec::new();
        for (node, info) in members.members() {
            if node == me {
                continue;
            }
            let heard = self.last_heard(node, info);
            if now_ms.saturating_sub(heard) > SILENT_MS {
                silent.push((node.to_owned(), heard));
                continue;
            }
            let theirs = self.acks.get(node).map(|a| &a.vv);
            let mut holds_back = false;
            for (origin, seq) in stable.0.iter_mut() {
                let held = theirs.map_or(0, |v| v.get(origin));
                if held < *seq {
                    *seq = held;
                    holds_back = true;
                }
            }
            if holds_back {
                waiting_on.push(node.to_owned());
            }
            if let Some(v) = theirs {
                for (origin, seq) in &v.0 {
                    frontier.raise(origin, *seq);
                }
            }
        }
        stable.0.retain(|_, s| *s > 0);
        Stability {
            stable,
            frontier,
            waiting_on,
            silent,
        }
    }
}

/// Whether this node applies the ops of a member (ADR-0157 §6). Only
/// [`Compat::UpdateThis`] stops applying.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Compat {
    /// A protocol in common: apply.
    Apply,
    /// The member is newer than this build can follow: store and pass on
    /// its ops, do not apply them; show «обновите сервер» here.
    UpdateThis,
    /// The member is too old for this build: the member shows
    /// «обновите сервер» and stores this node's ops without applying them;
    /// this node still applies the member's ops (a newer build reads the
    /// payloads of older ones).
    UpdatePeer,
}

/// [`Compat`] of a member speaking protocol `theirs` with a build whose
/// range is `local`.
pub fn compat(local: ProtoRange, theirs: u16) -> Compat {
    match negotiate(local, ProtoRange::for_version(theirs)) {
        Ok(_) => Compat::Apply,
        Err(_) if theirs > local.max => Compat::UpdateThis,
        Err(_) => Compat::UpdatePeer,
    }
}

/// One row of the admin's «Кластер» page (SRV-014).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MemberRow {
    pub node: String,
    pub name: String,
    pub role: MemberRole,
    /// Heard from within [`REACHABLE_MS`].
    pub reachable: bool,
    /// Last time it was heard from (or joined), cluster time, ms.
    pub last_heard_ms: u64,
    /// «не отвечает с …»: left out of the barrier since this time.
    pub silent_since_ms: Option<u64>,
    /// Ops this node holds that it has not acknowledged.
    pub lag_ops: u64,
    /// Its clock minus the cluster time, ms (`None` before a measurement).
    pub clock_offset_ms: Option<i64>,
    /// «Часы расходятся».
    pub clock_diverged: bool,
    pub compat: Compat,
}

/// The rows of the «Кластер» page for node `me` holding `mine`.
pub fn rows(
    members: &Membership,
    barrier: &Barrier,
    me: &str,
    mine: &VersionVector,
    clocks: &ClockStatus,
    now_ms: u64,
) -> Vec<MemberRow> {
    members
        .members()
        .into_iter()
        .filter(|(node, _)| *node != me)
        .map(|(node, info)| {
            let heard = barrier.last_heard(node, info);
            let silent = now_ms.saturating_sub(heard) > SILENT_MS;
            let theirs = barrier.get(node).map(|a| a.vv.clone()).unwrap_or_default();
            let lag_ops = theirs.lacks(mine).iter().map(|r| r.to - r.from + 1).sum();
            let clock = clocks.peers.iter().find(|p| p.device == node);
            MemberRow {
                node: node.to_owned(),
                name: info.name.clone(),
                role: info.role,
                reachable: barrier.get(node).and_then(|a| a.seen_ms).is_some()
                    && now_ms.saturating_sub(heard) <= REACHABLE_MS,
                last_heard_ms: heard,
                silent_since_ms: silent.then_some(heard),
                lag_ops,
                clock_offset_ms: clock.and_then(|c| c.offset_ms),
                clock_diverged: clock.is_some_and(|c| c.diverged),
                compat: compat(ProtoRange::LOCAL, info.proto),
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn info(name: &str) -> MemberInfo {
        MemberInfo {
            role: MemberRole::Server,
            name: name.into(),
            proto: crate::proto::PROTOCOL_VERSION,
            since_ms: 0,
        }
    }

    /// SYNC-020: a node whose clock was months ahead and is right again.
    #[test]
    fn a_stamp_of_the_time_the_clock_was_ahead_is_forgotten() {
        let (now, ahead) = (1_000 * SILENT_MS, 1_010 * SILENT_MS);
        let mut b = Barrier::new();
        b.ack("srv-a", &VersionVector::default(), ahead);
        b.merge(
            "srv-a",
            &Ack {
                seen_ms: Some(now),
                devices_ms: Some(7),
                ..Ack::default()
            },
            now,
        );
        let ack = b.get("srv-a").unwrap();
        assert_eq!((ack.seen_ms, ack.devices_ms), (Some(now), Some(7)));
        b.seen("srv-a", ahead);
        b.ack("srv-a", &VersionVector::default(), now);
        assert_eq!(b.get("srv-a").unwrap().seen_ms, Some(now));
    }

    #[test]
    fn concurrent_add_wins_over_remove() {
        let mut a = Membership::new();
        let add = a.add("srv-c", info("c")).unwrap();
        let mut b = a.clone();
        let rm = b.remove("srv-c").unwrap();
        let again = a.add("srv-c", info("c2")).unwrap();
        for (x, y) in [(&mut a, &rm), (&mut b, &again)] {
            x.apply(y).unwrap();
        }
        assert_eq!(a, b);
        assert_eq!(a.get("srv-c").unwrap().name, "c2");
        // Duplicates change nothing.
        assert!(!a.apply(&add).unwrap());
    }

    #[test]
    fn revoked_never_comes_back() {
        let mut a = Membership::new();
        a.add("srv-x", info("x")).unwrap();
        a.revoke("srv-x").unwrap();
        a.add("srv-x", info("x")).unwrap();
        assert!(!a.is_member("srv-x"));
        assert!(a.is_revoked("srv-x"));
    }

    #[test]
    fn large_clusters_keep_a_connected_ring() {
        let mut m = Membership::new();
        let names: Vec<String> = (0..25).map(|i| format!("srv-{i:02}")).collect();
        for n in &names {
            m.add(n, info(n)).unwrap();
        }
        let mut reach = BTreeSet::from([names[0].clone()]);
        let mut todo = vec![names[0].clone()];
        while let Some(n) = todo.pop() {
            let links = m.peers(&n, 7);
            assert_eq!(links.len(), FANOUT, "{n}");
            for l in links {
                if reach.insert(l.clone()) {
                    todo.push(l);
                }
            }
        }
        assert_eq!(reach.len(), names.len());
        let mut small = Membership::new();
        for n in &names[..4] {
            small.add(n, info(n)).unwrap();
        }
        assert_eq!(small.peers(&names[0], 0).len(), 3);
    }

    #[test]
    fn versions_too_far_apart_store_only() {
        let local = ProtoRange::for_version(3);
        assert_eq!(compat(local, 3), Compat::Apply);
        assert_eq!(compat(local, 2), Compat::Apply);
        assert_eq!(compat(local, 4), Compat::Apply);
        assert_eq!(compat(local, 5), Compat::UpdateThis);
        assert_eq!(compat(local, 1), Compat::UpdatePeer);
    }
}
