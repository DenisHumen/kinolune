// SPDX-License-Identifier: MPL-2.0
//! Direct play (SRV-007): short-lived stream links for players.
//!
//! A player (libmpv, Media3, AVPlayer) opens a URL and cannot always send
//! an `Authorization` header or refresh a 15-minute access token in the
//! middle of a film. So a signed-in client asks for a **stream link**:
//!
//! - `POST /api/v1/files/{id}/stream` (or `/sidecars/{id}/stream`) with its
//!   access token → `{url, expires_ms, size, content_type}`;
//! - `GET /api/v1/stream/{token}/{name}` serves the bytes with one HTTP
//!   `Range` and no other credentials, like `/api/v1/files/{id}`.
//!
//! The token is `base64url(payload ‖ mac)`: the payload names the file
//! (kind and id), the expiry and the session that asked; the mac is
//! HMAC-SHA-256 (truncated to 128 bits) under a random key that lives only
//! in memory, so links die with the process. A link is checked on every
//! request: its mac, its expiry ([`STREAM_TTL`]) and that its session is
//! still open (signing out or removing the device ends playback links at
//! once). It opens exactly one file of a library and nothing else; the
//! file is still looked up by id and served only inside its library's root
//! ([`crate::media::inside`]). The last path segment is the file name so
//! players that look at the extension pick the right demuxer; the server
//! also sends a `Content-Type` by extension. Request logs do not show the
//! token.

use std::time::Duration;

use axum::Extension;
use axum::extract::{Path as UrlPath, State};
use axum::http::HeaderMap;
use axum::response::{IntoResponse, Json, Response};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use pa_library::rusqlite::OptionalExtension;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use utoipa::ToSchema;

use crate::Library;
use crate::activity::{Activity, ActivityKind};
use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::media::{Media, private, send, user};

/// How long a stream link is valid by default: a long film with pauses.
/// The session check on every request is what ends a link early.
pub const STREAM_TTL: Duration = Duration::from_secs(4 * 3600);
/// Path prefix of stream links (kept out of request logs).
pub const STREAM_PREFIX: &str = "/api/v1/stream/";

const VERSION: u8 = 1;
const MAC_LEN: usize = 16;
/// Session ids are short; anything longer is not a token of ours.
const MAX_TOKEN: usize = 512;

/// What a stream link opens.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Target {
    /// A media file (`files.id`).
    File(i64),
    /// A sidecar (`group_assets.id`).
    Sidecar(i64),
    /// A transcode session (SRV-008, [`crate::transcode`]).
    Hls(i64),
}

/// A checked stream token.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Claims {
    pub(crate) target: Target,
    pub(crate) expires_ms: i64,
    pub(crate) session_id: String,
}

/// Signs and checks stream tokens; cheap to clone.
#[derive(Clone)]
pub(crate) struct Streams {
    key: [u8; 32],
    ttl: Duration,
}

impl Streams {
    /// A fresh random key.
    pub(crate) fn new() -> Self {
        let mut key = [0; 32];
        getrandom::fill(&mut key).expect("system random source");
        Self {
            key,
            ttl: STREAM_TTL,
        }
    }

    pub(crate) fn with_ttl(mut self, ttl: Duration) -> Self {
        self.ttl = ttl;
        self
    }

    pub(crate) fn ttl(&self) -> Duration {
        self.ttl
    }

    /// A token for `target`, valid until `expires_ms`, bound to a session.
    pub(crate) fn sign(&self, target: Target, expires_ms: i64, session_id: &str) -> String {
        let (kind, id) = match target {
            Target::File(id) => (0u8, id),
            Target::Sidecar(id) => (1u8, id),
            Target::Hls(id) => (2u8, id),
        };
        let mut payload = Vec::with_capacity(18 + session_id.len() + MAC_LEN);
        payload.push(VERSION);
        payload.push(kind);
        payload.extend_from_slice(&id.to_be_bytes());
        payload.extend_from_slice(&expires_ms.to_be_bytes());
        payload.extend_from_slice(session_id.as_bytes());
        let mac = hmac(&self.key, &payload);
        payload.extend_from_slice(&mac[..MAC_LEN]);
        URL_SAFE_NO_PAD.encode(payload)
    }

    /// The claims of a token signed by [`sign`](Self::sign) with this key,
    /// if it has not expired at `now_ms`. The session is not checked here.
    pub(crate) fn check(&self, token: &str, now_ms: i64) -> Result<Claims, AuthError> {
        const BAD: AuthError = AuthError::Unauthorized("invalid stream link");
        if token.len() > MAX_TOKEN {
            return Err(BAD);
        }
        let raw = URL_SAFE_NO_PAD.decode(token).map_err(|_| BAD)?;
        if raw.len() < 18 + MAC_LEN {
            return Err(BAD);
        }
        let (payload, mac) = raw.split_at(raw.len() - MAC_LEN);
        if !ct_eq(&hmac(&self.key, payload)[..MAC_LEN], mac) || payload[0] != VERSION {
            return Err(BAD);
        }
        let id = i64::from_be_bytes(payload[2..10].try_into().map_err(|_| BAD)?);
        let expires_ms = i64::from_be_bytes(payload[10..18].try_into().map_err(|_| BAD)?);
        let target = match payload[1] {
            0 => Target::File(id),
            1 => Target::Sidecar(id),
            2 => Target::Hls(id),
            _ => return Err(BAD),
        };
        let session_id = String::from_utf8(payload[18..].to_vec()).map_err(|_| BAD)?;
        if expires_ms <= now_ms {
            return Err(AuthError::Unauthorized("stream link expired"));
        }
        Ok(Claims {
            target,
            expires_ms,
            session_id,
        })
    }
}

pub(crate) fn hmac(key: &[u8; 32], message: &[u8]) -> [u8; 32] {
    let mut ipad = [0x36u8; 64];
    let mut opad = [0x5cu8; 64];
    for (i, k) in key.iter().enumerate() {
        ipad[i] ^= k;
        opad[i] ^= k;
    }
    let inner = Sha256::new()
        .chain_update(ipad)
        .chain_update(message)
        .finalize();
    let outer = Sha256::new()
        .chain_update(opad)
        .chain_update(inner)
        .finalize();
    let mut out = [0; 32];
    out.copy_from_slice(&outer);
    out
}

pub(crate) fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// `Content-Type` of a file by its extension; players that sniff the type
/// (AVPlayer) need it.
#[must_use]
pub fn content_type(path: &str) -> &'static str {
    let ext = path
        .rsplit('/')
        .next()
        .and_then(|name| name.rsplit_once('.'))
        .map(|(_, e)| e.to_ascii_lowercase())
        .unwrap_or_default();
    match ext.as_str() {
        "mkv" | "mk3d" => "video/x-matroska",
        "mka" => "audio/x-matroska",
        "mp4" | "m4v" => "video/mp4",
        "mov" => "video/quicktime",
        "webm" => "video/webm",
        "avi" => "video/x-msvideo",
        "ts" | "m2ts" | "mts" => "video/mp2t",
        "mpg" | "mpeg" | "vob" => "video/mpeg",
        "wmv" => "video/x-ms-wmv",
        "flv" => "video/x-flv",
        "ogv" => "video/ogg",
        "mp3" => "audio/mpeg",
        "flac" => "audio/flac",
        "m4a" | "m4b" => "audio/mp4",
        "aac" => "audio/aac",
        "ogg" | "oga" | "opus" => "audio/ogg",
        "wav" => "audio/wav",
        "srt" => "application/x-subrip",
        "vtt" => "text/vtt",
        "ass" | "ssa" => "text/x-ssa",
        "nfo" | "xml" => "application/xml",
        "jpg" | "jpeg" => "image/jpeg",
        "png" => "image/png",
        "webp" => "image/webp",
        _ => "application/octet-stream",
    }
}

/// Percent-encodes a path segment (RFC 3986 unreserved characters stay).
fn encode_segment(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(char::from(b));
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// A stream link of a file.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct StreamLink {
    /// Path of the link on this server
    /// (`/api/v1/stream/<token>/<file name>`): open it with `GET` (and
    /// `Range`) without other credentials.
    pub url: String,
    /// When the link stops working, Unix ms; ask for a new one then.
    pub expires_ms: i64,
    /// Size of the file, bytes.
    pub size: u64,
    /// `Content-Type` the link is served with.
    pub content_type: String,
}

pub(crate) fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

/// Library and relative path of a target, if it exists.
async fn locate(library: &Library, target: Target) -> Result<Option<(i64, String)>, AuthError> {
    let row = library
        .with(move |conn| match target {
            Target::Hls(_) => Ok(None),
            Target::File(id) => conn
                .query_row(
                    "SELECT source_id, path FROM files WHERE id = ?1 AND missing_since_ms IS NULL",
                    [id],
                    |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)),
                )
                .optional(),
            Target::Sidecar(id) => conn
                .query_row(
                    "SELECT g.source_id, a.path FROM group_assets a
                     JOIN file_groups g ON g.id = a.group_id
                     WHERE a.id = ?1 AND a.file_id IS NULL
                       AND a.role IN ('subtitle', 'nfo', 'art')",
                    [id],
                    |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)),
                )
                .optional(),
        })
        .await?;
    Ok(row)
}

/// The canonical path of media file `id` inside its library root and its
/// relative path (whose last segment is the file name).
pub(crate) async fn file_path(
    library: &Library,
    media: &Media,
    id: i64,
) -> Result<(std::path::PathBuf, String), AuthError> {
    let Some((source, rel)) = locate(library, Target::File(id)).await? else {
        return Err(AuthError::NotFound("no such file"));
    };
    let path = {
        let rel = rel.clone();
        let chosen = media.chosen();
        media
            .run(move |c| {
                Ok(chosen
                    .of(&c.sources()?, source)
                    .and_then(|root| crate::media::inside(&root, &rel)))
            })
            .await?
            .ok_or(AuthError::NotFound("file is not reachable"))?
    };
    Ok((path, rel))
}

/// Makes a stream link of `target` for `principal`.
pub(crate) async fn make_link(
    library: &Library,
    media: &Media,
    principal: &Principal,
    target: Target,
) -> Result<StreamLink, AuthError> {
    let Some((source, rel)) = locate(library, target).await? else {
        return Err(AuthError::NotFound("no such file"));
    };
    let name = rel.rsplit('/').next().unwrap_or_default().to_owned();
    let chosen = media.chosen();
    let (size, closed) = media
        .run(move |c| {
            Ok(chosen
                .of(&c.sources()?, source)
                .and_then(|root| crate::media::inside(&root, &rel))
                .and_then(|p| {
                    let size = std::fs::metadata(&p).ok()?.len();
                    Some((size, crate::places::is_closed_file(&p)))
                }))
        })
        .await?
        .ok_or(AuthError::NotFound("file is not reachable"))?;
    if closed {
        return Err(crate::media::CLOSED_FILE);
    }
    let streams = media.streams();
    let ttl = i64::try_from(streams.ttl().as_millis()).unwrap_or(i64::MAX);
    let expires_ms = now_ms().saturating_add(ttl);
    let token = streams.sign(target, expires_ms, &principal.session_id);
    let name = if name.is_empty() {
        "file".to_owned()
    } else {
        encode_segment(&name)
    };
    Ok(StreamLink {
        url: format!("{STREAM_PREFIX}{token}/{name}"),
        expires_ms,
        size,
        content_type: content_type(&name).to_owned(),
    })
}

async fn link(
    library: &Library,
    media: &Media,
    who: Option<Extension<Principal>>,
    target: Target,
) -> Result<Response, AuthError> {
    let principal = user(who)?;
    let link = make_link(library, media, &principal, target).await?;
    Ok(private(Json(link).into_response()))
}

/// Makes a stream link of a media file.
///
/// A short-lived URL a player opens without other credentials (direct
/// play, SRV-007). It ends at `expires_ms` or when the session that made
/// it signs out.
#[utoipa::path(
    post,
    path = "/api/v1/files/{id}/stream",
    tag = "media",
    operation_id = "createFileStream",
    params(("id" = i64, Path, description = "File id")),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The stream link", body = StreamLink),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such file, or it is not reachable", body = ApiError),
    )
)]
pub(crate) async fn file_stream(
    State(library): State<Library>,
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
) -> Result<Response, AuthError> {
    link(&library, &media, who, Target::File(id)).await
}

/// Makes a stream link of a sidecar.
///
/// Like `POST /api/v1/files/{id}/stream`, for subtitles and other files
/// next to the media (an external player loads them by URL).
#[utoipa::path(
    post,
    path = "/api/v1/sidecars/{id}/stream",
    tag = "media",
    operation_id = "createSidecarStream",
    params(("id" = i64, Path, description = "Sidecar id")),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The stream link", body = StreamLink),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such sidecar, or it is not reachable", body = ApiError),
    )
)]
pub(crate) async fn sidecar_stream(
    State(library): State<Library>,
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    UrlPath(id): UrlPath<i64>,
) -> Result<Response, AuthError> {
    link(&library, &media, who, Target::Sidecar(id)).await
}

/// Streams a file by a stream link.
///
/// No other credentials: the token in the path is the permission. One
/// HTTP `Range` (`bytes=a-b`, `bytes=a-`, `bytes=-n`); `HEAD` gives the
/// headers only. The name segment is informational.
#[utoipa::path(
    get,
    path = "/api/v1/stream/{token}/{name}",
    tag = "media",
    operation_id = "getStream",
    params(
        ("token" = String, Path, description = "Token of the stream link"),
        ("name" = String, Path, description = "File name (informational)"),
        ("Range" = Option<String>, Header, description = "One byte range"),
    ),
    responses(
        (status = 200, description = "The whole file", content_type = "application/octet-stream"),
        (status = 206, description = "The requested range", content_type = "application/octet-stream"),
        (status = 401, description = "Invalid or expired link, or its session ended", body = ApiError),
        (status = 404, description = "The file is gone or not reachable", body = ApiError),
        (status = 416, description = "The range is outside the file"),
    )
)]
pub(crate) async fn stream(
    State(library): State<Library>,
    State(media): State<Media>,
    State(auth): State<Auth>,
    State(activity): State<Activity>,
    UrlPath((token, _name)): UrlPath<(String, String)>,
    headers: HeaderMap,
) -> Result<Response, AuthError> {
    let claims = media.streams().check(&token, now_ms())?;
    auth.session_live(claims.session_id).await?;
    let Some((source, rel)) = locate(&library, claims.target).await? else {
        return Err(AuthError::NotFound("no such file"));
    };
    let guard = match claims.target {
        Target::File(_) => Some(activity.begin(ActivityKind::Playback)),
        Target::Sidecar(_) | Target::Hls(_) => None,
    };
    send(&media, source, rel, &headers, guard).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tokens_round_trip_and_reject_tampering() {
        let s = Streams::new();
        let t = s.sign(Target::File(42), 2_000, "sess-1");
        let c = s.check(&t, 1_000).expect("valid");
        assert_eq!(c.target, Target::File(42));
        assert_eq!(c.expires_ms, 2_000);
        assert_eq!(c.session_id, "sess-1");
        let side = s.sign(Target::Sidecar(7), 2_000, "s");
        assert_eq!(s.check(&side, 0).unwrap().target, Target::Sidecar(7));

        // Expired.
        assert_eq!(
            s.check(&t, 2_000),
            Err(AuthError::Unauthorized("stream link expired"))
        );
        // Another key (a restarted server).
        assert!(Streams::new().check(&t, 1_000).is_err());
        // Every flipped bit of the token is caught.
        let raw = URL_SAFE_NO_PAD.decode(&t).unwrap();
        for i in 0..raw.len() {
            for bit in 0..8 {
                let mut bad = raw.clone();
                bad[i] ^= 1 << bit;
                assert!(s.check(&URL_SAFE_NO_PAD.encode(&bad), 1_000).is_err());
            }
        }
        // Garbage, empty, truncated, oversized.
        for junk in ["", "x", "....", &t[..t.len() - 2], &"A".repeat(4096)] {
            assert!(s.check(junk, 1_000).is_err(), "{junk}");
        }
    }

    #[test]
    fn hmac_matches_rfc_4231() {
        // RFC 4231 test case 2 uses a short key; ours is always 32 bytes,
        // so check against case 1 padded: key = 0x0b * 20 (zero-padded to
        // 32 bytes is the same HMAC key block).
        let mut key = [0u8; 32];
        key[..20].fill(0x0b);
        let mac = hmac(&key, b"Hi There");
        let hex: String = mac.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(
            hex,
            "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
        );
    }

    /// Pieces a hostile or broken path is made of.
    const PIECES: &[&str] = &[
        "..",
        ".",
        "",
        "Movies",
        "a.mkv",
        "link_out",
        "dir_out",
        "secret.txt",
        "ok_link",
        "%2e%2e",
        "..\\..",
        "/etc/passwd",
        "\0",
        "~",
        "Movies/../..",
        "C:",
        "//",
        "\u{2025}",
        "data",
    ];

    /// root/ with files and links in and out; a secret next to it.
    #[cfg(unix)]
    fn fixture() -> (tempfile::TempDir, std::path::PathBuf) {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().join("media");
        std::fs::create_dir_all(root.join("Movies")).unwrap();
        std::fs::write(root.join("Movies/a.mkv"), b"inside").unwrap();
        std::fs::write(tmp.path().join("secret.txt"), b"outside").unwrap();
        std::fs::create_dir_all(tmp.path().join("data")).unwrap();
        std::fs::write(tmp.path().join("data/secret.txt"), b"outside").unwrap();
        std::os::unix::fs::symlink("../secret.txt", root.join("link_out")).unwrap();
        std::os::unix::fs::symlink(tmp.path(), root.join("dir_out")).unwrap();
        std::os::unix::fs::symlink("Movies/a.mkv", root.join("ok_link")).unwrap();
        (tmp, root)
    }

    #[cfg(unix)]
    #[test]
    fn known_escapes_are_refused() {
        use crate::media::inside;
        let (_tmp, root) = fixture();
        for bad in [
            "../secret.txt",
            "Movies/../../secret.txt",
            "link_out",
            "dir_out/secret.txt",
            "/../secret.txt",
            "Movies",
            "",
            "./Movies/a.mkv",
        ] {
            assert_eq!(inside(&root, bad), None, "{bad}");
        }
        let canon = std::fs::canonicalize(&root).unwrap();
        assert_eq!(
            inside(&root, "/Movies/a.mkv"),
            Some(canon.join("Movies/a.mkv"))
        );
        // A link that stays inside is fine (same file).
        assert_eq!(inside(&root, "ok_link"), Some(canon.join("Movies/a.mkv")));
        // Out through a link and back in: still the same inside file.
        assert_eq!(
            inside(&root, "dir_out/media/Movies/a.mkv"),
            Some(canon.join("Movies/a.mkv"))
        );
    }

    #[cfg(unix)]
    mod fuzz {
        use super::*;
        use proptest::prelude::*;

        proptest! {
            #![proptest_config(ProptestConfig::with_cases(2000))]

            /// Whatever the path, `inside` gives nothing or an existing file
            /// under the canonical root — never the secret next to it.
            #[test]
            fn paths_never_leave_the_root(
                pieces in proptest::collection::vec(proptest::sample::select(PIECES), 0..7),
                lead in any::<bool>(),
                junk in "[ -~]{0,12}",
            ) {
                let (_tmp, root) = fixture();
                let canon = std::fs::canonicalize(&root).unwrap();
                let mut rel = pieces.join("/");
                if lead {
                    rel.insert(0, '/');
                }
                for candidate in [rel.clone(), format!("{rel}{junk}"), format!("{junk}/{rel}")] {
                    if let Some(p) = crate::media::inside(&root, &candidate) {
                        prop_assert!(p.starts_with(&canon), "{candidate} -> {p:?}");
                        prop_assert!(p.is_file());
                        prop_assert_eq!(std::fs::read(&p).unwrap(), b"inside".to_vec());
                    }
                }
            }
        }
    }

    #[test]
    fn content_types_and_names() {
        assert_eq!(content_type("Films/Dune (2021).MKV"), "video/x-matroska");
        assert_eq!(content_type("a/b.mp4"), "video/mp4");
        assert_eq!(content_type("a/b.en.srt"), "application/x-subrip");
        assert_eq!(content_type("noext"), "application/octet-stream");
        assert_eq!(content_type("dir.mkv/file"), "application/octet-stream");
        assert_eq!(encode_segment("Dune (2021).mkv"), "Dune%20%282021%29.mkv");
        assert_eq!(
            encode_segment("Фильм.mkv"),
            "%D0%A4%D0%B8%D0%BB%D1%8C%D0%BC.mkv"
        );
    }
}
