// SPDX-License-Identifier: MPL-2.0
//! The Twitch engine of the server (SRV-016, feature `twitch`): sign-in,
//! live monitor and AutoRecord over the server's job queue and storage.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, UNIX_EPOCH};

use pa_jobs::JobQueue;
use pa_library::twitch::{self as lib, RecordRule};
use pa_remote_config as rc;
use pa_storage::{StorageManager, Target, TargetKind};
use pa_twitch::chapters::TimelineChange;
use pa_twitch::playback::{MasterPlaylist, TwitchFeatures};
use pa_twitch::{
    AuthConfig, AuthError as TwitchAuthError, AuthorizedHelix, ClientId, HelixClient, HelixConfig,
    HttpResponse, TwitchAuth,
};
use pa_twitch_archive::live::{
    AutoDecision, AutoRecord, LiveChat, LiveRecorder, LiveSource, LiveStream, TwitchLiveSource,
};
use pa_twitch_archive::{ArchiveError, HelixAccess, Muxer, TwitchSource};
use pa_twitch_live::{
    LiveApi, LiveMonitor, MonitorConfig, MonitorDeps, MonitorEvent, PowerState, TimelineStore,
    WatchedChannel,
};

use super::{
    LIVE_TARGET, TwitchDeps, TwitchDeviceLogin, TwitchRule, TwitchRuleRequest, TwitchStatus,
};
use crate::auth::AuthError;
use crate::libraries::Libraries;

/// File in `<data_dir>/twitch/` with the signed-in Twitch user id (the
/// name of the stored secret; the tokens are in the secrets file).
const ACCOUNT_FILE: &str = "account";
/// File in `<data_dir>/twitch/`: the library of the recordings was made.
const LIBRARY_FILE: &str = "library-added";
/// How often the monitor's channel list is compared with the rules.
const RULES_EVERY: Duration = Duration::from_secs(60);
/// `User-Agent` of the remote config fetch.
const USER_AGENT: &str = concat!("Kinolune-Server/", env!("CARGO_PKG_VERSION"));

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

fn internal(e: impl std::fmt::Display) -> AuthError {
    AuthError::Internal(e.to_string())
}

/// A short code of a failed sign-in for the admin.
fn login_code(e: &TwitchAuthError) -> &'static str {
    match e {
        TwitchAuthError::AccessDenied => "access_denied",
        TwitchAuthError::DeviceCodeExpired => "expired",
        _ => "failed",
    }
}

/// A live source that records nothing: signed out.
struct Off(&'static str);

impl LiveSource for Off {
    fn check_allowed(&self) -> Result<(), ArchiveError> {
        Err(ArchiveError::fatal(self.0, "not signed in to Twitch"))
    }
    fn stream(&self, _: &str) -> Result<Option<LiveStream>, ArchiveError> {
        self.check_allowed().map(|()| None)
    }
    fn master_playlist(&self, _: &str) -> Result<Option<MasterPlaylist>, ArchiveError> {
        self.check_allowed().map(|()| None)
    }
    fn get(&self, _: &str) -> Result<HttpResponse, ArchiveError> {
        Err(ArchiveError::fatal(self.0, "not signed in to Twitch"))
    }
}

/// [`TwitchLiveSource`] whose last owner drops it on a thread of its own:
/// it owns a Tokio runtime, which must not be dropped inside the server's
/// async context (a handler re-registered on the queue, the server's
/// shutdown).
struct Detached(Option<TwitchLiveSource>);

impl Detached {
    fn get(&self) -> &TwitchLiveSource {
        self.0.as_ref().expect("present until dropped")
    }
}

impl Drop for Detached {
    fn drop(&mut self) {
        if let Some(source) = self.0.take() {
            let _ = std::thread::Builder::new()
                .name("twitch-drop".into())
                .spawn(move || drop(source));
        }
    }
}

impl LiveSource for Detached {
    fn check_allowed(&self) -> Result<(), ArchiveError> {
        self.get().check_allowed()
    }
    fn stream(&self, user_id: &str) -> Result<Option<LiveStream>, ArchiveError> {
        self.get().stream(user_id)
    }
    fn master_playlist(&self, login: &str) -> Result<Option<MasterPlaylist>, ArchiveError> {
        self.get().master_playlist(login)
    }
    fn get(&self, url: &str) -> Result<HttpResponse, ArchiveError> {
        LiveSource::get(self.get(), url)
    }
    fn timeline(&self, stream_id: &str) -> Option<pa_twitch::chapters::LiveTimeline> {
        self.get().timeline(stream_id)
    }
    fn chat(&self, stream: &LiveStream) -> Option<Box<dyn LiveChat>> {
        self.get().chat(stream)
    }
    fn avatar_url(&self, user_id: &str) -> Option<String> {
        self.get().avatar_url(user_id)
    }
}

/// Remux of finished recordings with the server's LGPL FFmpeg libraries
/// (found like the trickplay ones: `[trickplay] ffmpeg_lib_dir`,
/// `$PA_FFMPEG_LIB_DIR`, `lib/` next to the transcode `ffmpeg`).
struct ServerMuxer {
    ffmpeg: Result<&'static pa_probe::Ffmpeg, String>,
}

impl Muxer for ServerMuxer {
    fn remux(&self, job: &pa_twitch_archive::MuxJob<'_>) -> Result<u64, ArchiveError> {
        let ff = self
            .ffmpeg
            .as_ref()
            .map_err(|e| ArchiveError::fatal("ffmpeg_unavailable", e.clone()))?;
        let report = ff
            .remux(&pa_probe::RemuxRequest {
                inputs: job.inputs,
                output: job.output,
                format: match job.container {
                    pa_twitch_archive::Container::Mkv => pa_probe::RemuxFormat::Matroska,
                    pa_twitch_archive::Container::Mp4 => pa_probe::RemuxFormat::Mp4,
                },
                metadata: Some(job.metadata),
                attachments: job.attachments,
                end_ms: job.cut_end_ms,
                cancel: Some(job.cancel),
                progress: Some(job.progress),
                fold_gaps: job.fold_gaps,
            })
            .map_err(|e| match e.kind() {
                pa_probe::ProbeErrorKind::Cancelled => {
                    ArchiveError::retry("cancelled", e.message())
                }
                pa_probe::ProbeErrorKind::InvalidData => {
                    ArchiveError::fatal("remux_failed", e.message())
                }
                _ => ArchiveError::retry("remux_io", e.message()),
            })?;
        Ok(report.duration_ms)
    }

    fn probe(&self, path: &Path) -> Result<pa_twitch_archive::Probed, ArchiveError> {
        pa_twitch_archive::FfmpegMuxer.probe(path)
    }
}

/// Monitor dependencies: the real Twitch or a made-up one (tests).
pub struct Pipeline {
    /// Helix for the monitor.
    pub api: Arc<dyn LiveApi>,
    /// EventSub WebSocket; `None`: polling only.
    pub connector: Option<Arc<dyn pa_twitch_chat::WsConnector>>,
    /// Media of recordings.
    pub source: Arc<dyn LiveSource>,
    /// EventSub URL instead of Twitch's.
    pub eventsub_url: Option<String>,
}

struct Running {
    monitor: Arc<LiveMonitor>,
    tasks: Vec<tokio::task::JoinHandle<()>>,
}

impl Drop for Running {
    fn drop(&mut self) {
        self.monitor.stop();
        for t in &self.tasks {
            t.abort();
        }
    }
}

#[derive(Default)]
struct State {
    auto: Option<Arc<AutoRecord>>,
    allowed: Option<Result<(), String>>,
    running: Option<Running>,
    watched: Vec<String>,
    pending: Option<(TwitchDeviceLogin, tokio::task::JoinHandle<()>)>,
    login_error: Option<String>,
}

/// Twitch on the server.
pub struct Engine {
    db: PathBuf,
    dir: PathBuf,
    auth: Arc<TwitchAuth>,
    api: Arc<AuthorizedHelix>,
    remote: Arc<rc::RemoteConfigClient>,
    context: rc::ClientContext,
    queue: JobQueue,
    storage: StorageManager,
    muxer: Arc<dyn Muxer>,
    state: Mutex<State>,
    started: AtomicU32,
    libraries: OnceLock<Libraries>,
}

impl std::fmt::Debug for Engine {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Engine")
            .field("account", &self.auth.account().map(|a| a.login))
            .finish_non_exhaustive()
    }
}

impl Engine {
    /// Opens (blocking): the recordings target, the sign-in (restored from
    /// the secrets file without network), the remote config cache.
    pub(super) fn open(deps: TwitchDeps<'_>) -> Result<Arc<Self>, String> {
        let client_id = deps.config.client_id().ok_or("no Twitch application id")?;
        let id = ClientId::new(client_id).map_err(|e| e.to_string())?;
        let dir = deps.data_dir.join("twitch");
        std::fs::create_dir_all(&dir).map_err(|e| format!("{}: {e}", dir.display()))?;
        // The server records and reads; it never sends chat messages, so
        // it keeps the read-only scopes (the apps ask for chat too, BUG-108).
        let mut config = AuthConfig::new(id.clone());
        config.scopes = [pa_twitch::SCOPE_READ_FOLLOWS, pa_twitch::SCOPE_READ_CHAT]
            .map(str::to_owned)
            .to_vec();
        let auth = Arc::new(
            TwitchAuth::with_default_transport(config, deps.secrets).map_err(|e| e.to_string())?,
        );
        let helix =
            HelixClient::with_default_transport(HelixConfig::new(id)).map_err(|e| e.to_string())?;
        if let Ok(user_id) = std::fs::read_to_string(dir.join(ACCOUNT_FILE)) {
            let rt = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .map_err(|e| e.to_string())?;
            match rt.block_on(auth.restore(user_id.trim())) {
                Ok(Some(a)) => tracing::info!(login = %a.login, "Twitch: signed in"),
                Ok(None) => tracing::info!("Twitch: the stored sign-in is gone"),
                Err(e) => tracing::warn!(error = %e, "Twitch: sign-in not restored"),
            }
        }
        let api = Arc::new(AuthorizedHelix::new(Arc::clone(&auth), Arc::new(helix)));

        let storage = deps.storage;
        if storage.target(LIVE_TARGET).is_err() {
            let path = deps
                .config
                .recordings_dir
                .clone()
                .unwrap_or_else(|| dir.join("recordings"));
            std::fs::create_dir_all(&path).map_err(|e| format!("{}: {e}", path.display()))?;
            storage
                .set_target(
                    &Target::new(LIVE_TARGET, TargetKind::Recordings, path).reserve_percent(5.0),
                )
                .map_err(|e| e.to_string())?;
        }
        let remote = Arc::new(rc::RemoteConfigClient::open(
            rc::TrustedKey::production().ok(),
            rc::ClientOptions::new(deps.data_dir.join("cache").join("remote-config")),
            Arc::new(rc::UreqFetcher::new(USER_AGENT)),
        ));
        let muxer = Arc::new(ServerMuxer {
            ffmpeg: crate::trickplay::load_ffmpeg(deps.trickplay, deps.transcode),
        });
        let this = Arc::new(Self {
            db: deps.library_path.to_owned(),
            dir,
            auth,
            api,
            remote,
            context: rc::ClientContext {
                app_version: crate::VERSION.to_owned(),
                platform: "linux".to_owned(),
            },
            queue: deps.queue,
            storage,
            muxer,
            state: Mutex::new(State::default()),
            started: AtomicU32::new(0),
            libraries: OnceLock::new(),
        });
        // Recordings left from before a restart wait for a sign-in.
        this.install(Arc::new(Off("signed_out")));
        Ok(this)
    }

    fn db_str(&self) -> String {
        self.db.to_string_lossy().into_owned()
    }

    /// Registers the recorder and AutoRecord over `source` (blocking).
    fn install(&self, source: Arc<dyn LiveSource>) {
        LiveRecorder::new(
            Arc::clone(&source),
            self.storage.clone(),
            Arc::clone(&self.muxer),
        )
        .register(&self.queue);
        let allowed = source.check_allowed().map_err(|e| e.code.to_owned());
        if let Err(code) = &allowed {
            tracing::info!(code = %code, "Twitch: recording is not allowed now");
        }
        let auto = Arc::new(AutoRecord::new(
            source,
            self.storage.clone(),
            self.queue.clone(),
            LIVE_TARGET,
        ));
        if let Ok(rules) = pa_library::open(&self.db).and_then(|c| lib::record_rules(&c, None))
            && let Err(e) = auto.apply_retention(&rules)
        {
            tracing::warn!(error = %e, "Twitch: retention of recordings not set");
        }
        let old = {
            let mut s = lock(&self.state);
            s.allowed = Some(allowed);
            s.auto.replace(auto)
        };
        drop(old);
    }

    /// The real Twitch (blocking): features from the signed remote config.
    fn real_source(&self) -> Result<Arc<dyn LiveSource>, String> {
        if let Err(e) = self.remote.refresh_if_due() {
            tracing::debug!(error = %e, "Twitch: remote config not refreshed");
        }
        let features = TwitchFeatures::resolve(&self.remote.config(), &self.context);
        let transport =
            pa_twitch::ReqwestTransport::new(Duration::from_secs(30)).map_err(|e| e.0)?;
        let source = TwitchSource::new(
            features,
            HelixAccess::Authorized(Arc::clone(&self.api)),
            Arc::new(transport),
        )
        .map_err(|e| e.to_string())?;
        let rt = source.runtime_handle();
        let db = self.db_str();
        let live = TwitchLiveSource::new(Arc::new(source))
            .with_timeline(Box::new(move |stream_id| {
                let conn = pa_library::open(&db).ok()?;
                pa_twitch::chapters::store::load_live_timeline(&conn, stream_id)
                    .ok()
                    .flatten()
            }))
            .with_chat(Box::new(move |stream| {
                let _guard = rt.enter();
                pa_twitch_chat::IrcChatSource::connect(pa_twitch_chat::IrcConfig::new([stream
                    .login
                    .clone()]))
                .ok()
                .map(|s| Arc::new(s) as Arc<dyn pa_twitch_chat::ChatSource>)
            }));
        Ok(Arc::new(Detached(Some(live))))
    }

    /// Starts the monitor when signed in.
    pub(super) async fn start(self: &Arc<Self>, libraries: Libraries) {
        let _ = self.libraries.set(libraries);
        if self.auth.account().is_some() {
            self.run_real().await;
        }
    }

    async fn run_real(self: &Arc<Self>) {
        let this = Arc::clone(self);
        let source = tokio::task::spawn_blocking(move || this.real_source()).await;
        let source = match source {
            Ok(Ok(s)) => s,
            Ok(Err(e)) => {
                tracing::warn!(error = %e, "Twitch: the monitor does not start");
                return;
            }
            Err(e) => {
                tracing::warn!(error = %e, "Twitch: the monitor does not start");
                return;
            }
        };
        let connector = pa_twitch_chat::TungsteniteConnector::new()
            .ok()
            .map(|c| Arc::new(c) as Arc<dyn pa_twitch_chat::WsConnector>);
        self.run_with(Pipeline {
            api: Arc::clone(&self.api) as Arc<dyn LiveApi>,
            connector,
            source,
            eventsub_url: None,
        })
        .await;
    }

    /// Installs `pipeline` and (re)starts the monitor on the channels of
    /// the household's enabled rules.
    pub async fn run_with(self: &Arc<Self>, pipeline: Pipeline) {
        let Pipeline {
            api,
            connector,
            source,
            eventsub_url,
        } = pipeline;
        let this = Arc::clone(self);
        let channels = tokio::task::spawn_blocking(move || {
            this.install(source);
            let channels = this.channels();
            if !channels.is_empty() {
                this.show_recordings();
            }
            channels
        })
        .await
        .unwrap_or_default();
        let mut config = MonitorConfig::default();
        if let Some(url) = eventsub_url {
            config.eventsub.url = url;
        }
        let store: Box<dyn TimelineStore> =
            match pa_twitch_live::LibraryTimelineStore::open(&self.db_str()) {
                Ok(s) => Box::new(s),
                Err(e) => {
                    tracing::warn!(error = %e, "Twitch: broadcast timelines not stored");
                    Box::new(pa_twitch_live::NoStore)
                }
            };
        let ids: Vec<String> = channels.iter().map(|c| c.user_id.clone()).collect();
        let monitor = Arc::new(LiveMonitor::spawn(
            config,
            channels,
            PowerState::Plugged,
            MonitorDeps {
                api,
                connector,
                clock: Arc::new(pa_twitch::SystemClock),
                store,
            },
        ));
        tracing::info!(channels = ids.len(), "Twitch: live monitor started");
        let pump = {
            let (this, monitor) = (Arc::clone(self), Arc::clone(&monitor));
            tokio::spawn(async move {
                while let Some(event) = monitor.next_event().await {
                    if let MonitorEvent::Timeline(change) = event {
                        let this = Arc::clone(&this);
                        let _ = tokio::task::spawn_blocking(move || this.on_change(&change)).await;
                    }
                }
            })
        };
        let rules = {
            let this = Arc::clone(self);
            tokio::spawn(async move {
                let mut tick = tokio::time::interval(RULES_EVERY);
                tick.tick().await;
                loop {
                    tick.tick().await;
                    this.rules_changed().await;
                }
            })
        };
        let old = {
            let mut s = lock(&self.state);
            s.watched = ids;
            s.running.replace(Running {
                monitor,
                tasks: vec![pump, rules],
            })
        };
        drop(old);
    }

    /// Channels of the enabled rules of every profile, once each (blocking).
    fn channels(&self) -> Vec<WatchedChannel> {
        let Ok(conn) = pa_library::open(&self.db) else {
            return Vec::new();
        };
        let mut ids: Vec<String> = lib::record_rules(&conn, None)
            .unwrap_or_default()
            .into_iter()
            .filter(|r| r.enabled)
            .map(|r| r.user_id)
            .collect();
        ids.sort_unstable();
        ids.dedup();
        ids.into_iter()
            .map(|user_id| {
                let known = lib::streamer(&conn, &user_id).ok().flatten();
                let login = known.as_ref().map(|s| s.login.clone()).unwrap_or_default();
                let display_name = known
                    .map(|s| s.display_name)
                    .filter(|n| !n.is_empty())
                    .unwrap_or_else(|| login.clone());
                WatchedChannel {
                    user_id,
                    login,
                    display_name,
                    // No notifications on a server: it records silently.
                    notify: false,
                }
            })
            .collect()
    }

    /// The recordings become a library once there is a channel to record
    /// (blocking).
    fn show_recordings(&self) {
        let Some(libraries) = self.libraries.get() else {
            return;
        };
        let added = self
            .storage
            .target(LIVE_TARGET)
            .map_err(Into::into)
            .and_then(|t| libraries.add_recordings(&t.path, &self.dir.join(LIBRARY_FILE)));
        if let Err(e) = added {
            tracing::warn!(error = %e, "Twitch: the recordings are not a library");
        }
    }

    /// A broadcast started or changed category: AutoRecord with the
    /// household's rules (blocking).
    fn on_change(&self, change: &TimelineChange) {
        let Some(auto) = lock(&self.state).auto.clone() else {
            return;
        };
        let Ok(conn) = pa_library::open(&self.db) else {
            return;
        };
        let user_id = change.timeline().user_id.clone();
        let rules: Vec<RecordRule> = lib::record_rules(&conn, None).unwrap_or_default();
        if !rules.iter().any(|r| r.enabled && r.user_id == user_id) {
            return;
        }
        let login = lib::streamer(&conn, &user_id)
            .ok()
            .flatten()
            .map(|s| s.login);
        match auto.on_change(change, &rules, login.as_deref()) {
            Ok(AutoDecision::Started(id)) => {
                self.started.fetch_add(1, Ordering::Relaxed);
                lock(&self.state).allowed = Some(Ok(()));
                tracing::info!(channel = %user_id, job = id, "Twitch: recording started");
            }
            Ok(AutoDecision::NotAllowed(code)) => {
                lock(&self.state).allowed = Some(Err(code.to_owned()));
                tracing::warn!(channel = %user_id, code, "Twitch: not recording");
            }
            Ok(_) => {}
            Err(e) => tracing::warn!(channel = %user_id, error = %e, "Twitch: auto-record"),
        }
    }

    /// The rules changed: watch their channels now, apply retention.
    pub async fn rules_changed(self: &Arc<Self>) {
        let this = Arc::clone(self);
        let Ok(channels) = tokio::task::spawn_blocking(move || {
            if let Some(auto) = lock(&this.state).auto.clone()
                && let Ok(rules) =
                    pa_library::open(&this.db).and_then(|c| lib::record_rules(&c, None))
            {
                let _ = auto.apply_retention(&rules);
            }
            let channels = this.channels();
            if !channels.is_empty() {
                this.show_recordings();
            }
            channels
        })
        .await
        else {
            return;
        };
        let ids: Vec<String> = channels.iter().map(|c| c.user_id.clone()).collect();
        let mut s = lock(&self.state);
        if s.watched == ids {
            return;
        }
        if let Some(r) = &s.running {
            r.monitor.set_channels(channels);
            tracing::info!(channels = ids.len(), "Twitch: watched channels changed");
        }
        s.watched = ids;
    }

    /// Starts a Device Code Flow sign-in; the server waits for it.
    pub(super) async fn start_login(self: &Arc<Self>) -> Result<TwitchDeviceLogin, AuthError> {
        let device = self
            .auth
            .start_device_login()
            .await
            .map_err(|e| AuthError::Internal(format!("Twitch: {e}")))?;
        let shown = TwitchDeviceLogin {
            user_code: device.user_code.clone(),
            verification_uri: device.verification_uri.clone(),
            expires_at_ms: device
                .expires_at
                .duration_since(UNIX_EPOCH)
                .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX)),
        };
        let this = Arc::clone(self);
        let task = tokio::spawn(async move {
            let result = this.auth.complete_device_login(device).await;
            {
                let mut s = lock(&this.state);
                s.pending = None;
                s.login_error = result.as_ref().err().map(|e| login_code(e).to_owned());
            }
            match result {
                Ok(account) => {
                    tracing::info!(login = %account.login, "Twitch: signed in");
                    let file = this.dir.join(ACCOUNT_FILE);
                    if let Err(e) = tokio::fs::write(&file, &account.user_id).await {
                        tracing::warn!(error = %e, "Twitch: account not remembered");
                    }
                    this.run_real().await;
                }
                Err(e) => tracing::info!(code = login_code(&e), "Twitch: sign-in failed"),
            }
        });
        let old = lock(&self.state).pending.replace((shown.clone(), task));
        if let Some((_, task)) = old {
            task.abort();
        }
        Ok(shown)
    }

    /// Signs out: stops the monitor, revokes and deletes the tokens.
    pub(super) async fn sign_out(self: &Arc<Self>) {
        let (running, pending) = {
            let mut s = lock(&self.state);
            s.watched.clear();
            (s.running.take(), s.pending.take())
        };
        drop(running);
        if let Some((_, task)) = pending {
            task.abort();
        }
        if let Err(e) = self.auth.sign_out().await {
            tracing::warn!(error = %e, "Twitch: sign-out");
        }
        let _ = tokio::fs::remove_file(self.dir.join(ACCOUNT_FILE)).await;
        let this = Arc::clone(self);
        let _ =
            tokio::task::spawn_blocking(move || this.install(Arc::new(Off("signed_out")))).await;
        tracing::info!("Twitch: signed out");
    }

    /// Stops the monitor (server shutdown).
    pub(super) fn stop(&self) {
        let running = lock(&self.state).running.take();
        drop(running);
    }

    /// Creates or replaces the caller's rule for the channel `login`.
    pub(super) async fn set_rule(
        self: &Arc<Self>,
        login: &str,
        profile_id: i64,
        request: TwitchRuleRequest,
    ) -> Result<TwitchRule, AuthError> {
        if self.auth.account().is_none() {
            return Err(AuthError::Conflict("the server is not signed in to Twitch"));
        }
        let name = login.to_owned();
        let users = self
            .api
            .call(move |h| {
                let name = name.clone();
                async move { h.get_users(&[], &[name.as_str()]).await }
            })
            .await
            .map_err(|e| AuthError::Internal(format!("Twitch: {e}")))?;
        let user = users
            .into_iter()
            .find(|u| u.login.eq_ignore_ascii_case(login))
            .ok_or(AuthError::NotFound("no such Twitch channel"))?;
        let rule = RecordRule {
            profile_id,
            user_id: user.id.clone(),
            quality: request
                .quality
                .map(|q| q.trim().to_owned())
                .filter(|q| !q.is_empty())
                .unwrap_or_else(|| "best".to_owned()),
            with_chat: request.with_chat.unwrap_or(true),
            // 0 keeps all.
            retention_days: request.retention_days.or(Some(14)).filter(|n| *n > 0),
            keep_last_n: request.keep_last_n.or(Some(10)).filter(|n| *n > 0),
            categories: request.categories,
            replace_with_vod: false,
            enabled: request.enabled.unwrap_or(true),
        };
        let this = Arc::clone(self);
        let saved = tokio::task::spawn_blocking(move || {
            let conn = pa_library::open(&this.db)?;
            let now = super::now_ms();
            let broadcaster_type = match user.broadcaster_type.as_str() {
                "partner" => pa_model::BroadcasterType::Partner,
                "affiliate" => pa_model::BroadcasterType::Affiliate,
                _ => pa_model::BroadcasterType::Normal,
            };
            let some = |s: &str| (!s.is_empty()).then(|| s.to_owned());
            let known = lib::streamer(&conn, &user.id)?;
            lib::upsert_streamer(
                &conn,
                &pa_model::Streamer {
                    user_id: user.id.clone(),
                    login: user.login.clone(),
                    display_name: user.display_name.clone(),
                    broadcaster_type,
                    description: some(&user.description),
                    avatar_url: some(&user.profile_image_url),
                    offline_banner_url: some(&user.offline_image_url),
                    last_seen_live_at_ms: known.and_then(|k| k.last_seen_live_at_ms),
                    updated_at_ms: now,
                },
                now,
            )?;
            lib::upsert_record_rule(&conn, &rule, now)?;
            Ok::<_, pa_library::Error>(TwitchRule::of(rule, &conn))
        })
        .await
        .map_err(internal)?
        .map_err(|e| match e {
            pa_library::Error::Invalid(what) => AuthError::Invalid(format!("rule: {what}")),
            e => internal(e),
        })?;
        self.rules_changed().await;
        Ok(saved)
    }

    /// Status for the admin.
    pub(super) fn status(&self) -> TwitchStatus {
        let account = self.auth.account();
        let s = lock(&self.state);
        let allowed = s.allowed.clone().unwrap_or(Err("signed_out".to_owned()));
        TwitchStatus {
            available: true,
            unavailable_reason: None,
            signed_in: account.is_some(),
            login: account.as_ref().map(|a| a.login.clone()),
            user_id: account.map(|a| a.user_id),
            pending_login: s.pending.as_ref().map(|(d, _)| d.clone()),
            login_error: s.login_error.clone(),
            recording_allowed: allowed.is_ok(),
            recording_blocked: allowed.err(),
            monitoring: s.running.is_some(),
            watched_channels: u32::try_from(s.watched.len()).unwrap_or(u32::MAX),
            recordings_started: self.started.load(Ordering::Relaxed),
        }
    }
}
