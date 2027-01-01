// SPDX-License-Identifier: MPL-2.0
//! The disc in a drive of this server (PLAY-020, ADR-0139).
//!
//! An unprotected Blu-ray or DVD plays on the devices of the family straight
//! from the drive while it is in; nothing is copied. [`DiscShelf`] notices the
//! disc and reads what it plays; every change goes to all signed-in devices as
//! the event `discs.changed`, and they ask [`list`] for the rest. The clips
//! are served by [`clip`], by name: only those a title of the disc plays, none
//! of a protected disc.
//!
//! On Linux the server mounts nothing: it reads the disc from `/dev/sr0`, for
//! which it needs the right to read the device (group `cdrom`, or
//! `--device /dev/sr0` for the container).

use std::sync::Arc;

use axum::Extension;
use axum::body::{Body, Bytes};
use axum::extract::{Path as UrlPath, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Json, Response};
use pa_catalog::disc::{DiscTitleFiles, StreamKind};
use pa_catalog::drive::{DiscShelf, DriveDisc};
use serde::Serialize;
use utoipa::ToSchema;

use crate::activity::{Activity, ActivityKind};
use crate::api::ApiError;
use crate::auth::{AuthError, Principal};
use crate::events::{DiscsChanged, Events, ServerEvent};
use crate::media::{Range, parse_range, private, user};

const CHUNK: usize = 256 * 1024;

/// A file a title plays.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DiscClip {
    /// Ask for it at `/api/v1/discs/{id}/clips/{name}` (`00010.m2ts`).
    pub name: String,
    /// Bytes.
    pub size: u64,
    /// Length of the part that plays; absent: the whole clip.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub length_ms: Option<u64>,
}

/// An audio or subtitle stream of a title.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DiscTrack {
    /// `audio` or `subtitle`.
    pub kind: String,
    /// Id of the stream as demuxers report it (`0x1100`).
    pub id: u16,
    /// `TrueHD`, `PGS`, `AC-3`, `VobSub`.
    pub codec: String,
    /// ISO 639-2 (`eng`, Blu-ray) or 639-1 (`en`, DVD); empty if unknown.
    pub language: String,
}

/// A title of a disc: the film or an extra.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DiscTitleInfo {
    /// Playlist (`00800`), title set (`VTS_01`) or the path of the file on a
    /// disc of the kind `files`.
    pub id: String,
    /// Length, ms; 0: unknown until it plays.
    pub duration_ms: u64,
    /// The clips to play back to back for each angle; at least one angle.
    pub angles: Vec<Vec<DiscClip>>,
    /// Chapter starts, ms.
    pub chapters_ms: Vec<u64>,
    /// Audio and subtitle streams in the order of the disc.
    pub streams: Vec<DiscTrack>,
    /// Ultra HD Blu-ray.
    pub uhd: bool,
    /// Stereoscopic 3D; plays as 2D.
    pub is_3d: bool,
}

/// A disc in a drive of this server.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DiscInfo {
    /// The same every time the disc is put in; `file:<id>` is the key of the
    /// position on it.
    pub id: String,
    /// Name of the volume (`MY_MOVIE`); may be empty.
    pub name: String,
    /// `bluray`, `dvd`, `audio_cd` or `files` (ordinary video files: each is a
    /// title with a position of its own); more may come.
    pub kind: String,
    /// `aacs`, `bdplus` or `css`: the disc is protected and does not play.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub protection: Option<String>,
    /// The film; absent when there is nothing to play.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub main: Option<DiscTitleInfo>,
    /// Other titles longer than about two minutes.
    pub extras: Vec<DiscTitleInfo>,
}

/// The discs in the drives.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DiscList {
    /// Empty: no disc.
    pub discs: Vec<DiscInfo>,
}

fn title(t: DiscTitleFiles, disc: &DriveDisc) -> DiscTitleInfo {
    DiscTitleInfo {
        id: t.id,
        duration_ms: t.duration_ms,
        angles: t
            .angles
            .into_iter()
            .map(|clips| {
                clips
                    .into_iter()
                    .map(|f| DiscClip {
                        name: disc.clip_name(&f),
                        size: f.size,
                        length_ms: f.length_ms,
                    })
                    .collect()
            })
            .collect(),
        chapters_ms: t.chapters_ms,
        streams: t
            .streams
            .into_iter()
            .filter_map(|s| {
                let kind = match s.kind {
                    StreamKind::Audio => "audio",
                    StreamKind::Subtitle | StreamKind::TextSubtitle => "subtitle",
                    StreamKind::Video => return None,
                };
                Some(DiscTrack {
                    kind: kind.to_owned(),
                    id: s.id,
                    codec: s.codec,
                    language: s.lang,
                })
            })
            .collect(),
        uhd: t.uhd,
        is_3d: t.is_3d,
    }
}

impl From<DriveDisc> for DiscInfo {
    fn from(d: DriveDisc) -> Self {
        let (main, extras) = d.playback.clone().map_or((None, Vec::new()), |p| {
            let title = |t| title(t, &d);
            (p.main.map(title), p.extras.into_iter().map(title).collect())
        });
        Self {
            id: d.id,
            name: d.name,
            kind: d.kind.code().to_owned(),
            protection: d.protection.map(|p| p.code().to_owned()),
            main,
            extras,
        }
    }
}

/// Follows the drives and tells every device about a disc put in or taken
/// out. The shelf follows them until [`DiscShelf::stop`].
pub(crate) fn follow(shelf: &Arc<DiscShelf>, events: &Events) {
    let events = events.clone();
    let started = shelf.start(pa_catalog::pa_disc_drive::STEP, move |discs| {
        events.publish(ServerEvent::DiscsChanged(DiscsChanged {
            ids: discs.iter().map(|d| d.id.clone()).collect(),
        }));
    });
    if let Err(e) = started {
        tracing::warn!(error = %e, "the disc drives are not followed");
    }
}

/// The discs in the drives of the server.
///
/// An unprotected Blu-ray or DVD comes with what it plays; a protected one
/// and an audio CD are only named. `discs.changed` on the event stream says
/// when to ask again.
#[utoipa::path(
    get,
    path = "/api/v1/discs",
    tag = "media",
    operation_id = "listDiscs",
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The discs", body = DiscList),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
    )
)]
pub(crate) async fn list(
    State(shelf): State<Arc<DiscShelf>>,
    who: Option<Extension<Principal>>,
) -> Result<Response, AuthError> {
    user(who)?;
    let discs = shelf.discs().into_iter().map(DiscInfo::from).collect();
    Ok(private(Json(DiscList { discs }).into_response()))
}

/// Streams a clip of a disc.
///
/// Only the clips named by a title of `GET /api/v1/discs`, with one HTTP
/// `Range` (`bytes=a-b`, `bytes=a-`, `bytes=-n`). 404 once the disc is out.
#[utoipa::path(
    get,
    path = "/api/v1/discs/{id}/clips/{name}",
    tag = "media",
    operation_id = "getDiscClip",
    params(
        ("id" = String, Path, description = "Disc id"),
        ("name" = String, Path, description = "Clip name (`00010.m2ts`)"),
        ("Range" = Option<String>, Header, description = "One byte range"),
    ),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The clip", content_type = "application/octet-stream"),
        (status = 206, description = "The range", content_type = "application/octet-stream"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such clip, or the disc was taken out", body = ApiError),
        (status = 416, description = "Range outside the clip"),
    )
)]
pub(crate) async fn clip(
    State(shelf): State<Arc<DiscShelf>>,
    State(activity): State<Activity>,
    who: Option<Extension<Principal>>,
    UrlPath((id, name)): UrlPath<(String, String)>,
    headers: HeaderMap,
) -> Result<Response, AuthError> {
    user(who)?;
    let content_type = crate::stream::content_type(&name);
    let file = tokio::task::spawn_blocking(move || shelf.open_clip(&id, &name))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?
        .map_err(|_| AuthError::NotFound("no such clip, or the disc was taken out"))?;
    let size = file.size();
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
    // An update of the system must not restart the server under a film.
    let guard = activity.begin(ActivityKind::Playback);
    let stream = futures_util::stream::unfold(
        (file, start, len, guard),
        |(file, at, left, guard)| async move {
            if left == 0 {
                return None;
            }
            let want = usize::try_from(left).unwrap_or(CHUNK).min(CHUNK);
            let source = Arc::clone(&file);
            let read = tokio::task::spawn_blocking(move || {
                let mut buf = vec![0; want];
                let n = source
                    .read_at(at, &mut buf)
                    .map_err(|e| std::io::Error::other(e.to_string()))?;
                buf.truncate(n);
                Ok::<_, std::io::Error>(buf)
            })
            .await
            .unwrap_or_else(|e| Err(std::io::Error::other(e)));
            match read {
                Ok(buf) if buf.is_empty() => None,
                Ok(buf) => {
                    let n = buf.len() as u64;
                    Some((Ok(Bytes::from(buf)), (file, at + n, left - n, guard)))
                }
                // The disc was taken out: the connection ends here.
                Err(e) => Some((Err(e), (file, at, 0, guard))),
            }
        },
    );
    let mut response = (status, Body::from_stream(stream)).into_response();
    let h = response.headers_mut();
    h.insert(header::CONTENT_TYPE, HeaderValue::from_static(content_type));
    h.insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));
    h.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    h.insert(header::CONTENT_LENGTH, HeaderValue::from(len));
    if status == StatusCode::PARTIAL_CONTENT
        && let Ok(v) = HeaderValue::from_str(&format!("bytes {start}-{}/{size}", start + len - 1))
    {
        h.insert(header::CONTENT_RANGE, v);
    }
    Ok(response)
}
