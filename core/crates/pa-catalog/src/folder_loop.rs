// SPDX-License-Identifier: MPL-2.0
//! Folder sync while an app runs (SYNC-007, SYNC-014), shared by the Flutter
//! app (`pa-frb`) and the Apple TV app (`pa-ffi`, SYNC-023): one thread with
//! the pace of [`FolderPace`].

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Weak};
use std::time::{Duration, Instant};

use pa_sync::folder::FolderPeer;
use pa_sync::hlc::system_ms;

use crate::folder_pace::{FolderPace, Step};
use crate::{Catalog, Error, FolderJournal, FolderSyncStatus};

/// The first round after start.
pub const FIRST: Duration = Duration::from_secs(3);

/// The folder sync of one library; stops when dropped.
#[derive(Debug)]
pub struct FolderSyncer {
    stop: Arc<AtomicBool>,
    pace: Arc<FolderPace>,
}

impl Drop for FolderSyncer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
    }
}

impl FolderSyncer {
    /// Rounds every second while a title plays, cheap looks every 1.5 s in
    /// front, a round every 30 s otherwise; until this is dropped or the
    /// catalog or the peer is gone.
    pub fn start<P: FolderPeer + 'static>(catalog: &Arc<Catalog>, peer: &Arc<P>) -> Self {
        let this = Self {
            stop: Arc::default(),
            pace: Arc::default(),
        };
        let (catalog, peer) = (Arc::downgrade(catalog), Arc::downgrade(peer));
        let (stop, pace) = (Arc::clone(&this.stop), Arc::clone(&this.pace));
        // Without a thread the app still syncs on its own calls.
        let _ = std::thread::Builder::new()
            .name("pa-sync-folder".into())
            .spawn(move || run(catalog, peer, &stop, &pace));
        this
    }

    /// The player's heartbeat: `playing` every second while a title plays,
    /// `false` at once on pause and stop.
    pub fn heartbeat(&self, playing: bool) {
        self.pace.heartbeat(playing, system_ms());
    }

    /// The app is in front or not, its network is metered or not.
    pub fn set_app_state(&self, foreground: bool, metered: bool) {
        self.pace.set_app_state(foreground, metered);
    }
}

/// One round of folder sync with the family's keys, fresh every time
/// (BUG-040); tells the peer when changes of other devices arrived.
pub fn folder_round(catalog: &Catalog, peer: &dyn FolderPeer) -> Result<FolderSyncStatus, Error> {
    let trust = peer.folder_trust();
    let run = catalog.run_folder_sync(peer.device_id(), trust.as_deref())?;
    if run.status.last_error.is_some() {
        // A broken connection is not kept for the next round (SYNC-014).
        catalog.forget_folder_connection();
    }
    // BUG-725: films of a ready library are no ops.
    let shown = catalog.take_ready_shown();
    if run.changed > 0 || shown {
        peer.library_changed();
    }
    Ok(run.status)
}

fn run<P: FolderPeer>(catalog: Weak<Catalog>, peer: Weak<P>, stop: &AtomicBool, pace: &FolderPace) {
    let stopped = || stop.load(Ordering::Acquire);
    let mut wait = FIRST;
    let mut last_round: Option<Instant> = None;
    let mut seen: Option<Vec<FolderJournal>> = None;
    let mut changed_at = Instant::now();
    loop {
        let woken = pace.sleep(wait, &stopped);
        if stopped() {
            return;
        }
        let (Some(catalog), Some(peer)) = (catalog.upgrade(), peer.upgrade()) else {
            return;
        };
        let (step, next) = pace.plan(last_round.map(|t| t.elapsed()), changed_at.elapsed(), woken);
        wait = next;
        let round = match step {
            Step::Round => true,
            Step::Wait => false,
            Step::Probe => {
                let now = others(catalog.folder_probe().ok().flatten(), peer.device_id());
                let changed = now.is_some() && now != seen;
                if changed {
                    changed_at = Instant::now();
                }
                changed
            }
        };
        if round {
            // SYNC-014: only rounds every second (a title plays) keep the
            // connection; the others connect anew and notice a source that
            // went away.
            catalog.keep_folder_connection(pace.is_playing(system_ms()));
            // The listing before the round: a change after it shows next time.
            seen = others(catalog.folder_probe().ok().flatten(), peer.device_id());
            // A failure is in the status the app shows; the next round retries.
            let _ = folder_round(&catalog, &*peer);
            last_round = Some(Instant::now());
        }
    }
}

/// The journals of the other devices in a probe.
fn others(entries: Option<Vec<FolderJournal>>, me: &str) -> Option<Vec<FolderJournal>> {
    entries.map(|list| {
        list.into_iter()
            .filter(|e| !e.name.starts_with(me))
            .collect()
    })
}
