// SPDX-License-Identifier: MPL-2.0
//! Sync hub (SYNC-008): the sync protocol (`docs/api/sync-protocol.md`, §8) over
//! WebSocket at [`PATH`].
//!
//! The server is the hub for devices that know it (ADR-0004, mode B):
//!
//! - **ops** go into a SQLite journal ([`journal`], `sync.sqlite3` in the
//!   data directory), are acked with their `seq` and fanned out to the other
//!   connected devices; duplicates (the same op also arriving over P2P or a
//!   resend from an outbox) are recognised by `op_id` and get the same `seq`.
//!   Plain progress ops are also written into the server library
//!   (`pa_library::progress::apply_remote`), so the server knows where each
//!   profile stopped in its own library.
//! - **`pb.update` / `pb.takeover`** are forwarded to the other devices at
//!   once and never stored on disk. The last `pb.update` per
//!   `(profile, key)` stays in memory for [`SyncConfig::playback_ttl_secs`]
//!   and is sent to each device right after the handshake (instant resume).
//!
//! - **Authentication** (SYNC-005): the hub's `hello` carries a nonce; a
//!   device answers with `auth`, a signature of its paired device key, and
//!   the hub proves itself the same way. Unknown and revoked devices get
//!   `error{unauthorized}` and are disconnected; a device revoked while
//!   connected is disconnected at once. Paired devices get a `family`
//!   update (roster and family key) after the handshake and after every
//!   change. [`SyncConfig::require_pairing`] = false lets unpaired devices
//!   in (tests, a trusted loopback setup).
//! - **Node logs** (SYNC-017, protocol 2): the hub keeps every origin's log
//!   ([`journal`], `node_log`) and its version vector. A device of
//!   protocol 2 sends its vector in `hello.vv` and gets the entries it
//!   lacks; `op` frames carry their log place, a damaged entry is not
//!   acked and is asked for again (`want`); `vv`, `want` and `digest` run
//!   anti-entropy. Devices of protocol 1 keep the cursor path unchanged;
//!   their ops go into the hub's own log.

mod cluster;
pub mod journal;
mod materialize;
mod playback;

use std::collections::{HashMap, VecDeque};
use std::hash::{Hash, Hasher};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use axum::extract::ws::{Message as WsMessage, Utf8Bytes, WebSocket};
use pa_sync::cluster::{ClusterFrame, MemberRow, Membership};
use pa_sync::hlc::HlcClock;
use pa_sync::nodelog::{Adoption, BasePacer, Entry, Inserted, Range, VersionVector, is_run_log};
use pa_sync::op::{Op, OpBody};
use pa_sync::proto::{
    self, Ack, Auth, Change, DigestFrame, ErrorFrame, Family, Hello, Message, OpFrame, ProtoRange,
    Role, VvFrame, code,
};
use tokio::sync::{OwnedSemaphorePermit, Semaphore, broadcast, watch};

pub use crate::config::SyncConfig;
use crate::family::{self, AccountsFrame, Member};
use crate::pairing::{FamilyEvent, Pairing};
use crate::{Error, Library};
use cluster::Cluster;
use journal::{JournalError, SqliteJournal};
use playback::PlaybackCache;

/// WebSocket endpoint of the hub.
pub const PATH: &str = "/api/v1/sync";

/// Journal file inside the data directory.
pub const JOURNAL_FILE: &str = "sync.sqlite3";

/// How long a device has to send its `hello`.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
/// The hub pings idle connections this often…
const PING_INTERVAL: Duration = Duration::from_secs(30);
/// …and drops a connection that sent nothing (not even a pong) this long.
const IDLE_TIMEOUT: Duration = Duration::from_secs(90);
/// Fan-out queue per connection; a device that falls further behind gets
/// `change{head}` and pulls the ops it missed.
const FANOUT_CAPACITY: usize = 4096;

/// One frame to fan out, already encoded once for every receiver.
#[derive(Clone)]
pub(crate) struct Event {
    /// Connection that sent it (it does not get its own frame back).
    pub(crate) from: u64,
    pub(crate) frame: Utf8Bytes,
}

/// `hub_meta` key of [`Hub::replayed_rollback`].
const REPLAYED_ROLLBACK: &str = "library_rollback_replayed";

/// How long the journal is not compacted while no member confirms the time.
const UNCONFIRMED_TIME: Duration = Duration::from_secs(60 * 60);

/// `from` of the ops this server makes itself (no connection has it).
const OWN: u64 = 0;

struct Inner {
    journal: Mutex<SqliteJournal>,
    hub_id: String,
    library: Library,
    playback: Mutex<PlaybackCache>,
    /// Hashes of the last ephemeral frames ([`Hub::is_first`]).
    relayed: Mutex<VecDeque<u64>>,
    events: broadcast::Sender<Event>,
    /// Every accepted `pb.update`, for the event stream (`playback.now`,
    /// SRV-011).
    now_playing: broadcast::Sender<proto::PlaybackUpdate>,
    slots: Arc<Semaphore>,
    max_connections: u32,
    shutdown: watch::Sender<bool>,
    next_conn: std::sync::atomic::AtomicU64,
    pairing: Pairing,
    require_pairing: bool,
    /// The server family this server is in (SRV-022); replaced when the
    /// owner changes the key from an app (SRV-025).
    family: std::sync::RwLock<Option<Arc<Member>>>,
    /// Grows with every change of [`Inner::family`]: links of the old key
    /// close.
    family_epoch: watch::Sender<u64>,
    /// Counts the fixes of recognition devices sent (SRV-032).
    fixes: watch::Sender<u64>,
    /// The servers of the family and what each holds (SYNC-019). The
    /// journal is never locked while this is.
    cluster: Mutex<Cluster>,
    /// The member list as it is on disk ([`Hub::save_new_members`]).
    saved_members: Mutex<Membership>,
    /// Display name of this server, for the others.
    name: std::sync::Mutex<String>,
    /// How often the journal is compacted; zero: never.
    compact_every: Duration,
    /// How often members of the family tell what they hold.
    exchange_every: Duration,
    /// Clock of the ops this server makes itself (Media API progress).
    clock: Mutex<HlcClock>,
    /// When a peer last confirmed the time of this server, on a clock that
    /// does not jump ([`Hub::time_is_known`]).
    time_known: Mutex<Instant>,
    /// Titles whose library row could not be written (SYNC-020).
    behind: Mutex<materialize::Behind>,
}

/// The sync hub; cheap to clone.
#[derive(Clone)]
pub struct Hub {
    inner: Arc<Inner>,
}

impl Hub {
    /// A hub with the journal at `journal` that writes progress into
    /// `library`, with the device family in `data_dir` (founded on first
    /// start; `addr` goes into pairing QR codes, `secrets` says where the key
    /// of its secrets file is). Blocking (opens SQLite).
    pub fn open(
        journal: &std::path::Path,
        library: Library,
        config: &SyncConfig,
        data_dir: &std::path::Path,
        addr: Option<String>,
        secrets: &crate::config::SecretsConfig,
    ) -> Result<Self, Error> {
        let journal_path = journal.to_owned();
        let journal = SqliteJournal::open(journal).map_err(|source| Error::Sync {
            path: journal.to_owned(),
            source,
        })?;
        let hub_id = journal.hub_id().to_owned();
        let cluster = Cluster::from_json(journal.meta(cluster::META).ok().flatten().as_deref());
        let pairing = Pairing::open(data_dir, journal.hub_id(), addr, secrets)?;
        let (events, _) = broadcast::channel(FANOUT_CAPACITY);
        let max_connections = config.max_connections.max(1);
        let mut clock = HlcClock::new(hub_id).map_err(|_| Error::Sync {
            path: journal_path,
            source: JournalError::Corrupt("hub id"),
        })?;
        // The next stamp orders after everything this server has seen.
        for (_, stamp) in journal.nodes().winners() {
            let _ = clock.observe(&stamp.0, cluster_ms());
        }
        let hub = Self {
            inner: Arc::new(Inner {
                hub_id: journal.hub_id().to_owned(),
                journal: Mutex::new(journal),
                library,
                relayed: Mutex::new(VecDeque::new()),
                playback: Mutex::new(PlaybackCache::new(
                    Duration::from_secs(config.playback_ttl_secs),
                    config.playback_max_entries,
                )),
                events,
                now_playing: broadcast::channel(256).0,
                slots: Arc::new(Semaphore::new(max_connections as usize)),
                max_connections,
                shutdown: watch::channel(false).0,
                next_conn: std::sync::atomic::AtomicU64::new(1),
                pairing,
                require_pairing: config.require_pairing,
                family: std::sync::RwLock::new(None),
                family_epoch: watch::channel(0).0,
                fixes: watch::channel(0).0,
                saved_members: Mutex::new(cluster.members.clone()),
                cluster: Mutex::new(cluster),
                name: std::sync::Mutex::default(),
                compact_every: Duration::from_secs(config.compact_secs),
                exchange_every: Duration::from_secs(config.exchange_secs.max(1)),
                clock: Mutex::new(clock),
                time_known: Mutex::new(Instant::now()),
                behind: Mutex::default(),
            }),
        };
        // A crash may have come between the journal and the library.
        hub.materialize_all(true);
        Ok(hub)
    }

    // --- server family (SRV-022) ----------------------------------------------

    /// Puts this hub into a server family: members are let in with the
    /// family proof and get the accounts. Replaces the family it was in:
    /// connections of the old one close (SRV-025).
    pub fn join_family(&self, member: Arc<Member>) {
        self.set_family(Some(member));
    }

    /// Takes this hub out of its server family; members' connections
    /// close.
    pub fn leave_family(&self) {
        self.set_family(None);
    }

    fn set_family(&self, member: Option<Arc<Member>>) {
        let id = member.as_ref().map(|m| m.key().id());
        self.cluster()
            .enter(id.as_deref(), self.hub_id(), &self.name(), cluster_ms());
        self.save_cluster();
        *self
            .inner
            .family
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = member;
        self.inner.family_epoch.send_modify(|e| *e += 1);
    }

    /// The family of this server, if it is in one.
    pub fn family(&self) -> Option<Arc<Member>> {
        self.inner
            .family
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    /// Changes of the family ([`Hub::join_family`], [`Hub::leave_family`]).
    pub fn family_changes(&self) -> watch::Receiver<u64> {
        self.inner.family_epoch.subscribe()
    }

    /// Every frame fanned out from now on.
    pub(crate) fn frames(&self) -> broadcast::Receiver<Event> {
        self.inner.events.subscribe()
    }

    /// A connection id no connection has.
    pub(crate) fn next_conn_id(&self) -> u64 {
        self.inner
            .next_conn
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    }

    /// Version vector of the journal.
    pub fn vector(&self) -> VersionVector {
        self.journal().vector()
    }

    /// Everything `theirs` lacks, in the order to send it.
    pub(crate) fn catch_up(&self, theirs: &VersionVector, pacer: &mut BasePacer) -> Vec<Message> {
        self.journal().catch_up(theirs, pacer)
    }

    /// [`SyncConfig::exchange_secs`].
    pub(crate) fn exchange_every(&self) -> Duration {
        self.inner.exchange_every
    }

    // --- the servers of the family as a cluster (SYNC-019) --------------------

    /// The name the other servers show for this one: set before the family,
    /// and when the owner changes it (UI-086). Blocking (saves).
    pub fn set_name(&self, name: &str) {
        name.clone_into(
            &mut self
                .inner
                .name
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner),
        );
        if self.family().is_some() {
            self.cluster().rename(self.hub_id(), name, cluster_ms());
            self.save_cluster();
        }
    }

    fn name(&self) -> String {
        self.inner
            .name
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    fn cluster(&self) -> std::sync::MutexGuard<'_, Cluster> {
        self.inner.cluster.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Blocking.
    fn save_cluster(&self) {
        // The journal first: of two writers the later one has the newer list.
        let journal = self.journal();
        let (json, members) = {
            let cluster = self.cluster();
            (cluster.to_json(), cluster.members.clone())
        };
        match journal.set_meta(cluster::META, &json) {
            Ok(()) => *self.saved_members() = members,
            Err(e) => tracing::warn!(error = %e, "family: member list not saved"),
        }
    }

    fn saved_members(&self) -> std::sync::MutexGuard<'_, Membership> {
        self.inner
            .saved_members
            .lock()
            .unwrap_or_else(|e| e.into_inner())
    }

    /// Saves the member list if it changed, at once: a server that crashes
    /// and forgets a member drops deletions that member has not seen, and
    /// its older ops bring the deleted back (BUG-789). What the members hold
    /// may be saved later: an old acknowledgement only keeps more.
    async fn save_new_members(&self) {
        let unsaved = self.cluster().members != *self.saved_members();
        if unsaved {
            let hub = self.clone();
            tokio::task::spawn_blocking(move || hub.save_cluster())
                .await
                .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
        }
    }

    /// Devices paired with this server now.
    fn paired(&self) -> Vec<String> {
        let me = self.hub_id();
        let devices = self.pairing().devices();
        devices
            .into_iter()
            .filter(|d| d.revoked_ms.is_none() && d.device_id != me)
            .map(|d| d.device_id)
            .collect()
    }

    /// What this server holds, and by when its devices had synced.
    fn own_ack(&self) -> (VersionVector, u64) {
        let paired = self.paired();
        let j = self.journal();
        // Unreadable: nobody has synced, tombstones stay.
        (j.vector(), j.devices_synced(&paired).unwrap_or(0))
    }

    /// The frames that tell a member of the family about this server and
    /// the others.
    pub(crate) fn cluster_frames(&self) -> Vec<String> {
        let (vv, devices_ms) = self.own_ack();
        self.cluster()
            .frames(self.hub_id(), vv, devices_ms, cluster_ms())
            .iter()
            .filter_map(|f| serde_json::to_string(f).ok())
            .filter(|text| {
                let fits = text.len() <= proto::MAX_FRAME_LEN;
                if !fits {
                    tracing::warn!(len = text.len(), "family: cluster frame too long");
                }
                fits
            })
            .collect()
    }

    /// The member `peer` said that it holds `vv`.
    pub(crate) async fn heard(&self, peer: &str, proto: u16, vv: &VersionVector) {
        self.cluster().heard(peer, proto, vv, cluster_ms());
        self.save_new_members().await;
    }

    /// Takes a `family.cluster` frame of a member.
    pub(crate) async fn take_cluster(&self, frame: &ClusterFrame) {
        self.cluster()
            .take(frame, self.hub_id(), &self.name(), cluster_ms());
        self.save_new_members().await;
    }

    /// The other servers of the family.
    pub fn cluster_rows(&self) -> Vec<MemberRow> {
        let mine = self.vector();
        let clocks = pa_sync::skew::ClusterTime::global().status();
        let cluster = self.cluster();
        pa_sync::cluster::rows(
            &cluster.members,
            &cluster.barrier,
            self.hub_id(),
            &mine,
            &clocks,
            cluster_ms(),
        )
    }

    /// Takes the server `node` off the member list, here and on the other
    /// members; it comes back if it connects again. `false`: not on it.
    /// Blocking (saves).
    pub fn remove_member(&self, node: &str) -> bool {
        let removed = {
            let mut cluster = self.cluster();
            cluster.barrier.forget(node);
            cluster.members.remove(node).is_some()
        };
        if removed {
            pa_sync::skew::ClusterTime::global().forget(node);
            self.save_cluster();
        }
        removed
    }

    /// Whether "silent for 30 days" can be told from a clock that jumped.
    /// A server whose clock went months ahead would take every member for
    /// silent and forget what they still lack (SYNC-020). So it waits until
    /// one of them confirms the time, for an hour at most: they may all be
    /// off.
    fn time_is_known(&self) -> bool {
        let alone = self.cluster().members.members().len() < 2;
        let mut known = self
            .inner
            .time_known
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if alone || pa_sync::skew::ClusterTime::global().is_measured() {
            *known = Instant::now();
            return true;
        }
        known.elapsed() >= UNCONFIRMED_TIME
    }

    /// Drops from the journal what every member of the family holds and a
    /// newer op replaced, and deletions that every server and device has
    /// seen. Blocking.
    pub fn compact(&self) -> Result<pa_sync::nodelog::Compacted, JournalError> {
        if !self.time_is_known() {
            tracing::debug!("sync: journal not compacted: no member confirmed the time yet");
            return Ok(pa_sync::nodelog::Compacted::default());
        }
        let (mine, devices_ms) = self.own_ack();
        let now = cluster_ms();
        let (stability, devices_ms) =
            self.cluster()
                .stability(self.hub_id(), &mine, devices_ms, now);
        self.save_cluster();
        let done = self.journal().compact(&stability, now, devices_ms)?;
        if !done.gone.is_empty() {
            tracing::info!(
                folded = done.folded,
                dropped = done.gone.len(),
                deletions = done.tombstones.len(),
                "sync: journal compacted"
            );
        }
        Ok(done)
    }

    /// Runs [`Hub::compact`] every [`SyncConfig::compact_secs`] until the
    /// hub closes, and writes what the library missed.
    pub(crate) async fn compact_regularly(self) {
        let every = self.inner.compact_every;
        let turn = if every.is_zero() {
            materialize::RETRY
        } else {
            every.min(materialize::RETRY)
        };
        let mut next = tokio::time::Instant::now() + every;
        let mut shutdown = self.inner.shutdown.subscribe();
        loop {
            tokio::select! {
                () = tokio::time::sleep(turn) => {}
                () = async { let _ = shutdown.wait_for(|stop| *stop).await; } => return,
            }
            let hub = self.clone();
            let compact = !every.is_zero() && tokio::time::Instant::now() >= next;
            if compact {
                next = tokio::time::Instant::now() + every;
            }
            let done = tokio::task::spawn_blocking(move || {
                // Deletions leave the journal only once the library has them.
                if hub.catch_up_library() && compact {
                    hub.compact().map(drop)
                } else {
                    Ok(())
                }
            });
            match done.await {
                Ok(Ok(_)) => {}
                Ok(Err(e)) => tracing::error!(error = %e, "sync: journal not compacted"),
                Err(e) => tracing::error!(error = %e, "sync: compaction failed"),
            }
        }
    }

    /// Goes on from the base a peer sent.
    pub(crate) async fn adopt(&self, from: Adoption) -> Result<(), JournalError> {
        let hub = self.clone();
        let done = self
            .blocking(move |j| {
                let done = j.adopt(&from)?;
                if let Some(done) = &done {
                    clear_from_library(&hub.inner.library, &done.cleared);
                    hub.materialize_in(j, false);
                }
                Ok(done)
            })
            .await?;
        match done {
            Some(done) => tracing::info!(
                cleared = done.cleared.len(),
                "sync: caught up from the compacted journal of a peer"
            ),
            None => tracing::warn!("sync: a peer's compacted journal came damaged; asked again"),
        }
        Ok(())
    }

    /// Entries of `range` that the journal holds.
    pub(crate) fn range(&self, range: &Range) -> Vec<Entry> {
        self.journal().range(range)
    }

    /// Holes the journal would like filled.
    pub(crate) fn gaps(&self) -> Vec<Range> {
        self.journal().gaps()
    }

    /// Journals an op that came over connection `from`, writes it into the
    /// library and fans it out if it is new.
    ///
    /// An op out of the log of one run of an app (`run`, or by its id) goes
    /// into the log of this server (SYNC-024).
    ///
    /// `adoption` is the base this connection is receiving: an op below it
    /// has no place in the log yet, only in the journal.
    pub(crate) async fn ingest(
        &self,
        frame: OpFrame,
        from: u64,
        run: Option<&str>,
        adoption: &mut Adoption,
    ) -> Result<Stored, JournalError> {
        let hub = self.clone();
        let now = now_ms();
        let of_base = adoption.takes(&frame);
        let mut frame = frame;
        if !of_base
            && run.is_some()
            && let Some((entry, hash)) = Entry::from_frame(&frame)
            && (is_run_log(&entry.origin) || run == Some(entry.origin.as_str()))
        {
            if entry.hash() != hash {
                return Ok(Stored::Refused(Range {
                    origin: entry.origin,
                    from: entry.seq,
                    to: entry.seq,
                }));
            }
            frame.log = None;
        }
        let stored = self
            .blocking(move |j| {
                hub.observe(&frame);
                if of_base {
                    // The library takes it with the base ([`Hub::adopt`]).
                    j.atomically(|j| store_kept(j, frame, now))
                } else {
                    let stored = j.atomically(|j| store_frame(j, frame, now))?;
                    if let Stored::Kept { frame, .. } = &stored {
                        hub.materialize_frame(j, frame);
                    }
                    Ok(stored)
                }
            })
            .await
            .inspect_err(|_| {
                if of_base {
                    adoption.fail();
                }
            })?;
        if let Stored::Kept {
            frame,
            seq,
            fan_out: true,
            ..
        } = &stored
        {
            let frame = OpFrame {
                seq: Some(*seq),
                ..frame.clone()
            };
            self.publish(from, encode(&Message::Op(frame)));
        }
        Ok(stored)
    }

    /// A stamp of the server's own clock for an op made now, on the
    /// cluster time of this process (SYNC-018). Blocking-safe.
    pub(crate) fn tick(&self) -> pa_sync::hlc::Hlc {
        let time = pa_sync::skew::ClusterTime::global();
        let mut clock = self.inner.clock.lock().unwrap_or_else(|e| e.into_inner());
        time.tick(&mut clock, time.physical_ms())
    }

    /// The next stamp of this server orders after the op of `frame`: a
    /// change made here later must win over what was seen here (SYNC-020).
    fn observe(&self, frame: &OpFrame) {
        if frame.payload.enc == proto::ENC_PLAIN
            && let Ok(op) = frame.open()
        {
            let mut clock = self.inner.clock.lock().unwrap_or_else(|e| e.into_inner());
            // Ops from the future do not drag the clock.
            let _ = clock.observe(&op.hlc, cluster_ms());
        }
    }

    /// Journals ops this server made itself into its own log, writes them
    /// into the library and sends them to every device and member of the
    /// family.
    pub async fn originate(&self, ops: Vec<Op>) {
        for op in ops {
            let frame = match OpFrame::plain(&op) {
                Ok(frame) => frame,
                Err(e) => {
                    tracing::warn!(error = %e, "sync: own op not encoded");
                    continue;
                }
            };
            let now = now_ms();
            let hub = self.clone();
            let stored = self
                .blocking(move |j| {
                    let frame = j.store_own(frame, now)?;
                    hub.materialize_frame(j, &frame);
                    Ok(frame)
                })
                .await;
            match stored {
                Ok(frame) => self.publish(OWN, encode(&Message::Op(frame))),
                Err(e) => tracing::error!(error = %e, "sync: own op not journaled"),
            }
        }
    }

    /// Titles that devices are watching right now: their last `pb.update`
    /// is `playing` or `paused` and within its TTL (SRV-019).
    pub fn watching_now(&self) -> usize {
        self.inner
            .playback
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .watching(Instant::now())
    }

    /// Every `pb.update` a device sends from now on (SRV-011: the
    /// `playback.now` event).
    pub fn now_playing(&self) -> broadcast::Receiver<proto::PlaybackUpdate> {
        self.inner.now_playing.subscribe()
    }

    /// `device_id` of the hub.
    pub fn hub_id(&self) -> &str {
        &self.inner.hub_id
    }

    /// The device family of the server.
    pub fn pairing(&self) -> &Pairing {
        &self.inner.pairing
    }

    /// A connection slot, or `None` when [`SyncConfig::max_connections`]
    /// devices are connected or the hub is shutting down.
    pub(crate) fn try_slot(&self) -> Option<OwnedSemaphorePermit> {
        if *self.inner.shutdown.borrow() {
            return None;
        }
        Arc::clone(&self.inner.slots).try_acquire_owned().ok()
    }

    /// Tells every connection to close.
    pub(crate) fn close(&self) {
        self.inner.shutdown.send_replace(true);
    }

    /// Waits (up to `timeout`) for the connections to close, then
    /// checkpoints the journal.
    pub(crate) async fn drain(&self, timeout: Duration) {
        let all = Arc::clone(&self.inner.slots).acquire_many_owned(self.inner.max_connections);
        if tokio::time::timeout(timeout, all).await.is_err() {
            tracing::warn!("sync connections still open at shutdown");
        }
        let hub = self.clone();
        let done = tokio::task::spawn_blocking(move || {
            hub.save_cluster();
            hub.journal().checkpoint()
        })
        .await;
        if let Ok(Err(e)) = done {
            tracing::warn!(error = %e, "sync journal checkpoint failed");
        }
    }

    /// LIB-030: applies the journaled ops received at `since_ms` or later
    /// to the library again, oldest first, after the library was rolled back
    /// to an older copy: devices do not send them again (the hub's vector
    /// counts them), so only the journal still has them. Ops of this server
    /// (Media API progress) are in the journal too. Blocking. Returns how
    /// many ops changed the library.
    ///
    /// `copy_ms`: when the copy the library went back to was made, if known.
    /// The copy holds what the library had then, so an op received at that
    /// time or later goes through the same rule as live ([`apply_remote`],
    /// in journal order: a `Watched` wins even over a newer position, as it
    /// did live). An op received before it may already be in the copy: it
    /// is applied only if the library holds nothing newer for its title, so
    /// a replay never takes a newer change back. A title the library holds
    /// nothing for when the replay starts is not in the copy: all of its
    /// ops go through the live rule.
    ///
    /// [`apply_remote`]: pa_library::progress::apply_remote
    pub fn replay_into_library(
        &self,
        since_ms: i64,
        copy_ms: Option<i64>,
    ) -> Result<usize, JournalError> {
        let frames = self.journal().received_since(since_ms)?;
        let conn = self
            .inner
            .library
            .conn
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let tx = conn.unchecked_transaction()?;
        let mut replay = Replay {
            copy_ms,
            received_ms: 0,
            fresh: HashMap::new(),
        };
        let mut applied = 0;
        for (frame, received_ms) in &frames {
            replay.received_ms = *received_ms;
            if apply_to_conn(&tx, frame, &mut replay) {
                applied += 1;
            }
        }
        tx.commit()?;
        drop(conn);
        self.materialize_all(true);
        tracing::info!(
            since_ms,
            journaled = frames.len(),
            applied,
            "sync: journal applied to the rolled back library again"
        );
        Ok(applied)
    }

    /// LIB-030: the library rollback (`pa_library::backups::restored_at`)
    /// the journal was last applied again after; 0: none.
    pub fn replayed_rollback(&self) -> i64 {
        self.journal()
            .meta(REPLAYED_ROLLBACK)
            .ok()
            .flatten()
            .and_then(|v| v.parse().ok())
            .unwrap_or(0)
    }

    /// Remembers that the journal was applied again after the library
    /// rollback of `restored_at`.
    pub fn set_replayed_rollback(&self, restored_at: i64) -> Result<(), JournalError> {
        self.journal()
            .set_meta(REPLAYED_ROLLBACK, &restored_at.to_string())
    }

    fn journal(&self) -> std::sync::MutexGuard<'_, SqliteJournal> {
        self.inner.journal.lock().unwrap_or_else(|e| e.into_inner())
    }

    async fn blocking<T, F>(&self, f: F) -> Result<T, JournalError>
    where
        T: Send + 'static,
        F: FnOnce(&mut SqliteJournal) -> Result<T, JournalError> + Send + 'static,
    {
        let hub = self.clone();
        tokio::task::spawn_blocking(move || f(&mut hub.journal()))
            .await
            .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
    }

    /// Follows the fixes of recognition that devices send.
    pub(crate) fn fixes(&self) -> watch::Receiver<u64> {
        self.inner.fixes.subscribe()
    }

    /// The newest fixes devices made in a source that is the server with the
    /// certificate `pin`: other sources of the person are none of this
    /// server's libraries. Blocking.
    pub(crate) fn fixes_of(&self, pin: &str) -> Vec<Op> {
        let j = self.journal();
        let nodes = j.nodes();
        let won = |r: &str| nodes.winning_op(r).map(|op| (r.to_owned(), op));
        let all: Vec<(String, Op)> = nodes
            .winners()
            .filter(|(r, _)| r.starts_with("folder_rule\u{1f}") || r.starts_with("source\u{1f}"))
            .filter_map(|(r, _)| won(r))
            .collect();
        let mine: std::collections::HashSet<&str> = all
            .iter()
            .filter_map(|(_, op)| match &op.body {
                pa_sync::OpBody::SourceUpsert { source, config, .. } => {
                    let c: serde_json::Value = serde_json::from_str(config).ok()?;
                    let its = c["options"]["tls_pin"].as_str()?;
                    (c["kind"] == "kinolune" && its.eq_ignore_ascii_case(pin))
                        .then_some(source.as_str())
                }
                _ => None,
            })
            .collect();
        all.iter()
            .filter(|(_, op)| match &op.body {
                pa_sync::OpBody::FolderRule { rule_key, .. } => rule_key
                    .split_once(':')
                    .is_some_and(|(source, _)| mine.contains(source)),
                _ => false,
            })
            .map(|(_, op)| op.clone())
            .collect()
    }

    /// The devices the family did not let in (SUB-043): signing key in hex
    /// and when. Blocking.
    pub(crate) fn refused_devices(&self) -> std::collections::HashMap<String, u64> {
        let j = self.journal();
        let nodes = j.nodes();
        let of = format!("setting\u{1f}\u{1f}{}", pa_sync::refused::PREFIX);
        nodes
            .winners()
            .filter(|(r, _)| r.starts_with(&of))
            .filter_map(|(r, _)| nodes.winning_op(r))
            .filter_map(|op| {
                let (key, device) = pa_sync::refused::parse(&op.body)?;
                Some((key.to_owned(), device?.at_ms))
            })
            .collect()
    }

    fn head(&self) -> proto::Cursor {
        self.journal().head()
    }

    fn hello(&self, nonce: &str) -> Message {
        let (head, vv) = {
            let j = self.journal();
            (j.head(), j.vector())
        };
        Message::Hello(Hello {
            proto: ProtoRange::LOCAL,
            device_id: self.inner.hub_id.clone(),
            role: Role::Hub,
            cursor: None,
            head: Some(head),
            nonce: Some(nonce.to_owned()),
            // Protocol 1 devices ignore it.
            vv: Some(vv),
            restored: None,
        })
    }

    /// Whether an ephemeral frame came for the first time. Devices pass on
    /// what they heard on the LAN (SYNC-023), so one frame may come from
    /// each of them; every frame carries a stamp, two are never equal.
    fn is_first(&self, frame: &Utf8Bytes) -> bool {
        const KEPT: usize = 256;
        let mut hasher = std::hash::DefaultHasher::new();
        frame.as_str().hash(&mut hasher);
        let hash = hasher.finish();
        let mut seen = self.inner.relayed.lock().unwrap_or_else(|e| e.into_inner());
        if seen.contains(&hash) {
            return false;
        }
        if seen.len() == KEPT {
            seen.pop_front();
        }
        seen.push_back(hash);
        true
    }

    fn publish(&self, from: u64, frame: Utf8Bytes) {
        // No receivers is fine: nobody else is connected.
        let _ = self.inner.events.send(Event { from, frame });
    }

    /// Serves one device until it disconnects or the hub shuts down.
    pub(crate) async fn serve(self, socket: WebSocket, slot: OwnedSemaphorePermit) {
        let id = self
            .inner
            .next_conn
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let mut conn = Connection {
            hub: self,
            socket,
            id,
            device: None,
            authenticated: false,
            last_seen: Instant::now(),
            version: 1,
            peer: false,
            run_log: None,
            adoption: Adoption::default(),
            base_sent: BasePacer::default(),
            ping_ms: None,
            synced_ms: None,
            marked_ms: 0,
        };
        let ended = conn.run().await;
        conn.mark_synced(0).await;
        match ended {
            Ok(()) => tracing::debug!(conn = id, device = conn.device(), "sync: closed"),
            Err(e) => {
                tracing::info!(conn = id, device = conn.device(), reason = %e, "sync: dropped")
            }
        }
        drop(slot);
    }
}

/// Why a connection ended early.
#[derive(Debug, thiserror::Error)]
enum ConnError {
    #[error("socket: {0}")]
    Socket(#[from] axum::Error),
    #[error("{0}")]
    Protocol(&'static str),
    #[error("random generator: {0}")]
    Random(String),
}

pub(crate) fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

/// Cluster time now (SYNC-018).
fn cluster_ms() -> u64 {
    pa_sync::skew::ClusterTime::global().now()
}

fn encode(msg: &Message) -> Utf8Bytes {
    // Messages built by the hub are always valid.
    proto::encode(msg).expect("hub messages encode").into()
}

fn error(code: &str, message: Option<&str>, op_id: Option<pa_sync::OpId>) -> Message {
    Message::Error(ErrorFrame {
        code: code.to_owned(),
        message: message.map(str::to_owned),
        op_id,
    })
}

struct Connection {
    hub: Hub,
    socket: WebSocket,
    id: u64,
    device: Option<String>,
    /// The device proved its paired key.
    authenticated: bool,
    last_seen: Instant,
    /// Protocol version agreed with the device.
    version: u16,
    /// Another server of the family (SRV-022).
    peer: bool,
    /// Of a device: the id of its log, if it said one. `None`: a server,
    /// its logs are taken as they are.
    run_log: Option<String>,
    /// The compacted part of its logs, while it comes (SYNC-019).
    adoption: Adoption,
    /// When it got ours.
    base_sent: BasePacer,
    /// When the ping it has not answered yet was sent (cluster time).
    ping_ms: Option<u64>,
    /// It had read everything sent to it before this time…
    synced_ms: Option<u64>,
    /// …and this much of it is in the journal file.
    marked_ms: u64,
}

/// How often the journal file learns that a connected device is in sync.
const MARK_EVERY_MS: u64 = 10 * 60 * 1000;

impl Connection {
    fn device(&self) -> &str {
        self.device.as_deref().unwrap_or("-")
    }

    async fn send(&mut self, msg: &Message) -> Result<(), ConnError> {
        self.send_raw(encode(msg)).await
    }

    async fn send_raw(&mut self, frame: Utf8Bytes) -> Result<(), ConnError> {
        Ok(self.socket.send(WsMessage::Text(frame)).await?)
    }

    /// Sends an error and closes the connection.
    async fn fail(&mut self, code: &'static str, message: &str) -> Result<(), ConnError> {
        self.send(&error(code, Some(message), None)).await?;
        let _ = self.socket.send(WsMessage::Close(None)).await;
        Err(ConnError::Protocol(code))
    }

    /// Next text frame; `None` when the peer closed. Pings, pongs and
    /// binary frames are handled here.
    async fn recv(&mut self) -> Result<Option<Utf8Bytes>, ConnError> {
        loop {
            let Some(msg) = self.socket.recv().await else {
                return Ok(None);
            };
            self.last_seen = Instant::now();
            match msg? {
                WsMessage::Text(text) => return Ok(Some(text)),
                WsMessage::Binary(_) => {
                    self.send(&error(code::BAD_MESSAGE, Some("text frames only"), None))
                        .await?;
                }
                WsMessage::Close(_) => return Ok(None),
                WsMessage::Pong(_) => {
                    // Frames are read in order: what went out before the
                    // ping has arrived.
                    if let Some(sent) = self.ping_ms.take() {
                        self.synced_ms = Some(sent);
                    }
                }
                WsMessage::Ping(_) => {}
            }
        }
    }

    async fn ping(&mut self) -> Result<(), ConnError> {
        self.ping_ms.get_or_insert_with(cluster_ms);
        Ok(self
            .socket
            .send(WsMessage::Ping(Default::default()))
            .await?)
    }

    /// Remembers that a paired device is in sync, at most every `every_ms`
    /// (SYNC-019: deletions wait for it).
    async fn mark_synced(&mut self, every_ms: u64) {
        let (Some(at), Some(device), true) = (self.synced_ms, &self.device, self.authenticated)
        else {
            return;
        };
        if at < self.marked_ms.saturating_add(every_ms.max(1)) {
            return;
        }
        let device = device.clone();
        match self
            .hub
            .blocking(move |j| j.device_synced(&device, at))
            .await
        {
            Ok(()) => self.marked_ms = at,
            Err(e) => tracing::warn!(error = %e, "sync: device state not saved"),
        }
    }

    /// Tells a member of the server family who is in it and what each
    /// holds.
    async fn send_cluster(&mut self) -> Result<(), ConnError> {
        for frame in self.hub.cluster_frames() {
            self.send_raw(frame.into()).await?;
        }
        Ok(())
    }

    async fn run(&mut self) -> Result<(), ConnError> {
        // Subscribe before the handshake so nothing published meanwhile is
        // lost: it is delivered right after the handshake. The instant
        // resume snapshot is taken under the same lock as the subscription
        // (and `pb.update` is cached and published under it too): an update
        // is either in the snapshot or comes as an event, never both
        // (BUG-038: a device that connected while an update was in flight
        // got it twice, the second copy after a newer one).
        let (mut events, recent) = {
            let mut cache = self
                .hub
                .inner
                .playback
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            (
                self.hub.inner.events.subscribe(),
                cache.fresh(Instant::now()),
            )
        };
        let mut family = self.hub.inner.pairing.events();
        let mut shutdown = self.hub.inner.shutdown.subscribe();
        let mut family_epoch = self.hub.family_changes();
        family_epoch.mark_unchanged();
        // While a member of the server family is connected (SRV-025).
        let mut _presence = None;
        let nonce = self
            .hub
            .inner
            .pairing
            .nonce()
            .map_err(|e| ConnError::Random(e.to_string()))?;
        let hello = self.hub.hello(&nonce);
        self.send(&hello).await?;

        // Handshake: both sides send `hello` first (spec §4.1).
        let remote = match tokio::time::timeout(HANDSHAKE_TIMEOUT, self.handshake()).await {
            Ok(Ok(Some(hello))) => hello,
            Ok(Ok(None)) => return Ok(()),
            Ok(Err(e)) => return Err(e),
            Err(_) => return self.fail(code::HANDSHAKE, "no hello").await,
        };
        let version = match proto::negotiate(ProtoRange::LOCAL, remote.proto) {
            Ok(v) => v,
            Err(e) => return self.fail(code::PROTO_UNSUPPORTED, &e.to_string()).await,
        };
        self.device = Some(remote.device_id.clone());
        self.version = version;
        // An app keeps its journal and its log under one id, new at every
        // start; builds before SYNC-024 do not mark it.
        self.run_log = Some(
            remote
                .head
                .as_ref()
                .map_or(String::new(), |h| h.log.clone()),
        );
        let in_family = self
            .hub
            .family()
            .filter(|_| remote.nonce.as_deref().is_some_and(family::is_family_nonce));
        if let (Some(member), Some(peer_nonce)) = (in_family, &remote.nonce) {
            // SRV-022: another server of the family. Both sides prove the
            // family key over both nonces and our certificate.
            let me = self.hub.hub_id().to_owned();
            let sig = member.key().proof(
                family::Side::Hub,
                &me,
                &remote.device_id,
                &nonce,
                peer_nonce,
                member.fingerprint(),
            );
            self.send(&Message::Auth(Auth { sig })).await?;
            match tokio::time::timeout(HANDSHAKE_TIMEOUT, self.next_message()).await {
                Ok(Ok(Some(Message::Auth(auth))))
                    if member.key().verify(
                        &auth.sig,
                        family::Side::Node,
                        &remote.device_id,
                        &me,
                        peer_nonce,
                        &nonce,
                        member.fingerprint(),
                    ) =>
                {
                    self.peer = true;
                    self.run_log = None;
                    _presence = Some(member.present(&remote.device_id, None));
                }
                Ok(Ok(None)) => return Ok(()),
                Ok(Err(e)) => return Err(e),
                Ok(Ok(Some(_))) | Err(_) => {
                    tracing::info!(conn = self.id, device = %remote.device_id, "sync: not a member of our server family");
                    return self
                        .fail(code::UNAUTHORIZED, "not in the server family")
                        .await;
                }
            }
        } else if let Some(device_nonce) = &remote.nonce {
            // Prove the hub to the device, then check the device.
            let sig = self
                .hub
                .inner
                .pairing
                .prove(&remote.device_id, &nonce, device_nonce);
            self.send(&Message::Auth(Auth { sig })).await?;
            match tokio::time::timeout(HANDSHAKE_TIMEOUT, self.next_message()).await {
                Ok(Ok(Some(Message::Auth(auth)))) => {
                    match self.hub.inner.pairing.verify(
                        &remote.device_id,
                        device_nonce,
                        &nonce,
                        &auth.sig,
                    ) {
                        Ok(()) => self.authenticated = true,
                        Err(e) if self.hub.inner.require_pairing => {
                            tracing::info!(conn = self.id, device = %remote.device_id, reason = %e, "sync: unauthorized");
                            let notice = self.hub.inner.pairing.removal_notice(
                                &remote.device_id,
                                device_nonce,
                                &nonce,
                                &auth.sig,
                            );
                            if let Some(body) = notice {
                                self.send(&Message::Family(Family { body })).await?;
                            }
                            return self.fail(code::UNAUTHORIZED, "device is not paired").await;
                        }
                        Err(e) => {
                            tracing::debug!(conn = self.id, reason = %e, "sync: unpaired device admitted");
                        }
                    }
                }
                Ok(Ok(None)) => return Ok(()),
                Ok(Err(e)) => return Err(e),
                Ok(Ok(Some(_))) | Err(_) => {
                    return self.fail(code::UNAUTHORIZED, "auth expected").await;
                }
            }
        } else if self.hub.inner.require_pairing {
            return self.fail(code::UNAUTHORIZED, "pairing required").await;
        }
        tracing::info!(conn = self.id, device = %remote.device_id, version, paired = self.authenticated, family = self.peer, "sync: connected");
        if self.authenticated {
            self.send_family().await?;
        }
        let mut accounts = match self.hub.family() {
            Some(member) if self.peer => {
                let rx = member.auth().account_changes();
                self.send_accounts().await?;
                if let Some(vv) = &remote.vv {
                    self.hub.heard(&remote.device_id, version, vv).await;
                }
                self.send_cluster().await?;
                Some(rx)
            }
            _ => None,
        };

        // Instant resume: what is playing right now on other devices.
        for frame in recent {
            self.send_raw(frame).await?;
        }
        // SYNC-017: what the device's vector lacks, and the holes the hub
        // would like filled.
        if version >= 2
            && let Some(vv) = remote.vv.clone()
        {
            let (missing, gaps) = {
                let j = self.hub.journal();
                (j.catch_up(&vv, &mut self.base_sent), j.gaps())
            };
            for msg in missing {
                self.send(&msg).await?;
            }
            for gap in gaps {
                self.send(&Message::Want(gap)).await?;
            }
        }
        // Tell a device that is behind to pull (it may pull anyway).
        let head = self.hub.head();
        let behind = match &remote.cursor {
            Some(c) => c.log != head.log || c.seq < head.seq,
            None => head.seq > 0,
        };
        if behind {
            self.send(&Message::Change(Change { head })).await?;
        }

        // The answer says that all of the above has arrived.
        self.ping().await?;
        let mut ping = tokio::time::interval(PING_INTERVAL);
        ping.tick().await;
        loop {
            tokio::select! {
                incoming = self.recv() => {
                    let Some(text) = incoming? else { return Ok(()) };
                    self.handle(text).await?;
                }
                event = events.recv() => match event {
                    Ok(event) if event.from == self.id => {}
                    Ok(event) => self.send_raw(event.frame).await?,
                    Err(broadcast::error::RecvError::Lagged(missed)) => {
                        tracing::debug!(conn = self.id, missed, "sync: fan-out lagged");
                        let head = self.hub.head();
                        self.send(&Message::Change(Change { head })).await?;
                    }
                    Err(broadcast::error::RecvError::Closed) => return Ok(()),
                },
                event = family.recv() => match event {
                    Ok(FamilyEvent::Revoked(ids)) if ids.iter().any(|id| Some(id) == self.device.as_ref()) => {
                        tracing::info!(conn = self.id, device = self.device(), "sync: device revoked");
                        let notice = self
                            .device
                            .as_deref()
                            .filter(|_| self.authenticated)
                            .and_then(|id| self.hub.inner.pairing.removed(id));
                        if let Some(body) = notice {
                            self.send(&Message::Family(Family { body })).await?;
                        }
                        return self.fail(code::UNAUTHORIZED, "device revoked").await;
                    }
                    Ok(FamilyEvent::Changed) | Err(broadcast::error::RecvError::Lagged(_)) => {
                        if self.authenticated {
                            self.send_family().await?;
                        }
                    }
                    Ok(FamilyEvent::Revoked(_)) => {}
                    Err(broadcast::error::RecvError::Closed) => return Ok(()),
                },
                changed = async {
                    match accounts.as_mut() {
                        Some(rx) => rx.recv().await,
                        None => std::future::pending().await,
                    }
                } => match changed {
                    Ok(()) | Err(broadcast::error::RecvError::Lagged(_)) => self.send_accounts().await?,
                    Err(broadcast::error::RecvError::Closed) => accounts = None,
                },
                _ = ping.tick() => {
                    if self.last_seen.elapsed() > IDLE_TIMEOUT {
                        return Err(ConnError::Protocol("idle"));
                    }
                    self.mark_synced(MARK_EVERY_MS).await;
                    self.ping().await?;
                }
                () = async { let _ = shutdown.wait_for(|stop| *stop).await; } => {
                    let _ = self.socket.send(WsMessage::Close(None)).await;
                    return Ok(());
                }
                changed = family_epoch.changed(), if self.peer => {
                    // The owner changed the family key or left (SRV-025):
                    // a member of the old family is out.
                    let _ = changed;
                    tracing::info!(conn = self.id, device = self.device(), "sync: the server family changed");
                    return self.fail(code::UNAUTHORIZED, "the server family changed").await;
                }
            }
        }
    }

    /// Sends a member of the server family our accounts (SRV-022).
    async fn send_accounts(&mut self) -> Result<(), ConnError> {
        let Some(member) = self.hub.family() else {
            return Ok(());
        };
        let frame = tokio::task::spawn_blocking(move || member.accounts_frame())
            .await
            .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
        match frame {
            Some(frame) => self.send_raw(frame.into()).await,
            None => Ok(()),
        }
    }

    /// Sends the device its `family` update (roster and sealed key).
    async fn send_family(&mut self) -> Result<(), ConnError> {
        let device = self.device().to_owned();
        let pairing = self.hub.inner.pairing.clone();
        let body = tokio::task::spawn_blocking(move || pairing.update_for(&device))
            .await
            .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
        match body {
            Some(body) => self.send(&Message::Family(Family { body })).await,
            None => Ok(()),
        }
    }

    /// Next message that decodes; bad frames get `bad_message`. `None`:
    /// the device closed.
    async fn next_message(&mut self) -> Result<Option<Message>, ConnError> {
        loop {
            let Some(text) = self.recv().await? else {
                return Ok(None);
            };
            match proto::decode(text.as_str()) {
                Ok(msg) => return Ok(Some(msg)),
                Err(e) => {
                    self.send(&error(code::BAD_MESSAGE, Some(&e.to_string()), None))
                        .await?;
                }
            }
        }
    }

    /// Waits for the device's `hello`. `None`: the device closed.
    async fn handshake(&mut self) -> Result<Option<Hello>, ConnError> {
        loop {
            let Some(text) = self.recv().await? else {
                return Ok(None);
            };
            match proto::decode(text.as_str()) {
                Ok(Message::Hello(hello)) => return Ok(Some(hello)),
                Ok(_) => {
                    self.fail(code::HANDSHAKE, "hello expected").await?;
                }
                Err(e) => {
                    self.send(&error(code::BAD_MESSAGE, Some(&e.to_string()), None))
                        .await?;
                }
            }
        }
    }

    async fn handle(&mut self, text: Utf8Bytes) -> Result<(), ConnError> {
        // SYNC-018: when a `time` ask came, before decoding.
        let came_ms = pa_sync::hlc::system_ms();
        let msg = match proto::decode(text.as_str()) {
            Ok(msg) => msg,
            Err(e) => {
                tracing::debug!(conn = self.id, error = %e, "sync: bad frame");
                return self
                    .send(&error(code::BAD_MESSAGE, Some(&e.to_string()), None))
                    .await;
            }
        };
        match msg {
            Message::PbUpdate(update) => {
                {
                    let mut cache = self
                        .hub
                        .inner
                        .playback
                        .lock()
                        .unwrap_or_else(|e| e.into_inner());
                    // Devices also pass on what they heard on the LAN
                    // (SYNC-023): each update goes out once.
                    if cache.put(&update, text.clone(), Instant::now()) {
                        let _ = self.hub.inner.now_playing.send(update);
                        // Still under the lock: see the subscription in
                        // `run`. The original frame: unknown fields of newer
                        // clients survive.
                        self.hub.publish(self.id, text);
                    }
                }
            }
            // UI-027: remote text input, sealed; MUS-015: a music queue
            // handed to another device, sealed; LIB-028: live upload
            // progress. Relayed unread, never stored.
            // TWI-038: what the TV plays, sealed for the family; relayed unread.
            // UI-050: the remote on a phone, the same way.
            Message::PbTakeover(_)
            | Message::Input(_)
            | Message::Music(_)
            | Message::Upload(_)
            | Message::TwitchWatch(_)
            // TWI-053: history of chat, sealed; relayed unread, never stored.
            | Message::Chat(_)
            | Message::Remote(_) => {
                if self.hub.is_first(&text) {
                    self.hub.publish(self.id, text);
                }
            }
            Message::Op(frame) => self.store(frame).await?,
            // SYNC-018: a device or a member measures its clock offset to
            // this server; answered point to point, never relayed.
            Message::Time(t) => {
                if let Some(answer) = t.answer(came_ms, pa_sync::hlc::system_ms()) {
                    self.send(&Message::Time(answer)).await?;
                }
            }
            Message::Pull(pull) => {
                let reply = self.hub.blocking(move |j| j.pull(&pull)).await;
                match reply {
                    Ok((frames, end)) => {
                        for frame in frames {
                            self.send(&Message::Op(frame)).await?;
                        }
                        self.send(&Message::PullEnd(end)).await?;
                    }
                    Err(e) => tracing::error!(conn = self.id, error = %e, "sync: pull failed"),
                }
            }
            Message::Vv(v) => {
                let missing = self.hub.catch_up(&v.vv, &mut self.base_sent);
                for msg in missing {
                    self.send(&msg).await?;
                }
                if self.peer {
                    let (device, version) = (self.device().to_owned(), self.version);
                    self.hub.heard(&device, version, &v.vv).await;
                    // The member sends what is missing here: an op that
                    // could not be stored (a full disk) comes again, not
                    // only after the next handshake (SYNC-020).
                    self.send(&Message::Vv(VvFrame {
                        vv: self.hub.vector(),
                    }))
                    .await?;
                    self.send_cluster().await?;
                }
            }
            // SYNC-019: the peer compacted what this server lacks.
            Message::Base(b) => {
                if self.adoption.frame(&b) {
                    let adoption = std::mem::take(&mut self.adoption);
                    if let Err(e) = self.hub.adopt(adoption).await {
                        tracing::error!(conn = self.id, error = %e, "sync: base not stored");
                    }
                }
            }
            Message::Want(range) => {
                let found = self.hub.journal().range(&range);
                for e in found {
                    self.send(&Message::Op(e.frame())).await?;
                }
            }
            Message::Digest(d) => {
                let (mine, repair) = self.hub.journal().digest_diff(&d.digest);
                let differs = !mine.diff(&d.digest).is_empty();
                if differs {
                    tracing::info!(
                        conn = self.id,
                        entries = repair.len(),
                        "sync: digests differ"
                    );
                }
                for e in repair {
                    self.send(&Message::Op(e.frame())).await?;
                }
                if differs && !d.reply {
                    self.send(&Message::Digest(DigestFrame {
                        digest: mine,
                        reply: true,
                    }))
                    .await?;
                }
            }
            // SUB-044: who is signed in on a device of the family.
            Message::AccountMark(mark) if self.authenticated && !self.peer => {
                let pairing = self.hub.inner.pairing.clone();
                let device = self.device().to_owned();
                tokio::task::spawn_blocking(move || {
                    pairing.set_account_mark(&device, mark.key.as_deref());
                })
                .await
                .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
            }
            Message::Family(update) if self.authenticated => {
                let pairing = self.hub.inner.pairing.clone();
                let device = self.device().to_owned();
                tokio::task::spawn_blocking(move || pairing.apply_update(&device, &update.body))
                    .await
                    .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
            }
            // A second hello or auth, acks of fanned-out ops, frames meant
            // for devices, family updates of unpaired devices and types of
            // newer versions: nothing to do.
            Message::Hello(_)
            | Message::Auth(_)
            | Message::Family(_)
            | Message::Ack(_)
            | Message::Change(_)
            | Message::AccountMark(_)
            | Message::PullEnd(_) => {}
            Message::Unknown => {
                if self.peer
                    && let Some(frame) = ClusterFrame::parse(text.as_str())
                {
                    self.hub.take_cluster(&frame).await;
                } else if self.peer
                    && let Some(member) = self.hub.family()
                    && let Some(frame) = AccountsFrame::parse(text.as_str())
                {
                    tokio::task::spawn_blocking(move || member.merge_frame(&frame))
                        .await
                        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
                }
            }
            Message::Error(e) => {
                tracing::debug!(conn = self.id, code = %e.code, "sync: device reported an error");
            }
        }
        Ok(())
    }

    /// Journals an op, acks it and fans it out if it is new. A log entry
    /// that does not match its hash is not acked and is asked for again.
    async fn store(&mut self, frame: OpFrame) -> Result<(), ConnError> {
        let place = frame.log.clone();
        let stored = self
            .hub
            .ingest(frame, self.id, self.run_log.as_deref(), &mut self.adoption)
            .await;
        let (frame, seq, gap) = match stored {
            Ok(Stored::Kept {
                frame,
                seq,
                gap,
                fan_out,
            }) => {
                if fan_out && self.version >= 2 && place.is_some() && frame.log != place {
                    // Where the op is now: the device does not send it to
                    // any server of the family again.
                    let frame = OpFrame {
                        seq: Some(seq),
                        ..frame.clone()
                    };
                    self.send(&Message::Op(frame)).await?;
                }
                (frame, seq, gap)
            }
            Ok(Stored::Known(op_id)) => {
                return self.send(&Message::Ack(Ack { op_id, seq: None })).await;
            }
            Ok(Stored::Refused(want)) => {
                tracing::info!(conn = self.id, origin = %want.origin, seq = want.from, "sync: damaged log entry");
                return self.send(&Message::Want(want)).await;
            }
            Err(e) => {
                // No ack: the device keeps the op in its outbox and retries.
                tracing::error!(conn = self.id, error = %e, "sync: journal write failed");
                return Ok(());
            }
        };
        self.send(&Message::Ack(Ack {
            op_id: frame.op_id,
            seq: Some(seq),
        }))
        .await?;
        if let Some(gap) = gap
            && self.version >= 2
        {
            self.send(&Message::Want(gap)).await?;
        }
        Ok(())
    }
}

/// Journals `frame`.
fn store_frame(j: &mut SqliteJournal, frame: OpFrame, now: i64) -> Result<Stored, JournalError> {
    let mut frame = OpFrame { seq: None, ..frame };
    let mut entry_new = false;
    let mut gap = None;
    match j.insert_entry(&frame)? {
        // Compacted: a newer op replaced it, or its deletion is over.
        Some(Inserted::Duplicate) if j.is_compacted(&frame) && !j.contains(frame.op_id)? => {
            return Ok(Stored::Known(frame.op_id));
        }
        None | Some(Inserted::Duplicate) => {}
        Some(Inserted::New { .. }) => entry_new = true,
        Some(Inserted::Gap { missing }) => {
            entry_new = true;
            gap = Some(missing);
        }
        Some(Inserted::Corrupt { want }) => return Ok(Stored::Refused(want)),
        // The op is fine; only its claimed place is not.
        Some(Inserted::Conflict { .. } | Inserted::Dropped) => frame.log = None,
    }
    if frame.log.is_none() && !j.contains(frame.op_id)? {
        if j.is_forgotten(frame.op_id)? {
            return Ok(Stored::Known(frame.op_id));
        }
        // A device of protocol 1 or a run of an app: the hub vouches for
        // its op.
        frame.log = j.vouch(&frame)?.frame().log;
        entry_new = true;
    }
    let (seq, new) = j.append(&frame, now)?;
    Ok(Stored::Kept {
        frame,
        seq,
        fan_out: new || entry_new,
        gap,
    })
}

/// [`store_frame`] of an op below the base a peer is sending: the logs take
/// it with the whole base ([`Hub::adopt`]).
fn store_kept(j: &mut SqliteJournal, frame: OpFrame, now: i64) -> Result<Stored, JournalError> {
    if j.is_compacted(&frame) && !j.contains(frame.op_id)? {
        return Ok(Stored::Known(frame.op_id));
    }
    let frame = OpFrame { seq: None, ..frame };
    let (seq, new) = j.append(&frame, now)?;
    Ok(Stored::Kept {
        frame,
        seq,
        fan_out: new,
        gap: None,
    })
}

/// Takes back ops whose deletion this server missed ([`Hub::adopt`]). The
/// library keeps only the watched marks of them.
fn clear_from_library(library: &Library, ops: &[Op]) {
    let conn = library.conn.lock().unwrap_or_else(|e| e.into_inner());
    for op in ops {
        let OpBody::Watched { profile, key } = &op.body else {
            continue;
        };
        if let Err(e) = pa_library::progress::forget_watched(&conn, profile, key) {
            tracing::warn!(error = %e, "sync: watched mark not taken back");
        }
    }
}

/// What [`Hub::ingest`] did.
pub(crate) enum Stored {
    /// Compacted here long ago: nothing to store.
    Known(pa_sync::OpId),
    Kept {
        frame: OpFrame,
        seq: u64,
        fan_out: bool,
        gap: Option<Range>,
    },
    Refused(Range),
}

/// LIB-030: where a replay of the journal ([`Hub::replay_into_library`])
/// is, for [`apply_to_conn`].
struct Replay {
    /// When the copy the library went back to was made, if known.
    copy_ms: Option<i64>,
    /// When the op being applied was received.
    received_ms: i64,
    /// Titles (profile, key) met so far: `true` if the library held
    /// nothing for one when the replay started.
    fresh: HashMap<(String, String), bool>,
}

/// Writes the progress of an op of the journal into the library again
/// (LIB-030, after a rollback). An op that may already be in the
/// copy is skipped if the library holds a newer change for its title (see
/// [`Hub::replay_into_library`]). Returns `true` if the op was applied.
fn apply_to_conn(
    conn: &pa_library::rusqlite::Connection,
    frame: &OpFrame,
    replay: &mut Replay,
) -> bool {
    if frame.payload.enc != proto::ENC_PLAIN {
        return false;
    }
    let Ok(op) = frame.open() else {
        return false;
    };
    let Some(change) = pa_sync::library::progress_change(&op.body) else {
        return false;
    };
    let Ok(at_ms) = i64::try_from(op.hlc.wall_ms) else {
        return false;
    };
    let profile = match &change {
        pa_library::progress::ProgressChange::Position { profile, .. }
        | pa_library::progress::ProgressChange::Watched { profile, .. }
        | pa_library::progress::ProgressChange::Unwatched { profile, .. } => profile,
    };
    materialize::ensure_profile(conn, profile, at_ms);
    let (key, profile) = match &change {
        pa_library::progress::ProgressChange::Position { key, profile, .. }
        | pa_library::progress::ProgressChange::Watched { key, profile }
        | pa_library::progress::ProgressChange::Unwatched { key, profile } => (key, profile),
    };
    let key = key.to_string();
    let held = |newer_than: i64| {
        conn.query_row(
            "SELECT 1 FROM progress p JOIN profiles f ON f.id = p.profile_id
             WHERE f.sync_id = ?1 AND p.media_key = ?2 AND p.updated_at_ms > ?3",
            pa_library::rusqlite::params![profile, key, newer_than],
            |_| Ok(()),
        )
        .is_ok()
    };
    // The first op of a title in this replay sees what the copy holds.
    let fresh = *replay
        .fresh
        .entry((profile.clone(), key.clone()))
        .or_insert_with(|| !held(i64::MIN));
    let after_copy = replay.copy_ms.is_some_and(|c| replay.received_ms >= c);
    if !fresh && !after_copy && held(at_ms) {
        return false;
    }
    match pa_library::progress::apply_remote(conn, &change, at_ms, &op.hlc.device) {
        Ok(applied) => applied,
        Err(e) => {
            tracing::warn!(error = %e, "sync: progress not written to the library");
            false
        }
    }
}
