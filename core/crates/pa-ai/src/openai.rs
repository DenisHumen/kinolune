// SPDX-License-Identifier: MPL-2.0
//! A client of the OpenAI-compatible `chat/completions` API: what
//! llama.cpp, Ollama, LM Studio, vLLM and most hosted APIs speak.

use std::sync::Arc;
use std::time::Duration;

use pa_metadata::http::{HttpRequest, HttpTransport};
use pa_metadata::key::ApiKey;
use pa_metadata::key_source::KeyFailure;

use crate::{AiError, AiProvider, AiReply, AiRequest, Endpoint, ProviderKind};

/// One OpenAI-compatible endpoint with a model and an optional key.
///
/// Made by [`AiGate`](crate::AiGate), which checks the user's choice first;
/// features never build it themselves.
pub struct OpenAiCompatible {
    endpoint: Endpoint,
    model: String,
    key: Option<ApiKey>,
    kind: ProviderKind,
    transport: Arc<dyn HttpTransport>,
}

impl std::fmt::Debug for OpenAiCompatible {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OpenAiCompatible")
            .field("endpoint", &self.endpoint.as_str())
            .field("model", &self.model)
            .field("key", &self.key.as_ref().map(|_| "<redacted>"))
            .field("kind", &self.kind)
            .finish()
    }
}

impl OpenAiCompatible {
    pub(crate) fn new(
        endpoint: Endpoint,
        model: &str,
        key: Option<ApiKey>,
        kind: ProviderKind,
        transport: Arc<dyn HttpTransport>,
    ) -> Self {
        Self {
            endpoint,
            model: model.trim().to_owned(),
            key,
            kind,
            transport,
        }
    }

    /// The JSON body of `request`.
    fn body(&self, request: &AiRequest) -> String {
        serde_json::json!({
            "model": self.model,
            "temperature": 0,
            "max_tokens": request.max_token_limit(),
            "stream": false,
            "messages": [
                {"role": "system", "content": request.system()},
                {"role": "user", "content": request.user_text()},
            ],
        })
        .to_string()
    }
}

impl AiProvider for OpenAiCompatible {
    fn kind(&self) -> ProviderKind {
        self.kind
    }

    fn complete(&self, request: &AiRequest) -> Result<AiReply, AiError> {
        let mut headers = Vec::new();
        if let Some(key) = &self.key {
            headers.push((
                "authorization".to_owned(),
                format!("Bearer {}", key.expose()),
            ));
        }
        let http = HttpRequest {
            base: self.endpoint.as_str().to_owned(),
            path: "/chat/completions".to_owned(),
            query: Vec::new(),
            headers,
        };
        tracing::debug!(
            task = request.task().as_str(),
            via = self.kind.as_str(),
            "AI request"
        );
        let response = self
            .transport
            .post_json(&http, &self.body(request))
            .map_err(|e| AiError::Transport(e.0))?;
        match response.status {
            200..=299 => {}
            401 | 403 => return Err(AiError::Key(KeyFailure::Rejected)),
            429 => {
                let retry_after = response
                    .header("retry-after")
                    .and_then(|v| v.trim().parse::<u64>().ok())
                    .map(Duration::from_secs);
                return Err(AiError::Key(KeyFailure::RateLimited { retry_after }));
            }
            status => return Err(AiError::Http { status }),
        }
        let json: serde_json::Value = serde_json::from_str(&response.body)
            .map_err(|e| AiError::BadReply(format!("not JSON: {e}")))?;
        let text = json
            .pointer("/choices/0/message/content")
            .and_then(serde_json::Value::as_str)
            .ok_or_else(|| AiError::BadReply("no choices[0].message.content".to_owned()))?;
        Ok(AiReply {
            text: text.trim().to_owned(),
            via: self.kind,
        })
    }
}
