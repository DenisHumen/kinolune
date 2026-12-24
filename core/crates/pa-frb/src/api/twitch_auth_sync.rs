// SPDX-License-Identifier: MPL-2.0
//! Twitch sign-in on all of the user's paired devices for Dart (TWI-045,
//! ADR-0205): [`CoreTwitchAuthSync`] connects the sign-in of
//! [`CoreTwitch`] with the family sync of [`CoreLibrary`]'s catalog.
//!
//! - A new pair on this device (sign-in, refresh) goes out as
//!   `twitch_auth.set`, sealed with the family key; a pair of another
//!   device is taken in [`CoreTwitchAuthSync::reconcile`], which the app
//!   calls after each sync round (`libraryChanged`) and on start.
//! - "Sign out on this device", "on a chosen device" and "on all devices"
//!   ([`CoreTwitchAuthSync::sign_out_here`], `sign_out_device`,
//!   `sign_out_everywhere`).
//! - [`CoreTwitchAuthSync::devices`] for Settings → Devices.
//!
//! Free and local: only the user's own devices over `pa-sync`, never our
//! servers. Tokens cross this API never: Dart sees only ids and logins.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Weak};

use flutter_rust_bridge::frb;
use pa_catalog::Catalog;
use pa_catalog::pa_sync::twitch_auth::{self, Action};
use pa_twitch as tw;

use super::library::CoreLibrary;
use super::twitch::{CoreTwitch, FAMILY_FILE};

/// The profile whose sign-in is shared: Twitch in the app is per device,
/// on the first profile (`CoreTwitch` uses profile row 1), whose sync id
/// is `default`.
const PROFILE: &str = "default";
/// Same file as `CoreTwitch`: the user id of the signed-in account (no
/// secret), so a taken pair is restored after a restart.
const ACCOUNT_FILE: &str = "twitch-account";
/// Present while this device does not take the shared sign-in ("signed
/// out on this device"); removed by a sign-in here.
const OFF_FILE: &str = "twitch-shared-off";
/// Present once this device offered a sign-in made before TWI-045.
const OFFERED_FILE: &str = "twitch-shared-offered";
/// The family key epoch this device last rotated the pair for (BUG-045):
/// one rotation per revoke, even when the publish did not go out.
const ROTATED_FILE: &str = "twitch-rotated-epoch";
/// Present when Twitch still accepted the refresh token a removed device
/// knows after the rotation: the app offers "Sign out on all devices".
const OLD_LIVE_FILE: &str = "twitch-old-refresh-live";

/// Error of the family sign-in (no tokens in the message).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TwitchAuthSyncError {
    /// `not_configured` (no Twitch client id), `network`, `awaiting_sync`
    /// (another device's new pair has not arrived, BUG-108), `twitch`,
    /// `storage`, `sync`.
    pub code: String,
    pub message: String,
}

impl TwitchAuthSyncError {
    fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.to_owned(),
            message: message.into(),
        }
    }
}

impl From<tw::AuthError> for TwitchAuthSyncError {
    fn from(e: tw::AuthError) -> Self {
        let code = match &e {
            tw::AuthError::Transport(_) => "network",
            tw::AuthError::AwaitingSync => "awaiting_sync",
            tw::AuthError::Secrets(_) => "storage",
            _ => "twitch",
        };
        Self::new(code, e.to_string())
    }
}

impl From<pa_catalog::Error> for TwitchAuthSyncError {
    fn from(e: pa_catalog::Error) -> Self {
        Self::new("sync", e.to_string())
    }
}

type AuthSyncResult<T> = std::result::Result<T, TwitchAuthSyncError>;

/// One device of the family in Settings → Devices.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchDeviceSignIn {
    /// Sync device id (as `CoreSyncDevice::id`).
    pub device_id: String,
    /// Twitch is signed in there with the shared account.
    pub active: bool,
}

/// What the family's shared sign-in looks like from this device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchSharedState {
    /// Login of the shared account, if any device is signed in.
    pub login: Option<String>,
    /// Twitch id of the same account.
    pub user_id: Option<String>,
    /// This device is signed in (its own copy).
    pub signed_in_here: bool,
    /// This device does not take the shared sign-in ("signed out here").
    pub off_here: bool,
    /// The device has a family: sharing works.
    pub shared: bool,
    /// The devices that said whether they take it.
    pub devices: Vec<CoreTwitchDeviceSignIn>,
    /// After a device was removed from the family, Twitch still accepted
    /// the refresh token it knows (BUG-045): offer "Sign out on all
    /// devices", which revokes the shared sign-in everywhere.
    pub removed_device_may_sign_in: bool,
    /// What the last [`CoreTwitchAuthSync::reconcile`] did, for the log
    /// (BUG-108; ids only, never a token): `adopted`, `kept_newer_local`,
    /// `republished`, `reloaded_stored`, `forgot`, `rotated`, `offered`,
    /// `no_family_key`, `off_here`; `None` when nothing happened.
    pub note: Option<String>,
}

/// The `pa_twitch::TokenSync` hook over the catalog.
struct Hook {
    catalog: Weak<Catalog>,
    dir: Option<PathBuf>,
}

impl Hook {
    fn record(&self, body: pa_catalog::pa_sync::OpBody) -> bool {
        self.catalog
            .upgrade()
            .and_then(|c| c.record_twitch_auth(body).ok())
            .unwrap_or(false)
    }

    /// This device takes the shared sign-in (writes `true` once).
    fn mark_active(&self) {
        let Some(catalog) = self.catalog.upgrade() else {
            return;
        };
        let me = catalog.with_twitch_auth(|state, _, me| {
            let flag = state
                .twitch_auth_devices
                .get(&(PROFILE.to_owned(), me.to_owned()))
                .map(|r| r.value);
            (me.to_owned(), flag)
        });
        if let Some((me, flag)) = me
            && flag != Some(true)
        {
            let _ = catalog.record_twitch_auth(twitch_auth::device_op(PROFILE, &me, true));
        }
    }
}

impl tw::TokenSync for Hook {
    fn publish(&self, tokens: &tw::SharedTokens) -> bool {
        // A pair made here means the user signed in here: lift "off".
        if let Some(dir) = &self.dir {
            let _ = std::fs::remove_file(dir.join(OFF_FILE));
            let _ = std::fs::write(dir.join(ACCOUNT_FILE), tokens.user_id());
        }
        let Some(catalog) = self.catalog.upgrade() else {
            return false;
        };
        // No family key yet (sync still starting, not paired): the pair
        // stays pending and goes out with the next reconcile (BUG-108).
        let Some(key) = catalog.with_twitch_auth(|_, k, _| k.cloned()).flatten() else {
            return false;
        };
        let Ok(payload) = tokens.to_payload() else {
            return false;
        };
        let Ok(body) = twitch_auth::set_op(
            &key,
            PROFILE,
            tokens.user_id(),
            tokens.login(),
            payload.expose().as_bytes(),
        ) else {
            return false;
        };
        let sent = self.record(body);
        if sent {
            self.mark_active();
        }
        sent
    }

    fn latest(&self, user_id: &str) -> Option<tw::SharedTokens> {
        let catalog = self.catalog.upgrade()?;
        catalog
            .with_twitch_auth(|state, key, _| {
                let account = twitch_auth::shared_account(state, PROFILE)?;
                if account.user_id != user_id {
                    return None;
                }
                let opened = twitch_auth::open_tokens(key?, PROFILE, account).ok()?;
                tw::SharedTokens::from_payload(&opened).ok()
            })
            .flatten()
    }
}

/// The family sync of the Twitch sign-in.
#[frb(opaque)]
pub struct CoreTwitchAuthSync {
    catalog: Arc<Catalog>,
    auth: Option<Arc<tw::TwitchAuth>>,
    hook: Arc<Hook>,
    dir: Option<PathBuf>,
    rt: tokio::runtime::Runtime,
}

impl Drop for CoreTwitchAuthSync {
    fn drop(&mut self) {
        if let Some(auth) = &self.auth {
            auth.set_token_sync(None);
        }
    }
}

fn flag(dir: Option<&Path>, name: &str) -> bool {
    dir.is_some_and(|d| d.join(name).exists())
}

impl CoreTwitchAuthSync {
    /// Connects the sign-in of `twitch` with the family sync of `library`.
    /// Without a Twitch client id everything is a no-op.
    pub fn open(library: &CoreLibrary, twitch: &CoreTwitch) -> AuthSyncResult<CoreTwitchAuthSync> {
        let catalog = library.catalog();
        let (auth, dir) = twitch.auth_parts();
        let hook = Arc::new(Hook {
            catalog: Arc::downgrade(&catalog),
            dir: dir.clone(),
        });
        if let Some(auth) = &auth {
            auth.set_token_sync(Some(hook.clone()));
        }
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|e| TwitchAuthSyncError::new("storage", e.to_string()))?;
        Ok(Self {
            catalog,
            auth,
            hook,
            dir,
            rt,
        })
    }

    fn auth(&self) -> AuthSyncResult<&Arc<tw::TwitchAuth>> {
        self.auth
            .as_ref()
            .ok_or_else(|| TwitchAuthSyncError::new("not_configured", "no Twitch client id"))
    }

    fn remember(&self, user_id: Option<&str>) {
        if let Some(dir) = &self.dir {
            let path = dir.join(ACCOUNT_FILE);
            let _ = match user_id {
                Some(id) => std::fs::write(path, id),
                None => std::fs::remove_file(path),
            };
        }
    }

    fn set_flag(&self, name: &str, on: bool) {
        self.write_file(name, on.then_some(b"1".as_slice()));
    }

    /// Applies what the family decided: takes a newer pair, deletes the
    /// local copy after "sign out everywhere" or "sign out on this device"
    /// from another device. Call after each sync round and on start.
    /// Returns the state for the UI.
    pub fn reconcile(&self) -> AuthSyncResult<CoreTwitchSharedState> {
        let Some(auth) = &self.auth else {
            return Ok(self.state());
        };
        // BUG-108: a pair another process of this device refreshed (the
        // Android background live check) is in the store, not in memory.
        let reloaded = self.rt.block_on(auth.reload_stored()).unwrap_or(false);
        let mut notes: Vec<&str> = Vec::new();
        if reloaded {
            notes.push("reloaded_stored");
        }
        if flag(self.dir.as_deref(), OFF_FILE) {
            // "Signed out here": the family's pair is not taken.
            return Ok(self.noted(&["off_here"]));
        }
        let has_local = auth.account().is_some();
        let planned = self.catalog.with_twitch_auth(|state, key, me| {
            let known = state.twitch_auth.contains_key(PROFILE);
            let action = key.map(|k| twitch_auth::plan(state, k, PROFILE, me, has_local));
            (known, action)
        });
        // Background work on this device must not spend the shared pair
        // while a family shares it (`CoreTwitch::hold_shared_refresh`).
        let family = matches!(planned, Some((_, Some(_))));
        self.set_flag(FAMILY_FILE, family);
        let Some((known, Some(action))) = planned else {
            // No family (or no key yet): local sign-in only.
            if has_local {
                notes.push("no_family_key");
            }
            return Ok(self.noted(&notes));
        };
        match action {
            Ok(Action::Adopt { tokens, .. }) => {
                let shared = tw::SharedTokens::from_payload(&tokens)?;
                let user = shared.user_id().to_owned();
                match self.rt.block_on(auth.adopt(shared))? {
                    tw::Adoption::Taken => notes.push("adopted"),
                    // This device refreshed and the family missed it:
                    // handed out again instead of taking the spent pair.
                    tw::Adoption::KeptLocal => notes.push("kept_newer_local"),
                    tw::Adoption::Same => {}
                }
                self.remember(Some(&user));
                self.hook.mark_active();
            }
            Ok(Action::Forget { everywhere }) => {
                self.rt.block_on(auth.forget_local())?;
                self.remember(None);
                notes.push("forgot");
                if !everywhere {
                    // Signed out here from another device: stays out.
                    self.set_flag(OFF_FILE, true);
                }
            }
            Ok(Action::Rotate { epoch }) => {
                self.rotate(has_local, epoch)?;
                notes.push("rotated");
            }
            Ok(Action::Nothing) => {
                // A sign-in made before TWI-045 goes out once.
                if has_local && !known && !flag(self.dir.as_deref(), OFFERED_FILE) {
                    self.offer_local();
                    self.set_flag(OFFERED_FILE, true);
                    notes.push("offered");
                }
            }
            // Another family's or a tampered container: ignore it.
            Err(_) => {}
        }
        // A pair made here whose publish did not go out (no family key at
        // that moment) goes out now (BUG-108).
        if auth.publish_pending() {
            notes.push("republished");
        }
        Ok(self.noted(&notes))
    }

    fn noted(&self, notes: &[&str]) -> CoreTwitchSharedState {
        let mut state = self.state();
        state.note = (!notes.is_empty()).then(|| notes.join(","));
        state
    }

    /// A device was revoked (BUG-045): rotate the pair once for this key
    /// epoch, so the refresh token the revoked device has opened is spent,
    /// and publish the new pair under the new key (the hook does it).
    fn rotate(&self, has_local: bool, epoch: u32) -> AuthSyncResult<()> {
        let Some(auth) = &self.auth else {
            return Ok(());
        };
        if !has_local {
            // Nothing to rotate: wait for a device that has the pair.
            return Ok(());
        }
        if self.rotated_epoch() == Some(epoch) {
            // Rotated already, the publish did not go out: seal again.
            self.offer_local();
            return Ok(());
        }
        match self.rt.block_on(auth.rotate()) {
            Ok(rotation) => {
                self.write_file(ROTATED_FILE, Some(epoch.to_string().as_bytes()));
                match rotation.old_refresh {
                    tw::OldRefresh::StillValid => self.set_flag(OLD_LIVE_FILE, true),
                    tw::OldRefresh::Spent => self.set_flag(OLD_LIVE_FILE, false),
                    tw::OldRefresh::Unknown => {}
                }
                Ok(())
            }
            // Another device rotated first: its pair comes with the next
            // sync round and is taken as `Adopt`.
            Err(tw::AuthError::AwaitingSync) => Ok(()),
            Err(tw::AuthError::ReauthRequired) => {
                self.remember(None);
                Err(tw::AuthError::ReauthRequired.into())
            }
            Err(e) => Err(e.into()),
        }
    }

    fn rotated_epoch(&self) -> Option<u32> {
        let dir = self.dir.as_ref()?;
        std::fs::read_to_string(dir.join(ROTATED_FILE))
            .ok()?
            .trim()
            .parse()
            .ok()
    }

    fn write_file(&self, name: &str, content: Option<&[u8]>) {
        if let Some(dir) = &self.dir {
            let path = dir.join(name);
            let _ = match content {
                Some(c) => std::fs::write(path, c),
                None => std::fs::remove_file(path),
            };
        }
    }

    fn offer_local(&self) {
        if let Some(shared) = self.auth.as_ref().and_then(|a| a.export()) {
            tw::TokenSync::publish(&*self.hook, &shared);
        }
    }

    /// The shared sign-in as this device sees it (no network).
    #[frb(sync)]
    pub fn state(&self) -> CoreTwitchSharedState {
        let signed_in_here = self.auth.as_ref().is_some_and(|a| a.account().is_some());
        let read = self.catalog.with_twitch_auth(|state, key, me| {
            let account = twitch_auth::shared_account(state, PROFILE)
                .map(|a| (a.login.clone(), a.user_id.clone()));
            let mut devices: Vec<CoreTwitchDeviceSignIn> = twitch_auth::devices(state, PROFILE)
                .into_iter()
                .map(|d| CoreTwitchDeviceSignIn {
                    device_id: d.device,
                    active: d.active,
                })
                .collect();
            // This device knows the truth about itself.
            devices.retain(|d| d.device_id != me);
            devices.push(CoreTwitchDeviceSignIn {
                device_id: me.to_owned(),
                active: signed_in_here,
            });
            (account, devices, key.is_some())
        });
        let (account, devices, shared) = read.unwrap_or((None, Vec::new(), false));
        let account = account.or_else(|| {
            self.auth
                .as_ref()
                .and_then(|a| a.account())
                .map(|a| (a.login, a.user_id))
        });
        let (login, user_id) = account.unzip();
        CoreTwitchSharedState {
            login,
            user_id,
            signed_in_here,
            off_here: flag(self.dir.as_deref(), OFF_FILE),
            shared,
            devices,
            removed_device_may_sign_in: flag(self.dir.as_deref(), OLD_LIVE_FILE),
            note: None,
        }
    }

    /// "Sign out on this device": deletes the local copy (not revoked:
    /// the other devices keep it) and stops taking the shared sign-in
    /// until the user signs in here again.
    pub fn sign_out_here(&self) -> AuthSyncResult<CoreTwitchSharedState> {
        let auth = self.auth()?;
        self.rt.block_on(auth.forget_local())?;
        self.remember(None);
        self.set_flag(OFF_FILE, true);
        if let Some(me) = self.catalog.sync_device_id() {
            self.catalog
                .record_twitch_auth(twitch_auth::device_op(PROFILE, &me, false))?;
        }
        Ok(self.state())
    }

    /// "Sign out" on another device from Devices: it deletes its copy when
    /// the op reaches it. This device itself: [`Self::sign_out_here`].
    pub fn sign_out_device(&self, device_id: String) -> AuthSyncResult<CoreTwitchSharedState> {
        if self.catalog.sync_device_id().as_deref() == Some(device_id.as_str()) {
            return self.sign_out_here();
        }
        let body = twitch_auth::device_op(PROFILE, &device_id, false);
        body.validate()
            .map_err(|e| TwitchAuthSyncError::new("sync", e.to_string()))?;
        self.catalog.record_twitch_auth(body)?;
        Ok(self.state())
    }

    /// "Sign out on all devices": revokes the token at Twitch and tells
    /// every device to delete its copy.
    pub fn sign_out_everywhere(&self) -> AuthSyncResult<CoreTwitchSharedState> {
        let auth = self.auth()?;
        let user = auth.account().map(|a| a.user_id).or_else(|| {
            self.catalog
                .with_twitch_auth(|state, _, _| {
                    twitch_auth::shared_account(state, PROFILE).map(|a| a.user_id.clone())
                })
                .flatten()
        });
        if auth.account().is_none()
            && let Some(shared) = user
                .as_deref()
                .and_then(|u| tw::TokenSync::latest(&*self.hook, u))
        {
            // Signed out here, but the family's pair must still be revoked.
            self.rt.block_on(auth.adopt(shared))?;
        }
        self.rt.block_on(auth.sign_out())?;
        self.remember(None);
        // Revoked at Twitch: nothing of the removed device's copy is left.
        self.set_flag(OLD_LIVE_FILE, false);
        if let Some(user) = user {
            self.catalog
                .record_twitch_auth(twitch_auth::clear_op(PROFILE, &user))?;
        }
        Ok(self.state())
    }
}
