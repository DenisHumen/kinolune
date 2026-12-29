// SPDX-License-Identifier: MPL-2.0
//! The servers of one family as a cluster (SYNC-019, ADR-0157 §5–6): who
//! is in it, what each of them holds, and which part of the journal may be
//! compacted.
//!
//! The members say it to each other in `family.cluster` frames
//! ([`ClusterFrame`]) over the links of [`crate::family`], about themselves
//! and about the others they heard from. The state lives in `hub_meta`, so
//! a restarted server does not take the others for silent.
//!
//! The list belongs to one family key. Another key is another family: the
//! list starts over (this is how a member is removed: the others get a new
//! key, SRV-025).

use pa_sync::cluster::{Ack, Barrier, ClusterFrame, MemberInfo, MemberRole, Membership, Stability};
use pa_sync::nodelog::VersionVector;
use pa_sync::proto::PROTOCOL_VERSION;
use serde::{Deserialize, Serialize};

/// `hub_meta` key of [`Cluster`].
pub(super) const META: &str = "cluster";

/// The cluster as this server knows it.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub(super) struct Cluster {
    /// Public id of the family; `None`: this server is alone.
    family: Option<String>,
    pub(super) members: Membership,
    pub(super) barrier: Barrier,
}

impl Cluster {
    /// Reads what [`Cluster::to_json`] wrote; a damaged value starts over
    /// (the members tell it again).
    pub(super) fn from_json(text: Option<&str>) -> Self {
        text.and_then(|t| serde_json::from_str::<Self>(t).ok())
            .filter(|c| c.members.validate().is_ok())
            .unwrap_or_default()
    }

    pub(super) fn to_json(&self) -> String {
        serde_json::to_string(self).unwrap_or_default()
    }

    /// This server `me` is in `family` now.
    pub(super) fn enter(&mut self, family: Option<&str>, me: &str, name: &str, now_ms: u64) {
        if self.family.as_deref() != family {
            *self = Self {
                family: family.map(str::to_owned),
                ..Self::default()
            };
        }
        if self.family.is_some() {
            self.stand(me, name, now_ms);
        }
    }

    /// Puts this server itself on the list, with its name and protocol of
    /// today.
    fn stand(&mut self, me: &str, name: &str, now_ms: u64) {
        let name: String = name.chars().take(pa_sync::cluster::MAX_NAME).collect();
        let current = self.members.get(me).is_some_and(|i| {
            i.name == name && i.proto == PROTOCOL_VERSION && i.role == MemberRole::Server
        });
        if !current {
            self.add(me, name, PROTOCOL_VERSION, now_ms);
        }
    }

    fn add(&mut self, node: &str, name: String, proto: u16, now_ms: u64) {
        let info = MemberInfo {
            role: MemberRole::Server,
            name,
            proto,
            since_ms: now_ms,
        };
        if let Err(e) = self.members.add(node, info) {
            tracing::warn!(node, error = %e, "family: member not listed");
        }
    }

    /// `peer` proved the family key and holds `vv`. A server from before
    /// SYNC-019 does not list itself; it counts all the same.
    pub(super) fn heard(&mut self, peer: &str, proto: u16, vv: &VersionVector, now_ms: u64) {
        if self.family.is_none() {
            return;
        }
        if !self.members.is_member(peer) {
            self.add(peer, String::new(), proto.max(1), now_ms);
        }
        self.barrier.ack(peer, vv, now_ms);
    }

    /// The owner renamed this server (UI-086).
    pub(super) fn rename(&mut self, me: &str, name: &str, now_ms: u64) {
        if self.family.is_some() {
            self.stand(me, name, now_ms);
        }
    }

    /// Takes a frame of a member.
    pub(super) fn take(&mut self, frame: &ClusterFrame, me: &str, name: &str, now_ms: u64) {
        if self.family.is_none() {
            return;
        }
        if let Some(members) = &frame.members {
            self.members.merge(members);
            self.stand(me, name, now_ms);
        }
        if frame.node != me && self.members.is_member(&frame.node) {
            self.barrier.merge(&frame.node, &frame.ack, now_ms);
        }
    }

    /// What this server says to a member: itself first, then the others it
    /// heard from.
    pub(super) fn frames(
        &self,
        me: &str,
        vv: VersionVector,
        devices_ms: u64,
        now_ms: u64,
    ) -> Vec<ClusterFrame> {
        if self.family.is_none() {
            return Vec::new();
        }
        let own = Ack {
            vv,
            seen_ms: Some(now_ms),
            devices_ms: Some(devices_ms),
        };
        let mut out = vec![ClusterFrame::new(me, own, Some(self.members.clone()))];
        for node in self.members.members().into_keys().filter(|n| *n != me) {
            if let Some(ack) = self.barrier.get(node).filter(|a| a.seen_ms.is_some()) {
                out.push(ClusterFrame::new(node, ack.clone(), None));
            }
        }
        out
    }

    /// What may be compacted now, and by when every device of the cluster
    /// has synced.
    pub(super) fn stability(
        &self,
        me: &str,
        mine: &VersionVector,
        devices_ms: u64,
        now_ms: u64,
    ) -> (Stability, u64) {
        (
            self.barrier.stability(&self.members, me, mine, now_ms),
            self.barrier
                .devices_ms(&self.members, me, devices_ms, now_ms),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vv(n: u64) -> VersionVector {
        let mut v = VersionVector::default();
        v.raise("a", n);
        v
    }

    #[test]
    fn another_key_starts_the_list_over() {
        let mut c = Cluster::default();
        c.enter(Some("fam-1"), "a", "NAS", 10);
        c.heard("b", 2, &vv(3), 11);
        assert_eq!(c.members.members().len(), 2);
        let back = Cluster::from_json(Some(&c.to_json()));
        assert_eq!(back, c);
        // The same key after a restart: nothing is forgotten.
        c.enter(Some("fam-1"), "a", "NAS", 12);
        assert_eq!(back, c);
        c.enter(Some("fam-2"), "a", "NAS", 13);
        assert_eq!(c.members.members().len(), 1);
        assert!(c.barrier.get("b").is_none());
        c.enter(None, "a", "NAS", 14);
        assert!(c.members.members().is_empty());
        assert!(c.frames("a", vv(1), 0, 15).is_empty());
        assert_eq!(Cluster::from_json(Some("{")), Cluster::default());
    }

    /// The stand-in made at the handshake may be newer than what the member
    /// said of itself; the name stays.
    #[test]
    fn a_stand_in_does_not_hide_the_name() {
        let mut b = Cluster::default();
        b.enter(Some("f"), "b", "Mini PC", 10);
        let frames = b.frames("b", vv(1), 0, 10);
        std::thread::sleep(std::time::Duration::from_millis(2));
        let mut a = Cluster::default();
        a.enter(Some("f"), "a", "NAS", 11);
        a.heard("b", 2, &vv(1), 11);
        assert_eq!(a.members.get("b").unwrap().name, "");
        for frame in &frames {
            a.take(frame, "a", "NAS", 12);
        }
        assert_eq!(a.members.get("b").unwrap().name, "Mini PC");
    }

    #[test]
    fn a_member_learns_of_the_others_and_names_itself() {
        let mut a = Cluster::default();
        a.enter(Some("f"), "a", "NAS", 10);
        a.heard("c", 2, &vv(5), 11);
        let mut b = Cluster::default();
        b.enter(Some("f"), "b", "Mini PC", 10);
        for frame in a.frames("a", vv(7), 9, 12) {
            b.take(&frame, "b", "Mini PC", 12);
        }
        assert_eq!(b.members.members().len(), 3);
        assert_eq!(b.members.get("b").unwrap().name, "Mini PC");
        // b never met c, yet waits for it.
        let (st, devices) = b.stability("b", &vv(7), 9, 12);
        assert_eq!(st.stable, vv(5));
        assert_eq!(devices, 0, "c did not say when its devices synced");
    }
}
