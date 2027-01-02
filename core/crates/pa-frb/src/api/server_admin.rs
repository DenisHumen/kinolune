// SPDX-License-Identifier: MPL-2.0
//! Setting up the own Kinolune server from the app (SRV-021): the app finds
//! a server that is not set up yet (mDNS TXT `setup=1`, `/health`
//! `setup_required`), creates its owner, picks folders on the server inside
//! its allowed roots, creates libraries and follows the scan over the live
//! event stream (SRV-011). "Settings → Server" uses the same session.
//!
//! The session lives only in memory: the app signs the server in as a
//! source separately (`CoreSources::kinolune_add`), which keeps only its
//! own refresh token. Every call blocks on the network.

use std::sync::Arc;
use std::time::Duration;

use flutter_rust_bridge::frb;
use pa_remote::admin::{Content, FamilyManaged, NeedsUpdate, NewLibrary};
use pa_remote::jobs::Waited;
use pa_remote::{Client, Config, Event, Fingerprint, Trust};

use crate::frb_generated::StreamSink;

/// How long a probe waits for the server.
const PROBE_TIMEOUT: Duration = Duration::from_secs(8);
/// Pause before the event stream connects again after a break.
const RECONNECT: Duration = Duration::from_secs(2);

/// Error of a server call; Dart receives it as an exception.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerAdminError {
    /// `address`, `network`, `untrusted` (the certificate changed),
    /// `incompatible`, `unauthorized` (wrong name or password, session
    /// ended), `forbidden` (wrong setup code, not the owner, outside the
    /// roots), `not_found`, `locked` (too many attempts), `conflict` (the
    /// server has an owner already, the folder is in a library), `invalid`
    /// (the server refused a value: a short password), `answer_lost` (the
    /// setup went out to the proven server and no answer came: the owner may
    /// exist), `other`.
    pub code: String,
    /// What the server or the network said (no secrets).
    pub message: String,
}

impl From<pa_remote::Error> for CoreServerAdminError {
    fn from(e: pa_remote::Error) -> Self {
        use pa_remote::Error as E;
        let code = match &e {
            E::Address(_) => "address",
            E::Network(_) => "network",
            E::Untrusted(_) => "untrusted",
            E::Incompatible(_) => "incompatible",
            E::Unauthorized(_) => "unauthorized",
            E::Forbidden(_) => "forbidden",
            E::NotFound(_) => "not_found",
            E::Locked(_) => "locked",
            E::Status(409, _) => "conflict",
            E::Status(400 | 422, _) => "invalid",
            _ => "other",
        };
        Self {
            code: code.into(),
            message: e.to_string(),
        }
    }
}

type AdminResult<T> = Result<T, CoreServerAdminError>;

fn invalid(message: impl Into<String>) -> CoreServerAdminError {
    CoreServerAdminError {
        code: "address".into(),
        message: message.into(),
    }
}

/// What a server says about itself before anybody signs in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerProbe {
    /// `https://host:port`.
    pub address: String,
    /// Version of the server program.
    pub version: String,
    /// `sha256:…` of its certificate; `None` over plain HTTP.
    pub fingerprint: Option<String>,
    /// No owner yet: offer the setup.
    pub setup_required: bool,
}

/// Asks the server at `address` who it is and whether it is set up, sending
/// nothing secret. `expected_fingerprint` (the mDNS TXT `fp`): the
/// certificate must be this one, otherwise `untrusted`.
pub fn server_probe(
    address: String,
    expected_fingerprint: Option<String>,
) -> AdminResult<CoreServerProbe> {
    let p = pa_remote::probe(&address, PROBE_TIMEOUT)?;
    let seen = p.fingerprint.map(|f| f.to_string());
    if let Some(expected) = expected_fingerprint
        .as_deref()
        .map(str::trim)
        .filter(|e| !e.is_empty())
        && seen.as_deref().map(str::to_ascii_lowercase) != Some(expected.to_ascii_lowercase())
    {
        return Err(CoreServerAdminError {
            code: "untrusted".into(),
            message: "the server presents another certificate than it announced".into(),
        });
    }
    Ok(CoreServerProbe {
        address: p.address,
        version: p.health.version,
        fingerprint: seen,
        setup_required: p.health.setup_required,
    })
}

/// Compatibility of this app and a server (PKG-001, ADR-0212).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerCompat {
    /// API major of the server (`/health`).
    pub server_major: u32,
    /// The app's view: `compatible`, `update_app` or `update_server`.
    pub app_advice: String,
    /// `update_app`: the release to update to; `None` when no published
    /// release knows this server yet.
    pub app_version: Option<String>,
    /// The server's own view of the current apps (from its channel's
    /// manifest): `compatible`, `update_server`, `ahead_of_apps`,
    /// `unknown`; `None` for a server that has not checked (or is older).
    pub server_advice: Option<String>,
    /// The newest app release the server's advice is about.
    pub server_app_version: Option<String>,
}

/// Asks the server at `address` for its API major (also when it is too far
/// for this app) and reads the app channel's signed `releases.json`
/// (`beta`: the beta channel) to say who must update. `release_key`: the
/// key from `CoreRemoteConfig::release_public_key`, else the built-in one.
/// The manifest is optional: offline, the advice falls back to the API
/// majors alone. Blocks on the network.
pub fn server_compat(
    address: String,
    expected_fingerprint: Option<String>,
    release_key: Option<String>,
    beta: bool,
) -> AdminResult<CoreServerCompat> {
    use pa_update::compat::{ClientAdvice, ServerApi, client_advice, fetch_latest};
    use pa_update::manifest::Channel;

    let p = pa_remote::probe_unchecked(&address, PROBE_TIMEOUT)?;
    let seen = p.fingerprint.map(|f| f.to_string());
    if let Some(expected) = expected_fingerprint
        .as_deref()
        .map(str::trim)
        .filter(|e| !e.is_empty())
        && seen.as_deref().map(str::to_ascii_lowercase) != Some(expected.to_ascii_lowercase())
    {
        return Err(CoreServerAdminError {
            code: "untrusted".into(),
            message: "the server presents another certificate than it announced".into(),
        });
    }
    let own = ServerApi::of_client(pa_remote::API_MAJOR);
    let server_major = p.health.api.major;
    // The manifest matters only when the two do not get along.
    let latest = if own.accepts(server_major) {
        None
    } else {
        let key = release_key.filter(|k| !k.trim().is_empty()).or_else(|| {
            pa_remote_config::builtin()
                .release_public_key()
                .map(str::to_owned)
        });
        let channel = if beta { Channel::Beta } else { Channel::Stable };
        key.and_then(|key| {
            let fetcher = pa_remote_config::UreqFetcher::new(crate::api::remote_config::USER_AGENT);
            // Offline or not published yet: advise by the majors alone.
            fetch_latest(&fetcher, None, &key, channel).ok()
        })
    };
    let advice = client_advice(&own, server_major, latest.as_ref());
    let app_version = match &advice {
        ClientAdvice::UpdateApp { version } => version.clone(),
        _ => None,
    };
    let server = p.health.compat;
    Ok(CoreServerCompat {
        server_major,
        app_advice: advice.code().into(),
        app_version,
        server_advice: server.as_ref().map(|c| c.advice.clone()),
        server_app_version: server.and_then(|c| c.app_version),
    })
}

/// A folder on the server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerFolder {
    pub name: String,
    /// Absolute path on the server.
    pub path: String,
    /// The server has no rights to read it (SRV-028).
    pub closed: bool,
    /// The command for a terminal of the server's computer that opens it.
    pub open_command: Option<String>,
    /// No command helps: its disk has to be mounted so that others may read
    /// it (FAT, a network folder).
    pub closed_disk: bool,
}

impl From<pa_remote::admin::Folder> for CoreServerFolder {
    fn from(f: pa_remote::admin::Folder) -> Self {
        Self {
            name: f.name,
            path: f.path,
            closed: f.closed,
            open_command: f.open_command,
            closed_disk: f.closed_disk,
        }
    }
}

/// Where picking a folder of the server starts.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerFolderRoots {
    /// The home folder, disks and usual places, and `/`.
    pub roots: Vec<CoreServerFolder>,
    /// The server sees only the folders named when it was installed; `None`:
    /// an older server that does not say.
    pub limited: Option<bool>,
    /// The command that installed the server, for its options.
    pub install_command: Option<String>,
}

/// The folders inside a folder of the server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerFolderListing {
    pub path: String,
    /// Its parent while still inside a root; `None` at a root.
    pub parent: Option<String>,
    pub folders: Vec<CoreServerFolder>,
    /// More folders than the listing holds.
    pub truncated: bool,
}

/// A library on the server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerLibrary {
    pub id: i64,
    pub name: String,
    pub path: Option<String>,
    /// `video`, `music`, `personal` or `other`.
    pub content: String,
    /// Created from an app: can be removed there (not from the config file).
    pub editable: bool,
    pub files: u64,
    pub last_scan_finished_ms: Option<i64>,
    pub last_error: Option<String>,
    /// Folders in it that the server has no rights to read (SRV-028).
    pub closed_folders: u64,
    /// The first of them, or a folder on the way to the library.
    pub closed_folder: Option<String>,
    /// The command for a terminal of the server's computer that opens it.
    pub open_command: Option<String>,
    /// No command helps: its disk has to be mounted so that others may read
    /// it (FAT, a network folder).
    pub closed_disk: bool,
}

/// Another member of a server family as one server sees it (SRV-025).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerFamilyMember {
    /// `None` for a peer address not reached yet.
    pub server_id: Option<String>,
    pub address: Option<String>,
    pub connected: bool,
    pub last_seen_ms: Option<i64>,
    pub name: Option<String>,
    /// Silent for over 30 days: the others do not wait for it any more.
    pub silent_since_ms: Option<i64>,
    /// Changes it does not have yet; `None` from an older server.
    pub lag_ops: Option<u32>,
    pub clock_diverged: bool,
    /// `this` (the server that was asked) or `member` must be updated.
    pub needs_update: Option<String>,
}

/// The server family of a server (SRV-025).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerFamilyStatus {
    pub server_id: String,
    /// Public id of the family; `None` outside a family.
    pub family_id: Option<String>,
    /// `none`, `api` (set from an app) or `config` (read-only here).
    pub managed: String,
    pub members: Vec<CoreServerFamilyMember>,
}

/// The libraries and what the server does now.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerStatus {
    pub libraries: Vec<CoreServerLibrary>,
    /// The library being scanned now, if any.
    pub scanning: Option<i64>,
    /// A scan runs (also one of every library).
    pub scan_running: bool,
    pub files_found: u64,
    pub queued_scans: u64,
    /// The server could not give up the right to change files (SRV-028).
    pub may_change_files: bool,
}

/// One live event of the server, as the setup and the server screen need
/// it.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreServerEvent {
    /// `connected` (the stream is open), `scan` (progress), `updated` (a
    /// scan ended or libraries changed: reload), `lagged` (reload),
    /// `disconnected` (connecting again), `server_found` (the server saw a
    /// new, not yet set up server on the LAN: [`Self::server_id`],
    /// [`Self::server_name`]; SRV-023).
    pub kind: String,
    pub library_id: Option<i64>,
    /// Step of a scan: `connecting`, `listing`, `probing`, `recognizing`,
    /// `finishing`, `done`… (new steps may come).
    pub step: String,
    pub files_found: u64,
    pub processed: u64,
    pub total: Option<u64>,
    /// 0.0..=1.0 (an estimate).
    pub progress: f64,
    pub error: Option<String>,
    /// `server_found`: TXT `id` of the new server.
    pub server_id: Option<String>,
    /// `server_found`: its name.
    pub server_name: Option<String>,
}

impl CoreServerEvent {
    fn plain(kind: &str) -> Self {
        Self {
            kind: kind.into(),
            library_id: None,
            step: String::new(),
            files_found: 0,
            processed: 0,
            total: None,
            progress: 0.0,
            error: None,
            server_id: None,
            server_name: None,
        }
    }

    fn of(event: Event) -> Option<Self> {
        Some(match event {
            Event::Hello { .. } => Self::plain("connected"),
            Event::ScanProgress {
                library_id,
                step,
                files_found,
                processed,
                total,
                progress,
                error,
                ..
            } => Self {
                kind: "scan".into(),
                library_id,
                step,
                files_found,
                processed,
                total,
                progress,
                error,
                server_id: None,
                server_name: None,
            },
            Event::LibraryUpdated { library_ids, .. } => Self {
                library_id: library_ids.first().copied(),
                ..Self::plain("updated")
            },
            Event::JobDone { job, .. } if job.kind == pa_remote::jobs::LIBRARY_SCAN => {
                Self::plain("updated")
            }
            Event::Lagged { .. } => Self::plain("lagged"),
            // SRV-023: only the id and the name; the app opens the setup
            // with what the LAN announces, not with this address.
            Event::ServerDiscovered {
                server_id, name, ..
            } => Self {
                server_id: Some(server_id),
                server_name: Some(name),
                ..Self::plain("server_found")
            },
            _ => return None,
        })
    }
}

fn content(kind: &str) -> AdminResult<Content> {
    match kind {
        "video" => Ok(Content::Video),
        "music" => Ok(Content::Music),
        "personal" => Ok(Content::Personal),
        other => Err(CoreServerAdminError {
            code: "invalid".into(),
            message: format!("unknown library content {other:?}"),
        }),
    }
}

fn content_name(c: Content) -> String {
    match c {
        Content::Video => "video",
        Content::Music => "music",
        Content::Personal => "personal",
        _ => "other",
    }
    .into()
}

impl From<pa_remote::admin::LibraryInfo> for CoreServerLibrary {
    fn from(l: pa_remote::admin::LibraryInfo) -> Self {
        Self {
            editable: l.editable(),
            id: l.id,
            name: l.name,
            path: l.path,
            content: content_name(l.content),
            files: l.files,
            last_scan_finished_ms: l.last_scan_finished_ms,
            last_error: l.last_error,
            closed_folders: l.closed_folders,
            closed_folder: l.closed_folder,
            open_command: l.open_command,
            closed_disk: l.closed_disk,
        }
    }
}

/// Updates of the operating system of a server on Kinolune OS (DIST-035).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreOsUpdate {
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
    /// Data is being copied between the disks: a restart may make it begin
    /// again.
    pub disks_busy: bool,
}

impl From<pa_remote::admin::OsUpdate> for CoreOsUpdate {
    fn from(u: pa_remote::admin::OsUpdate) -> Self {
        Self {
            state: u.state,
            version: u.version,
            available_version: u.available_version,
            previous_version: u.previous_version,
            operation: u.operation,
            error: u.error,
            install_later: u.install_later,
            next_window: u.next_window,
            last_check: u.last_check,
            channel: u.channel,
            auto: u.auto,
            window: u.window,
            watching: u.watching,
            disks_busy: u.disks_busy,
        }
    }
}

/// What to do with the operating system of the server.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreOsUpdateAction {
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

/// The AniDB account of a server and its last run (SRV-024, UI-064). The
/// password never comes back.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerAnidb {
    /// An account is set: the server asks AniDB by hash.
    pub enabled: bool,
    pub username: Option<String>,
    /// The last run since the server started, if any.
    pub last_run: Option<CoreServerAnidbRun>,
    /// Files AniDB moved to another work that nobody has seen yet.
    pub unseen_notices: u64,
}

/// One AniDB run of a server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerAnidbRun {
    pub files: u64,
    pub asked: u64,
    pub confirmed: u64,
    pub corrected: u64,
    pub unknown: u64,
    /// AniDB paused the server until then (Unix seconds).
    pub paused_until: Option<u64>,
    /// Why the run stopped early (a refused login, …).
    pub error: Option<String>,
    /// When it ended (Unix ms).
    pub finished_at_ms: i64,
}

impl From<pa_remote::admin::AnidbStatus> for CoreServerAnidb {
    fn from(s: pa_remote::admin::AnidbStatus) -> Self {
        Self {
            enabled: s.enabled,
            username: s.username,
            last_run: s.last_run.map(|r| CoreServerAnidbRun {
                files: r.files,
                asked: r.asked,
                confirmed: r.confirmed,
                corrected: r.corrected,
                unknown: r.unknown,
                paused_until: r.paused_until,
                error: r.error,
                finished_at_ms: r.finished_at_ms,
            }),
            unseen_notices: s.unseen_notices,
        }
    }
}

/// Twitch on a server (SRV-016).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerTwitch {
    pub available: bool,
    /// `not_in_this_build`, `no_client_id` or `disabled`.
    pub unavailable_reason: Option<String>,
    pub signed_in: bool,
    /// Twitch login of the server's account.
    pub login: Option<String>,
    /// A sign-in that waits for its code.
    pub pending: Option<CoreServerTwitchLogin>,
    /// The last sign-in failed: `access_denied`, `expired`, …
    pub login_error: Option<String>,
    pub recording_allowed: bool,
    /// Why not, an error code.
    pub recording_blocked: Option<String>,
    /// Recordings started since the server started.
    pub recordings_started: u32,
}

/// The code of a server's Twitch sign-in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerTwitchLogin {
    pub user_code: String,
    /// The activation page, the code included.
    pub verification_uri: String,
    /// When the code stops working (Unix ms).
    pub expires_at_ms: i64,
}

/// A channel a server records.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerTwitchRule {
    pub user_id: String,
    pub login: Option<String>,
    pub display_name: Option<String>,
    pub quality: String,
    pub with_chat: bool,
    /// Keep this many days.
    pub keep_days: Option<u32>,
    /// Keep this many latest recordings.
    pub keep_last: Option<u32>,
    /// Only these categories (game ids).
    pub categories: Option<Vec<String>>,
    pub enabled: bool,
}

impl From<pa_remote::admin::TwitchLogin> for CoreServerTwitchLogin {
    fn from(l: pa_remote::admin::TwitchLogin) -> Self {
        Self {
            user_code: l.user_code,
            verification_uri: l.verification_uri,
            expires_at_ms: l.expires_at_ms,
        }
    }
}

impl From<pa_remote::admin::TwitchStatus> for CoreServerTwitch {
    fn from(s: pa_remote::admin::TwitchStatus) -> Self {
        Self {
            available: s.available,
            unavailable_reason: s.unavailable_reason,
            signed_in: s.signed_in,
            login: s.login,
            pending: s.pending_login.map(Into::into),
            login_error: s.login_error,
            recording_allowed: s.recording_allowed,
            recording_blocked: s.recording_blocked,
            recordings_started: s.recordings_started,
        }
    }
}

impl From<pa_remote::admin::TwitchRule> for CoreServerTwitchRule {
    fn from(r: pa_remote::admin::TwitchRule) -> Self {
        Self {
            user_id: r.user_id,
            login: r.login,
            display_name: r.display_name,
            quality: r.quality,
            with_chat: r.with_chat,
            keep_days: r.retention_days,
            keep_last: r.keep_last_n,
            categories: r.categories,
            enabled: r.enabled,
        }
    }
}

fn client(address: &str, fingerprint: Option<&str>) -> AdminResult<Client> {
    let address = pa_remote::normalize_address(address)?;
    let trust = match fingerprint.map(str::trim).filter(|f| !f.is_empty()) {
        Some(f) => Trust::Pinned(
            f.parse::<Fingerprint>()
                .map_err(|e| invalid(format!("fingerprint: {e}")))?,
        ),
        None => Trust::System,
    };
    Ok(Client::new(&Config::new(&address, trust)?)?)
}

/// A film in the trash of the server, with its subtitles and pictures.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerTrashed {
    pub library: i64,
    /// The film first, then what went with it.
    pub ids: Vec<String>,
    /// Where it was, inside the library.
    pub path: String,
    pub is_folder: bool,
    pub deleted_ms: i64,
    /// When it leaves for good.
    pub expires_ms: i64,
}

impl From<pa_remote::TrashedFilm> for CoreServerTrashed {
    fn from(t: pa_remote::TrashedFilm) -> Self {
        let f = t.film;
        Self {
            library: f.library_id,
            ids: std::iter::once(f.id)
                .chain(t.with.into_iter().map(|w| w.id))
                .collect(),
            path: f.path,
            is_folder: f.folder,
            deleted_ms: f.deleted_ms,
            expires_ms: f.expires_ms,
        }
    }
}

/// A disk with libraries on it, bytes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerDisk {
    pub path: String,
    pub total: u64,
    pub available: u64,
    pub libraries: Vec<i64>,
}

/// The nightly update of the server itself (SRV-035).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreNightUpdate {
    /// Its timer is set up on that computer.
    pub installed: bool,
    pub enabled: bool,
    /// `on`, `current`, `updated`, `failed`, `busy`, `unverified`,
    /// `unreachable` or something newer.
    pub result: String,
    /// The version it was about; empty when there was none.
    pub to: String,
    pub at_ms: i64,
}

impl From<pa_remote::admin::NightUpdate> for CoreNightUpdate {
    fn from(n: pa_remote::admin::NightUpdate) -> Self {
        Self {
            installed: n.installed,
            enabled: n.enabled,
            result: n.result,
            to: n.to,
            at_ms: n.at_ms,
        }
    }
}

/// The computer under the server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerMachine {
    /// Name of the server.
    pub name: String,
    pub version: String,
    /// `kinolune_os`, `container` or `service`.
    pub kind: String,
    /// Name of the system; `None` in a container.
    pub system: Option<String>,
    pub memory_total: Option<u64>,
    pub memory_available: Option<u64>,
    pub uptime_secs: Option<u64>,
    /// Devices that watch or listen now; `None` from an older server.
    pub watching: Option<u32>,
    pub disks: Vec<CoreServerDisk>,
}

impl From<pa_remote::admin::Machine> for CoreServerMachine {
    fn from(m: pa_remote::admin::Machine) -> Self {
        Self {
            name: m.name,
            version: m.version,
            kind: m.kind,
            system: m.system,
            memory_total: m.memory.map(|x| x.total),
            memory_available: m.memory.map(|x| x.available),
            uptime_secs: m.uptime_secs,
            watching: m.watching,
            disks: m
                .disks
                .into_iter()
                .map(|d| CoreServerDisk {
                    path: d.path,
                    total: d.total,
                    available: d.available,
                    libraries: d.libraries,
                })
                .collect(),
        }
    }
}

/// The owner's session on one server, in memory only.
#[frb(opaque)]
pub struct CoreServerAdmin {
    client: Arc<Client>,
    user: String,
    /// The session of a source (SRV-025): signing out would sign the
    /// source out, so [`CoreServerAdmin::sign_out`] leaves it.
    borrowed: bool,
    /// The home address when the client talks over another way, such as the
    /// local end of a tunnel (BUG-904).
    home: Option<String>,
}

impl CoreServerAdmin {
    /// Creates the owner of a server that is not set up yet and signs in as
    /// them. `setup_code`: the one-time code the server's install printed
    /// (`setup-code.txt` in its data folder). `fingerprint`: the
    /// certificate to pin (TXT `fp` or the probe).
    pub fn setup(
        address: String,
        fingerprint: Option<String>,
        name: String,
        password: String,
        setup_code: Option<String>,
    ) -> AdminResult<CoreServerAdmin> {
        let client = client(&address, fingerprint.as_deref())?;
        if let Err(e) = client.setup(name.trim(), &password, setup_code.as_deref()) {
            let lost = client.setup_proved() && matches!(e, pa_remote::Error::Network(_));
            let mut error = CoreServerAdminError::from(e);
            if lost {
                error.code = "answer_lost".into();
            }
            return Err(error);
        }
        let client = Arc::new(client);
        // «Удалить» of a film at this server goes through it (SRV-030).
        pa_remote::keep_owner(&client);
        Ok(Self {
            client,
            user: name.trim().to_owned(),
            borrowed: false,
            home: None,
        })
    }

    /// Signs in as the owner of a server that is set up (Settings → Server).
    pub fn sign_in(
        address: String,
        fingerprint: Option<String>,
        name: String,
        password: String,
    ) -> AdminResult<CoreServerAdmin> {
        Self::sign_in_with(
            client(&address, fingerprint.as_deref())?,
            None,
            &name,
            &password,
        )
    }

    /// `https://host:port` of the server at home, whatever way the session
    /// goes.
    #[frb(sync)]
    pub fn address(&self) -> String {
        match &self.home {
            Some(home) => home.clone(),
            None => self.client.address().to_owned(),
        }
    }

    /// The signed-in owner's name.
    #[frb(sync)]
    pub fn user(&self) -> String {
        self.user.clone()
    }

    /// The server's id, also in the family of devices (SYNC-023).
    pub fn server_id(&self) -> AdminResult<String> {
        Ok(self.client.server_id()?)
    }

    /// A one-time code for [`CoreSync::connect_server`](crate::api::sync::CoreSync::connect_server)
    /// (SYNC-023); replaces an invitation the server shows.
    pub fn device_invite(&self) -> AdminResult<String> {
        Ok(self.client.device_invite()?)
    }

    /// Where picking a folder starts.
    pub fn roots(&self) -> AdminResult<CoreServerFolderRoots> {
        let r = self.client.folder_roots()?;
        Ok(CoreServerFolderRoots {
            roots: r.roots.into_iter().map(Into::into).collect(),
            limited: r.limited,
            install_command: r.install_command,
        })
    }

    /// The folders inside `path` (inside a root; the server refuses
    /// anything outside).
    pub fn folders(&self, path: String) -> AdminResult<CoreServerFolderListing> {
        let l = self.client.folders(&path)?;
        Ok(CoreServerFolderListing {
            path: l.path,
            parent: l.parent,
            folders: l.folders.into_iter().map(Into::into).collect(),
            truncated: l.truncated,
        })
    }

    /// The libraries with the state of scans.
    pub fn status(&self) -> AdminResult<CoreServerStatus> {
        let s = self.client.libraries_status()?;
        Ok(CoreServerStatus {
            scan_running: s.scan.is_some(),
            scanning: s.scan.as_ref().and_then(|x| x.library_id),
            files_found: s.scan.as_ref().map_or(0, |x| x.files_found),
            queued_scans: s.queued_scans,
            may_change_files: s.may_change_files,
            libraries: s.libraries.into_iter().map(Into::into).collect(),
        })
    }

    /// Creates a library of folder `path`; `content` is `video`, `music`
    /// or `personal`. The server scans it at once.
    pub fn add_library(
        &self,
        name: String,
        path: String,
        content_kind: String,
    ) -> AdminResult<CoreServerLibrary> {
        let library = NewLibrary {
            name: name.trim().to_owned(),
            path,
            content: content(&content_kind)?,
        };
        Ok(self.client.create_library(&library)?.into())
    }

    /// Removes library `id` from the server (the files stay on its disk).
    pub fn remove_library(&self, id: i64) -> AdminResult<()> {
        Ok(self.client.delete_library(id)?)
    }

    /// Scans library `id` again (`None`: every library).
    pub fn rescan(&self, id: Option<i64>) -> AdminResult<()> {
        Ok(self.client.rescan(id)?)
    }

    /// Ends the session on the server (best effort); a source's session
    /// stays.
    pub fn sign_out(&self) {
        if !self.borrowed {
            self.client.logout();
        }
    }

    /// The owner signed in with `client`, which has no session yet.
    pub(crate) fn sign_in_with(
        client: Client,
        home: Option<String>,
        name: &str,
        password: &str,
    ) -> AdminResult<Self> {
        client.login(name.trim(), password)?;
        let client = Arc::new(client);
        // «Удалить» of a film at this server goes through it (SRV-030).
        pa_remote::keep_owner(&client);
        Ok(Self {
            client,
            user: name.trim().to_owned(),
            borrowed: false,
            home,
        })
    }

    /// The session of a source's `client` (SRV-025).
    pub(crate) fn from_client(client: Arc<Client>, user: String) -> Self {
        Self {
            client,
            user,
            borrowed: true,
            home: None,
        }
    }

    /// The server family of this server (SRV-025).
    pub fn family_status(&self) -> AdminResult<CoreServerFamilyStatus> {
        let s = self.client.family_status()?;
        Ok(CoreServerFamilyStatus {
            server_id: s.server_id,
            family_id: s.family_id,
            managed: match s.managed {
                FamilyManaged::None => "none",
                FamilyManaged::Api => "api",
                FamilyManaged::Config => "config",
                FamilyManaged::Other => "other",
            }
            .into(),
            members: s
                .members
                .into_iter()
                .map(|m| CoreServerFamilyMember {
                    server_id: m.server_id,
                    address: m.address,
                    connected: m.connected,
                    last_seen_ms: m.last_seen_ms,
                    name: m.name,
                    silent_since_ms: m.silent_since_ms,
                    lag_ops: m.lag_ops.map(|n| u32::try_from(n).unwrap_or(u32::MAX)),
                    clock_diverged: m.clock_diverged,
                    needs_update: m.needs_update.and_then(|n| {
                        Some(match n {
                            NeedsUpdate::This => "this".into(),
                            NeedsUpdate::Member => "member".into(),
                            NeedsUpdate::Other => return None,
                        })
                    }),
                })
                .collect(),
        })
    }

    /// Puts this server into the family of `key` with `peers`
    /// (`host:port`); replaces the family it was in. Only over HTTPS.
    pub fn family_join(&self, key: String, peers: Vec<String>) -> AdminResult<()> {
        self.client.join_family(&key, &peers)?;
        Ok(())
    }

    /// The family key of this server, to give it to another one; `None`
    /// outside a family. Stays in memory; only over HTTPS.
    pub fn family_key(&self) -> AdminResult<Option<String>> {
        Ok(self.client.family_key()?)
    }

    /// Takes a server that is gone for good off the member list.
    pub fn family_remove_member(&self, server_id: String) -> AdminResult<()> {
        Ok(self.client.remove_family_member(&server_id)?)
    }

    /// Takes this server out of its family.
    pub fn family_leave(&self) -> AdminResult<()> {
        Ok(self.client.leave_family()?)
    }

    /// Updates of the operating system (DIST-035); `None` for a server that
    /// does not run on Kinolune OS.
    pub fn os_update(&self) -> AdminResult<Option<CoreOsUpdate>> {
        Ok(self.client.os_update()?.map(Into::into))
    }

    /// Starts `action`; returns the state right after.
    pub fn os_update_do(&self, action: CoreOsUpdateAction) -> AdminResult<CoreOsUpdate> {
        use pa_remote::admin::OsUpdateAction as A;
        let action = match action {
            CoreOsUpdateAction::Check => A::Check,
            CoreOsUpdateAction::Download => A::Download,
            CoreOsUpdateAction::Install => A::Install,
            CoreOsUpdateAction::InstallLater => A::InstallLater,
            CoreOsUpdateAction::Cancel => A::Cancel,
            CoreOsUpdateAction::Rollback => A::Rollback,
        };
        Ok(self.client.os_update_do(action)?.into())
    }

    /// Changes what is given; `None` stays as it is.
    pub fn set_os_update(
        &self,
        channel: Option<String>,
        auto: Option<String>,
        window: Option<String>,
    ) -> AdminResult<CoreOsUpdate> {
        let u =
            self.client
                .set_os_update(channel.as_deref(), auto.as_deref(), window.as_deref())?;
        Ok(u.into())
    }

    /// The AniDB account of this server (SRV-024); `None` for a server
    /// that does not know AniDB yet.
    pub fn anidb_status(&self) -> AdminResult<Option<CoreServerAnidb>> {
        Ok(self.client.anidb_status()?.map(Into::into))
    }

    /// Sets the AniDB account of this server; it starts matching by hash at
    /// once. The password is kept only on the server and travels only over
    /// HTTPS.
    pub fn set_anidb(&self, username: String, password: String) -> AdminResult<CoreServerAnidb> {
        Ok(self.client.set_anidb(username.trim(), &password)?.into())
    }

    /// Removes the AniDB account of this server.
    pub fn remove_anidb(&self) -> AdminResult<()> {
        Ok(self.client.remove_anidb()?)
    }

    /// The trash of the server (SRV-030), what was deleted last first;
    /// `None` for a server that does not delete yet.
    pub fn trash(&self) -> AdminResult<Option<Vec<CoreServerTrashed>>> {
        Ok(self
            .client
            .trash()?
            .map(|l| l.into_iter().map(Into::into).collect()))
    }

    /// Brings `ids` of the trash of `library` back; `conflict` when there is
    /// such a file again.
    pub fn restore_trashed(&self, library: i64, ids: Vec<String>) -> AdminResult<()> {
        for id in ids {
            self.client.restore_trashed(library, &id)?;
        }
        Ok(())
    }

    /// Deletes `ids` of the trash of `library` for good.
    pub fn purge_trashed(&self, library: i64, ids: Vec<String>) -> AdminResult<()> {
        for id in ids {
            self.client.purge_trashed(library, &id)?;
        }
        Ok(())
    }

    /// The computer under the server (UI-086); `None` for an older server.
    pub fn machine(&self) -> AdminResult<Option<CoreServerMachine>> {
        Ok(self.client.machine()?.map(Into::into))
    }

    /// What the last night brought (SRV-035); `None` for an older server.
    pub fn night_update(&self) -> AdminResult<Option<CoreNightUpdate>> {
        Ok(self.client.night_update()?.map(Into::into))
    }

    /// Turns the nightly update on or off; the state after.
    pub fn set_night_update(&self, enabled: bool) -> AdminResult<CoreNightUpdate> {
        Ok(self.client.set_night_update(enabled)?.into())
    }

    /// Renames the server (UI-086); an empty name goes back to the one given
    /// when it was installed. The name now.
    pub fn rename_server(&self, name: String) -> AdminResult<String> {
        Ok(self.client.rename_server(&name)?)
    }

    /// Twitch on this server (SRV-016); `None` for a server that does not
    /// know it yet.
    pub fn twitch_status(&self) -> AdminResult<Option<CoreServerTwitch>> {
        Ok(self.client.twitch_status()?.map(Into::into))
    }

    /// Starts the server's Twitch sign-in; the server waits for the code.
    pub fn twitch_login(&self) -> AdminResult<CoreServerTwitchLogin> {
        Ok(self.client.twitch_login()?.into())
    }

    /// Signs the server out of Twitch; its rules stay.
    pub fn twitch_sign_out(&self) -> AdminResult<()> {
        Ok(self.client.twitch_sign_out()?)
    }

    /// The channels this server records.
    pub fn twitch_rules(&self) -> AdminResult<Vec<CoreServerTwitchRule>> {
        Ok(self
            .client
            .twitch_rules()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Records the channel `login` on this server, or changes how; what is
    /// `None` is the server's default.
    pub fn set_twitch_rule(
        &self,
        login: String,
        quality: Option<String>,
        with_chat: Option<bool>,
        keep_days: Option<u32>,
        keep_last: Option<u32>,
        categories: Option<Vec<String>>,
    ) -> AdminResult<CoreServerTwitchRule> {
        let settings = pa_remote::admin::TwitchRuleSettings {
            quality,
            with_chat,
            retention_days: keep_days,
            keep_last_n: keep_last,
            categories,
        };
        Ok(self.client.set_twitch_rule(&login, &settings)?.into())
    }

    /// Stops recording the channel with the Twitch id `user_id`.
    pub fn delete_twitch_rule(&self, user_id: String) -> AdminResult<()> {
        Ok(self.client.delete_twitch_rule(&user_id)?)
    }

    /// `host:port` of this server, as other members link to it.
    #[frb(sync)]
    pub fn peer_address(&self) -> String {
        let a = self.client.address();
        a.split_once("://")
            .map_or(a, |(_, rest)| rest)
            .trim_end_matches('/')
            .to_owned()
    }

    /// The live events of the server until the stream `id` is closed
    /// (`core_stream_close`). A broken connection is opened again; the
    /// stream says `disconnected` and `connected` around it.
    pub fn events_listen(&self, id: i64, sink: StreamSink<CoreServerEvent>) -> AdminResult<()> {
        let sink = Arc::new(crate::streams::Closable::open(id, sink));
        let client = Arc::clone(&self.client);
        std::thread::Builder::new()
            .name("server-events".into())
            .spawn(move || follow(&client, &sink))
            .map_err(|e| CoreServerAdminError {
                code: "other".into(),
                message: e.to_string(),
            })?;
        Ok(())
    }
}

/// Feeds `sink` from the server's event stream until it is closed.
fn follow(client: &Client, sink: &crate::streams::Closable<StreamSink<CoreServerEvent>>) {
    let send = |e: CoreServerEvent| sink.send(|s| s.add(e).is_ok());
    while sink.is_open() {
        let mut stream = match client.events() {
            Ok(s) => s,
            Err(e) => {
                let mut ev = CoreServerEvent::plain("disconnected");
                ev.error = Some(e.to_string());
                if !send(ev) {
                    return;
                }
                wait(sink, RECONNECT);
                continue;
            }
        };
        loop {
            if !sink.is_open() {
                stream.close();
                return;
            }
            // Short waits: a close from Dart is noticed within `POLL`.
            match stream.wait(crate::streams::POLL) {
                Ok(Waited::Event(event)) => {
                    if let Some(ev) = CoreServerEvent::of(*event)
                        && !send(ev)
                    {
                        stream.close();
                        return;
                    }
                }
                Ok(Waited::Quiet) => {}
                // It stops, or the line is dead.
                Ok(Waited::Closed) | Err(_) => break,
            }
        }
        if !send(CoreServerEvent::plain("disconnected")) {
            return;
        }
        wait(sink, RECONNECT);
    }
}

fn wait(sink: &crate::streams::Closable<StreamSink<CoreServerEvent>>, d: Duration) {
    let step = crate::streams::POLL;
    let mut left = d;
    while sink.is_open() && !left.is_zero() {
        std::thread::sleep(step.min(left));
        left = left.saturating_sub(step);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn errors_have_codes() {
        let code = |e| CoreServerAdminError::from(e).code;
        assert_eq!(
            code(pa_remote::Error::Forbidden("code".into())),
            "forbidden"
        );
        assert_eq!(code(pa_remote::Error::Status(409, "x".into())), "conflict");
        assert_eq!(code(pa_remote::Error::Status(400, "x".into())), "invalid");
        assert_eq!(code(pa_remote::Error::Network("x".into())), "network");
    }

    #[test]
    fn anidb_maps_without_the_password() {
        let s: pa_remote::admin::AnidbStatus = serde_json::from_value(serde_json::json!({
            "enabled": true, "username": "neko", "unseen_notices": 1,
            "last_run": {"files": 3, "asked": 3, "confirmed": 2, "corrected": 1,
                "unknown": 0, "paused_until": null, "error": "login refused",
                "finished_at_ms": 7}
        }))
        .unwrap();
        let c = CoreServerAnidb::from(s);
        assert_eq!(c.username.as_deref(), Some("neko"));
        let run = c.last_run.unwrap();
        assert_eq!((run.files, run.corrected), (3, 1));
        assert_eq!(run.error.as_deref(), Some("login refused"));
    }

    #[test]
    fn contents() {
        assert_eq!(content("music").unwrap(), Content::Music);
        assert!(content("films").is_err());
        assert_eq!(content_name(Content::Personal), "personal");
    }

    #[test]
    fn scan_events_map() {
        let ev = CoreServerEvent::of(Event::ScanProgress {
            job_id: 0,
            library_id: Some(3),
            step: "listing".into(),
            files_found: 4,
            processed: 1,
            total: Some(2),
            progress: 0.1,
            error: None,
        })
        .unwrap();
        assert_eq!((ev.kind.as_str(), ev.library_id), ("scan", Some(3)));
        let ev = CoreServerEvent::of(Event::LibraryUpdated {
            library_ids: vec![],
            reason: "scan".into(),
        })
        .unwrap();
        assert_eq!(ev.kind, "updated");
        assert!(CoreServerEvent::of(Event::JobRemoved { id: 1 }).is_none());
        let ev = CoreServerEvent::of(Event::ServerDiscovered {
            server_id: "new-1".into(),
            name: "Дача".into(),
            address: "https://192.168.1.9:8443".into(),
            fingerprint: None,
            api_major: 1,
        })
        .unwrap();
        assert_eq!(ev.kind, "server_found");
        assert_eq!(ev.server_id.as_deref(), Some("new-1"));
        assert_eq!(ev.server_name.as_deref(), Some("Дача"));
    }

    #[test]
    fn bad_fingerprint_is_refused() {
        assert_eq!(
            client("nas.local", Some("md5:00")).err().unwrap().code,
            "address"
        );
    }
}
