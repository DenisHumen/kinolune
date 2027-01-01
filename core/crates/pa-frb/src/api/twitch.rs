// SPDX-License-Identifier: MPL-2.0
//! The "Streams" section (Twitch, TWI-013) for Dart: Helix data
//! (`pa-twitch`, TWI-001), Device Code Flow sign-in (TWI-002) and the
//! Twitch model of the library (`pa-library::twitch`, TWI-007) with VOD
//! chapters (TWI-008).
//!
//! # Without a Twitch login (DEC-006, ADR-0011 §5)
//!
//! Helix answers only with a token, and the project has no registered
//! client id yet. So [`CoreTwitch`] works in three steps:
//!
//! 1. **No client id** ([`CoreTwitch::open`] with `None`): local data only —
//!    cached streamers, VODs and chapters, favourites, progress, search of
//!    the cache. The app keeps favourites added by channel name itself
//!    (by login, ADR-0049) and resolves them once Helix is reachable.
//! 2. **Client id, signed out**: [`CoreTwitch::start_login`] and
//!    [`CoreTwitch::poll_login`] (QR and `user_code`).
//! 3. **Signed in**: every Helix call below; answers are also written into
//!    the library cache (24-hour cap, [`pa_library::twitch::purge_expired`]).
//!
//! Network calls run on a small tokio runtime owned by the object (Helix
//! over reqwest needs one); FRB calls them on its worker threads, so they
//! are futures in Dart.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use flutter_rust_bridge::frb;
use pa_library::progress::{self, ContinueQuery, LocalOnly, Thresholds};
use pa_library::rusqlite::Connection;
use pa_library::twitch as lt;
use pa_model::{BroadcasterType, MediaKey, MediaKind, VideoType};
use pa_twitch as tw;
use pa_twitch::chapters::store as chapter_store;

use super::remote_config::CoreRemoteConfig;

/// The library profile (one profile until profiles land, as `pa-catalog`).
const PROFILE: i64 = 1;

/// File in the data dir with the user id of the signed-in account (not a
/// secret: the tokens are in the secret store).
const ACCOUNT_FILE: &str = "twitch-account";
/// Present while this device shares its Twitch sign-in with a family
/// (written by `CoreTwitchAuthSync::reconcile`, BUG-108).
pub(crate) const FAMILY_FILE: &str = "twitch-family";

/// What went wrong; Dart receives it as an exception.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TwitchErrorKind {
    /// No Twitch client id in this build: only local data.
    NotConfigured,
    /// The call needs a Twitch sign-in.
    SignedOut,
    /// The sign-in expired: sign in again.
    ReauthRequired,
    /// Another of the user's devices refreshed the shared sign-in and its
    /// new pair has not arrived yet (TWI-045): not a network error; the app
    /// says so and offers to sign in again. After the grace the call
    /// answers [`TwitchErrorKind::ReauthRequired`] (BUG-108).
    AwaitingSync,
    /// The user declined on twitch.tv/activate.
    LoginDenied,
    /// The sign-in code expired before it was confirmed.
    LoginExpired,
    /// No network or Twitch unreachable.
    Network,
    /// Twitch rate limit; try later.
    RateLimited,
    /// Twitch answered with an error.
    Twitch,
    /// The local database failed.
    Storage,
    /// Bad argument (not a Twitch id, empty query).
    Invalid,
    /// The active profile is a kid or restricted profile: no Twitch
    /// notifications for it (TWI-009, UI-015).
    Restricted,
}

/// Error of a Twitch call (no tokens in the message).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TwitchApiError {
    pub kind: TwitchErrorKind,
    /// `kind` as a stable code (CORE-009): `not_configured`, `signed_out`,
    /// `reauth_required`, `awaiting_sync`, `login_denied`, `login_expired`, `network`,
    /// `rate_limited`, `twitch`, `database`, `invalid`, `restricted`.
    pub code: String,
    pub message: String,
}

impl TwitchApiError {
    fn new(kind: TwitchErrorKind, message: impl Into<String>) -> Self {
        Self {
            kind,
            code: twitch_code(kind).into(),
            message: message.into(),
        }
    }
}

fn twitch_code(kind: TwitchErrorKind) -> &'static str {
    use TwitchErrorKind as K;
    match kind {
        K::NotConfigured => "not_configured",
        K::SignedOut => "signed_out",
        K::ReauthRequired => "reauth_required",
        K::AwaitingSync => "awaiting_sync",
        K::LoginDenied => "login_denied",
        K::LoginExpired => "login_expired",
        K::Network => "network",
        K::RateLimited => "rate_limited",
        K::Twitch => "twitch",
        K::Storage => "database",
        K::Invalid => "invalid",
        K::Restricted => "restricted",
    }
}

impl From<pa_library::Error> for TwitchApiError {
    fn from(e: pa_library::Error) -> Self {
        let kind = match e {
            pa_library::Error::Invalid(_) => TwitchErrorKind::Invalid,
            _ => TwitchErrorKind::Storage,
        };
        Self::new(kind, e.to_string())
    }
}

impl From<tw::Error> for TwitchApiError {
    fn from(e: tw::Error) -> Self {
        let kind = match &e {
            tw::Error::Transport(_) => TwitchErrorKind::Network,
            tw::Error::MissingToken | tw::Error::Unauthorized { .. } => TwitchErrorKind::SignedOut,
            tw::Error::RateLimited { .. } => TwitchErrorKind::RateLimited,
            tw::Error::InvalidArgument(_) => TwitchErrorKind::Invalid,
            tw::Error::Api { .. } | tw::Error::Decode(_) => TwitchErrorKind::Twitch,
        };
        Self::new(kind, e.to_string())
    }
}

impl From<tw::AuthError> for TwitchApiError {
    fn from(e: tw::AuthError) -> Self {
        let kind = match &e {
            tw::AuthError::Transport(_) => TwitchErrorKind::Network,
            // A family device's new pair is on its way (TWI-045); BUG-108:
            // never reported as "no connection".
            tw::AuthError::AwaitingSync => TwitchErrorKind::AwaitingSync,
            tw::AuthError::NotSignedIn => TwitchErrorKind::SignedOut,
            tw::AuthError::ReauthRequired => TwitchErrorKind::ReauthRequired,
            tw::AuthError::AccessDenied => TwitchErrorKind::LoginDenied,
            tw::AuthError::DeviceCodeExpired => TwitchErrorKind::LoginExpired,
            tw::AuthError::Helix(inner) => return inner.clone().into(),
            tw::AuthError::Twitch { .. } | tw::AuthError::Decode(_) => TwitchErrorKind::Twitch,
            tw::AuthError::Secrets(_) => TwitchErrorKind::Storage,
        };
        Self::new(kind, e.to_string())
    }
}

type TwitchResult<T> = std::result::Result<T, TwitchApiError>;

/// A channel: profile from Helix or the library cache.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchUser {
    pub user_id: String,
    /// Lower-case login (`twitch.tv/<login>`).
    pub login: String,
    pub display_name: String,
    /// `partner`, `affiliate` or `normal` (decides VOD retention).
    pub broadcaster_type: String,
    pub description: Option<String>,
    pub avatar_url: Option<String>,
    pub offline_banner_url: Option<String>,
    /// Unix ms of the last broadcast we saw.
    pub last_live_at_ms: Option<i64>,
}

/// A live stream.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchStream {
    pub stream_id: String,
    pub user_id: String,
    pub user_login: String,
    pub user_name: String,
    pub game_id: Option<String>,
    pub game_name: Option<String>,
    pub title: String,
    pub viewer_count: i64,
    pub started_at_ms: Option<i64>,
    /// Preview frame template with `{width}`/`{height}`.
    pub thumbnail_url: Option<String>,
    /// Broadcast language, ISO 639-1 (`other` when Twitch does not know).
    pub language: Option<String>,
}

/// A VOD (archive, highlight or upload).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchVideo {
    pub video_id: String,
    pub user_id: String,
    /// Empty when only the library cache knows the VOD.
    pub user_login: String,
    pub user_name: String,
    /// `archive`, `highlight` or `upload`.
    pub video_type: String,
    pub title: String,
    pub published_at_ms: i64,
    pub duration_ms: i64,
    pub view_count: i64,
    /// Template with `%{width}`/`%{height}`.
    pub thumbnail_url: Option<String>,
    /// Subscribers only (known from a 403 of the playback path or GQL).
    pub is_sub_only: Option<bool>,
    /// When Twitch deletes it (archives only).
    pub expires_at_ms: Option<i64>,
    /// Saved position under `twitch:vod:<id>`.
    pub position_ms: Option<i64>,
    pub progress_updated_at_ms: Option<i64>,
    pub watched: bool,
    /// Downloads and recordings of it (TWI-017+).
    pub saved_files: i64,
}

/// A chapter: the category on air between two offsets of a VOD.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchChapter {
    pub game_id: String,
    pub game_name: Option<String>,
    /// Template with `{width}`/`{height}`.
    pub box_art_url: Option<String>,
    pub start_ms: i64,
    pub end_ms: Option<i64>,
    /// The channel's current category, not a timeline ("≈").
    pub approximate: bool,
}

/// A clip.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreTwitchClip {
    pub slug: String,
    pub title: String,
    pub creator_name: Option<String>,
    pub view_count: i64,
    pub created_at_ms: Option<i64>,
    pub duration_secs: f64,
    pub thumbnail_url: Option<String>,
    pub game_id: Option<String>,
}

/// A scheduled broadcast.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchScheduleSegment {
    pub id: String,
    pub title: String,
    pub start_ms: i64,
    pub end_ms: Option<i64>,
    pub category_id: Option<String>,
    pub category_name: Option<String>,
    pub canceled: bool,
    pub recurring: bool,
}

/// A category (game).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchCategory {
    pub game_id: String,
    pub name: String,
    /// Template with `{width}`/`{height}`.
    pub box_art_url: Option<String>,
}

/// A page of `games/top` (TWI-034): the next cursor is `None` on the last
/// page.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchCategoryPage {
    pub items: Vec<CoreTwitchCategory>,
    pub cursor: Option<String>,
}

/// A page of live streams of a category (TWI-034), most viewers first.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchStreamPage {
    pub items: Vec<CoreTwitchStream>,
    pub cursor: Option<String>,
}

/// A favourite channel stored in the library (synced by `pa-sync`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchFavorite {
    pub user_id: String,
    /// `local` or `twitch_follow`.
    pub source: String,
    pub notify: bool,
    pub added_at_ms: i64,
    pub user: Option<CoreTwitchUser>,
}

/// A cached search hit.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchSearchHit {
    /// `streamer`, `video`, `category`, `clip` or `live`.
    pub kind: String,
    pub twitch_id: String,
    pub text: String,
}

/// A started VOD for the Continue rows.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchProgress {
    pub video_id: String,
    pub position_ms: i64,
    pub duration_ms: i64,
    pub updated_at_ms: i64,
    /// Cached metadata; `None` after the 24-hour cache dropped it.
    pub video: Option<CoreTwitchVideo>,
    pub user: Option<CoreTwitchUser>,
}

/// The signed-in account.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchAccount {
    pub user_id: String,
    pub login: String,
}

/// A pending Device Code Flow sign-in: show `user_code` and a QR code of
/// `verification_uri`, then call [`CoreTwitch::poll_login`] every
/// `interval_secs`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchDeviceLogin {
    pub user_code: String,
    pub verification_uri: String,
    pub expires_in_secs: i64,
    pub interval_secs: i64,
}

/// How pressing "Clip" ended (TWI-040).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreTwitchClipOutcome {
    /// The clip is made: `clip` is set.
    Ready,
    /// No sign-in (or it expired): sign in, then press again.
    SignInRequired,
    /// The sign-in lacks `clips:edit`: [`CoreTwitch::start_clips_login`],
    /// then press again.
    ScopeRequired,
    /// The channel turned clips off (or limits them to followers or
    /// subscribers): keep the button off with `message`.
    Disabled,
    /// The channel is not live.
    Offline,
    /// Twitch did not finish the clip within 15 seconds.
    NotReady,
    /// Twitch rate limit: retry after `retry_after_secs`.
    RateLimited,
    /// No network or Twitch unreachable.
    Network,
    /// Any other failure (`message` says what).
    Failed,
}

/// A clip made from the app (TWI-040).
#[derive(Debug, Clone, PartialEq)]
pub struct CoreTwitchNewClip {
    pub slug: String,
    /// `clips.twitch.tv` page: "Copy link", "Share".
    pub url: String,
    /// Official clip embed ("Watch" inside the app).
    pub embed_url: String,
    /// Twitch page to trim and title the clip ("Open on Twitch").
    pub edit_url: String,
    pub title: String,
    pub broadcaster_name: String,
    pub thumbnail_url: Option<String>,
    pub duration_secs: f64,
}

/// Answer of [`CoreTwitch::make_clip`]: never an exception for the
/// expected cases, so the player can explain each one.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreTwitchClipResult {
    pub outcome: CoreTwitchClipOutcome,
    pub clip: Option<CoreTwitchNewClip>,
    /// Twitch's explanation (`Disabled`) or the error (no tokens in it).
    pub message: String,
    /// `RateLimited`: seconds until Twitch accepts calls again.
    pub retry_after_secs: i64,
}

impl CoreTwitchClipResult {
    fn failed(outcome: CoreTwitchClipOutcome, message: impl Into<String>) -> Self {
        Self {
            outcome,
            clip: None,
            message: message.into(),
            retry_after_secs: 0,
        }
    }
}

fn clip_result(result: Result<(tw::CreatedClip, tw::Clip), tw::ClipError>) -> CoreTwitchClipResult {
    use CoreTwitchClipOutcome as O;
    match result {
        Ok((created, clip)) => CoreTwitchClipResult {
            outcome: O::Ready,
            message: String::new(),
            retry_after_secs: 0,
            clip: Some(CoreTwitchNewClip {
                url: if clip.url.is_empty() {
                    format!("https://clips.twitch.tv/{}", clip.id)
                } else {
                    clip.url
                },
                embed_url: clip.embed_url,
                edit_url: if created.edit_url.is_empty() {
                    format!("https://clips.twitch.tv/{}/edit", clip.id)
                } else {
                    created.edit_url
                },
                title: clip.title,
                broadcaster_name: clip.broadcaster_name,
                thumbnail_url: non_empty(&clip.thumbnail_url),
                duration_secs: clip.duration,
                slug: clip.id,
            }),
        },
        Err(e) => {
            let message = e.to_string();
            match e {
                tw::ClipError::SignedOut | tw::ClipError::ReauthRequired => {
                    CoreTwitchClipResult::failed(O::SignInRequired, message)
                }
                tw::ClipError::ScopeRequired => {
                    CoreTwitchClipResult::failed(O::ScopeRequired, message)
                }
                tw::ClipError::Disabled { message } => {
                    CoreTwitchClipResult::failed(O::Disabled, message)
                }
                tw::ClipError::Offline => CoreTwitchClipResult::failed(O::Offline, message),
                tw::ClipError::NotReady => CoreTwitchClipResult::failed(O::NotReady, message),
                tw::ClipError::RateLimited { retry_after } => CoreTwitchClipResult {
                    retry_after_secs: signed(retry_after.as_secs().max(1)),
                    ..CoreTwitchClipResult::failed(O::RateLimited, message)
                },
                tw::ClipError::Helix(tw::Error::Transport(_)) => {
                    CoreTwitchClipResult::failed(O::Network, message)
                }
                tw::ClipError::Helix(_) => CoreTwitchClipResult::failed(O::Failed, message),
            }
        }
    }
}

enum Api {
    Signed(tw::AuthorizedHelix),
    /// A client with a fixed token (tests).
    Plain(Arc<tw::HelixClient>),
}

/// The Twitch section of one library database.
#[frb(opaque)]
pub struct CoreTwitch {
    /// Shared with the live monitor's notification gate (TWI-009), which
    /// re-reads the active profile on the monitor thread.
    conn: Arc<Mutex<Connection>>,
    /// The database file; `None` in memory. Kept apart from `conn`, whose
    /// lock may be held through a long write (BUG-735).
    db_path: Option<String>,
    rt: tokio::runtime::Runtime,
    api: Option<Api>,
    pending: Mutex<Option<tw::DeviceAuthorization>>,
    data_dir: Option<PathBuf>,
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

/// Dart has no unsigned 64-bit int: counts and offsets go as `i64`.
fn signed(v: u64) -> i64 {
    i64::try_from(v).unwrap_or(i64::MAX)
}

/// The file behind `conn`; `None` for a database in memory.
fn file_of(conn: &Connection) -> Option<String> {
    conn.path().and_then(non_empty)
}

fn non_empty(s: &str) -> Option<String> {
    (!s.is_empty()).then(|| s.to_owned())
}

/// The runtime of [`CoreTwitch`]. Multi-threaded on purpose (BUG-036):
/// reqwest keeps idle keep-alive connections in its pool, and the task
/// that drives each one lives on the runtime that opened it. On a
/// current-thread runtime that task stops between `block_on` calls, so
/// the signed-in chat, which reuses the same Helix client from its own
/// runtimes (channel emotes, EventSub subscriptions), waited on a pooled
/// connection that nobody drove until the 30 s timeout, on every request.
/// One worker keeps those tasks running.
fn runtime() -> TwitchResult<tokio::runtime::Runtime> {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .thread_name("pa-twitch")
        .enable_all()
        .build()
        .map_err(|e| TwitchApiError::new(TwitchErrorKind::Storage, e.to_string()))
}

fn broadcaster_type(s: &str) -> BroadcasterType {
    match s {
        "partner" => BroadcasterType::Partner,
        "affiliate" => BroadcasterType::Affiliate,
        _ => BroadcasterType::Normal,
    }
}

impl From<pa_model::Streamer> for CoreTwitchUser {
    fn from(s: pa_model::Streamer) -> Self {
        Self {
            broadcaster_type: lt::broadcaster_type_str(s.broadcaster_type).to_owned(),
            user_id: s.user_id,
            login: s.login,
            display_name: s.display_name,
            description: s.description,
            avatar_url: s.avatar_url,
            offline_banner_url: s.offline_banner_url,
            last_live_at_ms: s.last_seen_live_at_ms,
        }
    }
}

fn model_streamer(u: &tw::User, now: i64) -> pa_model::Streamer {
    pa_model::Streamer {
        user_id: u.id.clone(),
        login: u.login.clone(),
        display_name: u.display_name.clone(),
        broadcaster_type: broadcaster_type(&u.broadcaster_type),
        description: non_empty(&u.description),
        avatar_url: non_empty(&u.profile_image_url),
        offline_banner_url: non_empty(&u.offline_image_url),
        last_seen_live_at_ms: None,
        updated_at_ms: now,
    }
}

fn stream_of(s: &tw::Stream) -> CoreTwitchStream {
    CoreTwitchStream {
        stream_id: s.id.clone(),
        user_id: s.user_id.clone(),
        user_login: s.user_login.clone(),
        user_name: s.user_name.clone(),
        game_id: non_empty(&s.game_id),
        game_name: non_empty(&s.game_name),
        title: s.title.clone(),
        viewer_count: signed(s.viewer_count),
        started_at_ms: tw::parse_rfc3339_ms(&s.started_at),
        thumbnail_url: non_empty(&s.thumbnail_url),
        language: non_empty(&s.language),
    }
}

fn category_of(c: &tw::Category) -> CoreTwitchCategory {
    CoreTwitchCategory {
        game_id: c.id.clone(),
        name: c.name.clone(),
        box_art_url: non_empty(&c.box_art_url),
    }
}

/// A cached VOD as Helix describes it, for the chapter resolver: id,
/// owner, kind and length (GQL asks by id and login).
fn cached_vod(
    conn: &Connection,
    video_id: &str,
    login: Option<String>,
) -> TwitchResult<Option<tw::Video>> {
    let Some(v) = lt::video(conn, video_id)? else {
        return Ok(None);
    };
    let user_login = match login.filter(|l| !l.is_empty()) {
        Some(l) => l,
        None => lt::streamer(conn, &v.user_id)?.map_or_else(String::new, |s| s.login),
    };
    Ok(Some(tw::Video {
        id: v.video_id,
        stream_id: v.stream_id,
        user_id: v.user_id,
        user_login,
        user_name: String::new(),
        title: v.title,
        description: String::new(),
        created_at: String::new(),
        published_at: String::new(),
        url: String::new(),
        thumbnail_url: v.thumbnail_url.unwrap_or_default(),
        viewable: String::new(),
        view_count: v.view_count,
        language: String::new(),
        kind: match v.video_type {
            VideoType::Archive => tw::VideoType::Archive,
            VideoType::Highlight => tw::VideoType::Highlight,
            VideoType::Upload => tw::VideoType::Upload,
        },
        duration: format!("{}s", v.duration_ms / 1000),
        muted_segments: Vec::new(),
    }))
}

/// A VOD known only by id (and maybe login): GQL gives the length.
fn link_vod(video_id: &str, user_login: String) -> tw::Video {
    tw::Video {
        id: video_id.to_owned(),
        stream_id: None,
        user_id: String::new(),
        user_login,
        user_name: String::new(),
        title: String::new(),
        description: String::new(),
        created_at: String::new(),
        published_at: String::new(),
        url: String::new(),
        thumbnail_url: String::new(),
        viewable: String::new(),
        view_count: 0,
        language: String::new(),
        kind: tw::VideoType::Archive,
        duration: String::new(),
        muted_segments: Vec::new(),
    }
}

/// Whether the profile in use now (LIB-012: the most recently switched-to
/// one) may get "X is live" notifications: not a kid profile and no
/// parental filter (UI-015 hides Twitch for them).
fn alerts_allowed(conn: &Connection) -> TwitchResult<bool> {
    let p = pa_library::profiles::activate_recent(conn)?;
    Ok(!p.is_kid && !p.is_restricted())
}

impl CoreTwitch {
    /// Opens the Twitch part of the library database at `db_path` (the
    /// same file as `CoreLibrary.open`). With `client_id` and `data_dir`
    /// Helix and sign-in are available and a stored sign-in is restored
    /// (no network); without them only local data is.
    pub fn open(
        db_path: String,
        data_dir: Option<String>,
        client_id: Option<String>,
    ) -> TwitchResult<CoreTwitch> {
        let conn = pa_library::open(&db_path)?;
        let rt = runtime()?;
        let data_dir = data_dir.map(PathBuf::from);
        let api = match (client_id.filter(|c| !c.is_empty()), &data_dir) {
            (Some(id), Some(dir)) => Some(Self::signed_api(&rt, &id, dir)?),
            _ => None,
        };
        Ok(Self {
            db_path: file_of(&conn),
            conn: Arc::new(Mutex::new(conn)),
            rt,
            api,
            pending: Mutex::new(None),
            data_dir,
        })
    }

    fn signed_api(rt: &tokio::runtime::Runtime, client_id: &str, dir: &Path) -> TwitchResult<Api> {
        let id = tw::ClientId::new(client_id)?;
        let opened = crate::shared::secret_store(dir)
            .map_err(|e| TwitchApiError::new(TwitchErrorKind::Storage, e.to_string()))?;
        let auth =
            tw::TwitchAuth::with_default_transport(tw::AuthConfig::new(id.clone()), opened.store)?;
        let helix = tw::HelixClient::with_default_transport(tw::HelixConfig::new(id))?;
        let auth = Arc::new(auth);
        if let Ok(user_id) = std::fs::read_to_string(dir.join(ACCOUNT_FILE)) {
            // A missing or unreadable token only means "signed out".
            let _ = rt.block_on(auth.restore(user_id.trim()));
        }
        Ok(Api::Signed(tw::AuthorizedHelix::new(auth, Arc::new(helix))))
    }

    /// Opens with a Helix client that already has a token (tests).
    #[frb(ignore)]
    pub fn with_helix(
        conn: Connection,
        helix: Option<Arc<tw::HelixClient>>,
    ) -> TwitchResult<CoreTwitch> {
        Ok(Self {
            db_path: file_of(&conn),
            conn: Arc::new(Mutex::new(conn)),
            rt: runtime()?,
            api: helix.map(Api::Plain),
            pending: Mutex::new(None),
            data_dir: None,
        })
    }

    fn db(&self) -> MutexGuard<'_, Connection> {
        self.conn.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// The sign-in of this device and the data dir, for the family sync of
    /// the sign-in (TWI-045, [`super::twitch_auth_sync`]).
    #[frb(ignore)]
    pub(crate) fn auth_parts(&self) -> (Option<Arc<tw::TwitchAuth>>, Option<PathBuf>) {
        let auth = match &self.api {
            Some(Api::Signed(api)) => Some(api.auth().clone()),
            _ => None,
        };
        (auth, self.data_dir.clone())
    }

    fn call<T, F, Fut>(&self, op: F) -> TwitchResult<T>
    where
        F: Fn(Arc<tw::HelixClient>) -> Fut,
        Fut: std::future::Future<Output = tw::Result<T>>,
    {
        match &self.api {
            None => Err(TwitchApiError::new(
                TwitchErrorKind::NotConfigured,
                "no Twitch client id in this build",
            )),
            Some(Api::Plain(helix)) => Ok(self.rt.block_on(op(helix.clone()))?),
            Some(Api::Signed(api)) => {
                if api.auth().account().is_none() {
                    return Err(TwitchApiError::new(
                        TwitchErrorKind::SignedOut,
                        "not signed in to Twitch",
                    ));
                }
                Ok(self.rt.block_on(api.call(op))?)
            }
        }
    }

    // ----- sign-in ---------------------------------------------------------

    /// Background work (the Android live check, BUG-108): when this device
    /// shares the Twitch sign-in with its family, do not spend the shared
    /// refresh token here, where no family hook can hand the new pair to
    /// the other devices; a call that would need a refresh answers
    /// `awaiting_sync`. Returns whether the refresh is held.
    #[frb(sync)]
    pub fn hold_shared_refresh(&self) -> bool {
        let shared = self
            .data_dir
            .as_ref()
            .is_some_and(|d| d.join(FAMILY_FILE).exists());
        if let (true, Some(Api::Signed(api))) = (shared, &self.api) {
            api.auth().hold_refresh_without_sync(true);
            return true;
        }
        false
    }

    /// Whether Helix is configured (a client id): sign-in is possible.
    #[frb(sync)]
    pub fn can_sign_in(&self) -> bool {
        self.api.is_some()
    }

    /// The signed-in account, if any (no network).
    #[frb(sync)]
    pub fn account(&self) -> Option<CoreTwitchAccount> {
        match &self.api {
            Some(Api::Signed(api)) => api.auth().account().map(|a| CoreTwitchAccount {
                user_id: a.user_id,
                login: a.login,
            }),
            _ => None,
        }
    }

    /// Starts a Device Code Flow sign-in.
    pub fn start_login(&self) -> TwitchResult<CoreTwitchDeviceLogin> {
        self.start_login_with(&[])
    }

    /// Starts a sign-in that also asks for `user:write:chat`: the user
    /// turned on sending chat messages (TWI-024).
    pub fn start_chat_login(&self) -> TwitchResult<CoreTwitchDeviceLogin> {
        self.start_login_with(&[tw::SCOPE_WRITE_CHAT])
    }

    /// Starts a sign-in that also asks for `clips:edit`: the first press
    /// of "Clip" (TWI-040). Scopes granted before stay.
    pub fn start_clips_login(&self) -> TwitchResult<CoreTwitchDeviceLogin> {
        self.start_login_with(&[tw::SCOPE_CLIPS_EDIT])
    }

    /// The signed-in account may make clips (`clips:edit` granted). No
    /// network.
    #[frb(sync)]
    pub fn can_make_clips(&self) -> bool {
        match &self.api {
            Some(Api::Signed(api)) => api.can_make_clips(),
            _ => false,
        }
    }

    /// Makes a clip of the live stream of `broadcaster_id` and waits until
    /// Twitch finished it (`POST /clips`, then `GET /clips?id=`, at most
    /// 15 seconds). Without `clips:edit` nothing is sent:
    /// [`CoreTwitchClipOutcome::ScopeRequired`].
    pub fn make_clip(&self, broadcaster_id: String) -> TwitchResult<CoreTwitchClipResult> {
        if broadcaster_id.is_empty() || !broadcaster_id.bytes().all(|b| b.is_ascii_digit()) {
            return Err(TwitchApiError::new(
                TwitchErrorKind::Invalid,
                "not a Twitch user id",
            ));
        }
        match &self.api {
            None => Err(TwitchApiError::new(
                TwitchErrorKind::NotConfigured,
                "no Twitch client id in this build",
            )),
            Some(Api::Plain(helix)) => {
                // Tests: a fixed token, no sign-in to check scopes against.
                let created = self.rt.block_on(helix.create_clip(&broadcaster_id, false));
                let made = match created {
                    Ok(c) => {
                        let found = self.rt.block_on(helix.clip_by_id(&c.id));
                        match found {
                            Ok(Some(clip)) => Ok((c, clip)),
                            Ok(None) => Err(tw::ClipError::NotReady),
                            Err(e) => Err(e.into()),
                        }
                    }
                    Err(e) => Err(e.into()),
                };
                Ok(clip_result(made))
            }
            Some(Api::Signed(api)) => Ok(clip_result(
                self.rt.block_on(api.make_clip(&broadcaster_id, false)),
            )),
        }
    }

    /// The signed-in account may send chat messages (`user:write:chat`
    /// granted). No network.
    #[frb(sync)]
    pub fn can_send_chat(&self) -> bool {
        match &self.api {
            Some(Api::Signed(api)) => api
                .auth()
                .account()
                .is_some_and(|a| a.scopes.iter().any(|s| s == tw::SCOPE_WRITE_CHAT)),
            _ => false,
        }
    }

    /// Helix for the signed-in chat (TWI-024): reading through EventSub,
    /// sending, the channel's emotes. Needs a sign-in with
    /// `user:read:chat`.
    #[frb(ignore)]
    pub(crate) fn chat_access(&self) -> TwitchResult<super::twitch_chat::ChatAccess> {
        let Some(Api::Signed(api)) = &self.api else {
            return Err(TwitchApiError::new(
                TwitchErrorKind::NotConfigured,
                "no Twitch client id in this build",
            ));
        };
        let Some(account) = api.auth().account() else {
            return Err(TwitchApiError::new(
                TwitchErrorKind::SignedOut,
                "not signed in to Twitch",
            ));
        };
        if !account.scopes.iter().any(|s| s == tw::SCOPE_READ_CHAT) {
            return Err(TwitchApiError::new(
                TwitchErrorKind::ReauthRequired,
                "the sign-in does not allow reading chat",
            ));
        }
        let api = Arc::new(api.clone());
        Ok(super::twitch_chat::ChatAccess {
            chat: api.clone(),
            emotes: api,
            can_send: account.scopes.iter().any(|s| s == tw::SCOPE_WRITE_CHAT),
            user_id: account.user_id,
            login: account.login,
        })
    }

    fn start_login_with(&self, extra: &[&str]) -> TwitchResult<CoreTwitchDeviceLogin> {
        let Some(Api::Signed(api)) = &self.api else {
            return Err(TwitchApiError::new(
                TwitchErrorKind::NotConfigured,
                "no Twitch client id in this build",
            ));
        };
        // A repeated sign-in for one more scope keeps the ones granted
        // before (chat sending, clips): the new token replaces the old.
        let mut scopes: Vec<String> = api.auth().account().map(|a| a.scopes).unwrap_or_default();
        for s in extra {
            if !scopes.iter().any(|have| have == s) {
                scopes.push((*s).to_owned());
            }
        }
        let scopes: Vec<&str> = scopes.iter().map(String::as_str).collect();
        let device = self
            .rt
            .block_on(api.auth().start_device_login_with(&scopes))?;
        let expires_in_secs = device
            .expires_at
            .duration_since(SystemTime::now())
            .unwrap_or(Duration::ZERO)
            .as_secs();
        let out = CoreTwitchDeviceLogin {
            user_code: device.user_code.clone(),
            verification_uri: device.verification_uri.clone(),
            expires_in_secs: signed(expires_in_secs),
            interval_secs: signed(device.interval.as_secs().max(1)),
        };
        *self.pending.lock().unwrap_or_else(|e| e.into_inner()) = Some(device);
        Ok(out)
    }

    /// Polls the pending sign-in once: the account once the user
    /// confirmed, `None` while waiting.
    pub fn poll_login(&self) -> TwitchResult<Option<CoreTwitchAccount>> {
        let Some(Api::Signed(api)) = &self.api else {
            return Err(TwitchApiError::new(
                TwitchErrorKind::NotConfigured,
                "no client id",
            ));
        };
        let mut pending = self.pending.lock().unwrap_or_else(|e| e.into_inner());
        let Some(device) = pending.as_mut() else {
            return Err(TwitchApiError::new(
                TwitchErrorKind::LoginExpired,
                "no sign-in started",
            ));
        };
        let result = self.rt.block_on(api.auth().poll_device_login(device));
        match result {
            Ok(None) => Ok(None),
            Ok(Some(account)) => {
                *pending = None;
                if let Some(dir) = &self.data_dir {
                    let _ = std::fs::write(dir.join(ACCOUNT_FILE), &account.user_id);
                }
                Ok(Some(CoreTwitchAccount {
                    user_id: account.user_id,
                    login: account.login,
                }))
            }
            Err(e) => {
                *pending = None;
                Err(e.into())
            }
        }
    }

    /// Signs out (revokes the token) and forgets the account.
    pub fn sign_out(&self) -> TwitchResult<()> {
        if let Some(Api::Signed(api)) = &self.api {
            let result = self.rt.block_on(api.sign_out());
            if let Some(dir) = &self.data_dir {
                let _ = std::fs::remove_file(dir.join(ACCOUNT_FILE));
            }
            result?;
        }
        Ok(())
    }

    // ----- Helix (written into the library cache) ---------------------------

    /// Profiles by ids and logins (resolves favourites added by name).
    pub fn users(
        &self,
        ids: Vec<String>,
        logins: Vec<String>,
    ) -> TwitchResult<Vec<CoreTwitchUser>> {
        let users = self.call(|h| {
            let (ids, logins) = (ids.clone(), logins.clone());
            async move {
                let ids: Vec<&str> = ids.iter().map(String::as_str).collect();
                let logins: Vec<&str> = logins.iter().map(String::as_str).collect();
                h.get_users(&ids, &logins).await
            }
        })?;
        let now = now_ms();
        let conn = self.db();
        let mut out = Vec::new();
        for u in &users {
            let model = model_streamer(u, now);
            // Keep the "last live" time the cache already has.
            let _ = lt::upsert_streamer(&conn, &model, now);
            let cached = lt::streamer(&conn, &u.id).ok().flatten();
            out.push(cached.unwrap_or(model).into());
        }
        Ok(out)
    }

    /// Live streams of these channels (≤ 100 per call).
    pub fn live_streams(&self, user_ids: Vec<String>) -> TwitchResult<Vec<CoreTwitchStream>> {
        if user_ids.is_empty() {
            return Ok(Vec::new());
        }
        let mut out = Vec::new();
        for chunk in user_ids.chunks(100) {
            let q = tw::StreamsQuery {
                user_ids: chunk.to_vec(),
                first: Some(100),
                ..tw::StreamsQuery::default()
            };
            let page = self.call(|h| {
                let q = q.clone();
                async move { h.get_streams(&q).await }
            })?;
            out.extend(page.items.iter().map(stream_of));
        }
        let now = now_ms();
        let conn = self.db();
        for s in &out {
            if let Some(started) = s.started_at_ms {
                let _ = lt::upsert_live_session(
                    &conn,
                    &lt::LiveSession {
                        stream_id: s.stream_id.clone(),
                        user_id: s.user_id.clone(),
                        started_at_ms: started,
                        ended_at_ms: None,
                        title_last: Some(s.title.clone()),
                        peak_viewers: u64::try_from(s.viewer_count).ok(),
                        video_id: None,
                    },
                    now,
                );
                let _ = conn.execute(
                    "UPDATE twitch_streamers SET last_seen_live_at_ms = ?2 WHERE user_id = ?1",
                    pa_library::rusqlite::params![s.user_id, now],
                );
            }
        }
        Ok(out)
    }

    /// Channels the signed-in user follows, with profiles.
    pub fn followed(&self) -> TwitchResult<Vec<CoreTwitchUser>> {
        let Some(account) = self.account() else {
            return Err(TwitchApiError::new(
                TwitchErrorKind::SignedOut,
                "not signed in",
            ));
        };
        let followed = self.call(|h| {
            let user_id = account.user_id.clone();
            async move { h.followed_overview(&user_id, 500).await }
        })?;
        let now = now_ms();
        let conn = self.db();
        let mut out = Vec::new();
        for f in followed {
            let Some(user) = f.user else { continue };
            let model = model_streamer(&user, now);
            let _ = lt::upsert_streamer(&conn, &model, now);
            out.push(model.into());
        }
        Ok(out)
    }

    /// VODs of a channel from Helix (`archive`, `highlight` or `upload`;
    /// empty = all), stored in the cache and returned with progress,
    /// expiry and saved files.
    pub fn channel_videos(
        &self,
        user_id: String,
        video_type: String,
        limit: u32,
    ) -> TwitchResult<Vec<CoreTwitchVideo>> {
        self.channel_videos_sorted(user_id, video_type, String::new(), limit)
    }

    /// [`Self::channel_videos`] in the order of the channel page's
    /// «Новые / Популярные» (TWI-036): `sort` is `time` (default) or
    /// `views`; the answer keeps Helix's order.
    pub fn channel_videos_sorted(
        &self,
        user_id: String,
        video_type: String,
        sort: String,
        limit: u32,
    ) -> TwitchResult<Vec<CoreTwitchVideo>> {
        let sort = match sort.as_str() {
            "views" => Some("views".to_owned()),
            _ => None,
        };
        let kind = match video_type.as_str() {
            "archive" => Some(tw::VideoType::Archive),
            "highlight" => Some(tw::VideoType::Highlight),
            "upload" => Some(tw::VideoType::Upload),
            _ => None,
        };
        let q = tw::VideosQuery {
            video_type: kind,
            sort,
            first: Some(limit.clamp(1, 100)),
            ..tw::VideosQuery::by_user(user_id.clone())
        };
        let page = self.call(|h| {
            let q = q.clone();
            async move { h.get_videos(&q).await }
        })?;
        let now = now_ms();
        let conn = self.db();
        let mut ids = Vec::new();
        for v in &page.items {
            if chapter_store::store_video(&conn, v, now)? {
                ids.push(v.id.clone());
            }
        }
        let names: std::collections::HashMap<&str, (&str, &str)> = page
            .items
            .iter()
            .map(|v| (v.id.as_str(), (v.user_login.as_str(), v.user_name.as_str())))
            .collect();
        let mut all: Vec<_> =
            lt::channel_videos(&conn, PROFILE, &user_id, &lt::VideoQuery::default())?
                .into_iter()
                .filter(|e| ids.contains(&e.video.video_id))
                .collect();
        // Helix's order (newest or most viewed first), not the cache's.
        all.sort_by_key(|e| ids.iter().position(|i| *i == e.video.video_id));
        Ok(all
            .into_iter()
            .map(|e| {
                let (login, name) = names
                    .get(e.video.video_id.as_str())
                    .copied()
                    .unwrap_or(("", ""));
                video_of(e, login, name)
            })
            .collect())
    }

    /// Clips of a channel, most viewed first.
    pub fn clips(&self, user_id: String, limit: u32) -> TwitchResult<Vec<CoreTwitchClip>> {
        self.clips_since(user_id, limit, None)
    }

    /// Clips of a channel made since `started_at_ms` (the channel page's
    /// «24 часа / 7 дней / 30 дней», TWI-036; `None`: all time), most
    /// viewed first. Helix ends a range without `ended_at` a week after
    /// its start, so the range ends now.
    pub fn clips_since(
        &self,
        user_id: String,
        limit: u32,
        started_at_ms: Option<i64>,
    ) -> TwitchResult<Vec<CoreTwitchClip>> {
        let q = tw::ClipsQuery {
            broadcaster_id: Some(user_id),
            started_at: started_at_ms.map(tw::format_rfc3339_ms),
            ended_at: started_at_ms.map(|_| tw::format_rfc3339_ms(now_ms())),
            first: Some(limit.clamp(1, 100)),
            ..tw::ClipsQuery::default()
        };
        let page = self.call(|h| {
            let q = q.clone();
            async move { h.get_clips(&q).await }
        })?;
        Ok(page
            .items
            .into_iter()
            .map(|c| CoreTwitchClip {
                created_at_ms: tw::parse_rfc3339_ms(&c.created_at),
                creator_name: non_empty(&c.creator_name),
                thumbnail_url: non_empty(&c.thumbnail_url),
                game_id: non_empty(&c.game_id),
                slug: c.id,
                title: c.title,
                view_count: signed(c.view_count),
                duration_secs: c.duration,
            })
            .collect())
    }

    /// How many accounts follow the channel («О канале», TWI-036): any
    /// viewer's sign-in gets the total of `channels/followers`. `None`
    /// when Twitch did not say.
    pub fn channel_followers(&self, user_id: String) -> TwitchResult<Option<i64>> {
        let total = self.call(|h| {
            let id = user_id.clone();
            async move { h.get_channel_followers_total(&id).await }
        })?;
        Ok(total.map(signed))
    }

    /// Upcoming broadcasts of a channel (empty without a schedule).
    pub fn schedule(&self, user_id: String) -> TwitchResult<Vec<CoreTwitchScheduleSegment>> {
        let page = self.call(|h| {
            let id = user_id.clone();
            async move { h.get_schedule(&id, Some(25), None).await }
        })?;
        let Some(page) = page else {
            return Ok(Vec::new());
        };
        Ok(page
            .schedule
            .segments
            .into_iter()
            .filter_map(|s| {
                Some(CoreTwitchScheduleSegment {
                    start_ms: tw::parse_rfc3339_ms(&s.start_time)?,
                    end_ms: s.end_time.as_deref().and_then(tw::parse_rfc3339_ms),
                    canceled: s.canceled_until.is_some(),
                    recurring: s.is_recurring,
                    category_id: s.category.as_ref().map(|c| c.id.clone()),
                    category_name: s.category.map(|c| c.name),
                    id: s.id,
                    title: s.title,
                })
            })
            .collect())
    }

    /// Channel search on Twitch.
    pub fn search_channels(&self, query: String, limit: u32) -> TwitchResult<Vec<CoreTwitchUser>> {
        let q = tw::SearchChannelsQuery {
            query,
            live_only: false,
            first: Some(limit.clamp(1, 100)),
            after: None,
        };
        let page = self.call(|h| {
            let q = q.clone();
            async move { h.search_channels(&q).await }
        })?;
        // Search results carry no avatar: fetch the profiles (cached 24 h).
        let ids: Vec<String> = page.items.iter().map(|c| c.id.clone()).collect();
        let mut users = self.users(ids.clone(), Vec::new())?;
        users.sort_by_key(|u| ids.iter().position(|i| *i == u.user_id));
        Ok(users)
    }

    /// Category search on Twitch.
    pub fn search_categories(
        &self,
        query: String,
        limit: u32,
    ) -> TwitchResult<Vec<CoreTwitchCategory>> {
        let page = self.call(|h| {
            let q = query.clone();
            async move {
                h.search_categories(&q, Some(limit.clamp(1, 100)), None)
                    .await
            }
        })?;
        self.remember_categories(&page.items);
        Ok(page.items.iter().map(category_of).collect())
    }

    /// The most watched categories now (`GET /games/top`, TWI-034), one
    /// page; pass the previous page's `cursor` as `after` for the next.
    pub fn top_categories(
        &self,
        limit: u32,
        after: Option<String>,
    ) -> TwitchResult<CoreTwitchCategoryPage> {
        let page = self.call(|h| {
            let after = after.clone().filter(|a| !a.is_empty()).map(tw::Cursor);
            async move {
                h.get_top_categories(Some(limit.clamp(1, 100)), after.as_ref())
                    .await
            }
        })?;
        self.remember_categories(&page.items);
        Ok(CoreTwitchCategoryPage {
            items: page.items.iter().map(category_of).collect(),
            cursor: page.next.map(|c| c.0),
        })
    }

    /// Live streams of a category (`GET /streams?game_id=`, TWI-034), most
    /// viewers first, one page. `language` is an ISO 639-1 code of the
    /// broadcast language (`None` or empty: every language).
    pub fn category_streams(
        &self,
        game_id: String,
        language: Option<String>,
        limit: u32,
        after: Option<String>,
    ) -> TwitchResult<CoreTwitchStreamPage> {
        if game_id.trim().is_empty() {
            return Err(TwitchApiError::new(
                TwitchErrorKind::Invalid,
                "empty category id",
            ));
        }
        let q = tw::StreamsQuery {
            game_ids: vec![game_id],
            languages: language.filter(|l| !l.is_empty()).into_iter().collect(),
            first: Some(limit.clamp(1, 100)),
            after: after.filter(|a| !a.is_empty()).map(tw::Cursor),
            ..tw::StreamsQuery::default()
        };
        let page = self.call(|h| {
            let q = q.clone();
            async move { h.get_streams(&q).await }
        })?;
        let mut items: Vec<CoreTwitchStream> = page.items.iter().map(stream_of).collect();
        // Helix sorts by viewers already; keep it so within the page even
        // when counts moved while it was built.
        items.sort_by_key(|s| std::cmp::Reverse(s.viewer_count));
        Ok(CoreTwitchStreamPage {
            items,
            cursor: page.next.map(|c| c.0),
        })
    }

    fn remember_categories(&self, categories: &[tw::Category]) {
        let now = now_ms();
        let conn = self.db();
        for c in categories {
            let _ = lt::upsert_category(
                &conn,
                &lt::Category {
                    game_id: c.id.clone(),
                    name: c.name.clone(),
                    box_art_url: non_empty(&c.box_art_url),
                    igdb_id: c.igdb_id.clone(),
                },
                now,
            );
        }
    }

    // ----- local (no network) --------------------------------------------------

    /// A cached channel. Not `sync`: a batch of writes may hold the
    /// database (BUG-735).
    pub fn cached_user(&self, user_id: String) -> TwitchResult<Option<CoreTwitchUser>> {
        Ok(lt::streamer(&self.db(), &user_id)?.map(Into::into))
    }

    /// Favourites stored in the library (synced between devices).
    pub fn favorites(&self) -> TwitchResult<Vec<CoreTwitchFavorite>> {
        Ok(lt::favorites(&self.db(), PROFILE)?
            .into_iter()
            .map(|f| CoreTwitchFavorite {
                user_id: f.user_id,
                source: f.source.as_str().to_owned(),
                notify: f.notify,
                added_at_ms: f.added_at_ms,
                user: f.streamer.map(Into::into),
            })
            .collect())
    }

    /// Adds or removes a library favourite (a resolved channel). With
    /// `user` its profile is cached first, so the favourite keeps a name
    /// and avatar after the 24-hour cache expires.
    pub fn set_favorite(
        &self,
        user_id: String,
        favorite: bool,
        user: Option<CoreTwitchUser>,
    ) -> TwitchResult<bool> {
        let now = now_ms();
        let mut conn = self.db();
        if let Some(u) = user.filter(|u| u.user_id == user_id) {
            lt::upsert_streamer(
                &conn,
                &pa_model::Streamer {
                    user_id: u.user_id,
                    login: u.login,
                    display_name: u.display_name,
                    broadcaster_type: broadcaster_type(&u.broadcaster_type),
                    description: u.description,
                    avatar_url: u.avatar_url,
                    offline_banner_url: u.offline_banner_url,
                    last_seen_live_at_ms: u.last_live_at_ms,
                    updated_at_ms: now,
                },
                now,
            )?;
        }
        let mut sink = LocalOnly::new("local");
        Ok(lt::set_favorite(
            &mut conn,
            &mut sink,
            PROFILE,
            &user_id,
            lt::FavoriteSource::Local,
            favorite,
            now,
        )?)
    }

    /// Cached VODs of a channel (newest first) with progress and expiry.
    pub fn cached_videos(&self, user_id: String, limit: u32) -> TwitchResult<Vec<CoreTwitchVideo>> {
        let q = lt::VideoQuery {
            limit: limit as usize,
            ..lt::VideoQuery::default()
        };
        let conn = self.db();
        let login = lt::streamer(&conn, &user_id)?;
        let (login, name) = login.map_or((String::new(), String::new()), |s| {
            (s.login, s.display_name)
        });
        Ok(lt::channel_videos(&conn, PROFILE, &user_id, &q)?
            .into_iter()
            .map(|e| video_of(e, &login, &name))
            .collect())
    }

    /// Cached VODs of every channel with a chapter in `game_id` (TWI-008).
    pub fn category_videos(
        &self,
        game_id: String,
        limit: u32,
    ) -> TwitchResult<Vec<CoreTwitchVideo>> {
        let q = lt::VideoQuery {
            limit: limit as usize,
            ..lt::VideoQuery::default()
        };
        let conn = self.db();
        let entries = lt::category_videos(&conn, PROFILE, &game_id, &q)?;
        Ok(entries
            .into_iter()
            .map(|e| {
                let s = lt::streamer(&conn, &e.video.user_id).ok().flatten();
                let (login, name) = s.map_or((String::new(), String::new()), |s| {
                    (s.login, s.display_name)
                });
                video_of(e, &login, &name)
            })
            .collect())
    }

    /// Stored chapters of a VOD with category names and box art.
    pub fn chapters(&self, video_id: String) -> TwitchResult<Vec<CoreTwitchChapter>> {
        let conn = self.db();
        let segments = lt::segments(&conn, &lt::SegmentOwner::Video(video_id))?;
        let mut out = Vec::new();
        for s in segments {
            let cat = lt::category(&conn, &s.game_id)?;
            out.push(CoreTwitchChapter {
                approximate: s.source == tw::chapters::ChapterSource::Fallback.as_str(),
                game_name: cat.as_ref().map(|c| c.name.clone()),
                box_art_url: cat.and_then(|c| c.box_art_url),
                game_id: s.game_id,
                start_ms: signed(s.start_ms),
                end_ms: s.end_ms.map(signed),
            });
        }
        Ok(out)
    }

    /// Chapters of a VOD the player opens (TWI-042). In a full build whose
    /// signed remote config turns `twitch.chapters_gql` on, a VOD without
    /// chapters (or with only the "≈" fallback) first gets its chapters
    /// from GQL `moments`, which are stored; then the stored chapters are
    /// returned as [`Self::chapters`]. No Twitch sign-in needed; a GQL
    /// failure only means no new chapters. A VOD the cache does not know
    /// (opened by a link) gets its GQL chapters without storing them.
    /// `login`: the channel, when the caller knows it.
    pub fn vod_chapters(
        &self,
        video_id: String,
        login: Option<String>,
        config: &CoreRemoteConfig,
    ) -> TwitchResult<Vec<CoreTwitchChapter>> {
        #[cfg(pa_twitch_native)]
        {
            let (cfg, ctx) = config.config_and_context();
            let gql = tw::chapters::ChaptersGql::resolve(&cfg, &ctx);
            if gql.is_on() {
                let transport = tw::ReqwestTransport::new(Duration::from_secs(15))
                    .map_err(|e| TwitchApiError::new(TwitchErrorKind::Network, e.to_string()))?;
                let resolver = tw::chapters::ChapterResolver::new(gql, Arc::new(transport));
                if let Some(unstored) = self.store_gql_chapters(&video_id, login, &resolver)? {
                    return Ok(unstored);
                }
            }
        }
        #[cfg(not(pa_twitch_native))]
        let _ = (login, config);
        self.chapters(video_id)
    }

    /// Asks `resolver` for the chapters of a VOD. A cached VOD gets them
    /// stored (`None`: read the stored ones); a VOD the cache does not know
    /// (opened by a link without a Twitch sign-in) cannot be stored, so its
    /// chapters are returned as they are.
    #[cfg_attr(not(pa_twitch_native), allow(dead_code))]
    fn store_gql_chapters(
        &self,
        video_id: &str,
        login: Option<String>,
        resolver: &tw::chapters::ChapterResolver,
    ) -> TwitchResult<Option<Vec<CoreTwitchChapter>>> {
        let (video, stored, cached) = {
            let conn = self.db();
            let stored = chapter_store::stored_source(&conn, video_id)?;
            if stored.is_some_and(|s| !s.is_approximate()) {
                return Ok(None);
            }
            match cached_vod(&conn, video_id, login.clone())? {
                Some(video) => (video, stored, true),
                None => (link_vod(video_id, login.unwrap_or_default()), None, false),
            }
        };
        let now = now_ms();
        let resolved = self.rt.block_on(resolver.resolve_without_helix(
            tw::chapters::VodChaptersRequest {
                video: &video,
                timeline: None,
                stored,
                now_ms: now,
            },
        ));
        if let Some(code) = resolved.gql_failure {
            eprintln!("pa-twitch: GQL chapters of {video_id}: {code}");
        }
        let Some(chapters) = &resolved.chapters else {
            return Ok(None);
        };
        if !cached {
            return Ok(Some(
                chapters
                    .iter()
                    .map(|c| CoreTwitchChapter {
                        game_id: c.game.id.clone(),
                        game_name: non_empty(&c.game.name),
                        box_art_url: c.game.box_art_url.clone(),
                        start_ms: signed(c.start_ms),
                        end_ms: c.end_ms.map(signed),
                        approximate: c.source.is_approximate(),
                    })
                    .collect(),
            ));
        }
        chapter_store::store_chapters(
            &mut self.db(),
            &lt::SegmentOwner::Video(video_id.to_owned()),
            chapters,
            now,
        )?;
        Ok(None)
    }

    /// Full-text search of the cache: streamers, VODs, categories.
    pub fn search_cached(
        &self,
        query: String,
        limit: u32,
    ) -> TwitchResult<Vec<CoreTwitchSearchHit>> {
        Ok(lt::search(&self.db(), &query, limit as usize)?
            .into_iter()
            .map(|h| CoreTwitchSearchHit {
                kind: match h.kind {
                    lt::SearchKind::Streamer => "streamer",
                    lt::SearchKind::Video => "video",
                    lt::SearchKind::Category => "category",
                    lt::SearchKind::Clip => "clip",
                    lt::SearchKind::LiveSession => "live",
                }
                .to_owned(),
                twitch_id: h.twitch_id,
                text: h.text,
            })
            .collect())
    }

    /// Started VODs, latest first: the Twitch part of "Continue watching".
    pub fn continue_vods(&self, limit: u32) -> TwitchResult<Vec<CoreTwitchProgress>> {
        let conn = self.db();
        let entries = progress::continue_watching(
            &conn,
            &Thresholds::default(),
            PROFILE,
            &ContinueQuery {
                kinds: vec![MediaKind::TwitchVod],
                up_next: false,
                limit: limit as usize,
            },
        )?;
        let mut out = Vec::new();
        for e in entries {
            let MediaKey::TwitchVod { video_id } = &e.item.media_key else {
                continue;
            };
            let cached = lt::video(&conn, video_id)?;
            let user = match &cached {
                Some(v) => lt::streamer(&conn, &v.user_id)?,
                None => None,
            };
            let video = cached.map(|v| {
                let bt = user
                    .as_ref()
                    .map_or(BroadcasterType::Normal, |s| s.broadcaster_type);
                let (login, name) = user.as_ref().map_or((String::new(), String::new()), |s| {
                    (s.login.clone(), s.display_name.clone())
                });
                video_of(
                    lt::VideoEntry {
                        expires_at_ms: lt::vod_expires_at_ms(v.video_type, bt, v.published_at_ms),
                        progress: Some(e.item.clone()),
                        saved_files: 0,
                        video: v,
                    },
                    &login,
                    &name,
                )
            });
            out.push(CoreTwitchProgress {
                video_id: video_id.clone(),
                position_ms: signed(e.item.position_ms),
                duration_ms: signed(e.item.duration_ms.unwrap_or(0)),
                updated_at_ms: e.item.updated_at_ms,
                video,
                user: user.map(Into::into),
            });
        }
        Ok(out)
    }

    // ----- "X is live" (TWI-009) ----------------------------------------------

    /// Turns "X is live" notifications of a library favourite of the
    /// active profile on or off (local to this device). False if it is not
    /// a favourite.
    pub fn set_favorite_notify(&self, user_id: String, notify: bool) -> TwitchResult<bool> {
        let profile = self.live_profile()?;
        Ok(lt::set_notify(&self.db(), profile.id, &user_id, notify)?)
    }

    /// The profile in use now (LIB-012): the most recently switched-to one,
    /// re-read on every call because profiles are switched on another
    /// connection.
    fn live_profile(&self) -> TwitchResult<pa_library::profiles::Profile> {
        Ok(pa_library::profiles::activate_recent(&self.db())?)
    }

    /// Whether the active profile may get "X is live" notifications: not a
    /// kid profile and no parental filter (UI-015 hides Twitch for them).
    pub fn live_notifications_allowed(&self) -> TwitchResult<bool> {
        alerts_allowed(&self.db())
    }

    /// Helix for the live monitor; needs a sign-in.
    fn live_api(&self) -> TwitchResult<Arc<dyn pa_twitch_live::LiveApi>> {
        match &self.api {
            None => Err(TwitchApiError::new(
                TwitchErrorKind::NotConfigured,
                "no Twitch client id in this build",
            )),
            Some(Api::Plain(helix)) => Ok(helix.clone()),
            Some(Api::Signed(api)) => {
                if api.auth().account().is_none() {
                    return Err(TwitchApiError::new(
                        TwitchErrorKind::SignedOut,
                        "not signed in to Twitch",
                    ));
                }
                Ok(Arc::new(api.clone()))
            }
        }
    }

    /// Helix and the database file for the VOD downloader (TWI-017, full
    /// builds); needs a sign-in.
    #[cfg(all(pa_twitch_archive, pa_twitch_native))]
    pub(crate) fn archive_access(&self) -> TwitchResult<(pa_twitch_archive::HelixAccess, String)> {
        use pa_twitch_archive::HelixAccess;
        let helix = match &self.api {
            None => {
                return Err(TwitchApiError::new(
                    TwitchErrorKind::NotConfigured,
                    "no Twitch client id in this build",
                ));
            }
            Some(Api::Plain(helix)) => HelixAccess::Client(helix.clone()),
            Some(Api::Signed(api)) => {
                if api.auth().account().is_none() {
                    return Err(TwitchApiError::new(
                        TwitchErrorKind::SignedOut,
                        "not signed in to Twitch",
                    ));
                }
                HelixAccess::Authorized(Arc::new(api.clone()))
            }
        };
        let db = self.db_path().ok_or_else(|| {
            TwitchApiError::new(TwitchErrorKind::Storage, "the library is not a file")
        })?;
        Ok((helix, db))
    }

    fn db_path(&self) -> Option<String> {
        self.db_path.clone()
    }

    /// The live monitor of the running app (EventSub + polling, TWI-009);
    /// start it with `events`. Needs a sign-in.
    ///
    /// It has two consumers (ADR-0071). The record rules (TWI-019,
    /// `CoreTwitchDownloads::follow_live`) belong to the household and see
    /// every event whatever profile is active. The "X is live" alerts
    /// streamed to Dart are dropped while a restricted (kid) profile is
    /// active; that is re-read for every alert, so a profile switch needs
    /// no restart of the monitor.
    #[frb(sync)]
    pub fn live_monitor(&self) -> TwitchResult<super::twitch_live::CoreTwitchLive> {
        Ok(
            super::twitch_live::CoreTwitchLive::with(super::twitch_live::Backend::Twitch {
                api: self.live_api()?,
                db_path: self.db_path(),
            })
            .with_alert_gate(self.alert_gate()),
        )
    }

    /// The notification gate of [`live_monitor`](Self::live_monitor): the
    /// profile in use when the alert comes.
    pub(crate) fn alert_gate(&self) -> super::twitch_live::AlertGate {
        let conn = Arc::clone(&self.conn);
        Arc::new(move || {
            // An unreadable profile shows nothing (the safe side).
            alerts_allowed(&conn.lock().unwrap_or_else(|e| e.into_inner())).unwrap_or(false)
        })
    }

    /// One background check (Android WorkManager): polls `channels` once,
    /// stores the timelines and returns the notifications to show.
    /// `max_age_secs` should cover the time since the previous check.
    pub fn check_live_once(
        &self,
        channels: Vec<super::twitch_live::CoreLiveChannel>,
        max_age_secs: u32,
    ) -> TwitchResult<Vec<super::twitch_live::CoreLiveAlert>> {
        // A kid profile active when the job wakes up: nothing to show.
        if !self.live_notifications_allowed()? {
            return Ok(Vec::new());
        }
        let api = self.live_api()?;
        let db_path = self.db_path();
        super::twitch_live::check_once_blocking(&*api, db_path.as_deref(), channels, max_age_secs)
            .map_err(|e| {
                let kind = match e.code.as_str() {
                    "signed_out" => TwitchErrorKind::SignedOut,
                    "network" => TwitchErrorKind::Network,
                    "io" => TwitchErrorKind::Storage,
                    _ => TwitchErrorKind::Twitch,
                };
                TwitchApiError::new(kind, e.message)
            })
    }

    /// Drops Twitch metadata older than 24 hours (Developer Agreement);
    /// favourites, saved files and progress stay.
    pub fn purge_expired(&self) -> TwitchResult<()> {
        lt::purge_expired(&self.db(), now_ms())?;
        Ok(())
    }
}

fn video_of(e: lt::VideoEntry, login: &str, name: &str) -> CoreTwitchVideo {
    let v = e.video;
    CoreTwitchVideo {
        video_type: match v.video_type {
            VideoType::Archive => "archive",
            VideoType::Highlight => "highlight",
            VideoType::Upload => "upload",
        }
        .to_owned(),
        position_ms: e.progress.as_ref().map(|p| signed(p.position_ms)),
        progress_updated_at_ms: e.progress.as_ref().map(|p| p.updated_at_ms),
        watched: e.progress.as_ref().is_some_and(|p| p.watched),
        expires_at_ms: e.expires_at_ms,
        saved_files: signed(e.saved_files),
        user_login: login.to_owned(),
        user_name: name.to_owned(),
        video_id: v.video_id,
        user_id: v.user_id,
        title: v.title,
        published_at_ms: v.published_at_ms,
        duration_ms: signed(v.duration_ms),
        view_count: signed(v.view_count),
        thumbnail_url: v.thumbnail_url,
        is_sub_only: v.is_sub_only,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pa_twitch::testing::FixtureTransport;

    #[test]
    fn awaiting_the_family_is_not_a_network_error() {
        // BUG-108: the app must not say «no connection» while another
        // device's renewed sign-in is on its way.
        let e: TwitchApiError = tw::AuthError::AwaitingSync.into();
        assert_eq!(e.kind, TwitchErrorKind::AwaitingSync);
        assert_eq!(e.code, "awaiting_sync");
        let sync: super::super::twitch_auth_sync::TwitchAuthSyncError =
            tw::AuthError::AwaitingSync.into();
        assert_eq!(sync.code, "awaiting_sync");
        let net: TwitchApiError = tw::AuthError::Transport("down".into()).into();
        assert_eq!(net.code, "network");
        let gone: TwitchApiError = tw::AuthError::ReauthRequired.into();
        assert_eq!(gone.code, "reauth_required");
    }

    #[test]
    fn background_holds_the_shared_refresh_only_with_a_family() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("core.db");
        let open = || {
            CoreTwitch::open(
                db.to_string_lossy().into_owned(),
                Some(dir.path().to_string_lossy().into_owned()),
                Some("testclientid0000000000000000000".to_owned()),
            )
            .unwrap()
        };
        assert!(!open().hold_shared_refresh(), "no family: refresh as usual");
        std::fs::write(dir.path().join(FAMILY_FILE), b"1").unwrap();
        assert!(open().hold_shared_refresh());
    }

    // Made-up channels; no real Twitch data.
    const USERS: &str = r#"{"status":200,"body":{"data":[{"id":"7001","login":"pixelheron","display_name":"PixelHeron",
        "type":"","broadcaster_type":"affiliate","description":"Cozy games",
        "profile_image_url":"https://img.test/heron.png","offline_image_url":"",
        "view_count":0,"created_at":"2020-01-01T00:00:00Z"}]}}"#;
    const VIDEOS: &str = r#"{"status":200,"body":{"data":[{"id":"9001","stream_id":"5001","user_id":"7001",
        "user_login":"pixelheron","user_name":"PixelHeron","title":"Night run",
        "description":"","created_at":"2026-11-12T18:00:00Z","published_at":"2026-11-12T18:00:00Z",
        "url":"https://www.twitch.tv/videos/9001","thumbnail_url":"https://img.test/%{width}x%{height}.jpg",
        "viewable":"public","view_count":42,"language":"en","type":"archive","duration":"1h2m3s",
        "muted_segments":null}],"pagination":{}}}"#;

    fn core(transport: Arc<FixtureTransport>) -> CoreTwitch {
        let conn = pa_library::open_in_memory().unwrap();
        let mut config =
            tw::HelixConfig::new(tw::ClientId::new("testclientid0000000000000000000").unwrap());
        config.base_url = "https://helix.test/helix".to_owned();
        let helix = tw::HelixClient::new(config, transport);
        helix.set_access_token(tw::AccessToken::new("not-a-real-token"));
        CoreTwitch::with_helix(conn, Some(Arc::new(helix))).unwrap()
    }

    /// Keep-alive HTTP server on loopback: answers every request on the
    /// same connection with an empty Helix list.
    fn keep_alive_server() -> String {
        use std::io::{BufRead, BufReader, Write};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(stream) = stream else { return };
                std::thread::spawn(move || {
                    let mut reader = BufReader::new(stream.try_clone().unwrap());
                    let mut out = stream;
                    loop {
                        let mut line = String::new();
                        loop {
                            line.clear();
                            if reader.read_line(&mut line).unwrap_or(0) == 0 {
                                return;
                            }
                            if line == "\r\n" {
                                break;
                            }
                        }
                        let body = r#"{"data":[]}"#;
                        let answer = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
                            body.len()
                        );
                        if out.write_all(answer.as_bytes()).is_err() {
                            return;
                        }
                    }
                });
            }
        });
        format!("http://{addr}/helix")
    }

    /// BUG-036: the signed-in chat calls Helix from its own runtimes
    /// through the client `CoreTwitch` already used. The pooled
    /// keep-alive connection must stay usable there; on the old
    /// current-thread runtime the request waited for the transport
    /// timeout instead.
    #[test]
    fn helix_connection_pooled_by_core_twitch_works_from_another_runtime() {
        let mut config =
            tw::HelixConfig::new(tw::ClientId::new("testclientid0000000000000000000").unwrap());
        config.base_url = keep_alive_server();
        let transport = tw::ReqwestTransport::new(Duration::from_secs(5)).unwrap();
        let helix = Arc::new(tw::HelixClient::new(config, Arc::new(transport)));
        helix.set_access_token(tw::AccessToken::new("not-a-real-token"));
        let twitch =
            CoreTwitch::with_helix(pa_library::open_in_memory().unwrap(), Some(helix.clone()))
                .unwrap();
        assert!(
            twitch
                .users(vec![], vec!["pixelheron".into()])
                .unwrap()
                .is_empty()
        );

        // As `channel_assets` and the chat session do: another runtime.
        let other = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let started = std::time::Instant::now();
        let users = other.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(3),
                helix.get_users(&[], &["pixelheron"]),
            )
            .await
        });
        assert!(
            matches!(users, Ok(Ok(ref u)) if u.is_empty()),
            "request on the pooled connection stalled: {users:?}"
        );
        assert!(started.elapsed() < Duration::from_secs(3));
    }

    #[test]
    fn clip_outcomes_for_the_player() {
        let created = r#"{"status":202,"body":{"data":[{"id":"MadeUpClipSlug","edit_url":"https://clips.twitch.tv/MadeUpClipSlug/edit"}]}}"#;
        let ready = r#"{"status":200,"body":{"data":[{"id":"MadeUpClipSlug","url":"https://clips.twitch.tv/MadeUpClipSlug",
            "embed_url":"https://clips.twitch.tv/embed?clip=MadeUpClipSlug","broadcaster_id":"7001",
            "broadcaster_name":"PixelHeron","title":"Night run","thumbnail_url":"","duration":30}],"pagination":{}}}"#;
        let disabled = r#"{"status":403,"body":{"error":"Forbidden","status":403,"message":"The specified broadcaster has not enabled clips on their channel"}}"#;
        let transport = Arc::new(FixtureTransport::new());
        transport
            .push_fixture(created)
            .push_fixture(ready)
            .push_fixture(disabled);
        let core = core(transport);
        assert!(!core.can_make_clips());
        let made = core.make_clip("7001".into()).unwrap();
        assert_eq!(made.outcome, CoreTwitchClipOutcome::Ready);
        let clip = made.clip.unwrap();
        assert_eq!(clip.slug, "MadeUpClipSlug");
        assert_eq!(clip.url, "https://clips.twitch.tv/MadeUpClipSlug");
        assert_eq!(clip.edit_url, "https://clips.twitch.tv/MadeUpClipSlug/edit");
        assert_eq!(clip.thumbnail_url, None);
        let off = core.make_clip("7001".into()).unwrap();
        assert_eq!(off.outcome, CoreTwitchClipOutcome::Disabled);
        assert!(off.message.contains("not enabled clips"), "{}", off.message);
        assert_eq!(
            core.make_clip("pixelheron".into()).unwrap_err().kind,
            TwitchErrorKind::Invalid
        );
        let unconfigured =
            CoreTwitch::with_helix(pa_library::open_in_memory().unwrap(), None).unwrap();
        assert_eq!(
            unconfigured.make_clip("7001".into()).unwrap_err().kind,
            TwitchErrorKind::NotConfigured
        );
    }

    #[test]
    fn kid_profile_gets_no_live_notifications() {
        let core = core(Arc::new(FixtureTransport::new()));
        assert!(core.live_notifications_allowed().unwrap());
        assert!(core.live_monitor().is_ok());
        // The gate of a monitor started before the switch.
        let gate = core.alert_gate();
        assert!(gate());
        let kid_id;
        {
            let conn = core.db();
            let kid = pa_library::profiles::create(
                &conn,
                &pa_library::profiles::ProfileSettings {
                    name: "Made-up kid".into(),
                    is_kid: true,
                    max_age: Some(6),
                    ..Default::default()
                },
                1,
            )
            .unwrap();
            // Switched to on another connection: recorded, then re-read.
            pa_library::profiles::touch(&conn, kid.id, 2).unwrap();
            kid_id = kid.id;
        }
        assert!(!core.live_notifications_allowed().unwrap());
        // ADR-0071: the monitor itself stays available (it feeds the
        // household's record rules), only its alerts are gated, at once
        // and without a restart.
        assert!(core.live_monitor().is_ok());
        assert!(!gate());
        assert!(!core.alert_gate()());
        // Back to the parent: alerts again from the same monitor.
        pa_library::profiles::touch(&core.db(), 1, 3).unwrap();
        assert!(gate());
        pa_library::profiles::touch(&core.db(), kid_id, 4).unwrap();
        assert!(!gate());
        // The background check shows nothing, without a Helix request.
        let channel = super::super::twitch_live::CoreLiveChannel {
            user_id: "81000001".into(),
            login: "made_up".into(),
            display_name: "Made Up".into(),
            notify: true,
        };
        assert!(core.check_live_once(vec![channel], 600).unwrap().is_empty());
    }

    /// BUG-735: Dart makes the monitor on the UI thread, which must not
    /// wait for a write of another call.
    #[test]
    fn live_monitor_does_not_wait_for_the_database() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("library.db");
        let helix = tw::HelixClient::new(
            tw::HelixConfig::new(tw::ClientId::new("testclientid0000000000000000000").unwrap()),
            Arc::new(FixtureTransport::new()),
        );
        let conn = pa_library::open(&file).unwrap();
        let core = Arc::new(CoreTwitch::with_helix(conn, Some(Arc::new(helix))).unwrap());

        let busy = core.db();
        let (done, made) = std::sync::mpsc::channel();
        let other = Arc::clone(&core);
        std::thread::spawn(move || {
            let _ = done.send((other.live_monitor().is_ok(), other.db_path()));
        });
        let (ok, path) = made
            .recv_timeout(Duration::from_secs(5))
            .expect("live_monitor waits for the database");
        assert!(ok);
        assert_eq!(path.as_deref(), busy.path());
        assert!(path.is_some_and(|p| p.ends_with("library.db")));
    }

    #[test]
    fn local_favorites_work_without_helix() {
        let conn = pa_library::open_in_memory().unwrap();
        let t = CoreTwitch::with_helix(conn, None).unwrap();
        assert!(!t.can_sign_in());
        assert!(t.account().is_none());
        let err = t.users(vec![], vec!["pixelheron".into()]).unwrap_err();
        assert_eq!(err.kind, TwitchErrorKind::NotConfigured);

        let user = CoreTwitchUser {
            user_id: "7001".into(),
            login: "pixelheron".into(),
            display_name: "PixelHeron".into(),
            broadcaster_type: "affiliate".into(),
            description: None,
            avatar_url: None,
            offline_banner_url: None,
            last_live_at_ms: None,
        };
        assert!(t.set_favorite("7001".into(), true, Some(user)).unwrap());
        let favs = t.favorites().unwrap();
        assert_eq!(favs.len(), 1);
        assert_eq!(favs[0].user.as_ref().unwrap().login, "pixelheron");
        let hits = t.search_cached("pixel".into(), 10).unwrap();
        assert_eq!(hits[0].kind, "streamer");
        assert!(t.set_favorite("7001".into(), false, None).unwrap());
        assert!(t.favorites().unwrap().is_empty());
        assert_eq!(
            t.set_favorite("not-an-id".into(), true, None)
                .unwrap_err()
                .kind,
            TwitchErrorKind::Invalid
        );
    }

    /// TWI-042: opening a cached VOD asks GQL `moments` once (recorded
    /// answer shape, made-up ids), stores the chapters and returns them;
    /// stored GQL chapters are never asked for again.
    #[cfg(pa_twitch_native)]
    #[test]
    fn opening_a_vod_stores_gql_chapters() {
        use pa_twitch::chapters::{ChapterResolver, ChaptersGql};
        use pa_twitch::playback::Flavor;

        let helix = Arc::new(FixtureTransport::new());
        helix.push_fixture(USERS).push_fixture(VIDEOS);
        let t = core(helix);
        t.users(vec![], vec!["pixelheron".into()]).unwrap();
        t.channel_videos("7001".into(), "archive".into(), 20)
            .unwrap();
        assert!(t.chapters("9001".into()).unwrap().is_empty());

        let config = pa_remote_config::RemoteConfig::parse(include_bytes!(
            "../../../pa-twitch/tests/fixtures/chapters/remote-config-chapters.json"
        ))
        .unwrap();
        let ctx = pa_remote_config::ClientContext {
            app_version: "0.1.0".into(),
            platform: "linux".into(),
        };
        let gql = ChaptersGql::resolve_for(&config, &ctx, Flavor::Full);
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(include_str!(
            "../../../pa-twitch/tests/fixtures/chapters/gql_moments.json"
        ));
        let resolver =
            ChapterResolver::new(gql, transport.clone()).with_gql_endpoint("https://gql.test/gql");
        assert_eq!(t.store_gql_chapters("9001", None, &resolver).unwrap(), None);
        let sent = transport.requests();
        assert_eq!(sent.len(), 1);
        let body = String::from_utf8_lossy(sent[0].body.as_deref().unwrap_or_default());
        assert!(body.contains("\"videoID\":\"9001\""), "{body}");

        let ch = t.chapters("9001".into()).unwrap();
        assert_eq!(ch.len(), 2);
        assert_eq!(ch[0].game_name.as_deref(), Some("Moonlit Farm"));
        assert_eq!((ch[0].start_ms, ch[0].end_ms), (0, Some(2_700_000)));
        assert_eq!(ch[1].game_name.as_deref(), Some("Pixel Dungeon"));
        assert_eq!(ch[1].start_ms, 2_700_000);
        assert!(ch.iter().all(|c| !c.approximate));
        // Stored GQL chapters: no second request (the transport has none).
        assert_eq!(t.store_gql_chapters("9001", None, &resolver).unwrap(), None);
        assert_eq!(transport.requests().len(), 1);
        // A VOD opened by a link, unknown to the cache: shown, not stored.
        transport.push_fixture(include_str!(
            "../../../pa-twitch/tests/fixtures/chapters/gql_moments.json"
        ));
        let shown = t
            .store_gql_chapters("9002", Some("pixelheron".into()), &resolver)
            .unwrap()
            .unwrap();
        assert_eq!(shown.len(), 2);
        assert_eq!(shown[1].game_name.as_deref(), Some("Pixel Dungeon"));
        assert!(t.chapters("9002".into()).unwrap().is_empty());
    }

    /// TWI-042: with the built-in config (GQL off) and in store builds the
    /// player gets the stored chapters without any network.
    #[test]
    fn vod_chapters_without_gql_are_the_stored_ones() {
        let dir = tempfile::tempdir().unwrap();
        let config = CoreRemoteConfig::open(
            dir.path().to_string_lossy().into_owned(),
            "0.1.0".into(),
            "linux".into(),
        );
        let t = CoreTwitch::with_helix(pa_library::open_in_memory().unwrap(), None).unwrap();
        assert!(
            t.vod_chapters("9001".into(), Some("pixelheron".into()), &config)
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn helix_answers_are_cached_with_expiry() {
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(USERS).push_fixture(VIDEOS);
        let t = core(transport);
        let users = t.users(vec![], vec!["pixelheron".into()]).unwrap();
        assert_eq!(users[0].display_name, "PixelHeron");
        assert_eq!(users[0].broadcaster_type, "affiliate");
        let vods = t
            .channel_videos("7001".into(), "archive".into(), 20)
            .unwrap();
        assert_eq!(vods.len(), 1);
        let v = &vods[0];
        assert_eq!(v.title, "Night run");
        assert_eq!(v.user_login, "pixelheron");
        assert_eq!(v.duration_ms, 3_723_000);
        // Affiliate archive: 14 days after publishing.
        assert_eq!(
            v.expires_at_ms.unwrap() - v.published_at_ms,
            14 * 24 * 60 * 60 * 1000
        );
        // Cached: readable without Helix.
        assert_eq!(t.cached_videos("7001".into(), 10).unwrap().len(), 1);
        assert!(t.cached_user("7001".into()).unwrap().is_some());
        assert!(t.chapters("9001".into()).unwrap().is_empty());
    }

    // TWI-034: made-up categories and streams.
    const TOP_P1: &str = r#"{"status":200,"body":{"data":[
        {"id":"501","name":"Starfall Tactics","box_art_url":"https://img.test/501-{width}x{height}.jpg","igdb_id":""},
        {"id":"502","name":"Pocket Garden","box_art_url":"https://img.test/502-{width}x{height}.jpg","igdb_id":"77"}],
        "pagination":{"cursor":"top-page-2"}}}"#;
    const TOP_P2: &str = r#"{"status":200,"body":{"data":[
        {"id":"503","name":"Talk & Tea","box_art_url":"","igdb_id":""}],
        "pagination":{}}}"#;
    const CATEGORY_STREAMS: &str = r#"{"status":200,"body":{"data":[
        {"id":"6001","user_id":"7004","user_login":"novamarsh","user_name":"NovaMarsh","game_id":"501",
         "game_name":"Starfall Tactics","type":"live","title":"Small one","viewer_count":90,
         "started_at":"2026-11-25T18:00:00Z","language":"uk","thumbnail_url":"https://img.test/{width}x{height}.jpg",
         "tags":[],"is_mature":false},
        {"id":"6002","user_id":"7001","user_login":"pixelheron","user_name":"PixelHeron","game_id":"501",
         "game_name":"Starfall Tactics","type":"live","title":"Big one","viewer_count":1800,
         "started_at":"2026-11-25T17:00:00Z","language":"uk","thumbnail_url":"","tags":[],"is_mature":false}],
        "pagination":{"cursor":"streams-page-2"}}}"#;
    const RATE_LIMITED_FAR: &str = r#"{"status":429,"headers":{"Retry-After":"600"},
        "body":{"error":"Too Many Requests","status":429,"message":""}}"#;

    fn urls(transport: &FixtureTransport) -> Vec<String> {
        transport
            .requests()
            .into_iter()
            .map(|r| r.url.replace("https://helix.test/helix/", ""))
            .collect()
    }

    #[test]
    fn top_categories_page_with_cursors() {
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(TOP_P1).push_fixture(TOP_P2);
        let t = core(transport.clone());
        let first = t.top_categories(2, None).unwrap();
        assert_eq!(first.items.len(), 2);
        assert_eq!(first.items[0].name, "Starfall Tactics");
        assert_eq!(first.cursor.as_deref(), Some("top-page-2"));
        let second = t.top_categories(2, first.cursor).unwrap();
        assert_eq!(second.items[0].game_id, "503");
        assert_eq!(second.items[0].box_art_url, None);
        assert_eq!(second.cursor, None);
        assert_eq!(
            urls(&transport),
            ["games/top?first=2", "games/top?first=2&after=top-page-2"]
        );
        // Known to the library cache (chapters and search use the names).
        let cat = lt::category(&t.db(), "502").unwrap().unwrap();
        assert_eq!(cat.name, "Pocket Garden");
    }

    #[test]
    fn category_streams_by_language_most_viewers_first() {
        let transport = Arc::new(FixtureTransport::new());
        transport
            .push_fixture(CATEGORY_STREAMS)
            .push_fixture(CATEGORY_STREAMS);
        let t = core(transport.clone());
        let page = t
            .category_streams("501".into(), Some("uk".into()), 30, None)
            .unwrap();
        assert_eq!(page.items[0].user_login, "pixelheron");
        assert_eq!(page.items[0].viewer_count, 1800);
        assert_eq!(page.items[0].thumbnail_url, None);
        assert_eq!(page.items[0].language.as_deref(), Some("uk"));
        assert_eq!(page.items[1].viewer_count, 90);
        assert_eq!(page.cursor.as_deref(), Some("streams-page-2"));
        // "All languages": no language filter; the next page by cursor.
        t.category_streams("501".into(), None, 30, page.cursor)
            .unwrap();
        assert_eq!(
            urls(&transport),
            [
                "streams?game_id=501&language=uk&first=30",
                "streams?game_id=501&first=30&after=streams-page-2"
            ]
        );
        let err = t.category_streams(" ".into(), None, 30, None).unwrap_err();
        assert_eq!(err.kind, TwitchErrorKind::Invalid);
    }

    #[test]
    fn rate_limit_far_ahead_is_reported_not_waited() {
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(RATE_LIMITED_FAR);
        let t = core(transport.clone());
        let err = t.top_categories(40, None).unwrap_err();
        assert_eq!(err.kind, TwitchErrorKind::RateLimited);
        assert_eq!(err.code, "rate_limited");
        assert_eq!(transport.requests().len(), 1);
    }

    #[test]
    fn discovery_needs_a_client_id() {
        let conn = pa_library::open_in_memory().unwrap();
        let t = CoreTwitch::with_helix(conn, None).unwrap();
        assert_eq!(
            t.top_categories(40, None).unwrap_err().kind,
            TwitchErrorKind::NotConfigured
        );
        assert_eq!(
            t.category_streams("501".into(), None, 30, None)
                .unwrap_err()
                .kind,
            TwitchErrorKind::NotConfigured
        );
    }

    #[test]
    fn continue_lists_started_vods() {
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(USERS).push_fixture(VIDEOS);
        let t = core(transport);
        t.users(vec!["7001".into()], vec![]).unwrap();
        t.channel_videos("7001".into(), String::new(), 20).unwrap();
        {
            let mut conn = t.db();
            let mut sink = LocalOnly::new("test");
            progress::report_position(
                &mut conn,
                &mut sink,
                &Thresholds::default(),
                &progress::PositionReport {
                    profile_id: PROFILE,
                    key: MediaKey::TwitchVod {
                        video_id: "9001".into(),
                    },
                    kind: MediaKind::TwitchVod,
                    position_ms: 600_000,
                    duration_ms: Some(3_723_000),
                },
                now_ms(),
            )
            .unwrap();
        }
        let rows = t.continue_vods(10).unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].position_ms, 600_000);
        assert_eq!(rows[0].video.as_ref().unwrap().title, "Night run");
        assert_eq!(rows[0].user.as_ref().unwrap().login, "pixelheron");
    }

    /// TWI-036: «Популярные» keeps Helix's order (most viewed first), not
    /// the cache's newest-first one.
    #[test]
    fn popular_videos_keep_the_helix_order() {
        let video = |id: &str, at: &str, views: u32| {
            format!(
                r#"{{"id":"{id}","stream_id":"","user_id":"7001","user_login":"pixelheron",
                "user_name":"PixelHeron","title":"V{id}","description":"","created_at":"{at}",
                "published_at":"{at}","url":"https://www.twitch.tv/videos/{id}",
                "thumbnail_url":"","viewable":"public","view_count":{views},"language":"en",
                "type":"archive","duration":"1h","muted_segments":null}}"#
            )
        };
        let page = format!(
            r#"{{"status":200,"body":{{"data":[{},{}],"pagination":{{}}}}}}"#,
            video("9002", "2026-11-01T18:00:00Z", 900),
            video("9003", "2026-11-20T18:00:00Z", 10),
        );
        let helix = Arc::new(FixtureTransport::new());
        helix.push_fixture(&page);
        let t = core(helix.clone());
        let vods = t
            .channel_videos_sorted("7001".into(), "archive".into(), "views".into(), 20)
            .unwrap();
        let ids: Vec<_> = vods.iter().map(|v| v.video_id.as_str()).collect();
        assert_eq!(ids, ["9002", "9003"]);
        let url = &helix.requests()[0].url;
        assert!(url.contains("sort=views"), "{url}");
    }

    /// TWI-036: a clip period sends both bounds; all time sends none. The
    /// followers' total comes from `channels/followers`.
    #[test]
    fn clips_of_a_period_and_followers_total() {
        let clips = r#"{"status":200,"body":{"data":[],"pagination":{}}}"#;
        let followers = r#"{"status":200,"body":{"total":321,"data":[],"pagination":{}}}"#;
        let helix = Arc::new(FixtureTransport::new());
        helix
            .push_fixture(clips)
            .push_fixture(clips)
            .push_fixture(followers);
        let t = core(helix.clone());
        t.clips_since("7001".into(), 20, Some(1_795_543_200_000))
            .unwrap();
        t.clips_since("7001".into(), 20, None).unwrap();
        assert_eq!(t.channel_followers("7001".into()).unwrap(), Some(321));
        let urls: Vec<_> = helix.requests().into_iter().map(|r| r.url).collect();
        assert!(
            urls[0].contains("started_at=2026-11-24T18%3A00%3A00Z&ended_at="),
            "{}",
            urls[0]
        );
        assert!(!urls[1].contains("started_at"), "{}", urls[1]);
        assert!(
            urls[2].ends_with("channels/followers?broadcaster_id=7001&first=1"),
            "{}",
            urls[2]
        );
    }
}
