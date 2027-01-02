// SPDX-License-Identifier: MPL-2.0
//! HTTP routes and request logging.
//!
//! Every route is registered from the `#[utoipa::path]` of its handler
//! ([`api_router`]), so the OpenAPI document ([`crate::api`]) cannot miss a
//! route or describe one that does not exist (SRV-002).
//!
//! Every `/api/` request with an `Authorization: Bearer` header has its
//! access token checked first ([`authenticate`], SRV-003): an invalid,
//! expired or revoked one gets 401; a valid one becomes the
//! [`Principal`] of the request.

use std::time::Instant;

use std::net::SocketAddr;

use axum::extract::connect_info::Connected;
use axum::extract::ws::WebSocketUpgrade;
use axum::extract::{ConnectInfo, FromRef, Path, Query, Request, State};
use axum::http::{StatusCode, header};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Json, Response};
use axum::routing::get;
use axum::serve::IncomingStream;
use axum::{Extension, Router};
use serde::Deserialize;
use tokio::net::TcpListener;
use utoipa::{IntoParams, OpenApi, ToSchema};
use utoipa_axum::router::OpenApiRouter;
use utoipa_axum::routes;

use crate::auth::api as auth_api;
use crate::auth::{Auth, AuthError, Principal};
use crate::tls::TlsListener;

use crate::activity::Activity;
use crate::api::{
    ApiDoc, ApiError, ApiVersion, DbHealth, DeviceInfo, Devices, Health, InviteResponse, Status,
};
use crate::events::{self, Events};
use crate::jobs::{self, Jobs};
use crate::libraries::{self, Libraries};
use crate::media::{self, Media};
use crate::pairing::Pairing;
use crate::sync::Hub;
use crate::{Library, SERVICE, VERSION};

/// Remote address of a connection, for plain TCP and TLS alike (axum only
/// implements `Connected` for `SocketAddr` over `TcpListener`).
#[derive(Debug, Clone, Copy)]
pub(crate) struct PeerAddr(pub(crate) SocketAddr);

impl Connected<IncomingStream<'_, TcpListener>> for PeerAddr {
    fn connect_info(stream: IncomingStream<'_, TcpListener>) -> Self {
        Self(*stream.remote_addr())
    }
}

impl Connected<IncomingStream<'_, crate::net::FilteredListener>> for PeerAddr {
    fn connect_info(stream: IncomingStream<'_, crate::net::FilteredListener>) -> Self {
        Self(*stream.remote_addr())
    }
}

impl Connected<IncomingStream<'_, TlsListener>> for PeerAddr {
    fn connect_info(stream: IncomingStream<'_, TlsListener>) -> Self {
        Self(*stream.remote_addr())
    }
}

impl Connected<IncomingStream<'_, crate::tls::PlainListener>> for PeerAddr {
    fn connect_info(stream: IncomingStream<'_, crate::tls::PlainListener>) -> Self {
        Self(*stream.remote_addr())
    }
}

/// A tunnelled peer (SRV-013) comes from the internet: [`tunnelled`].
impl Connected<IncomingStream<'_, crate::remote::Tunnelled>> for PeerAddr {
    fn connect_info(_stream: IncomingStream<'_, crate::remote::Tunnelled>) -> Self {
        Self(RELAYED)
    }
}

#[derive(Clone)]
pub(crate) struct AppState {
    library: Library,
    media: Media,
    hub: Hub,
    activity: Activity,
    auth: Auth,
    jobs: Jobs,
    events: Events,
    libraries: Libraries,
    transcoder: crate::transcode::Transcoder,
    optimizer: crate::transcode::optimize::Optimizer,
    family: crate::family_admin::FamilyControl,
    anidb: crate::anidb::AnidbControl,
    previews: crate::trickplay::Previews,
    storage: crate::storage::Storage,
    twitch: crate::twitch::TwitchControl,
    compat: crate::compat::CompatWatch,
    account: crate::account::Account,
    install_count: crate::install_count::InstallCount,
    name: crate::name::ServerName,
    night: crate::night_update::NightUpdater,
    os_updater: crate::os_update::OsUpdater,
    board: crate::system_notices::Board,
    remote: crate::remote::RemoteControl,
    web: crate::web::Web,
    discs: std::sync::Arc<pa_catalog::drive::DiscShelf>,
    joins: crate::join::JoinDesk,
}

impl FromRef<AppState> for std::sync::Arc<pa_catalog::drive::DiscShelf> {
    fn from_ref(state: &AppState) -> Self {
        std::sync::Arc::clone(&state.discs)
    }
}

impl FromRef<AppState> for crate::join::JoinDesk {
    fn from_ref(state: &AppState) -> Self {
        state.joins.clone()
    }
}

impl FromRef<AppState> for crate::web::Web {
    fn from_ref(state: &AppState) -> Self {
        state.web.clone()
    }
}

impl FromRef<AppState> for crate::remote::RemoteControl {
    fn from_ref(state: &AppState) -> Self {
        state.remote.clone()
    }
}

impl FromRef<AppState> for crate::compat::CompatWatch {
    fn from_ref(state: &AppState) -> Self {
        state.compat.clone()
    }
}

impl FromRef<AppState> for crate::name::ServerName {
    fn from_ref(state: &AppState) -> Self {
        state.name.clone()
    }
}

impl FromRef<AppState> for crate::night_update::NightUpdater {
    fn from_ref(state: &AppState) -> Self {
        state.night.clone()
    }
}

impl FromRef<AppState> for crate::account::Account {
    fn from_ref(state: &AppState) -> Self {
        state.account.clone()
    }
}

impl FromRef<AppState> for crate::install_count::InstallCount {
    fn from_ref(state: &AppState) -> Self {
        state.install_count.clone()
    }
}

impl FromRef<AppState> for crate::system_notices::Board {
    fn from_ref(state: &AppState) -> Self {
        state.board.clone()
    }
}

impl FromRef<AppState> for crate::os_update::OsUpdater {
    fn from_ref(state: &AppState) -> Self {
        state.os_updater.clone()
    }
}

impl FromRef<AppState> for crate::storage::Storage {
    fn from_ref(state: &AppState) -> Self {
        state.storage.clone()
    }
}

impl FromRef<AppState> for crate::twitch::TwitchControl {
    fn from_ref(state: &AppState) -> Self {
        state.twitch.clone()
    }
}

impl FromRef<AppState> for crate::anidb::AnidbControl {
    fn from_ref(state: &AppState) -> Self {
        state.anidb.clone()
    }
}

impl FromRef<AppState> for crate::trickplay::Previews {
    fn from_ref(state: &AppState) -> Self {
        state.previews.clone()
    }
}

impl FromRef<AppState> for crate::transcode::optimize::Optimizer {
    fn from_ref(state: &AppState) -> Self {
        state.optimizer.clone()
    }
}

impl FromRef<AppState> for crate::transcode::Transcoder {
    fn from_ref(state: &AppState) -> Self {
        state.transcoder.clone()
    }
}

impl FromRef<AppState> for Jobs {
    fn from_ref(state: &AppState) -> Self {
        state.jobs.clone()
    }
}

impl FromRef<AppState> for Events {
    fn from_ref(state: &AppState) -> Self {
        state.events.clone()
    }
}

impl FromRef<AppState> for Libraries {
    fn from_ref(state: &AppState) -> Self {
        state.libraries.clone()
    }
}

impl FromRef<AppState> for Activity {
    fn from_ref(state: &AppState) -> Self {
        state.activity.clone()
    }
}

impl FromRef<AppState> for Auth {
    fn from_ref(state: &AppState) -> Self {
        state.auth.clone()
    }
}

impl FromRef<AppState> for Media {
    fn from_ref(state: &AppState) -> Self {
        state.media.clone()
    }
}

impl FromRef<AppState> for Library {
    fn from_ref(state: &AppState) -> Self {
        state.library.clone()
    }
}

impl FromRef<AppState> for Hub {
    fn from_ref(state: &AppState) -> Self {
        state.hub.clone()
    }
}

impl FromRef<AppState> for crate::family_admin::FamilyControl {
    fn from_ref(state: &AppState) -> Self {
        state.family.clone()
    }
}

impl FromRef<AppState> for Pairing {
    fn from_ref(state: &AppState) -> Self {
        state.hub.pairing().clone()
    }
}

/// Routes of the server together with their OpenAPI description.
pub(crate) fn api_router() -> OpenApiRouter<AppState> {
    OpenApiRouter::with_openapi(ApiDoc::openapi())
        .routes(routes!(health))
        .routes(routes!(healthz))
        .routes(routes!(sync_socket))
        .routes(routes!(pair_socket))
        .routes(routes!(pair_join_socket))
        .routes(routes!(invite))
        .routes(routes!(crate::join::list_requests))
        .routes(routes!(crate::join::allow_request))
        .routes(routes!(crate::join::decline_request))
        .routes(routes!(devices))
        .routes(routes!(revoke))
        .routes(routes!(crate::activity::system_activity))
        .routes(routes!(crate::machine::machine))
        .routes(routes!(crate::system_notices::notices))
        .routes(routes!(crate::logging::log))
        .routes(routes!(crate::name::get, crate::name::set))
        .routes(routes!(crate::language::get, crate::language::set))
        .routes(routes!(
            crate::night_update::status,
            crate::night_update::set
        ))
        .routes(routes!(
            crate::install_count::status,
            crate::install_count::set
        ))
        .routes(routes!(
            crate::account::status,
            crate::account::answer,
            crate::account::sign_out
        ))
        .routes(routes!(
            crate::account::sign_in,
            crate::account::sign_in_cancel
        ))
        .routes(routes!(crate::web::info))
        .routes(routes!(crate::web::network))
        .routes(routes!(auth_api::setup))
        .routes(routes!(auth_api::setup_proof))
        .routes(routes!(auth_api::login))
        .routes(routes!(auth_api::login_pin))
        .routes(routes!(auth_api::challenge))
        .routes(routes!(auth_api::login_device))
        .routes(routes!(auth_api::set_family_devices))
        .routes(routes!(auth_api::bind_session_device))
        .routes(routes!(auth_api::refresh))
        .routes(routes!(auth_api::logout))
        .routes(routes!(auth_api::me))
        .routes(routes!(auth_api::profiles))
        .routes(routes!(auth_api::list_users, auth_api::create_user))
        .routes(routes!(auth_api::update_user, auth_api::delete_user))
        .routes(routes!(media::libraries, libraries::create))
        .routes(routes!(crate::answers::answers))
        .routes(routes!(crate::answers::picture))
        .routes(routes!(libraries::update, libraries::delete))
        .routes(routes!(libraries::status))
        .routes(routes!(libraries::scan))
        .routes(routes!(libraries::scan_all))
        .routes(routes!(crate::review::list))
        .routes(routes!(crate::review::decide))
        .routes(routes!(crate::review::search))
        .routes(routes!(crate::review::poster))
        .routes(routes!(libraries::roots))
        .routes(routes!(libraries::folders))
        .routes(routes!(crate::deletion::plan_deletion))
        .routes(routes!(
            crate::deletion::trash,
            crate::deletion::delete_items
        ))
        .routes(routes!(crate::deletion::restore))
        .routes(routes!(crate::deletion::purge))
        .routes(routes!(
            crate::upload::state,
            crate::upload::piece,
            crate::upload::cancel
        ))
        .routes(routes!(media::library_files))
        .routes(routes!(media::items))
        .routes(routes!(media::item))
        .routes(routes!(media::image))
        .routes(routes!(media::search))
        .routes(routes!(media::file))
        .routes(routes!(media::library_sidecars))
        .routes(routes!(media::sidecar))
        .routes(routes!(media::file_lyrics))
        .routes(routes!(crate::discs::list))
        .routes(routes!(crate::discs::clip))
        .routes(routes!(crate::stream::file_stream))
        .routes(routes!(crate::stream::sidecar_stream))
        .routes(routes!(crate::stream::stream))
        .routes(routes!(crate::transcode::api::playback))
        .routes(routes!(crate::transcode::api::hls_part))
        .routes(routes!(crate::transcode::api::hls_close))
        .routes(routes!(crate::transcode::api::hwaccel))
        .routes(routes!(crate::transcode::api::hwaccel_test))
        .routes(routes!(crate::transcode::optimize::optimize))
        .routes(routes!(crate::transcode::optimize::optimized))
        .routes(routes!(crate::transcode::optimize::optimized_file))
        .routes(routes!(media::profile))
        .routes(routes!(media::progress_list))
        .routes(routes!(media::progress_get, media::progress_put))
        .routes(routes!(jobs::list_jobs, jobs::create_job))
        .routes(routes!(jobs::get_job, jobs::delete_job))
        .routes(routes!(jobs::control_job))
        .routes(routes!(events::event_socket))
        .routes(routes!(
            crate::family_admin::status,
            crate::family_admin::join,
            crate::family_admin::leave
        ))
        .routes(routes!(crate::family_admin::key))
        .routes(routes!(
            crate::remote::get_remote,
            crate::remote::set_remote
        ))
        .routes(routes!(
            crate::remote::plus_granted,
            crate::remote::plus_ended
        ))
        .routes(routes!(crate::family_admin::remove_member))
        .routes(routes!(
            crate::anidb::status,
            crate::anidb::set,
            crate::anidb::remove
        ))
        .routes(routes!(
            crate::os_update::status,
            crate::os_update::act,
            crate::os_update::configure
        ))
        .routes(routes!(crate::twitch::status, crate::twitch::sign_out))
        .routes(routes!(crate::twitch::login))
        .routes(routes!(crate::twitch::rules))
        .routes(routes!(crate::twitch::set_rule, crate::twitch::delete_rule))
        .routes(routes!(crate::trickplay::trickplay))
        .routes(routes!(crate::trickplay::frame))
        .routes(routes!(crate::storage::dashboard))
        .routes(routes!(
            crate::storage::set_target,
            crate::storage::remove_target
        ))
        .routes(routes!(
            crate::storage::set_retention,
            crate::storage::remove_retention
        ))
        .routes(routes!(crate::storage::trash))
        .routes(routes!(crate::storage::restore))
        .routes(routes!(crate::storage::delete_from_trash))
        .routes(routes!(crate::storage::cleanup))
}

pub(crate) fn router(server: &crate::Server) -> Router {
    let (router, _spec) = api_router().split_for_parts();
    let auth = server.auth().clone();
    let web = server.web().clone();
    router
        // The pages (SRV-026) are files, not API: not in the OpenAPI document.
        .route("/", get(crate::web::page))
        .route(crate::web::APP_PATH, get(crate::web::page))
        .route("/web/{*path}", get(crate::web::asset))
        // SUB-044: where a new device that was let in dials, like it dials
        // any device of the family.
        .route(pa_sync::lan::pair::PATH, get(pair_socket))
        .with_state(AppState {
            library: server.library().clone(),
            media: server.media().clone(),
            hub: server.hub().clone(),
            activity: server.activity().clone(),
            auth: auth.clone(),
            jobs: server.jobs().clone(),
            events: server.events().clone(),
            libraries: server.libraries().clone(),
            transcoder: server.transcoder().clone(),
            optimizer: server.optimizer().clone(),
            family: server.family().clone(),
            anidb: server.anidb().clone(),
            twitch: server.twitch().clone(),
            previews: server.previews().clone(),
            storage: server.storage().clone(),
            compat: server.compat().clone(),
            account: server.account().clone(),
            install_count: server.install_count().clone(),
            name: server.name().clone(),
            night: server.night().clone(),
            os_updater: server.os_updater().clone(),
            board: server.board().clone(),
            remote: server.remote_control().clone(),
            web: web.clone(),
            discs: std::sync::Arc::clone(server.discs()),
            joins: server.joins().clone(),
        })
        .layer(middleware::from_fn_with_state(auth, authenticate))
        .layer(middleware::from_fn_with_state(
            web,
            crate::web::note_visitor,
        ))
        .layer(middleware::from_fn(security_headers))
        .layer(middleware::from_fn(log_request))
}

/// [`router`] for plain HTTP on the HTTPS port (SRV-026): from the network
/// only the public pages.
pub(crate) fn plain_router(full: Router) -> Router {
    full.layer(middleware::from_fn(crate::web::plain_guard))
}

/// Headers every response gets (SRV-017 security review). Apart from its
/// own pages ([`crate::web`], with their own policy) the server serves JSON
/// and media: nothing may be sniffed into HTML, framed or run as a script, and a stream link (a credential in the
/// path) must not leak as `Referer` from a page that embeds it. Answers to
/// sign-in, refresh and token requests are never cached.
async fn security_headers(request: Request, next: Next) -> Response {
    let no_store = request.uri().path().starts_with("/api/v1/auth/");
    let mut response = next.run(request).await;
    let h = response.headers_mut();
    for (name, value) in [
        (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
        (header::X_FRAME_OPTIONS, "DENY"),
        (header::REFERRER_POLICY, "no-referrer"),
        (
            header::CONTENT_SECURITY_POLICY,
            "default-src 'none'; frame-ancestors 'none'; sandbox",
        ),
    ] {
        h.entry(name)
            .or_insert(header::HeaderValue::from_static(value));
    }
    if no_store {
        h.insert(
            header::CACHE_CONTROL,
            header::HeaderValue::from_static("no-store"),
        );
    }
    response
}

/// What a LAN peer may reach before the first administrator exists: the
/// trust of the local machine never extends to the network.
fn open_before_setup(path: &str) -> bool {
    matches!(
        path,
        "/health"
            | "/healthz"
            | "/api/v1/auth/setup"
            | "/api/v1/auth/setup/proof"
            | crate::web::INFO_PATH
    ) || crate::web::is_page(path)
}

/// Checks the access token of `/api/` requests that carry one. Requests
/// without a token pass: each handler decides what it needs. Before the
/// first administrator exists, peers other than the machine itself reach
/// only [`open_before_setup`] paths (setup needs the one-time code).
async fn authenticate(State(auth): State<Auth>, mut request: Request, next: Next) -> Response {
    demote_relayed(&mut request);
    let path = request.uri().path();
    if !auth.has_admin() && !open_before_setup(path) {
        let local = request
            .extensions()
            .get::<ConnectInfo<PeerAddr>>()
            .is_some_and(|ConnectInfo(PeerAddr(peer))| crate::net::is_local(peer.ip()));
        if !local {
            return AuthError::Forbidden(
                "the server is not set up yet: create the administrator first",
            )
            .into_response();
        }
    }
    let checked = path.starts_with("/api/")
        && path != auth_api::REFRESH_PATH
        && path != auth_api::LOGOUT_PATH;
    if checked && let Some(value) = request.headers().get(header::AUTHORIZATION) {
        let token = value
            .to_str()
            .ok()
            .and_then(|v| v.split_once(' '))
            .filter(|(scheme, _)| scheme.eq_ignore_ascii_case("bearer"))
            .map(|(_, token)| token.trim().to_owned());
        let Some(token) = token else {
            return AuthError::Unauthorized("expected `Authorization: Bearer <token>`")
                .into_response();
        };
        match auth.authenticate(token).await {
            Ok(principal) => {
                request.extensions_mut().insert(principal);
            }
            Err(e) => return e.into_response(),
        }
    }
    next.run(request).await
}

/// Stands for "somewhere else" in place of a loopback peer that is not the
/// machine itself ([`demote_relayed`]): neither loopback nor a LAN address.
pub(crate) const RELAYED: SocketAddr =
    SocketAddr::new(std::net::IpAddr::V4(std::net::Ipv4Addr::UNSPECIFIED), 0);

/// The peer of a request through the tunnel of remote access: an address of
/// its own for every node, so that failed sign-ins of one device do not
/// lock the others out. In the discard-only range `100::/64` (RFC 6666):
/// never a real peer, neither loopback nor a LAN address.
pub(crate) fn tunnelled(node: &[u8; 32]) -> SocketAddr {
    let mut ip = [0u8; 16];
    ip[0] = 1;
    ip[8..].copy_from_slice(&node[..8]);
    SocketAddr::new(std::net::IpAddr::V6(ip.into()), 0)
}

/// Whether `peer` is [`tunnelled`] or [`RELAYED`]: no address of a device in
/// the network of this server.
pub(crate) fn from_elsewhere(peer: SocketAddr) -> bool {
    peer == RELAYED
        || matches!(peer.ip(), std::net::IpAddr::V6(ip) if ip.segments()[..4] == [0x100, 0, 0, 0])
}

/// The trust of the machine itself (administration before the first
/// administrator, `[auth] trust_loopback`, setup without the code) belongs
/// to programs on the machine, not to whoever reaches its loopback port
/// (SRV-017; BUG-041, BUG-042 of the QA-010 review):
///
/// - a request relayed by a reverse proxy on the machine (`Forwarded`,
///   `X-Forwarded-For`, `X-Real-IP`) comes from the network;
/// - a browser page of a foreign site reaches loopback by DNS rebinding
///   (its `Host` is the site's name) or by a cross-site request (its
///   `Origin` is the site).
///
/// Such a request keeps its connection but loses the loopback address: its
/// peer becomes [`RELAYED`] for every handler and check after this one.
fn demote_relayed(request: &mut Request) {
    let Some(ConnectInfo(PeerAddr(peer))) =
        request.extensions().get::<ConnectInfo<PeerAddr>>().copied()
    else {
        return;
    };
    // HTTP/2 carries the name in `:authority` (the URI), not in `Host`;
    // an absolute-form target does too: both must be loopback names.
    let authority_ok = request
        .uri()
        .authority()
        .is_none_or(|a| loopback_host(a.as_str()));
    if crate::net::is_local(peer.ip()) && !(authority_ok && machine_itself(request.headers())) {
        request
            .extensions_mut()
            .insert(ConnectInfo(PeerAddr(RELAYED)));
    }
}

/// Whether a request that arrived on loopback was made by a program on
/// this machine: no proxy headers, a loopback `Host` and no foreign
/// `Origin`.
pub(crate) fn machine_itself(headers: &axum::http::HeaderMap) -> bool {
    const PROXY: [&str; 3] = ["forwarded", "x-forwarded-for", "x-real-ip"];
    if PROXY.iter().any(|h| headers.contains_key(*h)) {
        return false;
    }
    let host_ok = |value: Option<&header::HeaderValue>, origin: bool| {
        let Some(value) = value else {
            return true;
        };
        let Ok(value) = value.to_str() else {
            return false;
        };
        // `Origin: null` (a sandboxed page, a file) is not the machine.
        let authority = if origin {
            match value.split_once("://") {
                Some((_, rest)) => rest,
                None => return false,
            }
        } else {
            value
        };
        loopback_host(authority)
    };
    host_ok(headers.get(header::HOST), false) && host_ok(headers.get(header::ORIGIN), true)
}

/// `localhost`, `*.localhost`, a loopback address literal or this
/// machine's own host name, with or without a port.
pub(crate) fn loopback_host(authority: &str) -> bool {
    let host = if let Some(rest) = authority.strip_prefix('[') {
        rest.split_once(']').map_or(rest, |(h, _)| h)
    } else {
        authority
            .rsplit_once(':')
            .filter(|(_, port)| port.bytes().all(|b| b.is_ascii_digit()))
            .map_or(authority, |(h, _)| h)
    };
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    if host == "localhost" || host.ends_with(".localhost") {
        return true;
    }
    if let Ok(ip) = host.parse::<std::net::IpAddr>() {
        return crate::net::is_local(ip);
    }
    machine_name().is_some_and(|name| host == name || host == format!("{name}.local"))
}

/// This machine's host name, lower case (`gethostname`).
fn machine_name() -> Option<&'static str> {
    static NAME: std::sync::OnceLock<Option<String>> = std::sync::OnceLock::new();
    NAME.get_or_init(|| {
        let mut buf = [0u8; 256];
        // SAFETY: the buffer is valid for its length; the result is NUL
        // terminated or truncated, and read only up to the first NUL.
        let rc = unsafe { libc::gethostname(buf.as_mut_ptr().cast(), buf.len()) };
        if rc != 0 {
            return None;
        }
        let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
        let name = String::from_utf8_lossy(&buf[..end]).to_ascii_lowercase();
        (!name.is_empty() && name != "localhost").then_some(name)
    })
    .as_deref()
}

/// A JSON error response ([`ApiError`]).
pub(crate) fn error(status: StatusCode, message: impl Into<String>) -> Response {
    (status, Json(ApiError::new(message))).into_response()
}

/// Administration of the family: an administrator's password session, or
/// the server itself (loopback) before the first administrator exists
/// (SRV-003). Returns the refusal.
pub(crate) fn admin_only(
    auth: &Auth,
    who: Option<&Extension<Principal>>,
    peer: SocketAddr,
) -> Option<Response> {
    auth.require_admin(who.map(|Extension(p)| p), peer.ip())
        .err()
        .map(IntoResponse::into_response)
}

/// Kind of pairing code.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
enum InviteKind {
    /// 6 digits to type on the new device.
    #[default]
    Code,
    /// A long code for a QR code only.
    Qr,
}

#[derive(Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
struct InviteQuery {
    /// `code` (default): 6 digits to type; `qr`: a long code for a QR code
    /// only.
    #[serde(default)]
    #[param(inline)]
    kind: Option<InviteKind>,
}

/// Opens a pairing invitation.
///
/// A new code and its QR payload, replacing an open invitation. For an
/// administrator (or the server itself before the first administrator
/// exists).
#[utoipa::path(
    post,
    path = "/api/v1/pair/invite",
    tag = "pairing",
    operation_id = "createInvite",
    params(InviteQuery),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "A new invitation", body = InviteResponse),
        (status = 400, description = "Invalid query"),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 500, description = "The invitation could not be made", body = ApiError),
    )
)]
async fn invite(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(pairing): State<Pairing>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    Query(query): Query<InviteQuery>,
) -> Response {
    if let Some(denied) = admin_only(&auth, who.as_ref(), peer) {
        return denied;
    }
    match pairing.invite(query.kind == Some(InviteKind::Qr)) {
        Ok(invite) => Json(InviteResponse {
            code: invite.code,
            qr: invite.qr,
            expires_ms: invite.expires_ms,
            fingerprint: pairing.fingerprint(),
        })
        .into_response(),
        Err(e) => {
            tracing::error!(error = %e, "pairing: no invitation");
            error(StatusCode::INTERNAL_SERVER_ERROR, "no invitation")
        }
    }
}

/// Lists the devices of the family, revoked ones too.
///
/// For an administrator (or the server itself before the first
/// administrator exists).
#[utoipa::path(
    get,
    path = "/api/v1/devices",
    tag = "pairing",
    operation_id = "listDevices",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The family", body = Devices),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
async fn devices(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(pairing): State<Pairing>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
) -> Response {
    if let Some(denied) = admin_only(&auth, who.as_ref(), peer) {
        return denied;
    }
    Json(Devices {
        family: pairing.family_id(),
        server_id: pairing.device_id(),
        devices: pairing
            .devices()
            .into_iter()
            .map(DeviceInfo::from)
            .collect(),
    })
    .into_response()
}

/// Revokes a device and rotates the family key.
///
/// Its connections close and every session bound to it ends (its tokens stop
/// working at once). For an administrator (or the server itself before the
/// first administrator exists).
#[utoipa::path(
    delete,
    path = "/api/v1/devices/{id}",
    tag = "pairing",
    operation_id = "revokeDevice",
    params(("id" = String, Path, description = "Device id")),
    security((), ("bearer" = [])),
    responses(
        (status = 204, description = "Revoked"),
        (status = 400, description = "The device cannot be revoked", body = ApiError),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
        (status = 404, description = "No such device", body = ApiError),
        (status = 410, description = "Already revoked", body = ApiError),
    )
)]
async fn revoke(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(pairing): State<Pairing>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    Path(id): Path<String>,
) -> Response {
    if let Some(denied) = admin_only(&auth, who.as_ref(), peer) {
        return denied;
    }
    let device = id.clone();
    let result = tokio::task::spawn_blocking(move || pairing.revoke(&device))
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
    match result {
        Ok(()) => {
            auth.revoke_device(id).await;
            StatusCode::NO_CONTENT.into_response()
        }
        Err(pa_pairing::Error::Unknown(_)) => error(StatusCode::NOT_FOUND, "no such device"),
        Err(pa_pairing::Error::Revoked(_)) => error(StatusCode::GONE, "already revoked"),
        Err(e) => error(StatusCode::BAD_REQUEST, e.to_string()),
    }
}

/// Pairs a new device (WebSocket).
///
/// Upgrades to the pairing protocol (`pa_pairing::pair`, SPAKE2 with the
/// code of the open invitation); the server is the inviter.
#[utoipa::path(
    get,
    path = "/api/v1/pair",
    tag = "pairing",
    operation_id = "pairSocket",
    responses(
        (status = 101, description = "WebSocket: pairing messages follow"),
        (status = 400, description = "Not a WebSocket upgrade"),
        (status = 401, description = "Invalid access token", body = ApiError),
        (status = 403, description = "From the network before the first administrator exists", body = ApiError),
    )
)]
async fn pair_socket(State(pairing): State<Pairing>, upgrade: WebSocketUpgrade) -> Response {
    upgrade
        .max_message_size(pa_pairing::pair::MAX_FRAME_LEN)
        .max_frame_size(pa_pairing::pair::MAX_FRAME_LEN)
        .on_upgrade(move |socket| pairing.serve(socket))
}

#[derive(Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
struct PairJoinQuery {
    /// Family id of the device. A server that is in this family already
    /// joins again with new keys.
    #[serde(default)]
    family: Option<String>,
}

/// Joins the family of the calling device (WebSocket).
///
/// The same pairing protocol with the roles swapped: the device is the
/// inviter, the server types the code of its own open invitation. For a
/// device that has a family already; a server with devices of another
/// family answers `pair.in_use`. The last frame is `pair.done` once the
/// server has saved the family, or `pair.error`.
#[utoipa::path(
    get,
    path = "/api/v1/pair/join",
    tag = "pairing",
    operation_id = "pairJoinSocket",
    params(PairJoinQuery),
    responses(
        (status = 101, description = "WebSocket: pairing messages follow"),
        (status = 400, description = "Not a WebSocket upgrade"),
        (status = 401, description = "Invalid access token", body = ApiError),
        (status = 403, description = "From the network before the first administrator exists", body = ApiError),
    )
)]
async fn pair_join_socket(
    State(pairing): State<Pairing>,
    Query(query): Query<PairJoinQuery>,
    upgrade: WebSocketUpgrade,
) -> Response {
    upgrade
        .max_message_size(pa_pairing::pair::MAX_FRAME_LEN)
        .max_frame_size(pa_pairing::pair::MAX_FRAME_LEN)
        .on_upgrade(move |socket| pairing.serve_join(socket, query.family))
}

/// Syncs a paired device (WebSocket).
///
/// Upgrades to the sync protocol (`docs/api/sync-protocol.md`). Devices
/// authenticate with their paired keys (SYNC-005).
#[utoipa::path(
    get,
    path = "/api/v1/sync",
    tag = "sync",
    operation_id = "syncSocket",
    responses(
        (status = 101, description = "WebSocket: sync protocol frames follow"),
        (status = 400, description = "Not a WebSocket upgrade"),
        (status = 401, description = "Invalid access token", body = ApiError),
        (status = 403, description = "From the network before the first administrator exists", body = ApiError),
        (status = 503, description = "The hub has no free connection slot", body = ApiError),
    )
)]
async fn sync_socket(State(hub): State<Hub>, upgrade: WebSocketUpgrade) -> Response {
    let Some(slot) = hub.try_slot() else {
        return error(StatusCode::SERVICE_UNAVAILABLE, "sync hub is full");
    };
    upgrade
        .max_message_size(pa_sync::proto::MAX_FRAME_LEN)
        .max_frame_size(pa_sync::proto::MAX_FRAME_LEN)
        .on_upgrade(move |socket| hub.serve(socket, slot))
}

/// Liveness, readiness and versions.
///
/// 200 if the library database answers, 503 if not.
#[utoipa::path(
    get,
    path = "/health",
    tag = "server",
    operation_id = "health",
    responses(
        (status = 200, description = "The server works", body = Health),
        (status = 503, description = "The library database does not answer", body = Health),
    )
)]
async fn health(
    State(library): State<Library>,
    State(auth): State<Auth>,
    State(compat): State<crate::compat::CompatWatch>,
    State(remote): State<crate::remote::RemoteControl>,
) -> Response {
    health_response(&library, &auth, &compat, &remote).await
}

/// Same as `/health`.
///
/// The NAS OS greenboot checks probe both paths (`distro/`).
#[utoipa::path(
    get,
    path = "/healthz",
    tag = "server",
    operation_id = "healthz",
    responses(
        (status = 200, description = "The server works", body = Health),
        (status = 503, description = "The library database does not answer", body = Health),
    )
)]
async fn healthz(
    State(library): State<Library>,
    State(auth): State<Auth>,
    State(compat): State<crate::compat::CompatWatch>,
    State(remote): State<crate::remote::RemoteControl>,
) -> Response {
    health_response(&library, &auth, &compat, &remote).await
}

async fn health_response(
    library: &Library,
    auth: &Auth,
    compat: &crate::compat::CompatWatch,
    remote: &crate::remote::RemoteControl,
) -> Response {
    let (status, db) = match library.schema_version().await {
        Ok(schema) => (
            StatusCode::OK,
            DbHealth {
                status: Status::Ok,
                schema_version: Some(schema),
            },
        ),
        Err(e) => {
            tracing::error!(error = %e, "health: library database unavailable");
            (
                StatusCode::SERVICE_UNAVAILABLE,
                DbHealth {
                    status: Status::Error,
                    schema_version: None,
                },
            )
        }
    };
    let health = Health {
        service: SERVICE.to_owned(),
        status: db.status,
        version: VERSION.to_owned(),
        api: ApiVersion::current(),
        db,
        setup_required: !auth.has_admin(),
        compat: compat.current(),
        remote: remote.current(),
    };
    (status, Json(health)).into_response()
}

/// One structured log line per request. Query strings are not logged: later
/// endpoints may carry tokens there.
async fn log_request(request: Request, next: Next) -> Response {
    let method = request.method().clone();
    let mut path = request.uri().path().to_owned();
    // A stream link is a credential: keep it out of the logs (SRV-007).
    if path.starts_with(crate::stream::STREAM_PREFIX) {
        path = format!("{}…", crate::stream::STREAM_PREFIX);
    }
    // So is a transcode link (SRV-008); the part name stays.
    if let Some(rest) = path.strip_prefix(crate::transcode::api::HLS_PREFIX) {
        let part = rest.split_once('/').map_or("", |(_, p)| p);
        path = format!("{}…/{part}", crate::transcode::api::HLS_PREFIX);
    }
    let started = Instant::now();
    let response = next.run(request).await;
    tracing::info!(
        %method,
        path,
        status = response.status().as_u16(),
        elapsed_ms = started.elapsed().as_secs_f64() * 1000.0,
        "request"
    );
    response
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use tower::ServiceExt as _;

    async fn call(
        app: &Router,
        method: &str,
        path: &str,
        peer: &str,
        body: Option<String>,
    ) -> StatusCode {
        let body = body.map_or_else(Body::empty, Body::from);
        let mut request = Request::builder()
            .method(method)
            .uri(path)
            .body(body)
            .unwrap();
        request
            .extensions_mut()
            .insert(ConnectInfo(PeerAddr(peer.parse().unwrap())));
        app.clone().oneshot(request).await.unwrap().status()
    }

    /// The local-machine trust before the first administrator is loopback
    /// only: a LAN peer reaches /health and the setup with the one-time code.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn lan_peers_get_no_local_trust_before_setup() {
        let tmp = tempfile::tempdir().unwrap();
        let config = crate::Config {
            listen: "127.0.0.1:0".parse().unwrap(),
            tls: crate::config::TlsConfig {
                enabled: false,
                ..Default::default()
            },
            ..crate::Config::default()
        };
        let server = crate::Server::bind(&config, tmp.path()).await.unwrap();
        let app = router(&server);
        const LOCAL: &str = "127.0.0.1:40000";
        const MAPPED: &str = "[::ffff:127.0.0.1]:40000";
        const LAN: &str = "192.168.1.5:40000";
        const LAN6: &str = "[fe80::1]:40000";

        assert_eq!(
            call(&app, "GET", "/api/v1/users", LOCAL, None).await,
            StatusCode::OK
        );
        assert_eq!(
            call(&app, "GET", "/api/v1/users", MAPPED, None).await,
            StatusCode::OK
        );
        for peer in [LAN, LAN6] {
            assert_eq!(
                call(&app, "GET", "/health", peer, None).await,
                StatusCode::OK
            );
            for (method, path) in [
                ("GET", "/api/v1/users"),
                ("GET", "/api/v1/devices"),
                ("POST", "/api/v1/pair/invite"),
                ("GET", "/api/v1/pair/requests"),
                ("POST", "/api/v1/pair/requests/x/allow"),
                ("POST", "/api/v1/pair/requests/x/decline"),
                ("GET", "/pair"),
                ("GET", "/api/v1/pair"),
                ("GET", "/api/v1/pair/join"),
                ("GET", "/api/v1/sync"),
                ("POST", "/api/v1/auth/challenge"),
                ("GET", "/api/v1/jobs"),
                ("POST", "/api/v1/jobs"),
                ("GET", "/api/v1/events"),
            ] {
                assert_eq!(
                    call(&app, method, path, peer, None).await,
                    StatusCode::FORBIDDEN,
                    "{method} {path} from {peer}"
                );
            }
        }
        // Setup from the LAN needs the one-time code.
        let setup = |code: Option<&str>| {
            let mut body =
                serde_json::json!({"name": "Admin", "password": "correct horse battery"});
            if let Some(code) = code {
                body["setup_code"] = code.into();
            }
            Some(body.to_string())
        };
        // The proof of the setup code (BUG-046) is reachable too; with TLS
        // off there is no certificate to prove.
        let nonce = format!(r#"{{"nonce":"{}"}}"#, "ab".repeat(32));
        assert_eq!(
            call(&app, "POST", "/api/v1/auth/setup/proof", LAN, Some(nonce)).await,
            StatusCode::CONFLICT
        );
        let path = "/api/v1/auth/setup";
        assert_eq!(
            call(&app, "POST", path, LAN, setup(None)).await,
            StatusCode::FORBIDDEN
        );
        assert_eq!(
            call(&app, "POST", path, LAN, setup(Some("AAAA-AAAA-AAAA-AAAA"))).await,
            StatusCode::FORBIDDEN
        );
        let code = std::fs::read_to_string(tmp.path().join(crate::auth::SETUP_CODE_FILE)).unwrap();
        let code = code.trim().to_lowercase();
        assert_eq!(
            call(&app, "POST", path, LAN, setup(Some(&code))).await,
            StatusCode::CREATED
        );
        // Set up: the network gets ordinary sign-in, the machine no free pass.
        assert_eq!(
            call(&app, "GET", "/api/v1/users", LAN, None).await,
            StatusCode::UNAUTHORIZED
        );
        assert_eq!(
            call(&app, "GET", "/api/v1/users", LOCAL, None).await,
            StatusCode::UNAUTHORIZED
        );
        assert_eq!(
            call(&app, "POST", "/api/v1/auth/challenge", LAN, None).await,
            StatusCode::OK
        );
    }

    /// Every response carries the hardening headers; sign-in answers are
    /// never cached (SRV-017).
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn security_headers_on_every_response() {
        let tmp = tempfile::tempdir().unwrap();
        let config = crate::Config {
            listen: "127.0.0.1:0".parse().unwrap(),
            tls: crate::config::TlsConfig {
                enabled: false,
                ..Default::default()
            },
            ..crate::Config::default()
        };
        let server = crate::Server::bind(&config, tmp.path()).await.unwrap();
        let app = router(&server);
        for (method, path, no_store) in [
            ("GET", "/health", false),
            ("GET", "/api/v1/no-such-route", false),
            ("POST", "/api/v1/auth/login", true),
        ] {
            let mut request = Request::builder()
                .method(method)
                .uri(path)
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from("{}"))
                .unwrap();
            request
                .extensions_mut()
                .insert(ConnectInfo(PeerAddr("127.0.0.1:40000".parse().unwrap())));
            let response = app.clone().oneshot(request).await.unwrap();
            let h = response.headers();
            assert_eq!(h[header::X_CONTENT_TYPE_OPTIONS], "nosniff", "{path}");
            assert_eq!(h[header::X_FRAME_OPTIONS], "DENY", "{path}");
            assert_eq!(h[header::REFERRER_POLICY], "no-referrer", "{path}");
            assert!(
                h[header::CONTENT_SECURITY_POLICY]
                    .to_str()
                    .unwrap()
                    .contains("default-src 'none'"),
                "{path}"
            );
            assert_eq!(
                h.get(header::CACHE_CONTROL)
                    .is_some_and(|v| v == "no-store"),
                no_store,
                "{path}"
            );
        }
    }

    #[test]
    fn the_machine_itself_by_host_origin_and_proxy_headers() {
        use axum::http::{HeaderMap, HeaderValue};
        let with = |pairs: &[(&'static str, &'static str)]| {
            let mut h = HeaderMap::new();
            for (k, v) in pairs {
                h.insert(*k, HeaderValue::from_static(v));
            }
            machine_itself(&h)
        };
        assert!(with(&[]));
        for host in [
            "127.0.0.1:8487",
            "127.0.0.1",
            "[::1]:8487",
            "localhost:8487",
            "LOCALHOST.",
            "app.localhost",
        ] {
            assert!(with(&[("host", host)]), "{host}");
        }
        assert!(with(&[
            ("host", "127.0.0.1:8487"),
            ("origin", "http://localhost:3000")
        ]));
        // DNS rebinding: a foreign name on loopback.
        for host in [
            "evil.example",
            "evil.example:8487",
            "192.168.1.5:8487",
            "[fe80::1]:8487",
        ] {
            assert!(!with(&[("host", host)]), "{host}");
        }
        // A cross-site page posting to loopback.
        for origin in ["https://evil.example", "null", "http://192.168.1.5:8080"] {
            assert!(
                !with(&[("host", "127.0.0.1:8487"), ("origin", origin)]),
                "{origin}"
            );
        }
        for proxy in ["forwarded", "x-forwarded-for", "x-real-ip"] {
            assert!(
                !with(&[("host", "127.0.0.1"), (proxy, "203.0.113.7")]),
                "{proxy}"
            );
        }
    }

    /// Before the first administrator, the machine administers without a
    /// token, but not through a local reverse proxy, a rebound name or a
    /// cross-site page (BUG-041, BUG-042); setup through them needs the code.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn relayed_loopback_requests_lose_the_machine_trust() {
        let tmp = tempfile::tempdir().unwrap();
        let config = crate::Config {
            listen: "127.0.0.1:0".parse().unwrap(),
            tls: crate::config::TlsConfig {
                enabled: false,
                ..Default::default()
            },
            ..crate::Config::default()
        };
        let server = crate::Server::bind(&config, tmp.path()).await.unwrap();
        let app = router(&server);
        let send = |method: &str,
                    path: &str,
                    header: Option<(&'static str, &'static str)>,
                    body: Option<String>| {
            let mut request = Request::builder()
                .method(method)
                .uri(path)
                .header(header::CONTENT_TYPE, "application/json");
            if let Some((k, v)) = header {
                request = request.header(k, v);
            }
            let mut request = request
                .body(body.map_or_else(Body::empty, Body::from))
                .unwrap();
            request
                .extensions_mut()
                .insert(ConnectInfo(PeerAddr("127.0.0.1:40000".parse().unwrap())));
            let app = app.clone();
            async move { app.oneshot(request).await.unwrap().status() }
        };
        let relayed = [
            ("x-forwarded-for", "203.0.113.7"),
            ("forwarded", "for=203.0.113.7"),
            ("x-real-ip", "203.0.113.7"),
            ("host", "evil.example:8487"),
            ("origin", "https://evil.example"),
        ];
        for h in relayed {
            for (method, path) in [
                ("GET", "/api/v1/users"),
                ("GET", "/api/v1/devices"),
                ("POST", "/api/v1/pair/invite"),
                ("GET", "/api/v1/pair/requests"),
                ("POST", "/api/v1/pair/requests/x/allow"),
                ("POST", "/api/v1/pair/requests/x/decline"),
                ("GET", "/pair"),
                ("GET", "/api/v1/system/activity"),
            ] {
                assert_eq!(
                    send(method, path, Some(h), None).await,
                    StatusCode::FORBIDDEN,
                    "{method} {path} with {h:?}"
                );
            }
            let setup = serde_json::json!({"name": "Admin", "password": "correct horse battery"});
            assert_eq!(
                send(
                    "POST",
                    "/api/v1/auth/setup",
                    Some(h),
                    Some(setup.to_string())
                )
                .await,
                StatusCode::FORBIDDEN,
                "setup without the code with {h:?}"
            );
        }
        // A rebound name in the URI authority (HTTP/2 `:authority`, an
        // absolute-form target) without a `Host` header (BUG-042).
        for uri in [
            "http://evil.example:8487/api/v1/users",
            "http://192.168.1.5:8487/api/v1/users",
        ] {
            assert_eq!(
                send("GET", uri, None, None).await,
                StatusCode::FORBIDDEN,
                "{uri}"
            );
        }
        assert_eq!(
            send("GET", "http://127.0.0.1:8487/api/v1/users", None, None).await,
            StatusCode::OK
        );
        // The machine itself still administers before setup.
        assert_eq!(
            send(
                "GET",
                "/api/v1/users",
                Some(("host", "127.0.0.1:8487")),
                None
            )
            .await,
            StatusCode::OK
        );
        assert_eq!(
            send("GET", "/api/v1/system/activity", None, None).await,
            StatusCode::OK
        );
    }
}
