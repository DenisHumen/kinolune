// SPDX-License-Identifier: MPL-2.0
//! Server jobs over the core job queue (SRV-011, ADR-0186).
//!
//! The server runs long work — library scans now; transcodes, downloads,
//! cleanup later (SRV-012, SRV-015) — as jobs of [`pa_jobs::JobQueue`]
//! (CORE-011) in the `jobs` table of `library.sqlite3`: they survive a
//! restart and resume, they have priorities, per-type limits, pause,
//! cancel and retry. This module adds:
//!
//! - **REST** (`/api/v1/jobs`, tag `jobs`): create a job, list and read
//!   jobs, `pause`, `resume`, `cancel`, `retry`, delete a finished one.
//!   Creating and controlling needs an administrator signed in with a
//!   password (ADR-0162); reading — any administrator session.
//!   Creating a job that is already queued or running with the same
//!   parameters returns that job (200) instead of a second one (201), so a
//!   client may simply "ask for a scan" again.
//! - **Handlers**: [`kinds::LIBRARY_SCAN`] scans one library
//!   (`{"library_id": 3}`) or all (`{}`) through `pa-catalog`, holding an
//!   activity guard (SRV-019) and reporting `scan.progress`.
//! - **Events**: every change of the queue goes to the event stream
//!   ([`crate::events`]) as `job.added`, `job.state`, `job.progress`,
//!   `job.done`, `job.removed`.

use std::net::SocketAddr;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use axum::Extension;
use axum::extract::{ConnectInfo, Path as UrlPath, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Json, Response};
use pa_catalog::{ScanStep, ScanUpdate};
use pa_jobs::{
    Error as JobError, JobContext, JobEvent, JobQueue, JobState, NewJob, QueueConfig, QueueDriver,
    RunOutcome, kinds, priority,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use utoipa::{IntoParams, ToSchema};

use crate::activity::{Activity, ActivityKind};
use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::events::{
    Events, JobChanged, JobInfo, JobProgress, JobRemoved, LibraryUpdated, ScanProgress, ServerEvent,
};
use crate::http::PeerAddr;
use crate::media::Media;

/// Job types a client may create.
pub const CREATABLE: &[&str] = &[kinds::LIBRARY_SCAN, kinds::TRANSCODE_OPTIMIZE];
/// How often a running job's progress is stored and sent.
const PROGRESS_INTERVAL: Duration = Duration::from_millis(250);
/// Most jobs in one list.
const MAX_LIST: usize = 500;

/// The job queue of the server; cheap to clone.
#[derive(Clone)]
pub struct Jobs {
    queue: JobQueue,
    events: Events,
    stop: Arc<AtomicBool>,
}

impl std::fmt::Debug for Jobs {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Jobs").finish_non_exhaustive()
    }
}

impl Jobs {
    /// Opens the queue on the library database (blocking), recovers jobs a
    /// previous run left running, registers the handlers and starts
    /// forwarding queue events to `events`.
    pub fn open(
        library_path: &std::path::Path,
        media: &Media,
        activity: &Activity,
        events: &Events,
    ) -> Result<Self, crate::Error> {
        let config = QueueConfig {
            progress_interval: PROGRESS_INTERVAL,
            ..QueueConfig::default()
        };
        let queue = JobQueue::open(library_path, config)
            .map_err(|e| crate::Error::Media(format!("job queue: {e}")))?;
        let jobs = Self {
            queue,
            events: events.clone(),
            stop: Arc::new(AtomicBool::new(false)),
        };
        let scan = ScanHandler {
            media: media.clone(),
            activity: activity.clone(),
            events: events.clone(),
        };
        jobs.queue
            .register(kinds::LIBRARY_SCAN, move |ctx: &JobContext| scan.run(ctx));
        jobs.forward();
        Ok(jobs)
    }

    /// The core queue (tests and in-process callers).
    pub fn queue(&self) -> &JobQueue {
        &self.queue
    }

    /// Starts the scheduler; jobs run until the driver is dropped.
    pub(crate) fn start(&self) -> QueueDriver {
        self.queue.start()
    }

    /// Asks running jobs to stop and waits for them (server shutdown);
    /// interrupted jobs resume on the next start.
    pub(crate) fn shutdown(&self, timeout: Duration) {
        self.stop.store(true, Ordering::SeqCst);
        if !self.queue.shutdown(timeout) {
            tracing::warn!("jobs still running at shutdown");
        }
    }

    /// Queues `job` unless one of the same type and parameters is pending
    /// already. Returns the job and whether it is new.
    pub fn submit(&self, job: &NewJob) -> Result<(pa_jobs::Job, bool), JobError> {
        let pending = self.queue.list(&[
            JobState::Queued,
            JobState::WaitingResources,
            JobState::Running,
            JobState::Paused,
            JobState::Retrying,
        ])?;
        if let Some(same) = pending
            .into_iter()
            .find(|j| j.kind == job.kind && j.params == job.params)
        {
            return Ok((same, false));
        }
        let id = self.queue.enqueue(job)?;
        Ok((self.queue.get(id)?, true))
    }

    /// Scans `library_ids` as jobs. The config libraries at start are
    /// scanned by [`crate::libraries`] now (SRV-005); kept for callers that
    /// want a scan as a job.
    #[allow(dead_code)]
    pub(crate) fn scan_libraries(&self, library_ids: &[i64]) {
        for &id in library_ids {
            let job = NewJob::new(kinds::LIBRARY_SCAN, json!({"library_id": id})).max_attempts(3);
            if let Err(e) = self.submit(&job) {
                tracing::warn!(library = id, error = %e, "cannot queue the library scan");
            }
        }
    }

    /// Forwards the queue's events to the event stream on a thread.
    fn forward(&self) {
        let rx = self.queue.subscribe();
        let queue = self.queue.clone();
        let events = self.events.clone();
        let stop = Arc::clone(&self.stop);
        let spawned = std::thread::Builder::new()
            .name("srv-job-events".into())
            .spawn(move || {
                while !stop.load(Ordering::SeqCst) {
                    let event = match rx.recv_timeout(Duration::from_millis(500)) {
                        Ok(e) => e,
                        Err(std::sync::mpsc::RecvTimeoutError::Timeout) => continue,
                        Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
                    };
                    if let Some(e) = server_event(&queue, event) {
                        events.publish(e);
                    }
                }
            });
        if let Err(e) = spawned {
            tracing::warn!(error = %e, "job events are not forwarded");
        }
    }
}

/// The stream event of a queue event, with the job as it is now.
fn server_event(queue: &JobQueue, event: JobEvent) -> Option<ServerEvent> {
    let info = |id| queue.get(id).ok().map(JobInfo::from);
    Some(match event {
        JobEvent::Added { id, .. } => ServerEvent::JobAdded(JobChanged {
            job: info(id)?,
            from: None,
        }),
        JobEvent::StateChanged { id, from, to, .. } => {
            let mut job = info(id)?;
            // The event is about this transition even if the job moved on.
            job.state = to.as_str().to_owned();
            let changed = JobChanged {
                job,
                from: Some(from.as_str().to_owned()),
            };
            if to.is_terminal() {
                ServerEvent::JobDone(changed)
            } else {
                ServerEvent::JobState(changed)
            }
        }
        JobEvent::Progress {
            id,
            progress,
            bytes_done,
            bytes_total,
        } => ServerEvent::JobProgress(JobProgress {
            id,
            job_type: queue.get(id).map(|j| j.kind).unwrap_or_default(),
            progress,
            bytes_done,
            bytes_total,
        }),
        JobEvent::Removed { id } => ServerEvent::JobRemoved(JobRemoved { id }),
    })
}

// --- library scan -----------------------------------------------------------------

struct ScanHandler {
    media: Media,
    activity: Activity,
    events: Events,
}

/// Share of the job each step of one library covers, `(start, end)`.
fn step_span(step: ScanStep) -> (f64, f64) {
    match step {
        ScanStep::Connecting => (0.0, 0.02),
        ScanStep::Listing => (0.02, 0.25),
        ScanStep::MusicTags => (0.25, 0.35),
        ScanStep::Folders => (0.35, 0.45),
        ScanStep::Probing => (0.45, 0.65),
        ScanStep::Fingerprinting => (0.65, 0.8),
        ScanStep::Recognizing => (0.8, 0.95),
        ScanStep::Finishing => (0.95, 1.0),
        ScanStep::Done => (1.0, 1.0),
    }
}

fn step_name(step: ScanStep) -> &'static str {
    match step {
        ScanStep::Connecting => "connecting",
        ScanStep::Listing => "listing",
        ScanStep::MusicTags => "music_tags",
        ScanStep::Folders => "folders",
        ScanStep::Probing => "probing",
        ScanStep::Fingerprinting => "fingerprinting",
        ScanStep::Recognizing => "recognizing",
        ScanStep::Finishing => "finishing",
        ScanStep::Done => "done",
    }
}

/// Estimated progress of the whole job: library `index` of `count`, at
/// `update` within it. Listing has no total: it creeps towards its end.
fn estimate(update: &ScanUpdate, index: usize, count: usize) -> f64 {
    let (start, end) = step_span(update.step);
    let within = match update.total {
        Some(t) if t > 0 => (update.processed as f64 / t as f64).min(1.0),
        _ if update.step == ScanStep::Listing => {
            let n = update.files_found as f64;
            n / (n + 200.0)
        }
        _ => 0.0,
    };
    let library = start + (end - start) * within;
    let count = count.max(1) as f64;
    ((index as f64 + library) / count).clamp(0.0, 1.0)
}

impl ScanHandler {
    fn run(&self, ctx: &JobContext) -> RunOutcome {
        let library = ctx.params().get("library_id").and_then(Value::as_i64);
        let ids: Vec<i64> = match library {
            Some(id) => vec![id],
            None => match self.media.catalog().sources() {
                Ok(s) => {
                    let chosen = self.media.chosen();
                    let here = s.into_iter().filter(|s| !chosen.moved(s));
                    here.map(|s| s.id).collect()
                }
                Err(e) => return RunOutcome::Retryable(e.to_string()),
            },
        };
        let _guard = self.activity.begin(ActivityKind::Scan);
        let job_id = ctx.job().id;
        let cancel = pa_catalog::CancelToken::new();
        let mut files = 0u64;
        let mut last_sent: Option<(Instant, ScanStep, Option<i64>)> = None;
        let mut errors = Vec::new();
        let mut shown = 0.0f64;
        for (index, &id) in ids.iter().enumerate() {
            if ctx.stop_requested() {
                break;
            }
            let base = files;
            let mut closed = self.media.closed().follow(Some(id));
            let result = self.media.catalog().scan(Some(id), &cancel, &mut |u| {
                closed.note(&u);
                if ctx.stop_requested() {
                    cancel.cancel();
                }
                files = base + u.files_found;
                // A progress bar never goes back (an error update of an
                // earlier step may come late).
                let progress = estimate(&u, index, ids.len()).max(shown);
                shown = progress;
                ctx.report_progress(progress.min(0.999));
                if let Some(e) = &u.error {
                    errors.push(e.clone());
                }
                let now = Instant::now();
                let due = u.error.is_some()
                    || last_sent.is_none_or(|(at, step, src)| {
                        step != u.step
                            || src != u.source_id
                            || now.duration_since(at) >= PROGRESS_INTERVAL
                    });
                if due {
                    last_sent = Some((now, u.step, u.source_id));
                    self.events.publish(ServerEvent::ScanProgress(ScanProgress {
                        job_id,
                        library_id: u.source_id,
                        step: step_name(u.step).to_owned(),
                        files_found: files,
                        processed: u.processed,
                        total: u.total,
                        progress,
                        error: u.error.clone(),
                    }));
                }
            });
            if let Err(e) = result {
                return RunOutcome::Retryable(e.to_string());
            }
            if !ctx.stop_requested() {
                closed.done();
            }
        }
        if ctx.stop_requested() {
            return RunOutcome::Interrupted;
        }
        if library.is_some() && errors.iter().any(|e| e.contains("unknown source")) {
            return RunOutcome::Fatal(format!("no such library {}", ids[0]));
        }
        ctx.report_progress(1.0);
        self.events
            .publish(ServerEvent::LibraryUpdated(LibraryUpdated {
                library_ids: library.into_iter().collect(),
                reason: "scan".to_owned(),
            }));
        let mut result = json!({"files": files});
        if !errors.is_empty() {
            result["errors"] = json!(errors);
        }
        RunOutcome::Done(Some(result))
    }
}

// --- REST -------------------------------------------------------------------------

/// How urgent a new job is.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum JobPriority {
    /// Runs after what people wait for.
    Background,
    /// Somebody waits for it (default for jobs made over the API).
    #[default]
    UserWaiting,
}

/// A job to create.
#[derive(Debug, Clone, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateJob {
    /// Job type: `library_scan` or `transcode_optimize` (SRV-012).
    #[serde(rename = "type")]
    pub kind: String,
    /// Input of the job. `library_scan`: `{"library_id": <id>}` for one
    /// library, `{}` for all. `transcode_optimize`: `{"file_id": <id>,
    /// "bitrate_kbps": 4000 | 8000}` (an optimized copy for download; any
    /// user asks for one with `POST /api/v1/files/{id}/optimize`).
    #[serde(default = "empty_object")]
    #[schema(value_type = Object)]
    pub params: Value,
    /// `user_waiting` (default) or `background`.
    #[serde(default)]
    pub priority: JobPriority,
}

fn empty_object() -> Value {
    json!({})
}

/// A list of jobs.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct JobList {
    /// Jobs in scheduling order: by priority, then by age.
    pub jobs: Vec<JobInfo>,
}

#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct JobsQuery {
    /// Only jobs in these states, comma-separated (`running,queued`); all
    /// by default.
    state: Option<String>,
    /// Only jobs of this type.
    #[serde(rename = "type")]
    #[param(rename = "type")]
    kind: Option<String>,
    /// At most this many (default and maximum 500).
    limit: Option<usize>,
}

/// What to do with a job.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum JobAction {
    /// Stop for now; a running job saves its checkpoint.
    Pause,
    /// Continue a paused job.
    Resume,
    /// Stop for good.
    Cancel,
    /// Queue a failed job again.
    Retry,
}

fn job_error(e: JobError) -> AuthError {
    match e {
        JobError::NotFound(_) => AuthError::NotFound("no such job"),
        JobError::InvalidTransition { .. } => {
            AuthError::Conflict("the state of the job does not allow this")
        }
        JobError::NotFinished(_) => AuthError::Conflict("the job is not finished"),
        JobError::Conflict(_) => AuthError::Conflict("the job changed meanwhile"),
        JobError::InvalidKind(_) | JobError::Invalid(_) => AuthError::Invalid(e.to_string()),
        other => AuthError::Internal(other.to_string()),
    }
}

/// Reading jobs: an administrator's session, or the machine before setup.
fn may_read(
    auth: &Auth,
    who: Option<&Extension<Principal>>,
    peer: SocketAddr,
) -> Result<(), AuthError> {
    let principal = who.map(|Extension(p)| p);
    if crate::events::sees_admin_events(auth, principal, peer) {
        return Ok(());
    }
    match principal {
        None => Err(AuthError::Unauthorized("sign-in required")),
        Some(_) => Err(AuthError::Forbidden("an administrator is required")),
    }
}

async fn blocking<T, F>(f: F) -> Result<T, AuthError>
where
    T: Send + 'static,
    F: FnOnce() -> Result<T, JobError> + Send + 'static,
{
    tokio::task::spawn_blocking(f)
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
        .map_err(job_error)
}

/// Creates a job.
///
/// Queues a job of a known type (`library_scan`, `transcode_optimize`). If a job of the same type
/// and parameters is already pending (queued, waiting, running, paused or
/// retrying), returns that one with 200 instead. Progress follows on the
/// event stream (`/api/v1/events`). For an administrator signed in with a
/// password (or the server itself before the first administrator exists).
#[utoipa::path(
    post,
    path = "/api/v1/jobs",
    tag = "jobs",
    operation_id = "createJob",
    request_body = CreateJob,
    security((), ("bearer" = [])),
    responses(
        (status = 201, description = "Queued", body = JobInfo),
        (status = 200, description = "The same job is pending already", body = JobInfo),
        (status = 400, description = "Unknown type or invalid parameters", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such library or file", body = ApiError),
        (status = 422, description = "Malformed body"),
    )
)]
pub(crate) async fn create_job(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(jobs): State<Jobs>,
    State(media): State<Media>,
    State(library): State<crate::Library>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    Json(body): Json<CreateJob>,
) -> Result<Response, AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())?;
    if !CREATABLE.contains(&body.kind.as_str()) {
        return Err(AuthError::Invalid(format!(
            "unknown job type {:?}; known: {}",
            body.kind,
            CREATABLE.join(", ")
        )));
    }
    if body.kind == kinds::TRANSCODE_OPTIMIZE {
        // {"file_id": <int>, "bitrate_kbps": 4000 | 8000} (SRV-012).
        let (file, kbps) =
            crate::transcode::optimize::params(&body.params).map_err(AuthError::Invalid)?;
        crate::stream::file_path(&library, &media, file).await?;
        let job = NewJob::new(body.kind, json!({"file_id": file, "bitrate_kbps": kbps}))
            .priority(match body.priority {
                JobPriority::Background => priority::BACKGROUND,
                JobPriority::UserWaiting => priority::USER_WAITING,
            })
            .max_attempts(2);
        return submitted(jobs, job, who.as_ref()).await;
    }
    let Some(params) = body.params.as_object() else {
        return Err(AuthError::Invalid("params must be an object".to_owned()));
    };
    // library_scan: {"library_id": <int>} or {}.
    let library = match params.get("library_id") {
        None | Some(Value::Null) => None,
        Some(v) => Some(
            v.as_i64()
                .ok_or_else(|| AuthError::Invalid("library_id must be an integer".to_owned()))?,
        ),
    };
    if let Some(unknown) = params.keys().find(|k| *k != "library_id") {
        return Err(AuthError::Invalid(format!("unknown parameter {unknown:?}")));
    }
    if let Some(id) = library {
        let catalog = Arc::clone(media.catalog());
        let exists = tokio::task::spawn_blocking(move || catalog.sources())
            .await
            .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
            .map_err(|e| AuthError::Internal(e.to_string()))?
            .iter()
            .any(|s| s.id == id);
        if !exists {
            return Err(AuthError::NotFound("no such library"));
        }
    }
    let params = library.map_or_else(empty_object, |id| json!({"library_id": id}));
    let job = NewJob::new(body.kind, params)
        .priority(match body.priority {
            JobPriority::Background => priority::BACKGROUND,
            JobPriority::UserWaiting => priority::USER_WAITING,
        })
        .max_attempts(3);
    submitted(jobs, job, who.as_ref()).await
}

/// Queues `job` (made by `who`): 201 with a new job, 200 with the same one
/// pending already.
async fn submitted(
    jobs: Jobs,
    mut job: NewJob,
    who: Option<&Extension<Principal>>,
) -> Result<Response, AuthError> {
    if let Some(Extension(p)) = who
        && let Some(device) = &p.device_id
    {
        job = job.created_by_device(device.clone());
    }
    let (job, new) = blocking(move || jobs.submit(&job)).await?;
    let status = if new {
        StatusCode::CREATED
    } else {
        StatusCode::OK
    };
    Ok((status, Json(JobInfo::from(job))).into_response())
}

/// Lists jobs.
///
/// In scheduling order, filtered by state and type. For an administrator.
#[utoipa::path(
    get,
    path = "/api/v1/jobs",
    tag = "jobs",
    operation_id = "listJobs",
    params(JobsQuery),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The jobs", body = JobList),
        (status = 400, description = "Unknown state", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn list_jobs(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(jobs): State<Jobs>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    Query(query): Query<JobsQuery>,
) -> Result<Response, AuthError> {
    may_read(&auth, who.as_ref(), peer)?;
    let states = query
        .state
        .as_deref()
        .unwrap_or_default()
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| {
            s.parse::<JobState>()
                .map_err(|_| AuthError::Invalid(format!("unknown state {s:?}")))
        })
        .collect::<Result<Vec<_>, _>>()?;
    let limit = query.limit.unwrap_or(MAX_LIST).clamp(1, MAX_LIST);
    let kind = query.kind;
    let list = blocking(move || jobs.queue.list(&states)).await?;
    let jobs = list
        .into_iter()
        .filter(|j| kind.as_deref().is_none_or(|k| j.kind == k))
        .take(limit)
        .map(JobInfo::from)
        .collect();
    Ok(Json(JobList { jobs }).into_response())
}

/// Reads one job.
///
/// For an administrator.
#[utoipa::path(
    get,
    path = "/api/v1/jobs/{id}",
    tag = "jobs",
    operation_id = "getJob",
    params(("id" = i64, Path, description = "Job id")),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The job", body = JobInfo),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such job", body = ApiError),
    )
)]
pub(crate) async fn get_job(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(jobs): State<Jobs>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
) -> Result<Response, AuthError> {
    may_read(&auth, who.as_ref(), peer)?;
    let job = blocking(move || jobs.queue.get(id)).await?;
    Ok(Json(JobInfo::from(job)).into_response())
}

/// Deletes a finished job.
///
/// Only `done`, `failed` and `cancelled` jobs; cancel a pending one first.
/// For an administrator signed in with a password.
#[utoipa::path(
    delete,
    path = "/api/v1/jobs/{id}",
    tag = "jobs",
    operation_id = "deleteJob",
    params(("id" = i64, Path, description = "Job id")),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Deleted"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such job", body = ApiError),
        (status = 409, description = "The job is not finished", body = ApiError),
    )
)]
pub(crate) async fn delete_job(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(jobs): State<Jobs>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
) -> Result<Response, AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())?;
    blocking(move || jobs.queue.remove(id)).await?;
    Ok(StatusCode::NO_CONTENT.into_response())
}

/// Pauses, resumes, cancels or retries a job.
///
/// `pause` stops a running job at its next checkpoint (it becomes `paused`
/// when its handler returns; the event stream tells when); `resume` queues a
/// paused one again; `cancel` stops one for good; `retry` queues a failed
/// one again. A step the job's state does not allow gets 409. For an
/// administrator signed in with a password.
#[utoipa::path(
    post,
    path = "/api/v1/jobs/{id}/{action}",
    tag = "jobs",
    operation_id = "controlJob",
    params(
        ("id" = i64, Path, description = "Job id"),
        ("action" = JobAction, Path, description = "`pause`, `resume`, `cancel` or `retry`"),
    ),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The job after the step", body = JobInfo),
        (status = 400, description = "Unknown action"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such job", body = ApiError),
        (status = 409, description = "Not allowed in the job's state", body = ApiError),
    )
)]
pub(crate) async fn control_job(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(jobs): State<Jobs>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    UrlPath((id, action)): UrlPath<(i64, JobAction)>,
) -> Result<Response, AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())?;
    let job = blocking(move || match action {
        JobAction::Pause => jobs.queue.pause(id),
        JobAction::Resume => jobs.queue.resume(id),
        JobAction::Cancel => jobs.queue.cancel(id),
        JobAction::Retry => jobs.queue.retry(id),
    })
    .await?;
    Ok(Json(JobInfo::from(job)).into_response())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn update(step: ScanStep, processed: u64, total: Option<u64>) -> ScanUpdate {
        let mut u = ScanUpdate {
            phase: pa_catalog::ScanPhase::Analyzing,
            step,
            source_id: Some(1),
            files_found: 0,
            processed,
            total,
            current_path: None,
            error: None,
            error_code: None,
            denied_dir: None,
        };
        u.files_found = processed;
        u
    }

    #[test]
    fn estimate_grows_through_the_steps() {
        let mut last = 0.0;
        for step in [
            ScanStep::Connecting,
            ScanStep::Listing,
            ScanStep::Folders,
            ScanStep::Probing,
            ScanStep::Recognizing,
            ScanStep::Finishing,
            ScanStep::Done,
        ] {
            let p = estimate(&update(step, 5, Some(10)), 0, 1);
            assert!(p >= last, "{step:?}: {p} < {last}");
            last = p;
        }
        assert!((estimate(&update(ScanStep::Done, 0, None), 0, 1) - 1.0).abs() < 1e-9);
        // Second of two libraries starts at one half.
        assert!(estimate(&update(ScanStep::Connecting, 0, None), 1, 2) >= 0.5);
        // Listing without a total stays below its end.
        assert!(estimate(&update(ScanStep::Listing, 100_000, None), 0, 1) < 0.25);
    }

    #[test]
    fn create_body_defaults() {
        let body: CreateJob = serde_json::from_value(json!({"type": "library_scan"})).unwrap();
        assert_eq!(body.params, json!({}));
        assert_eq!(body.priority, JobPriority::UserWaiting);
        assert!(serde_json::from_value::<CreateJob>(json!({"type": "x", "bogus": 1})).is_err());
    }
}
