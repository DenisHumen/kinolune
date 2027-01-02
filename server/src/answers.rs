// SPDX-License-Identifier: MPL-2.0
//! What the metadata providers told this server, for the other devices of
//! the household (SRV-032): a device that adds a server which has recognized
//! everything asks TMDB and the others for nothing. Only answers about works
//! ([`pa_catalog::pa_metadata::shared::is_shared`]), only what is kept
//! already: the server asks nobody on behalf of a device.

use axum::Extension;
use axum::body::Bytes;
use axum::extract::{Query, State};
use axum::response::{Json, Response};
use pa_catalog::pa_metadata::shared::{MAX_KEYS, is_shared_picture};
use serde::{Deserialize, Serialize};
use utoipa::{IntoParams, ToSchema};

use crate::api::ApiError;
use crate::auth::{AuthError, Principal};
use crate::libraries::Libraries;
use crate::media::{Media, user};

/// Which answers.
#[derive(Debug, Clone, Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AnswersRequest {
    /// Questions to the providers as the app's own cache names them, at
    /// most 100.
    pub keys: Vec<String>,
}

/// How much of an answer.
#[derive(Debug, Default, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub struct AnswersQuery {
    /// Also what a device asks next about the same titles: with a search the
    /// cards of its first results, with a card its people, seasons and
    /// translations. Left out: no.
    #[serde(default)]
    along: bool,
}

/// One answer.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct Answer {
    /// The question.
    pub key: String,
    /// The answer as the provider gave it.
    pub body: String,
    /// When the provider gave it, Unix seconds.
    pub fetched_at: u64,
    /// When to ask the provider again, Unix seconds.
    pub expires_at: u64,
}

/// The answers this server has.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct Answers {
    /// Without the questions it cannot answer; with `along` also answers to
    /// questions that were not asked yet.
    pub answers: Vec<Answer>,
}

/// What the metadata providers told this server about works.
///
/// For the apps of the household, so that they need not ask the providers
/// themselves. Asks no provider.
#[utoipa::path(
    post,
    path = "/api/v1/metadata/answers",
    tag = "media",
    operation_id = "metadataAnswers",
    params(AnswersQuery),
    request_body = AnswersRequest,
    security(("bearer" = [])),
    responses(
        (status = 200, description = "What is known", body = Answers),
        (status = 400, description = "Not a list of questions, or too many", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
    )
)]
pub(crate) async fn answers(
    State(libraries): State<Libraries>,
    who: Option<Extension<Principal>>,
    Query(query): Query<AnswersQuery>,
    body: Bytes,
) -> Result<Json<Answers>, AuthError> {
    user(who)?;
    let request: AnswersRequest = serde_json::from_slice(&body)
        .map_err(|e| AuthError::Invalid(format!("request body: {e}")))?;
    if request.keys.len() > MAX_KEYS {
        return Err(AuthError::Invalid(format!("at most {MAX_KEYS} keys")));
    }
    let answers = tokio::task::spawn_blocking(move || libraries.answers(request.keys, query.along))
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
    Ok(Json(Answers { answers }))
}

/// Which picture.
#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub struct PictureQuery {
    /// Its address at the provider, as it stands in the library.
    url: String,
}

/// A poster or another picture of a provider, from this server.
///
/// For the apps of the household, so that not every device fetches it
/// (SRV-036). Kept by the server once anybody asked. Only pictures of the
/// providers whose answers are told on.
#[utoipa::path(
    get,
    path = "/api/v1/metadata/picture",
    tag = "media",
    operation_id = "metadataPicture",
    params(PictureQuery),
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The image (JPEG, PNG, WebP, GIF or AVIF)", content_type = "image/*"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "A device session without a profile", body = ApiError),
        (status = 404, description = "No such picture, or not one of these providers", body = ApiError),
        (status = 502, description = "The provider could not be reached and nothing is kept", body = ApiError),
    )
)]
pub(crate) async fn picture(
    State(media): State<Media>,
    who: Option<Extension<Principal>>,
    Query(query): Query<PictureQuery>,
) -> Result<Response, AuthError> {
    user(who)?;
    if !is_shared_picture(&query.url) {
        return Err(AuthError::NotFound("no such picture"));
    }
    crate::media::provider_image(&media, query.url, None).await
}
