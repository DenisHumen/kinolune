// SPDX-License-Identifier: MPL-2.0
//! GQL `ChannelPanels` (TWI-037), full builds only. The client id and the
//! persisted-query hash come from the signed remote config. Parsing has no
//! network and is public, so both flavors test it on fixtures.

use serde::Deserialize;

use super::markdown::{SafeLink, parse_markdown};
use super::{ChannelPanels, MAX_PANELS, Panel, PanelsError};

/// Default GQL endpoint.
#[cfg(pa_twitch_extras)]
pub(super) const GQL_URL: &str = "https://gql.twitch.tv/gql";

/// Most characters of a panel title we keep.
const MAX_TITLE: usize = 120;

#[cfg(pa_twitch_extras)]
pub(super) fn request_body(
    settings: &super::GqlPanelsSettings,
    channel_id: &str,
) -> serde_json::Value {
    serde_json::json!({
        "operationName": super::PANELS_OPERATION,
        "variables": { "id": channel_id },
        "extensions": {
            "persistedQuery": {
                "version": 1,
                "sha256Hash": settings.panels_hash,
            },
        },
    })
}

/// Sends `ChannelPanels` and parses the answer.
#[cfg(pa_twitch_extras)]
pub(super) async fn fetch_panels(
    transport: &dyn crate::transport::Transport,
    url: &str,
    settings: &super::GqlPanelsSettings,
    channel_id: &str,
) -> Result<ChannelPanels, PanelsError> {
    use crate::transport::{HttpRequest, Method};

    let body = serde_json::to_vec(&request_body(settings, channel_id))
        .map_err(|e| PanelsError::Decode(e.to_string()))?;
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
        .map_err(|e| PanelsError::Transport(e.0))?;
    parse_response(response.status, &response.body)
}

/// The banner of the channel page; `None` without one or on any failure.
#[cfg(pa_twitch_extras)]
pub(super) async fn fetch_banner(
    transport: &dyn crate::transport::Transport,
    url: &str,
    settings: &super::GqlPanelsSettings,
    channel_id: &str,
) -> Option<String> {
    use crate::transport::{HttpRequest, Method};

    let body = serde_json::json!({
        "query": "query($id: ID!) { user(id: $id) { bannerImageURL } }",
        "variables": { "id": channel_id },
    });
    let response = transport
        .send(HttpRequest {
            method: Method::Post,
            url: url.to_owned(),
            headers: vec![
                ("Client-ID".to_owned(), settings.client_id.clone()),
                ("Content-Type".to_owned(), "application/json".to_owned()),
            ],
            body: serde_json::to_vec(&body).ok(),
        })
        .await
        .ok()?;
    parse_banner(&response.body)
}

/// The `https` banner of a `bannerImageURL` answer.
pub fn parse_banner(body: &[u8]) -> Option<String> {
    let answer: serde_json::Value = serde_json::from_slice(body).ok()?;
    let url = answer.pointer("/data/user/bannerImageURL")?.as_str()?;
    let url = SafeLink::parse(url)?.url;
    url.to_ascii_lowercase()
        .starts_with("https://")
        .then_some(url)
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
    user: Option<User>,
}

#[derive(Deserialize)]
struct User {
    #[serde(default)]
    panels: Option<Vec<Option<GqlPanel>>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct GqlPanel {
    #[serde(default)]
    id: Option<String>,
    /// `DEFAULT` or `EXTENSION`.
    #[serde(default, rename = "type")]
    kind: Option<String>,
    #[serde(default, rename = "__typename")]
    typename: Option<String>,
    #[serde(default)]
    title: Option<String>,
    #[serde(default, rename = "imageURL")]
    image_url: Option<String>,
    #[serde(default, rename = "linkURL")]
    link_url: Option<String>,
    #[serde(default)]
    description: Option<String>,
}

impl GqlPanel {
    fn is_extension(&self) -> bool {
        let kind = self.kind.as_deref().unwrap_or("");
        let typename = self.typename.as_deref().unwrap_or("");
        kind.eq_ignore_ascii_case("EXTENSION") || typename == "ExtensionPanel"
    }
}

/// Maps a `ChannelPanels` answer to the channel's panels. An unknown
/// channel gives no panels; extension panels are counted, not kept; links
/// that are not `http`/`https` and non-`https` images are dropped.
pub fn parse_response(status: u16, body: &[u8]) -> Result<ChannelPanels, PanelsError> {
    let parsed: Response = serde_json::from_slice(body).map_err(|e| {
        if (200..300).contains(&status) {
            PanelsError::Decode(e.to_string())
        } else {
            PanelsError::Gql {
                status,
                message: String::from_utf8_lossy(&body[..body.len().min(200)]).into_owned(),
            }
        }
    })?;
    if let Some(error) = parsed.errors.first() {
        let lower = error.message.to_ascii_lowercase();
        return Err(if lower.contains("persistedquerynotfound") {
            PanelsError::GqlHashInvalid
        } else if lower.contains("integrity") {
            PanelsError::IntegrityRequired
        } else {
            PanelsError::Gql {
                status,
                message: error.message.chars().take(200).collect(),
            }
        });
    }
    if !(200..300).contains(&status) {
        return Err(PanelsError::Gql {
            status,
            message: parsed.message.unwrap_or_default(),
        });
    }
    let raw = parsed
        .data
        .and_then(|d| d.user)
        .and_then(|u| u.panels)
        .unwrap_or_default();
    let mut out = ChannelPanels::default();
    for (index, panel) in raw.into_iter().flatten().enumerate() {
        if panel.is_extension() {
            out.extensions_hidden += 1;
            continue;
        }
        if out.panels.len() >= MAX_PANELS {
            break;
        }
        let image_url = panel
            .image_url
            .as_deref()
            .and_then(SafeLink::parse)
            .filter(|l| l.url.to_ascii_lowercase().starts_with("https://"))
            .map(|l| l.url);
        let parsed = Panel {
            id: panel
                .id
                .filter(|id| !id.is_empty())
                .unwrap_or_else(|| format!("panel-{index}")),
            title: panel
                .title
                .map(|t| t.trim().chars().take(MAX_TITLE).collect::<String>())
                .filter(|t| !t.is_empty()),
            image_url,
            link: panel.link_url.as_deref().and_then(SafeLink::parse),
            body: parse_markdown(panel.description.as_deref().unwrap_or("")),
        };
        if !parsed.is_empty() {
            out.panels.push(parsed);
        }
    }
    Ok(out)
}
