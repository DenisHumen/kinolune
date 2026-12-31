// SPDX-License-Identifier: MPL-2.0
//! HTTP API of the transcode manager (SRV-008).
//!
//! - `POST /api/v1/files/{id}/playback` with the client's capability
//!   profile → how to play the file: a direct-play stream link (SRV-007)
//!   or an HLS playlist of a transcode.
//! - `GET /api/v1/hls/{token}/{name}`: `index.m3u8`, `init.mp4`, `<n>.m4s`.
//!   The token is a stream token of the session (no other credentials,
//!   checked like stream links: mac, expiry, live session); URIs in the
//!   playlist are relative, so players follow them with the same token.
//! - `DELETE /api/v1/hls/{token}`: the player is done; FFmpeg stops.

use axum::Extension;
use axum::extract::{ConnectInfo, Path as UrlPath, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Json, Response};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use super::decide::{self, AudioPlan, ClientProfile, Method, Reason, VideoPlan};
use super::hls::{self, Part};
use super::hwaccel::HwStatus;
use super::{TranscodeError, Transcoder};
use crate::Library;
use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;
use crate::media::{Media, private, user};
use crate::stream::{self, Target, now_ms};

/// Path prefix of transcode URLs (kept out of request logs).
pub const HLS_PREFIX: &str = "/api/v1/hls/";
/// `Content-Type` of the playlist.
pub const PLAYLIST_TYPE: &str = "application/vnd.apple.mpegurl";

/// What the client can play and where to start.
#[derive(Debug, Clone, Default, Deserialize, Serialize, ToSchema)]
#[serde(default)]
pub struct PlaybackRequest {
    /// The player's capabilities.
    pub profile: ClientProfile,
    /// Audio stream to play (position among the audio streams; default:
    /// the file's default stream).
    pub audio_stream: Option<u32>,
    /// Where playback starts, ms: a transcode starts there at once.
    pub start_ms: Option<u64>,
    /// Subtitle stream to keep in a transcode or remux (position among the
    /// subtitle streams, API 1.25): text as a track of its own, pictures only with
    /// `draw_subtitles`.
    pub subtitle_stream: Option<u32>,
    /// `subtitle_stream` may be drawn into the video when it is pictures
    /// (PGS, DVD): the player then cannot turn it off.
    pub draw_subtitles: bool,
}

/// How to play a file.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Playback {
    /// `direct_play`: `url` is a stream link of the file (SRV-007);
    /// `remux` (the file's video and audio copied, SRV-010) and
    /// `transcode`: `url` is an HLS playlist (fMP4 segments).
    pub method: Method,
    /// What the profile decided before the server's limits: a `remux`
    /// is served as `transcode` when the file has no keyframe index or
    /// its video codec does not fit fMP4.
    pub decided: Method,
    /// Why the file is not played directly (empty for direct play).
    pub reasons: Vec<Reason>,
    /// Path on this server to open without other credentials.
    pub url: String,
    /// When `url` stops working, Unix ms (or when the session signs out).
    pub expires_ms: i64,
    /// `Content-Type` of `url`.
    pub content_type: String,
    /// Duration, ms, when known.
    pub duration_ms: Option<u64>,
    /// What happens to the video of a transcode.
    pub video: Option<VideoPlan>,
    /// What happens to the audio of a transcode.
    pub audio: Option<AudioPlan>,
    /// The subtitle stream that is in the segments, as a text track.
    /// Absent: none was asked for, or it is not text.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subtitle_stream: Option<u32>,
    /// The subtitle stream that is drawn into the video, when the request
    /// allowed it (`draw_subtitles`) and it is pictures.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub drawn_subtitle_stream: Option<u32>,
    /// Audio streams of the file (API 1.28): a player that would get only
    /// one of them knows what it loses. Absent: the file was not probed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_streams: Option<u32>,
    /// Subtitle streams of the file (API 1.28).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subtitle_streams: Option<u32>,
}

/// Audio and subtitle streams of a file.
fn stream_counts(info: &super::probe::MediaInfo) -> (Option<u32>, Option<u32>) {
    (
        u32::try_from(info.audio.len()).ok(),
        u32::try_from(info.subtitles.len()).ok(),
    )
}

fn transcode_error(e: TranscodeError) -> Response {
    let status = match e {
        TranscodeError::Unavailable | TranscodeError::Busy => StatusCode::SERVICE_UNAVAILABLE,
        TranscodeError::NotFound => StatusCode::NOT_FOUND,
        TranscodeError::Failed(ref m) => {
            tracing::warn!(error = %m, "transcode failed");
            StatusCode::INTERNAL_SERVER_ERROR
        }
    };
    let mut response = (status, Json(ApiError::new(e.to_string()))).into_response();
    if e == TranscodeError::Busy {
        response
            .headers_mut()
            .insert(header::RETRY_AFTER, HeaderValue::from_static("5"));
    }
    response
}

/// Decides how to play a media file.
///
/// The client sends what its player can open; the server answers with a
/// direct-play stream link when the file fits, otherwise with an HLS
/// playlist in fMP4: a remux when only the container does not fit (video
/// and audio copied, segments on the file's keyframes), else a transcode
/// (H.264, or the copied video with only the audio re-encoded to E-AC-3
/// or AAC; 4-second segments). A seek anywhere restarts FFmpeg there. A
/// server without FFmpeg
/// answers with direct play when the file fits and 503 when it does not.
#[utoipa::path(
    post,
    path = "/api/v1/files/{id}/playback",
    tag = "media",
    operation_id = "createPlayback",
    params(("id" = i64, Path, description = "File id")),
    request_body(content = Option<PlaybackRequest>, description = "The player's profile; none: transcode whatever needs it for an empty profile"),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "How to play the file", body = Playback),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such file, or it is not reachable", body = ApiError),
        (status = 503, description = "The file needs a transcode the server cannot make now", body = ApiError),
    )
)]
pub(crate) async fn playback(
    State(library): State<Library>,
    State(media): State<Media>,
    State(transcoder): State<Transcoder>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
    request: Option<Json<PlaybackRequest>>,
) -> Result<Response, AuthError> {
    let principal = user(who)?;
    let request = request.map(|Json(r)| r).unwrap_or_default();
    let (path, _rel) = stream::file_path(&library, &media, id).await?;
    let direct = |reasons: Vec<Reason>,
                  duration_ms: Option<u64>,
                  streams: (Option<u32>, Option<u32>)| {
        let library = library.clone();
        let media = media.clone();
        let principal = principal.clone();
        async move {
            let link = stream::make_link(&library, &media, &principal, Target::File(id)).await?;
            Ok::<_, AuthError>(private(
                Json(Playback {
                    method: Method::DirectPlay,
                    decided: Method::DirectPlay,
                    reasons,
                    url: link.url,
                    expires_ms: link.expires_ms,
                    content_type: link.content_type,
                    duration_ms,
                    video: None,
                    audio: None,
                    subtitle_stream: None,
                    drawn_subtitle_stream: None,
                    audio_streams: streams.0,
                    subtitle_streams: streams.1,
                })
                .into_response(),
            ))
        }
    };
    // Without FFmpeg (or with transcoding off) nothing can be checked or
    // changed: the file as it is.
    let (writes_text, draws) = transcoder.tools().await.map_or((false, false), |t| {
        (t.caps.writes_text(), t.caps.draws_pictures())
    });
    let info = match transcoder.probe(&path).await {
        Ok(info) => info,
        Err(TranscodeError::Unavailable) => return direct(Vec::new(), None, (None, None)).await,
        Err(e) => return Ok(transcode_error(e)),
    };
    let duration_ms = (info.duration_s > 0.0).then(|| (info.duration_s * 1000.0).round() as u64);
    let counts = stream_counts(&info);
    let decision = decide::decide(&info, &request.profile, request.audio_stream);
    if decision.method == Method::DirectPlay {
        return direct(Vec::new(), duration_ms, counts).await;
    }
    let decided = decision.method;
    let asked = request.subtitle_stream.and_then(|n| {
        let stream = info.subtitles.get(n as usize)?;
        Some((n, stream.codec.as_str()))
    });
    let picture = asked
        .filter(|(_, codec)| {
            request.draw_subtitles
                && draws
                && decision.video.is_some()
                && super::subs::is_picture(codec)
        })
        .map(|(n, _)| n);
    let decision = if picture.is_some() {
        decide::drawable(decision, &info, &request.profile)
    } else {
        decision
    };
    // Copied video needs the file's keyframes (SRV-010).
    let keyframes = if decide::copies_video(&decision) {
        transcoder.keyframes(&path, &info).await
    } else {
        None
    };
    let decision = decide::executable(decision, &info, keyframes.is_some());
    let session = match transcoder
        .open(
            &principal.session_id,
            super::Source {
                file_id: id,
                input: path,
                info: &info,
                keyframes: keyframes.as_deref().map(Vec::as_slice),
                // The film plays on without them where FFmpeg cannot write text.
                subtitle: asked
                    .filter(|(_, codec)| writes_text && super::subs::is_text(codec))
                    .map(|(n, _)| n),
                picture,
            },
            decision,
            request.start_ms.unwrap_or(0),
        )
        .await
    {
        Ok(s) => s,
        Err(e) => return Ok(transcode_error(e)),
    };
    let streams = media.streams();
    let ttl = i64::try_from(streams.ttl().as_millis()).unwrap_or(i64::MAX);
    let expires_ms = now_ms().saturating_add(ttl);
    let token = streams.sign(Target::Hls(session.id), expires_ms, &principal.session_id);
    Ok(private(
        Json(Playback {
            method: session.decision.method,
            decided,
            reasons: session.decision.reasons.clone(),
            url: format!("{HLS_PREFIX}{token}/index.m3u8"),
            expires_ms,
            content_type: PLAYLIST_TYPE.to_owned(),
            duration_ms,
            video: session.decision.video,
            audio: session.decision.audio,
            subtitle_stream: session.subtitle.as_ref().map(|(n, _)| *n),
            drawn_subtitle_stream: session.picture,
            audio_streams: counts.0,
            subtitle_streams: counts.1,
        })
        .into_response(),
    ))
}

/// The session of an HLS token, if it is valid and its session is live.
async fn session_of(
    media: &Media,
    auth: &Auth,
    transcoder: &Transcoder,
    token: &str,
) -> Result<std::sync::Arc<super::Session>, AuthError> {
    let claims = media.streams().check(token, now_ms())?;
    let Target::Hls(id) = claims.target else {
        return Err(AuthError::Unauthorized("invalid stream link"));
    };
    auth.session_live(claims.session_id.clone()).await?;
    match transcoder.session(id) {
        Some(s) if s.owner == claims.session_id => Ok(s),
        _ => Err(AuthError::NotFound(
            "the transcode has ended: ask for playback again",
        )),
    }
}

fn bytes(content_type: &'static str, body: Vec<u8>) -> Response {
    let mut r = (StatusCode::OK, body).into_response();
    let h = r.headers_mut();
    h.insert(header::CONTENT_TYPE, HeaderValue::from_static(content_type));
    h.insert(
        header::CACHE_CONTROL,
        HeaderValue::from_static("private, no-cache"),
    );
    r
}

/// Serves a part of a transcode.
///
/// `index.m3u8` (the whole playlist, written in advance), `init.mp4` (fMP4
/// init segment) or `<n>.m4s` (segment `n` of the playlist: 4 s from
/// `n × 4` s of the file, or from a keyframe for a remux). A segment far from the transcoder's position restarts it there;
/// the answer waits until the segment is ready. No other credentials: the
/// token in the path is the permission.
#[utoipa::path(
    get,
    path = "/api/v1/hls/{token}/{name}",
    tag = "media",
    operation_id = "getHls",
    params(
        ("token" = String, Path, description = "Token of the transcode"),
        ("name" = String, Path, description = "`index.m3u8`, `init.mp4` or `<n>.m4s`"),
    ),
    responses(
        (status = 200, description = "The playlist or a segment", content_type = "application/octet-stream"),
        (status = 401, description = "Invalid or expired link, or its session ended", body = ApiError),
        (status = 404, description = "No such part, or the transcode ended", body = ApiError),
        (status = 503, description = "Every transcoder is busy", body = ApiError),
    )
)]
pub(crate) async fn hls_part(
    State(media): State<Media>,
    State(auth): State<Auth>,
    State(transcoder): State<Transcoder>,
    UrlPath((token, name)): UrlPath<(String, String)>,
) -> Result<Response, AuthError> {
    let Some(part) = hls::part(&name) else {
        return Err(AuthError::NotFound("no such part"));
    };
    let session = session_of(&media, &auth, &transcoder, &token).await?;
    let file = match part {
        Part::Playlist => {
            transcoder.touch(&session);
            return Ok(bytes(PLAYLIST_TYPE, session.playlist().into_bytes()));
        }
        Part::Init => transcoder.init(&session).await,
        Part::Segment(n) => transcoder.segment(&session, n).await,
    };
    let file = match file {
        Ok(f) => f,
        Err(e) => return Ok(transcode_error(e)),
    };
    let body = tokio::fs::read(&file)
        .await
        .map_err(|e| AuthError::Internal(format!("{}: {e}", file.display())))?;
    let content_type = match part {
        Part::Init => "video/mp4",
        _ => "video/iso.segment",
    };
    session.cues_read().await;
    let body = tokio::task::spawn_blocking(move || session.served(part, body))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?;
    Ok(bytes(content_type, body))
}

/// Ends a transcode.
///
/// The player is done: FFmpeg stops and the segments are removed. Asking
/// for playback again starts a new one.
#[utoipa::path(
    delete,
    path = "/api/v1/hls/{token}",
    tag = "media",
    operation_id = "deleteHls",
    params(("token" = String, Path, description = "Token of the transcode")),
    responses(
        (status = 204, description = "Ended"),
        (status = 401, description = "Invalid or expired link, or its session ended", body = ApiError),
        (status = 404, description = "The transcode has already ended", body = ApiError),
    )
)]
pub(crate) async fn hls_close(
    State(media): State<Media>,
    State(auth): State<Auth>,
    State(transcoder): State<Transcoder>,
    UrlPath(token): UrlPath<String>,
) -> Result<Response, AuthError> {
    let session = session_of(&media, &auth, &transcoder, &token).await?;
    transcoder.close(session.id).await;
    Ok(StatusCode::NO_CONTENT.into_response())
}

// --- hardware (SRV-009) ---------------------------------------------------------

type Who = Option<Extension<Principal>>;

/// Hardware transcoding: which method and tone mapping the server uses and
/// how each test run went.
///
/// Detection runs once after start (a short test run of every method this
/// FFmpeg offers); this only reads its result. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/transcode/hwaccel",
    tag = "transcode",
    operation_id = "getHwaccel",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Hardware in use", body = HwStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn hwaccel(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(transcoder): State<Transcoder>,
    who: Who,
) -> Result<Json<HwStatus>, AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())?;
    Ok(Json(transcoder.hw_status().await))
}

/// Runs the hardware test again (a new GPU, a driver update, a changed
/// `[transcode] hwaccel`) and uses what passes for new playback.
///
/// Playback already running keeps its encoder. For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/transcode/hwaccel/test",
    tag = "transcode",
    operation_id = "testHwaccel",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "What the test found", body = HwStatus),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn hwaccel_test(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(transcoder): State<Transcoder>,
    who: Who,
) -> Result<Json<HwStatus>, AuthError> {
    auth.require_admin(who.as_ref().map(|Extension(p)| p), peer.ip())?;
    Ok(Json(transcoder.retest_hw().await))
}
