// SPDX-License-Identifier: MPL-2.0
//! Serverless sync of user state between devices (ADR-0004).
//!
//! - [`hlc`]: hybrid logical clock; timestamps order all ops without a server.
//! - [`op`]: sync operations with a UUIDv7 [`OpId`] (progress, watched,
//!   favorites, ratings, playlists, folder rules, settings without secrets,
//!   Twitch follows, sources, profiles, user categories and tags, the
//!   shared Twitch sign-in).
//! - [`SyncState`]: last-writer-wins register per field; any order of the
//!   same ops gives the same state.
//! - [`outbox`]: the SQLite outbox with idempotent enqueue and retries.
//! - [`Replica`]: ties them together for one device.
//! - [`proto`]: the wire protocol (`docs/api/sync-protocol.md`): handshake
//!   with version negotiation, `pb.update`/`pb.takeover` for instant resume,
//!   op exchange with opaque versioned payloads, acks and journal cursors.
//! - [`library`]: `Replica` as the sync sink of `pa_library::progress`
//!   (LIB-011) and of Twitch favourites (`pa_library::twitch`, TWI-007),
//!   and writing received progress and follow ops into the library.
//!
//! - [`seal`]: the E2E container (NaCl secretbox, key from the pairing
//!   family key) of source passwords in `source.upsert` ops (SYNC-010).
//! - [`handoff`]: rules of the ephemeral playback session (SYNC-003):
//!   heartbeat TTLs, the newest resume point by HLC.
//! - [`input`]: typing on a TV from a phone (UI-027): the `input`
//!   message, its text sealed with the family key.
//! - [`music`]: music continues on another device (MUS-015): the `music`
//!   message, the queue sealed with the family key.
//! - [`upload`]: live progress of library uploads on every device
//!   (LIB-028): the ephemeral `up` message, its pace and the receivers'
//!   board.
//! - [`matching`]: the keys of one item across devices (SYNC-004): the
//!   `key` and `aliases` of ops and `pb.*` messages, when a position
//!   carries over to another version.
//! - `lan` (feature `lan`): the LAN P2P transport (SYNC-006): mDNS, hub
//!   election, WebSocket over TLS 1.3 bound to the pairing keys.
//!
//! - [`folder`]: sync through a shared folder of a source (SYNC-007): an
//!   append-only journal per device in `/.kinolune/state/`, read by the
//!   others from their cursors, compacted into snapshots.
//!
//! - [`skew`]: different clocks on the nodes (SYNC-018, ADR-0157 §3):
//!   offsets measured like NTP, the cluster time (median of the offsets),
//!   the conflict log of ops from the future and «часы расходятся».
//!
//! - [`remote`]: a phone as the remote of another device (UI-050): the
//!   `remote` message with the player's state and the commands, sealed.
//! - [`twitch_auth`]: Twitch sign-in on all of the family's devices
//!   (TWI-045): the `twitch_auth/<profile>` register with the token pair
//!   sealed with the family key, the device flags and what a device does
//!   after a sync round.
//!
//! - [`nodelog`]: a log per node with gapless `seq` and a hash chain,
//!   version vectors, anti-entropy and digests of the materialised state
//!   (SYNC-017, ADR-0157 §1–2).
//!
//! - [`cluster`]: servers in one cluster (SYNC-019, ADR-0157 §4–6): the
//!   member list as an add-wins set, who links to whom, the barrier of
//!   causal stability for compaction and tombstones (a member silent for
//!   30 days leaves it by itself), mixed versions and the rows of the
//!   admin's «Кластер» page.
//!
//! - [`backend`]: `SyncBackend`, one interface for delivering the journal
//!   (SUB-004, ADR-0136 §2): the folder, the LAN (`lan::LanBackend`), an
//!   in-memory reference and the Kinolune+ cloud slot behind
//!   `Entitlements`.
//!
//! Other transports (the user's own server, iroh) move the same [`proto`]
//! frames and call [`Replica::receive`].
//!
//! ```
//! use pa_model::{MediaKey, MediaKind};
//! use pa_sync::{OpBody, Replica};
//!
//! let conn = pa_library::open_in_memory().unwrap();
//! let mut phone = Replica::new("phone").unwrap();
//! let mut tv = Replica::new("tv").unwrap();
//! let key: MediaKey = "tmdb:movie:603".parse().unwrap();
//! let op = phone
//!     .record(&conn, OpBody::ProgressUpsert {
//!         profile: "default".into(),
//!         key: key.clone(),
//!         kind: MediaKind::Movie,
//!         position_ms: 2_471_200,
//!         duration_ms: Some(8_160_000),
//!     }, 1_763_000_000_000)
//!     .unwrap();
//! tv.receive(&op, 1_763_000_000_100).unwrap();
//! let pos = &tv.state().progress[&("default".to_owned(), key)];
//! assert_eq!(pos.value.position_ms, 2_471_200);
//! assert_eq!(pa_sync::outbox::len(&conn).unwrap(), 1);
//! ```

pub mod backend;
pub mod cluster;
pub mod folder;
pub mod handoff;
pub mod hlc;
pub mod input;
#[cfg(feature = "lan")]
pub mod lan;
pub mod library;
pub mod matching;
pub mod music;
pub mod nodelog;
pub mod op;
pub mod outbox;
pub mod profiles;
pub mod proto;
pub mod remote;
pub mod seal;
pub mod setup;
pub mod skew;
mod state;
pub mod twitch_auth;
pub mod twitch_watch;
pub mod ui_settings;
pub mod upload;

pub use hlc::{Hlc, HlcClock};
pub use op::{Op, OpBody, OpId, UploadPhase};
pub use state::{LabelKey, PlaylistMeta, Position, ProfileKey, Reg, Stamp, SyncState};

use pa_library::rusqlite::{self, Connection};

/// Error of pa-sync.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// A field of an op or an id is not acceptable.
    #[error("invalid {0}")]
    Invalid(&'static str),
    /// A peer's clock is too far ahead ([`hlc::MAX_DRIFT_MS`]). Returned by
    /// [`HlcClock::observe`]; [`Replica::receive`] applies such ops and
    /// notes them in the conflict log instead (SYNC-018).
    #[error("remote clock {remote_ms} ms is too far ahead of local {local_ms} ms")]
    ClockDrift { remote_ms: u64, local_ms: u64 },
    /// No protocol version in common (`(min, max)` of each side).
    #[error("no common protocol version: local {local:?}, remote {remote:?}")]
    Incompatible {
        local: (u16, u16),
        remote: (u16, u16),
    },
    #[error(transparent)]
    Sqlite(#[from] rusqlite::Error),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    /// Writing a received change into the library failed.
    #[error(transparent)]
    Library(#[from] pa_library::Error),
}

/// How old a change may be to count as made now ([`Replica::change_time`]).
pub const PAST_MS: u64 = 60 * 1000;

/// Sync state of one device: its clock and the merged state. The state is
/// in memory; persisting it into library tables is up to the caller.
///
/// The `now_ms` passed in is the device's physical clock; the replica
/// stamps with the cluster time ([`skew::ClusterTime`]) of this process,
/// or its own one from [`Replica::with_time`].
#[derive(Debug, Clone)]
pub struct Replica {
    clock: HlcClock,
    state: SyncState,
    time: skew::ClusterTime,
    on_record: Option<OnRecord>,
}

/// Called after each op a [`Replica`] records ([`Replica::set_on_record`]).
#[derive(Clone)]
pub struct OnRecord(std::sync::Arc<dyn Fn() + Send + Sync>);

impl OnRecord {
    /// Wraps `call`. It runs inside the transaction of the change, with the
    /// library locked: it may only leave a note for somebody else.
    pub fn new(call: impl Fn() + Send + Sync + 'static) -> Self {
        Self(std::sync::Arc::new(call))
    }
}

impl std::fmt::Debug for OnRecord {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("OnRecord")
    }
}

impl Replica {
    /// A replica for `device_id` with an empty state, on the cluster time
    /// of this process ([`skew::ClusterTime::global`]).
    pub fn new(device_id: impl Into<String>) -> Result<Self, Error> {
        Self::with_time(device_id, skew::ClusterTime::global().clone())
    }

    /// A replica on its own cluster time (tests: several nodes with
    /// different clocks in one process).
    pub fn with_time(device_id: impl Into<String>, time: skew::ClusterTime) -> Result<Self, Error> {
        Ok(Self {
            clock: HlcClock::new(device_id)?,
            state: SyncState::default(),
            time,
            on_record: None,
        })
    }

    /// Who hears of every op this device records (SYNC-022: the cloud goes
    /// out right after a change, not at the next poll).
    pub fn set_on_record(&mut self, call: Option<OnRecord>) {
        self.on_record = call;
    }

    /// The cluster time this replica stamps with.
    pub fn time(&self) -> &skew::ClusterTime {
        &self.time
    }

    /// Device id of this replica.
    pub fn device_id(&self) -> &str {
        self.clock.device()
    }

    /// The merged state.
    pub fn state(&self) -> &SyncState {
        &self.state
    }

    /// Forgets the tombstones the whole cluster holds
    /// ([`nodelog::Compacted::tombstones`], SYNC-019).
    pub fn forget(&mut self, ops: &std::collections::BTreeSet<OpId>) -> usize {
        self.state.forget(ops)
    }

    /// The clock (e.g. to restore it after restart with
    /// [`HlcClock::observe`] of the last saved stamp).
    pub fn clock_mut(&mut self) -> &mut HlcClock {
        &mut self.clock
    }

    /// The time [`Replica::record`] would stamp a change made at `now_ms`
    /// with. A moment more than [`PAST_MS`] ago was not read from this
    /// device's clock just now (a mark of a tracker, the state of a media
    /// server): it stays as it is, although its op gets a stamp of today.
    pub fn change_time(&self, now_ms: i64) -> i64 {
        let physical = u64::try_from(now_ms).unwrap_or(0);
        if self.time.physical_ms().saturating_sub(physical) > PAST_MS {
            return now_ms;
        }
        let hlc = self.time.tick(&mut self.clock.clone(), physical);
        i64::try_from(hlc.wall_ms).unwrap_or(now_ms)
    }

    /// Records a local change at `now_ms` (Unix ms): stamps it, applies it
    /// and queues it in the outbox of `conn`. To keep a library table and the
    /// outbox consistent, call it inside the caller's transaction.
    pub fn record(&mut self, conn: &Connection, body: OpBody, now_ms: i64) -> Result<Op, Error> {
        self.record_aliased(conn, body, Vec::new(), now_ms)
    }

    /// [`Replica::record`] with the other keys of the op's item
    /// (`Op::aliases`, SYNC-004); at most [`matching::MAX_ALIASES`] are
    /// kept.
    pub fn record_aliased(
        &mut self,
        conn: &Connection,
        body: OpBody,
        mut aliases: Vec<String>,
        now_ms: i64,
    ) -> Result<Op, Error> {
        body.validate()?;
        aliases.truncate(matching::MAX_ALIASES);
        let physical = u64::try_from(now_ms).unwrap_or(0);
        let hlc = self.time.tick(&mut self.clock, physical);
        outbox::save_clock(conn, &hlc)?;
        self.queue(conn, body, aliases, hlc, now_ms)
    }

    /// [`Replica::record`] with the first stamp after `after` instead of the
    /// time of now: the op replaces that one and nothing written later.
    pub fn record_after(
        &mut self,
        conn: &Connection,
        body: OpBody,
        after: &Hlc,
        now_ms: i64,
    ) -> Result<Op, Error> {
        body.validate()?;
        let (wall_ms, counter) = match after.counter.checked_add(1) {
            Some(counter) => (after.wall_ms, counter),
            None => (after.wall_ms.saturating_add(1), 0),
        };
        let hlc = Hlc {
            wall_ms,
            counter,
            device: self.device_id().to_owned(),
        };
        self.queue(conn, body, Vec::new(), hlc, now_ms)
    }

    fn queue(
        &mut self,
        conn: &Connection,
        body: OpBody,
        aliases: Vec<String>,
        hlc: Hlc,
        now_ms: i64,
    ) -> Result<Op, Error> {
        let op = Op {
            op_id: OpId::new_v7(),
            hlc,
            aliases,
            body,
        };
        outbox::enqueue(conn, &op, now_ms)?;
        self.state.apply(&op);
        if let Some(OnRecord(call)) = &self.on_record {
            call();
        }
        Ok(op)
    }

    /// Applies an op from another device. Returns true if the state changed;
    /// duplicates and stale ops return false.
    ///
    /// An op stamped more than [`skew::FUTURE_MS`] ahead of the cluster
    /// time is applied too (no data is lost, ADR-0157 §3), but it goes to
    /// the conflict log, its origin shows «часы расходятся» and this
    /// device's clock does not follow it.
    pub fn receive(&mut self, op: &Op, now_ms: i64) -> Result<bool, Error> {
        op.body.validate()?;
        if !hlc::is_valid_device_id(&op.hlc.device) {
            return Err(Error::Invalid("device id"));
        }
        let physical = u64::try_from(now_ms).unwrap_or(0);
        if !self.time.note_op(op, physical) {
            // Within the bound by the check above, so it cannot fail.
            let _ = self.clock.observe(&op.hlc, self.time.now_at(physical));
        }
        Ok(self.state.apply(op))
    }

    /// [`Replica::receive`], then saves the clock in `conn`
    /// ([`outbox::save_clock`]): after a restart this device's next stamp
    /// still orders after every op it applied (SYNC-018).
    pub fn receive_saved(
        &mut self,
        conn: &Connection,
        op: &Op,
        now_ms: i64,
    ) -> Result<bool, Error> {
        let changed = self.receive(op, now_ms)?;
        outbox::save_clock(conn, &self.clock.last())?;
        Ok(changed)
    }
}
