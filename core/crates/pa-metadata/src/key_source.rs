// SPDX-License-Identifier: MPL-2.0
//! `ApiKeySource`: the one place that decides which key a provider client
//! uses (SUB-003, ADR-0136 §3).
//!
//! Order, the same for every provider with a key:
//!
//! 1. the user's own key ("свой ключ"), when set;
//! 2. our service with quotas ([`proxy`](crate::proxy), SUB-014), only when
//!    [`Entitlements`] allows [`Feature::ProviderQuota`] **and** the user
//!    turned it on; when it has no answer (the share of the day is used up,
//!    it is down), the client goes on with
//! 3. the key of the build (`PA_*_API_KEY`, or `CARGO_PA_*_API_KEY` from the
//!    Flutter build hook; never in git, builds from source have none).
//!
//! The compile-time keys of every provider live in one table,
//! [`Provider::build_key`]; the `Keys::*_from_build` helpers only delegate
//! to it. Fanart.tv keeps its own rule on top (the project key is the
//! `api_key`, the personal key rides along as `client_key`, ADR-0132):
//! that is how the API wants both keys, not a different choice.
//!
//! Limits and quota errors of the providers map to one [`KeyFailure`] with
//! a stable [`code`](KeyFailure::code), so the UI handles them in one way.

use std::sync::Arc;
use std::time::Duration;

use pa_runtime::{Entitlements, Feature, LocalFree};

use crate::fetch::FetchError;
use crate::key::{ApiKey, KeySource, Keys};
use crate::opensubtitles::OpenSubtitlesError;
use crate::proxy::ProxyRoute;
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
    /// Our service may answer (SUB-014); if it does not, the key of the
    /// build, if any.
    Proxy,
    /// Nothing: the client sends no request (and serves its cache).
    NoKey,
}

/// Chooses keys for the provider clients (see the module docs).
#[derive(Clone)]
pub struct ApiKeySource {
    entitlements: Arc<dyn Entitlements>,
    proxy: Option<Arc<ProxyRoute>>,
}

impl std::fmt::Debug for ApiKeySource {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ApiKeySource")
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
            proxy: None,
        }
    }

    /// For tests of callers: Kinolune+ that is there while `open` says so.
    #[cfg(feature = "plus-emulator")]
    pub fn emulated(open: Arc<std::sync::atomic::AtomicBool>) -> Self {
        struct While(Arc<std::sync::atomic::AtomicBool>);
        impl Entitlements for While {
            fn allows(&self, _: Feature) -> bool {
                self.0.load(std::sync::atomic::Ordering::SeqCst)
            }
        }
        Self::new(Arc::new(While(open)))
    }

    /// No account, no backend: the user's key, else the build's.
    pub fn local_free() -> Self {
        Self::new(Arc::new(LocalFree))
    }

    /// Adds the way through our service (SUB-014). It is used only while
    /// [`Feature::ProviderQuota`] is allowed and the user has it on.
    pub fn with_proxy(mut self, route: Arc<ProxyRoute>) -> Self {
        self.proxy = Some(route);
        self
    }

    /// True when our service may be asked: configured, turned on and
    /// [`Feature::ProviderQuota`] allowed.
    pub fn proxy_allowed(&self) -> bool {
        self.proxy.as_ref().is_some_and(|r| r.is_on())
            && self.entitlements.allows(Feature::ProviderQuota)
    }

    /// Our service for the next request to `provider`: not with the user's
    /// own key, which always wins.
    pub fn proxy(&self, provider: Provider, keys: &Keys) -> Option<&ProxyRoute> {
        self.proxy
            .as_deref()
            .filter(|_| keys.user().is_none())
            .filter(|_| ProxyRoute::serves(provider) && self.proxy_allowed())
    }

    /// The keys of `provider`: the build's plus the user's own, if given.
    /// Provider clients build their [`Keys`] only through here.
    pub fn keys(&self, provider: Provider, user_key: Option<&str>) -> Keys {
        Keys::from_build(provider).with_user_key(user_key)
    }

    /// Whether requests to `provider` have any way to go: a key, or our
    /// service.
    pub fn usable(&self, provider: Provider, keys: &Keys) -> bool {
        self.choose(provider, keys) != KeyChoice::NoKey
    }

    /// The choice for the next request: user → our service → build → none.
    pub fn choose(&self, provider: Provider, keys: &Keys) -> KeyChoice {
        if self.proxy(provider, keys).is_some() {
            return KeyChoice::Proxy;
        }
        match keys.active() {
            Some((key, source)) => KeyChoice::Key(key.clone(), source),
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

    struct Nobody;

    impl crate::proxy::ProxySender for Nobody {
        fn send(&self, _: &str) -> Result<crate::http::HttpResponse, crate::http::TransportError> {
            panic!("choosing sends nothing")
        }
    }

    fn route(on: bool) -> Arc<ProxyRoute> {
        let clock = Arc::new(crate::clock::ManualClock::at_unix(1));
        let route = ProxyRoute::new(Arc::new(Nobody), clock);
        route.set_on(on);
        Arc::new(route)
    }

    fn subscribed() -> ApiKeySource {
        ApiKeySource::new(Arc::new(Only(vec![Feature::ProviderQuota]))).with_proxy(route(true))
    }

    fn key(choice: &KeyChoice) -> Option<(&str, KeySource)> {
        match choice {
            KeyChoice::Key(k, s) => Some((k.expose(), *s)),
            _ => None,
        }
    }

    #[test]
    fn order_is_user_then_our_service_then_build() {
        let source = subscribed();
        let both = Keys::none()
            .with_project_key(Some("build"))
            .with_user_key(Some("mine"));
        let build = Keys::none().with_project_key(Some("build"));
        for p in [Provider::Tmdb, Provider::Fanart, Provider::OpenSubtitles] {
            assert_eq!(
                key(&source.choose(p, &both)),
                Some(("mine", KeySource::User))
            );
            assert_eq!(source.choose(p, &build), KeyChoice::Proxy);
            assert_eq!(source.choose(p, &Keys::none()), KeyChoice::Proxy);
        }
        // Our service does not ask these.
        for p in [Provider::Subdl, Provider::Ai] {
            assert_eq!(
                key(&source.choose(p, &build)),
                Some(("build", KeySource::Project))
            );
            assert_eq!(source.choose(p, &Keys::none()), KeyChoice::NoKey);
        }
    }

    #[test]
    fn our_service_needs_the_subscription_and_the_switch() {
        let none = Keys::none();
        let build = Keys::none().with_project_key(Some("build"));
        let other = Arc::new(Only(vec![Feature::Push, Feature::Ai]));
        for source in [
            ApiKeySource::local_free().with_proxy(route(true)),
            ApiKeySource::new(other).with_proxy(route(true)),
            ApiKeySource::new(Arc::new(Only(vec![Feature::ProviderQuota]))),
            ApiKeySource::new(Arc::new(Only(vec![Feature::ProviderQuota])))
                .with_proxy(route(false)),
        ] {
            assert!(!source.proxy_allowed());
            assert_eq!(source.choose(Provider::Tmdb, &none), KeyChoice::NoKey);
            assert!(!source.usable(Provider::Tmdb, &none));
            assert_eq!(
                key(&source.choose(Provider::Tmdb, &build)),
                Some(("build", KeySource::Project))
            );
        }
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
        assert_eq!(
            ApiKeySource::local_free().choose(Provider::Ai, &keys),
            KeyChoice::NoKey
        );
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
            source.choose(Provider::Tmdb, &Keys::none().with_user_key(Some("s3cret")))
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
