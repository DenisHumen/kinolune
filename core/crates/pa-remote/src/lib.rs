// SPDX-License-Identifier: MPL-2.0
//! Client of the user's own Kinolune server (mode B, SRV-006, ADR-0185).
//!
//! The server (`alpha-media`) runs at home; the app talks to it over HTTPS
//! with the server's self-signed certificate pinned (SRV-004:
//! [`Trust::Pinned`], the fingerprint from mDNS TXT `fp` or from
//! [`probe`] shown to the user once), signs in with a name and password
//! (SRV-003) and keeps only the single-use refresh token, which rotates on
//! every exchange ([`TokenSink`] stores the new one).
//!
//! - [`Client`] — the Media API (`docs/api/openapi.json`, tag `media`):
//!   libraries, movies and shows with paging and sorting, details with the
//!   episodes of a show, images with a width hint, search, the files and
//!   sidecars of a library and their bytes by range, playback progress and
//!   the media profile of the signed-in user.
//! - [`ServerFs`] — the server's libraries as a read-only `pa-vfs` tree:
//!   the server becomes a source like an SMB share or a Jellyfin server, so
//!   the app scans, recognizes and plays it with the same code and shows it
//!   with the same UI as its own sources (mode A).
//!
//! - [`jobs`] — server jobs (create a library scan, list, pause, resume,
//!   cancel, retry) and the live event stream ([`Client::events`]):
//!   job and scan progress, library changes, what devices play, new
//!   servers on the LAN (SRV-011).
//!
//! - [`ServerFs`] also deletes media at the server for its owner
//!   (SRV-030, [`pa_vfs::MediaDeleter`], [`keep_owner`]).
//!
//! - [`ServerFs`] also takes films from the app (SRV-037,
//!   [`pa_vfs::MediaReceiver`]).
//!
//! - [`admin`] — setting the server up from the app (SRV-021): the owner
//!   ([`Client::setup`]), folders inside the server's roots, libraries and
//!   rescans.
//!
//! - [`family`] — several equal servers as one library (SRV-022): a
//!   client per server, catalogs united with [`union::unite`], a server
//!   that does not answer is left out silently.
//!
//! - [`access`] — `RemoteAccess` (SUB-006): how the app reaches the
//!   server at home and outside — LAN, a direct address, a tunnel through
//!   a relay (SRV-013) and our relay for Kinolune+ (SUB-011).
//!
//! Every call blocks on the network (ADR-0013); call it from worker
//! threads.

pub mod access;
pub mod admin;
pub mod away;
mod client;
mod deletion;
pub mod family;
mod fill;
pub mod fs;
pub mod jobs;
mod line;
pub mod live;
pub mod model;
mod pages;
pub mod union;
mod upload;

pub use access::{Access, AccessError, RemoteAccess, Route, Target, Transport};
pub use client::{
    Client, Config, MAX_IMAGE, Probe, TokenSink, Trust, normalize_address, probe, probe_unchecked,
};
pub use deletion::{TrashItem, TrashedFilm, keep_owner};
pub use family::{Family, FamilyCatalog};
pub use fs::ServerFs;
pub use jobs::{Event, EventStream, Job, JobAction};
pub use pa_discovery::Fingerprint;

use pa_vfs::{ErrorKind, VfsError};

/// Major version of the server API this client speaks (`/api/v1`).
pub const API_MAJOR: u32 = 1;
/// Default port of the server (ADR-0118).
pub const DEFAULT_PORT: u16 = 8487;
/// `service` of the server's `/health`.
pub const SERVICE: &str = "alpha-media";

/// Error of a call.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[non_exhaustive]
pub enum Error {
    /// The address cannot be used.
    #[error("address: {0}")]
    Address(String),
    /// No connection, a timeout, a broken response.
    #[error("network: {0}")]
    Network(String),
    /// The certificate is not the pinned one.
    #[error("untrusted certificate: {0}")]
    Untrusted(String),
    /// Not a Kinolune server, or an API version too far from ours.
    #[error("incompatible server: {0}")]
    Incompatible(String),
    /// Wrong credentials, or the session ended: sign in again.
    #[error("sign-in needed: {0}")]
    Unauthorized(String),
    /// Signed in without the right.
    #[error("forbidden: {0}")]
    Forbidden(String),
    /// No such item, file or record.
    #[error("not found: {0}")]
    NotFound(String),
    /// Too many failed attempts: try later.
    #[error("locked: {0}")]
    Locked(String),
    /// Another HTTP status.
    #[error("HTTP {0}: {1}")]
    Status(u16, String),
    /// The response is not what the API describes.
    #[error("unexpected response: {0}")]
    Decode(String),
}

/// The `pa-vfs` error of a call, so the source manager and the scanner
/// treat it like the errors of other sources.
#[must_use]
pub fn vfs_error(e: &Error) -> VfsError {
    let kind = match e {
        Error::Address(_) => ErrorKind::InvalidPath,
        Error::Network(m) if m.contains("in time") => ErrorKind::TimedOut,
        Error::Network(_) | Error::Locked(_) => ErrorKind::Unavailable,
        Error::Untrusted(_) | Error::Forbidden(_) => ErrorKind::PermissionDenied,
        Error::Incompatible(_) => ErrorKind::Unsupported,
        Error::Unauthorized(_) => ErrorKind::AuthenticationFailed,
        Error::NotFound(_) => ErrorKind::NotFound,
        Error::Status(507, _) => ErrorKind::StorageFull,
        Error::Status(..) | Error::Decode(_) => ErrorKind::Other,
    };
    VfsError::new(kind, e.to_string())
}

/// Result of a call.
pub type Result<T, E = Error> = std::result::Result<T, E>;
