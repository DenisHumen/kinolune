// SPDX-License-Identifier: MPL-2.0
//! `ApiKeySource`: the one place that decides which key a provider client
//! uses (SUB-003, ADR-0136 §3).
//!
//! Order, the same for every provider with a key:
//!
//! 1. the user's own key ("свой ключ"), when set;
//! 2. the key of the build (`PA_*_API_KEY`, or `CARGO_PA_*_API_KEY` from the
//!    Flutter build hook; never in git, builds from source have none);
//! 3. later (SUB-014) our proxy with quotas, only when [`Entitlements`]
//!    allows [`Feature::ProviderQuota`] and a proxy is configured. Until
//!    then no proxy exists, so nothing goes anywhere else.
//!
//! The compile-time keys of every provider live in one table,
//! [`Provider::build_key`]; the `Keys::*_from_build` helpers only delegate
//! to it. Fanart.tv keeps its own rule on top (the project key is the
//! `api_key`, the personal key rides along as `client_key`, ADR-0132):
//! that is how the API wants both keys, not a different choice.
//!
//! Limits and quota errors of the providers map to one [`KeyFailure`] with
//! a stable [`code`](KeyFailure::code), so the UI (and later the switch
//! "proxy quota used up → your own key", SUB-014) handles them in one way.

use std::sync::Arc;
use std::time::Duration;

use pa_runtime::{Entitlements, Feature, LocalFree};

use crate::fetch::FetchError;
use crate::key::{ApiKey, KeySource, Keys};
use crate::opensubtitles::OpenSubtitlesError;
use crate::subdl::SubdlError;
use crate::tmdb::TmdbError;

/// A provider whose requests need an API key.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum Provider {
    /// TMDB (META-009).
    Tmdb,
    /// OpenSubtitles consumer «Api-Key» (PLAY-008).
    OpenSubtitles,
    /// Subdl (PLAY-016).
    Subdl,
    /// Fanart.tv project key (META-012).
    Fanart,
    /// An OpenAI-compatible model with the user's own key (`pa-ai`,
    /// SUB-007). Builds never carry one: the project does not pay for the
    /// users' AI (ADR-0136 §2), so only the user's key or, later, our
    /// service behind `Feature::Ai` answer.
    Ai,
}

impl Provider {
    /// Every provider with a key.
    pub const ALL: [Self; 5] = [
        Self::Tmdb,
        Self::OpenSubtitles,
        Self::Subdl,
        Self::Fanart,
        Self::Ai,
    ];

    /// Stable name (`tmdb`, `opensubtitles`…).
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Tmdb => "tmdb",
            Self::OpenSubtitles => "opensubtitles",
            Self::Subdl => "subdl",
            Self::Fanart => "fanart",
            Self::Ai => "ai",
        }
    }

    /// The key compiled into this build, if any: the one table of
    /// `PA_*_API_KEY` / `CARGO_PA_*_API_KEY`.
    pub fn build_key(self) -> Option<ApiKey> {
        let raw = match self {
            Self::Tmdb => option_env!("PA_TMDB_API_KEY").or(option_env!("CARGO_PA_TMDB_API_KEY")),
            Self::OpenSubtitles => option_env!("PA_OPENSUBTITLES_API_KEY")
                .or(option_env!("CARGO_PA_OPENSUBTITLES_API_KEY")),
            Self::Subdl => {
                option_env!("PA_SUBDL_API_KEY").or(option_env!("CARGO_PA_SUBDL_API_KEY"))
            }
            Self::Fanart => {
                option_env!("PA_FANART_API_KEY").or(option_env!("CARGO_PA_FANART_API_KEY"))
            }
            // Never a build key for AI (see the variant).
            Self::Ai => None,
        };
        raw.and_then(ApiKey::new)
    }

    /// True when this build ships a key for the provider.
    pub fn has_build_key(self) -> bool {
        self.build_key().is_some()
    }
}

/// What a client should use for its next request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeyChoice {
    /// A key of its own: the user's or the build's.
    Key(ApiKey, KeySource),
    /// No key of its own; our proxy with quotas may answer (SUB-014).
    Proxy,
    /// Nothing: the client sends no request (and serves its cache).
    NoKey,
}

/// Chooses keys for the provider clients (see the module docs).
pub struct ApiKeySource {
    entitlements: Arc<dyn Entitlements>,
    proxy_base: Option<String>,
}

impl std::fmt::Debug for ApiKeySource {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ApiKeySource")
            .field("proxy_base", &self.proxy_base)
            .field("proxy_allowed", &self.proxy_allowed())
            .finish()
    }
}

impl Default for ApiKeySource {
    fn default() -> Self {
        Self::local_free()
    }
}

impl ApiKeySource {
    /// Asks `entitlements` before the proxy step; no proxy configured.
    pub fn new(entitlements: Arc<dyn Entitlements>) -> Self {
        Self {
            entitlements,
            proxy_base: None,
        }
    }

    /// No account, no backend: the user's key, else the build's.
    pub fn local_free() -> Self {
        Self::new(Arc::new(LocalFree))
    }

    /// Sets the base URL of our proxy (SUB-014). The proxy is used only
    /// while [`Feature::ProviderQuota`] is allowed.
    pub fn with_proxy(mut self, base_url: &str) -> Self {
        let base = base_url.trim();
        self.proxy_base = (!base.is_empty()).then(|| base.to_owned());
        self
    }

    /// The proxy's base URL, if one is configured and allowed now.
    pub fn proxy_base(&self) -> Option<&str> {
        self.proxy_allowed()
            .then_some(self.proxy_base.as_deref())
            .flatten()
    }

    /// True when the proxy step is available now: configured and
    /// [`Feature::ProviderQuota`] allowed.
    pub fn proxy_allowed(&self) -> bool {
        self.proxy_base.is_some() && self.entitlements.allows(Feature::ProviderQuota)
    }

    /// The keys of `provider`: the build's plus the user's own, if given.
    /// Provider clients build their [`Keys`] only through here.
    pub fn keys(&self, provider: Provider, user_key: Option<&str>) -> Keys {
        Keys::from_build(provider).with_user_key(user_key)
    }

    /// The choice for the next request: user → build → proxy → none.
    pub fn choose(&self, keys: &Keys) -> KeyChoice {
        match keys.active() {
            Some((key, source)) => KeyChoice::Key(key.clone(), source),
            None if self.proxy_allowed() => KeyChoice::Proxy,
            None => KeyChoice::NoKey,
        }
    }
}

/// A key-related failure of any provider, with one stable code.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeyFailure {
    /// No key at all: nothing was sent.
    NoKey,
    /// The provider refused the key (401/403).
    Rejected,
    /// Too many requests, still after the client's backoff.
    RateLimited {
        /// What the provider asked to wait, if it said.
        retry_after: Option<Duration>,
    },
    /// The key's (or the IP's) quota for the period is used up.
    QuotaExhausted {
        /// When the quota is renewed (ISO 8601, UTC), if the provider said.
        reset_time_utc: Option<String>,
    },
}

impl KeyFailure {
    /// Stable code for the UI and logs: `no_key`, `key_rejected`,
    /// `rate_limited`, `quota_exhausted`.
    pub fn code(&self) -> &'static str {
        match self {
            Self::NoKey => "no_key",
            Self::Rejected => "key_rejected",
            Self::RateLimited { .. } => "rate_limited",
            Self::QuotaExhausted { .. } => "quota_exhausted",
        }
    }

    /// True when the user's own key would help (a used-up or refused key,
    /// or none at all), as opposed to waiting a little.
    pub fn own_key_helps(&self) -> bool {
        !matches!(self, Self::RateLimited { .. })
    }
}

/// Errors that may be a [`KeyFailure`].
pub trait AsKeyFailure {
    /// The key-related failure behind this error, if it is one.
    fn key_failure(&self) -> Option<KeyFailure>;
}

impl AsKeyFailure for TmdbError {
    fn key_failure(&self) -> Option<KeyFailure> {
        match self {
            Self::NoKey => Some(KeyFailure::NoKey),
            Self::Unauthorized => Some(KeyFailure::Rejected),
            Self::RateLimited { retry_after, .. } => Some(KeyFailure::RateLimited {
                retry_after: *retry_after,
            }),
            _ => None,
        }
    }
}

impl AsKeyFailure for OpenSubtitlesError {
    fn key_failure(&self) -> Option<KeyFailure> {
        match self {
            Self::NoKey => Some(KeyFailure::NoKey),
            Self::KeyRejected(_) => Some(KeyFailure::Rejected),
            Self::QuotaExhausted { reset_time_utc } => Some(KeyFailure::QuotaExhausted {
                reset_time_utc: reset_time_utc.clone(),
            }),
            Self::Busy { status: 429, .. } => Some(KeyFailure::RateLimited { retry_after: None }),
            _ => None,
        }
    }
}

impl AsKeyFailure for SubdlError {
    fn key_failure(&self) -> Option<KeyFailure> {
        match self {
            Self::NoKey => Some(KeyFailure::NoKey),
            Self::KeyRejected(_) => Some(KeyFailure::Rejected),
            Self::QuotaExhausted => Some(KeyFailure::QuotaExhausted {
                reset_time_utc: None,
            }),
            Self::Busy { status: 429, .. } => Some(KeyFailure::RateLimited { retry_after: None }),
            _ => None,
        }
    }
}

/// Fanart.tv and the keyless providers share [`FetchError`].
impl AsKeyFailure for FetchError {
    fn key_failure(&self) -> Option<KeyFailure> {
        match self {
            Self::RateLimited { retry_after, .. } => Some(KeyFailure::RateLimited {
                retry_after: *retry_after,
            }),
            Self::Http {
                status: 401 | 403, ..
            } => Some(KeyFailure::Rejected),
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Only(Vec<Feature>);

    impl Entitlements for Only {
        fn allows(&self, feature: Feature) -> bool {
            self.0.contains(&feature)
        }
    }

    fn subscribed() -> ApiKeySource {
        ApiKeySource::new(Arc::new(Only(vec![Feature::ProviderQuota])))
            .with_proxy("https://proxy.invalid")
    }

    fn key(choice: &KeyChoice) -> Option<(&str, KeySource)> {
        match choice {
            KeyChoice::Key(k, s) => Some((k.expose(), *s)),
            _ => None,
        }
    }

    #[test]
    fn order_is_user_then_build_then_proxy() {
        let source = subscribed();
        let both = Keys::none()
            .with_project_key(Some("build"))
            .with_user_key(Some("mine"));
        assert_eq!(key(&source.choose(&both)), Some(("mine", KeySource::User)));
        let build = Keys::none().with_project_key(Some("build"));
        assert_eq!(
            key(&source.choose(&build)),
            Some(("build", KeySource::Project))
        );
        assert_eq!(source.choose(&Keys::none()), KeyChoice::Proxy);
    }

    #[test]
    fn no_proxy_without_the_entitlement() {
        let source = ApiKeySource::local_free().with_proxy("https://proxy.invalid");
        assert!(!source.proxy_allowed());
        assert_eq!(source.proxy_base(), None);
        assert_eq!(source.choose(&Keys::none()), KeyChoice::NoKey);
        let other = ApiKeySource::new(Arc::new(Only(vec![Feature::Push, Feature::Ai])))
            .with_proxy("https://proxy.invalid");
        assert_eq!(other.choose(&Keys::none()), KeyChoice::NoKey);
    }

    #[test]
    fn no_proxy_until_one_is_configured() {
        let source = ApiKeySource::new(Arc::new(Only(vec![Feature::ProviderQuota])));
        assert!(!source.proxy_allowed());
        assert_eq!(source.choose(&Keys::none()), KeyChoice::NoKey);
        let blank =
            ApiKeySource::new(Arc::new(Only(vec![Feature::ProviderQuota]))).with_proxy("  ");
        assert!(!blank.proxy_allowed());
        assert_eq!(subscribed().proxy_base(), Some("https://proxy.invalid"));
    }

    #[test]
    fn keys_take_the_build_key_and_the_user_key() {
        let source = ApiKeySource::local_free();
        for provider in Provider::ALL {
            let keys = source.keys(provider, Some(" mine "));
            assert_eq!(keys.user().map(ApiKey::expose), Some("mine"));
            assert_eq!(keys.project(), provider.build_key().as_ref());
            assert_eq!(keys, Keys::from_build(provider).with_user_key(Some("mine")));
            assert_eq!(
                source.keys(provider, Some("changeme")).user(),
                None,
                "{}",
                provider.as_str()
            );
        }
    }

    #[test]
    fn ai_never_has_a_build_key() {
        assert_eq!(Provider::Ai.build_key(), None);
        assert!(!Provider::Ai.has_build_key());
        let keys = ApiKeySource::local_free().keys(Provider::Ai, None);
        assert_eq!(ApiKeySource::local_free().choose(&keys), KeyChoice::NoKey);
    }

    #[test]
    fn legacy_helpers_delegate_to_the_table() {
        assert_eq!(Keys::tmdb_from_build(), Keys::from_build(Provider::Tmdb));
        assert_eq!(
            Keys::opensubtitles_from_build(),
            Keys::from_build(Provider::OpenSubtitles)
        );
        assert_eq!(Keys::subdl_from_build(), Keys::from_build(Provider::Subdl));
        assert_eq!(
            Keys::fanart_from_build(),
            Keys::from_build(Provider::Fanart)
        );
    }

    #[test]
    fn debug_never_shows_keys() {
        let source = subscribed();
        let shown = format!(
            "{source:?} {:?}",
            source.choose(&Keys::none().with_user_key(Some("s3cret")))
        );
        assert!(!shown.contains("s3cret"), "{shown}");
    }

    #[test]
    fn provider_errors_share_one_code() {
        let cases: Vec<(Option<KeyFailure>, Option<&str>)> = vec![
            (TmdbError::NoKey.key_failure(), Some("no_key")),
            (TmdbError::Unauthorized.key_failure(), Some("key_rejected")),
            (
                TmdbError::RateLimited {
                    attempts: 3,
                    retry_after: Some(Duration::from_secs(2)),
                }
                .key_failure(),
                Some("rate_limited"),
            ),
            (TmdbError::NotFound("x".into()).key_failure(), None),
            (OpenSubtitlesError::NoKey.key_failure(), Some("no_key")),
            (
                OpenSubtitlesError::KeyRejected(403).key_failure(),
                Some("key_rejected"),
            ),
            (
                OpenSubtitlesError::QuotaExhausted {
                    reset_time_utc: Some("2026-12-04T00:00:00Z".into()),
                }
                .key_failure(),
                Some("quota_exhausted"),
            ),
            (
                OpenSubtitlesError::Busy {
                    status: 429,
                    attempts: 3,
                }
                .key_failure(),
                Some("rate_limited"),
            ),
            (
                OpenSubtitlesError::Busy {
                    status: 503,
                    attempts: 3,
                }
                .key_failure(),
                None,
            ),
            (SubdlError::NoKey.key_failure(), Some("no_key")),
            (
                SubdlError::KeyRejected(401).key_failure(),
                Some("key_rejected"),
            ),
            (
                SubdlError::QuotaExhausted.key_failure(),
                Some("quota_exhausted"),
            ),
            (
                FetchError::RateLimited {
                    provider: "fanart",
                    attempts: 3,
                    retry_after: None,
                }
                .key_failure(),
                Some("rate_limited"),
            ),
            (
                FetchError::Http {
                    provider: "fanart",
                    status: 401,
                    message: String::new(),
                }
                .key_failure(),
                Some("key_rejected"),
            ),
            (FetchError::Transport("down".into()).key_failure(), None),
        ];
        for (failure, code) in cases {
            assert_eq!(failure.as_ref().map(KeyFailure::code), code, "{failure:?}");
        }
    }

    #[test]
    fn own_key_helps_except_when_waiting_is_enough() {
        assert!(KeyFailure::NoKey.own_key_helps());
        assert!(KeyFailure::Rejected.own_key_helps());
        assert!(
            KeyFailure::QuotaExhausted {
                reset_time_utc: None
            }
            .own_key_helps()
        );
        assert!(!KeyFailure::RateLimited { retry_after: None }.own_key_helps());
    }
}
