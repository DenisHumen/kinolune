// SPDX-License-Identifier: MPL-2.0
//! Clips through GQL `VideoAccessToken_Clip` (BUG-065), full builds only.
//!
//! A clip is a set of MP4 files, one per quality, on Twitch's clip CDN.
//! GQL gives their URLs and a signed playback token; the files are read
//! with `?sig=<signature>&token=<value>` appended, like the web player
//! does. Nothing else is changed: no ad, sub-only or region check is
//! bypassed (a clip Twitch does not hand out has no token).

use serde::Deserialize;
use serde_json::json;

use super::{CLIP_ACCESS_TOKEN_OPERATION, PlaybackAccessToken, PlaybackError};
use crate::transport::{HttpRequest, Method, Transport};
use crate::util::encode_query_component;

/// One quality of a clip.
#[derive(Debug, Clone, PartialEq)]
pub struct ClipQuality {
    /// Twitch's label: the picture height (`1080`, `720`, …).
    pub quality: String,
    /// Picture height, when the label is a number.
    pub height: Option<u32>,
    /// Frames per second, when given.
    pub frame_rate: Option<f32>,
    /// Signed HTTPS URL of the MP4 file.
    pub url: String,
}

/// A resolved clip: its qualities, best first.
#[derive(Debug, Clone, PartialEq)]
pub struct ClipPlayback {
    /// The clip's slug.
    pub slug: String,
    /// Qualities by height, then frame rate, best first.
    pub qualities: Vec<ClipQuality>,
}

/// Request body. Only the slug: the regular site query.
pub(super) fn request_body(hash: &str, slug: &str) -> serde_json::Value {
    json!({
        "operationName": CLIP_ACCESS_TOKEN_OPERATION,
        "variables": { "slug": slug },
        "extensions": {
            "persistedQuery": { "version": 1, "sha256Hash": hash },
        },
    })
}

#[derive(Deserialize)]
struct Response {
    #[serde(default)]
    data: Option<Data>,
    #[serde(default)]
    errors: Vec<GqlError>,
}

#[derive(Deserialize)]
struct Data {
    #[serde(default)]
    clip: Option<RawClip>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawClip {
    #[serde(default)]
    playback_access_token: Option<RawToken>,
    #[serde(default)]
    video_qualities: Option<Vec<RawQuality>>,
    /// Newer answers keep the qualities per asset (landscape first).
    #[serde(default)]
    assets: Option<Vec<RawAsset>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawAsset {
    #[serde(default)]
    video_qualities: Option<Vec<RawQuality>>,
}

#[derive(Deserialize)]
struct RawToken {
    value: String,
    signature: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawQuality {
    #[serde(default)]
    quality: String,
    #[serde(default)]
    frame_rate: Option<f64>,
    #[serde(rename = "sourceURL", default)]
    source_url: String,
}

#[derive(Deserialize)]
struct GqlError {
    #[serde(default)]
    message: String,
}

/// Hosts clip files come from. Any other URL in the answer is dropped:
/// the player never reads from a host the answer made up. Since December
/// 2026 Twitch serves clip files from its CloudFront distributions
/// (`https://<id>.cloudfront.net/nauth/<uuid>/…/index.mp4`, still signed
/// with `sig` and `token`); the answer itself comes from `gql.twitch.tv`
/// over TLS, so the suffix check stays a second line of defence.
const CLIP_HOST_SUFFIXES: [&str; 4] = [
    ".twitchcdn.net",
    ".twitch.tv",
    ".ttvnw.net",
    ".cloudfront.net",
];

fn clip_host_ok(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://") else {
        return false;
    };
    let host = rest
        .split(['/', '?', '#'])
        .next()
        .unwrap_or_default()
        .to_ascii_lowercase();
    if host.contains('@') || host.contains(':') || host.is_empty() {
        return false;
    }
    CLIP_HOST_SUFFIXES.iter().any(|s| host.ends_with(s))
}

/// The signed URL of a clip file: `source_url` with `sig` and `token`
/// appended. `None` when the URL is not an HTTPS clip CDN URL.
pub fn signed_clip_url(source_url: &str, token: &PlaybackAccessToken) -> Option<String> {
    if !clip_host_ok(source_url) {
        return None;
    }
    let sep = if source_url.contains('?') { '&' } else { '?' };
    Some(format!(
        "{source_url}{sep}sig={}&token={}",
        encode_query_component(&token.signature),
        encode_query_component(&token.value),
    ))
}

/// Sends the request and maps the answer.
pub(super) async fn fetch_clip(
    transport: &dyn Transport,
    url: &str,
    client_id: &str,
    hash: &str,
    slug: &str,
) -> Result<ClipPlayback, PlaybackError> {
    let body = serde_json::to_vec(&request_body(hash, slug))
        .map_err(|e| PlaybackError::Decode(e.to_string()))?;
    let request = HttpRequest {
        method: Method::Post,
        url: url.to_owned(),
        headers: vec![
            ("Client-ID".to_owned(), client_id.to_owned()),
            ("Content-Type".to_owned(), "application/json".to_owned()),
        ],
        body: Some(body),
    };
    let response = transport
        .send(request)
        .await
        .map_err(|e| PlaybackError::Transport(e.0))?;
    parse_response(response.status, &response.body, slug)
}

/// Maps a GQL answer to the clip's qualities.
pub fn parse_response(status: u16, body: &[u8], slug: &str) -> Result<ClipPlayback, PlaybackError> {
    let parsed: Response = serde_json::from_slice(body).map_err(|e| {
        if (200..300).contains(&status) {
            PlaybackError::Decode(e.to_string())
        } else {
            PlaybackError::Gql {
                status,
                message: String::from_utf8_lossy(&body[..body.len().min(200)]).into_owned(),
            }
        }
    })?;
    if let Some(error) = parsed.errors.first() {
        let lower = error.message.to_ascii_lowercase();
        return Err(if lower.contains("persistedquerynotfound") {
            PlaybackError::GqlHashInvalid
        } else if lower.contains("integrity") {
            PlaybackError::IntegrityRequired
        } else {
            PlaybackError::Gql {
                status,
                message: error.message.clone(),
            }
        });
    }
    if !(200..300).contains(&status) {
        return Err(PlaybackError::Gql {
            status,
            message: String::new(),
        });
    }
    let clip = parsed
        .data
        .and_then(|d| d.clip)
        .ok_or(PlaybackError::NotFound)?;
    // No token: Twitch does not hand this clip out (deleted, restricted).
    let token = clip
        .playback_access_token
        .ok_or(PlaybackError::Unavailable)?;
    let token = PlaybackAccessToken {
        value: token.value,
        signature: token.signature,
    };
    let raw = match clip.video_qualities {
        Some(q) if !q.is_empty() => q,
        _ => clip
            .assets
            .unwrap_or_default()
            .into_iter()
            .find_map(|a| a.video_qualities.filter(|q| !q.is_empty()))
            .unwrap_or_default(),
    };
    let mut qualities: Vec<ClipQuality> = raw
        .into_iter()
        .filter_map(|q| {
            let url = signed_clip_url(&q.source_url, &token)?;
            Some(ClipQuality {
                height: q.quality.trim_end_matches('p').parse().ok(),
                frame_rate: q.frame_rate.filter(|f| *f > 0.0).map(|f| f as f32),
                quality: q.quality,
                url,
            })
        })
        .collect();
    if qualities.is_empty() {
        return Err(PlaybackError::Unavailable);
    }
    qualities.sort_by(|a, b| {
        b.height.unwrap_or(0).cmp(&a.height.unwrap_or(0)).then(
            b.frame_rate
                .unwrap_or(0.0)
                .total_cmp(&a.frame_rate.unwrap_or(0.0)),
        )
    });
    Ok(ClipPlayback {
        slug: slug.to_owned(),
        qualities,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn token() -> PlaybackAccessToken {
        PlaybackAccessToken {
            value: r#"{"clip_uri":"x","expires":1}"#.into(),
            signature: "abc123".into(),
        }
    }

    #[test]
    fn signed_url_appends_sig_and_encoded_token() {
        let url = signed_clip_url(
            "https://production.assets.clips.twitchcdn.net/v2/media/x/video.mp4",
            &token(),
        )
        .unwrap();
        assert!(url.starts_with("https://production.assets.clips.twitchcdn.net/v2/media/x/video.mp4?sig=abc123&token=%7B"));
        assert!(!url.contains('"'));
        let with_query = signed_clip_url("https://a.twitchcdn.net/v.mp4?x=1", &token()).unwrap();
        assert!(with_query.contains("v.mp4?x=1&sig=abc123&token="));
    }

    #[test]
    fn signed_url_accepts_twitch_cloudfront_clips() {
        let url = signed_clip_url(
            "https://d1ndex63qxojbr.cloudfront.net/nauth/x/landscape/h264/1080/index.mp4",
            &token(),
        )
        .unwrap();
        assert!(url.starts_with(
            "https://d1ndex63qxojbr.cloudfront.net/nauth/x/landscape/h264/1080/index.mp4?sig=abc123&token=%7B"
        ));
        assert!(signed_clip_url("https://cloudfront.net.evil.example/v.mp4", &token()).is_none());
        assert!(signed_clip_url("http://d1.cloudfront.net/v.mp4", &token()).is_none());
    }

    #[test]
    fn signed_url_refuses_foreign_and_plain_hosts() {
        for url in [
            "http://production.assets.clips.twitchcdn.net/v.mp4",
            "https://evil.example/v.mp4",
            "https://twitchcdn.net.evil.example/v.mp4",
            "https://user@a.twitchcdn.net/v.mp4",
            "https://a.twitchcdn.net:8443/v.mp4",
            "file:///etc/passwd",
            "",
        ] {
            assert_eq!(signed_clip_url(url, &token()), None, "{url}");
        }
    }

    #[test]
    fn request_body_names_operation_and_slug() {
        let b = request_body("hash", "Funny-Slug_1");
        assert_eq!(b["operationName"], CLIP_ACCESS_TOKEN_OPERATION);
        assert_eq!(b["variables"]["slug"], "Funny-Slug_1");
        assert_eq!(b["extensions"]["persistedQuery"]["sha256Hash"], "hash");
    }
}
