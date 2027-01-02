// SPDX-License-Identifier: MPL-2.0
//! What Kinolune OS wants its owner to know (DIST-073): a disk fails, a copy
//! was not made, the space runs out.
//!
//! The web administration of the system notices it, words it in the languages
//! it speaks and brings the list through the door ([`crate::system`]); the
//! app of an administrator asks for it when it comes to the front. The list
//! lives in memory: the system brings it again every few minutes.

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex, PoisonError};

use axum::extract::{ConnectInfo, State};
use axum::http::StatusCode;
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;

/// More than this nobody reads; the system brings the newest first.
const MOST: usize = 50;

/// One notice in one language.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub(crate) struct NoticeText {
    /// What happened, in a line.
    title: String,
    /// What it means and what to do.
    #[serde(default)]
    body: String,
}

/// One thing the owner should know.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub(crate) struct SystemNotice {
    /// The same problem keeps its id.
    id: String,
    /// `info`, `warning` or `critical`; clients treat others as `warning`.
    level: String,
    /// When it happened or got worse, Unix milliseconds: tell it again when
    /// this is later than what was told.
    at_ms: i64,
    /// The words by language (`en` is always there).
    texts: BTreeMap<String, NoticeText>,
}

/// What the system wants to tell now, the newest first.
#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema)]
pub(crate) struct SystemNotices {
    notices: Vec<SystemNotice>,
}

/// The notices the system brought last.
#[derive(Debug, Clone, Default)]
pub struct Board(Arc<Mutex<Vec<SystemNotice>>>);

/// The system brings its list (at the door only).
pub(crate) async fn bring(
    State(board): State<Board>,
    Json(mut list): Json<SystemNotices>,
) -> Result<StatusCode, AuthError> {
    if list.notices.iter().any(|n| !n.texts.contains_key("en")) {
        return Err(AuthError::Invalid("a notice without words".into()));
    }
    list.notices.truncate(MOST);
    *board.0.lock().unwrap_or_else(PoisonError::into_inner) = list.notices;
    Ok(StatusCode::NO_CONTENT)
}

/// What Kinolune OS wants its owner to know.
///
/// For administrators. Empty where the server runs on another system.
#[utoipa::path(
    get,
    path = "/api/v1/system/notices",
    tag = "system",
    operation_id = "systemNotices",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The newest first", body = SystemNotices),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn notices(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(board): State<Board>,
    who: Option<Extension<Principal>>,
) -> Result<Json<SystemNotices>, AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())?;
    let notices = board
        .0
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .clone();
    Ok(Json(SystemNotices { notices }))
}
