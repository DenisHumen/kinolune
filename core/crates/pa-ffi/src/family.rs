// SPDX-License-Identifier: MPL-2.0
//! Setting up an Apple TV from a phone or a computer, and the sync of the
//! family after it (TV-008).
//!
//! The protocol is the one of the Flutter app (UI-046, ADR-0151): this
//! device shows a one-time code as a QR code, the phone scans it, this
//! device joins the phone's family and gets the phone's sources with their
//! passwords, sealed with the family key. Passwords go into the secret
//! store of this device only. Profiles and progress come over the sync of
//! the family, which runs while the app is open.
//!
//! iOS and tvOS refuse raw multicast without an entitlement, so finding and
//! announcing go through the system's Bonjour: [`PlatformBrowser`] and
//! [`PlatformAnnouncer`].

use std::collections::{HashMap, VecDeque};
use std::net::{IpAddr, Ipv4Addr};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use pa_catalog as c;
use pa_catalog::cloud_rounds::{AccountStep, AccountWish, CloudAccess, CloudRounds};
use pa_catalog::folder_loop::FolderSyncer;
use pa_discovery::DeviceClass;
use pa_model::MediaKey;
use pa_sync::lan::service::{
    PlatformBonjour, ServiceConfig, ServiceError, ServiceEvent, SyncLibrary, SyncService,
};
use pa_sync::proto::PlayState;
use pa_sync::refused::RefusedDevice;
use pa_sync::remote::RemoteAction;
use pa_sync::seal::SealKey;
use pa_sync::{Op, OpId};

use crate::discovery::BrowserAdapter;
use crate::{CoreLibraryBrowser, LanDiscoveryError, PlatformBrowser};

mod away;

pub use away::FamilyAwayListener;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum FamilyError {
    /// This device has a family already.
    #[error("this device already has a family")]
    AlreadyPaired,
    /// No code is shown: [`FamilySync::setup_offer`] first.
    #[error("no setup code is shown")]
    NoOffer,
    #[error("{details}")]
    Failed { details: String },
}

impl FamilyError {
    fn failed(e: impl std::fmt::Display) -> Self {
        Self::Failed {
            details: e.to_string(),
        }
    }
}

impl From<ServiceError> for FamilyError {
    fn from(e: ServiceError) -> Self {
        match e.code {
            "already_paired" => Self::AlreadyPaired,
            "expired" => Self::NoOffer,
            _ => Self::failed(e),
        }
    }
}

type Result<T> = std::result::Result<T, FamilyError>;

/// Announces services through the system (`NetService` on Apple).
#[uniffi::export(with_foreign)]
pub trait PlatformAnnouncer: Send + Sync {
    /// Announces `instance` of `service_type` (`_alpha-sync._tcp`) at `port`
    /// of this device until [`withdraw`](Self::withdraw); the same instance
    /// again replaces its TXT record.
    fn announce(
        &self,
        service_type: String,
        instance: String,
        port: u16,
        txt: HashMap<String, String>,
    ) -> std::result::Result<(), LanDiscoveryError>;
    fn withdraw(&self, service_type: String, instance: String);
}

struct AnnouncerAdapter(Arc<dyn PlatformAnnouncer>);

impl pa_discovery::PlatformAdvertiser for AnnouncerAdapter {
    fn announce(
        &self,
        service_type: String,
        instance: String,
        port: u16,
        txt: Vec<(String, String)>,
    ) -> std::result::Result<(), String> {
        self.0
            .announce(service_type, instance, port, txt.into_iter().collect())
            .map_err(|e| e.to_string())
    }

    fn withdraw(&self, service_type: String, instance: String) {
        self.0.withdraw(service_type, instance);
    }
}

/// The code to show on the screen.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FamilySetupOffer {
    /// Six digits, for a device without a camera.
    pub code: String,
    /// Text of the QR code.
    pub qr: String,
}

/// What the phone sent.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FamilySetupReceived {
    /// The phone's name.
    pub device_name: String,
    /// The sources arrived; `false`: the devices are paired, but the parcel
    /// was lost, send it again from the phone.
    pub complete: bool,
    /// Sources added here or given their password.
    pub sources: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FamilyDevice {
    pub id: String,
    pub name: String,
    pub this_device: bool,
    pub online: bool,
    /// Not at home, but the remote reaches it (SUB-039, Kinolune+).
    pub away: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FamilyChange {
    /// Profiles, progress or sources changed: read the library again.
    Library,
    /// The list of devices or who is online.
    Devices,
    /// Own changes wait for the cloud: run
    /// [`FamilySync::cloud_sync_now`] soon (SYNC-022, SYNC-023).
    CloudPending,
}

/// Called on a core thread: return fast.
#[uniffi::export(with_foreign)]
pub trait FamilyListener: Send + Sync {
    fn on_change(&self, change: FamilyChange);
    /// `device` of the active profile started a title this library has
    /// (TV-014).
    fn on_playing_elsewhere(&self, device: String, item_id: String);
    /// A phone of the active profile pressed a key of its remote (UI-050).
    fn on_remote(&self, command: FamilyRemoteCommand);
    /// Where another device of the active profile is in a title this library
    /// has: every second while it plays, at once on pause and stop
    /// (SYNC-023). Nothing is stored: the stored progress comes on its own.
    fn on_playback(&self, playback: FamilyPlayback);
}

/// A title another device plays now (SYNC-023).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FamilyPlayback {
    pub item_id: String,
    pub position_ms: u64,
    pub duration_ms: Option<u64>,
    /// `false`: paused, buffering or stopped.
    pub playing: bool,
}

/// Sync through a folder all devices of the family reach (SYNC-007,
/// SYNC-023). The core picks the folder itself (SYNC-015).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FamilyFolder {
    /// The source with the folder; `None` while none was found.
    pub source_id: Option<i64>,
    /// End of the last round that reached the folder (Unix ms).
    pub last_sync_ms: Option<i64>,
    /// `unavailable`, `denied`, `full`, `unpaired` or `other`.
    pub last_error: Option<String>,
    /// Other devices that write into the folder.
    pub devices: u32,
}

impl From<c::FolderSyncStatus> for FamilyFolder {
    fn from(s: c::FolderSyncStatus) -> Self {
        Self {
            source_id: s.source_id,
            last_sync_ms: s.last_sync_ms,
            last_error: s.last_error,
            devices: s.devices,
        }
    }
}

/// Sync through our cloud (Kinolune+, SUB-012, SYNC-023).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FamilyCloud {
    pub enabled: bool,
    /// End of the last round that reached the cloud (Unix ms).
    pub last_sync_ms: Option<i64>,
    /// `unpaired` (no family), `denied` (no Kinolune+ or the token was
    /// refused), `unavailable`, `full` or `other`.
    pub last_error: Option<String>,
    /// Other devices of the family seen in the cloud.
    pub devices: u32,
    /// The subscription ended: the cloud is only read.
    pub read_only: bool,
    /// Own changes not in the cloud yet.
    pub pending: u64,
}

impl From<c::CloudSyncStatus> for FamilyCloud {
    fn from(s: c::CloudSyncStatus) -> Self {
        Self {
            enabled: s.enabled,
            last_sync_ms: s.last_sync_ms,
            last_error: s.last_error,
            devices: u32::try_from(s.devices).unwrap_or(u32::MAX),
            read_only: s.read_only,
            pending: s.pending,
        }
    }
}

/// What the player here does, for the remote on a phone (UI-050).
#[derive(Clone, PartialEq, uniffi::Record)]
pub struct FamilyPlaying {
    /// The movie, or the show of an episode.
    pub title: String,
    /// The episode.
    pub subtitle: Option<String>,
    /// Told only when it is `https`: a file of this device says nothing to
    /// another one.
    pub poster_url: Option<String>,
    pub position_ms: u64,
    /// 0 if unknown.
    pub duration_ms: u64,
    pub playing: bool,
    pub rate: f64,
    /// 0 to 100.
    pub volume: f64,
    /// [`FamilyRemoteCommand::Next`] works: there is a next episode
    /// (EXT-002).
    pub next: bool,
}

impl FamilyPlaying {
    /// The JSON of `clients/flutter/app/lib/remote/remote_protocol.dart`.
    fn to_json(&self, profile: &str) -> String {
        let poster = self.poster_url.as_deref();
        serde_json::json!({
            "v": 1,
            "profile": profile,
            "title": self.title,
            "subtitle": self.subtitle,
            "poster": poster.filter(|p| p.starts_with("https://")),
            "pos": self.position_ms,
            "dur": self.duration_ms,
            "playing": self.playing,
            "rate": self.rate,
            "volume": self.volume.round(),
            "next": self.next,
        })
        .to_string()
    }
}

/// A key of the remote on a phone (UI-050).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FamilyRemoteCommand {
    Play,
    Pause,
    Up,
    Down,
    Left,
    Right,
    Ok,
    Back,
    Home,
    VolumeUp,
    VolumeDown,
    /// To this position.
    Seek {
        position_ms: u64,
    },
    /// By this much, back when negative.
    Skip {
        by_ms: i64,
    },
    /// The next episode.
    Next,
    /// Play here what another device of the family plays, from its place
    /// (EXT-002). `None`: this library does not have it, or that device
    /// plays nothing now; the phone has to hear «no»
    /// ([`FamilySync::tell_playing`] with `None`).
    Take {
        item_id: Option<String>,
        /// Where that device is.
        position_ms: u64,
    },
    /// Open this title here, from its own newest place (EXT-005). The
    /// sender waits for [`FamilySync::answer`] to `ask`; a question it
    /// repeats does not come again.
    Open {
        ask: FamilyAsk,
        /// `false`: asked by another profile than the active one here.
        profile_ok: bool,
        /// `None`: this library does not have the film or episode, its file
        /// is missing, the active profile may not see it, or `profile_ok`
        /// is `false`.
        item_id: Option<String>,
    },
}

/// A question of another device: open a title here (EXT-005).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FamilyAsk {
    /// Who asks (its device id).
    pub device: String,
    /// The id it gave the question; the same for every repeat.
    pub id: String,
}

impl FamilyAsk {
    /// `None`: a question without an id cannot be answered.
    fn from_json(j: &serde_json::Value, device: &str) -> Option<Self> {
        let id = j["id"].as_str().filter(|id| !id.is_empty())?;
        Some(Self {
            device: device.to_owned(),
            id: id.to_owned(),
        })
    }
}

/// The answer to a [`FamilyAsk`] (EXT-005): [`Opening`](Self::Opening) once
/// the title was found, then `Playing` or `No` within 45 seconds.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FamilyOpenAnswer {
    Opening,
    /// Tell the player's state first ([`FamilySync::tell_playing`]).
    Playing,
    /// `why`: a word of `docs/api/sync-protocol.md` §7.7, such as
    /// `not_found` or `locked`.
    No {
        why: String,
    },
}

impl FamilyOpenAnswer {
    /// The body of an `answer` command to the question `re`.
    fn to_json(&self, re: &str) -> String {
        let (at, why) = match self {
            Self::Opening => ("opening", None),
            Self::Playing => ("playing", None),
            Self::No { why } => ("no", Some(why)),
        };
        let mut body = serde_json::json!({
            "v": 1,
            // Its own id: a repeated answer is a new frame.
            "id": OpId::new_v7().to_string(),
            "do": "answer",
            "re": re,
            "at": at,
        });
        if let Some(why) = why {
            body["why"] = why.as_str().into();
        }
        body.to_string()
    }
}

/// How many questions and answers of [`FamilyAsk`] are remembered.
const ASKS_KEPT: usize = 32;

/// The last answers, for questions repeated because the answer was lost.
#[derive(Default)]
struct Answers(VecDeque<(FamilyAsk, FamilyOpenAnswer)>);

impl Answers {
    fn keep(&mut self, ask: FamilyAsk, answer: FamilyOpenAnswer) {
        self.0.retain(|(known, _)| *known != ask);
        self.0.push_back((ask, answer));
        if self.0.len() > ASKS_KEPT {
            self.0.pop_front();
        }
    }

    fn of(&self, ask: &FamilyAsk) -> Option<&FamilyOpenAnswer> {
        let mut all = self.0.iter();
        all.find(|(known, _)| known == ask).map(|(_, a)| a)
    }
}

fn lock(answers: &Mutex<Answers>) -> MutexGuard<'_, Answers> {
    answers.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Sends `answer` to the device that asked, and to no other.
fn send_answer(
    service: &SyncService,
    ask: &FamilyAsk,
    answer: &FamilyOpenAnswer,
) -> std::result::Result<(), ServiceError> {
    let body = answer.to_json(&ask.id);
    service
        .remote_send(RemoteAction::Command, Some(&ask.device), &body)
        .map(drop)
}

impl FamilyRemoteCommand {
    /// `None`: not a command, one this version does not know, or one of
    /// another profile. `playing_on`: the item a device plays
    /// now and its position.
    fn from_json(
        j: &serde_json::Value,
        profile: &str,
        playing_on: impl FnOnce(&str) -> Option<(String, u64)>,
    ) -> Option<Self> {
        if j["profile"].as_str() != Some(profile) {
            return None;
        }
        Some(match j["do"].as_str()? {
            "play" => Self::Play,
            "pause" => Self::Pause,
            "up" => Self::Up,
            "down" => Self::Down,
            "left" => Self::Left,
            "right" => Self::Right,
            "ok" => Self::Ok,
            "back" => Self::Back,
            "home" => Self::Home,
            "volumeUp" => Self::VolumeUp,
            "volumeDown" => Self::VolumeDown,
            "seek" => Self::Seek {
                position_ms: u64::try_from(j["ms"].as_i64()?).unwrap_or(0),
            },
            "skip" => Self::Skip {
                by_ms: j["ms"].as_i64()?,
            },
            "next" => Self::Next,
            "take" => {
                let (item_id, position_ms) = playing_on(j["from"].as_str()?).unzip();
                Self::Take {
                    item_id,
                    position_ms: position_ms.unwrap_or(0),
                }
            }
            _ => return None,
        })
    }
}

/// The command of an `open` body (EXT-005); `None`: it names no title, or
/// the library could not be read now (the sender asks again).
fn open_command(
    catalog: &c::Catalog,
    profile: &str,
    ask: &FamilyAsk,
    j: &serde_json::Value,
) -> Option<FamilyRemoteCommand> {
    let key = j["key"].as_str()?;
    let profile_ok = j["profile"].as_str() == Some(profile);
    let item = match key.parse::<MediaKey>() {
        Ok(key) if profile_ok => {
            let aliases = j["aliases"].as_array().into_iter().flatten();
            let aliases: Vec<String> = aliases
                .filter_map(|a| a.as_str().map(str::to_owned))
                .collect();
            catalog.title_for_keys(&key, &aliases).ok()?
        }
        _ => None,
    };
    Some(FamilyRemoteCommand::Open {
        ask: ask.clone(),
        profile_ok,
        item_id: item.map(|i| i.to_string()),
    })
}

struct Library(Arc<c::Catalog>);

impl SyncLibrary for Library {
    fn enable(&self, device_id: &str) -> std::result::Result<(), String> {
        self.0.enable_sync(device_id).map_err(|e| e.to_string())
    }
    fn disable(&self) -> std::result::Result<(), String> {
        self.0.disable_sync().map_err(|e| e.to_string())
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
        // Kept even if sealing again fails now: the next change of a source
        // or start of the sync does it.
        let _ = self.0.set_seal_key(key);
    }

    // LIB-030: BUG-155 was missing here: what was watched on this TV before
    // the family never reached the others.
    fn restate(&self) -> std::result::Result<usize, String> {
        self.0.restate().map_err(|e| e.to_string())
    }

    fn restored_at(&self) -> u64 {
        u64::try_from(self.0.restored_at()).unwrap_or(0)
    }

    // SYNC-027: the ready library. The chat itself is not on this TV.
    fn chat_hello(&self) -> Vec<String> {
        self.0.ready_hello().unwrap_or_default()
    }

    fn chat_news(&self) -> Vec<String> {
        self.0.ready_news().unwrap_or_default()
    }

    fn chat_receive(&self, body: &str) -> std::result::Result<Vec<String>, String> {
        self.0.ready_receive(body).map_err(|e| e.to_string())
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

/// How the account and the devices of the person stand (SUB-051).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FamilyAccount {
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
    /// They do not want that, or keep this device out of the cloud.
    Off,
    /// This device has others of its own; it moves only when told to.
    Separate,
    /// This device was removed; it comes back only when told to.
    Removed,
    /// The backend does not know of it.
    Unsupported,
}

impl From<AccountStep> for FamilyAccount {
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

/// Pairing and sync of one library.
#[derive(uniffi::Object)]
pub struct FamilySync {
    service: Arc<SyncService>,
    library: Arc<CoreLibraryBrowser>,
    /// Folder sync while the app runs, as in the Flutter app (SYNC-023).
    folder: FolderSyncer,
    cloud: CloudRounds,
    /// Has the key that signs cloud requests ([`crate::cloud_device`]).
    store: Arc<dyn pa_secrets::SecretStore>,
    /// Shared with the thread of [`listen`](Self::listen) (EXT-005). Held
    /// while an answer is sent: a repeat never overtakes a newer one.
    answers: Arc<Mutex<Answers>>,
}

/// Lets the sources of the own server sign in with the key of this device
/// (SRV-029), as long as `service` lives.
fn sign_in_with_device_key(db: &std::path::Path, service: &Arc<SyncService>) {
    let service = Arc::downgrade(service);
    pa_sources::set_device_prover(
        db,
        Some(Arc::new(move |ask| {
            let proof = service.upgrade()?.server_proof(
                ask.server_id,
                ask.challenge,
                ask.server_sig,
                ask.fingerprint,
                ask.user,
            )?;
            Some(pa_sources::pa_remote::away::DeviceProof {
                device_id: proof.device_id,
                nonce: proof.nonce,
                sig: proof.sig,
                family: proof.family,
            })
        })),
    );
}

impl FamilySync {
    fn with_config(
        library: Arc<CoreLibraryBrowser>,
        mut config: ServiceConfig,
        store: Arc<dyn pa_secrets::SecretStore>,
    ) -> Result<Arc<Self>> {
        // SYNC-023, SUB-053: away from home the server is reached as the
        // files are.
        config.lan.routes = Some(c::server_ways::server_routes(Arc::downgrade(
            &library.catalog,
        )));
        library.catalog.set_source_secrets(Arc::clone(&store));
        let sync = Arc::new(Library(Arc::clone(&library.catalog)));
        let service = Arc::new(SyncService::open(config, Arc::clone(&store), sync)?);
        library.set_family(&service);
        sign_in_with_device_key(library.catalog.path(), &service);
        let folder = FolderSyncer::start(&library.catalog, &service);
        let cloud = CloudRounds::start(&library.catalog, &service);
        Ok(Arc::new(Self {
            service,
            library,
            folder,
            cloud,
            store,
            answers: Arc::default(),
        }))
    }

    fn cloud_access(
        &self,
        base_url: String,
        account_id: String,
        service_token: String,
    ) -> CloudAccess {
        CloudAccess {
            base_url,
            account_id,
            service_token,
            store: Arc::clone(&self.store),
            heard: None,
            changed: None,
        }
    }

    fn received(&self, r: &pa_sync::lan::service::SetupReceived) -> Result<FamilySetupReceived> {
        let mut out = FamilySetupReceived {
            device_name: r.inviter.name.clone(),
            complete: false,
            sources: 0,
        };
        if let Some(bytes) = &r.bundle {
            let bundle =
                pa_sources::setup::SetupBundle::from_json(bytes).map_err(FamilyError::failed)?;
            let report = self
                .library
                .manager()
                .ok_or_else(|| FamilyError::failed("sources are not connected"))?
                .import_setup(&bundle.sources)
                .map_err(FamilyError::failed)?;
            self.library.sources_edited();
            out.complete = true;
            out.sources = report.added + report.updated;
        }
        Ok(out)
    }
}

#[uniffi::export]
impl FamilySync {
    /// Opens the sync of `library` (after
    /// [`CoreLibraryBrowser::connect_sources`]). `data_dir` keeps the list
    /// of the family's devices, `device_name` is what the others see.
    /// Nothing runs until [`start`](Self::start) or
    /// [`setup_wait`](Self::setup_wait).
    #[uniffi::constructor]
    pub fn open(
        library: Arc<CoreLibraryBrowser>,
        data_dir: String,
        device_name: String,
        browser: Arc<dyn PlatformBrowser>,
        announcer: Arc<dyn PlatformAnnouncer>,
    ) -> Result<Arc<Self>> {
        let store = crate::secrets::store().map_err(FamilyError::failed)?;
        let mut config =
            ServiceConfig::new(PathBuf::from(data_dir), device_name.trim(), DeviceClass::Tv);
        config.mdns = None;
        config.platform = Some(PlatformBonjour {
            browser: Arc::new(BrowserAdapter(browser)),
            advertiser: Arc::new(AnnouncerAdapter(announcer)),
        });
        Self::with_config(library, config, store)
    }

    /// For tests without a network: listens on the loopback address and
    /// looks for nobody.
    #[uniffi::constructor]
    pub fn open_offline(
        library: Arc<CoreLibraryBrowser>,
        data_dir: String,
        device_name: String,
    ) -> Result<Arc<Self>> {
        let store = crate::secrets::store().map_err(FamilyError::failed)?;
        let mut config =
            ServiceConfig::new(PathBuf::from(data_dir), device_name.trim(), DeviceClass::Tv);
        config.mdns = None;
        config.bind_ip = IpAddr::V4(Ipv4Addr::LOCALHOST);
        Self::with_config(library, config, store)
    }

    /// Whether this device has other devices.
    pub fn is_paired(&self) -> bool {
        self.service.has_devices()
    }

    /// SUB-051: brings this device to the others of the account, or makes
    /// room for them. Call it with Kinolune+ after the sign-in, at start and
    /// again while it answers [`FamilyAccount::Waiting`]; cloud sync goes on
    /// next after `Joined` and `Created`, and after `Ready` while it is off
    /// (who switched it off gets `Off`). `agreed`: the person was told that
    /// the key goes to our backend; `moves`: they leave
    /// [`FamilyAccount::Separate`] devices for the account's.
    pub fn account_step(
        &self,
        base_url: String,
        account_id: String,
        service_token: String,
        agreed: bool,
        moves: bool,
    ) -> Result<FamilyAccount> {
        let access = self.cloud_access(base_url, account_id, service_token);
        let wish = AccountWish {
            agreed,
            moves,
            ..AccountWish::default()
        };
        let step = self
            .cloud
            .account(&self.library.catalog, &*self.service, access, wish);
        Ok(step.map_err(FamilyError::failed)?.into())
    }

    /// The person signed in here: a device that was removed may come back.
    pub fn account_forgive(&self) {
        self.service.account_forgive();
    }

    /// Runs the sync if this device has a family; returns whether it runs.
    pub fn start(&self) -> Result<bool> {
        Ok(self.service.start()?)
    }

    /// The app is in front or not: folder sync slows down in the background
    /// and looks at once when the app comes back.
    pub fn set_foreground(&self, foreground: bool) {
        self.folder.set_app_state(foreground, false);
    }

    /// Sync through a shared folder and how its last round went.
    pub fn folder_sync(&self) -> Result<FamilyFolder> {
        let status = self.library.catalog.folder_sync_status();
        Ok(status.map_err(FamilyError::failed)?.into())
    }

    /// Sync through the cloud and how its last round went.
    pub fn cloud_sync(&self) -> Result<FamilyCloud> {
        let status = self.library.catalog.cloud_sync_status();
        Ok(status.map_err(FamilyError::failed)?.into())
    }

    /// Turns sync through the cloud on or off; the app runs
    /// [`cloud_sync_now`](Self::cloud_sync_now) next.
    pub fn set_cloud_sync(&self, on: bool) -> Result<FamilyCloud> {
        let catalog = &self.library.catalog;
        let status = catalog.set_cloud_sync(on, self.service.device_id());
        Ok(status.map_err(FamilyError::failed)?.into())
    }

    /// One round against `base_url` (the account backend) with the `sync`
    /// service token of `account_id`: after [`FamilyChange::CloudPending`],
    /// when the backend says that another device wrote, when the app comes
    /// to the front and every few minutes. Everything is sealed with the
    /// family's key. Blocks on the network.
    pub fn cloud_sync_now(
        &self,
        base_url: String,
        account_id: String,
        service_token: String,
    ) -> Result<FamilyCloud> {
        let access = self.cloud_access(base_url, account_id, service_token);
        let status = self
            .cloud
            .round(&self.library.catalog, &*self.service, access);
        Ok(status.map_err(FamilyError::failed)?.into())
    }

    /// Where the player here is, every second while it plays and at once on
    /// pause and stop: the other devices move their progress with it, and
    /// the folder gets it within a second or two (SYNC-014, SYNC-023).
    /// `false`: nobody could be told (no family, or no synced key yet).
    pub fn heartbeat(
        &self,
        item_id: String,
        position_ms: u64,
        duration_ms: Option<u64>,
        playing: bool,
    ) -> Result<bool> {
        self.folder.heartbeat(playing);
        if !self.service.is_running() {
            return Ok(false);
        }
        let catalog = &self.library.catalog;
        let Ok(item) = item_id.parse::<c::ItemRef>() else {
            return Ok(false);
        };
        let Some(keys) = catalog.sync_keys(item).map_err(FamilyError::failed)? else {
            return Ok(false);
        };
        let profile = catalog.sync_profile().map_err(FamilyError::failed)?;
        let state = if playing {
            PlayState::Playing
        } else {
            PlayState::Paused
        };
        self.service
            .heartbeat_keys(&profile, &keys, position_ms, duration_ms, state)?;
        Ok(true)
    }

    /// The app leaves the foreground.
    pub fn stop(&self) {
        self.service.stop();
    }

    /// The devices of the family, this one first; empty without a family.
    pub fn devices(&self) -> Vec<FamilyDevice> {
        let found = self.service.devices().into_iter();
        found
            .map(|d| FamilyDevice {
                id: d.device_id,
                name: d.name,
                this_device: d.this_device,
                online: d.online || d.this_device,
                away: d.away,
            })
            .collect()
    }

    /// Tells `listener` about changes until this object goes.
    pub fn listen(&self, listener: Arc<dyn FamilyListener>) {
        let events = self.service.subscribe();
        let catalog = Arc::clone(&self.library.catalog);
        let library = Arc::downgrade(&self.library);
        let service = Arc::downgrade(&self.service);
        let answers = Arc::clone(&self.answers);
        std::thread::spawn(move || {
            let mut done = VecDeque::<String>::new();
            let mut asked = VecDeque::<FamilyAsk>::new();
            while let Ok(event) = events.recv() {
                match event {
                    ServiceEvent::LibraryChanged => {
                        listener.on_change(FamilyChange::Library);
                        if let Some(library) = library.upgrade() {
                            let listener = Arc::clone(&listener);
                            library.describe_arrived(move || {
                                listener.on_change(FamilyChange::Library);
                            });
                        }
                    }
                    ServiceEvent::DevicesChanged | ServiceEvent::Paired { .. } => {
                        listener.on_change(FamilyChange::Devices);
                    }
                    ServiceEvent::CloudPending => listener.on_change(FamilyChange::CloudPending),
                    ServiceEvent::Takeover(t) => {
                        if catalog.sync_profile().ok().as_ref() != Some(&t.profile) {
                            continue;
                        }
                        let Ok(Some(item)) = catalog.item_for_keys(&t.key, &t.aliases) else {
                            continue;
                        };
                        let devices = service.upgrade().map(|s| s.devices());
                        let from = devices
                            .unwrap_or_default()
                            .into_iter()
                            .find(|d| d.device_id == t.hlc.device && !d.this_device);
                        if let Some(device) = from {
                            listener.on_playing_elsewhere(device.name, item.to_string());
                        }
                    }
                    ServiceEvent::Playback(u) => {
                        if catalog.sync_profile().ok().as_ref() != Some(&u.profile) {
                            continue;
                        }
                        let Ok(Some(item)) = catalog.item_for_keys(&u.key, &u.aliases) else {
                            continue;
                        };
                        listener.on_playback(FamilyPlayback {
                            item_id: item.to_string(),
                            position_ms: u.position_ms,
                            duration_ms: u.duration_ms,
                            playing: u.state == PlayState::Playing,
                        });
                    }
                    ServiceEvent::Remote(r) if r.action == RemoteAction::Command => {
                        let Ok(profile) = catalog.sync_profile() else {
                            continue;
                        };
                        let j: serde_json::Value =
                            serde_json::from_str(&r.body).unwrap_or_default();
                        if j["do"].as_str() == Some("open") {
                            let Some(ask) = FamilyAsk::from_json(&j, &r.device_id) else {
                                continue;
                            };
                            if asked.contains(&ask) {
                                // Without an answer yet it comes later.
                                let answers = lock(&answers);
                                if let (Some(answer), Some(service)) =
                                    (answers.of(&ask), service.upgrade())
                                {
                                    // Lost again: the sender asks again.
                                    let _ = send_answer(&service, &ask, answer);
                                }
                                continue;
                            }
                            let Some(command) = open_command(&catalog, &profile, &ask, &j) else {
                                continue;
                            };
                            asked.push_back(ask);
                            if asked.len() > ASKS_KEPT {
                                asked.pop_front();
                            }
                            listener.on_remote(command);
                            continue;
                        }
                        // A key sent again because the answer was lost.
                        let id = j["id"].as_str();
                        if id.is_some_and(|id| done.iter().any(|d| d == id)) {
                            continue;
                        }
                        let playing_on = |device: &str| {
                            // Its heartbeat (one a second) may be on the way.
                            for i in 0..5 {
                                if i > 0 {
                                    std::thread::sleep(Duration::from_millis(400));
                                }
                                let all = service.upgrade()?.playing_elsewhere();
                                let mut all = all.iter();
                                if let Some(u) =
                                    all.find(|u| u.hlc.device == device && u.profile == profile)
                                {
                                    let item = catalog.item_for_keys(&u.key, &u.aliases);
                                    return Some((item.ok()??.to_string(), u.position_ms));
                                }
                            }
                            None
                        };
                        let Some(command) =
                            FamilyRemoteCommand::from_json(&j, &profile, playing_on)
                        else {
                            continue;
                        };
                        if let Some(id) = id {
                            done.push_back(id.to_owned());
                            if done.len() > 32 {
                                done.pop_front();
                            }
                        }
                        listener.on_remote(command);
                    }
                    _ => {}
                }
            }
        });
    }

    /// Tells the phones of the family what plays here (UI-050): at once when
    /// it changes and every five seconds. `None`: the player closed. Does
    /// nothing without a family.
    pub fn tell_playing(&self, playing: Option<FamilyPlaying>) -> Result<()> {
        if !self.service.is_paired() {
            return Ok(());
        }
        let (action, body) = match playing {
            Some(p) => {
                let catalog = &self.library.catalog;
                let profile = catalog.sync_profile().map_err(FamilyError::failed)?;
                (RemoteAction::State, p.to_json(&profile))
            }
            None => (RemoteAction::Ended, r#"{"v":1}"#.to_owned()),
        };
        self.service.remote_send(action, None, &body)?;
        Ok(())
    }

    /// Answers a [`FamilyRemoteCommand::Open`] (EXT-005). Only the device
    /// that asked hears it; the last answer is sent again when it repeats
    /// the question, also when this send failed.
    pub fn answer(&self, ask: FamilyAsk, answer: FamilyOpenAnswer) -> Result<()> {
        let mut answers = lock(&self.answers);
        answers.keep(ask.clone(), answer.clone());
        Ok(send_answer(&self.service, &ask, &answer)?)
    }

    /// A fresh one-time code to show; an earlier one stops working.
    pub fn setup_offer(&self) -> Result<FamilySetupOffer> {
        let offer = self.service.setup_offer()?;
        Ok(FamilySetupOffer {
            code: offer.code,
            qr: offer.qr,
        })
    }

    /// Waits up to `timeout_ms` for a phone that took the code of
    /// [`setup_offer`](Self::setup_offer). `None`: nobody yet, call again
    /// while the code is shown. After it the sync of the family runs.
    pub fn setup_wait(&self, timeout_ms: u32) -> Result<Option<FamilySetupReceived>> {
        self.wait(timeout_ms, None)
    }

    /// Takes the code off the screen.
    pub fn setup_cancel(&self) {
        self.service.setup_cancel();
    }

    /// Leaves the family. The library stays.
    pub fn leave(&self) -> Result<()> {
        let me = self.service.devices().into_iter().find(|d| d.this_device);
        match me {
            Some(me) => Ok(self.service.unpair(&me.device_id)?),
            None => Ok(()),
        }
    }
}

impl FamilySync {
    /// `phone`: its address when the network cannot tell (tests).
    fn wait(
        &self,
        timeout_ms: u32,
        phone: Option<std::net::SocketAddr>,
    ) -> Result<Option<FamilySetupReceived>> {
        // The untouched first profile of this device takes the phone's
        // instead of replacing it (ADR-0151).
        self.library
            .catalog
            .adopt_family_profiles()
            .map_err(FamilyError::failed)?;
        let timeout = Duration::from_millis(u64::from(timeout_ms));
        match self.service.setup_wait(timeout, phone)? {
            Some(r) => self.received(&r).map(Some),
            None => Ok(None),
        }
    }
}

#[cfg(test)]
#[path = "family_tests.rs"]
mod tests;
