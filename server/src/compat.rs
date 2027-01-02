// SPDX-License-Identifier: MPL-2.0
//! Compatibility with the current apps (PKG-001, ADR-0212).
//!
//! Every few hours the server reads the signed `releases.json` of its app
//! channel from GitHub Pages (`[updates]`), verifies it with the release key
//! of the built-in remote config and asks
//! [`pa_update::compat::server_advice`] whether the newest app still speaks
//! its API. The answer is the `compat` field of `/health`, so the
//! administrator's app can say «обновите сервер», and a warning in the log.
//!
//! A plain `GET` of two public files: nothing about the server or its
//! users is sent. Off with `[updates] compat_check = false`
//! (`ALPHA_MEDIA_COMPAT_CHECK=off`). The check is started by the server
//! program ([`CompatWatch::start`]); tests and embedders never touch the
//! network.

use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use pa_remote_config::{ConfigFetcher, UreqFetcher};
use pa_update::compat::{LatestError, ServerAdvice, fetch_latest, server_advice};
use pa_update::manifest::Channel;
use serde::Serialize;
use utoipa::ToSchema;

use crate::api::API_MAJOR;
use crate::config::UpdatesConfig;

/// What the server says about the newest app of its channel.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum CompatAdvice {
    /// The newest app works with this server.
    Compatible,
    /// The newest app no longer speaks this server's API: update the
    /// server.
    UpdateServer,
    /// This server is newer than every published app (a development or
    /// pre-release server).
    AheadOfApps,
    /// The manifest says nothing about compatibility (written before
    /// PKG-001).
    Unknown,
}

/// `compat` of `/health` (PKG-001, API 1.12).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct ServerCompat {
    /// The advice; clients treat unknown values as `unknown`.
    pub advice: CompatAdvice,
    /// The newest app release of the channel.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub app_version: Option<String>,
    /// `stable` or `beta`.
    pub channel: String,
    /// When the manifest was read, Unix ms.
    pub checked_ms: u64,
}

/// The last answer; cheap to clone.
#[derive(Debug, Clone)]
pub struct CompatWatch {
    config: UpdatesConfig,
    last: Arc<Mutex<Option<ServerCompat>>>,
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX))
}

impl CompatWatch {
    pub fn new(config: &UpdatesConfig) -> Self {
        Self {
            config: config.clone(),
            last: Arc::new(Mutex::new(None)),
        }
    }

    /// The last successful check; `None` before it (or when off).
    pub fn current(&self) -> Option<ServerCompat> {
        self.last
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// The channels to ask, in order. By itself the server asks for the stable
    /// apps; before the first of them everybody has a beta one (BUG-834).
    fn channels(&self) -> &'static [Channel] {
        match self.config.channel.trim() {
            "beta" => &[Channel::Beta],
            "stable" => &[Channel::Stable],
            // A mirror is one file, of the channel it was made for.
            _ if self.config.manifest_url.is_some() => &[Channel::Stable],
            _ => &[Channel::Stable, Channel::Beta],
        }
    }

    /// One check (blocking). A failed read keeps the previous answer: the
    /// administrator should not lose a warning to a network hiccup.
    pub fn check_with(
        &self,
        fetcher: &dyn ConfigFetcher,
        release_key: &str,
    ) -> Option<ServerCompat> {
        let mut channels = self.channels().iter().copied().peekable();
        let (channel, latest) = loop {
            let channel = channels.next()?;
            match fetch_latest(
                fetcher,
                self.config.manifest_url.as_deref(),
                release_key,
                channel,
            ) {
                Ok(m) => break (channel, m),
                // Not published yet; any other failure says nothing of it.
                Err(LatestError::Status(404)) if channels.peek().is_some() => {}
                Err(e) => {
                    tracing::info!(error = %e, "release manifest not read; compatibility unchanged");
                    return self.current();
                }
            }
        };
        let advice = server_advice(API_MAJOR, &latest);
        let compat = ServerCompat {
            advice: match advice {
                ServerAdvice::Compatible => CompatAdvice::Compatible,
                ServerAdvice::UpdateServer { .. } => CompatAdvice::UpdateServer,
                ServerAdvice::AheadOfApps { .. } => CompatAdvice::AheadOfApps,
                ServerAdvice::Unknown => CompatAdvice::Unknown,
            },
            app_version: advice.app_version().map(str::to_owned),
            channel: channel.as_str().to_owned(),
            checked_ms: now_ms(),
        };
        match &advice {
            ServerAdvice::UpdateServer { app_version } => tracing::warn!(
                app = %app_version,
                api = API_MAJOR,
                "the newest app no longer speaks this server's API: update the server"
            ),
            other => {
                tracing::info!(advice = other.code(), app = %latest.version, "compatibility checked")
            }
        }
        *self.last.lock().unwrap_or_else(PoisonError::into_inner) = Some(compat.clone());
        Some(compat)
    }

    /// Checks now and then every `check_hours` on the Tokio runtime, unless
    /// `compat_check` is off or the build has no release key.
    pub fn start(&self) -> Option<tokio::task::JoinHandle<()>> {
        if !self.config.compat_check {
            tracing::info!("compatibility check with the app releases is off");
            return None;
        }
        let Some(key) = pa_remote_config::builtin()
            .release_public_key()
            .map(str::to_owned)
        else {
            tracing::info!("no release key: compatibility check off");
            return None;
        };
        let every = Duration::from_secs(self.config.check_hours.max(1) * 3600);
        let watch = self.clone();
        Some(tokio::spawn(async move {
            let fetcher = Arc::new(UreqFetcher::new(concat!(
                "Kinolune-server/",
                env!("CARGO_PKG_VERSION"),
                " (+https://github.com/DenisHumen/kinolune)"
            )));
            let mut tick = tokio::time::interval(every);
            loop {
                tick.tick().await;
                let (watch, fetcher, key) = (watch.clone(), Arc::clone(&fetcher), key.clone());
                let _ =
                    tokio::task::spawn_blocking(move || watch.check_with(fetcher.as_ref(), &key))
                        .await;
            }
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pa_remote_config::{FetchError, Fetched};

    struct Offline;

    impl ConfigFetcher for Offline {
        fn get(&self, _: &str, _: Option<&str>) -> Result<Fetched, FetchError> {
            Err(FetchError("connection failed".into()))
        }
    }

    #[test]
    fn offline_keeps_the_last_answer() {
        let watch = CompatWatch::new(&UpdatesConfig::default());
        assert_eq!(watch.check_with(&Offline, "unused"), None);
        let known = ServerCompat {
            advice: CompatAdvice::UpdateServer,
            app_version: Some("1.0.0".into()),
            channel: "stable".into(),
            checked_ms: 1,
        };
        *watch.last.lock().unwrap() = Some(known.clone());
        assert_eq!(watch.check_with(&Offline, "unused"), Some(known));
    }

    /// Answers every address with `status` and remembers what was asked.
    struct Always(u16, Mutex<Vec<String>>);

    impl ConfigFetcher for Always {
        fn get(&self, url: &str, _: Option<&str>) -> Result<Fetched, FetchError> {
            self.1.lock().unwrap().push(url.to_owned());
            Ok(Fetched {
                status: self.0,
                body: Vec::new(),
                etag: None,
            })
        }
    }

    /// BUG-834: no stable app was published, so the beta list is asked; a
    /// stable list that only fails to answer is not taken for a missing one.
    #[test]
    fn the_beta_list_is_read_only_while_there_is_no_stable_one() {
        let asked = |status| {
            let web = Always(status, Mutex::default());
            CompatWatch::new(&UpdatesConfig::default()).check_with(&web, "unused");
            web.1.into_inner().unwrap()
        };
        let missing = asked(404);
        assert_eq!(missing.len(), 2, "{missing:?}");
        assert!(missing[0].contains("/stable/") && missing[1].contains("/beta/"));
        assert_eq!(asked(503).len(), 1);
    }

    #[test]
    fn channel_and_switch() {
        let mut config = UpdatesConfig::default();
        assert!(config.compat_check);
        assert_eq!(
            CompatWatch::new(&config).channels(),
            [Channel::Stable, Channel::Beta]
        );
        config.channel = "stable".into();
        assert_eq!(CompatWatch::new(&config).channels(), [Channel::Stable]);
        config.channel = "beta".into();
        assert_eq!(CompatWatch::new(&config).channels(), [Channel::Beta]);
        config.compat_check = false;
        assert!(CompatWatch::new(&config).start().is_none());
    }

    #[test]
    fn advice_serializes_in_snake_case() {
        let json = serde_json::to_value(ServerCompat {
            advice: CompatAdvice::AheadOfApps,
            app_version: None,
            channel: "beta".into(),
            checked_ms: 5,
        })
        .unwrap();
        assert_eq!(json["advice"], "ahead_of_apps");
        assert!(json.get("app_version").is_none());
    }
}
