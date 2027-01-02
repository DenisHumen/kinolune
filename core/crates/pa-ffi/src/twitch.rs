// SPDX-License-Identifier: MPL-2.0
//! The Twitch section of the Apple TV app (TV-012): sign-in with a code on
//! the phone (Device Code Flow), who is live among the favourites and the
//! followed channels, the page of a channel, playback and chat.
//!
//! The same crates and rules as the Flutter app (`pa-frb` `twitch*.rs`):
//!
//! - **Signed in**: Helix; answers go into the library cache (TWI-007).
//! - **Signed out**: the favourites of the library. In full builds with the
//!   flag `twitch.public_gql` of the signed config also who is live
//!   (ADR-0215). A channel can always be opened by its name.
//! - **Playback**: GQL + usher in full builds and, since tvOS has no web
//!   view for the official embed, in the store build for Apple TV
//!   (`tvos-store-twitch`, ADR-0246), while the signed config allows it.
//!   The stream plays as Twitch sends it, with its ads. Built without it,
//!   [`TwitchError::Unavailable`] says so and the app offers the phone.
//!
//! Calls block on the network. No token is returned or logged.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use pa_library::progress::{self, LocalOnly, PositionReport, Thresholds};
use pa_library::rusqlite::Connection;
use pa_library::twitch as lt;
use pa_model::{BroadcasterType, MediaKey};
use pa_remote_config as rc;
use pa_twitch as tw;
use pa_twitch::public::{PublicChannel, PublicClient, PublicGql, normalize_login};

use crate::CoreLibraryBrowser;
use crate::twitch_family::{FamilyAuthError, TwitchFamily};

/// The profile favourites and progress of Twitch belong to, as in `pa-frb`.
const PROFILE: i64 = 1;
/// File with the user id of the signed-in account (not a secret: the tokens
/// are in the secret store), as in `pa-frb`.
const ACCOUNT_FILE: &str = "twitch-account";
const TIMEOUT: Duration = Duration::from_secs(15);
const USER_AGENT: &str = concat!(
    "Kinolune/",
    env!("CARGO_PKG_VERSION"),
    " (+https://github.com/DenisHumen/kinolune)"
);

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum TwitchError {
    /// No Twitch client id in this build.
    #[error("no Twitch client id in this build")]
    NotConfigured,
    /// The call needs a (new) sign-in.
    #[error("not signed in to Twitch")]
    SignedOut,
    /// The code ran out or was declined: start again.
    #[error("the sign-in code is no longer valid")]
    LoginEnded,
    #[error("Twitch did not answer: {details}")]
    Network { details: String },
    /// Nothing to play: `code` is `store_build`, `embed` (the config turned
    /// native playback off), `unavailable` (offline, deleted), `usher_403`
    /// (subscribers only, region), or another code of the player.
    #[error("cannot play ({code}): {details}")]
    Unavailable { code: String, details: String },
    #[error("{details}")]
    Failed { details: String },
}

impl TwitchError {
    fn failed(e: impl std::fmt::Display) -> Self {
        Self::Failed {
            details: e.to_string(),
        }
    }
}

impl From<pa_library::Error> for TwitchError {
    fn from(e: pa_library::Error) -> Self {
        Self::failed(e)
    }
}

impl From<tw::Error> for TwitchError {
    fn from(e: tw::Error) -> Self {
        match e {
            tw::Error::Transport(_) => Self::Network {
                details: e.to_string(),
            },
            tw::Error::MissingToken | tw::Error::Unauthorized { .. } => Self::SignedOut,
            other => Self::failed(other),
        }
    }
}

impl From<tw::AuthError> for TwitchError {
    fn from(e: tw::AuthError) -> Self {
        match e {
            tw::AuthError::Transport(_) => Self::Network {
                details: e.to_string(),
            },
            tw::AuthError::NotSignedIn
            | tw::AuthError::ReauthRequired
            | tw::AuthError::AwaitingSync => Self::SignedOut,
            tw::AuthError::AccessDenied | tw::AuthError::DeviceCodeExpired => Self::LoginEnded,
            tw::AuthError::Helix(inner) => inner.into(),
            other => Self::failed(other),
        }
    }
}

impl From<FamilyAuthError> for TwitchError {
    fn from(e: FamilyAuthError) -> Self {
        match e.code.as_str() {
            "network" => Self::Network { details: e.message },
            "not_configured" => Self::NotConfigured,
            _ => Self::failed(e.message),
        }
    }
}

type Result<T> = std::result::Result<T, TwitchError>;

/// What to show while the user signs in on a phone.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchLogin {
    /// Typed on the page if the QR code did not carry it.
    pub user_code: String,
    /// The page for the QR code.
    pub verification_uri: String,
    pub expires_in_secs: u64,
    /// Seconds between two [`TwitchService::poll_login`].
    pub interval_secs: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchStream {
    pub title: String,
    pub category: Option<String>,
    pub viewers: u64,
    pub started_at_ms: Option<i64>,
    /// A frame of the stream, 640×360.
    pub preview_url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchChannel {
    /// Empty for a channel known only by its name.
    pub user_id: String,
    /// Lower-case name in the address.
    pub login: String,
    pub name: String,
    pub avatar_url: Option<String>,
    pub about: Option<String>,
    pub favorite: bool,
    /// The stream now; `None`: offline, or not known ([`TwitchHome::live_known`]).
    pub stream: Option<TwitchStream>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchHome {
    /// Favourites and followed channels: live ones first by viewers, then
    /// by name.
    pub channels: Vec<TwitchChannel>,
    /// Whether it was possible to ask who is live.
    pub live_known: bool,
}

/// A past broadcast, highlight or upload.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchVideo {
    pub id: String,
    pub title: String,
    pub published_at_ms: Option<i64>,
    pub duration_ms: u64,
    pub views: u64,
    /// 640×360.
    pub thumbnail_url: Option<String>,
    /// Where this profile stopped; 0: not started, or finished.
    pub position_ms: u64,
    pub watched: bool,
}

/// A part of a recording with one category.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchChapter {
    pub title: String,
    pub start_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchQuality {
    /// `1080p60`, `audio_only`.
    pub name: String,
    pub is_source: bool,
    pub audio_only: bool,
    /// HLS playlist. Signed for this viewer: do not log it.
    pub url: String,
}

enum Api {
    Signed(tw::AuthorizedHelix),
    /// A fixed token (tests).
    #[cfg_attr(not(test), allow(dead_code))]
    Plain(Arc<tw::HelixClient>),
}

/// Twitch for one library database.
#[derive(uniffi::Object)]
pub struct TwitchService {
    conn: Mutex<LiveDb>,
    rt: tokio::runtime::Runtime,
    api: Option<Api>,
    pending: Mutex<Option<tw::DeviceAuthorization>>,
    data_dir: PathBuf,
    config: rc::RemoteConfigClient,
    context: rc::ClientContext,
    transport: Arc<dyn tw::Transport>,
    /// Rebuilt when the config changes its settings.
    public: Mutex<Option<Arc<PublicClient>>>,
    /// The sign-in of the other devices (BUG-908).
    family: Mutex<Option<TwitchFamily>>,
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Identity of the file at a path: another file put in its place by a
/// rename has another one. `None` where it cannot be told (there a file
/// another process has open is not renamed over either).
#[cfg(unix)]
fn file_id(path: &Path) -> Option<(u64, u64)> {
    use std::os::unix::fs::MetadataExt;
    std::fs::metadata(path).ok().map(|m| (m.dev(), m.ino()))
}

#[cfg(not(unix))]
fn file_id(_path: &Path) -> Option<(u64, u64)> {
    None
}

/// The Twitch connection to the library database (LIB-030). When the
/// library is repaired on open it may put a rebuilt file or an intact copy
/// in place of the damaged one (a rename): a connection opened before
/// would keep reading and writing the file kept aside. So the connection
/// is opened again when the file at the path is another one. A repair
/// while the library is open writes over the same file and needs nothing.
struct LiveDb {
    path: PathBuf,
    conn: Connection,
    id: Option<(u64, u64)>,
}

impl LiveDb {
    fn open(path: PathBuf) -> Result<Self> {
        // Told before opening: a file replaced in between is reopened on
        // the next use instead of never.
        let id = file_id(&path);
        let conn = pa_library::open(&path)?;
        Ok(Self { path, conn, id })
    }

    /// Follows the file now at the path. A failed reopen keeps the old
    /// connection (its error shows on use) and is tried again next time.
    fn follow(&mut self) {
        let now = file_id(&self.path);
        if now.is_some()
            && now != self.id
            && let Ok(conn) = pa_library::open(&self.path)
        {
            self.conn = conn;
            self.id = now;
        }
    }
}

/// The locked Twitch connection ([`LiveDb`]).
struct Db<'a>(MutexGuard<'a, LiveDb>);

impl std::ops::Deref for Db<'_> {
    type Target = Connection;
    fn deref(&self) -> &Connection {
        &self.0.conn
    }
}

impl std::ops::DerefMut for Db<'_> {
    fn deref_mut(&mut self) -> &mut Connection {
        &mut self.0.conn
    }
}

impl TwitchService {
    fn db(&self) -> Db<'_> {
        let mut guard = lock(&self.conn);
        guard.follow();
        Db(guard)
    }
}

fn non_empty(s: &str) -> Option<String> {
    (!s.is_empty()).then(|| s.to_owned())
}

/// Twitch image templates (`{width}x{height}`, `%{width}x%{height}`) at the
/// size of a TV card.
fn image(template: &str) -> Option<String> {
    let url = template
        .replace("%{width}", "640")
        .replace("%{height}", "360")
        .replace("{width}", "640")
        .replace("{height}", "360");
    url.starts_with("https://").then_some(url)
}

/// Multi-threaded on purpose (BUG-036): the pooled connections of reqwest
/// live on the runtime between calls.
fn runtime() -> Result<tokio::runtime::Runtime> {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .thread_name("pa-twitch")
        .enable_all()
        .build()
        .map_err(TwitchError::failed)
}

fn streamer_of(u: &tw::User, now: i64) -> pa_model::Streamer {
    pa_model::Streamer {
        user_id: u.id.clone(),
        login: u.login.clone(),
        display_name: u.display_name.clone(),
        broadcaster_type: match u.broadcaster_type.as_str() {
            "partner" => BroadcasterType::Partner,
            "affiliate" => BroadcasterType::Affiliate,
            _ => BroadcasterType::Normal,
        },
        description: non_empty(&u.description),
        avatar_url: non_empty(&u.profile_image_url),
        offline_banner_url: non_empty(&u.offline_image_url),
        last_seen_live_at_ms: None,
        updated_at_ms: now,
    }
}

impl From<pa_model::Streamer> for TwitchChannel {
    fn from(s: pa_model::Streamer) -> Self {
        Self {
            name: if s.display_name.is_empty() {
                s.login.clone()
            } else {
                s.display_name
            },
            user_id: s.user_id,
            login: s.login,
            avatar_url: s.avatar_url,
            about: s.description,
            favorite: false,
            stream: None,
        }
    }
}

impl From<PublicChannel> for TwitchChannel {
    fn from(c: PublicChannel) -> Self {
        let preview = image(&format!(
            "https://static-cdn.jtvnw.net/previews-ttv/live_user_{}-{{width}}x{{height}}.jpg",
            c.login
        ));
        Self {
            user_id: c.user_id,
            login: c.login,
            name: c.display_name,
            avatar_url: c.avatar_url,
            about: None,
            favorite: false,
            stream: c.live.map(|s| TwitchStream {
                title: s.title,
                category: s.category.map(|g| g.name),
                viewers: s.viewers,
                started_at_ms: s.started_at_ms,
                preview_url: preview,
            }),
        }
    }
}

fn stream_of(s: &tw::Stream) -> TwitchStream {
    TwitchStream {
        title: s.title.clone(),
        category: non_empty(&s.game_name),
        viewers: s.viewer_count,
        started_at_ms: tw::parse_rfc3339_ms(&s.started_at),
        preview_url: image(&s.thumbnail_url),
    }
}

/// Live first by viewers, then by name.
fn sort(channels: &mut [TwitchChannel]) {
    channels.sort_by_cached_key(|c| {
        let viewers = c.stream.as_ref().map(|s| s.viewers);
        (
            viewers.is_none(),
            std::cmp::Reverse(viewers),
            c.name.to_lowercase(),
        )
    });
}

impl TwitchService {
    fn api(client_id: &str, dir: &Path, rt: &tokio::runtime::Runtime) -> Result<Api> {
        let id = tw::ClientId::new(client_id)?;
        let secrets = crate::secrets::store().map_err(TwitchError::failed)?;
        let auth =
            tw::TwitchAuth::with_default_transport(tw::AuthConfig::new(id.clone()), secrets)?;
        let helix = tw::HelixClient::with_default_transport(tw::HelixConfig::new(id))?;
        let auth = Arc::new(auth);
        if let Ok(user_id) = std::fs::read_to_string(dir.join(ACCOUNT_FILE)) {
            // A missing or unreadable token only means "signed out".
            let _ = rt.block_on(auth.restore(user_id.trim()));
        }
        Ok(Api::Signed(tw::AuthorizedHelix::new(auth, Arc::new(helix))))
    }

    fn signed(&self) -> Result<&tw::AuthorizedHelix> {
        match &self.api {
            Some(Api::Signed(api)) => Ok(api),
            _ => Err(TwitchError::NotConfigured),
        }
    }

    /// Helix answers: there is an account (or a test token).
    fn has_helix(&self) -> bool {
        match &self.api {
            Some(Api::Signed(api)) => api.auth().account().is_some(),
            Some(Api::Plain(_)) => true,
            None => false,
        }
    }

    fn call<T, F, Fut>(&self, op: F) -> Result<T>
    where
        F: Fn(Arc<tw::HelixClient>) -> Fut,
        Fut: std::future::Future<Output = tw::Result<T>>,
    {
        match &self.api {
            None => Err(TwitchError::NotConfigured),
            Some(Api::Plain(helix)) => Ok(self.rt.block_on(op(helix.clone()))?),
            Some(Api::Signed(api)) if api.auth().account().is_none() => Err(TwitchError::SignedOut),
            Some(Api::Signed(api)) => Ok(self.rt.block_on(api.call(op))?),
        }
    }

    /// Public data without a sign-in, while the config allows it.
    fn public(&self) -> Option<Arc<PublicClient>> {
        let gql = PublicGql::resolve(&self.config.config(), &self.context);
        let mut slot = lock(&self.public);
        if slot.as_ref().is_none_or(|c| *c.gql() != gql) {
            *slot = Some(Arc::new(PublicClient::new(gql, self.transport.clone())));
        }
        slot.clone().filter(|c| c.uses_gql())
    }

    /// Profiles by ids and logins, kept in the library cache.
    fn users(&self, ids: &[String], logins: &[String]) -> Result<Vec<TwitchChannel>> {
        if ids.is_empty() && logins.is_empty() {
            return Ok(Vec::new());
        }
        let users = self.call(|h| {
            let (ids, logins) = (ids.to_vec(), logins.to_vec());
            async move {
                let ids: Vec<&str> = ids.iter().map(String::as_str).collect();
                let logins: Vec<&str> = logins.iter().map(String::as_str).collect();
                h.get_users(&ids, &logins).await
            }
        })?;
        let now = now_ms();
        let conn = self.db();
        Ok(users
            .iter()
            .map(|u| {
                let model = streamer_of(u, now);
                let _ = lt::upsert_streamer(&conn, &model, now);
                model.into()
            })
            .collect())
    }

    /// Fills in who of `channels` is live; false when that cannot be asked.
    fn add_streams(&self, channels: &mut [TwitchChannel]) -> Result<bool> {
        if self.has_helix() {
            let ids: Vec<String> = channels
                .iter()
                .filter(|c| !c.user_id.is_empty())
                .map(|c| c.user_id.clone())
                .collect();
            for chunk in ids.chunks(100) {
                let query = tw::StreamsQuery {
                    user_ids: chunk.to_vec(),
                    first: Some(100),
                    ..tw::StreamsQuery::default()
                };
                let page = self.call(|h| {
                    let query = query.clone();
                    async move { h.get_streams(&query).await }
                })?;
                for s in &page.items {
                    if let Some(c) = channels.iter_mut().find(|c| c.user_id == s.user_id) {
                        c.stream = Some(stream_of(s));
                    }
                }
            }
            return Ok(true);
        }
        let Some(public) = self.public() else {
            return Ok(false);
        };
        let logins: Vec<String> = channels.iter().map(|c| c.login.clone()).collect();
        let logins: Vec<&str> = logins.iter().map(String::as_str).collect();
        // The undocumented path may break any day: then nothing is known
        // and nothing is said (ADR-0215 §3).
        let Ok(found) = self.rt.block_on(public.channels(&logins)) else {
            return Ok(false);
        };
        for (c, found) in channels.iter_mut().zip(found) {
            if let Some(found) = found.map(TwitchChannel::from) {
                c.stream = found.stream;
                c.avatar_url = c.avatar_url.take().or(found.avatar_url);
            }
        }
        Ok(true)
    }

    fn favorites(&self) -> Result<Vec<TwitchChannel>> {
        let found = lt::favorites(&self.db(), PROFILE)?;
        Ok(found
            .into_iter()
            .filter_map(|f| f.streamer)
            .map(|s| TwitchChannel {
                favorite: true,
                ..s.into()
            })
            .collect())
    }

    fn is_favorite(&self, user_id: &str) -> Result<bool> {
        let found = lt::favorites(&self.db(), PROFILE)?;
        Ok(found.iter().any(|f| f.user_id == user_id))
    }

    fn followed(&self) -> Result<Vec<TwitchChannel>> {
        let Some(Api::Signed(api)) = &self.api else {
            return Ok(Vec::new());
        };
        let Some(account) = api.auth().account() else {
            return Ok(Vec::new());
        };
        let found = self.call(|h| {
            let id = account.user_id.clone();
            async move { h.followed_overview(&id, 500).await }
        })?;
        let now = now_ms();
        let conn = self.db();
        Ok(found
            .into_iter()
            .filter_map(|f| f.user)
            .map(|u| {
                let model = streamer_of(&u, now);
                let _ = lt::upsert_streamer(&conn, &model, now);
                model.into()
            })
            .collect())
    }

    #[cfg(pa_twitch_native)]
    fn resolve(&self, target: &tw::playback::PlaybackTarget) -> Result<Vec<TwitchQuality>> {
        use tw::playback::{DeviceCodecs, PlaybackDecision, TwitchFeatures, TwitchPlayback};

        let features = TwitchFeatures::resolve(&self.config.config(), &self.context);
        let playback = TwitchPlayback::new(features, self.transport.clone());
        // H.264 only: it plays on every Apple TV.
        let codecs = DeviceCodecs {
            av1: false,
            hevc: false,
        };
        let unavailable = |code: &str, details: String| TwitchError::Unavailable {
            code: code.to_owned(),
            details,
        };
        match self.rt.block_on(playback.resolve(target, codecs)) {
            Ok(PlaybackDecision::Native(n)) => Ok(n
                .playlist
                .variants
                .into_iter()
                .map(|v| TwitchQuality {
                    name: v.quality,
                    is_source: v.is_source,
                    audio_only: v.audio_only,
                    url: v.url,
                })
                .collect()),
            Ok(PlaybackDecision::Embed(e)) => Err(unavailable("embed", format!("{:?}", e.reason))),
            Err(e) if e.code() == "network" => Err(TwitchError::Network {
                details: e.to_string(),
            }),
            Err(e) => Err(unavailable(e.code(), e.to_string())),
        }
    }

    /// The HTTP client for the chat of recordings.
    #[cfg(pa_twitch_extras)]
    pub(crate) fn transport(&self) -> Arc<dyn tw::Transport> {
        self.transport.clone()
    }

    #[cfg(pa_twitch_extras)]
    pub(crate) fn config_in_use(&self) -> (Arc<rc::RemoteConfig>, rc::ClientContext) {
        (self.config.config(), self.context.clone())
    }
}

#[cfg(not(pa_twitch_native))]
fn store_build() -> TwitchError {
    TwitchError::Unavailable {
        code: "store_build".into(),
        details: "native Twitch playback is not in this build".into(),
    }
}

#[uniffi::export]
impl TwitchService {
    /// Opens the Twitch part of the library database at `db_path`.
    /// `data_dir` keeps the account id and the remote config. With a
    /// `client_id` one can sign in (open the secret store first) and a
    /// stored sign-in is restored. `app_version` (semver) selects the
    /// kill-switches of the signed config and is not sent. No network.
    #[uniffi::constructor]
    pub fn open(
        db_path: String,
        data_dir: String,
        client_id: Option<String>,
        app_version: String,
    ) -> Result<Arc<Self>> {
        let data_dir = PathBuf::from(data_dir);
        let rt = runtime()?;
        let api = match client_id.filter(|c| !c.is_empty()) {
            Some(id) => Some(Self::api(&id, &data_dir, &rt)?),
            None => None,
        };
        let config = rc::RemoteConfigClient::open(
            rc::TrustedKey::production().ok(),
            rc::ClientOptions::new(data_dir.join("remote-config")),
            Arc::new(rc::UreqFetcher::new(USER_AGENT)),
        );
        Ok(Arc::new(Self {
            conn: Mutex::new(LiveDb::open(PathBuf::from(db_path))?),
            rt,
            api,
            pending: Mutex::new(None),
            data_dir,
            config,
            context: rc::ClientContext {
                app_version,
                platform: "tvos".into(),
            },
            transport: Arc::new(tw::ReqwestTransport::new(TIMEOUT).map_err(TwitchError::failed)?),
            public: Mutex::new(None),
            family: Mutex::new(None),
        }))
    }

    /// Fetches the signed remote config when it is due; the flags in use
    /// stay when that fails.
    pub fn refresh_config(&self) {
        let _ = self.config.refresh_if_due();
    }

    /// Kid and restricted profiles have no Twitch (UI-015).
    pub fn allowed(&self) -> Result<bool> {
        let p = pa_library::profiles::activate_recent(&self.db())?;
        Ok(!p.is_kid && !p.is_restricted())
    }

    /// Whether this build and the signed config can play Twitch here.
    pub fn can_play(&self) -> bool {
        use tw::playback::{PlayerChoice, TwitchFeatures};
        let features = TwitchFeatures::resolve(&self.config.config(), &self.context);
        cfg!(pa_twitch_native) && !matches!(features.player, PlayerChoice::Embed(_))
    }

    // -- sign-in -------------------------------------------------------------

    /// Whether the build has a Twitch client id.
    pub fn can_sign_in(&self) -> bool {
        matches!(self.api, Some(Api::Signed(_)))
    }

    /// Login of the signed-in account. No network.
    pub fn account(&self) -> Option<String> {
        let api = self.signed().ok()?;
        api.auth().account().map(|a| a.login)
    }

    /// Asks Twitch for a code to confirm on a phone.
    pub fn start_login(&self) -> Result<TwitchLogin> {
        let api = self.signed()?;
        let device = self.rt.block_on(api.auth().start_device_login())?;
        let left = device.expires_at.duration_since(SystemTime::now());
        let login = TwitchLogin {
            user_code: device.user_code.clone(),
            verification_uri: device.verification_uri.clone(),
            expires_in_secs: left.unwrap_or_default().as_secs(),
            interval_secs: device.interval.as_secs().max(1),
        };
        *lock(&self.pending) = Some(device);
        Ok(login)
    }

    /// Asks once whether the code was confirmed: the login of the account,
    /// `None` while waiting. [`TwitchError::LoginEnded`]: start again.
    pub fn poll_login(&self) -> Result<Option<String>> {
        let api = self.signed()?;
        let mut pending = lock(&self.pending);
        let device = pending.as_mut().ok_or(TwitchError::LoginEnded)?;
        match self.rt.block_on(api.auth().poll_device_login(device)) {
            Ok(None) => Ok(None),
            Ok(Some(account)) => {
                *pending = None;
                let _ = std::fs::write(self.data_dir.join(ACCOUNT_FILE), &account.user_id);
                Ok(Some(account.login))
            }
            // A lost request is not the end of the sign-in.
            Err(e @ tw::AuthError::Transport(_)) => Err(e.into()),
            Err(e) => {
                *pending = None;
                Err(e.into())
            }
        }
    }

    /// The user left the sign-in screen.
    pub fn cancel_login(&self) {
        lock(&self.pending).take();
    }

    /// Shares the sign-in with the other devices of the family, whose sync
    /// runs over `library` (BUG-908, ADR-0205). No network; the sign-in of
    /// the others comes with [`Self::take_shared_sign_in`].
    pub fn share_sign_in(&self, library: Arc<CoreLibraryBrowser>) -> Result<()> {
        let Some(Api::Signed(api)) = &self.api else {
            return Ok(());
        };
        let mut family = lock(&self.family);
        // The old one lets go of the sign-in before the new one takes it.
        *family = None;
        *family = Some(TwitchFamily::connect(
            library.catalog.clone(),
            Some(api.auth().clone()),
            Some(self.data_dir.clone()),
        )?);
        Ok(())
    }

    /// Takes what the family decided: the sign-in of another device, a newer
    /// pair, "sign out on all devices". Call after each change of the family's
    /// sync, at start, and again after an error. Returns the login of the
    /// account this device has then.
    pub fn take_shared_sign_in(&self) -> Result<Option<String>> {
        if let Some(family) = &*lock(&self.family) {
            family.reconcile()?;
        }
        Ok(self.account())
    }

    /// Signs out here. The sign-in is revoked unless other devices of the
    /// family use it; then this one does not take it again until the user
    /// signs in here.
    pub fn sign_out(&self) -> Result<()> {
        let api = self.signed()?;
        if let Some(family) = &*lock(&self.family)
            && family.state().shared
        {
            family.sign_out_here()?;
            return Ok(());
        }
        let result = self.rt.block_on(api.sign_out());
        let _ = std::fs::remove_file(self.data_dir.join(ACCOUNT_FILE));
        Ok(result?)
    }

    // -- channels ------------------------------------------------------------

    /// Favourites and followed channels, live ones first.
    pub fn home(&self) -> Result<TwitchHome> {
        let mut channels = self.favorites()?;
        for c in self.followed()? {
            if !channels.iter().any(|have| have.user_id == c.user_id) {
                channels.push(c);
            }
        }
        let live_known = self.add_streams(&mut channels)?;
        sort(&mut channels);
        Ok(TwitchHome {
            channels,
            live_known,
        })
    }

    /// A channel by its name or address (`name`, `@name`,
    /// `twitch.tv/name`). `None`: not a name, or Twitch does not know it.
    /// When Twitch cannot be asked, the name alone.
    pub fn channel(&self, name: String) -> Result<Option<TwitchChannel>> {
        let Some(login) = normalize_login(&name) else {
            return Ok(None);
        };
        let mut found = if self.has_helix() {
            self.users(&[], std::slice::from_ref(&login))?
        } else if let Some(public) = self.public()
            && let Ok(found) = self.rt.block_on(public.channels(&[login.as_str()]))
        {
            found.into_iter().flatten().map(Into::into).collect()
        } else {
            let known = self.favorites()?.into_iter().find(|c| c.login == login);
            vec![known.unwrap_or_else(|| TwitchChannel {
                user_id: String::new(),
                name: login.clone(),
                login,
                avatar_url: None,
                about: None,
                favorite: false,
                stream: None,
            })]
        };
        if self.has_helix() {
            self.add_streams(&mut found)?;
        }
        let Some(mut channel) = found.into_iter().next() else {
            return Ok(None);
        };
        channel.favorite = self.is_favorite(&channel.user_id)?;
        Ok(Some(channel))
    }

    /// Channels for a search: Twitch's own search when signed in, else the
    /// channel of exactly this name.
    pub fn search(&self, query: String) -> Result<Vec<TwitchChannel>> {
        if query.trim().is_empty() {
            return Ok(Vec::new());
        }
        if !self.has_helix() {
            return Ok(self.channel(query)?.into_iter().collect());
        }
        let q = tw::SearchChannelsQuery {
            query: query.trim().to_owned(),
            live_only: false,
            first: Some(20),
            after: None,
        };
        let page = self.call(|h| {
            let q = q.clone();
            async move { h.search_channels(&q).await }
        })?;
        let ids: Vec<String> = page.items.iter().map(|c| c.id.clone()).collect();
        let mut found = self.users(&ids, &[])?;
        // Twitch's order is by relevance.
        found.sort_by_key(|c| ids.iter().position(|i| *i == c.user_id));
        self.add_streams(&mut found)?;
        for c in &mut found {
            c.favorite = self.is_favorite(&c.user_id)?;
        }
        Ok(found)
    }

    /// Adds or removes a favourite of the library. A channel known only by
    /// its name has no id to keep it by: [`TwitchError::SignedOut`].
    pub fn set_favorite(&self, channel: TwitchChannel, favorite: bool) -> Result<()> {
        if channel.user_id.is_empty() {
            return Err(TwitchError::SignedOut);
        }
        let now = now_ms();
        let mut conn = self.db();
        if lt::streamer(&conn, &channel.user_id)?.is_none() {
            let model = pa_model::Streamer {
                user_id: channel.user_id.clone(),
                login: channel.login,
                display_name: channel.name,
                broadcaster_type: BroadcasterType::Normal,
                description: channel.about,
                avatar_url: channel.avatar_url,
                offline_banner_url: None,
                last_seen_live_at_ms: None,
                updated_at_ms: now,
            };
            lt::upsert_streamer(&conn, &model, now)?;
        }
        lt::set_favorite(
            &mut conn,
            &mut LocalOnly::new("local"),
            PROFILE,
            &channel.user_id,
            lt::FavoriteSource::Local,
            favorite,
            now,
        )?;
        Ok(())
    }

    /// Recordings of a channel, newest first: from Twitch when signed in,
    /// else those the library remembers.
    pub fn videos(&self, user_id: String) -> Result<Vec<TwitchVideo>> {
        if self.has_helix() {
            let q = tw::VideosQuery {
                first: Some(50),
                ..tw::VideosQuery::by_user(user_id.clone())
            };
            let page = self.call(|h| {
                let q = q.clone();
                async move { h.get_videos(&q).await }
            })?;
            let now = now_ms();
            let conn = self.db();
            for v in &page.items {
                tw::chapters::store::store_video(&conn, v, now)?;
            }
        }
        let query = lt::VideoQuery::default();
        let found = lt::channel_videos(&self.db(), PROFILE, &user_id, &query)?;
        Ok(found
            .into_iter()
            .map(|e| {
                let watched = e.progress.as_ref().is_some_and(|p| p.watched);
                let position = e.progress.map_or(0, |p| p.position_ms);
                TwitchVideo {
                    id: e.video.video_id,
                    title: e.video.title,
                    published_at_ms: Some(e.video.published_at_ms).filter(|t| *t > 0),
                    duration_ms: e.video.duration_ms,
                    views: e.video.view_count,
                    thumbnail_url: e.video.thumbnail_url.as_deref().and_then(image),
                    position_ms: if watched { 0 } else { position },
                    watched,
                }
            })
            .collect())
    }

    /// Chapters of a recording the library has stored.
    pub fn chapters(&self, video_id: String) -> Result<Vec<TwitchChapter>> {
        let conn = self.db();
        let mut out = Vec::new();
        for s in lt::segments(&conn, &lt::SegmentOwner::Video(video_id))? {
            if let Some(category) = lt::category(&conn, &s.game_id)? {
                out.push(TwitchChapter {
                    title: category.name,
                    start_ms: s.start_ms,
                });
            }
        }
        Ok(out)
    }

    // -- playback ------------------------------------------------------------

    /// Qualities of the live stream of `login`, the best first.
    pub fn play_live(&self, login: String) -> Result<Vec<TwitchQuality>> {
        #[cfg(pa_twitch_native)]
        {
            let target = tw::playback::PlaybackTarget::live(&login).map_err(TwitchError::failed)?;
            self.resolve(&target)
        }
        #[cfg(not(pa_twitch_native))]
        {
            let _ = login;
            Err(store_build())
        }
    }

    /// Qualities of a recording.
    pub fn play_video(&self, video_id: String) -> Result<Vec<TwitchQuality>> {
        #[cfg(pa_twitch_native)]
        {
            let target =
                tw::playback::PlaybackTarget::vod(&video_id).map_err(TwitchError::failed)?;
            self.resolve(&target)
        }
        #[cfg(not(pa_twitch_native))]
        {
            let _ = video_id;
            Err(store_build())
        }
    }

    /// Keeps the place in a recording.
    pub fn save_video_progress(
        &self,
        video_id: String,
        position_ms: u64,
        duration_ms: u64,
    ) -> Result<()> {
        let report = PositionReport {
            profile_id: PROFILE,
            key: MediaKey::TwitchVod { video_id },
            kind: pa_model::MediaKind::TwitchVod,
            position_ms,
            duration_ms: (duration_ms > 0).then_some(duration_ms),
        };
        progress::report_position(
            &mut self.db(),
            &mut LocalOnly::new("local"),
            &Thresholds::default(),
            &report,
            now_ms(),
        )?;
        Ok(())
    }
}

#[cfg(test)]
#[path = "twitch_tests.rs"]
mod tests;
