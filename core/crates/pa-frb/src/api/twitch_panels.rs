// SPDX-License-Identifier: MPL-2.0
//! Channel panels for Dart (TWI-037, full builds only).
//!
//! [`twitch_channel_panels`] asks `pa_twitch::panels` for the «О канале»
//! panels of a channel: GQL `ChannelPanels` when the signed remote config
//! allows it (`twitch.gql_playback`, `twitch.panels_gql`, the query hash),
//! from a 24-hour cache otherwise. `None` tells the app to show the Helix
//! description instead («Все панели — на Twitch»).
//!
//! Panel text arrives already parsed (the Markdown subset of
//! `pa_twitch::panels::markdown`): runs of plain or bold text, links that
//! passed `SafeLink` (http/https only) and line breaks. Dart re-checks every
//! link before it can be opened.
//!
//! The API is the same in every flavor so the generated bindings are too;
//! store builds have no GQL code (`cfg(pa_twitch_native)`, ADR-0011 §5) and
//! always get `None` without touching the network.

use super::remote_config::CoreRemoteConfig;

/// A run of panel text. `is_break`: a line break (`text` is empty).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchPanelRun {
    pub text: String,
    pub bold: bool,
    /// Where a link leads (http or https); `None` for plain text.
    pub link_url: Option<String>,
    pub is_break: bool,
}

/// A paragraph (`items` empty) or a list (`paragraph` empty).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchPanelBlock {
    pub paragraph: Vec<CoreTwitchPanelRun>,
    pub items: Vec<Vec<CoreTwitchPanelRun>>,
    pub ordered: bool,
}

/// One default panel under the stream.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchPanel {
    pub id: String,
    pub title: Option<String>,
    /// Banner image (https).
    pub image_url: Option<String>,
    /// Where the banner leads (http or https).
    pub link_url: Option<String>,
    pub body: Vec<CoreTwitchPanelBlock>,
}

/// The panels of a channel.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchChannelPanels {
    pub panels: Vec<CoreTwitchPanel>,
    /// Extension panels left on Twitch («Расширения — на Twitch»).
    pub extensions_hidden: u32,
    /// The banner over the channel page (https), DSN-047.
    pub banner_url: Option<String>,
}

/// The panels of the channel with Twitch user id `channel_id`, or `None`
/// when they are not available here (store build, flag off, no hash,
/// network or decode error): the app then shows the Helix description.
/// Cached for 24 hours per channel; a config with other GQL settings
/// starts a fresh cache.
pub fn twitch_channel_panels(
    config: &CoreRemoteConfig,
    channel_id: String,
) -> Option<CoreTwitchChannelPanels> {
    #[cfg(pa_twitch_native)]
    {
        native::panels(config, &channel_id)
    }
    #[cfg(not(pa_twitch_native))]
    {
        let _ = (config, channel_id);
        None
    }
}

#[cfg(any(pa_twitch_native, test))]
mod convert {
    use super::{
        CoreTwitchChannelPanels, CoreTwitchPanel, CoreTwitchPanelBlock, CoreTwitchPanelRun,
    };
    use pa_twitch::panels::{Block, ChannelPanels, Inline, Panel};

    fn run(inline: &Inline) -> CoreTwitchPanelRun {
        match inline {
            Inline::Text { text, bold } => CoreTwitchPanelRun {
                text: text.clone(),
                bold: *bold,
                link_url: None,
                is_break: false,
            },
            Inline::Link { text, link, bold } => CoreTwitchPanelRun {
                text: text.clone(),
                bold: *bold,
                link_url: Some(link.url.clone()),
                is_break: false,
            },
            Inline::Break => CoreTwitchPanelRun {
                text: String::new(),
                bold: false,
                link_url: None,
                is_break: true,
            },
        }
    }

    fn runs(inlines: &[Inline]) -> Vec<CoreTwitchPanelRun> {
        inlines.iter().map(run).collect()
    }

    fn block(b: &Block) -> CoreTwitchPanelBlock {
        match b {
            Block::Paragraph(inlines) => CoreTwitchPanelBlock {
                paragraph: runs(inlines),
                items: Vec::new(),
                ordered: false,
            },
            Block::List { ordered, items } => CoreTwitchPanelBlock {
                paragraph: Vec::new(),
                items: items.iter().map(|i| runs(i)).collect(),
                ordered: *ordered,
            },
        }
    }

    fn panel(p: &Panel) -> CoreTwitchPanel {
        CoreTwitchPanel {
            id: p.id.clone(),
            title: p.title.clone(),
            image_url: p.image_url.clone(),
            link_url: p.link.as_ref().map(|l| l.url.clone()),
            body: p.body.iter().map(block).collect(),
        }
    }

    pub(super) fn channel(c: &ChannelPanels) -> CoreTwitchChannelPanels {
        CoreTwitchChannelPanels {
            panels: c.panels.iter().map(panel).collect(),
            extensions_hidden: u32::try_from(c.extensions_hidden).unwrap_or(u32::MAX),
            banner_url: c.banner_url.clone(),
        }
    }
}

#[cfg(pa_twitch_native)]
mod native {
    use std::sync::{Arc, Mutex, PoisonError};
    use std::time::Duration;

    use pa_twitch::panels::{PanelsClient, PanelsGql};

    use super::{CoreRemoteConfig, CoreTwitchChannelPanels};

    /// One client per GQL settings: it keeps the 24-hour cache across calls.
    static CLIENT: Mutex<Option<(PanelsGql, Arc<PanelsClient>)>> = Mutex::new(None);

    fn client(gql: PanelsGql) -> Option<Arc<PanelsClient>> {
        let mut slot = CLIENT.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some((current, client)) = slot.as_ref()
            && *current == gql
        {
            return Some(client.clone());
        }
        let transport = pa_twitch::ReqwestTransport::new(Duration::from_secs(15)).ok()?;
        let client = Arc::new(PanelsClient::new(gql.clone(), Arc::new(transport)));
        *slot = Some((gql, client.clone()));
        Some(client)
    }

    pub(super) fn panels(
        config: &CoreRemoteConfig,
        channel_id: &str,
    ) -> Option<CoreTwitchChannelPanels> {
        let (cfg, ctx) = config.config_and_context();
        let gql = PanelsGql::resolve(&cfg, &ctx);
        if !gql.is_on() {
            return None;
        }
        let client = client(gql)?;
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .ok()?;
        match rt.block_on(client.panels(channel_id)) {
            Ok(panels) => Some(super::convert::channel(&panels)),
            Err(e) => {
                eprintln!("Twitch panels {channel_id}: {}", e.code());
                None
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use pa_twitch::panels::parse_response;

    use super::convert::channel;

    #[test]
    fn panels_keep_text_links_breaks_and_lists() {
        let body = serde_json::json!({"data": {"user": {"id": "7001", "panels": [
            {"id": "1", "type": "DEFAULT", "__typename": "DefaultPanel",
             "title": "Support", "imageURL": "https://panels.example.com/a.png",
             "linkURL": "https://shop.example.com/x",
             "description": "**Hi** [shop](https://shop.example.com/x)\nnext\n\n- one\n- two"},
            {"id": "2", "type": "EXTENSION", "__typename": "ExtensionPanel"}
        ]}}});
        let parsed = parse_response(200, &serde_json::to_vec(&body).unwrap()).unwrap();
        let out = channel(&parsed);
        assert_eq!(out.extensions_hidden, 1);
        assert_eq!(out.panels.len(), 1);
        let p = &out.panels[0];
        assert_eq!(p.title.as_deref(), Some("Support"));
        assert_eq!(p.link_url.as_deref(), Some("https://shop.example.com/x"));
        let para = &p.body[0].paragraph;
        assert!(para.iter().any(|r| r.bold && r.text == "Hi"));
        assert!(
            para.iter()
                .any(|r| r.link_url.as_deref() == Some("https://shop.example.com/x"))
        );
        assert!(para.iter().any(|r| r.is_break));
        let list = &p.body[1];
        assert!(list.paragraph.is_empty());
        assert_eq!(list.items.len(), 2);
        assert!(!list.ordered);
    }
}
