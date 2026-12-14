// SPDX-License-Identifier: MPL-2.0
//! `AiProvider`: the one seam for AI features (SUB-007, ADR-0136 §2).
//!
//! Every AI feature (the LLM fallback of recognition, META-020, and the
//! ones after it) talks to a model only through [`AiProvider`], and the app
//! hands it an [`AiGate`]. The gate holds the rules, so a feature cannot
//! forget them:
//!
//! - **Off by default.** [`AiSettings::default`] is [`AiMode::Off`]: the
//!   gate answers [`AiError::Off`] and sends nothing.
//! - **Free choices:** a local model behind an OpenAI-compatible endpoint
//!   (llama.cpp, Ollama, LM Studio…, [`AiMode::Local`]) or the user's own
//!   key for an OpenAI-compatible API ([`AiMode::OwnKey`]). The key comes
//!   from [`ApiKeySource`](pa_metadata::key_source::ApiKeySource), as for
//!   every provider; builds never carry an AI key
//!   ([`Provider::Ai`](pa_metadata::key_source::Provider::Ai)).
//! - **Our service** ([`AiMode::Service`], SUB-015) is a slot: it answers
//!   only while [`Entitlements`](pa_runtime::Entitlements) allows
//!   [`Feature::Ai`](pa_runtime::Feature::Ai) and a service URL is
//!   configured. Until SUB-010 it never does.
//! - **No paths, names only with consent.** A request carries our own text
//!   (candidate titles, instructions) and, only when the user allowed it
//!   ([`AiSettings::share_names`]), [`NameClue`]s: the file name and at most
//!   two parent folders, never the home folder or the user name. A request
//!   whose text looks like a full path is refused before it is sent
//!   ([`AiError::PathInRequest`]).
//!
//! The answer of a model is a hint for the caller (for META-020: a feature
//! of the scorer, [`rank::RankHint`]), never the final decision.

mod clue;
mod endpoint;
mod gate;
mod openai;
pub mod rank;
mod request;
mod settings;

pub use clue::{NameClue, looks_like_path};
pub use endpoint::Endpoint;
pub use gate::AiGate;
pub use openai::OpenAiCompatible;
pub use request::{AiReply, AiRequest, AiTask, Part};
pub use settings::{AiMode, AiSettings};

use pa_metadata::key_source::KeyFailure;

/// Where the answers of a provider come from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ProviderKind {
    /// AI is off: nothing is sent.
    Off,
    /// A model on the user's machine or network.
    Local,
    /// An API with the user's own key.
    OwnKey,
    /// Our AI service (SUB-015), with [`pa_runtime::Feature::Ai`] only.
    Service,
}

impl ProviderKind {
    /// Stable name (`off`, `local`, `own_key`, `service`).
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Local => "local",
            Self::OwnKey => "own_key",
            Self::Service => "service",
        }
    }
}

/// A model that answers [`AiRequest`]s.
///
/// Features take `&dyn AiProvider` and get an [`AiGate`] from the app (or a
/// fake in tests); they never build an HTTP client of their own.
pub trait AiProvider: Send + Sync {
    /// Where the answers come from now.
    fn kind(&self) -> ProviderKind;

    /// Asks the model. Blocking; call it off the UI thread.
    fn complete(&self, request: &AiRequest) -> Result<AiReply, AiError>;
}

/// Why a request got no answer.
#[derive(Debug, Clone, PartialEq, thiserror::Error)]
pub enum AiError {
    /// AI features are off: nothing was sent.
    #[error("AI features are off")]
    Off,
    /// Our service is not available (no [`pa_runtime::Feature::Ai`] or no
    /// service configured): nothing was sent.
    #[error("the AI service is not available")]
    NotAllowed,
    /// A key problem, with the code shared by all providers
    /// ([`KeyFailure::code`]).
    #[error("AI key: {}", .0.code())]
    Key(KeyFailure),
    /// The endpoint in the settings is not usable: nothing was sent.
    #[error("bad AI endpoint: {0}")]
    BadEndpoint(String),
    /// The request text looks like a full path: nothing was sent.
    #[error("the AI request contains a path")]
    PathInRequest,
    /// The request needs file names and the user did not agree to send
    /// them ([`AiSettings::share_names`]): nothing was sent.
    #[error("sending file names is not allowed")]
    NamesNotShared,
    /// No HTTP response (DNS, TCP, TLS, timeout).
    #[error("AI transport: {0}")]
    Transport(String),
    /// An HTTP error that is not about the key.
    #[error("AI endpoint answered HTTP {status}")]
    Http {
        /// HTTP status code.
        status: u16,
    },
    /// The endpoint answered something that is not a completion.
    #[error("unexpected AI reply: {0}")]
    BadReply(String),
}

impl AiError {
    /// True when the request never left the device.
    pub fn nothing_sent(&self) -> bool {
        matches!(
            self,
            Self::Off
                | Self::NotAllowed
                | Self::Key(KeyFailure::NoKey)
                | Self::BadEndpoint(_)
                | Self::PathInRequest
                | Self::NamesNotShared
        )
    }
}
