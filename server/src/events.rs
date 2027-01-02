// SPDX-License-Identifier: MPL-2.0
//! Live events of the server over WebSocket (SRV-011, ADR-0186).
//!
//! `GET /api/v1/events` upgrades to a one-way stream of JSON text frames,
//! one [`ServerEvent`] per frame, tagged by `type`:
//!
//! | `type` | When | Who gets it |
//! |---|---|---|
//! | `hello` | first frame of every connection | everybody |
//! | `job.added`, `job.state`, `job.done`, `job.removed` | a job was queued, changed state, finished (`done`, `failed`, `cancelled`) or was deleted | administrators; `transcode_optimize` jobs (SRV-012, not `job.removed`) — every signed-in user |
//! | `job.progress` | a running job reported progress (at most every 250 ms per job) | administrators; of `transcode_optimize` jobs — every signed-in user |
//! | `scan.progress` | a library scan moved on (step, counts; at most every 250 ms) | administrators |
//! | `library.updated` | a scan finished: lists, counts and search changed | every signed-in user |
//! | `discs.changed` | a disc was put into a drive of the server or taken out (PLAY-020, `discs.rs`) | every signed-in user |
//! | `playback.now` | a device reported what it plays (`pb.update` of the sync hub) | administrators |
//! | `storage.alert` | a storage target ran short of space and its jobs were paused, or it has enough space again (`state` = `ok`; SRV-015, `storage.rs`) | administrators |
//! | `server.discovered` | this server noticed another, not yet set up Kinolune server on the LAN (SRV-023, `notice.rs`) | administrators |
//! | `pair.requests` | the list of new devices that ask to join changed (SUB-044, `join.rs`): the whole list | administrators |
//! | `events.lagged` | the connection fell behind and missed events: reload the state over REST | everybody |
//!
//! "Administrators" means a session of an administrator (password or PIN),
//! or the machine itself before the first administrator exists; household
//! members see only what concerns the library. The stream is read-only:
//! jobs are created and controlled over REST ([`crate::jobs`]). Clients
//! treat unknown `type`s and unknown fields as "ignore" — new events are
//! additive within API v1.

use std::net::SocketAddr;
use std::time::Duration;

use axum::Extension;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{ConnectInfo, State};
use axum::response::{IntoResponse, Response};
use serde::Serialize;
use tokio::sync::{broadcast, watch};
use utoipa::ToSchema;

use crate::api::{ApiError, ApiVersion};
use crate::auth::{Auth, Principal, Scope};
use crate::http::PeerAddr;

/// Path of the event stream.
pub const PATH: &str = "/api/v1/events";

/// Events buffered per connection before it counts as lagging.
const CAPACITY: usize = 1024;
/// The server pings an idle connection this often.
const PING_INTERVAL: Duration = Duration::from_secs(30);

/// A job of the server queue as the API shows it ([`crate::jobs`]).
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct JobInfo {
    /// Job id.
    pub id: i64,
    /// Job type: `library_scan`, `transcode_optimize` (SRV-012); more
    /// types come with later tasks.
    #[serde(rename = "type")]
    pub kind: String,
    /// `queued`, `waiting_resources`, `running`, `paused`, `retrying`,
    /// `done`, `failed` or `cancelled`. Clients treat unknown values as
    /// `queued`.
    pub state: String,
    /// Higher runs first: 0 background, 100 a user waits for it.
    pub priority: i64,
    /// Input of the job (for `library_scan`: `library_id`, absent = all).
    #[schema(value_type = Object)]
    pub params: serde_json::Value,
    /// 0.0..=1.0, if known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub progress: Option<f64>,
    /// Bytes done (jobs that move bytes).
    pub bytes_done: u64,
    /// Bytes in total, if known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub bytes_total: Option<u64>,
    /// Runs started so far.
    pub attempts: u32,
    /// Runs before a retryable error becomes `failed`.
    pub max_attempts: u32,
    /// What a finished job produced (for `library_scan`: `files`, the media
    /// files seen).
    #[serde(skip_serializing_if = "Option::is_none")]
    #[schema(value_type = Option<Object>)]
    pub result: Option<serde_json::Value>,
    /// Last error message.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    /// Why a `paused` job is paused: `user`, `network`, `battery`,
    /// `resources`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pause_reason: Option<String>,
    /// Why a `waiting_resources` job waits.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub wait_reason: Option<String>,
    /// When the job was created, Unix ms.
    pub created_ms: i64,
    /// Last change, Unix ms.
    pub updated_ms: i64,
}

impl From<pa_jobs::Job> for JobInfo {
    fn from(j: pa_jobs::Job) -> Self {
        Self {
            id: j.id,
            kind: j.kind,
            state: j.state.as_str().to_owned(),
            priority: j.priority,
            params: j.params,
            progress: j.progress,
            bytes_done: j.bytes_done,
            bytes_total: j.bytes_total,
            attempts: j.attempts,
            max_attempts: j.max_attempts,
            result: j.result,
            error: j.error,
            pause_reason: j.pause_reason.map(|r| r.as_str().to_owned()),
            wait_reason: j.wait_reason,
            created_ms: j.created_at_ms,
            updated_ms: j.updated_at_ms,
        }
    }
}

/// First frame of a connection.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct HelloEvent {
    /// Stable id of this server (mDNS TXT `id`).
    pub server_id: String,
    /// Version of the HTTP API.
    pub api: ApiVersion,
    /// True if this connection gets the administrator events (`job.*`,
    /// `scan.progress`, `playback.now`, `server.discovered`).
    pub admin: bool,
}

/// `job.added`, `job.state`, `job.done`: the job after the change.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct JobChanged {
    /// The job as it is now.
    pub job: JobInfo,
    /// State before the change (`job.state`, `job.done`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
}

/// `job.progress`.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct JobProgress {
    /// Job id.
    pub id: i64,
    /// Job type (`type` of the job; the frame's own `type` is
    /// `job.progress`).
    pub job_type: String,
    /// 0.0..=1.0, if known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub progress: Option<f64>,
    /// Bytes done.
    pub bytes_done: u64,
    /// Bytes in total, if known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub bytes_total: Option<u64>,
}

/// `job.removed`.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct JobRemoved {
    /// Id of the deleted job.
    pub id: i64,
}

/// `scan.progress`: what a running library scan does now.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct ScanProgress {
    /// The `library_scan` job.
    pub job_id: i64,
    /// Library being scanned now; absent between libraries.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub library_id: Option<i64>,
    /// `connecting`, `listing`, `music_tags`, `folders`, `probing`,
    /// `fingerprinting`, `recognizing`, `finishing`, `done`. New steps may
    /// be added.
    pub step: String,
    /// Media files seen so far in this job.
    pub files_found: u64,
    /// Done in the current step.
    pub processed: u64,
    /// Total of the current step, if known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total: Option<u64>,
    /// Whole job, 0.0..=1.0 (an estimate).
    pub progress: f64,
    /// An error of this step; the scan goes on.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// `library.updated`: lists, counts and search of these libraries changed.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct LibraryUpdated {
    /// Libraries that changed; empty means "all".
    pub library_ids: Vec<i64>,
    /// `scan` for now; more reasons may come.
    pub reason: String,
}

/// `discs.changed`: a disc was put into a drive of the server or taken out
/// (PLAY-020). `GET /api/v1/discs` says what is on it.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DiscsChanged {
    /// Ids of the discs in the drives now.
    pub ids: Vec<String>,
}

/// `playback.now`: a device reported what it plays (sync hub `pb.update`).
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct NowPlaying {
    /// Sync id of the profile that plays.
    pub profile: String,
    /// Stable media key (`tmdb:movie:603`, `file:<hash>`…).
    pub media_key: String,
    /// `playing`, `paused` or `stopped`; unknown values mean `paused`.
    pub state: String,
    /// Position, ms.
    pub position_ms: u64,
    /// Duration, ms, if known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<u64>,
    /// The device that plays.
    pub device_id: String,
    /// How long the state stays current, ms.
    pub ttl_ms: u64,
}

/// `server.discovered`: another Kinolune server on the LAN that is not set
/// up yet (no administrator). The app offers to set it up (SRV-021,
/// SRV-023). Defined in API 1.3; not emitted yet.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct ServerDiscovered {
    /// Stable id of the new server (its TXT `id`).
    pub server_id: String,
    /// Name it announces (TXT `name`).
    pub name: String,
    /// `https://host:port` to reach it.
    pub address: String,
    /// Fingerprint of its certificate to pin (TXT `fp`), if it uses TLS.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fingerprint: Option<String>,
    /// API major it speaks (TXT `v`).
    pub api_major: u32,
}

/// `events.lagged`: the connection fell behind and missed events.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct Lagged {
    /// How many events were dropped.
    pub missed: u64,
}

/// One frame of the event stream, tagged by `type`.
#[derive(Debug, Clone, Serialize, ToSchema)]
#[serde(tag = "type")]
pub enum ServerEvent {
    /// First frame of a connection.
    #[serde(rename = "hello")]
    Hello(HelloEvent),
    /// A job was queued.
    #[serde(rename = "job.added")]
    JobAdded(JobChanged),
    /// A job changed state (not to a final one).
    #[serde(rename = "job.state")]
    JobState(JobChanged),
    /// A job reached `done`, `failed` or `cancelled`.
    #[serde(rename = "job.done")]
    JobDone(JobChanged),
    /// A running job reported progress.
    #[serde(rename = "job.progress")]
    JobProgress(JobProgress),
    /// A finished job was deleted.
    #[serde(rename = "job.removed")]
    JobRemoved(JobRemoved),
    /// A library scan moved on.
    #[serde(rename = "scan.progress")]
    ScanProgress(ScanProgress),
    /// Libraries changed.
    #[serde(rename = "library.updated")]
    LibraryUpdated(LibraryUpdated),
    /// A disc was put in or taken out.
    #[serde(rename = "discs.changed")]
    DiscsChanged(DiscsChanged),
    /// What a device plays.
    #[serde(rename = "playback.now")]
    NowPlaying(NowPlaying),
    /// A new, not yet set up server on the LAN.
    #[serde(rename = "server.discovered")]
    ServerDiscovered(ServerDiscovered),
    /// New devices ask to join the family, or do no more (SUB-044).
    #[serde(rename = "pair.requests")]
    PairRequests(crate::join::PairRequests),
    /// A storage target ran short of space, or recovered (SRV-015).
    #[serde(rename = "storage.alert")]
    StorageAlert(crate::storage::StorageAlert),
    /// Events were dropped for this connection.
    #[serde(rename = "events.lagged")]
    Lagged(Lagged),
}

impl ServerEvent {
    /// True if only administrators get it.
    fn admin_only(&self) -> bool {
        match self {
            Self::Hello(_) | Self::LibraryUpdated(_) | Self::DiscsChanged(_) | Self::Lagged(_) => {
                false
            }
            // Optimized copies for download are asked for by any user
            // (SRV-012): they follow their progress.
            Self::JobAdded(c) | Self::JobState(c) | Self::JobDone(c) => {
                c.job.kind != crate::transcode::optimize::KIND
            }
            Self::JobProgress(p) => p.job_type != crate::transcode::optimize::KIND,
            _ => true,
        }
    }
}

/// The event bus of the server; cheap to clone.
#[derive(Clone)]
pub struct Events {
    tx: broadcast::Sender<ServerEvent>,
    shutdown: watch::Sender<bool>,
}

impl Default for Events {
    fn default() -> Self {
        Self {
            tx: broadcast::channel(CAPACITY).0,
            shutdown: watch::channel(false).0,
        }
    }
}

impl std::fmt::Debug for Events {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Events")
            .field("receivers", &self.tx.receiver_count())
            .finish()
    }
}

impl Events {
    /// Sends `event` to every connection that may see it.
    pub fn publish(&self, event: ServerEvent) {
        // No receivers is fine: nobody listens.
        let _ = self.tx.send(event);
    }

    /// Every event from now on (tests, in-process listeners).
    pub fn subscribe(&self) -> broadcast::Receiver<ServerEvent> {
        self.tx.subscribe()
    }

    /// Reports another Kinolune server on the LAN that is not set up yet
    /// (SRV-023): the LAN watch of `notice.rs` calls it once per server.
    pub fn server_discovered(&self, server: ServerDiscovered) {
        self.publish(ServerEvent::ServerDiscovered(server));
    }

    /// Tells every connection to close (server shutdown).
    pub(crate) fn close(&self) {
        self.shutdown.send_replace(true);
    }

    /// Forwards the `pb.update`s of the sync hub as `playback.now`.
    pub(crate) fn forward_playback(&self, hub: &crate::sync::Hub) -> tokio::task::JoinHandle<()> {
        let mut updates = hub.now_playing();
        let events = self.clone();
        tokio::spawn(async move {
            loop {
                match updates.recv().await {
                    Ok(u) => events.publish(ServerEvent::NowPlaying(NowPlaying {
                        profile: u.profile,
                        media_key: u.key.to_string(),
                        state: match u.state {
                            pa_sync::proto::PlayState::Playing => "playing",
                            pa_sync::proto::PlayState::Stopped => "stopped",
                            pa_sync::proto::PlayState::Paused
                            | pa_sync::proto::PlayState::Other => "paused",
                        }
                        .to_owned(),
                        position_ms: u.position_ms,
                        duration_ms: u.duration_ms,
                        device_id: u.hlc.device.clone(),
                        ttl_ms: u.ttl_ms.unwrap_or(pa_sync::handoff::DEFAULT_TTL_MS),
                    })),
                    Err(broadcast::error::RecvError::Lagged(_)) => {}
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
        })
    }

    /// Republishes the scans of the libraries manager (SRV-005: library
    /// API, watcher, config libraries at start) as `scan.progress` (with
    /// `job_id` 0: not a job of the queue) and `library.updated`.
    pub(crate) fn forward_libraries(
        &self,
        libraries: &crate::libraries::Libraries,
    ) -> tokio::task::JoinHandle<()> {
        use crate::libraries::{LibraryEvent, ScanStage};
        let mut updates = libraries.subscribe();
        let events = self.clone();
        tokio::spawn(async move {
            loop {
                match updates.recv().await {
                    Ok(LibraryEvent::ScanProgress(p)) => {
                        let (step, from, to) = match p.stage {
                            ScanStage::Connecting => ("connecting", 0.0, 0.05),
                            ScanStage::Listing => ("listing", 0.05, 0.2),
                            ScanStage::Analyzing => ("probing", 0.2, 0.8),
                            ScanStage::Recognizing => ("recognizing", 0.8, 0.95),
                            ScanStage::Finishing => ("finishing", 0.95, 1.0),
                        };
                        #[allow(clippy::cast_precision_loss)]
                        let part = match p.total {
                            Some(t) if t > 0 => (p.processed as f64 / t as f64).min(1.0),
                            _ => 0.0,
                        };
                        events.publish(ServerEvent::ScanProgress(ScanProgress {
                            job_id: 0,
                            library_id: p.library_id,
                            step: step.to_owned(),
                            files_found: p.files_found,
                            processed: p.processed,
                            total: p.total,
                            progress: from + (to - from) * part,
                            error: None,
                        }));
                    }
                    Ok(LibraryEvent::ScanDone {
                        library_id, error, ..
                    }) => {
                        if let Some(error) = error {
                            events.publish(ServerEvent::ScanProgress(ScanProgress {
                                job_id: 0,
                                library_id,
                                step: "done".to_owned(),
                                files_found: 0,
                                processed: 0,
                                total: None,
                                progress: 1.0,
                                error: Some(error),
                            }));
                        }
                        events.publish(ServerEvent::LibraryUpdated(LibraryUpdated {
                            library_ids: library_id.into_iter().collect(),
                            reason: "scan".to_owned(),
                        }));
                    }
                    Ok(LibraryEvent::LibrariesChanged) => {
                        events.publish(ServerEvent::LibraryUpdated(LibraryUpdated {
                            library_ids: Vec::new(),
                            reason: "libraries".to_owned(),
                        }));
                    }
                    Ok(LibraryEvent::MetadataDone(_)) => {
                        events.publish(ServerEvent::LibraryUpdated(LibraryUpdated {
                            library_ids: Vec::new(),
                            reason: "metadata".to_owned(),
                        }));
                    }
                    Ok(LibraryEvent::MetadataProgress(_))
                    | Err(broadcast::error::RecvError::Lagged(_)) => {}
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
        })
    }

    async fn serve(self, mut socket: WebSocket, hello: HelloEvent) {
        let admin = hello.admin;
        let mut events = self.tx.subscribe();
        let mut shutdown = self.shutdown.subscribe();
        if send(&mut socket, &ServerEvent::Hello(hello)).await.is_err() {
            return;
        }
        let mut ping = tokio::time::interval(PING_INTERVAL);
        ping.tick().await;
        loop {
            tokio::select! {
                event = events.recv() => {
                    let event = match event {
                        Ok(e) if admin || !e.admin_only() => e,
                        Ok(_) => continue,
                        Err(broadcast::error::RecvError::Lagged(missed)) => {
                            ServerEvent::Lagged(Lagged { missed })
                        }
                        Err(broadcast::error::RecvError::Closed) => break,
                    };
                    if send(&mut socket, &event).await.is_err() {
                        return;
                    }
                }
                incoming = socket.recv() => match incoming {
                    // The stream is one-way: pings are answered by axum,
                    // anything else is ignored.
                    Some(Ok(Message::Close(_)) | Err(_)) | None => return,
                    Some(Ok(_)) => {}
                },
                _ = ping.tick() => {
                    if socket.send(Message::Ping(Default::default())).await.is_err() {
                        return;
                    }
                }
                () = async { let _ = shutdown.wait_for(|stop| *stop).await; } => break,
            }
        }
        let _ = socket.send(Message::Close(None)).await;
    }
}

async fn send(socket: &mut WebSocket, event: &ServerEvent) -> Result<(), axum::Error> {
    let text = serde_json::to_string(event).unwrap_or_default();
    socket.send(Message::Text(text.into())).await
}

/// Who may see the administrator events: an administrator's session (a
/// password or a PIN), or the machine itself before the first
/// administrator exists.
pub(crate) fn sees_admin_events(auth: &Auth, who: Option<&Principal>, peer: SocketAddr) -> bool {
    match who {
        Some(p) => p.scope == Scope::Admin,
        None => auth.require_admin(None, peer.ip()).is_ok(),
    }
}

/// Live events (WebSocket).
///
/// Upgrades to a one-way stream of JSON text frames, one `ServerEvent` per
/// frame (see the `ServerEvent` schema): job and scan progress, library
/// changes, what devices play and new servers on the LAN. The first frame
/// is `hello`. Needs a signed-in user (`Authorization: Bearer`); household
/// members get only `hello`, `library.updated` and `events.lagged`.
#[utoipa::path(
    get,
    path = "/api/v1/events",
    tag = "events",
    operation_id = "eventSocket",
    security(("bearer" = [])),
    responses(
        (status = 101, description = "WebSocket: JSON text frames follow, each a `ServerEvent` (components/schemas/ServerEvent)"),
        (status = 400, description = "Not a WebSocket upgrade"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
    )
)]
pub(crate) async fn event_socket(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(events): State<Events>,
    State(auth): State<Auth>,
    State(media): State<crate::media::Media>,
    who: Option<Extension<Principal>>,
    upgrade: WebSocketUpgrade,
) -> Response {
    let principal = who.as_ref().map(|Extension(p)| p);
    let admin = sees_admin_events(&auth, principal, peer);
    if !admin && let Err(e) = crate::media::user(who.clone()) {
        return e.into_response();
    }
    let hello = HelloEvent {
        server_id: media.server_id().to_owned(),
        api: ApiVersion::current(),
        admin,
    };
    upgrade
        .max_message_size(64 * 1024)
        .on_upgrade(move |socket| events.serve(socket, hello))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frames_are_tagged_by_type() {
        let e = ServerEvent::JobProgress(JobProgress {
            id: 7,
            job_type: "library_scan".into(),
            progress: Some(0.5),
            bytes_done: 0,
            bytes_total: None,
        });
        let v = serde_json::to_value(&e).unwrap();
        assert_eq!(v["type"], "job.progress");
        assert_eq!(v["id"], 7);
        assert_eq!(v["job_type"], "library_scan");
        assert_eq!(v["progress"], 0.5);
        let lagged = serde_json::to_value(ServerEvent::Lagged(Lagged { missed: 3 })).unwrap();
        assert_eq!(lagged["type"], "events.lagged");
    }

    #[test]
    fn members_see_only_library_events() {
        assert!(
            !ServerEvent::LibraryUpdated(LibraryUpdated {
                library_ids: vec![],
                reason: "scan".into()
            })
            .admin_only()
        );
        assert!(ServerEvent::JobRemoved(JobRemoved { id: 1 }).admin_only());
        assert!(
            ServerEvent::ServerDiscovered(ServerDiscovered {
                server_id: "x".into(),
                name: "NAS".into(),
                address: "https://nas:8487".into(),
                fingerprint: None,
                api_major: 1,
            })
            .admin_only()
        );
    }

    #[test]
    fn members_see_their_optimized_copies() {
        let progress = |kind: &str| {
            ServerEvent::JobProgress(JobProgress {
                id: 1,
                job_type: kind.into(),
                progress: Some(0.5),
                bytes_done: 0,
                bytes_total: None,
            })
        };
        assert!(!progress("transcode_optimize").admin_only());
        assert!(progress("library_scan").admin_only());
    }
}
