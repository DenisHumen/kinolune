// SPDX-License-Identifier: MPL-2.0
//! Pairing and LAN sync for Dart (UI-019): [`CoreSync`] wraps the
//! `pa-sync` [`SyncService`] of one app over its [`CoreLibrary`].
//!
//! The device keys and the family key live in the secret store opened by
//! `secrets_open_platform` / `secrets_open_default` (opened here with the
//! default backends if the app has not done it). Progress and "watched"
//! changes the library records while paired go to the other devices; their
//! changes come back as [`CoreSyncEventKind::LibraryChanged`].
//!
//! The playback session (SYNC-003): [`CoreSync::heartbeat`] while a title
//! plays, [`CoreSync::start_playing`] (takeover), [`CoreSync::resume_hint`]
//! before it starts and [`CoreSync::playing_elsewhere`] for the "Continue
//! on this device" banner. Titles are item ids of the library; the core
//! maps them to the synced media keys.
//!
//! Remote text input (UI-027): [`CoreSync::input_request`] on the TV when
//! a text field takes the focus, [`CoreSync::input_send`] on both sides,
//! frames of the other side as [`CoreSyncEventKind::Input`]. The text is
//! sealed with the family key on the wire and never logged.
//!
//! Every method may block on the network or the secret store, so only the
//! plain getters are `#[frb(sync)]`.

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Weak};
use std::time::{Duration, Instant};

use flutter_rust_bridge::frb;
use pa_catalog::Catalog;
use pa_catalog::cloud_rounds::{
    AccountStep, AccountWish, Changed, ChangedFile, CloudAccess, CloudRounds,
};
use pa_catalog::folder_loop::{FolderSyncer, folder_round};
use pa_catalog::pa_sync::handoff::{self, ResumePoint};
use pa_catalog::pa_sync::input::{InputAction, InputField};
use pa_catalog::pa_sync::lan::server::ServerAddress;
use pa_catalog::pa_sync::lan::service::{
    DeviceStatus, InputRequest, JoinRequestInfo, OwnFamily, OwnSearch, RemoteInput, ServiceConfig,
    ServiceError, ServiceEvent, SyncLibrary, SyncService,
};
use pa_catalog::pa_sync::matching::ItemKeys;
use pa_catalog::pa_sync::music::MusicAction;
use pa_catalog::pa_sync::proto::{PlayState, PlaybackUpdate};
use pa_catalog::pa_sync::refused::RefusedDevice;
use pa_catalog::pa_sync::remote::RemoteAction;
use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::pa_sync::twitch_auth::Left;
use pa_catalog::pa_sync::twitch_watch::TwitchWatchAction;
use pa_catalog::pa_sync::upload::UploadState;
use pa_catalog::pa_sync::{Op, OpId};
use pa_catalog::{CloudNews, ItemRef, LOCAL_DEVICE_ID};
use pa_discovery::DeviceClass;
use pa_model::MediaKey;
use pa_sources::device_key::allowed_backend;

use crate::api::library::{CoreLibrary, twitch_vod_key};
use crate::frb_generated::StreamSink;

/// Error of a sync call; Dart receives it as an exception.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSyncError {
    /// `invalid_code`, `wrong_code`, `expired`, `not_found`,
    /// `already_paired`, `refused`, `unknown_device`, `server_in_use`,
    /// `io`, `pairing`, `secrets`.
    pub code: String,
    /// Human-readable message (no secrets, no codes).
    pub message: String,
}

impl From<ServiceError> for CoreSyncError {
    fn from(e: ServiceError) -> Self {
        Self {
            code: e.code.to_owned(),
            message: e.message,
        }
    }
}

type SyncResult<T> = std::result::Result<T, CoreSyncError>;

/// What kind of device this app runs on (orders the hub election: desktop,
/// TV, phone).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreDeviceClass {
    Desktop,
    Tv,
    Mobile,
}

impl From<CoreDeviceClass> for DeviceClass {
    fn from(c: CoreDeviceClass) -> Self {
        match c {
            CoreDeviceClass::Desktop => Self::Desktop,
            CoreDeviceClass::Tv => Self::Tv,
            CoreDeviceClass::Mobile => Self::Mobile,
        }
    }
}

/// How the devices of a family name one film or episode (EXT-005).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreItemKeys {
    /// The key progress is synced under (`tmdb:movie:1`, `file:...`).
    pub key: String,
    /// Its other keys, best first.
    pub aliases: Vec<String>,
}

/// Settings of [`CoreSync::open`].
#[derive(Debug, Clone)]
pub struct CoreSyncConfig {
    /// Folder for the family roster (`<app data>/sync`).
    pub data_dir: String,
    /// Name of this device shown on the others.
    pub device_name: String,
    pub device_class: CoreDeviceClass,
    /// Keep the device keys in an encrypted file store in this folder
    /// instead of the app's secret store (tests; two instances in one
    /// process need two identities).
    pub secrets_dir: Option<String>,
    /// Listen on 127.0.0.1 without mDNS (tests: devices are introduced
    /// with [`CoreSync::peer_up`]).
    pub loopback: bool,
}

/// A device of the family.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSyncDevice {
    pub device_id: String,
    pub name: String,
    /// `phone`, `tablet`, `tv`, `desktop`, `server`.
    pub kind: String,
    /// Fingerprint of the device key, to compare on both screens.
    pub fingerprint: String,
    pub added_ms: i64,
    pub this_device: bool,
    /// Linked or visible on the LAN now.
    pub online: bool,
    /// Not at home, but the remote reaches it (SUB-039, Kinolune+).
    pub away: bool,
    /// «Часы расходятся» (SYNC-018): its clock is more than 10 minutes off
    /// the cluster time, or it sent a change from the future.
    pub clock_diverged: bool,
}

impl From<DeviceStatus> for CoreSyncDevice {
    fn from(d: DeviceStatus) -> Self {
        Self {
            device_id: d.device_id,
            name: d.name,
            kind: d.kind.as_str().to_owned(),
            fingerprint: d.fingerprint,
            added_ms: i64::try_from(d.added_ms).unwrap_or(i64::MAX),
            this_device: d.this_device,
            online: d.online,
            away: d.away,
            clock_diverged: d.clock_diverged,
        }
    }
}

/// A family whose devices this new device sees on the LAN (SYNC-015):
/// «Присоединиться к семье «…»?».
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreNearbyFamily {
    pub family_id: String,
    /// Names of its visible devices.
    pub devices: Vec<String>,
    /// How many of this device's network sources a lone device of it has
    /// too (BUG-072).
    pub shared_sources: u32,
    /// One of its devices is signed in to the same account (SUB-043).
    pub own: bool,
}

/// This new device's open request to join (SYNC-015).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreJoinAsk {
    pub family_id: String,
    /// `XXXX-XXXX`: the trusted device shows the same. `None` until a
    /// trusted device answered (BUG-043): read `join_ask_code` then.
    pub short_code: Option<String>,
    /// Unix ms when the request runs out.
    pub expires_ms: i64,
}

/// A new device asking to join this family (SYNC-015): the banner
/// «Разрешить / Отклонить».
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreJoinRequest {
    pub request_id: String,
    pub device_id: String,
    pub name: String,
    /// `phone`, `tablet`, `tv`, `desktop`, `server`, `other`.
    pub kind: String,
    /// `XXXX-XXXX`: the new device shows the same.
    pub short_code: String,
    pub expires_ms: i64,
    /// Another request has the same name: compare the codes carefully.
    pub duplicate_name: bool,
    /// The four pictures the new device shows, each 0..64 (SUB-043); `None`:
    /// it is an older build, both show `short_code`.
    pub pictures: Option<Vec<u8>>,
    /// It asks through the account, away from home (SUB-043): its device id
    /// at the backend, to sign it out after «Нет, не я».
    pub account_device: Option<String>,
}

/// A family of the same person (SUB-043).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreOwnFamily {
    pub family_id: String,
    /// Names of its devices that are open now.
    pub devices: Vec<String>,
    /// Found through the account (Kinolune+), not in this network.
    pub away: bool,
    /// The person's own server answered, too (SUB-044): the id a found
    /// Kinolune server has, so its address and name are known. The question
    /// shows in its web pages as well; signing in to it by name and password
    /// is the other way when no device is at hand.
    pub server_id: Option<String>,
}

/// Where a new device is in its search ([`CoreSync::find_own_step`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreOwnState {
    /// Nobody answered yet: `since_ms`.
    Looking,
    /// Two families of this person, `families`: `find_own_choose`.
    Choose,
    /// «Подтвердите на …»: `families[0]`, `pictures` (or `short_code` of an
    /// older build), `confirm`, `expires_ms`.
    Asking,
    /// The other device said no, `families[0]`: `find_own_again`.
    Refused,
    /// Let in by `joined`; sync runs, the search is over.
    Joined,
}

/// What a new device shows while it looks for the others (SUB-043).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreOwnSearch {
    pub state: CoreOwnState,
    pub since_ms: Option<i64>,
    pub families: Vec<CoreOwnFamily>,
    /// Four numbers 0..64, the same on both screens.
    pub pictures: Option<Vec<u8>>,
    pub short_code: Option<String>,
    /// The user has to say here, too, that the pictures are the same:
    /// `find_own_confirm`. Only away from home.
    pub confirm: bool,
    pub expires_ms: Option<i64>,
    pub joined: Option<CoreSyncDevice>,
}

impl From<OwnFamily> for CoreOwnFamily {
    fn from(f: OwnFamily) -> Self {
        Self {
            family_id: f.family_id,
            devices: f.devices,
            away: f.away,
            server_id: f.server_id,
        }
    }
}

impl From<OwnSearch> for CoreOwnSearch {
    fn from(s: OwnSearch) -> Self {
        let of = |state, families: Vec<OwnFamily>| Self {
            state,
            since_ms: None,
            families: families.into_iter().map(Into::into).collect(),
            pictures: None,
            short_code: None,
            confirm: false,
            expires_ms: None,
            joined: None,
        };
        match s {
            OwnSearch::Looking { since_ms } => Self {
                since_ms: Some(ms(since_ms)),
                ..of(CoreOwnState::Looking, Vec::new())
            },
            OwnSearch::Choose(families) => of(CoreOwnState::Choose, families),
            OwnSearch::Asking {
                family,
                pictures,
                short_code,
                confirm,
                expires_ms,
            } => Self {
                pictures: pictures.map(|p| p.to_vec()),
                short_code,
                confirm,
                expires_ms: Some(ms(expires_ms)),
                ..of(CoreOwnState::Asking, vec![family])
            },
            OwnSearch::Refused(family) => of(CoreOwnState::Refused, vec![family]),
            OwnSearch::Joined(device) => Self {
                joined: Some(device.into()),
                ..of(CoreOwnState::Joined, Vec::new())
            },
        }
    }
}

/// A device that joined the family and the user was not told of on this one
/// (SUB-043).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreNewDevice {
    pub device_id: String,
    pub name: String,
    /// `phone`, `tablet`, `tv`, `desktop`, `server`, `other`.
    pub kind: String,
    pub added_ms: i64,
    /// The name of the device that let it in, if it is still known.
    pub let_in_by: Option<String>,
}

/// A device the user did not let in (SUB-043).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreRefusedDevice {
    /// Pass it to `forgive_device`.
    pub key: String,
    pub name: String,
    pub kind: String,
    pub at_ms: i64,
}

/// A source of this device the family has removed (SUB-043).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreLeftSource {
    pub source_id: i64,
    pub name: String,
}

/// How the account and the devices of the person stand (SUB-051).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreAccountStep {
    /// Whoever signs in next gets everything.
    Ready,
    /// This device has just joined the others.
    Joined,
    /// This device has just made room for the others.
    Created,
    /// One of the other devices has to be opened (and updated) once.
    Waiting,
    /// The person has to agree first: the key goes to our backend.
    Ask,
    /// They do not want that.
    Off,
    /// This device has others of its own; it moves only when told to.
    Separate,
    /// This device was removed; it comes back only when told to.
    Removed,
    /// The backend does not know of it.
    Unsupported,
}

impl From<AccountStep> for CoreAccountStep {
    fn from(s: AccountStep) -> Self {
        match s {
            AccountStep::Ready => Self::Ready,
            AccountStep::Joined => Self::Joined,
            AccountStep::Created => Self::Created,
            AccountStep::Waiting => Self::Waiting,
            AccountStep::Ask => Self::Ask,
            AccountStep::Off => Self::Off,
            AccountStep::Separate => Self::Separate,
            AccountStep::Removed => Self::Removed,
            AccountStep::Unsupported => Self::Unsupported,
        }
    }
}

/// What the app tells about cloud sync now (SUB-043).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreCloudNews {
    None,
    /// It went on by itself just now: one line with the switch.
    TurnedOn,
    /// The same line, but nothing is sent before `set_cloud_sync(true)` or
    /// the next start.
    Ask,
}

impl From<JoinRequestInfo> for CoreJoinRequest {
    fn from(r: JoinRequestInfo) -> Self {
        Self {
            request_id: r.request_id,
            device_id: r.device_id,
            name: r.name,
            kind: r.kind.as_str().to_owned(),
            short_code: r.short_code,
            expires_ms: i64::try_from(r.expires_ms).unwrap_or(i64::MAX),
            duplicate_name: r.duplicate_name,
            pictures: r.pictures.map(|p| p.to_vec()),
            account_device: r.away.map(|a| a.device),
        }
    }
}

/// Sync through a shared folder of a source (SYNC-007, ADR-0129).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreFolderSync {
    /// Who picks the folder (SYNC-015): `auto` (the core, the default),
    /// `manual` (the user picked [`source_id`](Self::source_id)) or `off`.
    pub mode: String,
    /// The source whose folder syncs; `None` while there is none (off, or
    /// no folder found yet in `auto`).
    pub source_id: Option<i64>,
    /// End of the last round that reached the folder (Unix ms).
    pub last_sync_ms: Option<i64>,
    /// Why the last round failed: `unavailable`, `denied`, `full`, `other`.
    pub last_error: Option<String>,
    /// Other devices with a journal in the folder.
    pub devices: u32,
    /// The folder cannot be written: this device only receives.
    pub read_only: bool,
    /// Own changes not in the folder yet.
    pub pending: i64,
}

/// The files the other devices wrote after the number `since`, as the event
/// stream of the account backend named them (SYNC-025).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreCloudChanged {
    pub since: i64,
    pub files: Vec<CoreCloudFile>,
}

/// One file of [`CoreCloudChanged`]: its server path, size and time (Unix ms).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreCloudFile {
    pub path: String,
    pub size: i64,
    pub updated_ms: i64,
}

/// `None` when a size makes no sense: then none of the names count and the
/// round looks for itself.
fn cloud_changed(c: CoreCloudChanged) -> Option<Changed> {
    let files = c.files.into_iter().map(|f| {
        Some(ChangedFile {
            path: f.path,
            size: u64::try_from(f.size).ok()?,
            updated_ms: f.updated_ms,
        })
    });
    Some(Changed {
        since: c.since,
        files: files.collect::<Option<_>>()?,
    })
}

/// Sync through our cloud (SUB-012, Kinolune+): journals sealed with the
/// family key in the account's sync storage.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreCloudSync {
    pub enabled: bool,
    /// End of the last round that reached the cloud (Unix ms).
    pub last_sync_ms: Option<i64>,
    /// Why the last round failed: `unpaired` (no family keys), `denied`
    /// (no Kinolune+ or the token was refused), `unavailable`, `full`,
    /// `other`.
    pub last_error: Option<String>,
    /// Other family devices with a journal in the cloud.
    pub devices: u32,
    /// The subscription ended: the cloud is only read.
    pub read_only: bool,
    /// Own changes not in the cloud yet.
    pub pending: i64,
    /// The server asked to be left alone this long (BUG-246): no round
    /// before that.
    pub retry_after_ms: Option<i64>,
}

impl From<pa_catalog::CloudSyncStatus> for CoreCloudSync {
    fn from(s: pa_catalog::CloudSyncStatus) -> Self {
        Self {
            enabled: s.enabled,
            last_sync_ms: s.last_sync_ms,
            last_error: s.last_error,
            devices: u32::try_from(s.devices).unwrap_or(u32::MAX),
            read_only: s.read_only,
            pending: i64::try_from(s.pending).unwrap_or(i64::MAX),
            retry_after_ms: s
                .retry_after_ms
                .map(|ms| i64::try_from(ms).unwrap_or(i64::MAX)),
        }
    }
}

impl From<pa_catalog::FolderSyncStatus> for CoreFolderSync {
    fn from(s: pa_catalog::FolderSyncStatus) -> Self {
        Self {
            mode: s.mode.as_str().into(),
            source_id: s.source_id,
            last_sync_ms: s.last_sync_ms,
            last_error: s.last_error,
            devices: s.devices,
            read_only: s.read_only,
            pending: i64::try_from(s.pending).unwrap_or(i64::MAX),
        }
    }
}

fn catalog_error(e: pa_catalog::Error) -> CoreSyncError {
    CoreSyncError {
        code: match e {
            pa_catalog::Error::NotFound(_) => "not_found",
            pa_catalog::Error::Invalid(_) => "invalid",
            _ => "io",
        }
        .into(),
        message: e.to_string(),
    }
}

/// An open invitation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSyncInvite {
    /// 6 digits to type on the other device.
    pub code: String,
    /// Content of the QR code (`projectalpha://pair?…`).
    pub qr: String,
    /// Unix ms when the invitation closes.
    pub expires_ms: i64,
}

/// What a new device shows to be set up from a phone (UI-046).
#[derive(Clone, PartialEq, Eq)]
pub struct CoreSetupOffer {
    /// 6 digits for a phone without a camera.
    pub code: String,
    /// Content of the QR code (`kinolune://setup?…`).
    pub qr: String,
}

/// A new device was set up from a phone (UI-046): it is in the phone's
/// family, its sources are added (passwords in this device's secret
/// store), profiles come over sync.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSetupReceived {
    /// The phone's name.
    pub device_name: String,
    /// Whether the phone's bundle arrived (`false`: only paired).
    pub bundle: bool,
    /// Sources added here.
    pub sources_added: u32,
    /// Sources this device had without a password that got one.
    pub sources_updated: u32,
    /// The phone's settings, a JSON object of strings; the app keeps what
    /// it knows.
    pub settings_json: String,
}

/// Kind of a [`CoreSyncEvent`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreSyncEventKind {
    /// Changes from another device are in the library: refresh the views.
    LibraryChanged,
    /// This device has changes the cloud has not taken yet (SYNC-022); sent
    /// once, until the next [`CoreSync::cloud_sync_now`].
    CloudPending,
    /// The device list or online states changed.
    DevicesChanged,
    /// A device joined through this device's invitation (`device_id`,
    /// `name`).
    Paired,
    /// An attempt on the invitation failed (`message`); it stays open while
    /// attempts are left.
    PairingFailed,
    /// The invitation closed.
    InviteClosed,
    /// What another device plays now (`payload`: JSON of `pb.update`,
    /// `item_id`: the title in this library, if it has it).
    Playback,
    /// Another device started a title (`payload`: JSON of `pb.takeover`,
    /// `item_id` as for `Playback`): pause it here if the setting allows.
    Takeover,
    /// A frame of a remote input session (UI-027): `input`.
    Input,
    /// Music continues here (MUS-015): `device_id` and `name` of the
    /// sender, `message` = `push` (with `payload`: the queue JSON) or
    /// `pull` (the sender asks for this device's queue), `item_id` = the
    /// handoff session (answer a pull with it).
    Music,
    /// New devices asking to join came or went (SYNC-015): read
    /// `join_requests`.
    JoinRequests,
    /// Live progress of another device's library uploads changed
    /// (LIB-028): read `uploads`.
    Uploads,
    /// Another device asks this one to cancel uploads (LIB-028):
    /// `device_id` the asker, `payload` a JSON array of upload ids.
    UploadCancel,
    /// A Twitch stream on another device (TWI-038): `device_id` and `name`
    /// of the sender, `message` = `watching`, `ended`, `link` or `sent`,
    /// `payload` = the sender app's state JSON.
    TwitchWatch,
    /// Another device's player, or a command for this one (UI-050):
    /// `device_id` and `name` of the sender, `message` = `state`, `ended`
    /// or `command`, `payload` = the sender app's JSON.
    Remote,
    /// The remote for devices away from home (SUB-039): `payload` = the
    /// ready JSON body of `POST /v1/sync/remote`.
    RemoteAway,
    /// Joining away from home (SUB-043): `payload` = the ready JSON body of
    /// `POST /v1/sync/join`.
    JoinAway,
    /// A device joined that this one did not let in itself (SUB-043): read
    /// `new_devices`.
    NewDevices,
}

/// What a `remote` frame says (UI-050).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreRemoteAction {
    /// What this device's player does now (resend every 5 s).
    State,
    /// This device's player closed.
    Ended,
    /// The addressed device does this.
    Command,
}

impl From<CoreRemoteAction> for RemoteAction {
    fn from(a: CoreRemoteAction) -> Self {
        match a {
            CoreRemoteAction::State => Self::State,
            CoreRemoteAction::Ended => Self::Ended,
            CoreRemoteAction::Command => Self::Command,
        }
    }
}

/// What a `tw` frame says (TWI-038).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreTwitchWatchAction {
    /// This device plays the live stream in the state (resend every 10 s).
    Watching,
    /// This device stopped playing a live stream.
    Ended,
    /// A link to open on the phone.
    Link,
    /// The phone posted a chat message: the «Отправлено» bubble there too.
    Sent,
}

impl From<CoreTwitchWatchAction> for TwitchWatchAction {
    fn from(a: CoreTwitchWatchAction) -> Self {
        match a {
            CoreTwitchWatchAction::Watching => Self::Watching,
            CoreTwitchWatchAction::Ended => Self::Ended,
            CoreTwitchWatchAction::Link => Self::Link,
            CoreTwitchWatchAction::Sent => Self::Sent,
        }
    }
}

/// State of a library upload on the wire (LIB-028).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreUploadState {
    Waiting,
    Copying,
    /// Copied; checked and renamed from `.part`.
    Verifying,
    /// The source cannot be reached; resumes by itself.
    Paused,
    Done,
    Cancelled,
    Failed,
    /// Its device went quiet: «Пауза: <устройство> не в сети».
    Offline,
}

impl From<CoreUploadState> for UploadState {
    fn from(s: CoreUploadState) -> Self {
        match s {
            CoreUploadState::Waiting => Self::Waiting,
            CoreUploadState::Copying => Self::Copying,
            CoreUploadState::Verifying => Self::Verifying,
            CoreUploadState::Paused => Self::Paused,
            CoreUploadState::Done => Self::Done,
            CoreUploadState::Cancelled => Self::Cancelled,
            CoreUploadState::Failed => Self::Failed,
            CoreUploadState::Offline => Self::Offline,
        }
    }
}

impl From<UploadState> for CoreUploadState {
    fn from(s: UploadState) -> Self {
        match s {
            UploadState::Waiting => Self::Waiting,
            UploadState::Copying | UploadState::Other => Self::Copying,
            UploadState::Verifying => Self::Verifying,
            UploadState::Paused => Self::Paused,
            UploadState::Done => Self::Done,
            UploadState::Cancelled => Self::Cancelled,
            UploadState::Failed => Self::Failed,
            UploadState::Offline => Self::Offline,
        }
    }
}

/// Live progress of a library upload of another device (LIB-028).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreUploadTick {
    pub upload_id: String,
    /// The device that uploads.
    pub device_id: String,
    pub state: CoreUploadState,
    pub done: i64,
    pub size: i64,
    /// Bytes per second, averaged by the sender.
    pub rate: i64,
}

/// What a text field is for (UI-027): the phone picks its keyboard by it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreInputField {
    Text,
    Search,
    Address,
    Username,
    Password,
    /// Digits only.
    Pin,
}

impl From<CoreInputField> for InputField {
    fn from(f: CoreInputField) -> Self {
        match f {
            CoreInputField::Text => Self::Text,
            CoreInputField::Search => Self::Search,
            CoreInputField::Address => Self::Address,
            CoreInputField::Username => Self::Username,
            CoreInputField::Password => Self::Password,
            CoreInputField::Pin => Self::Pin,
        }
    }
}

impl From<InputField> for CoreInputField {
    fn from(f: InputField) -> Self {
        match f {
            InputField::Search => Self::Search,
            InputField::Address => Self::Address,
            InputField::Username => Self::Username,
            InputField::Password => Self::Password,
            InputField::Pin => Self::Pin,
            InputField::Text | InputField::Other => Self::Text,
        }
    }
}

/// What a remote input frame does (UI-027).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreInputAction {
    /// The TV asks for input into a field.
    Request,
    /// A phone opened its input sheet.
    Open,
    /// The whole text so far.
    Text,
    /// The final text.
    Submit,
    /// The session ends.
    Cancel,
}

impl From<CoreInputAction> for InputAction {
    fn from(a: CoreInputAction) -> Self {
        match a {
            CoreInputAction::Request => Self::Request,
            CoreInputAction::Open => Self::Open,
            CoreInputAction::Text => Self::Text,
            CoreInputAction::Submit => Self::Submit,
            CoreInputAction::Cancel => Self::Cancel,
        }
    }
}

/// A frame of a remote input session from another device (UI-027).
/// `Debug` never prints the text.
#[derive(Clone, PartialEq, Eq)]
pub struct CoreRemoteInput {
    pub session: String,
    pub action: CoreInputAction,
    /// The sender.
    pub device_id: String,
    /// Its name in the family, if known.
    pub device_name: Option<String>,
    /// `Request`: what the field is for.
    pub field: Option<CoreInputField>,
    /// `Request`: the field's label on the TV.
    pub label: Option<String>,
    /// A password or PIN: never log or keep the text.
    pub secret: bool,
    /// The text (`Request`: what the field holds; `Text`/`Submit`: what
    /// is typed).
    pub text: Option<String>,
}

impl std::fmt::Debug for CoreRemoteInput {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CoreRemoteInput")
            .field("session", &self.session)
            .field("action", &self.action)
            .field("device_id", &self.device_id)
            .field("secret", &self.secret)
            .finish_non_exhaustive()
    }
}

impl CoreRemoteInput {
    /// `None` for actions of a newer version.
    fn of(i: RemoteInput) -> Option<Self> {
        let action = match i.action {
            InputAction::Request => CoreInputAction::Request,
            InputAction::Open => CoreInputAction::Open,
            InputAction::Text => CoreInputAction::Text,
            InputAction::Submit => CoreInputAction::Submit,
            InputAction::Cancel => CoreInputAction::Cancel,
            InputAction::Other => return None,
        };
        Some(Self {
            session: i.session,
            action,
            device_id: i.device_id,
            device_name: i.device_name,
            field: i.field.map(Into::into),
            label: i.label,
            secret: i.secret,
            text: i.text.map(|t| (*t).clone()),
        })
    }
}

/// Player state in a heartbeat.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CorePlayState {
    Playing,
    Paused,
    Stopped,
}

impl From<CorePlayState> for PlayState {
    fn from(s: CorePlayState) -> Self {
        match s {
            CorePlayState::Playing => Self::Playing,
            CorePlayState::Paused => Self::Paused,
            CorePlayState::Stopped => Self::Stopped,
        }
    }
}

/// Where a title continues (SYNC-003): the newest point by HLC of stored
/// progress and of the last heartbeat of another device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreResumeHint {
    /// Position now: a title another device still plays moved on since its
    /// last heartbeat.
    pub position_ms: i64,
    /// 0 if unknown.
    pub duration_ms: i64,
    /// Device that set the point.
    pub device_id: String,
    /// Its name in the family, if known.
    pub device_name: Option<String>,
    /// Set by another device (not by this one).
    pub remote: bool,
    /// That device was playing it at its last heartbeat.
    pub playing: bool,
    /// HLC of the point (wall ms, counter): later points order after it.
    pub stamp_ms: i64,
    pub stamp_counter: u32,
}

/// A title another device plays right now (the handoff banner).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreRemotePlayback {
    /// The title in this library; `None` if this library does not have it.
    pub item_id: Option<String>,
    pub device_id: String,
    pub device_name: Option<String>,
    /// Position now (moved on since the heartbeat).
    pub position_ms: i64,
    /// 0 if unknown.
    pub duration_ms: i64,
    pub stamp_ms: i64,
}

/// An event of the sync service.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSyncEvent {
    pub kind: CoreSyncEventKind,
    pub device_id: Option<String>,
    pub name: Option<String>,
    pub message: Option<String>,
    pub payload: Option<String>,
    /// `Playback`/`Takeover`: the title in this library, if it has it.
    pub item_id: Option<String>,
    /// `Input`: the frame.
    pub input: Option<CoreRemoteInput>,
}

impl CoreSyncEvent {
    fn of(kind: CoreSyncEventKind) -> Self {
        Self {
            kind,
            device_id: None,
            name: None,
            message: None,
            payload: None,
            item_id: None,
            input: None,
        }
    }
}

impl From<ServiceEvent> for CoreSyncEvent {
    fn from(e: ServiceEvent) -> Self {
        use CoreSyncEventKind as K;
        match e {
            ServiceEvent::LibraryChanged => Self::of(K::LibraryChanged),
            ServiceEvent::CloudPending => Self::of(K::CloudPending),
            ServiceEvent::DevicesChanged => Self::of(K::DevicesChanged),
            ServiceEvent::Paired { device_id, name } => Self {
                device_id: Some(device_id),
                name: Some(name),
                ..Self::of(K::Paired)
            },
            ServiceEvent::PairingFailed { reason } => Self {
                message: Some(reason),
                ..Self::of(K::PairingFailed)
            },
            ServiceEvent::InviteClosed => Self::of(K::InviteClosed),
            ServiceEvent::Playback(u) => Self {
                device_id: Some(u.hlc.device.clone()),
                payload: serde_json::to_string(&u).ok(),
                ..Self::of(K::Playback)
            },
            ServiceEvent::Takeover(t) => Self {
                device_id: Some(t.hlc.device.clone()),
                payload: serde_json::to_string(&t).ok(),
                ..Self::of(K::Takeover)
            },
            ServiceEvent::Input(i) => Self {
                device_id: Some(i.device_id.clone()),
                input: CoreRemoteInput::of(i),
                ..Self::of(K::Input)
            },
            ServiceEvent::Music(m) => Self {
                device_id: Some(m.device_id),
                name: m.device_name,
                message: Some(
                    match m.action {
                        MusicAction::Push => "push",
                        MusicAction::Pull => "pull",
                        MusicAction::Other => "other",
                    }
                    .to_owned(),
                ),
                payload: m.queue.map(|q| q.as_str().to_owned()),
                item_id: Some(m.session),
                ..Self::of(K::Music)
            },
            ServiceEvent::TwitchWatch(w) => Self {
                device_id: Some(w.device_id),
                name: w.device_name,
                message: Some(
                    match w.action {
                        TwitchWatchAction::Watching => "watching",
                        TwitchWatchAction::Ended => "ended",
                        TwitchWatchAction::Link => "link",
                        TwitchWatchAction::Sent => "sent",
                        TwitchWatchAction::Other => "other",
                    }
                    .to_owned(),
                ),
                payload: Some(w.state),
                ..Self::of(K::TwitchWatch)
            },
            ServiceEvent::Remote(r) => Self {
                device_id: Some(r.device_id),
                name: r.device_name,
                message: Some(
                    match r.action {
                        RemoteAction::State => "state",
                        RemoteAction::Ended => "ended",
                        RemoteAction::Command => "command",
                        RemoteAction::Other => "other",
                    }
                    .to_owned(),
                ),
                payload: Some(r.body.as_str().to_owned()),
                ..Self::of(K::Remote)
            },
            ServiceEvent::RemoteAway(body) => Self {
                payload: Some(body),
                ..Self::of(K::RemoteAway)
            },
            ServiceEvent::JoinAway(body) => Self {
                payload: Some(body),
                ..Self::of(K::JoinAway)
            },
            ServiceEvent::NewDevices => Self::of(K::NewDevices),
            ServiceEvent::JoinRequestsChanged => Self::of(K::JoinRequests),
            ServiceEvent::Uploads => Self::of(K::Uploads),
            ServiceEvent::UploadCancel { ids, device_id } => Self {
                device_id: Some(device_id),
                payload: serde_json::to_string(&ids).ok(),
                ..Self::of(K::UploadCancel)
            },
        }
    }
}

/// The catalog as the library of the sync service.
#[frb(ignore)]
pub(crate) struct CatalogSync(pub(crate) Arc<Catalog>);

impl SyncLibrary for CatalogSync {
    fn enable(&self, device_id: &str) -> std::result::Result<(), String> {
        self.0.enable_sync(device_id).map_err(|e| e.to_string())
    }

    fn disable(&self) -> std::result::Result<(), String> {
        self.0.disable_sync().map_err(|e| e.to_string())
    }

    fn leave(&self, left: Left) -> std::result::Result<(), String> {
        self.0.leave_sync(Some(left)).map_err(|e| e.to_string())
    }

    fn pending(&self) -> std::result::Result<Vec<Op>, String> {
        self.0.pending_ops(u32::MAX).map_err(|e| e.to_string())
    }

    fn ack(&self, op_id: OpId) -> std::result::Result<(), String> {
        self.0.ack_op(op_id).map(drop).map_err(|e| e.to_string())
    }

    fn apply(&self, op: &Op) -> std::result::Result<bool, String> {
        self.0.apply_remote(op).map_err(|e| e.to_string())
    }

    fn set_seal_key(&self, key: Option<SealKey>) {
        // The key is kept even if sealing again fails now; the next source
        // change or sync start reconciles.
        let _ = self.0.set_seal_key(key);
    }

    fn restate(&self) -> std::result::Result<usize, String> {
        self.0.restate().map_err(|e| e.to_string())
    }

    fn restored_at(&self) -> u64 {
        u64::try_from(self.0.restored_at()).unwrap_or(0)
    }

    fn chat_hello(&self) -> Vec<String> {
        self.0.chat_hello().unwrap_or_else(|e| {
            tracing::warn!(error = %e, "history of chat not compared");
            Vec::new()
        })
    }

    fn chat_news(&self) -> Vec<String> {
        self.0.chat_news().unwrap_or_else(|e| {
            tracing::warn!(error = %e, "history of chat not sent");
            Vec::new()
        })
    }

    fn chat_receive(&self, body: &str) -> std::result::Result<Vec<String>, String> {
        self.0.chat_receive(body).map_err(|e| e.to_string())
    }

    fn chat_brought(&self) -> bool {
        self.0.take_ready_shown()
    }

    fn refuse_device(
        &self,
        key: &str,
        device: Option<&RefusedDevice>,
    ) -> std::result::Result<(), String> {
        self.0.refuse_device(key, device).map_err(|e| e.to_string())
    }

    fn refused_devices(&self) -> Vec<RefusedDevice> {
        self.0.refused_devices().unwrap_or_default()
    }
}

fn cloud_access(
    base_url: String,
    account_id: String,
    service_token: String,
) -> SyncResult<CloudAccess> {
    if !allowed_backend(&base_url) {
        return Err(CoreSyncError {
            code: "invalid".into(),
            message: "the backend must be https".into(),
        });
    }
    let store = crate::api::secrets::store().map_err(|e| CoreSyncError {
        code: "secrets".into(),
        message: e.message,
    })?;
    Ok(CloudAccess {
        base_url,
        account_id,
        service_token,
        store,
        heard: None,
        changed: None,
    })
}

/// Pairing and LAN sync of this app.
#[frb(opaque)]
pub struct CoreSync {
    service: Arc<SyncService>,
    catalog: Arc<Catalog>,
    /// The folder sync thread (SYNC-007) and its pace (SYNC-014).
    folder: FolderSyncer,
    /// Rounds of cloud sync and what they keep between them (SYNC-022).
    cloud: CloudRounds,
}

fn io(e: impl std::fmt::Display) -> CoreSyncError {
    CoreSyncError {
        code: "io".into(),
        message: e.to_string(),
    }
}

fn ms(v: u64) -> i64 {
    i64::try_from(v).unwrap_or(i64::MAX)
}

/// The app's item id of a synced key and its aliases (SYNC-004): a catalog
/// item, or a Twitch VOD (`twitch:vod:<id>`, TWI-005) that is no catalog
/// item.
fn app_item_id(catalog: &Catalog, key: &MediaKey, aliases: &[String]) -> Option<String> {
    if let MediaKey::TwitchVod { .. } | MediaKey::TwitchRecording { .. } = key {
        return Some(key.to_string());
    }
    catalog
        .item_for_keys(key, aliases)
        .ok()
        .flatten()
        .map(|i| i.to_string())
}

/// Turns service events into the app's: `pb.*` get the item they are about
/// here, those of other profiles than the active one are left out.
fn app_events(catalog: &Catalog) -> impl Fn(ServiceEvent) -> Option<CoreSyncEvent> + '_ {
    move |event| {
        let target = match &event {
            ServiceEvent::Playback(u) => Some((&u.profile, &u.key, &u.aliases)),
            ServiceEvent::Takeover(t) => Some((&t.profile, &t.key, &t.aliases)),
            _ => None,
        };
        let item_id = match target {
            // Read each time: the user switches profiles while this runs.
            Some((p, _, _)) if catalog.sync_profile().ok().as_ref() != Some(p) => return None,
            Some((_, key, aliases)) => app_item_id(catalog, key, aliases),
            None => None,
        };
        let mut event: CoreSyncEvent = event.into();
        if event.kind != CoreSyncEventKind::Music {
            event.item_id = item_id;
        }
        if event.kind == CoreSyncEventKind::Input && event.input.is_none() {
            return None;
        }
        Some(event)
    }
}

impl CoreSync {
    /// Opens the sync service over `library`. Nothing runs yet: call
    /// [`start`](Self::start) (syncs if paired), [`invite`](Self::invite)
    /// or [`join`](Self::join).
    pub fn open(library: &CoreLibrary, config: CoreSyncConfig) -> SyncResult<CoreSync> {
        let own_store = match &config.secrets_dir {
            Some(dir) => {
                Some(
                    pa_secrets::EncryptedFileStore::open(dir).map_err(|e| CoreSyncError {
                        code: "secrets".into(),
                        message: e.to_string(),
                    })?,
                )
            }
            None => None,
        };
        // The app's store (or the shared default one, like the source
        // manager's); its fallback file sits next to the roster's folder.
        let store: Arc<dyn pa_secrets::SecretStore> = match own_store {
            Some(own) => Arc::new(own),
            None => {
                let dir = PathBuf::from(&config.data_dir);
                let base = dir.parent().map_or(dir.clone(), Path::to_path_buf);
                crate::shared::secret_store(&base)
                    .map_err(|e| CoreSyncError {
                        code: "secrets".into(),
                        message: e.to_string(),
                    })?
                    .store
            }
        };
        let class: DeviceClass = config.device_class.into();
        let mut service_config = ServiceConfig::new(
            PathBuf::from(&config.data_dir),
            config.device_name.trim(),
            class,
        );
        if config.loopback {
            service_config.bind_ip = IpAddr::V4(Ipv4Addr::LOCALHOST);
            service_config.mdns = None;
        }
        // BUG-491: an iPhone refuses our own multicast.
        #[cfg(target_os = "ios")]
        if !config.loopback {
            match pa_discovery::SystemBonjour::new().map(Arc::new) {
                Ok(system) => {
                    service_config.platform =
                        Some(pa_catalog::pa_sync::lan::service::PlatformBonjour {
                            browser: Arc::clone(&system) as Arc<dyn pa_discovery::PlatformBrowser>,
                            advertiser: system,
                        });
                }
                Err(e) => tracing::warn!(error = %e, "sync: no Bonjour"),
            }
        }
        // SYNC-023: away from home the server is reached as the files are.
        service_config.lan.routes = Some(pa_catalog::server_ways::server_routes(Arc::downgrade(
            &library.catalog(),
        )));
        let service = Arc::new(SyncService::open(
            service_config,
            store,
            Arc::new(CatalogSync(library.catalog())),
        )?);
        service.set_entitlements(Arc::new(super::entitlements::AppEntitlements));
        library.set_sync_hook(Arc::downgrade(&service));
        let catalog = library.catalog();
        // CORE-009: service events go to `core_events` too.
        crate::bus::forward_sync(service.subscribe(), catalog.path().to_path_buf());
        crate::shared::register_source_sync(
            catalog.path(),
            Arc::downgrade(&catalog),
            Arc::downgrade(&service),
        );
        // SRV-029: sources of the own server sign in with this device's key.
        crate::shared::sign_in_with_device_key(catalog.path(), &service);
        // SYNC-022: the app runs a cloud round soon after a change.
        let cloud = CloudRounds::start(&catalog, &service);
        // SYNC-007: rounds of folder sync while the app runs (nothing
        // happens while no folder is picked).
        let folder = FolderSyncer::start(&catalog, &service);
        Ok(Self {
            service,
            catalog: library.catalog(),
            folder,
            cloud,
        })
    }

    /// The catalog and the service, for the availability monitor
    /// (NET-024); not exported to Dart.
    pub(crate) fn parts(&self) -> (Weak<Catalog>, Weak<SyncService>) {
        (Arc::downgrade(&self.catalog), Arc::downgrade(&self.service))
    }

    /// Sync through a shared folder (SYNC-007): the picked source and how
    /// the last round went.
    pub fn folder_sync(&self) -> SyncResult<CoreFolderSync> {
        Ok(self
            .catalog
            .folder_sync_status()
            .map_err(catalog_error)?
            .into())
    }

    /// SUB-013: `content` (the app's notice as JSON) sealed with the family
    /// key for a push; `None` without a family (no push then).
    #[frb(sync)]
    pub fn seal_push(&self, content: String) -> Option<String> {
        self.catalog.seal_push(content.as_bytes())
    }

    /// SUB-013: the content of a received push, or `None` when it does not
    /// open with this family's key.
    #[frb(sync)]
    pub fn open_push(&self, sealed: String) -> Option<String> {
        self.catalog
            .open_push(&sealed)
            .and_then(|b| String::from_utf8(b).ok())
    }

    /// SUB-048: `<epoch>.<64 hex digits>`, the key that opens this family's
    /// pushes and nothing else, for the notification extension of iOS; `None`
    /// without a family.
    #[frb(sync)]
    pub fn push_key(&self) -> Option<String> {
        use std::fmt::Write as _;
        let (epoch, key) = self.catalog.push_key()?;
        let mut out = format!("{epoch}.");
        for b in key {
            let _ = write!(out, "{b:02x}");
        }
        Some(out)
    }

    /// Sync through our cloud (SUB-012): on or off and how the last round
    /// went.
    pub fn cloud_sync(&self) -> SyncResult<CoreCloudSync> {
        Ok(self
            .catalog
            .cloud_sync_status()
            .map_err(catalog_error)?
            .into())
    }

    /// Turns cloud sync on or off (Kinolune+). On: library sync turns on
    /// and the changes not sent anywhere yet are queued for the cloud; the
    /// app runs [`Self::cloud_sync_now`] next. Off: the cloud copy stays
    /// until the account is deleted.
    pub fn set_cloud_sync(&self, on: bool) -> SyncResult<CoreCloudSync> {
        Ok(self
            .catalog
            .set_cloud_sync(on, self.service.device_id())
            .map_err(catalog_error)?
            .into())
    }

    /// One round of cloud sync against `base_url` (the account backend)
    /// with a Kinolune+ service token for `sync` the app got for
    /// `account_id`; every request is signed by this device's key. The app
    /// calls it when it comes to the front, after local changes, and every
    /// few minutes (SUB-012). `heard`: the last number of the open event
    /// stream, so that the round asks only for what changed (BUG-246);
    /// `None` without a stream and for the rounds that look at everything.
    /// `changed`: the files written up to that number, if the stream named
    /// them.
    pub fn cloud_sync_now(
        &self,
        base_url: String,
        account_id: String,
        service_token: String,
        heard: Option<i64>,
        changed: Option<CoreCloudChanged>,
    ) -> SyncResult<CoreCloudSync> {
        let access = CloudAccess {
            heard,
            changed: changed.and_then(cloud_changed),
            ..cloud_access(base_url, account_id, service_token)?
        };
        Ok(self
            .cloud
            .round(&self.catalog, &*self.service, access)
            .map_err(catalog_error)?
            .into())
    }

    /// SUB-051: brings this device to the others of the account, or makes
    /// room for them. Call it with Kinolune+ after the sign-in, at start and
    /// again while it answers [`CoreAccountStep::Waiting`]; a round goes
    /// next after `Joined` and `Created`. `agreed`, `alone` and `moves`
    /// answer `Ask`, `Waiting` («Других устройств нет») and `Separate`.
    pub fn account_step(
        &self,
        base_url: String,
        account_id: String,
        service_token: String,
        agreed: bool,
        alone: bool,
        moves: bool,
    ) -> SyncResult<CoreAccountStep> {
        let access = cloud_access(base_url, account_id, service_token)?;
        let wish = AccountWish {
            agreed,
            alone,
            moves,
        };
        let step = self
            .cloud
            .account(&self.catalog, &*self.service, access, wish);
        Ok(step.map_err(catalog_error)?.into())
    }

    /// Whether our backend keeps the key that lets new devices in by
    /// themselves. Off: it is erased there and the family takes a new one.
    pub fn set_account_keys(
        &self,
        base_url: String,
        account_id: String,
        service_token: String,
        on: bool,
    ) -> SyncResult<CoreAccountStep> {
        let access = cloud_access(base_url, account_id, service_token)?;
        let step = self
            .cloud
            .account_keys(&self.catalog, &*self.service, access, on);
        Ok(step.map_err(catalog_error)?.into())
    }

    /// The person signed in here or looks for the other devices: one that
    /// was removed may come back.
    pub fn account_forgive(&self) {
        self.service.account_forgive();
    }

    /// Own changes no other device has acknowledged yet (the LAN outbox):
    /// «N изменений ждут на этом устройстве» while a sync channel is down
    /// (UI-053). Folder sync has its own count in [`CoreFolderSync::pending`].
    pub fn outbox_pending(&self) -> SyncResult<i64> {
        let n = self.catalog.outbox_len().map_err(catalog_error)?;
        Ok(i64::try_from(n).unwrap_or(i64::MAX))
    }

    /// The user picks the source whose folder syncs this library with
    /// the other devices (`None` turns it off) and a first round runs at
    /// once. The choice stays until [`Self::set_folder_sync_auto`]. Works
    /// paired or not; secrets never go into the folder, a source that
    /// cannot be written only receives.
    pub fn set_folder_sync(&self, source_id: Option<i64>) -> SyncResult<CoreFolderSync> {
        self.catalog
            .set_folder_sync(source_id, self.service.device_id())
            .map_err(catalog_error)?;
        self.folder_sync_now()
    }

    /// Lets the core pick the folder itself again (SYNC-015, the default)
    /// and runs a round at once.
    pub fn set_folder_sync_auto(&self) -> SyncResult<CoreFolderSync> {
        self.catalog.set_folder_sync_auto().map_err(catalog_error)?;
        self.folder_sync_now()
    }

    /// One round of folder sync now (the app came to the foreground, the
    /// user asked). Rounds also run on their own: every second while a
    /// title plays, after a cheap look every 1.5 s in front when another
    /// device wrote, every 30 s otherwise (SYNC-014).
    pub fn folder_sync_now(&self) -> SyncResult<CoreFolderSync> {
        Ok(folder_round(&self.catalog, &*self.service)
            .map_err(catalog_error)?
            .into())
    }

    /// The app is in front (`foreground`) or not, and its network is
    /// metered (mobile data) or not: folder sync slows down in the
    /// background and on a metered network (SYNC-014). No setting.
    #[frb(sync)]
    pub fn set_app_state(&self, foreground: bool, metered: bool) {
        self.folder.set_app_state(foreground, metered);
    }

    /// This device's id.
    #[frb(sync)]
    pub fn device_id(&self) -> String {
        self.service.device_id().to_owned()
    }

    /// Fingerprint of this device's key.
    #[frb(sync)]
    pub fn fingerprint(&self) -> String {
        self.service.fingerprint()
    }

    /// Whether other devices are paired.
    #[frb(sync)]
    pub fn is_paired(&self) -> bool {
        self.service.has_devices()
    }

    /// Whether sync runs.
    #[frb(sync)]
    pub fn is_running(&self) -> bool {
        self.service.is_running()
    }

    /// The family, this device first; empty before the first pairing.
    #[frb(sync)]
    pub fn devices(&self) -> Vec<CoreSyncDevice> {
        self.service.devices().into_iter().map(Into::into).collect()
    }

    /// Starts sync if paired; returns whether it runs.
    pub fn start(&self) -> SyncResult<bool> {
        Ok(self.service.start()?)
    }

    /// Stops sync (until [`start`](Self::start)).
    pub fn stop(&self) {
        self.service.stop();
    }

    /// `host:port` of the running sync node, if any.
    #[frb(sync)]
    pub fn sync_addr(&self) -> Option<String> {
        self.service.sync_addr().map(|a| a.to_string())
    }

    /// A device at a known `host:port` (when mDNS cannot see it; tests).
    #[frb(sync)]
    pub fn peer_up(
        &self,
        device_id: String,
        device_class: CoreDeviceClass,
        addr: String,
    ) -> SyncResult<()> {
        let addr: SocketAddr = addr.parse().map_err(|_| CoreSyncError {
            code: "invalid".into(),
            message: "address is not host:port".into(),
        })?;
        self.service.peer_up(&device_id, device_class.into(), addr);
        Ok(())
    }

    /// Sends queued changes now.
    #[frb(sync)]
    pub fn flush(&self) {
        self.service.flush();
    }

    /// Opens an invitation (5 minutes, 5 attempts) for another device.
    pub fn invite(&self) -> SyncResult<CoreSyncInvite> {
        self.found_family()?;
        let invite = self.service.invite()?;
        Ok(CoreSyncInvite {
            code: invite.code,
            qr: invite.qr,
            expires_ms: i64::try_from(invite.expires_ms).unwrap_or(i64::MAX),
        })
    }

    /// Closes the open invitation.
    pub fn cancel_invite(&self) {
        self.service.cancel_invite();
    }

    /// Joins the family of the device that shows `input`: a scanned QR
    /// code or the typed 6-digit code. Returns that device.
    pub fn join(&self, input: String) -> SyncResult<CoreSyncDevice> {
        // The default profile takes the family's, not the other way.
        self.catalog
            .adopt_family_profiles()
            .map_err(catalog_error)?;
        Ok(self.service.join(&input)?.into())
    }

    /// Connects the user's own server (SYNC-023): its device id, the
    /// address and the pinned certificate of the source, and the code of an
    /// invitation the owner opened
    /// ([`CoreServerAdmin::device_invite`](crate::api::server_admin::CoreServerAdmin::device_invite)).
    /// Alone, this device joins the server's family; with other devices the
    /// server joins theirs. For a server of the family only the address is
    /// kept. `server_in_use`: both have devices of their own. `insecure`: a
    /// server without TLS that is not on this device.
    pub fn connect_server(
        &self,
        server_id: String,
        address: String,
        fingerprint: Option<String>,
        code: String,
    ) -> SyncResult<CoreSyncDevice> {
        let address = ServerAddress::parse(&address, fingerprint.as_deref()).ok_or_else(|| {
            CoreSyncError {
                code: "not_found".into(),
                message: "not an address of a server".into(),
            }
        })?;
        // Alone, this device joins the server's family: its first profile
        // waits for the family's, as in `join`.
        let joins = !self.service.has_devices();
        if joins {
            self.catalog
                .adopt_family_profiles()
                .map_err(catalog_error)?;
        }
        let server = self.service.connect_server(&server_id, address, &code)?;
        // Only the server and this device: nobody has a profile to give.
        if joins && self.service.devices().len() <= 2 {
            self.catalog.send_first_profile().map_err(catalog_error)?;
        }
        Ok(server.into())
    }

    /// This device lets another one in. If it has no family yet it starts
    /// one, so its first profile goes out, also after a join that did not
    /// happen. (Not undone when the join fails: another way to join may be
    /// waiting at the same time.)
    fn found_family(&self) -> SyncResult<()> {
        if !self.service.is_paired() {
            self.catalog
                .forget_adopted_profiles()
                .map_err(catalog_error)?;
        }
        Ok(())
    }

    /// A new device (SYNC-015): families whose devices it sees on the LAN,
    /// the largest first. Empty once this device has a family of its own
    /// with other devices. Call it every few seconds while the offer shows.
    pub fn families_nearby(&self) -> Vec<CoreNearbyFamily> {
        self.service
            .families_nearby()
            .into_iter()
            .map(|f| CoreNearbyFamily {
                family_id: f.family_id,
                devices: f.devices,
                shared_sources: u32::try_from(f.shared_sources).unwrap_or(u32::MAX),
                own: f.own,
            })
            .collect()
    }

    /// BUG-072: the addresses of this device's sources (without
    /// credentials). Only short hashed marks of the network ones go on the
    /// LAN, so another lone device with the same source can suggest
    /// joining. Call it when the sources change; cheap when nothing did.
    pub fn set_source_marks(&self, addresses: Vec<String>) {
        self.service.set_source_marks(&addresses);
    }

    /// A new device (SYNC-015): asks to join `family_id` without a code.
    /// Every trusted device of that family shows the request with this
    /// device's name and the same short code.
    pub fn join_ask(&self, family_id: String) -> SyncResult<CoreJoinAsk> {
        let shown = self.service.join_ask(&family_id)?;
        Ok(CoreJoinAsk {
            family_id: shown.family_id,
            short_code: shown.short_code,
            expires_ms: i64::try_from(shown.expires_ms).unwrap_or(i64::MAX),
        })
    }

    /// A new device (SYNC-015): waits up to `timeout_ms` for a trusted
    /// device to allow the request and joins; returns the device that let
    /// it in. `None`: not yet, call again while the request shows. Profiles
    /// and progress come over sync from then on.
    pub fn join_ask_wait(&self, timeout_ms: u32) -> SyncResult<Option<CoreSyncDevice>> {
        // The fresh default profile takes the family's, not the other way.
        self.catalog
            .adopt_family_profiles()
            .map_err(catalog_error)?;
        Ok(self
            .service
            .join_ask_wait(Duration::from_millis(u64::from(timeout_ms)), None)?
            .map(Into::into))
    }

    /// A new device (SYNC-015): withdraws its request.
    pub fn join_ask_cancel(&self) {
        self.service.join_ask_cancel();
    }

    /// A new device (BUG-043): the short code of its request once a
    /// trusted device answered it (a second or so after `join_ask`).
    #[frb(sync)]
    pub fn join_ask_code(&self) -> Option<String> {
        self.service.join_ask_code()
    }

    /// The same for the four pictures (SUB-043); `None` while nobody
    /// answered and with an older build there: `join_ask_code` then.
    #[frb(sync)]
    pub fn join_ask_pictures(&self) -> Option<Vec<u8>> {
        self.service.join_ask_pictures().map(|p| p.to_vec())
    }

    /// A trusted device (SYNC-015): new devices asking to join now.
    pub fn join_requests(&self) -> Vec<CoreJoinRequest> {
        self.service
            .join_requests()
            .into_iter()
            .map(Into::into)
            .collect()
    }

    /// A trusted device (SYNC-015): «Разрешить» — the device of
    /// `request_id` joins; [`CoreSyncEventKind::Paired`] tells when.
    pub fn join_allow(&self, request_id: String) -> SyncResult<()> {
        self.found_family()?;
        Ok(self.service.join_allow(&request_id)?)
    }

    /// SUB-043: the id of the account the user is signed in to, `None` after
    /// signing out. Call it at start and when it changes. It stays on the
    /// device: only a salted mark goes into the announcements at home.
    pub fn set_account(&self, account_id: Option<String>) -> SyncResult<()> {
        Ok(self.service.set_account(account_id.as_deref())?)
    }

    /// SUB-043, a new device after signing in: looks for the others of the
    /// account and asks them to let it in. `no_account` before
    /// [`Self::set_account`], `already_paired` when it has others.
    pub fn find_own(&self) -> SyncResult<()> {
        self.service.find_own()?;
        // The fresh default profile takes the family's, not the other way.
        self.catalog
            .adopt_family_profiles()
            .map_err(catalog_error)?;
        Ok(())
    }

    /// Goes on for up to `timeout_ms`, sooner when there is something else
    /// to show. Call it in a loop while the screen shows. `expired`: not
    /// looking (any more).
    pub fn find_own_step(&self, timeout_ms: u32) -> SyncResult<CoreOwnSearch> {
        let timeout = Duration::from_millis(u64::from(timeout_ms));
        Ok(self.service.find_own_step(timeout, None)?.into())
    }

    /// Two families answered: ask `family_id`.
    pub fn find_own_choose(&self, family_id: String) {
        self.service.find_own_choose(&family_id);
    }

    /// Away from home: «Да, одинаковые».
    pub fn find_own_confirm(&self) {
        self.service.find_own_confirm();
    }

    /// Anew: «Спросить снова», or «Нет» to the pictures.
    pub fn find_own_again(&self) -> SyncResult<()> {
        Ok(self.service.find_own_again()?)
    }

    /// The user left the screen.
    pub fn find_own_stop(&self) {
        self.service.find_own_stop();
    }

    /// `event: join` of the event stream (SUB-043), its JSON; also on a
    /// device without a family. `false`: not taken.
    pub fn join_away_frame(&self, frame: String) -> bool {
        self.service.join_away_frame(&frame)
    }

    /// Devices that joined and the user was not told of on this one.
    pub fn new_devices(&self) -> Vec<CoreNewDevice> {
        let new = self.service.new_devices().into_iter();
        new.map(|d| CoreNewDevice {
            device_id: d.device_id,
            name: d.name,
            kind: d.kind,
            added_ms: ms(d.added_ms),
            let_in_by: d.let_in_by,
        })
        .collect()
    }

    /// «Понятно» about `device_id`. («Это не я» is [`Self::unpair`].)
    pub fn new_device_seen(&self, device_id: String) {
        self.service.new_device_seen(&device_id);
    }

    /// «Настройки → Устройства → Отклонённые».
    pub fn refused_devices(&self) -> Vec<CoreRefusedDevice> {
        let refused = self.service.refused_devices().into_iter();
        refused
            .map(|d| CoreRefusedDevice {
                key: d.key,
                name: d.name,
                kind: d.kind,
                at_ms: ms(d.at_ms),
            })
            .collect()
    }

    /// Lets the refused device with `key` ask again.
    pub fn forgive_device(&self, key: String) -> SyncResult<()> {
        Ok(self.service.forgive_device(&key)?)
    }

    /// Sources of this device the family removed before it joined: «Убрать
    /// и здесь» is the ordinary removal, «Оставить» [`Self::keep_source_here`].
    pub fn sources_left_here(&self) -> SyncResult<Vec<CoreLeftSource>> {
        let left = self.catalog.sources_left_here().map_err(catalog_error)?;
        Ok(left
            .into_iter()
            .map(|(source_id, name)| CoreLeftSource { source_id, name })
            .collect())
    }

    /// Source `source_id` stays on this device only.
    pub fn keep_source_here(&self, source_id: i64) -> SyncResult<()> {
        self.catalog
            .keep_source_here(source_id)
            .map_err(catalog_error)
    }

    /// Cloud sync goes on by itself when `signed_in`, with Kinolune+ and
    /// another device in the family, unless the user ever switched it off.
    /// Call it at start, after a join and when the subscription changes, and
    /// tell the user what it returns.
    pub fn cloud_by_itself(&self, signed_in: bool) -> SyncResult<CoreCloudNews> {
        use pa_runtime::{Entitlements as _, Feature};
        let may = signed_in
            && self.service.is_paired()
            && super::entitlements::AppEntitlements.allows(Feature::CloudSync);
        let news = self
            .catalog
            .cloud_by_itself(may, self.service.device_id())
            .map_err(catalog_error)?;
        Ok(match news {
            CloudNews::None => CoreCloudNews::None,
            CloudNews::TurnedOn => CoreCloudNews::TurnedOn,
            CloudNews::Ask => CoreCloudNews::Ask,
        })
    }

    /// «Передать источники и пароли»: the network sources of this device go
    /// to the family with their passwords, sealed. Returns how many were
    /// switched on.
    pub fn share_sources(&self) -> SyncResult<i64> {
        let n = self.catalog.share_sources().map_err(io)?;
        Ok(i64::try_from(n).unwrap_or(i64::MAX))
    }

    /// A trusted device (SYNC-015): «Нет, не я» — the device is told so and
    /// not shown again on any device of the family until
    /// [`Self::forgive_device`] (SUB-043).
    pub fn join_decline(&self, request_id: String) {
        self.service.join_decline(&request_id);
    }

    /// The source manager of this library with the secret store of its
    /// passwords (UI-046).
    fn setup_sources(&self) -> SyncResult<pa_sources::SourceManager> {
        let secrets = self.catalog.source_secrets().ok_or_else(|| CoreSyncError {
            code: "secrets".into(),
            message: "no secret store for source passwords".into(),
        })?;
        pa_sources::SourceManager::open(self.catalog.path(), secrets).map_err(io)
    }

    /// A new device (UI-046): a fresh one-time code and the QR code to show
    /// as «Перенести настройки с телефона». Fails with `already_paired`
    /// once this device has a family.
    pub fn setup_offer(&self) -> SyncResult<CoreSetupOffer> {
        let offer = self.service.setup_offer()?;
        Ok(CoreSetupOffer {
            code: offer.code,
            qr: offer.qr,
        })
    }

    /// A new device (UI-046): waits up to `timeout_ms` for a phone that
    /// scanned the code of [`setup_offer`](Self::setup_offer), joins its
    /// family and adds what it sent: sources with their passwords (into
    /// this device's secret store only) and the settings (returned for the
    /// app). Profiles, PIN locks as hashes, come over sync. `None`: no
    /// phone yet, call again while the code is shown.
    pub fn setup_wait(&self, timeout_ms: u32) -> SyncResult<Option<CoreSetupReceived>> {
        // The fresh default profile takes the phone's, not the other way.
        self.catalog
            .adopt_family_profiles()
            .map_err(catalog_error)?;
        let Some(received) = self
            .service
            .setup_wait(Duration::from_millis(u64::from(timeout_ms)), None)?
        else {
            return Ok(None);
        };
        let mut out = CoreSetupReceived {
            device_name: received.inviter.name.clone(),
            bundle: false,
            sources_added: 0,
            sources_updated: 0,
            settings_json: "{}".into(),
        };
        if let Some(bytes) = &received.bundle {
            let bundle = pa_sources::setup::SetupBundle::from_json(bytes).map_err(io)?;
            let report = self
                .setup_sources()?
                .import_setup(&bundle.sources)
                .map_err(io)?;
            crate::shared::sources_changed(self.catalog.path());
            out.bundle = true;
            out.sources_added = report.added;
            out.sources_updated = report.updated;
            out.settings_json = serde_json::to_string(&bundle.settings).map_err(io)?;
        }
        Ok(Some(out))
    }

    /// Withdraws the offer of [`setup_offer`](Self::setup_offer).
    pub fn setup_cancel(&self) {
        self.service.setup_cancel();
    }

    /// A phone (UI-046): sets up the new device that shows `request` (its
    /// scanned QR code or typed 6 digits). Opens an invitation with that
    /// code; the new device that joins gets this device's sources with
    /// their passwords and `settings_json` (a JSON object of strings),
    /// sealed with the family key. [`CoreSyncEventKind::Paired`] tells when
    /// it joined; [`cancel_invite`](Self::cancel_invite) withdraws it.
    pub fn setup_send(&self, request: String, settings_json: String) -> SyncResult<CoreSyncInvite> {
        let settings: std::collections::BTreeMap<String, String> =
            serde_json::from_str(&settings_json).map_err(|_| CoreSyncError {
                code: "invalid".into(),
                message: "settings are not a JSON object of strings".into(),
            })?;
        let sources = self.setup_sources()?.export_setup().map_err(io)?;
        let bundle = pa_sources::setup::SetupBundle::new(sources, settings);
        let json = pa_catalog::pa_sync::setup::Zeroizing::new(bundle.to_json().map_err(io)?);
        self.found_family()?;
        let invite = self.service.invite_setup(&request, json)?;
        Ok(CoreSyncInvite {
            code: invite.code,
            qr: invite.qr,
            expires_ms: i64::try_from(invite.expires_ms).unwrap_or(i64::MAX),
        })
    }

    /// Removes a device from the family; this device's id leaves the
    /// family.
    pub fn unpair(&self, device_id: String) -> SyncResult<()> {
        Ok(self.service.unpair(&device_id)?)
    }

    /// Events until the service is dropped or `core_stream_close(id)`
    /// (BUG-008): `pb.*` of other profiles are left out. `id` comes from
    /// `core_stream_next_id`; in Dart use `CoreSync.events()` of pa_core.
    /// Sync: the subscription exists when this returns.
    #[frb(sync)]
    pub fn events_listen(&self, id: i64, sink: StreamSink<CoreSyncEvent>) {
        let rx = self.service.subscribe();
        let catalog = Arc::clone(&self.catalog);
        let sink = crate::streams::Closable::open(id, sink);
        std::thread::Builder::new()
            .name("pa-sync-events".into())
            .spawn(move || {
                let app_event = app_events(&catalog);
                while let Some(event) = sink.recv(&rx) {
                    let Some(event) = app_event(event) else {
                        continue;
                    };
                    if !sink.send(|s| s.add(event).is_ok()) {
                        return;
                    }
                }
            })
            .map(drop)
            .unwrap_or_default();
    }

    /// Asks the family for input into a focused text field of this
    /// device (UI-027): a phone opens its input sheet. `text` is what the
    /// field holds (not sent for a `secret` field). Returns the session
    /// id, or `None` while sync does not run.
    pub fn input_request(
        &self,
        field: CoreInputField,
        label: Option<String>,
        secret: bool,
        text: String,
    ) -> SyncResult<Option<String>> {
        Ok(self.service.input_request(&InputRequest {
            field: field.into(),
            label,
            secret,
            text,
        })?)
    }

    /// Sends a frame of the input `session` to the device `to` (`None`:
    /// every device): `Open`, `Text`/`Submit` with the whole `text`, or
    /// `Cancel`. The text goes sealed; `secret` marks a password. A no-op
    /// while sync does not run.
    pub fn input_send(
        &self,
        session: String,
        to: Option<String>,
        action: CoreInputAction,
        text: Option<String>,
        secret: bool,
    ) -> SyncResult<()> {
        Ok(self.service.input_send(
            &session,
            to.as_deref(),
            action.into(),
            text.as_deref(),
            secret,
        )?)
    }

    /// Hands music to the device `to` (MUS-015): with `queue` (the app's
    /// queue JSON, sealed with the family key) a push — `to` plays it and
    /// this device pauses; without, a pull — `to` answers with its queue.
    /// `session` answers a pull with its id. Returns the session id, or
    /// `None` while sync does not run.
    pub fn music_send(
        &self,
        to: String,
        queue: Option<String>,
        session: Option<String>,
    ) -> SyncResult<Option<String>> {
        let action = if queue.is_some() {
            MusicAction::Push
        } else {
            MusicAction::Pull
        };
        Ok(self
            .service
            .music_send(&to, action, queue.as_deref(), session.as_deref())?)
    }

    /// Tells the family which Twitch stream this device plays (TWI-038):
    /// `state` is the app's JSON (sealed with the family key on the way),
    /// `to` one device or, `None`, all. Resend `Watching` every 10 s while
    /// the stream plays. `false` while sync does not run.
    pub fn twitch_watch_send(
        &self,
        action: CoreTwitchWatchAction,
        to: Option<String>,
        state: String,
    ) -> SyncResult<bool> {
        Ok(self
            .service
            .twitch_watch_send(action.into(), to.as_deref(), &state)?)
    }

    /// The profile that plays here, as other devices know it: a remote
    /// (UI-050) shows only what its own profile watches.
    pub fn sync_profile(&self) -> SyncResult<String> {
        self.catalog.sync_profile().map_err(io)
    }

    /// The synced key and the aliases of a film or an episode (EXT-005):
    /// another device finds its own copy by them ([`Self::item_by_keys`]).
    /// `None`: a show, a track, a Twitch video, or no key yet (the file is
    /// not fingerprinted).
    pub fn item_keys(&self, item_id: String) -> SyncResult<Option<CoreItemKeys>> {
        let Ok(item @ (ItemRef::Movie(_) | ItemRef::Episode(_))) = item_id.parse::<ItemRef>()
        else {
            return Ok(None);
        };
        let keys = self.catalog.sync_keys(item).map_err(io)?;
        Ok(keys.map(|k| CoreItemKeys {
            key: k.key.to_string(),
            aliases: k.alias_texts(),
        }))
    }

    /// The film or episode of this library that another device named by its
    /// keys (EXT-005); `None` when it is not here, its file is missing or
    /// the active profile may not see it.
    pub fn item_by_keys(&self, key: String, aliases: Vec<String>) -> SyncResult<Option<String>> {
        let Ok(key) = key.parse::<MediaKey>() else {
            return Ok(None);
        };
        let item = self.catalog.title_for_keys(&key, &aliases).map_err(io)?;
        Ok(item.map(|i| i.to_string()))
    }

    /// Changes when the library file is made anew (EXT-005): whoever keeps
    /// item ids outside the app drops them then.
    pub fn library_id(&self) -> SyncResult<String> {
        self.catalog.library_id().map_err(io)
    }

    /// A remote for another device (UI-050): `State` and `Ended` tell the
    /// family what this device's player does (`to`: `None`), `Command` goes
    /// to the device `to`. `body` is the app's JSON, sealed with the family
    /// key on the way. Who is not at home gets it as
    /// [`CoreSyncEventKind::RemoteAway`] (SUB-039). `false`: no way out.
    pub fn remote_send(
        &self,
        action: CoreRemoteAction,
        to: Option<String>,
        body: String,
    ) -> SyncResult<bool> {
        Ok(self
            .service
            .remote_send(action.into(), to.as_deref(), &body)?)
    }

    /// The other devices of the account that hold its event stream now
    /// (`event: here`, SUB-039); empty when the stream of this app ended.
    #[frb(sync)]
    pub fn remote_away_here(&self, devices: Vec<String>) {
        self.service.away_here(devices);
    }

    /// A frame of the event stream (`event: remote`, its JSON). It is
    /// checked as one from home and comes as [`CoreSyncEventKind::Remote`];
    /// `false`: not taken.
    #[frb(sync)]
    pub fn remote_away_frame(&self, frame: String) -> bool {
        self.service.away_frame(&frame)
    }

    /// Reports a library upload of this device (LIB-028), as often as the
    /// upload callback runs: the core sends it to the family at 10 Hz
    /// while another device shows its card, else once a second, a new
    /// state at once. Cheap; works while sync is off too.
    #[frb(sync)]
    pub fn upload_report(&self, upload_id: String, state: CoreUploadState, done: i64, size: i64) {
        let n = |v: i64| u64::try_from(v).unwrap_or(0);
        self.service
            .upload_report(&upload_id, state.into(), n(done), n(size));
    }

    /// This app shows upload cards now (`true`: a library or «Загрузки»
    /// screen with a card is open) or no longer: the uploading devices go
    /// to 10 Hz while somebody watches.
    #[frb(sync)]
    pub fn upload_watch(&self, on: bool) {
        self.service.upload_watch(on);
    }

    /// Asks device `to` to cancel its uploads `ids` (the source device or
    /// an administrator cancels).
    pub fn upload_cancel(&self, to: String, ids: Vec<String>) -> SyncResult<()> {
        Ok(self.service.upload_cancel(&to, ids)?)
    }

    /// Live progress of the other devices' uploads now.
    #[frb(sync)]
    pub fn uploads(&self) -> Vec<CoreUploadTick> {
        let n = |v: u64| i64::try_from(v).unwrap_or(i64::MAX);
        self.service
            .uploads()
            .into_iter()
            .map(|u| CoreUploadTick {
                upload_id: u.tick.id,
                device_id: u.device,
                state: u.tick.state.into(),
                done: n(u.tick.done),
                size: n(u.tick.size),
                rate: n(u.tick.rate),
            })
            .collect()
    }

    /// Heartbeat of the playback session (SYNC-003): every second while
    /// playing (SYNC-014) and at once on pause, seek, stop and going to the
    /// background. Ephemeral: nothing is stored. `false` if the item has no
    /// synced key yet or sync does not run.
    pub fn heartbeat(
        &self,
        item_id: String,
        position_ms: i64,
        duration_ms: i64,
        state: CorePlayState,
    ) -> SyncResult<bool> {
        // SYNC-014: the folder gets the position every second while a
        // title plays, at once on pause and stop.
        self.folder
            .heartbeat(matches!(state, CorePlayState::Playing));
        if !self.service.is_running() {
            return Ok(false);
        }
        let Some((profile, keys)) = self.key(&item_id)? else {
            return Ok(false);
        };
        self.service.heartbeat_keys(
            &profile,
            &keys,
            u64::try_from(position_ms).unwrap_or(0),
            u64::try_from(duration_ms).ok().filter(|d| *d > 0),
            state.into(),
        )?;
        Ok(true)
    }

    /// This device starts playing the item: the other devices of the
    /// profile pause it (`pb.takeover`, if their setting allows).
    pub fn start_playing(&self, item_id: String) -> SyncResult<bool> {
        if !self.service.is_running() {
            return Ok(false);
        }
        let Some((profile, keys)) = self.key(&item_id)? else {
            return Ok(false);
        };
        self.service.start_playing_keys(&profile, &keys)?;
        Ok(true)
    }

    /// Where the item continues: first pulls from the hub for at most
    /// `timeout_ms` (500–800 ms before playing; 0 skips the pull), then
    /// takes the newest point by HLC of the stored progress (with the
    /// others' `progress.upsert`) and the last heartbeat of another device.
    /// `None` if there is neither (or the item was finished last).
    pub fn resume_hint(
        &self,
        item_id: String,
        timeout_ms: u32,
    ) -> SyncResult<Option<CoreResumeHint>> {
        let twitch = twitch_vod_key(&item_id);
        let item = item_id.parse::<ItemRef>().ok();
        if twitch.is_none() && item.is_none() {
            return Ok(None);
        }
        if timeout_ms > 0 {
            self.quick_pull(Duration::from_millis(u64::from(timeout_ms)));
        }
        let local = match (&twitch, item) {
            (Some(key), _) => self.catalog.resume_point_for_key(key).map_err(io)?,
            (None, Some(item)) => self.catalog.resume_point(item).map_err(io)?,
            (None, None) => None,
        };
        // Another device's heartbeat may name the title by another key and
        // be of another version (SYNC-004).
        let local_duration = match item {
            Some(item) => self.catalog.local_duration_ms(item).map_err(io)?,
            None => None,
        };
        let remote = match self.key(&item_id)? {
            Some((profile, keys)) => self
                .service
                .remote_playback_keys(&profile, &keys)
                .map(|u| ResumePoint::from_update(&u).for_version(local_duration)),
            None => None,
        };
        let Some(point) = handoff::newest(local.into_iter().chain(remote)) else {
            return Ok(None);
        };
        let me = self.service.device_id();
        let device_id = point.device().to_owned();
        Ok(Some(CoreResumeHint {
            // Remote stamps are on the cluster time (SYNC-018).
            position_ms: ms(point.position_at(pa_catalog::pa_sync::skew::cluster_ms())),
            duration_ms: point.duration_ms.map_or(0, ms),
            device_name: self.name_of(&device_id),
            remote: device_id != me && device_id != LOCAL_DEVICE_ID,
            playing: point.state == Some(PlayState::Playing),
            stamp_ms: ms(point.stamp.wall_ms),
            stamp_counter: point.stamp.counter,
            device_id,
        }))
    }

    /// Pulls the newest changes before a title starts (SYNC-014): from the
    /// LAN hub and, at the same time, one round of folder sync; waits at
    /// most `timeout` for both. A round that takes longer finishes in the
    /// background.
    fn quick_pull(&self, timeout: Duration) {
        let started = Instant::now();
        let folder = match self.catalog.folder_sync_status() {
            Ok(s) if s.source_id.is_some() => {
                let (tx, rx) = std::sync::mpsc::channel();
                let (catalog, service) = (Arc::clone(&self.catalog), Arc::clone(&self.service));
                std::thread::Builder::new()
                    .name("pa-sync-pull".into())
                    .spawn(move || {
                        let _ = folder_round(&catalog, &*service);
                        let _ = tx.send(());
                    })
                    .ok()
                    .map(|_| rx)
            }
            _ => None,
        };
        if self.service.is_running() {
            self.service.refresh(timeout);
        }
        if let Some(rx) = folder {
            let _ = rx.recv_timeout(timeout.saturating_sub(started.elapsed()));
        }
    }

    /// Titles other devices of the family play right now, newest first
    /// (the "Continue on this device" banner).
    pub fn playing_elsewhere(&self) -> SyncResult<Vec<CoreRemotePlayback>> {
        let profile = self.catalog.sync_profile().map_err(io)?;
        let now = pa_catalog::pa_sync::skew::cluster_ms();
        Ok(self
            .service
            .playing_elsewhere()
            .into_iter()
            .filter(|u| u.profile == profile)
            .map(|u| self.remote(&u, now))
            .collect())
    }

    fn remote(&self, u: &PlaybackUpdate, now: u64) -> CoreRemotePlayback {
        let point = ResumePoint::from_update(u);
        CoreRemotePlayback {
            item_id: app_item_id(&self.catalog, &u.key, &u.aliases),
            device_name: self.name_of(&u.hlc.device),
            device_id: u.hlc.device.clone(),
            position_ms: ms(point.position_at(now)),
            duration_ms: u.duration_ms.map_or(0, ms),
            stamp_ms: ms(u.hlc.wall_ms),
        }
    }

    fn name_of(&self, device_id: &str) -> Option<String> {
        self.service
            .devices()
            .into_iter()
            .find(|d| d.device_id == device_id)
            .map(|d| d.name)
    }

    /// Profile and synced keys (SYNC-004: the key and its aliases) of a
    /// library item; `None` while it has no stable key yet (file not
    /// fingerprinted).
    fn key(&self, item_id: &str) -> SyncResult<Option<(String, ItemKeys)>> {
        if let Some(key) = twitch_vod_key(item_id) {
            return Ok(Some((
                self.catalog.sync_profile().map_err(io)?,
                ItemKeys::single(key),
            )));
        }
        let Ok(item) = item_id.parse::<ItemRef>() else {
            return Ok(None);
        };
        let Some(keys) = self.catalog.sync_keys(item).map_err(io)? else {
            return Ok(None);
        };
        Ok(Some((self.catalog.sync_profile().map_err(io)?, keys)))
    }
}

#[cfg(test)]
mod tests {
    use pa_catalog::ProfileSettings;
    use pa_catalog::pa_sync::hlc::{Hlc, system_ms};
    use pa_catalog::pa_sync::proto::Takeover;

    use super::*;

    /// SYNC-025: a size that makes no sense is no empty file.
    #[test]
    fn names_with_a_negative_size_do_not_count() {
        let named = |size| CoreCloudChanged {
            since: 4,
            files: vec![CoreCloudFile {
                path: "a".into(),
                size,
                updated_ms: 9,
            }],
        };
        assert_eq!(cloud_changed(named(7)).unwrap().files[0].size, 7);
        assert_eq!(cloud_changed(named(-1)), None);
    }

    fn device(dir: &Path, nas: &Path, name: &str) -> (CoreLibrary, CoreSync, i64) {
        let lib =
            CoreLibrary::open(dir.join(format!("{name}.db")).to_string_lossy().into()).unwrap();
        let src = lib
            .add_source(
                None,
                "local".into(),
                "NAS".into(),
                nas.to_string_lossy().into(),
                None,
            )
            .unwrap();
        let sync = CoreSync::open(
            &lib,
            CoreSyncConfig {
                data_dir: dir.join(format!("{name}-sync")).to_string_lossy().into(),
                device_name: name.into(),
                device_class: CoreDeviceClass::Desktop,
                secrets_dir: Some(dir.join(format!("{name}-secrets")).to_string_lossy().into()),
                loopback: true,
            },
        )
        .unwrap();
        (lib, sync, src.id)
    }

    /// Pairs `a` and `b` (BUG-040: a folder moves ops only within a
    /// family) and stops the LAN, so only the folder carries the changes.
    fn pair(a: &CoreSync, b: &CoreSync) {
        let invite = a.invite().unwrap();
        b.join(invite.qr).unwrap();
        let start = Instant::now();
        while !(a.is_paired() && b.is_paired()) {
            assert!(start.elapsed() < Duration::from_secs(20), "not paired");
            std::thread::sleep(Duration::from_millis(50));
        }
        a.stop();
        b.stop();
    }

    #[test]
    fn a_picked_folder_syncs_paired_devices() {
        let dir = tempfile::tempdir().unwrap();
        let nas = dir.path().join("nas");
        std::fs::create_dir_all(&nas).unwrap();
        let (_la, a, src_a) = device(dir.path(), &nas, "a");
        let (_lb, b, src_b) = device(dir.path(), &nas, "b");
        // Local folders of this device are never picked by themselves.
        let auto = a.folder_sync_now().unwrap();
        assert_eq!((auto.mode.as_str(), auto.source_id), ("auto", None));

        // Without a family the folder is kept, but no op moves (BUG-040).
        let s = a.set_folder_sync(Some(src_a)).unwrap();
        assert_eq!(
            (s.source_id, s.last_error.as_deref()),
            (Some(src_a), Some(pa_catalog::FOLDER_UNPAIRED))
        );
        pair(&a, &b);
        let s = a.folder_sync_now().unwrap();
        assert_eq!((s.source_id, s.last_error.as_deref()), (Some(src_a), None));
        assert!(s.last_sync_ms.is_some());
        let journal = nas
            .join(".kinolune/state")
            .join(format!("{}.jsonl", a.device_id()));
        assert!(journal.exists());

        let s = b.set_folder_sync(Some(src_b)).unwrap();
        assert_eq!(s.devices, 1);
        assert_eq!(a.folder_sync_now().unwrap().devices, 1);
        assert!(a.is_paired());

        assert_eq!(s.mode, "manual");
        let off = b.set_folder_sync(None).unwrap();
        assert_eq!((off.mode.as_str(), off.source_id), ("off", None));
        assert_eq!(b.set_folder_sync(Some(9999)).unwrap_err().code, "not_found");
        let auto = b.set_folder_sync_auto().unwrap();
        assert_eq!((auto.mode.as_str(), auto.source_id), ("auto", None));
    }

    /// EXT-005: the key of a film on one device names it on another one,
    /// where it has another id; only films and episodes travel.
    #[test]
    fn a_film_is_found_by_the_keys_of_another_device() {
        let dir = tempfile::tempdir().unwrap();
        let film = |folder: &str, name: &str, seed: u8| {
            let path = dir.path().join(folder).join(name);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, vec![seed; 150_000]).unwrap();
        };
        film("nas-a", "Birch Lane (2002)/Birch Lane (2002).mkv", 7);
        film("nas-b", "Amber Road (2001)/Amber Road (2001).mkv", 8);
        film("nas-b", "Films/Birch Lane (2002).mkv", 7);
        let (_la, a, _) = device(dir.path(), &dir.path().join("nas-a"), "a");
        let (_lb, b, _) = device(dir.path(), &dir.path().join("nas-b"), "b");
        let find = |sync: &CoreSync, title: &str| {
            let movies = sync.catalog.movies().unwrap();
            let found = movies.iter().find(|m| m.title == title);
            found.expect("scanned").id.to_string()
        };
        for sync in [&a, &b] {
            sync.catalog
                .scan(None, &pa_catalog::CancelToken::new(), &mut |_| {})
                .unwrap();
        }
        let keys = a.item_keys(find(&a, "Birch Lane")).unwrap().expect("a key");
        assert_eq!(
            b.item_by_keys(keys.key.clone(), keys.aliases.clone())
                .unwrap(),
            Some(find(&b, "Birch Lane"))
        );
        let other = b.item_keys(find(&b, "Amber Road")).unwrap().expect("a key");
        assert_eq!(a.item_by_keys(other.key, other.aliases).unwrap(), None);

        for id in ["s1", "t1", VOD, "m999999", "", "junk"] {
            assert_eq!(a.item_keys(id.into()).unwrap(), None, "{id}");
        }
        for key in [VOD, "", "junk", "tmdb:movie:x"] {
            assert_eq!(a.item_by_keys(key.into(), vec![]).unwrap(), None, "{key}");
        }
        let id = a.library_id().unwrap();
        assert!(!id.is_empty());
        assert_eq!(a.library_id().unwrap(), id);
    }

    const VOD: &str = "twitch:vod:14014";

    fn position(sync: &CoreSync) -> Option<i64> {
        sync.resume_hint(VOD.into(), 0)
            .unwrap()
            .map(|h| h.position_ms)
    }

    /// SYNC-014 (ADR-0137): while a title plays on one device, another
    /// device in front sees its position through a local folder in under
    /// three seconds, without the LAN and without "sync now" (paired:
    /// BUG-040).
    #[test]
    fn a_playing_position_crosses_the_folder_within_three_seconds() {
        let dir = tempfile::tempdir().unwrap();
        let nas = dir.path().join("nas");
        std::fs::create_dir_all(&nas).unwrap();
        let (la, a, src_a) = device(dir.path(), &nas, "a");
        let (_lb, b, src_b) = device(dir.path(), &nas, "b");
        pair(&a, &b);
        a.set_folder_sync(Some(src_a)).unwrap();
        b.set_folder_sync(Some(src_b)).unwrap();
        // The loops start 3 s after the app (`folder_loop::FIRST`).
        std::thread::sleep(pa_catalog::folder_loop::FIRST + Duration::from_millis(200));
        let mut worst = Duration::ZERO;
        for second in 1..=4i64 {
            let pos = 600_000 + second * 1_000;
            let start = Instant::now();
            // What the player does every second: save, then the heartbeat.
            assert!(
                la.save_progress(VOD.into(), pos, 3_600_000, ms(system_ms()), false)
                    .unwrap()
            );
            a.heartbeat(VOD.into(), pos, 3_600_000, CorePlayState::Playing)
                .unwrap();
            while position(&b) != Some(pos) {
                assert!(
                    start.elapsed() < Duration::from_secs(3),
                    "{pos} took over 3 s"
                );
                std::thread::sleep(Duration::from_millis(20));
            }
            worst = worst.max(start.elapsed());
            std::thread::sleep(Duration::from_secs(1).saturating_sub(start.elapsed()));
        }
        println!("worst folder progress latency: {worst:?}");
    }

    /// Before a title starts, a short pull reads the folder too: the newest
    /// position of another device is there even when the regular rounds
    /// are far off (background: every 30 s).
    #[test]
    fn the_quick_pull_before_play_reads_the_folder() {
        let dir = tempfile::tempdir().unwrap();
        let nas = dir.path().join("nas");
        std::fs::create_dir_all(&nas).unwrap();
        let (la, a, src_a) = device(dir.path(), &nas, "a");
        let (_lb, b, src_b) = device(dir.path(), &nas, "b");
        pair(&a, &b);
        b.set_app_state(false, false);
        a.set_folder_sync(Some(src_a)).unwrap();
        b.set_folder_sync(Some(src_b)).unwrap();
        // b's first regular round (3 s after start) is behind us.
        std::thread::sleep(Duration::from_millis(3_500));
        la.save_progress(VOD.into(), 1_234_000, 3_600_000, ms(system_ms()), false)
            .unwrap();
        a.folder_sync_now().unwrap();
        assert_eq!(position(&b), None, "no round ran on b");
        let start = Instant::now();
        let hint = b.resume_hint(VOD.into(), 1_000).unwrap().expect("pulled");
        assert!(start.elapsed() < Duration::from_millis(1_200));
        assert_eq!(hint.position_ms, 1_234_000);
        assert!(hint.remote);
    }

    fn named(name: &str) -> ProfileSettings {
        ProfileSettings {
            name: name.into(),
            ..ProfileSettings::default()
        }
    }

    /// Loopback has no mDNS: tells each device where the other one is.
    fn link(a: &CoreSync, b: &CoreSync) {
        for (from, to) in [(a, b), (b, a)] {
            if let Some(addr) = from.sync_addr() {
                to.peer_up(from.device_id(), CoreDeviceClass::Desktop, addr)
                    .unwrap();
            }
        }
    }

    fn first_profile(sync: &CoreSync) -> (String, bool) {
        let all = sync.catalog.profiles().unwrap();
        let p = all.iter().find(|p| p.sync_id == "default").unwrap();
        (p.name.clone(), p.has_pin)
    }

    /// BUG-236: a new device that joins by code or QR takes the family's
    /// first profile, it does not send its own blank one over it.
    #[test]
    fn joining_by_code_keeps_the_first_profile_of_the_family() {
        let dir = tempfile::tempdir().unwrap();
        let nas = dir.path().join("nas");
        std::fs::create_dir_all(&nas).unwrap();
        let (_lp, phone, _) = device(dir.path(), &nas, "phone");
        let (_ln, pc, _) = device(dir.path(), &nas, "pc");
        let first = phone.catalog.profiles().unwrap()[0].id;
        phone
            .catalog
            .update_profile(first, &named("Mom"), None)
            .unwrap();
        phone
            .catalog
            .set_profile_pin(first, Some("1357"), None)
            .unwrap();
        let invite = phone.invite().unwrap();

        // A code that does not work leaves the profile as it was: this
        // device may still start a family of its own.
        assert_eq!(pc.join("12".into()).unwrap_err().code, "invalid_code");
        assert!(!pc.catalog.adopt_family_profiles().unwrap(), "marked");
        pc.invite().unwrap();
        assert!(pc.catalog.adopt_family_profiles().unwrap(), "unmarked");
        pc.cancel_invite();

        pc.join(invite.qr).unwrap();
        let start = Instant::now();
        // Two rounds of everything both have to say, then the verdict.
        while start.elapsed() < Duration::from_secs(4) || first_profile(&pc) != ("Mom".into(), true)
        {
            link(&phone, &pc);
            assert!(
                start.elapsed() < Duration::from_secs(20),
                "phone {:?}, pc {:?}",
                first_profile(&phone),
                first_profile(&pc)
            );
            std::thread::sleep(Duration::from_millis(50));
        }
        assert_eq!(first_profile(&phone), ("Mom".into(), true));
    }

    /// BUG-236: the other way round. The device that joins was used for
    /// months, the one that shows the code is new: the kid's limits stay.
    #[test]
    fn joining_a_blank_device_keeps_the_profile_set_up_here() {
        let dir = tempfile::tempdir().unwrap();
        let nas = dir.path().join("nas");
        std::fs::create_dir_all(&nas).unwrap();
        let (_lt, tv, _) = device(dir.path(), &nas, "tv");
        let (_lp, pc, _) = device(dir.path(), &nas, "pc");
        let kid = ProfileSettings {
            is_kid: true,
            max_age: Some(6),
            ..named("Kid")
        };
        let first = pc.catalog.profiles().unwrap()[0].id;
        pc.catalog.update_profile(first, &kid, None).unwrap();
        pc.join(tv.invite().unwrap().qr).unwrap();

        let settings = |sync: &CoreSync| {
            let all = sync.catalog.profiles().unwrap();
            ProfileSettings::of(all.iter().find(|p| p.sync_id == "default").unwrap())
        };
        let start = Instant::now();
        while start.elapsed() < Duration::from_secs(4) || settings(&tv) != kid {
            link(&tv, &pc);
            assert_eq!(settings(&pc), kid);
            assert!(
                start.elapsed() < Duration::from_secs(20),
                "{:?}",
                settings(&tv)
            );
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    /// BUG-236: after a switch the events of the new profile arrive, those
    /// of the profile the app started with do not.
    #[test]
    fn playback_events_follow_the_active_profile() {
        let dir = tempfile::tempdir().unwrap();
        let nas = dir.path().join("nas");
        std::fs::create_dir_all(&nas).unwrap();
        let (_l, pc, _) = device(dir.path(), &nas, "pc");
        let b = pc.catalog.create_profile(&named("B"), None).unwrap();
        let takeover = |profile: &str| {
            ServiceEvent::Takeover(Takeover {
                aliases: Vec::new(),
                profile: profile.into(),
                key: VOD.parse().unwrap(),
                hlc: Hlc {
                    wall_ms: system_ms(),
                    counter: 0,
                    device: "tv".into(),
                },
            })
        };
        let events = app_events(&pc.catalog);
        assert!(events(takeover("default")).is_some());
        assert!(events(takeover(&b.sync_id)).is_none());
        pc.catalog.switch_profile(b.id, None, None).unwrap();
        let event = events(takeover(&b.sync_id)).expect("the active profile");
        assert_eq!(event.item_id.as_deref(), Some(VOD));
        assert!(events(takeover("default")).is_none());
    }

    /// SUB-039: what goes to a device away from home is only what the core
    /// made ready to post, and nobody is away without Kinolune+.
    #[test]
    fn the_remote_away_from_home_waits_for_the_subscription() {
        let event = CoreSyncEvent::from(ServiceEvent::RemoteAway(r#"{"to":[]}"#.into()));
        assert_eq!(event.kind, CoreSyncEventKind::RemoteAway);
        assert_eq!(event.payload.as_deref(), Some(r#"{"to":[]}"#));

        let dir = tempfile::tempdir().unwrap();
        let nas = dir.path().join("nas");
        std::fs::create_dir_all(&nas).unwrap();
        let (_la, a, _) = device(dir.path(), &nas, "a");
        let (_lb, b, _) = device(dir.path(), &nas, "b");
        pair(&a, &b);
        a.remote_away_here(vec![b.device_id()]);
        assert!(a.devices().iter().all(|d| !d.away));
        let body = r#"{"v":1,"do":"pause"}"#.to_owned();
        let sent = a.remote_send(CoreRemoteAction::Command, Some(b.device_id()), body);
        assert!(!sent.unwrap());
        assert!(!a.remote_away_frame("{}".into()));
    }
}
