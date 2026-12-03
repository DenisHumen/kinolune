// SPDX-License-Identifier: MPL-2.0
//! Plain GQL `users(logins:)` (TWI-003), full builds only. The client id
//! comes from the signed remote config. Parsing has no network and is
//! public, so both flavors test it on fixtures.

use serde::Deserialize;

use super::{PublicCategory, PublicChannel, PublicError, PublicStream};
use crate::util::parse_rfc3339_ms;

/// Default GQL endpoint.
#[cfg(pa_twitch_native)]
pub(super) const GQL_URL: &str = "https://gql.twitch.tv/gql";

/// The query: logins go in as a variable, never into the query text.
pub const PUBLIC_QUERY: &str = "query PublicChannels($logins: [String!]) { \
    users(logins: $logins) { id login displayName profileImageURL(width: 150) \
    stream { id title viewersCount createdAt game { id name displayName } } } }";

/// Most characters of a stream title we keep.
const MAX_TITLE: usize = 300;

#[cfg(pa_twitch_native)]
pub(super) fn request_body(logins: &[String]) -> serde_json::Value {
    serde_json::json!({
        "operationName": "PublicChannels",
        "query": PUBLIC_QUERY,
        "variables": { "logins": logins },
    })
}

/// Sends the query for `logins` and parses the answer.
#[cfg(pa_twitch_native)]
pub(super) async fn fetch_channels(
    transport: &dyn crate::transport::Transport,
    url: &str,
    settings: &super::GqlPublicSettings,
    logins: &[String],
) -> Result<Vec<PublicChannel>, PublicError> {
    use crate::transport::{HttpRequest, Method};

    let body = serde_json::to_vec(&request_body(logins))
        .map_err(|e| PublicError::Decode(e.to_string()))?;
    let request = HttpRequest {
        method: Method::Post,
        url: url.to_owned(),
        headers: vec![
            ("Client-ID".to_owned(), settings.client_id.clone()),
            ("Content-Type".to_owned(), "application/json".to_owned()),
        ],
        body: Some(body),
    };
    let response = transport
        .send(request)
        .await
        .map_err(|e| PublicError::Transport(e.0))?;
    parse_response(response.status, &response.body)
}

#[derive(Deserialize)]
struct Response {
    #[serde(default)]
    data: Option<Data>,
    #[serde(default)]
    errors: Vec<GqlError>,
    #[serde(default)]
    message: Option<String>,
}

#[derive(Deserialize)]
struct GqlError {
    #[serde(default)]
    message: String,
}

#[derive(Deserialize)]
struct Data {
    #[serde(default)]
    users: Option<Vec<Option<User>>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct User {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    login: Option<String>,
    #[serde(default)]
    display_name: Option<String>,
    #[serde(default, rename = "profileImageURL")]
    profile_image_url: Option<String>,
    #[serde(default)]
    stream: Option<Stream>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Stream {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    title: Option<String>,
    #[serde(default)]
    viewers_count: Option<u64>,
    #[serde(default)]
    created_at: Option<String>,
    #[serde(default)]
    game: Option<Game>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Game {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    display_name: Option<String>,
}

/// Maps a `users(logins:)` answer to channels. Twitch answers `null` for an
/// unknown login; such entries, entries without a numeric id and avatars
/// that are not `https` are dropped.
pub fn parse_response(status: u16, body: &[u8]) -> Result<Vec<PublicChannel>, PublicError> {
    let parsed: Response = serde_json::from_slice(body).map_err(|e| {
        if (200..300).contains(&status) {
            PublicError::Decode(e.to_string())
        } else {
            PublicError::Gql {
                status,
                message: String::from_utf8_lossy(&body[..body.len().min(200)]).into_owned(),
            }
        }
    })?;
    if let Some(error) = parsed.errors.first() {
        return Err(
            if error.message.to_ascii_lowercase().contains("integrity") {
                PublicError::IntegrityRequired
            } else {
                PublicError::Gql {
                    status,
                    message: error.message.chars().take(200).collect(),
                }
            },
        );
    }
    if !(200..300).contains(&status) {
        return Err(PublicError::Gql {
            status,
            message: parsed.message.unwrap_or_default(),
        });
    }
    let users = parsed
        .data
        .ok_or_else(|| PublicError::Decode("no data".to_owned()))?
        .users
        .unwrap_or_default();
    Ok(users.into_iter().flatten().filter_map(channel).collect())
}

fn channel(user: User) -> Option<PublicChannel> {
    let user_id = user.id.filter(|id| is_user_id(id))?;
    let login = super::normalize_login(user.login.as_deref()?)?;
    let display_name = user
        .display_name
        .map(|n| n.trim().to_owned())
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| login.clone());
    let avatar_url = user
        .profile_image_url
        .filter(|u| u.to_ascii_lowercase().starts_with("https://"));
    let live = user.stream.and_then(|s| {
        Some(PublicStream {
            id: s.id.filter(|id| !id.is_empty())?,
            title: s
                .title
                .unwrap_or_default()
                .trim()
                .chars()
                .take(MAX_TITLE)
                .collect(),
            viewers: s.viewers_count.unwrap_or(0),
            started_at_ms: s.created_at.as_deref().and_then(parse_rfc3339_ms),
            category: s.game.and_then(|g| {
                let name = g.display_name.or(g.name).filter(|n| !n.is_empty())?;
                Some(PublicCategory {
                    id: g.id.filter(|id| !id.is_empty())?,
                    name,
                })
            }),
        })
    });
    Some(PublicChannel {
        user_id,
        login,
        display_name,
        avatar_url,
        live,
    })
}

/// Twitch user ids are decimal numbers.
fn is_user_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 20 && id.bytes().all(|b| b.is_ascii_digit())
}
