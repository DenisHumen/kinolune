// SPDX-License-Identifier: MPL-2.0
//! `AiGate`: the app's one [`AiProvider`]. It turns the user's settings,
//! the key and `Entitlements` into a provider, or into "nothing is sent".

use std::sync::Arc;

use pa_metadata::http::HttpTransport;
use pa_metadata::key::{ApiKey, Keys};
use pa_metadata::key_source::{ApiKeySource, KeyChoice, KeyFailure, Provider};
use pa_runtime::{Entitlements, Feature, LocalFree};

use crate::{
    AiError, AiMode, AiProvider, AiReply, AiRequest, AiSettings, Endpoint, NameClue,
    OpenAiCompatible, ProviderKind,
};

/// Model name sent to our service until SUB-015 defines its own.
const SERVICE_MODEL: &str = "default";

/// The provider the app hands to AI features (see the crate docs).
///
/// Every call re-checks the settings and `Entitlements`, so turning AI off
/// or losing the subscription stops the next request, not only new ones.
pub struct AiGate {
    settings: AiSettings,
    entitlements: Arc<dyn Entitlements>,
    key_source: ApiKeySource,
    keys: Keys,
    service: Option<String>,
    transport: Arc<dyn HttpTransport>,
}

impl std::fmt::Debug for AiGate {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AiGate")
            .field("settings", &self.settings)
            .field("has_key", &self.keys.active().is_some())
            .field("service", &self.service)
            .field("kind", &self.kind())
            .finish()
    }
}

impl AiGate {
    /// A gate for `settings` that asks `entitlements` before our service
    /// and sends through `transport` (`UreqTransport` in the app).
    pub fn new(
        settings: AiSettings,
        entitlements: Arc<dyn Entitlements>,
        transport: Arc<dyn HttpTransport>,
    ) -> Self {
        let key_source = ApiKeySource::new(Arc::clone(&entitlements));
        let keys = key_source.keys(Provider::Ai, None);
        Self {
            settings,
            entitlements,
            key_source,
            keys,
            service: None,
            transport,
        }
    }

    /// No account, no backend: off, local model or own key only.
    pub fn local_free(settings: AiSettings, transport: Arc<dyn HttpTransport>) -> Self {
        Self::new(settings, Arc::new(LocalFree), transport)
    }

    /// The user's own key (from `pa-secrets`); `None` or blank clears it.
    pub fn with_user_key(mut self, user_key: Option<&str>) -> Self {
        self.keys = self.key_source.keys(Provider::Ai, user_key);
        self
    }

    /// The base URL of our AI service (SUB-015). Used only in
    /// [`AiMode::Service`] and only while `Feature::Ai` is allowed.
    pub fn with_service(mut self, base_url: &str) -> Self {
        let base = base_url.trim();
        self.service = (!base.is_empty()).then(|| base.to_owned());
        self
    }

    /// The user's settings.
    pub fn settings(&self) -> &AiSettings {
        &self.settings
    }

    /// True when a request may be sent now (the mode is on and, for our
    /// service, allowed and configured). Features hide their AI parts
    /// otherwise.
    pub fn is_on(&self) -> bool {
        self.kind() != ProviderKind::Off
    }

    /// The clue of a media file's `path`, for a request: the file name with
    /// up to `folders` (at most two) parent folders. `None` unless AI is on
    /// and the user agreed to send names ([`AiSettings::share_names`]).
    pub fn name_clue(&self, path: &str, folders: usize) -> Option<NameClue> {
        (self.is_on() && self.settings.share_names)
            .then(|| NameClue::from_path(path, folders))
            .flatten()
    }

    /// The assistant that ranks recognition candidates through this gate
    /// with the user's consent to send names (META-020).
    pub fn rank_assistant(&self) -> crate::rank::RankAssistant<'_> {
        crate::rank::RankAssistant::new(self, &self.settings)
    }

    /// The key to send, chosen by [`ApiKeySource`]: the user's (a build
    /// never has an AI key).
    fn user_key(&self) -> Option<ApiKey> {
        match self.key_source.choose(Provider::Ai, &self.keys) {
            KeyChoice::Key(key, _) => Some(key),
            KeyChoice::Proxy | KeyChoice::NoKey => None,
        }
    }

    fn service_allowed(&self) -> bool {
        self.service.is_some() && self.entitlements.allows(Feature::Ai)
    }

    /// The provider for the current settings, or why there is none.
    /// Nothing is sent by this call.
    pub fn provider(&self) -> Result<OpenAiCompatible, AiError> {
        let transport = Arc::clone(&self.transport);
        match &self.settings.mode {
            AiMode::Off => Err(AiError::Off),
            AiMode::Local { endpoint, model } => {
                let endpoint = Endpoint::parse(endpoint)?;
                let key = self.user_key();
                if key.is_some() && !endpoint.safe_for_key() {
                    return Err(AiError::BadEndpoint(
                        "a key goes only over https or to this machine".to_owned(),
                    ));
                }
                Ok(OpenAiCompatible::new(
                    endpoint,
                    model,
                    key,
                    ProviderKind::Local,
                    transport,
                ))
            }
            AiMode::OwnKey { endpoint, model } => {
                let endpoint = Endpoint::parse(endpoint)?;
                if !endpoint.safe_for_key() {
                    return Err(AiError::BadEndpoint(
                        "a key goes only over https or to this machine".to_owned(),
                    ));
                }
                let key = self.user_key().ok_or(AiError::Key(KeyFailure::NoKey))?;
                Ok(OpenAiCompatible::new(
                    endpoint,
                    model,
                    Some(key),
                    ProviderKind::OwnKey,
                    transport,
                ))
            }
            AiMode::Service => {
                if !self.service_allowed() {
                    return Err(AiError::NotAllowed);
                }
                let base = self.service.as_deref().unwrap_or_default();
                let endpoint = Endpoint::parse(base)?;
                if !endpoint.is_https() {
                    return Err(AiError::BadEndpoint("our service is https only".to_owned()));
                }
                Ok(OpenAiCompatible::new(
                    endpoint,
                    SERVICE_MODEL,
                    None,
                    ProviderKind::Service,
                    transport,
                ))
            }
        }
    }
}

impl AiProvider for AiGate {
    fn kind(&self) -> ProviderKind {
        match &self.settings.mode {
            AiMode::Off => ProviderKind::Off,
            AiMode::Local { .. } => ProviderKind::Local,
            AiMode::OwnKey { .. } => ProviderKind::OwnKey,
            AiMode::Service if self.service_allowed() => ProviderKind::Service,
            AiMode::Service => ProviderKind::Off,
        }
    }

    fn complete(&self, request: &AiRequest) -> Result<AiReply, AiError> {
        let provider = self.provider()?;
        if request.has_path() {
            tracing::warn!(
                task = request.task().as_str(),
                "AI request refused: it contains a path"
            );
            return Err(AiError::PathInRequest);
        }
        provider.complete(request)
    }
}
