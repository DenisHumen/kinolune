// SPDX-License-Identifier: MPL-2.0
//! The language films are described in (BUG-771): titles, descriptions and
//! posters. The configuration gives the first one (`[metadata] language`);
//! the one chosen later is kept in `language.json` of the data directory and
//! wins over it. What was found in another language is looked up again by the
//! metadata worker on its own.

use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, State};
use axum::response::Json;
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;
use crate::libraries::Libraries;

/// The language as `/api/v1/system/language` takes and gives it, and as the
/// file keeps it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct LanguageBody {
    /// Language and country, as `uk-UA`; empty: the one of the configuration.
    pub language: String,
}

/// The language of descriptions.
#[derive(Debug)]
pub(crate) struct Language {
    configured: String,
    file: PathBuf,
    now: Mutex<String>,
}

/// `uk-UA`: what TMDB takes.
fn known(language: &str) -> bool {
    let b = language.as_bytes();
    b.len() == 5
        && b[2] == b'-'
        && b[..2].iter().all(u8::is_ascii_lowercase)
        && b[3..].iter().all(u8::is_ascii_uppercase)
}

impl Language {
    /// Reads the chosen language (blocking).
    pub(crate) fn open(configured: &str, data_dir: &Path) -> Self {
        let file = data_dir.join("language.json");
        let chosen = std::fs::read(&file)
            .ok()
            .and_then(|json| serde_json::from_slice::<LanguageBody>(&json).ok())
            .map(|b| b.language)
            .filter(|l| known(l));
        Self {
            configured: configured.to_owned(),
            file,
            now: Mutex::new(chosen.unwrap_or_else(|| configured.to_owned())),
        }
    }

    /// The language now.
    pub(crate) fn get(&self) -> String {
        self.now
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// Keeps `language`, on disk first (blocking); `true` if it is another
    /// one. Expects a [`known`] or an empty one.
    fn set(&self, language: &str) -> std::io::Result<bool> {
        let mut now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        let body = LanguageBody {
            language: language.to_owned(),
        };
        let json = serde_json::to_vec(&body).map_err(std::io::Error::other)?;
        crate::tls::write_atomic(&self.file, &json, true)?;
        let next = if language.is_empty() {
            &self.configured
        } else {
            language
        };
        let changed = *now != next;
        next.clone_into(&mut now);
        Ok(changed)
    }
}

/// The language films are described in, for anybody who signed in.
#[utoipa::path(
    get,
    path = "/api/v1/system/language",
    tag = "system",
    operation_id = "metadataLanguage",
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The language now", body = LanguageBody),
        (status = 401, description = "Sign-in required", body = ApiError),
    )
)]
pub(crate) async fn get(
    State(libraries): State<Libraries>,
    who: Option<Extension<Principal>>,
) -> Result<Json<LanguageBody>, AuthError> {
    let Some(_) = who else {
        return Err(AuthError::Unauthorized("sign-in required"));
    };
    Ok(Json(LanguageBody {
        language: libraries.language().get(),
    }))
}

/// Changes the language films are described in.
///
/// Films found already are looked up again in the background. Answers with
/// the language now. For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/system/language",
    tag = "system",
    operation_id = "setMetadataLanguage",
    request_body = LanguageBody,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Kept", body = LanguageBody),
        (status = 400, description = "Not a language", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn set(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Option<Extension<Principal>>,
    body: Bytes,
) -> Result<Json<LanguageBody>, AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())?;
    let LanguageBody { language } = serde_json::from_slice(&body)
        .map_err(|_| AuthError::Invalid("request body: language (text)".into()))?;
    if !language.is_empty() && !known(&language) {
        return Err(AuthError::Invalid(
            "language: two letters of the language and two of the country, as uk-UA".into(),
        ));
    }
    let l = libraries.clone();
    let changed = tokio::task::spawn_blocking(move || l.language().set(&language))
        .await
        .map_err(|e| AuthError::Internal(e.to_string()))?
        .map_err(|e| AuthError::Internal(format!("language not saved: {e}")))?;
    let language = libraries.language().get();
    if changed {
        tracing::info!(language, "another language of descriptions");
        libraries.kick_metadata();
    }
    Ok(Json(LanguageBody { language }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_chosen_language_is_kept_and_an_empty_one_goes_back() {
        let dir = tempfile::tempdir().unwrap();
        let l = Language::open("ru-RU", dir.path());
        assert_eq!(l.get(), "ru-RU");
        assert!(l.set("uk-UA").unwrap());
        assert!(!l.set("uk-UA").unwrap(), "the same again is not a change");
        let again = Language::open("ru-RU", dir.path());
        assert_eq!(again.get(), "uk-UA");
        assert!(again.set("").unwrap());
        assert_eq!(Language::open("en-US", dir.path()).get(), "en-US");
        std::fs::write(dir.path().join("language.json"), br#"{"language":"../x"}"#).unwrap();
        assert_eq!(Language::open("en-US", dir.path()).get(), "en-US");
    }

    #[test]
    fn what_a_language_looks_like() {
        assert!(known("uk-UA") && known("en-US"));
        for bad in ["uk", "uk_UA", "UK-ua", "uk-UAA", "ук-UA", ""] {
            assert!(!known(bad), "{bad}");
        }
    }
}
