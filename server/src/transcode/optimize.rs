// SPDX-License-Identifier: MPL-2.0
//! Optimized copies for download (SRV-012, ADR-0195 «Оптимизация для
//! загрузки»).
//!
//! "Optimize for download": the server transcodes a file once into a
//! small MP4 (H.264 + AAC, the index in front) at 4 or 8 Mbit/s, and the
//! app downloads that file instead of the original through its usual
//! offline copy (`pa-offline`, NET-019) — a phone keeps a two-hour film in
//! 2–4 GiB instead of 20–60.
//!
//! - **A job** of the server queue (SRV-011) of type
//!   [`pa_jobs::kinds::TRANSCODE_OPTIMIZE`] with `{"file_id", "bitrate_kbps"}`:
//!   one at a time, survives a restart (an interrupted copy starts over),
//!   progress from FFmpeg's `-progress` on the event stream
//!   (`job.progress`; every signed-in user gets the events of these jobs).
//!   It holds `ActivityGuard(Transcode)` while FFmpeg runs, so an OS update
//!   waits (SRV-019).
//! - **FFmpeg** is the one of the transcode manager (SRV-008) with a
//!   command line from the whitelist ([`super::args::optimize`]).
//! - **Files**: `<data_dir>/optimized/<file id>-<kbps>.mp4` and a small
//!   `.json` next to it (the source's size and mtime: a changed source
//!   makes the copy stale; the `.json`'s mtime is "last used"). Before a
//!   job runs, copies unused for `optimized_keep_days` go, then the least
//!   recently used ones until the new copy fits `optimized_quota_gb` and
//!   leaves room on the volume (`crate::room`, BUG-872).
//! - **API** (any signed-in user): `POST /api/v1/files/{id}/optimize`
//!   asks for a copy (the same request again returns the same job or the
//!   ready copy), `GET /api/v1/files/{id}/optimized` tells the state of
//!   both bit rates, `GET /api/v1/files/{id}/optimized/{kbps}` serves the
//!   ready file with one `Range` (the access token, like
//!   `/api/v1/files/{id}`).

use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Arc;
use std::time::{Duration, SystemTime};

use axum::Extension;
use axum::extract::{Path as UrlPath, State};
use axum::http::HeaderMap;
use axum::response::{IntoResponse, Json, Response};
use pa_jobs::{JobContext, JobState, NewJob, RunOutcome, kinds, priority};
use pa_storage::{FsStats, SystemFs};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt as _, AsyncReadExt as _, BufReader};
use utoipa::ToSchema;

use super::args::{self, Optimize};
use super::decide::{self, AAC_STEREO_KBPS, AudioPlan, VideoPlan};
use super::{MediaInfo, TranscodeError, Transcoder};
use crate::Library;
use crate::activity::{Activity, ActivityKind};
use crate::api::ApiError;
use crate::auth::{AuthError, Principal};
use crate::config::TranscodeConfig;
use crate::jobs::Jobs;
use crate::media::{Media, private, user};
use crate::stream;

/// The bit rates a client may ask for, kbit/s (video and audio together).
pub const BITRATES: [u32; 2] = [4000, 8000];
/// Job type of an optimized copy.
pub const KIND: &str = kinds::TRANSCODE_OPTIMIZE;
/// How often a running copy checks for pause or cancel.
const POLL: Duration = Duration::from_millis(250);
const GIB: u64 = 1 << 30;

/// Tallest picture of a copy at `kbps`: 1080p at 8 Mbit/s, 720p below.
fn max_height(kbps: u32) -> u32 {
    if kbps >= 8000 { 1080 } else { 720 }
}

/// What FFmpeg makes of `info` at `kbps`: H.264 no taller than
/// [`max_height`] and stereo AAC of the default audio stream.
#[must_use]
pub fn plan(info: &MediaInfo, kbps: u32) -> (Option<VideoPlan>, Option<AudioPlan>) {
    let audio = decide::pick_audio(info, None).map(|a| AudioPlan::Aac {
        stream: a.index,
        channels: 2,
        bitrate_kbps: AAC_STEREO_KBPS,
    });
    let video = info.video.as_ref().map(|v| {
        let height = v.height.clamp(2, max_height(kbps)) & !1;
        VideoPlan::H264 {
            height,
            bitrate_kbps: kbps.saturating_sub(AAC_STEREO_KBPS).max(500),
        }
    });
    (video, audio)
}

/// Bytes a copy of `duration_s` at `kbps` takes, about.
#[must_use]
pub fn estimate(duration_s: f64, kbps: u32) -> u64 {
    (duration_s.max(0.0) * f64::from(kbps) * 1000.0 / 8.0 * 1.03) as u64
}

/// State of the optimized copy of a file at one bit rate.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, ToSchema)]
pub struct OptimizedCopy {
    /// Media file id.
    pub file_id: i64,
    /// `4000` or `8000`.
    pub bitrate_kbps: u32,
    /// `ready` (download it), `queued`, `running`, `paused`, `retrying`,
    /// `failed` (see `error`) or `none` (not asked for). Clients treat
    /// unknown values as `queued`.
    pub state: String,
    /// 0.0..=1.0 while running.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub progress: Option<f64>,
    /// Size of a ready copy, bytes.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<u64>,
    /// Size the copy will have, about, bytes (when the duration is known).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub estimated_size: Option<u64>,
    /// The job making it (`/api/v1/jobs/{id}`, events `job.*`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub job_id: Option<i64>,
    /// Why the last job failed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// Both copies of a file.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct OptimizedList {
    /// One per bit rate of [`BITRATES`].
    pub copies: Vec<OptimizedCopy>,
}

/// A request for a copy.
#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct OptimizeRequest {
    /// `4000` (about 1.8 GB per hour, 720p) or `8000` (about 3.6 GB per
    /// hour, 1080p).
    pub bitrate_kbps: u32,
}

/// What `<id>-<kbps>.json` says about a ready copy.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Meta {
    source_size: u64,
    source_mtime_ms: i64,
}

fn mtime_ms(m: &std::fs::Metadata) -> i64 {
    m.modified()
        .ok()
        .and_then(|t| t.duration_since(SystemTime::UNIX_EPOCH).ok())
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

fn meta_of(source: &Path) -> Option<Meta> {
    let m = std::fs::metadata(source).ok()?;
    Some(Meta {
        source_size: m.len(),
        source_mtime_ms: mtime_ms(&m),
    })
}

/// Parameters of a job: `(file_id, bitrate_kbps)`.
pub(crate) fn params(params: &Value) -> Result<(i64, u32), String> {
    let obj = params.as_object().ok_or("params must be an object")?;
    if let Some(unknown) = obj.keys().find(|k| *k != "file_id" && *k != "bitrate_kbps") {
        return Err(format!("unknown parameter {unknown:?}"));
    }
    let file = obj
        .get("file_id")
        .and_then(Value::as_i64)
        .ok_or("file_id must be an integer")?;
    let kbps = obj
        .get("bitrate_kbps")
        .and_then(Value::as_u64)
        .and_then(|k| u32::try_from(k).ok())
        .filter(|k| BITRATES.contains(k))
        .ok_or("bitrate_kbps must be 4000 or 8000")?;
    Ok((file, kbps))
}

/// Optimized copies: the job handler, the files and their quota; cheap to
/// clone.
#[derive(Clone)]
pub struct Optimizer {
    inner: Arc<Inner>,
}

struct Inner {
    dir: PathBuf,
    quota: u64,
    keep: Duration,
    transcoder: Transcoder,
    library: Library,
    media: Media,
    activity: Activity,
    runtime: tokio::runtime::Handle,
}

impl std::fmt::Debug for Optimizer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Optimizer")
            .field("dir", &self.inner.dir)
            .finish_non_exhaustive()
    }
}

/// A copy on disk.
struct OnDisk {
    file: PathBuf,
    meta: PathBuf,
    size: u64,
    used: SystemTime,
}

impl Optimizer {
    /// Copies in `dir`; unfinished files of a previous run are removed.
    /// Call from within the runtime.
    pub(crate) fn new(
        config: &TranscodeConfig,
        dir: PathBuf,
        transcoder: Transcoder,
        library: Library,
        media: Media,
        activity: Activity,
    ) -> Self {
        let this = Self {
            inner: Arc::new(Inner {
                dir,
                quota: config.optimized_quota_gb.saturating_mul(GIB),
                keep: Duration::from_secs(config.optimized_keep_days.saturating_mul(86_400)),
                transcoder,
                library,
                media,
                activity,
                runtime: tokio::runtime::Handle::current(),
            }),
        };
        if let Ok(entries) = std::fs::read_dir(&this.inner.dir) {
            for e in entries.flatten() {
                if e.path().extension().is_some_and(|x| x == "part") {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
        this.cleanup(0, None);
        this
    }

    /// Registers the job handler (one copy at a time) on `jobs`.
    pub(crate) fn register(&self, jobs: &Jobs) {
        let this = self.clone();
        jobs.queue()
            .register(KIND, move |ctx: &JobContext| this.run(ctx));
        jobs.queue().set_limit(KIND, 1);
    }

    /// The media file `id` on disk.
    async fn source(&self, id: i64) -> Result<PathBuf, AuthError> {
        Ok(
            stream::file_path(&self.inner.library, &self.inner.media, id)
                .await?
                .0,
        )
    }

    /// The duration of `source` if FFmpeg can tell it.
    async fn duration(&self, source: &Path) -> Option<f64> {
        self.inner
            .transcoder
            .probe(source)
            .await
            .ok()
            .map(|i| i.duration_s)
            .filter(|d| *d > 0.0)
    }

    fn file(&self, file_id: i64, kbps: u32) -> PathBuf {
        self.inner.dir.join(format!("{file_id}-{kbps}.mp4"))
    }

    fn meta_path(&self, file_id: i64, kbps: u32) -> PathBuf {
        self.inner.dir.join(format!("{file_id}-{kbps}.json"))
    }

    /// The ready copy of `file_id` at `kbps` made from `source` as it is
    /// now, and its size; a stale one is removed.
    fn ready(&self, file_id: i64, kbps: u32, source: &Path) -> Option<u64> {
        let file = self.file(file_id, kbps);
        let meta = self.meta_path(file_id, kbps);
        let size = std::fs::metadata(&file).ok()?.len();
        let saved: Option<Meta> = std::fs::read(&meta)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok());
        if saved.is_some() && saved == meta_of(source) {
            return Some(size);
        }
        let _ = std::fs::remove_file(&file);
        let _ = std::fs::remove_file(&meta);
        None
    }

    /// Marks a copy as used now (the quota removes the least recently used
    /// first).
    fn touch(&self, file_id: i64, kbps: u32) {
        if let Ok(f) = std::fs::File::options()
            .append(true)
            .open(self.meta_path(file_id, kbps))
        {
            let _ = f.set_modified(SystemTime::now());
        }
    }

    /// Removes copies unused for longer than the keep period, then the
    /// least recently used ones until `need` more bytes fit the quota
    /// (never `keep`, the copy being made). Returns the bytes in use.
    pub fn cleanup(&self, need: u64, keep: Option<&Path>) -> u64 {
        sweep(
            &self.inner.dir,
            self.inner.quota,
            self.inner.keep,
            need,
            keep,
        )
    }

    /// The state of the copy of `file_id` at `kbps` (`source`: the media
    /// file now; `duration_s` for the estimate).
    fn state(
        &self,
        jobs: &Jobs,
        file_id: i64,
        kbps: u32,
        source: &Path,
        duration_s: Option<f64>,
    ) -> Result<OptimizedCopy, pa_jobs::Error> {
        let mut copy = OptimizedCopy {
            file_id,
            bitrate_kbps: kbps,
            state: "none".to_owned(),
            progress: None,
            size: None,
            estimated_size: duration_s.map(|d| estimate(d, kbps)),
            job_id: None,
            error: None,
        };
        if let Some(size) = self.ready(file_id, kbps, source) {
            copy.state = "ready".to_owned();
            copy.size = Some(size);
            return Ok(copy);
        }
        let want = json!({"file_id": file_id, "bitrate_kbps": kbps});
        let latest = jobs
            .queue()
            .list(&[])?
            .into_iter()
            .filter(|j| j.kind == KIND && j.params == want)
            .max_by_key(|j| (j.created_at_ms, j.id));
        if let Some(job) = latest {
            match job.state {
                JobState::Done | JobState::Cancelled => {}
                JobState::Failed => {
                    copy.state = "failed".to_owned();
                    copy.error = job.error;
                    copy.job_id = Some(job.id);
                }
                JobState::WaitingResources => {
                    copy.state = "queued".to_owned();
                    copy.job_id = Some(job.id);
                }
                s => {
                    copy.state = s.as_str().to_owned();
                    copy.progress = job.progress;
                    copy.job_id = Some(job.id);
                }
            }
        }
        Ok(copy)
    }

    // --- the job ---------------------------------------------------------

    fn run(&self, ctx: &JobContext) -> RunOutcome {
        let (file_id, kbps) = match params(ctx.params()) {
            Ok(p) => p,
            Err(e) => return RunOutcome::Fatal(format!("bad_params: {e}")),
        };
        self.inner.runtime.block_on(self.make(ctx, file_id, kbps))
    }

    async fn make(&self, ctx: &JobContext, file_id: i64, kbps: u32) -> RunOutcome {
        let inner = &self.inner;
        let source = match stream::file_path(&inner.library, &inner.media, file_id).await {
            Ok((p, _)) => p,
            Err(AuthError::NotFound(m)) => return RunOutcome::Fatal(m.to_owned()),
            Err(e) => return RunOutcome::Retryable(e.to_string()),
        };
        if let Some(size) = self.ready(file_id, kbps, &source) {
            self.touch(file_id, kbps);
            return RunOutcome::Done(Some(
                json!({"file_id": file_id, "bitrate_kbps": kbps, "size": size}),
            ));
        }
        let Some(tools) = inner.transcoder.tools().await.cloned() else {
            return RunOutcome::Fatal(TranscodeError::Unavailable.to_string());
        };
        let info = match inner.transcoder.probe(&source).await {
            Ok(i) => i,
            Err(TranscodeError::Unavailable) => {
                return RunOutcome::Fatal(TranscodeError::Unavailable.to_string());
            }
            Err(e) => return RunOutcome::Retryable(e.to_string()),
        };
        let (video, audio) = plan(&info, kbps);
        if video.is_none() && audio.is_none() {
            return RunOutcome::Fatal("the file has no video or audio".to_owned());
        }
        let Some(encoder) = tools
            .encoder
            .or(video.is_none().then_some(args::Encoder::OpenH264))
        else {
            return RunOutcome::Fatal("FFmpeg has no H.264 encoder".to_owned());
        };
        if let Err(e) = tokio::fs::create_dir_all(&inner.dir).await {
            return RunOutcome::Retryable(format!("{}: {e}", inner.dir.display()));
        }
        let output = self.file(file_id, kbps);
        let need = estimate(info.duration_s, kbps);
        if need > inner.quota {
            return RunOutcome::Fatal(format!(
                "the copy (about {} MiB) is larger than the quota of optimized copies",
                need >> 20
            ));
        }
        let room = {
            let this = self.clone();
            let keep = output.clone();
            tokio::task::spawn_blocking(move || {
                let inner = &this.inner;
                make_room(&SystemFs, &inner.dir, inner.quota, inner.keep, need, &keep)
            })
            .await
        };
        if let Ok(Err(e)) = room {
            return RunOutcome::Fatal(e);
        }
        let part = output.with_extension("mp4.part");
        let command = args::optimize(&Optimize {
            input: &source,
            video,
            audio,
            encoder,
            output: &part,
        });
        let _guard = inner.activity.begin(ActivityKind::Transcode);
        tracing::info!(file = file_id, kbps, "optimizing for download");
        let outcome = self
            .ffmpeg(ctx, &tools, command, info.duration_s, file_id)
            .await;
        if !matches!(outcome, RunOutcome::Done(_)) {
            let _ = tokio::fs::remove_file(&part).await;
            return outcome;
        }
        let meta = match meta_of(&source) {
            Some(m) => m,
            None => {
                let _ = tokio::fs::remove_file(&part).await;
                return RunOutcome::Retryable("the source file went away".to_owned());
            }
        };
        let saved = serde_json::to_vec(&meta).unwrap_or_default();
        if let Err(e) = tokio::fs::rename(&part, &output).await {
            return RunOutcome::Retryable(format!("{}: {e}", output.display()));
        }
        if let Err(e) = tokio::fs::write(self.meta_path(file_id, kbps), saved).await {
            let _ = tokio::fs::remove_file(&output).await;
            return RunOutcome::Retryable(format!("meta: {e}"));
        }
        let size = tokio::fs::metadata(&output).await.map_or(0, |m| m.len());
        ctx.report_progress(1.0);
        tracing::info!(file = file_id, kbps, size, "optimized copy ready");
        RunOutcome::Done(Some(
            json!({"file_id": file_id, "bitrate_kbps": kbps, "size": size}),
        ))
    }

    /// Runs FFmpeg, reporting its progress, until it ends or the job is
    /// asked to stop.
    async fn ffmpeg(
        &self,
        ctx: &JobContext,
        tools: &super::Tools,
        command: Vec<std::ffi::OsString>,
        duration_s: f64,
        file_id: i64,
    ) -> RunOutcome {
        let mut cmd = tools.command(&tools.ffmpeg);
        cmd.args(command).stdout(Stdio::piped());
        let mut child = match cmd.spawn() {
            Ok(c) => c,
            Err(e) => return RunOutcome::Fatal(format!("ffmpeg: {e}")),
        };
        let mut lines = child.stdout.take().map(|o| BufReader::new(o).lines());
        // The last words of FFmpeg, for the job's error.
        let stderr = child.stderr.take().map(|mut e| {
            tokio::spawn(async move {
                let mut buf = Vec::new();
                let _ = (&mut e).take(64 * 1024).read_to_end(&mut buf).await;
                String::from_utf8_lossy(&buf).trim().to_owned()
            })
        });
        let mut poll = tokio::time::interval(POLL);
        let duration_us = (duration_s * 1_000_000.0).max(1.0);
        loop {
            tokio::select! {
                line = async {
                    match lines.as_mut() {
                        Some(l) => l.next_line().await,
                        None => std::future::pending().await,
                    }
                } => match line {
                    Ok(Some(line)) => {
                        // `out_time_us` (and the older `out_time_ms`, also
                        // in microseconds).
                        let us = line
                            .strip_prefix("out_time_us=")
                            .or_else(|| line.strip_prefix("out_time_ms="))
                            .and_then(|v| v.trim().parse::<f64>().ok());
                        if let Some(us) = us.filter(|u| *u >= 0.0) {
                            ctx.report_progress((us / duration_us).clamp(0.0, 0.999));
                        }
                    }
                    Ok(None) | Err(_) => lines = None,
                },
                _ = poll.tick() => {
                    if ctx.stop_requested() {
                        let _ = child.start_kill();
                        let _ = child.wait().await;
                        return RunOutcome::Interrupted;
                    }
                    if let Ok(Some(status)) = child.try_wait() {
                        // Drain what is left of the progress.
                        if let Some(l) = lines.as_mut() {
                            while let Ok(Some(_)) = l.next_line().await {}
                        }
                        let err = match stderr {
                            Some(h) => h.await.unwrap_or_default(),
                            None => String::new(),
                        };
                        if status.success() {
                            return RunOutcome::Done(None);
                        }
                        tracing::warn!(file = file_id, %status, error = %err, "ffmpeg failed");
                        let last = err.lines().last().unwrap_or("").to_owned();
                        return RunOutcome::Fatal(format!("ffmpeg: {status}: {last}"));
                    }
                }
            }
        }
    }
}

fn on_disk(dir: &Path) -> Vec<OnDisk> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for e in entries.flatten() {
        let file = e.path();
        if !file.extension().is_some_and(|x| x == "mp4") {
            continue;
        }
        let meta = file.with_extension("json");
        let size = e.metadata().map_or(0, |m| m.len());
        let Ok(used) = std::fs::metadata(&meta).and_then(|m| m.modified()) else {
            // Without its description a copy cannot be checked.
            let _ = std::fs::remove_file(&file);
            continue;
        };
        out.push(OnDisk {
            file,
            meta,
            size,
            used,
        });
    }
    out.sort_by_key(|c| c.used);
    out
}

/// The quota of the copies in `dir` (see [`Optimizer::cleanup`]).
fn sweep(dir: &Path, quota: u64, max_age: Duration, need: u64, keep: Option<&Path>) -> u64 {
    let now = SystemTime::now();
    let remove = |c: &OnDisk, why: &str| {
        let _ = std::fs::remove_file(&c.file);
        let _ = std::fs::remove_file(&c.meta);
        tracing::info!(file = %c.file.display(), why, "optimized copy removed");
    };
    let mut copies = on_disk(dir);
    let mut total: u64 = copies.iter().map(|c| c.size).sum();
    copies.retain(|c| {
        let old = now.duration_since(c.used).is_ok_and(|age| age > max_age);
        if old && Some(c.file.as_path()) != keep {
            total = total.saturating_sub(c.size);
            remove(c, "unused");
            false
        } else {
            true
        }
    });
    for c in copies {
        if total.saturating_add(need) <= quota {
            break;
        }
        if Some(c.file.as_path()) == keep {
            continue;
        }
        total = total.saturating_sub(c.size);
        remove(&c, "space");
    }
    total
}

/// Makes room for a copy of `need` bytes in `dir`: inside the quota, and
/// what the volume must keep free stays free. Nothing is removed for a copy
/// that would not fit anyway, but what is unused.
fn make_room(
    fs: &dyn FsStats,
    dir: &Path,
    quota: u64,
    max_age: Duration,
    need: u64,
    keep: &Path,
) -> Result<(), String> {
    let used = sweep(dir, quota, max_age, 0, Some(keep));
    let quota = crate::room::limit(fs, dir, quota, used);
    // A film of unknown length has no estimate: it still needs some room, and
    // with none all the other copies would go for nothing.
    if need.max(1) > quota {
        return Err(format!(
            "not enough free space on the server: the copy takes about {} MiB",
            need >> 20
        ));
    }
    sweep(dir, quota, max_age, need, Some(keep));
    Ok(())
}

// --- REST ---------------------------------------------------------------------

fn bitrate(kbps: u32) -> Result<u32, AuthError> {
    if BITRATES.contains(&kbps) {
        Ok(kbps)
    } else {
        Err(AuthError::Invalid(
            "bitrate_kbps must be 4000 or 8000".to_owned(),
        ))
    }
}

async fn blocking<T: Send + 'static>(
    f: impl FnOnce() -> Result<T, pa_jobs::Error> + Send + 'static,
) -> Result<T, AuthError> {
    tokio::task::spawn_blocking(f)
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
        .map_err(|e| AuthError::Internal(e.to_string()))
}

/// Asks for an optimized copy of a media file.
///
/// Queues a background transcode of the file into an MP4 (H.264 + AAC) at
/// 4 or 8 Mbit/s for download. Asking again returns the same job while it
/// runs and the ready copy when it is done. Progress follows on the event
/// stream (`job.progress` of `transcode_optimize` jobs, which every
/// signed-in user gets). A server without FFmpeg fails the job (`failed`
/// with an error).
#[utoipa::path(
    post,
    path = "/api/v1/files/{id}/optimize",
    tag = "media",
    operation_id = "optimizeFile",
    params(("id" = i64, Path, description = "File id")),
    request_body = OptimizeRequest,
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The copy: ready, or the job making it", body = OptimizedCopy),
        (status = 400, description = "Unsupported bit rate", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such file, or it is not reachable", body = ApiError),
        (status = 422, description = "Malformed body"),
    )
)]
pub(crate) async fn optimize(
    State(optimizer): State<Optimizer>,
    State(jobs): State<Jobs>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
    Json(body): Json<OptimizeRequest>,
) -> Result<Response, AuthError> {
    let principal = user(who)?;
    let kbps = bitrate(body.bitrate_kbps)?;
    let source = optimizer.source(id).await?;
    let duration_s = optimizer.duration(&source).await;
    let copy = {
        let optimizer = optimizer.clone();
        let jobs = jobs.clone();
        let source = source.clone();
        blocking(move || {
            let copy = optimizer.state(&jobs, id, kbps, &source, duration_s)?;
            if copy.state == "ready" {
                optimizer.touch(id, kbps);
                return Ok(copy);
            }
            if matches!(copy.state.as_str(), "none" | "failed") {
                let mut job = NewJob::new(KIND, json!({"file_id": id, "bitrate_kbps": kbps}))
                    .priority(priority::USER_WAITING)
                    .max_attempts(2);
                if let Some(device) = &principal.device_id {
                    job = job.created_by_device(device.clone());
                }
                jobs.submit(&job)?;
            }
            optimizer.state(&jobs, id, kbps, &source, duration_s)
        })
        .await?
    };
    Ok(private(Json(copy).into_response()))
}

/// Tells the state of the optimized copies of a media file.
///
/// One entry per bit rate (4000 and 8000 kbit/s): `ready` with its size,
/// the state of the job making it, `failed` or `none`.
#[utoipa::path(
    get,
    path = "/api/v1/files/{id}/optimized",
    tag = "media",
    operation_id = "listOptimized",
    params(("id" = i64, Path, description = "File id")),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The copies", body = OptimizedList),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such file, or it is not reachable", body = ApiError),
    )
)]
pub(crate) async fn optimized(
    State(optimizer): State<Optimizer>,
    State(jobs): State<Jobs>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
) -> Result<Response, AuthError> {
    user(who)?;
    let source = optimizer.source(id).await?;
    let duration_s = optimizer.duration(&source).await;
    let copies = blocking(move || {
        BITRATES
            .iter()
            .map(|&k| optimizer.state(&jobs, id, k, &source, duration_s))
            .collect::<Result<Vec<_>, _>>()
    })
    .await?;
    Ok(private(Json(OptimizedList { copies }).into_response()))
}

/// Downloads a ready optimized copy.
///
/// The MP4 file with one HTTP `Range` (`bytes=a-b`, `bytes=a-`,
/// `bytes=-n`), like `GET /api/v1/files/{id}`. 404 until the copy is
/// `ready`.
#[utoipa::path(
    get,
    path = "/api/v1/files/{id}/optimized/{bitrate_kbps}",
    tag = "media",
    operation_id = "getOptimized",
    params(
        ("id" = i64, Path, description = "File id"),
        ("bitrate_kbps" = u32, Path, description = "`4000` or `8000`"),
        ("Range" = Option<String>, Header, description = "One byte range"),
    ),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The whole copy", content_type = "video/mp4"),
        (status = 206, description = "The requested range", content_type = "video/mp4"),
        (status = 400, description = "Unsupported bit rate", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such file, or the copy is not ready", body = ApiError),
        (status = 416, description = "The range is outside the file"),
    )
)]
pub(crate) async fn optimized_file(
    State(optimizer): State<Optimizer>,
    who: Option<Extension<Principal>>,
    UrlPath((id, kbps)): UrlPath<(i64, u32)>,
    headers: HeaderMap,
) -> Result<Response, AuthError> {
    user(who)?;
    let kbps = bitrate(kbps)?;
    let source = optimizer.source(id).await?;
    let ready = {
        let optimizer = optimizer.clone();
        tokio::task::spawn_blocking(move || {
            let size = optimizer.ready(id, kbps, &source);
            if size.is_some() {
                optimizer.touch(id, kbps);
            }
            size
        })
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
    };
    if ready.is_none() {
        return Err(AuthError::NotFound("the optimized copy is not ready"));
    }
    crate::media::send_file(&optimizer.file(id, kbps), "video/mp4", &headers, None).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transcode::probe::{AudioInfo, VideoInfo};

    fn info(height: u32) -> MediaInfo {
        MediaInfo {
            container: "mkv".into(),
            duration_s: 3600.0,
            start_s: 0.0,
            bitrate_kbps: Some(20_000),
            video: Some(VideoInfo {
                codec: "hevc".into(),
                width: height * 16 / 9,
                height,
                hdr: false,
                dovi_profile: None,
            }),
            subtitles: Vec::new(),
            audio: vec![
                AudioInfo {
                    index: 0,
                    codec: "truehd".into(),
                    channels: 8,
                    default: false,
                    language: None,
                },
                AudioInfo {
                    index: 1,
                    codec: "ac3".into(),
                    channels: 6,
                    default: true,
                    language: None,
                },
            ],
        }
    }

    #[test]
    fn plans_fit_the_bit_rate() {
        let (v, a) = plan(&info(2160), 4000);
        assert_eq!(
            v,
            Some(VideoPlan::H264 {
                height: 720,
                bitrate_kbps: 3808
            })
        );
        assert_eq!(
            a,
            Some(AudioPlan::Aac {
                stream: 1,
                channels: 2,
                bitrate_kbps: 192
            })
        );
        let (v, _) = plan(&info(2160), 8000);
        assert!(matches!(v, Some(VideoPlan::H264 { height: 1080, .. })));
        // Smaller pictures are not scaled up; heights stay even.
        let (v, _) = plan(&info(481), 8000);
        assert!(matches!(v, Some(VideoPlan::H264 { height: 480, .. })));
        // Music: audio only.
        let mut music = info(0);
        music.video = None;
        assert_eq!(plan(&music, 4000).0, None);
    }

    #[test]
    fn estimates() {
        // One hour at 4 Mbit/s: 1.8 GB and a little for the container.
        let e = estimate(3600.0, 4000);
        assert!((1_800_000_000..1_900_000_000).contains(&e), "{e}");
        assert_eq!(estimate(-1.0, 4000), 0);
    }

    #[test]
    fn job_params() {
        assert_eq!(
            params(&json!({"file_id": 3, "bitrate_kbps": 8000})),
            Ok((3, 8000))
        );
        assert!(params(&json!({"file_id": 3, "bitrate_kbps": 1234})).is_err());
        assert!(params(&json!({"file_id": "3", "bitrate_kbps": 4000})).is_err());
        assert!(params(&json!({"file_id": 3, "bitrate_kbps": 4000, "x": 1})).is_err());
        assert!(params(&json!([])).is_err());
    }

    #[test]
    fn the_quota_removes_old_and_least_used_copies() {
        let dir = tempfile::tempdir().unwrap();
        let put = |name: &str, size: usize, age_s: u64| {
            let file = dir.path().join(format!("{name}.mp4"));
            std::fs::write(&file, vec![0u8; size]).unwrap();
            let meta = dir.path().join(format!("{name}.json"));
            std::fs::write(&meta, b"{}").unwrap();
            let f = std::fs::File::options().append(true).open(&meta).unwrap();
            f.set_modified(SystemTime::now() - Duration::from_secs(age_s))
                .unwrap();
            file
        };
        let ancient = put("1-4000", 10, 40 * 86_400);
        let old = put("2-4000", 100, 3_600);
        let newer = put("3-4000", 100, 60);
        let making = put("4-4000", 100, 7_200);
        // A copy without its description is removed.
        std::fs::write(dir.path().join("5-4000.mp4"), b"x").unwrap();
        let month = Duration::from_secs(30 * 86_400);
        // Everything fits: only the unused one goes.
        assert_eq!(sweep(dir.path(), 1_000, month, 0, None), 300);
        assert!(!ancient.exists() && old.exists());
        assert!(!dir.path().join("5-4000.mp4").exists());
        // 150 more bytes in a quota of 400: the least recently used goes,
        // but not the copy being made.
        assert_eq!(sweep(dir.path(), 400, month, 150, Some(&making)), 200);
        assert!(making.exists() && !old.exists() && newer.exists());
    }

    /// BUG-872: the quota alone let the copies fill a small system disk.
    #[test]
    fn copies_leave_room_on_the_volume() {
        let dir = tempfile::tempdir().unwrap();
        let put = |name: &str, age_s: u64| {
            let file = dir.path().join(format!("{name}.mp4"));
            std::fs::write(&file, vec![0u8; 100_000]).unwrap();
            let meta = dir.path().join(format!("{name}.json"));
            std::fs::write(&meta, b"{}").unwrap();
            let f = std::fs::File::options().append(true).open(&meta).unwrap();
            f.set_modified(SystemTime::now() - Duration::from_secs(age_s))
                .unwrap();
            file
        };
        let old = put("1-4000", 3_600);
        let newer = put("2-4000", 60);
        let making = dir.path().join("3-4000.mp4");
        let month = Duration::from_secs(30 * 86_400);
        let fs = pa_storage::FakeFs::new();
        let room = |need| make_room(&fs, dir.path(), 50 * GIB, month, need, &making);
        // 1 MB, 150 kB of it kept free, 600 kB of films: 50 kB are left.
        fs.add_volume(dir.path(), 1_000_000);
        fs.set_external(dir.path(), 600_000);
        assert_eq!(room(40_000), Ok(()));
        assert!(old.exists() && newer.exists());
        // More does not fit even without the others: they stay.
        let e = room(300_000).unwrap_err();
        assert!(e.contains("not enough free space"), "{e}");
        assert!(old.exists() && newer.exists());
        // The least recently used makes room.
        assert_eq!(room(120_000), Ok(()));
        assert!(!old.exists() && newer.exists());
        // The volume is full of films, and the length of this one is not
        // known: no room, and the other copy stays.
        fs.set_external(dir.path(), 900_000);
        assert!(room(0).is_err());
        assert!(newer.exists());
    }
}
