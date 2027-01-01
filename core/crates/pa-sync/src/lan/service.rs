// SPDX-License-Identifier: MPL-2.0
//! One app's sync service (UI-019): the device identity and family, pairing
//! by QR code or 6-digit code ([`pair`](super::pair)), and the
//! [`LanNode`] that moves the library's ops while paired devices exist.
//!
//! The service owns a small tokio runtime, so its API is blocking and can be
//! called from any thread that is not inside a runtime (FFI worker threads,
//! tests). The library stays outside: the app hands in a [`SyncLibrary`]
//! (the catalog database), and the service reports [`ServiceEvent`]s.
//!
//! Files: `roster.json` in [`ServiceConfig::dir`] (not secret); the device
//! keys and the family key are in the [`SecretStore`].

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, UdpSocket};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc as std_mpsc;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, Weak};
use std::time::Duration;

use pa_discovery::{
    Advertiser, Announcement, DeviceClass, DiscoveredService, Discovery, DiscoveryEvent,
    MdnsBackend, MdnsConfig, PlatformAdvertiser, PlatformBackend, PlatformBrowser, Registration,
    ServiceKind, host_for_id,
};
use pa_model::MediaKey;
use pa_pairing::account::is_account;
use pa_pairing::pair::{Invitation, Joined, PairingCode, QR_PREFIX, QrInvite};
use pa_pairing::{DeviceIdentity, DeviceKind, Family};
use pa_secrets::SecretStore;
use tokio::runtime::Runtime;
use tokio::sync::Notify;

use super::join::{self as join_proto, JoinAck, JoinAsk, TXT_ACK, TXT_FAMILY, TXT_FOR, TXT_JOIN};
use super::pair::{self, Admit, HostEvent, JoinAs, JoinError, PairHost};
use super::{AbortOnDrop, LanConfig, LanEvent, LanNode};
use crate::chat::{self, ChatFrame};
use crate::handoff;
use crate::hlc::HlcClock;
use crate::input::{self, InputAction, InputField, InputFrame};
use crate::lan::server::{self, ServerAddress, ServerTrust};
use crate::matching::ItemKeys;
use crate::music::{self, MusicAction, MusicFrame};
use crate::proto::{PlayState, PlaybackUpdate, Takeover};
use crate::refused::{self, RefusedDevice};
use crate::remote::{RemoteAction, RemoteFrame};
use crate::seal::SealKey;
use crate::setup::{self as setup_proto, SetupRequest, TXT_SETUP};
use crate::twitch_auth::Left;
use crate::twitch_watch::{self, TwitchWatchAction, TwitchWatchFrame};
use crate::upload::{self, Board, Pace, Pacer, RemoteUpload, UploadFrame, UploadState, UploadTick};
use crate::{Op, OpId};
use zeroize::Zeroizing;

mod account;
mod away;
mod join_away;
mod own;

pub use away::MAX_RECEIVERS;
pub use join_away::AwayDevice;
pub use own::{NewDevice, OwnFamily, OwnSearch};

/// The library the service syncs: the app's catalog database.
pub trait SyncLibrary: Send + Sync + 'static {
    /// Starts recording local changes as ops of `device_id`.
    fn enable(&self, device_id: &str) -> std::result::Result<(), String>;
    /// Stops recording (the device left its family); drops queued ops.
    fn disable(&self) -> std::result::Result<(), String>;
    /// [`disable`](Self::disable), with the reason: a library whose secrets
    /// are shared by the family remembers it until it has dealt with them.
    fn leave(&self, left: Left) -> std::result::Result<(), String> {
        let _ = left;
        self.disable()
    }
    /// All queued local ops: some stay queued after they were sent (a
    /// family with a server waits for the server's word), so a limit here
    /// would hide the newer ones.
    fn pending(&self) -> std::result::Result<Vec<Op>, String>;
    /// Another device holds `op_id` now.
    fn ack(&self, op_id: OpId) -> std::result::Result<(), String>;
    /// Writes an op of another device; `true` if the library changed.
    fn apply(&self, op: &Op) -> std::result::Result<bool, String>;
    /// The family's key for E2E containers ([`crate::seal`], SYNC-010):
    /// set when sync starts and after a key rotation, `None` when the
    /// device leaves its family. Libraries without secrets ignore it.
    fn set_seal_key(&self, key: Option<SealKey>) {
        let _ = key;
    }
    /// Queues everything this device has that syncs, each op with the time
    /// of the change it repeats (BUG-155): a device is linked for the first
    /// time, and the hub's journal holds only what changed lately. Returns
    /// the number of ops queued.
    fn restate(&self) -> std::result::Result<usize, String> {
        Ok(0)
    }
    /// What this device tells the others about its history of chat
    /// (TWI-053) when they come within reach; empty: it does not share one.
    fn chat_hello(&self) -> Vec<String> {
        Vec::new()
    }
    /// New history of chat for the others, since the last call.
    fn chat_news(&self) -> Vec<String> {
        Vec::new()
    }
    /// Takes a body of [`chat_hello`](Self::chat_hello),
    /// [`chat_news`](Self::chat_news) or an earlier answer of another
    /// device; returns the answers for that device.
    fn chat_receive(&self, body: &str) -> std::result::Result<Vec<String>, String> {
        let _ = body;
        Ok(Vec::new())
    }
    /// Whether the library shows something new since the last call that came
    /// by [`chat_receive`](Self::chat_receive) and not as an op (BUG-725).
    fn chat_brought(&self) -> bool {
        false
    }
    /// When the library last lost user data (Unix ms), 0 if never (LIB-030):
    /// the other devices then [`restate`](Self::restate).
    fn restored_at(&self) -> u64 {
        0
    }
    /// Remembers that the user did not let the device with the signing key
    /// `key` (hex) in, for the whole family; `None` takes that back
    /// (SUB-043, [`crate::refused`]). Kept while the device is alone, too.
    fn refuse_device(
        &self,
        key: &str,
        device: Option<&RefusedDevice>,
    ) -> std::result::Result<(), String> {
        let _ = (key, device);
        Ok(())
    }
    /// The devices that were not let in, on any device of the family.
    fn refused_devices(&self) -> Vec<RefusedDevice> {
        Vec::new()
    }
}

/// Ops handed to the node in one go; the rest follow with the next flush.
const PUBLISH_AT_ONCE: usize = 512;

/// `shared.json`: the devices of a family this one has handed its whole
/// state to (BUG-155). Without the file (a family older than it) everybody
/// gets it once more.
#[derive(Debug, Default, serde::Serialize, serde::Deserialize)]
struct SharedWith {
    family: String,
    devices: std::collections::BTreeSet<String>,
    /// The loss of data (`hello.restored`) a device was last helped with.
    #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
    restored: std::collections::BTreeMap<String, u64>,
}

/// The sealing key of a family: its id, epoch and family key.
pub fn seal_key(family: &Family) -> SealKey {
    SealKey::new(
        family.family_id(),
        family.key().epoch(),
        family.key().expose(),
    )
}

/// Bonjour of the system in place of our own mDNS (iOS, tvOS: raw multicast
/// needs an entitlement there, TV-008).
#[derive(Clone)]
pub struct PlatformBonjour {
    pub browser: Arc<dyn PlatformBrowser>,
    pub advertiser: Arc<dyn PlatformAdvertiser>,
}

impl std::fmt::Debug for PlatformBonjour {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PlatformBonjour").finish_non_exhaustive()
    }
}

/// Settings of a [`SyncService`].
#[derive(Debug, Clone)]
pub struct ServiceConfig {
    /// Folder for `roster.json`.
    pub dir: PathBuf,
    /// Name of this device shown to the others (`Living room TV`).
    pub name: String,
    /// Device class: orders the hub election.
    pub class: DeviceClass,
    /// Address to listen on: every interface in the app, loopback in tests.
    pub bind_ip: IpAddr,
    /// Address to put into the QR code; `None` finds the address of the
    /// default route.
    pub advertise_ip: Option<IpAddr>,
    /// mDNS settings; `None` turns mDNS off (devices are then found only
    /// through [`SyncService::peer_up`] and the QR address).
    pub mdns: Option<MdnsConfig>,
    /// The system's Bonjour, used instead of `mdns` when set.
    pub platform: Option<PlatformBonjour>,
    /// Timings of the LAN node.
    pub lan: LanConfig,
    /// How often queued ops are checked when nothing calls
    /// [`SyncService::flush`].
    pub flush_interval: Duration,
    /// How long a code-only join looks for inviters on mDNS.
    pub find_timeout: Duration,
    /// How long a request to join lives ([`join_proto::ASK_TTL_MS`]).
    pub ask_ttl: Duration,
}

impl ServiceConfig {
    /// App defaults for a device of `class` named `name` keeping its files
    /// in `dir`.
    pub fn new(dir: impl Into<PathBuf>, name: impl Into<String>, class: DeviceClass) -> Self {
        Self {
            dir: dir.into(),
            name: name.into(),
            class,
            bind_ip: IpAddr::V4(Ipv4Addr::UNSPECIFIED),
            advertise_ip: None,
            mdns: Some(MdnsConfig::default()),
            platform: None,
            lan: LanConfig::new(class),
            flush_interval: Duration::from_secs(2),
            find_timeout: Duration::from_secs(4),
            ask_ttl: Duration::from_millis(join_proto::ASK_TTL_MS),
        }
    }

    fn ask_ttl_ms(&self) -> u64 {
        u64::try_from(self.ask_ttl.as_millis()).unwrap_or(join_proto::ASK_TTL_MS)
    }

    fn roster_path(&self) -> PathBuf {
        self.dir.join("roster.json")
    }

    fn alone_path(&self) -> PathBuf {
        self.dir.join(ALONE_FILE)
    }

    /// Exists once keys left over from a family of before BUG-641 are gone.
    fn own_keys_path(&self) -> PathBuf {
        self.dir.join("own-keys")
    }

    fn servers_path(&self) -> PathBuf {
        self.dir.join("servers.json")
    }

    fn shared_path(&self) -> PathBuf {
        self.dir.join("shared.json")
    }
}

/// A device of the family as the UI shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceStatus {
    pub device_id: String,
    pub name: String,
    pub kind: DeviceKind,
    /// Fingerprint of its signing key (to compare on both screens).
    pub fingerprint: String,
    pub added_ms: u64,
    /// This device.
    pub this_device: bool,
    /// Linked or visible on the LAN now (always true for this device).
    pub online: bool,
    /// Not at home, but its app is open and the remote reaches it through
    /// the account's event stream (SUB-039). Never true without Kinolune+.
    pub away: bool,
    /// «Часы расходятся» (SYNC-018): its clock is more than
    /// [`crate::skew::FUTURE_MS`] off the cluster time (for this device:
    /// off the median of its peers), or it sent an op from the future.
    pub clock_diverged: bool,
    /// Its clock minus the cluster time, ms, when measured lately (this
    /// device: its clock minus the cluster time).
    pub clock_offset_ms: Option<i64>,
}

/// An open invitation: show [`Invite::code`] and the QR code of
/// [`Invite::qr`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Invite {
    /// 6 digits.
    pub code: String,
    /// `projectalpha://pair?…` with the address and the inviter's key.
    pub qr: String,
    /// Unix ms when the invitation closes.
    pub expires_ms: u64,
    /// Where the inviter listens.
    pub addr: SocketAddr,
}

/// What a new device shows to be set up from a phone (UI-046): the
/// 6-digit [`SetupOffer::code`] and the QR code of [`SetupOffer::qr`].
#[derive(Clone, PartialEq, Eq)]
pub struct SetupOffer {
    pub code: String,
    /// `kinolune://setup?v=1&c=…&n=…`.
    pub qr: String,
}

impl std::fmt::Debug for SetupOffer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SetupOffer").finish_non_exhaustive()
    }
}

/// A new device was set up from a phone (UI-046): it is in the phone's
/// family now, and [`SetupReceived::bundle`] is what the phone sent, opened
/// (`None` if it did not arrive). `Debug` never prints the bundle.
#[derive(Clone, PartialEq, Eq)]
pub struct SetupReceived {
    /// The phone.
    pub inviter: DeviceStatus,
    /// The setup bundle as the phone made it (JSON; it holds passwords).
    pub bundle: Option<Zeroizing<Vec<u8>>>,
}

impl std::fmt::Debug for SetupReceived {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SetupReceived")
            .field("inviter", &self.inviter.device_id)
            .field("bundle_len", &self.bundle.as_ref().map(|b| b.len()))
            .finish()
    }
}

/// A family whose devices this new device sees on the LAN (SYNC-015).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NearbyFamily {
    pub family_id: String,
    /// Names of its visible devices, sorted.
    pub devices: Vec<String>,
    /// How many of this device's network sources a device of this family
    /// has too (BUG-072): compared by [`source_mark`] only.
    pub shared_sources: usize,
    /// One of its devices is signed in to the same account (SUB-043).
    pub own: bool,
}

/// TXT key of a lone device's source marks (BUG-072): [`source_mark`]s,
/// comma-separated.
pub const TXT_SOURCES: &str = "src";

/// TXT key of a family member's answer to a lone device (BUG-072): the same
/// offer as a lone device's, with the marks of [`TXT_SOURCES`] both have.
/// Other members do not answer it.
pub const TXT_MEMBER: &str = "mem";

/// Written into [`ServiceConfig::dir`] while this device is not joined with
/// others, removed once it is (BUG-072): what looks at the network while the
/// app is closed reads it (`pa-server-notice`, the Android check).
/// `{"v":1,"device_id":"…","marks":["…"]}`.
pub const ALONE_FILE: &str = "alone.json";

/// At most this many marks go into the TXT record.
pub const MAX_SOURCE_MARKS: usize = 16;

/// The mark of a network source (BUG-072, ADR NNNN): 8 hex digits of
/// SHA-256 over its normalized address (`scheme://host[:port]/path`,
/// without credentials, query or fragment, scheme and host lowercased; in
/// `smb` a `#` is part of a name, BUG-234).
/// Two devices that added the same share show the same mark; the address
/// itself never leaves the device. `None` for local folders (their paths
/// differ between devices and say more about the user) and junk.
#[must_use]
pub fn source_mark(address: &str) -> Option<String> {
    use sha2::{Digest as _, Sha256};
    let address = address.trim();
    let (scheme, rest) = address.split_once("://")?;
    if scheme.is_empty()
        || !scheme
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "+.-".contains(c))
    {
        return None;
    }
    let end: &[char] = if scheme.eq_ignore_ascii_case("smb") {
        &['?']
    } else {
        &['?', '#']
    };
    let rest = rest.split(end).next().unwrap_or_default();
    let (authority, path) = rest.split_once('/').unwrap_or((rest, ""));
    let host = authority.rsplit_once('@').map_or(authority, |(_, h)| h);
    if host.is_empty() {
        return None;
    }
    let path = path.trim_end_matches('/');
    let normalized = format!(
        "{}://{}/{path}",
        scheme.to_ascii_lowercase(),
        host.to_ascii_lowercase()
    );
    let digest = Sha256::new()
        .chain_update(b"kinolune-source-mark-v1\0")
        .chain_update(normalized.as_bytes())
        .finalize();
    Some(digest[..4].iter().map(|b| format!("{b:02x}")).collect())
}

/// The family a `_alpha-pair._tcp` service offers to join; `None` for the
/// steps of a join (SYNC-015).
fn offered_family(s: &DiscoveredService) -> Option<&str> {
    let step = [TXT_JOIN, TXT_FOR, TXT_ACK]
        .iter()
        .any(|k| s.txt.get(k).is_some());
    (s.kind == ServiceKind::Pairing && !step)
        .then(|| s.txt.get(TXT_FAMILY))
        .flatten()
}

fn valid_mark(mark: &str) -> bool {
    mark.len() == 8 && mark.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// This new device's open request to join a family (SYNC-015): show
/// [`JoinAskShown::short_code`] next to «Подтвердите на своём устройстве».
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JoinAskShown {
    pub family_id: String,
    /// `XXXX-XXXX`: the trusted device shows the same. `None` until a
    /// trusted device answered the request (BUG-043): read
    /// [`SyncService::join_ask_code`] again then.
    pub short_code: Option<String>,
    /// Unix ms when the request is withdrawn.
    pub expires_ms: u64,
}

/// A new device asking to join this device's family (SYNC-015), as the
/// banner shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JoinRequestInfo {
    /// Pass it to [`SyncService::join_allow`] / [`SyncService::join_decline`].
    pub request_id: String,
    pub device_id: String,
    pub name: String,
    pub kind: DeviceKind,
    /// `XXXX-XXXX`: the new device shows the same.
    pub short_code: String,
    /// The four pictures the new device shows, below
    /// [`join_proto::PICTURE_SET`] (SUB-043); `None`: it is an older build
    /// and shows the short code.
    pub pictures: Option<[u8; join_proto::PICTURES]>,
    /// It asks through the account, not from this network (SUB-043).
    pub away: Option<AwayDevice>,
    /// Unix ms when the request is no longer shown.
    pub expires_ms: u64,
    /// Another pending request has the same name: compare the codes.
    pub duplicate_name: bool,
}

/// What the service tells the app.
#[derive(Debug, Clone, PartialEq)]
pub enum ServiceEvent {
    /// Ops of another device changed the library: refresh the views.
    LibraryChanged,
    /// This device has changes the cloud has not taken (SYNC-022); once,
    /// until the next round of cloud sync starts.
    CloudPending,
    /// Devices, their online state or the hub changed.
    DevicesChanged,
    /// A device joined through this device's invitation.
    Paired { device_id: String, name: String },
    /// An attempt on this device's invitation failed (it stays open while
    /// attempts are left).
    PairingFailed { reason: String },
    /// This device's invitation closed (expired, used up, or used).
    InviteClosed,
    /// What another device plays now (`pb.update`, SYNC-003).
    Playback(PlaybackUpdate),
    /// Another device started a title (`pb.takeover`): pause it here if
    /// it plays in the same profile and the user allows it.
    Takeover(Takeover),
    /// A frame of a remote input session (UI-027) for this device.
    Input(RemoteInput),
    /// A music handoff (MUS-015) for this device.
    Music(RemoteMusic),
    /// A Twitch stream another device of the family watches (TWI-038).
    TwitchWatch(RemoteTwitchWatch),
    /// Another device's player, or a command for this one (UI-050).
    Remote(RemoteControl),
    /// Send this to devices away from home (SUB-039): the ready JSON body of
    /// `POST /v1/sync/remote`. Sealed, but it names devices: not for logs.
    RemoteAway(String),
    /// New devices asking to join the family came or went (SYNC-015):
    /// read [`SyncService::join_requests`].
    JoinRequestsChanged,
    /// Send this to the other devices of the account (SUB-043): the ready
    /// JSON body of `POST /v1/sync/join`. Not for logs.
    JoinAway(String),
    /// A device joined the family that this one did not let in itself
    /// (SUB-043): read [`SyncService::new_devices`].
    NewDevices,
    /// Live progress of other devices' library uploads changed (LIB-028):
    /// read [`SyncService::uploads`].
    Uploads,
    /// Another device of the family asks this one to cancel its uploads
    /// (LIB-028): `ids` are upload ids, `device_id` the asker.
    UploadCancel { ids: Vec<String>, device_id: String },
}

/// A `tw` frame (TWI-038) of another device, its state opened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteTwitchWatch {
    pub action: TwitchWatchAction,
    /// The sender.
    pub device_id: String,
    /// Its name in the family, if known.
    pub device_name: Option<String>,
    /// The state JSON of the sender's app (channel, title, latency, or a
    /// link): public stream data, not a secret.
    pub state: String,
    /// When it was sent (the sender's clock, wall ms).
    pub sent_ms: u64,
}

/// A `remote` frame (UI-050) of another device, its body opened. `Debug`
/// never prints the body (what is being watched).
#[derive(Clone, PartialEq, Eq)]
pub struct RemoteControl {
    pub action: RemoteAction,
    /// The sender.
    pub device_id: String,
    /// Its name in the family, if known.
    pub device_name: Option<String>,
    /// The JSON of the sender's app: the player's state or the command.
    pub body: zeroize::Zeroizing<String>,
    /// When it was sent (the cluster time, wall ms).
    pub sent_ms: u64,
}

impl std::fmt::Debug for RemoteControl {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RemoteControl")
            .field("action", &self.action)
            .field("device_id", &self.device_id)
            .field("body_len", &self.body.len())
            .finish_non_exhaustive()
    }
}

/// A music handoff frame (MUS-015) for this device, its queue opened.
/// `Debug` never prints the queue (file names and paths).
#[derive(Clone, PartialEq, Eq)]
pub struct RemoteMusic {
    pub session: String,
    pub action: MusicAction,
    /// The sender.
    pub device_id: String,
    /// Its name in the family, if known.
    pub device_name: Option<String>,
    /// A push: the queue JSON of the sender's app.
    pub queue: Option<zeroize::Zeroizing<String>>,
}

impl std::fmt::Debug for RemoteMusic {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RemoteMusic")
            .field("session", &self.session)
            .field("action", &self.action)
            .field("device_id", &self.device_id)
            .field("queue_len", &self.queue.as_ref().map(|q| q.len()))
            .finish_non_exhaustive()
    }
}

/// A frame of a remote input session (UI-027) as the app sees it: from a
/// device of the family, for this device or for all, its text opened.
/// `Debug` never prints the text.
#[derive(Clone, PartialEq, Eq)]
pub struct RemoteInput {
    pub session: String,
    pub action: InputAction,
    /// The sender.
    pub device_id: String,
    /// Its name in the family, if known.
    pub device_name: Option<String>,
    /// A request: what the field is for.
    pub field: Option<InputField>,
    pub label: Option<String>,
    pub secret: bool,
    /// The text, opened (`None`: the frame has none).
    pub text: Option<zeroize::Zeroizing<String>>,
}

impl std::fmt::Debug for RemoteInput {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RemoteInput")
            .field("session", &self.session)
            .field("action", &self.action)
            .field("device_id", &self.device_id)
            .field("field", &self.field)
            .field("secret", &self.secret)
            .field("text_len", &self.text.as_ref().map(|t| t.chars().count()))
            .finish_non_exhaustive()
    }
}

/// A request for remote input into a field of this device (UI-027).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InputRequest {
    pub field: InputField,
    /// The field's label as this device shows it.
    pub label: Option<String>,
    /// A password or PIN: the text is never logged or kept.
    pub secret: bool,
    /// What the field holds now (ignored for a secret field).
    pub text: String,
}

/// Why a call failed. `code` is stable for the UI.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{code}: {message}")]
pub struct ServiceError {
    /// `invalid_code`, `wrong_code`, `expired`, `not_found`,
    /// `already_paired`, `refused`, `unknown_device`, `server_in_use`,
    /// `io`, `pairing`.
    pub code: &'static str,
    pub message: String,
}

impl ServiceError {
    fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

impl From<pa_pairing::Error> for ServiceError {
    fn from(e: pa_pairing::Error) -> Self {
        let code = match &e {
            pa_pairing::Error::WrongCode => "wrong_code",
            pa_pairing::Error::Expired => "expired",
            pa_pairing::Error::Refused(_) | pa_pairing::Error::KeyMismatch => "refused",
            pa_pairing::Error::Unknown(_) => "unknown_device",
            _ => "pairing",
        };
        Self::new(code, e.to_string())
    }
}

impl From<std::io::Error> for ServiceError {
    fn from(e: std::io::Error) -> Self {
        Self::new("io", e.to_string())
    }
}

type Result<T> = std::result::Result<T, ServiceError>;

fn now_ms() -> u64 {
    crate::hlc::system_ms()
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// What [`SyncService::server_proof`] gives the server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerProof {
    pub device_id: String,
    /// This device's fresh nonce, hex.
    pub nonce: String,
    /// Signature over the server's challenge, its certificate and the
    /// account, hex.
    pub sig: String,
    /// The signed device list of the family, JSON.
    pub family: String,
}

/// Device kind in the roster for a device class.
pub fn kind_of(class: DeviceClass) -> DeviceKind {
    match class {
        DeviceClass::Server => DeviceKind::Server,
        DeviceClass::Desktop => DeviceKind::Desktop,
        DeviceClass::Tv => DeviceKind::Tv,
        DeviceClass::Mobile | DeviceClass::Other => DeviceKind::Phone,
    }
}

/// Ids of the servers in `family`.
fn servers_of(family: &Family) -> impl Iterator<Item = &str> {
    family
        .roster()
        .active()
        .filter(|m| m.kind == DeviceKind::Server)
        .map(|m| m.device_id.as_str())
}

/// The running LAN node and what lives with it.
struct Running {
    node: Arc<LanNode>,
    _tasks: Vec<AbortOnDrop>,
    _announcement: Option<Registration>,
}

struct HostState {
    /// Tells this invitation from the ones opened after it (BUG-657).
    serial: u64,
    host: PairHost,
    _announcement: Option<Registration>,
}

/// A join request seen on mDNS (SYNC-015).
struct SeenAsk {
    ask: JoinAsk,
    /// mDNS instance it came from (to drop it when it goes).
    instance: String,
    /// Where it came from: an address, or the request itself when unknown
    /// (BUG-043: at most [`join_proto::MAX_PER_ORIGIN`] per origin).
    origin: String,
    first_ms: u64,
    ttl_ms: u64,
    /// This device's answer (BUG-043): the reveal must carry its nonce.
    ack: JoinAck,
    /// The answer as announced on mDNS.
    _ack_announcement: Option<Registration>,
    /// On screen: stays until it runs out, goes or is answered.
    shown: bool,
    /// It came through the account (SUB-043): the id there.
    away: Option<String>,
}

impl SeenAsk {
    fn expires_ms(&self) -> u64 {
        self.first_ms.saturating_add(self.ttl_ms)
    }
}

/// This new device's request to join a family (SYNC-015).
struct Asking {
    ask: JoinAsk,
    expires_ms: u64,
    _announcement: Option<Registration>,
    /// Invitations that refused it: not tried again.
    refused: HashSet<SocketAddr>,
    /// The user of the other device said no (SUB-043).
    no: bool,
    /// The user has to say here, too, that the pictures are the same: this
    /// device has sources, and their passwords would go out (SUB-043).
    hold: bool,
}

/// What an invitation is for.
enum InviteFor {
    /// A 6-digit code to show (UI-019).
    Code,
    /// A new device set up from this one (UI-046): its code and the bundle.
    Setup(PairingCode, Arc<Zeroizing<Vec<u8>>>),
    /// A new device the user allowed to join (SYNC-015): only its key.
    Join(JoinAsk),
}

#[derive(Default)]
struct State {
    family: Option<Family>,
    running: Option<Running>,
    host: Option<HostState>,
    /// Serial of the last invitation opened.
    invites: u64,
    /// Port of the last node, reused on restart so peers keep the address.
    port: u16,
    /// Sync peers visible on mDNS.
    visible: HashSet<String>,
    /// Ops handed to the node in this run.
    published: HashSet<OpId>,
    /// The code this new device shows to be set up from a phone (UI-046).
    setup: Option<SetupRequest>,
    /// Setup invitations that refused this device's code: not tried again.
    setup_refused: HashSet<SocketAddr>,
    /// Join requests for this device's family, by request id (SYNC-015):
    /// shown ones and a queue (BUG-043).
    asks: BTreeMap<String, SeenAsk>,
    /// Declined devices (by signing key, hex) and until when.
    declined: HashMap<String, u64>,
    /// This new device's own join request (SYNC-015).
    asking: Option<Asking>,
    /// While unpaired: this device offers itself as a family to join
    /// (SYNC-015).
    solo: Option<Registration>,
    /// Marks of this device's network sources (BUG-072), sorted.
    source_marks: Vec<String>,
    /// Servers of the family seen on mDNS (SYNC-023), by device id.
    servers_seen: HashMap<String, ServerAddress>,
    /// While paired: the marks `solo` answers lone devices with, sorted,
    /// and whether one of them has the same account (SUB-043).
    answered: (Vec<String>, bool),
    /// The account the user is signed in to (SUB-043).
    account: Option<own::Account>,
    /// This device has sources of any kind.
    has_sources: bool,
    /// While this new device looks for the others of its account.
    finding: Option<own::Finding>,
    /// Requests answered lately.
    tries: own::Tries,
    /// Announced answers «no».
    nos: Vec<own::No>,
    /// Signing keys (hex) of devices the family did not let in.
    refused: HashMap<String, u64>,
    /// Requests that came through the account, by their id there.
    away_in: BTreeMap<String, join_away::AwayMember>,
}

struct Mdns {
    discovery: Discovery,
    advertiser: Advertiser,
}

/// The id of this device, which never changes, and its keys, which do when
/// it leaves its family: that one never takes the removed keys again, and
/// the device must be able to come back (BUG-641).
struct OwnKeys {
    device_id: String,
    keys: Mutex<Arc<DeviceIdentity>>,
}

impl OwnKeys {
    fn new(identity: DeviceIdentity) -> Self {
        Self {
            device_id: identity.device_id().to_owned(),
            keys: Mutex::new(Arc::new(identity)),
        }
    }

    fn device_id(&self) -> &str {
        &self.device_id
    }

    fn get(&self) -> Arc<DeviceIdentity> {
        lock(&self.keys).clone()
    }

    fn public(&self) -> pa_pairing::PublicKeys {
        self.get().public()
    }

    /// New keys, saved first.
    fn renew(&self, store: &dyn SecretStore) -> pa_pairing::Result<()> {
        let identity = DeviceIdentity::generate(self.device_id.clone())?;
        identity.save(store)?;
        *lock(&self.keys) = Arc::new(identity);
        Ok(())
    }
}

struct Inner {
    config: ServiceConfig,
    store: Arc<dyn SecretStore>,
    library: Arc<dyn SyncLibrary>,
    identity: OwnKeys,
    /// The ids this device had before a reinstall ([`account::replaced`]).
    replaced: Vec<String>,
    /// Never held during a call to `store` (BUG-155): on iOS and Android the
    /// store answers through the app's main thread, and that thread asks
    /// for [`SyncService::devices`] and the like, which wait for this lock.
    state: Mutex<State>,
    /// Held while [`ALONE_FILE`] is written: of two notes at once the later
    /// one must stay on disk. Taken before `state`.
    alone_file: Mutex<()>,
    /// Held while `known.json` is read or written (SUB-043). A leaf but for
    /// the subscribers.
    known_file: Mutex<()>,
    /// One change of the saved family at a time; taken before `state`.
    family_io: Mutex<()>,
    mdns: Mutex<Option<Arc<Mdns>>>,
    subscribers: Mutex<Vec<std_mpsc::Sender<ServiceEvent>>>,
    flush: Notify,
    /// Stamps of this device's `pb.*` messages; observes the others'.
    clock: Mutex<HlcClock>,
    /// The last [`LanEvent::Mark`] the event loop has read, and its signal.
    mark: AtomicU64,
    mark_notify: Notify,
    /// The last mark given to a node ([`LanEvent::Mark`]).
    last_mark: Mutex<u64>,
    /// The watcher of join requests (SYNC-015) runs.
    join_watch: std::sync::atomic::AtomicBool,
    /// While alone: the secret of this device's answers to join requests
    /// (BUG-043); a family answers with its family key.
    join_secret: Zeroizing<[u8; 32]>,
    /// Live upload progress (LIB-028): this device's pacer and the board
    /// of the others' uploads.
    uploads: Mutex<Uploads>,
    /// Wakes the upload loop: a report, a subscription, a new watcher.
    upload_notify: Notify,
    /// The remote away from home (SUB-039).
    away: Mutex<away::Away>,
    /// The family made ready for the account (SUB-051).
    account_next: Mutex<Option<account::Next>>,
}

/// Live upload progress of one service (LIB-028).
struct Uploads {
    pacer: Pacer,
    board: Board,
    /// This app shows upload cards: it subscribes every
    /// [`upload::WATCH_RENEW_MS`].
    watching: bool,
    /// When this device last sent its subscription.
    watch_sent_ms: Option<u64>,
    /// When the board was last checked for quiet devices.
    expired_ms: u64,
}

impl Default for Uploads {
    fn default() -> Self {
        Self {
            pacer: Pacer::new(Pace::LAN),
            board: Board::default(),
            watching: false,
            watch_sent_ms: None,
            expired_ms: 0,
        }
    }
}

/// What the upload loop does next.
struct UploadStep {
    frames: Vec<UploadFrame>,
    events: Vec<ServiceEvent>,
    wake_ms: Option<u64>,
}

/// The sync service of one app. Dropping it stops everything.
pub struct SyncService {
    inner: Arc<Inner>,
    runtime: Option<Runtime>,
}

impl Drop for SyncService {
    fn drop(&mut self) {
        {
            let mut state = lock(&self.inner.state);
            state.running = None;
            state.host = None;
        }
        if let Some(rt) = self.runtime.take() {
            rt.shutdown_background();
        }
    }
}

impl crate::folder::FolderPeer for SyncService {
    fn device_id(&self) -> &str {
        self.device_id()
    }

    fn folder_trust(&self) -> Option<Box<dyn crate::folder::FolderTrust>> {
        Some(Box::new(self.folder_trust()?))
    }

    fn library_changed(&self) {
        self.library_changed();
    }
}

impl crate::folder::CloudPeer for SyncService {
    fn cloud_pending(&self) {
        self.cloud_pending();
    }

    fn family_mail(&self) -> std::result::Result<Option<(String, String)>, String> {
        self.family_mail().map_err(|e| e.to_string())
    }

    fn take_family_mail(&self, text: &str) -> std::result::Result<bool, String> {
        self.take_family_mail(text).map_err(|e| e.to_string())
    }

    fn account_tie(&self) -> Option<crate::account::AccountTie> {
        self.read_tie()
    }

    fn tie_account(&self, tie: &crate::account::AccountTie) -> std::result::Result<(), String> {
        self.write_tie(tie).map_err(|e| e.to_string())
    }
}

impl SyncService {
    /// Loads (or creates) this device's keys from `store` and its family
    /// from `config.dir`. Nothing runs until [`start`](Self::start),
    /// [`invite`](Self::invite) or [`join`](Self::join).
    pub fn open(
        config: ServiceConfig,
        store: Arc<dyn SecretStore>,
        library: Arc<dyn SyncLibrary>,
    ) -> Result<Self> {
        std::fs::create_dir_all(&config.dir)?;
        // A store that does not answer now is no proof of "no family".
        let family = Family::load(store.as_ref(), &config.roster_path());
        let no_family = matches!(family, Ok(None)) && !config.roster_path().exists();
        let checked = config.own_keys_path().exists();
        let new_device = || -> Result<DeviceIdentity> {
            let id = format!("k{}", uuid::Uuid::now_v7().simple());
            let identity = DeviceIdentity::generate(id)?;
            identity.save(store.as_ref())?;
            Ok(identity)
        };
        let identity = match DeviceIdentity::load(store.as_ref())? {
            // BUG-724: a reinstall, or tvOS cleared the caches: the files are
            // gone, the secrets are not. What this device wrote to the cloud
            // is all that is left of its history. Under the same id it would
            // take that for its own journal and begin it anew, and new keys
            // would make the old lines a stranger's. As another device it
            // reads them like anybody's.
            Some(old) if no_family && !checked && Family::key_is_kept(store.as_ref())? => {
                account::note_replaced(store.as_ref(), old.device_id())?;
                let identity = new_device()?;
                if let Err(e) = Family::forget(store.as_ref(), &config.roster_path()) {
                    tracing::warn!(error = %e, "sync: old family key not deleted");
                }
                identity
            }
            // Apps before BUG-641 kept the keys after leaving a family, and
            // it never takes them again. Whether that happened is not
            // known, so a device alone gets new ones, once.
            Some(old) if no_family && !checked => {
                let identity = DeviceIdentity::generate(old.device_id())?;
                identity.save(store.as_ref())?;
                identity
            }
            Some(identity) => identity,
            None => new_device()?,
        };
        // Another family's key or a broken roster: start without one.
        let family = family.unwrap_or_default();
        if no_family
            && !checked
            && let Err(e) = std::fs::write(config.own_keys_path(), "1")
        {
            tracing::warn!(error = %e, "sync: own-keys not written");
        }
        let replaced = account::replaced(store.as_ref())?;
        let clock = HlcClock::new(identity.device_id())
            .map_err(|e| ServiceError::new("pairing", e.to_string()))?;
        let mut join_secret = Zeroizing::new([0u8; 32]);
        getrandom::fill(join_secret.as_mut())
            .map_err(|e| ServiceError::new("pairing", e.to_string()))?;
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("pa-sync")
            .enable_all()
            .build()?;
        Ok(Self {
            inner: Arc::new(Inner {
                config,
                store,
                library,
                identity: OwnKeys::new(identity),
                replaced,
                alone_file: Mutex::new(()),
                known_file: Mutex::new(()),
                state: Mutex::new(State {
                    family,
                    ..State::default()
                }),
                family_io: Mutex::new(()),
                mdns: Mutex::new(None),
                subscribers: Mutex::new(Vec::new()),
                flush: Notify::new(),
                clock: Mutex::new(clock),
                mark: AtomicU64::new(0),
                mark_notify: Notify::new(),
                last_mark: Mutex::new(0),
                join_watch: std::sync::atomic::AtomicBool::new(false),
                join_secret,
                uploads: Mutex::new(Uploads::default()),
                upload_notify: Notify::new(),
                away: Mutex::new(away::Away::default()),
                account_next: Mutex::new(None),
            }),
            runtime: Some(runtime),
        })
    }

    fn rt(&self) -> &Runtime {
        self.runtime.as_ref().expect("runtime lives until drop")
    }

    /// This device's id (also the HLC device of its ops).
    pub fn device_id(&self) -> &str {
        self.inner.identity.device_id()
    }

    /// Fingerprint of this device's signing key.
    pub fn fingerprint(&self) -> String {
        self.inner.identity.public().fingerprint()
    }

    /// Events from now on. Every call is a new subscription; dropping the
    /// receiver ends it.
    pub fn subscribe(&self) -> std_mpsc::Receiver<ServiceEvent> {
        let (tx, rx) = std_mpsc::channel();
        lock(&self.inner.subscribers).push(tx);
        rx
    }

    /// Id of this device's family, if it has one.
    pub fn family_id(&self) -> Option<String> {
        lock(&self.inner.state)
            .family
            .as_ref()
            .map(|f| f.family_id().to_owned())
    }

    /// The family id a new device asks for to join this one (SYNC-015):
    /// its family's, or the one it founds on the first allowed join.
    pub fn offered_family_id(&self) -> String {
        self.inner.own_family_id(&lock(&self.inner.state))
    }

    /// The family's keys for sync through a shared folder (BUG-040): this
    /// device signs its op lines with them, the others' are checked against
    /// the current roster. `None` without a family: the folder then reads
    /// and writes no ops. Ask again every round, the roster changes.
    pub fn folder_trust(&self) -> Option<pa_pairing::opsig::OpSigner> {
        lock(&self.inner.state)
            .family
            .as_ref()
            .map(pa_pairing::opsig::OpSigner::new)
    }

    /// Proof for the own server `server_id` that this device is in its
    /// family, over the server's `challenge` (SRV-029): the server signs the
    /// device in as `user` without a password. `None` when that server is not
    /// an active member of this device's family, or `server_sig` does not
    /// prove that the certificate `fingerprint` this device sees is its own
    /// (another server passes the challenge on): nothing is signed for
    /// others, and they do not get the device list.
    pub fn server_proof(
        &self,
        server_id: &str,
        challenge: &str,
        server_sig: &str,
        fingerprint: &str,
        user: &str,
    ) -> Option<ServerProof> {
        let roster = {
            let state = lock(&self.inner.state);
            let family = state.family.as_ref()?;
            let server = pa_pairing::auth::verify_challenge(
                family.roster(),
                server_id,
                challenge,
                fingerprint,
                server_sig,
            )
            .ok()?;
            if server.kind != DeviceKind::Server {
                return None;
            }
            family.roster().to_json()
        };
        let nonce = pa_pairing::auth::nonce().ok()?;
        let identity = self.inner.identity.get();
        Some(ServerProof {
            device_id: identity.device_id().to_owned(),
            sig: pa_pairing::auth::AccountSignIn {
                device_id: identity.device_id(),
                server_id,
                nonce: &nonce,
                challenge,
                fingerprint,
                user,
            }
            .sign(&identity),
            nonce,
            family: roster,
        })
    }

    /// Whether this device has other devices; the account is none (SUB-051).
    pub fn has_devices(&self) -> bool {
        self.inner.has_others(&lock(&self.inner.state))
    }

    /// Whether this device has other active members in its family, the
    /// account among them.
    pub fn is_paired(&self) -> bool {
        lock(&self.inner.state)
            .family
            .as_ref()
            .is_some_and(|f| f.roster().active().count() > 1)
    }

    /// The running node's journal as wire frames (diagnostics, tests);
    /// empty when sync does not run.
    pub fn journal_frames(&self) -> Vec<String> {
        lock(&self.inner.state)
            .running
            .as_ref()
            .map(|r| r.node.journal_frames())
            .unwrap_or_default()
    }

    /// Whether the LAN node runs.
    pub fn is_running(&self) -> bool {
        lock(&self.inner.state).running.is_some()
    }

    /// The device this one is connected to as its hub; `None` when this
    /// device is the hub, alone, or not running.
    pub fn hub(&self) -> Option<String> {
        lock(&self.inner.state)
            .running
            .as_ref()
            .and_then(|r| r.node.hub())
    }

    /// Port of the LAN node, if it runs.
    pub fn sync_addr(&self) -> Option<SocketAddr> {
        lock(&self.inner.state)
            .running
            .as_ref()
            .map(|r| r.node.local_addr())
    }

    /// The devices of the family (this one first), without revoked ones.
    /// Empty while this device has no family.
    pub fn devices(&self) -> Vec<DeviceStatus> {
        self.inner.devices()
    }

    /// Starts the LAN node if this device is paired. Returns whether it
    /// runs. Safe to call again.
    pub fn start(&self) -> Result<bool> {
        self.rt().block_on(Inner::start(&self.inner))
    }

    /// Stops the LAN node (the app goes to the background or quits).
    pub fn stop(&self) {
        let mut state = lock(&self.inner.state);
        state.running = None;
        state.solo = None;
        // Nobody hears who leaves while the node is stopped (EXT-005); the
        // next start is told who is visible then.
        state.visible.clear();
    }

    /// Another transport (the shared folder, SYNC-007) wrote changes of
    /// other devices into the library: tells the subscribers, as the LAN
    /// does with [`ServiceEvent::LibraryChanged`].
    pub fn library_changed(&self) {
        self.inner.load_refused();
        self.inner.emit(&ServiceEvent::LibraryChanged);
    }

    /// The family's roster and key for the other devices, for a storage
    /// nobody trusts (SYNC-022): `(mark, text)`, one sealed line for each
    /// receiver ([`pa_pairing::mail`]). The mark changes when the others
    /// have to hear of something. `None` without a family.
    pub fn family_mail(&self) -> Result<Option<(String, String)>> {
        let Some(family) = self.inner.family_copy() else {
            return Ok(None);
        };
        // A round of the cloud begins: whatever became of the home network,
        // the library seals with the key of the family it is in (BUG-705).
        self.inner.library.set_seal_key(Some(seal_key(&family)));
        let text = account::letter(&family)?;
        Ok(Some((family.mark(), text)))
    }

    /// Takes over what [`Self::family_mail`] of another device says: devices
    /// it admitted or removed, a new family key. Lines for others, of
    /// strangers or damaged ones are skipped. `true` when something changed.
    /// When this device was removed, it leaves the family, as on the LAN.
    pub fn take_family_mail(&self, text: &str) -> Result<bool> {
        self.rt().block_on(Inner::take_mail(&self.inner, text))
    }

    /// Own changes wait for the cloud: tells the subscribers
    /// ([`ServiceEvent::CloudPending`]).
    pub fn cloud_pending(&self) {
        self.inner.emit(&ServiceEvent::CloudPending);
    }

    /// Tells the service that the library queued new ops: send them now.
    pub fn flush(&self) {
        self.inner.flush.notify_one();
    }

    /// A sync peer at a known address (tests, or an address remembered
    /// from pairing when mDNS is not available).
    pub fn peer_up(&self, device_id: &str, class: DeviceClass, addr: SocketAddr) {
        if let Some(r) = &lock(&self.inner.state).running {
            r.node.peer_up(device_id, class, addr);
        }
    }

    /// Opens an invitation: founds a family first if this device has none.
    /// Replaces an open invitation.
    pub fn invite(&self) -> Result<Invite> {
        self.rt()
            .block_on(Inner::invite(&self.inner, InviteFor::Code))
    }

    /// Sets up a new device from this one (UI-046): `request` is the QR
    /// code the new device shows (`kinolune://setup?…`) or its 6 digits.
    /// Opens an invitation with that code (founding a family first if this
    /// device has none), announced as a setup invitation; the device that
    /// joins with it gets `bundle` sealed with the family key right after
    /// the welcome. [`ServiceEvent::Paired`] tells when it joined. Replaces
    /// an open invitation; the bundle is dropped when the invitation closes.
    pub fn invite_setup(&self, request: &str, bundle: Zeroizing<Vec<u8>>) -> Result<Invite> {
        let request = SetupRequest::parse(request)
            .map_err(|_| ServiceError::new("invalid_code", "not a setup code"))?;
        let code = PairingCode::parse(request.code())?;
        self.rt().block_on(Inner::invite(
            &self.inner,
            InviteFor::Setup(code, Arc::new(bundle)),
        ))
    }

    /// A new device offers to be set up from a phone (UI-046): a fresh
    /// 6-digit code and the QR code to show. Replaces an earlier offer.
    /// Fails with `already_paired` while this device has other devices.
    pub fn setup_offer(&self) -> Result<SetupOffer> {
        let mut state = lock(&self.inner.state);
        if self.inner.has_others(&state) {
            return Err(ServiceError::new(
                "already_paired",
                "this device already has paired devices",
            ));
        }
        let code = PairingCode::digits()?;
        let request = SetupRequest::new(code.expose(), Some(&self.inner.config.name))
            .map_err(|_| ServiceError::new("pairing", "setup code"))?;
        let offer = SetupOffer {
            code: request.code().to_owned(),
            qr: request.to_uri(),
        };
        state.setup = Some(request);
        state.setup_refused.clear();
        Ok(offer)
    }

    /// Withdraws the offer of [`setup_offer`](Self::setup_offer).
    pub fn setup_cancel(&self) {
        let mut state = lock(&self.inner.state);
        state.setup = None;
        state.setup_refused.clear();
    }

    /// Looks for a phone that opened a setup invitation with this device's
    /// code ([`invite_setup`](Self::invite_setup) there) for up to
    /// `timeout`, and joins its family. `hint`: an inviter's address when
    /// mDNS cannot see it (tests). Returns `None` when no phone answered in
    /// time (call again while the offer is shown). On success the offer is
    /// used up and sync runs.
    pub fn setup_wait(
        &self,
        timeout: Duration,
        hint: Option<SocketAddr>,
    ) -> Result<Option<SetupReceived>> {
        self.rt()
            .block_on(Inner::setup_wait(&self.inner, timeout, hint))
    }

    /// Closes the open invitation.
    pub fn cancel_invite(&self) {
        lock(&self.inner.state).host = None;
    }

    /// The open invitation's address, if any.
    pub fn invite_addr(&self) -> Option<SocketAddr> {
        lock(&self.inner.state)
            .host
            .as_ref()
            .filter(|h| h.host.is_open())
            .map(|h| h.host.local_addr())
    }

    /// Families whose devices this device sees on the LAN (SYNC-015), the
    /// largest first; empty while this device has other devices or mDNS is
    /// off. The first call starts looking: call it again every few
    /// seconds while the offer is on screen.
    pub fn families_nearby(&self) -> Vec<NearbyFamily> {
        self.inner.families_nearby()
    }

    /// The addresses of this device's sources (BUG-072): their
    /// [`source_mark`]s go into the lone device's offer on mDNS, so another
    /// lone device with the same source can say so. Local folders are
    /// skipped; at most [`MAX_SOURCE_MARKS`]. Re-announces only on change.
    /// A device of a family announces none by itself: while a lone device is
    /// in sight, it answers with those of its marks both have.
    pub fn set_source_marks(&self, addresses: &[String]) {
        Inner::set_source_marks(&self.inner, addresses);
    }

    /// Asks to join `family_id` (one of [`families_nearby`](Self::families_nearby))
    /// without a code (SYNC-015): announces the request on the LAN, where
    /// every trusted device of that family shows it with this device's name
    /// and the same short code. Replaces an earlier request. Fails with
    /// `already_paired` while this device has other devices.
    pub fn join_ask(&self, family_id: &str) -> Result<JoinAskShown> {
        Inner::join_ask(&self.inner, family_id)
    }

    /// Waits up to `timeout` for a trusted device to allow the request of
    /// [`join_ask`](Self::join_ask), and joins. `hint`: a member's
    /// invitation address when mDNS cannot see it (tests). `None`: nobody
    /// allowed it yet (call again while it is shown); `expired` once the
    /// request ran out ([`join_proto::ASK_TTL_MS`]). On success sync runs.
    pub fn join_ask_wait(
        &self,
        timeout: Duration,
        hint: Option<SocketAddr>,
    ) -> Result<Option<DeviceStatus>> {
        self.rt()
            .block_on(Inner::join_ask_wait(&self.inner, timeout, hint))
    }

    /// Withdraws the request of [`join_ask`](Self::join_ask).
    pub fn join_ask_cancel(&self) {
        let asking = lock(&self.inner.state).asking.take();
        drop(asking);
    }

    /// The short code of this device's open request, once a trusted device
    /// answered it (BUG-043); `None` before that or without a request.
    pub fn join_ask_code(&self) -> Option<String> {
        lock(&self.inner.state)
            .asking
            .as_ref()
            .and_then(|a| a.ask.short_code())
    }

    /// The four pictures of this device's open request, once a trusted
    /// device that knows them answered it (SUB-043); it shows the same.
    pub fn join_ask_pictures(&self) -> Option<[u8; join_proto::PICTURES]> {
        lock(&self.inner.state)
            .asking
            .as_ref()
            .and_then(|a| a.ask.picture_ids())
    }

    /// TXT of this device's answers to the join requests it knows (tests
    /// without mDNS hand them to [`note_join_ack`](Self::note_join_ack)).
    pub fn join_acks_txt(&self) -> Vec<Vec<(String, String)>> {
        let state = lock(&self.inner.state);
        let open = state.asks.values().filter(|seen| seen.away.is_none());
        open.map(|seen| seen.ack.to_txt())
            .chain(state.nos.iter().map(|no| no.ack.to_txt()))
            .collect()
    }

    /// Takes a trusted device's answer to this device's request seen on the
    /// LAN (the mDNS watcher calls it; tests without mDNS too): `txt` of a
    /// `_alpha-pair._tcp` service. Returns whether it took it (then the
    /// request reveals its nonce and [`join_ask_code`](Self::join_ask_code)
    /// is known).
    pub fn note_join_ack(&self, txt: &[(String, String)]) -> bool {
        JoinAck::from_txt(|k| {
            txt.iter()
                .find(|(n, _)| n.eq_ignore_ascii_case(k))
                .map(|(_, v)| v.as_str())
        })
        .is_some_and(|ack| self.inner.take_ack(&ack))
    }

    /// New devices asking to join this family now (SYNC-015), oldest
    /// first. [`ServiceEvent::JoinRequestsChanged`] tells when it changes.
    pub fn join_requests(&self) -> Vec<JoinRequestInfo> {
        self.inner.join_requests()
    }

    /// Lets the device of `request_id` join (one tap «Разрешить»): opens an
    /// invitation that admits only its key. [`ServiceEvent::Paired`] tells
    /// when it joined. Replaces an open invitation.
    pub fn join_allow(&self, request_id: &str) -> Result<()> {
        let (seen, dropped) = {
            let mut state = lock(&self.inner.state);
            let now = now_ms();
            let shown = state
                .asks
                .get(request_id)
                .is_some_and(|seen| seen.shown && seen.expires_ms() > now);
            let seen = if shown {
                state.asks.remove(request_id)
            } else {
                None
            };
            (seen, promote_asks(&mut state, now))
        };
        drop(dropped);
        let Some(SeenAsk { ask, away, .. }) = seen else {
            return Err(ServiceError::new(
                "expired",
                "the request is no longer open",
            ));
        };
        self.inner.emit(&ServiceEvent::JoinRequestsChanged);
        if let Some(id) = away {
            return self.inner.away_invite(&id, ask);
        }
        self.rt()
            .block_on(Inner::invite(&self.inner, InviteFor::Join(ask)))
            .map(drop)
    }

    /// Declines `request_id`: the device is told so and is not shown again on
    /// any device of the family, until the user takes it back
    /// ([`forgive_device`](Self::forgive_device), SUB-043). A library that
    /// does not keep it forgets it after [`join_proto::DECLINE_COOLDOWN_MS`].
    pub fn join_decline(&self, request_id: &str) {
        let (seen, dropped) = {
            let mut state = lock(&self.inner.state);
            let now = now_ms();
            let seen = state.asks.remove(request_id);
            state.declined.insert(
                request_id.to_owned(),
                now.saturating_add(join_proto::DECLINE_COOLDOWN_MS),
            );
            (seen, promote_asks(&mut state, now))
        };
        drop(dropped);
        if let Some(seen) = seen {
            self.inner.refuse(request_id, &seen.ask.name, seen.ask.kind);
            let ack = seen.ack.clone();
            let away = seen.away.clone();
            // The answer goes first: the refusal has the same name.
            drop(seen);
            match away {
                Some(id) => self.inner.away_no(&id),
                None => self.inner.announce_no(request_id, ack.refusal()),
            }
        }
        self.inner.emit(&ServiceEvent::JoinRequestsChanged);
    }

    /// TXT of this device's open join request, as announced (tests without
    /// mDNS hand it to [`note_join_request`](Self::note_join_request)).
    pub fn join_ask_txt(&self) -> Option<Vec<(String, String)>> {
        lock(&self.inner.state)
            .asking
            .as_ref()
            .map(|a| a.ask.to_txt())
    }

    /// Takes a join request seen on the LAN (the mDNS watcher calls it;
    /// tests without mDNS too): `txt` of a `_alpha-pair._tcp` service.
    /// Returns whether the list changed.
    pub fn note_join_request(&self, instance: &str, txt: &[(String, String)]) -> bool {
        self.note_join_request_from(instance, None, txt)
    }

    /// [`note_join_request`](Self::note_join_request) with the address it
    /// came from (BUG-043: at most [`join_proto::MAX_PER_ORIGIN`] requests
    /// per address are known at once). Returns whether the shown list
    /// changed.
    pub fn note_join_request_from(
        &self,
        instance: &str,
        origin: Option<IpAddr>,
        txt: &[(String, String)],
    ) -> bool {
        let changed = self.inner.note_ask(instance, origin, |k| {
            txt.iter()
                .find(|(n, _)| n.eq_ignore_ascii_case(k))
                .map(|(_, v)| v.as_str())
        });
        if changed {
            self.inner.emit(&ServiceEvent::JoinRequestsChanged);
        }
        changed
    }

    /// Joins the family of another device: `input` is a scanned QR code
    /// (`projectalpha://pair?…`) or a typed 6-digit code (the inviter is
    /// then looked up on mDNS). Returns the inviter. Fails with
    /// `already_paired` while this device has other devices.
    pub fn join(&self, input: &str) -> Result<DeviceStatus> {
        self.rt().block_on(Inner::join(&self.inner, input))
    }

    /// Connects the user's server (SYNC-023) with the code of its open
    /// invitation. A device without a family joins the server's; when it
    /// has other devices, the server joins their family instead, so all of
    /// them sync with it. For a server already in the family only the
    /// address changes. Returns the server.
    ///
    /// Fails with `server_in_use` when both have devices of their own.
    pub fn connect_server(
        &self,
        server_id: &str,
        address: ServerAddress,
        code: &str,
    ) -> Result<DeviceStatus> {
        self.rt()
            .block_on(Inner::connect_server(&self.inner, server_id, address, code))
    }

    /// The server `server_id` of the family is at `address` now (another
    /// network, a new port). Returns whether it is in the family.
    pub fn set_server_address(&self, server_id: &str, address: ServerAddress) -> Result<bool> {
        if !self.inner.is_family_server(server_id) {
            return Ok(false);
        }
        self.inner.keep_server(server_id, address)?;
        Ok(true)
    }

    /// This device is in another network now: the family's servers are
    /// looked for anew, at home first ([`LanConfig::routes`]).
    pub fn network_changed(&self) {
        if let Some(running) = &lock(&self.inner.state).running {
            running.node.network_changed();
        }
    }

    /// Removes a device from the family. For another device: revokes it
    /// (the family key rotates; the others learn it on their next link).
    /// For this device: leaves the family (forgets it and stops syncing).
    pub fn unpair(&self, device_id: &str) -> Result<()> {
        self.rt().block_on(Inner::unpair(&self.inner, device_id))
    }

    /// Heartbeat of the playback session (SYNC-003): what this device plays
    /// now, stamped with its clock and the TTL of `state`. Call it every
    /// [`handoff::HEARTBEAT_INTERVAL_MS`] while playing and at once on
    /// pause, seek, stop and going to the background. Ephemeral: nothing is
    /// stored. A no-op while sync does not run.
    pub fn heartbeat(
        &self,
        profile: &str,
        key: &MediaKey,
        position_ms: u64,
        duration_ms: Option<u64>,
        state: PlayState,
    ) -> Result<()> {
        self.heartbeat_keys(
            profile,
            &ItemKeys::single(key.clone()),
            position_ms,
            duration_ms,
            state,
        )
    }

    /// [`heartbeat`](Self::heartbeat) with every key of the title
    /// (SYNC-004): devices that key it differently find it by an alias.
    pub fn heartbeat_keys(
        &self,
        profile: &str,
        keys: &ItemKeys,
        position_ms: u64,
        duration_ms: Option<u64>,
        state: PlayState,
    ) -> Result<()> {
        if !self.is_running() {
            return Ok(());
        }
        let hlc = self.inner.stamp();
        self.playback(PlaybackUpdate {
            aliases: keys.alias_texts(),
            profile: profile.to_owned(),
            key: keys.key.clone(),
            position_ms,
            duration_ms: duration_ms.filter(|d| *d > 0),
            rate: 1.0,
            state,
            hlc,
            ttl_ms: Some(handoff::ttl_for(state)),
        })
    }

    /// This device starts playing `key` (SYNC-003): other devices of the
    /// profile get `pb.takeover` and pause it if their setting allows.
    pub fn start_playing(&self, profile: &str, key: &MediaKey) -> Result<()> {
        self.start_playing_keys(profile, &ItemKeys::single(key.clone()))
    }

    /// [`start_playing`](Self::start_playing) with every key of the title
    /// (SYNC-004).
    pub fn start_playing_keys(&self, profile: &str, keys: &ItemKeys) -> Result<()> {
        if !self.is_running() {
            return Ok(());
        }
        let hlc = self.inner.stamp();
        self.takeover(Takeover {
            aliases: keys.alias_texts(),
            profile: profile.to_owned(),
            key: keys.key.clone(),
            hlc,
        })
    }

    /// Pulls what the hub has and this device lacks, waiting at most
    /// `timeout` ([`handoff::PULL_TIMEOUT_MS`] before playing). Ops that
    /// arrive are applied to the library before this returns. `true` when
    /// the hub answered in time or there is none; `false` on timeout or
    /// while sync does not run.
    pub fn refresh(&self, timeout: Duration) -> bool {
        let node = lock(&self.inner.state)
            .running
            .as_ref()
            .map(|r| Arc::clone(&r.node));
        let Some(node) = node else { return false };
        let started = std::time::Instant::now();
        let asked = node.is_linked_up();
        let answered = self.rt().block_on(node.refresh(timeout));
        if answered && asked {
            // The ops of the answers reach the library through the event
            // loop: wait until it has read past them all (within what is
            // left of `timeout`, plus a little for the last ops).
            let left = timeout
                .saturating_sub(started.elapsed())
                .max(Duration::from_millis(50));
            self.rt().block_on(self.inner.applied(&node, left));
        }
        answered
    }

    /// The last `pb.update` of another device for `key` in `profile`, if
    /// one is known (it may be old: see [`handoff::is_current`]).
    pub fn remote_playback(&self, profile: &str, key: &MediaKey) -> Option<PlaybackUpdate> {
        self.remote_playback_keys(profile, &ItemKeys::single(key.clone()))
    }

    /// The last `pb.update` of another device for the title with `keys`
    /// (SYNC-004): its key or one of its aliases is one of `keys`.
    pub fn remote_playback_keys(&self, profile: &str, keys: &ItemKeys) -> Option<PlaybackUpdate> {
        self.playback_updates()
            .into_iter()
            .filter(|u| u.profile == profile && keys.matches(&u.key, &u.aliases))
            .max_by(|a, b| a.hlc.cmp(&b.hlc))
    }

    /// The clocks of this device and its peers (SYNC-018): offsets to the
    /// cluster time, «часы расходятся», the conflict log size.
    pub fn clock_status(&self) -> crate::skew::ClockStatus {
        self.inner.config.lan.time.status()
    }

    /// The conflict log: ops from the future (SYNC-018).
    pub fn clock_conflicts(&self) -> Vec<crate::skew::FutureOp> {
        self.inner.config.lan.time.conflicts()
    }

    /// What other devices play right now ([`handoff::is_playing_now`]),
    /// newest first: the "Continue on this device" banner. Their stamps
    /// and this check are on the cluster time (ADR-0044, SYNC-018).
    pub fn playing_elsewhere(&self) -> Vec<PlaybackUpdate> {
        let now = self.inner.config.lan.time.now();
        let mut out: Vec<PlaybackUpdate> = self
            .playback_updates()
            .into_iter()
            .filter(|u| handoff::is_playing_now(u, now))
            .collect();
        out.sort_by(|a, b| b.hlc.cmp(&a.hlc));
        out
    }

    fn playback_updates(&self) -> Vec<PlaybackUpdate> {
        lock(&self.inner.state)
            .running
            .as_ref()
            .map(|r| r.node.playback_updates())
            .unwrap_or_default()
    }

    /// Asks the family for input into a field of this device (UI-027):
    /// a phone opens its input sheet. Returns the session id, or `None`
    /// while sync does not run. The current text goes sealed (never for a
    /// secret field).
    pub fn input_request(&self, request: &InputRequest) -> Result<Option<String>> {
        if !self.is_running() {
            return Ok(None);
        }
        let session = uuid::Uuid::now_v7().simple().to_string();
        let mut frame = self.input_frame(&session, InputAction::Request);
        frame.field = Some(request.field);
        frame.label = request.label.as_ref().map(|l| clip_label(l));
        frame.secret = request.secret;
        frame.ttl_ms = Some(input::REQUEST_TTL_MS);
        if !request.secret && !request.text.is_empty() {
            frame.sealed = Some(self.seal_input(&session, &request.text)?);
        }
        self.send_input(frame)?;
        Ok(Some(session))
    }

    /// Sends a frame of the input `session` to `to` (`None`: every
    /// device): [`InputAction::Open`], [`InputAction::Text`] or
    /// [`InputAction::Submit`] with the whole `text`, or
    /// [`InputAction::Cancel`]. `text` goes sealed; `secret` marks it as a
    /// password. A no-op while sync does not run.
    pub fn input_send(
        &self,
        session: &str,
        to: Option<&str>,
        action: InputAction,
        text: Option<&str>,
        secret: bool,
    ) -> Result<()> {
        if !self.is_running() {
            return Ok(());
        }
        let mut frame = self.input_frame(session, action);
        frame.to = to.map(str::to_owned);
        frame.secret = secret;
        if let Some(text) = text {
            frame.sealed = Some(self.seal_input(session, text)?);
        }
        self.send_input(frame)
    }

    /// Hands music to the device `to` (MUS-015): [`MusicAction::Push`]
    /// with this device's `queue` JSON (sealed with the family key), or
    /// [`MusicAction::Pull`] to ask for its queue. `session` answers a
    /// pull with its id; `None` starts a new one. Returns the session id,
    /// or `None` while sync does not run.
    pub fn music_send(
        &self,
        to: &str,
        action: MusicAction,
        queue: Option<&str>,
        session: Option<&str>,
    ) -> Result<Option<String>> {
        if !self.is_running() {
            return Ok(None);
        }
        let session = session
            .map(str::to_owned)
            .unwrap_or_else(|| uuid::Uuid::now_v7().simple().to_string());
        let hlc = self.inner.stamp();
        let mut frame = MusicFrame::new(&session, action, to, hlc);
        if let Some(queue) = queue {
            let key = lock(&self.inner.state)
                .family
                .as_ref()
                .map(seal_key)
                .ok_or_else(|| ServiceError::new("pairing", "no family"))?;
            frame.sealed = Some(
                music::seal_queue(&key, &session, queue)
                    .map_err(|e| ServiceError::new("invalid", e.to_string()))?,
            );
        }
        frame
            .validate()
            .map_err(|e| ServiceError::new("invalid", e.to_string()))?;
        if let Some(r) = &lock(&self.inner.state).running {
            r.node
                .music(frame)
                .map_err(|e| ServiceError::new("io", e.to_string()))?;
        }
        Ok(Some(session))
    }

    /// Tells the family which Twitch stream this device plays (TWI-038):
    /// `state` is the app's JSON, sealed with the family key; `to` one
    /// device or, `None`, all. The app resends a `Watching` state every
    /// [`twitch_watch::RESEND_MS`]. Returns `false` while sync does not run.
    pub fn twitch_watch_send(
        &self,
        action: TwitchWatchAction,
        to: Option<&str>,
        state: &str,
    ) -> Result<bool> {
        if !self.is_running() {
            return Ok(false);
        }
        let hlc = self.inner.stamp();
        let key = lock(&self.inner.state)
            .family
            .as_ref()
            .map(seal_key)
            .ok_or_else(|| ServiceError::new("pairing", "no family"))?;
        let sealed = twitch_watch::seal_state(&key, &hlc.device, state)
            .map_err(|e| ServiceError::new("invalid", e.to_string()))?;
        let frame = TwitchWatchFrame {
            action,
            hlc,
            to: to.map(str::to_owned),
            sealed,
        };
        frame
            .validate()
            .map_err(|e| ServiceError::new("invalid", e.to_string()))?;
        if let Some(r) = &lock(&self.inner.state).running {
            r.node
                .twitch_watch(frame)
                .map_err(|e| ServiceError::new("io", e.to_string()))?;
        }
        Ok(true)
    }

    /// A remote for another device (UI-050). [`RemoteAction::State`] and
    /// [`RemoteAction::Ended`] tell what this device's player does (`to`
    /// `None`: the whole family), [`RemoteAction::Command`] goes to the one
    /// device that does it. `body` is the app's JSON, sealed with the family
    /// key. The app resends a state every [`crate::remote::RESEND_MS`].
    /// Devices without a link at home get it as [`ServiceEvent::RemoteAway`],
    /// if they can be reached that way (SUB-039). Returns `false` when there
    /// is no way out: sync does not run and nobody is reachable away.
    pub fn remote_send(&self, action: RemoteAction, to: Option<&str>, body: &str) -> Result<bool> {
        let away = self.inner.away_receivers(to);
        // A frame for one device takes one way.
        let home = self.is_running() && (to.is_none() || away.is_empty());
        if !home && away.is_empty() {
            return Ok(false);
        }
        let hlc = self.inner.stamp();
        let key = lock(&self.inner.state)
            .family
            .as_ref()
            .map(seal_key)
            .ok_or_else(|| ServiceError::new("pairing", "no family"))?;
        let frame = RemoteFrame::seal(&key, action, hlc, to, body)
            .map_err(|e| ServiceError::new("invalid", e.to_string()))?;
        frame
            .validate()
            .map_err(|e| ServiceError::new("invalid", e.to_string()))?;
        self.inner.post_away(&away, &frame)?;
        if home && let Some(r) = &lock(&self.inner.state).running {
            r.node
                .remote(frame)
                .map_err(|e| ServiceError::new("io", e.to_string()))?;
        }
        Ok(true)
    }

    /// Reports a library upload of this device (LIB-028), as often as the
    /// app likes: the pacer sends it to the family at 10 Hz while another
    /// device shows its card, else once a second, a new state at once.
    /// Kept while sync is off; sent when it runs.
    pub fn upload_report(&self, id: &str, state: UploadState, done: u64, size: u64) {
        lock(&self.inner.uploads)
            .pacer
            .report(id, state, done, size, now_ms());
        self.inner.upload_notify.notify_one();
    }

    /// This app shows upload cards (`true`) or no longer does: while on,
    /// it subscribes to the family's progress every
    /// [`upload::WATCH_RENEW_MS`] for [`upload::WATCH_TTL_MS`].
    pub fn upload_watch(&self, on: bool) {
        let mut u = lock(&self.inner.uploads);
        if u.watching != on {
            u.watching = on;
            u.watch_sent_ms = None;
        }
        drop(u);
        self.inner.upload_notify.notify_one();
    }

    /// Asks device `to` to cancel its uploads `ids` (LIB-028). A no-op
    /// while sync does not run.
    pub fn upload_cancel(&self, to: &str, ids: Vec<String>) -> Result<()> {
        let hlc = self.inner.stamp();
        let frame = UploadFrame::cancelling(hlc, to, ids);
        frame
            .validate()
            .map_err(|e| ServiceError::new("invalid", e.to_string()))?;
        if let Some(r) = &lock(&self.inner.state).running {
            r.node
                .upload(frame)
                .map_err(|e| ServiceError::new("io", e.to_string()))?;
        }
        Ok(())
    }

    /// The other devices' library uploads now (LIB-028), quiet ones as
    /// [`UploadState::Offline`].
    pub fn uploads(&self) -> Vec<RemoteUpload> {
        lock(&self.inner.uploads).board.uploads(now_ms())
    }

    /// `up` traffic of this device's node so far (LIB-028); zero while
    /// sync does not run.
    pub fn upload_traffic(&self) -> upload::Traffic {
        lock(&self.inner.state)
            .running
            .as_ref()
            .map(|r| r.node.upload_traffic())
            .unwrap_or_default()
    }

    /// This device's uploads as last reported (LIB-028).
    pub fn local_uploads(&self) -> Vec<UploadTick> {
        lock(&self.inner.uploads).pacer.local()
    }

    fn input_frame(&self, session: &str, action: InputAction) -> InputFrame {
        let hlc = self.inner.stamp();
        InputFrame::new(session, action, hlc)
    }

    fn seal_input(&self, session: &str, text: &str) -> Result<String> {
        let key = lock(&self.inner.state)
            .family
            .as_ref()
            .map(seal_key)
            .ok_or_else(|| ServiceError::new("pairing", "no family"))?;
        input::seal_text(&key, session, text)
            .map_err(|e| ServiceError::new("invalid", e.to_string()))
    }

    fn send_input(&self, frame: InputFrame) -> Result<()> {
        frame
            .validate()
            .map_err(|e| ServiceError::new("invalid", e.to_string()))?;
        if let Some(r) = &lock(&self.inner.state).running {
            r.node
                .input(frame)
                .map_err(|e| ServiceError::new("io", e.to_string()))?;
        }
        Ok(())
    }

    /// Sends a `pb.update` as is (stamped by the caller).
    pub fn playback(&self, update: PlaybackUpdate) -> Result<()> {
        if let Some(r) = &lock(&self.inner.state).running {
            r.node
                .playback(update)
                .map_err(|e| ServiceError::new("io", e.to_string()))?;
        }
        Ok(())
    }

    /// Sends a `pb.takeover` as is (stamped by the caller).
    pub fn takeover(&self, takeover: Takeover) -> Result<()> {
        if let Some(r) = &lock(&self.inner.state).running {
            r.node
                .takeover(takeover)
                .map_err(|e| ServiceError::new("io", e.to_string()))?;
        }
        Ok(())
    }
}

/// A label cut to [`input::MAX_LABEL_LEN`] bytes, without control chars.
fn clip_label(label: &str) -> String {
    let mut out = String::new();
    for c in label.chars().filter(|c| !c.is_control()) {
        if out.len() + c.len_utf8() > input::MAX_LABEL_LEN {
            break;
        }
        out.push(c);
    }
    out
}

/// The address of the default route (no packet is sent), for the QR code.
fn default_route_ip() -> Option<IpAddr> {
    let socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).ok()?;
    socket.connect((Ipv4Addr::new(192, 0, 2, 1), 9)).ok()?;
    let ip = socket.local_addr().ok()?.ip();
    (!ip.is_unspecified()).then_some(ip)
}

/// Id of a join request: its signing key, hex (SYNC-015).
fn join_request_id(key: &[u8; 32]) -> String {
    key.iter().map(|b| format!("{b:02x}")).collect()
}

/// The shown join requests and their codes (to tell a change).
fn shown_asks(state: &State) -> Vec<(String, Option<String>)> {
    state
        .asks
        .iter()
        .filter(|(_, seen)| seen.shown)
        .map(|(id, seen)| (id.clone(), seen.ask.short_code()))
        .collect()
}

/// Takes the join requests that ran out out of `state` (to drop outside
/// its lock).
fn expire_asks(state: &mut State, now: u64) -> Vec<SeenAsk> {
    let gone: Vec<String> = state
        .asks
        .iter()
        .filter(|(_, seen)| seen.expires_ms() <= now)
        .map(|(id, _)| id.clone())
        .collect();
    gone.iter().filter_map(|id| state.asks.remove(id)).collect()
}

/// BUG-043: drops requests that ran out, then fills free slots (up to
/// [`join_proto::MAX_PENDING`]) with revealed queued requests: the origin
/// with the fewest shown first, then the oldest. Shown requests stay.
fn promote_asks(state: &mut State, now: u64) -> Vec<SeenAsk> {
    let dropped = expire_asks(state, now);
    if state.asked_too_often(now) {
        return dropped;
    }
    loop {
        let shown: Vec<&str> = state
            .asks
            .values()
            .filter(|seen| seen.shown)
            .map(|seen| seen.origin.as_str())
            .collect();
        if shown.len() >= join_proto::MAX_PENDING {
            break;
        }
        let next = state
            .asks
            .iter()
            .filter(|(_, seen)| !seen.shown && seen.ask.is_revealed())
            .min_by_key(|(_, seen)| {
                let busy = shown.iter().filter(|o| **o == seen.origin).count();
                (busy, seen.first_ms)
            })
            .map(|(id, _)| id.clone());
        let Some(id) = next else { break };
        if let Some(seen) = state.asks.get_mut(&id) {
            seen.shown = true;
        }
    }
    dropped
}

/// [`instance_name`] with a tag after the short id, for this device's
/// other announcements of the same type (SYNC-015).
fn tagged_instance(name: &str, device_id: &str, tag: &str) -> String {
    format!("{}-{tag}", instance_name(name, device_id))
}

/// A DNS-SD instance name: the device name and a short id, ≤ 63 bytes.
fn instance_name(name: &str, device_id: &str) -> String {
    let short: String = device_id
        .chars()
        .rev()
        .take(6)
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .collect();
    let mut base: String = name
        .chars()
        .filter(|c| !c.is_control() && *c != '.')
        .collect();
    while base.len() > 50 {
        base.pop();
    }
    let base = base.trim();
    if base.is_empty() {
        format!("Kinolune {short}")
    } else {
        format!("{base} {short}")
    }
}

impl Inner {
    /// Orders this device's next `pb.*` after a stamp of another device.
    fn observe(&self, stamp: &crate::Hlc) {
        // A peer clock far ahead is ignored, not fatal.
        let _ = lock(&self.clock).observe(stamp, self.config.lan.time.now());
    }

    /// A stamp for an ephemeral message of this device, on the cluster
    /// time (SYNC-018).
    fn stamp(&self) -> crate::Hlc {
        let time = &self.config.lan.time;
        time.tick(&mut lock(&self.clock), time.physical_ms())
    }

    /// Waits (at most `limit`) until the event loop has read everything
    /// `node` has reported so far.
    async fn applied(&self, node: &LanNode, limit: Duration) {
        let mark = {
            let mut last = lock(&self.last_mark);
            *last += 1;
            node.mark(*last);
            *last
        };
        let wait = async {
            loop {
                let notified = self.mark_notify.notified();
                if self.mark.load(Ordering::Acquire) >= mark {
                    return;
                }
                notified.await;
            }
        };
        let _ = tokio::time::timeout(limit, wait).await;
    }

    /// An `input` frame for this device, its text opened; `None` for
    /// frames to another device and text that does not open (another
    /// family key epoch: the sender seals again after the rotation).
    fn remote_input(&self, frame: &InputFrame) -> Option<RemoteInput> {
        let me = self.identity.device_id();
        if frame.to.as_deref().is_some_and(|to| to != me) || frame.hlc.device == me {
            return None;
        }
        if frame.action == InputAction::Other {
            return None;
        }
        self.observe(&frame.hlc);
        let key = lock(&self.state).family.as_ref().map(seal_key)?;
        // Never log the text or the error with it (UI-027).
        let text = input::open_text(&key, frame).ok()?;
        let device_name = self
            .devices()
            .into_iter()
            .find(|d| d.device_id == frame.hlc.device)
            .map(|d| d.name);
        Some(RemoteInput {
            session: frame.session.clone(),
            action: frame.action,
            device_id: frame.hlc.device.clone(),
            device_name,
            field: frame.field,
            label: frame.label.clone(),
            secret: frame.secret,
            text,
        })
    }

    /// A `tw` frame for this device, its state opened; `None` for frames
    /// to another device, unknown actions and states that do not open
    /// (another family key epoch).
    fn remote_twitch_watch(&self, frame: &TwitchWatchFrame) -> Option<RemoteTwitchWatch> {
        let me = self.identity.device_id();
        if !frame.is_for(me) || frame.action == TwitchWatchAction::Other {
            return None;
        }
        self.observe(&frame.hlc);
        let key = lock(&self.state).family.as_ref().map(seal_key)?;
        let state = twitch_watch::open_state(&key, frame).ok()?;
        let device_name = self
            .devices()
            .into_iter()
            .find(|d| d.device_id == frame.hlc.device)
            .map(|d| d.name);
        Some(RemoteTwitchWatch {
            action: frame.action,
            device_id: frame.hlc.device.clone(),
            device_name,
            state: state.as_str().to_owned(),
            sent_ms: frame.hlc.wall_ms,
        })
    }

    /// Sends a body about the history of chat (TWI-053).
    fn send_chat(&self, node: &LanNode, to: Option<&str>, body: &str) {
        let hlc = self.stamp();
        let Some(key) = lock(&self.state).family.as_ref().map(seal_key) else {
            return;
        };
        let sent = chat::seal_body(&key, &hlc.device, body)
            .map_err(|e| e.to_string())
            .and_then(|sealed| {
                node.chat(ChatFrame {
                    hlc,
                    to: to.map(str::to_owned),
                    sealed,
                })
                .map_err(|e| e.to_string())
            });
        if let Err(e) = sent {
            tracing::warn!(error = %e, "sync: history of chat not sent");
        }
    }

    /// Compares the history of chat with devices that came within reach
    /// since `known`, and sends what is new.
    fn publish_chat(&self, node: &LanNode, known: &mut std::collections::BTreeSet<String>) {
        let near: std::collections::BTreeSet<String> =
            node.links().into_iter().chain(node.hub()).collect();
        let came = near.iter().any(|d| !known.contains(d));
        if near.is_empty() {
            known.clear();
            return;
        }
        if came {
            for body in self.library.chat_hello() {
                self.send_chat(node, None, &body);
            }
        }
        *known = near;
        for body in self.library.chat_news() {
            self.send_chat(node, None, &body);
        }
    }

    /// History of chat of another device. The library may take its time, so
    /// not on the event loop.
    fn on_chat(self: &Arc<Self>, frame: &ChatFrame) {
        if !frame.is_for(self.identity.device_id()) {
            return;
        }
        self.observe(&frame.hlc);
        let Some(key) = lock(&self.state).family.as_ref().map(seal_key) else {
            return;
        };
        let Ok(body) = chat::open_body(&key, frame) else {
            return;
        };
        let (inner, from) = (Arc::clone(self), frame.hlc.device.clone());
        tokio::task::spawn_blocking(move || {
            match inner.library.chat_receive(&body) {
                Ok(answers) => {
                    let state = lock(&inner.state);
                    let node = state.running.as_ref().map(|r| Arc::clone(&r.node));
                    drop(state);
                    if let Some(node) = node {
                        for body in answers {
                            inner.send_chat(&node, Some(&from), &body);
                        }
                    }
                }
                Err(e) => tracing::warn!(error = %e, "sync: history of chat not taken"),
            }
            inner.tell_brought();
        });
    }

    /// Tells the app when the library shows something new that was no op.
    fn tell_brought(&self) {
        if self.library.chat_brought() {
            self.emit(&ServiceEvent::LibraryChanged);
        }
    }

    /// A `remote` frame for this device, its body opened; `None` for frames
    /// to another device, unknown actions, bodies that do not open, frames
    /// that come too late and frames that already came the other way
    /// (SUB-039).
    fn remote_control(&self, frame: &RemoteFrame) -> Option<RemoteControl> {
        let me = self.identity.device_id();
        if !frame.is_for(me) || frame.action == RemoteAction::Other {
            return None;
        }
        let now = crate::skew::cluster_ms();
        if !frame.is_fresh(now) {
            return None;
        }
        let (key, device_name) = {
            let state = lock(&self.state);
            let family = state.family.as_ref()?;
            // Not `devices()`: a frame at home never asks `Entitlements`.
            let name = family
                .roster()
                .active()
                .find(|m| m.device_id == frame.hlc.device)
                .map(|m| m.name.clone());
            (seal_key(family), name)
        };
        let body = frame.open(&key).ok()?;
        // Only a stamp the family sealed may move this clock.
        self.observe(&frame.hlc);
        if !lock(&self.away).first_time(&frame.hlc, now) {
            return None;
        }
        Some(RemoteControl {
            action: frame.action,
            device_id: frame.hlc.device.clone(),
            device_name,
            body,
            sent_ms: frame.hlc.wall_ms,
        })
    }

    /// A `music` frame for this device, its queue opened; `None` for
    /// frames to another device, unknown actions and queues that do not
    /// open (another family key epoch).
    fn remote_music(&self, frame: &MusicFrame) -> Option<RemoteMusic> {
        let me = self.identity.device_id();
        if frame.to != me || frame.hlc.device == me || frame.action == MusicAction::Other {
            return None;
        }
        self.observe(&frame.hlc);
        let key = lock(&self.state).family.as_ref().map(seal_key)?;
        let queue = music::open_queue(&key, frame).ok()?;
        if frame.action == MusicAction::Push && queue.is_none() {
            return None;
        }
        let device_name = self
            .devices()
            .into_iter()
            .find(|d| d.device_id == frame.hlc.device)
            .map(|d| d.name);
        Some(RemoteMusic {
            session: frame.session.clone(),
            action: frame.action,
            device_id: frame.hlc.device.clone(),
            device_name,
            queue,
        })
    }

    /// An `up` frame of another device (LIB-028).
    fn on_upload_frame(&self, frame: &UploadFrame) {
        self.observe(&frame.hlc);
        let now = now_ms();
        let me = self.identity.device_id();
        let mut events = Vec::new();
        {
            let mut u = lock(&self.uploads);
            if let Some(ttl) = frame.watch {
                u.pacer.watch(&frame.hlc.device, u64::from(ttl), now);
                self.upload_notify.notify_one();
            }
            if !frame.ticks.is_empty() && u.board.apply(frame, now) {
                events.push(ServiceEvent::Uploads);
            }
        }
        if frame.to.as_deref() == Some(me) && !frame.cancel.is_empty() {
            events.push(ServiceEvent::UploadCancel {
                ids: frame.cancel.clone(),
                device_id: frame.hlc.device.clone(),
            });
        }
        for e in &events {
            self.emit(e);
        }
    }

    /// One round of the upload loop at `now`: frames to send, events to
    /// emit and when to wake up next.
    fn upload_step(&self, now: u64) -> UploadStep {
        let mut u = lock(&self.uploads);
        let mut frames = Vec::new();
        let mut events = Vec::new();
        let stamp = || self.stamp();
        if let Some(ticks) = u.pacer.poll(now) {
            frames.push(UploadFrame::ticks(stamp(), ticks));
        }
        if u.watching
            && u.watch_sent_ms
                .is_none_or(|t| now.saturating_sub(t) >= upload::WATCH_RENEW_MS)
        {
            u.watch_sent_ms = Some(now);
            let ttl = u32::try_from(upload::WATCH_TTL_MS).unwrap_or(u32::MAX);
            frames.push(UploadFrame::watching(stamp(), ttl));
        }
        let since = u.expired_ms;
        if u.board.expire(since, now) {
            events.push(ServiceEvent::Uploads);
        }
        u.expired_ms = now;
        let mut wake = u.pacer.next_poll_ms(now);
        if u.watching {
            let at = u.watch_sent_ms.map_or(now, |t| t + upload::WATCH_RENEW_MS);
            wake = Some(wake.map_or(at, |w| w.min(at)));
        }
        if !u.board.is_empty() {
            let at = now + 500;
            wake = Some(wake.map_or(at, |w| w.min(at)));
        }
        UploadStep {
            frames,
            events,
            wake_ms: wake,
        }
    }

    fn emit(&self, event: &ServiceEvent) {
        lock(&self.subscribers).retain(|tx| tx.send(event.clone()).is_ok());
    }

    fn identity_copy(&self) -> Result<DeviceIdentity> {
        DeviceIdentity::load(self.store.as_ref())?
            .ok_or_else(|| ServiceError::new("pairing", "device keys are gone from the store"))
    }

    fn load_family(&self) -> Result<Option<Family>> {
        Ok(Family::load(
            self.store.as_ref(),
            &self.config.roster_path(),
        )?)
    }

    /// The family to change, save and put back (under `family_io`).
    fn family_copy(&self) -> Option<Family> {
        lock(&self.state).family.as_ref().map(Family::duplicate)
    }

    fn save_family(&self, family: &Family) -> Result<()> {
        Ok(family.save(self.store.as_ref(), &self.config.roster_path())?)
    }

    fn mdns(&self) -> Option<Arc<Mdns>> {
        let mut slot = lock(&self.mdns);
        if let (None, Some(system)) = (&*slot, &self.config.platform) {
            let backend = PlatformBackend::new(Arc::clone(&system.browser));
            *slot = Some(Arc::new(Mdns {
                discovery: Discovery::new(backend, [self.identity.device_id()]),
                advertiser: Advertiser::platform(Arc::clone(&system.advertiser)),
            }));
        }
        if slot.is_none() {
            let config = self.config.mdns.clone()?;
            match MdnsBackend::with_config(config) {
                Ok(backend) => {
                    let advertiser = backend.advertiser();
                    let discovery = Discovery::new(backend, [self.identity.device_id()]);
                    *slot = Some(Arc::new(Mdns {
                        discovery,
                        advertiser,
                    }));
                }
                Err(e) => {
                    tracing::warn!(error = %e, "sync: mDNS unavailable");
                    return None;
                }
            }
        }
        slot.clone()
    }

    fn devices(&self) -> Vec<DeviceStatus> {
        let state = lock(&self.state);
        let Some(family) = &state.family else {
            return Vec::new();
        };
        let me = self.identity.device_id();
        let (links, hub) = state
            .running
            .as_ref()
            .map(|r| (r.node.links(), r.node.hub()))
            .unwrap_or_default();
        let clocks = self.config.lan.time.status();
        let mut out: Vec<DeviceStatus> = family
            .roster()
            .devices()
            .into_iter()
            // The account is no device (SUB-051).
            .filter(|d| d.revoked_ms.is_none() && !is_account(&d.device_id))
            .map(|d| {
                let this_device = d.device_id == me;
                let online = this_device
                    || links.contains(&d.device_id)
                    || hub.as_deref() == Some(d.device_id.as_str())
                    || state.visible.contains(&d.device_id);
                let peer = clocks.peers.iter().find(|p| p.device == d.device_id);
                let (clock_diverged, clock_offset_ms) = if this_device {
                    (clocks.diverged, Some(-clocks.offset_ms))
                } else {
                    (
                        peer.is_some_and(|p| p.diverged),
                        peer.and_then(|p| p.offset_ms),
                    )
                };
                DeviceStatus {
                    device_id: d.device_id,
                    name: d.name,
                    kind: d.kind,
                    fingerprint: d.fingerprint,
                    added_ms: d.added_ms,
                    this_device,
                    online,
                    away: false,
                    clock_diverged,
                    clock_offset_ms,
                }
            })
            .collect();
        out.sort_by_key(|d| !d.this_device);
        drop(state);
        let not_home = out.iter().filter(|d| !d.online);
        let away = self.away_devices(not_home.map(|d| d.device_id.as_str()));
        for d in &mut out {
            d.away = away.contains(&d.device_id);
        }
        out
    }

    /// Whether `id` is a server of this device's family.
    fn is_family_server(&self, id: &str) -> bool {
        lock(&self.state)
            .family
            .as_ref()
            .is_some_and(|f| servers_of(f).any(|s| s == id))
    }

    /// Addresses the user gave, by server id.
    fn saved_servers(&self) -> BTreeMap<String, ServerAddress> {
        std::fs::read(self.config.servers_path())
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    /// Remembers where a server is and dials it there.
    fn keep_server(&self, id: &str, address: ServerAddress) -> Result<()> {
        let mut saved = self.saved_servers();
        if saved.get(id) != Some(&address) {
            saved.insert(id.to_owned(), address);
            self.save_servers(&saved)?;
        }
        self.point_to_servers();
        Ok(())
    }

    fn save_servers(&self, saved: &BTreeMap<String, ServerAddress>) -> Result<()> {
        let json = serde_json::to_vec(saved).map_err(std::io::Error::from)?;
        let path = self.config.servers_path();
        let part = path.with_extension("part");
        std::fs::write(&part, json)?;
        std::fs::rename(&part, &path)?;
        Ok(())
    }

    /// SUB-043: the server `new` is where `old` was. Its certificate is
    /// another one than the user confirmed for `old`: the server vouches for
    /// it with its paired key.
    fn move_server(&self, old: &str, new: &str) -> Result<()> {
        let mut saved = self.saved_servers();
        let address = saved
            .remove(old)
            .or_else(|| lock(&self.state).servers_seen.remove(old));
        if let Some(address) = address
            && !saved.contains_key(new)
        {
            let trust = match address.trust {
                ServerTrust::Pinned(_) => ServerTrust::Vouched,
                trust => trust,
            };
            saved.insert(new.to_owned(), ServerAddress { trust, ..address });
        }
        self.save_servers(&saved)?;
        self.point_to_servers();
        Ok(())
    }

    /// SUB-043: the servers of the family that were at `address` before
    /// `new`: the user set the server up anew, the old one is no more.
    fn servers_before(&self, new: &str, address: &ServerAddress) -> Vec<String> {
        let same = |a: &ServerAddress| {
            a.host.eq_ignore_ascii_case(&address.host) && a.port == address.port
        };
        let saved = self.saved_servers();
        let state = lock(&self.state);
        let Some(family) = &state.family else {
            return Vec::new();
        };
        servers_of(family)
            .filter(|id| *id != new && *id != self.identity.device_id())
            .filter(|id| {
                saved.get(*id).is_some_and(same) || state.servers_seen.get(*id).is_some_and(same)
            })
            .map(str::to_owned)
            .collect()
    }

    /// Tells the node where the servers of the family are: first what the
    /// user said, then what mDNS found.
    fn point_to_servers(&self) {
        let saved = self.saved_servers();
        let state = lock(&self.state);
        let (Some(running), Some(family)) = (&state.running, &state.family) else {
            return;
        };
        // A server that was removed and came back has a revoked record, too:
        // only the active one counts.
        let active: BTreeSet<&str> = servers_of(family).collect();
        let known: BTreeSet<String> = family
            .roster()
            .devices()
            .into_iter()
            .filter(|d| d.kind == DeviceKind::Server)
            .map(|d| d.device_id)
            .filter(|id| id != self.identity.device_id())
            .collect();
        for id in known {
            if !active.contains(id.as_str()) {
                running.node.forget_server(&id);
                continue;
            }
            let addresses = saved
                .get(&id)
                .into_iter()
                .chain(state.servers_seen.get(&id))
                .cloned()
                .collect();
            running.node.set_server(&id, addresses);
        }
    }

    /// Looks for the servers of the family in this network (SYNC-023):
    /// devices that were not told an address find them so.
    fn browse_servers(&self) {
        let has_server = lock(&self.state)
            .family
            .as_ref()
            .is_some_and(|f| servers_of(f).any(|id| id != self.identity.device_id()));
        if !has_server {
            return;
        }
        if let Some(mdns) = self.mdns()
            && let Err(e) = mdns.discovery.browse([ServiceKind::Server])
        {
            tracing::warn!(error = %e, "sync: not looking for the server");
        }
    }

    async fn connect_server(
        self: &Arc<Self>,
        server_id: &str,
        address: ServerAddress,
        code: &str,
    ) -> Result<DeviceStatus> {
        let find = |inner: &Self, id: &str| {
            inner
                .devices()
                .into_iter()
                .find(|d| d.device_id == id)
                .ok_or_else(|| ServiceError::new("pairing", "the server is not in the family"))
        };
        if !address.is_private() {
            return Err(ServiceError::new(
                "insecure",
                "sync goes only over TLS: the code and the marks would be readable on the way",
            ));
        }
        if self.is_family_server(server_id) {
            self.keep_server(server_id, address)?;
            return find(self, server_id);
        }
        let code = PairingCode::parse(code)
            .map_err(|_| ServiceError::new("invalid_code", "not a pairing code"))?;
        if Self::paired(&lock(&self.state)) {
            let weak = Arc::downgrade(self);
            let expected = server_id.to_owned();
            // The family with the server in it: ours once the server says
            // it is in. A pairing cut short leaves nothing behind.
            let admitted: Arc<Mutex<Option<Family>>> = Arc::default();
            let slot = Arc::clone(&admitted);
            let admit: Admit = Arc::new(move |inviter, request| {
                let inner = weak.upgrade().ok_or(pa_pairing::Error::Expired)?;
                if request.device_id != expected || request.kind != DeviceKind::Server {
                    return Err(pa_pairing::Error::Refused("another device".into()));
                }
                let mut family = inner.family_copy().ok_or(pa_pairing::Error::Expired)?;
                let (_, welcome) = inviter.welcome(&mut family, request, now_ms())?;
                *lock(&slot) = Some(family);
                Ok((welcome, None))
            });
            let family_id = self
                .family_copy()
                .map(|f| f.family_id().to_owned())
                .unwrap_or_default();
            server::bring_in(&address, code, &family_id, &admit)
                .await
                .map_err(|e| match e {
                    JoinError::Pairing(pa_pairing::Error::Refused(c)) if c == server::IN_USE => {
                        ServiceError::new(
                            "server_in_use",
                            "the server already syncs other devices: remove them there first",
                        )
                    }
                    JoinError::Pairing(e) => e.into(),
                    e => ServiceError::new("not_found", e.to_string()),
                })?;
            {
                let _io = lock(&self.family_io);
                let gone = || ServiceError::new("pairing", "the family changed meanwhile");
                let admitted = lock(&admitted).take().ok_or_else(gone)?;
                let update = admitted.update_for(self.identity.device_id())?;
                // The family may have changed while the server saved it.
                let mut family = self.family_copy().ok_or_else(gone)?;
                family.apply_update(&update)?;
                self.save_family(&family)?;
                lock(&self.state).family = Some(family);
            }
            self.restart().await?;
            self.emit(&ServiceEvent::DevicesChanged);
        } else {
            let identity = self.identity_copy()?;
            let me = JoinAs {
                identity: &identity,
                name: &self.config.name,
                kind: kind_of(self.config.class),
            };
            let joined = server::join(&address, me, &code)
                .await
                .map_err(|e| match e {
                    JoinError::Pairing(e) => e.into(),
                    e => ServiceError::new("not_found", e.to_string()),
                })?;
            if joined.inviter != server_id {
                return Err(ServiceError::new("refused", "another server answered"));
            }
            self.adopt(joined).await?;
        }
        // Before the address changes hands: a copy of the old server, found
        // in the bin, must not open anything (its key goes, too).
        let before = self.servers_before(server_id, &address);
        self.keep_server(server_id, address)?;
        for old in before {
            if let Err(e) = self.unpair(&old).await {
                tracing::warn!(error = %e, "sync: the old server is still in the family");
            }
        }
        self.browse_servers();
        find(self, server_id)
    }

    fn paired(state: &State) -> bool {
        state
            .family
            .as_ref()
            .is_some_and(|f| f.roster().active().count() > 1)
    }

    /// Has other devices; the account alone is none (SUB-051).
    fn has_others(&self, state: &State) -> bool {
        let family = state.family.as_ref();
        family.is_some_and(|f| self.other_devices(f).next().is_some())
    }

    async fn start(self: &Arc<Self>) -> Result<bool> {
        if lock(&self.state).running.is_some() {
            return Ok(true);
        }
        if !Self::paired(&lock(&self.state)) {
            self.announce_solo();
            return Ok(false);
        }
        let Some(family) = self.load_family()? else {
            return Ok(false);
        };
        // The key first: enabling sends the synced sources, sealed.
        self.library.set_seal_key(Some(seal_key(&family)));
        self.library
            .enable(self.identity.device_id())
            .map_err(|e| ServiceError::new("io", e))?;
        let port = lock(&self.state).port;
        let mut lan = LanConfig {
            name: Some(self.config.name.clone()),
            bind: SocketAddr::new(self.config.bind_ip, port),
            ..self.config.lan.clone()
        };
        lan.class = self.config.class;
        lan.restored = self.library.restored_at();
        let (node, events) = match LanNode::start(lan.clone(), family).await {
            Ok(started) => started,
            Err(_) if port != 0 => {
                let family = self.load_family()?.ok_or_else(|| {
                    ServiceError::new("pairing", "the family disappeared while starting")
                })?;
                let lan = LanConfig {
                    bind: SocketAddr::new(self.config.bind_ip, 0),
                    ..lan
                };
                LanNode::start(lan, family).await?
            }
            Err(e) => return Err(e.into()),
        };
        let node = Arc::new(node);
        let weak = Arc::downgrade(self);
        let tasks = vec![
            AbortOnDrop(tokio::spawn(event_loop(weak.clone(), events))),
            AbortOnDrop(tokio::spawn(flush_loop(
                weak.clone(),
                Arc::downgrade(&node),
            ))),
            AbortOnDrop(tokio::spawn(upload_loop(
                weak.clone(),
                Arc::downgrade(&node),
            ))),
        ];
        let mut announcement = None;
        if let Some(mdns) = self.mdns() {
            let instance = instance_name(&self.config.name, self.identity.device_id());
            match mdns.advertiser.announce(&node.announcement(instance)) {
                Ok(reg) => announcement = Some(reg),
                Err(e) => tracing::warn!(error = %e, "sync: not announced"),
            }
            if let Err(e) = mdns.discovery.browse([ServiceKind::SyncPeer]) {
                tracing::warn!(error = %e, "sync: not browsing");
            }
            self.browse_servers();
            // SYNC-015: join requests of new devices.
            self.watch_joins(&mdns);
            // The node's own election feed, and the "online" picture.
            let _feed = node.watch_discovery(mdns.discovery.subscribe());
            let visible = mdns.discovery.subscribe();
            let (weak, node_weak) = (weak.clone(), Arc::downgrade(&node));
            std::thread::spawn(move || watch_visible(&weak, &node_weak, &visible));
        }
        {
            let mut state = lock(&self.state);
            if !Self::paired(&state) {
                // Left the family while the node was starting.
                return Ok(false);
            }
            state.port = node.local_addr().port();
            state.published.clear();
            state.solo = None;
            state.answered = Default::default();
            state.running = Some(Running {
                node,
                _tasks: tasks,
                _announcement: announcement,
            });
        }
        self.point_to_servers();
        self.note_alone();
        self.note_members();
        self.load_refused();
        self.answer_lone();
        self.flush.notify_one();
        // One this device was asked about may be of the family now, too.
        if !lock(&self.state).asks.is_empty() {
            self.emit(&ServiceEvent::JoinRequestsChanged);
        }
        self.emit(&ServiceEvent::DevicesChanged);
        Ok(true)
    }

    /// Restarts the node with the saved family (after pairing or a
    /// revocation), or stops it when nobody is left.
    async fn restart(self: &Arc<Self>) -> Result<()> {
        lock(&self.state).running = None;
        self.start().await?;
        Ok(())
    }

    /// Hands a device linked for the first time everything there was before
    /// (BUG-155): its own history may be years old, and the journal of a LAN
    /// hub lives in memory. Only direct links count: a hub passes the ops on.
    /// The same for a device whose library lost data (LIB-030), once per loss.
    fn restate_to_new(&self, node: &LanNode) {
        let linked: Vec<String> = node.links().into_iter().chain(node.hub()).collect();
        if linked.is_empty() {
            return;
        }
        let Some(family) = lock(&self.state)
            .family
            .as_ref()
            .map(|f| f.family_id().to_owned())
        else {
            return;
        };
        let path = self.config.shared_path();
        let mut shared: SharedWith = std::fs::read(&path)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        if shared.family != family {
            shared = SharedWith {
                family,
                ..SharedWith::default()
            };
        }
        let losses: Vec<(String, u64)> = linked
            .iter()
            .map(|id| (id.clone(), node.peer_restored(id)))
            .filter(|(id, ms)| *ms > 0 && shared.restored.get(id) != Some(ms))
            .collect();
        if losses.is_empty() && linked.iter().all(|id| shared.devices.contains(id)) {
            return;
        }
        match self.library.restate() {
            Ok(ops) => {
                tracing::info!(
                    ops,
                    after_loss = losses.len(),
                    "sync: a new device, or one that lost data, gets the whole state"
                );
                shared.devices.extend(linked);
                shared.restored.extend(losses);
                let saved = serde_json::to_vec(&shared)
                    .map_err(std::io::Error::from)
                    .and_then(|b| std::fs::write(&path, b));
                if let Err(e) = saved {
                    tracing::warn!(error = %e, "sync: shared.json not saved");
                }
            }
            Err(e) => tracing::warn!(error = %e, "sync: state not queued"),
        }
    }

    /// Hands queued ops to the node.
    fn publish_pending(&self, node: &LanNode) {
        let ops = match self.library.pending() {
            Ok(ops) => ops,
            Err(e) => {
                tracing::warn!(error = %e, "sync: outbox not readable");
                return;
            }
        };
        let fresh: Vec<Op> = {
            let mut state = lock(&self.state);
            ops.into_iter()
                .filter(|op| state.published.insert(op.op_id))
                .take(PUBLISH_AT_ONCE)
                .collect()
        };
        for op in fresh {
            if let Err(e) = node.publish(&op) {
                tracing::warn!(error = %e, "sync: op not sent");
            }
        }
    }

    async fn invite(self: &Arc<Self>, purpose: InviteFor) -> Result<Invite> {
        lock(&self.state).host = None;
        self.found_family()?;
        let (invitation, bundle, allowed) = match purpose {
            InviteFor::Setup(code, bundle) => {
                (Invitation::with_code(code, now_ms()), Some(bundle), None)
            }
            InviteFor::Code => (Invitation::digits(now_ms())?, None, None),
            InviteFor::Join(ask) => {
                let code = ask
                    .code()
                    .ok_or_else(|| ServiceError::new("expired", "the request is not revealed"))?;
                (Invitation::with_code(code, now_ms()), None, Some(ask))
            }
        };
        let is_setup = bundle.is_some();
        let allowed_for = allowed.as_ref().map(|a| a.device_id.clone());
        let code = invitation.code().clone();
        let expires_ms = invitation.expires_ms();
        let weak = Arc::downgrade(self);
        let admit: Admit = Arc::new(move |inviter, request| {
            let inner = weak.upgrade().ok_or(pa_pairing::Error::Expired)?;
            // SYNC-015: the code of a join invitation is not secret; only
            // the key the user allowed may join.
            if let Some(ask) = &allowed
                && (request.device_id != ask.device_id || request.keys.sign != ask.key)
            {
                return Err(pa_pairing::Error::Refused("not the allowed device".into()));
            }
            let _io = lock(&inner.family_io);
            let mut family = inner.family_copy().ok_or(pa_pairing::Error::Expired)?;
            let (_, welcome) = inviter.welcome(&mut family, request, now_ms())?;
            inner
                .save_family(&family)
                .map_err(|e| pa_pairing::Error::Io(std::io::Error::other(e.message)))?;
            // UI-046: the setup bundle, sealed for the device that just
            // joined with the family key it just got. Never logged.
            let extra = bundle.as_ref().and_then(|bundle| {
                setup_proto::seal_frame(&seal_key(&family), &request.device_id, bundle)
                    .inspect_err(|e| tracing::warn!(error = %e, "setup: bundle not sealed"))
                    .ok()
            });
            lock(&inner.state).family = Some(family);
            Ok((welcome, extra))
        });
        let (host, events) =
            PairHost::start(SocketAddr::new(self.config.bind_ip, 0), invitation, admit).await?;
        let port = host.local_addr().port();
        let ip = self
            .config
            .advertise_ip
            .or_else(|| (!self.config.bind_ip.is_unspecified()).then_some(self.config.bind_ip))
            .or_else(default_route_ip);
        let addr = SocketAddr::new(ip.unwrap_or(IpAddr::V4(Ipv4Addr::LOCALHOST)), port);
        let public = self.identity.public();
        let qr = QrInvite {
            code: code.clone(),
            inviter: public.sign,
            addr: ip.map(|_| addr.to_string()),
            fp: None,
        }
        .to_uri();
        let announcement = self.mdns().and_then(|mdns| {
            let mut txt = vec![
                ("txtvers".into(), "1".into()),
                ("id".into(), self.identity.device_id().to_owned()),
                ("k".into(), public.fingerprint()),
                ("name".into(), self.config.name.clone()),
            ];
            if is_setup {
                txt.push((TXT_SETUP.into(), "1".into()));
            }
            if let Some(id) = &allowed_for {
                txt.push((TXT_FOR.into(), id.clone()));
            }
            let a = Announcement {
                kind: ServiceKind::Pairing,
                instance: instance_name(&self.config.name, self.identity.device_id()),
                host: host_for_id(self.identity.device_id()),
                port,
                txt,
            };
            mdns.advertiser
                .announce(&a)
                .inspect_err(|e| tracing::warn!(error = %e, "pairing: not announced"))
                .ok()
        });
        let serial = {
            let mut state = lock(&self.state);
            state.invites += 1;
            let serial = state.invites;
            state.host = Some(HostState {
                serial,
                host,
                _announcement: announcement,
            });
            serial
        };
        // Not aborted with the invitation: a device that has just joined
        // needs the node restarted even if the next code is shown at once
        // (BUG-657). It ends when the host is dropped.
        tokio::spawn(host_loop(Arc::downgrade(self), serial, events));
        Ok(Invite {
            code: code.expose().to_owned(),
            qr,
            expires_ms,
            addr,
        })
    }

    /// Whether the invitation `serial` is the open one.
    fn invite_is(&self, serial: u64) -> bool {
        lock(&self.state)
            .host
            .as_ref()
            .is_some_and(|h| h.serial == serial)
    }

    /// Closes the invitation `serial`; `false` if it is not the open one.
    fn close_invite(&self, serial: u64) -> bool {
        let host = lock(&self.state).host.take_if(|h| h.serial == serial);
        host.is_some()
    }

    async fn join(self: &Arc<Self>, input: &str) -> Result<DeviceStatus> {
        let input = input.trim();
        let (code, inviter_key, addr) = if input.starts_with(QR_PREFIX) {
            let qr = QrInvite::parse(input)
                .map_err(|_| ServiceError::new("invalid_code", "not a pairing QR code"))?;
            let addr = qr
                .addr
                .as_deref()
                .and_then(|a| a.parse::<SocketAddr>().ok());
            (qr.code, Some(qr.inviter), addr)
        } else {
            let code = PairingCode::parse(input)
                .map_err(|_| ServiceError::new("invalid_code", "the code has 6 digits"))?;
            (code, None, None)
        };
        if self.has_others(&lock(&self.state)) {
            return Err(ServiceError::new(
                "already_paired",
                "this device already has paired devices: unpair them first",
            ));
        }
        lock(&self.state).host = None;

        let mut candidates: Vec<SocketAddr> = addr.into_iter().collect();
        if let Some(mdns) = self.mdns() {
            let want = inviter_key.map(|k| pa_pairing::fingerprint(&k));
            for found in self.find_inviters(&mdns, want.as_deref(), false).await {
                if !candidates.contains(&found) {
                    candidates.push(found);
                }
            }
        }
        if candidates.is_empty() {
            return Err(ServiceError::new(
                "not_found",
                "no device with an open invitation was found",
            ));
        }

        let identity = self.identity_copy()?;
        let me = JoinAs {
            identity: &identity,
            name: &self.config.name,
            kind: kind_of(self.config.class),
        };
        let mut last = ServiceError::new("not_found", "no device answered");
        let mut joined = None;
        for addr in candidates {
            match pair::join(addr, me.clone(), &code, inviter_key).await {
                Ok(j) => {
                    joined = Some(j);
                    break;
                }
                Err(JoinError::Pairing(e)) => last = e.into(),
                Err(e) => {
                    if last.code == "not_found" {
                        last = ServiceError::new("not_found", e.to_string());
                    }
                }
            }
        }
        let joined = joined.ok_or(last)?;
        self.adopt(joined).await.map(|(inviter, _)| inviter)
    }

    /// Saves the family of a finished join and starts syncing in it.
    /// Returns the inviter and the family's sealing key.
    async fn adopt(self: &Arc<Self>, joined: Joined) -> Result<(DeviceStatus, SealKey)> {
        let inviter_id = joined.inviter.clone();
        let family = joined.into_family(self.identity_copy()?)?;
        let key = seal_key(&family);
        {
            let _io = lock(&self.family_io);
            let alone = lock(&self.state).family.is_some();
            if alone {
                // A family of this device alone (it showed a code before).
                self.drop_tie();
                Family::forget(self.store.as_ref(), &self.config.roster_path())?;
            }
            self.save_family(&family)?;
            let mut state = lock(&self.state);
            state.family = Some(family);
            state.setup = None;
            state.setup_refused.clear();
            state.asking = None;
        }
        // Who is there already is no news here.
        self.note_members();
        self.restart().await?;
        self.emit(&ServiceEvent::DevicesChanged);
        let inviter = self
            .devices()
            .into_iter()
            .find(|d| d.device_id == inviter_id)
            .ok_or_else(|| ServiceError::new("pairing", "the inviter is not in the family"))?;
        Ok((inviter, key))
    }

    async fn setup_wait(
        self: &Arc<Self>,
        timeout: Duration,
        hint: Option<SocketAddr>,
    ) -> Result<Option<SetupReceived>> {
        let deadline = tokio::time::Instant::now() + timeout;
        loop {
            let code = {
                let state = lock(&self.state);
                if self.has_others(&state) {
                    return Err(ServiceError::new(
                        "already_paired",
                        "this device already has paired devices",
                    ));
                }
                let request = state
                    .setup
                    .as_ref()
                    .ok_or_else(|| ServiceError::new("expired", "no setup code is shown"))?;
                PairingCode::parse(request.code())?
            };
            let mut candidates: Vec<SocketAddr> = hint.into_iter().collect();
            if let Some(mdns) = self.mdns() {
                for found in self.find_inviters(&mdns, None, true).await {
                    if !candidates.contains(&found) {
                        candidates.push(found);
                    }
                }
            }
            candidates.retain(|a| !lock(&self.state).setup_refused.contains(a));
            let identity = self.identity_copy()?;
            let me = JoinAs {
                identity: &identity,
                name: &self.config.name,
                kind: kind_of(self.config.class),
            };
            for addr in candidates {
                match pair::join_setup(addr, me.clone(), &code).await {
                    Ok((joined, frame)) => {
                        let my_id = self.identity.device_id().to_owned();
                        let (inviter, key) = self.adopt(joined).await?;
                        let bundle = frame.and_then(|frame| {
                            setup_proto::open_frame(&key, &my_id, &frame)
                                .inspect_err(
                                    |e| tracing::warn!(error = %e, "setup: bundle not opened"),
                                )
                                .ok()
                        });
                        return Ok(Some(SetupReceived { inviter, bundle }));
                    }
                    // Another phone's setup (another code) or a used-up
                    // invitation: not this device's, do not try it again.
                    Err(JoinError::Pairing(_)) => {
                        lock(&self.state).setup_refused.insert(addr);
                    }
                    // Not reachable (yet): try again next round.
                    Err(_) => {}
                }
            }
            if tokio::time::Instant::now() >= deadline {
                return Ok(None);
            }
            tokio::time::sleep(Duration::from_millis(500).min(timeout)).await;
        }
    }

    /// `_alpha-pair._tcp` services, best match first: setup invitations of
    /// UI-046 only when `setup`, the others otherwise.
    async fn find_inviters(
        &self,
        mdns: &Mdns,
        fingerprint: Option<&str>,
        setup: bool,
    ) -> Vec<SocketAddr> {
        if let Err(e) = mdns.discovery.browse([ServiceKind::Pairing]) {
            tracing::warn!(error = %e, "pairing: not browsing");
            return Vec::new();
        }
        let deadline = tokio::time::Instant::now() + self.config.find_timeout;
        let mut out = Vec::new();
        loop {
            for s in mdns.discovery.services_of(ServiceKind::Pairing) {
                if fingerprint.is_some_and(|fp| s.txt.get("k") != Some(fp)) {
                    continue;
                }
                if s.txt.get(TXT_SETUP).is_some() != setup {
                    continue;
                }
                // SYNC-015: join requests, answers to them and invitations
                // for one device.
                if s.txt.get(TXT_JOIN).is_some()
                    || s.txt.get(TXT_FOR).is_some()
                    || s.txt.get(TXT_ACK).is_some()
                {
                    continue;
                }
                if let Some(ip) = s.primary_address() {
                    let addr = SocketAddr::new(ip, s.port);
                    if !out.contains(&addr) {
                        out.push(addr);
                    }
                }
            }
            // A QR code names one inviter: stop at the first match. A typed
            // code waits a little for every inviter to answer.
            let enough = !out.is_empty()
                && (fingerprint.is_some()
                    || tokio::time::Instant::now() + self.config.find_timeout / 2 >= deadline);
            if enough || tokio::time::Instant::now() >= deadline {
                break;
            }
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
        // Browsing goes on: join requests (SYNC-015) are on the same type.
        out
    }

    /// The family id this device has, or would found: the hash of its own
    /// key (`pa_pairing::family_id_of`).
    fn own_family_id(&self, state: &State) -> String {
        state.family.as_ref().map_or_else(
            || pa_pairing::family_id_of(&self.identity.public().sign),
            |f| f.family_id().to_owned(),
        )
    }

    /// While unpaired: offers this device as a family to join on mDNS
    /// (SYNC-015) and watches for requests. Safe to call again.
    fn announce_solo(self: &Arc<Self>) {
        self.note_alone();
        self.load_refused();
        let Some(mdns) = self.mdns() else { return };
        self.watch_joins(&mdns);
        let mut state = lock(&self.state);
        if Self::paired(&state) {
            return;
        }
        if state.answered != Default::default() {
            // Left from the family.
            state.answered = Default::default();
            state.solo = None;
        }
        if state.solo.is_none() {
            state.solo = self.announce_offer(&mdns, &state, &state.source_marks, false);
        }
    }

    /// This device's offer on mDNS: to join it, or (`member`) the answer of
    /// a family to a lone device with the same sources.
    fn announce_offer(
        &self,
        mdns: &Mdns,
        state: &State,
        marks: &[String],
        member: bool,
    ) -> Option<Registration> {
        let mut txt = vec![
            ("txtvers".into(), "1".into()),
            ("id".into(), self.identity.device_id().to_owned()),
            ("name".into(), self.config.name.clone()),
            (
                join_proto::TXT_KIND.into(),
                kind_of(self.config.class).as_str().into(),
            ),
            (TXT_FAMILY.into(), self.own_family_id(state)),
        ];
        if !marks.is_empty() {
            txt.push((TXT_SOURCES.into(), marks.join(",")));
        }
        if member {
            txt.push((TXT_MEMBER.into(), "1".into()));
        }
        txt.extend(state.account_txt(
            self.identity.device_id(),
            &self.own_family_id(state),
            member,
        ));
        let a = Announcement {
            kind: ServiceKind::Pairing,
            instance: tagged_instance(&self.config.name, self.identity.device_id(), "f"),
            host: host_for_id(self.identity.device_id()),
            port: join_proto::ANNOUNCE_PORT,
            txt,
        };
        mdns.advertiser
            .announce(&a)
            .inspect_err(|e| tracing::warn!(error = %e, "join: offer not announced"))
            .ok()
    }

    /// While paired: tells the lone devices in sight which of the marks they
    /// announce this device has too (BUG-072). Nothing they did not say
    /// themselves goes on the LAN, and nothing at all without them.
    fn answer_lone(self: &Arc<Self>) {
        let Some(mdns) = self.mdns() else { return };
        let offers = mdns.discovery.services_of(ServiceKind::Pairing);
        let mut state = lock(&self.state);
        if !Self::paired(&state) {
            return;
        }
        let own = self.own_family_id(&state);
        let lone: Vec<&DiscoveredService> = offers
            .iter()
            .filter(|s| s.txt.get(TXT_MEMBER).is_none())
            .filter(|s| offered_family(s).is_some_and(|f| f != own))
            .collect();
        // SUB-043: one of them is signed in to the same account.
        let same_person = lone.iter().any(|s| state.same_person(s));
        let theirs: HashSet<&str> = lone
            .iter()
            .filter_map(|s| s.txt.get(TXT_SOURCES))
            .flat_map(|marks| marks.split(','))
            .collect();
        let both: Vec<String> = state
            .source_marks
            .iter()
            .filter(|m| theirs.contains(m.as_str()))
            .cloned()
            .collect();
        let answer = (both, same_person);
        if state.answered == answer {
            return;
        }
        // The old one goes first: both have the same name.
        state.solo = None;
        if !answer.0.is_empty() || same_person {
            state.solo = self.announce_offer(&mdns, &state, &answer.0, true);
        }
        state.answered = answer;
    }

    /// Keeps [`ALONE_FILE`] in step with the family.
    fn note_alone(&self) {
        let _writing = lock(&self.alone_file);
        let path = self.config.alone_path();
        let text = {
            let state = lock(&self.state);
            (!Self::paired(&state)).then(|| {
                serde_json::json!({
                    "v": 1,
                    "device_id": self.identity.device_id(),
                    "marks": state.source_marks,
                })
                .to_string()
            })
        };
        let done = match text {
            None => match std::fs::remove_file(&path) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
                _ => Ok(()),
            },
            Some(text) if std::fs::read_to_string(&path).is_ok_and(|old| old == text) => Ok(()),
            Some(text) => {
                let tmp = path.with_extension("tmp");
                std::fs::create_dir_all(&self.config.dir)
                    .and_then(|()| std::fs::write(&tmp, text))
                    .and_then(|()| std::fs::rename(&tmp, &path))
            }
        };
        if let Err(e) = done {
            tracing::warn!(error = %e, "sync: {ALONE_FILE} not written");
        }
    }

    /// Starts the watcher of join requests once (SYNC-015).
    fn watch_joins(self: &Arc<Self>, mdns: &Mdns) {
        if let Err(e) = mdns.discovery.browse([ServiceKind::Pairing]) {
            tracing::warn!(error = %e, "join: not browsing");
            return;
        }
        if self.join_watch.swap(true, Ordering::AcqRel) {
            return;
        }
        let events = mdns.discovery.subscribe();
        let weak = Arc::downgrade(self);
        std::thread::Builder::new()
            .name("pa-sync-join".into())
            .spawn(move || watch_join_requests(&weak, &events))
            .map(drop)
            .unwrap_or_default();
    }

    fn set_source_marks(self: &Arc<Self>, addresses: &[String]) {
        let mut marks: Vec<String> = addresses.iter().filter_map(|a| source_mark(a)).collect();
        marks.sort();
        marks.dedup();
        marks.truncate(MAX_SOURCE_MARKS);
        let (paired, reannounce) = {
            let mut state = lock(&self.state);
            let has_sources = !addresses.is_empty();
            if state.source_marks == marks && state.has_sources == has_sources {
                return;
            }
            state.has_sources = has_sources;
            state.source_marks = marks;
            let paired = Self::paired(&state);
            // The offer carries the marks: announce it again.
            (paired, !paired && state.solo.take().is_some())
        };
        self.note_alone();
        if paired {
            self.answer_lone();
        } else if reannounce {
            self.announce_solo();
        }
    }

    fn families_nearby(&self) -> Vec<NearbyFamily> {
        let (own, own_marks) = {
            let state = lock(&self.state);
            if self.has_others(&state) {
                return Vec::new();
            }
            (Some(self.own_family_id(&state)), state.source_marks.clone())
        };
        let mut shared: BTreeMap<String, usize> = BTreeMap::new();
        let mut same_person: BTreeSet<String> = BTreeSet::new();
        let Some(mdns) = self.mdns() else {
            return Vec::new();
        };
        if let Err(e) = mdns
            .discovery
            .browse([ServiceKind::SyncPeer, ServiceKind::Pairing])
        {
            tracing::warn!(error = %e, "sync: not browsing");
            return Vec::new();
        }
        let mut families: BTreeMap<String, Vec<String>> = BTreeMap::new();
        // Devices alone that offer themselves (SYNC-015).
        for s in mdns.discovery.services_of(ServiceKind::Pairing) {
            let Some(family) = offered_family(&s).filter(|f| own.as_deref() != Some(*f)) else {
                continue;
            };
            let name = s
                .txt
                .get("name")
                .map_or_else(|| s.instance.clone(), str::to_owned);
            let same = s.txt.get(TXT_SOURCES).map_or(0, |marks| {
                marks
                    .split(',')
                    .filter(|m| valid_mark(m) && own_marks.iter().any(|o| o == m))
                    .count()
            });
            if lock(&self.state).same_person(&s) {
                same_person.insert(family.to_owned());
            }
            let best = shared.entry(family.to_owned()).or_default();
            *best = (*best).max(same);
            let names = families.entry(family.to_owned()).or_default();
            if !names.contains(&name) {
                names.push(name);
            }
        }
        for s in mdns.discovery.services_of(ServiceKind::SyncPeer) {
            let Ok(txt) = s.peer_txt() else { continue };
            let Some(family) = txt.family.filter(|f| own.as_deref() != Some(f.as_str())) else {
                continue;
            };
            let name = txt.name.unwrap_or_else(|| s.instance.clone());
            let names = families.entry(family).or_default();
            if !names.contains(&name) {
                names.push(name);
            }
        }
        let mut out: Vec<NearbyFamily> = families
            .into_iter()
            .map(|(family_id, mut devices)| {
                devices.sort();
                let shared_sources = shared.get(&family_id).copied().unwrap_or_default();
                NearbyFamily {
                    own: same_person.contains(&family_id),
                    family_id,
                    devices,
                    shared_sources,
                }
            })
            .collect();
        out.sort_by_key(|a| std::cmp::Reverse(a.devices.len()));
        out
    }

    fn join_ask(self: &Arc<Self>, family_id: &str) -> Result<JoinAskShown> {
        let mdns = self.mdns();
        if let Some(mdns) = &mdns {
            // Answers of trusted devices come on the same type (BUG-043).
            self.watch_joins(mdns);
        }
        let mut state = lock(&self.state);
        if self.has_others(&state) {
            return Err(ServiceError::new(
                "already_paired",
                "this device already has paired devices",
            ));
        }
        let old = state.asking.take();
        let ask = JoinAsk::new(
            &self.identity.get(),
            &self.config.name,
            kind_of(self.config.class),
            family_id,
        )
        .map_err(|e| ServiceError::new("invalid", e.to_string()))?;
        // Announced in place of an earlier request (same instance).
        let announcement = match old.and_then(|a| a._announcement) {
            Some(registration) => match registration.update(&self.ask_announcement(&ask)) {
                Ok(()) => Some(registration),
                Err(e) => {
                    tracing::warn!(error = %e, "join: request not announced");
                    None
                }
            },
            None => mdns.and_then(|mdns| {
                mdns.advertiser
                    .announce(&self.ask_announcement(&ask))
                    .inspect_err(|e| tracing::warn!(error = %e, "join: request not announced"))
                    .ok()
            }),
        };
        let shown = JoinAskShown {
            family_id: ask.family_id.clone(),
            short_code: None,
            expires_ms: now_ms().saturating_add(self.config.ask_ttl_ms()),
        };
        state.asking = Some(Asking {
            ask,
            expires_ms: shown.expires_ms,
            _announcement: announcement,
            refused: HashSet::new(),
            no: false,
            hold: false,
        });
        Ok(shown)
    }

    /// The mDNS announcement of this device's join request.
    fn ask_announcement(&self, ask: &JoinAsk) -> Announcement {
        Announcement {
            kind: ServiceKind::Pairing,
            instance: tagged_instance(&self.config.name, self.identity.device_id(), "j"),
            host: host_for_id(self.identity.device_id()),
            port: join_proto::ANNOUNCE_PORT,
            txt: ask.to_txt(),
        }
    }

    /// Takes a trusted device's answer to this device's open request
    /// (BUG-043): the first one only; the request then reveals its nonce.
    fn take_ack(&self, ack: &JoinAck) -> bool {
        let mut state = lock(&self.state);
        let Some(asking) = state.asking.as_mut() else {
            return false;
        };
        if ack.no && ack.commitment == asking.ask.commitment && asking.expires_ms > now_ms() {
            asking.no = true;
            return true;
        }
        if asking.expires_ms <= now_ms() || !asking.ask.take_ack(ack) {
            return false;
        }
        if let Some(registration) = &asking._announcement
            && let Err(e) = registration.update(&self.ask_announcement(&asking.ask))
        {
            tracing::warn!(error = %e, "join: reveal not announced");
        }
        true
    }

    async fn join_ask_wait(
        self: &Arc<Self>,
        timeout: Duration,
        hint: Option<SocketAddr>,
    ) -> Result<Option<DeviceStatus>> {
        let deadline = tokio::time::Instant::now() + timeout;
        loop {
            let ask = {
                let mut state = lock(&self.state);
                if self.has_others(&state) {
                    return Err(ServiceError::new(
                        "already_paired",
                        "this device already has paired devices",
                    ));
                }
                match &state.asking {
                    Some(a) if a.no => {
                        state.asking = None;
                        return Err(ServiceError::new("refused", "the other device said no"));
                    }
                    Some(a) if a.expires_ms > now_ms() => a.ask.clone(),
                    Some(_) => {
                        state.asking = None;
                        return Err(ServiceError::new("expired", "the request ran out"));
                    }
                    None => return Err(ServiceError::new("expired", "no join request")),
                }
            };
            let mdns = self.mdns();
            if let Some(mdns) = &mdns {
                if let Err(e) = mdns.discovery.browse([ServiceKind::Pairing]) {
                    tracing::warn!(error = %e, "join: not browsing");
                }
                // BUG-043: the first answer of a trusted device reveals
                // the request; only then can anybody allow it.
                for s in mdns.discovery.services_of(ServiceKind::Pairing) {
                    if let Some(ack) = JoinAck::from_txt(|k| s.txt.get(k))
                        && (ack.no || !ask.is_revealed())
                        && self.take_ack(&ack)
                    {
                        break;
                    }
                }
            }
            if !ask.is_revealed() {
                if tokio::time::Instant::now() >= deadline {
                    return Ok(None);
                }
                tokio::time::sleep(Duration::from_millis(250).min(timeout)).await;
                continue;
            }
            if lock(&self.state).asking.as_ref().is_some_and(|a| a.hold) {
                if tokio::time::Instant::now() >= deadline {
                    return Ok(None);
                }
                tokio::time::sleep(Duration::from_millis(250).min(timeout)).await;
                continue;
            }
            let Some(code) = ask.code() else {
                return Err(ServiceError::new("expired", "no join request"));
            };
            let mut candidates: Vec<SocketAddr> = hint.into_iter().collect();
            if let Some(mdns) = &mdns {
                for s in mdns.discovery.services_of(ServiceKind::Pairing) {
                    if s.txt.get(TXT_FOR) != Some(ask.device_id.as_str()) {
                        continue;
                    }
                    if let Some(ip) = s.primary_address() {
                        let addr = SocketAddr::new(ip, s.port);
                        if !candidates.contains(&addr) {
                            candidates.push(addr);
                        }
                    }
                }
            }
            candidates.retain(|a| {
                lock(&self.state)
                    .asking
                    .as_ref()
                    .is_some_and(|asking| !asking.refused.contains(a))
            });
            let identity = self.identity_copy()?;
            let me = JoinAs {
                identity: &identity,
                name: &self.config.name,
                kind: kind_of(self.config.class),
            };
            for addr in candidates {
                let refused = match pair::join(addr, me.clone(), &code, None).await {
                    // Only the family it asked for: anybody can open an
                    // invitation with this code, nobody can sign another
                    // family's roster with the asked id.
                    Ok(joined) if joined.roster.family_id() == ask.family_id => {
                        let (inviter, _) = self.adopt(joined).await?;
                        return Ok(Some(inviter));
                    }
                    Ok(_) => {
                        tracing::warn!("join: an invitation of another family was refused");
                        true
                    }
                    Err(JoinError::Pairing(_)) => true,
                    Err(_) => false,
                };
                if refused && let Some(asking) = lock(&self.state).asking.as_mut() {
                    asking.refused.insert(addr);
                }
            }
            if tokio::time::Instant::now() >= deadline {
                return Ok(None);
            }
            tokio::time::sleep(Duration::from_millis(500).min(timeout)).await;
        }
    }

    /// The secret of this device's answers to join requests (BUG-043):
    /// the family key, so every member answers alike; a device alone uses
    /// its own.
    fn join_secret(&self, state: &State) -> [u8; 32] {
        state
            .family
            .as_ref()
            .map_or(*self.join_secret, |f| *f.key().expose())
    }

    /// Notes a join request from a TXT record; `true` if the shown list
    /// changed. BUG-043: a new request answers with this device's member
    /// nonce and waits in a queue; it is shown once revealed and a slot is
    /// free. Shown requests are never pushed out.
    fn note_ask<'a>(
        &self,
        instance: &str,
        origin: Option<IpAddr>,
        get: impl Fn(&str) -> Option<&'a str>,
    ) -> bool {
        let Ok(ask) = JoinAsk::from_txt(get) else {
            return false;
        };
        let now = now_ms();
        let mdns = self.mdns();
        let mut dropped = Vec::new();
        let mut nos = Vec::new();
        let changed = {
            let mut state = lock(&self.state);
            let before = shown_asks(&state);
            self.note_ask_locked(
                &mut state,
                instance,
                origin,
                ask,
                now,
                mdns.as_deref(),
                &mut dropped,
                &mut nos,
            );
            dropped.extend(promote_asks(&mut state, now));
            shown_asks(&state) != before
        };
        // Unannounced outside the lock (a goodbye waits for the daemon).
        drop(dropped);
        for (id, no) in nos {
            self.announce_no(&id, no);
        }
        changed
    }

    #[allow(clippy::too_many_arguments)]
    fn note_ask_locked(
        &self,
        state: &mut State,
        instance: &str,
        origin: Option<IpAddr>,
        ask: JoinAsk,
        now: u64,
        mdns: Option<&Mdns>,
        dropped: &mut Vec<SeenAsk>,
        nos: &mut Vec<(String, JoinAck)>,
    ) {
        // Only for this family (or the one this device alone offers), and
        // not from a device already in it.
        let for_us = match &state.family {
            Some(f) => ask.family_id == f.family_id() && f.authorize(&ask.device_id).is_err(),
            None => ask.family_id == self.own_family_id(state),
        };
        if !for_us || ask.device_id == self.identity.device_id() {
            return;
        }
        let id = join_request_id(&ask.key);
        state.declined.retain(|_, until| *until > now);
        let secret = self.join_secret(state);
        if state.refused.contains_key(&id) || state.declined.contains_key(&id) {
            // Told so again, within the limits, not shown (SUB-043).
            let no = JoinAck::new(&secret, &ask).refusal();
            if !state.nos.iter().any(|n| n.ack == no) && state.tries.take(&id, now) {
                nos.push((id, no));
            }
            return;
        }
        dropped.extend(expire_asks(state, now));
        let origin = origin.map_or_else(|| format!("request:{id}"), |ip| ip.to_string());
        if let Some(seen) = state.asks.get_mut(&id) {
            seen.instance = instance.to_owned();
            if seen.ask.commitment != ask.commitment {
                // SUB-043: every answer is a try at the pictures, whether
                // the request is revealed or not; else they could be ground
                // without a word.
                if !state.tries.take(&origin, now) {
                    return;
                }
                // A new request of the same device (a new nonce) replaces
                // it, keeps its time and waits for its reveal again.
                seen.ack = JoinAck::new(&secret, &ask);
                if let Some(registration) = &seen._ack_announcement
                    && let Some(a) = self.ack_announcement(&id, &seen.ack, mdns)
                    && let Err(e) = registration.update(&a)
                {
                    tracing::warn!(error = %e, "join: answer not announced");
                }
                seen.ask = ask;
                seen.shown = false;
            } else if ask.is_revealed() && !seen.ask.is_revealed() {
                // The reveal must carry this device's answer: another one
                // means somebody answered for the family (a forged answer).
                if ask.member_nonce == Some(seen.ack.member_nonce) {
                    seen.ask = ask;
                } else {
                    tracing::warn!("join: a request revealed with a foreign answer");
                }
            }
            return;
        }
        let from_origin = state.asks.values().filter(|s| s.origin == origin).count();
        if from_origin >= join_proto::MAX_PER_ORIGIN {
            return;
        }
        if state.asks.len() >= join_proto::MAX_KNOWN {
            // Full: the newest waiting request of the origin with the most
            // requests makes room, if that origin has more than this one
            // would. A flood from one host cannot keep the others out.
            let mut per_origin: HashMap<&str, usize> = HashMap::new();
            for seen in state.asks.values() {
                *per_origin.entry(seen.origin.as_str()).or_default() += 1;
            }
            let victim = state
                .asks
                .iter()
                .filter(|(_, seen)| {
                    !seen.shown && per_origin[seen.origin.as_str()] > from_origin + 1
                })
                .max_by_key(|(_, seen)| (per_origin[seen.origin.as_str()], seen.first_ms))
                .map(|(id, _)| id.clone());
            match victim.and_then(|v| state.asks.remove(&v)) {
                Some(seen) => dropped.push(seen),
                None => return,
            }
        }
        if !state.tries.take(&origin, now) {
            return;
        }
        let ack = JoinAck::new(&secret, &ask);
        let announcement = self.ack_announcement(&id, &ack, mdns).and_then(|a| {
            mdns?
                .advertiser
                .announce(&a)
                .inspect_err(|e| tracing::warn!(error = %e, "join: answer not announced"))
                .ok()
        });
        let revealed = ask.is_revealed() && ask.member_nonce == Some(ack.member_nonce);
        let mut ask = ask;
        if !revealed {
            ask.nonce = None;
            ask.member_nonce = None;
        }
        state.asks.insert(
            id,
            SeenAsk {
                ask,
                instance: instance.to_owned(),
                origin,
                first_ms: now,
                ttl_ms: self.config.ask_ttl_ms(),
                ack,
                _ack_announcement: announcement,
                shown: false,
                away: None,
            },
        );
    }

    /// The mDNS announcement of this device's answer to request `id`.
    fn ack_announcement(
        &self,
        id: &str,
        ack: &JoinAck,
        mdns: Option<&Mdns>,
    ) -> Option<Announcement> {
        mdns?;
        Some(Announcement {
            kind: ServiceKind::Pairing,
            instance: tagged_instance(
                &self.config.name,
                self.identity.device_id(),
                &format!("a{}", &id[..8.min(id.len())]),
            ),
            host: host_for_id(self.identity.device_id()),
            port: join_proto::ANNOUNCE_PORT,
            txt: ack.to_txt(),
        })
    }

    /// Drops the request announced as `instance`; `true` if the shown list
    /// changed.
    fn lost_ask(&self, instance: &str) -> bool {
        let mut dropped = Vec::new();
        let changed = {
            let mut state = lock(&self.state);
            let before = shown_asks(&state);
            let gone: Vec<String> = state
                .asks
                .iter()
                .filter(|(_, seen)| seen.instance.eq_ignore_ascii_case(instance))
                .map(|(id, _)| id.clone())
                .collect();
            dropped.extend(gone.iter().filter_map(|id| state.asks.remove(id)));
            dropped.extend(promote_asks(&mut state, now_ms()));
            shown_asks(&state) != before
        };
        drop(dropped);
        changed
    }

    /// Drops requests that ran out and shows queued ones in free slots;
    /// `true` if the shown list changed (the watcher's tick).
    fn tick_asks(&self) -> bool {
        let mut dropped = Vec::new();
        let nos = lock(&self.state).expire_nos(now_ms());
        drop(nos);
        let changed = {
            let mut state = lock(&self.state);
            if state.asks.is_empty() {
                return false;
            }
            let before = shown_asks(&state);
            dropped.extend(promote_asks(&mut state, now_ms()));
            shown_asks(&state) != before
        };
        drop(dropped);
        changed
    }

    fn join_requests(&self) -> Vec<JoinRequestInfo> {
        // The guard must not live through the loop: `note_ask` locks it.
        let mdns = lock(&self.mdns).clone();
        if let Some(mdns) = mdns {
            let services = mdns.discovery.services_of(ServiceKind::Pairing);
            for s in services.iter().filter(|s| s.txt.get(TXT_JOIN).is_some()) {
                self.note_ask(&s.instance, s.primary_address(), |k| s.txt.get(k));
            }
        }
        let now = now_ms();
        let mut dropped = Vec::new();
        let mut state = lock(&self.state);
        let members: HashSet<String> = state
            .family
            .as_ref()
            .map(|f| {
                f.roster()
                    .devices()
                    .into_iter()
                    .filter(|d| d.revoked_ms.is_none())
                    .map(|d| d.device_id)
                    .collect()
            })
            .unwrap_or_default();
        let joined: Vec<String> = state
            .asks
            .iter()
            .filter(|(_, seen)| members.contains(&seen.ask.device_id))
            .map(|(id, _)| id.clone())
            .collect();
        dropped.extend(joined.iter().filter_map(|id| state.asks.remove(id)));
        dropped.extend(promote_asks(&mut state, now));
        let shown: Vec<(&String, &SeenAsk)> =
            state.asks.iter().filter(|(_, seen)| seen.shown).collect();
        let mut out: Vec<JoinRequestInfo> = shown
            .iter()
            .filter_map(|(id, seen)| {
                Some(JoinRequestInfo {
                    request_id: (*id).clone(),
                    device_id: seen.ask.device_id.clone(),
                    name: seen.ask.name.clone(),
                    kind: seen.ask.kind,
                    short_code: seen.ask.short_code()?,
                    pictures: seen.ask.picture_ids(),
                    away: seen
                        .away
                        .as_ref()
                        .and_then(|id| Self::away_device(&state, id)),
                    expires_ms: seen.expires_ms(),
                    duplicate_name: shown
                        .iter()
                        .any(|(other, o)| other != id && o.ask.name == seen.ask.name),
                })
            })
            .collect();
        drop(state);
        drop(dropped);
        out.sort_by_key(|r| r.expires_ms);
        out
    }

    async fn take_mail(self: &Arc<Self>, text: &str) -> Result<bool> {
        let Some(mut family) = self.load_family()? else {
            return Ok(false);
        };
        let me = self.identity.device_id();
        let mut changed = false;
        for line in text.lines() {
            let Ok(mail) = serde_json::from_str::<pa_pairing::mail::SealedUpdate>(line) else {
                continue;
            };
            let Ok(update) = family.open_update(&mail) else {
                continue;
            };
            match family.apply_update(&update) {
                Ok(report) => changed |= report.roster.changed() || report.key_rotated,
                Err(pa_pairing::Error::Revoked(id)) if id == me => {
                    tracing::info!("sync: removed from the family on another device");
                    self.unpair(me).await?;
                    return Ok(true);
                }
                Err(e) => tracing::warn!(error = %e, "sync: family update not taken"),
            }
        }
        if changed {
            self.save_family(&family)?;
            self.library.set_seal_key(Some(seal_key(&family)));
            lock(&self.state).family = Some(family);
            self.restart().await?;
            self.emit(&ServiceEvent::DevicesChanged);
        }
        Ok(changed)
    }

    /// This device is out of its family: forgets it and takes new keys.
    fn forget_family(&self) -> Result<()> {
        let _io = lock(&self.family_io);
        self.drop_tie();
        Family::forget(self.store.as_ref(), &self.config.roster_path())?;
        Ok(self.identity.renew(self.store.as_ref())?)
    }

    async fn unpair(self: &Arc<Self>, device_id: &str) -> Result<()> {
        if device_id == self.identity.device_id() {
            let left = {
                let mut state = lock(&self.state);
                state.running = None;
                state.host = None;
                state.family.take()
            };
            self.note_removed(left.as_ref());
            self.forget_family()?;
            self.library.set_seal_key(None);
            self.library
                .leave(Left::Removed)
                .map_err(|e| ServiceError::new("io", e))?;
            self.announce_solo();
            self.emit(&ServiceEvent::DevicesChanged);
            return Ok(());
        }
        {
            let _io = lock(&self.family_io);
            let mut family = self
                .family_copy()
                .ok_or_else(|| ServiceError::new("unknown_device", "no family"))?;
            family.revoke(device_id, now_ms())?;
            self.save_family(&family)?;
            lock(&self.state).family = Some(family);
        }
        let alone = !Self::paired(&lock(&self.state));
        if alone {
            lock(&self.state).running = None;
            self.library.set_seal_key(None);
            self.library
                .leave(Left::Alone)
                .map_err(|e| ServiceError::new("io", e))?;
            self.announce_solo();
        } else {
            self.restart().await?;
        }
        self.emit(&ServiceEvent::DevicesChanged);
        Ok(())
    }
}

async fn event_loop(weak: Weak<Inner>, mut events: tokio::sync::mpsc::UnboundedReceiver<LanEvent>) {
    while let Some(event) = events.recv().await {
        let Some(inner) = weak.upgrade() else { return };
        match event {
            LanEvent::Op(op) => {
                // Ops hold no secret in clear text (SYNC-010): safe to log.
                tracing::trace!(?op, "sync: op received");
                let applied = inner.library.apply(&op);
                if refused::parse(&op.body).is_some() {
                    // Said no on another device: the question closes here.
                    inner.load_refused();
                }
                match applied {
                    Ok(true) => inner.emit(&ServiceEvent::LibraryChanged),
                    Ok(false) => {}
                    Err(e) => tracing::warn!(error = %e, "sync: op not applied"),
                }
            }
            LanEvent::Acked(id) => {
                if let Err(e) = inner.library.ack(id) {
                    tracing::warn!(error = %e, "sync: ack not stored");
                }
            }
            LanEvent::Playback(u) => {
                inner.observe(&u.hlc);
                inner.emit(&ServiceEvent::Playback(u));
            }
            LanEvent::Takeover(t) => {
                inner.observe(&t.hlc);
                inner.emit(&ServiceEvent::Takeover(t));
            }
            LanEvent::Input(frame) => {
                if let Some(event) = inner.remote_input(&frame) {
                    inner.emit(&ServiceEvent::Input(event));
                }
            }
            LanEvent::Music(frame) => {
                if let Some(event) = inner.remote_music(&frame) {
                    inner.emit(&ServiceEvent::Music(event));
                }
            }
            LanEvent::TwitchWatch(frame) => {
                if let Some(event) = inner.remote_twitch_watch(&frame) {
                    inner.emit(&ServiceEvent::TwitchWatch(event));
                }
            }
            LanEvent::Chat(frame) => inner.on_chat(&frame),
            LanEvent::Remote(frame) => {
                if let Some(event) = inner.remote_control(&frame) {
                    inner.emit(&ServiceEvent::Remote(event));
                }
            }
            LanEvent::Upload(frame) => inner.on_upload_frame(&frame),
            LanEvent::Pulled => {}
            LanEvent::Mark(mark) => {
                inner.mark.fetch_max(mark, Ordering::AcqRel);
                inner.mark_notify.notify_waiters();
            }
            LanEvent::HubChanged(_) => inner.emit(&ServiceEvent::DevicesChanged),
            LanEvent::ServerLink(id, up) => {
                tracing::info!(server = %id, up, "sync: link to the user's server");
                inner.emit(&ServiceEvent::DevicesChanged);
                // A first link: the server gets what was before it.
                inner.flush.notify_one();
            }
            LanEvent::ServerReplaced { old, new } => {
                if let Err(e) = inner.move_server(&old, &new) {
                    tracing::warn!(error = %e, "sync: address of the new server not kept");
                }
                inner.emit(&ServiceEvent::DevicesChanged);
            }
            LanEvent::FamilyChanged => {
                let _io = lock(&inner.family_io);
                let family = lock(&inner.state)
                    .running
                    .as_ref()
                    .map(|r| r.node.with_family(Family::duplicate));
                if let Some(Err(e)) = family.map(|f| inner.save_family(&f)) {
                    tracing::warn!(error = %e, "sync: family not saved");
                }
                if let Ok(family) = inner.load_family() {
                    // A rotated family key (a device was revoked elsewhere):
                    // seal from now on with the new epoch.
                    if let Some(f) = &family {
                        inner.library.set_seal_key(Some(seal_key(f)));
                    }
                    lock(&inner.state).family = family;
                }
                inner.note_members();
                // Another device may have connected a server.
                inner.browse_servers();
                inner.point_to_servers();
                inner.emit(&ServiceEvent::DevicesChanged);
            }
            LanEvent::Revoked => {
                if let Err(e) = inner.forget_family() {
                    tracing::warn!(error = %e, "sync: family not forgotten");
                }
                inner.library.set_seal_key(None);
                let _ = inner.library.leave(Left::Removed);
                let running = {
                    let mut state = lock(&inner.state);
                    state.family = None;
                    state.running.take()
                };
                inner.emit(&ServiceEvent::DevicesChanged);
                // Dropping it aborts this very task: last thing to do.
                drop(running);
                return;
            }
        }
    }
}

/// Sends this device's upload progress and subscription at their pace and
/// notices quiet devices on the board (LIB-028).
async fn upload_loop(weak: Weak<Inner>, node: Weak<LanNode>) {
    loop {
        let (Some(inner), Some(node)) = (weak.upgrade(), node.upgrade()) else {
            return;
        };
        let now = now_ms();
        let step = inner.upload_step(now);
        for frame in step.frames {
            if let Err(e) = node.upload(frame) {
                tracing::debug!(error = %e, "sync: upload frame not sent");
            }
        }
        for e in &step.events {
            inner.emit(e);
        }
        drop(node);
        // Nothing to do: sleep until a report or a subscription comes.
        let wait = step.wake_ms.map_or(Duration::from_secs(3600), |at| {
            Duration::from_millis(at.saturating_sub(now).max(5))
        });
        let _ = tokio::time::timeout(wait, inner.upload_notify.notified()).await;
    }
}

async fn flush_loop(weak: Weak<Inner>, node: Weak<LanNode>) {
    let mut near = std::collections::BTreeSet::new();
    loop {
        let (Some(inner), Some(node)) = (weak.upgrade(), node.upgrade()) else {
            return;
        };
        node.set_restored(inner.library.restored_at());
        inner.restate_to_new(&node);
        inner.publish_pending(&node);
        inner.publish_chat(&node, &mut near);
        // What waited for a scan is shown after it.
        inner.tell_brought();
        drop(node);
        let interval = inner.config.flush_interval;
        let _ = tokio::time::timeout(interval, inner.flush.notified()).await;
    }
}

/// Follows the invitation `serial` until it closes. A later invitation is
/// never touched, and nothing is said about one that was replaced or
/// cancelled, except that a device joined by it.
async fn host_loop(
    weak: Weak<Inner>,
    serial: u64,
    mut events: tokio::sync::mpsc::UnboundedReceiver<HostEvent>,
) {
    while let Some(event) = events.recv().await {
        let Some(inner) = weak.upgrade() else { return };
        match event {
            HostEvent::Paired { device_id, name } => {
                inner.note_members();
                inner.emit(&ServiceEvent::Paired { device_id, name });
                if inner.invite_is(serial) {
                    inner.emit(&ServiceEvent::InviteClosed);
                }
                if let Err(e) = inner.restart().await {
                    tracing::warn!(error = %e, "sync: node not started after pairing");
                }
                inner.emit(&ServiceEvent::DevicesChanged);
                inner.close_invite(serial);
                return;
            }
            HostEvent::Failed { reason } => {
                if inner.invite_is(serial) {
                    inner.emit(&ServiceEvent::PairingFailed { reason });
                }
            }
            HostEvent::Closed => {
                if inner.close_invite(serial) {
                    inner.emit(&ServiceEvent::InviteClosed);
                }
                return;
            }
        }
    }
}

/// Notes join requests of new devices (SYNC-015) as mDNS sees them come
/// and go, until the service is dropped.
fn watch_join_requests(weak: &Weak<Inner>, events: &std_mpsc::Receiver<DiscoveryEvent>) {
    loop {
        let event = match events.recv_timeout(Duration::from_millis(500)) {
            Ok(event) => event,
            Err(std_mpsc::RecvTimeoutError::Timeout) => {
                let Some(inner) = weak.upgrade() else { return };
                // BUG-043: a queued request shows once a slot frees up.
                if inner.tick_asks() {
                    inner.emit(&ServiceEvent::JoinRequestsChanged);
                }
                continue;
            }
            Err(std_mpsc::RecvTimeoutError::Disconnected) => return,
        };
        let Some(inner) = weak.upgrade() else { return };
        let offers = match &event {
            DiscoveryEvent::Found(s) | DiscoveryEvent::Updated(s) => offered_family(s).is_some(),
            DiscoveryEvent::Lost { kind, .. } => *kind == ServiceKind::Pairing,
        };
        if offers {
            inner.answer_lone();
        }
        let changed = match event {
            DiscoveryEvent::Found(s) | DiscoveryEvent::Updated(s)
                if s.kind == ServiceKind::Pairing && s.txt.get(TXT_JOIN).is_some() =>
            {
                inner.note_ask(&s.instance, s.primary_address(), |k| s.txt.get(k))
            }
            // BUG-043: a trusted device answered this device's request.
            DiscoveryEvent::Found(s) | DiscoveryEvent::Updated(s)
                if s.kind == ServiceKind::Pairing && s.txt.get(TXT_ACK).is_some() =>
            {
                if let Some(ack) = JoinAck::from_txt(|k| s.txt.get(k)) {
                    inner.take_ack(&ack);
                }
                false
            }
            DiscoveryEvent::Lost {
                kind: ServiceKind::Pairing,
                instance,
            } => inner.lost_ask(&instance),
            _ => false,
        };
        if changed {
            inner.emit(&ServiceEvent::JoinRequestsChanged);
        }
    }
}

/// Tracks which sync peers are visible, until the node stops.
fn watch_visible(
    weak: &Weak<Inner>,
    node: &Weak<LanNode>,
    events: &std_mpsc::Receiver<DiscoveryEvent>,
) {
    use std::collections::HashMap;
    let mut ids: HashMap<String, String> = HashMap::new();
    loop {
        let event = match events.recv_timeout(Duration::from_millis(500)) {
            Ok(event) => event,
            Err(std_mpsc::RecvTimeoutError::Timeout) => {
                if weak.strong_count() == 0 || node.strong_count() == 0 {
                    return;
                }
                continue;
            }
            Err(std_mpsc::RecvTimeoutError::Disconnected) => return,
        };
        let Some(inner) = weak.upgrade() else { return };
        let mut state = lock(&inner.state);
        // The node goes under this lock: nothing is noted after a stop.
        if node.strong_count() == 0 {
            return;
        }
        let mut server = false;
        let changed = match event {
            DiscoveryEvent::Found(s) | DiscoveryEvent::Updated(s)
                if s.kind == ServiceKind::Server =>
            {
                if let (Ok(txt), Some(ip)) = (s.server_txt(), s.primary_address()) {
                    let address = ServerAddress {
                        host: ip.to_string(),
                        port: s.port,
                        trust: ServerTrust::Vouched,
                    };
                    state.servers_seen.insert(txt.id, address);
                    server = true;
                }
                false
            }
            DiscoveryEvent::Found(s) | DiscoveryEvent::Updated(s)
                if s.kind == ServiceKind::SyncPeer =>
            {
                match s.id() {
                    Some(id) => {
                        ids.insert(s.instance.to_lowercase(), id.to_owned());
                        state.visible.insert(id.to_owned())
                    }
                    None => false,
                }
            }
            DiscoveryEvent::Lost {
                kind: ServiceKind::SyncPeer,
                instance,
            } => match ids.remove(&instance.to_lowercase()) {
                Some(id) => state.visible.remove(&id),
                None => false,
            },
            _ => false,
        };
        // What follows takes the lock again.
        drop(state);
        if server {
            inner.point_to_servers();
        }
        if changed {
            inner.emit(&ServiceEvent::DevicesChanged);
        }
    }
}

#[cfg(test)]
mod source_mark_tests {
    use super::{source_mark, valid_mark};

    #[test]
    fn same_share_same_mark_without_credentials_or_case() {
        let a = source_mark("smb://NAS.local/Movies/").unwrap();
        assert!(valid_mark(&a));
        assert_eq!(
            source_mark("SMB://user:secret@nas.local/Movies"),
            Some(a.clone())
        );
        assert_eq!(
            source_mark(" smb://nas.local/Movies?x=1#f "),
            Some(a.clone())
        );
        assert_ne!(source_mark("smb://nas.local/Music"), Some(a.clone()));
        assert_ne!(source_mark("smb://nas.local/movies"), Some(a));
        // BUG-234: `#` belongs to an SMB name; elsewhere it is a fragment.
        let one = source_mark("smb://nas/media/Films #1").unwrap();
        assert_ne!(source_mark("SMB://nas/media/Films #2"), Some(one));
        assert_ne!(
            source_mark("smb://nas/C# courses"),
            source_mark("smb://nas/C")
        );
        assert_eq!(
            source_mark("https://nas/dav#x"),
            source_mark("https://nas/dav")
        );
    }

    #[test]
    fn local_folders_and_junk_have_no_mark() {
        assert_eq!(source_mark("/home/me/Movies"), None);
        assert_eq!(source_mark("C:\\Movies"), None);
        assert_eq!(source_mark("smb:///share"), None);
        assert_eq!(source_mark("://host/x"), None);
        assert!(!valid_mark("ABCDEF12"));
        assert!(!valid_mark("abc"));
    }
}
