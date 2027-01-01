// SPDX-License-Identifier: MPL-2.0
//! Bodies of the server API (`docs/api/openapi.json`, tag `media` and
//! `auth`). Unknown fields are ignored and new enum values fall back, so a
//! newer server of the same major keeps working (ADR-0118).

use serde::{Deserialize, Serialize};

/// API versions of a server.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
pub struct ApiVersion {
    pub major: u32,
    pub minor: u32,
}

/// `GET /health`.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Health {
    /// `alpha-media`.
    pub service: String,
    /// Version of the server program.
    pub version: String,
    pub api: ApiVersion,
    /// No owner yet: the server waits to be set up (SRV-021). Older
    /// servers do not say; they count as set up.
    #[serde(default)]
    pub setup_required: bool,
    /// What the server learned from its channel's `releases.json`
    /// (PKG-001, API 1.12); absent on older servers and before the first
    /// check.
    #[serde(default)]
    pub compat: Option<ServerCompat>,
    /// How to reach the server from outside the home over iroh (SRV-013,
    /// API 1.14); absent while the owner has not turned it on.
    #[serde(default)]
    pub remote: Option<ServerRemote>,
}

/// `remote` of `/health`: what the app remembers at home to reach the
/// server from anywhere ([`crate::access::Target::node`]).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct ServerRemote {
    /// The server's iroh node id (its public key).
    pub node_id: String,
    /// `none` (direct paths only), `builtin`, `custom` (the owner's own
    /// relay) or `kinolune-plus` (our relay); empty from older servers.
    #[serde(default)]
    pub relay_mode: String,
    /// The relay to reach the server through: the server's built-in relay,
    /// the owner's own or ours ([`crate::access::Relay::Url`]); absent
    /// without one ([`crate::access::Relay::None`]).
    #[serde(default)]
    pub relay_url: Option<String>,
    /// Why the configured relay is not used (`kinolune_plus_inactive`).
    #[serde(default)]
    pub relay_unavailable: Option<String>,
}

/// `compat` of `/health`: the server's view of the current apps.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct ServerCompat {
    /// `compatible`, `update_server`, `ahead_of_apps` or `unknown`; new
    /// values may come.
    pub advice: String,
    /// The newest app release of the server's channel.
    #[serde(default)]
    pub app_version: Option<String>,
    /// When the manifest was read, Unix ms.
    #[serde(default)]
    pub checked_ms: Option<u64>,
}

/// `POST /api/v1/auth/setup`: the new owner, signed in.
#[derive(Clone, PartialEq, Eq, Deserialize)]
pub(crate) struct SetupResponse {
    pub tokens: Tokens,
}

/// Access and refresh tokens of a session.
#[derive(Clone, PartialEq, Eq, Deserialize)]
pub struct Tokens {
    pub access_token: String,
    /// Seconds the access token is valid.
    pub expires_in: u64,
    /// Single use: every exchange gives a new one.
    pub refresh_token: String,
    /// The paired device the session ends with; `None` also from a server
    /// before API 1.29.
    #[serde(default)]
    pub device_id: Option<String>,
}

impl std::fmt::Debug for Tokens {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Tokens")
            .field("expires_in", &self.expires_in)
            .finish_non_exhaustive()
    }
}

/// Kind of an item; unknown kinds from a newer server are `Other`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ItemKind {
    Movie,
    Show,
    Episode,
    Track,
    #[serde(other)]
    Other,
}

/// A library of the server.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Library {
    pub id: i64,
    pub name: String,
    /// `local` or another source kind.
    pub kind: String,
    #[serde(default)]
    pub movies: u64,
    #[serde(default)]
    pub shows: u64,
}

#[derive(Debug, Deserialize)]
pub(crate) struct Libraries {
    /// Stable id of the server (mDNS TXT `id`); empty from servers before
    /// API 1.2.
    #[serde(default)]
    pub(crate) server_id: String,
    pub(crate) libraries: Vec<Library>,
}

/// A copy of an item on a server (`MediaSource`).
#[derive(Debug, Clone, PartialEq, Eq, Hash, Deserialize)]
pub struct ItemSource {
    /// The server that has it.
    pub server_id: String,
    /// Library on that server.
    pub library_id: i64,
    /// Path inside the library.
    pub path: String,
    /// `<size>:<OSHash>` of the file, when the server knows it (API 1.20):
    /// equal on two servers for the same file.
    #[serde(default)]
    pub content_id: Option<String>,
}

/// A movie, show, episode or track.
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct Item {
    /// `m12`, `s3`, `e40`, `t7`.
    pub id: String,
    pub kind: ItemKind,
    pub title: String,
    #[serde(default)]
    pub original_title: Option<String>,
    #[serde(default)]
    pub year: Option<i64>,
    #[serde(default)]
    pub overview: Option<String>,
    #[serde(default)]
    pub show_id: Option<String>,
    #[serde(default)]
    pub season: Option<i64>,
    #[serde(default)]
    pub episode: Option<i64>,
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default)]
    pub album: Option<String>,
    pub library_id: i64,
    /// Path of its file inside the library.
    pub path: String,
    #[serde(default)]
    pub duration_ms: Option<i64>,
    #[serde(default)]
    pub tmdb_id: Option<i64>,
    #[serde(default)]
    pub added_ms: Option<i64>,
    #[serde(default)]
    pub has_poster: bool,
    #[serde(default)]
    pub has_backdrop: bool,
    #[serde(default = "one")]
    pub versions: u32,
    /// Globally unique id `<server_id>:<id>`; empty from servers before
    /// API 1.2 (use [`Item::global_id`]).
    #[serde(default)]
    pub uid: String,
    /// Where the item is stored; several entries once catalogs of several
    /// servers are merged ([`crate::union`]).
    #[serde(default)]
    pub sources: Vec<ItemSource>,
}

impl Item {
    /// The global id of the item: [`Item::uid`], or built from the id of
    /// the server it came from.
    #[must_use]
    pub fn global_id(&self, server_id: &str) -> String {
        if self.uid.is_empty() {
            format!("{server_id}:{}", self.id)
        } else {
            self.uid.clone()
        }
    }
}

fn one() -> u32 {
    1
}

/// A page of items.
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct ItemPage {
    pub items: Vec<Item>,
    pub total: u64,
    pub offset: u64,
}

/// An id of a work at a provider.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct ProviderId {
    /// `tmdb`, `imdb`, `tvdb`, `anidb`, …
    pub provider: String,
    /// `movie`, `tv`, or empty.
    #[serde(default)]
    pub kind: String,
    pub id: String,
}

/// A person of the cast or crew.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Person {
    pub name: String,
    #[serde(default)]
    pub character: Option<String>,
    #[serde(default)]
    pub job: Option<String>,
}

/// An average rating, 0–10.
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct Rating {
    pub provider: String,
    pub value: f64,
    #[serde(default)]
    pub votes: Option<i64>,
}

/// An item with its details.
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct Details {
    pub item: Item,
    #[serde(default)]
    pub genres: Vec<String>,
    #[serde(default)]
    pub runtime_ms: Option<i64>,
    #[serde(default)]
    pub has_logo: bool,
    #[serde(default)]
    pub ratings: Vec<Rating>,
    #[serde(default)]
    pub provider_ids: Vec<ProviderId>,
    #[serde(default)]
    pub people: Vec<Person>,
    /// Shows: the episodes.
    #[serde(default)]
    pub episodes: Vec<Item>,
}

#[derive(Debug, Deserialize)]
pub(crate) struct Search {
    pub(crate) items: Vec<Item>,
}

/// Image of an item.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ImageKind {
    Poster,
    Backdrop,
    Logo,
}

impl ImageKind {
    /// Path segment.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Poster => "poster",
            Self::Backdrop => "backdrop",
            Self::Logo => "logo",
        }
    }
}

/// Which items to list.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum ListKind {
    #[default]
    Movies,
    Shows,
}

/// Sort of an item list.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Sort {
    #[default]
    Title,
    Year,
    Added,
}

/// `GET /api/v1/items` options.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ItemQuery {
    pub kind: ListKind,
    /// Only this library.
    pub library: Option<i64>,
    pub sort: Sort,
    pub descending: bool,
    pub offset: u64,
    /// Page size; `0` is the server default (100).
    pub limit: u64,
}

impl ItemQuery {
    pub(crate) fn to_query(self) -> String {
        let mut q = vec![
            format!(
                "kind={}",
                match self.kind {
                    ListKind::Movies => "movie",
                    ListKind::Shows => "show",
                }
            ),
            format!(
                "sort={}",
                match self.sort {
                    Sort::Title => "title",
                    Sort::Year => "year",
                    Sort::Added => "added",
                }
            ),
            format!("desc={}", self.descending),
            format!("offset={}", self.offset),
        ];
        if let Some(l) = self.library {
            q.push(format!("library={l}"));
        }
        if self.limit > 0 {
            q.push(format!("limit={}", self.limit));
        }
        q.join("&")
    }
}

/// What a file is, as the server recognized it.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct FileWork {
    /// `movie`, `show` or `anime`.
    pub kind: String,
    pub title: String,
    #[serde(default)]
    pub year: Option<i64>,
    #[serde(default)]
    pub provider_ids: Vec<ProviderId>,
}

impl FileWork {
    /// A movie (not a show or anime series).
    pub fn is_movie(&self) -> bool {
        self.kind == "movie"
    }
}

/// An episode a file plays.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
pub struct FileEpisode {
    #[serde(default)]
    pub season: Option<i64>,
    #[serde(default)]
    pub episode: Option<i64>,
}

/// A media file of a library.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct File {
    pub id: i64,
    /// Path inside the library, without a leading `/`.
    pub path: String,
    pub size: u64,
    #[serde(default)]
    pub modified_ms: Option<i64>,
    #[serde(default)]
    pub duration_ms: Option<i64>,
    /// OSHash, when the server knows it (API 1.20).
    #[serde(default)]
    pub oshash: Option<String>,
    #[serde(default)]
    pub work: Option<FileWork>,
    #[serde(default)]
    pub episodes: Vec<FileEpisode>,
}

/// A stream link of a file (SRV-007): a short-lived URL a player opens
/// without other credentials.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct StreamLink {
    /// Path on the server (`/api/v1/stream/<token>/<name>`); see
    /// [`Client::stream_url`](crate::Client::stream_url) for the full URL.
    pub url: String,
    /// When it stops working, Unix ms.
    pub expires_ms: i64,
    pub size: u64,
    pub content_type: String,
}

/// Trickplay previews of a file on the server (SRV-024).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct TrickplayInfo {
    /// `searching`, `generating`, `ready` or `unavailable`.
    pub state: String,
    /// `sidecar_bif`, `jellyfin`, `cache` or `generated`.
    #[serde(default)]
    pub origin: Option<String>,
    /// Time between thumbnails, ms.
    #[serde(default)]
    pub interval_ms: Option<u64>,
    #[serde(default)]
    pub done: Option<u64>,
    #[serde(default)]
    pub total: Option<u64>,
    /// Why there are none.
    #[serde(default)]
    pub reason: Option<String>,
}

/// One trickplay preview from the server (SRV-024).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrickplayFrame {
    /// A JPEG: the thumbnail, or a Jellyfin sheet to crop.
    pub jpeg: Vec<u8>,
    /// The thumbnail's time, ms.
    pub position_ms: u64,
    /// The tile inside a sheet: `(x, y, width, height)`.
    pub crop: Option<(u32, u32, u32, u32)>,
    /// Equal ids, equal images (a client may keep a decoded sheet).
    pub image_id: Option<u64>,
}

/// The optimized copy of a file for download at one bit rate (SRV-012).
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct OptimizedCopy {
    pub file_id: i64,
    /// `4000` or `8000`.
    pub bitrate_kbps: u32,
    /// `ready`, `queued`, `running`, `paused`, `retrying`, `failed` or
    /// `none`; see [`OptimizedCopy::is_ready`].
    pub state: String,
    /// 0.0..=1.0 while the server makes it.
    #[serde(default)]
    pub progress: Option<f64>,
    /// Size of a ready copy, bytes.
    #[serde(default)]
    pub size: Option<u64>,
    /// About how large it will be, bytes.
    #[serde(default)]
    pub estimated_size: Option<u64>,
    /// The server job making it.
    #[serde(default)]
    pub job_id: Option<i64>,
    /// Why making it failed.
    #[serde(default)]
    pub error: Option<String>,
}

impl OptimizedCopy {
    /// The copy can be downloaded.
    #[must_use]
    pub fn is_ready(&self) -> bool {
        self.state == "ready"
    }

    /// Making it failed (see `error`).
    #[must_use]
    pub fn is_failed(&self) -> bool {
        self.state == "failed"
    }
}

/// Both optimized copies of a file.
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub(crate) struct OptimizedList {
    pub copies: Vec<OptimizedCopy>,
}

/// A page of files.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct FilePage {
    pub files: Vec<File>,
    #[serde(default)]
    pub next: Option<i64>,
}

/// Subtitles, NFO or art next to the media.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Sidecar {
    pub id: i64,
    pub path: String,
    /// `subtitle`, `nfo`, `art`.
    pub role: String,
    /// 0 when unknown.
    #[serde(default)]
    pub size: u64,
}

/// A page of sidecars.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct SidecarPage {
    pub sidecars: Vec<Sidecar>,
    #[serde(default)]
    pub next: Option<i64>,
}

/// Playback state of one item.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Progress {
    pub media_key: String,
    pub kind: String,
    pub position_ms: u64,
    #[serde(default)]
    pub duration_ms: Option<u64>,
    pub watched: bool,
    pub updated_ms: i64,
    pub device_id: String,
}

#[derive(Debug, Deserialize)]
pub(crate) struct ProgressList {
    pub(crate) items: Vec<Progress>,
}

/// A position report or a "watched" mark.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct ProgressUpdate {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub position_ms: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub watched: Option<bool>,
}

/// The media profile of the signed-in user.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Profile {
    pub id: i64,
    pub user_id: String,
    pub name: String,
}

/// An account to pick on a device.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Account {
    pub id: String,
    pub name: String,
    /// `admin` or `member`.
    pub role: String,
    #[serde(default)]
    pub has_pin: bool,
}

#[derive(Debug, Deserialize)]
pub(crate) struct Accounts {
    pub(crate) users: Vec<Account>,
}

// --- playback (SRV-008) -------------------------------------------------------------

/// What a player can open, for `POST /api/v1/files/{id}/playback`.
/// Names are FFmpeg's: containers `mkv`, `mp4`, `webm`, `ts`, `avi`,
/// `mov`; video `h264`, `hevc`, `av1`, `vp9`; audio `aac`, `ac3`, `eac3`,
/// `dts`, `truehd`, `flac`, `opus`, `mp3`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct ClientProfile {
    pub containers: Vec<String>,
    pub video_codecs: Vec<String>,
    pub audio_codecs: Vec<String>,
    /// Tallest picture the device shows.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_height: Option<u32>,
    /// Highest bit rate the connection carries, kbit/s.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_bitrate_kbps: Option<u32>,
}

fn names(list: &[&str]) -> Vec<String> {
    list.iter().map(|s| (*s).to_owned()).collect()
}

impl ClientProfile {
    /// The app's own players (libmpv, FFmpeg): every common format.
    #[must_use]
    pub fn libmpv() -> Self {
        Self {
            containers: names(&[
                "mkv", "mp4", "mov", "webm", "ts", "avi", "mpeg", "flv", "ogg",
            ]),
            video_codecs: names(&[
                "h264",
                "hevc",
                "av1",
                "vp9",
                "vp8",
                "mpeg2video",
                "mpeg4",
                "vc1",
            ]),
            audio_codecs: names(&[
                "aac",
                "ac3",
                "eac3",
                "dts",
                "truehd",
                "flac",
                "opus",
                "mp3",
                "vorbis",
                "pcm_s16le",
                "pcm_s24le",
                "alac",
            ]),
            max_height: None,
            max_bitrate_kbps: None,
        }
    }

    /// AVPlayer (Apple TV, iPhone): MP4 or MOV with H.264 or HEVC, AAC,
    /// AC-3 or E-AC-3.
    #[must_use]
    pub fn avplayer() -> Self {
        Self {
            containers: names(&["mp4", "mov"]),
            video_codecs: names(&["h264", "hevc"]),
            audio_codecs: names(&["aac", "ac3", "eac3", "alac", "mp3"]),
            max_height: None,
            max_bitrate_kbps: None,
        }
    }

    /// A browser or a Chromecast: MP4, H.264, AAC, up to 1080p.
    #[must_use]
    pub fn browser() -> Self {
        Self {
            containers: names(&["mp4"]),
            video_codecs: names(&["h264"]),
            audio_codecs: names(&["aac", "mp3"]),
            max_height: Some(1080),
            max_bitrate_kbps: None,
        }
    }
}

/// How the server serves a file.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PlaybackMethod {
    /// The file itself (a stream link, SRV-007).
    DirectPlay,
    /// The same streams in HLS.
    Remux,
    /// HLS with re-encoded video or audio.
    Transcode,
    /// A method of a newer server.
    #[serde(other)]
    Other,
}

/// How to play a file: `url` is a stream link or an HLS playlist.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Playback {
    pub method: PlaybackMethod,
    /// Path on the server (see [`Client::stream_url`](crate::Client::stream_url)).
    pub url: String,
    /// When `url` stops working, Unix ms.
    pub expires_ms: i64,
    pub content_type: String,
    /// Why the file is not played directly (`container`, `video_codec`, …).
    #[serde(default)]
    pub reasons: Vec<String>,
    #[serde(default)]
    pub duration_ms: Option<u64>,
    /// The subtitle stream a transcode keeps as text (API 1.25).
    #[serde(default)]
    pub subtitle_stream: Option<u32>,
    /// The subtitle stream that is drawn into the video: it is pictures.
    #[serde(default)]
    pub drawn_subtitle_stream: Option<u32>,
    /// Audio streams of the file (API 1.28).
    #[serde(default)]
    pub audio_streams: Option<u32>,
    /// Subtitle streams of the file (API 1.28).
    #[serde(default)]
    pub subtitle_streams: Option<u32>,
}

/// What a metadata provider said, as the server keeps it (SRV-032).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct ProviderAnswer {
    /// The question, without credentials: the same on every device.
    pub key: String,
    pub body: String,
    /// When the provider said it, Unix seconds.
    pub fetched_at: u64,
    /// When to ask it again, Unix seconds.
    pub expires_at: u64,
}

// --- the disc in a drive of the server (PLAY-020) --------------------------

/// A file a title of a disc plays.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct DiscClip {
    pub name: String,
    #[serde(default)]
    pub size: u64,
    /// Length of the part that plays; `None`: the whole clip.
    #[serde(default)]
    pub length_ms: Option<u64>,
}

/// An audio or subtitle stream of a title.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct DiscTrack {
    /// `audio` or `subtitle`.
    pub kind: String,
    pub id: u16,
    #[serde(default)]
    pub codec: String,
    #[serde(default)]
    pub language: String,
}

/// The film of a disc or an extra.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct DiscTitle {
    pub id: String,
    #[serde(default)]
    pub duration_ms: u64,
    /// The clips to play back to back for each angle.
    pub angles: Vec<Vec<DiscClip>>,
    #[serde(default)]
    pub chapters_ms: Vec<u64>,
    #[serde(default)]
    pub streams: Vec<DiscTrack>,
    #[serde(default)]
    pub uhd: bool,
    #[serde(default)]
    pub is_3d: bool,
}

/// A disc in a drive of the server.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Disc {
    /// The same every time the disc is put in.
    pub id: String,
    #[serde(default)]
    pub name: String,
    /// `bluray`, `dvd` or `audio_cd`.
    pub kind: String,
    /// `aacs`, `bdplus` or `css`: protected, does not play.
    #[serde(default)]
    pub protection: Option<String>,
    #[serde(default)]
    pub main: Option<DiscTitle>,
    #[serde(default)]
    pub extras: Vec<DiscTitle>,
}

#[derive(Debug, Deserialize)]
pub(crate) struct DiscList {
    pub discs: Vec<Disc>,
}
