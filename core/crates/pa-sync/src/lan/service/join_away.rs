// SPDX-License-Identifier: MPL-2.0
//! Joining away from home on both sides (SUB-043): the frames of
//! [`crate::lan::join_away`] through the mailbox of the account.
//!
//! The network is the app's, as for the remote ([`super::away`]): it holds
//! the event stream, also on a device without a family, hands in what came
//! ([`SyncService::join_away_frame`]) and posts what the core makes
//! ([`ServiceEvent::JoinAway`]). Only this way asks `Entitlements`
//! ([`Feature::CloudSync`]); at home nothing does.

use std::sync::Arc;

use pa_pairing::DeviceKind;
use pa_pairing::pair::{Invitation, Inviter, Joiner, PairMessage};
use pa_runtime::{Entitlements, Feature};
use serde::{Deserialize, Serialize};

use super::own::{OwnFamily, OwnSearch, refused_device};
use super::{
    Inner, JoinAck, JoinAsk, Result, SeenAsk, ServiceError, ServiceEvent, State, SyncService,
    join_request_id, kind_of, lock, now_ms,
};
use crate::hlc::is_valid_device_id;
use crate::lan::join as join_proto;
use crate::lan::join_away::{Answered, Asker, Frame, Member, Step};

/// After the first answer another family has this long to answer, too.
const ANSWERS_MS: u64 = 1_500;
/// Answers kept of one request.
const MAX_ANSWERS: usize = 16;
/// Where the requests of the account come from, for the limits.
const ORIGIN: &str = "account";

/// The device of the account that asks, as our backend knows it: with «Нет,
/// не я» the app can sign that one out.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AwayDevice {
    pub device: String,
    pub platform: Option<String>,
}

/// A request as a new device made it.
pub(super) struct AwaySearch {
    asker: Asker,
    expires_ms: u64,
    first_answer_ms: Option<u64>,
    /// Who answered, by its id on the event stream.
    answers: Vec<(String, Answered)>,
    /// The family it was revealed to.
    asked: Option<String>,
    confirmed: bool,
    /// The first message of the device that let this one in.
    opened: Option<(usize, PairMessage)>,
    joiner: Option<(usize, Joiner)>,
    no: bool,
}

/// A request as a device of the family sees it.
pub(super) struct AwayMember {
    member: Member,
    from: String,
    device: AwayDevice,
    first_ms: u64,
    until_ms: u64,
    pair: Option<(Inviter, JoinAsk)>,
}

/// The body of `POST /v1/sync/join`.
#[derive(Serialize)]
struct Post<'a> {
    #[serde(skip_serializing_if = "Option::is_none")]
    to: Option<&'a [String]>,
    frame: &'a Frame,
}

/// `event: join`. The backend adds who sent it.
#[derive(Deserialize)]
struct Came {
    from: String,
    device: String,
    #[serde(default)]
    platform: Option<String>,
    frame: Frame,
}

impl State {
    fn expire_away(&mut self, now: u64) {
        self.away_in.retain(|_, m| m.until_ms > now);
    }

    fn away(&mut self) -> Option<&mut AwaySearch> {
        self.finding.as_mut()?.away.as_mut()
    }
}

impl Inner {
    /// Whether the mailbox is there for this device. It asks nobody at home.
    fn away_joins(&self) -> bool {
        let entitlements: Arc<dyn Entitlements> = self.entitlements();
        entitlements.allows(Feature::CloudSync)
    }

    fn post_join(&self, to: Option<&str>, frame: &Frame) {
        let to = to.map(|t| [t.to_owned()]);
        let body = Post {
            to: to.as_ref().map(<[String; 1]>::as_slice),
            frame,
        };
        match serde_json::to_string(&body) {
            Ok(body) => self.emit(&ServiceEvent::JoinAway(body)),
            Err(e) => tracing::warn!(error = %e, "join: frame not made"),
        }
    }

    // The new device.

    /// Asks everybody of the account, once per request.
    pub(super) fn away_ask(&self) -> Result<()> {
        let now = now_ms();
        {
            let mut state = lock(&self.state);
            let Some(finding) = state.finding.as_mut() else {
                return Ok(());
            };
            if finding.away.as_ref().is_some_and(|a| a.expires_ms > now) {
                return Ok(());
            }
            finding.away = None;
        }
        if !self.away_joins() {
            return Ok(());
        }
        let asker = Asker::new(
            &self.identity.get(),
            &self.config.name,
            kind_of(self.config.class),
        )?;
        let frame = asker.ask();
        {
            let mut state = lock(&self.state);
            let Some(finding) = state.finding.as_mut() else {
                return Ok(());
            };
            finding.away = Some(AwaySearch {
                asker,
                expires_ms: now.saturating_add(self.config.ask_ttl_ms()),
                first_answer_ms: None,
                answers: Vec::new(),
                asked: None,
                confirmed: false,
                opened: None,
                joiner: None,
                no: false,
            });
        }
        self.post_join(None, &frame);
        Ok(())
    }

    /// The families that answered, when all had the time to.
    pub(super) fn away_families(&self) -> Vec<OwnFamily> {
        let mut state = lock(&self.state);
        let Some(away) = state.away() else {
            return Vec::new();
        };
        let waited = away
            .first_answer_ms
            .is_some_and(|t| now_ms().saturating_sub(t) >= ANSWERS_MS);
        if !waited {
            return Vec::new();
        }
        let mut out: Vec<OwnFamily> = Vec::new();
        for (_, a) in &away.answers {
            match out.iter_mut().find(|f| f.family_id == a.family_id) {
                Some(f) => f.devices.push(a.name.clone()),
                None => out.push(OwnFamily {
                    family_id: a.family_id.clone(),
                    devices: vec![a.name.clone()],
                    away: true,
                    server_id: None,
                }),
            }
        }
        out
    }

    /// Tells the devices of `family` who asks.
    pub(super) fn away_reveal(&self, family: &str) {
        let frames: Vec<(String, Frame)> = {
            let mut state = lock(&self.state);
            let Some(away) = state.away() else { return };
            if away.asked.is_some() {
                return;
            }
            away.asked = Some(family.to_owned());
            away.answers
                .iter()
                .filter(|(_, a)| a.family_id == family)
                .map(|(peer, a)| (peer.clone(), a.reveal()))
                .collect()
        };
        for (peer, frame) in frames {
            self.post_join(Some(&peer), &frame);
        }
    }

    /// The revealed request as the new device shows it.
    pub(super) fn away_asking(&self) -> Option<OwnSearch> {
        let now = now_ms();
        let mut state = lock(&self.state);
        let away = state.away()?;
        let asked = away.asked.clone()?;
        let mut of = away.answers.iter().filter(|(_, a)| a.family_id == asked);
        let (_, first) = of.next()?;
        let family = OwnFamily {
            family_id: asked.clone(),
            devices: std::iter::once(first)
                .chain(of.map(|(_, a)| a))
                .map(|a| a.name.clone())
                .collect(),
            away: true,
            server_id: None,
        };
        if away.no {
            state.finding.as_mut()?.away = None;
            state.finding.as_mut()?.refuse(family.clone());
            return Some(OwnSearch::Refused(family));
        }
        if away.expires_ms <= now {
            // Asked again by the next step.
            state.finding.as_mut()?.away = None;
            return None;
        }
        Some(OwnSearch::Asking {
            pictures: first.ask.picture_ids(),
            short_code: None,
            confirm: !away.confirmed,
            expires_ms: away.expires_ms,
            family,
        })
    }

    pub(super) fn away_confirm(self: &Arc<Self>) {
        {
            let mut state = lock(&self.state);
            let Some(away) = state.away().filter(|a| a.asked.is_some()) else {
                return;
            };
            away.confirmed = true;
        }
        self.away_answer_pair();
    }

    /// Both sides have tapped: the new device answers the invitation.
    fn away_answer_pair(self: &Arc<Self>) {
        let out = {
            let mut state = lock(&self.state);
            let Some(away) = state.away() else { return };
            if !away.confirmed || away.joiner.is_some() {
                return;
            }
            let Some((n, hello)) = away.opened.take() else {
                return;
            };
            let Some((peer, answered)) = away.answers.get(n) else {
                return;
            };
            let Some(code) = answered.ask.code() else {
                return;
            };
            let keys = self.identity.get();
            let made = Joiner::start(&keys, &answered.ask.name, answered.ask.kind, &code, None)
                .and_then(|(mut joiner, mine)| {
                    let intro = joiner.intro(&keys, &hello)?;
                    Ok((joiner, [mine, intro]))
                });
            match made {
                Ok((joiner, list)) => {
                    let frame = answered.pair(&list);
                    let peer = peer.clone();
                    away.joiner = Some((n, joiner));
                    frame.map(|f| (peer, f))
                }
                Err(e) => {
                    tracing::warn!(error = %e, "join: invitation away not answered");
                    None
                }
            }
        };
        if let Some((peer, frame)) = out {
            self.post_join(Some(&peer), &frame);
        }
    }

    /// A frame for the request of this new device.
    async fn away_heard(self: &Arc<Self>, from: &str, frame: &Frame) -> bool {
        let joined = {
            let mut state = lock(&self.state);
            let Some(away) = state.away().filter(|a| a.expires_ms > now_ms()) else {
                return false;
            };
            match frame.step {
                Step::Answer => {
                    let known = away.answers.iter().any(|(p, _)| p == from);
                    if known || away.asked.is_some() || away.answers.len() >= MAX_ANSWERS {
                        return false;
                    }
                    let Some(answered) = away.asker.answered(frame) else {
                        return false;
                    };
                    away.answers.push((from.to_owned(), answered));
                    away.first_answer_ms.get_or_insert_with(now_ms);
                    return true;
                }
                Step::No | Step::Pair => {}
                Step::Ask | Step::Reveal => return false,
            }
            // Only from the family it was revealed to. The device behind
            // `from` does not matter: the box proves the family.
            let asked = away.asked.clone();
            let Some(n) = away
                .answers
                .iter()
                .position(|(p, a)| p == from && Some(&a.family_id) == asked.as_ref())
            else {
                return false;
            };
            let answered = &away.answers[n].1;
            if frame.step == Step::No {
                away.no |= answered.is_no(frame);
                return away.no;
            }
            let Some(mut list) = answered.open_pair(frame) else {
                return false;
            };
            if list.len() != 1 {
                return false;
            }
            let message = list.remove(0);
            match away.joiner.take_if(|(of, _)| *of == n) {
                None if away.joiner.is_some() => return false,
                None => {
                    away.opened = Some((n, message));
                    None
                }
                Some((_, joiner)) => Some((joiner.finish(&message), asked)),
            }
        };
        let Some((joined, asked)) = joined else {
            self.away_answer_pair();
            return true;
        };
        match joined {
            // As at home: only the family it asked for.
            Ok(joined) if Some(joined.roster.family_id()) == asked.as_deref() => {
                match self.adopt(joined).await {
                    Ok((inviter, _)) => {
                        if let Some(f) = lock(&self.state).finding.as_mut() {
                            f.joined = Some(inviter);
                        }
                        true
                    }
                    Err(e) => {
                        tracing::warn!(error = %e, "join: family not kept");
                        false
                    }
                }
            }
            Ok(_) => {
                tracing::warn!("join: an invitation of another family was refused");
                false
            }
            Err(e) => {
                tracing::warn!(error = %e, "join: not let in away from home");
                // Asked anew by the next step.
                if let Some(f) = lock(&self.state).finding.as_mut() {
                    f.away = None;
                }
                false
            }
        }
    }

    // The family.

    fn away_asked(&self, came: &Came) -> bool {
        let now = now_ms();
        let answer = {
            let mut state = lock(&self.state);
            // Two devices alone, both looking: the larger id asks.
            if state.finding.is_some() && came.from.as_str() < self.identity.device_id() {
                return false;
            }
            state.expire_away(now);
            if let Some(known) = state.away_in.get(&came.frame.id) {
                // Sent twice: the same answer, no new try.
                known.member.answer()
            } else {
                if state.away_in.len() >= join_proto::MAX_KNOWN
                    || !state.requests.tries.take(ORIGIN, now)
                {
                    tracing::warn!("join: too many requests of the account");
                    return false;
                }
                let (secret, family) = (self.join_secret(&state), self.own_family_id(&state));
                let member = Member::new(&secret, &came.frame, &family, &self.config.name);
                let Some(member) = member else { return false };
                let answer = member.answer();
                state.away_in.insert(
                    came.frame.id.clone(),
                    AwayMember {
                        member,
                        from: came.from.clone(),
                        device: AwayDevice {
                            device: came.device.clone(),
                            platform: came.platform.clone(),
                        },
                        first_ms: now,
                        until_ms: now.saturating_add(self.config.ask_ttl_ms()),
                        pair: None,
                    },
                );
                answer
            }
        };
        self.post_join(Some(&came.from), &answer);
        true
    }

    fn away_revealed(&self, came: &Came) -> bool {
        let now = now_ms();
        let id = &came.frame.id;
        let (again, no, changed) = {
            let mut state = lock(&self.state);
            state.expire_away(now);
            let family = self.own_family_id(&state);
            let Some(m) = state.away_in.get(id).filter(|m| m.from == came.from) else {
                return false;
            };
            let Some(ask) = m.member.revealed(&came.frame, &family) else {
                tracing::warn!("join: a request away that does not match its commitment");
                return false;
            };
            if ask.device_id == self.identity.device_id() {
                return false;
            }
            let key = join_request_id(&ask.key);
            let first_ms = m.first_ms;
            let member = state
                .family
                .as_ref()
                .is_some_and(|f| f.roster().is_active(&ask.key));
            if state.requests.refused.contains_key(&key)
                || state.requests.declined.get(&key).is_some_and(|t| *t > now)
            {
                let no = state.away_in.remove(id).and_then(|m| m.member.no());
                (None, no, false)
            } else if member {
                // It was let in, and the last message was lost: its key is
                // the one the user allowed.
                (Some(ask), None, false)
            } else {
                let before = state.requests.shown_codes();
                let waiting = state
                    .requests
                    .asks
                    .values()
                    .filter(|s| s.origin == ORIGIN)
                    .count();
                if !state.requests.asks.contains_key(&key)
                    && (waiting >= join_proto::MAX_PENDING
                        || state.requests.asks.len() >= join_proto::MAX_KNOWN)
                {
                    return false;
                }
                let ack = JoinAck {
                    commitment: ask.commitment,
                    member_nonce: ask.member_nonce.unwrap_or_default(),
                    pictures: true,
                    no: false,
                };
                let old = state.requests.asks.insert(
                    key,
                    SeenAsk {
                        ask,
                        instance: String::new(),
                        origin: ORIGIN.to_owned(),
                        first_ms,
                        ttl_ms: self.config.ask_ttl_ms(),
                        ack,
                        _ack_announcement: None,
                        shown: false,
                        away: Some(id.clone()),
                    },
                );
                let dropped = state.requests.promote(now);
                let changed = state.requests.shown_codes() != before;
                drop(state);
                drop((old, dropped));
                (None, None, changed)
            }
        };
        if let Some(no) = no {
            self.post_join(Some(&came.from), &no);
        }
        if let Some(ask) = again {
            return self.away_invite(id, ask).is_ok();
        }
        if changed {
            self.emit(&ServiceEvent::JoinRequestsChanged);
        }
        true
    }

    /// One tap «Да, это я»: opens the pairing for the key of `ask` only.
    pub(super) fn away_invite(&self, id: &str, ask: JoinAsk) -> Result<()> {
        self.found_family()?;
        let gone = || ServiceError::new("expired", "the request is no longer open");
        let code = ask.code().ok_or_else(gone)?;
        let mut invitation = Invitation::with_code(code, now_ms());
        let (inviter, hello) = Inviter::start(&mut invitation, now_ms())?;
        let (to, frame) = {
            let mut state = lock(&self.state);
            let m = state.away_in.get_mut(id).ok_or_else(gone)?;
            // The tap comes late in the life of a request: the rest is quick,
            // but gets its own time.
            m.until_ms = now_ms().saturating_add(self.config.ask_ttl_ms());
            let frame = m.member.pair(&[hello]).ok_or_else(gone)?;
            m.pair = Some((inviter, ask));
            (m.from.clone(), frame)
        };
        self.post_join(Some(&to), &frame);
        Ok(())
    }

    /// «Нет, не я» goes to the new device.
    pub(super) fn away_no(&self, id: &str) {
        let out = {
            let mut state = lock(&self.state);
            state
                .away_in
                .remove(id)
                .and_then(|m| Some((m.from.clone(), m.member.no()?)))
        };
        if let Some((to, frame)) = out {
            self.post_join(Some(&to), &frame);
        }
    }

    /// The new device answered the invitation: it gets the family.
    async fn away_admit(self: &Arc<Self>, came: &Came) -> bool {
        let taken = {
            let mut state = lock(&self.state);
            state.expire_away(now_ms());
            state
                .away_in
                .get_mut(&came.frame.id)
                .filter(|m| m.from == came.from)
                .and_then(|m| {
                    let list = m.member.open_pair(&came.frame)?;
                    // Once: a second answer finds nothing.
                    Some((list, m.pair.take()?))
                })
        };
        let Some((list, (mut inviter, ask))) = taken else {
            return false;
        };
        let [hello, intro] = list.as_slice() else {
            return false;
        };
        let admitted = (|| {
            inviter.receive_hello(hello)?;
            let request = inviter.open_intro(intro)?;
            if request.device_id != ask.device_id || request.keys.sign != ask.key {
                return Err(pa_pairing::Error::Refused("not the allowed device".into()));
            }
            let _io = lock(&self.family_io);
            let mut family = self.family_copy().ok_or(pa_pairing::Error::Expired)?;
            let (_, welcome) = inviter.welcome(&mut family, &request, now_ms())?;
            // Before anything is saved: a welcome that does not fit leaves
            // no device nobody can reach.
            let frame = lock(&self.state)
                .away_in
                .get(&came.frame.id)
                .and_then(|m| m.member.pair(&[welcome]))
                .ok_or(pa_pairing::Error::Invalid("size of the family"))?;
            self.save_family(&family)
                .map_err(|e| pa_pairing::Error::Io(std::io::Error::other(e.message)))?;
            lock(&self.state).family = Some(family);
            Ok((request, frame))
        })();
        match admitted {
            Ok((request, frame)) => {
                self.post_join(Some(&came.from), &frame);
                self.emit(&ServiceEvent::Paired {
                    device_id: request.device_id,
                    name: request.name,
                });
                self.note_members();
                if let Err(e) = self.restart().await {
                    tracing::warn!(error = %e, "sync: node not started after pairing");
                }
                self.emit(&ServiceEvent::DevicesChanged);
                true
            }
            Err(e) => {
                tracing::warn!(error = %e, "join: a device away was not let in");
                self.emit(&ServiceEvent::PairingFailed {
                    reason: e.to_string(),
                });
                false
            }
        }
    }

    async fn away_join_frame(self: &Arc<Self>, json: &str) -> bool {
        let Ok(came) = serde_json::from_str::<Came>(json) else {
            return false;
        };
        let ours = came.from == self.identity.device_id();
        if ours || !is_valid_device_id(&came.from) || !came.frame.is_known() {
            return false;
        }
        let mine = lock(&self.state)
            .away()
            .is_some_and(|a| a.asker.id() == came.frame.id);
        match came.frame.step {
            _ if mine => self.away_heard(&came.from, &came.frame).await,
            Step::Ask if self.away_joins() => self.away_asked(&came),
            Step::Reveal => self.away_revealed(&came),
            Step::Pair => self.away_admit(&came).await,
            Step::Ask | Step::Answer | Step::No => false,
        }
    }

    /// Whom the account knows the request `id` from.
    pub(super) fn away_device(state: &State, id: &str) -> Option<AwayDevice> {
        state.away_in.get(id).map(|m| m.device.clone())
    }

    /// Remembers «Нет, не я» for the whole family.
    pub(super) fn refuse(&self, id: &str, name: &str, kind: DeviceKind) {
        let device = refused_device(id, name, kind);
        if let Err(e) = self.library.refuse_device(id, Some(&device)) {
            tracing::warn!(error = %e, "join: refusal not kept");
        }
        self.load_refused();
        self.flush.notify_one();
    }
}

impl SyncService {
    /// A frame of joining that came on the event stream of the account
    /// (`event: join`, its JSON). `false`: not taken.
    pub fn join_away_frame(&self, json: &str) -> bool {
        self.rt().block_on(self.inner.away_join_frame(json))
    }
}
