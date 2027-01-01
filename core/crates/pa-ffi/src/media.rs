// SPDX-License-Identifier: MPL-2.0
//! Playing library items on Apple TV (TV-009) and the sources behind them
//! (TV-008, partly).
//!
//! The same calls the Flutter app makes through `pa-frb`, on
//! [`CoreLibraryBrowser`]:
//!
//! - [`CoreLibraryBrowser::connect_sources`] reaches SMB, WebDAV and the
//!   other network sources through the source manager (`pa-sources`) with
//!   the passwords of the core's secret store (the Keychain on tvOS,
//!   `secrets_open`). Before it only local folders open.
//! - [`CoreLibraryBrowser::play_target`] is what the player needs for an
//!   item: the URLs of its file (or of every part of a split movie) on the
//!   loopback stream proxy (`pa-proxy`; the player reads them in-process
//!   through `stream_open`, PLAY-APL-003), the resume position, sidecar
//!   subtitles, skip segments (PLAY-011) and the next episode.
//! - [`CoreLibraryBrowser::check_play`] opens the file once before the
//!   player does, so the app can ask for a missing password or say that
//!   the source is offline instead of showing a player that never starts.
//! - [`CoreLibraryBrowser::save_progress`] stores a position report, the
//!   same write as `CoreLibrary::save_progress` of the Flutter app.
//! - [`CoreLibraryBrowser::sources`], [`CoreLibraryBrowser::set_source_password`]
//!   and [`CoreLibraryBrowser::check_source`]: a library copied from
//!   another device keeps its sources, but not their passwords; the TV
//!   asks for them once and keeps them in the Keychain.
//! - [`CoreLibraryBrowser::previews`]: trickplay seek previews (PLAY-009)
//!   from a BIF or Jellyfin folder next to the file and the cache.
//!
//! Nothing here returns or logs a password; the proxy URLs carry the
//! proxy's token: do not log them.

use std::sync::{Arc, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use pa_catalog as c;
use pa_library::skip::SkipKind;
use pa_playback::{AppleMediaFacts, SourceKind};
use pa_vfs::{ErrorKind, VfsPath};

use crate::{CoreLibraryBrowser, LibraryBrowseError, LibraryItemKind};

/// Resume only between these parts of the runtime, like Continue Watching
/// (`continueWatchingMin`/`Max` of the Flutter app).
const RESUME_MIN: f64 = 0.02;
const RESUME_MAX: f64 = 0.95;

/// A sidecar subtitle file of the item.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PlaySubtitle {
    /// Stream URL (or `file://` URL of a local source).
    pub uri: String,
    /// File name, for the track list.
    pub title: String,
    /// ISO 639-2 (`rus`, `eng`) if the name tells.
    pub language: Option<String>,
    pub forced: bool,
    pub hearing_impaired: bool,
    pub default: bool,
}

/// Kind of a skippable segment.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PlaySkipKind {
    Intro,
    Recap,
    Credits,
    Preview,
}

/// A segment of the file the player offers to skip (PLAY-011).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PlaySkipSegment {
    pub kind: PlaySkipKind,
    pub start_ms: u64,
    pub end_ms: u64,
}

/// The episode after this one (Next Up).
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PlayNext {
    pub item_id: String,
    pub title: String,
    pub season: Option<i64>,
    pub episode: Option<i64>,
    /// Still of the episode, an https URL, if any.
    pub image_url: Option<String>,
}

/// Everything the player needs for one item.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PlayTarget {
    pub item_id: String,
    pub kind: LibraryItemKind,
    pub title: String,
    /// Episodes: the show's title.
    pub show_title: Option<String>,
    /// Episodes: the show's.
    pub poster_url: Option<String>,
    pub season: Option<i64>,
    pub episode: Option<i64>,
    /// The files to play as one timeline, in order (one for most items;
    /// the parts of a split movie or a DVD title set, LIB-020). Proxy URLs
    /// carry a token: do not log them.
    pub uris: Vec<String>,
    /// What the system player opens instead of [`uris`](Self::uris): HLS
    /// that the own server makes of the film as it is (PLAY-APL-002). The
    /// server refuses a film that would lose something; the next engine
    /// then plays the file. The same token rule.
    #[uniffi(default = None)]
    pub system_uri: Option<String>,
    /// What the library knows about the file, for the choice of the engine
    /// ([`crate::select_apple_engines`], PLAY-APL-011).
    pub media: AppleMediaFacts,
    /// Where to start: the saved position, or 0 for a new or finished item.
    pub start_position_ms: u64,
    /// From the library; 0 if unknown (the player knows after loading).
    pub duration_ms: u64,
    pub source_id: i64,
    /// Path of the (first) file inside the source.
    pub rel_path: String,
    pub source_name: String,
    /// The source refers to a password this device does not have: ask for
    /// it ([`CoreLibraryBrowser::set_source_password`]) before playing.
    pub password_missing: bool,
    pub subtitles: Vec<PlaySubtitle>,
    pub skip_segments: Vec<PlaySkipSegment>,
    pub next: Option<PlayNext>,
}

/// Result of [`CoreLibraryBrowser::check_play`] and
/// [`CoreLibraryBrowser::check_source`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum PlayCheck {
    /// The file (or the source's root) opens.
    Ready,
    /// The source wants a password this device does not have, or refused
    /// the one it has.
    PasswordNeeded {
        source_id: i64,
        source_name: String,
        username: Option<String>,
    },
    /// The server does not answer (offline NAS, another network).
    Unreachable { details: String },
    /// The file is gone from the source.
    NotFound { details: String },
    /// Anything else; `details` has no secrets.
    Failed { details: String },
}

/// A source of the library, as Settings → Sources shows it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LibrarySource {
    pub id: i64,
    /// `local`, `smb`, `webdav`, …
    pub kind: String,
    pub name: String,
    /// Root address without credentials (`smb://host/share/dir`).
    pub address: String,
    pub username: Option<String>,
    /// See [`PlayTarget::password_missing`].
    pub password_missing: bool,
    pub enabled: bool,
    /// Result of the last check on this device; `None` if never checked.
    pub online: Option<bool>,
    /// Last error, secrets masked.
    pub last_error: Option<String>,
}

/// A seek preview: a JPEG, or a sheet of tiles with the crop of this one.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PreviewFrame {
    pub jpeg: Vec<u8>,
    /// Equal ids, equal bytes: decode a sheet once.
    pub image_id: u64,
    /// Crop inside the image; width 0 means the whole image.
    pub crop_x: u32,
    pub crop_y: u32,
    pub crop_width: u32,
    pub crop_height: u32,
    pub position_ms: u64,
}

/// Seek previews of one file. Dropping it stops unfinished work.
#[derive(uniffi::Object)]
pub struct PlayPreviews {
    session: Arc<pa_trickplay::Session>,
}

impl Drop for PlayPreviews {
    fn drop(&mut self) {
        self.session.release();
    }
}

#[uniffi::export]
impl PlayPreviews {
    /// Previews exist (some may still be on their way).
    pub fn available(&self) -> bool {
        matches!(
            self.session.status(),
            pa_trickplay::Status::Ready(_) | pa_trickplay::Status::Generating { .. }
        )
    }

    /// The preview closest to `position_ms`, if there is one yet.
    pub fn frame_at(&self, position_ms: u64) -> Option<PreviewFrame> {
        let f = self.session.frame_at(position_ms)?;
        let crop = f.crop.unwrap_or(pa_trickplay::Crop {
            x: 0,
            y: 0,
            width: 0,
            height: 0,
        });
        Some(PreviewFrame {
            jpeg: f.image.to_vec(),
            image_id: f.image_id,
            crop_x: crop.x,
            crop_y: crop.y,
            crop_width: crop.width,
            crop_height: crop.height,
            position_ms: f.position_ms,
        })
    }
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

fn failed(e: impl std::fmt::Display) -> LibraryBrowseError {
    LibraryBrowseError::Failed {
        details: e.to_string(),
    }
}

fn item_ref(id: &str) -> Result<c::ItemRef, LibraryBrowseError> {
    id.parse().map_err(|_| LibraryBrowseError::Invalid {
        details: format!("item id {id:?}"),
    })
}

/// Resume position of a saved progress (0: start from the beginning).
fn resume_ms(p: Option<&c::ItemProgress>) -> u64 {
    let Some(p) = p else { return 0 };
    if p.watched || p.position_ms <= 0 {
        return 0;
    }
    let pos = u64::try_from(p.position_ms).unwrap_or(0);
    if p.duration_ms <= 0 {
        return pos;
    }
    #[allow(clippy::cast_precision_loss)]
    let f = p.position_ms as f64 / p.duration_ms as f64;
    if (RESUME_MIN..=RESUME_MAX).contains(&f) {
        pos
    } else {
        0
    }
}

/// `file://` URL of an absolute local path, every segment encoded.
fn file_url(path: &str) -> String {
    let mut out = String::from("file://");
    for (i, seg) in path.split('/').enumerate() {
        if i > 0 {
            out.push('/');
        }
        for b in seg.bytes() {
            if b.is_ascii_alphanumeric() || b"-._~!$&'()*+,;=:@".contains(&b) {
                out.push(b as char);
            } else {
                out.push_str(&format!("%{b:02X}"));
            }
        }
    }
    out
}

/// The check for an error of `kind`; `None` when a password should be
/// asked. `asks_password` says whether the source signs in at all.
fn play_check_of(
    kind: ErrorKind,
    message: &str,
    asks_password: impl FnOnce() -> bool,
) -> Option<PlayCheck> {
    let details = message.to_owned();
    match kind {
        ErrorKind::AuthenticationFailed => None,
        ErrorKind::PermissionDenied if asks_password() => None,
        ErrorKind::PermissionDenied => Some(PlayCheck::Failed {
            details: format!("access denied: {details}"),
        }),
        ErrorKind::Unavailable | ErrorKind::TimedOut => Some(PlayCheck::Unreachable { details }),
        ErrorKind::NotFound => Some(PlayCheck::NotFound { details }),
        _ => Some(PlayCheck::Failed { details }),
    }
}

fn skip_kind(k: SkipKind) -> PlaySkipKind {
    match k {
        SkipKind::Intro => PlaySkipKind::Intro,
        SkipKind::Recap => PlaySkipKind::Recap,
        SkipKind::Credits => PlaySkipKind::Credits,
        SkipKind::Preview => PlaySkipKind::Preview,
    }
}

fn https(url: Option<String>) -> Option<String> {
    url.filter(|u| u.starts_with("https://") || u.starts_with("http://"))
}

impl CoreLibraryBrowser {
    /// [`connect_sources`](Self::connect_sources) with a given secret store.
    pub(crate) fn connect_with(
        &self,
        secrets: Arc<dyn pa_secrets::SecretStore>,
    ) -> Result<(), LibraryBrowseError> {
        let manager = Arc::new(
            pa_sources::SourceManager::open(self.catalog.path(), secrets).map_err(|e| {
                LibraryBrowseError::Unavailable {
                    details: e.to_string(),
                }
            })?,
        );
        // SUB-053: the own server away from home, as the phone has it.
        crate::away::install();
        self.catalog
            .set_connector(Arc::new(c::SourcesConnector::new(Arc::clone(&manager))));
        *self.sources.lock().unwrap_or_else(PoisonError::into_inner) = Some(manager);
        self.opener.reset();
        Ok(())
    }

    pub(crate) fn manager(&self) -> Option<Arc<pa_sources::SourceManager>> {
        self.sources
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// URL of `resource` (`<source id>/<path>`) on the stream proxy,
    /// starting the proxy on first use.
    fn proxy_url(&self, resource: &str) -> Result<String, LibraryBrowseError> {
        let mut proxy = self.proxy.lock().unwrap_or_else(PoisonError::into_inner);
        if proxy.is_none() {
            let opener: Arc<dyn pa_proxy::Opener> = self.opener.clone();
            *proxy = Some(
                pa_proxy::Proxy::start(opener, pa_proxy::ProxyOptions::default())
                    .map_err(|e| failed(format!("stream proxy: {e}")))?,
            );
        }
        proxy
            .as_ref()
            .map(|p| p.url(resource))
            .ok_or_else(|| failed("stream proxy did not start"))
    }

    /// URL of a file for the player: `file://` for a local source, else the
    /// stream proxy.
    pub(crate) fn file_uri(
        &self,
        source_id: i64,
        rel_path: &str,
        local_path: Option<&str>,
    ) -> Result<String, LibraryBrowseError> {
        if let Some(local) = local_path {
            return Ok(file_url(local));
        }
        let path = VfsPath::parse(rel_path).map_err(|e| LibraryBrowseError::Invalid {
            details: format!("file path: {e}"),
        })?;
        self.proxy_url(&c::SourceOpener::resource(source_id, &path))
    }

    /// The film as HLS of the own server, if it is on one and the system
    /// player does not open its container itself.
    fn server_hls_uri(
        &self,
        source_id: i64,
        rel_path: &str,
        facts: &AppleMediaFacts,
    ) -> Option<String> {
        let container = facts.container.as_deref()?;
        let opens = container
            .split(',')
            .any(|c| matches!(c, "mov" | "mp4" | "hls"));
        if opens || self.source_row(source_id)?.kind != "kinolune" {
            return None;
        }
        let film = VfsPath::parse(&format!("/{}", rel_path.trim_start_matches('/'))).ok()?;
        let path = pa_sources::kinolune_system_path(&film)?;
        self.file_uri(source_id, path.as_str(), None).ok()
    }

    /// What the probe said about the file `rel_path` of `item`. The facts of
    /// another version of the item are not its: then only the name is known.
    /// With them, whether the library knows of no second audio track and no
    /// subtitles inside. It keeps languages without repeats and skips the
    /// unknown ones, so the server has the last word.
    fn media_facts(&self, item: c::ItemRef, rel_path: &str) -> (AppleMediaFacts, bool) {
        let named = AppleMediaFacts {
            file_name: Some(rel_path.to_owned()),
            ..AppleMediaFacts::default()
        };
        let Some(tech) = self
            .catalog
            .details(item)
            .ok()
            .and_then(|d| d.tech)
            .filter(|t| t.file.as_ref().is_some_and(|f| f.rel_path == rel_path))
        else {
            return (named, false);
        };
        let one_of_each = tech.audio_langs.len() <= 1 && tech.sub_langs.is_empty();
        let small = |v: Option<i64>| v.and_then(|v| u8::try_from(v).ok());
        let facts = AppleMediaFacts {
            container: tech.container,
            video_codec: tech.video_codec,
            video_profile: tech.video_profile,
            bit_depth: small(tech.bit_depth),
            hdr: tech.hdr,
            dv_profile: small(tech.dv_profile),
            audio_formats: tech.audio_formats,
            ..named
        };
        (facts, one_of_each)
    }

    /// What a failed open, listing or connect means for the player. A
    /// password is asked only when one could help: a refused sign-in, or
    /// access denied on a network source that signs in with a user or a
    /// stored secret. A local folder, or a share that denies a guest,
    /// reports the denial as it is.
    fn check_of(&self, source_id: i64, kind: ErrorKind, message: &str) -> PlayCheck {
        let asks_password = || {
            let network = self
                .source_row(source_id)
                .is_some_and(|s| s.local_root.is_none() && s.kind != "local");
            let signs_in = self
                .manager()
                .and_then(|m| m.get(source_id).ok())
                .is_some_and(|s| s.username.is_some() || s.has_password);
            network && signs_in
        };
        match play_check_of(kind, message, asks_password) {
            Some(check) => check,
            None => self.password_needed(source_id),
        }
    }

    pub(crate) fn source_row(&self, id: i64) -> Option<c::Source> {
        self.catalog
            .sources()
            .ok()?
            .into_iter()
            .find(|s| s.id == id)
    }

    fn password_missing_of(&self, source_id: i64) -> bool {
        self.manager()
            .and_then(|m| m.password_missing(source_id).ok())
            .unwrap_or(false)
    }

    fn password_needed(&self, source_id: i64) -> PlayCheck {
        let row = self.source_row(source_id);
        PlayCheck::PasswordNeeded {
            source_id,
            source_name: row.as_ref().map(|s| s.name.clone()).unwrap_or_default(),
            username: row.and_then(|s| s.username),
        }
    }

    fn next_episode(&self, item: &c::Item) -> Option<PlayNext> {
        let show = item.show_id?;
        let episodes = self.catalog.episodes(show).ok()?;
        let at = episodes.iter().position(|e| e.id == item.id)?;
        // Specials (season 0) do not lead into the regular seasons.
        let regular = |e: &c::Item| e.season.unwrap_or(1) >= 1;
        let next = episodes[at + 1..]
            .iter()
            .find(|e| regular(e) == regular(item))?;
        Some(PlayNext {
            item_id: next.id.to_string(),
            title: next.title.clone(),
            season: next.season,
            episode: next.episode,
            image_url: https(next.backdrop_url.clone()),
        })
    }

    fn segments(&self, source_id: i64, rel_path: &str) -> Vec<PlaySkipSegment> {
        let Ok(conn) = pa_library::open(self.catalog.path()) else {
            return Vec::new();
        };
        let path = format!("/{}", rel_path.trim_start_matches('/'));
        let Ok(Some(file)) = pa_library::skip::file_id(&conn, source_id, &path) else {
            return Vec::new();
        };
        pa_library::skip::effective_segments(&conn, file)
            .unwrap_or_default()
            .into_iter()
            .filter(|s| s.end_ms > s.start_ms)
            .map(|s| PlaySkipSegment {
                kind: skip_kind(s.kind),
                start_ms: s.start_ms,
                end_ms: s.end_ms,
            })
            .collect()
    }
}

#[uniffi::export]
impl CoreLibraryBrowser {
    /// Reaches network sources (SMB, WebDAV, …) through the source manager
    /// with the passwords of the core's secret store; open the store first
    /// (`secrets_open` with the Keychain). Until then only local folders
    /// play. Calling it again reconnects (a password was entered).
    pub fn connect_sources(&self) -> Result<(), LibraryBrowseError> {
        self.connect_with(crate::secrets::store().map_err(failed)?)
    }

    /// What the player needs to play `item_id` (a movie or an episode).
    /// `Invalid` for a show or an unknown item.
    pub fn play_target(&self, item_id: String) -> Result<PlayTarget, LibraryBrowseError> {
        let id = item_ref(&item_id)?;
        let item = self
            .catalog
            .item(id)?
            .ok_or_else(|| LibraryBrowseError::Invalid {
                details: format!("no item {item_id}"),
            })?;
        if !matches!(item.kind, c::ItemKind::Movie | c::ItemKind::Episode) {
            return Err(LibraryBrowseError::Invalid {
                details: format!("{item_id} is not a movie or an episode"),
            });
        }
        let parts = self.catalog.play_parts(item.source_id, &item.rel_path)?;
        let uris = if parts.is_empty() {
            vec![self.file_uri(item.source_id, &item.rel_path, item.local_path.as_deref())?]
        } else {
            parts
                .iter()
                .map(|p| self.file_uri(item.source_id, &p.rel_path, p.local_path.as_deref()))
                .collect::<Result<Vec<_>, _>>()?
        };
        let progress = match self.catalog.progress(id) {
            Ok(p) => p,
            Err(c::Error::NotFound(_)) => None,
            Err(e) => return Err(e.into()),
        };
        let sidecars = self
            .catalog
            .sidecar_subtitles(item.source_id, &item.rel_path)?;
        let (facts, one_of_each) = self.media_facts(id, &item.rel_path);
        let system_uri = (uris.len() == 1 && one_of_each)
            .then(|| self.server_hls_uri(item.source_id, &item.rel_path, &facts))
            .flatten();
        let media = AppleMediaFacts {
            source: Some(if item.local_path.is_some() {
                SourceKind::Local
            } else {
                SourceKind::Network
            }),
            split: uris.len() > 1,
            server_hls: system_uri.is_some(),
            subtitles: sidecars
                .iter()
                .map(|s| match s.rel_path.rsplit_once('.') {
                    Some((_, ext)) => ext.to_ascii_lowercase(),
                    None => String::new(),
                })
                .collect(),
            ..facts
        };
        let subtitles = sidecars
            .into_iter()
            .filter_map(|s| {
                let uri = self
                    .file_uri(s.source_id, &s.rel_path, s.local_path.as_deref())
                    .ok()?;
                let title = s
                    .rel_path
                    .rsplit('/')
                    .next()
                    .unwrap_or(&s.rel_path)
                    .to_owned();
                Some(PlaySubtitle {
                    uri,
                    title,
                    language: s.lang,
                    forced: s.forced,
                    hearing_impaired: s.hearing_impaired,
                    default: s.default,
                })
            })
            .collect();
        let (show_title, show_poster) = match item.show_id {
            Some(show) => self.catalog.item(show)?.map(|s| (s.title, s.poster_url)),
            None => None,
        }
        .unzip();
        let source_name = self
            .source_row(item.source_id)
            .map(|s| s.name)
            .unwrap_or_default();
        Ok(PlayTarget {
            item_id: item.id.to_string(),
            kind: item.kind.into(),
            title: item.title.clone(),
            show_title,
            poster_url: show_poster.flatten().or_else(|| item.poster_url.clone()),
            season: item.season,
            episode: item.episode,
            uris,
            system_uri,
            media,
            start_position_ms: resume_ms(progress.as_ref()),
            duration_ms: item
                .duration_ms
                .and_then(|d| u64::try_from(d).ok())
                .unwrap_or(0),
            source_id: item.source_id,
            rel_path: item.rel_path.clone(),
            source_name,
            password_missing: self.password_missing_of(item.source_id),
            subtitles,
            skip_segments: self.segments(item.source_id, &item.rel_path),
            next: self.next_episode(&item),
        })
    }

    /// URL of a file of a source on the stream proxy, also for a local
    /// folder (a network source's files always come this way). Carries the
    /// proxy's token: do not log it.
    pub fn stream_url(
        &self,
        source_id: i64,
        rel_path: String,
    ) -> Result<String, LibraryBrowseError> {
        self.file_uri(source_id, &rel_path, None)
    }

    /// Opens the (first) file of a [`PlayTarget`] the way the player will,
    /// and says what is wrong if it does not open. Blocks on the network.
    pub fn check_play(&self, source_id: i64, rel_path: String) -> PlayCheck {
        if self.password_missing_of(source_id) {
            return self.password_needed(source_id);
        }
        let path = match VfsPath::parse(&rel_path) {
            Ok(p) => p,
            Err(e) => {
                return PlayCheck::Failed {
                    details: e.to_string(),
                };
            }
        };
        match self.opener.open_file(source_id, &path) {
            Ok(_) => PlayCheck::Ready,
            Err(e) => self.check_of(source_id, e.kind(), e.message()),
        }
    }

    /// Stores a position report of the player. `watched` marks it played;
    /// past 95 % it is marked anyway. `false`: the item has no stable key
    /// yet (not fingerprinted) and nothing was stored.
    pub fn save_progress(
        &self,
        item_id: String,
        position_ms: u64,
        duration_ms: u64,
        watched: bool,
    ) -> Result<bool, LibraryBrowseError> {
        let id = item_ref(&item_id)?;
        Ok(self.catalog.save_progress(
            id,
            i64::try_from(position_ms).unwrap_or(i64::MAX),
            i64::try_from(duration_ms).unwrap_or(i64::MAX),
            now_ms(),
            watched,
        )?)
    }

    /// The sources of the library in display order (needs
    /// [`connect_sources`](Self::connect_sources)).
    pub fn sources(&self) -> Result<Vec<LibrarySource>, LibraryBrowseError> {
        let Some(manager) = self.manager() else {
            return Err(LibraryBrowseError::Unavailable {
                details: "sources are not connected".into(),
            });
        };
        let list = manager.list().map_err(failed)?;
        Ok(list
            .into_iter()
            .map(|s| LibrarySource {
                password_missing: manager.password_missing(s.id).unwrap_or(false),
                id: s.id,
                kind: s.kind.as_str().to_owned(),
                name: s.name,
                address: s.uri,
                username: s.username,
                enabled: s.enabled,
                online: s.status.online,
                last_error: s.status.last_error,
            })
            .collect())
    }

    /// Stores the password of a source in the secret store of this device
    /// (the Keychain) and reconnects. The database keeps only a reference.
    pub fn set_source_password(
        &self,
        source_id: i64,
        password: String,
    ) -> Result<(), LibraryBrowseError> {
        let Some(manager) = self.manager() else {
            return Err(LibraryBrowseError::Unavailable {
                details: "sources are not connected".into(),
            });
        };
        manager
            .update(
                source_id,
                pa_sources::SourceUpdate {
                    password: pa_sources::PasswordChange::Set(pa_secrets::SecretString::new(
                        password,
                    )),
                    ..pa_sources::SourceUpdate::default()
                },
            )
            .map_err(|e| match e {
                pa_sources::Error::NotFound(_) | pa_sources::Error::Invalid(_) => {
                    LibraryBrowseError::Invalid {
                        details: e.to_string(),
                    }
                }
                other => failed(other),
            })?;
        self.opener.reset();
        Ok(())
    }

    /// Connects to a source and lists its root, recording the result for
    /// [`sources`](Self::sources). Blocks on the network.
    pub fn check_source(&self, source_id: i64) -> PlayCheck {
        let Some(manager) = self.manager() else {
            return PlayCheck::Failed {
                details: "sources are not connected".into(),
            };
        };
        if manager.password_missing(source_id).unwrap_or(false) {
            return self.password_needed(source_id);
        }
        let local = self
            .source_row(source_id)
            .is_none_or(|s| s.local_root.is_some());
        // A network source connects through the manager directly, so a
        // refused sign-in keeps its kind (the catalog flattens it to text).
        let connected: Result<Arc<dyn pa_vfs::Vfs>, PlayCheck> = if local {
            self.catalog.connect(source_id).map_err(|e| match e {
                c::Error::NotFound(details) => PlayCheck::NotFound { details },
                other => PlayCheck::Failed {
                    details: other.to_string(),
                },
            })
        } else {
            manager
                .connect(source_id)
                .map(Arc::from)
                .map_err(|e| match &e {
                    pa_sources::Error::Source { kind, message, .. }
                    | pa_sources::Error::Server { kind, message } => {
                        self.check_of(source_id, *kind, message)
                    }
                    other => PlayCheck::Failed {
                        details: other.to_string(),
                    },
                })
        };
        match connected {
            Ok(vfs) => match vfs.list(&VfsPath::root()) {
                Ok(_) => {
                    let _ = manager.check(source_id);
                    PlayCheck::Ready
                }
                Err(e) => {
                    let _ = manager.check(source_id);
                    self.check_of(source_id, e.kind(), e.message())
                }
            },
            Err(check) => check,
        }
    }

    /// Seek previews of the file `rel_path` of source `source_id`: a BIF
    /// or Jellyfin folder next to it, else the cache in `cache_dir`.
    /// Previews are not generated on the TV. `None` if the file does not
    /// open.
    pub fn previews(
        &self,
        source_id: i64,
        rel_path: String,
        duration_ms: u64,
        cache_dir: String,
    ) -> Option<Arc<PlayPreviews>> {
        let path = VfsPath::parse(&rel_path).ok()?;
        let service = {
            let mut slot = self
                .trickplay
                .lock()
                .unwrap_or_else(PoisonError::into_inner);
            if slot.is_none() {
                let options = pa_trickplay::TrickplayOptions {
                    generate: false,
                    ..pa_trickplay::TrickplayOptions::client()
                };
                *slot = Some(Arc::new(
                    pa_trickplay::Trickplay::open(cache_dir, options).ok()?,
                ));
            }
            Arc::clone(slot.as_ref()?)
        };
        let vfs = self.opener.vfs(source_id).ok()?;
        let source: Arc<dyn pa_vfs::ByteSource> = Arc::from(vfs.open(&path).ok()?);
        let modified = vfs.stat(&path).ok().and_then(|m| m.modified_ms);
        let key = format!(
            "{source_id}\n{}\n{}\n{}",
            path.as_str(),
            source.size(),
            modified.unwrap_or_default()
        );
        let session = service.prepare(pa_trickplay::Media {
            key,
            source,
            sidecar: Some((vfs, path)),
            duration_ms: Some(duration_ms).filter(|d| *d > 0),
        });
        Some(Arc::new(PlayPreviews { session }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resume_follows_continue_watching() {
        let p = |pos, dur, watched| c::ItemProgress {
            item: c::ItemRef::Movie(1),
            position_ms: pos,
            duration_ms: dur,
            updated_at_ms: 0,
            watched,
        };
        assert_eq!(resume_ms(None), 0);
        assert_eq!(resume_ms(Some(&p(600_000, 6_000_000, false))), 600_000);
        // Barely started, nearly finished, finished: from the start.
        assert_eq!(resume_ms(Some(&p(60_000, 6_000_000, false))), 0);
        assert_eq!(resume_ms(Some(&p(5_900_000, 6_000_000, false))), 0);
        assert_eq!(resume_ms(Some(&p(600_000, 6_000_000, true))), 0);
        // Unknown runtime: the position as it is.
        assert_eq!(resume_ms(Some(&p(42_000, 0, false))), 42_000);
    }

    #[test]
    fn only_a_refused_sign_in_asks_for_a_password() {
        let check = |kind, signs_in| play_check_of(kind, "x", || signs_in);
        assert_eq!(check(ErrorKind::AuthenticationFailed, false), None);
        assert_eq!(check(ErrorKind::PermissionDenied, true), None);
        // A local folder or a guest share: the denial as it is.
        assert!(matches!(
            check(ErrorKind::PermissionDenied, false),
            Some(PlayCheck::Failed { ref details }) if details.contains("access denied")
        ));
        assert!(matches!(
            check(ErrorKind::TimedOut, true),
            Some(PlayCheck::Unreachable { .. })
        ));
        assert!(matches!(
            check(ErrorKind::NotFound, true),
            Some(PlayCheck::NotFound { .. })
        ));
    }

    #[test]
    fn file_urls_are_encoded() {
        assert_eq!(
            file_url("/media/Films/Dune (2021)/Dune #1.mkv"),
            "file:///media/Films/Dune%20(2021)/Dune%20%231.mkv"
        );
        assert_eq!(
            file_url("/a/Фильм.mkv"),
            "file:///a/%D0%A4%D0%B8%D0%BB%D1%8C%D0%BC.mkv"
        );
    }
}
