// SPDX-License-Identifier: MPL-2.0
//! Twitch sign-in on all of the user's paired devices (TWI-045, ADR-0205):
//! [`TwitchFamily`] connects the sign-in of a device with the family sync of
//! its catalog. One for every app: the Flutter one (`pa-frb`
//! `twitch_auth_sync.rs`) and the Apple TV one ([`crate::twitch`], BUG-908).
//!
//! - A new pair on this device (sign-in, refresh) goes out as
//!   `twitch_auth.set`, sealed with the family key; a pair of another
//!   device is taken in [`TwitchFamily::reconcile`], which the app
//!   calls after each sync round and on start.
//! - "Sign out on this device", "on a chosen device" and "on all devices"
//!   ([`TwitchFamily::sign_out_here`], `sign_out_device`,
//!   `sign_out_everywhere`).
//! - [`TwitchFamily::devices`] for Settings → Devices.
//!
//! Free and local: only the user's own devices over `pa-sync`, never our
//! servers. Tokens never leave this module: the apps see only ids and logins.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Weak};

use pa_catalog::Catalog;
use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::pa_sync::twitch_auth::{self, Action, Left};
use pa_twitch as tw;

/// Present while this device shares its Twitch sign-in with a family
/// (written by [`TwitchFamily::reconcile`], BUG-108).
pub const FAMILY_FILE: &str = "twitch-family";

/// The profile whose sign-in is shared: Twitch in the app is per device,
/// on the first profile (profile row 1), whose sync id is `default`.
const PROFILE: &str = "default";
/// The user id of the signed-in account (no
/// secret), so a taken pair is restored after a restart.
const ACCOUNT_FILE: &str = "twitch-account";
/// Present while this device does not take the shared sign-in ("signed
/// out on this device"); removed by a sign-in here.
const OFF_FILE: &str = "twitch-shared-off";
/// Present once this device offered a sign-in made before TWI-045.
const OFFERED_FILE: &str = "twitch-shared-offered";
/// `<family> <epoch>`: the family key whose holders are the only ones that
/// may know this device's pair (BUG-045). Written when the pair is shared,
/// taken or rotated. A key of a later epoch means a device was removed since,
/// and the pair is rotated once; the registers of the family cannot tell it,
/// they are in memory only and empty after a restart.
const PAIR_KEY_FILE: &str = "twitch-pair-key";
/// What versions before 2026-12-25 kept instead of [`PAIR_KEY_FILE`]: the key
/// epoch the pair was last rotated for. Read once, to tell a pair that a
/// device removed back then still knows.
const ROTATED_FILE: &str = "twitch-rotated-epoch";
/// Present when Twitch still accepted the refresh token a removed device
/// knows after the rotation: the app offers "Sign out on all devices".
const OLD_LIVE_FILE: &str = "twitch-old-refresh-live";
/// Since when (unix seconds) Twitch refuses the pair that was to be rotated,
/// while this device waits for another one of the family.
const REFUSED_FILE: &str = "twitch-pair-refused";
/// The same time once no device of the family had a newer pair: the removed
/// device refreshed first and has a sign-in that nothing here can end, only
/// the user in the settings of Twitch.
const TAKEN_FILE: &str = "twitch-pair-taken";

/// Error of the family sign-in (no tokens in the message).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FamilyAuthError {
    /// `not_configured` (no Twitch client id), `network`, `awaiting_sync`
    /// (another device's new pair has not arrived, BUG-108), `twitch`,
    /// `storage`, `sync`.
    pub code: String,
    pub message: String,
}

impl FamilyAuthError {
    fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.to_owned(),
            message: message.into(),
        }
    }
}

impl From<tw::AuthError> for FamilyAuthError {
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

impl From<pa_catalog::Error> for FamilyAuthError {
    fn from(e: pa_catalog::Error) -> Self {
        Self::new("sync", e.to_string())
    }
}

type FamilyAuthResult<T> = std::result::Result<T, FamilyAuthError>;

/// One device of the family in Settings → Devices.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceSignIn {
    /// Sync device id (as `CoreSyncDevice::id`).
    pub device_id: String,
    /// Twitch is signed in there with the shared account.
    pub active: bool,
}

/// What the family's shared sign-in looks like from this device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SharedState {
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
    pub devices: Vec<DeviceSignIn>,
    /// After a device was removed from the family, its copy of the sign-in
    /// may go on working (BUG-045): Twitch still accepted the refresh token
    /// it knows ("Sign out on all devices" revokes the shared sign-in), or
    /// `removed_device_took_sign_in`.
    pub removed_device_may_sign_in: bool,
    /// The removed device refreshed the pair before this one could: its
    /// sign-in is its own now, and signing out here does not end it. Only
    /// disconnecting Kinolune in the settings of Twitch does; then
    /// [`TwitchFamily::removed_device_disconnected`].
    pub removed_device_took_sign_in: bool,
    /// What the last [`TwitchFamily::reconcile`] did, for the log
    /// (BUG-108; ids only, never a token): `adopted`, `kept_newer_local`,
    /// `republished`, `reloaded_stored`, `forgot`, `rotated`, `offered`,
    /// `left_family`, `alone`,
    /// `no_family_key`, `off_here`; `None` when nothing happened.
    pub note: Option<String>,
}

/// What [`PAIR_KEY_FILE`] says of `key`.
fn key_mark(key: &SealKey) -> String {
    format!("{} {}", key.family(), key.epoch())
}

/// What this device has of its sign-in.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Local {
    Held,
    /// Signed in as far as the app knows, but the store has no tokens: they
    /// went when Twitch refused them.
    Lost,
    SignedOut,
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
            if let Some(dir) = &self.dir {
                let _ = std::fs::write(dir.join(PAIR_KEY_FILE), key_mark(&key));
            }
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
pub struct TwitchFamily {
    catalog: Arc<Catalog>,
    auth: Option<Arc<tw::TwitchAuth>>,
    hook: Arc<Hook>,
    dir: Option<PathBuf>,
    rt: tokio::runtime::Runtime,
}

impl Drop for TwitchFamily {
    fn drop(&mut self) {
        if let Some(auth) = &self.auth {
            auth.set_token_sync(None);
        }
    }
}

fn flag(dir: Option<&Path>, name: &str) -> bool {
    dir.is_some_and(|d| d.join(name).exists())
}

impl TwitchFamily {
    /// Connects the sign-in `auth` with the family sync of `catalog`; `dir`
    /// keeps the files of the sign-in (no secrets). Without `auth` (no Twitch
    /// client id) everything is a no-op.
    ///
    /// # Errors
    ///
    /// The runtime could not be made.
    pub fn connect(
        catalog: Arc<Catalog>,
        auth: Option<Arc<tw::TwitchAuth>>,
        dir: Option<PathBuf>,
    ) -> FamilyAuthResult<TwitchFamily> {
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
            .map_err(|e| FamilyAuthError::new("storage", e.to_string()))?;
        Ok(Self {
            catalog,
            auth,
            hook,
            dir,
            rt,
        })
    }

    fn auth(&self) -> FamilyAuthResult<&Arc<tw::TwitchAuth>> {
        self.auth
            .as_ref()
            .ok_or_else(|| FamilyAuthError::new("not_configured", "no Twitch client id"))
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
    pub fn reconcile(&self) -> FamilyAuthResult<SharedState> {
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
        let local = self.local(auth);
        // BUG-045: the family is over for this device.
        if let Some(left) = self.catalog.twitch_left()? {
            self.after_family(auth, left, &local)?;
            notes.push(match left {
                Left::Removed => "left_family",
                Left::Alone => "alone",
            });
        }
        if flag(self.dir.as_deref(), OFF_FILE) {
            // "Signed out here": the family's pair is not taken.
            return Ok(self.noted(&["off_here"]));
        }
        self.settle_refused(auth);
        let has_local = auth.account().is_some();
        let planned = self.catalog.with_twitch_auth(|state, key, me| {
            let known = state.twitch_auth.contains_key(PROFILE);
            let action = key.map(|k| {
                let plan = twitch_auth::plan(state, k, PROFILE, me, has_local);
                (plan, key_mark(k), self.pair_is_known_outside(k))
            });
            (known, action)
        });
        // Background work on this device must not spend the shared pair
        // while a family shares it (`hold_shared_refresh` of the Flutter app).
        let family = matches!(planned, Some((_, Some(_))));
        self.set_flag(FAMILY_FILE, family);
        let Some((known, Some((action, key, outside)))) = planned else {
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
                let shared_under = self.pair_key();
                let known_outside = outside.then(|| auth.export()).flatten();
                let adoption = self.rt.block_on(auth.adopt(shared))?;
                match adoption {
                    tw::Adoption::Taken => notes.push("adopted"),
                    // This device refreshed and the family missed it:
                    // handed out again instead of taking the spent pair.
                    tw::Adoption::KeptLocal => notes.push("kept_newer_local"),
                    tw::Adoption::Same => {}
                }
                self.remember(Some(&user));
                self.hook.mark_active();
                if outside && adoption != tw::Adoption::Taken {
                    // Our own pair, which a removed device has opened too,
                    // under the new key: no other device rotated it.
                    // Handing it out has noted the new key: undone, so that
                    // a rotation that fails now is not forgotten.
                    self.write_file(PAIR_KEY_FILE, shared_under.as_ref().map(String::as_bytes));
                    self.rotate(auth, &key)?;
                    notes.push("rotated");
                } else {
                    self.known_under(&key);
                    self.settle_refused(auth);
                    if let Some(old) = known_outside {
                        // Mostly spent by the device that rotated; not if it
                        // was made here meanwhile, by a new sign-in.
                        self.rt.block_on(auth.retire(&old));
                    }
                }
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
            // Nothing to rotate without a pair: a device that has it does.
            Ok(Action::Rotate { .. } | Action::Nothing) if !has_local => {
                if outside && local? == Local::Lost {
                    // Refused while no round was here to see it.
                    self.taken(None, auth);
                }
            }
            Ok(Action::Rotate { epoch }) => {
                let mark = self.pair_key();
                if mark.as_ref() == Some(&key)
                    || mark.is_none() && self.rotated_epoch() == Some(epoch)
                {
                    // Rotated already, the publish did not go out.
                    self.offer_local();
                    if self.pair_key().as_ref() == Some(&key) {
                        self.known_under(&key);
                    }
                } else {
                    self.rotate(auth, &key)?;
                    notes.push("rotated");
                }
            }
            Ok(Action::Nothing) if outside => {
                self.rotate(auth, &key)?;
                notes.push("rotated");
            }
            Ok(Action::Nothing) => {
                // A sign-in made before TWI-045 goes out once.
                if !known && !flag(self.dir.as_deref(), OFFERED_FILE) {
                    self.offer_local();
                    self.set_flag(OFFERED_FILE, true);
                    notes.push("offered");
                }
                // A pair shared by a version that did not write this down.
                if self.pair_key().is_none() || self.rotated_epoch().is_some() {
                    self.known_under(&key);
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

    fn noted(&self, notes: &[&str]) -> SharedState {
        let mut state = self.state();
        state.note = (!notes.is_empty()).then(|| notes.join(","));
        state
    }

    /// The user id of [`ACCOUNT_FILE`].
    fn remembered(&self) -> Option<String> {
        let id = std::fs::read_to_string(self.dir.as_ref()?.join(ACCOUNT_FILE)).ok()?;
        let id = id.trim();
        (!id.is_empty() && id.bytes().all(|b| b.is_ascii_digit())).then(|| id.to_owned())
    }

    /// Whether there is a pair here. A store that could not be read at start
    /// (a locked keyring) looks like "signed out" to [`tw::TwitchAuth`]: it is
    /// asked again, and an error is an error, not "nothing to do" (BUG-045).
    fn local(&self, auth: &tw::TwitchAuth) -> FamilyAuthResult<Local> {
        if auth.account().is_some() {
            return Ok(Local::Held);
        }
        let Some(user) = self.remembered() else {
            return Ok(Local::SignedOut);
        };
        match self.rt.block_on(auth.restore(&user)) {
            Ok(Some(_)) => Ok(Local::Held),
            Ok(None) => Ok(Local::Lost),
            // Not readable by any version: nothing to use or to rotate.
            Err(tw::AuthError::Decode(_)) => Ok(Local::SignedOut),
            Err(e) => Err(e.into()),
        }
    }

    /// The family is over for this device ([`Left`]). Removed from it: the
    /// pair belongs to the family, and the first refresh here would throw
    /// all of its devices out, so the copy goes. The last other device was
    /// removed: nobody is left to seal a new pair for, but the one the
    /// removed device has opened is rotated all the same. What cannot be
    /// done now (no network, a locked secret store) is tried again on the
    /// next call.
    fn after_family(
        &self,
        auth: &tw::TwitchAuth,
        left: Left,
        local: &FamilyAuthResult<Local>,
    ) -> FamilyAuthResult<()> {
        let mut result = Ok(());
        match left {
            Left::Removed => {
                self.rt.block_on(auth.forget_local())?;
                if let Some(user) = self.remembered() {
                    // Also what could not be read.
                    self.rt.block_on(auth.forget_stored(&user))?;
                }
                self.remember(None);
                self.write_file(REFUSED_FILE, None);
            }
            Left::Alone => match local.clone()? {
                Local::Held => match self.rotate_pair(auth) {
                    Err(e @ tw::AuthError::ReauthRequired) => result = Err(e.into()),
                    done => done?,
                },
                Local::Lost => self.taken(None, auth),
                Local::SignedOut => {}
            },
        }
        // The next family counts its keys anew and has to be offered the
        // sign-in again.
        self.write_file(PAIR_KEY_FILE, None);
        self.write_file(ROTATED_FILE, None);
        self.set_flag(OFFERED_FILE, false);
        self.catalog.twitch_left_done()?;
        result
    }

    /// Whether a device that does not hold `key` may know this device's
    /// pair: it was last shared under an earlier key of the family, or in
    /// another family.
    fn pair_is_known_outside(&self, key: &SealKey) -> bool {
        let Some(mark) = self.pair_key() else {
            // Shared by a version that did not write it down. A family whose
            // key changed has removed a device, and the versions before this
            // one did not always notice (BUG-045).
            return key.epoch() > 1 && self.rotated_epoch() != Some(key.epoch());
        };
        match mark.rsplit_once(' ') {
            Some((family, epoch)) => {
                family != key.family() || epoch.parse::<u32>().is_ok_and(|e| e < key.epoch())
            }
            None => false,
        }
    }

    fn pair_key(&self) -> Option<String> {
        let dir = self.dir.as_ref()?;
        let text = std::fs::read_to_string(dir.join(PAIR_KEY_FILE)).ok()?;
        Some(text.trim().to_owned())
    }

    fn rotated_epoch(&self) -> Option<u32> {
        let text = std::fs::read_to_string(self.dir.as_ref()?.join(ROTATED_FILE)).ok()?;
        text.trim().parse().ok()
    }

    /// Only the holders of `key` ([`key_mark`]) know the pair from now on.
    fn known_under(&self, key: &str) {
        self.write_file(PAIR_KEY_FILE, Some(key.as_bytes()));
        self.write_file(ROTATED_FILE, None);
    }

    /// A device was revoked (BUG-045): rotate the pair once for the family
    /// key `key` ([`key_mark`]), so the refresh token the revoked device has
    /// opened is spent, and publish the new pair under that key (the hook
    /// does it). [`tw::AuthError::AwaitingSync`]: the pair is spent already,
    /// and if another device of the family did it, its pair comes with a
    /// sync round and is taken as `Adopt`.
    fn rotate(&self, auth: &tw::TwitchAuth, key: &str) -> FamilyAuthResult<()> {
        self.rotate_pair(auth)?;
        // Also when the publish did not go out: the pair is new.
        self.known_under(key);
        Ok(())
    }

    /// Rotates the pair a removed device knows and writes down who has the
    /// sign-in when it was spent already.
    fn rotate_pair(&self, auth: &tw::TwitchAuth) -> Result<(), tw::AuthError> {
        let since = auth.waiting_since();
        let rotated = self.rt.block_on(auth.rotate());
        match &rotated {
            Ok(rotation) => {
                self.old_refresh(rotation.old_refresh);
                self.settle_refused(auth);
            }
            Err(tw::AuthError::AwaitingSync) => {
                self.write_time(REFUSED_FILE, auth.waiting_since());
            }
            Err(tw::AuthError::ReauthRequired) => self.taken(since, auth),
            Err(_) => {}
        }
        rotated.map(|_| ())
    }

    /// The pair is gone, and no device of the family has a newer one: the
    /// removed device refreshed first. `since`: when Twitch first refused it.
    fn taken(&self, since: Option<u64>, auth: &tw::TwitchAuth) {
        // Seen late: the wait for the family is over.
        let since = since
            .or_else(|| self.read_time(REFUSED_FILE))
            .unwrap_or_else(|| auth.unix_now().saturating_sub(tw::PEER_GRACE.as_secs()));
        self.write_time(TAKEN_FILE, Some(since));
        self.write_file(REFUSED_FILE, None);
        self.remember(None);
    }

    /// Twitch refused the pair of this device ([`REFUSED_FILE`],
    /// [`TAKEN_FILE`]); what does the pair it has now say of that? One made
    /// before the refusal comes from the device of the family that rotated
    /// first: all is well. A later one is a new sign-in of the user, and the
    /// removed device still has the old one.
    fn settle_refused(&self, auth: &tw::TwitchAuth) {
        let refused = self.read_time(REFUSED_FILE);
        let Some(since) = refused.or_else(|| self.read_time(TAKEN_FILE)) else {
            return;
        };
        let Some(pair) = auth.export().filter(|_| auth.waiting_since().is_none()) else {
            return;
        };
        // The clocks of two devices differ a little.
        let new_sign_in = pair.obtained_at() > since + tw::PEER_GRACE.as_secs();
        self.write_time(TAKEN_FILE, new_sign_in.then_some(since));
        self.write_file(REFUSED_FILE, None);
    }

    fn read_time(&self, name: &str) -> Option<u64> {
        let text = std::fs::read_to_string(self.dir.as_ref()?.join(name)).ok()?;
        text.trim().parse().ok()
    }

    fn write_time(&self, name: &str, at: Option<u64>) {
        self.write_file(
            name,
            at.map(|t| t.to_string()).as_deref().map(str::as_bytes),
        );
    }

    fn old_refresh(&self, old: tw::OldRefresh) {
        match old {
            tw::OldRefresh::StillValid => self.set_flag(OLD_LIVE_FILE, true),
            tw::OldRefresh::Spent => self.set_flag(OLD_LIVE_FILE, false),
            tw::OldRefresh::Unknown => {}
        }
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

    /// The shared sign-in as this device sees it (no network). Not `sync`:
    /// a sync round may hold the family state through a write (BUG-735).
    pub fn state(&self) -> SharedState {
        let signed_in_here = self.auth.as_ref().is_some_and(|a| a.account().is_some());
        let read = self.catalog.with_twitch_auth(|state, key, me| {
            let account = twitch_auth::shared_account(state, PROFILE)
                .map(|a| (a.login.clone(), a.user_id.clone()));
            let mut devices: Vec<DeviceSignIn> = twitch_auth::devices(state, PROFILE)
                .into_iter()
                .map(|d| DeviceSignIn {
                    device_id: d.device,
                    active: d.active,
                })
                .collect();
            // This device knows the truth about itself.
            devices.retain(|d| d.device_id != me);
            devices.push(DeviceSignIn {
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
        let took = flag(self.dir.as_deref(), TAKEN_FILE);
        SharedState {
            login,
            user_id,
            signed_in_here,
            off_here: flag(self.dir.as_deref(), OFF_FILE),
            shared,
            devices,
            removed_device_may_sign_in: took || flag(self.dir.as_deref(), OLD_LIVE_FILE),
            removed_device_took_sign_in: took,
            note: None,
        }
    }

    /// "Sign out on this device": deletes the local copy (not revoked:
    /// the other devices keep it) and stops taking the shared sign-in
    /// until the user signs in here again.
    pub fn sign_out_here(&self) -> FamilyAuthResult<SharedState> {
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
    pub fn sign_out_device(&self, device_id: String) -> FamilyAuthResult<SharedState> {
        if self.catalog.sync_device_id().as_deref() == Some(device_id.as_str()) {
            return self.sign_out_here();
        }
        let body = twitch_auth::device_op(PROFILE, &device_id, false);
        body.validate()
            .map_err(|e| FamilyAuthError::new("sync", e.to_string()))?;
        self.catalog.record_twitch_auth(body)?;
        Ok(self.state())
    }

    /// "Sign out on all devices": revokes the token at Twitch and tells
    /// every device to delete its copy.
    pub fn sign_out_everywhere(&self) -> FamilyAuthResult<SharedState> {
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
        let revoked = self.rt.block_on(auth.sign_out_confirmed())?;
        self.remember(None);
        self.write_file(REFUSED_FILE, None);
        // Not without Twitch's word, and never a sign-in the removed device
        // has made its own ([`TAKEN_FILE`]): that is another pair.
        if revoked {
            self.set_flag(OLD_LIVE_FILE, false);
        }
        if let Some(user) = user {
            self.catalog
                .record_twitch_auth(twitch_auth::clear_op(PROFILE, &user))?;
        }
        Ok(self.state())
    }

    /// The user has disconnected Kinolune in the settings of Twitch, which
    /// ends every sign-in of the account: the warning about the removed
    /// device goes.
    pub fn removed_device_disconnected(&self) -> SharedState {
        self.set_flag(OLD_LIVE_FILE, false);
        self.write_file(TAKEN_FILE, None);
        self.write_file(REFUSED_FILE, None);
        self.state()
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeSet;
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::Duration;

    use pa_secrets::{Backend, MemoryStore, SecretKey, SecretStore, SecretString};
    use pa_twitch::testing::ManualClock;

    use super::*;

    /// Twitch's identity service with single-use refresh tokens.
    #[derive(Default)]
    struct IdState {
        next: u32,
        refresh: BTreeSet<String>,
        /// A used refresh token goes on working.
        reusable: bool,
        down: bool,
    }

    #[derive(Default)]
    struct FakeTwitch(Mutex<IdState>);

    impl FakeTwitch {
        fn answer(&self, request: &tw::HttpRequest) -> (u16, String) {
            let body = String::from_utf8(request.body.clone().unwrap_or_default()).unwrap();
            let refresh = body
                .split('&')
                .find_map(|kv| kv.strip_prefix("refresh_token="));
            let mut s = self.0.lock().unwrap();
            if request.url.ends_with("/validate") {
                let account = r#"{"client_id":"kinolunetest","login":"twitchdev",
                    "user_id":"141981764","scopes":[],"expires_in":14400}"#;
                return (200, account.to_owned());
            }
            if request.url.ends_with("/device") {
                let code = r#"{"device_code":"dc-1","user_code":"ABCDEFGH","expires_in":1800,
                    "interval":5,"verification_uri":"https://www.twitch.tv/activate"}"#;
                return (200, code.to_owned());
            }
            if !request.url.ends_with("/token") {
                return (200, "{}".to_owned());
            }
            if let Some(spent) = refresh
                && !(s.refresh.contains(spent) && (s.reusable || s.refresh.remove(spent)))
            {
                let refused = r#"{"status":400,"message":"Invalid refresh token"}"#;
                return (400, refused.to_owned());
            }
            s.next += 1;
            let pair = format!("refresh{:0>5}", s.next);
            s.refresh.insert(pair.clone());
            let access = format!("access{:0>5}", s.next);
            (
                200,
                format!(
                    r#"{{"access_token":"{access}","refresh_token":"{pair}",
                       "expires_in":14400,"scope":[],"token_type":"bearer"}}"#
                ),
            )
        }

        fn accepts(&self, refresh: &str) -> bool {
            self.0.lock().unwrap().refresh.contains(refresh)
        }

        fn set_down(&self, down: bool) {
            self.0.lock().unwrap().down = down;
        }
    }

    impl tw::Transport for FakeTwitch {
        fn send(
            &self,
            request: tw::HttpRequest,
        ) -> tw::BoxFuture<'_, Result<tw::HttpResponse, tw::TransportError>> {
            let answer = if self.0.lock().unwrap().down {
                Err(tw::TransportError("no network".to_owned()))
            } else {
                let (status, body) = self.answer(&request);
                Ok(tw::HttpResponse {
                    status,
                    headers: Vec::new(),
                    body: body.into_bytes(),
                })
            };
            Box::pin(async move { answer })
        }
    }

    /// A keyring that is locked for a while.
    #[derive(Debug)]
    struct Keyring {
        inner: MemoryStore,
        locked: AtomicBool,
    }

    impl Keyring {
        fn lock(&self, on: bool) {
            self.locked.store(on, Ordering::SeqCst);
        }

        fn open(&self) -> pa_secrets::Result<&MemoryStore> {
            if self.locked.load(Ordering::SeqCst) {
                return Err(pa_secrets::SecretError::Locked("test".to_owned()));
            }
            Ok(&self.inner)
        }
    }

    impl SecretStore for Keyring {
        fn get(&self, key: &SecretKey) -> pa_secrets::Result<Option<SecretString>> {
            self.open()?.get(key)
        }
        fn set(&self, key: &SecretKey, value: &SecretString) -> pa_secrets::Result<()> {
            self.open()?.set(key, value)
        }
        fn delete(&self, key: &SecretKey) -> pa_secrets::Result<bool> {
            self.open()?.delete(key)
        }
        fn backend(&self) -> Backend {
            self.inner.backend()
        }
    }

    /// One app: its database, its files and its secret store outlive a
    /// restart, the registers of the family do not.
    struct App {
        dir: tempfile::TempDir,
        store: Arc<Keyring>,
        twitch: Arc<FakeTwitch>,
        clock: Arc<ManualClock>,
        name: &'static str,
        sync: Option<TwitchFamily>,
    }

    impl App {
        fn new(name: &'static str, twitch: &Arc<FakeTwitch>, clock: &Arc<ManualClock>) -> Self {
            let mut app = Self {
                dir: tempfile::tempdir().unwrap(),
                store: Arc::new(Keyring {
                    inner: MemoryStore::new(),
                    locked: AtomicBool::new(false),
                }),
                twitch: twitch.clone(),
                clock: clock.clone(),
                name,
                sync: None,
            };
            app.start();
            app
        }

        fn start(&mut self) {
            self.sync = None;
            let catalog = Arc::new(Catalog::open(self.dir.path().join("library.db")).unwrap());
            let mut config = tw::AuthConfig::new(tw::ClientId::new("kinolunetest").unwrap());
            config.id_base_url = "https://id.example.test/oauth2".to_owned();
            let auth = Arc::new(tw::TwitchAuth::with_clock(
                config,
                self.twitch.clone(),
                self.clock.clone(),
                self.store.clone(),
            ));
            let dir = self.dir.path().to_path_buf();
            let sync = TwitchFamily::connect(catalog, Some(auth), Some(dir)).unwrap();
            if let Ok(user) = std::fs::read_to_string(self.dir.path().join(ACCOUNT_FILE)) {
                let auth = sync.auth.clone().unwrap();
                // As the apps do: an error looks like "signed out".
                let _ = sync.rt.block_on(auth.restore(&user));
            }
            self.sync = Some(sync);
        }

        fn sync(&self) -> &TwitchFamily {
            self.sync.as_ref().unwrap()
        }

        fn family(&self, epoch: u32) {
            let catalog = &self.sync().catalog;
            catalog.enable_sync(self.name).unwrap();
            let key = SealKey::new("fam", epoch, &[u8::try_from(epoch).unwrap(); 32]);
            catalog.set_seal_key(Some(key)).unwrap();
        }

        /// What the sync service does when the family is over.
        fn left(&self, left: Left) {
            let catalog = &self.sync().catalog;
            catalog.set_seal_key(None).unwrap();
            catalog.leave_sync(Some(left)).unwrap();
        }

        fn sign_in(&self) {
            let sync = self.sync();
            let auth = sync.auth.clone().unwrap();
            sync.rt.block_on(async {
                let mut device = auth.start_device_login().await.unwrap();
                auth.poll_device_login(&mut device).await.unwrap().unwrap();
            });
        }

        fn reconcile(&self) -> FamilyAuthResult<SharedState> {
            self.sync().reconcile()
        }

        /// Hands every op of this device to `other`.
        fn send_to(&self, other: &App) {
            for op in self.sync().catalog.pending_ops(u32::MAX).unwrap() {
                other.sync().catalog.apply_remote(&op).unwrap();
            }
        }

        fn refresh_token(&self) -> Option<String> {
            let shared = self.sync().auth.as_ref()?.export()?;
            let payload = shared.to_payload().unwrap();
            let pair: serde_json::Value = serde_json::from_str(payload.expose()).unwrap();
            Some(pair["refresh_token"].as_str().unwrap().to_owned())
        }
    }

    fn world() -> (Arc<FakeTwitch>, Arc<ManualClock>) {
        (
            Arc::new(FakeTwitch::default()),
            Arc::new(ManualClock::at_unix(1_764_000_000)),
        )
    }

    /// A laptop and a phone with one sign-in; returns the refresh token the
    /// phone knows.
    fn laptop_and_phone(twitch: &Arc<FakeTwitch>, clock: &Arc<ManualClock>) -> (App, App, String) {
        let laptop = App::new("laptop", twitch, clock);
        let phone = App::new("phone", twitch, clock);
        laptop.family(1);
        phone.family(1);
        laptop.sign_in();
        laptop.reconcile().unwrap();
        laptop.send_to(&phone);
        phone.reconcile().unwrap();
        let known = phone.refresh_token().unwrap();
        assert_eq!(laptop.refresh_token().as_ref(), Some(&known), "one pair");
        assert!(twitch.accepts(&known));
        (laptop, phone, known)
    }

    #[test]
    fn removing_the_only_other_device_rotates_the_pair() {
        let (twitch, clock) = world();
        let (laptop, _phone, known) = laptop_and_phone(&twitch, &clock);
        laptop.left(Left::Alone);
        let state = laptop.reconcile().unwrap();
        assert!(!twitch.accepts(&known), "what the phone knows is spent");
        assert!(state.signed_in_here && !state.shared);
        assert!(!state.removed_device_may_sign_in);
        // Once, not on every start.
        let pair = laptop.refresh_token();
        laptop.reconcile().unwrap();
        assert_eq!(laptop.refresh_token(), pair);
    }

    #[test]
    fn a_rotation_without_network_is_not_forgotten() {
        let (twitch, clock) = world();
        let (mut laptop, _phone, known) = laptop_and_phone(&twitch, &clock);
        laptop.left(Left::Alone);
        twitch.set_down(true);
        assert_eq!(laptop.reconcile().unwrap_err().code, "network");
        // The app is closed meanwhile.
        laptop.start();
        assert!(twitch.accepts(&known));
        twitch.set_down(false);
        assert!(laptop.reconcile().unwrap().signed_in_here);
        assert!(!twitch.accepts(&known));
    }

    #[test]
    fn a_removed_device_deletes_its_copy_and_does_not_spend_the_pair() {
        let (twitch, clock) = world();
        let (laptop, mut phone, known) = laptop_and_phone(&twitch, &clock);
        phone.left(Left::Removed);
        // Also when the app was closed right after.
        phone.start();
        assert!(!phone.reconcile().unwrap().signed_in_here);
        assert_eq!(phone.refresh_token(), None);
        assert!(
            phone.store.inner.keys().is_empty(),
            "nothing in the secret store"
        );
        assert!(twitch.accepts(&known), "the family still uses it");
        assert_eq!(laptop.refresh_token(), Some(known));
        // A sign-in of its own afterwards stays.
        phone.sign_in();
        assert!(phone.reconcile().unwrap().signed_in_here);
    }

    #[test]
    fn the_removed_device_refreshed_first() {
        let (twitch, clock) = world();
        let (mut laptop, phone, _) = laptop_and_phone(&twitch, &clock);
        refresh_on(&phone);
        laptop.left(Left::Alone);
        assert_eq!(laptop.reconcile().unwrap_err().code, "awaiting_sync");
        clock.advance(tw::PEER_GRACE + Duration::from_secs(1));
        assert_eq!(laptop.reconcile().unwrap_err().code, "twitch");
        let state = laptop.reconcile().unwrap();
        assert!(!state.signed_in_here);
        assert!(state.removed_device_may_sign_in, "the user is told");
        assert!(state.removed_device_took_sign_in);

        // Signing in again and out everywhere ends this device's new pair,
        // not the one the phone has.
        clock.advance(Duration::from_secs(60));
        laptop.sign_in();
        assert!(laptop.reconcile().unwrap().removed_device_took_sign_in);
        let state = laptop.sync().sign_out_everywhere().unwrap();
        assert!(twitch.accepts(&phone.refresh_token().unwrap()));
        assert!(state.removed_device_took_sign_in);
        laptop.start();
        assert!(laptop.reconcile().unwrap().removed_device_took_sign_in);
        // Only the user knows that Kinolune is disconnected at Twitch.
        let state = laptop.sync().removed_device_disconnected();
        assert!(!state.removed_device_may_sign_in && !state.removed_device_took_sign_in);
        assert!(!laptop.reconcile().unwrap().removed_device_may_sign_in);
    }

    /// The phone refreshes the shared pair; returns the token it has then.
    fn refresh_on(phone: &App) -> String {
        let auth = phone.sync().auth.clone().unwrap();
        phone.sync().rt.block_on(auth.refresh()).unwrap();
        phone.refresh_token().unwrap()
    }

    #[test]
    fn a_locked_store_at_start_does_not_tick_the_removal_off() {
        let (twitch, clock) = world();
        let (mut laptop, mut phone, known) = laptop_and_phone(&twitch, &clock);
        for (app, left) in [(&mut phone, Left::Removed), (&mut laptop, Left::Alone)] {
            app.left(left);
            app.store.lock(true);
            app.start();
            assert_eq!(app.reconcile().unwrap_err().code, "storage");
            assert!(twitch.accepts(&known));
            // One goes on running, the other is started anew.
            app.store.lock(false);
            if left == Left::Removed {
                app.start();
            }
            app.reconcile().unwrap();
        }
        assert_eq!(phone.refresh_token(), None);
        assert!(phone.store.inner.keys().is_empty());
        assert!(!twitch.accepts(&known));
        assert!(laptop.sync().state().signed_in_here);
    }

    #[test]
    fn a_locked_store_does_not_hide_a_new_key() {
        let (twitch, clock) = world();
        let (mut laptop, _phone, known) = laptop_and_phone(&twitch, &clock);
        laptop.store.lock(true);
        laptop.start();
        laptop.family(2);
        assert_eq!(laptop.reconcile().unwrap_err().code, "storage");
        laptop.store.lock(false);
        assert!(laptop.reconcile().unwrap().signed_in_here);
        assert!(!twitch.accepts(&known));
    }

    #[test]
    fn the_removed_device_refreshed_first_and_the_family_goes_on() {
        let (twitch, clock) = world();
        let (mut laptop, phone, _) = laptop_and_phone(&twitch, &clock);
        let taken = refresh_on(&phone);
        laptop.start();
        laptop.family(2);
        // Not done: another device of the family may have been first.
        assert_eq!(laptop.reconcile().unwrap_err().code, "awaiting_sync");
        assert!(!laptop.sync().state().removed_device_may_sign_in);
        clock.advance(tw::PEER_GRACE + Duration::from_secs(1));
        assert_eq!(laptop.reconcile().unwrap_err().code, "twitch");
        let state = laptop.reconcile().unwrap();
        assert!(!state.signed_in_here && twitch.accepts(&taken));
        assert!(state.removed_device_took_sign_in, "the user is told");
    }

    #[test]
    fn a_pair_the_family_rotated_first_takes_the_warning_back() {
        let (twitch, clock) = world();
        let (laptop, tv, _) = laptop_and_phone(&twitch, &clock);
        tv.family(2);
        tv.reconcile().unwrap();
        laptop.family(2);
        assert_eq!(laptop.reconcile().unwrap_err().code, "awaiting_sync");
        // The TV is out of reach longer than this device waits.
        clock.advance(tw::PEER_GRACE + Duration::from_secs(1));
        laptop.reconcile().unwrap_err();
        assert!(laptop.sync().state().removed_device_took_sign_in);
        tv.send_to(&laptop);
        let state = laptop.reconcile().unwrap();
        assert!(state.signed_in_here && !state.removed_device_may_sign_in);
        assert_eq!(laptop.refresh_token(), tv.refresh_token());
    }

    #[test]
    fn a_sign_in_lost_between_two_rounds_is_told_too() {
        for signs_in_again in [false, true] {
            let (twitch, clock) = world();
            let (laptop, phone, _) = laptop_and_phone(&twitch, &clock);
            refresh_on(&phone);
            laptop.left(Left::Alone);
            assert_eq!(laptop.reconcile().unwrap_err().code, "awaiting_sync");
            clock.advance(tw::PEER_GRACE + Duration::from_secs(1));
            // A page of the app asks Twitch and learns it first.
            let auth = laptop.sync().auth.clone().unwrap();
            assert!(laptop.sync().rt.block_on(auth.refresh()).is_err());
            if signs_in_again {
                laptop.sign_in();
            }
            let state = laptop.reconcile().unwrap();
            assert_eq!(state.signed_in_here, signs_in_again);
            assert!(state.removed_device_took_sign_in, "{signs_in_again}");
        }
    }

    #[test]
    fn a_removal_an_older_version_missed_is_made_good_once() {
        for rotated_then in [false, true] {
            let (twitch, clock) = world();
            let (mut laptop, _phone, known) = laptop_and_phone(&twitch, &clock);
            // What that version left: no key of the pair, only the epoch it
            // rotated for, if it did.
            std::fs::remove_file(laptop.dir.path().join(PAIR_KEY_FILE)).unwrap();
            if rotated_then {
                std::fs::write(laptop.dir.path().join(ROTATED_FILE), "2").unwrap();
            }
            laptop.start();
            laptop.family(2);
            laptop.reconcile().unwrap();
            assert_eq!(twitch.accepts(&known), rotated_then);
            assert!(!laptop.dir.path().join(ROTATED_FILE).exists());
            let pair = laptop.refresh_token();
            laptop.start();
            laptop.family(2);
            laptop.reconcile().unwrap();
            assert_eq!(laptop.refresh_token(), pair, "once");
        }
    }

    #[test]
    fn twitch_that_keeps_the_old_token_is_reported_without_a_family() {
        let (twitch, clock) = world();
        let (laptop, _phone, _) = laptop_and_phone(&twitch, &clock);
        twitch.0.lock().unwrap().reusable = true;
        laptop.left(Left::Alone);
        let state = laptop.reconcile().unwrap();
        assert!(state.removed_device_may_sign_in && !state.removed_device_took_sign_in);
        // Twitch did not hear of the sign-out: the warning stays.
        twitch.set_down(true);
        let state = laptop.sync().sign_out_everywhere().unwrap();
        assert!(!state.signed_in_here && state.removed_device_may_sign_in);
        twitch.set_down(false);
        laptop.sign_in();
        let state = laptop.sync().sign_out_everywhere().unwrap();
        assert!(!state.removed_device_may_sign_in);
    }

    #[test]
    fn a_new_epoch_rotates_the_pair_after_a_restart() {
        let (twitch, clock) = world();
        let (mut laptop, _phone, known) = laptop_and_phone(&twitch, &clock);
        // Three devices: the family goes on with a new key. The registers
        // are empty, no other device has said anything yet.
        laptop.start();
        laptop.family(2);
        let state = laptop.reconcile().unwrap();
        assert_eq!(state.note.as_deref(), Some("rotated"));
        assert!(!twitch.accepts(&known));
        let pair = laptop.refresh_token();
        laptop.start();
        laptop.family(2);
        laptop.reconcile().unwrap();
        assert_eq!(laptop.refresh_token(), pair, "once per key");
    }

    #[test]
    fn a_pair_made_after_the_removal_under_the_old_key_is_rotated_too() {
        let (twitch, clock) = world();
        let (laptop, tv, _) = laptop_and_phone(&twitch, &clock);
        // The TV has not heard of the removal: the user signs in there anew,
        // and the removed device may still get that pair from it.
        clock.advance(Duration::from_secs(60 * 60));
        tv.sign_in();
        let made = tv.refresh_token().unwrap();
        laptop.family(2);
        laptop.reconcile().unwrap();
        tv.family(2);
        laptop.send_to(&tv);
        let state = tv.reconcile().unwrap();
        assert!(!twitch.accepts(&made));
        assert!(state.signed_in_here);
        let family = laptop.refresh_token().unwrap();
        assert_eq!(tv.refresh_token().as_ref(), Some(&family));
        assert!(twitch.accepts(&family), "the family's own pair is alive");
    }

    #[test]
    fn a_newer_pair_known_outside_is_rotated_before_it_stays() {
        let (twitch, clock) = world();
        let (laptop, tv, _) = laptop_and_phone(&twitch, &clock);
        laptop.family(2);
        laptop.reconcile().unwrap();
        // Signed in on the TV long after that, still under the old key.
        clock.advance(Duration::from_secs(60 * 60));
        tv.sign_in();
        let made = tv.refresh_token().unwrap();
        // The laptop hears of it and hands its own, older pair out again.
        tv.send_to(&laptop);
        laptop.reconcile().unwrap();
        tv.family(2);
        laptop.send_to(&tv);
        twitch.set_down(true);
        assert_eq!(tv.reconcile().unwrap_err().code, "network");
        twitch.set_down(false);
        assert!(tv.reconcile().unwrap().signed_in_here);
        assert!(!twitch.accepts(&made));
        assert!(twitch.accepts(&tv.refresh_token().unwrap()));
    }

    #[test]
    fn the_next_family_gets_the_sign_in_and_its_own_rotations() {
        let (twitch, clock) = world();
        let (laptop, _phone, _) = laptop_and_phone(&twitch, &clock);
        laptop.family(2);
        laptop.reconcile().unwrap();
        laptop.left(Left::Alone);
        laptop.reconcile().unwrap();
        // Another family counts its keys from one again.
        let catalog = &laptop.sync().catalog;
        catalog.enable_sync("laptop").unwrap();
        let key = |epoch| SealKey::new("fam-b", epoch, &[9; 32]);
        catalog.set_seal_key(Some(key(1))).unwrap();
        laptop.reconcile().unwrap();
        let tv = App::new("tv", &twitch, &clock);
        tv.sync().catalog.enable_sync("tv").unwrap();
        tv.sync().catalog.set_seal_key(Some(key(1))).unwrap();
        laptop.send_to(&tv);
        assert!(tv.reconcile().unwrap().signed_in_here);
        let known = tv.refresh_token().unwrap();
        catalog.set_seal_key(Some(key(2))).unwrap();
        laptop.reconcile().unwrap();
        assert!(!twitch.accepts(&known));
    }

    /// BUG-908: what came while nobody took it (the app was closed, or its
    /// version did not know how) is sent by no device again.
    #[test]
    fn a_sign_in_that_came_before_a_restart_is_taken() {
        let (twitch, clock) = world();
        let laptop = App::new("laptop", &twitch, &clock);
        let mut tv = App::new("tv", &twitch, &clock);
        laptop.family(1);
        tv.family(1);
        laptop.sign_in();
        laptop.reconcile().unwrap();
        laptop.send_to(&tv);
        tv.start();
        tv.family(1);
        assert!(tv.reconcile().unwrap().signed_in_here);
        assert_eq!(tv.refresh_token(), laptop.refresh_token());

        // Signed out on the TV: it stays so, and the laptop keeps its own.
        tv.sync().sign_out_here().unwrap();
        tv.start();
        tv.family(1);
        assert!(!tv.reconcile().unwrap().signed_in_here);
        tv.send_to(&laptop);
        assert!(laptop.reconcile().unwrap().signed_in_here);
    }
}
