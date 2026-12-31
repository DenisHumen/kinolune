// SPDX-License-Identifier: MPL-2.0
//! The join requests a member of the family knows (SYNC-015, BUG-043,
//! SUB-043): who asks, what it was answered, and how many questions the user
//! gets. A device ([`super::service`]) and the user's own server (SUB-044)
//! keep the same list, so the limits are the same on both.
//!
//! What the calls hand back (requests, answers) holds announcements: drop it
//! outside of any lock, a goodbye waits for the mDNS daemon.

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::net::IpAddr;

use pa_discovery::{Advertiser, Announcement, Registration, ServiceKind, host_for_id};

use super::join::{self as join_proto, JoinAck, JoinAsk};

/// How long an answer «no» is announced.
const NO_TTL_MS: u64 = 60_000;
/// Answers «no» announced at once.
const MAX_NOS: usize = 4;

/// A join request seen on mDNS (SYNC-015).
pub struct SeenAsk {
    pub(super) ask: JoinAsk,
    /// mDNS instance it came from (to drop it when it goes).
    pub(super) instance: String,
    /// Where it came from: an address, or the request itself when unknown
    /// (BUG-043: at most [`join_proto::MAX_PER_ORIGIN`] per origin).
    pub(super) origin: String,
    pub(super) first_ms: u64,
    pub(super) ttl_ms: u64,
    /// This device's answer (BUG-043): the reveal must carry its nonce.
    pub(super) ack: JoinAck,
    /// The answer as announced on mDNS.
    pub(super) _ack_announcement: Option<Registration>,
    /// On screen: stays until it runs out, goes or is answered.
    pub(super) shown: bool,
    /// It came through the account (SUB-043): the id there.
    pub(super) away: Option<String>,
}

impl SeenAsk {
    /// The request itself.
    pub fn ask(&self) -> &JoinAsk {
        &self.ask
    }

    /// This member's answer to it.
    pub fn answer(&self) -> &JoinAck {
        &self.ack
    }

    /// When it runs out, Unix ms.
    pub fn expires_ms(&self) -> u64 {
        self.first_ms.saturating_add(self.ttl_ms)
    }
}

/// New requests answered lately, revealed or not (each is a try at the
/// pictures).
#[derive(Default)]
pub struct Tries(VecDeque<(u64, String)>);

impl Tries {
    /// Counts a try of `origin`; `false`: too many, not answered.
    pub fn take(&mut self, origin: &str, now: u64) -> bool {
        while self
            .0
            .front()
            .is_some_and(|(at, _)| at.saturating_add(join_proto::TRIES_WINDOW_MS) <= now)
        {
            self.0.pop_front();
        }
        let from = self.0.iter().filter(|(_, o)| o == origin).count();
        if from >= join_proto::MAX_TRIES_PER_ORIGIN || self.0.len() >= join_proto::MAX_TRIES {
            return false;
        }
        self.0.push_back((now, origin.to_owned()));
        true
    }
}

/// An announced answer «no».
pub struct No {
    /// The request: names the announcement.
    id: String,
    pub(super) ack: JoinAck,
    until_ms: u64,
    _announcement: Option<pa_discovery::Registration>,
}

/// The member that answers the requests.
pub struct Member<'a> {
    pub name: &'a str,
    pub device_id: &'a str,
    /// `None` without mDNS.
    pub advertiser: Option<&'a Advertiser>,
    /// The family key ([`JoinAck::new`]).
    pub secret: [u8; 32],
    /// How long a request stays, [`join_proto::ASK_TTL_MS`].
    pub ttl_ms: u64,
}

impl Member<'_> {
    /// The mDNS announcement of this device's answer to request `id`.
    fn answer(&self, id: &str, ack: &JoinAck) -> Option<Announcement> {
        self.advertiser?;
        Some(Announcement {
            kind: ServiceKind::Pairing,
            instance: tagged_instance(
                self.name,
                self.device_id,
                &format!("a{}", &id[..8.min(id.len())]),
            ),
            host: host_for_id(self.device_id),
            port: join_proto::ANNOUNCE_PORT,
            txt: ack.to_txt(),
        })
    }
}

/// See the module.
#[derive(Default)]
pub struct Requests {
    /// By [`join_request_id`].
    pub(super) asks: BTreeMap<String, SeenAsk>,
    /// Not let in here, until then (Unix ms).
    pub(super) declined: HashMap<String, u64>,
    /// Signing keys (hex) of devices the family did not let in, and when.
    pub(super) refused: HashMap<String, u64>,
    /// Requests answered lately.
    pub(super) tries: Tries,
    /// Announced answers «no».
    pub(super) nos: Vec<No>,
}

impl Requests {
    /// The shown requests and their codes (to tell a change).
    pub fn shown_codes(&self) -> Vec<(String, Option<String>)> {
        self.shown()
            .map(|(id, seen)| (id.to_owned(), seen.ask.short_code()))
            .collect()
    }

    /// The questions on screen now, by id.
    pub fn shown(&self) -> impl Iterator<Item = (&str, &SeenAsk)> {
        self.asks
            .iter()
            .filter(|(_, seen)| seen.shown)
            .map(|(id, seen)| (id.as_str(), seen))
    }

    /// Whether nobody asks.
    pub fn is_empty(&self) -> bool {
        self.asks.is_empty()
    }

    /// Takes out the requests that ran out.
    pub fn expire(&mut self, now: u64) -> Vec<SeenAsk> {
        self.asks
            .extract_if(.., |_, seen| seen.expires_ms() <= now)
            .map(|(_, seen)| seen)
            .collect()
    }

    /// Takes out the requests `gone` says so of (their device came in).
    pub fn remove(&mut self, gone: impl Fn(&JoinAsk) -> bool) -> Vec<SeenAsk> {
        self.asks
            .extract_if(.., |_, seen| gone(&seen.ask))
            .map(|(_, seen)| seen)
            .collect()
    }

    /// BUG-043: drops requests that ran out, then fills free slots (up to
    /// [`join_proto::MAX_PENDING`]) with revealed queued requests: the origin
    /// with the fewest shown first, then the oldest. Shown requests stay.
    pub fn promote(&mut self, now: u64) -> Vec<SeenAsk> {
        let dropped = self.expire(now);
        if self.asked_too_often(now) {
            return dropped;
        }
        loop {
            let shown: Vec<&str> = self
                .asks
                .values()
                .filter(|seen| seen.shown)
                .map(|seen| seen.origin.as_str())
                .collect();
            if shown.len() >= join_proto::MAX_PENDING {
                break;
            }
            let next = self
                .asks
                .iter()
                .filter(|(_, seen)| !seen.shown && seen.ask.is_revealed())
                .min_by_key(|(_, seen)| {
                    let busy = shown.iter().filter(|o| **o == seen.origin).count();
                    (busy, seen.first_ms)
                })
                .map(|(id, _)| id.clone());
            let Some(id) = next else { break };
            if let Some(seen) = self.asks.get_mut(&id) {
                seen.shown = true;
            }
        }
        dropped
    }

    /// The user answered the shown request `id`: it is taken out.
    pub fn take_shown(&mut self, id: &str, now: u64) -> Option<SeenAsk> {
        self.asks
            .get(id)
            .is_some_and(|seen| seen.shown && seen.expires_ms() > now)
            .then(|| self.asks.remove(id))
            .flatten()
    }

    /// The user did not let `id` in: it is not shown for a while.
    pub fn decline(&mut self, id: &str, now: u64) -> Option<SeenAsk> {
        self.declined.insert(
            id.to_owned(),
            now.saturating_add(join_proto::DECLINE_COOLDOWN_MS),
        );
        self.asks.remove(id)
    }

    /// The devices the family does not let in (signing key in hex, when):
    /// takes out their requests.
    pub fn set_refused(&mut self, refused: HashMap<String, u64>) -> Vec<SeenAsk> {
        self.refused = refused;
        let refused = &self.refused;
        self.asks
            .extract_if(.., |id, _| refused.contains_key(id))
            .map(|(_, seen)| seen)
            .collect()
    }

    /// The announcement `instance` is gone, and with it its request.
    pub fn lost(&mut self, instance: &str) -> Vec<SeenAsk> {
        self.asks
            .extract_if(.., |_, seen| seen.instance.eq_ignore_ascii_case(instance))
            .map(|(_, seen)| seen)
            .collect()
    }

    /// Whether so many devices were not let in lately that no further one is
    /// shown ([`join_proto::MAX_REFUSALS`]).
    pub fn asked_too_often(&self, now: u64) -> bool {
        // The time is of the device that said no: its clock may be ahead.
        let lately = |at: &&u64| at.abs_diff(now) < join_proto::REFUSALS_WINDOW_MS;
        let kept = self.refused.values().filter(lately).count();
        // A library that keeps no refusals.
        let only_here = self
            .declined
            .iter()
            .filter(|(id, until)| **until > now && !self.refused.contains_key(*id))
            .count();
        kept + only_here >= join_proto::MAX_REFUSALS
    }

    /// Takes the answers «no» that ran out.
    pub fn expire_nos(&mut self, now: u64) -> Vec<No> {
        self.nos.extract_if(.., |n| n.until_ms <= now).collect()
    }

    /// Notes a request for this family (the caller has checked that, and
    /// that the device is not in it): a new one is answered and waits in a
    /// queue; it is shown ([`Self::promote`]) once revealed and a slot is
    /// free. Shown requests are never pushed out. Requests that went go to
    /// `dropped`; `nos` are to be told so ([`Self::say_no`]).
    pub fn note(
        &mut self,
        me: &Member<'_>,
        (instance, origin): (&str, Option<IpAddr>),
        ask: JoinAsk,
        now: u64,
        dropped: &mut Vec<SeenAsk>,
        nos: &mut Vec<(String, JoinAck)>,
    ) {
        let id = join_request_id(&ask.key);
        self.declined.retain(|_, until| *until > now);
        let secret = &me.secret;
        if self.refused.contains_key(&id) || self.declined.contains_key(&id) {
            // Told so again, within the limits, not shown (SUB-043).
            let no = JoinAck::new(secret, &ask).refusal();
            if !self.nos.iter().any(|n| n.ack == no) && self.tries.take(&id, now) {
                nos.push((id, no));
            }
            return;
        }
        dropped.extend(self.expire(now));
        let origin = origin.map_or_else(|| format!("request:{id}"), |ip| ip.to_string());
        if let Some(seen) = self.asks.get_mut(&id) {
            seen.instance = instance.to_owned();
            if seen.ask.commitment != ask.commitment {
                // SUB-043: every answer is a try at the pictures, whether
                // the request is revealed or not; else they could be ground
                // without a word.
                if !self.tries.take(&origin, now) {
                    return;
                }
                // A new request of the same device (a new nonce) replaces
                // it, keeps its time and waits for its reveal again.
                seen.ack = JoinAck::new(secret, &ask);
                if let Some(registration) = &seen._ack_announcement
                    && let Some(a) = me.answer(&id, &seen.ack)
                    && let Err(e) = registration.update(&a)
                {
                    tracing::warn!(error = %e, "join: answer not announced");
                }
                seen.ask = ask;
                seen.shown = false;
            } else if ask.is_revealed() && !seen.ask.is_revealed() {
                // The reveal must carry this device's answer: another one
                // means somebody answered for the family (a forged answer).
                if ask.member_nonce == Some(seen.ack.member_nonce) {
                    seen.ask = ask;
                } else {
                    tracing::warn!("join: a request revealed with a foreign answer");
                }
            }
            return;
        }
        let from_origin = self.asks.values().filter(|s| s.origin == origin).count();
        if from_origin >= join_proto::MAX_PER_ORIGIN {
            return;
        }
        if self.asks.len() >= join_proto::MAX_KNOWN {
            // Full: the newest waiting request of the origin with the most
            // requests makes room, if that origin has more than this one
            // would. A flood from one host cannot keep the others out.
            let mut per_origin: HashMap<&str, usize> = HashMap::new();
            for seen in self.asks.values() {
                *per_origin.entry(seen.origin.as_str()).or_default() += 1;
            }
            let victim = self
                .asks
                .iter()
                .filter(|(_, seen)| {
                    !seen.shown && per_origin[seen.origin.as_str()] > from_origin + 1
                })
                .max_by_key(|(_, seen)| (per_origin[seen.origin.as_str()], seen.first_ms))
                .map(|(id, _)| id.clone());
            match victim.and_then(|v| self.asks.remove(&v)) {
                Some(seen) => dropped.push(seen),
                None => return,
            }
        }
        if !self.tries.take(&origin, now) {
            return;
        }
        let ack = JoinAck::new(secret, &ask);
        let announcement = me.answer(&id, &ack).and_then(|a| {
            me.advertiser?
                .announce(&a)
                .inspect_err(|e| tracing::warn!(error = %e, "join: answer not announced"))
                .ok()
        });
        let revealed = ask.is_revealed() && ask.member_nonce == Some(ack.member_nonce);
        let mut ask = ask;
        if !revealed {
            ask.nonce = None;
            ask.member_nonce = None;
        }
        self.asks.insert(
            id,
            SeenAsk {
                ask,
                instance: instance.to_owned(),
                origin,
                first_ms: now,
                ttl_ms: me.ttl_ms,
                ack,
                _ack_announcement: announcement,
                shown: false,
                away: None,
            },
        );
    }

    /// Announces to `id` that it was not let in. Hands back the answers that
    /// went.
    pub fn say_no(&mut self, me: &Member<'_>, id: &str, ack: JoinAck, now: u64) -> Vec<No> {
        let mut gone = self.expire_nos(now);
        if self.nos.iter().any(|n| n.id == id && n.ack != ack) {
            gone.extend(self.nos.extract_if(.., |n| n.id == id));
        }
        // An old one with the same name goes before the new one comes.
        gone.iter_mut().for_each(|n| n._announcement = None);
        if self.nos.len() < MAX_NOS && !self.nos.iter().any(|n| n.ack == ack) {
            let announcement = me
                .answer(id, &ack)
                .and_then(|a| me.advertiser?.announce(&a).ok());
            self.nos.push(No {
                id: id.to_owned(),
                ack,
                until_ms: now.saturating_add(NO_TTL_MS),
                _announcement: announcement,
            });
        }
        gone
    }
}

/// Id of a join request: its signing key, hex (SYNC-015).
pub fn join_request_id(key: &[u8; 32]) -> String {
    key.iter().map(|b| format!("{b:02x}")).collect()
}

/// [`instance_name`] with a tag after the short id, for this device's
/// other announcements of the same type (SYNC-015).
pub fn tagged_instance(name: &str, device_id: &str, tag: &str) -> String {
    format!("{}-{tag}", instance_name(name, device_id))
}

/// A DNS-SD instance name: the device name and a short id, ≤ 63 bytes.
pub(super) fn instance_name(name: &str, device_id: &str) -> String {
    let short: String = device_id
        .chars()
        .rev()
        .take(6)
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .collect();
    let mut base: String = name
        .chars()
        .filter(|c| !c.is_control() && *c != '.')
        .collect();
    while base.len() > 50 {
        base.pop();
    }
    let base = base.trim();
    if base.is_empty() {
        format!("Kinolune {short}")
    } else {
        format!("{base} {short}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tries_run_out_per_address_and_come_back() {
        let mut tries = Tries::default();
        for _ in 0..join_proto::MAX_TRIES_PER_ORIGIN {
            assert!(tries.take("10.0.0.1", 1_000));
        }
        assert!(!tries.take("10.0.0.1", 1_000));
        assert!(tries.take("10.0.0.2", 1_000), "not for the others");
        for n in 0..join_proto::MAX_TRIES {
            tries.take(&format!("host {n}"), 2_000);
        }
        assert!(!tries.take("one more", 2_000), "nor many addresses");
        assert!(tries.take("10.0.0.1", 2_000 + join_proto::TRIES_WINDOW_MS));
    }
}
