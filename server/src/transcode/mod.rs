// SPDX-License-Identifier: MPL-2.0
//! Transcode manager (SRV-008, research 04 §1.5 and §5.3).
//!
//! - **FFmpeg is an external process** ([`Tools`]): our LGPL build
//!   (`tools/ffmpeg/server.sh`, in the Docker image) or one the
//!   administrator names in `[transcode] ffmpeg`. Its command line is made
//!   only from a whitelist ([`args`]).
//! - **Direct play, remux or transcode** is decided from the client's
//!   capability profile and `ffprobe` of the file ([`decide`]). Direct play
//!   is the stream link of SRV-007.
//! - **HLS fMP4**, 4-second segments, the playlist written before any
//!   segment exists ([`hls`]). A request for a segment far from what FFmpeg
//!   is making restarts it with `-ss` at that segment; segments land on the
//!   file's timeline (`-copyts`, keyframes forced on the boundaries), so
//!   segments of different runs fit together.
//! - FFmpeg is **paused** (`SIGSTOP`) when it is a minute ahead of the
//!   player, **stopped** after `idle_secs` without requests, and the
//!   session and its files go after [`SESSION_TTL`]. At most
//!   `max_transcodes` FFmpeg processes run at once.
//! - A session holds `ActivityGuard(Playback)` while it is in use (SRV-019).
//! - **Remux** (SRV-010): copied video (`-c copy`) keeps the file's own
//!   keyframes, so the playlist follows them ([`keyframes`],
//!   [`hls::Timeline::keyframes`]). FFmpeg cuts a fragment on every
//!   keyframe; the server places each on the timeline by its `tfdt`
//!   ([`fmp4`]) and joins them into the playlist's segments. A restart
//!   lands on an earlier keyframe; its extra fragments are dropped. The
//!   audio is copied or re-encoded alone (E-AC-3 or AAC). Segments far
//!   behind the player are removed: a remux is large.
//! - **Hardware and tone mapping** (SRV-009, [`hwaccel`]): the H.264 of a
//!   transcode is made by the GPU when a test run of the method passes
//!   (NVENC, QSV, VA-API, VideoToolbox, AMF, RKMPP, V4L2), else by the
//!   software encoder; HDR becomes SDR BT.709. A session whose first run
//!   fails steps down to the CPU decoder, then to software.
//! - Optimized copies for download — background jobs that write one MP4
//!   per file and bit rate — are [`optimize`] (SRV-012).

pub(crate) mod api;
pub mod args;
pub mod decide;
pub mod fmp4;
pub mod hls;
pub mod hwaccel;
pub mod keyframes;
pub mod optimize;
pub mod probe;
pub mod subs;

use std::collections::HashMap;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use tokio::io::{AsyncBufReadExt as _, BufReader};
use tokio::process::{Child, Command};
use tokio::sync::OnceCell;

pub use args::{Encoder, SEGMENT_SECS, VideoTag};
pub use decide::{AudioPlan, ClientProfile, Decision, Method, Reason, VideoPlan};
pub use probe::MediaInfo;

use crate::activity::{Activity, ActivityGuard, ActivityKind};
use crate::config::TranscodeConfig;

/// Where our builds put FFmpeg (`tools/ffmpeg/server.sh`): the Docker image
/// and `install-server.sh`.
pub const BUNDLED_FFMPEG: [&str; 2] = [
    "/usr/lib/kinolune-server/ffmpeg",
    "/usr/local/lib/kinolune-server/ffmpeg",
];
/// A session nobody asked for in this long is removed with its files.
pub const SESSION_TTL: Duration = Duration::from_secs(30 * 60);
/// Most sessions kept at once (each has segments on disk).
pub const MAX_SESSIONS: usize = 32;
/// FFmpeg is paused when this many segments past the player's are ready.
pub const MAX_AHEAD: u32 = 15;
/// A segment this close past what FFmpeg makes is waited for, not
/// restarted for.
pub const NEAR: u32 = 3;
/// Longest wait for a segment.
pub const SEGMENT_WAIT: Duration = Duration::from_secs(30);
/// Longest `ffprobe` run (network folders can be slow).
const PROBE_TIMEOUT: Duration = Duration::from_secs(30);
/// Longest `ffprobe` packet scan for a keyframe index (it reads the whole
/// file; a remux of a file without Matroska cues waits for it once).
const KEYFRAME_SCAN_TIMEOUT: Duration = Duration::from_secs(120);
/// A fragment starting this close before a segment boundary belongs to
/// the segment after it (timestamps are rounded to the track's ticks).
const FRAGMENT_TOLERANCE_MS: u64 = 50;
/// Bytes of a fragment read to find its start time (`styp` + `moof`).
const FRAGMENT_HEAD: u64 = 1 << 20;
/// Segments of a remux kept behind the player's position.
pub const KEEP_BEHIND: u32 = 8;
/// Probe results kept in memory.
const PROBE_CACHE: usize = 512;
/// Longest test run of a hardware method.
const HW_TEST_TIMEOUT: Duration = Duration::from_secs(20);
/// Where render nodes are.
const DRI_DIR: &str = "/dev/dri";

/// Why a transcode request failed.
#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum TranscodeError {
    /// No FFmpeg, no H.264 encoder, or transcoding is off.
    #[error("transcoding is not available on this server")]
    Unavailable,
    /// Every FFmpeg slot is busy.
    #[error("too many transcodes at once, try again later")]
    Busy,
    /// No such session or segment.
    #[error("not found")]
    NotFound,
    /// FFmpeg or ffprobe failed.
    #[error("{0}")]
    Failed(String),
}

/// The FFmpeg programs the server runs.
#[derive(Debug, Clone)]
pub struct Tools {
    pub ffmpeg: PathBuf,
    pub ffprobe: PathBuf,
    /// Put on `LD_LIBRARY_PATH` (`lib/` next to our build).
    pub lib_dir: Option<PathBuf>,
    /// H.264 encoder; `None`: FFmpeg can probe but not transcode.
    pub encoder: Option<Encoder>,
    /// `ffmpeg -version`, first line.
    pub version: String,
    /// Encoders, filters and hardware methods of this FFmpeg (SRV-009).
    pub caps: hwaccel::Caps,
}

impl Tools {
    fn command(&self, program: &Path) -> Command {
        let mut cmd = Command::new(program);
        cmd.stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .kill_on_drop(true);
        if let Some(lib) = &self.lib_dir {
            cmd.env("LD_LIBRARY_PATH", lib);
        }
        cmd
    }

    /// Finds the programs: the configured one, next to the server binary,
    /// the image's, `PATH`, the installer's.
    async fn find(config: &TranscodeConfig) -> Option<Self> {
        let mut candidates: Vec<PathBuf> = Vec::new();
        if let Some(path) = &config.ffmpeg {
            candidates.push(path.clone());
        } else {
            if let Some(dir) = std::env::current_exe()
                .ok()
                .and_then(|e| e.parent().map(Path::to_owned))
            {
                candidates.push(dir.join("ffmpeg"));
            }
            // On a computer of the user their own FFmpeg comes before the one
            // of the installer: it knows the machine's video drivers.
            let [image, installed] = BUNDLED_FFMPEG;
            candidates.push(PathBuf::from(image));
            candidates.push(PathBuf::from("ffmpeg"));
            candidates.push(PathBuf::from(installed));
        }
        for ffmpeg in candidates {
            if ffmpeg.components().count() > 1 && !ffmpeg.is_file() {
                continue;
            }
            let lib_dir = ffmpeg
                .parent()
                .map(|p| p.join("lib"))
                .filter(|p| p.is_dir());
            let ffprobe = config.ffprobe.clone().unwrap_or_else(|| {
                if ffmpeg.components().count() > 1 {
                    ffmpeg.with_file_name("ffprobe")
                } else {
                    PathBuf::from("ffprobe")
                }
            });
            let mut tools = Self {
                ffmpeg,
                ffprobe,
                lib_dir,
                encoder: None,
                version: String::new(),
                caps: hwaccel::Caps::default(),
            };
            let Some(version) = tools
                .output(&tools.ffmpeg, &["-hide_banner", "-version"])
                .await
            else {
                continue;
            };
            tools.version = version.lines().next().unwrap_or_default().to_owned();
            let encoders = tools
                .output(&tools.ffmpeg, &["-hide_banner", "-encoders"])
                .await
                .unwrap_or_default();
            tools.encoder = Encoder::detect(&encoders);
            let filters = tools
                .output(&tools.ffmpeg, &["-hide_banner", "-filters"])
                .await
                .unwrap_or_default();
            let hwaccels = tools
                .output(&tools.ffmpeg, &["-hide_banner", "-hwaccels"])
                .await
                .unwrap_or_default();
            tools.caps = hwaccel::Caps::parse(&encoders, &filters, &hwaccels);
            return Some(tools);
        }
        None
    }

    /// Runs `ffmpeg` with `args` (a test run): `Err` with what it printed.
    async fn try_run(&self, args: Vec<OsString>) -> Result<(), String> {
        let mut cmd = self.command(&self.ffmpeg);
        cmd.args(args);
        match tokio::time::timeout(HW_TEST_TIMEOUT, cmd.output()).await {
            Err(_) => Err("timed out".into()),
            Ok(Err(e)) => Err(e.to_string()),
            Ok(Ok(out)) if out.status.success() => Ok(()),
            Ok(Ok(out)) => {
                let err = String::from_utf8_lossy(&out.stderr).into_owned();
                Err(if err.trim().is_empty() {
                    out.status.to_string()
                } else {
                    err
                })
            }
        }
    }

    async fn output(&self, program: &Path, args: &[&str]) -> Option<String> {
        let mut cmd = self.command(program);
        cmd.args(args).stdout(Stdio::piped()).stderr(Stdio::null());
        let out = tokio::time::timeout(Duration::from_secs(10), cmd.output())
            .await
            .ok()?
            .ok()?;
        out.status
            .success()
            .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
    }
}

/// The FFmpeg run of a session.
#[derive(Default)]
struct Proc {
    child: Option<Child>,
    /// First segment of the current run.
    start: u32,
    /// When the current run started: older files are other runs'.
    started: Option<std::time::SystemTime>,
    /// Last segment of the unbroken row the current run has written.
    frontier: Option<u32>,
    /// Run number (names the init segment of the run).
    generation: u64,
    paused: bool,
    /// The last run ended by itself with success (the whole file).
    finished: bool,
    /// The last run ended by itself with an error.
    failed: bool,
    /// Fragments of a copy run being joined into segments.
    assembly: Assembly,
}

/// Fragments of the current copy run on their way into segments.
#[derive(Default)]
struct Assembly {
    /// Video track of the run's init segment.
    track: Option<fmp4::Track>,
    /// Next fragment of the run to look at.
    next: u32,
    /// The segment being gathered and its fragments, in order.
    current: Option<(u32, Vec<PathBuf>)>,
}

impl Proc {
    /// Forgets an FFmpeg that has exited; true when one is running.
    fn alive(&mut self, running: &AtomicBool) -> bool {
        if let Some(child) = &mut self.child {
            let status = child.try_wait();
            if !matches!(status, Ok(None)) {
                self.finished = matches!(status, Ok(Some(s)) if s.success());
                self.failed = !self.finished;
                self.child = None;
                self.paused = false;
                running.store(false, Ordering::Relaxed);
            }
        }
        self.child.is_some()
    }

    async fn stop(&mut self, running: &AtomicBool) {
        if let Some(mut child) = self.child.take() {
            let _ = child.start_kill();
            let _ = child.wait().await;
        }
        self.paused = false;
        running.store(false, Ordering::Relaxed);
    }

    fn signal(&mut self, pause: bool) {
        if self.paused == pause {
            return;
        }
        let Some(pid) = self.child.as_ref().and_then(Child::id) else {
            return;
        };
        if signal(pid, pause) {
            self.paused = pause;
        }
    }
}

/// Moves the frontier of the current run over the segments it has written
/// since it started; returns it.
fn advance(s: &Session, proc: &mut Proc) -> Option<u32> {
    let started = proc.started?;
    let mut k = proc.frontier.map_or(proc.start, |f| f + 1);
    while k < s.timeline.len() {
        let fresh = std::fs::metadata(s.segment_path(k))
            .and_then(|m| m.modified())
            .is_ok_and(|t| t >= started);
        if !fresh {
            break;
        }
        proc.frontier = Some(k);
        k += 1;
    }
    proc.frontier
}

/// Joins the fragments a copy run has written into segments: each
/// fragment goes to the segment its first picture plays in; a segment is
/// written (`<n>.m4s`, atomically) once a fragment of a later one exists
/// or the run has finished the file. Fragments before the run's first
/// segment (the seek landed on an earlier keyframe) are dropped.
async fn collect(s: &Session, proc: &mut Proc) {
    if !s.copy || proc.started.is_none() {
        return;
    }
    let alive = proc.alive(&s.running);
    let generation = proc.generation;
    if proc.assembly.track.is_none() {
        // The init segment is complete once the run's playlist exists.
        if !s.dir.join(format!("ffmpeg-{generation}.m3u8")).is_file() {
            return;
        }
        let init = tokio::fs::read(s.dir.join(format!("init-{generation}.mp4"))).await;
        match init.ok().as_deref().and_then(fmp4::video_track) {
            Some(t) => proc.assembly.track = Some(t),
            None => {
                tracing::warn!(session = s.id, "remux: no video track in the init segment");
                return;
            }
        }
    }
    let Some(track) = proc.assembly.track else {
        return;
    };
    loop {
        let path = s
            .dir
            .join(args::fragment_name(generation, proc.assembly.next));
        let Some(head) = read_head(&path).await else {
            break;
        };
        proc.assembly.next += 1;
        let start = fmp4::fragment_start_ms(&head, track);
        let segment = start.map(|ms| {
            let ms = u64::try_from(ms).unwrap_or(0);
            s.timeline.at(ms + FRAGMENT_TOLERANCE_MS)
        });
        match (&mut proc.assembly.current, segment) {
            // Not placeable: it continues what is being gathered.
            (Some((_, files)), None) => files.push(path),
            (Some((cur, files)), Some(n)) if n <= *cur => files.push(path),
            (current, Some(n)) if n >= proc.start => {
                if let Some((done, files)) = current.take() {
                    finish_segment(s, done, files).await;
                }
                *current = Some((n, vec![path]));
            }
            _ => {
                let _ = tokio::fs::remove_file(&path).await;
            }
        }
    }
    if !alive
        && proc.finished
        && let Some((done, files)) = proc.assembly.current.take()
    {
        finish_segment(s, done, files).await;
    }
}

/// The first bytes of a finished fragment (FFmpeg writes `*.tmp` and
/// renames), or `None` when it is not there yet.
async fn read_head(path: &Path) -> Option<Vec<u8>> {
    use tokio::io::AsyncReadExt as _;
    let file = tokio::fs::File::open(path).await.ok()?;
    let mut head = Vec::new();
    file.take(FRAGMENT_HEAD).read_to_end(&mut head).await.ok()?;
    Some(head)
}

/// Writes segment `n` of `s` from `files` and removes them.
async fn finish_segment(s: &Session, n: u32, files: Vec<PathBuf>) {
    let target = s.segment_path(n);
    let result = if let [single] = files.as_slice() {
        tokio::fs::rename(single, &target).await
    } else {
        let tmp = target.with_extension("m4s.tmp");
        let parts = files.clone();
        let out = tmp.clone();
        let joined = tokio::task::spawn_blocking(move || -> std::io::Result<()> {
            let files = parts
                .iter()
                .map(|p| std::fs::File::open(p).map(std::io::BufReader::new))
                .collect::<std::io::Result<Vec<_>>>()?;
            let mut out = std::io::BufWriter::new(std::fs::File::create(&out)?);
            fmp4::join(files, &mut out)
        })
        .await
        .unwrap_or_else(|e| Err(std::io::Error::other(e)));
        for f in &files {
            let _ = tokio::fs::remove_file(f).await;
        }
        match joined {
            Ok(()) => tokio::fs::rename(&tmp, &target).await,
            Err(e) => Err(e),
        }
    };
    if let Err(e) = result {
        tracing::warn!(session = s.id, segment = n, error = %e, "remux: segment not written");
    }
}

/// Removes what a stopped copy run left: its pending fragments.
async fn discard_fragments(s: &Session, proc: &mut Proc) {
    if let Some((_, files)) = proc.assembly.current.take() {
        for f in files {
            let _ = tokio::fs::remove_file(f).await;
        }
    }
    let mut n = proc.assembly.next;
    loop {
        let path = s.dir.join(args::fragment_name(proc.generation, n));
        let tmp = path.with_extension("m4s.tmp");
        let a = tokio::fs::remove_file(&path).await.is_ok();
        let b = tokio::fs::remove_file(&tmp).await.is_ok();
        if !a && !b {
            break;
        }
        n += 1;
    }
    proc.assembly = Assembly::default();
}

/// Removes segments of a remux more than [`KEEP_BEHIND`] behind the
/// player (a seek back makes them again).
async fn prune(s: &Session, requested: u32) {
    let below = requested.saturating_sub(KEEP_BEHIND);
    let from = {
        let mut st = s.state();
        // After a seek back the player passes those segments again.
        let from = st.pruned.min(below);
        st.pruned = below;
        from
    };
    for n in from..below {
        let _ = tokio::fs::remove_file(s.segment_path(n)).await;
    }
}

/// Marks a request waiting on a session while it lives.
struct Waiting<'a>(&'a std::sync::atomic::AtomicUsize);

impl<'a> Waiting<'a> {
    fn new(count: &'a std::sync::atomic::AtomicUsize) -> Self {
        count.fetch_add(1, Ordering::Relaxed);
        Self(count)
    }
}

impl Drop for Waiting<'_> {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::Relaxed);
    }
}

#[cfg(unix)]
fn signal(pid: u32, pause: bool) -> bool {
    let Ok(pid) = libc::pid_t::try_from(pid) else {
        return false;
    };
    let sig = if pause { libc::SIGSTOP } else { libc::SIGCONT };
    // SAFETY: `kill` has no memory effects; `pid` is our own child, which
    // `Proc` has not reaped yet (so the id is not reused).
    unsafe { libc::kill(pid, sig) == 0 }
}

#[cfg(not(unix))]
fn signal(_pid: u32, _pause: bool) -> bool {
    false
}

struct State {
    last_access: Instant,
    /// Last segment the player asked for.
    requested: u32,
    /// Held while the session is in use.
    guard: Option<ActivityGuard>,
    /// Generation whose init segment is served (the first one written).
    init: Option<u64>,
    /// Segments below this were removed (remux, [`KEEP_BEHIND`]).
    pruned: u32,
}

/// How long a segment waits for the lines from before it.
const CUES_WAIT: Duration = Duration::from_secs(3);

/// One file transcoded for one signed-in session and one plan.
pub(crate) struct Session {
    pub(crate) id: i64,
    /// Auth session that made it.
    pub(crate) owner: String,
    key: String,
    input: PathBuf,
    dir: PathBuf,
    timeline: hls::Timeline,
    /// The video is copied: fragments are joined into segments.
    copy: bool,
    video_tag: Option<VideoTag>,
    dolby_vision: bool,
    pub(crate) decision: Decision,
    /// The subtitle stream in the segments, with its language (SRV-031).
    pub(crate) subtitle: Option<(u32, Option<String>)>,
    /// The subtitle stream drawn into the video.
    pub(crate) picture: Option<u32>,
    /// Reads the lines on the screen where the current run starts.
    before: tokio::sync::Mutex<Option<tokio::task::JoinHandle<()>>>,
    /// Hardware chosen when the session opened (SRV-009).
    hw: Arc<hwaccel::HwChoice>,
    /// Codec, HDR and size of the source video.
    source: (String, bool, (u32, u32)),
    /// How much the hardware does now ([`hwaccel::Level`]).
    level: Mutex<hwaccel::Level>,
    /// A segment or init segment was served: the encoder is fixed.
    produced: AtomicBool,
    running: AtomicBool,
    /// Requests waiting for a segment: the session is not idle.
    waiting: std::sync::atomic::AtomicUsize,
    proc: tokio::sync::Mutex<Proc>,
    state: Mutex<State>,
}

impl Session {
    fn segment_path(&self, n: u32) -> PathBuf {
        self.dir.join(format!("{n}.m4s"))
    }

    fn ready(&self, n: u32) -> bool {
        self.segment_path(n).is_file()
    }

    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn touch(&self, activity: &Activity, requested: Option<u32>) {
        let mut s = self.state();
        s.last_access = Instant::now();
        if let Some(n) = requested {
            s.requested = n;
        }
        if s.guard.is_none() {
            s.guard = Some(activity.begin(ActivityKind::Playback));
        }
    }

    /// How the current level makes the video.
    fn video_setup(&self) -> hwaccel::VideoSetup {
        let level = *self.level.lock().unwrap_or_else(|e| e.into_inner());
        let (codec, hdr, _) = &self.source;
        self.hw.setup(level, codec, *hdr).unwrap_or_default()
    }

    /// After run `proc` failed before anything was served: gives the
    /// hardware less to do. False when there is nothing left to drop (or
    /// the video is copied).
    fn step_down(&self, proc: &Proc, software: bool) -> bool {
        if self.copy
            || !proc.failed
            || self.produced.load(Ordering::Relaxed)
            || self.decision.video.is_none()
        {
            return false;
        }
        let mut level = self.level.lock().unwrap_or_else(|e| e.into_inner());
        let (codec, hdr, _) = &self.source;
        let next = match *level {
            hwaccel::Level::Full => self.hw.first_level(hwaccel::Level::EncodeOnly, codec, *hdr),
            hwaccel::Level::EncodeOnly => hwaccel::Level::Software,
            hwaccel::Level::Software => return false,
        };
        if next == hwaccel::Level::Software && !software {
            return false;
        }
        tracing::warn!(
            session = self.id,
            from = ?*level,
            to = ?next,
            "transcode failed on the hardware, trying with less of it"
        );
        *level = next;
        true
    }

    /// The bytes of a part as the player gets them: with the subtitles, if
    /// the session carries some (SRV-031). Blocking.
    pub(crate) fn served(&self, part: hls::Part, body: Vec<u8>) -> Vec<u8> {
        let Some((_, language)) = &self.subtitle else {
            return body;
        };
        let changed = match part {
            hls::Part::Init => subs::with_track(&body, language.as_deref()),
            hls::Part::Segment(n) => {
                let tracks = 1
                    + u32::from(self.decision.video.is_some())
                    + u32::from(self.decision.audio.is_some());
                let start = self.timeline.start_ms(n);
                let span = (start, start + self.timeline.len_ms(n));
                subs::with_cues(&body, tracks, &self.cues(), span)
            }
            hls::Part::Playlist => None,
        };
        changed.unwrap_or(body)
    }

    /// Waits a little for the lines from before the current run.
    pub(crate) async fn cues_read(&self) {
        let mut before = self.before.lock().await;
        if let Some(task) = before.as_mut() {
            let _ = tokio::time::timeout(CUES_WAIT, task).await;
            *before = None;
        }
    }

    /// What every run has read of the subtitles so far.
    fn cues(&self) -> std::collections::BTreeSet<subs::Cue> {
        let mut all = std::collections::BTreeSet::new();
        for file in std::fs::read_dir(&self.dir).into_iter().flatten().flatten() {
            let name = file.file_name();
            let name = name.to_string_lossy();
            if name.starts_with("subs-")
                && let Ok(vtt) = std::fs::read(file.path())
            {
                all.append(&mut subs::cues(&String::from_utf8_lossy(&vtt)));
            }
        }
        all
    }

    /// The playlist of the session.
    pub(crate) fn playlist(&self) -> String {
        self.timeline.playlist()
    }
}

struct Inner {
    config: TranscodeConfig,
    dir: PathBuf,
    activity: Activity,
    tools: OnceCell<Option<Tools>>,
    /// Hardware chosen by the last detection (SRV-009).
    hw: Mutex<Arc<hwaccel::HwChoice>>,
    /// One detection at a time.
    hw_test: tokio::sync::Mutex<()>,
    sessions: Mutex<HashMap<i64, Arc<Session>>>,
    next_id: AtomicI64,
    probes: Mutex<HashMap<FileKey, Arc<MediaInfo>>>,
    /// Keyframe indexes (`None`: the file has none usable).
    keyframes: Mutex<HashMap<FileKey, Option<Arc<Vec<u64>>>>>,
}

/// A file as it is now: path, size, modification time (ms).
type FileKey = (PathBuf, u64, i64);

/// The file a session plays.
pub(crate) struct Source<'a> {
    /// Media file id.
    pub(crate) file_id: i64,
    /// Canonical path, inside its library root.
    pub(crate) input: PathBuf,
    pub(crate) info: &'a MediaInfo,
    /// Keyframe index ([`Transcoder::keyframes`]): needed to copy video.
    pub(crate) keyframes: Option<&'a [u64]>,
    /// The text subtitles to carry.
    pub(crate) subtitle: Option<u32>,
    /// The subtitles that are pictures, to draw into the video.
    pub(crate) picture: Option<u32>,
}

/// The transcode manager; cheap to clone.
#[derive(Clone)]
pub struct Transcoder {
    inner: Arc<Inner>,
}

impl Transcoder {
    /// A manager with its working files in `dir` (emptied now).
    #[must_use]
    pub fn new(config: TranscodeConfig, dir: PathBuf, activity: Activity) -> Self {
        let _ = std::fs::remove_dir_all(&dir);
        Self {
            inner: Arc::new(Inner {
                config,
                dir,
                activity,
                tools: OnceCell::new(),
                hw: Mutex::new(Arc::new(hwaccel::HwChoice::default())),
                hw_test: tokio::sync::Mutex::new(()),
                sessions: Mutex::new(HashMap::new()),
                next_id: AtomicI64::new(1),
                probes: Mutex::new(HashMap::new()),
                keyframes: Mutex::new(HashMap::new()),
            }),
        }
    }

    fn sessions(&self) -> std::sync::MutexGuard<'_, HashMap<i64, Arc<Session>>> {
        self.inner
            .sessions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
    }

    /// The FFmpeg programs, found once; `None` when transcoding is off or
    /// there is no FFmpeg.
    pub async fn tools(&self) -> Option<&Tools> {
        if !self.inner.config.enabled {
            return None;
        }
        self.inner
            .tools
            .get_or_init(|| async {
                let tools = Tools::find(&self.inner.config).await;
                match &tools {
                    Some(t) => {
                        let choice = self.detect(t).await;
                        tracing::info!(
                            ffmpeg = %t.ffmpeg.display(),
                            version = t.version,
                            encoder = choice.status.encoder.as_deref().unwrap_or("none"),
                            tonemap = choice.status.tonemap.map_or("none", hwaccel::Tonemap::name),
                            "transcoding ready"
                        );
                        *self.hw() = Arc::new(choice);
                    }
                    None => tracing::warn!("no FFmpeg found: every client gets direct play"),
                }
                tools
            })
            .await
            .as_ref()
    }

    fn hw(&self) -> std::sync::MutexGuard<'_, Arc<hwaccel::HwChoice>> {
        self.inner.hw.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Test-runs the hardware methods of `tools` (SRV-009).
    async fn detect(&self, tools: &Tools) -> hwaccel::HwChoice {
        let config = &self.inner.config;
        let detect = hwaccel::Detect {
            mode: config.hwaccel,
            device: config.hwaccel_device.as_deref(),
            nodes: hwaccel::render_nodes(Path::new(DRI_DIR)),
            tonemap: config.tonemap,
            software: tools.encoder,
            caps: &tools.caps,
        };
        let run = |args: Vec<OsString>| {
            let tools = tools.clone();
            Box::pin(async move { tools.try_run(args).await })
                as std::pin::Pin<Box<dyn std::future::Future<Output = Result<(), String>> + Send>>
        };
        let mut choice = hwaccel::select(&detect, &run).await;
        choice.status.ffmpeg = Some(tools.version.clone());
        for t in &choice.status.tests {
            if t.ok {
                tracing::info!(method = t.method, ms = t.ms, "hardware test run passed");
            } else {
                tracing::info!(
                    method = t.method,
                    error = t.error.as_deref().unwrap_or_default(),
                    "hardware test run failed"
                );
            }
        }
        choice
    }

    /// What hardware transcoding uses (detection runs on first use).
    pub async fn hw_status(&self) -> hwaccel::HwStatus {
        if self.tools().await.is_none() {
            return self.unavailable_status();
        }
        self.hw().status.clone()
    }

    /// Repeats detection (the administrator's test run); sessions that
    /// are open keep what they had.
    pub async fn retest_hw(&self) -> hwaccel::HwStatus {
        let Some(tools) = self.tools().await else {
            return self.unavailable_status();
        };
        let _one = self.inner.hw_test.lock().await;
        let choice = self.detect(tools).await;
        let status = choice.status.clone();
        *self.hw() = Arc::new(choice);
        status
    }

    fn unavailable_status(&self) -> hwaccel::HwStatus {
        hwaccel::HwStatus {
            mode: self.inner.config.hwaccel.name().to_owned(),
            tested_ms: crate::stream::now_ms(),
            ..hwaccel::HwStatus::default()
        }
    }

    /// What `path` holds (cached by size and modification time).
    pub async fn probe(&self, path: &Path) -> Result<Arc<MediaInfo>, TranscodeError> {
        let tools = self.tools().await.ok_or(TranscodeError::Unavailable)?;
        let meta = tokio::fs::metadata(path)
            .await
            .map_err(|e| TranscodeError::Failed(format!("file: {e}")))?;
        let mtime = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX));
        let key = (path.to_owned(), meta.len(), mtime);
        if let Some(info) = self
            .inner
            .probes
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&key)
        {
            return Ok(Arc::clone(info));
        }
        let mut cmd = tools.command(&tools.ffprobe);
        cmd.args(args::probe(path)).stdout(Stdio::piped());
        let out = tokio::time::timeout(PROBE_TIMEOUT, cmd.output())
            .await
            .map_err(|_| TranscodeError::Failed("ffprobe timed out".into()))?
            .map_err(|e| TranscodeError::Failed(format!("ffprobe: {e}")))?;
        if !out.status.success() {
            let err = String::from_utf8_lossy(&out.stderr);
            return Err(TranscodeError::Failed(format!("ffprobe: {}", err.trim())));
        }
        let ext = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or_default();
        let info = Arc::new(probe::parse(&out.stdout, ext).map_err(TranscodeError::Failed)?);
        let mut probes = self.inner.probes.lock().unwrap_or_else(|e| e.into_inner());
        if probes.len() >= PROBE_CACHE {
            probes.clear();
        }
        probes.insert(key, Arc::clone(&info));
        Ok(info)
    }

    /// Keyframe times of the video of `path` (ms, from 0) for a remux:
    /// the Matroska cues, else an `ffprobe` packet scan; `None` when there
    /// is no usable index (the video is then re-encoded). Cached by size
    /// and modification time.
    pub async fn keyframes(&self, path: &Path, info: &MediaInfo) -> Option<Arc<Vec<u64>>> {
        let tools = self.tools().await?;
        let meta = tokio::fs::metadata(path).await.ok()?;
        let mtime = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX));
        let key = (path.to_owned(), meta.len(), mtime);
        if let Some(known) = self
            .inner
            .keyframes
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&key)
        {
            return known.clone();
        }
        let start_ms = (info.start_s * 1000.0).round() as u64;
        let mut index = None;
        if matches!(info.container.as_str(), "mkv" | "webm") {
            let file = path.to_owned();
            index = tokio::task::spawn_blocking(move || {
                let mut f = std::io::BufReader::new(std::fs::File::open(file).ok()?);
                keyframes::matroska(&mut f, start_ms)
            })
            .await
            .ok()
            .flatten();
        }
        if index.is_none() {
            let mut cmd = tools.command(&tools.ffprobe);
            cmd.args(args::keyframes(path)).stdout(Stdio::piped());
            match tokio::time::timeout(KEYFRAME_SCAN_TIMEOUT, cmd.output()).await {
                Ok(Ok(out)) if out.status.success() => {
                    index =
                        keyframes::from_packets(&String::from_utf8_lossy(&out.stdout), start_ms);
                }
                Ok(_) => tracing::warn!(file = %path.display(), "keyframe scan failed"),
                Err(_) => tracing::warn!(file = %path.display(), "keyframe scan timed out"),
            }
        }
        let index = index.map(Arc::new);
        tracing::info!(
            file = %path.display(),
            keyframes = index.as_ref().map_or(0, |k| k.len()),
            "keyframe index"
        );
        let mut cache = self
            .inner
            .keyframes
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if cache.len() >= PROBE_CACHE {
            cache.clear();
        }
        cache.insert(key, index.clone());
        index
    }

    /// A session transcoding `source` by `decision` for auth session
    /// `owner`: the same one again when it exists. FFmpeg starts at once
    /// at the segment of `start_ms`. Copied video needs the keyframes of
    /// the source.
    pub(crate) async fn open(
        &self,
        owner: &str,
        source: Source<'_>,
        decision: Decision,
        start_ms: u64,
    ) -> Result<Arc<Session>, TranscodeError> {
        let Source {
            file_id,
            input,
            info,
            keyframes,
            subtitle,
            picture,
        } = source;
        let tools = self.tools().await.ok_or(TranscodeError::Unavailable)?;
        let hw = Arc::clone(&self.hw());
        if tools.encoder.is_none()
            && hw.hw.is_none()
            && decision.video.is_some_and(|v| v != VideoPlan::Copy)
        {
            return Err(TranscodeError::Unavailable);
        }
        let copy = decide::copies_video(&decision);
        let timeline = match (copy, keyframes) {
            (true, Some(k)) => hls::Timeline::keyframes(info.duration_s, k),
            (true, None) => {
                return Err(TranscodeError::Failed(
                    "copied video needs a keyframe index".into(),
                ));
            }
            (false, _) => hls::Timeline::uniform(info.duration_s),
        };
        let video = info.video.as_ref();
        let video_tag = video.and_then(|v| VideoTag::of(&v.codec, v.dovi_profile));
        // Profile 7 (two layers, Blu-ray) is not playable from fMP4: its
        // HDR10 base plays without the Dolby Vision box.
        let dolby_vision = video.and_then(|v| v.dovi_profile).is_some_and(|p| p != 7);
        let source = video.map_or_else(
            || (String::new(), false, (0, 0)),
            |v| (v.codec.clone(), v.hdr, (v.width, v.height)),
        );
        let level = hw.first_level(hwaccel::Level::Full, &source.0, source.1);
        let key = format!(
            "{owner}\n{file_id}\n{:?}\n{:?}\n{subtitle:?}\n{picture:?}",
            decision.video, decision.audio
        );
        let existing = self.sessions().values().find(|s| s.key == key).cloned();
        let created = existing.is_none();
        let session = if let Some(s) = existing {
            s
        } else {
            let id = self.inner.next_id.fetch_add(1, Ordering::Relaxed);
            let dir = self.inner.dir.join(id.to_string());
            tokio::fs::create_dir_all(&dir)
                .await
                .map_err(|e| TranscodeError::Failed(format!("{}: {e}", dir.display())))?;
            let session = Arc::new(Session {
                id,
                owner: owner.to_owned(),
                key,
                input,
                dir,
                timeline,
                copy,
                video_tag,
                dolby_vision,
                decision,
                subtitle: subtitle.map(|n| {
                    let stream = info.subtitles.get(n as usize);
                    (n, stream.and_then(|s| s.language.clone()))
                }),
                picture,
                before: tokio::sync::Mutex::new(None),
                hw,
                source,
                level: Mutex::new(level),
                produced: AtomicBool::new(false),
                running: AtomicBool::new(false),
                waiting: std::sync::atomic::AtomicUsize::new(0),
                proc: tokio::sync::Mutex::new(Proc::default()),
                state: Mutex::new(State {
                    last_access: Instant::now(),
                    requested: 0,
                    guard: None,
                    init: None,
                    pruned: 0,
                }),
            });
            let evicted = {
                let mut sessions = self.sessions();
                let evicted = (sessions.len() >= MAX_SESSIONS)
                    .then(|| {
                        sessions
                            .values()
                            .min_by_key(|s| s.state().last_access)
                            .map(|s| s.id)
                    })
                    .flatten()
                    .and_then(|id| sessions.remove(&id));
                sessions.insert(id, Arc::clone(&session));
                evicted
            };
            if let Some(old) = evicted {
                self.remove(&old).await;
            }
            session
        };
        if session.timeline.is_empty() {
            self.close(session.id).await;
            return Err(TranscodeError::Failed("the file has no duration".into()));
        }
        let n = session
            .timeline
            .at(start_ms)
            .min(session.timeline.len() - 1);
        session.touch(&self.inner.activity, Some(n));
        if !session.ready(n) {
            let mut proc = session.proc.lock().await;
            if !self.near(&session, &mut proc, n).await
                && let Err(e) = self.start(&session, &mut proc, n).await
            {
                drop(proc);
                if created {
                    self.close(session.id).await;
                }
                return Err(e);
            }
        }
        Ok(session)
    }

    /// Notes that the player of `s` is still there (playlist requests).
    pub(crate) fn touch(&self, s: &Session) {
        s.touch(&self.inner.activity, None);
    }

    /// The session `id`.
    pub(crate) fn session(&self, id: i64) -> Option<Arc<Session>> {
        self.sessions().get(&id).cloned()
    }

    /// Stops and removes session `id`.
    pub async fn close(&self, id: i64) {
        let session = self.sessions().remove(&id);
        if let Some(s) = session {
            self.remove(&s).await;
        }
    }

    async fn remove(&self, s: &Session) {
        s.proc.lock().await.stop(&s.running).await;
        s.state().guard = None;
        let _ = tokio::fs::remove_dir_all(&s.dir).await;
    }

    /// FFmpeg processes running now.
    #[must_use]
    pub fn running(&self) -> usize {
        self.sessions()
            .values()
            .filter(|s| s.running.load(Ordering::Relaxed))
            .count()
    }

    /// Sessions open now.
    #[must_use]
    pub fn session_count(&self) -> usize {
        self.sessions().len()
    }

    /// Whether the running FFmpeg will reach segment `n` soon: it is at
    /// most [`NEAR`] segments past what this run has written. Files of
    /// earlier runs do not count.
    async fn near(&self, s: &Session, proc: &mut Proc, n: u32) -> bool {
        collect(s, proc).await;
        if !proc.alive(&s.running) || n < proc.start {
            return false;
        }
        let next = advance(s, proc).map_or(proc.start, |f| f + 1);
        n <= next.saturating_add(NEAR)
    }

    /// (Re)starts FFmpeg of `s` at segment `n`.
    async fn start(&self, s: &Session, proc: &mut Proc, n: u32) -> Result<(), TranscodeError> {
        let tools = self.tools().await.ok_or(TranscodeError::Unavailable)?;
        proc.stop(&s.running).await;
        if s.copy {
            discard_fragments(s, proc).await;
        }
        if self.running() >= self.inner.config.max_transcodes.max(1) && !self.reclaim(s.id).await {
            return Err(TranscodeError::Busy);
        }
        proc.generation += 1;
        proc.start = n;
        proc.started = Some(std::time::SystemTime::now());
        proc.frontier = None;
        proc.finished = false;
        proc.failed = false;
        let encoder = tools.encoder.unwrap_or(Encoder::OpenH264);
        let video = s.video_setup();
        let run = args::Run {
            input: &s.input,
            decision: &s.decision,
            encoder,
            video: &video,
            source_size: s.source.2,
            start_segment: n,
            start_ms: s.timeline.start_ms(n),
            video_tag: s.video_tag,
            dolby_vision: s.dolby_vision,
            dir: &s.dir,
            generation: proc.generation,
            subtitle: s.subtitle.as_ref().map(|(n, _)| *n),
            picture: s.picture,
        };
        *s.before.lock().await = args::cues_before(&run).map(|argv| {
            let mut cmd = tools.command(&tools.ffmpeg);
            cmd.args(argv);
            tokio::spawn(async move {
                // Best effort: without it one line is shorter.
                if let Ok(mut child) = cmd.spawn() {
                    let _ = child.wait().await;
                }
            })
        });
        let argv: Vec<OsString> = args::transcode(&run);
        let mut cmd = tools.command(&tools.ffmpeg);
        cmd.args(&argv);
        let mut child = cmd
            .spawn()
            .map_err(|e| TranscodeError::Failed(format!("ffmpeg: {e}")))?;
        if let Some(stderr) = child.stderr.take() {
            let id = s.id;
            tokio::spawn(async move {
                let mut lines = BufReader::new(stderr).lines();
                while let Ok(Some(line)) = lines.next_line().await {
                    tracing::warn!(session = id, "ffmpeg: {line}");
                }
            });
        }
        tracing::info!(
            session = s.id,
            segment = n,
            run = proc.generation,
            remux = s.copy,
            video = video.label(),
            hw_decode = video.hw_decode,
            "transcode started"
        );
        proc.child = Some(child);
        proc.paused = false;
        s.running.store(true, Ordering::Relaxed);
        Ok(())
    }

    /// Stops the FFmpeg of another session that does not need it now (paused
    /// ahead of its player, or idle for a while). True when a slot is free.
    async fn reclaim(&self, except: i64) -> bool {
        let mut candidates: Vec<Arc<Session>> = self
            .sessions()
            .values()
            .filter(|s| s.id != except && s.running.load(Ordering::Relaxed))
            .cloned()
            .collect();
        candidates.sort_by_key(|s| s.state().last_access);
        for s in candidates {
            let Ok(mut proc) = s.proc.try_lock() else {
                continue;
            };
            let idle = s.state().last_access.elapsed() > Duration::from_secs(10);
            if proc.paused || idle || !proc.alive(&s.running) {
                proc.stop(&s.running).await;
                tracing::info!(session = s.id, "transcode stopped for another viewer");
                return true;
            }
        }
        false
    }

    /// Segment `n` of session `s`, made now if needed.
    pub(crate) async fn segment(&self, s: &Session, n: u32) -> Result<PathBuf, TranscodeError> {
        if n >= s.timeline.len() {
            return Err(TranscodeError::NotFound);
        }
        s.touch(&self.inner.activity, Some(n));
        let _waiting = Waiting::new(&s.waiting);
        let path = s.segment_path(n);
        if !s.ready(n) {
            let mut proc = s.proc.lock().await;
            if self.near(s, &mut proc, n).await {
                proc.signal(false);
            } else {
                self.start(s, &mut proc, n).await?;
            }
        }
        self.wait_for(s, n, &path).await?;
        s.produced.store(true, Ordering::Relaxed);
        Ok(path)
    }

    /// The init segment of session `s`.
    pub(crate) async fn init(&self, s: &Session) -> Result<PathBuf, TranscodeError> {
        s.touch(&self.inner.activity, None);
        let _waiting = Waiting::new(&s.waiting);
        let deadline = Instant::now() + SEGMENT_WAIT;
        loop {
            let known = s.state().init;
            if let Some(g) = known {
                return Ok(s.dir.join(format!("init-{g}.mp4")));
            }
            let generation = {
                let mut proc = s.proc.lock().await;
                if !proc.alive(&s.running) {
                    let n = s.state().requested;
                    self.step_down_session(s, &proc).await;
                    self.start(s, &mut proc, n).await?;
                }
                proc.generation
            };
            // Any run's init fits every segment; keep the first one written.
            // It is complete once the run's own playlist exists (written
            // after its first segment).
            let complete = |g: &u64| {
                s.dir.join(format!("init-{g}.mp4")).is_file()
                    && s.dir.join(format!("ffmpeg-{g}.m3u8")).is_file()
            };
            if let Some(g) = (1..=generation).find(complete) {
                s.state().init = Some(g);
                s.produced.store(true, Ordering::Relaxed);
                continue;
            }
            if Instant::now() > deadline {
                return Err(TranscodeError::Failed("no init segment in time".into()));
            }
            tokio::time::sleep(Duration::from_millis(40)).await;
        }
    }

    async fn wait_for(&self, s: &Session, n: u32, path: &Path) -> Result<(), TranscodeError> {
        let deadline = Instant::now() + SEGMENT_WAIT;
        loop {
            if path.is_file() {
                return Ok(());
            }
            let alive = {
                let mut proc = s.proc.lock().await;
                collect(s, &mut proc).await;
                if path.is_file() {
                    return Ok(());
                }
                let alive = proc.alive(&s.running);
                if !alive && self.step_down_session(s, &proc).await {
                    self.start(s, &mut proc, n).await?;
                    continue;
                }
                alive
            };
            if !alive {
                // It may have finished just now.
                return if path.is_file() {
                    Ok(())
                } else {
                    Err(TranscodeError::Failed("the transcoder stopped".into()))
                };
            }
            if Instant::now() > deadline {
                return Err(TranscodeError::Failed(
                    "the segment was not ready in time".into(),
                ));
            }
            tokio::time::sleep(Duration::from_millis(40)).await;
        }
    }

    /// [`Session::step_down`] with what this server has.
    async fn step_down_session(&self, s: &Session, proc: &Proc) -> bool {
        let software = self.tools().await.is_some_and(|t| t.encoder.is_some());
        s.step_down(proc, software)
    }

    /// One pass of housekeeping: pause FFmpeg that is far ahead, stop idle
    /// ones, remove old sessions.
    pub async fn tick(&self) {
        let idle = Duration::from_secs(self.inner.config.idle_secs.max(1));
        let sessions: Vec<Arc<Session>> = self.sessions().values().cloned().collect();
        for s in sessions {
            let (mut since, requested) = {
                let st = s.state();
                (st.last_access.elapsed(), st.requested)
            };
            // A request waiting for a segment is a player that is there.
            if s.waiting.load(Ordering::Relaxed) > 0 {
                since = Duration::ZERO;
            }
            if since > SESSION_TTL.max(idle) {
                tracing::info!(session = s.id, "transcode session expired");
                self.close(s.id).await;
                continue;
            }
            let Ok(mut proc) = s.proc.try_lock() else {
                continue;
            };
            collect(&s, &mut proc).await;
            if s.copy {
                prune(&s, requested).await;
            }
            if !proc.alive(&s.running) {
                if since > idle {
                    s.state().guard = None;
                }
                continue;
            }
            if since > idle {
                tracing::info!(session = s.id, "transcode stopped: idle");
                proc.stop(&s.running).await;
                s.state().guard = None;
                continue;
            }
            let ahead =
                advance(&s, &mut proc).is_some_and(|f| f >= requested.saturating_add(MAX_AHEAD));
            proc.signal(ahead);
        }
    }

    /// Runs [`tick`](Self::tick) every half second until dropped.
    #[must_use]
    pub fn start_housekeeping(&self) -> tokio::task::JoinHandle<()> {
        // Find FFmpeg and test the hardware now, not on the first play.
        let warm = self.clone();
        tokio::spawn(async move {
            let _ = warm.tools().await;
        });
        let this = self.clone();
        tokio::spawn(async move {
            let mut every = tokio::time::interval(Duration::from_millis(500));
            every.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
            loop {
                every.tick().await;
                this.tick().await;
            }
        })
    }

    /// Stops every transcode and removes the working files.
    pub async fn shutdown(&self) {
        let ids: Vec<i64> = self.sessions().keys().copied().collect();
        for id in ids {
            self.close(id).await;
        }
        let _ = tokio::fs::remove_dir_all(&self.inner.dir).await;
    }
}
