// SPDX-License-Identifier: MPL-2.0
//! Subtitles from OpenSubtitles (PLAY-008) and Subdl (PLAY-016) for Dart:
//! «Найти субтитры» in the player's subtitle menu.
//!
//! Both providers are asked at once and their offers ranked together; an
//! offer says which provider it is from (`provider`), and the download goes
//! to that provider. One provider failing leaves the other's offers; the
//! search reports an error only when no provider answered.
//!
//! [`CoreLibrary::subtitle_search`] asks by the file's OSHash and the ids
//! of its work and ranks the offers (`pa_catalog::subtitle_search`);
//! [`CoreLibrary::subtitle_download`] spends one download of the quota and
//! keeps the file next to the video (writable source) or in the cache
//! (read-only source), byte for byte. [`CoreLibrary::cached_subtitles`]
//! lists what the cache holds for a file, for the player's track list.
//!
//! The account (login, password, the user's own key) comes from the app's
//! secure storage with every call and is only kept in memory here, with
//! the session token, for the next call. Failures the user can act on come
//! back as an `error` code, not as an exception: `no_key`, `key_rejected`,
//! `login`, `quota`, `busy`, `network`, `other`.

use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use flutter_rust_bridge::frb;
use pa_catalog as c;
use pa_catalog::pa_metadata::opensubtitles::{
    Account, OpenSubtitlesClient, OpenSubtitlesError, Quota,
};
use pa_catalog::pa_metadata::subdl::{self, SubdlClient, SubdlError};

use crate::api::library::{CoreLibrary, LibraryError};
use crate::api::subtitles::CoreSidecarSubtitle;

type Result<T> = std::result::Result<T, LibraryError>;

/// The user's OpenSubtitles settings, from the app's secure storage.
#[derive(Clone, PartialEq, Eq, Default)]
pub struct CoreOpenSubtitlesAccount {
    /// Login; with [`password`](Self::password) the quota is the account's.
    pub username: Option<String>,
    /// Password, only sent to OpenSubtitles' `/login`.
    pub password: Option<String>,
    /// The user's own API key; `None`: the key built into the app.
    pub api_key: Option<String>,
    /// The user's own Subdl API key (PLAY-016); `None`: the key built into
    /// the app, if any.
    pub subdl_api_key: Option<String>,
}

impl std::fmt::Debug for CoreOpenSubtitlesAccount {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CoreOpenSubtitlesAccount")
            .field("username", &self.username)
            .field("password", &self.password.as_ref().map(|_| "<redacted>"))
            .field("api_key", &self.api_key.as_ref().map(|_| "<redacted>"))
            .field(
                "subdl_api_key",
                &self.subdl_api_key.as_ref().map(|_| "<redacted>"),
            )
            .finish()
    }
}

/// The download quota as last seen.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSubtitleQuota {
    /// Downloads left; `None` until known (no account, nothing downloaded).
    pub remaining: Option<i64>,
    /// Downloads a day, when known.
    pub allowed: Option<u32>,
    /// When the quota is renewed (ISO 8601, UTC), when known.
    pub reset_time_utc: Option<String>,
    /// The account's quota (logged in), not the address's.
    pub logged_in: bool,
}

impl From<Quota> for CoreSubtitleQuota {
    fn from(q: Quota) -> Self {
        Self {
            remaining: q.remaining,
            allowed: q.allowed,
            reset_time_utc: q.reset_time_utc,
            logged_in: q.logged_in,
        }
    }
}

/// A subtitle the user can pick, best first.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreSubtitleOffer {
    /// `opensubtitles` or `subdl`.
    pub provider: String,
    /// What [`CoreLibrary::subtitle_download`] downloads (OpenSubtitles).
    pub file_id: i64,
    /// Subdl: the archive's path on its download host.
    pub download_url: Option<String>,
    pub subtitle_id: String,
    /// ISO 639-2/B (`rus`), or the provider's code when unknown.
    pub language: Option<String>,
    /// The provider's code (`ru`, `pt-br`).
    pub provider_language: Option<String>,
    pub release: String,
    pub download_count: i64,
    /// Made for this very file (moviehash match): in sync with it.
    pub hash_match: bool,
    pub hearing_impaired: bool,
    /// Only the foreign-language lines.
    pub forced: bool,
    /// Machine or AI translation.
    pub machine_translated: bool,
    pub trusted: bool,
    pub fps: Option<f64>,
    pub uploader: Option<String>,
}

impl From<c::SubtitleOffer> for CoreSubtitleOffer {
    fn from(o: c::SubtitleOffer) -> Self {
        Self {
            provider: o.provider,
            download_url: o.download_url,
            file_id: i64::try_from(o.file_id).unwrap_or(i64::MAX),
            subtitle_id: o.subtitle_id,
            language: o.language,
            provider_language: o.provider_language,
            release: o.release,
            download_count: i64::try_from(o.download_count).unwrap_or(i64::MAX),
            hash_match: o.hash_match,
            hearing_impaired: o.hearing_impaired,
            forced: o.forced,
            machine_translated: o.machine_translated,
            trusted: o.trusted,
            fps: o.fps,
            uploader: o.uploader,
        }
    }
}

impl From<CoreSubtitleOffer> for c::SubtitleOffer {
    fn from(o: CoreSubtitleOffer) -> Self {
        Self {
            provider: o.provider,
            download_url: o.download_url,
            file_id: u64::try_from(o.file_id).unwrap_or(0),
            subtitle_id: o.subtitle_id,
            language: o.language,
            provider_language: o.provider_language,
            release: o.release,
            download_count: u64::try_from(o.download_count).unwrap_or(0),
            hash_match: o.hash_match,
            hearing_impaired: o.hearing_impaired,
            forced: o.forced,
            machine_translated: o.machine_translated,
            trusted: o.trusted,
            fps: o.fps,
            uploader: o.uploader,
        }
    }
}

/// The result of a search.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreSubtitleSearch {
    /// Ranked: in sync with the file, the profile's languages, human
    /// translations, downloads.
    pub offers: Vec<CoreSubtitleOffer>,
    /// The quota (the account's after login), when known.
    pub quota: Option<CoreSubtitleQuota>,
    /// `no_key`, `key_rejected`, `login`, `quota`, `busy`, `network`,
    /// `other`; `None` when any provider answered (OpenSubtitles or
    /// Subdl).
    pub error: Option<String>,
}

/// The result of a download.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreSubtitleDownload {
    /// The subtitle for the player, like the sidecars; `None` on error.
    pub subtitle: Option<CoreSidecarSubtitle>,
    /// Written next to the video (else into the app's cache).
    pub next_to_video: bool,
    /// The quota after the download (or after the refusal).
    pub quota: Option<CoreSubtitleQuota>,
    /// As in [`CoreSubtitleSearch::error`].
    pub error: Option<String>,
}

/// The account check of the settings screen.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSubtitleAccountStatus {
    /// The quota; `None` without an account.
    pub quota: Option<CoreSubtitleQuota>,
    /// Rank name (`Sub leecher`), when logged in.
    pub level: Option<String>,
    /// As in [`CoreSubtitleSearch::error`], and `subdl_key_rejected` and
    /// `subdl_network` for the user's own Subdl key.
    pub error: Option<String>,
}

/// The build has the project's OpenSubtitles key (else the user needs
/// their own key for the search to work).
#[frb(sync)]
pub fn opensubtitles_has_project_key() -> bool {
    c::pa_metadata::key::Keys::opensubtitles_from_build().has_project_key()
}

/// The build has the project's Subdl key (else the settings offer a field
/// for the user's own key; without any, only OpenSubtitles is asked).
#[frb(sync)]
pub fn subdl_has_project_key() -> bool {
    c::pa_metadata::key::Keys::subdl_from_build().has_project_key()
}

/// Asks the services whether the search works with `account`: a login reads
/// its quota, without one OpenSubtitles is asked for the subtitles of a known
/// film, which spends nothing. The user's own Subdl key is asked the same way
/// (BUG-634). Blocks on the network.
pub fn opensubtitles_account_status(
    account: CoreOpenSubtitlesAccount,
) -> CoreSubtitleAccountStatus {
    let own_subdl = account
        .subdl_api_key
        .as_deref()
        .is_some_and(|k| !k.trim().is_empty());
    account_status(
        &client_for(&account),
        &subdl_client_for(&account),
        own_subdl,
    )
}

/// A film every service of subtitles knows («The Matrix»).
const KNOWN_IMDB: &str = "tt0133093";

fn account_status(
    client: &OpenSubtitlesClient,
    subdl: &SubdlClient,
    own_subdl: bool,
) -> CoreSubtitleAccountStatus {
    let (level, error) = if client.account().is_some() {
        match client.user_info() {
            Ok(info) => (info.and_then(|i| i.level), None),
            Err(e) => (None, Some(error_code(&e))),
        }
    } else {
        let known = c::pa_metadata::opensubtitles::SearchQuery {
            imdb_id: Some(KNOWN_IMDB.to_owned()),
            languages: vec!["en".to_owned()],
            ..Default::default()
        };
        match client.search(&known) {
            Ok(_) => (None, None),
            // Subdl alone is enough for the search (BUG-612).
            Err(OpenSubtitlesError::NoKey) if subdl.key_source().is_some() => (None, None),
            Err(e) => (None, Some(error_code(&e))),
        }
    };
    let error = error.or_else(|| {
        if !own_subdl {
            return None;
        }
        let known = c::pa_metadata::subdl::SubdlQuery {
            imdb_id: Some(KNOWN_IMDB.to_owned()),
            kind: Some("movie".to_owned()),
            languages: vec!["EN".to_owned()],
            ..Default::default()
        };
        match subdl.search(&known) {
            Err(SubdlError::KeyRejected(_)) => Some("subdl_key_rejected"),
            // A refusal that does not name the key is somebody in between.
            Err(SubdlError::Transport(_) | SubdlError::Http { .. }) => Some("subdl_network"),
            // Busy or out of its daily limit: the key itself is good.
            _ => None,
        }
    });
    CoreSubtitleAccountStatus {
        quota: client.quota().map(Into::into),
        level,
        error: error.map(str::to_owned),
    }
}

impl CoreLibrary {
    /// Searches OpenSubtitles for the file `rel_path` of source
    /// `source_id` (as in `CoreItem` and `CoreVersion`). `languages`: the
    /// profile's subtitle languages (ISO 639), best first; English is
    /// asked for too. Spends no download quota. Blocks on the network.
    pub fn subtitle_search(
        &self,
        source_id: i64,
        rel_path: String,
        languages: Vec<String>,
        account: CoreOpenSubtitlesAccount,
    ) -> Result<CoreSubtitleSearch> {
        let client = client_for(&account);
        if account_of(&account).is_some() && client.quota().is_none() {
            // Logging in shows the account's quota from the start; a
            // wrong password still lets the search run.
            let _ = client.user_info();
        }
        let subdl = subdl_client_for(&account);
        let found = self.catalog().search_subtitles_from(
            c::SubtitleProviders {
                opensubtitles: Some(&client),
                subdl: Some(&subdl),
            },
            source_id,
            &rel_path,
            &languages,
        )?;
        let quota = client.quota().map(Into::into);
        let error = combined_error(&found);
        Ok(CoreSubtitleSearch {
            offers: found.offers.into_iter().map(Into::into).collect(),
            quota,
            error,
        })
    }

    /// Downloads `offer` (one download of the quota) for the file
    /// `rel_path` of source `source_id` and keeps it: next to the video if
    /// the source can be written, else under `cache_dir`. Blocks on the
    /// network and the source.
    pub fn subtitle_download(
        &self,
        source_id: i64,
        rel_path: String,
        offer: CoreSubtitleOffer,
        account: CoreOpenSubtitlesAccount,
        cache_dir: String,
    ) -> Result<CoreSubtitleDownload> {
        let client = client_for(&account);
        let offer: c::SubtitleOffer = offer.into();
        let saved = if offer.provider == subdl::PROVIDER {
            self.catalog().download_subdl_subtitle(
                &subdl_client_for(&account),
                source_id,
                &rel_path,
                &offer,
                &PathBuf::from(cache_dir),
            )
        } else {
            self.catalog().download_subtitle(
                &client,
                source_id,
                &rel_path,
                &offer,
                &PathBuf::from(cache_dir),
            )
        };
        let quota = client.quota().map(Into::into);
        match saved {
            Ok(s) => Ok(CoreSubtitleDownload {
                subtitle: Some(s.sidecar.into()),
                next_to_video: s.next_to_video,
                quota,
                error: None,
            }),
            Err(c::SubtitleSearchError::Provider(e)) => Ok(CoreSubtitleDownload {
                subtitle: None,
                next_to_video: false,
                quota,
                error: Some(error_code(&e).to_owned()),
            }),
            Err(c::SubtitleSearchError::Subdl(e)) => Ok(CoreSubtitleDownload {
                subtitle: None,
                next_to_video: false,
                quota,
                error: Some(subdl_error_code(&e).to_owned()),
            }),
            Err(c::SubtitleSearchError::Library(e)) => Err(e.into()),
        }
    }

    /// Subtitles downloaded into `cache_dir` for the file `rel_path` of
    /// source `source_id` (its source could not be written). Empty for an
    /// unknown file or none.
    pub fn cached_subtitles(
        &self,
        source_id: i64,
        rel_path: String,
        cache_dir: String,
    ) -> Result<Vec<CoreSidecarSubtitle>> {
        match self
            .catalog()
            .cached_subtitles(source_id, &rel_path, &PathBuf::from(cache_dir))
        {
            Ok(subs) => Ok(subs.into_iter().map(Into::into).collect()),
            Err(c::Error::NotFound(_)) => Ok(Vec::new()),
            Err(e) => Err(e.into()),
        }
    }
}

fn account_of(a: &CoreOpenSubtitlesAccount) -> Option<Account> {
    Account::new(a.username.as_deref()?, a.password.as_deref()?)
}

/// One client per account and key, kept for its session token and quota.
fn client_for(account: &CoreOpenSubtitlesAccount) -> Arc<OpenSubtitlesClient> {
    static CLIENT: Mutex<Option<(CoreOpenSubtitlesAccount, Arc<OpenSubtitlesClient>)>> =
        Mutex::new(None);
    let mut slot = CLIENT.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((a, client)) = slot.as_ref()
        && a == account
    {
        return Arc::clone(client);
    }
    let key = account
        .api_key
        .as_deref()
        .map(str::trim)
        .filter(|k| !k.is_empty());
    let client = Arc::new(
        OpenSubtitlesClient::live(key, account_of(account))
            .with_source(super::provider_proxy::key_source().clone()),
    );
    *slot = Some((account.clone(), Arc::clone(&client)));
    client
}

/// One Subdl client per user key, kept for its request pacing.
fn subdl_client_for(account: &CoreOpenSubtitlesAccount) -> Arc<SubdlClient> {
    static CLIENT: Mutex<Option<(Option<String>, Arc<SubdlClient>)>> = Mutex::new(None);
    let key = account
        .subdl_api_key
        .as_deref()
        .map(str::trim)
        .filter(|k| !k.is_empty())
        .map(str::to_owned);
    let mut slot = CLIENT.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((k, client)) = slot.as_ref()
        && *k == key
    {
        return Arc::clone(client);
    }
    let client = Arc::new(SubdlClient::live(key.as_deref()));
    *slot = Some((key, Arc::clone(&client)));
    client
}

/// The search's error: none when any offer came or any provider answered
/// (even with nothing); else the first failure the user can act on —
/// a missing key only when every provider lacked one.
fn combined_error(found: &c::SubtitleSearchOutcome) -> Option<String> {
    if !found.offers.is_empty() || found.failures.len() < found.asked {
        return None;
    }
    let codes: Vec<&'static str> = found
        .failures
        .iter()
        .map(|f| match f {
            c::SubtitleSearchError::Provider(e) => error_code(e),
            c::SubtitleSearchError::Subdl(e) => subdl_error_code(e),
            c::SubtitleSearchError::Library(_) => "other",
        })
        .collect();
    codes
        .iter()
        .find(|c| **c != "no_key")
        .or(codes.first())
        .map(|c| (*c).to_owned())
}

fn subdl_error_code(e: &SubdlError) -> &'static str {
    match e {
        SubdlError::NoKey => "no_key",
        SubdlError::KeyRejected(_) => "key_rejected",
        SubdlError::QuotaExhausted => "quota",
        SubdlError::Busy { .. } => "busy",
        SubdlError::Transport(_) => "network",
        SubdlError::Http { .. } | SubdlError::Decode(_) | SubdlError::NotInArchive => "other",
    }
}

fn error_code(e: &OpenSubtitlesError) -> &'static str {
    match e {
        OpenSubtitlesError::NoKey => "no_key",
        OpenSubtitlesError::KeyRejected(_) => "key_rejected",
        OpenSubtitlesError::Login(_) => "login",
        OpenSubtitlesError::QuotaExhausted { .. } => "quota",
        OpenSubtitlesError::Busy { .. } => "busy",
        OpenSubtitlesError::Transport(_) => "network",
        OpenSubtitlesError::Http { status: 401, .. } => "key_rejected",
        OpenSubtitlesError::Http { .. } | OpenSubtitlesError::Decode(_) => "other",
    }
}

#[cfg(test)]
mod tests {
    use c::pa_metadata::clock::ManualClock;
    use c::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
    use c::pa_metadata::key::Keys;
    use c::pa_metadata::opensubtitles::OpenSubtitlesConfig;
    use c::pa_metadata::subdl::SubdlConfig;

    use super::*;

    #[test]
    fn account_debug_hides_secrets() {
        let a = CoreOpenSubtitlesAccount {
            username: Some("me".into()),
            password: Some("hunter2".into()),
            api_key: Some("k-123".into()),
            subdl_api_key: Some("sd-456".into()),
        };
        let shown = format!("{a:?}");
        assert!(
            !shown.contains("hunter2") && !shown.contains("k-123") && !shown.contains("sd-456"),
            "{shown}"
        );
    }

    /// Without a key nothing reaches the network and the search says why.
    #[test]
    fn search_without_a_key_says_no_key() {
        if opensubtitles_has_project_key() || subdl_has_project_key() {
            return; // A release build: the project key is there.
        }
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("media");
        std::fs::create_dir_all(&root).unwrap();
        std::fs::write(root.join("Film.2019.mkv"), vec![3u8; 150_000]).unwrap();
        let lib = CoreLibrary::open(dir.path().join("l.db").to_string_lossy().into()).unwrap();
        let catalog = lib.catalog();
        catalog
            .add_source(None, "local", "Media", root.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &c::CancelToken::new(), &mut |_| {})
            .unwrap();
        let source = catalog.sources().unwrap()[0].id;
        let found = lib
            .subtitle_search(
                source,
                "Film.2019.mkv".into(),
                vec!["rus".into()],
                CoreOpenSubtitlesAccount::default(),
            )
            .unwrap();
        assert_eq!(found.error.as_deref(), Some("no_key"));
        assert!(found.offers.is_empty());
        assert!(
            lib.cached_subtitles(
                source,
                "Film.2019.mkv".into(),
                dir.path().to_string_lossy().into()
            )
            .unwrap()
            .is_empty()
        );
    }

    /// Answers by the host: a status and a body, or no network.
    struct Web {
        opensubtitles: Option<(u16, &'static str)>,
        subdl: Option<(u16, &'static str)>,
    }

    impl HttpTransport for Web {
        fn get(&self, r: &HttpRequest) -> std::result::Result<HttpResponse, TransportError> {
            let answer = if r.base.contains("subdl") {
                self.subdl
            } else {
                self.opensubtitles
            };
            let (status, body) = answer.ok_or_else(|| TransportError("no route".to_owned()))?;
            Ok(HttpResponse {
                status,
                headers: Vec::new(),
                body: body.to_owned(),
            })
        }
    }

    const NOTHING: &str = r#"{"data":[]}"#;
    const SUBDL_NOTHING: &str = r#"{"status":true,"subtitles":[]}"#;
    const SUBDL_REFUSED: &str = r#"{"status":false,"error":"Invalid API key"}"#;

    /// The error of the check without a login.
    fn check(web: Web, os_key: Option<&str>, subdl_key: Option<&str>) -> Option<String> {
        let web: Arc<dyn HttpTransport> = Arc::new(web);
        let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
        let mut config = OpenSubtitlesConfig::default();
        config.retry.max_retries = 0;
        let client = OpenSubtitlesClient::new(
            config,
            Keys::none().with_user_key(os_key),
            None,
            Arc::clone(&web),
            clock.clone(),
        );
        let mut config = SubdlConfig::default();
        config.retry.max_retries = 0;
        let subdl = SubdlClient::new(config, Keys::none().with_user_key(subdl_key), web, clock);
        account_status(&client, &subdl, subdl_key.is_some()).error
    }

    /// BUG-634: the button said that all was well without a network and with a
    /// wrong key.
    #[test]
    fn the_check_without_a_login_asks_the_services() {
        let works = || Web {
            opensubtitles: Some((200, NOTHING)),
            subdl: Some((200, SUBDL_NOTHING)),
        };
        assert_eq!(check(works(), Some("k"), Some("s")), None);
        assert_eq!(check(works(), Some("k"), None), None);
        assert_eq!(check(works(), None, Some("s")), None);
        assert_eq!(check(works(), None, None).as_deref(), Some("no_key"));

        let dark = || Web {
            opensubtitles: None,
            subdl: None,
        };
        assert_eq!(
            check(dark(), Some("k"), Some("s")).as_deref(),
            Some("network")
        );
        assert_eq!(
            check(dark(), None, Some("s")).as_deref(),
            Some("subdl_network")
        );

        for (status, body) in [(403, SUBDL_REFUSED), (200, SUBDL_REFUSED)] {
            let web = Web {
                subdl: Some((status, body)),
                ..works()
            };
            assert_eq!(
                check(web, Some("k"), Some("s")).as_deref(),
                Some("subdl_key_rejected"),
                "{status} {body}"
            );
        }
        let web = Web {
            subdl: Some((403, "<html>blocked</html>")),
            ..works()
        };
        assert_eq!(
            check(web, Some("k"), Some("s")).as_deref(),
            Some("subdl_network")
        );
        // The limit of the day says nothing against the key.
        let web = Web {
            subdl: Some((429, "{}")),
            ..works()
        };
        assert_eq!(check(web, Some("k"), Some("s")), None);
    }
}
