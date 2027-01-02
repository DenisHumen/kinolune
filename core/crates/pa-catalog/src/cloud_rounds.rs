// SPDX-License-Identifier: MPL-2.0
//! Rounds of cloud sync while an app runs (SUB-012, SYNC-022), shared by the
//! Flutter app (`pa-frb`) and the Apple TV app (`pa-ffi`, SYNC-023): what is
//! kept between rounds and the note that a round is due. When a round runs
//! is up to the app: it has the account and its tokens.

use std::collections::HashSet;
use std::hash::{DefaultHasher, Hash as _, Hasher as _};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use pa_secrets::SecretStore;
use pa_sources::device_key::{CloudAuth, allowed_backend};
use pa_sources::pa_cloud::kinolune::{AccountKey, KinoluneSyncFs, SyncCache};
pub use pa_sources::pa_cloud::kinolune::{Changed, ChangedFile};
use pa_sync::account::{AccountLetter, AccountPeer, AccountState, AccountTie};
use pa_sync::backend::codes;
use pa_sync::folder::{CloudPeer, DIR};
use pa_vfs::{ErrorKind, Vfs, VfsError, VfsPath, VfsWrite as _};
use sha2::{Digest as _, Sha256};

use crate::cloud_sync::{MAIL_EXT, MAX_MAIL};
use crate::{Catalog, CloudSyncStatus, Error};

/// The account of a round: the backend and a `sync` service token the app
/// got for `account_id`. Requests are signed by the device's key in `store`.
#[derive(Clone)]
pub struct CloudAccess {
    pub base_url: String,
    pub account_id: String,
    pub service_token: String,
    pub store: Arc<dyn SecretStore>,
    /// The number on the open event stream when the round starts: how often
    /// the other devices wrote. Lets a round skip what did not change
    /// (BUG-246); `None` (no stream, or a fallback round) looks at all.
    pub heard: Option<i64>,
    /// The files the others wrote up to that number, when the server named
    /// them (SYNC-025): the round reads these and lists nothing.
    pub changed: Option<Changed>,
}

impl std::fmt::Debug for CloudAccess {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CloudAccess")
            .field("base_url", &self.base_url)
            .finish_non_exhaustive()
    }
}

/// All letters read at once: a cloud that gives out more gets no more memory.
const MAX_MAILS: u64 = 64 * 1024 * 1024;

fn storage(access: CloudAccess, cache: SyncCache) -> KinoluneSyncFs {
    let auth = CloudAuth {
        store: access.store,
        account_id: access.account_id,
        token: access.service_token,
    };
    KinoluneSyncFs::with_cache(access.base_url, Arc::new(auth), cache)
}

fn refused(e: VfsError) -> Error {
    Error::Sync(e.to_string())
}

/// The family the account's keys are of; the peer checks the rest.
fn family_of(text: &str) -> Option<String> {
    let all: serde_json::Value = serde_json::from_str(text).ok()?;
    Some(all.get("roster")?.get("family")?.as_str()?.to_owned())
}

/// The name of an account in [`AccountTie::account`].
fn name_of(account_id: &str) -> String {
    let digest = Sha256::digest(format!("kinolune.account-tie.v1\n{account_id}"));
    digest.iter().map(|b| format!("{b:02x}")).collect()
}

/// The letter of this device that the cloud has not taken yet.
enum Letter {
    /// Whatever waits goes on waiting.
    Kept,
    /// Only what the joining just now left: an older letter tells of keys
    /// this device does not have any more.
    Of(Option<AccountLetter>),
}

/// Notes that the family is in the cloud of `account` (BUG-724).
fn tie(
    catalog: &Catalog,
    peer: &impl AccountPeer,
    account: &str,
    settled: bool,
    letter: Letter,
) -> Result<(), Error> {
    let old = peer.account_tie();
    let moved = old.as_ref().is_some_and(|t| t.account != account);
    if moved {
        catalog.cloud_moved()?;
    }
    let kept = || old.as_ref().filter(|_| !moved)?.letter.clone();
    let new = AccountTie {
        account: account.to_owned(),
        settled,
        letter: match letter {
            Letter::Kept => kept(),
            Letter::Of(letter) => letter,
        },
    };
    if old.as_ref() == Some(&new) {
        return Ok(());
    }
    peer.tie_account(&new).map_err(Error::Sync)
}

/// This device made the account's keys: whoever signs in next finds its
/// profiles and sources.
fn made(catalog: &Catalog, state: &AccountState) -> Result<(), Error> {
    if state.others == 0 {
        // Nobody else has a profile to give.
        catalog.send_first_profile()?;
    }
    catalog.share_sources()?;
    Ok(())
}

fn write_letter(fs: &KinoluneSyncFs, letter: &AccountLetter) -> Result<(), VfsError> {
    let path = VfsPath::parse(DIR)?.join(&letter.file)?;
    let mut text = letter.text.as_bytes();
    let len = text.len() as u64;
    fs.write_file(&path, 0, &mut text, len)?;
    Ok(())
}

/// What the devices left for the account, the texts of their letters.
fn letters(fs: &KinoluneSyncFs) -> Result<Vec<String>, Error> {
    let mut out = Vec::new();
    let mut room = MAX_MAILS;
    for e in listed(fs)? {
        if !e.name.ends_with(MAIL_EXT) || e.metadata.size > MAX_MAIL {
            continue;
        }
        let Some(left) = room.checked_sub(e.metadata.size) else {
            tracing::warn!(target: "pa_catalog::cloud_sync", "too many letters");
            break;
        };
        room = left;
        let file = fs.open(&e.path).map_err(refused)?;
        let mut text = vec![0; usize::try_from(file.size()).unwrap_or_default()];
        file.read_exact_at(0, &mut text).map_err(refused)?;
        out.push(String::from_utf8_lossy(&text).into_owned());
    }
    Ok(out)
}

fn listed(fs: &KinoluneSyncFs) -> Result<Vec<pa_vfs::DirEntry>, Error> {
    match fs.list(&VfsPath::parse(DIR).map_err(refused)?) {
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(Vec::new()),
        all => all.map_err(refused),
    }
}

/// How much this family and others have in the cloud of the account.
struct Journals {
    own: u64,
    foreign: u64,
}

impl Journals {
    /// The family with the most in it is the one to leave its keys: a phone
    /// that began a family of its own by mistake must not be faster than the
    /// computer with the library.
    fn look(fs: &KinoluneSyncFs, me: &str, state: &AccountState) -> Result<Self, Error> {
        let mut all = Self { own: 0, foreign: 0 };
        for e in listed(fs)? {
            let Some(id) = e.name.strip_suffix(".jsonl") else {
                continue;
            };
            if id == me || state.devices.iter().any(|d| d == id) {
                all.own += e.metadata.size;
            } else {
                all.foreign += e.metadata.size;
            }
        }
        Ok(all)
    }
}

/// How the account and the family of this device stand after
/// [`CloudRounds::account`] (SUB-051).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AccountStep {
    /// A device that signs in gets everything; so did this one.
    Ready,
    /// This device has just joined the family of the account.
    Joined,
    /// This device has just left the keys: the next one that signs in joins.
    Created,
    /// The user's other devices were here with a version that left no keys:
    /// one of them has to be opened (and updated) once.
    Waiting,
    /// This family used the cloud before: the user is told first that the
    /// keys go there.
    Ask,
    /// The user does not want the keys there.
    Off,
    /// This device has others of its own, in another family: whether it
    /// moves is the user's to say ([`AccountWish::moves`]).
    Separate,
    /// This device was removed from the family.
    Removed,
    /// The backend does not know of it.
    Unsupported,
}

/// What the user said, for [`CloudRounds::account`].
#[derive(Debug, Clone, Copy, Default)]
pub struct AccountWish {
    /// They know that the keys go to our backend ([`AccountStep::Ask`]).
    pub agreed: bool,
    /// There are no other devices any more ([`AccountStep::Waiting`]).
    pub alone: bool,
    /// Leaves its own family for the account's ([`AccountStep::Separate`]).
    pub moves: bool,
}

/// Cloud sync of one library. [`CloudRounds::default`] hears of no changes:
/// for a home server, which only keeps up with the family
/// ([`CloudRounds::letters`]).
#[derive(Debug, Default)]
pub struct CloudRounds {
    /// A change was announced and no round ran since.
    pending: Arc<AtomicBool>,
    /// Of one backend and account.
    cache: Mutex<(String, SyncCache)>,
    /// Letters read already.
    read: Mutex<HashSet<u64>>,
    /// One round at a time: two would write the journal at the same place.
    turn: Mutex<()>,
}

impl CloudRounds {
    /// Tells `peer` ([`CloudPeer::cloud_pending`]) when the library has a
    /// change for the cloud: once until the next round starts. The note goes
    /// out on another thread: the change still holds the library.
    pub fn start<P: CloudPeer + 'static>(catalog: &Catalog, peer: &Arc<P>) -> Self {
        let pending = Arc::new(AtomicBool::new(false));
        let (tell, told) = std::sync::mpsc::channel::<()>();
        let flag = Arc::clone(&pending);
        catalog.set_on_record(pa_sync::OnRecord::new(move || {
            if !flag.swap(true, Ordering::AcqRel) {
                let _ = tell.send(());
            }
        }));
        let peer = Arc::downgrade(peer);
        // Without a thread the app still syncs every few minutes.
        let _ = std::thread::Builder::new()
            .name("pa-sync-cloud".into())
            .spawn(move || {
                while told.recv().is_ok() {
                    let Some(peer) = peer.upgrade() else { return };
                    peer.cloud_pending();
                }
            });
        Self {
            pending,
            cache: Mutex::default(),
            read: Mutex::default(),
            turn: Mutex::default(),
        }
    }

    fn cache_of(&self, access: &CloudAccess) -> SyncCache {
        let owner = format!("{} {}", access.base_url, access.account_id);
        let mut kept = self.cache.lock().unwrap_or_else(PoisonError::into_inner);
        if kept.0 != owner {
            *kept = (owner, SyncCache::default());
        }
        kept.1.clone()
    }

    /// Before the rounds, right after the sign-in and at every start: brings
    /// this device into the family of the account, or the account into the
    /// family of this device, so that whoever signs in next has everything
    /// while the others are off (SUB-051). Asks the backend nothing once that
    /// is done. Cloud sync itself is switched on elsewhere.
    pub fn account(
        &self,
        catalog: &Catalog,
        peer: &impl AccountPeer,
        access: CloudAccess,
        wish: AccountWish,
    ) -> Result<AccountStep, Error> {
        let step = self.account_step(catalog, peer, access, wish);
        match &step {
            Ok(step) => tracing::info!(target: "pa_catalog::cloud_sync", ?step, "account step"),
            Err(e) => {
                tracing::warn!(target: "pa_catalog::cloud_sync", error = %e, "account step");
            }
        }
        step
    }

    fn account_step(
        &self,
        catalog: &Catalog,
        peer: &impl AccountPeer,
        access: CloudAccess,
        wish: AccountWish,
    ) -> Result<AccountStep, Error> {
        if !allowed_backend(&access.base_url) {
            return Err(Error::Sync("the backend must be https".into()));
        }
        // Whoever keeps this device out of the cloud asks it nothing.
        if catalog.cloud_choice()? == "off" {
            return Ok(AccountStep::Off);
        }
        let _turn = self.turn.lock().unwrap_or_else(PoisonError::into_inner);
        let cache = self.cache_of(&access);
        let account = name_of(&access.account_id);
        let fs = storage(access, cache);
        let mut taken = false;
        // Another device may be at it, too: whoever is second looks again.
        for _ in 0..4 {
            let state = peer.account_state();
            if state.removed {
                return Ok(AccountStep::Removed);
            }
            // The member may be of another account, the one the user was
            // signed in to before (BUG-724).
            let known = peer.account_tie();
            let settled = known.is_some_and(|t| t.settled && t.account == account);
            if settled && state.account.is_some() && !state.stale {
                return Ok(AccountStep::Ready);
            }
            let Some(kept) = fs.account_key().map_err(refused)? else {
                tie(catalog, peer, &account, false, Letter::Kept)?;
                return Ok(AccountStep::Unsupported);
            };
            match &kept {
                AccountKey::Off => {
                    tie(catalog, peer, &account, false, Letter::Kept)?;
                    return Ok(AccountStep::Off);
                }
                AccountKey::Kept { id, text } => {
                    let replaced = state.gone.contains(id)
                        || state.stale && state.account.as_ref() == Some(id);
                    if !replaced {
                        let same = state.family.is_some() && family_of(text) == state.family;
                        if same && (taken || state.account.as_ref() == Some(id)) {
                            tie(catalog, peer, &account, true, Letter::Kept)?;
                            if taken && state.made {
                                made(catalog, &state)?;
                            }
                            return Ok(AccountStep::Ready);
                        }
                        let letters = letters(&fs)?;
                        // Whoever made the key may not know that the backend
                        // has it: its answer got lost, and no letter ever
                        // comes (BUG-724).
                        if same && peer.account_take(text, &letters).map_err(Error::Sync)? {
                            taken = true;
                            continue;
                        }
                        // Everybody left the account's family for this one,
                        // one by one: this one is it now.
                        let deserted = same
                            || state.others > 0
                                && peer.account_empty(text, &letters).map_err(Error::Sync)?;
                        if !deserted {
                            let moves = state.others == 0 || state.fresh || wish.moves;
                            if !moves {
                                return Ok(AccountStep::Separate);
                            }
                            let letter = self.join(catalog, peer, &fs, (id, text), &letters)?;
                            tie(catalog, peer, &account, true, Letter::Of(letter))?;
                            catalog.share_sources()?;
                            return Ok(AccountStep::Joined);
                        }
                    }
                }
                AccountKey::None => {
                    let used = Journals::look(&fs, peer.device_id(), &state)?;
                    if used.foreign > used.own && !wish.alone {
                        return Ok(AccountStep::Waiting);
                    }
                    // Only they were told that we cannot read the cloud. A
                    // family that never used it is as one that begins now.
                    // And the key of another account goes only when they say so.
                    let other = state.account.is_some() && !settled;
                    if (used.own > 0 || other) && !wish.agreed {
                        return Ok(AccountStep::Ask);
                    }
                }
            }
            let offer = peer.account_offer().map_err(Error::Sync)?;
            let new = AccountKey::Kept {
                id: offer.id,
                text: offer.text.to_string(),
            };
            if fs.set_account_key(&kept, &new).map_err(refused)? {
                peer.account_done().map_err(Error::Sync)?;
                tie(catalog, peer, &account, true, Letter::Kept)?;
                made(catalog, &state)?;
                return Ok(AccountStep::Created);
            }
        }
        Err(Error::Sync("the account's keys keep changing".into()))
    }

    /// Returns the letter to the others when the cloud did not take it.
    fn join(
        &self,
        catalog: &Catalog,
        peer: &impl AccountPeer,
        fs: &KinoluneSyncFs,
        (id, text): (&str, &str),
        letters: &[String],
    ) -> Result<Option<AccountLetter>, Error> {
        let told = peer.account_join(text, letters).map_err(Error::Sync)?;
        // The others hear of this device first: what it writes afterwards
        // counts for them.
        let letter = AccountLetter {
            file: format!("{id}.{}{MAIL_EXT}", peer.device_id()),
            text: told,
        };
        let waits = match write_letter(fs, &letter) {
            Ok(()) => None,
            // The subscription ended: everything can still be read, and the
            // others hear of this device once it goes on (BUG-724).
            Err(e) if e.kind() == ErrorKind::PermissionDenied => Some(letter),
            Err(e) => return Err(refused(e)),
        };
        // The fresh default profile takes the family's, not the other way.
        catalog.adopt_family_profiles()?;
        peer.account_done().map_err(Error::Sync)?;
        Ok(waits)
    }

    /// The user does not want the account's keys at the backend (`off`), or
    /// wants them again. Off: they go at once, and the family takes a new
    /// key, so that a copy opens nothing written from now on.
    pub fn account_keys(
        &self,
        catalog: &Catalog,
        peer: &impl AccountPeer,
        access: CloudAccess,
        on: bool,
    ) -> Result<AccountStep, Error> {
        if !allowed_backend(&access.base_url) {
            return Err(Error::Sync("the backend must be https".into()));
        }
        let turn = self.turn.lock().unwrap_or_else(PoisonError::into_inner);
        let account = name_of(&access.account_id);
        let fs = storage(access.clone(), self.cache_of(&access));
        for _ in 0..4 {
            let Some(kept) = fs.account_key().map_err(refused)? else {
                return Ok(AccountStep::Unsupported);
            };
            match (&kept, on) {
                (AccountKey::Off, false) => {}
                (AccountKey::Off, true) => {
                    let offer = peer.account_offer().map_err(Error::Sync)?;
                    let new = AccountKey::Kept {
                        id: offer.id,
                        text: offer.text.to_string(),
                    };
                    if !fs.set_account_key(&kept, &new).map_err(refused)? {
                        continue;
                    }
                    peer.account_done().map_err(Error::Sync)?;
                    tie(catalog, peer, &account, true, Letter::Kept)?;
                    return Ok(AccountStep::Created);
                }
                (_, true) => {
                    drop(turn);
                    let wish = AccountWish {
                        agreed: true,
                        ..AccountWish::default()
                    };
                    return self.account(catalog, peer, access, wish);
                }
                (_, false) => {
                    if !fs
                        .set_account_key(&kept, &AccountKey::Off)
                        .map_err(refused)?
                    {
                        continue;
                    }
                }
            }
            if peer.account_drop().map_err(Error::Sync)? {
                peer.account_done().map_err(Error::Sync)?;
            }
            tie(catalog, peer, &account, false, Letter::Kept)?;
            return Ok(AccountStep::Off);
        }
        Err(Error::Sync("the account's keys keep changing".into()))
    }

    /// One round. A cloud that cannot be reached or refuses is not an error:
    /// the status says why. Does nothing while cloud sync is off.
    pub fn round(
        &self,
        catalog: &Catalog,
        peer: &impl CloudPeer,
        access: CloudAccess,
    ) -> Result<CloudSyncStatus, Error> {
        if !allowed_backend(&access.base_url) {
            return Err(Error::Sync("the backend must be https".into()));
        }
        let _turn = self.turn.lock().unwrap_or_else(PoisonError::into_inner);
        let (heard, changed) = (access.heard, access.changed.clone());
        let account = name_of(&access.account_id);
        let cache = self.cache_of(&access);
        let fs = storage(access, cache.clone()).heard(heard).changed(changed);
        // A change from here on is for the next round: announced again.
        self.pending.store(false, Ordering::Release);
        let known = peer.account_tie();
        if known.as_ref().is_some_and(|t| t.account != account) {
            // BUG-724: the family is in the cloud of another account. Before
            // the account step has settled this one, the library must not go
            // there.
            return Ok(catalog.cloud_failed(codes::UNPAIRED)?.status);
        }
        if let Some(mut known) = known
            && let Some(letter) = known.letter.take()
        {
            match write_letter(&fs, &letter) {
                Ok(()) => peer.tie_account(&known).map_err(Error::Sync)?,
                Err(e) => {
                    tracing::debug!(target: "pa_catalog::cloud_sync", error = %e, "letter waits");
                }
            }
        }
        // SYNC-022: devices that never share a network hear of each other
        // here.
        catalog.exchange_family_mail(
            peer.device_id(),
            &fs,
            &mut |text| self.take_mail(peer, text),
            &mut || peer.family_mail(),
        );
        let trust = peer.folder_trust();
        let run = catalog.run_cloud_sync(peer.device_id(), trust.as_deref(), &fs);
        let mut run = run.inspect_err(
            |e| tracing::warn!(target: "pa_catalog::cloud_sync", error = %e, "cloud round"),
        )?;
        if let Some(code) = &run.status.last_error {
            tracing::info!(target: "pa_catalog::cloud_sync", code, "cloud round");
        }
        if run.status.last_error.is_none() {
            fs.done();
        }
        run.status.retry_after_ms = cache
            .busy_for()
            .map(|d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX).max(1));
        // BUG-725: films of a ready library are no ops.
        let shown = catalog.take_ready_shown();
        if run.changed > 0 || shown {
            peer.library_changed();
        }
        Ok(run.status)
    }

    /// The letters of the family alone (SUB-044): a home server hears which
    /// devices came and went, and tells of those it let in. The library does
    /// not go to the cloud.
    pub fn letters(
        &self,
        catalog: &Catalog,
        peer: &impl CloudPeer,
        access: CloudAccess,
    ) -> Result<(), Error> {
        if !allowed_backend(&access.base_url) {
            return Err(Error::Sync("the backend must be https".into()));
        }
        let _turn = self.turn.lock().unwrap_or_else(PoisonError::into_inner);
        let account = name_of(&access.account_id);
        // Of another account (BUG-724): its devices are none of theirs.
        let Some(mut known) = peer.account_tie().filter(|t| t.account == account) else {
            return Ok(());
        };
        let cache = self.cache_of(&access);
        let fs = storage(access, cache);
        if let Some(letter) = known.letter.take() {
            write_letter(&fs, &letter).map_err(refused)?;
            peer.tie_account(&known).map_err(Error::Sync)?;
        }
        catalog.set_cloud_sync(true, peer.device_id())?;
        catalog.exchange_family_mail(
            peer.device_id(),
            &fs,
            &mut |text| self.take_mail(peer, text),
            &mut || peer.family_mail(),
        );
        fs.done();
        Ok(())
    }

    /// A letter of another device, unless it was read already.
    fn take_mail(&self, peer: &impl CloudPeer, text: &str) -> Result<(), String> {
        let mut h = DefaultHasher::new();
        text.hash(&mut h);
        let seen = h.finish();
        let mut read = self.read.lock().unwrap_or_else(PoisonError::into_inner);
        if read.contains(&seen) {
            return Ok(());
        }
        // Who may be read depends on the family: after a change the old
        // letters are read again (a sender may be known now).
        if peer.take_family_mail(text)? {
            read.clear();
        }
        read.insert(seen);
        Ok(())
    }
}
