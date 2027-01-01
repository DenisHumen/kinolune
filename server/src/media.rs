// SPDX-License-Identifier: MPL-2.0
//! Media API (SRV-006, ADR-0185): the server's libraries for the household's
//! signed-in devices.
//!
//! - **Libraries** are the sources of the server's library database
//!   (`library.sqlite3`, the same schema as the app); **items** are the
//!   movies, shows and episodes of [`pa_catalog::Catalog`], the same views
//!   the app builds for its own sources (mode A), so a client shows them
//!   the same way.
//! - **Details** add genres, runtime, ratings, provider ids, cast and, for a
//!   show, its episodes.
//! - **Images** — poster, backdrop and logo of an item — come from the
//!   server's image cache ([`pa_imagecache`]): provider artwork is fetched
//!   once and kept on the server; `width` picks the smallest provider size
//!   variant that covers it (TMDB `w92`…`w780`, `w300`/`w780`/`w1280`), so a
//!   grid of posters does not download full-size art. Art stored next to
//!   the media (`poster.jpg`) is served as it is (no decoding on the
//!   server).
//! - **Search** — the FTS5 search of the library.
//! - **Files** — the media files of a library with what the server
//!   recognized (work, provider ids, episodes) and the sidecars next to
//!   them (subtitles, NFO, art), page by page, and their bytes with HTTP
//!   `Range`, only by id and only inside the library's root folder. This
//!   is what `pa-remote` mirrors into a client's library.
//! - **Progress** — positions and "watched" marks of the signed-in user.
//!   Every account has its own media profile in the library database
//!   ([`profile_of`]); the `media_key` is the stable sync key of
//!   `pa-model` (`tmdb:movie:603`, `file:<fingerprint>`, …).
//!
//! Everything needs an access token of a signed-in user (password or PIN);
//! a device session alone is refused with 403 until somebody picks a
//! profile. Responses carry `Cache-Control: private`.

use std::io::SeekFrom;
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;

use axum::Extension;
use axum::body::{Body, Bytes};
use axum::extract::{Path as UrlPath, Query, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Json, Response};
use pa_catalog::{Catalog, Item, ItemKind, ItemRef, LibraryQuery, SortField};
use pa_imagecache::{CacheOptions, ImageCache};
use pa_library::progress::{self, PositionReport, Thresholds};
use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_model::{MediaKey, PlaybackItem};
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncReadExt, AsyncSeekExt};
use utoipa::{IntoParams, ToSchema};

use crate::activity::{Activity, ActivityGuard, ActivityKind};
use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal, Scope};
use crate::sync::Hub;
use crate::{Error, Library};

/// Image cache directory inside the data directory.
pub const IMAGE_CACHE_DIR: &str = "cache/images";
/// Largest page of items or files.
pub const MAX_PAGE: usize = 500;
/// Default page of items or files.
pub const DEFAULT_PAGE: usize = 100;
/// Largest search result.
pub const MAX_SEARCH: usize = 100;
/// Read size of a file stream.
const CHUNK: usize = 256 * 1024;
/// Prefix of the library profile of an account (`profiles.sync_id`).
pub(crate) const PROFILE_PREFIX: &str = "srv-user-";

/// The media side of the server: the library views and the image cache.
#[derive(Clone)]
pub struct Media {
    catalog: Arc<Catalog>,
    images: Arc<ImageCache>,
    /// Stable id of this server (the sync hub id, mDNS TXT `id`): the
    /// namespace of item ids across servers (SRV-022).
    server_id: Arc<str>,
    /// Signs and checks the short-lived stream links (SRV-007).
    streams: crate::stream::Streams,
    /// Folders the last scans had no rights to read (SRV-028).
    closed: crate::places::Closed,
    chosen: Roots,
}

/// Which library folders may be served from (SRV-028).
#[derive(Debug, Clone, Default)]
pub(crate) struct Roots {
    /// Folders of the config file: the word of the owner, links and all.
    config: Arc<std::sync::OnceLock<Vec<PathBuf>>>,
}

impl Roots {
    /// Whether the folder of `s` is no longer the one that was chosen.
    pub(crate) fn moved(&self, s: &pa_catalog::Source) -> bool {
        s.local_root.as_deref().is_some_and(|root| {
            crate::places::is_moved(root)
                && !self
                    .config
                    .get()
                    .is_some_and(|c| c.iter().any(|p| p == root))
        })
    }

    /// The folder of library `id`, if files of it may be given out.
    pub(crate) fn of(&self, sources: &[pa_catalog::Source], id: i64) -> Option<PathBuf> {
        let s = sources.iter().find(|s| s.id == id)?;
        if self.moved(s) {
            return None;
        }
        s.local_root.clone()
    }
}

/// Scans, the watcher and hashing reach the folders through this: one that is
/// a link to elsewhere now is not read, like a disk that is not here.
impl pa_catalog::Connector for Roots {
    fn connect(
        &self,
        source: &pa_catalog::Source,
    ) -> Result<Arc<dyn pa_vfs::Vfs>, pa_catalog::Error> {
        if self.moved(source) {
            return Err(pa_catalog::Error::Io(crate::libraries::MOVED.to_owned()));
        }
        // SRV-030: the keeper changes the folders, where there is one.
        #[cfg(unix)]
        if let (Some(root), Some(socket)) = (
            &source.local_root,
            std::env::var_os(crate::keeper::ENV_SOCKET),
        ) {
            let kept = crate::keeper::KeptFs::new(root, Path::new(&socket))
                .map_err(|e| pa_catalog::Error::Io(e.to_string()))?;
            return Ok(Arc::new(kept));
        }
        pa_catalog::LocalConnector.connect(source)
    }
}

impl Media {
    /// Opens the catalog on the library database at `library_path` and the
    /// image cache in `data_dir/cache/images`.
    pub fn open(library_path: &Path, data_dir: &Path) -> Result<Self, Error> {
        let catalog =
            Catalog::open(library_path).map_err(|e| Error::Media(format!("library views: {e}")))?;
        let fetcher = Arc::new(pa_imagecache::UreqFetcher::new(concat!(
            "Kinolune-Server/",
            env!("CARGO_PKG_VERSION")
        )));
        let images = ImageCache::open(
            data_dir.join(IMAGE_CACHE_DIR),
            CacheOptions::default(),
            fetcher,
        )
        .map_err(|e| Error::Media(format!("image cache: {e}")))?;
        let chosen = Roots::default();
        catalog.set_connector(Arc::new(chosen.clone()));
        Ok(Self {
            catalog: Arc::new(catalog),
            images: Arc::new(images),
            server_id: Arc::from(""),
            streams: crate::stream::Streams::new(),
            closed: crate::places::Closed::default(),
            chosen,
        })
    }

    /// Sets the stable id of this server ([`crate::Server::server_id`]).
    #[must_use]
    pub fn with_server_id(mut self, server_id: &str) -> Self {
        self.server_id = Arc::from(server_id);
        self
    }

    /// The stable id of this server.
    pub fn server_id(&self) -> &str {
        &self.server_id
    }

    /// How long a stream link stays valid (default
    /// [`crate::stream::STREAM_TTL`]).
    #[must_use]
    pub fn with_stream_ttl(mut self, ttl: std::time::Duration) -> Self {
        self.streams = self.streams.with_ttl(ttl);
        self
    }

    pub(crate) fn streams(&self) -> &crate::stream::Streams {
        &self.streams
    }

    /// Which library folders may be served from.
    pub(crate) fn chosen(&self) -> Roots {
        self.chosen.clone()
    }

    /// Folders the last scan of each library had no rights to read.
    pub fn closed(&self) -> &crate::places::Closed {
        &self.closed
    }

    fn item(&self, i: Known) -> MediaItem {
        MediaItem::new(i, &self.server_id)
    }

    /// The library views (scans and tests add sources through it).
    pub fn catalog(&self) -> &Arc<Catalog> {
        &self.catalog
    }

    /// Makes every folder of `libraries` a local source of the library
    /// (by path; the name follows the config) and returns their ids. The
    /// scans are [`crate::libraries`] (SRV-005). Blocks.
    pub fn add_config_libraries(
        &self,
        libraries: &[crate::config::LibraryConfig],
    ) -> Result<Vec<i64>, pa_catalog::Error> {
        let _ = self
            .chosen
            .config
            .set(libraries.iter().map(|l| l.path.clone()).collect());
        let existing = self.catalog.sources()?;
        let mut ids = Vec::new();
        for lib in libraries {
            let path = lib.path.to_string_lossy();
            let found = existing
                .iter()
                .find(|s| s.kind == "local" && s.local_root.as_deref() == Some(lib.path.as_path()));
            let id = found.map(|s| s.id);
            if found.is_some_and(|s| s.name == lib.name) {
                ids.extend(id);
                continue;
            }
            ids.push(
                self.catalog
                    .add_source(id, "local", &lib.name, &path, None)?
                    .id,
            );
        }
        Ok(ids)
    }

    pub(crate) async fn run<T, F>(&self, f: F) -> Result<T, AuthError>
    where
        T: Send + 'static,
        F: FnOnce(&Catalog) -> Result<T, pa_catalog::Error> + Send + 'static,
    {
        let catalog = Arc::clone(&self.catalog);
        tokio::task::spawn_blocking(move || f(&catalog))
            .await
            .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
            .map_err(catalog_error)
    }
}

pub(crate) fn catalog_error(e: pa_catalog::Error) -> AuthError {
    match e {
        pa_catalog::Error::Invalid(_) => AuthError::Invalid(e.to_string()),
        pa_catalog::Error::NotFound(_) => AuthError::NotFound("no such item"),
        other => AuthError::Internal(other.to_string()),
    }
}

/// The caller must be a signed-in user, not a bare device session.
pub(crate) fn user(who: Option<Extension<Principal>>) -> Result<Principal, AuthError> {
    let Some(Extension(p)) = who else {
        return Err(AuthError::Unauthorized("sign-in required"));
    };
    if p.scope == Scope::Device || p.user_id.is_none() {
        return Err(AuthError::Forbidden(
            "a device session cannot browse: pick a profile first",
        ));
    }
    Ok(p)
}

/// A page of a listing with its mark (SRV-032). The same page as `headers`
/// name goes as `304` without a body; else packed, if the client takes it.
fn marked<T: Serialize>(headers: &HeaderMap, page: &T) -> Result<Response, AuthError> {
    use std::io::Write as _;

    use sha2::{Digest as _, Sha256};

    let internal = |e: String| AuthError::Internal(format!("listing: {e}"));
    let mut body = serde_json::to_vec(page).map_err(|e| internal(e.to_string()))?;
    let mark = Sha256::digest(&body)
        .iter()
        .take(16)
        .fold(String::new(), |s, b| format!("{s}{b:02x}"));
    // Weak: the packed and the plain page are one.
    let etag = format!("W/\"{mark}\"");
    let named = |name, value: &str| {
        headers
            .get_all(name)
            .iter()
            .filter_map(|v| v.to_str().ok())
            .flat_map(|v| v.split(','))
            .any(|v| v.split(';').next().is_some_and(|v| v.trim() == value))
    };
    let mut response = if named(header::IF_NONE_MATCH, &etag) {
        StatusCode::NOT_MODIFIED.into_response()
    } else {
        let packed = named(header::ACCEPT_ENCODING, "gzip") && body.len() > 1024;
        if packed {
            let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
            gz.write_all(&body).map_err(|e| internal(e.to_string()))?;
            body = gz.finish().map_err(|e| internal(e.to_string()))?;
        }
        let mut response = body.into_response();
        let h = response.headers_mut();
        h.insert(
            header::CONTENT_TYPE,
            HeaderValue::from_static("application/json"),
        );
        if packed {
            h.insert(header::CONTENT_ENCODING, HeaderValue::from_static("gzip"));
        }
        response
    };
    let h = response.headers_mut();
    h.insert(header::VARY, HeaderValue::from_static("Accept-Encoding"));
    if let Ok(etag) = HeaderValue::from_str(&etag) {
        h.insert(header::ETAG, etag);
    }
    Ok(private(response))
}

/// Where the next page starts: after the last entry of a full page, else at
/// `until`, if there is something behind it.
fn next_page(last: Option<i64>, more: bool, until: i64, behind: bool) -> Option<i64> {
    if more { last } else { behind.then_some(until) }
}

pub(crate) fn private(mut response: Response) -> Response {
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("private"));
    response
}

// --- types --------------------------------------------------------------------

/// Kind of an item.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum MediaKind {
    /// A movie.
    Movie,
    /// A show or an anime series: a group of episodes.
    Show,
    /// An episode of a show.
    Episode,
    /// A music track.
    Track,
}

impl From<ItemKind> for MediaKind {
    fn from(k: ItemKind) -> Self {
        match k {
            ItemKind::Movie => Self::Movie,
            ItemKind::Show => Self::Show,
            ItemKind::Episode => Self::Episode,
            ItemKind::Track => Self::Track,
        }
    }
}

/// A library of the server.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaLibrary {
    /// Library id.
    pub id: i64,
    /// Name shown to people.
    pub name: String,
    /// Where it is: `local` (a folder of the server) or another source
    /// kind; clients treat unknown values as `local`.
    pub kind: String,
    /// Movies in it.
    pub movies: u64,
    /// Shows in it.
    pub shows: u64,
}

/// The libraries of the server.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaLibraries {
    /// Stable id of this server (the same as mDNS TXT `id`); never changes
    /// for the life of its data folder.
    pub server_id: String,
    /// Libraries in display order.
    pub libraries: Vec<MediaLibrary>,
}

/// A movie, show, episode or track.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaItem {
    /// Item id: `m<n>` movie, `s<n>` show, `e<n>` episode, `t<n>` track.
    pub id: String,
    /// Kind.
    pub kind: MediaKind,
    /// Title in the library's language.
    pub title: String,
    /// Original title.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub original_title: Option<String>,
    /// Release year.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub year: Option<i64>,
    /// Plot.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub overview: Option<String>,
    /// Episodes: id of the show.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub show_id: Option<String>,
    /// Episodes: season number (0 = specials).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub season: Option<i64>,
    /// Episodes: episode number.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub episode: Option<i64>,
    /// Tracks: artist.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub artist: Option<String>,
    /// Tracks: album.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub album: Option<String>,
    /// Library of its file.
    pub library_id: i64,
    /// Path of its file inside the library (shows: the show folder).
    pub path: String,
    /// Duration, ms.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<i64>,
    /// TMDB id, when recognized.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tmdb_id: Option<i64>,
    /// When it was added, Unix ms.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub added_ms: Option<i64>,
    /// `GET /api/v1/items/{id}/images/poster` has an image.
    pub has_poster: bool,
    /// `GET /api/v1/items/{id}/images/backdrop` has an image.
    pub has_backdrop: bool,
    /// Versions of a movie or episode (4K, 1080p, …); 1 otherwise.
    pub versions: u32,
    /// Globally unique id: `<server_id>:<id>`. Clients that merge several
    /// servers key items by it (SRV-022).
    pub uid: String,
    /// Where the item is stored. One entry today; a client that merges
    /// several servers joins the entries of one work and drops those of
    /// servers that are offline.
    pub sources: Vec<MediaSource>,
}

/// A copy of an item on a server.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct MediaSource {
    /// The server that has it.
    pub server_id: String,
    /// Library on that server.
    pub library_id: i64,
    /// Path inside the library (shows: the show folder).
    pub path: String,
    /// What the file is (`<size>:<OSHash>`), when the scan has hashed it:
    /// equal on two servers for the same file. Movies and episodes.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub content_id: Option<String>,
}

/// An item with the [`content_id`](MediaSource::content_id) of its file.
type Known = (Item, Option<String>);

fn known(catalog: &Catalog, items: Vec<Item>) -> Result<Vec<Known>, pa_catalog::Error> {
    items
        .into_iter()
        .map(|i| {
            let id = catalog.content_id(&i)?;
            Ok((i, id))
        })
        .collect()
}

impl MediaItem {
    fn new((i, content_id): Known, server_id: &str) -> Self {
        let id = i.id.to_string();
        let path = i.rel_path.trim_start_matches('/').to_owned();
        Self {
            uid: format!("{server_id}:{id}"),
            sources: vec![MediaSource {
                server_id: server_id.to_owned(),
                library_id: i.source_id,
                path: path.clone(),
                content_id,
            }],
            id,
            kind: i.kind.into(),
            title: i.title,
            original_title: i.original_title,
            year: i.year,
            overview: i.overview,
            show_id: i.show_id.map(|s| s.to_string()),
            season: i.season,
            episode: i.episode,
            artist: i.artist,
            album: i.album,
            library_id: i.source_id,
            path,
            duration_ms: i.duration_ms,
            tmdb_id: i.tmdb_id,
            added_ms: i.added_at_ms,
            has_poster: i.poster_url.is_some() || i.local_poster.is_some(),
            has_backdrop: i.backdrop_url.is_some(),
            versions: i.version_count,
        }
    }
}

/// A page of items.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaItemPage {
    /// Items of this page.
    pub items: Vec<MediaItem>,
    /// Matching items in total (all pages).
    pub total: u64,
    /// Offset of the first item of this page.
    pub offset: u64,
}

/// An id of a work at a provider.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct ProviderId {
    /// `tmdb`, `imdb`, `tvdb`, `anidb`, …
    pub provider: String,
    /// Entity type at the provider (`movie`, `tv`); empty if none.
    pub kind: String,
    /// The id.
    pub id: String,
}

/// A person of the cast or crew.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaPerson {
    /// Name.
    pub name: String,
    /// Actors: the character.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub character: Option<String>,
    /// Crew: the job.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub job: Option<String>,
}

/// An average rating, 0–10.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaRating {
    /// Provider (`tmdb`, …).
    pub provider: String,
    /// Value, 0–10.
    pub value: f64,
    /// Number of votes.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub votes: Option<i64>,
}

/// An item with its details.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaDetails {
    /// The item.
    pub item: MediaItem,
    /// Genres.
    pub genres: Vec<String>,
    /// Runtime from the provider, ms.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub runtime_ms: Option<i64>,
    /// `GET /api/v1/items/{id}/images/logo` has an image.
    pub has_logo: bool,
    /// Ratings.
    pub ratings: Vec<MediaRating>,
    /// Ids at providers.
    pub provider_ids: Vec<ProviderId>,
    /// Cast first, then crew.
    pub people: Vec<MediaPerson>,
    /// Shows: the episodes, in season and episode order.
    pub episodes: Vec<MediaItem>,
}

/// Search results.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaSearch {
    /// Best first.
    pub items: Vec<MediaItem>,
}

/// What a file is, as the server recognized it.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct FileWork {
    /// `movie`, `show` or `anime`.
    pub kind: String,
    /// Title.
    pub title: String,
    /// Year.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub year: Option<i64>,
    /// Ids at providers.
    pub provider_ids: Vec<ProviderId>,
}

/// An episode a file plays (several for a multi-episode file).
#[derive(Debug, Clone, Copy, Serialize, ToSchema)]
pub struct FileEpisode {
    /// Season number (0 = specials).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub season: Option<i64>,
    /// Episode number.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub episode: Option<i64>,
}

/// A file of a library.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaFile {
    /// File id (for `GET /api/v1/files/{id}`).
    pub id: i64,
    /// Path inside the library, `/`-separated, without a leading `/`.
    pub path: String,
    /// Size in bytes.
    pub size: u64,
    /// Modification time, Unix ms.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub modified_ms: Option<i64>,
    /// Duration, ms, when probed.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<i64>,
    /// OSHash (OpenSubtitles hash: the size and 64 KiB of each end, 16 hex
    /// digits), once the scan has computed it. A client that has the same
    /// file from elsewhere knows it by this without reading it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub oshash: Option<String>,
    /// What the file is, when recognized.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub work: Option<FileWork>,
    /// Episodes of the file, in order.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub episodes: Vec<FileEpisode>,
}

/// A file next to the media: subtitles, NFO, art.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaSidecar {
    /// Sidecar id (for `GET /api/v1/sidecars/{id}`).
    pub id: i64,
    /// Path inside the library, `/`-separated, without a leading `/`.
    pub path: String,
    /// `subtitle`, `nfo` or `art`; clients treat unknown values as files.
    pub role: String,
    /// Size in bytes when known at scan time, else 0.
    pub size: u64,
}

/// A page of sidecars.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaSidecarPage {
    /// Sidecars by id.
    pub sidecars: Vec<MediaSidecar>,
    /// Pass as `after` for the next page; absent on the last page.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next: Option<i64>,
}

/// A page of files.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaFilePage {
    /// Files by id.
    pub files: Vec<MediaFile>,
    /// Pass as `after` for the next page; absent on the last page.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next: Option<i64>,
}

/// Playback state of one item for the signed-in user.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaProgress {
    /// Stable media key (`tmdb:movie:603`, `file:<hex>`, …).
    pub media_key: String,
    /// `movie`, `episode`, `track`, `video`, …
    pub kind: String,
    /// Position, ms.
    pub position_ms: u64,
    /// Duration, ms.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<u64>,
    /// Watched to the end.
    pub watched: bool,
    /// Last change, Unix ms.
    pub updated_ms: i64,
    /// Device of the last change.
    pub device_id: String,
}

impl From<PlaybackItem> for MediaProgress {
    fn from(p: PlaybackItem) -> Self {
        Self {
            media_key: p.media_key.to_string(),
            kind: progress::kind_str(p.source_type).to_owned(),
            position_ms: p.position_ms,
            duration_ms: p.duration_ms,
            watched: p.watched,
            updated_ms: p.updated_at_ms,
            device_id: p.device_id,
        }
    }
}

/// Playback history of the signed-in user.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaProgressList {
    /// Latest change first.
    pub items: Vec<MediaProgress>,
}

/// A position report or a "watched" mark.
#[derive(Debug, Clone, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ProgressUpdate {
    /// New position, ms.
    #[serde(default)]
    pub position_ms: Option<u64>,
    /// Duration, ms; absent keeps the stored one.
    #[serde(default)]
    pub duration_ms: Option<u64>,
    /// `true` marks watched, `false` clears the mark (and the position).
    #[serde(default)]
    pub watched: Option<bool>,
}

/// The media profile of the signed-in user.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct MediaProfile {
    /// Id of the profile in the server's library.
    pub id: i64,
    /// The account it belongs to.
    pub user_id: String,
    /// Name (the account's name).
    pub name: String,
}

// --- queries ------------------------------------------------------------------

/// Sort of an item list.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum ItemSort {
    /// By title (default).
    #[default]
    Title,
    /// By year.
    Year,
    /// Newest first with `desc`.
    Added,
}

/// Which items to list.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum ListKind {
    /// Movies (default).
    #[default]
    Movie,
    /// Shows.
    Show,
}

#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct ItemsQuery {
    /// `movie` (default) or `show`.
    #[serde(default)]
    #[param(inline)]
    kind: Option<ListKind>,
    /// Only this library.
    #[serde(default)]
    library: Option<i64>,
    /// `title` (default), `year` or `added`.
    #[serde(default)]
    #[param(inline)]
    sort: Option<ItemSort>,
    /// Descending.
    #[serde(default)]
    desc: Option<bool>,
    /// First item, default 0.
    #[serde(default)]
    offset: Option<u64>,
    /// Page size, default 100, at most 500.
    #[serde(default)]
    limit: Option<u64>,
}

#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct SearchQuery {
    /// Text to look for.
    q: String,
    /// At most this many items, default 30, at most 100.
    #[serde(default)]
    limit: Option<u64>,
}

#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct ImageQuery {
    /// Physical pixels the image is shown at; the server picks the smallest
    /// stored size that covers it. Absent: the stored size.
    #[serde(default)]
    width: Option<u32>,
}

#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct FilesQuery {
    /// Files with an id above this one (the `next` of the previous page).
    #[serde(default)]
    after: Option<i64>,
    /// Page size, default 100, at most 500.
    #[serde(default)]
    limit: Option<u64>,
    /// Files with an id up to this one: the `next` this page had before, so
    /// that a file taken away changes no page after it (API 1.24).
    #[serde(default)]
    until: Option<i64>,
}

#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct HistoryQuery {
    /// Changes older than this (Unix ms), for the next page.
    #[serde(default)]
    before: Option<i64>,
    /// Page size, default 100, at most 500.
    #[serde(default)]
    limit: Option<u64>,
}

/// Image of an item.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum ImageKind {
    /// Poster (episodes: the show's).
    Poster,
    /// Backdrop (episodes: the still).
    Backdrop,
    /// Logo of the title.
    Logo,
}

fn page(limit: Option<u64>) -> usize {
    usize::try_from(limit.unwrap_or(DEFAULT_PAGE as u64))
        .unwrap_or(MAX_PAGE)
        .clamp(1, MAX_PAGE)
}

fn item_ref(id: &str) -> Result<ItemRef, AuthError> {
    id.parse()
        .map_err(|_| AuthError::Invalid(format!("bad item id {id:?}")))
}

// --- handlers -----------------------------------------------------------------

/// Lists the libraries.
#[utoipa::path(
    get,
    path = "/api/v1/libraries",
    tag = "media",
    operation_id = "listLibraries",
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The libraries", body = MediaLibraries),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
    )
)]
pub(crate) async fn libraries(
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
) -> Result<Response, AuthError> {
    user(who)?;
    let libraries = media
        .run(|c| {
            let mut out = Vec::new();
            for s in c.sources()? {
                let count = |kind| -> Result<u64, pa_catalog::Error> {
                    let mut q = LibraryQuery::new(kind);
                    q.filter.sources = vec![s.id];
                    Ok(c.query(&q, 0, 1)?.total as u64)
                };
                out.push(MediaLibrary {
                    id: s.id,
                    movies: count(ItemKind::Movie)?,
                    shows: count(ItemKind::Show)?,
                    name: s.name,
                    kind: s.kind,
                });
            }
            Ok(out)
        })
        .await?;
    Ok(private(
        Json(MediaLibraries {
            server_id: media.server_id().to_owned(),
            libraries,
        })
        .into_response(),
    ))
}

/// Lists movies or shows.
///
/// Filtered by library, sorted and paged.
#[utoipa::path(
    get,
    path = "/api/v1/items",
    tag = "media",
    operation_id = "listItems",
    params(ItemsQuery),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "A page of items", body = MediaItemPage),
        (status = 400, description = "Invalid query", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
    )
)]
pub(crate) async fn items(
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    Query(query): Query<ItemsQuery>,
) -> Result<Response, AuthError> {
    user(who)?;
    let kind = match query.kind.unwrap_or_default() {
        ListKind::Movie => ItemKind::Movie,
        ListKind::Show => ItemKind::Show,
    };
    let mut q = LibraryQuery::new(kind);
    if let Some(library) = query.library {
        q.filter.sources = vec![library];
    }
    q.sort.field = match query.sort.unwrap_or_default() {
        ItemSort::Title => SortField::Title,
        ItemSort::Year => SortField::Year,
        ItemSort::Added => SortField::Added,
    };
    q.sort.descending = query.desc.unwrap_or(false);
    let offset = usize::try_from(query.offset.unwrap_or(0)).unwrap_or(usize::MAX);
    let limit = page(query.limit);
    let (found, page) = media
        .run(move |c| {
            let mut found = c.query(&q, offset, limit)?;
            let page = known(c, std::mem::take(&mut found.items))?;
            Ok((found, page))
        })
        .await?;
    Ok(private(
        Json(MediaItemPage {
            total: found.total as u64,
            offset: found.offset as u64,
            items: page.into_iter().map(|i| media.item(i)).collect(),
        })
        .into_response(),
    ))
}

/// One item with its details.
///
/// For a show, its episodes too.
#[utoipa::path(
    get,
    path = "/api/v1/items/{id}",
    tag = "media",
    operation_id = "getItem",
    params(("id" = String, Path, description = "Item id (`m12`, `s3`, `e40`, `t7`)")),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The item", body = MediaDetails),
        (status = 400, description = "Bad item id", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such item", body = ApiError),
    )
)]
pub(crate) async fn item(
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<String>,
) -> Result<Response, AuthError> {
    user(who)?;
    let id = item_ref(&id)?;
    let found = media
        .run(move |c| {
            let Some(item) = c.item(id)? else {
                return Ok(None);
            };
            let details = c.details(id)?;
            let episodes = match id {
                ItemRef::Show(_) => c.episodes(id)?,
                _ => Vec::new(),
            };
            let content = c.content_id(&item)?;
            Ok(Some(((item, content), details, known(c, episodes)?)))
        })
        .await?;
    let Some((item, d, episodes)) = found else {
        return Err(AuthError::NotFound("no such item"));
    };
    let details = MediaDetails {
        item: media.item(item),
        genres: d.genres,
        runtime_ms: d.runtime_ms,
        has_logo: d.logo_url.is_some() || d.local_logo.is_some(),
        ratings: d
            .ratings
            .into_iter()
            .map(|r| MediaRating {
                provider: r.provider,
                value: r.value,
                votes: r.votes,
            })
            .collect(),
        provider_ids: d
            .external_ids
            .into_iter()
            .map(|e| ProviderId {
                provider: e.provider,
                kind: e.kind,
                id: e.id,
            })
            .collect(),
        people: d
            .credits
            .into_iter()
            .map(|c| MediaPerson {
                name: c.name,
                character: c.character,
                job: c.job,
            })
            .collect(),
        episodes: episodes.into_iter().map(|i| media.item(i)).collect(),
    };
    Ok(private(Json(details).into_response()))
}

/// An image of an item.
///
/// From the server's image cache; `width` picks a smaller stored size.
#[utoipa::path(
    get,
    path = "/api/v1/items/{id}/images/{kind}",
    tag = "media",
    operation_id = "getItemImage",
    params(
        ("id" = String, Path, description = "Item id"),
        ("kind" = ImageKind, Path, description = "`poster`, `backdrop` or `logo`"),
        ImageQuery,
    ),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The image (JPEG, PNG, WebP, GIF or AVIF)", content_type = "image/*"),
        (status = 400, description = "Bad item id or kind", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such item or no such image", body = ApiError),
        (status = 502, description = "The provider could not be reached and nothing is cached", body = ApiError),
    )
)]
pub(crate) async fn image(
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    UrlPath((id, kind)): UrlPath<(String, String)>,
    Query(query): Query<ImageQuery>,
) -> Result<Response, AuthError> {
    user(who)?;
    let id = item_ref(&id)?;
    let kind: ImageKind = serde_json::from_value(serde_json::Value::String(kind))
        .map_err(|_| AuthError::Invalid("image kind is poster, backdrop or logo".into()))?;
    let images = Arc::clone(&media.images);
    let chosen = media.chosen();
    let found = media
        .run(move |c| {
            let Some(item) = c.item(id)? else {
                return Ok(Err(AuthError::NotFound("no such item")));
            };
            let roots = c.sources()?;
            let root_of = |source: i64| chosen.of(&roots, source);
            let (remote, local) = match kind {
                ImageKind::Poster => (
                    item.poster_url.clone(),
                    // A picture inside a song is taken out of the song.
                    item.local_poster.as_deref().map(|p| {
                        let file = pa_catalog::embedded_cover_of(p).unwrap_or(p);
                        (item.source_id, file.to_owned())
                    }),
                ),
                ImageKind::Backdrop => (item.backdrop_url.clone(), None),
                ImageKind::Logo => {
                    let d = c.details(id)?;
                    (d.logo_url, d.local_logo.map(|f| (f.source_id, f.rel_path)))
                }
            };
            // Art next to the media wins: it is what the owner put there.
            if let Some((source, rel)) = local
                && let Some(root) = root_of(source)
                && let Some(path) = inside(&root, &rel)
            {
                return Ok(Ok(path));
            }
            let Some(url) = remote else {
                return Ok(Err(AuthError::NotFound("no such image")));
            };
            if let Some(path) = pa_imagecache::local_path(&url) {
                // A `file://` URL of the library: only inside a library root.
                let allowed = roots
                    .iter()
                    .filter(|s| !chosen.moved(s))
                    .filter_map(|s| s.local_root.as_ref())
                    .any(|root| {
                        path.strip_prefix(root)
                            .ok()
                            .and_then(|rel| inside(root, &rel.to_string_lossy()))
                            .is_some()
                    });
                return Ok(if allowed {
                    Ok(path)
                } else {
                    Err(AuthError::NotFound("no such image"))
                });
            }
            Ok(images.get(&url, query.width).map_err(image_error))
        })
        .await?;
    found_image(found).await
}

fn image_error(e: pa_imagecache::Error) -> AuthError {
    match e {
        pa_imagecache::Error::Status(404) | pa_imagecache::Error::Unsupported => {
            AuthError::NotFound("no such image")
        }
        other => AuthError::Internal(format!("image: {other}")),
    }
}

async fn found_image(found: Result<PathBuf, AuthError>) -> Result<Response, AuthError> {
    match found {
        Ok(path) => image_response(&path).await,
        Err(AuthError::Internal(e)) => {
            tracing::warn!(error = %e, "media: image unavailable");
            Ok((
                StatusCode::BAD_GATEWAY,
                Json(ApiError::new("the image could not be fetched")),
            )
                .into_response())
        }
        Err(e) => Err(e),
    }
}

/// A poster of a provider at `url`, through the image cache. The caller
/// checks whose address it is.
pub(crate) async fn provider_image(
    media: &Media,
    url: String,
    width: Option<u32>,
) -> Result<Response, AuthError> {
    let images = Arc::clone(&media.images);
    let found = media
        .run(move |_| Ok(images.get(&url, width).map_err(image_error)))
        .await?;
    found_image(found).await
}

/// The cover inside the song at `path`.
fn song_cover(path: &Path) -> Option<Vec<u8>> {
    let folder = pa_vfs::LocalFs::new(path.parent()?).ok()?;
    let name = pa_vfs::VfsPath::parse(path.file_name()?.to_str()?).ok()?;
    let art = pa_scanner::read_embedded_art(&folder, &name).ok()??;
    Some(art.data)
}

/// The image file at `path`, or the cover inside it if it is a song.
async fn image_response(path: &Path) -> Result<Response, AuthError> {
    let missing = || AuthError::NotFound("no such image");
    let song = path
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| pa_scanner::AUDIO_EXTENSIONS.contains(&e.to_ascii_lowercase().as_str()));
    let body = if song {
        let path = path.to_owned();
        tokio::task::spawn_blocking(move || song_cover(&path))
            .await
            .ok()
            .flatten()
            .ok_or_else(missing)?
    } else {
        tokio::fs::read(path).await.map_err(|_| missing())?
    };
    let Some(ext) = pa_imagecache::sniff_image(&body) else {
        return Err(AuthError::NotFound("no such image"));
    };
    let mime = match ext {
        "jpg" => "image/jpeg",
        "png" => "image/png",
        "webp" => "image/webp",
        "gif" => "image/gif",
        _ => "image/avif",
    };
    let mut response = (StatusCode::OK, Bytes::from(body)).into_response();
    let headers = response.headers_mut();
    headers.insert(header::CONTENT_TYPE, HeaderValue::from_static(mime));
    headers.insert(
        header::CACHE_CONTROL,
        HeaderValue::from_static("private, max-age=86400"),
    );
    Ok(response)
}

/// Searches the library.
///
/// Movies, shows, episodes and tracks, best first.
#[utoipa::path(
    get,
    path = "/api/v1/search",
    tag = "media",
    operation_id = "search",
    params(SearchQuery),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "Matching items", body = MediaSearch),
        (status = 400, description = "Invalid query", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
    )
)]
pub(crate) async fn search(
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    Query(query): Query<SearchQuery>,
) -> Result<Response, AuthError> {
    user(who)?;
    let text = query.q.trim().to_owned();
    if text.is_empty() {
        return Ok(private(
            Json(MediaSearch { items: Vec::new() }).into_response(),
        ));
    }
    let limit = usize::try_from(query.limit.unwrap_or(30))
        .unwrap_or(MAX_SEARCH)
        .clamp(1, MAX_SEARCH);
    let items = media
        .run(move |c| known(c, c.search(&text, limit)?))
        .await?;
    Ok(private(
        Json(MediaSearch {
            items: items.into_iter().map(|i| media.item(i)).collect(),
        })
        .into_response(),
    ))
}

/// Lists the files of a library.
///
/// Every present media file with what the server recognized, by id, page
/// by page. Subtitles, NFO and art next to them are
/// `/api/v1/libraries/{id}/sidecars`.
#[utoipa::path(
    get,
    path = "/api/v1/libraries/{id}/files",
    tag = "media",
    operation_id = "listLibraryFiles",
    params(("id" = i64, Path, description = "Library id"), FilesQuery),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "A page of files", body = MediaFilePage),
        (status = 304, description = "The page named in If-None-Match did not change"),
        (status = 400, description = "Invalid query", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such library", body = ApiError),
    )
)]
pub(crate) async fn library_files(
    State(library): State<Library>,
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
    Query(query): Query<FilesQuery>,
    headers: HeaderMap,
) -> Result<Response, AuthError> {
    user(who)?;
    if !media
        .run(move |c| Ok(c.sources()?.iter().any(|s| s.id == id)))
        .await?
    {
        return Err(AuthError::NotFound("no such library"));
    }
    let after = query.after.unwrap_or(0);
    let limit = page(query.limit);
    let until = query.until.unwrap_or(i64::MAX);
    let page = library
        .with(move |conn| files_page(conn, id, after, until, limit))
        .await?;
    marked(&headers, &page)
}

fn provider_ids(conn: &Connection, work: i64) -> pa_library::rusqlite::Result<Vec<ProviderId>> {
    let mut stmt = conn.prepare_cached(
        "SELECT provider, ext_kind, ext_id FROM external_ids WHERE work_id = ?1
         ORDER BY provider <> 'tmdb', provider, ext_kind",
    )?;
    let rows = stmt.query_map([work], |r| {
        Ok(ProviderId {
            provider: r.get(0)?,
            kind: r.get(1)?,
            id: r.get(2)?,
        })
    })?;
    rows.collect()
}

fn files_page(
    conn: &Connection,
    source: i64,
    after: i64,
    until: i64,
    limit: usize,
) -> pa_library::rusqlite::Result<MediaFilePage> {
    let mut stmt = conn.prepare_cached(
        "SELECT f.id, f.path, f.size_bytes, f.mtime_ms, f.duration_ms,
                m.id, w.id, w.kind, w.title, w.year, f.oshash
         FROM files f
         LEFT JOIN matches m ON m.file_id = f.id AND m.state <> 'rejected'
         LEFT JOIN works w ON w.id = m.work_id
         WHERE f.source_id = ?1 AND f.missing_since_ms IS NULL AND f.id > ?2
           AND f.id <= ?4
         ORDER BY f.id LIMIT ?3",
    )?;
    let fetch = i64::try_from(limit + 1).unwrap_or(i64::MAX);
    let rows: Vec<_> = stmt
        .query_map(params![source, after, fetch, until], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, i64>(2)?,
                r.get::<_, Option<i64>>(3)?,
                r.get::<_, Option<i64>>(4)?,
                r.get::<_, Option<i64>>(5)?,
                r.get::<_, Option<i64>>(6)?,
                r.get::<_, Option<String>>(7)?,
                r.get::<_, Option<String>>(8)?,
                r.get::<_, Option<i64>>(9)?,
                r.get::<_, Option<String>>(10)?,
            ))
        })?
        .collect::<Result<_, _>>()?;
    let more = rows.len() > limit;
    let mut files = Vec::with_capacity(rows.len().min(limit));
    let mut episodes = conn.prepare_cached(
        "SELECT e.season_number, e.episode_number FROM match_episodes me
         JOIN episodes e ON e.id = me.episode_id
         WHERE me.match_id = ?1 ORDER BY me.position",
    )?;
    for (id, path, size, mtime, duration, match_id, work_id, kind, title, year, oshash) in
        rows.into_iter().take(limit)
    {
        let work = match (work_id, kind, title) {
            (Some(w), Some(kind), Some(title)) => Some(FileWork {
                kind,
                title,
                year,
                provider_ids: provider_ids(conn, w)?,
            }),
            _ => None,
        };
        let eps = match match_id {
            Some(m) => episodes
                .query_map([m], |r| {
                    Ok(FileEpisode {
                        season: r.get(0)?,
                        episode: r.get(1)?,
                    })
                })?
                .collect::<Result<_, _>>()?,
            None => Vec::new(),
        };
        files.push(MediaFile {
            id,
            path: path.trim_start_matches('/').to_owned(),
            size: u64::try_from(size).unwrap_or(0),
            modified_ms: mtime,
            duration_ms: duration,
            oshash,
            work,
            episodes: eps,
        });
    }
    let behind = until < i64::MAX
        && conn
            .prepare_cached(
                "SELECT 1 FROM files
                 WHERE source_id = ?1 AND missing_since_ms IS NULL AND id > ?2 LIMIT 1",
            )?
            .exists(params![source, until])?;
    let next = next_page(files.last().map(|f| f.id), more, until, behind);
    Ok(MediaFilePage { files, next })
}

/// `root/rel` if `rel` is a plain relative path that resolves (following
/// links) to an existing file inside `root` that may be given out
/// ([`crate::places::servable`]): media outside hidden folders.
pub(crate) fn inside(root: &Path, rel: &str) -> Option<PathBuf> {
    let rel = Path::new(rel.trim_start_matches('/'));
    if rel.as_os_str().is_empty() || !rel.components().all(|c| matches!(c, Component::Normal(_))) {
        return None;
    }
    let root = std::fs::canonicalize(root).ok()?;
    let path = std::fs::canonicalize(root.join(rel)).ok()?;
    (path.starts_with(&root) && crate::places::servable(&root, &path) && path.is_file())
        .then_some(path)
}

/// The bytes of a file.
///
/// By file id only, inside its library's root folder; supports one HTTP
/// `Range` (`bytes=a-b`, `bytes=a-`, `bytes=-n`).
#[utoipa::path(
    get,
    path = "/api/v1/files/{id}",
    tag = "media",
    operation_id = "getFile",
    params(
        ("id" = i64, Path, description = "File id"),
        ("Range" = Option<String>, Header, description = "One byte range"),
    ),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The whole file", content_type = "application/octet-stream"),
        (status = 206, description = "The requested range", content_type = "application/octet-stream"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such file, or it is not reachable", body = ApiError),
        (status = 416, description = "The range is outside the file"),
    )
)]
pub(crate) async fn file(
    State(library): State<Library>,
    State(media): State<Media>,
    State(activity): State<Activity>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
    headers: HeaderMap,
) -> Result<Response, AuthError> {
    user(who)?;
    let row = library
        .with(move |conn| {
            conn.query_row(
                "SELECT source_id, path FROM files WHERE id = ?1 AND missing_since_ms IS NULL",
                [id],
                |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)),
            )
            .optional()
        })
        .await?;
    let Some((source, rel)) = row else {
        return Err(AuthError::NotFound("no such file"));
    };
    let guard = activity.begin(ActivityKind::Playback);
    send(&media, source, rel, &headers, Some(guard)).await
}

/// The words of a song kept beside it.
///
/// The `.lrc` file with the name of the file `id` in the same folder, as it
/// is (API 1.33).
#[utoipa::path(
    get,
    path = "/api/v1/files/{id}/lyrics",
    tag = "media",
    operation_id = "getFileLyrics",
    params(("id" = i64, Path, description = "File id")),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The .lrc file", content_type = "application/octet-stream"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such file, or no words beside it", body = ApiError),
    )
)]
pub(crate) async fn file_lyrics(
    State(library): State<Library>,
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
) -> Result<Response, AuthError> {
    user(who)?;
    let missing = || AuthError::NotFound("no words beside this file");
    let (rel, path) = crate::stream::file_path(&library, &media, id)
        .await
        .map(|(path, rel)| (rel, path))?;
    let found = tokio::task::spawn_blocking(move || {
        let wanted = path.with_extension("lrc");
        let wanted = wanted.file_name()?.to_str()?.to_owned();
        // The extension may be written in any case.
        std::fs::read_dir(path.parent()?)
            .ok()?
            .flatten()
            .filter_map(|e| e.file_name().into_string().ok())
            .find(|n| n.eq_ignore_ascii_case(&wanted))
    })
    .await
    .ok()
    .flatten()
    .ok_or_else(missing)?;
    let source = library
        .with(move |conn| {
            conn.query_row("SELECT source_id FROM files WHERE id = ?1", [id], |r| {
                r.get::<_, i64>(0)
            })
        })
        .await?;
    let rel = match rel.rsplit_once('/') {
        Some((dir, _)) => format!("{dir}/{found}"),
        None => found,
    };
    send(&media, source, rel, &HeaderMap::new(), None).await
}

/// Lists the sidecars of a library.
///
/// Subtitles, NFO files and art next to the media that are not files of
/// the library themselves, by id, page by page.
#[utoipa::path(
    get,
    path = "/api/v1/libraries/{id}/sidecars",
    tag = "media",
    operation_id = "listLibrarySidecars",
    params(("id" = i64, Path, description = "Library id"), FilesQuery),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "A page of sidecars", body = MediaSidecarPage),
        (status = 304, description = "The page named in If-None-Match did not change"),
        (status = 400, description = "Invalid query", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such library", body = ApiError),
    )
)]
pub(crate) async fn library_sidecars(
    State(library): State<Library>,
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
    Query(query): Query<FilesQuery>,
    headers: HeaderMap,
) -> Result<Response, AuthError> {
    user(who)?;
    if !media
        .run(move |c| Ok(c.sources()?.iter().any(|s| s.id == id)))
        .await?
    {
        return Err(AuthError::NotFound("no such library"));
    }
    let after = query.after.unwrap_or(0);
    let limit = page(query.limit);
    let until = query.until.unwrap_or(i64::MAX);
    let page = library
        .with(move |conn| sidecars_page(conn, id, after, until, limit))
        .await?;
    marked(&headers, &page)
}

/// The cover beside an album (`cover.jpg`) is no asset of a file group: it is
/// listed as the sidecar with this much more than the id of its album.
const ALBUM_COVERS: i64 = 1 << 40;

/// Library and path of sidecar `id`.
pub(crate) fn sidecar_row(
    conn: &Connection,
    id: i64,
) -> pa_library::rusqlite::Result<Option<(i64, String)>> {
    let (sql, id) = if id > ALBUM_COVERS {
        (
            "SELECT art_source_id, art_path FROM music_albums
             WHERE id = ?1 AND art_kind = 'folder'",
            id - ALBUM_COVERS,
        )
    } else {
        (
            "SELECT g.source_id, a.path FROM group_assets a
             JOIN file_groups g ON g.id = a.group_id
             WHERE a.id = ?1 AND a.file_id IS NULL AND a.role IN ('subtitle', 'nfo', 'art')",
            id,
        )
    };
    conn.query_row(sql, [id], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()
}

fn sidecars_page(
    conn: &Connection,
    source: i64,
    after: i64,
    until: i64,
    limit: usize,
) -> pa_library::rusqlite::Result<MediaSidecarPage> {
    let mut stmt = conn.prepare_cached(
        "SELECT a.id, a.path, a.role, a.size_bytes FROM group_assets a
         JOIN file_groups g ON g.id = a.group_id
         WHERE g.source_id = ?1 AND a.file_id IS NULL AND a.role IN ('subtitle', 'nfo', 'art')
           AND a.id > ?2 AND a.id <= ?4
         UNION ALL
         SELECT ?5 + id, art_path, 'art', 0 FROM music_albums
         WHERE art_source_id = ?1 AND art_kind = 'folder' AND id > ?2 - ?5 AND id <= ?4 - ?5
         ORDER BY 1 LIMIT ?3",
    )?;
    let fetch = i64::try_from(limit + 1).unwrap_or(i64::MAX);
    let mut sidecars: Vec<MediaSidecar> = stmt
        .query_map(params![source, after, fetch, until, ALBUM_COVERS], |r| {
            Ok(MediaSidecar {
                id: r.get(0)?,
                path: r.get::<_, String>(1)?.trim_start_matches('/').to_owned(),
                role: r.get(2)?,
                size: u64::try_from(r.get::<_, i64>(3)?).unwrap_or(0),
            })
        })?
        .collect::<Result<_, _>>()?;
    let more = sidecars.len() > limit;
    sidecars.truncate(limit);
    let behind = until < i64::MAX
        && conn
            .prepare_cached(
                "SELECT 1 FROM group_assets a JOIN file_groups g ON g.id = a.group_id
                 WHERE g.source_id = ?1 AND a.file_id IS NULL
                   AND a.role IN ('subtitle', 'nfo', 'art') AND a.id > ?2
                 UNION ALL
                 SELECT 1 FROM music_albums
                 WHERE art_source_id = ?1 AND art_kind = 'folder' AND id > ?2 - ?3 LIMIT 1",
            )?
            .exists(params![source, until, ALBUM_COVERS])?;
    let next = next_page(sidecars.last().map(|s| s.id), more, until, behind);
    Ok(MediaSidecarPage { sidecars, next })
}

/// The bytes of a sidecar.
///
/// By sidecar id only, inside its library's root folder; supports one HTTP
/// `Range` like `/api/v1/files/{id}`.
#[utoipa::path(
    get,
    path = "/api/v1/sidecars/{id}",
    tag = "media",
    operation_id = "getSidecar",
    params(
        ("id" = i64, Path, description = "Sidecar id"),
        ("Range" = Option<String>, Header, description = "One byte range"),
    ),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The whole file", content_type = "application/octet-stream"),
        (status = 206, description = "The requested range", content_type = "application/octet-stream"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such sidecar, or it is not reachable", body = ApiError),
        (status = 416, description = "The range is outside the file"),
    )
)]
pub(crate) async fn sidecar(
    State(library): State<Library>,
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
    headers: HeaderMap,
) -> Result<Response, AuthError> {
    user(who)?;
    let row = library.with(move |conn| sidecar_row(conn, id)).await?;
    let Some((source, rel)) = row else {
        return Err(AuthError::NotFound("no such sidecar"));
    };
    send(&media, source, rel, &headers, None).await
}

/// Streams `rel` of library `source`, with one `Range`. `guard` (a
/// playback activity, SRV-019) lives as long as the response body.
pub(crate) async fn send(
    media: &Media,
    source: i64,
    rel: String,
    headers: &HeaderMap,
    guard: Option<ActivityGuard>,
) -> Result<Response, AuthError> {
    let content_type = crate::stream::content_type(&rel);
    let chosen = media.chosen();
    let path = media
        .run(move |c| {
            Ok(chosen
                .of(&c.sources()?, source)
                .and_then(|root| inside(&root, &rel)))
        })
        .await?
        .ok_or(AuthError::NotFound("file is not reachable"))?;
    send_file(&path, content_type, headers, guard).await
}

/// The file is there, and the server has no rights to read it (SRV-028).
pub(crate) const CLOSED_FILE: AuthError =
    AuthError::Forbidden("the server is not allowed to read this file");

/// Serves the file at `path` (chosen by the server) with one `Range`.
pub(crate) async fn send_file(
    path: &std::path::Path,
    content_type: &'static str,
    headers: &HeaderMap,
    guard: Option<ActivityGuard>,
) -> Result<Response, AuthError> {
    let mut f = tokio::fs::File::open(path).await.map_err(|e| {
        if e.kind() == std::io::ErrorKind::PermissionDenied {
            CLOSED_FILE
        } else {
            AuthError::NotFound("file is not reachable")
        }
    })?;
    let size = f
        .metadata()
        .await
        .map_err(|_| AuthError::NotFound("file is not reachable"))?
        .len();
    let range = headers
        .get(header::RANGE)
        .and_then(|v| v.to_str().ok())
        .map(|v| parse_range(v, size));
    let (status, start, len) = match range {
        None | Some(Range::Ignore) => (StatusCode::OK, 0, size),
        Some(Range::Bytes(start, end)) => (StatusCode::PARTIAL_CONTENT, start, end - start + 1),
        Some(Range::Unsatisfiable) => {
            let mut r = StatusCode::RANGE_NOT_SATISFIABLE.into_response();
            if let Ok(v) = HeaderValue::from_str(&format!("bytes */{size}")) {
                r.headers_mut().insert(header::CONTENT_RANGE, v);
            }
            return Ok(r);
        }
    };
    if start > 0 {
        f.seek(SeekFrom::Start(start))
            .await
            .map_err(|e| AuthError::Internal(e.to_string()))?;
    }
    let stream = futures_util::stream::unfold((f, len, guard), |(mut f, left, guard)| async move {
        if left == 0 {
            return None;
        }
        let want = usize::try_from(left).unwrap_or(CHUNK).min(CHUNK);
        let mut buf = vec![0; want];
        match f.read(&mut buf).await {
            Ok(0) => None,
            Ok(n) => {
                buf.truncate(n);
                Some((
                    Ok::<_, std::io::Error>(Bytes::from(buf)),
                    (f, left - n as u64, guard),
                ))
            }
            Err(e) => Some((Err(e), (f, 0, guard))),
        }
    });
    let mut response = (status, Body::from_stream(stream)).into_response();
    let h = response.headers_mut();
    h.insert(header::CONTENT_TYPE, HeaderValue::from_static(content_type));
    h.insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));
    h.insert(header::CACHE_CONTROL, HeaderValue::from_static("private"));
    h.insert(header::CONTENT_LENGTH, HeaderValue::from(len));
    if status == StatusCode::PARTIAL_CONTENT
        && let Ok(v) = HeaderValue::from_str(&format!("bytes {start}-{}/{size}", start + len - 1))
    {
        h.insert(header::CONTENT_RANGE, v);
    }
    Ok(response)
}

/// A `Range` header against a file of `size` bytes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Range {
    /// Inclusive byte range.
    Bytes(u64, u64),
    /// Outside the file (416).
    Unsatisfiable,
    /// Malformed or several ranges: serve the whole file.
    Ignore,
}

pub(crate) fn parse_range(value: &str, size: u64) -> Range {
    let Some(spec) = value.trim().strip_prefix("bytes=") else {
        return Range::Ignore;
    };
    if spec.contains(',') {
        return Range::Ignore;
    }
    let Some((a, b)) = spec.trim().split_once('-') else {
        return Range::Ignore;
    };
    let (a, b) = (a.trim(), b.trim());
    let parsed = match (a.is_empty(), b.is_empty()) {
        (true, true) => return Range::Ignore,
        // Suffix: the last `b` bytes.
        (true, false) => match b.parse::<u64>() {
            Ok(0) => return Range::Unsatisfiable,
            Ok(n) => (size.saturating_sub(n), size.saturating_sub(1)),
            Err(_) => return Range::Ignore,
        },
        (false, true) => match a.parse::<u64>() {
            Ok(start) => (start, size.saturating_sub(1)),
            Err(_) => return Range::Ignore,
        },
        (false, false) => match (a.parse::<u64>(), b.parse::<u64>()) {
            (Ok(start), Ok(end)) if start <= end => (start, end.min(size.saturating_sub(1))),
            _ => return Range::Ignore,
        },
    };
    if size == 0 || parsed.0 >= size {
        Range::Unsatisfiable
    } else {
        Range::Bytes(parsed.0, parsed.1)
    }
}

// --- progress and profile -----------------------------------------------------

/// The library profile of an account: created on first use, named after
/// the account. Progress of every account is kept apart this way.
pub(crate) fn profile_of(
    conn: &Connection,
    user_id: &str,
    name: &str,
    now_ms: i64,
) -> pa_library::rusqlite::Result<i64> {
    let sync_id = format!("{PROFILE_PREFIX}{user_id}");
    conn.execute(
        "INSERT INTO profiles (sync_id, name, position, created_at_ms, updated_at_ms)
         VALUES (?1, ?2, (SELECT ifnull(max(position), -1) + 1 FROM profiles), ?3, ?3)
         ON CONFLICT (sync_id) DO UPDATE SET name = excluded.name
         WHERE profiles.name <> excluded.name",
        params![sync_id, name, now_ms],
    )?;
    conn.query_row(
        "SELECT id FROM profiles WHERE sync_id = ?1",
        [sync_id],
        |r| r.get(0),
    )
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

/// The caller's user id, name and profile id.
async fn caller_profile(
    library: &Library,
    auth: &Auth,
    who: Option<Extension<Principal>>,
) -> Result<(Principal, String, i64), AuthError> {
    let p = user(who)?;
    let user_id = p.user_id.clone().unwrap_or_default();
    let name = auth
        .user(user_id.clone())
        .await?
        .ok_or(AuthError::Unauthorized("account removed"))?
        .name;
    let (uid, n) = (user_id.clone(), name.clone());
    let profile = library
        .with(move |conn| profile_of(conn, &uid, &n, now_ms()))
        .await?;
    Ok((p, name, profile))
}

fn media_key(key: &str) -> Result<MediaKey, AuthError> {
    key.parse::<MediaKey>()
        .ok()
        .filter(MediaKey::is_valid)
        .ok_or_else(|| AuthError::Invalid(format!("bad media key {key:?}")))
}

fn library_error(e: pa_library::Error) -> AuthError {
    match e {
        pa_library::Error::Invalid(what) => AuthError::Invalid(format!("invalid {what}")),
        other => AuthError::Internal(other.to_string()),
    }
}

/// The media profile of the signed-in user.
///
/// Every account has its own profile in the server's library: progress and
/// "watched" marks are kept per account.
#[utoipa::path(
    get,
    path = "/api/v1/profile",
    tag = "media",
    operation_id = "getMediaProfile",
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The profile", body = MediaProfile),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
    )
)]
pub(crate) async fn profile(
    State(library): State<Library>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
) -> Result<Response, AuthError> {
    let (p, name, id) = caller_profile(&library, &auth, who).await?;
    Ok(private(
        Json(MediaProfile {
            id,
            user_id: p.user_id.unwrap_or_default(),
            name,
        })
        .into_response(),
    ))
}

/// Playback history of the signed-in user.
///
/// Every item with a position or a "watched" mark, latest change first.
#[utoipa::path(
    get,
    path = "/api/v1/progress",
    tag = "media",
    operation_id = "listProgress",
    params(HistoryQuery),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The history", body = MediaProgressList),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
    )
)]
pub(crate) async fn progress_list(
    State(library): State<Library>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    Query(query): Query<HistoryQuery>,
) -> Result<Response, AuthError> {
    let (_, _, profile) = caller_profile(&library, &auth, who).await?;
    let limit = page(query.limit);
    let items = library
        .with_result(move |conn| progress::history(conn, profile, query.before, limit))
        .await
        .map_err(library_error)?;
    Ok(private(
        Json(MediaProgressList {
            items: items.into_iter().map(MediaProgress::from).collect(),
        })
        .into_response(),
    ))
}

/// Playback state of one item.
#[utoipa::path(
    get,
    path = "/api/v1/progress/{key}",
    tag = "media",
    operation_id = "getProgress",
    params(("key" = String, Path, description = "Media key (`tmdb:movie:603`)")),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The state", body = MediaProgress),
        (status = 400, description = "Bad media key", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "Never played", body = ApiError),
    )
)]
pub(crate) async fn progress_get(
    State(library): State<Library>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    UrlPath(key): UrlPath<String>,
) -> Result<Response, AuthError> {
    let key = media_key(&key)?;
    let (_, _, profile) = caller_profile(&library, &auth, who).await?;
    let item = library
        .with_result(move |conn| progress::get(conn, profile, &key))
        .await
        .map_err(library_error)?
        .ok_or(AuthError::NotFound("never played"))?;
    Ok(private(Json(MediaProgress::from(item)).into_response()))
}

/// Reports a position or sets "watched".
///
/// `position_ms` stores a position (an item played to the end becomes
/// watched); `watched` marks or clears it. Returns the new state.
#[utoipa::path(
    put,
    path = "/api/v1/progress/{key}",
    tag = "media",
    operation_id = "putProgress",
    params(("key" = String, Path, description = "Media key (`tmdb:movie:603`)")),
    request_body = ProgressUpdate,
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The new state", body = MediaProgress),
        (status = 400, description = "Bad media key or body", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "Nothing to store (no position and not watched)", body = ApiError),
    )
)]
pub(crate) async fn progress_put(
    State(library): State<Library>,
    State(auth): State<Auth>,
    State(hub): State<Hub>,
    who: Option<Extension<Principal>>,
    UrlPath(key): UrlPath<String>,
    body: Bytes,
) -> Result<Response, AuthError> {
    let key = media_key(&key)?;
    let update: ProgressUpdate = serde_json::from_slice(&body)
        .map_err(|e| AuthError::Invalid(format!("request body: {e}")))?;
    let (p, _, profile) = caller_profile(&library, &auth, who).await?;
    let device = p
        .device_id
        .unwrap_or_else(|| format!("session:{}", p.session_id));
    // SRV-022: the change goes to devices and to the server family. It is
    // journaled before the library is written: "saved" means saved.
    let item = hub
        .record_progress(device, move |conn, sink| {
            let now = now_ms();
            if let Some(position_ms) = update.position_ms {
                progress::report_position(
                    conn,
                    sink,
                    &Thresholds::default(),
                    &PositionReport {
                        profile_id: profile,
                        kind: progress::kind_of_key(&key),
                        key: key.clone(),
                        position_ms,
                        duration_ms: update.duration_ms,
                    },
                    now,
                )?;
            }
            match update.watched {
                Some(true) => {
                    progress::mark_watched(conn, sink, profile, &key, now)?;
                }
                Some(false) => {
                    progress::mark_unwatched(conn, sink, profile, &key, now)?;
                }
                None => {}
            }
            progress::get(conn, profile, &key)
        })
        .await
        .map_err(library_error)?;
    let item = item.ok_or(AuthError::NotFound("nothing stored"))?;
    Ok(private(Json(MediaProgress::from(item)).into_response()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ranges() {
        assert_eq!(parse_range("bytes=0-9", 100), Range::Bytes(0, 9));
        assert_eq!(parse_range("bytes=90-", 100), Range::Bytes(90, 99));
        assert_eq!(parse_range("bytes=-10", 100), Range::Bytes(90, 99));
        assert_eq!(parse_range("bytes=-500", 100), Range::Bytes(0, 99));
        assert_eq!(parse_range("bytes=50-5000", 100), Range::Bytes(50, 99));
        assert_eq!(parse_range("bytes=100-", 100), Range::Unsatisfiable);
        assert_eq!(parse_range("bytes=-0", 100), Range::Unsatisfiable);
        assert_eq!(parse_range("bytes=0-", 0), Range::Unsatisfiable);
        assert_eq!(parse_range("bytes=0-1,5-6", 100), Range::Ignore);
        assert_eq!(parse_range("bytes=9-1", 100), Range::Ignore);
        assert_eq!(parse_range("items=0-1", 100), Range::Ignore);
        assert_eq!(parse_range("bytes=x-1", 100), Range::Ignore);
    }

    #[test]
    fn paths_stay_inside_the_root() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("lib");
        std::fs::create_dir_all(root.join("a")).unwrap();
        std::fs::write(root.join("a/f.mkv"), b"x").unwrap();
        std::fs::write(dir.path().join("secret"), b"s").unwrap();
        assert!(inside(&root, "a/f.mkv").is_some());
        assert!(inside(&root, "/a/f.mkv").is_some());
        assert!(inside(&root, "a/../a/f.mkv").is_none());
        assert!(inside(&root, "../secret").is_none());
        assert!(inside(&root, "a").is_none(), "a folder is not a file");
        assert!(inside(&root, "").is_none());
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(dir.path().join("secret"), root.join("link")).unwrap();
            assert!(inside(&root, "link").is_none(), "a link out of the root");
            // SRV-028: a link that looks like a film stays what it leads to.
            std::fs::create_dir_all(root.join(".ssh")).unwrap();
            std::fs::write(root.join(".ssh/id_ed25519"), b"key").unwrap();
            std::fs::write(root.join(".ssh/a.mkv"), b"key").unwrap();
            std::fs::write(root.join("passwords.txt"), b"p").unwrap();
            for (n, to) in [".ssh/id_ed25519", ".ssh/a.mkv", "passwords.txt"]
                .into_iter()
                .enumerate()
            {
                let link = format!("film{n}.mkv");
                std::os::unix::fs::symlink(root.join(to), root.join(&link)).unwrap();
                assert!(inside(&root, &link).is_none(), "{link} -> {to}");
                assert!(inside(&root, to).is_none(), "{to}");
            }
        }
    }

    #[test]
    fn a_device_session_cannot_browse() {
        use crate::auth::Method;
        let device = Principal {
            session_id: "s".into(),
            user_id: None,
            device_id: Some("d".into()),
            scope: Scope::Device,
            method: Method::Device,
        };
        assert_eq!(
            user(Some(Extension(device.clone()))).unwrap_err(),
            AuthError::Forbidden("a device session cannot browse: pick a profile first")
        );
        assert!(matches!(user(None), Err(AuthError::Unauthorized(_))));
        let member = Principal {
            user_id: Some("u".into()),
            scope: Scope::Member,
            method: Method::Pin,
            ..device
        };
        assert!(user(Some(Extension(member))).is_ok());
    }

    #[test]
    fn every_account_gets_its_own_profile() {
        let conn = pa_library::open_in_memory().unwrap();
        let a = profile_of(&conn, "u1", "Anna", 1).unwrap();
        let b = profile_of(&conn, "u2", "Boris", 1).unwrap();
        assert_ne!(a, b);
        assert_ne!(a, 1, "not the default profile");
        assert_eq!(profile_of(&conn, "u1", "Anna (renamed)", 2).unwrap(), a);
    }
}
