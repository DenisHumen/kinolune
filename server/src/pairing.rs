// SPDX-License-Identifier: MPL-2.0
//! The server's place in the device family (SYNC-005, `pa-pairing`).
//!
//! On first start the server founds a family: its device id is the hub id,
//! its keys and the family key go into an encrypted secrets file in the
//! data directory (`pa_secrets::EncryptedFileStore`; a headless server has no
//! OS keychain), the roster into [`ROSTER_FILE`]. The key of that file can
//! live outside the data directory ([`open_secrets`], BUG-044).
//!
//! - **Pairing:** an administrator asks for a code
//!   (`POST /api/v1/pair/invite`, SRV-003 [`crate::auth`]); a new device connects to the WebSocket
//!   [`PAIR_PATH`] and runs SPAKE2 with the code. The invitation allows
//!   [`pa_pairing::pair::MAX_ATTEMPTS`] attempts within five minutes and is
//!   consumed by a successful pairing.
//! - **Authentication:** the sync hub checks `hello.nonce` + `auth` of every
//!   device against the roster ([`Pairing::verify`]).
//! - **Revocation:** `DELETE /api/v1/devices/{id}` (an administrator) or a
//!   `family` update from another member revokes a device: its connections
//!   are closed with `unauthorized`, its sessions end (SRV-003), the family
//!   key rotates, and connected members get the new roster and key.

mod account;

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use axum::extract::ws::{Message as WsMessage, WebSocket};
use pa_pairing::account::is_account;
use pa_pairing::pair::{Invitation, Inviter, Joiner, PairMessage, code};
use pa_pairing::{Device, DeviceIdentity, DeviceKind, Family, FamilyUpdate};
use pa_secrets::{EncryptedFileStore, SecretKey, SecretStore, SecretString};
use pa_sync::lan::join::{AccountKey, JoinAsk};
use serde::{Deserialize, Serialize};
use tokio::sync::broadcast;

pub(crate) use account::AccountDevice;

use crate::Error;
use crate::config::{ENV_SECRETS_KEY_FILE, SecretsConfig};

/// Roster (trust store) file inside the data directory.
pub const ROSTER_FILE: &str = "devices.json";
/// WebSocket endpoint for pairing a new device.
pub const PAIR_PATH: &str = "/api/v1/pair";
/// WebSocket endpoint where the server joins the family of the device that
/// calls (SYNC-023).
pub const PAIR_JOIN_PATH: &str = "/api/v1/pair/join";
/// Name of the server in device lists.
pub const SERVER_NAME: &str = "Kinolune server";

/// `pair.error` of a server with devices of its own, asked to join another
/// family (`pa_sync::lan::server::IN_USE`).
const IN_USE: &str = "pair.in_use";

/// How long a pairing peer may take for each step.
const STEP_TIMEOUT: Duration = Duration::from_secs(30);

/// A change of the family for live sync connections.
#[derive(Debug, Clone)]
pub(crate) enum FamilyEvent {
    /// Devices revoked: their connections close.
    Revoked(Vec<String>),
    /// The roster or the key changed: members get a fresh `family` update.
    Changed,
}

/// What `POST /api/v1/pair/invite` returns.
#[derive(Debug, Clone, Serialize)]
pub struct Invite {
    /// The code to type on the new device.
    pub code: String,
    /// QR payload (`projectalpha://pair?…`) with the same code.
    pub qr: String,
    /// When the invitation expires, Unix ms.
    pub expires_ms: u64,
}

/// An open invitation.
struct Open {
    invitation: Invitation,
    /// The one device let in by a tap (SUB-044), with its key: the code of
    /// such an invitation is no secret.
    only: Option<(String, [u8; 32])>,
}

/// Name of the secret with the [`AccountMark`]s.
const MARKS_SECRET: &str = "account-marks";
/// A device not heard of for so long takes its key with it.
const MARK_TTL_MS: u64 = 30 * 24 * 60 * 60 * 1000;
/// A key heard again is written down at most this often.
const MARK_NOTED_MS: u64 = 24 * 60 * 60 * 1000;

/// What recognises new devices of one person: `AccountKey` in hex.
#[derive(Clone, Serialize, Deserialize)]
struct AccountMark {
    key: String,
    /// When the device last told, Unix ms.
    seen_ms: u64,
}

struct Inner {
    store: Arc<dyn SecretStore>,
    roster_path: PathBuf,
    family: Mutex<Family>,
    invitation: Mutex<Option<Open>>,
    /// Keys of the accounts of the family's people (SUB-044), by the device
    /// that told; in the secrets file, too.
    marks: Mutex<BTreeMap<String, AccountMark>>,
    /// Where devices reach the server, for the QR code.
    addr: Option<String>,
    /// TLS fingerprint for the QR code (SRV-004); set once TLS is ready.
    fingerprint: std::sync::OnceLock<String>,
    events: broadcast::Sender<FamilyEvent>,
}

/// The family of the server; cheap to clone.
#[derive(Clone)]
pub struct Pairing {
    inner: Arc<Inner>,
}

fn marks_secret() -> SecretKey {
    SecretKey::new(MARKS_SECRET).expect("a valid secret name")
}

fn now_ms() -> u64 {
    u64::try_from(crate::sync::now_ms()).unwrap_or(0)
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// Opens the server's encrypted secrets file in `data_dir`: with the
/// separate key of `secrets.key_file` when set (moving a store that has its
/// key next to it, BUG-044), else with the key next to the secrets. Warns
/// when a copy of the data directory alone would open the secrets (no
/// separate key and no machine id, as in Docker). Blocking.
pub fn open_secrets(data_dir: &Path, secrets: &SecretsConfig) -> Result<EncryptedFileStore, Error> {
    let err = |e: pa_secrets::SecretError| Error::Pairing {
        path: data_dir.to_owned(),
        source: pa_pairing::Error::from(e),
    };
    if let Some(key_file) = &secrets.key_file
        && secrets.create_key_file
        && create_key_file(key_file).map_err(|e| {
            Error::Config(format!(
                "{}: cannot make the secrets key: {e}",
                key_file.display()
            ))
        })?
    {
        tracing::info!(
            key_file = %key_file.display(),
            "secrets: made a new key file; back it up apart from the data"
        );
    }
    let store = match &secrets.key_file {
        Some(key_file) => {
            let store = EncryptedFileStore::open_with_key_file(data_dir, key_file).map_err(err)?;
            if store.migrated() {
                tracing::info!(
                    key_file = %key_file.display(),
                    "secrets: moved to the separate key file; the key in the data directory is deleted"
                );
            }
            store
        }
        None => EncryptedFileStore::open(data_dir).map_err(|e| match e {
            pa_secrets::SecretError::KeyNeeded => Error::Config(format!(
                "{}: the secrets file needs its key file; set {ENV_SECRETS_KEY_FILE} \
                 (or [secrets] key_file) to the file it was made with",
                data_dir.join(pa_secrets::SECRETS_FILE).display()
            )),
            e => err(e),
        })?,
    };
    if secrets.key_file.is_none()
        && std::env::var_os(crate::config::ENV_CREDENTIALS_DIRECTORY).is_some()
    {
        tracing::warn!(
            credential = crate::config::CREDENTIAL_SECRETS_KEY,
            "secrets: systemd passes credentials, but none with the secrets key; \
             the key stays in the data directory"
        );
    }
    if !store.protected_from_copies() {
        tracing::warn!(
            "secrets: the key lies next to the secrets and there is no /etc/machine-id, so a \
             copy of the data directory (a backup, a Docker volume) opens the token signing key \
             and the family keys; give the key separately with {ENV_SECRETS_KEY_FILE} \
             (a Docker secret, packaging/server/README.md)"
        );
    }
    Ok(store)
}

/// Writes a random key (64 hex digits) to `path` when it does not exist,
/// readable by this user only. `Ok(false)`: the file was already there (it is
/// never replaced: the secrets cannot be opened without the old key).
fn create_key_file(path: &Path) -> std::io::Result<bool> {
    use std::io::Write as _;
    if std::fs::symlink_metadata(path).is_ok() {
        return Ok(false);
    }
    let mut key = [0u8; 32];
    getrandom::fill(&mut key).map_err(std::io::Error::other)?;
    let mut hex = String::with_capacity(65);
    for b in key {
        hex.push(char::from_digit(u32::from(b >> 4), 16).unwrap_or('0'));
        hex.push(char::from_digit(u32::from(b & 0xf), 16).unwrap_or('0'));
    }
    hex.push('\n');
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut file = match options.open(path) {
        Ok(file) => file,
        // Another start made it first: use theirs.
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => return Ok(false),
        Err(e) => return Err(e),
    };
    file.write_all(hex.as_bytes())?;
    file.sync_all()?;
    Ok(true)
}

impl Pairing {
    /// Loads the family from `data_dir` or founds a new one with the server
    /// as `device_id`. `addr` goes into QR codes; the secrets file opens with
    /// the key of `secrets` ([`open_secrets`]). Blocking.
    pub fn open(
        data_dir: &Path,
        device_id: &str,
        addr: Option<String>,
        secrets: &SecretsConfig,
    ) -> Result<Self, Error> {
        let err = |source| Error::Pairing {
            path: data_dir.to_owned(),
            source,
        };
        let store: Arc<dyn SecretStore> = Arc::new(open_secrets(data_dir, secrets)?);
        let roster_path = data_dir.join(ROSTER_FILE);
        if Family::finish_switch(store.as_ref(), &roster_path).map_err(err)? {
            tracing::info!("pairing: finished joining the family of a device");
        }
        let family = match Family::load(store.as_ref(), &roster_path).map_err(err)? {
            Some(family) => family,
            None => {
                let identity =
                    DeviceIdentity::load_or_create(store.as_ref(), device_id).map_err(err)?;
                let family = Family::found(identity, SERVER_NAME, DeviceKind::Server, now_ms())
                    .map_err(err)?;
                family.save(store.as_ref(), &roster_path).map_err(err)?;
                tracing::info!(family = family.family_id(), "founded a device family");
                family
            }
        };
        let (events, _) = broadcast::channel(64);
        let marks = store
            .get(&marks_secret())
            .map_err(|e| err(pa_pairing::Error::from(e)))?
            .and_then(|text| serde_json::from_str(text.expose()).ok())
            .unwrap_or_default();
        Ok(Self {
            inner: Arc::new(Inner {
                store,
                roster_path,
                family: Mutex::new(family),
                invitation: Mutex::new(None),
                marks: Mutex::new(marks),
                addr,
                fingerprint: std::sync::OnceLock::new(),
                events,
            }),
        })
    }

    /// The nonce of the hub's `hello`: names the TLS certificate, so a
    /// device that found this server by itself can check it (SYNC-023).
    pub(crate) fn nonce(&self) -> Result<String, pa_pairing::Error> {
        match self.inner.fingerprint.get() {
            Some(fp) => pa_pairing::auth::bound_nonce(fp),
            None => pa_pairing::auth::nonce(),
        }
    }

    /// Family id.
    pub fn family_id(&self) -> String {
        self.family().family_id().to_owned()
    }

    /// Fingerprint of the server's key, to compare on the new device.
    pub fn fingerprint(&self) -> String {
        self.family().identity().public().fingerprint()
    }

    /// Device id of the server in the family (= the hub id).
    pub fn device_id(&self) -> String {
        self.family().identity().device_id().to_owned()
    }

    /// Whether `device_id` is a member that is not revoked.
    pub fn is_active(&self, device_id: &str) -> bool {
        self.family().authorize(device_id).is_ok()
    }

    /// The encrypted secrets file of the server (the token signing key of
    /// SRV-003 lives next to the device keys).
    pub(crate) fn secrets(&self) -> Arc<dyn SecretStore> {
        Arc::clone(&self.inner.store)
    }

    fn family(&self) -> MutexGuard<'_, Family> {
        lock(&self.inner.family)
    }

    pub(crate) fn events(&self) -> broadcast::Receiver<FamilyEvent> {
        self.inner.events.subscribe()
    }

    fn save(&self, family: &Family) {
        if let Err(e) = family.save(self.inner.store.as_ref(), &self.inner.roster_path) {
            tracing::error!(error = %e, "pairing: family not saved");
        }
    }

    /// Puts the server TLS fingerprint (`sha256:<hex>`) into QR codes, so
    /// a joining device pins it right away. Only the first call counts.
    pub fn set_fingerprint(&self, fingerprint: String) {
        let _ = self.inner.fingerprint.set(fingerprint);
    }

    /// Fingerprint of the server's TLS certificate (`sha256:…`); `None`
    /// with TLS off.
    pub fn tls_fingerprint(&self) -> Option<String> {
        self.inner.fingerprint.get().cloned()
    }

    /// A new invitation, replacing an open one: a 6-digit code, or with
    /// `long` a 128-bit code for a QR code only.
    pub fn invite(&self, long: bool) -> Result<Invite, pa_pairing::Error> {
        let now = now_ms();
        let invitation = if long {
            Invitation::long(now)?
        } else {
            Invitation::digits(now)?
        };
        let keys = self.family().identity().public();
        let invite = Invite {
            code: invitation.code().expose().to_owned(),
            qr: invitation.qr(
                &keys,
                self.inner.addr.as_deref(),
                self.inner.fingerprint.get().map(String::as_str),
            ),
            expires_ms: invitation.expires_ms(),
        };
        *lock(&self.inner.invitation) = Some(Open {
            invitation,
            only: None,
        });
        tracing::info!("pairing: invitation opened");
        Ok(invite)
    }

    /// Lets in the device of `ask` and no other (SUB-044): a tap allowed it.
    /// Replaces an open invitation. `false`: nobody could have compared the
    /// pictures yet.
    pub(crate) fn invite_device(&self, ask: &JoinAsk) -> bool {
        let Some(code) = ask.code() else {
            return false;
        };
        *lock(&self.inner.invitation) = Some(Open {
            invitation: Invitation::with_code(code, now_ms()),
            only: Some((ask.device_id.clone(), ask.key)),
        });
        tracing::info!(device = ask.device_id, "pairing: a new device was let in");
        true
    }

    /// Whether the invitation for `device` alone is still open.
    pub(crate) fn invites(&self, device: &str) -> bool {
        lock(&self.inner.invitation).as_ref().is_some_and(|open| {
            open.only.as_ref().is_some_and(|(id, _)| id == device)
                && open.invitation.is_open(now_ms())
        })
    }

    /// The secret of the answers to join requests: every member of the
    /// family answers alike.
    pub(crate) fn join_secret(&self) -> [u8; 32] {
        *self.family().key().expose()
    }

    /// `device` says who is signed in on it: the key of the account's marks,
    /// or nobody (SUB-044). Blocking (saves).
    pub(crate) fn set_account_mark(&self, device: &str, key: Option<&str>) {
        let key = key.and_then(AccountKey::from_hex).map(|k| k.to_hex());
        // A device removed meanwhile leaves nothing.
        let key = key.filter(|_| self.is_active(device));
        let now = now_ms();
        self.change_marks(|marks| match key {
            None => marks.remove(device).is_some(),
            Some(key) => {
                let old = marks.get(device);
                let same = old
                    .is_some_and(|m| m.key == key && m.seen_ms.saturating_add(MARK_NOTED_MS) > now);
                if !same {
                    marks.insert(device.to_owned(), AccountMark { key, seen_ms: now });
                }
                !same
            }
        });
    }

    /// The keys of the accounts of the family's people, each once.
    pub(crate) fn account_marks(&self) -> Vec<AccountKey> {
        let old = now_ms().saturating_sub(MARK_TTL_MS);
        self.change_marks(|marks| {
            let before = marks.len();
            marks.retain(|_, m| m.seen_ms > old);
            marks.len() != before
        });
        let marks = lock(&self.inner.marks);
        let keys: BTreeSet<&str> = marks.values().map(|m| m.key.as_str()).collect();
        keys.into_iter().filter_map(AccountKey::from_hex).collect()
    }

    /// Forgets the keys of devices that are in the family no more: its
    /// people may be others now.
    fn forget_marks_of_strangers(&self) {
        let here: BTreeSet<String> = {
            let family = self.family();
            let active = family.roster().active();
            active.map(|m| m.device_id.clone()).collect()
        };
        self.change_marks(|marks| {
            let before = marks.len();
            marks.retain(|device, _| here.contains(device));
            marks.len() != before
        });
    }

    /// Changes the keys and saves them if `change` says so.
    fn change_marks(&self, change: impl FnOnce(&mut BTreeMap<String, AccountMark>) -> bool) {
        let mut marks = lock(&self.inner.marks);
        if !change(&mut marks) {
            return;
        }
        let saved = if marks.is_empty() {
            self.inner.store.delete(&marks_secret()).map(|_| ())
        } else {
            serde_json::to_string(&*marks).map_or(Ok(()), |text| {
                self.inner
                    .store
                    .set(&marks_secret(), &SecretString::new(text))
            })
        };
        if let Err(e) = saved {
            tracing::warn!(error = %e, "pairing: account marks not saved");
        }
    }

    /// The device list, newest first; the owner's account in the family is
    /// none (SUB-044).
    pub fn devices(&self) -> Vec<Device> {
        let mut all = self.family().roster().devices();
        all.retain(|d| !is_account(&d.device_id));
        all
    }

    /// Revokes `device_id`, rotates the family key, closes the device's
    /// connections and sends the others the new key. The device may have kept
    /// the keys of the account (SUB-044): they let nobody in any more, and a
    /// device that is signed in leaves new ones. Blocking (saves).
    pub fn revoke(&self, device_id: &str) -> Result<(), pa_pairing::Error> {
        {
            let mut family = self.family();
            family.revoke(device_id, now_ms())?;
            if let Err(e) = family.drop_account(now_ms()) {
                tracing::error!(error = %e, "pairing: the account stays in the family");
            }
            self.save(&family);
        }
        self.set_account_mark(device_id, None);
        tracing::info!(device = device_id, "pairing: device revoked");
        let _ = self
            .inner
            .events
            .send(FamilyEvent::Revoked(vec![device_id.to_owned()]));
        let _ = self.inner.events.send(FamilyEvent::Changed);
        Ok(())
    }

    /// Whether a new device that signs in to the account of the family gets
    /// in by itself: also when this server is not signed in (SUB-044).
    pub(crate) fn account_lets_in(&self) -> bool {
        self.family().account().is_some()
    }

    /// The account lets nobody in any more; the devices stay. A device that
    /// is still signed in opens the family to it again. Blocking (saves).
    pub(crate) fn close_account(&self) -> Result<(), pa_pairing::Error> {
        {
            let mut family = self.family();
            if !family.drop_account(now_ms())? {
                return Ok(());
            }
            self.save(&family);
        }
        tracing::info!("pairing: the account lets nobody in any more");
        let _ = self.inner.events.send(FamilyEvent::Changed);
        Ok(())
    }

    /// Our `hello`'s answer: `auth.sig` for the device `peer` that sent
    /// `peer_nonce`.
    pub(crate) fn prove(&self, peer: &str, own_nonce: &str, peer_nonce: &str) -> String {
        pa_pairing::auth::prove(self.family().identity(), peer, own_nonce, peer_nonce)
    }

    /// Checks the `auth.sig` of `device`.
    pub(crate) fn verify(
        &self,
        device: &str,
        device_nonce: &str,
        own_nonce: &str,
        sig: &str,
    ) -> Result<(), pa_pairing::Error> {
        let family = self.family();
        let me = family.identity().device_id().to_owned();
        pa_pairing::auth::verify(family.roster(), device, &me, device_nonce, own_nonce, sig)
            .map(|_| ())
    }

    /// The `family` text for `device` that was removed and has signed as in
    /// [`verify`](Self::verify) with its old keys (BUG-641).
    pub(crate) fn removal_notice(
        &self,
        device: &str,
        device_nonce: &str,
        own_nonce: &str,
        sig: &str,
    ) -> Option<String> {
        let family = self.family();
        let me = family.identity().device_id();
        pa_pairing::auth::verify_removed(family.roster(), device, me, device_nonce, own_nonce, sig)
            .then(|| family.removal_notice(device))?
            .map(|u| u.to_json())
    }

    /// The same for a device that is connected and has proved who it is.
    pub(crate) fn removed(&self, device: &str) -> Option<String> {
        self.family().removal_notice(device).map(|u| u.to_json())
    }

    /// The signature that goes with a sign-in `challenge`: it is of this
    /// server, behind this certificate. `None` without TLS.
    pub(crate) fn prove_challenge(&self, challenge: &str) -> Option<String> {
        let fingerprint = self.tls_fingerprint()?;
        Some(pa_pairing::auth::prove_challenge(
            self.family().identity(),
            challenge,
            &fingerprint,
        ))
    }

    /// Checks the sign-in of `device` as the account `user`: signed for this
    /// server, its own certificate and this account, so that no other server
    /// can pass it on. For a device this server has not heard of yet
    /// `family` is the family's device list as the device knows it (JSON of
    /// [`pa_pairing::Roster`]). Every record in it is signed by a member, so
    /// the device proves that the family let it in; a device revoked here
    /// stays revoked. The list is taken over only when the proof holds and
    /// `allowed` says that this account lets devices in: whoever cannot sign
    /// in changes nothing here. Blocking (saves).
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn verify_account(
        &self,
        device: &str,
        device_nonce: &str,
        own_nonce: &str,
        sig: &str,
        user: &str,
        family: Option<&str>,
        allowed: bool,
    ) -> Result<(), pa_pairing::Error> {
        let fingerprint = self
            .tls_fingerprint()
            .ok_or(pa_pairing::Error::Invalid("no certificate"))?;
        let me = self.family().identity().device_id().to_owned();
        let sign_in = pa_pairing::auth::AccountSignIn {
            device_id: device,
            server_id: &me,
            nonce: device_nonce,
            challenge: own_nonce,
            fingerprint: &fingerprint,
            user,
        };
        let known = sign_in.verify(self.family().roster(), sig).map(|_| ());
        let (Err(pa_pairing::Error::Unknown(_)), Some(list)) = (&known, family) else {
            return known;
        };
        let update = FamilyUpdate {
            roster: pa_pairing::Roster::from_json(list)?,
            key: None,
        };
        let mut copy = self.family().duplicate();
        copy.apply_update(&update)?;
        sign_in.verify(copy.roster(), sig)?;
        if allowed {
            self.take_update(device, &update);
        }
        Ok(())
    }

    /// The `family` update for a paired `device`, as JSON text.
    pub(crate) fn update_for(&self, device: &str) -> Option<String> {
        match self.family().update_for(device) {
            Ok(update) => Some(update.to_json()),
            Err(e) => {
                tracing::debug!(device, error = %e, "pairing: no family update");
                None
            }
        }
    }

    /// Takes over a `family` update from a member. Blocking (saves).
    pub(crate) fn apply_update(&self, from: &str, body: &str) {
        let update = match FamilyUpdate::from_json(body) {
            Ok(update) => update,
            Err(e) => {
                tracing::info!(device = from, error = %e, "pairing: bad family update");
                return;
            }
        };
        self.take_update(from, &update);
    }

    fn take_update(&self, from: &str, update: &FamilyUpdate) {
        let revoked_ids = |family: &Family| -> BTreeSet<String> {
            family
                .roster()
                .devices()
                .into_iter()
                .filter(|d| d.revoked_ms.is_some() && family.authorize(&d.device_id).is_err())
                .map(|d| d.device_id)
                .collect()
        };
        let (newly_revoked, changed) = {
            let mut family = self.family();
            let before = revoked_ids(&family);
            match family.apply_update(update) {
                Ok(report) => {
                    let after = revoked_ids(&family);
                    let changed = report.roster.changed() || report.key_rotated;
                    if changed {
                        self.save(&family);
                    }
                    // The revoking member rotated the key and sealed it to
                    // us in the same update.
                    (
                        after.difference(&before).cloned().collect::<Vec<_>>(),
                        changed,
                    )
                }
                Err(e) => {
                    tracing::warn!(device = from, error = %e, "pairing: family update rejected");
                    return;
                }
            }
        };
        if !newly_revoked.is_empty() {
            for device in &newly_revoked {
                self.set_account_mark(device, None);
            }
            tracing::info!(devices = ?newly_revoked, by = from, "pairing: devices revoked by a member");
            let _ = self.inner.events.send(FamilyEvent::Revoked(newly_revoked));
        }
        if changed {
            let _ = self.inner.events.send(FamilyEvent::Changed);
        }
    }

    /// Runs one pairing attempt as the inviter over `socket`.
    pub(crate) async fn serve(self, mut socket: WebSocket) {
        match self.pair(&mut socket).await {
            Ok(device) => tracing::info!(device, "pairing: device paired"),
            Err(reason) => tracing::info!(reason, "pairing: attempt failed"),
        }
        let _ = socket.send(WsMessage::Close(None)).await;
    }

    async fn pair(&self, socket: &mut WebSocket) -> Result<String, &'static str> {
        let started = {
            let mut invitation = lock(&self.inner.invitation);
            match invitation.as_mut() {
                Some(open) => Inviter::start(&mut open.invitation, now_ms())
                    .ok()
                    .map(|started| (started, open.only.clone())),
                None => None,
            }
        };
        let Some(((mut inviter, hello), only)) = started else {
            send(socket, &PairMessage::error(code::EXPIRED, None)).await;
            return Err("no open invitation");
        };
        send(socket, &hello).await;

        let msg = recv(socket).await.ok_or("no hello")?;
        if inviter.receive_hello(&msg).is_err() {
            send(socket, &PairMessage::error(code::BAD_MESSAGE, None)).await;
            return Err("bad hello");
        }
        let msg = recv(socket).await.ok_or("no intro")?;
        let request = match inviter.open_intro(&msg) {
            Ok(request) => request,
            Err(pa_pairing::Error::WrongCode) => {
                send(socket, &PairMessage::error(code::WRONG_CODE, None)).await;
                return Err("wrong code");
            }
            Err(_) => {
                send(socket, &PairMessage::error(code::BAD_MESSAGE, None)).await;
                return Err("bad intro");
            }
        };
        if only.is_some_and(|(id, key)| request.device_id != id || request.keys.sign != key) {
            send(socket, &PairMessage::error(code::DENIED, None)).await;
            return Err("not the device that was let in");
        }
        let pairing = self.clone();
        let device = request.device_id.clone();
        let welcome = tokio::task::spawn_blocking(move || {
            let mut family = pairing.family();
            let (_, welcome) = inviter.welcome(&mut family, &request, now_ms())?;
            pairing.save(&family);
            Ok::<_, pa_pairing::Error>(welcome)
        })
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
        let welcome = match welcome {
            Ok(welcome) => welcome,
            Err(e) => {
                tracing::info!(device, error = %e, "pairing: device refused");
                send(socket, &PairMessage::error(code::DENIED, None)).await;
                return Err("refused");
            }
        };
        *lock(&self.inner.invitation) = None;
        send(socket, &welcome).await;
        let _ = self.inner.events.send(FamilyEvent::Changed);
        Ok(device)
    }
}

impl Pairing {
    /// Runs one attempt of the open invitation the other way round
    /// (SYNC-023): the calling device has a family already, and this server
    /// joins it. The code proves the same as in [`Pairing::serve`]: an
    /// administrator let the device in. Only a server without devices of
    /// its own leaves its family; `theirs`, the family the device names,
    /// may be the one it is in already (the device removed the server, or
    /// never heard that it had joined).
    pub(crate) async fn serve_join(self, mut socket: WebSocket, theirs: Option<String>) {
        match self.join(&mut socket, theirs.as_deref()).await {
            Ok(family) => tracing::info!(family, "pairing: joined the family of a device"),
            Err(reason) => tracing::info!(reason, "pairing: attempt to join a family failed"),
        }
        let _ = socket.send(WsMessage::Close(None)).await;
    }

    async fn join(
        &self,
        socket: &mut WebSocket,
        theirs: Option<&str>,
    ) -> Result<String, &'static str> {
        if !may_join(&self.family(), theirs) {
            send(socket, &PairMessage::error(IN_USE, None)).await;
            return Err("the server has devices of its own");
        }
        let code = {
            let mut invitation = lock(&self.inner.invitation);
            // The code of an invitation for one device is no secret.
            invitation
                .as_mut()
                .filter(|o| o.only.is_none())
                .and_then(|open| {
                    // Counts the attempt like any other.
                    Inviter::start(&mut open.invitation, now_ms()).ok()?;
                    Some(open.invitation.code().clone())
                })
        };
        let Some(code) = code else {
            send(socket, &PairMessage::error(code::EXPIRED, None)).await;
            return Err("no open invitation");
        };
        // New keys: a family that removed this server once refuses the old
        // ones for good.
        let identity =
            DeviceIdentity::generate(self.device_id()).map_err(|_| "no keys for the server")?;
        let (mut joiner, hello) =
            Joiner::start(&identity, SERVER_NAME, DeviceKind::Server, &code, None)
                .map_err(|_| "cannot start")?;
        send(socket, &hello).await;
        let msg = recv(socket).await.ok_or("no hello")?;
        let Ok(intro) = joiner.intro(&identity, &msg) else {
            send(socket, &PairMessage::error(code::BAD_MESSAGE, None)).await;
            return Err("bad hello");
        };
        send(socket, &intro).await;
        let msg = recv(socket).await.ok_or("no welcome")?;
        let family = joiner
            .finish(&msg)
            .and_then(|joined| joined.into_family(identity));
        let Ok(family) = family else {
            send(socket, &PairMessage::error(code::BAD_MESSAGE, None)).await;
            return Err("bad welcome");
        };
        let id = family.family_id().to_owned();
        let pairing = self.clone();
        let saved = tokio::task::spawn_blocking(move || {
            let mut current = pairing.family();
            // A device may have paired meanwhile.
            if !may_join(&current, Some(family.family_id())) {
                return Err((IN_USE, "a device paired meanwhile"));
            }
            family
                .switch_to(
                    &current,
                    pairing.inner.store.as_ref(),
                    &pairing.inner.roster_path,
                )
                .map_err(|e| {
                    tracing::error!(error = %e, "pairing: family not saved");
                    (code::DENIED, "family not saved")
                })?;
            *current = family;
            Ok(())
        })
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
        if let Err((code, reason)) = saved {
            send(socket, &PairMessage::error(code, None)).await;
            return Err(reason);
        }
        *lock(&self.inner.invitation) = None;
        // Its people are not those of the family the server left.
        self.change_marks(|marks| {
            let any = !marks.is_empty();
            marks.clear();
            any
        });
        // The device takes this server in only after this word.
        send(socket, &PairMessage::Done).await;
        let _ = self.inner.events.send(FamilyEvent::Changed);
        Ok(id)
    }
}

/// Whether this server may go to the family `theirs`: it has no devices, or
/// it is in that family already.
fn may_join(current: &Family, theirs: Option<&str>) -> bool {
    let devices = current
        .roster()
        .active()
        .filter(|m| !is_account(&m.device_id))
        .count();
    devices <= 1 || theirs == Some(current.family_id())
}

async fn send(socket: &mut WebSocket, msg: &PairMessage) {
    let _ = socket.send(WsMessage::Text(msg.encode().into())).await;
}

async fn recv(socket: &mut WebSocket) -> Option<PairMessage> {
    loop {
        let msg = tokio::time::timeout(STEP_TIMEOUT, socket.recv())
            .await
            .ok()??
            .ok()?;
        match msg {
            WsMessage::Text(text) => return PairMessage::decode(text.as_str()).ok(),
            WsMessage::Close(_) => return None,
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// SUB-044: a device silent for 30 days takes its account with it, in
    /// the file, too; one key told by two devices is one.
    #[test]
    fn account_marks_run_out() {
        let tmp = tempfile::tempdir().unwrap();
        let open = || Pairing::open(tmp.path(), "server", None, &SecretsConfig::default()).unwrap();
        let key = |b: &str| b.repeat(32);
        let now = now_ms();
        let pairing = open();
        pairing.change_marks(|marks| {
            for (device, key, seen_ms) in [
                ("phone", key("ab"), now),
                ("tablet", key("ab"), now),
                ("lost", key("cd"), now - MARK_TTL_MS - 1),
            ] {
                marks.insert(device.to_owned(), AccountMark { key, seen_ms });
            }
            true
        });
        let hex = |p: &Pairing| -> Vec<String> {
            p.account_marks().iter().map(AccountKey::to_hex).collect()
        };
        assert_eq!(hex(&pairing), [key("ab")]);
        drop(pairing);
        let pairing = open();
        assert_eq!(lock(&pairing.inner.marks).len(), 2, "gone from the file");
        assert_eq!(hex(&pairing), [key("ab")]);
        // A device outside the family tells nothing.
        pairing.set_account_mark("stranger", Some(&key("ef")));
        assert_eq!(hex(&pairing), [key("ab")]);
    }
}
