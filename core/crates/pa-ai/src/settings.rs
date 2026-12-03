// SPDX-License-Identifier: MPL-2.0
//! What the user turned on.

/// Which model AI features use. The user picks it; the default is off.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub enum AiMode {
    /// Nothing is sent anywhere (the default).
    #[default]
    Off,
    /// A local model behind an OpenAI-compatible endpoint: llama.cpp
    /// (`llama-server`), Ollama, LM Studio… Plain `http` is fine here (the
    /// user's machine or home network); a key is sent only if the user set
    /// one.
    Local {
        /// Base URL up to the API version, e.g. `http://localhost:11434/v1`.
        endpoint: String,
        /// Model name, as the endpoint knows it.
        model: String,
    },
    /// An OpenAI-compatible API with the user's own key. `https` only,
    /// except for a loopback address.
    OwnKey {
        /// Base URL up to the API version, e.g. `https://api.example.org/v1`.
        endpoint: String,
        /// Model name, as the API knows it.
        model: String,
    },
    /// Our AI service (SUB-015): only with `Feature::Ai`.
    Service,
}

/// The user's AI settings (the key itself is a secret and lives in
/// `pa-secrets`; it is passed to [`AiGate::with_user_key`](crate::AiGate::with_user_key)).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct AiSettings {
    /// Which model, if any.
    pub mode: AiMode,
    /// The user agreed that file names (with at most two parent folders)
    /// may be sent to the model. Off by default; without it no
    /// [`NameClue`](crate::NameClue) can be made.
    pub share_names: bool,
}

impl AiSettings {
    /// Off, no consent: the default.
    pub fn off() -> Self {
        Self::default()
    }

    /// A local model at `endpoint`.
    pub fn local(endpoint: &str, model: &str) -> Self {
        Self {
            mode: AiMode::Local {
                endpoint: endpoint.to_owned(),
                model: model.to_owned(),
            },
            share_names: false,
        }
    }

    /// An API with the user's own key at `endpoint`.
    pub fn own_key(endpoint: &str, model: &str) -> Self {
        Self {
            mode: AiMode::OwnKey {
                endpoint: endpoint.to_owned(),
                model: model.to_owned(),
            },
            share_names: false,
        }
    }

    /// Our service (SUB-015).
    pub fn service() -> Self {
        Self {
            mode: AiMode::Service,
            share_names: false,
        }
    }

    /// The same settings with the consent to send file names.
    pub fn with_names(mut self, allowed: bool) -> Self {
        self.share_names = allowed;
        self
    }

    /// True unless the mode is [`AiMode::Off`].
    pub fn is_on(&self) -> bool {
        self.mode != AiMode::Off
    }
}
