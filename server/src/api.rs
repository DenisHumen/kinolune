// SPDX-License-Identifier: MPL-2.0
//! Description of the HTTP API: OpenAPI 3.1 generated from the handlers
//! (SRV-002, ADR-0118).
//!
//! The routes of the server and the spec come from the same
//! `#[utoipa::path]` annotations (`utoipa_axum::routes!`), so a route cannot
//! exist without its description. The generated document is committed as
//! `docs/api/openapi.json`; the contract tests (`server/tests/contract/`)
//! fail when the file and the code differ, when a live response does not
//! match its schema, and when a change breaks a frozen contract of a
//! supported older version (`docs/api/compat/`).
//!
//! Versioning: [`API_MAJOR`] is the `v` of the mDNS TXT record and of
//! `/api/v1`; [`API_MINOR`] grows with additive changes. A client and a
//! server work together when their majors differ by at most one
//! ([`pa_discovery::api_compatible`]).

use serde::Serialize;
use utoipa::openapi::OpenApi as Spec;
use utoipa::{OpenApi, ToSchema};

/// Major version of the HTTP API (`/api/v1`, TXT `v`).
pub const API_MAJOR: u32 = 1;

/// Minor version: grows with additive changes within [`API_MAJOR`].
pub const API_MINOR: u32 = 39;

/// `info.version` of the spec: `"<major>.<minor>"`.
pub fn api_version() -> String {
    format!("{API_MAJOR}.{API_MINOR}")
}

#[derive(OpenApi)]
#[openapi(
    info(
        title = "Kinolune server API",
        description = "HTTP API of the Kinolune media server (alpha-media). \
            Generated from the server code; do not edit by hand. \
            Clients and servers whose major versions differ by at most one \
            work together (ADR-0118).",
        license(name = "MPL-2.0", identifier = "MPL-2.0"),
    ),
    tags(
        (name = "server", description = "Liveness and versions"),
        (name = "pairing", description = "Device family: pairing and revocation (SYNC-005)"),
        (name = "sync", description = "Sync protocol over WebSocket (docs/api/sync-protocol.md)"),
        (name = "system", description = "The machine the server runs on: activity for OS updates (SRV-019)"),
        (name = "auth", description = "Accounts, sign-in and tokens (SRV-003)"),
        (name = "media", description = "Libraries, items, images, search, files and progress (SRV-006)"),
        (name = "jobs", description = "Server jobs: library scans now, more types later (SRV-011)"),
        (name = "events", description = "Live events over WebSocket: jobs, scans, library, playback, new servers (SRV-011)"),
        (name = "libraries", description = "Library folders, scans and folder browsing for administrators (SRV-005)"),
        (name = "family", description = "Server family for administrators: status, key, leave (SRV-025)"),
        (name = "remote", description = "Access from outside the home over iroh: settings for administrators, the use of our relay (SRV-029)"),
        (name = "twitch", description = "Twitch jobs of the server for administrators: sign-in, live monitor, recordings by rules (SRV-016, full builds)"),
        (name = "anidb", description = "AniDB account of the server for administrators: files matched by ed2k hash (SRV-024)"),
        (name = "storage", description = "Storage targets, quotas, retention, trash and use for administrators (SRV-015)"),
        (name = "web", description = "What the server's web page needs: public facts, addresses, devices seen (SRV-026)"),
        (name = "transcode", description = "Hardware transcoding and tone mapping for administrators (SRV-009)"),
    ),
    // Frames of the event stream: no operation returns them as a body.
    components(schemas(crate::events::ServerEvent)),
    modifiers(&BearerScheme)
)]
pub(crate) struct ApiDoc;

/// The `bearer` security scheme: PASETO v4.public access tokens (SRV-003).
struct BearerScheme;

impl utoipa::Modify for BearerScheme {
    fn modify(&self, spec: &mut Spec) {
        use utoipa::openapi::security::{HttpAuthScheme, HttpBuilder, SecurityScheme};
        let scheme = HttpBuilder::new()
            .scheme(HttpAuthScheme::Bearer)
            .bearer_format("PASETO v4.public")
            .description(Some(
                "Access token from /api/v1/auth/login, /pin, /device or /refresh; valid 15 min.",
            ))
            .build();
        spec.components
            .get_or_insert_with(Default::default)
            .add_security_scheme("bearer", SecurityScheme::Http(scheme));
    }
}

/// The OpenAPI document of this server.
pub fn openapi() -> Spec {
    let mut spec = crate::http::api_router().into_openapi();
    spec.info.version = api_version();
    spec
}

/// [`openapi`] as pretty JSON with a trailing newline, exactly as
/// `docs/api/openapi.json` stores it.
pub fn openapi_json() -> String {
    let mut json = openapi()
        .to_pretty_json()
        .expect("the OpenAPI document serializes");
    json.push('\n');
    json
}

/// What the server is doing that a reboot must not interrupt (SRV-019).
///
/// The OS update agent postpones an update and a reboot while `busy` is
/// true or `sessions` is above zero.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct ActivityReport {
    /// Something is running that a reboot would interrupt.
    pub busy: bool,
    /// Playback sessions: devices watching (last `pb.update` `playing` or
    /// `paused`, within its TTL) or streams served by the server, whichever
    /// is more.
    #[schema(minimum = 0)]
    pub sessions: u32,
    /// The main reason when busy: `playback`, `recording`, `scan` or
    /// `transcode` (in this order of precedence); empty when idle. New reasons may be
    /// added.
    pub reason: String,
}

/// Error body of the API endpoints (status codes 4xx and 5xx).
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct ApiError {
    /// Human-readable reason, in English.
    pub error: String,
}

impl ApiError {
    pub(crate) fn new(error: impl Into<String>) -> Self {
        Self {
            error: error.into(),
        }
    }
}

/// Versions of the API this server speaks.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct ApiVersion {
    /// Major version: the same as TXT `v` and `/api/v<major>`.
    pub major: u32,
    /// Minor version: grows with additive changes.
    pub minor: u32,
}

impl ApiVersion {
    pub(crate) fn current() -> Self {
        Self {
            major: API_MAJOR,
            minor: API_MINOR,
        }
    }
}

/// `ok` or `error`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum Status {
    /// Works.
    Ok,
    /// Does not work.
    Error,
}

/// State of the library database.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DbHealth {
    /// Whether the database answers.
    pub status: Status,
    /// Newest applied schema version; absent when the database fails.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub schema_version: Option<i64>,
}

/// What `/health` returns.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct Health {
    /// Service name, `alpha-media`.
    pub service: String,
    /// `ok` when the server can serve requests.
    pub status: Status,
    /// Version of the server program.
    pub version: String,
    /// Version of the HTTP API.
    pub api: ApiVersion,
    /// The library database.
    pub db: DbHealth,
    /// No owner yet: the server waits to be set up from an app (SRV-021,
    /// `POST /api/v1/auth/setup`). Also announced as mDNS TXT `setup=1`.
    pub setup_required: bool,
    /// The server's view of the newest app of its channel, from the signed
    /// `releases.json` (PKG-001, API 1.12); absent before the first check
    /// or with `[updates] compat_check = false`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub compat: Option<crate::compat::ServerCompat>,
    /// Access from outside the home over iroh (SRV-013, API 1.14); absent
    /// while `[remote]` is off. Apps remember it at home to reach the
    /// server by node id from anywhere.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub remote: Option<RemoteHealth>,
}

/// `remote` of `/health`: how to reach the server over iroh.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct RemoteHealth {
    /// The server's iroh node id (its public key).
    pub node_id: String,
    /// `relay` of `[remote]`: `none` (direct paths only), `builtin`,
    /// `custom` (the owner's own relay) or `kinolune-plus` (our relay).
    pub relay_mode: String,
    /// The relay the server is reachable through; absent without one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub relay_url: Option<String>,
    /// Why the configured relay is not used and the server runs direct
    /// only: `kinolune_plus_inactive` for `kinolune-plus` without an active
    /// Kinolune+; `kinolune_plus_waiting` (API 1.20) while no app with
    /// Kinolune+ has asked for our relay: the server does not run the
    /// endpoint and contacts nobody (`POST /api/v1/remote/plus` starts it).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub relay_unavailable: Option<String>,
    /// Why our relay does not let the server in for now (API 1.19):
    /// `relay_limit_reached` (the traffic of the month is used up) or
    /// `relay_full` (that of all subscribers together). The server comes
    /// back by itself; the home network and direct connections work.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub relay_refused: Option<String>,
}

/// A new pairing invitation.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct InviteResponse {
    /// The code to type on the new device.
    pub code: String,
    /// QR payload (`projectalpha://pair?…`) with the same code.
    pub qr: String,
    /// When the invitation expires, Unix ms.
    pub expires_ms: u64,
    /// Fingerprint of the server's device key in the family.
    pub fingerprint: String,
}

/// One device of the family.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct DeviceInfo {
    /// Device id.
    pub device_id: String,
    /// Name shown to people.
    pub name: String,
    /// `phone`, `tablet`, `tv`, `desktop`, `server` or `other`; clients
    /// treat unknown values as `other`.
    pub kind: String,
    /// Fingerprint of the device key.
    pub fingerprint: String,
    /// When the device joined, Unix ms.
    pub added_ms: u64,
    /// When the device was revoked, Unix ms; absent for active devices.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub revoked_ms: Option<u64>,
}

impl From<pa_pairing::Device> for DeviceInfo {
    fn from(d: pa_pairing::Device) -> Self {
        Self {
            device_id: d.device_id,
            name: d.name,
            kind: d.kind.as_str().to_owned(),
            fingerprint: d.fingerprint,
            added_ms: d.added_ms,
            revoked_ms: d.revoked_ms,
        }
    }
}

/// The device family of the server.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct Devices {
    /// Family id.
    pub family: String,
    /// The `device_id` of this server itself, one of `devices`.
    pub server_id: String,
    /// Devices of the family, revoked ones too.
    pub devices: Vec<DeviceInfo>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_is_major_dot_minor() {
        assert_eq!(openapi().info.version, format!("{API_MAJOR}.{API_MINOR}"));
        assert_eq!(crate::announce::API_VERSION, API_MAJOR);
    }

    #[test]
    fn spec_is_openapi_3_1_with_every_route() {
        let spec: serde_json::Value = serde_json::from_str(&openapi_json()).unwrap();
        assert!(spec["openapi"].as_str().unwrap().starts_with("3.1"));
        for path in [
            crate::sync::PATH,
            crate::pairing::PAIR_PATH,
            crate::pairing::PAIR_JOIN_PATH,
        ] {
            assert!(spec["paths"][path].is_object(), "{path} is not described");
        }
    }
}
