// SPDX-License-Identifier: MPL-2.0
//! Storage on the server (SRV-015, ADR-NNNN «Хранилище на сервере»).
//!
//! The server runs the storage manager of the core (`pa-storage`,
//! CORE-012) over its `library.sqlite3` and its job queue:
//!
//! - **Targets** — folders jobs write to (recordings, downloads, the
//!   transcode cache…), each with a quota and a free-space reserve. They
//!   come from `[[storage.targets]]` (applied at every start, read-only for
//!   the API) or from an app (`PUT /api/v1/storage/targets/{id}`, a folder
//!   inside the allowed roots of `[folders]`).
//! - **Admission and monitor** — a job with `target_storage` starts only if
//!   it fits above the reserve and inside the quota; every
//!   `[storage] monitor_secs` the monitor pauses the jobs of a target whose
//!   free space fell below the reserve (live recordings only at the hard
//!   reserve, after the trash was emptied for them) and tells the
//!   administrators with a `storage.alert` event — once when the target
//!   becomes short, again when more jobs are paused, and `ok` when it
//!   recovers. Paused jobs continue by themselves once space is freed.
//! - **Retention and trash** — rules per target or group (keep N, X days,
//!   watched after Y days, keep favourites); the `cleanup` job, every
//!   `[storage] cleanup_hours` and on request, moves expired files to the
//!   target's `.trash/` and deletes what has been there for 7 days. The
//!   trash can be listed, restored and emptied item by item.
//! - **Dashboard** — `GET /api/v1/storage`: targets with their space, use
//!   by category (target kind), the largest groups (channels), what the
//!   next cleanup deletes, the trash and the jobs waiting for space.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use axum::Extension;
use axum::extract::{ConnectInfo, Path as UrlPath, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Json, Response};
use pa_jobs::{JobQueue, JobState, NewJob, PauseReason, kinds, priority};
use pa_storage::{
    Error as StorageError, FsStats, Item, MonitorDriver, MonitorReport, RetentionRule,
    StorageManager, Target, TargetKind, Usage,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use utoipa::{IntoParams, ToSchema};

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::config::{StorageConfig, StorageTargetConfig};
use crate::events::{Events, JobInfo, ServerEvent};
use crate::http::PeerAddr;
use crate::jobs::Jobs;
use crate::libraries::Libraries;

const GIB: u64 = 1 << 30;
/// Groups in `top_groups` of the dashboard.
const TOP_GROUPS: usize = 10;
/// Items in `next_deletions` of the dashboard.
const NEXT_DELETIONS: usize = 50;

/// State of a target: enough space.
pub const STATE_OK: &str = "ok";
/// Free space is below the reserve.
pub const STATE_RESERVE: &str = "disk_reserve";
/// Kept files (and what jobs write) exceed the quota.
pub const STATE_QUOTA: &str = "quota";
/// The folder is not available (unmounted share, removed disk).
pub const STATE_UNAVAILABLE: &str = "disk_unavailable";

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// `storage.alert`: a storage target ran short of space and its jobs were
/// paused, or it has enough space again (`state` = `ok`).
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct StorageAlert {
    /// The target.
    pub target_id: String,
    /// Its kind: `library`, `downloads`, `recordings`, `transcode_cache`.
    pub kind: String,
    /// `disk_reserve`, `quota`, `disk_unavailable` or `ok`. Clients treat
    /// unknown values as `disk_reserve`.
    pub state: String,
    /// Jobs paused by this check; they continue by themselves once space
    /// is freed.
    pub paused_jobs: Vec<i64>,
    /// Live recordings among them: the recording has a gap from now on.
    pub live_paused_jobs: Vec<i64>,
    /// Free bytes now; absent if the folder is not available.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub available: Option<u64>,
    /// Free space the target keeps, bytes.
    pub reserve: u64,
    /// Quota, bytes, if any.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub quota: Option<u64>,
    /// Bytes of kept files.
    pub used: u64,
}

/// Settings of a storage target (`PUT /api/v1/storage/targets/{id}`).
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct TargetSettings {
    /// `library`, `downloads`, `recordings` or `transcode_cache`.
    pub kind: String,
    /// Absolute path of an existing folder inside the allowed roots
    /// (`GET /api/v1/folders/roots`).
    pub path: String,
    /// At most this many bytes of kept files.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub quota_bytes: Option<u64>,
    /// At most this share of the volume, (0, 100]. With both quotas the
    /// smaller wins.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub quota_percent: Option<f64>,
    /// Keep at least this many bytes free.
    #[serde(default)]
    pub reserve_bytes: u64,
    /// Keep at least this share of the volume free, [0, 100). With both
    /// reserves the larger wins.
    #[serde(default)]
    pub reserve_percent: f64,
}

/// Space of a target now.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct TargetUsage {
    /// `ok`, `disk_reserve`, `quota` or `disk_unavailable`.
    pub state: String,
    /// Size of the volume; absent if it is not available.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total: Option<u64>,
    /// Free bytes; absent if the volume is not available.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub available: Option<u64>,
    /// Free space kept, bytes (the larger of the two reserves).
    pub reserve: u64,
    /// Free space a live recording still writes into, bytes.
    pub hard_reserve: u64,
    /// Quota, bytes (the smaller of the two), if any.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub quota: Option<u64>,
    /// Bytes of kept files.
    pub used: u64,
    /// Bytes in the trash.
    pub trash: u64,
    /// Bytes running jobs still expect to write.
    pub pending: u64,
}

/// A storage target with its space.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct TargetInfo {
    /// `[a-z0-9_-]+`; jobs refer to it.
    pub id: String,
    /// `config`: from `[[storage.targets]]`, read-only for the API;
    /// `api`: added from an app.
    pub managed: String,
    /// Settings.
    pub settings: TargetSettings,
    /// Space now.
    pub usage: TargetUsage,
}

/// Use of one kind of target.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct CategoryUsage {
    /// `library`, `downloads`, `recordings` or `transcode_cache`.
    pub kind: String,
    /// Targets of this kind.
    pub targets: u32,
    /// Kept files.
    pub items: u64,
    /// Bytes of kept files.
    pub used: u64,
    /// Bytes in the trash.
    pub trash: u64,
}

/// One retention group (a channel, a recording rule) by size.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct GroupUsage {
    /// The target.
    pub target_id: String,
    /// The group key (for Twitch recordings: the channel).
    pub group: String,
    /// Kept files.
    pub items: u64,
    /// Their bytes.
    pub bytes: u64,
}

/// A file the server keeps in a target.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct StoredItem {
    /// Item id.
    pub id: i64,
    /// The target.
    pub target_id: String,
    /// Path inside the target, `/`-separated.
    pub path: String,
    /// Retention group, if any.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub group: Option<String>,
    /// Size, bytes.
    pub size_bytes: u64,
    /// Kept by retention whatever the rules say.
    pub favorite: bool,
    /// Watched at, Unix ms.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub watched_ms: Option<i64>,
    /// Stored at, Unix ms.
    pub created_ms: i64,
    /// In the trash since, Unix ms; deleted for good 7 days later.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub trashed_ms: Option<i64>,
}

impl From<Item> for StoredItem {
    fn from(i: Item) -> Self {
        Self {
            id: i.id,
            target_id: i.target_id,
            path: i.rel_path,
            group: i.group_key,
            size_bytes: i.size_bytes,
            favorite: i.favorite,
            watched_ms: i.watched_at_ms,
            created_ms: i.created_at_ms,
            trashed_ms: i.trashed_at_ms,
        }
    }
}

/// A file the next cleanup moves to the trash.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct Deletion {
    /// The file.
    pub item: StoredItem,
    /// `keep_last`, `max_age` or `watched`.
    pub reason: String,
}

/// A retention rule of a target, or of one group in it.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Retention {
    /// The target.
    pub target_id: String,
    /// The group; absent: the default of every group of the target
    /// without its own rule.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group: Option<String>,
    /// Keep the newest N files of each group.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub keep_last: Option<u32>,
    /// Delete files older than X days.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub max_age_days: Option<u32>,
    /// Delete watched files Y days after they were watched.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub watched_after_days: Option<u32>,
    /// Never delete favourites (default `true`).
    #[serde(default = "yes")]
    pub keep_favorites: bool,
}

fn yes() -> bool {
    true
}

impl From<RetentionRule> for Retention {
    fn from(r: RetentionRule) -> Self {
        Self {
            target_id: r.target_id,
            group: r.group_key,
            keep_last: r.keep_last,
            max_age_days: r.max_age_days,
            watched_after_days: r.watched_after_days,
            keep_favorites: r.keep_favorites,
        }
    }
}

impl From<Retention> for RetentionRule {
    fn from(r: Retention) -> Self {
        Self {
            target_id: r.target_id,
            group_key: r.group,
            keep_last: r.keep_last,
            max_age_days: r.max_age_days,
            watched_after_days: r.watched_after_days,
            keep_favorites: r.keep_favorites,
        }
    }
}

/// `GET /api/v1/storage`: how the server's storage is used.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct StorageDashboard {
    /// Targets, by id.
    pub targets: Vec<TargetInfo>,
    /// Use by target kind.
    pub categories: Vec<CategoryUsage>,
    /// The largest groups (channels), at most 10.
    pub top_groups: Vec<GroupUsage>,
    /// What the next cleanup moves to the trash, at most 50.
    pub next_deletions: Vec<Deletion>,
    /// Files the next cleanup moves to the trash, all of them.
    pub next_deletions_count: u64,
    /// Their bytes.
    pub next_deletions_bytes: u64,
    /// Retention rules.
    pub retention: Vec<Retention>,
    /// Files in the trash.
    pub trash_items: u64,
    /// Their bytes.
    pub trash_bytes: u64,
    /// Jobs waiting for space or paused for it.
    pub waiting_jobs: Vec<i64>,
}

fn kind_of(target: &Target) -> String {
    target.kind.as_str().to_owned()
}

/// The state of a target from its usage.
fn state_of(u: &Usage) -> &'static str {
    if u.available.is_none() {
        STATE_UNAVAILABLE
    } else if u.below_reserve() {
        STATE_RESERVE
    } else if u.quota.is_some_and(|q| u.used > q) {
        STATE_QUOTA
    } else {
        STATE_OK
    }
}

fn target_from_config(t: &StorageTargetConfig) -> Result<Target, crate::Error> {
    let kind: TargetKind = t
        .kind
        .parse()
        .map_err(|e| crate::Error::Config(format!("[[storage.targets]] {}: {e}", t.id)))?;
    let mut target = Target::new(&t.id, kind, &t.path);
    target.quota_bytes = t.quota_gb.map(|g| g.saturating_mul(GIB));
    target.quota_percent = t.quota_percent.map(f64::from);
    target.reserve_bytes = t.reserve_gb.unwrap_or(0).saturating_mul(GIB);
    target.reserve_percent = t.reserve_percent.map_or(0.0, f64::from);
    Ok(target)
}

fn settings_of(t: &Target) -> TargetSettings {
    TargetSettings {
        kind: kind_of(t),
        path: t.path.to_string_lossy().into_owned(),
        quota_bytes: t.quota_bytes,
        quota_percent: t.quota_percent,
        reserve_bytes: t.reserve_bytes,
        reserve_percent: t.reserve_percent,
    }
}

fn usage_of(u: &Usage) -> TargetUsage {
    TargetUsage {
        state: state_of(u).to_owned(),
        total: u.total,
        available: u.available,
        reserve: u.reserve,
        hard_reserve: u.hard_reserve,
        quota: u.quota,
        used: u.used,
        trash: u.trash,
        pending: u.pending,
    }
}

struct Inner {
    manager: StorageManager,
    queue: JobQueue,
    events: Events,
    config: StorageConfig,
    /// Ids of the targets from the config.
    config_ids: Vec<String>,
    /// Targets short of space and why (edge-triggered alerts).
    short: Mutex<HashMap<String, &'static str>>,
}

/// The storage of the server; cheap to clone.
#[derive(Clone)]
pub struct Storage {
    inner: Arc<Inner>,
}

impl std::fmt::Debug for Storage {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Storage").finish_non_exhaustive()
    }
}

impl Storage {
    /// Opens the storage manager on the library database (blocking),
    /// applies the config targets, wires it into the job queue (admission
    /// gate, `cleanup` handler) and deletes what finished jobs left in the
    /// targets' `.tmp/`. `fs` tells free space: [`pa_storage::SystemFs`]
    /// in the server, [`pa_storage::FakeFs`] in tests.
    pub fn open(
        library_path: &Path,
        config: &StorageConfig,
        fs: Arc<dyn FsStats>,
        queue: &JobQueue,
        events: &Events,
    ) -> Result<Self, crate::Error> {
        let error = |e: StorageError| crate::Error::Media(format!("storage: {e}"));
        let manager = StorageManager::open(
            library_path,
            pa_storage::StorageConfig {
                fs,
                ..pa_storage::StorageConfig::default()
            },
        )
        .map_err(error)?;
        for t in &config.targets {
            let target = target_from_config(t)?;
            manager.set_target(&target).map_err(|e| {
                crate::Error::Config(format!("[[storage.targets]] {}: {e}", t.id))
            })?;
        }
        manager.attach(queue);
        match manager.clean_tmp(queue) {
            Ok(0) => {}
            Ok(n) => tracing::info!(entries = n, "storage: left-over temporary files deleted"),
            Err(e) => tracing::warn!(error = %e, "storage: cannot clean temporary files"),
        }
        Ok(Self {
            inner: Arc::new(Inner {
                manager,
                queue: queue.clone(),
                events: events.clone(),
                config: config.clone(),
                config_ids: config.targets.iter().map(|t| t.id.clone()).collect(),
                short: Mutex::new(HashMap::new()),
            }),
        })
    }

    /// The storage manager of the core.
    pub fn manager(&self) -> &StorageManager {
        &self.inner.manager
    }

    /// One monitor pass (blocking): pauses the jobs of targets short of
    /// space and publishes the alerts it makes, which it also returns.
    pub fn check(&self) -> Result<Vec<StorageAlert>, StorageError> {
        let report = self.inner.manager.check(&self.inner.queue)?;
        Ok(self.notify(&report))
    }

    /// Starts the monitor thread: [`check`](Self::check) every
    /// `[storage] monitor_secs`. Stops when the driver is dropped.
    pub(crate) fn start_monitor(&self) -> MonitorDriver {
        let this = self.clone();
        let interval = Duration::from_secs(self.inner.config.monitor_secs.max(1));
        self.inner
            .manager
            .start_monitor(self.inner.queue.clone(), interval, move |report| {
                this.notify(report);
            })
    }

    /// Queues the `cleanup` job (retention and the 7-day trash) unless one
    /// is pending already. Returns the job and whether it is new.
    pub fn request_cleanup(&self, jobs: &Jobs) -> Result<(pa_jobs::Job, bool), pa_jobs::Error> {
        let job = NewJob::new(kinds::CLEANUP, json!({}))
            .priority(priority::BACKGROUND)
            .max_attempts(3);
        jobs.submit(&job)
    }

    /// Queues the cleanup at start and every `[storage] cleanup_hours`
    /// while there are targets.
    pub(crate) fn schedule_cleanup(&self, jobs: Jobs) -> Option<tokio::task::JoinHandle<()>> {
        let hours = self.inner.config.cleanup_hours;
        if hours == 0 {
            return None;
        }
        let this = self.clone();
        Some(tokio::spawn(async move {
            let mut every = tokio::time::interval(Duration::from_secs(hours.saturating_mul(3600)));
            loop {
                every.tick().await;
                let (s, j) = (this.clone(), jobs.clone());
                let _ = tokio::task::spawn_blocking(move || {
                    if s.inner.manager.targets().is_empty() {
                        return;
                    }
                    if let Err(e) = s.request_cleanup(&j) {
                        tracing::warn!(error = %e, "storage: cannot queue the cleanup");
                    }
                })
                .await;
            }
        }))
    }

    /// Alerts for a monitor report: a target that became short of space or
    /// has more jobs paused, and one that recovered. Publishes them as
    /// `storage.alert`.
    fn notify(&self, report: &MonitorReport) -> Vec<StorageAlert> {
        let mut paused: HashMap<String, Vec<i64>> = HashMap::new();
        for &id in &report.paused {
            if let Some(target) = self
                .inner
                .queue
                .get(id)
                .ok()
                .and_then(|j| j.target_storage)
            {
                paused.entry(target).or_default().push(id);
            }
        }
        let targets: HashMap<String, Target> = self
            .inner
            .manager
            .targets()
            .into_iter()
            .map(|t| (t.id.clone(), t))
            .collect();
        let mut alerts = Vec::new();
        let mut short = lock(&self.inner.short);
        short.retain(|id, _| targets.contains_key(id));
        for u in &report.usage {
            let jobs = paused.remove(&u.target_id).unwrap_or_default();
            let mut state = state_of(u);
            if state == STATE_OK && !jobs.is_empty() {
                // Paused for what running jobs wrote past the quota.
                state = STATE_QUOTA;
            }
            let before = short.get(&u.target_id).copied();
            let alert = if state == STATE_OK {
                short.remove(&u.target_id);
                before.is_some()
            } else {
                short.insert(u.target_id.clone(), state);
                before != Some(state) || !jobs.is_empty()
            };
            if !alert {
                continue;
            }
            let live = jobs
                .iter()
                .copied()
                .filter(|id| report.live_paused.contains(id))
                .collect();
            let alert = StorageAlert {
                target_id: u.target_id.clone(),
                kind: targets
                    .get(&u.target_id)
                    .map(kind_of)
                    .unwrap_or_default(),
                state: state.to_owned(),
                paused_jobs: jobs,
                live_paused_jobs: live,
                available: u.available,
                reserve: u.reserve,
                quota: u.quota,
                used: u.used,
            };
            if state == STATE_OK {
                tracing::info!(target = %alert.target_id, "storage: enough space again");
            } else {
                tracing::warn!(
                    target = %alert.target_id,
                    state,
                    paused = alert.paused_jobs.len(),
                    "storage: target is short of space"
                );
            }
            self.inner
                .events
                .publish(ServerEvent::StorageAlert(alert.clone()));
            alerts.push(alert);
        }
        alerts
    }

    /// The dashboard (blocking).
    pub fn dashboard(&self) -> Result<StorageDashboard, StorageError> {
        let manager = &self.inner.manager;
        let targets = manager.targets();
        let usage: HashMap<String, Usage> = manager
            .usage()?
            .into_iter()
            .map(|u| (u.target_id.clone(), u))
            .collect();
        let mut categories: Vec<CategoryUsage> = Vec::new();
        let mut groups: HashMap<(String, String), (u64, u64)> = HashMap::new();
        let mut infos = Vec::new();
        for t in &targets {
            let items = manager.items(&t.id)?;
            for i in &items {
                if let Some(g) = &i.group_key {
                    let e = groups.entry((t.id.clone(), g.clone())).or_default();
                    e.0 += 1;
                    e.1 = e.1.saturating_add(i.size_bytes);
                }
            }
            let u = usage.get(&t.id);
            let kind = kind_of(t);
            let pos = match categories.iter().position(|c| c.kind == kind) {
                Some(p) => p,
                None => {
                    categories.push(CategoryUsage {
                        kind: kind.clone(),
                        targets: 0,
                        items: 0,
                        used: 0,
                        trash: 0,
                    });
                    categories.len() - 1
                }
            };
            let c = &mut categories[pos];
            c.targets += 1;
            c.items += items.len() as u64;
            c.used = c.used.saturating_add(u.map_or(0, |u| u.used));
            c.trash = c.trash.saturating_add(u.map_or(0, |u| u.trash));
            if let Some(u) = u {
                infos.push(TargetInfo {
                    id: t.id.clone(),
                    managed: self.managed(&t.id).to_owned(),
                    settings: settings_of(t),
                    usage: usage_of(u),
                });
            }
        }
        categories.sort_by(|a, b| b.used.cmp(&a.used).then_with(|| a.kind.cmp(&b.kind)));
        let mut top_groups: Vec<GroupUsage> = groups
            .into_iter()
            .map(|((target_id, group), (items, bytes))| GroupUsage {
                target_id,
                group,
                items,
                bytes,
            })
            .collect();
        top_groups.sort_by(|a, b| {
            b.bytes
                .cmp(&a.bytes)
                .then_with(|| a.target_id.cmp(&b.target_id))
                .then_with(|| a.group.cmp(&b.group))
        });
        top_groups.truncate(TOP_GROUPS);
        let plan = manager.plan_retention()?;
        let next_deletions_count = plan.len() as u64;
        let next_deletions_bytes = plan.iter().map(|e| e.item.size_bytes).sum();
        let next_deletions = plan
            .into_iter()
            .take(NEXT_DELETIONS)
            .map(|e| Deletion {
                reason: e.reason.as_str().to_owned(),
                item: e.item.into(),
            })
            .collect();
        let trash = manager.trash()?;
        let mut waiting_jobs: Vec<i64> = self
            .inner
            .queue
            .list(&[JobState::WaitingResources, JobState::Paused])
            .map_err(StorageError::Jobs)?
            .into_iter()
            .filter(|j| {
                j.target_storage.is_some()
                    && (j.state == JobState::WaitingResources
                        || j.pause_reason == Some(PauseReason::Resources))
            })
            .map(|j| j.id)
            .collect();
        waiting_jobs.sort_unstable();
        Ok(StorageDashboard {
            targets: infos,
            categories,
            top_groups,
            next_deletions,
            next_deletions_count,
            next_deletions_bytes,
            retention: manager
                .retention_rules()?
                .into_iter()
                .map(Retention::from)
                .collect(),
            trash_items: trash.len() as u64,
            trash_bytes: trash.iter().map(|i| i.size_bytes).sum(),
            waiting_jobs,
        })
    }

    fn managed(&self, id: &str) -> &'static str {
        if self.is_config(id) { "config" } else { "api" }
    }

    fn is_config(&self, id: &str) -> bool {
        self.inner.config_ids.iter().any(|c| c == id)
    }

    /// The target `id` with its space now.
    fn info(&self, id: &str) -> Result<TargetInfo, StorageError> {
        let target = self.inner.manager.target(id)?;
        let usage = self
            .inner
            .manager
            .usage()?
            .into_iter()
            .find(|u| u.target_id == id)
            .ok_or_else(|| StorageError::NoTarget(id.to_owned()))?;
        Ok(TargetInfo {
            id: id.to_owned(),
            managed: self.managed(id).to_owned(),
            settings: settings_of(&target),
            usage: usage_of(&usage),
        })
    }
}

// --- handlers --------------------------------------------------------------------

type Who = Option<Extension<Principal>>;

fn admin(auth: &Auth, who: &Who, peer: SocketAddr) -> Result<(), AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())
}

fn storage_error(e: StorageError) -> AuthError {
    match e {
        StorageError::NoTarget(_) => AuthError::NotFound("no such storage target"),
        StorageError::NotFound(_) => AuthError::NotFound("no such file"),
        StorageError::Exists(_) => AuthError::Conflict("a file is in the way of the restore"),
        StorageError::Invalid(_) | StorageError::WontFit { .. } => {
            AuthError::Invalid(e.to_string())
        }
        other => AuthError::Internal(other.to_string()),
    }
}

async fn blocking<T, F>(f: F) -> Result<T, AuthError>
where
    T: Send + 'static,
    F: FnOnce() -> Result<T, StorageError> + Send + 'static,
{
    tokio::task::spawn_blocking(f)
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
        .map_err(storage_error)
}

/// The settings checked: a known kind, a folder inside the roots, sane
/// limits.
fn checked(
    id: &str,
    settings: &TargetSettings,
    libraries: &Libraries,
) -> Result<Target, AuthError> {
    let kind: TargetKind = settings.kind.parse().map_err(AuthError::Invalid)?;
    let path: PathBuf = libraries.confine(Path::new(&settings.path))?;
    if settings
        .quota_percent
        .is_some_and(|p| !(p > 0.0 && p <= 100.0))
    {
        return Err(AuthError::Invalid(
            "quota_percent must be in (0, 100]".to_owned(),
        ));
    }
    if !(0.0..100.0).contains(&settings.reserve_percent) {
        return Err(AuthError::Invalid(
            "reserve_percent must be in [0, 100)".to_owned(),
        ));
    }
    if settings.quota_bytes == Some(0) {
        return Err(AuthError::Invalid("quota_bytes must be positive".to_owned()));
    }
    let mut target = Target::new(id, kind, path);
    target.quota_bytes = settings.quota_bytes;
    target.quota_percent = settings.quota_percent;
    target.reserve_bytes = settings.reserve_bytes;
    target.reserve_percent = settings.reserve_percent;
    Ok(target)
}

/// Storage of the server.
///
/// Targets with their space, use by category, the largest groups
/// (channels), what the next cleanup deletes, retention rules, the trash
/// and the jobs waiting for space. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/storage",
    tag = "storage",
    operation_id = "storageDashboard",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Storage now", body = StorageDashboard),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn dashboard(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(storage): State<Storage>,
    who: Who,
) -> Result<Json<StorageDashboard>, AuthError> {
    admin(&auth, &who, peer)?;
    Ok(Json(blocking(move || storage.dashboard()).await?))
}

/// Adds or changes a storage target.
///
/// The folder must exist inside the allowed roots. Targets of the server
/// config cannot be changed here. For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/storage/targets/{id}",
    tag = "storage",
    operation_id = "setStorageTarget",
    params(("id" = String, Path, description = "Target id, `[a-z0-9_-]+`")),
    request_body = TargetSettings,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The target now", body = TargetInfo),
        (status = 400, description = "Invalid id, kind, path or limits", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator, or a folder outside the roots", body = ApiError),
        (status = 404, description = "No such folder", body = ApiError),
        (status = 409, description = "The target is set in the server config", body = ApiError),
    )
)]
pub(crate) async fn set_target(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(storage): State<Storage>,
    State(libraries): State<Libraries>,
    UrlPath(id): UrlPath<String>,
    who: Who,
    body: axum::body::Bytes,
) -> Result<Json<TargetInfo>, AuthError> {
    admin(&auth, &who, peer)?;
    let settings: TargetSettings = serde_json::from_slice(&body)
        .map_err(|e| AuthError::Invalid(format!("request body: {e}")))?;
    if storage.is_config(&id) {
        return Err(AuthError::Conflict(
            "the target is set in the server config",
        ));
    }
    let target = checked(&id, &settings, &libraries)?;
    Ok(Json(
        blocking(move || {
            storage.inner.manager.set_target(&target)?;
            storage.info(&target.id)
        })
        .await?,
    ))
}

/// Removes a storage target.
///
/// Its files stay on disk; the server forgets them, their retention rules
/// and its trash list. Targets of the server config cannot be removed
/// here. For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/storage/targets/{id}",
    tag = "storage",
    operation_id = "removeStorageTarget",
    params(("id" = String, Path, description = "Target id")),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Removed"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such target", body = ApiError),
        (status = 409, description = "The target is set in the server config", body = ApiError),
    )
)]
pub(crate) async fn remove_target(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(storage): State<Storage>,
    UrlPath(id): UrlPath<String>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, &who, peer)?;
    if storage.is_config(&id) {
        return Err(AuthError::Conflict(
            "the target is set in the server config",
        ));
    }
    let removed = blocking(move || storage.inner.manager.remove_target(&id)).await?;
    if removed {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(AuthError::NotFound("no such storage target"))
    }
}

/// Sets a retention rule.
///
/// Of a target (no `group`: the default of its groups) or of one group in
/// it; replaces the rule there was. The next cleanup applies it. For
/// administrators.
#[utoipa::path(
    put,
    path = "/api/v1/storage/retention",
    tag = "storage",
    operation_id = "setRetention",
    request_body = Retention,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The rule", body = Retention),
        (status = 400, description = "Malformed rule", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such target", body = ApiError),
    )
)]
pub(crate) async fn set_retention(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(storage): State<Storage>,
    who: Who,
    body: axum::body::Bytes,
) -> Result<Json<Retention>, AuthError> {
    admin(&auth, &who, peer)?;
    let rule: Retention = serde_json::from_slice(&body)
        .map_err(|e| AuthError::Invalid(format!("request body: {e}")))?;
    let back = rule.clone();
    blocking(move || {
        storage.inner.manager.target(&rule.target_id)?;
        storage.inner.manager.set_retention(&rule.into())
    })
    .await?;
    Ok(Json(back))
}

/// Which retention rule to remove.
#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct RuleQuery {
    /// The target.
    target_id: String,
    /// The group; absent: the target's default rule.
    group: Option<String>,
}

/// Removes a retention rule.
///
/// For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/storage/retention",
    tag = "storage",
    operation_id = "removeRetention",
    params(RuleQuery),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Removed"),
        (status = 400, description = "No target_id", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such rule", body = ApiError),
    )
)]
pub(crate) async fn remove_retention(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(storage): State<Storage>,
    who: Who,
    query: Result<Query<RuleQuery>, axum::extract::rejection::QueryRejection>,
) -> Result<StatusCode, AuthError> {
    admin(&auth, &who, peer)?;
    let Query(q) = query.map_err(|e| AuthError::Invalid(e.body_text()))?;
    let removed = blocking(move || {
        storage
            .inner
            .manager
            .remove_retention(&q.target_id, q.group.as_deref())
    })
    .await?;
    if removed {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(AuthError::NotFound("no such retention rule"))
    }
}

/// The trash.
///
/// Files moved there by retention, most recent first; each is deleted for
/// good 7 days after it was trashed. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/storage/trash",
    tag = "storage",
    operation_id = "storageTrash",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Files in the trash", body = Vec<StoredItem>),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn trash(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(storage): State<Storage>,
    who: Who,
) -> Result<Json<Vec<StoredItem>>, AuthError> {
    admin(&auth, &who, peer)?;
    let items = blocking(move || storage.inner.manager.trash()).await?;
    Ok(Json(items.into_iter().map(StoredItem::from).collect()))
}

/// Restores a file from the trash.
///
/// Back to its path in the target; a file already there is not
/// overwritten (409). For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/storage/trash/{id}/restore",
    tag = "storage",
    operation_id = "restoreFromTrash",
    params(("id" = i64, Path, description = "Item id")),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Restored", body = StoredItem),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such file", body = ApiError),
        (status = 409, description = "A file is in the way", body = ApiError),
    )
)]
pub(crate) async fn restore(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(storage): State<Storage>,
    UrlPath(id): UrlPath<i64>,
    who: Who,
) -> Result<Json<StoredItem>, AuthError> {
    admin(&auth, &who, peer)?;
    let item = blocking(move || storage.inner.manager.restore(id)).await?;
    Ok(Json(item.into()))
}

/// Deletes a file in the trash for good.
///
/// Only files in the trash. For administrators.
#[utoipa::path(
    delete,
    path = "/api/v1/storage/trash/{id}",
    tag = "storage",
    operation_id = "deleteFromTrash",
    params(("id" = i64, Path, description = "Item id")),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Deleted"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such file in the trash", body = ApiError),
    )
)]
pub(crate) async fn delete_from_trash(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(storage): State<Storage>,
    UrlPath(id): UrlPath<i64>,
    who: Who,
) -> Result<StatusCode, AuthError> {
    admin(&auth, &who, peer)?;
    blocking(move || {
        let manager = &storage.inner.manager;
        if manager.item(id)?.trashed_at_ms.is_none() {
            return Err(StorageError::NotFound(id));
        }
        manager.delete_item(id)
    })
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Runs the cleanup now.
///
/// Queues the `cleanup` job: retention moves expired files to the trash,
/// files trashed 7 days ago are deleted. Returns the pending one (200) if
/// it is queued already. For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/storage/cleanup",
    tag = "storage",
    operation_id = "runStorageCleanup",
    security((), ("bearer" = [])),
    responses(
        (status = 201, description = "Queued", body = JobInfo),
        (status = 200, description = "A cleanup is pending already", body = JobInfo),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn cleanup(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(storage): State<Storage>,
    State(jobs): State<Jobs>,
    who: Who,
) -> Result<Response, AuthError> {
    admin(&auth, &who, peer)?;
    let (job, new) = tokio::task::spawn_blocking(move || storage.request_cleanup(&jobs))
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
        .map_err(|e| AuthError::Internal(e.to_string()))?;
    let status = if new {
        StatusCode::CREATED
    } else {
        StatusCode::OK
    };
    Ok((status, Json(JobInfo::from(job))).into_response())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn usage(available: Option<u64>, used: u64, quota: Option<u64>) -> Usage {
        Usage {
            target_id: "rec".into(),
            total: Some(100),
            available,
            reserve: 10,
            hard_reserve: 2,
            quota,
            used,
            trash: 0,
            pending: 0,
        }
    }

    #[test]
    fn target_states() {
        assert_eq!(state_of(&usage(Some(50), 10, None)), STATE_OK);
        assert_eq!(state_of(&usage(Some(5), 10, None)), STATE_RESERVE);
        assert_eq!(state_of(&usage(None, 10, None)), STATE_UNAVAILABLE);
        assert_eq!(state_of(&usage(Some(50), 30, Some(20))), STATE_QUOTA);
    }

    #[test]
    fn config_targets_use_gib_and_percent() {
        let t = target_from_config(&StorageTargetConfig {
            id: "rec".into(),
            kind: "recordings".into(),
            path: "/srv/rec".into(),
            quota_gb: Some(2),
            quota_percent: None,
            reserve_gb: None,
            reserve_percent: Some(5),
        })
        .unwrap();
        assert_eq!(t.kind, TargetKind::Recordings);
        assert_eq!(t.quota_bytes, Some(2 * GIB));
        assert_eq!(t.reserve_bytes, 0);
        assert!((t.reserve_percent - 5.0).abs() < f64::EPSILON);
        let bad = StorageTargetConfig {
            kind: "music".into(),
            ..StorageTargetConfig {
                id: "x".into(),
                kind: String::new(),
                path: "/x".into(),
                quota_gb: None,
                quota_percent: None,
                reserve_gb: None,
                reserve_percent: None,
            }
        };
        assert!(target_from_config(&bad).is_err());
    }
}
