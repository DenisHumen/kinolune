// SPDX-License-Identifier: MPL-2.0
//! What the server did not recognize, for its web page (SRV-034): the inbox
//! of the app («Проверьте», META-016) over the library of the server. An
//! administrator looks at the works no provider knows or the server is not
//! sure about, searches by title or by a pasted link, and decides. The
//! decision is final here, and a device takes the film a person chose with
//! its next look at the list of files, unless its own user decided
//! otherwise.

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{ConnectInfo, Path, Query, State};
use axum::http::StatusCode;
use axum::response::{Json, Response};
use pa_catalog::{ReviewCandidate, ReviewItem};
use serde::{Deserialize, Serialize};
use utoipa::{IntoParams, ToSchema};

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;
use crate::libraries::Libraries;
use crate::media::{Media, catalog_error, provider_image};

/// Works in one answer at most.
const MAX: usize = 500;

/// Which part of the inbox.
#[derive(Debug, Clone, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct ReviewQuery {
    /// Works at most: 100, or up to 500.
    limit: Option<usize>,
}

/// A film or a show a provider knows.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct ReviewChoice {
    /// `tmdb` or `anilist`.
    pub provider: String,
    /// `movie` or `tv` of TMDB; empty for other providers.
    pub kind: String,
    /// Id at the provider.
    pub id: String,
    /// In the language of the server.
    pub title: String,
    /// Absent when unknown.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub original_title: Option<String>,
    /// Absent when unknown.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub year: Option<i64>,
    /// Absent when unknown.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub overview: Option<String>,
    /// Poster at the provider; `GET /api/v1/review/poster` serves it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub poster_url: Option<String>,
    /// The library shows this one now.
    pub current: bool,
}

impl From<ReviewCandidate> for ReviewChoice {
    fn from(c: ReviewCandidate) -> Self {
        Self {
            provider: c.provider,
            kind: c.ext_kind,
            id: c.ext_id,
            title: c.title,
            original_title: c.original_title,
            year: c.year,
            overview: c.overview,
            poster_url: c.poster_url,
            current: c.current,
        }
    }
}

/// Something the server wants a person to look at.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct ReviewEntry {
    /// What a decision names.
    pub work: i64,
    /// The item in `/api/v1/items`.
    pub item_id: String,
    /// `movie`, `show` or `anime`.
    pub kind: String,
    /// `check`: a result is shown, but the server is not sure; `manual`:
    /// nobody knows it.
    pub state: String,
    /// The title shown now.
    pub title: String,
    /// The title the files are named by.
    pub local_title: String,
    /// Absent when unknown.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub year: Option<i64>,
    /// Video files of it.
    pub files: u32,
    /// One of them, below the folder of its library.
    pub sample_path: String,
    /// What it could be, the best first.
    pub choices: Vec<ReviewChoice>,
}

impl From<ReviewItem> for ReviewEntry {
    fn from(i: ReviewItem) -> Self {
        Self {
            work: i.work_id,
            item_id: i.item_id,
            kind: i.kind,
            state: i.state.as_str().to_owned(),
            title: i.title,
            local_title: i.local_title,
            year: i.year,
            files: i.files,
            sample_path: i.sample_path,
            choices: i.candidates.into_iter().map(Into::into).collect(),
        }
    }
}

/// What waits for a person.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct Review {
    /// Works with a result the server is not sure about.
    pub check: u32,
    /// Works nobody knows.
    pub manual: u32,
    /// Those to check first, then the unknown ones by title.
    pub items: Vec<ReviewEntry>,
}

/// What to look for.
#[derive(Debug, Clone, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ReviewSearch {
    /// A title, or a link to the film at TMDB, IMDb, TheTVDB, AniDB,
    /// AniList, MyAnimeList or Shikimori.
    pub text: String,
    /// Year of the film, for a title.
    #[serde(default)]
    pub year: Option<i64>,
}

/// What it could be.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct ReviewFound {
    /// The best first; empty: nothing found.
    pub choices: Vec<ReviewChoice>,
}

/// What a person decided.
#[derive(Debug, Clone, Deserialize, ToSchema)]
#[serde(tag = "decision", rename_all = "snake_case", deny_unknown_fields)]
pub enum ReviewDecision {
    /// What the library shows is right.
    Confirm,
    /// It is this one.
    Choose {
        /// `provider` of the choice.
        provider: String,
        /// `kind` of the choice.
        kind: String,
        /// `id` of the choice.
        id: String,
    },
    /// Not a film and not a show: it keeps its own name and no provider is
    /// asked about it again.
    OwnVideo,
}

type Who = Option<Extension<Principal>>;

fn admin(auth: &Auth, who: Who, peer: std::net::SocketAddr) -> Result<(), AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())
}

fn parse<T: serde::de::DeserializeOwned>(body: &Bytes) -> Result<T, AuthError> {
    serde_json::from_slice(body).map_err(|e| AuthError::Invalid(format!("request body: {e}")))
}

/// Whether `text` is a link or an IMDb id. Bare digits are a title: «1917».
fn is_link(text: &str) -> bool {
    let imdb = text.strip_prefix("tt");
    text.contains("://")
        || text.starts_with("www.")
        || imdb.is_some_and(|n| n.len() >= 7 && n.bytes().all(|b| b.is_ascii_digit()))
}

/// Whether `url` is a picture of a provider. The server fetches nothing else
/// for a page: an address of the home network is not a poster.
fn is_provider_poster(url: &str) -> bool {
    let Some((host, _)) = url
        .strip_prefix("https://")
        .and_then(|rest| rest.split_once('/'))
    else {
        return false;
    };
    host == "image.tmdb.org" || host == "s4.anilist.co"
}

async fn blocking<T, F>(f: F) -> Result<T, AuthError>
where
    T: Send + 'static,
    F: FnOnce() -> Result<T, AuthError> + Send + 'static,
{
    tokio::task::spawn_blocking(f)
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
}

/// What the server did not recognize or is not sure about.
///
/// For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/review",
    tag = "libraries",
    operation_id = "review",
    params(ReviewQuery),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "What waits for a person", body = Review),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn list(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    Query(query): Query<ReviewQuery>,
) -> Result<Json<Review>, AuthError> {
    admin(&auth, who, peer)?;
    let limit = query.limit.unwrap_or(100).min(MAX);
    blocking(move || {
        let catalog = libraries.catalog();
        let count = catalog.review_count().map_err(catalog_error)?;
        let items = catalog.review_items(limit).map_err(catalog_error)?;
        Ok(Json(Review {
            check: count.check,
            manual: count.manual,
            items: items.into_iter().map(Into::into).collect(),
        }))
    })
    .await
}

/// Which poster.
#[derive(Debug, Clone, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct PosterQuery {
    /// `poster_url` of a choice.
    url: String,
    /// Width it is shown at, in pixels.
    width: Option<u32>,
}

/// The poster of a choice, through the image cache of the server.
///
/// For administrators: the web page loads nothing from other sites.
#[utoipa::path(
    get,
    path = "/api/v1/review/poster",
    tag = "libraries",
    operation_id = "reviewPoster",
    params(PosterQuery),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The image (JPEG, PNG, WebP, GIF or AVIF)", content_type = "image/*"),
        (status = 400, description = "Not a poster of a provider", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such image", body = ApiError),
        (status = 502, description = "The provider could not be reached and nothing is cached", body = ApiError),
    )
)]
pub(crate) async fn poster(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(media): State<Media>,
    who: Who,
    Query(query): Query<PosterQuery>,
) -> Result<Response, AuthError> {
    admin(&auth, who, peer)?;
    if !is_provider_poster(&query.url) {
        return Err(AuthError::Invalid("not a poster of a provider".to_owned()));
    }
    provider_image(&media, query.url, query.width).await
}

/// Looks for what a work could be, by a title or a link.
///
/// Changes nothing. For administrators.
#[utoipa::path(
    post,
    path = "/api/v1/review/{work}/search",
    tag = "libraries",
    operation_id = "reviewSearch",
    params(("work" = i64, Path, description = "`work` of the entry")),
    request_body = ReviewSearch,
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "What it could be", body = ReviewFound),
        (status = 400, description = "Nothing to look for", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such work", body = ApiError),
        (status = 409, description = "The server asks no provider, or none answers", body = ApiError),
    )
)]
pub(crate) async fn search(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    Path(work): Path<i64>,
    body: Bytes,
) -> Result<Json<ReviewFound>, AuthError> {
    admin(&auth, who, peer)?;
    let wanted: ReviewSearch = parse(&body)?;
    let text = wanted.text.trim().to_owned();
    if text.is_empty() || text.len() > 500 {
        return Err(AuthError::Invalid("a title or a link is needed".to_owned()));
    }
    blocking(move || {
        let providers = libraries.search_providers()?;
        let catalog = libraries.catalog();
        let found = if is_link(&text) {
            catalog
                .review_lookup(&providers, work, &text)
                .map(|f| f.candidates)
        } else {
            catalog.review_search(&providers, work, &text, wanted.year)
        };
        let choices = found.map_err(|e| match e {
            pa_catalog::Error::Provider(why) => {
                tracing::warn!(error = %why, "review: no answer from the provider");
                AuthError::Conflict("the film database does not answer")
            }
            other => catalog_error(other),
        })?;
        Ok(Json(ReviewFound {
            choices: choices.into_iter().map(Into::into).collect(),
        }))
    })
    .await
}

/// Decides what a work is. Final: scans and providers keep it, and devices
/// take the chosen film with the list of files.
///
/// For administrators.
#[utoipa::path(
    put,
    path = "/api/v1/review/{work}",
    tag = "libraries",
    operation_id = "reviewDecide",
    params(("work" = i64, Path, description = "`work` of the entry")),
    request_body = ReviewDecision,
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Decided"),
        (status = 400, description = "Not a decision for this work", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such work", body = ApiError),
    )
)]
pub(crate) async fn decide(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    who: Who,
    Path(work): Path<i64>,
    body: Bytes,
) -> Result<StatusCode, AuthError> {
    admin(&auth, who, peer)?;
    let decision: ReviewDecision = parse(&body)?;
    blocking(move || {
        let catalog = libraries.catalog();
        // Confirming or dismissing a work that is not there is not an error
        // of the catalog.
        if !catalog.has_work(work).map_err(catalog_error)? {
            return Err(AuthError::NotFound("no such item"));
        }
        match decision {
            ReviewDecision::Confirm => catalog.review_confirm(work),
            ReviewDecision::Choose { provider, kind, id } => catalog
                .review_apply(work, &provider, &kind, &id)
                .map(|_| ()),
            ReviewDecision::OwnVideo => catalog.review_not_media(work),
        }
        .map_err(catalog_error)?;
        libraries.recognition_changed();
        Ok(StatusCode::NO_CONTENT)
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_number_is_a_title() {
        for title in ["1917", "Солярис", "tt", "ttyl", "2001: A Space Odyssey"] {
            assert!(!is_link(title), "{title}");
        }
        for link in [
            "https://www.themoviedb.org/movie/841",
            "www.imdb.com/title/tt0087182/",
            "tt0087182",
        ] {
            assert!(is_link(link), "{link}");
        }
    }

    #[test]
    fn only_posters_of_providers() {
        assert!(is_provider_poster("https://image.tmdb.org/t/p/w500/a.jpg"));
        assert!(is_provider_poster("https://s4.anilist.co/file/a.png"));
        for other in [
            "http://image.tmdb.org/a.jpg",
            "https://192.168.1.1/a.jpg",
            "https://image.tmdb.org@192.168.1.1/a.jpg",
            "https://image.tmdb.org:22/a.jpg",
            "https://image.tmdb.org.example/a.jpg",
            "https://image.tmdb.org",
            "file:///etc/passwd",
            "/etc/passwd",
        ] {
            assert!(!is_provider_poster(other), "{other}");
        }
    }

    #[test]
    fn decisions() {
        let of = |s: &str| serde_json::from_str::<ReviewDecision>(s);
        assert!(matches!(
            of(r#"{"decision":"confirm"}"#),
            Ok(ReviewDecision::Confirm)
        ));
        assert!(matches!(
            of(r#"{"decision":"own_video"}"#),
            Ok(ReviewDecision::OwnVideo)
        ));
        assert!(of(r#"{"decision":"choose","provider":"tmdb","kind":"movie","id":"841"}"#).is_ok());
        assert!(of(r#"{"decision":"choose"}"#).is_err());
        assert!(of(r#"{"decision":"drop"}"#).is_err());
    }
}
