// SPDX-License-Identifier: MPL-2.0
//! Setting up and running the own server from the app (SRV-021): the
//! folders of the server inside its allowed roots, its libraries (create,
//! rename, remove, rescan) and their state. Every call needs the owner (an
//! administrator signed in with a password, [`Client::setup`] or
//! [`Client::login`]); the server answers 403 otherwise.
//!
//! The server never lists anything outside its roots (`..` and links that
//! lead out are refused, SRV-005); the app only shows what it gets.

use reqwest::StatusCode;
use reqwest::header::CONTENT_TYPE;
use serde::{Deserialize, Serialize};

use crate::client::{encode, read_json, status_error};
use crate::{Client, Error, Result};

/// What a library holds (`content` of the server).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Content {
    /// Movies, shows, anime: recognized and matched with providers.
    #[default]
    Video,
    /// Music: tags are read.
    Music,
    /// Own videos: never recognized, never sent to a provider.
    Personal,
    /// A kind of a newer server.
    #[serde(other)]
    Other,
}

/// A folder on the server.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Folder {
    pub name: String,
    /// Absolute path on the server.
    pub path: String,
    /// The server has no rights to read it (SRV-028).
    #[serde(default)]
    pub closed: bool,
    /// The command for the server's computer that opens it.
    #[serde(default)]
    pub open_command: Option<String>,
    /// No command helps: its disk has to be mounted so that others may read
    /// it (FAT, a network folder).
    #[serde(default)]
    pub closed_disk: bool,
}

/// The folders inside a folder of the server.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct FolderListing {
    /// The folder (canonical).
    pub path: String,
    /// Its parent while still inside a root.
    #[serde(default)]
    pub parent: Option<String>,
    /// Folders in it, by name.
    #[serde(default)]
    pub folders: Vec<Folder>,
    /// More than the listing holds.
    #[serde(default)]
    pub truncated: bool,
}

/// Where picking a folder starts.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct FolderRoots {
    /// The home folder, disks and usual places, and `/`.
    pub roots: Vec<Folder>,
    /// The server sees only the folders named when it was installed; `None`
    /// from a server before SRV-028, which does not say.
    #[serde(default)]
    pub limited: Option<bool>,
    /// The command that installed the server, for its options.
    #[serde(default)]
    pub install_command: Option<String>,
}

/// A library as the owner sees it.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct LibraryInfo {
    pub id: i64,
    pub name: String,
    /// Folder on the server.
    #[serde(default)]
    pub path: Option<String>,
    #[serde(default)]
    pub content: Content,
    /// `api` (can be changed here) or `config` (the server's config file:
    /// read-only).
    #[serde(default)]
    pub managed: String,
    /// Media files in it.
    #[serde(default)]
    pub files: u64,
    /// When its last scan ended (ms since the epoch).
    #[serde(default)]
    pub last_scan_finished_ms: Option<i64>,
    #[serde(default)]
    pub last_error: Option<String>,
    /// Folders in it that the server has no rights to read (SRV-028).
    #[serde(default)]
    pub closed_folders: u64,
    /// The first of them, or a folder on the way to the library.
    #[serde(default)]
    pub closed_folder: Option<String>,
    /// The command for the server's computer that opens it.
    #[serde(default)]
    pub open_command: Option<String>,
    /// No command helps: its disk has to be mounted so that others may read
    /// it (FAT, a network folder).
    #[serde(default)]
    pub closed_disk: bool,
}

impl LibraryInfo {
    /// Created from an app: can be renamed and removed there.
    pub fn editable(&self) -> bool {
        self.managed != "config"
    }
}

/// A running scan (`scan` of the status).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct ScanState {
    #[serde(default)]
    pub library_id: Option<i64>,
    /// `connecting`, `listing`, `analyzing`, `recognizing`, `finishing`.
    #[serde(default)]
    pub stage: String,
    #[serde(default)]
    pub files_found: u64,
    #[serde(default)]
    pub processed: u64,
    #[serde(default)]
    pub total: Option<u64>,
}

/// The libraries and what the server does with them now.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct LibrariesStatus {
    pub libraries: Vec<LibraryInfo>,
    #[serde(default)]
    pub scan: Option<ScanState>,
    #[serde(default)]
    pub queued_scans: u64,
    /// Metadata from providers is on.
    #[serde(default)]
    pub metadata_enabled: bool,
    /// The server could not give up the right to change files (SRV-028).
    #[serde(default)]
    pub may_change_files: bool,
}

/// Memory of the server's computer, bytes (UI-086).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
pub struct MachineMemory {
    pub total: u64,
    pub available: u64,
}

/// A disk with libraries on it, bytes.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct MachineDisk {
    pub path: String,
    pub total: u64,
    pub available: u64,
    #[serde(default)]
    pub libraries: Vec<i64>,
}

/// Something Kinolune OS wants its owner to know (DIST-073).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct SystemNotice {
    /// The same problem keeps its id.
    pub id: String,
    /// `info`, `warning` or `critical`.
    pub level: String,
    /// When it happened or got worse.
    pub at_ms: i64,
    texts: std::collections::BTreeMap<String, NoticeWords>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
struct NoticeWords {
    title: String,
    #[serde(default)]
    body: String,
}

impl SystemNotice {
    /// The title and the text in `language` (`uk`, `uk-UA`), else in English.
    pub fn words(&self, language: &str) -> (&str, &str) {
        let short = language.split(['-', '_']).next().unwrap_or_default();
        self.texts
            .get(short)
            .or_else(|| self.texts.get("en"))
            .map_or(("", ""), |w| (w.title.as_str(), w.body.as_str()))
    }
}

/// The computer under the server, for its owner.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Machine {
    /// Name of the server.
    #[serde(default)]
    pub name: String,
    pub version: String,
    /// `kinolune_os`, `container` or `service`.
    pub kind: String,
    #[serde(default)]
    pub system: Option<String>,
    #[serde(default)]
    pub memory: Option<MachineMemory>,
    #[serde(default)]
    pub processors: u32,
    #[serde(default)]
    pub uptime_secs: Option<u64>,
    /// Devices that watch or listen now; `None` before API 1.26.
    #[serde(default)]
    pub watching: Option<u32>,
    #[serde(default)]
    pub disks: Vec<MachineDisk>,
}

/// A library to create.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct NewLibrary {
    pub name: String,
    /// Absolute folder on the server, inside a root.
    pub path: String,
    pub content: Content,
}

impl Client {
    /// Where picking a folder starts.
    pub fn folder_roots(&self) -> Result<FolderRoots> {
        self.get_json("/api/v1/folders/roots")
    }

    /// The folders inside `path` (absolute, inside a root).
    ///
    /// # Errors
    ///
    /// [`Error::Forbidden`] for a path outside the roots,
    /// [`Error::NotFound`] for a folder that does not exist.
    pub fn folders(&self, path: &str) -> Result<FolderListing> {
        self.get_json(&format!("/api/v1/folders?path={}", encode(path)))
    }

    /// The libraries with the state of scans.
    pub fn libraries_status(&self) -> Result<LibrariesStatus> {
        self.get_json("/api/v1/libraries/status")
    }

    /// Creates a library; the server scans it at once.
    pub fn create_library(&self, library: &NewLibrary) -> Result<LibraryInfo> {
        let url = self.url("/api/v1/libraries");
        let body = serde_json::to_string(library).map_err(|e| Error::Decode(e.to_string()))?;
        read_json(self.send(&|h| {
            h.post(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// Renames library `id` or changes what it holds.
    pub fn update_library(
        &self,
        id: i64,
        name: Option<&str>,
        content: Option<Content>,
    ) -> Result<LibraryInfo> {
        let url = self.url(&format!("/api/v1/libraries/{id}"));
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            body.insert("name".into(), name.into());
        }
        if let Some(content) = content {
            body.insert(
                "content".into(),
                serde_json::to_value(content).map_err(|e| Error::Decode(e.to_string()))?,
            );
        }
        let body = serde_json::Value::Object(body).to_string();
        read_json(self.send(&|h| {
            h.patch(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// Removes library `id` from the server (its files stay on disk).
    pub fn delete_library(&self, id: i64) -> Result<()> {
        let url = self.url(&format!("/api/v1/libraries/{id}"));
        let response = self.send(&|h| h.delete(&url))?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(status_error(response))
        }
    }

    /// Scans library `id` again (`None`: every library).
    pub fn rescan(&self, id: Option<i64>) -> Result<()> {
        let url = match id {
            Some(id) => self.url(&format!("/api/v1/libraries/{id}/scan")),
            None => self.url("/api/v1/libraries/scan"),
        };
        let response = self.send(&|h| h.post(&url))?;
        match response.status() {
            s if s.is_success() || s == StatusCode::ACCEPTED => Ok(()),
            _ => Err(status_error(response)),
        }
    }
}

/// Where the family of a server comes from (`managed`, SRV-025).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum FamilyManaged {
    /// In no family.
    #[default]
    None,
    /// Set from an app: can be changed here.
    Api,
    /// The server's config file: read-only here.
    Config,
    /// A kind of a newer server.
    #[serde(other)]
    Other,
}

/// Another member as a server sees it.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct FamilyMember {
    /// Its server id; `None` for a peer address not reached yet.
    #[serde(default)]
    pub server_id: Option<String>,
    /// `host:port` the server links to, if it does.
    #[serde(default)]
    pub address: Option<String>,
    /// Linked right now.
    #[serde(default)]
    pub connected: bool,
    #[serde(default)]
    pub last_seen_ms: Option<i64>,
    #[serde(default)]
    pub name: Option<String>,
    /// Silent for so long that the others do not wait for it any more.
    #[serde(default)]
    pub silent_since_ms: Option<i64>,
    /// Changes the server holds that this member does not have yet; `None`
    /// from a server before API 1.17.
    #[serde(default)]
    pub lag_ops: Option<u64>,
    /// Its clock minus the time of the family.
    #[serde(default)]
    pub clock_offset_ms: Option<i64>,
    #[serde(default)]
    pub clock_diverged: bool,
    #[serde(default)]
    pub needs_update: Option<NeedsUpdate>,
}

/// Which of two servers is too old for the other.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum NeedsUpdate {
    /// The server that was asked.
    This,
    /// The member.
    Member,
    /// A value of a newer server.
    #[serde(other)]
    Other,
}

/// The server family of a server (`GET /api/v1/family`).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct FamilyStatus {
    pub server_id: String,
    /// Public id of the family; `None` outside a family.
    #[serde(default)]
    pub family_id: Option<String>,
    #[serde(default)]
    pub managed: FamilyManaged,
    #[serde(default)]
    pub peers: Vec<String>,
    #[serde(default)]
    pub members: Vec<FamilyMember>,
}

#[derive(Deserialize)]
struct FamilyKeyBody {
    key: String,
}

/// A new family key: 32 random bytes as 64 hex characters.
///
/// # Panics
///
/// When the system has no random source.
#[must_use]
pub fn new_family_key() -> String {
    use std::fmt::Write as _;
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).expect("system random source");
    bytes.iter().fold(String::with_capacity(64), |mut s, b| {
        let _ = write!(s, "{b:02x}");
        s
    })
}

impl Client {
    /// Opens an invitation to the family of devices this server syncs
    /// (SYNC-023) and returns its one-time code. For the owner.
    pub fn device_invite(&self) -> Result<String> {
        #[derive(serde::Deserialize)]
        struct Invite {
            code: String,
        }
        // The code lets a device into the family and to its key.
        if !self.address().starts_with("https://") && !self.is_this_device() {
            return Err(Error::Forbidden(
                "the code of the family travels only over HTTPS".into(),
            ));
        }
        let url = self.url("/api/v1/pair/invite?kind=qr");
        Ok(read_json::<Invite>(self.send(&|h| h.post(&url))?)?.code)
    }

    /// A server on this very device: nothing leaves it.
    fn is_this_device(&self) -> bool {
        let rest = self.address().split_once("://").map_or("", |(_, r)| r);
        let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
        let host = authority.rsplit_once(':').map_or(authority, |(h, _)| h);
        let host = host.trim_start_matches('[').trim_end_matches(']');
        host.eq_ignore_ascii_case("localhost")
            || host
                .parse::<std::net::IpAddr>()
                .is_ok_and(|ip| ip.is_loopback())
    }

    /// The family key never travels over plain HTTP.
    fn family_channel(&self) -> Result<()> {
        if self.address().starts_with("https://") {
            Ok(())
        } else {
            Err(Error::Forbidden(
                "the family key travels only over HTTPS".into(),
            ))
        }
    }

    /// The server family of this server (SRV-025).
    pub fn family_status(&self) -> Result<FamilyStatus> {
        self.get_json("/api/v1/family")
    }

    /// Puts this server into the family of `key`, linking to `peers`
    /// (`host:port`); replaces the family it was in. Only over HTTPS.
    ///
    /// # Errors
    ///
    /// [`Error::Forbidden`] over plain HTTP or for a non-owner,
    /// `Status(409)` when the family is in the server's config file.
    pub fn join_family(&self, key: &str, peers: &[String]) -> Result<FamilyStatus> {
        self.family_channel()?;
        let url = self.url("/api/v1/family");
        let body = serde_json::json!({ "key": key, "peers": peers }).to_string();
        read_json(self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// The family key of this server, to give it to another one; `None`
    /// outside a family. Only over HTTPS.
    pub fn family_key(&self) -> Result<Option<String>> {
        self.family_channel()?;
        let url = self.url("/api/v1/family/key");
        let response = self.send(&|h| h.get(&url))?;
        if response.status() == StatusCode::NOT_FOUND {
            return Ok(None);
        }
        Ok(Some(read_json::<FamilyKeyBody>(response)?.key))
    }

    /// Takes a server that is gone for good off the member list, so that
    /// the others stop waiting for it.
    ///
    /// # Errors
    ///
    /// `Status(409)` while it is connected, [`Error::NotFound`] when it is
    /// not on the list.
    pub fn remove_family_member(&self, server_id: &str) -> Result<()> {
        let url = self.url(&format!("/api/v1/family/members/{}", encode(server_id)));
        let response = self.send(&|h| h.delete(&url))?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(status_error(response))
        }
    }

    /// Takes this server out of its family.
    pub fn leave_family(&self) -> Result<()> {
        let url = self.url("/api/v1/family");
        let response = self.send(&|h| h.delete(&url))?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(status_error(response))
        }
    }
}

/// The last AniDB run of a server (SRV-024).
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct AnidbRun {
    /// Files that qualified (an ed2k hash, anime or unmatched).
    #[serde(default)]
    pub files: u64,
    /// Files asked (one packet each).
    #[serde(default)]
    pub asked: u64,
    /// Matches the hash confirmed.
    #[serde(default)]
    pub confirmed: u64,
    /// Files the hash moved to another work.
    #[serde(default)]
    pub corrected: u64,
    /// Files AniDB does not know.
    #[serde(default)]
    pub unknown: u64,
    /// AniDB paused the server until then (Unix seconds).
    #[serde(default)]
    pub paused_until: Option<u64>,
    /// Why the run stopped early (a refused login, …).
    #[serde(default)]
    pub error: Option<String>,
    /// When the run ended (Unix ms).
    #[serde(default)]
    pub finished_at_ms: i64,
}

/// The AniDB account of a server (`GET /api/v1/anidb`, SRV-024). The
/// password never comes back.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct AnidbStatus {
    /// An account is set: the server asks AniDB by hash.
    #[serde(default)]
    pub enabled: bool,
    #[serde(default)]
    pub username: Option<String>,
    /// The last run since the server started.
    #[serde(default)]
    pub last_run: Option<AnidbRun>,
    /// Files AniDB moved to another work that nobody has seen yet.
    #[serde(default)]
    pub unseen_notices: u64,
}

/// A pending Twitch sign-in of a server: the code to type (SRV-016).
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct TwitchLogin {
    pub user_code: String,
    /// The activation page, the code included.
    pub verification_uri: String,
    /// When the code stops working (Unix ms).
    pub expires_at_ms: i64,
}

/// Twitch on a server (`GET /api/v1/twitch`, SRV-016).
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct TwitchStatus {
    pub available: bool,
    /// `not_in_this_build`, `no_client_id` or `disabled`.
    pub unavailable_reason: Option<String>,
    pub signed_in: bool,
    pub login: Option<String>,
    pub pending_login: Option<TwitchLogin>,
    /// The last sign-in failed: `access_denied`, `expired`, …
    pub login_error: Option<String>,
    pub recording_allowed: bool,
    pub recording_blocked: Option<String>,
    pub watched_channels: u32,
    /// Recordings started since the server started.
    pub recordings_started: u32,
}

/// A channel a server records (`GET /api/v1/twitch/rules`, SRV-016).
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct TwitchRule {
    pub user_id: String,
    pub login: Option<String>,
    pub display_name: Option<String>,
    pub quality: String,
    pub with_chat: bool,
    pub retention_days: Option<u32>,
    pub keep_last_n: Option<u32>,
    pub categories: Option<Vec<String>>,
    pub enabled: bool,
}

/// How a server records a channel; what is `None` is the server's default.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct TwitchRuleSettings {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub quality: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub with_chat: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub retention_days: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub keep_last_n: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub categories: Option<Vec<String>>,
}

/// Updates of the operating system of a server on Kinolune OS
/// (`GET /api/v1/system/update`, DIST-035).
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct OsUpdate {
    /// `up-to-date`, `available`, `downloaded`, `staged`, `rollback-queued`
    /// or `unknown`.
    pub state: String,
    pub version: Option<String>,
    pub available_version: Option<String>,
    /// The version «go back» returns to.
    pub previous_version: Option<String>,
    /// `check`, `download`, `apply`, `rollback` or `switch` while it runs.
    pub operation: Option<String>,
    pub error: Option<String>,
    /// It will be installed in the next maintenance window.
    pub install_later: bool,
    /// RFC 3339.
    pub next_window: Option<String>,
    /// RFC 3339.
    pub last_check: Option<String>,
    /// `stable` or `beta`.
    pub channel: String,
    /// `off`, `download` or `install`.
    pub auto: String,
    /// `HH:MM-HH:MM` by the server's clock.
    pub window: String,
    /// Devices playing something of this server now.
    pub watching: u32,
    /// Data is being copied between the disks, a restart may make it begin
    /// again; `false` before API 1.28.
    #[serde(default)]
    pub disks_busy: bool,
}

/// What [`Client::os_update_do`] asks for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OsUpdateAction {
    Check,
    Download,
    /// Installs the update and restarts the machine now.
    Install,
    /// Installs it in the next maintenance window.
    InstallLater,
    /// Not in the window after all.
    Cancel,
    /// Goes back to the previous version and restarts now.
    Rollback,
}

impl OsUpdateAction {
    fn as_str(self) -> &'static str {
        match self {
            Self::Check => "check",
            Self::Download => "download",
            Self::Install => "install",
            Self::InstallLater => "install_later",
            Self::Cancel => "cancel",
            Self::Rollback => "rollback",
        }
    }
}

/// The nightly update of the server itself (SRV-035).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct NightUpdate {
    /// Its timer is set up on that computer.
    pub installed: bool,
    pub enabled: bool,
    /// `on`, `current`, `updated`, `failed`, `busy`, `unverified`,
    /// `unreachable` or something newer.
    #[serde(default)]
    pub result: String,
    /// The version it was about; empty when there was none.
    #[serde(default)]
    pub to: String,
    #[serde(default)]
    pub at_ms: i64,
}

/// `true` for `http(s)://` addresses of this machine.
fn loopback(address: &str) -> bool {
    let rest = address.split_once("://").map_or(address, |(_, r)| r);
    let host = rest.split('/').next().unwrap_or("");
    let host = if let Some(v6) = host.strip_prefix('[') {
        v6.split(']').next().unwrap_or("")
    } else {
        host.rsplit_once(':').map_or(host, |(h, _)| h)
    };
    host.eq_ignore_ascii_case("localhost")
        || host
            .parse::<std::net::IpAddr>()
            .is_ok_and(|ip| ip.is_loopback())
}

impl Client {
    /// Updates of the operating system (DIST-035, API 1.16); `None` for a
    /// server that does not run on Kinolune OS or does not know them yet.
    pub fn os_update(&self) -> Result<Option<OsUpdate>> {
        match self.get_json("/api/v1/system/update") {
            Ok(s) => Ok(Some(s)),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Starts `action`; the answer is the state right after.
    pub fn os_update_do(&self, action: OsUpdateAction) -> Result<OsUpdate> {
        let url = self.url("/api/v1/system/update");
        let body = serde_json::json!({ "action": action.as_str() }).to_string();
        read_json(self.send(&|h| {
            h.post(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// Changes what is given; `None` stays as it is.
    pub fn set_os_update(
        &self,
        channel: Option<&str>,
        auto: Option<&str>,
        window: Option<&str>,
    ) -> Result<OsUpdate> {
        let mut body = serde_json::Map::new();
        for (key, value) in [("channel", channel), ("auto", auto), ("window", window)] {
            if let Some(value) = value {
                body.insert(key.to_owned(), value.into());
            }
        }
        let body = serde_json::Value::Object(body).to_string();
        let url = self.url("/api/v1/system/update");
        read_json(self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// The computer under the server (UI-086, API 1.23); `None` for an older
    /// server.
    pub fn machine(&self) -> Result<Option<Machine>> {
        match self.get_json("/api/v1/system/machine") {
            Ok(m) => Ok(Some(m)),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// What the last night brought (SRV-035, API 1.30); `None` for an older
    /// server.
    pub fn night_update(&self) -> Result<Option<NightUpdate>> {
        match self.get_json("/api/v1/system/night-update") {
            Ok(n) => Ok(Some(n)),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Turns the nightly update on or off; the state after.
    pub fn set_night_update(&self, enabled: bool) -> Result<NightUpdate> {
        let url = self.url("/api/v1/system/night-update");
        let body = serde_json::json!({ "enabled": enabled }).to_string();
        read_json(self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// What the server is called (API 1.31), for anybody who signed in;
    /// `None` for a server that does not say it yet.
    pub fn server_name(&self) -> Result<Option<String>> {
        #[derive(Deserialize)]
        struct Named {
            name: String,
        }
        match self.get_json::<Named>("/api/v1/system/name") {
            Ok(n) => Ok(Some(n.name).filter(|n| !n.trim().is_empty())),
            Err(Error::NotFound(_) | Error::Status(405, _)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Renames the server (UI-086); an empty name goes back to the one given
    /// when it was installed. The name now.
    pub fn rename_server(&self, name: &str) -> Result<String> {
        #[derive(Deserialize)]
        struct Named {
            name: String,
        }
        let url = self.url("/api/v1/system/name");
        let body = serde_json::json!({ "name": name }).to_string();
        let named: Named = read_json(self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)?;
        Ok(named.name)
    }

    /// The AniDB account of this server (SRV-024, API 1.9); `None` for a
    /// server that does not know AniDB yet.
    pub fn anidb_status(&self) -> Result<Option<AnidbStatus>> {
        match self.get_json("/api/v1/anidb") {
            Ok(s) => Ok(Some(s)),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Sets the AniDB account of this server; it starts asking AniDB at
    /// once. The password travels only over HTTPS (or to this machine).
    ///
    /// # Errors
    ///
    /// [`Error::Forbidden`] over plain HTTP or for a non-owner,
    /// `Status(400)` for an empty name or password.
    pub fn set_anidb(&self, username: &str, password: &str) -> Result<AnidbStatus> {
        if !(self.address().starts_with("https://") || loopback(self.address())) {
            return Err(Error::Forbidden(
                "the AniDB password travels only over HTTPS".into(),
            ));
        }
        let url = self.url("/api/v1/anidb");
        let body = serde_json::json!({ "username": username, "password": password }).to_string();
        read_json(self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// Removes the AniDB account of this server; matches made stay.
    pub fn remove_anidb(&self) -> Result<()> {
        self.delete_path("/api/v1/anidb")
    }

    /// Twitch on this server (SRV-016); `None` for a server that does not
    /// know it yet.
    pub fn twitch_status(&self) -> Result<Option<TwitchStatus>> {
        match self.get_json("/api/v1/twitch") {
            Ok(s) => Ok(Some(s)),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Starts the server's Twitch sign-in: the code to type. The server
    /// waits for it by itself; [`twitch_status`](Self::twitch_status) tells
    /// the result.
    pub fn twitch_login(&self) -> Result<TwitchLogin> {
        let url = self.url("/api/v1/twitch/login");
        read_json(self.send(&|h| h.post(&url))?)
    }

    /// Signs the server out of Twitch; its rules stay.
    pub fn twitch_sign_out(&self) -> Result<()> {
        self.delete_path("/api/v1/twitch")
    }

    /// The channels this server records.
    pub fn twitch_rules(&self) -> Result<Vec<TwitchRule>> {
        self.get_json("/api/v1/twitch/rules")
    }

    /// Records the channel `login` on this server, or changes how.
    ///
    /// # Errors
    ///
    /// `Status(400)` for a login that cannot be one, [`Error::NotFound`]
    /// without such a channel, `Status(409)` when the server is not signed
    /// in to Twitch.
    pub fn set_twitch_rule(
        &self,
        login: &str,
        settings: &TwitchRuleSettings,
    ) -> Result<TwitchRule> {
        let login = login.trim().to_ascii_lowercase();
        // The login goes into the path.
        if login.is_empty()
            || !login
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_')
        {
            return Err(Error::Status(400, "not a Twitch login".into()));
        }
        let url = self.url(&format!("/api/v1/twitch/rules/{login}"));
        let body = serde_json::json!(settings).to_string();
        read_json(self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// Stops recording the channel with the Twitch id `user_id`; a
    /// recording that runs goes on to the end of the broadcast.
    pub fn delete_twitch_rule(&self, user_id: &str) -> Result<()> {
        if user_id.is_empty() || !user_id.bytes().all(|b| b.is_ascii_digit()) {
            return Err(Error::Status(400, "not a Twitch user id".into()));
        }
        self.delete_path(&format!("/api/v1/twitch/rules/{user_id}"))
    }

    fn delete_path(&self, path: &str) -> Result<()> {
        let url = self.url(path);
        let response = self.send(&|h| h.delete(&url))?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(status_error(response))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bodies() {
        let lib = NewLibrary {
            name: "Фильмы".into(),
            path: "/media/movies".into(),
            content: Content::Video,
        };
        assert_eq!(
            serde_json::to_value(&lib).unwrap(),
            serde_json::json!({"name": "Фильмы", "path": "/media/movies", "content": "video"})
        );
        let status: LibrariesStatus = serde_json::from_value(serde_json::json!({
            "libraries": [{"id": 1, "name": "Music", "path": "/m", "kind": "local",
                "content": "music", "managed": "config", "files": 3,
                "last_scan_finished_ms": null, "last_error": null}],
            "scan": {"library_id": 1, "stage": "listing", "files_found": 2,
                "processed": 1, "total": null},
            "queued_scans": 0, "metadata": null, "last_metadata": null,
            "metadata_enabled": true, "new_field": 1
        }))
        .unwrap();
        assert_eq!(status.libraries[0].content, Content::Music);
        assert!(!status.libraries[0].editable());
        assert_eq!(status.scan.unwrap().files_found, 2);
        let odd: LibraryInfo =
            serde_json::from_value(serde_json::json!({"id": 2, "name": "x", "content": "3d"}))
                .unwrap();
        assert_eq!(odd.content, Content::Other);
        assert!(odd.editable());
    }

    #[test]
    fn family_bodies() {
        let key = new_family_key();
        assert_eq!(key.len(), 64);
        assert_ne!(key, new_family_key());
        let status: FamilyStatus = serde_json::from_value(serde_json::json!({
            "server_id": "a", "family_id": "0123456789abcdef", "managed": "api",
            "peers": ["nas:8487"], "members": [{"server_id": "b", "address": "nas:8487",
            "connected": true, "last_seen_ms": 5}, {"server_id": null, "connected": false}]
        }))
        .unwrap();
        assert_eq!(status.managed, FamilyManaged::Api);
        assert!(status.members[0].connected);
        assert_eq!(status.members[1].server_id, None);
        let none: FamilyStatus =
            serde_json::from_value(serde_json::json!({"server_id": "a", "managed": "later"}))
                .unwrap();
        assert_eq!(none.managed, FamilyManaged::Other);
    }

    #[test]
    fn the_key_never_goes_over_plain_http() {
        let client =
            Client::new(&crate::Config::new("http://127.0.0.1:9", crate::Trust::System).unwrap())
                .unwrap();
        assert!(matches!(
            client.join_family("k", &[]),
            Err(Error::Forbidden(_))
        ));
        assert!(matches!(client.family_key(), Err(Error::Forbidden(_))));
    }

    #[test]
    fn anidb_bodies() {
        let status: AnidbStatus = serde_json::from_value(serde_json::json!({
            "enabled": true, "username": "neko", "unseen_notices": 2,
            "last_run": {"files": 10, "asked": 9, "confirmed": 7, "corrected": 1,
                "unknown": 1, "paused_until": 1_800_000_000u64, "error": null,
                "finished_at_ms": 5}
        }))
        .unwrap();
        assert!(status.enabled);
        assert_eq!(status.username.as_deref(), Some("neko"));
        let run = status.last_run.unwrap();
        assert_eq!((run.files, run.confirmed, run.corrected), (10, 7, 1));
        assert_eq!(run.paused_until, Some(1_800_000_000));
        let off: AnidbStatus =
            serde_json::from_value(serde_json::json!({"enabled": false, "username": null,
                "last_run": null, "unseen_notices": 0, "later": 1}))
            .unwrap();
        assert_eq!(off, AnidbStatus::default());
    }

    #[test]
    fn the_anidb_password_never_goes_over_plain_http() {
        let client =
            Client::new(&crate::Config::new("http://192.0.2.1:9", crate::Trust::System).unwrap())
                .unwrap();
        assert!(matches!(
            client.set_anidb("neko", "secret"),
            Err(Error::Forbidden(_))
        ));
        assert!(loopback("http://127.0.0.1:8487"));
        assert!(loopback("http://[::1]:8487"));
        assert!(loopback("http://localhost:8487/"));
        assert!(!loopback("http://192.168.1.5:8487"));
        assert!(!loopback("http://localhost.example:8487"));
    }

    #[test]
    fn twitch_bodies() {
        let status: TwitchStatus = serde_json::from_value(serde_json::json!({
            "available": true, "unavailable_reason": null, "signed_in": false,
            "login": null, "user_id": null, "monitoring": false,
            "pending_login": {"user_code": "ABCD", "verification_uri": "https://e.x/a",
                "expires_at_ms": 9},
            "login_error": null, "recording_allowed": false,
            "recording_blocked": "signed_out", "watched_channels": 0, "recordings_started": 0
        }))
        .unwrap();
        assert!(status.available && !status.signed_in);
        assert_eq!(status.pending_login.unwrap().user_code, "ABCD");
        let settings = TwitchRuleSettings {
            quality: Some("720p".into()),
            ..TwitchRuleSettings::default()
        };
        assert_eq!(
            serde_json::to_value(&settings).unwrap(),
            serde_json::json!({"quality": "720p"})
        );
    }

    #[test]
    fn a_bad_twitch_channel_is_not_sent() {
        let client =
            Client::new(&crate::Config::new("http://192.0.2.1:9", crate::Trust::System).unwrap())
                .unwrap();
        for bad in ["", " ", "../auth", "a b", "имя"] {
            assert!(matches!(
                client.set_twitch_rule(bad, &TwitchRuleSettings::default()),
                Err(Error::Status(400, _))
            ));
            assert!(matches!(
                client.delete_twitch_rule(bad),
                Err(Error::Status(400, _))
            ));
        }
    }
}
