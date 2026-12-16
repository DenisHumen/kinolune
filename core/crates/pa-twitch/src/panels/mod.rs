// SPDX-License-Identifier: MPL-2.0
//! Channel panels, «Ссылки канала» (TWI-037): the banners and links a
//! streamer puts under the stream on Twitch.
//!
//! Helix has no endpoint for panels (checked against the Helix reference,
//! 06 §1.1: `channels` gives only the title, category, tags and the
//! language; `users` gives the description). So:
//!
//! - **Full builds**, flag `twitch.panels_gql` on in the signed remote
//!   config and a persisted-query hash for [`PANELS_OPERATION`] in
//!   `twitch.persisted_queries` (like the chapters, ADR-0047 and TWI-030):
//!   GQL `ChannelPanels` ([`PanelsClient::panels`]).
//! - **Store builds**, or the flag off: no GQL request is ever made; the app
//!   shows the channel description from Helix with clickable links
//!   ([`description_blocks`]) and «Все панели — на Twitch».
//!
//! Every panel is cleaned before it leaves this module:
//!
//! - the text is a subset of Markdown ([`parse_markdown`]): paragraphs,
//!   bullet and numbered lists, **bold**, links and bare URLs; headings
//!   become bold paragraphs, images and HTML tags are dropped;
//! - only `http` and `https` links survive ([`SafeLink::parse`]); a link
//!   with user info (`https://twitch.tv@evil.example`) is dropped too, so
//!   the domain the app shows («откроется в браузере · example.com») is the
//!   one the browser opens;
//! - the banner image must be `https`;
//! - extension panels are not shown, only counted
//!   ([`ChannelPanels::extensions_hidden`]: «Расширения — на Twitch»).
//!
//! Answers are cached for at most 24 hours ([`crate::MAX_CACHE_TTL`],
//! TWI-007). Banner images go through `pa-imagecache` in the app.

mod gql;
mod markdown;

use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_remote_config::{ClientContext, RemoteConfig};

use crate::cache::TtlCache;
use crate::playback::Flavor;
use crate::transport::{Clock, SystemClock, Transport};

pub use gql::{parse_banner, parse_response};
pub use markdown::{Block, Inline, SafeLink, description_blocks, parse_markdown};

/// Name of the GQL operation whose persisted-query hash the remote config
/// must carry in `twitch.persisted_queries` for panels from GQL.
pub const PANELS_OPERATION: &str = "ChannelPanels";

/// Remote-config flag that allows panels from GQL (full builds only).
pub const PANELS_FLAG: &str = "twitch.panels_gql";

/// How long the panels of a channel are kept: 24 hours, the most the
/// Twitch rules allow (TWI-007).
pub const PANELS_CACHE_TTL: Duration = crate::MAX_CACHE_TTL;

/// Most channels kept in the panels cache.
const CACHE_CAPACITY: usize = 64;

/// Most panels kept of one channel: Twitch allows 25 per channel.
pub const MAX_PANELS: usize = 25;

/// One panel under the stream.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Panel {
    /// Twitch panel id.
    pub id: String,
    /// Heading; `None` when the streamer left it empty.
    pub title: Option<String>,
    /// Banner image (`https` only).
    pub image_url: Option<String>,
    /// Where the banner leads (`http` or `https` only).
    pub link: Option<SafeLink>,
    /// The text, parsed from the Markdown subset.
    pub body: Vec<Block>,
}

impl Panel {
    /// Every link of the panel: the banner's first, then those of the
    /// text, without doubles. The app counts them on the «Ссылки канала»
    /// tab.
    pub fn links(&self) -> Vec<&SafeLink> {
        let mut out: Vec<&SafeLink> = Vec::new();
        let text_links = self.body.iter().flat_map(Block::links);
        for link in self.link.iter().chain(text_links) {
            if !out.iter().any(|l| l.url == link.url) {
                out.push(link);
            }
        }
        out
    }

    /// Nothing to show: no title, no image, no link and no text.
    pub fn is_empty(&self) -> bool {
        self.title.is_none()
            && self.image_url.is_none()
            && self.link.is_none()
            && self.body.is_empty()
    }
}

/// The panels of one channel.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ChannelPanels {
    /// Default panels, in the channel's order.
    pub panels: Vec<Panel>,
    /// Extension panels that are not shown («Расширения — на Twitch»).
    pub extensions_hidden: usize,
    /// The banner over the channel page (`https`; DSN-047). Helix only has
    /// the picture of an offline player.
    pub banner_url: Option<String>,
}

impl ChannelPanels {
    /// Number of distinct links on all panels (the badge of the tab).
    pub fn link_count(&self) -> usize {
        let mut urls: Vec<&str> = self
            .panels
            .iter()
            .flat_map(Panel::links)
            .map(|l| l.url.as_str())
            .collect();
        urls.sort_unstable();
        urls.dedup();
        urls.len()
    }
}

/// Why panels are not asked from GQL.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PanelsGqlOff {
    /// Store builds never talk to GQL (ADR-0011 §5).
    StoreBuild,
    /// The flag is off, killed, or the config has no GQL client id.
    FlagOff,
    /// The flag is on but the config has no hash for [`PANELS_OPERATION`].
    MissingQueryHash,
}

/// GQL settings from the signed remote config.
#[derive(Clone, PartialEq, Eq)]
pub struct GqlPanelsSettings {
    /// GQL `Client-ID` (public web client id from the config).
    pub client_id: String,
    /// Persisted-query hash of [`PANELS_OPERATION`].
    pub panels_hash: String,
}

impl std::fmt::Debug for GqlPanelsSettings {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("GqlPanelsSettings")
            .field("panels_hash", &self.panels_hash)
            .finish_non_exhaustive()
    }
}

/// Whether this client may ask GQL for panels.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PanelsGql {
    /// No GQL request is ever made.
    Off(PanelsGqlOff),
    /// GQL `ChannelPanels` with these settings (acted on in full builds only).
    On(GqlPanelsSettings),
}

impl PanelsGql {
    /// For this build ([`Flavor::CURRENT`]).
    pub fn resolve(config: &RemoteConfig, ctx: &ClientContext) -> Self {
        Self::resolve_for(config, ctx, Flavor::CURRENT)
    }

    /// For a given flavor (tests and diagnostics). Panels from GQL need
    /// the GQL client of the native player (`twitch.gql_playback`, like the
    /// chapters) and their own flag.
    pub fn resolve_for(config: &RemoteConfig, ctx: &ClientContext, flavor: Flavor) -> Self {
        if flavor == Flavor::Store {
            return PanelsGql::Off(PanelsGqlOff::StoreBuild);
        }
        let twitch = config.twitch_flags(ctx);
        if !twitch.gql_playback || !config.is_enabled(PANELS_FLAG, ctx) {
            return PanelsGql::Off(PanelsGqlOff::FlagOff);
        }
        match (
            twitch.gql_client_id,
            twitch.persisted_queries.get(PANELS_OPERATION),
        ) {
            (Some(client_id), Some(hash)) if !client_id.is_empty() && !hash.is_empty() => {
                PanelsGql::On(GqlPanelsSettings {
                    client_id,
                    panels_hash: hash.clone(),
                })
            }
            (None, _) => PanelsGql::Off(PanelsGqlOff::FlagOff),
            _ => PanelsGql::Off(PanelsGqlOff::MissingQueryHash),
        }
    }

    /// GQL is allowed by the config.
    pub fn is_on(&self) -> bool {
        matches!(self, PanelsGql::On(_))
    }
}

/// Panel failures. GQL codes match the monitoring names of 06 §2.7.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum PanelsError {
    /// Panels come from the Helix description in this build or config.
    #[error("channel panels are not available here")]
    Unavailable(PanelsGqlOff),
    /// No response from GQL.
    #[error("network error: {0}")]
    Transport(String),
    /// GQL does not know the persisted-query hash: the config is stale.
    #[error("Twitch GQL rejected the persisted-query hash")]
    GqlHashInvalid,
    /// GQL wants a client-integrity token, which we do not produce.
    #[error("Twitch GQL requires a client-integrity token")]
    IntegrityRequired,
    /// Any other GQL failure.
    #[error("Twitch GQL error {status}: {message}")]
    Gql {
        /// HTTP status.
        status: u16,
        /// Error message (short).
        message: String,
    },
    /// The answer is not what we expect.
    #[error("unexpected Twitch data: {0}")]
    Decode(String),
}

impl PanelsError {
    /// Stable code for logs and diagnostics.
    pub fn code(&self) -> &'static str {
        match self {
            PanelsError::Unavailable(_) => "unavailable",
            PanelsError::Transport(_) => "network",
            PanelsError::GqlHashInvalid => "gql_hash_invalid",
            PanelsError::IntegrityRequired => "integrity_required",
            PanelsError::Gql { .. } => "gql_error",
            PanelsError::Decode(_) => "decode",
        }
    }
}

/// Loads and caches the panels of channels.
pub struct PanelsClient {
    gql: PanelsGql,
    clock: Arc<dyn Clock>,
    cache: Mutex<TtlCache<String, ChannelPanels>>,
    #[cfg(pa_twitch_extras)]
    transport: Arc<dyn Transport>,
    #[cfg(pa_twitch_extras)]
    gql_url: String,
}

impl PanelsClient {
    /// A client; `transport` is used only for GQL in full builds.
    pub fn new(gql: PanelsGql, transport: Arc<dyn Transport>) -> Self {
        Self::with_clock(gql, transport, Arc::new(SystemClock))
    }

    /// A client with an injected clock (tests).
    pub fn with_clock(
        gql: PanelsGql,
        transport: Arc<dyn Transport>,
        clock: Arc<dyn Clock>,
    ) -> Self {
        #[cfg(not(pa_twitch_extras))]
        let _ = transport;
        Self {
            gql,
            clock,
            cache: Mutex::new(TtlCache::new(PANELS_CACHE_TTL, CACHE_CAPACITY)),
            #[cfg(pa_twitch_extras)]
            transport,
            #[cfg(pa_twitch_extras)]
            gql_url: gql::GQL_URL.to_owned(),
        }
    }

    /// Overrides the GQL endpoint (tests, mirrors).
    #[cfg(pa_twitch_extras)]
    pub fn with_gql_endpoint(mut self, url: &str) -> Self {
        url.trim_end_matches('/').clone_into(&mut self.gql_url);
        self
    }

    /// The GQL setting.
    pub fn gql(&self) -> &PanelsGql {
        &self.gql
    }

    /// Whether [`PanelsClient::panels`] may send a GQL request. Always
    /// false in store builds, whatever the config says.
    pub fn uses_gql(&self) -> bool {
        cfg!(pa_twitch_extras) && self.gql.is_on()
    }

    /// The panels of the channel with Twitch user id `channel_id`, from the
    /// cache (at most 24 hours old) or GQL. [`PanelsError::Unavailable`]
    /// tells the app to show the Helix description instead.
    pub async fn panels(&self, channel_id: &str) -> Result<ChannelPanels, PanelsError> {
        let off = match &self.gql {
            PanelsGql::Off(off) => Some(*off),
            PanelsGql::On(_) if !cfg!(pa_twitch_extras) => Some(PanelsGqlOff::StoreBuild),
            PanelsGql::On(_) => None,
        };
        if let Some(off) = off {
            return Err(PanelsError::Unavailable(off));
        }
        if !is_user_id(channel_id) {
            return Err(PanelsError::Decode("not a Twitch user id".to_owned()));
        }
        let now = self.clock.now();
        if let Some(hit) = self.lock_cache().get(&channel_id.to_owned(), now) {
            return Ok(hit);
        }
        let fetched = self.fetch(channel_id).await?;
        self.lock_cache()
            .insert(channel_id.to_owned(), fetched.clone(), now);
        Ok(fetched)
    }

    /// Forgets the cached panels (sign-out, «Обновить»).
    pub fn clear_cache(&self) {
        self.lock_cache().clear();
    }

    #[cfg(pa_twitch_extras)]
    async fn fetch(&self, channel_id: &str) -> Result<ChannelPanels, PanelsError> {
        let PanelsGql::On(settings) = &self.gql else {
            return Err(PanelsError::Unavailable(PanelsGqlOff::FlagOff));
        };
        let mut panels =
            gql::fetch_panels(&*self.transport, &self.gql_url, settings, channel_id).await?;
        // Without it the page looks as before.
        panels.banner_url =
            gql::fetch_banner(&*self.transport, &self.gql_url, settings, channel_id).await;
        Ok(panels)
    }

    #[cfg(not(pa_twitch_extras))]
    async fn fetch(&self, _channel_id: &str) -> Result<ChannelPanels, PanelsError> {
        Err(PanelsError::Unavailable(PanelsGqlOff::StoreBuild))
    }

    fn lock_cache(&self) -> std::sync::MutexGuard<'_, TtlCache<String, ChannelPanels>> {
        self.cache
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}

/// Twitch user ids are decimal numbers.
fn is_user_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 20 && id.bytes().all(|b| b.is_ascii_digit())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn user_ids_are_digits() {
        assert!(is_user_id("7001"));
        assert!(!is_user_id(""));
        assert!(!is_user_id("70 01"));
        assert!(!is_user_id("1\"}"));
    }

    #[test]
    fn settings_debug_hides_the_client_id() {
        let s = GqlPanelsSettings {
            client_id: "secret-ish-client".into(),
            panels_hash: "abc".into(),
        };
        let text = format!("{s:?}");
        assert!(!text.contains("secret-ish-client"), "{text}");
    }

    #[test]
    fn link_count_ignores_doubles_across_panels() {
        let link = SafeLink::parse("https://example.com/a").unwrap();
        let panel = Panel {
            id: "1".into(),
            title: None,
            image_url: None,
            link: Some(link.clone()),
            body: parse_markdown("Again: https://example.com/a and https://shop.example.com"),
        };
        let panels = ChannelPanels {
            panels: vec![
                panel.clone(),
                Panel {
                    id: "2".into(),
                    ..panel
                },
            ],
            ..ChannelPanels::default()
        };
        assert_eq!(panels.link_count(), 2);
        assert_eq!(panels.panels[0].links().len(), 2);
    }
}
