// SPDX-License-Identifier: MPL-2.0
//! Trickplay previews on the server (SRV-024, PLAY-009): the picture
//! under the finger while scrubbing, made ahead of playback.
//!
//! - **Generation** is a background job ([`pa_trickplay::JOB_KIND`],
//!   `{"file_id": N}` or `{}` for every video file): after each scan the
//!   server queues one, which goes through the video files without previews
//!   and runs [`pa_trickplay::Trickplay`] on them — a sidecar BIF or
//!   Jellyfin folder next to the media is used as it is, otherwise
//!   keyframes are decoded by the server's LGPL FFmpeg (shared libraries
//!   loaded at run time, never linked) and kept as a BIF in the cache
//!   `<data_dir>/cache/trickplay` (LRU, `[trickplay] cache_gb`). One file
//!   at a time; the job stops at a checkpoint and resumes after a restart.
//! - **Serving** (Media API, any signed-in user):
//!   `GET /api/v1/files/{id}/trickplay` — the state and interval;
//!   `GET /api/v1/files/{id}/trickplay/{position_ms}` — the JPEG for a
//!   position (a Jellyfin sheet comes with the tile in `X-Trickplay-Crop`).
//!   The sessions of the files being scrubbed stay open in memory, so a
//!   frame is a memory read, well under the 100 ms a scrubbing UI allows. A
//!   file nobody generated yet starts generating when it is asked for;
//!   finished thumbnails are served while the rest are made.

use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use axum::Extension;
use axum::extract::{Path as UrlPath, State};
use axum::http::{HeaderValue, header};
use axum::response::{IntoResponse, Json, Response};
use pa_jobs::{JobContext, NewJob, RunOutcome};
use pa_library::rusqlite::{OptionalExtension, params};
use pa_storage::{FsStats, SystemFs};
use pa_trickplay::{
    Media as Preview, Origin, Session, Status, Trickplay, TrickplayCache, TrickplayOptions,
};
use pa_vfs::{LocalFs, Vfs, VfsPath};
use serde::{Deserialize, Serialize};
use serde_json::json;
use utoipa::ToSchema;

use crate::Library;
use crate::api::ApiError;
use crate::auth::{AuthError, Principal};
use crate::config::{TranscodeConfig, TrickplayConfig};
use crate::jobs::Jobs;
use crate::media::Media;

/// Job type of server-side generation.
pub const KIND: &str = pa_trickplay::JOB_KIND;
/// Cache directory inside the data directory.
pub const CACHE_DIR: &str = "cache/trickplay";
/// Sessions kept open for scrubbing clients.
const MAX_SESSIONS: usize = 16;
/// A request waits this long for a session to find its previews.
const FIND_WAIT: Duration = Duration::from_secs(3);
/// The job waits this long for one file at most.
const FILE_TIMEOUT: Duration = Duration::from_secs(3 * 3600);
/// Containers worth previewing.
const VIDEO_EXTENSIONS: &[&str] = &[
    "mkv", "mp4", "m4v", "avi", "mov", "webm", "ts", "m2ts", "mts", "wmv", "mpg", "mpeg", "flv",
    "ogv", "vob", "3gp",
];
const GIB: u64 = 1024 * 1024 * 1024;
/// More than the previews of a long film take.
const ONE_FILE: u64 = 32 * 1024 * 1024;

/// State of the previews of a file.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum PreviewState {
    /// Looking for previews.
    Searching,
    /// Being made: `done` of `total`; finished ones are served already.
    Generating,
    /// Complete.
    Ready,
    /// None: generation is off or impossible (no FFmpeg, not a video).
    Unavailable,
}

/// `GET /api/v1/files/{id}/trickplay`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct TrickplayInfo {
    pub state: PreviewState,
    /// Where they come from: `sidecar_bif`, `jellyfin`, `cache`,
    /// `generated`.
    pub origin: Option<String>,
    /// Time between thumbnails (ms), once known.
    pub interval_ms: Option<u64>,
    /// Thumbnails made (while generating).
    pub done: Option<u64>,
    /// Thumbnails to make (while generating).
    pub total: Option<u64>,
    /// Why there are none.
    pub reason: Option<String>,
}

fn info_of(session: &Session) -> TrickplayInfo {
    let mut info = TrickplayInfo {
        state: PreviewState::Searching,
        origin: None,
        interval_ms: session.interval_ms(),
        done: None,
        total: None,
        reason: None,
    };
    match session.status() {
        Status::Searching => {}
        Status::Generating { done, total } => {
            info.state = PreviewState::Generating;
            info.done = Some(done as u64);
            info.total = Some(total as u64);
        }
        Status::Ready(origin) => {
            info.state = PreviewState::Ready;
            info.origin = Some(
                match origin {
                    Origin::SidecarBif => "sidecar_bif",
                    Origin::Jellyfin => "jellyfin",
                    Origin::Cache => "cache",
                    Origin::Generated => "generated",
                }
                .to_owned(),
            );
        }
        Status::Unavailable(reason) => {
            info.state = PreviewState::Unavailable;
            info.reason = Some(reason);
        }
    }
    info
}

struct Open {
    file_id: i64,
    key: String,
    session: Arc<Session>,
}

struct Inner {
    service: Trickplay,
    generate: bool,
    /// Limit of the cache from the settings, bytes.
    cache_max: u64,
    library: Library,
    media: Media,
    /// Most recently used last.
    open: Mutex<VecDeque<Open>>,
}

/// Trickplay previews of the server; cheap to clone.
#[derive(Clone)]
pub struct Previews {
    inner: Arc<Inner>,
}

impl std::fmt::Debug for Previews {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Previews")
            .field("generate", &self.inner.generate)
            .finish_non_exhaustive()
    }
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The FFmpeg libraries of this process, for the scanner's file analysis,
/// the previews and remuxing alike: `[trickplay] ffmpeg_lib_dir`, else
/// `$PA_FFMPEG_LIB_DIR`, else `lib/` next to the transcode FFmpeg or in one
/// of our bundles, else the system loader.
pub(crate) fn load_ffmpeg(
    config: &TrickplayConfig,
    transcode: &TranscodeConfig,
) -> Result<&'static pa_probe::Ffmpeg, String> {
    let mut dirs: Vec<PathBuf> = Vec::new();
    if let Some(dir) = &config.ffmpeg_lib_dir {
        dirs.push(dir.clone());
    } else if std::env::var_os(pa_probe::LIB_DIR_ENV).is_none_or(|v| v.is_empty()) {
        let configured = transcode
            .ffmpeg
            .clone()
            .or_else(|| std::env::var_os(crate::config::ENV_FFMPEG).map(PathBuf::from));
        dirs = configured
            .into_iter()
            .chain(crate::transcode::BUNDLED_FFMPEG.map(PathBuf::from))
            .filter_map(|program| program.parent().map(|p| p.join("lib")))
            .filter(|lib| lib.is_dir())
            .collect();
    }
    let mut errors = Vec::new();
    for dir in &dirs {
        match pa_probe::Ffmpeg::shared_from_dir(dir) {
            Ok(ffmpeg) => return Ok(ffmpeg),
            Err(e) => errors.push(e.to_string()),
        }
    }
    if config.ffmpeg_lib_dir.is_some() {
        return Err(errors.join("; "));
    }
    pa_probe::Ffmpeg::shared().map_err(|e| {
        errors.push(e.to_string());
        errors.join("; ")
    })
}

impl Previews {
    /// Opens the cache in `data_dir` and loads FFmpeg for generation
    /// (blocking). Without FFmpeg previews next to the media and earlier
    /// ones in the cache are still served.
    pub fn open(
        config: &TrickplayConfig,
        transcode: &TranscodeConfig,
        data_dir: &Path,
        library: Library,
        media: Media,
    ) -> Result<Self, crate::Error> {
        let ffmpeg = if config.enabled {
            match load_ffmpeg(config, transcode) {
                Ok(f) => {
                    tracing::info!("trickplay: previews are made with FFmpeg");
                    Some(f)
                }
                Err(e) => {
                    tracing::warn!(error = %e, "trickplay: no FFmpeg, previews are not made");
                    None
                }
            }
        } else {
            None
        };
        let generate = ffmpeg.is_some();
        let cache_max = config.cache_gb.max(1).saturating_mul(GIB);
        let options = TrickplayOptions {
            generate,
            cache_max_bytes: cache_max,
            ..TrickplayOptions::default()
        };
        let service = Trickplay::with_ffmpeg(data_dir.join(CACHE_DIR), options, ffmpeg)
            .map_err(|e| crate::Error::Media(format!("trickplay cache: {e}")))?;
        Ok(Self {
            inner: Arc::new(Inner {
                service,
                generate,
                cache_max,
                library,
                media,
                open: Mutex::new(VecDeque::new()),
            }),
        })
    }

    /// Previews are made (FFmpeg is there and `[trickplay] enabled`).
    pub fn generates(&self) -> bool {
        self.inner.generate
    }

    /// Fits the cache to the free space of its volume: with little of it the
    /// cache does not grow, and the job makes no more previews (`false`).
    fn room(&self) -> bool {
        fit_cache(&SystemFs, self.inner.service.cache(), self.inner.cache_max)
    }

    /// Registers the job handler (one file at a time) on `jobs`.
    pub(crate) fn register(&self, jobs: &Jobs) {
        let this = self.clone();
        jobs.queue()
            .register(KIND, move |ctx: &JobContext| this.run(ctx));
        jobs.queue().set_limit(KIND, 1);
    }

    /// Queues a generation job for every video file without previews
    /// (after a scan); nothing when previews are not made.
    pub fn queue_all(&self, jobs: &Jobs) {
        if !self.inner.generate {
            return;
        }
        if let Err(e) = jobs.submit(&NewJob::new(KIND, json!({})).max_attempts(3)) {
            tracing::warn!(error = %e, "cannot queue trickplay");
        }
    }

    /// The preview input of file `id`, if it is a present video file in a
    /// local library (blocking).
    fn preview_of(&self, id: i64) -> Result<Option<Preview>, String> {
        let row = self.inner.library.blocking(|conn| {
            conn.query_row(
                "SELECT source_id, path, size_bytes, ifnull(mtime_ms, 0), duration_ms
                 FROM files WHERE id = ?1 AND missing_since_ms IS NULL",
                params![id],
                |r| {
                    Ok((
                        r.get::<_, i64>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, i64>(2)?,
                        r.get::<_, i64>(3)?,
                        r.get::<_, Option<i64>>(4)?,
                    ))
                },
            )
            .optional()
            .map_err(|e| e.to_string())
        })?;
        let Some((source, rel, size, mtime, duration)) = row else {
            return Ok(None);
        };
        if !is_video(&rel) {
            return Ok(None);
        }
        let root = self
            .inner
            .media
            .catalog()
            .sources()
            .map(|s| self.inner.media.chosen().of(&s, source))
            .map_err(|e| e.to_string())?;
        let Some(root) = root else { return Ok(None) };
        // Only inside the library root (links out are refused).
        if crate::media::inside(&root, &rel).is_none() {
            return Ok(None);
        }
        let vfs: Arc<dyn Vfs> = Arc::new(LocalFs::new(&root).map_err(|e| e.to_string())?);
        let path = VfsPath::parse(&format!("/{}", rel.trim_start_matches('/')))
            .map_err(|e| e.to_string())?;
        let file = vfs.open(&path).map_err(|e| e.to_string())?;
        Ok(Some(Preview {
            key: format!("srv:{id}:{size}:{mtime}"),
            source: Arc::from(file),
            sidecar: Some((vfs, path)),
            duration_ms: duration.and_then(|d| u64::try_from(d).ok()),
        }))
    }

    /// The open session of file `id`, opening it (blocking).
    fn session(&self, id: i64) -> Result<Option<Arc<Session>>, String> {
        let Some(preview) = self.preview_of(id)? else {
            return Ok(None);
        };
        let mut open = lock(&self.inner.open);
        if let Some(i) = open.iter().position(|o| o.file_id == id) {
            let o = open.remove(i).expect("present");
            if o.key == preview.key {
                let session = Arc::clone(&o.session);
                open.push_back(o);
                return Ok(Some(session));
            }
            // The file changed: its old previews are stale.
            o.session.release();
        }
        let key = preview.key.clone();
        self.room();
        let session = self.inner.service.prepare(preview);
        open.push_back(Open {
            file_id: id,
            key,
            session: Arc::clone(&session),
        });
        while open.len() > MAX_SESSIONS {
            if let Some(old) = open.pop_front() {
                old.session.release();
            }
        }
        Ok(Some(session))
    }

    /// The previews of file `id` (blocking).
    pub fn info(&self, id: i64) -> Result<Option<TrickplayInfo>, String> {
        let Some(session) = self.session(id)? else {
            return Ok(None);
        };
        if session.status() == Status::Searching {
            let _ = session.wait(FIND_WAIT);
        }
        Ok(Some(info_of(&session)))
    }

    /// The preview of file `id` at `position_ms` (blocking).
    pub fn frame(&self, id: i64, position_ms: u64) -> Result<Option<pa_trickplay::Frame>, String> {
        let Some(session) = self.session(id)? else {
            return Ok(None);
        };
        if session.status() == Status::Searching {
            let _ = session.wait(FIND_WAIT);
        }
        Ok(session.frame_at(position_ms))
    }

    /// Closes the open sessions (shutdown).
    pub fn close(&self) {
        for o in lock(&self.inner.open).drain(..) {
            o.session.release();
        }
    }

    /// Present video files after `after`, by id (blocking).
    fn video_files(&self, after: i64) -> Result<Vec<(i64, String)>, String> {
        let all: Vec<(i64, String)> = self
            .inner
            .library
            .blocking(|conn| {
                let mut stmt = conn.prepare(
                    "SELECT f.id, f.path FROM files f
                     WHERE f.id > ?1 AND f.missing_since_ms IS NULL
                       AND ifnull((SELECT k.kind FROM file_content_kinds k
                                   WHERE k.file_id = f.id), 'video') = 'video'
                     ORDER BY f.id",
                )?;
                let rows = stmt.query_map([after], |r| Ok((r.get(0)?, r.get(1)?)))?;
                rows.collect::<Result<_, _>>()
            })
            .map_err(|e| e.to_string())?;
        Ok(all.into_iter().filter(|(_, p)| is_video(p)).collect())
    }

    /// The job: previews for one file or every video file.
    fn run(&self, ctx: &JobContext) -> RunOutcome {
        let one = ctx
            .params()
            .get("file_id")
            .and_then(serde_json::Value::as_i64);
        let after = ctx
            .checkpoint()
            .and_then(|c| c.get("after"))
            .and_then(serde_json::Value::as_i64)
            .unwrap_or(0);
        let files = match one {
            Some(id) => vec![(id, String::new())],
            None => match self.video_files(after) {
                Ok(f) => f,
                Err(e) => return RunOutcome::Retryable(e),
            },
        };
        let total = files.len().max(1);
        let mut made = 0u64;
        for (i, (id, _)) in files.iter().enumerate() {
            if ctx.stop_requested() {
                if !ctx.is_cancelled() {
                    let _ = ctx.save_checkpoint(&json!({"after": id - 1}), 0);
                }
                return RunOutcome::Interrupted;
            }
            let preview = match self.preview_of(*id) {
                Ok(Some(p)) => p,
                Ok(None) => continue,
                Err(e) => {
                    tracing::warn!(file = id, error = %e, "trickplay");
                    continue;
                }
            };
            if self.inner.service.cache().contains(&preview.key) {
                continue;
            }
            if !self.room() {
                // The next scan asks again.
                tracing::warn!("trickplay: little free space, no more previews are made");
                break;
            }
            let session = self.inner.service.prepare(preview);
            let mut waited = Duration::ZERO;
            let status = loop {
                let status = session.wait(Duration::from_secs(1));
                waited += Duration::from_secs(1);
                if !matches!(status, Status::Searching | Status::Generating { .. })
                    || ctx.stop_requested()
                    || waited >= FILE_TIMEOUT
                {
                    break status;
                }
            };
            session.release();
            match status {
                Status::Ready(_) => made += 1,
                Status::Unavailable(reason) => {
                    tracing::info!(file = id, reason, "trickplay: no previews");
                }
                _ => {}
            }
            ctx.report_progress((i + 1) as f64 / total as f64);
            if one.is_none() {
                let _ = ctx.save_checkpoint(&json!({"after": id}), 0);
            }
        }
        if made > 0 {
            tracing::info!(files = made, "trickplay previews made");
        }
        RunOutcome::Done(Some(json!({"files": made})))
    }
}

/// Sets the limit of `cache`: `max`, or less when its volume has no room for
/// that much (BUG-872), but never below what is there: previews thrown away
/// for space would be made again after every scan. Returns whether there is
/// room for the previews of one more file.
fn fit_cache(fs: &dyn FsStats, cache: &TrickplayCache, max: u64) -> bool {
    let used = cache.usage().bytes;
    let limit = crate::room::limit(fs, cache.dir(), max, used);
    cache.set_max_bytes(limit.max(used).min(max));
    limit == max || limit >= used.saturating_add(ONE_FILE)
}

fn is_video(path: &str) -> bool {
    Path::new(path)
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| VIDEO_EXTENSIONS.iter().any(|v| v.eq_ignore_ascii_case(e)))
}

// --- handlers --------------------------------------------------------------------

async fn blocking<T: Send + 'static>(
    f: impl FnOnce() -> Result<Option<T>, String> + Send + 'static,
) -> Result<T, AuthError> {
    tokio::task::spawn_blocking(f)
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?
        .map_err(AuthError::Internal)?
        .ok_or(AuthError::NotFound("no previews of this file"))
}

/// Trickplay previews of a file.
///
/// Their state, origin and interval. Opening it starts making them if
/// the background job has not reached the file yet.
#[utoipa::path(
    get,
    path = "/api/v1/files/{id}/trickplay",
    tag = "media",
    operation_id = "getTrickplay",
    params(("id" = i64, Path, description = "File id")),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The previews", body = TrickplayInfo),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such video file", body = ApiError),
    )
)]
pub(crate) async fn trickplay(
    State(previews): State<Previews>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
) -> Result<Json<TrickplayInfo>, AuthError> {
    crate::media::user(who)?;
    Ok(Json(blocking(move || previews.info(id)).await?))
}

/// The trickplay preview of a file at a position.
///
/// A JPEG of the keyframe nearest before `position_ms`. A Jellyfin sheet
/// comes whole, with the tile in `X-Trickplay-Crop` (`x,y,width,height`);
/// `X-Trickplay-Position` is the thumbnail's time.
#[utoipa::path(
    get,
    path = "/api/v1/files/{id}/trickplay/{position_ms}",
    tag = "media",
    operation_id = "getTrickplayFrame",
    params(
        ("id" = i64, Path, description = "File id"),
        ("position_ms" = u64, Path, description = "Position in the file, ms"),
    ),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The preview", content_type = "image/jpeg"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No preview for this position yet", body = ApiError),
    )
)]
pub(crate) async fn frame(
    State(previews): State<Previews>,
    who: Option<Extension<Principal>>,
    UrlPath((id, position_ms)): UrlPath<(i64, u64)>,
) -> Result<Response, AuthError> {
    crate::media::user(who)?;
    let frame = blocking(move || previews.frame(id, position_ms)).await?;
    let mut response = axum::body::Bytes::copy_from_slice(&frame.image).into_response();
    let h = response.headers_mut();
    h.insert(header::CONTENT_TYPE, HeaderValue::from_static("image/jpeg"));
    h.insert(
        header::CACHE_CONTROL,
        HeaderValue::from_static("private, max-age=3600"),
    );
    h.insert("x-trickplay-position", HeaderValue::from(frame.position_ms));
    h.insert("x-trickplay-image-id", HeaderValue::from(frame.image_id));
    if let Some(c) = frame.crop
        && let Ok(v) = HeaderValue::from_str(&format!("{},{},{},{}", c.x, c.y, c.width, c.height))
    {
        h.insert("x-trickplay-crop", v);
    }
    Ok(response)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_video_files_are_previewed() {
        assert!(is_video("Movies/Dune (2021).MKV"));
        assert!(is_video("a/b.mp4"));
        assert!(!is_video("Music/song.flac"));
        assert!(!is_video("Movies/Dune.srt"));
        assert!(!is_video("noext"));
    }

    /// BUG-872: 20 GiB of previews were allowed on any disk.
    #[test]
    fn previews_leave_room_on_the_volume() {
        let dir = tempfile::tempdir().unwrap();
        let max = 20 * GIB;
        let cache = TrickplayCache::open(dir.path(), max).unwrap();
        cache.store("a", &[1; 5_000]).unwrap();
        let fs = pa_storage::FakeFs::new();
        // A big disk: the limit of the settings.
        fs.add_volume(dir.path(), 1000 * GIB);
        assert!(fit_cache(&fs, &cache, max));
        assert_eq!(cache.usage().max_bytes, max);
        // A system disk of 20 GiB: less, 3 GiB stay free.
        fs.add_volume(dir.path(), 20 * GIB);
        assert!(fit_cache(&fs, &cache, max));
        let limit = cache.usage().max_bytes;
        assert!((16 * GIB..18 * GIB).contains(&limit), "{limit}");
        // Full of films: nothing more is made, nothing is thrown away.
        fs.set_external(dir.path(), 18 * GIB);
        assert!(!fit_cache(&fs, &cache, max));
        assert_eq!(cache.usage().max_bytes, 5_000);
        assert!(cache.contains("a"));
    }
}
