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
pub use pa_sources::pa_cloud::kinolune::{Changed, ChangedFile};
use pa_sources::pa_cloud::kinolune::{KinoluneSyncFs, SyncCache};
use pa_sync::folder::CloudPeer;

use crate::{Catalog, CloudSyncStatus, Error};

/// The account of a round: the backend and a `sync` service token the app
/// got for `account_id`. Requests are signed by the device's key in `store`.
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

/// Cloud sync of one library.
#[derive(Debug)]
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
        let cache = {
            let owner = format!("{} {}", access.base_url, access.account_id);
            let mut kept = self.cache.lock().unwrap_or_else(PoisonError::into_inner);
            if kept.0 != owner {
                *kept = (owner, SyncCache::default());
            }
            kept.1.clone()
        };
        let auth = CloudAuth {
            store: access.store,
            account_id: access.account_id,
            token: access.service_token,
        };
        let fs = KinoluneSyncFs::with_cache(access.base_url, Arc::new(auth), cache.clone())
            .heard(access.heard)
            .changed(access.changed);
        // A change from here on is for the next round: announced again.
        self.pending.store(false, Ordering::Release);
        // SYNC-022: devices that never share a network hear of each other
        // here.
        catalog.exchange_family_mail(
            peer.device_id(),
            &fs,
            &mut |text| self.take_mail(peer, text),
            &mut || peer.family_mail(),
        );
        let trust = peer.folder_trust();
        let mut run = catalog.run_cloud_sync(peer.device_id(), trust.as_deref(), &fs)?;
        if run.status.last_error.is_none() {
            fs.done();
        }
        run.status.retry_after_ms = cache
            .busy_for()
            .map(|d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX).max(1));
        if run.changed > 0 {
            peer.library_changed();
        }
        Ok(run.status)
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
