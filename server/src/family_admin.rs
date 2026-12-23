// SPDX-License-Identifier: MPL-2.0
//! The server family from an app (SRV-025, ADR-0194 «Семья серверов из
//! приложения»).
//!
//! SRV-022 put the family key into the config file only. Here the owner
//! sets it from the app ("Settings → Servers → Merge servers"):
//!
//! - `GET /api/v1/family` — whether this server is in a family, its public
//!   id, the other members this server is or was linked with and whether
//!   they are connected now;
//! - `PUT /api/v1/family` — joins the family of `key` (the app made it, or
//!   read it from a member with `GET /api/v1/family/key`) with `peers` to
//!   link to; a different key replaces the family: links of the old key
//!   close at once (this is how a member is revoked: the others get a new
//!   key, the revoked one does not);
//! - `DELETE /api/v1/family` — leaves the family;
//! - `DELETE /api/v1/family/members/{server_id}` — takes a server that is
//!   gone for good off the list, so that the journals stop waiting for it
//!   (SYNC-019). It still knows the key: to shut it out, change the key.
//!
//! Every call needs an administrator signed in with a password. The key
//! only travels inside TLS (the app pins the certificate): over plain HTTP
//! the key calls are refused unless they come from the machine itself. The
//! key is kept in the server's encrypted secrets file, never in logs. A key
//! from the config file (`[family] key`) wins and cannot be changed here
//! (409), as libraries from the config.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, Path, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Json, Response};
use pa_discovery::Fingerprint;
use pa_secrets::{SecretKey, SecretStore, SecretString};
use pa_sync::cluster::{Compat, MemberRow};
use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, watch};
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::config::FamilyConfig;
use crate::family::{self, FamilyKey, Links, MIN_KEY_LEN, Member, Peer, Presence};
use crate::http::PeerAddr;
use crate::sync::Hub;

/// Secret with the family key set from an app.
const SECRET_KEY: &str = "server.family.key";
/// Secret with the peers set from an app (JSON list of addresses).
const SECRET_PEERS: &str = "server.family.peers";
/// Longest key accepted.
const MAX_KEY_LEN: usize = 256;
/// Most peers accepted.
const MAX_PEERS: usize = 32;

/// Where the family of this server comes from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum Managed {
    /// In no family.
    None,
    /// Set from an app (`PUT /api/v1/family`).
    Api,
    /// `[family] key` of the config file: read-only here.
    Config,
}

/// Another member as this server sees it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct FamilyMemberState {
    /// Its server id; `None` for a peer address it has not reached yet.
    pub server_id: Option<String>,
    /// `host:port` this server links to, if it does.
    pub address: Option<String>,
    /// Linked right now.
    pub connected: bool,
    /// When it was last heard from, here or by another member (Unix ms).
    pub last_seen_ms: Option<i64>,
    /// Its name; `None` for a server from before API 1.17.
    #[serde(default)]
    pub name: Option<String>,
    /// «Не отвечает с …»: silent for over 30 days, the others do not wait
    /// for it any more (Unix ms).
    #[serde(default)]
    pub silent_since_ms: Option<i64>,
    /// How many changes this server holds that it does not have yet.
    #[serde(default)]
    pub lag_ops: Option<u64>,
    /// Its clock minus the time of the family, ms; `None`: not measured.
    #[serde(default)]
    pub clock_offset_ms: Option<i64>,
    /// Its clock is too far off.
    #[serde(default)]
    pub clock_diverged: bool,
    /// The server that must be updated before the two understand each
    /// other.
    #[serde(default)]
    pub needs_update: Option<NeedsUpdate>,
}

/// Which of two servers is too old for the other.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum NeedsUpdate {
    /// The server that answers.
    This,
    /// The member.
    Member,
}

impl FamilyMemberState {
    /// A peer address not reached yet.
    fn unknown(address: &str) -> Self {
        Self {
            server_id: None,
            address: Some(address.to_owned()),
            connected: false,
            last_seen_ms: None,
            name: None,
            silent_since_ms: None,
            lag_ops: None,
            clock_offset_ms: None,
            clock_diverged: false,
            needs_update: None,
        }
    }

    /// A member of the list, with the link this server has or had to it.
    fn of(row: MemberRow, link: Option<Presence>) -> Self {
        let ms = |v: u64| i64::try_from(v).unwrap_or(i64::MAX);
        let heard = ms(row.last_heard_ms);
        Self {
            server_id: Some(row.node),
            connected: link.as_ref().is_some_and(|p| p.links > 0),
            last_seen_ms: Some(link.as_ref().map_or(heard, |p| p.last_seen_ms.max(heard))),
            address: link.and_then(|p| p.address),
            name: Some(row.name).filter(|n| !n.is_empty()),
            silent_since_ms: row.silent_since_ms.map(ms),
            lag_ops: Some(row.lag_ops),
            clock_offset_ms: row.clock_offset_ms,
            clock_diverged: row.clock_diverged,
            needs_update: match row.compat {
                Compat::Apply => None,
                Compat::UpdateThis => Some(NeedsUpdate::This),
                Compat::UpdatePeer => Some(NeedsUpdate::Member),
            },
        }
    }
}

/// `GET /api/v1/family`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct FamilyStatus {
    /// This server's id.
    pub server_id: String,
    /// Public id of the family (mDNS TXT `fam`); `None` outside a family.
    pub family_id: Option<String>,
    pub managed: Managed,
    /// Peer addresses this server links to besides those found by mDNS.
    pub peers: Vec<String>,
    /// The other members, by server id, then peers not reached yet.
    pub members: Vec<FamilyMemberState>,
}

/// `PUT /api/v1/family`.
#[derive(Debug, Clone, Deserialize, ToSchema)]
pub struct JoinFamily {
    /// The shared secret of the family, 16 to 256 characters.
    pub key: String,
    /// Other members to link to (`host:port`, `https://host:port`).
    #[serde(default)]
    pub peers: Vec<String>,
}

/// `GET /api/v1/family/key`.
#[derive(Serialize, ToSchema)]
pub struct FamilyKeyResponse {
    /// The shared secret of the family.
    pub key: String,
}

/// The family of this server at a moment: the member (if in a family) and
/// whom to link to.
#[derive(Clone, Default)]
pub struct Current {
    pub member: Option<Arc<Member>>,
    pub peers: Vec<Peer>,
}

struct Joined {
    secret: SecretString,
    peers: Vec<String>,
}

struct Inner {
    hub: Hub,
    auth: Auth,
    fingerprint: Option<Fingerprint>,
    tls: bool,
    secrets: Arc<dyn SecretStore>,
    from_config: bool,
    joined: Mutex<Option<Joined>>,
    current: watch::Sender<Current>,
}

/// The family of this server, changeable from an app; cheap to clone.
#[derive(Clone)]
pub struct FamilyControl {
    inner: Arc<Inner>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

fn secret_key(name: &str) -> SecretKey {
    SecretKey::new(name).expect("a valid secret name")
}

fn parse_peers(texts: &[String], tls: bool) -> Result<Vec<Peer>, AuthError> {
    if texts.len() > MAX_PEERS {
        return Err(AuthError::Invalid(format!("at most {MAX_PEERS} peers")));
    }
    texts
        .iter()
        .map(|t| {
            Peer::parse(t, tls)
                .ok_or_else(|| AuthError::Invalid(format!("peer address not understood: {t}")))
        })
        .collect()
}

impl FamilyControl {
    /// The family of the config, else the one an app set earlier, else
    /// none. Joins the hub to it. Blocking (reads the secrets file).
    pub fn open(
        hub: &Hub,
        auth: &Auth,
        fingerprint: Option<Fingerprint>,
        tls: bool,
        config: &FamilyConfig,
    ) -> Self {
        let secrets = hub.pairing().secrets();
        let control = Self {
            inner: Arc::new(Inner {
                hub: hub.clone(),
                auth: auth.clone(),
                fingerprint,
                tls,
                secrets,
                from_config: config.key.is_some(),
                joined: Mutex::new(None),
                current: watch::channel(Current::default()).0,
            }),
        };
        let joined = match &config.key {
            Some(key) => Some(Joined {
                secret: SecretString::new(key.clone()),
                peers: config.peers.clone(),
            }),
            None => control.load(),
        };
        if let Some(joined) = joined {
            let peers = joined
                .peers
                .iter()
                .filter_map(|p| {
                    let peer = Peer::parse(p, tls);
                    if peer.is_none() {
                        tracing::warn!(peer = %p, "family: peer address not understood");
                    }
                    peer
                })
                .collect();
            control.apply(&joined.secret, peers);
            *lock(&control.inner.joined) = Some(joined);
        } else {
            // The key was taken out of the config: nobody to wait for.
            control.inner.hub.leave_family();
        }
        control
    }

    fn load(&self) -> Option<Joined> {
        let store = &self.inner.secrets;
        let secret = match store.get(&secret_key(SECRET_KEY)) {
            Ok(Some(s)) => s,
            Ok(None) => return None,
            Err(e) => {
                tracing::warn!(error = %e, "family: key not read");
                return None;
            }
        };
        let peers = store
            .get(&secret_key(SECRET_PEERS))
            .ok()
            .flatten()
            .and_then(|p| serde_json::from_str::<Vec<String>>(p.expose()).ok())
            .unwrap_or_default();
        Some(Joined { secret, peers })
    }

    fn apply(&self, secret: &SecretString, peers: Vec<Peer>) {
        let key = FamilyKey::new(secret.expose());
        tracing::info!(family = %key.id(), "in a server family");
        let member = Arc::new(Member::new(
            key,
            self.inner.fingerprint,
            self.inner.auth.clone(),
        ));
        self.inner.hub.join_family(Arc::clone(&member));
        self.inner.current.send_replace(Current {
            member: Some(member),
            peers,
        });
    }

    /// The family now and its changes.
    pub fn watch(&self) -> watch::Receiver<Current> {
        self.inner.current.subscribe()
    }

    /// The family of the config file: not changeable from an app.
    pub fn from_config(&self) -> bool {
        self.inner.from_config
    }

    /// Joins the family of `key` with `peers`; replaces the family this
    /// server is in (links of the old key close). Blocking (saves).
    pub fn join(&self, key: &str, peers: &[String]) -> Result<(), AuthError> {
        if self.inner.from_config {
            return Err(AuthError::Conflict(
                "the family is set in the server's config file",
            ));
        }
        let key = key.trim();
        if key.chars().count() < MIN_KEY_LEN || key.len() > MAX_KEY_LEN {
            return Err(AuthError::Invalid(format!(
                "family key: {MIN_KEY_LEN} to {MAX_KEY_LEN} characters"
            )));
        }
        let mut texts: Vec<String> = peers.iter().map(|p| p.trim().to_owned()).collect();
        texts.retain(|p| !p.is_empty());
        texts.dedup();
        let parsed = parse_peers(&texts, self.inner.tls)?;
        let secret = SecretString::new(key.to_owned());
        let store = &self.inner.secrets;
        store
            .set(&secret_key(SECRET_KEY), &secret)
            .and_then(|()| {
                store.set(
                    &secret_key(SECRET_PEERS),
                    &SecretString::new(serde_json::to_string(&texts).unwrap_or_default()),
                )
            })
            .map_err(|e| AuthError::Internal(format!("family key not saved: {e}")))?;
        let mut joined = lock(&self.inner.joined);
        let same = joined
            .as_ref()
            .is_some_and(|j| j.secret.expose() == secret.expose());
        if same {
            // The same family: only the peers change, links stay.
            let member = self.inner.current.borrow().member.clone();
            self.inner.current.send_replace(Current {
                member,
                peers: parsed,
            });
        } else {
            self.apply(&secret, parsed);
        }
        *joined = Some(Joined {
            secret,
            peers: texts,
        });
        Ok(())
    }

    /// Leaves the family. Blocking (saves).
    pub fn leave(&self) -> Result<(), AuthError> {
        if self.inner.from_config {
            return Err(AuthError::Conflict(
                "the family is set in the server's config file",
            ));
        }
        let store = &self.inner.secrets;
        for name in [SECRET_KEY, SECRET_PEERS] {
            store
                .delete(&secret_key(name))
                .map(|_| ())
                .map_err(|e| AuthError::Internal(format!("family key not removed: {e}")))?;
        }
        let mut joined = lock(&self.inner.joined);
        if joined.take().is_some() {
            tracing::info!("left the server family");
            self.inner.hub.leave_family();
            self.inner.current.send_replace(Current::default());
        }
        Ok(())
    }

    /// Takes a server that is gone off the member list. Blocking (saves).
    pub fn remove_member(&self, server_id: &str) -> Result<(), AuthError> {
        let member = self.inner.current.borrow().member.clone();
        let member = member.ok_or(AuthError::NotFound("not in a server family"))?;
        if !member.forget(server_id) {
            return Err(AuthError::Conflict("the server is connected"));
        }
        if self.inner.hub.remove_member(server_id) {
            tracing::info!(server = server_id, "family: member removed");
            Ok(())
        } else {
            Err(AuthError::NotFound("no such member"))
        }
    }

    /// The family key, to share with another server.
    pub fn key(&self) -> Option<SecretString> {
        lock(&self.inner.joined).as_ref().map(|j| j.secret.clone())
    }

    /// The family as an app sees it.
    pub fn status(&self) -> FamilyStatus {
        let current = self.inner.current.borrow().clone();
        let peers = lock(&self.inner.joined)
            .as_ref()
            .map(|j| j.peers.clone())
            .unwrap_or_default();
        let mut members: Vec<FamilyMemberState> = Vec::new();
        if let Some(member) = &current.member {
            let mut links = member.presence();
            members = self
                .inner
                .hub
                .cluster_rows()
                .into_iter()
                .map(|row| {
                    let link = links.remove(&row.node);
                    FamilyMemberState::of(row, link)
                })
                .collect();
            for peer in &current.peers {
                if !members
                    .iter()
                    .any(|m| m.address.as_deref() == Some(peer.address.as_str()))
                {
                    members.push(FamilyMemberState::unknown(&peer.address));
                }
            }
        }
        FamilyStatus {
            server_id: self.inner.hub.hub_id().to_owned(),
            family_id: current.member.as_ref().map(|m| m.key().id()),
            managed: match (&current.member, self.inner.from_config) {
                (None, _) => Managed::None,
                (Some(_), true) => Managed::Config,
                (Some(_), false) => Managed::Api,
            },
            peers,
            members,
        }
    }
}

/// Keeps the links of the current family up: starts them (and the mDNS
/// search for members when `discover` is on) for the family of
/// [`FamilyControl::watch`], and starts them again when it changes. Ends
/// when `stop` turns true.
pub async fn supervise(
    control: FamilyControl,
    discover: Option<(pa_discovery::MdnsConfig, String)>,
    announcer: Option<Arc<crate::announce::Announcer>>,
    mut stop: watch::Receiver<bool>,
) {
    let hub = control.inner.hub.clone();
    let mut changes = control.watch();
    loop {
        let current = changes.borrow_and_update().clone();
        let mut running = None;
        if let Some(member) = &current.member {
            let links = Links::start(hub.clone(), Arc::clone(member), current.peers.clone());
            let (search_stop, stopped) = watch::channel(false);
            if let Some((mdns, id)) = discover.clone() {
                let adder: mpsc::UnboundedSender<_> = links.adder();
                let family_id = member.key().id();
                let started = tokio::task::spawn_blocking(move || {
                    family::discover(&mdns, &id, family_id, adder, stopped)
                })
                .await;
                if let Ok(Err(e)) = started {
                    tracing::warn!(error = %e, "family: mDNS search failed");
                }
            }
            running = Some((links, search_stop));
        }
        if let Some(announcer) = announcer.clone() {
            let id = current.member.as_ref().map(|m| m.key().id());
            let updated =
                tokio::task::spawn_blocking(move || announcer.set_family(id.as_deref())).await;
            if let Ok(Err(e)) = updated {
                tracing::warn!(error = %e, "mDNS update failed");
            }
        }
        let stopping = tokio::select! {
            changed = changes.changed() => changed.is_err(),
            () = async { let _ = stop.wait_for(|s| *s).await; } => true,
        };
        if let Some((links, search_stop)) = running {
            search_stop.send_replace(true);
            links.stop().await;
        }
        if stopping {
            return;
        }
    }
}

// --- handlers --------------------------------------------------------------------

type Who = Option<Extension<Principal>>;

fn admin(auth: &Auth, who: &Who, peer: std::net::SocketAddr) -> Result<(), AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())
}

/// The key travels only inside TLS, or within the machine itself.
fn key_channel(control: &FamilyControl, peer: std::net::SocketAddr) -> Result<(), AuthError> {
    if control.inner.tls || peer.ip().is_loopback() {
        Ok(())
    } else {
        Err(AuthError::Forbidden(
            "the family key travels only over HTTPS",
        ))
    }
}

fn no_store(mut response: Response) -> Response {
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response
}

/// The server family of this server.
///
/// Its public id, where it comes from and the other members with their
/// state. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/family",
    tag = "family",
    operation_id = "familyStatus",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The family", body = FamilyStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn status(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<FamilyControl>,
    who: Who,
) -> Result<Json<FamilyStatus>, AuthError> {
    admin(&auth, &who, peer)?;
    Ok(Json(control.status()))
}

/// Joins a server family.
///
/// Replaces the family this server is in: links of the old key close at
/// once. Only over HTTPS. For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/family",
    tag = "family",
    operation_id = "joinFamily",
    request_body = JoinFamily,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "In the family", body = FamilyStatus),
        (status = 400, description = "A short key or a bad peer address", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or plain HTTP", body = ApiError),
        (status = 409, description = "The family is set in the config file", body = ApiError),
    )
)]
pub(crate) async fn join(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<FamilyControl>,
    who: Who,
    body: Bytes,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    key_channel(&control, peer)?;
    let request: JoinFamily = serde_json::from_slice(&body)
        .map_err(|e| AuthError::Invalid(format!("request body: {e}")))?;
    let c = control.clone();
    tokio::task::spawn_blocking(move || c.join(&request.key, &request.peers))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))??;
    Ok(no_store(Json(control.status()).into_response()))
}

/// Leaves the server family.
///
/// For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/family",
    tag = "family",
    operation_id = "leaveFamily",
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "In no family"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 409, description = "The family is set in the config file", body = ApiError),
    )
)]
pub(crate) async fn leave(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<FamilyControl>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, &who, peer)?;
    tokio::task::spawn_blocking(move || control.leave())
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))??;
    Ok(StatusCode::NO_CONTENT)
}

/// Takes a server that is gone for good off the list of members.
///
/// The others stop waiting for it to catch up. It still knows the family
/// key and comes back when it connects; join the others to a new key to
/// shut it out. For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/family/members/{server_id}",
    tag = "family",
    operation_id = "removeFamilyMember",
    params(("server_id" = String, Path, description = "Id of the server")),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Off the list"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "In no family, or no such member", body = ApiError),
        (status = 409, description = "The server is connected", body = ApiError),
    )
)]
pub(crate) async fn remove_member(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<FamilyControl>,
    Path(server_id): Path<String>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, &who, peer)?;
    tokio::task::spawn_blocking(move || control.remove_member(&server_id))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))??;
    Ok(StatusCode::NO_CONTENT)
}

/// The family key, to give it to another server.
///
/// Only over HTTPS. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/family/key",
    tag = "family",
    operation_id = "familyKey",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The key", body = FamilyKeyResponse),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or plain HTTP", body = ApiError),
        (status = 404, description = "In no family", body = ApiError),
    )
)]
pub(crate) async fn key(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(control): State<FamilyControl>,
    who: Who,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    key_channel(&control, peer)?;
    let key = control
        .key()
        .ok_or(AuthError::NotFound("not in a server family"))?;
    Ok(no_store(
        Json(FamilyKeyResponse {
            key: key.expose().to_owned(),
        })
        .into_response(),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn peers_are_checked() {
        assert!(parse_peers(&["nas:8487".into()], true).is_ok());
        assert!(parse_peers(&["nas/x".into()], true).is_err());
        let many: Vec<String> = (0..=MAX_PEERS).map(|i| format!("h{i}:1")).collect();
        assert!(parse_peers(&many, true).is_err());
    }

    #[test]
    fn status_json_has_no_key() {
        let status = FamilyStatus {
            server_id: "s".into(),
            family_id: Some("0123456789abcdef".into()),
            managed: Managed::Api,
            peers: vec!["nas:8487".into()],
            members: vec![],
        };
        let json = serde_json::to_string(&status).unwrap();
        assert!(json.contains("\"managed\":\"api\""));
        assert!(!json.contains("key"));
    }
}
