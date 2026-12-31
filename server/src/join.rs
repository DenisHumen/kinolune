// SPDX-License-Identifier: MPL-2.0
//! The server recognises a new device of the same person (SUB-044, ADR
//! «Свой сервер отзывается на аккаунт человека»).
//!
//! A family device whose user is signed in to Kinolune gives this server the
//! key of the account's marks ([`Pairing::set_account_mark`]). A new device
//! signed in to the same account announces such a mark on the LAN (SUB-043);
//! the server, always on, answers it like any open device of the family.
//! The new device then asks to join, and the administrator's page and every
//! open device of the family show who asks and the four pictures. Nobody
//! comes in without a tap.
//!
//! - Says nothing about an account by itself and answers only a mark it
//!   recognises; requests of other devices are not shown here.
//! - Counts requests and refusals with the code of the apps
//!   ([`pa_sync::lan::requests`]), so its limits are theirs.
//! - The device that was let in pairs over the server's own port
//!   (`pa_sync::lan::pair::PATH`), with the key it asked with and no other.
//! - Needs TLS and mDNS: without them the server stays silent.

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::RecvTimeoutError;
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::JoinHandle;
use std::time::Duration;

use axum::Extension;
use axum::extract::{ConnectInfo, Path, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Json, Response};
use pa_discovery::{
    Advertiser, Announcement, DiscoveredService, Discovery, DiscoveryError, MdnsBackend,
    MdnsConfig, Registration, ServiceKind, host_for_id,
};
use pa_pairing::DeviceKind;
use pa_sync::lan::join::{self as join_proto, AccountKey, JoinAck, JoinAsk};
use pa_sync::lan::requests::{Member, Requests, SeenAsk, tagged_instance};
use pa_sync::lan::service::{TXT_MEMBER, offered_family};
use pa_sync::refused::{self, RefusedDevice};
use pa_sync::{Op, OpId};
use serde::Serialize;
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, Principal};
use crate::events::{Events, ServerEvent};
use crate::http::{PeerAddr, admin_only, error};
use crate::name::ServerName;
use crate::pairing::Pairing;
use crate::sync::Hub;

/// Accounts answered at once.
const MAX_OFFERS: usize = 4;
/// Recognised devices remembered at once.
const MAX_RECOGNISED: usize = 64;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn now_ms() -> u64 {
    u64::try_from(crate::sync::now_ms()).unwrap_or(0)
}

/// How the server speaks on the LAN while it watches.
#[derive(Clone)]
struct Net {
    advertiser: Arc<Advertiser>,
    /// The server's own port: new devices pair there.
    port: u16,
}

#[derive(Default)]
struct Watching {
    net: Option<Net>,
    requests: Requests,
    /// New devices of an account known here, and when they were last seen.
    recognised: HashMap<String, u64>,
    offers: Vec<(AccountKey, Registration)>,
    /// The device that was let in, until it has paired.
    invitation: Option<(String, Registration)>,
}

/// The join requests on this server; clones share them.
#[derive(Clone)]
pub struct JoinDesk {
    inner: Arc<Inner>,
}

struct Inner {
    hub: Hub,
    name: ServerName,
    events: Events,
    /// Of the marks this server announces; new in every run.
    salt: String,
    watching: Mutex<Watching>,
}

/// A new device that asks to join the family.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct PairRequest {
    /// Id of the request.
    pub id: String,
    /// The name the device gives itself.
    pub name: String,
    /// `phone`, `tablet`, `tv`, `desktop`, `server` or `other`.
    pub kind: String,
    /// The four pictures the new device shows, each 0..64; absent for an
    /// older build, which shows `code` only.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pictures: Option<Vec<u8>>,
    /// The short code the new device can show, `XXXX-XXXX`.
    pub code: String,
    /// When the request runs out, Unix ms.
    pub expires_ms: u64,
}

/// New devices that ask to join, the one that runs out first in front.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, ToSchema)]
pub struct PairRequests {
    pub requests: Vec<PairRequest>,
}

/// The running LAN watch; [`Watch::stop`] ends it (blocking).
pub(crate) struct Watch {
    desk: JoinDesk,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl Watch {
    /// Stops browsing and withdraws the announcements (blocking).
    pub(crate) fn stop(mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
        let gone = std::mem::take(&mut *lock(&self.desk.inner.watching));
        drop(gone);
    }
}

impl JoinDesk {
    pub(crate) fn new(hub: &Hub, name: &ServerName, events: &Events) -> Self {
        // No randomness: the time will do, the salt is no secret.
        let mut salt = [0u8; 8];
        if getrandom::fill(&mut salt).is_err() {
            salt = now_ms().to_be_bytes();
        }
        Self {
            inner: Arc::new(Inner {
                hub: hub.clone(),
                name: name.clone(),
                events: events.clone(),
                salt: join_proto::to_hex(&salt),
                watching: Mutex::default(),
            }),
        }
    }

    fn pairing(&self) -> &Pairing {
        self.inner.hub.pairing()
    }

    /// Watches the LAN for new devices and answers them; `port`: the
    /// server's own. Blocking.
    pub(crate) fn watch(&self, mdns: &MdnsConfig, port: u16) -> Result<Watch, DiscoveryError> {
        let backend = MdnsBackend::with_config(mdns.clone())?;
        let advertiser = Arc::new(backend.advertiser());
        let discovery = Discovery::new(backend, [self.pairing().device_id()]);
        let news = discovery.subscribe();
        discovery.browse([ServiceKind::Pairing])?;
        lock(&self.inner.watching).net = Some(Net { advertiser, port });
        let stop = Arc::new(AtomicBool::new(false));
        let thread = {
            let (desk, stop) = (self.clone(), Arc::clone(&stop));
            std::thread::Builder::new()
                .name("new-devices".into())
                .spawn(move || {
                    while !stop.load(Ordering::Relaxed) {
                        match news.recv_timeout(Duration::from_millis(500)) {
                            // One look for all that came at once.
                            Ok(_) => while news.try_recv().is_ok() {},
                            Err(RecvTimeoutError::Timeout) => {}
                            Err(RecvTimeoutError::Disconnected) => break,
                        }
                        desk.look(&discovery.services_of(ServiceKind::Pairing));
                    }
                })
                .map_err(|e| DiscoveryError::Mdns(e.to_string()))?
        };
        Ok(Watch {
            desk: self.clone(),
            stop,
            thread: Some(thread),
        })
    }

    /// Takes in what the LAN says now.
    fn look(&self, services: &[DiscoveredService]) {
        let pairing = self.pairing();
        let keys = pairing.account_marks();
        let now = now_ms();
        let mut watching = lock(&self.inner.watching);
        if keys.is_empty() && watching.offers.is_empty() && watching.requests.is_empty() {
            return;
        }
        let Some(net) = watching.net.clone() else {
            return;
        };
        let family = pairing.family_id();
        let shown = watching.requests.shown_codes();

        // New devices signed in to an account known here.
        let mut near: Vec<AccountKey> = Vec::new();
        for s in services {
            if s.txt.get(TXT_MEMBER).is_some() || offered_family(s).is_none_or(|f| f == family) {
                continue;
            }
            let Some(id) = s.txt.get("id") else { continue };
            for key in keys.iter().filter(|k| k.knows(false, |t| s.txt.get(t))) {
                if watching.recognised.len() < MAX_RECOGNISED
                    || watching.recognised.contains_key(id)
                {
                    watching.recognised.insert(id.to_owned(), now);
                }
                if !near.contains(key) && near.len() < MAX_OFFERS {
                    near.push(key.clone());
                }
            }
        }
        watching
            .recognised
            .retain(|_, seen| seen.saturating_add(join_proto::ASK_TTL_MS) > now);
        let gone_offers: Vec<_> = watching
            .offers
            .extract_if(.., |(key, _)| !near.contains(key))
            .collect();
        for key in near {
            if watching.offers.iter().all(|(k, _)| *k != key)
                && let Some(offer) = self.offer(&net, &family, &key, watching.offers.len())
            {
                watching.offers.push((key, offer));
            }
        }

        // Their requests.
        let me = Member {
            name: &self.inner.name.get(),
            device_id: &pairing.device_id(),
            advertiser: Some(&net.advertiser),
            secret: pairing.join_secret(),
            ttl_ms: join_proto::ASK_TTL_MS,
        };
        let mut dropped: Vec<SeenAsk> = Vec::new();
        let mut nos: Vec<(String, JoinAck)> = Vec::new();
        let mut present: HashSet<[u8; 32]> = HashSet::new();
        let mut asked = false;
        for s in services {
            let Ok(ask) = JoinAsk::from_txt(|k| s.txt.get(k)) else {
                continue;
            };
            if ask.family_id != family
                || pairing.is_active(&ask.device_id)
                || !watching.recognised.contains_key(&ask.device_id)
            {
                continue;
            }
            present.insert(ask.key);
            if !std::mem::replace(&mut asked, true) {
                let refused = self.inner.hub.refused_devices();
                dropped.extend(watching.requests.set_refused(refused));
            }
            let from = (s.instance.as_str(), s.primary_address());
            watching
                .requests
                .note(&me, from, ask, now, &mut dropped, &mut nos);
        }
        dropped.extend(
            watching
                .requests
                .remove(|a| !present.contains(&a.key) || pairing.is_active(&a.device_id)),
        );
        dropped.extend(watching.requests.promote(now));
        let mut gone_nos = watching.requests.expire_nos(now);
        for (id, no) in nos {
            gone_nos.extend(watching.requests.say_no(&me, &id, no, now));
        }
        let invitation = watching
            .invitation
            .take_if(|(device, _)| !pairing.invites(device));
        let changed = watching.requests.shown_codes() != shown;
        drop(watching);
        // Goodbyes wait for the daemon: outside of the lock.
        drop((gone_offers, dropped, gone_nos, invitation));
        if changed {
            self.changed();
        }
    }

    fn changed(&self) {
        self.inner
            .events
            .publish(ServerEvent::PairRequests(self.list()));
    }

    /// «This family is yours, too», for the devices of one account.
    fn offer(&self, net: &Net, family: &str, key: &AccountKey, n: usize) -> Option<Registration> {
        let id = self.pairing().device_id();
        let mark = key.mark(&self.inner.salt, &id, family, true);
        let txt = vec![
            (
                join_proto::TXT_KIND.into(),
                DeviceKind::Server.as_str().into(),
            ),
            (join_proto::TXT_FAMILY.into(), family.to_owned()),
            (TXT_MEMBER.into(), "1".into()),
            (join_proto::TXT_ACCOUNT_SALT.into(), self.inner.salt.clone()),
            (join_proto::TXT_ACCOUNT_MARK.into(), mark),
        ];
        self.announce(net, &format!("f{n}"), join_proto::ANNOUNCE_PORT, txt)
    }

    fn announce(
        &self,
        net: &Net,
        tag: &str,
        port: u16,
        more: Vec<(String, String)>,
    ) -> Option<Registration> {
        let id = self.pairing().device_id();
        let name = self.inner.name.get();
        let mut txt = vec![
            ("txtvers".into(), "1".into()),
            ("id".into(), id.clone()),
            ("name".into(), name.clone()),
        ];
        txt.extend(more);
        net.advertiser
            .announce(&Announcement {
                kind: ServiceKind::Pairing,
                instance: tagged_instance(&name, &id, tag),
                host: host_for_id(&id),
                port,
                txt,
            })
            .inspect_err(|e| tracing::warn!(error = %e, "join: not announced"))
            .ok()
    }

    /// The questions on screen now.
    pub fn list(&self) -> PairRequests {
        let watching = lock(&self.inner.watching);
        let mut requests: Vec<PairRequest> = watching
            .requests
            .shown()
            .filter_map(|(id, seen)| {
                let ask = seen.ask();
                Some(PairRequest {
                    id: id.to_owned(),
                    name: ask.name.clone(),
                    kind: ask.kind.as_str().to_owned(),
                    pictures: ask.picture_ids().map(|p| p.to_vec()),
                    code: ask.short_code()?,
                    expires_ms: seen.expires_ms(),
                })
            })
            .collect();
        requests.sort_by_key(|r| r.expires_ms);
        PairRequests { requests }
    }

    /// Lets the device of request `id` in; `false`: it runs no more.
    /// Replaces an open invitation. Blocking.
    pub fn allow(&self, id: &str) -> bool {
        let now = now_ms();
        let (seen, net, dropped) = {
            let mut watching = lock(&self.inner.watching);
            let seen = watching.requests.take_shown(id, now);
            (seen, watching.net.clone(), watching.requests.promote(now))
        };
        drop(dropped);
        let (Some(seen), Some(net)) = (seen, net) else {
            return false;
        };
        let ask = seen.ask().clone();
        // First the invitation, then the word about it.
        let old = lock(&self.inner.watching).invitation.take();
        drop(old);
        let open = self.pairing().invite_device(&ask);
        if open {
            let txt = vec![
                ("k".into(), self.pairing().fingerprint()),
                (join_proto::TXT_FOR.into(), ask.device_id.clone()),
            ];
            let invitation = self.announce(&net, "j", net.port, txt);
            lock(&self.inner.watching).invitation = invitation.map(|i| (ask.device_id, i));
        }
        // The answer to the request stays until the invitation is out.
        drop(seen);
        self.changed();
        open
    }

    /// Declines request `id`: the device is told so, and what the family is
    /// to remember comes back ([`Hub::originate`]). Blocking.
    #[must_use]
    pub fn decline(&self, id: &str) -> Option<Op> {
        let now = now_ms();
        let (seen, net, dropped) = {
            let mut watching = lock(&self.inner.watching);
            let shown = watching.requests.shown().any(|(shown, _)| shown == id);
            if !shown {
                return None;
            }
            let seen = watching.requests.decline(id, now);
            (seen, watching.net.clone(), watching.requests.promote(now))
        };
        drop(dropped);
        let seen = seen?;
        let no = seen.answer().clone().refusal();
        let refused = RefusedDevice {
            key: id.to_owned(),
            name: seen.ask().name.clone(),
            kind: seen.ask().kind.as_str().to_owned(),
            at_ms: now,
        };
        // The answer goes first: the refusal has the same name.
        drop(seen);
        if let Some(net) = net {
            let me = Member {
                name: &self.inner.name.get(),
                device_id: &self.pairing().device_id(),
                advertiser: Some(&net.advertiser),
                secret: self.pairing().join_secret(),
                ttl_ms: join_proto::ASK_TTL_MS,
            };
            let gone = lock(&self.inner.watching).requests.say_no(&me, id, no, now);
            drop(gone);
        }
        self.changed();
        let body = refused::set_op(id, Some(&refused))
            .inspect_err(|e| tracing::warn!(error = %e, "join: refusal not kept"))
            .ok()?;
        Some(Op {
            op_id: OpId::new_v7(),
            hlc: self.inner.hub.tick(),
            aliases: Vec::new(),
            body,
        })
    }
}

/// Lists the new devices that ask to join the family.
///
/// Devices signed in to the Kinolune account of somebody in the family,
/// found in the same network. Each shows four pictures; the same four are
/// in `pictures`. For an administrator. Changes come as the event
/// `pair.requests`.
#[utoipa::path(
    get,
    path = "/api/v1/pair/requests",
    tag = "pairing",
    operation_id = "listPairRequests",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Who asks now", body = PairRequests),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn list_requests(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(desk): State<JoinDesk>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
) -> Response {
    if let Some(denied) = admin_only(&auth, who.as_ref(), peer) {
        return denied;
    }
    Json(desk.list()).into_response()
}

/// Lets a new device join the family.
///
/// Only the device that asked can use it. It connects by itself within
/// seconds. For an administrator.
#[utoipa::path(
    post,
    path = "/api/v1/pair/requests/{id}/allow",
    tag = "pairing",
    operation_id = "allowPairRequest",
    params(("id" = String, Path, description = "Id of the request")),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "The device may join"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "The request is no longer open", body = ApiError),
    )
)]
pub(crate) async fn allow_request(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(desk): State<JoinDesk>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    Path(id): Path<String>,
) -> Response {
    if let Some(denied) = admin_only(&auth, who.as_ref(), peer) {
        return denied;
    }
    let allowed = tokio::task::spawn_blocking(move || desk.allow(&id))
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
    answered(allowed)
}

/// Does not let a new device join.
///
/// The device is told so, and no device of the family asks about it again
/// until somebody takes the refusal back in an app. For an administrator.
#[utoipa::path(
    post,
    path = "/api/v1/pair/requests/{id}/decline",
    tag = "pairing",
    operation_id = "declinePairRequest",
    params(("id" = String, Path, description = "Id of the request")),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Declined"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "The request is no longer open", body = ApiError),
    )
)]
pub(crate) async fn decline_request(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(desk): State<JoinDesk>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    Path(id): Path<String>,
) -> Response {
    if let Some(denied) = admin_only(&auth, who.as_ref(), peer) {
        return denied;
    }
    let hub = desk.inner.hub.clone();
    let op = tokio::task::spawn_blocking(move || desk.decline(&id))
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
    let declined = op.is_some();
    if let Some(op) = op {
        hub.originate(vec![op]).await;
    }
    answered(declined)
}

fn answered(done: bool) -> Response {
    if done {
        StatusCode::NO_CONTENT.into_response()
    } else {
        error(StatusCode::NOT_FOUND, "the request is no longer open")
    }
}
