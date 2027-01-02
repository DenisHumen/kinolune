// SPDX-License-Identifier: MPL-2.0
//! The source model: kinds, settings, options and status.

use std::fmt;
use std::str::FromStr;

use pa_secrets::SecretString;
use serde::{Deserialize, Serialize};

use crate::Error;

/// Kind of a source (`sources.kind`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum SourceKind {
    /// A folder on this device (`file://`).
    Local,
    /// An SMB2/3 share (`smb://`), backend `pa-vfs-smb`.
    Smb,
    /// A WebDAV collection (`http(s)://`), backend `pa-vfs-webdav`.
    WebDav,
    /// A Jellyfin server (`http(s)://`, NET-014): its libraries as files
    /// through `pa_jellyfin::JellyfinFs`. The secret is the access token of
    /// the sign-in, never the password.
    Jellyfin,
    /// An Emby server (`http(s)://`, NET-015): like [`Jellyfin`](Self::Jellyfin),
    /// through the same client with `pa_jellyfin::ServerKind::Emby`.
    Emby,
    /// A folder on an SSH server (`sftp://`, NET-006), backend
    /// `pa-vfs-sftp`. The secret is a password or a private key
    /// ([`ssh_key_secret`](crate::ssh_key_secret)).
    Sftp,
    /// A folder on an FTP server (NET-006), backend `pa-vfs-ftp`: plain
    /// `ftp://`, explicit FTPS `ftpes://`, implicit FTPS `ftps://`.
    Ftp,
    /// A folder on an NFS server (`nfs://`, NET-005), backend `pa-vfs-nfs`,
    /// read-only. The user name is the user number sent to the server,
    /// `uid` or `uid:gid` (none: "nobody"); NFS has no password.
    Nfs,
    /// A Subsonic or OpenSubsonic music server (`http(s)://`, NET-016:
    /// Navidrome, Gonic, Airsonic, …): its songs as files through
    /// `pa_subsonic::SubsonicFs`. The secret is the password (the token
    /// auth needs it on every request), or an API key when there is no
    /// user name.
    Subsonic,
    /// A UPnP/DLNA media server (NET-018): the `http(s)://` address of its
    /// device description; its folders as files through
    /// `pa_dlna::DlnaFs`. No login.
    Dlna,
    /// An M3U/M3U8 playlist (NET-018): an `http(s)://` link or a
    /// `file://` file; its links as files through
    /// `pa_vfs_http::PlaylistFs`. No login.
    Playlist,
    /// A Plex Media Server (NET-012): its best connection (`http(s)://`,
    /// the others in [`PlexOptions::alt_addresses`]); its libraries as
    /// files through `pa_plex::PlexFs`. The secret is the server token of
    /// the plex.tv sign-in, never a password.
    Plex,
    /// A MEGA account or public link (NET-017): the account's Cloud Drive
    /// (`mega:/<folder>`) or a public folder or file link
    /// (`https://mega.nz/folder/<id>`, without the key) through
    /// `pa_cloud::mega::MegaDrive`. The secret is the session
    /// (`pa_cloud::mega::Session`, never the password) or the link's key.
    Mega,
    /// Google Drive (NET-017, `gdrive:/<folder>`), signed in with OAuth.
    /// The secret is the refresh token ([`CloudSecret`](crate::CloudSecret)).
    GoogleDrive,
    /// OneDrive (NET-017, `onedrive:/<folder>`), signed in with OAuth.
    OneDrive,
    /// Dropbox (NET-017, `dropbox:/<folder>`), signed in with OAuth.
    Dropbox,
    /// The user's own Kinolune server (`https://host:8487`, SRV-006): its
    /// libraries as files through `pa_remote::ServerFs`. The secret is the
    /// single-use refresh token of the sign-in (rotated on every use),
    /// never the password; [`SourceOptions::tls_pin`] is the server's
    /// certificate.
    Kinolune,
}

impl SourceKind {
    /// Value of `sources.kind`.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Local => "local",
            Self::Smb => "smb",
            Self::WebDav => "webdav",
            Self::Jellyfin => "jellyfin",
            Self::Emby => "emby",
            Self::Sftp => "sftp",
            Self::Ftp => "ftp",
            Self::Nfs => "nfs",
            Self::Subsonic => "subsonic",
            Self::Dlna => "dlna",
            Self::Playlist => "playlist",
            Self::Plex => "plex",
            Self::Mega => "mega",
            Self::GoogleDrive => "gdrive",
            Self::OneDrive => "onedrive",
            Self::Dropbox => "dropbox",
            Self::Kinolune => "kinolune",
        }
    }

    /// The cloud of a cloud storage source (NET-017).
    pub fn cloud(self) -> Option<pa_cloud::Cloud> {
        match self {
            Self::Mega => Some(pa_cloud::Cloud::Mega),
            Self::GoogleDrive => Some(pa_cloud::Cloud::GoogleDrive),
            Self::OneDrive => Some(pa_cloud::Cloud::OneDrive),
            Self::Dropbox => Some(pa_cloud::Cloud::Dropbox),
            _ => None,
        }
    }

    /// The source kind of `cloud`.
    pub fn of_cloud(cloud: pa_cloud::Cloud) -> Self {
        match cloud {
            pa_cloud::Cloud::Mega => Self::Mega,
            pa_cloud::Cloud::GoogleDrive => Self::GoogleDrive,
            pa_cloud::Cloud::OneDrive => Self::OneDrive,
            pa_cloud::Cloud::Dropbox => Self::Dropbox,
        }
    }

    /// A media server of the MediaBrowser family (Jellyfin, Emby): added
    /// by signing in, read through `pa_jellyfin::JellyfinFs`.
    pub fn is_media_server(self) -> bool {
        matches!(self, Self::Jellyfin | Self::Emby)
    }

    /// The `pa-jellyfin` server kind of a media server source.
    pub fn server_kind(self) -> Option<pa_jellyfin::ServerKind> {
        match self {
            Self::Jellyfin => Some(pa_jellyfin::ServerKind::Jellyfin),
            Self::Emby => Some(pa_jellyfin::ServerKind::Emby),
            _ => None,
        }
    }

    /// Whether the source can have a login.
    pub fn is_network(self) -> bool {
        !matches!(self, Self::Local)
    }

    /// A source without a login (local folders; NET-018: DLNA servers
    /// and playlists).
    pub fn is_open(self) -> bool {
        matches!(self, Self::Local | Self::Dlna | Self::Playlist)
    }
}

impl fmt::Display for SourceKind {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for SourceKind {
    type Err = Error;

    fn from_str(s: &str) -> Result<Self, Error> {
        match s {
            "local" => Ok(Self::Local),
            "smb" => Ok(Self::Smb),
            "webdav" => Ok(Self::WebDav),
            "jellyfin" => Ok(Self::Jellyfin),
            "emby" => Ok(Self::Emby),
            "sftp" => Ok(Self::Sftp),
            "ftp" => Ok(Self::Ftp),
            "nfs" => Ok(Self::Nfs),
            "subsonic" => Ok(Self::Subsonic),
            "dlna" => Ok(Self::Dlna),
            "playlist" => Ok(Self::Playlist),
            "plex" => Ok(Self::Plex),
            "mega" => Ok(Self::Mega),
            "gdrive" => Ok(Self::GoogleDrive),
            "onedrive" => Ok(Self::OneDrive),
            "dropbox" => Ok(Self::Dropbox),
            "kinolune" => Ok(Self::Kinolune),
            other => Err(Error::Invalid(format!("unsupported source kind {other:?}"))),
        }
    }
}

/// Whether a source syncs to the other devices of the family (SYNC-010,
/// `sources.sync_mode`). Only network sources sync: a local folder path
/// means nothing on another device.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub enum SourceSync {
    /// Stays on this device (default).
    #[default]
    Off,
    /// Settings sync; each device keeps its own password.
    Settings,
    /// Settings and the password, the password sealed end-to-end with the
    /// family key: only paired devices can open it.
    WithPassword,
}

impl SourceSync {
    /// Value of `sources.sync_mode`.
    pub fn as_i64(self) -> i64 {
        match self {
            Self::Off => 0,
            Self::Settings => 1,
            Self::WithPassword => 2,
        }
    }

    /// From `sources.sync_mode`; unknown values are `Off`.
    pub fn from_i64(v: i64) -> Self {
        match v {
            1 => Self::Settings,
            2 => Self::WithPassword,
            _ => Self::Off,
        }
    }

    /// Name in sync ops and the FFI: `off`, `settings`, `password`.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Settings => "settings",
            Self::WithPassword => "password",
        }
    }
}

impl FromStr for SourceSync {
    type Err = Error;

    fn from_str(s: &str) -> Result<Self, Error> {
        match s {
            "" | "off" => Ok(Self::Off),
            "settings" => Ok(Self::Settings),
            "password" => Ok(Self::WithPassword),
            other => Err(Error::Invalid(format!("sync mode {other:?}"))),
        }
    }
}

/// SMB dialect to negotiate.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SmbVersion {
    /// The highest the server offers (default).
    #[default]
    Any,
    /// Any SMB 2.x.
    Smb2,
    /// Any SMB 3.x (needed for encryption).
    Smb3,
}

/// SMB3 encryption policy.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SmbEncryption {
    /// Encrypt when the server or share requires it (default).
    #[default]
    Auto,
    /// Always encrypt; fail if the server cannot.
    Required,
    /// Never encrypt.
    Off,
}

/// Backend options of a source (`sources.options_json`). Unknown fields are
/// ignored on read, so newer builds can add options. Never holds secrets.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct SourceOptions {
    /// SMB: NTLM domain (workgroup) of the user.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub smb_domain: Option<String>,
    /// SMB: dialect.
    pub smb_version: SmbVersion,
    /// SMB: require message signing.
    pub smb_signing_required: bool,
    /// SMB: encryption policy.
    pub smb_encryption: SmbEncryption,
    /// WebDAV and FTPS: accept exactly this certificate
    /// (`sha256:<64 hex>`), for a NAS with a self-signed certificate.
    /// `None`: the system CAs.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tls_pin: Option<String>,
    /// SFTP: the server's host key (`ssh-ed25519 SHA256:<base64>`), stored
    /// on the first connect (trust on first use, NET-006) and required
    /// from then on. `None`: the next connect stores the key it sees.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ssh_host_key: Option<String>,
    /// Request timeout in seconds; `None`: the backend default.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timeout_secs: Option<u32>,
    /// Read-ahead buffer in bytes; `None`: the backend default.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub read_ahead_bytes: Option<u64>,
    /// Jellyfin and Emby: the signed-in user and this device (NET-014,
    /// NET-015).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub jellyfin: Option<JellyfinOptions>,
    /// Plex: the server, the user and this app (NET-012).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub plex: Option<PlexOptions>,
    /// The stable name of a server found on the LAN (BUG-004): the mDNS
    /// host (`nas.local`) or the NetBIOS / WS-Discovery computer name
    /// (`NAS`) of an SMB, WebDAV, SFTP or FTP server, the UDN (`uuid:…`)
    /// of a DLNA server. The address keeps the IP that answered (fast,
    /// and `.local` does not resolve everywhere); when that IP stops
    /// answering, the source is looked for by this name and its address
    /// updated (see [`LanResolver`](crate::LanResolver)). Jellyfin, Emby
    /// and Plex use their server id instead, a Kinolune server its pinned
    /// certificate. `None`: not known (yet).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub lan_name: Option<String>,
    /// Cloud storages (NET-017): the user's own OAuth client.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cloud: Option<CloudOptions>,
    /// A WebDAV source that is a Nextcloud (NET-025), added with the
    /// browser sign-in: rescans by ETag, chunked uploads. Builds without
    /// it read the source as plain WebDAV.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub nextcloud: Option<NextcloudOptions>,
    /// The own Kinolune server from outside the home (SRV-013): the
    /// user's switch and relay choice, and what the server said about it
    /// at home. `None`: off.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub remote: Option<crate::remote::RemoteOptions>,
}

/// Settings of a Nextcloud source (NET-025); no secrets (the app password
/// is the source's password in the secret store).
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct NextcloudOptions {
    /// Where Nextcloud lives (`https://cloud.example`), for previews and
    /// the sharing API.
    pub server: String,
    /// The user id (may differ from the login name).
    pub user_id: String,
    /// Server version when added (`31.0.4`).
    pub version: String,
    /// Upload big files with chunked upload v2 (Nextcloud 26+).
    pub chunked: bool,
}

/// Settings of a cloud storage source (NET-017); no secrets.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct CloudOptions {
    /// The user's own OAuth client id (advanced settings); empty: the
    /// client id of this build. Its secret, if the provider wants one, is
    /// kept with the refresh token.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub client_id: String,
}

/// Settings of a Plex source; no secrets (the server token is in the
/// secret store).
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct PlexOptions {
    /// Machine identifier of the server.
    pub server_id: String,
    /// `X-Plex-Client-Identifier` the token belongs to.
    pub client_id: String,
    /// Device name shown in the account's device list.
    pub device_name: String,
    /// The Plex Home user (or the account) whose libraries are shown.
    pub user: String,
    /// The server's other connections, best first (local, remote, relay),
    /// tried when the main one cannot be reached.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub alt_addresses: Vec<String>,
    /// Only these libraries (section keys); empty: all.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub libraries: Vec<String>,
}

/// Settings of a Jellyfin or Emby source; no secrets (the token is in the secret
/// store).
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct JellyfinOptions {
    /// Signed-in user id.
    pub user_id: String,
    /// Server id (the same on every address of the server).
    pub server_id: String,
    /// Device id the token belongs to.
    pub device_id: String,
    /// Device name shown in the server dashboard.
    pub device_name: String,
    /// Other addresses of the server (LAN, public), tried when the main
    /// one cannot be reached.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub alt_addresses: Vec<String>,
    /// Only these libraries (ids); empty: all of the user's.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub libraries: Vec<String>,
}

/// A new source for [`SourceManager::create`](crate::SourceManager::create).
///
/// `Debug` does not print the password.
#[derive(Debug, Clone)]
pub struct NewSource {
    /// Backend kind.
    pub kind: SourceKind,
    /// Display name.
    pub name: String,
    /// Path or URI without credentials (see the module `address`).
    pub address: String,
    /// User name of a network source; `None` for anonymous or guest access.
    pub username: Option<String>,
    /// Password; stored in the secret store, never in the database.
    pub password: Option<SecretString>,
    /// Backend options.
    pub options: SourceOptions,
    /// Whether files of the source go to the library (default `true`).
    pub scan_into_library: bool,
    /// Whether the source is rescanned automatically (default `true`).
    pub auto_scan: bool,
    /// Whether the source is used at all (default `true`).
    pub enabled: bool,
    /// Sync to the other devices (default off).
    pub sync: SourceSync,
}

impl NewSource {
    /// An anonymous source with default options, scanned into the library
    /// automatically.
    pub fn new(kind: SourceKind, name: impl Into<String>, address: impl Into<String>) -> Self {
        Self {
            kind,
            name: name.into(),
            address: address.into(),
            username: None,
            password: None,
            options: SourceOptions::default(),
            scan_into_library: true,
            auto_scan: true,
            enabled: true,
            sync: SourceSync::Off,
        }
    }

    /// Sets the sync mode.
    #[must_use]
    pub fn with_sync(mut self, sync: SourceSync) -> Self {
        self.sync = sync;
        self
    }

    /// Sets the user name and password.
    #[must_use]
    pub fn with_login(mut self, username: impl Into<String>, password: SecretString) -> Self {
        self.username = Some(username.into());
        self.password = Some(password);
        self
    }

    /// Sets the backend options.
    #[must_use]
    pub fn with_options(mut self, options: SourceOptions) -> Self {
        self.options = options;
        self
    }
}

/// What to do with the stored password in an update.
#[derive(Debug, Clone, Default)]
pub enum PasswordChange {
    /// Leave it as is (default).
    #[default]
    Keep,
    /// Replace it.
    Set(SecretString),
    /// Delete it (anonymous access).
    Clear,
}

/// Changes for [`SourceManager::update`](crate::SourceManager::update);
/// `None` fields are left as they are. The kind cannot change.
#[derive(Debug, Clone, Default)]
pub struct SourceUpdate {
    /// New display name.
    pub name: Option<String>,
    /// New address (same kind).
    pub address: Option<String>,
    /// New user name; `Some(None)` removes it.
    pub username: Option<Option<String>>,
    /// Password change.
    pub password: PasswordChange,
    /// New backend options (replace the old ones).
    pub options: Option<SourceOptions>,
    /// New "scan into library" toggle.
    pub scan_into_library: Option<bool>,
    /// New auto-scan toggle.
    pub auto_scan: Option<bool>,
    /// New enabled toggle.
    pub enabled: Option<bool>,
    /// New sync mode.
    pub sync: Option<SourceSync>,
}

/// Result of the last speed test.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SpeedSample {
    /// Sequential read throughput; `None` if the source had no file to read.
    pub bytes_per_sec: Option<u64>,
    /// Round trip of one metadata request.
    pub latency_ms: u64,
    /// When it was measured, Unix ms.
    pub measured_at_ms: i64,
}

/// Device-local state of a source.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SourceStatus {
    /// Result of the last check; `None` if never checked.
    pub online: Option<bool>,
    /// When it was last checked, Unix ms.
    pub checked_at_ms: Option<i64>,
    /// Start of the last scan.
    pub last_scan_started_at_ms: Option<i64>,
    /// End of the last scan; `None` while a scan runs or if none finished.
    pub last_scan_finished_at_ms: Option<i64>,
    /// Last connection or scan error, secrets masked.
    pub last_error: Option<String>,
    /// When the last error happened.
    pub last_error_at_ms: Option<i64>,
    /// Last speed test.
    pub speed: Option<SpeedSample>,
}

impl SourceStatus {
    /// Whether a scan was started and has not finished.
    pub fn is_scanning(&self) -> bool {
        match (self.last_scan_started_at_ms, self.last_scan_finished_at_ms) {
            (Some(start), Some(end)) => start > end,
            (Some(_), None) => true,
            _ => false,
        }
    }
}

/// A stored source.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Source {
    /// `sources.id`.
    pub id: i64,
    /// Backend kind.
    pub kind: SourceKind,
    /// Display name.
    pub name: String,
    /// Normalized root URI, without credentials.
    pub uri: String,
    /// User name of a network source.
    pub username: Option<String>,
    /// Whether a password is stored in the secret store.
    pub has_password: bool,
    /// Backend options.
    pub options: SourceOptions,
    /// Whether files of the source go to the library.
    pub scan_into_library: bool,
    /// Whether the source is rescanned automatically.
    pub auto_scan: bool,
    /// Whether the source is used at all.
    pub enabled: bool,
    /// Whether and how it syncs to the other devices.
    pub sync: SourceSync,
    /// Display order.
    pub position: i64,
    /// Creation time, Unix ms.
    pub created_at_ms: i64,
    /// Last settings change, Unix ms.
    pub updated_at_ms: Option<i64>,
    /// Device-local status.
    pub status: SourceStatus,
}

impl Source {
    /// Whether an automatic scan should include this source.
    pub fn wants_auto_scan(&self) -> bool {
        self.enabled && self.scan_into_library && self.auto_scan
    }
}
