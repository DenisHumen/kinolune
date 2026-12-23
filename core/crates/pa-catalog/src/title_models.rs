// SPDX-License-Identifier: MPL-2.0
//! The offline translator of titles for search (META-041, ADR-0238): its
//! models on the device, downloaded when a title first needs them.
//!
//! The metadata run translates a Russian or Ukrainian title no database
//! knows and searches TMDB by the result ([`crate::metadata`], the title
//! cascade). The title stays on the device: the only request is for the
//! model itself, the same file for everyone.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};

use pa_metadata::http::{HttpRequest, HttpTransport};
use pa_recognition::title::variants::is_ukrainian;
use pa_translate::{Pair, Store, StoreError, Translator};

use crate::Catalog;

/// Translations asked for one title.
const COUNT: usize = 4;

/// Translates titles to English for search.
pub trait TitleTranslator: Send + Sync {
    /// Translations of a Russian or Ukrainian `title`, the surest first;
    /// empty when it cannot be translated now.
    fn translate(&self, title: &str) -> Vec<String>;
}

impl Catalog {
    /// Where the translation models of this library live: next to its
    /// database, in the app's data. The system does not clear them on its
    /// own, as it may a cache.
    pub fn title_models_dir(&self) -> PathBuf {
        self.path()
            .parent()
            .unwrap_or(std::path::Path::new("."))
            .join("models")
            .join("translate")
    }

    /// The downloaded translation models.
    pub fn title_models(&self) -> Store {
        Store::new(self.title_models_dir())
    }
}

/// [`TitleTranslator`] by the models in a directory of the app's data.
/// Made for one metadata run: a loaded model takes tens of megabytes of
/// memory, freed with this value.
pub struct TitleModels {
    store: Store,
    /// Downloads a missing model; `None`: only what the device has is used
    /// (mobile data, no permission to download).
    transport: Option<Arc<dyn HttpTransport>>,
    /// Pairs tried in this run; `None`: not to be had, not tried again.
    loaded: Mutex<HashMap<Pair, Option<Arc<Translator>>>>,
}

impl std::fmt::Debug for TitleModels {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TitleModels")
            .field("store", &self.store)
            .field("downloads", &self.transport.is_some())
            .finish_non_exhaustive()
    }
}

impl TitleModels {
    /// Models in `dir`, missing ones downloaded through `transport`.
    pub fn new(dir: impl Into<PathBuf>, transport: Option<Arc<dyn HttpTransport>>) -> Self {
        Self {
            store: Store::new(dir),
            transport,
            loaded: Mutex::default(),
        }
    }

    fn load(&self, pair: Pair) -> Result<Option<Translator>, StoreError> {
        if let Some(transport) = &self.transport
            && !self.store.installed(pair)
        {
            self.store.install(pair, &|url| {
                let response = transport
                    .get_bytes(&HttpRequest {
                        base: url.to_owned(),
                        path: String::new(),
                        query: Vec::new(),
                        headers: Vec::new(),
                    })
                    .map_err(|e| e.to_string())?;
                match response.status {
                    200 => Ok(response.body),
                    status => Err(format!("HTTP {status}")),
                }
            })?;
            tracing::info!(
                target: "pa_catalog::metadata",
                pair = pair.key(),
                "title translation model downloaded"
            );
        }
        self.store.load(pair)
    }

    /// The model of `pair`; works translated at the same time wait for one
    /// download.
    fn translator(&self, pair: Pair) -> Option<Arc<Translator>> {
        let mut loaded = self.loaded.lock().unwrap_or_else(PoisonError::into_inner);
        loaded
            .entry(pair)
            .or_insert_with(|| match self.load(pair) {
                Ok(t) => t.map(Arc::new),
                Err(e) => {
                    tracing::warn!(
                        target: "pa_catalog::metadata",
                        pair = pair.key(),
                        "titles are not translated: {e}"
                    );
                    None
                }
            })
            .clone()
    }
}

impl TitleTranslator for TitleModels {
    fn translate(&self, title: &str) -> Vec<String> {
        let pair = if is_ukrainian(title) {
            Pair::UkEn
        } else {
            Pair::RuEn
        };
        self.translator(pair)
            .map(|t| t.translate(title, COUNT))
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use pa_metadata::http::{BytesResponse, HttpResponse, TransportError};

    use super::*;

    /// Answers every request with another file.
    #[derive(Default)]
    struct Wrong(AtomicUsize);

    impl HttpTransport for Wrong {
        fn get(&self, _: &HttpRequest) -> Result<HttpResponse, TransportError> {
            unreachable!("models are bytes")
        }
        fn get_bytes(&self, r: &HttpRequest) -> Result<BytesResponse, TransportError> {
            assert!(r.url().starts_with("https://"));
            assert!(r.query.is_empty() && r.headers.is_empty());
            self.0.fetch_add(1, Ordering::Relaxed);
            Ok(BytesResponse {
                status: 200,
                headers: Vec::new(),
                body: b"not a model".to_vec(),
            })
        }
    }

    #[test]
    fn a_wrong_download_translates_nothing_and_is_not_repeated_in_the_run() {
        let dir = tempfile::tempdir().unwrap();
        let web = Arc::new(Wrong::default());
        let models = TitleModels::new(dir.path().join("translate"), Some(web.clone()));
        assert!(models.translate("Кіборги").is_empty());
        assert!(models.translate("Інший фільм").is_empty());
        assert_eq!(web.0.load(Ordering::Relaxed), 1);
        assert!(models.translate("Другой фильм").is_empty());
        assert_eq!(web.0.load(Ordering::Relaxed), 2, "Russian is another model");
        assert!(!dir.path().join("translate").exists());
    }

    #[test]
    fn without_downloads_nothing_is_asked() {
        let dir = tempfile::tempdir().unwrap();
        let models = TitleModels::new(dir.path(), None);
        assert!(models.translate("Кіборги").is_empty());
    }

    /// Downloads the real models from Mozilla and translates with them.
    #[test]
    #[ignore = "network: 25 MB from the CDN of Mozilla"]
    fn the_real_models_are_downloaded_once_and_translate() {
        let dir = tempfile::tempdir().unwrap();
        let web = pa_metadata::http::UreqTransport::with_timeout(
            pa_metadata::USER_AGENT,
            std::time::Duration::from_secs(300),
        );
        let models = TitleModels::new(dir.path(), Some(Arc::new(web)));
        let cyborgs = models.translate("Кіборги");
        assert!(cyborgs.contains(&"Cyborgs".to_owned()), "{cyborgs:?}");
        let note = models.translate("Тетрадь смерти");
        assert!(note.iter().any(|t| t.contains("Death Note")), "{note:?}");
        // The next run needs no network.
        let offline = TitleModels::new(dir.path(), None);
        assert_eq!(offline.translate("Кіборги"), cyborgs);
        let store = Store::new(dir.path());
        assert!(store.size() > 30_000_000);
        store.remove().unwrap();
        assert_eq!(store.size(), 0);
    }
}
