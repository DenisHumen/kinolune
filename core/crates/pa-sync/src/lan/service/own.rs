// SPDX-License-Identifier: MPL-2.0
//! The devices of one person find each other (SUB-043, ADR-0263).
//!
//! A new device where the user signed in looks for the others of the same
//! account ([`SyncService::find_own`]) and asks the family it finds to let
//! it in, so the user finds no menu and types no code. The account opens
//! nothing: the tap on the old device does ([`SyncService::join_allow`]).
//!
//! - At home the devices recognize each other by the mark of their account
//!   ([`AccountKey`]) in the announcements of SYNC-015, and the request is
//!   the one of [`super::super::join`]. Our backend hears nothing of it.
//! - Away from home, with Kinolune+, the request goes through the mailbox
//!   of the account ([`super::join_away`]).
//!
//! The rest is what the family remembers: who was not let in
//! ([`crate::refused`]), and who came, told once on every device
//! ([`SyncService::new_devices`]).

use std::collections::{BTreeSet, HashMap, VecDeque};
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use pa_discovery::DiscoveredService;
use pa_pairing::account::is_account;
use pa_pairing::{DeviceKind, Family};

use super::join_away::AwaySearch;
use super::{
    DeviceStatus, Inner, Result, ServiceError, ServiceEvent, State, SyncService, TXT_MEMBER, lock,
    now_ms, offered_family,
};
use crate::lan::join::{
    self as join_proto, AccountKey, JoinAck, PICTURES, TXT_ACCOUNT_MARK, TXT_ACCOUNT_SALT,
    TXT_HAS_SOURCES, TXT_LOOKING,
};
use crate::refused::RefusedDevice;

/// How long a new device looks at home before it asks away from home, too.
pub(super) const HOME_FIRST_MS: u64 = 3_000;
/// How long an answer «no» is announced.
const NO_TTL_MS: u64 = 60_000;
/// Answers «no» announced at once.
const MAX_NOS: usize = 4;
/// New devices kept until the user has seen them.
const MAX_NEWS: usize = 32;

/// The account this device is signed in to, as its announcements use it.
pub(super) struct Account {
    key: AccountKey,
    /// Fresh in every run.
    salt: String,
}

/// A family of the same person.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OwnFamily {
    pub family_id: String,
    /// Names of its devices that are open now.
    pub devices: Vec<String>,
    /// Found through the account, not in this network (Kinolune+).
    pub away: bool,
}

/// What a new device shows while it looks for the others
/// ([`SyncService::find_own_step`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OwnSearch {
    /// Nobody answered since `since_ms` (Unix ms). After some seconds the
    /// app says «Откройте Kinolune на другом своём устройстве». When the
    /// other device looks, too, its question may show on this one
    /// ([`SyncService::join_requests`]).
    Looking { since_ms: u64 },
    /// Two families of this person: the user picks one
    /// ([`SyncService::find_own_choose`]).
    Choose(Vec<OwnFamily>),
    /// Asked `family`: «Подтвердите на …». `pictures` as soon as both
    /// screens can show them, else `short_code` (an older build there).
    /// `confirm`: the user has to say here, too, that they are the same
    /// ([`SyncService::find_own_confirm`]); away from home, and at home
    /// when this device has sources.
    Asking {
        family: OwnFamily,
        pictures: Option<[u8; PICTURES]>,
        short_code: Option<String>,
        confirm: bool,
        expires_ms: u64,
    },
    /// The other device said no. [`SyncService::find_own_again`] asks anew.
    Refused(OwnFamily),
    /// Let in by this device; sync runs.
    Joined(DeviceStatus),
}

/// The search of [`SyncService::find_own`].
pub(super) struct Finding {
    since_ms: u64,
    /// The family the user picked.
    pub(super) chosen: Option<String>,
    refused: Option<OwnFamily>,
    /// The family asked at home.
    asked: Option<OwnFamily>,
    pub(super) away: Option<AwaySearch>,
    pub(super) joined: Option<DeviceStatus>,
    /// What the app was told last.
    told: Option<OwnSearch>,
}

impl Finding {
    pub(super) fn refuse(&mut self, family: OwnFamily) {
        self.refused = Some(family);
    }
}

/// A device that joined the family (SUB-043), told once on every other one.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct NewDevice {
    pub device_id: String,
    pub name: String,
    /// `phone`, `tablet`, `tv`, `desktop`, `server`, `other`.
    pub kind: String,
    pub added_ms: u64,
    /// The name of the device that let it in, if it is still known.
    pub let_in_by: Option<String>,
}

/// `known.json`: the members of the family this device has told the user of.
#[derive(Debug, Default, serde::Serialize, serde::Deserialize)]
struct Known {
    family: String,
    /// Signing keys, hex.
    keys: BTreeSet<String>,
    #[serde(default)]
    news: Vec<NewDevice>,
}

/// New requests answered lately, revealed or not (each is a try at the
/// pictures).
#[derive(Default)]
pub(super) struct Tries(VecDeque<(u64, String)>);

impl Tries {
    /// Counts a try of `origin`; `false`: too many, not answered.
    pub(super) fn take(&mut self, origin: &str, now: u64) -> bool {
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
pub(super) struct No {
    /// The request: names the announcement.
    id: String,
    pub(super) ack: JoinAck,
    until_ms: u64,
    _announcement: Option<pa_discovery::Registration>,
}

/// A family in the announcements of this network that is the same person's.
struct Nearby {
    family: OwnFamily,
    /// It looks, too, and by the rule it asks this device.
    asks_us: bool,
}

impl State {
    /// What an offer says about the account, if the user is signed in.
    pub(super) fn account_txt(
        &self,
        device_id: &str,
        family_id: &str,
        member: bool,
    ) -> Vec<(String, String)> {
        let Some(a) = &self.account else {
            return Vec::new();
        };
        let mut txt = vec![
            (TXT_ACCOUNT_SALT.into(), a.salt.clone()),
            (
                TXT_ACCOUNT_MARK.into(),
                a.key.mark(&a.salt, device_id, family_id, member),
            ),
        ];
        if !member && self.finding.is_some() {
            txt.push((TXT_LOOKING.into(), "1".into()));
        }
        if !member && self.has_sources {
            txt.push((TXT_HAS_SOURCES.into(), "1".into()));
        }
        txt
    }

    /// Whether the offer `s` is of a device signed in to the same account.
    pub(super) fn same_person(&self, s: &DiscoveredService) -> bool {
        let member = s.txt.get(TXT_MEMBER).is_some();
        self.account
            .as_ref()
            .is_some_and(|a| a.key.knows(member, |k| s.txt.get(k)))
    }

    /// Whether so many devices were not let in lately that no further one is
    /// shown ([`join_proto::MAX_REFUSALS`]).
    pub(super) fn asked_too_often(&self, now: u64) -> bool {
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

    pub(super) fn expire_nos(&mut self, now: u64) -> Vec<No> {
        self.nos.extract_if(.., |n| n.until_ms <= now).collect()
    }
}

impl Inner {
    /// The families of the same person in this network.
    fn nearby_own(&self) -> Vec<Nearby> {
        let all = self.families_nearby();
        let Some(mdns) = lock(&self.mdns).clone() else {
            return Vec::new();
        };
        let offers = mdns
            .discovery
            .services_of(pa_discovery::ServiceKind::Pairing);
        let state = lock(&self.state);
        let me = self.identity.device_id();
        all.into_iter()
            .filter(|f| f.own)
            .map(|f| {
                // Both look: the one without sources asks; when they are
                // equal, the one with the larger id.
                let asks_us = offers.iter().any(|s| {
                    offered_family(s) == Some(f.family_id.as_str())
                        && s.txt.get(TXT_LOOKING).is_some()
                        && state.same_person(s)
                        && {
                            let theirs = s.txt.get(TXT_HAS_SOURCES).is_some();
                            let id = s.txt.get("id").unwrap_or_default();
                            match (state.has_sources, theirs) {
                                (true, false) => true,
                                (false, true) => false,
                                _ => id > me,
                            }
                        }
                });
                Nearby {
                    family: OwnFamily {
                        family_id: f.family_id,
                        devices: f.devices,
                        away: false,
                    },
                    asks_us,
                }
            })
            .collect()
    }

    fn set_account(self: &Arc<Self>, account_id: Option<&str>) -> Result<()> {
        let key = account_id.and_then(AccountKey::new);
        {
            let mut state = lock(&self.state);
            if state.account.as_ref().map(|a| &a.key) == key.as_ref() {
                return Ok(());
            }
            state.account = match key {
                None => None,
                Some(key) => {
                    let mut salt = [0u8; 8];
                    getrandom::fill(&mut salt)
                        .map_err(|e| ServiceError::new("pairing", e.to_string()))?;
                    Some(Account {
                        key,
                        salt: join_proto::to_hex(&salt),
                    })
                }
            };
        }
        self.offer_anew();
        Ok(())
    }

    /// The announced offer says something else now.
    pub(super) fn offer_anew(self: &Arc<Self>) {
        let (paired, old) = {
            let mut state = lock(&self.state);
            let paired = Self::paired(&state);
            // Taken out only when it is made again: what a family member
            // answers is compared first.
            (paired, if paired { None } else { state.solo.take() })
        };
        // Unannounced outside the lock (a goodbye waits for the daemon).
        drop(old);
        if paired {
            self.answer_lone();
        } else {
            self.announce_solo();
        }
    }

    fn find_own(self: &Arc<Self>) -> Result<()> {
        {
            let mut state = lock(&self.state);
            if Self::paired(&state) {
                return Err(ServiceError::new(
                    "already_paired",
                    "this device already has paired devices",
                ));
            }
            if state.account.is_none() {
                return Err(ServiceError::new("no_account", "not signed in"));
            }
            state.finding = Some(Finding {
                since_ms: now_ms(),
                chosen: None,
                refused: None,
                asked: None,
                away: None,
                joined: None,
                told: None,
            });
        }
        self.offer_anew();
        Ok(())
    }

    fn find_own_stop(self: &Arc<Self>) {
        let (finding, asking) = {
            let mut state = lock(&self.state);
            let finding = state.finding.take();
            let asked = finding.as_ref().is_some_and(|f| f.asked.is_some());
            (finding, if asked { state.asking.take() } else { None })
        };
        drop(asking);
        if finding.is_some_and(|f| f.joined.is_none()) {
            self.offer_anew();
        }
    }

    async fn find_own_step(
        self: &Arc<Self>,
        timeout: Duration,
        hint: Option<SocketAddr>,
    ) -> Result<OwnSearch> {
        let deadline = tokio::time::Instant::now() + timeout;
        loop {
            let now = self.find_own_once(hint).await?;
            let last = tokio::time::Instant::now() >= deadline;
            {
                let mut state = lock(&self.state);
                let Some(finding) = state.finding.as_mut() else {
                    // Joined, or stopped meanwhile.
                    return Ok(now);
                };
                if last || finding.told.as_ref() != Some(&now) {
                    finding.told = Some(now.clone());
                    return Ok(now);
                }
            }
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
    }

    async fn find_own_once(self: &Arc<Self>, hint: Option<SocketAddr>) -> Result<OwnSearch> {
        let (since_ms, asked, no) = {
            let mut state = lock(&self.state);
            let paired = Self::paired(&state);
            let no = state.asking.as_ref().is_some_and(|a| a.no);
            let Some(finding) = state.finding.as_mut() else {
                return Err(ServiceError::new("expired", "not looking"));
            };
            if let Some(device) = finding.joined.clone() {
                state.finding = None;
                return Ok(OwnSearch::Joined(device));
            }
            if paired {
                // By a code or a tap on this device meanwhile.
                state.finding = None;
                return Err(ServiceError::new(
                    "already_paired",
                    "this device already has paired devices",
                ));
            }
            if let Some(family) = &finding.refused {
                return Ok(OwnSearch::Refused(family.clone()));
            }
            (finding.since_ms, finding.asked.clone(), no)
        };
        let asked = match asked {
            Some(family) if self.asks_us_now(&family.family_id) => {
                self.take_back();
                None
            }
            asked => asked,
        };
        if let Some(family) = asked {
            if no {
                let old = {
                    let mut state = lock(&self.state);
                    if let Some(f) = state.finding.as_mut() {
                        f.asked = None;
                        f.refused = Some(family.clone());
                    }
                    state.asking.take()
                };
                drop(old);
                return Ok(OwnSearch::Refused(family));
            }
            match self.join_ask_wait(Duration::ZERO, hint).await {
                Ok(Some(device)) => {
                    lock(&self.state).finding = None;
                    return Ok(OwnSearch::Joined(device));
                }
                Ok(None) => return Ok(self.asking(family)),
                // It ran out: asked again below, as long as the user looks.
                Err(e) if e.code == "expired" => {
                    if let Some(f) = lock(&self.state).finding.as_mut() {
                        f.asked = None;
                    }
                }
                Err(e) => return Err(e),
            }
        }
        if let Some(shown) = self.away_asking() {
            return Ok(shown);
        }

        let chosen = lock(&self.state)
            .finding
            .as_ref()
            .and_then(|f| f.chosen.clone());
        let home = self.nearby_own();
        let asks_us = home.iter().any(|n| n.asks_us);
        let mut found: Vec<OwnFamily> = home
            .into_iter()
            .filter(|n| !n.asks_us)
            .map(|n| n.family)
            .collect();
        if found.is_empty() && !asks_us && now_ms().saturating_sub(since_ms) >= HOME_FIRST_MS {
            self.away_ask()?;
        }
        for f in self.away_families() {
            if !found.iter().any(|h| h.family_id == f.family_id) {
                found.push(f);
            }
        }
        if let Some(chosen) = &chosen {
            found.retain(|f| f.family_id == *chosen);
        }
        match found.len() {
            0 => Ok(OwnSearch::Looking { since_ms }),
            1 => {
                let family = found.remove(0);
                if family.away {
                    self.away_reveal(&family.family_id);
                    return Ok(self
                        .away_asking()
                        .unwrap_or(OwnSearch::Looking { since_ms }));
                }
                self.join_ask(&family.family_id)?;
                {
                    let mut state = lock(&self.state);
                    if state.finding.is_none() {
                        // BUG-675: the user left while the question was being
                        // asked, and [`Self::find_own_stop`] saw none yet.
                        let asking = state.asking.take();
                        drop(state);
                        drop(asking);
                        return Err(ServiceError::new("expired", "not looking"));
                    }
                    let hold = state.has_sources;
                    if let Some(a) = state.asking.as_mut() {
                        a.hold = hold;
                    }
                    if let Some(f) = state.finding.as_mut() {
                        f.asked = Some(family.clone());
                    }
                }
                Ok(self.asking(family))
            }
            _ => Ok(OwnSearch::Choose(found)),
        }
    }

    /// The device asked at home looks, too, by now, and is the one to ask:
    /// two questions with different pictures would be open.
    fn asks_us_now(&self, family_id: &str) -> bool {
        self.nearby_own()
            .iter()
            .any(|n| n.asks_us && n.family.family_id == family_id)
    }

    /// Withdraws this device's request; it goes on looking.
    fn take_back(self: &Arc<Self>) {
        let old = {
            let mut state = lock(&self.state);
            if let Some(f) = state.finding.as_mut() {
                f.asked = None;
            }
            state.asking.take()
        };
        // Unannounced outside the lock.
        drop(old);
        self.offer_anew();
    }

    /// The open request at home as the new device shows it.
    fn asking(&self, family: OwnFamily) -> OwnSearch {
        let state = lock(&self.state);
        let ask = state.asking.as_ref();
        let pictures = ask.and_then(|a| a.ask.picture_ids());
        OwnSearch::Asking {
            family,
            pictures,
            short_code: ask
                .and_then(|a| a.ask.short_code())
                .filter(|_| pictures.is_none()),
            confirm: ask.is_some_and(|a| a.hold),
            expires_ms: ask.map_or(0, |a| a.expires_ms),
        }
    }

    /// The device `id` is told that it was not let in.
    pub(super) fn announce_no(&self, id: &str, ack: JoinAck) {
        let now = now_ms();
        let mdns = lock(&self.mdns).clone();
        let gone = {
            let mut state = lock(&self.state);
            let mut gone = state.expire_nos(now);
            if state.nos.iter().any(|n| n.id == id && n.ack != ack) {
                gone.extend(state.nos.extract_if(.., |n| n.id == id));
            }
            // An old one with the same name goes before the new one comes.
            gone.iter_mut().for_each(|n| n._announcement = None);
            if state.nos.len() >= MAX_NOS || state.nos.iter().any(|n| n.ack == ack) {
                gone
            } else {
                let announcement = self
                    .ack_announcement(id, &ack, mdns.as_deref())
                    .and_then(|a| mdns.as_ref()?.advertiser.announce(&a).ok());
                state.nos.push(No {
                    id: id.to_owned(),
                    ack,
                    until_ms: now.saturating_add(NO_TTL_MS),
                    _announcement: announcement,
                });
                gone
            }
        };
        drop(gone);
    }

    /// Reads from the library who was not let in, and closes open questions
    /// about them.
    pub(super) fn load_refused(&self) {
        let refused: HashMap<String, u64> = self
            .library
            .refused_devices()
            .into_iter()
            .map(|d| (d.key, d.at_ms))
            .collect();
        let gone = {
            let mut state = lock(&self.state);
            if state.refused == refused {
                return;
            }
            state.refused = refused;
            let ids: Vec<String> = state
                .asks
                .keys()
                .filter(|id| state.refused.contains_key(*id))
                .cloned()
                .collect();
            let gone: Vec<_> = ids.iter().filter_map(|id| state.asks.remove(id)).collect();
            (gone, super::promote_asks(&mut state, now_ms()))
        };
        if !gone.0.is_empty() {
            self.emit(&ServiceEvent::JoinRequestsChanged);
        }
        drop(gone);
    }

    fn known_path(&self) -> std::path::PathBuf {
        self.config.dir.join("known.json")
    }

    fn read_known(&self) -> Option<Known> {
        serde_json::from_slice(&std::fs::read(self.known_path()).ok()?).ok()
    }

    fn write_known(&self, known: &Known) {
        let path = self.known_path();
        let part = path.with_extension("part");
        let done = serde_json::to_vec(known)
            .map_err(std::io::Error::from)
            .and_then(|b| std::fs::write(&part, b))
            .and_then(|()| std::fs::rename(&part, &path));
        if let Err(e) = done {
            tracing::warn!(error = %e, "sync: known.json not saved");
        }
    }

    /// Notes who is in the family now; whoever this device did not let in
    /// itself and did not find here when it came is news. An install from
    /// before this file starts with everybody known.
    pub(super) fn note_members(&self) {
        let Some(family) = self.family_copy() else {
            return;
        };
        let mine = self.identity.public().sign;
        let _file = lock(&self.known_file);
        let before = self.read_known().filter(|k| k.family == family.family_id());
        let first = before.is_none();
        let mut known = before.unwrap_or_else(|| Known {
            family: family.family_id().to_owned(),
            ..Known::default()
        });
        let (mut changed, mut news) = (first, false);
        for m in family.roster().active() {
            if !known.keys.insert(join_proto::to_hex(&m.keys.sign)) {
                continue;
            }
            changed = true;
            let account = is_account(&m.device_id);
            if first || m.sponsor == mine || m.keys.sign == mine || account {
                continue;
            }
            news = true;
            known.news.push(NewDevice {
                device_id: m.device_id.clone(),
                name: m.name.clone(),
                kind: m.kind.as_str().to_owned(),
                added_ms: m.added_ms,
                // Through the account (SUB-051): no device to name.
                let_in_by: family
                    .roster()
                    .member(&m.sponsor)
                    .filter(|s| !is_account(&s.device_id))
                    .map(|s| s.name.clone()),
            });
        }
        let over = known.news.len().saturating_sub(MAX_NEWS);
        known.news.drain(..over);
        if changed {
            self.write_known(&known);
        }
        if news {
            self.emit(&ServiceEvent::NewDevices);
        }
    }

    fn new_devices(&self) -> Vec<NewDevice> {
        let Some(family) = self.family_copy() else {
            return Vec::new();
        };
        let _file = lock(&self.known_file);
        let Some(known) = self.read_known() else {
            return Vec::new();
        };
        let here = |id: &str| family.authorize(id).is_ok();
        known
            .news
            .into_iter()
            .filter(|n| known.family == family.family_id() && here(&n.device_id))
            .collect()
    }

    fn new_device_seen(&self, device_id: &str) {
        let _file = lock(&self.known_file);
        if let Some(mut known) = self.read_known() {
            known.news.retain(|n| n.device_id != device_id);
            self.write_known(&known);
        }
    }

    /// Founds the family of this device alone, if it has none yet.
    pub(super) fn found_family(&self) -> Result<()> {
        let founded = {
            let _io = lock(&self.family_io);
            if lock(&self.state).family.is_none() {
                // Its id is the one this device offered (SYNC-015).
                let family = Family::found(
                    self.identity_copy()?,
                    &self.config.name,
                    super::kind_of(self.config.class),
                    now_ms(),
                )?;
                self.save_family(&family)?;
                lock(&self.state).family = Some(family);
                true
            } else {
                false
            }
        };
        if founded {
            self.note_members();
            self.emit(&ServiceEvent::DevicesChanged);
        }
        Ok(())
    }
}

/// What the family remembers of a device it did not let in.
pub(super) fn refused_device(key: &str, name: &str, kind: DeviceKind) -> RefusedDevice {
    RefusedDevice {
        key: key.to_owned(),
        name: name.to_owned(),
        kind: kind.as_str().to_owned(),
        at_ms: now_ms(),
    }
}

impl SyncService {
    /// The account of ours the user is signed in to (its id), `None` after
    /// signing out. Its id never leaves the device: the announcements of
    /// SYNC-015 carry a salted mark of it, which another device of the same
    /// account recognizes. Call it at start and when it changes.
    pub fn set_account(&self, account_id: Option<&str>) -> Result<()> {
        self.inner.set_account(account_id)
    }

    /// A new device looks for the others of its account and asks them to let
    /// it in; call [`Self::find_own_step`] while the screen shows. Fails
    /// with `no_account` before [`Self::set_account`] and with
    /// `already_paired` when this device has others.
    pub fn find_own(&self) -> Result<()> {
        self.inner.find_own()
    }

    /// Goes on looking for up to `timeout`; returns at once when there is
    /// something else to show. `hint`: a member's invitation address when
    /// mDNS cannot see it (tests). `expired`: not looking.
    pub fn find_own_step(&self, timeout: Duration, hint: Option<SocketAddr>) -> Result<OwnSearch> {
        self.rt().block_on(self.inner.find_own_step(timeout, hint))
    }

    /// Two families answered: ask this one.
    pub fn find_own_choose(&self, family_id: &str) {
        if let Some(f) = lock(&self.inner.state).finding.as_mut() {
            f.chosen = Some(family_id.to_owned());
        }
    }

    /// «Да, одинаковые»: the pictures on both screens are the same. Only
    /// then a new device away from home, or one with sources, joins.
    pub fn find_own_confirm(&self) {
        if let Some(a) = lock(&self.inner.state).asking.as_mut()
            && a.ask.is_revealed()
        {
            a.hold = false;
        }
        self.inner.away_confirm();
    }

    /// «Нет» on the pictures or «Спросить снова» after a refusal: the
    /// request is withdrawn, the search starts anew.
    pub fn find_own_again(&self) -> Result<()> {
        self.inner.find_own_stop();
        self.inner.find_own()
    }

    /// The user left the screen: the request is withdrawn.
    pub fn find_own_stop(&self) {
        self.inner.find_own_stop();
    }

    /// Devices the user did not let in, on any device of the family.
    pub fn refused_devices(&self) -> Vec<RefusedDevice> {
        self.inner.library.refused_devices()
    }

    /// Takes the refusal of the device with `key` back: it may ask again.
    pub fn forgive_device(&self, key: &str) -> Result<()> {
        self.inner
            .library
            .refuse_device(key, None)
            .map_err(|e| ServiceError::new("io", e))?;
        lock(&self.inner.state).declined.remove(key);
        self.inner.load_refused();
        self.flush();
        Ok(())
    }

    /// Devices that joined the family and the user was not told of here:
    /// ««MacBook Air» теперь среди ваших устройств». «Это не я» is
    /// [`Self::unpair`], «Понятно» [`Self::new_device_seen`].
    /// [`ServiceEvent::NewDevices`] tells when there is one.
    pub fn new_devices(&self) -> Vec<NewDevice> {
        self.inner.new_devices()
    }

    /// The user has read about `device_id`.
    pub fn new_device_seen(&self, device_id: &str) {
        self.inner.new_device_seen(device_id);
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
