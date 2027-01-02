// SPDX-License-Identifier: MPL-2.0
//! Twitch sign-in on all of the user's paired devices for Dart (TWI-045,
//! ADR-0205): [`CoreTwitchAuthSync`] connects the sign-in of
//! [`CoreTwitch`] with the family sync of [`CoreLibrary`]'s catalog. The work
//! itself is in `pa-ffi` `twitch_family.rs`, which Apple TV uses too.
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

use flutter_rust_bridge::frb;
use pa_ffi::twitch_family as family;

use super::library::CoreLibrary;
use super::twitch::CoreTwitch;

/// Error of the family sign-in (no tokens in the message).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TwitchAuthSyncError {
    /// `not_configured` (no Twitch client id), `network`, `awaiting_sync`
    /// (another device's new pair has not arrived, BUG-108), `twitch`,
    /// `storage`, `sync`.
    pub code: String,
    pub message: String,
}

impl From<family::FamilyAuthError> for TwitchAuthSyncError {
    fn from(e: family::FamilyAuthError) -> Self {
        Self {
            code: e.code,
            message: e.message,
        }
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
    /// After a device was removed from the family, its copy of the sign-in
    /// may go on working (BUG-045): Twitch still accepted the refresh token
    /// it knows ("Sign out on all devices" revokes the shared sign-in), or
    /// `removed_device_took_sign_in`.
    pub removed_device_may_sign_in: bool,
    /// The removed device refreshed the pair before this one could: its
    /// sign-in is its own now, and signing out here does not end it. Only
    /// disconnecting Kinolune in the settings of Twitch does; then
    /// [`CoreTwitchAuthSync::removed_device_disconnected`].
    pub removed_device_took_sign_in: bool,
    /// What the last [`CoreTwitchAuthSync::reconcile`] did, for the log
    /// (BUG-108; ids only, never a token): `adopted`, `kept_newer_local`,
    /// `republished`, `reloaded_stored`, `forgot`, `rotated`, `offered`,
    /// `left_family`, `alone`,
    /// `no_family_key`, `off_here`; `None` when nothing happened.
    pub note: Option<String>,
}

impl From<family::SharedState> for CoreTwitchSharedState {
    fn from(s: family::SharedState) -> Self {
        Self {
            login: s.login,
            user_id: s.user_id,
            signed_in_here: s.signed_in_here,
            off_here: s.off_here,
            shared: s.shared,
            devices: s
                .devices
                .into_iter()
                .map(|d| CoreTwitchDeviceSignIn {
                    device_id: d.device_id,
                    active: d.active,
                })
                .collect(),
            removed_device_may_sign_in: s.removed_device_may_sign_in,
            removed_device_took_sign_in: s.removed_device_took_sign_in,
            note: s.note,
        }
    }
}

/// The family sync of the Twitch sign-in.
#[frb(opaque)]
pub struct CoreTwitchAuthSync(family::TwitchFamily);

impl CoreTwitchAuthSync {
    /// Connects the sign-in of `twitch` with the family sync of `library`.
    /// Without a Twitch client id everything is a no-op.
    pub fn open(library: &CoreLibrary, twitch: &CoreTwitch) -> AuthSyncResult<CoreTwitchAuthSync> {
        let (auth, dir) = twitch.auth_parts();
        let connected = family::TwitchFamily::connect(library.catalog(), auth, dir)?;
        Ok(Self(connected))
    }

    /// Applies what the family decided: takes a newer pair, deletes the
    /// local copy after "sign out everywhere" or "sign out on this device"
    /// from another device. Call after each sync round and on start.
    /// Returns the state for the UI.
    pub fn reconcile(&self) -> AuthSyncResult<CoreTwitchSharedState> {
        Ok(self.0.reconcile()?.into())
    }

    /// The shared sign-in as this device sees it (no network). Not `sync`:
    /// a sync round may hold the family state through a write (BUG-735).
    pub fn state(&self) -> CoreTwitchSharedState {
        self.0.state().into()
    }

    /// "Sign out on this device": deletes the local copy (not revoked:
    /// the other devices keep it) and stops taking the shared sign-in
    /// until the user signs in here again.
    pub fn sign_out_here(&self) -> AuthSyncResult<CoreTwitchSharedState> {
        Ok(self.0.sign_out_here()?.into())
    }

    /// "Sign out" on another device from Devices: it deletes its copy when
    /// the op reaches it. This device itself: [`Self::sign_out_here`].
    pub fn sign_out_device(&self, device_id: String) -> AuthSyncResult<CoreTwitchSharedState> {
        Ok(self.0.sign_out_device(device_id)?.into())
    }

    /// "Sign out on all devices": revokes the token at Twitch and tells
    /// every device to delete its copy.
    pub fn sign_out_everywhere(&self) -> AuthSyncResult<CoreTwitchSharedState> {
        Ok(self.0.sign_out_everywhere()?.into())
    }

    /// The user has disconnected Kinolune in the settings of Twitch, which
    /// ends every sign-in of the account: the warning about the removed
    /// device goes.
    pub fn removed_device_disconnected(&self) -> CoreTwitchSharedState {
        self.0.removed_device_disconnected().into()
    }
}
