// SPDX-License-Identifier: MPL-2.0
//! Twitch without signing in (TWI-003, prototype): public data of the
//! channels in the local favourites.
//!
//! Helix answers only with a token, and a token needs either a sign-in
//! (Device Code Flow, TWI-002) or a client secret, which a public client
//! must not carry (06 §1.3). So without a sign-in the app knows only what
//! the user typed: a login. This module answers, for a list of logins,
//! the numeric user id (which the TWI-007 model keys favourites by), the
//! display name, the avatar and whether the channel is live now (title,
//! category, viewers, start time).
//!
//! - **Full builds**, flag [`PUBLIC_FLAG`] on in the signed remote config
//!   and the GQL client of the native player configured
//!   (`twitch.gql_playback`, like the chapters and the panels): one plain
//!   GQL query `users(logins:)` per batch of [`MAX_LOGINS_PER_REQUEST`]
//!   logins ([`PublicClient::channels`]). No persisted-query hash: the
//!   nightly canary (TWI-020) already relies on plain queries.
//! - **Store builds**, or the flag off: no request is ever made;
//!   [`PublicError::Unavailable`] tells the app to show the favourites
//!   from its settings and «Войдите, чтобы видеть, кто в эфире».
//!
//! Answers are cached for [`PUBLIC_CACHE_TTL`] (live status changes often;
//! far below the 24-hour limit of TWI-007), unknown logins too, so a
//! favourites screen that refreshes every minute sends at most one request
//! per batch per minute. The report and the decision are in the ADR
//! «Twitch без входа» (`docs/adr/`).

mod gql;

use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_remote_config::{ClientContext, RemoteConfig};

use crate::cache::TtlCache;
use crate::playback::Flavor;
use crate::transport::{Clock, SystemClock, Transport};

pub use gql::{PUBLIC_QUERY, parse_response};

/// Remote-config flag that allows public channel data from GQL without a
/// sign-in (full builds only).
pub const PUBLIC_FLAG: &str = "twitch.public_gql";

/// How long the public data of a channel is kept: a minute, like the
/// `streams` cache of 06 §1.4.
pub const PUBLIC_CACHE_TTL: Duration = Duration::from_secs(60);

/// Most logins asked in one GQL request. Twitch does not document a limit
/// for `users(logins:)`; 50 keeps the request small and the answer well
/// under a megabyte.
pub const MAX_LOGINS_PER_REQUEST: usize = 50;

/// Most logins kept in the cache (favourites plus a few lookups).
const CACHE_CAPACITY: usize = 512;

/// Public data of one channel.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PublicChannel {
    /// Numeric Twitch user id (the key of `twitch_favorites`, TWI-007).
    pub user_id: String,
    /// Login, lower case.
    pub login: String,
    /// Display name (may differ from the login in case or script).
    pub display_name: String,
    /// Avatar (`https` only).
    pub avatar_url: Option<String>,
    /// The live stream, when the channel is live now.
    pub live: Option<PublicStream>,
}

/// A live stream seen without signing in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PublicStream {
    /// Stream id.
    pub id: String,
    /// Stream title.
    pub title: String,
    /// Viewers now.
    pub viewers: u64,
    /// Start time, Unix milliseconds.
    pub started_at_ms: Option<i64>,
    /// Current category.
    pub category: Option<PublicCategory>,
}

/// Category of a live stream.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PublicCategory {
    /// Twitch category (game) id.
    pub id: String,
    /// Display name of the category.
    pub name: String,
}

/// Why public data is not asked from GQL.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PublicGqlOff {
    /// Store builds never talk to GQL (ADR-0011 §5).
    StoreBuild,
    /// The flag is off, killed, or the config has no GQL client id.
    FlagOff,
}

/// GQL settings from the signed remote config.
#[derive(Clone, PartialEq, Eq)]
pub struct GqlPublicSettings {
    /// GQL `Client-ID` (public web client id from the config).
    pub client_id: String,
}

impl std::fmt::Debug for GqlPublicSettings {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("GqlPublicSettings").finish_non_exhaustive()
    }
}

/// Whether this client may ask GQL for public channel data.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PublicGql {
    /// No GQL request is ever made.
    Off(PublicGqlOff),
    /// Plain GQL `users(logins:)` with these settings (full builds only).
    On(GqlPublicSettings),
}

impl PublicGql {
    /// For this build ([`Flavor::CURRENT`]).
    pub fn resolve(config: &RemoteConfig, ctx: &ClientContext) -> Self {
        Self::resolve_for(config, ctx, Flavor::CURRENT)
    }

    /// For a given flavor (tests and diagnostics). Needs the GQL client of
    /// the native player (`twitch.gql_playback`) and its own flag, so one
    /// kill-switch on either turns it off without a release.
    pub fn resolve_for(config: &RemoteConfig, ctx: &ClientContext, flavor: Flavor) -> Self {
        if flavor == Flavor::Store {
            return PublicGql::Off(PublicGqlOff::StoreBuild);
        }
        let twitch = config.twitch_flags(ctx);
        if !twitch.gql_playback || !config.is_enabled(PUBLIC_FLAG, ctx) {
            return PublicGql::Off(PublicGqlOff::FlagOff);
        }
        match twitch.gql_client_id {
            Some(client_id) if !client_id.is_empty() => {
                PublicGql::On(GqlPublicSettings { client_id })
            }
            _ => PublicGql::Off(PublicGqlOff::FlagOff),
        }
    }

    /// GQL is allowed by the config.
    pub fn is_on(&self) -> bool {
        matches!(self, PublicGql::On(_))
    }
}

/// Failures of public data. GQL codes match the monitoring names of
/// 06 §2.7 and the canary (TWI-020).
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum PublicError {
    /// Without a sign-in only the favourites themselves are known here.
    #[error("public Twitch data is not available here")]
    Unavailable(PublicGqlOff),
    /// No response from GQL.
    #[error("network error: {0}")]
    Transport(String),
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

impl PublicError {
    /// Stable code for logs and diagnostics.
    pub fn code(&self) -> &'static str {
        match self {
            PublicError::Unavailable(_) => "unavailable",
            PublicError::Transport(_) => "network",
            PublicError::IntegrityRequired => "integrity_required",
            PublicError::Gql { .. } => "gql_error",
            PublicError::Decode(_) => "decode",
        }
    }
}

/// Turns what the user typed into a Twitch login: `name`, `@name`,
/// `twitch.tv/name` or `https://www.twitch.tv/name/videos`. Logins are
/// 1–25 characters of `a-z`, `0-9` and `_` (ADR-0049 §1). `None` for
/// anything else, so no unchecked text ever reaches a request.
pub fn normalize_login(input: &str) -> Option<String> {
    let mut text = input.trim();
    for scheme in ["https://", "http://"] {
        if let Some(rest) = strip_prefix_ignore_case(text, scheme) {
            text = rest;
        }
    }
    for host in ["www.twitch.tv/", "m.twitch.tv/", "twitch.tv/"] {
        if let Some(rest) = strip_prefix_ignore_case(text, host) {
            text = rest;
            break;
        }
    }
    let text = text.strip_prefix('@').unwrap_or(text);
    let login = text
        .split(['/', '?', '#'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    let valid = (1..=25).contains(&login.len())
        && login
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_');
    valid.then_some(login)
}

fn strip_prefix_ignore_case<'a>(text: &'a str, prefix: &str) -> Option<&'a str> {
    let head = text.get(..prefix.len())?;
    head.eq_ignore_ascii_case(prefix)
        .then(|| &text[prefix.len()..])
}

/// Loads and caches the public data of channels by login.
pub struct PublicClient {
    gql: PublicGql,
    clock: Arc<dyn Clock>,
    cache: Mutex<TtlCache<String, Option<PublicChannel>>>,
    #[cfg(pa_twitch_native)]
    transport: Arc<dyn Transport>,
    #[cfg(pa_twitch_native)]
    gql_url: String,
}

impl PublicClient {
    /// A client; `transport` is used only for GQL in full builds.
    pub fn new(gql: PublicGql, transport: Arc<dyn Transport>) -> Self {
        Self::with_clock(gql, transport, Arc::new(SystemClock))
    }

    /// A client with an injected clock (tests).
    pub fn with_clock(
        gql: PublicGql,
        transport: Arc<dyn Transport>,
        clock: Arc<dyn Clock>,
    ) -> Self {
        #[cfg(not(pa_twitch_native))]
        let _ = transport;
        Self {
            gql,
            clock,
            cache: Mutex::new(TtlCache::new(PUBLIC_CACHE_TTL, CACHE_CAPACITY)),
            #[cfg(pa_twitch_native)]
            transport,
            #[cfg(pa_twitch_native)]
            gql_url: gql::GQL_URL.to_owned(),
        }
    }

    /// Overrides the GQL endpoint (tests, mirrors).
    #[cfg(pa_twitch_native)]
    pub fn with_gql_endpoint(mut self, url: &str) -> Self {
        url.trim_end_matches('/').clone_into(&mut self.gql_url);
        self
    }

    /// The GQL setting.
    pub fn gql(&self) -> &PublicGql {
        &self.gql
    }

    /// Whether [`PublicClient::channels`] may send a GQL request. Always
    /// false in store builds, whatever the config says.
    pub fn uses_gql(&self) -> bool {
        cfg!(pa_twitch_native) && self.gql.is_on()
    }

    /// Public data of `logins` (any form [`normalize_login`] accepts), in
    /// the same order; `None` for a channel Twitch does not know (renamed,
    /// banned, deleted) or text that is not a login. Fresh answers come
    /// from the cache; the rest are asked in batches of
    /// [`MAX_LOGINS_PER_REQUEST`].
    pub async fn channels(
        &self,
        logins: &[&str],
    ) -> Result<Vec<Option<PublicChannel>>, PublicError> {
        if let Some(off) = self.off() {
            return Err(PublicError::Unavailable(off));
        }
        let normalized: Vec<Option<String>> = logins.iter().map(|l| normalize_login(l)).collect();
        let now = self.clock.now();
        let mut missing: Vec<String> = Vec::new();
        {
            let cache = self.lock_cache();
            for login in normalized.iter().flatten() {
                if cache.get(login, now).is_none() && !missing.contains(login) {
                    missing.push(login.clone());
                }
            }
        }
        let mut fetched: Vec<(String, Option<PublicChannel>)> = Vec::new();
        for batch in missing.chunks(MAX_LOGINS_PER_REQUEST) {
            let found = self.fetch(batch).await?;
            for login in batch {
                let channel = found.iter().find(|c| &c.login == login).cloned();
                fetched.push((login.clone(), channel));
            }
        }
        let mut cache = self.lock_cache();
        for (login, channel) in &fetched {
            cache.insert(login.clone(), channel.clone(), now);
        }
        Ok(normalized
            .iter()
            .map(|login| {
                let login = login.as_ref()?;
                fetched
                    .iter()
                    .find(|(l, _)| l == login)
                    .map(|(_, c)| c.clone())
                    .or_else(|| cache.get(login, now))
                    .flatten()
            })
            .collect())
    }

    /// Forgets the cached answers («Обновить»).
    pub fn clear_cache(&self) {
        self.lock_cache().clear();
    }

    fn off(&self) -> Option<PublicGqlOff> {
        match &self.gql {
            PublicGql::Off(off) => Some(*off),
            PublicGql::On(_) if !cfg!(pa_twitch_native) => Some(PublicGqlOff::StoreBuild),
            PublicGql::On(_) => None,
        }
    }

    #[cfg(pa_twitch_native)]
    async fn fetch(&self, logins: &[String]) -> Result<Vec<PublicChannel>, PublicError> {
        let PublicGql::On(settings) = &self.gql else {
            return Err(PublicError::Unavailable(PublicGqlOff::FlagOff));
        };
        gql::fetch_channels(&*self.transport, &self.gql_url, settings, logins).await
    }

    #[cfg(not(pa_twitch_native))]
    async fn fetch(&self, _logins: &[String]) -> Result<Vec<PublicChannel>, PublicError> {
        Err(PublicError::Unavailable(PublicGqlOff::StoreBuild))
    }

    fn lock_cache(&self) -> std::sync::MutexGuard<'_, TtlCache<String, Option<PublicChannel>>> {
        self.cache
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn logins_in_every_form_the_user_types() {
        for input in [
            "cozy_caster",
            "  Cozy_Caster ",
            "@cozy_caster",
            "twitch.tv/cozy_caster",
            "https://www.twitch.tv/Cozy_Caster/videos?filter=archives",
            "HTTP://m.twitch.tv/cozy_caster#chat",
        ] {
            assert_eq!(
                normalize_login(input).as_deref(),
                Some("cozy_caster"),
                "{input}"
            );
        }
    }

    #[test]
    fn text_that_is_not_a_login_is_refused() {
        for input in [
            "",
            "@",
            "two words",
            "a\"}) { id }",
            "кириллица",
            "https://example.com/cozy_caster",
            "abcdefghijklmnopqrstuvwxyz",
        ] {
            assert_eq!(normalize_login(input), None, "{input}");
        }
    }

    #[test]
    fn settings_debug_hides_the_client_id() {
        let s = GqlPublicSettings {
            client_id: "secret-ish-client".into(),
        };
        assert!(!format!("{s:?}").contains("secret-ish-client"));
    }
}
