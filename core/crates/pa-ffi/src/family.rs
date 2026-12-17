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
use std::sync::Arc;
use std::time::Duration;

use pa_catalog as c;
use pa_discovery::DeviceClass;
use pa_sync::lan::service::{
    PlatformBonjour, ServiceConfig, ServiceError, ServiceEvent, SyncLibrary, SyncService,
};
use pa_sync::remote::RemoteAction;
use pa_sync::seal::SealKey;
use pa_sync::{Op, OpId};

use crate::discovery::BrowserAdapter;
use crate::{CoreLibraryBrowser, LanDiscoveryError, PlatformBrowser};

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
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FamilyChange {
    /// Profiles, progress or sources changed: read the library again.
    Library,
    /// The list of devices or who is online.
    Devices,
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
        })
        .to_string()
    }
}

/// A key of the remote on a phone (UI-050).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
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
}

impl FamilyRemoteCommand {
    /// `None`: not a command, one this version does not know, or one of
    /// another profile.
    fn from_json(j: &serde_json::Value, profile: &str) -> Option<Self> {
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
            _ => return None,
        })
    }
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
        self.0.pending_ops(512).map_err(|e| e.to_string())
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
}

/// Pairing and sync of one library.
#[derive(uniffi::Object)]
pub struct FamilySync {
    service: Arc<SyncService>,
    library: Arc<CoreLibraryBrowser>,
}

impl FamilySync {
    fn with_config(
        library: Arc<CoreLibraryBrowser>,
        config: ServiceConfig,
        store: Arc<dyn pa_secrets::SecretStore>,
    ) -> Result<Arc<Self>> {
        library.catalog.set_source_secrets(Arc::clone(&store));
        let sync = Arc::new(Library(Arc::clone(&library.catalog)));
        let service = Arc::new(SyncService::open(config, store, sync)?);
        library.set_family(&service);
        Ok(Arc::new(Self { service, library }))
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

    pub fn is_paired(&self) -> bool {
        self.service.is_paired()
    }

    /// Runs the sync if this device has a family; returns whether it runs.
    pub fn start(&self) -> Result<bool> {
        Ok(self.service.start()?)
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
            })
            .collect()
    }

    /// Tells `listener` about changes until this object goes.
    pub fn listen(&self, listener: Arc<dyn FamilyListener>) {
        let events = self.service.subscribe();
        let catalog = Arc::clone(&self.library.catalog);
        let service = Arc::downgrade(&self.service);
        std::thread::spawn(move || {
            let mut done = VecDeque::<String>::new();
            while let Ok(event) = events.recv() {
                match event {
                    ServiceEvent::LibraryChanged => listener.on_change(FamilyChange::Library),
                    ServiceEvent::DevicesChanged | ServiceEvent::Paired { .. } => {
                        listener.on_change(FamilyChange::Devices);
                    }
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
                    ServiceEvent::Remote(r) if r.action == RemoteAction::Command => {
                        let Ok(profile) = catalog.sync_profile() else {
                            continue;
                        };
                        let j = serde_json::from_str(&r.body).unwrap_or_default();
                        let Some(command) = FamilyRemoteCommand::from_json(&j, &profile) else {
                            continue;
                        };
                        // A key sent again because the answer was lost.
                        if let Some(id) = j["id"].as_str() {
                            if done.iter().any(|d| d == id) {
                                continue;
                            }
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
